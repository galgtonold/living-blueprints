local shared = require("runtime.lab.shared")
local library, world, sync, model, expand, lab = shared.library, shared.world, shared.sync, shared.model, shared.expand, shared.lab
local state_root, surface, inside_outline, beyond_outline = shared.state_root, shared.surface, shared.inside_outline, shared.beyond_outline
local clear_area, live_links, close_session, return_player, capture_parts, tiles_in = shared.clear_area, shared.live_links, shared.close_session, shared.return_player, shared.capture_parts, shared.tiles_in
local test_parts_in, next_element_id, reuse_finder = shared.test_parts_in, shared.next_element_id, shared.reuse_finder
local size_at = shared.size_at
local jobs = require("runtime.base.jobs")
local perf = require("runtime.base.perf")
local sharing = require("runtime.library.sharing")

-- The parts of placements brought in step with a saved design in the tick of the save; the other placements follow a few a step.
local SYNC_BUDGET = 1500

-- The definitions as they are stored, in a table of their own (the one design that is being saved can be put in its place): looked at, not
-- changed. library.read_all() copies every part of every design, which took seconds for large ones, three times in one save.
local function looked_at()
  local all = {}
  for id, definition in pairs(library.peek_all()) do
    all[id] = definition
  end
  return all
end

-- How many pairs of parts overlap in a design with everything it contains.
local function overlap_count(definitions, definition_id)
  local ok, elements = pcall(expand.local_elements, definitions, definition_id)
  if not ok then
    return 0
  end
  local list = {}
  for _, element_state in pairs(elements) do
    list[#list + 1] = element_state
  end
  if #list > 20000 then
    return 0
  end
  -- (each part put in the tiles its box covers, and only parts that share a tile compared: every part against every other was a held tick at a
  -- few thousand parts, twice for each blueprint that holds the one saved)
  local cells, count, compared = {}, 0, {}
  for index, element_state in ipairs(list) do
    local hx, hy = world.half_extents(element_state)
    local x, y = element_state.position.x, element_state.position.y
    for cx = math.floor(x - hx + 0.01), math.floor(x + hx - 0.01) do
      for cy = math.floor(y - hy + 0.01), math.floor(y + hy - 0.01) do
        local key = cx .. ":" .. cy
        local here = cells[key]
        if here then
          for _, other in ipairs(here) do
            local pair = other .. ":" .. index
            if not compared[pair] then
              compared[pair] = true
              if world.overlaps(list[other], element_state) then
                count = count + 1
              end
            end
          end
          here[#here + 1] = index
        else
          cells[key] = { index }
        end
      end
    end
  end
  return count
end

-- Saving an editing area is done in steps (like opening one, see lab/open.lua): `lab.commit` does all of them at once, `lab.commit_begin` and
-- `lab.commit_step` a few at a time with a bar. What is kept between the steps is in `ctx`, which is in the save (plain values and entities).
--   1 prepare   links, the design as it is stored, what belongs to linked children
--   2 capture   the parts standing in the area are read
--   3 match     they are matched with the design's elements, wires and bindings
--   4 extras    test parts, tiles, trains
--   5 check     the design is validated, containers and overlaps looked at
--   6 write     the design is stored and the blueprints made again
--   7 clear     the editing area is emptied, a few thousand parts a step
--   8 close     the session ends, the placements follow
local CLEAR_PER_STEP = 1500
local function per_step()
  return storage.lb.parts_per_step or CLEAR_PER_STEP
end

-- Where a part stands, to the hundredth of a tile, as a key ("x,y"): how a part of a design inside is found again in the editing area.
local function spot_of(position)
  return math.floor(position.x * 100 + 0.5) .. "," .. math.floor(position.y * 100 + 0.5)
end

-- A step that ends the whole commit sets ctx.result: a summary (problems, overlaps, saved), or nil and a reason.
local function finish(ctx, summary, reason)
  ctx.result = { summary = summary, reason = reason }
  return true
end

local function stage_prepare(player, ctx)
  local root = state_root()
  local open = root.open[player.index]
  lab.prune_links(player)
  local definition = library.read(open.definition)
  if not definition then
    -- The design no longer exists; end the session rather than fail.
    return_player(player, open)
    close_session(root, player.index)
    return finish(ctx, nil, { "lb.reason-gone" })
  end
  -- A band around the slot, the same as the one that is cleared: parts placed just outside
  -- the slot are kept rather than lost.
  ctx.area = shared.area_at(open.origin)
  -- Links added in this session take effect now, so their parts are recognised below.
  -- A link to a design deleted meanwhile is dropped rather than failing the save.
  for _, link in ipairs(live_links(open.links)) do
    local link_id = link.definition
    local n = 1
    while definition.children[link_id] do
      n = n + 1
      link_id = link.definition .. "_" .. n
    end
    definition.children[link_id] = {
      definition = link.definition,
      position = { x = link.position.x, y = link.position.y },
      rotation = link.rotation,
      mirror = link.mirror or nil,
      loop = link.loop,
      params = next(link.params or {}) ~= nil and link.params or nil,
      when = link.when and #link.when > 0 and link.when or nil,
      design_param = link.design_param,
    }
  end

  -- A saved design inside that was cut and pasted in this session stands where it was pasted: its parts are looked for there, not where it was
  -- (they were all taken for parts taken away, see stage_match).
  for link_id, moved in pairs(open.link_moves or {}) do
    local link = definition.children[link_id]
    if link then
      link.position = { x = moved.x, y = moved.y }
      -- (and turned as it was pasted, its loop going on the turned way: else it was looked for the old way round, and nearly all its parts were
      -- taken for parts taken away)
      link.rotation = moved.rotation or link.rotation
      if moved.mirror ~= nil then
        link.mirror = moved.mirror or nil
      end
      link.loop = moved.loop and lab.copy_value(moved.loop) or link.loop
    end
  end

  -- Links taken out in this session are gone before anything is compared, so buildings that stood for them
  -- are the design's own (a detached child) rather than ignored.
  for link_id in pairs(open.removed or {}) do
    definition.children[link_id] = nil
  end

  -- Child elements are shown in the lab but belong to their own definitions; edits to
  -- them are not taken into this definition.
  local candidate_definitions = looked_at()
  candidate_definitions[definition.id] = definition
  local child_states = {}
  -- (as the designs inside say by themselves, without what this design changed of their parts: what differs from that now is what it changes)
  local expanded_ok, expanded = pcall(expand.local_elements, candidate_definitions, definition.id, nil, "base")
  if not expanded_ok then
    return finish(ctx, { problems = { tostring(expanded) } })
  end
  -- (and where each part of a child design stands, by the id it has in this design: "link/part", for the wires that join it to others)
  local child_ids, child_at = {}, {}
  for element_id, element_state in pairs(expanded) do
    if string.find(element_id, "/", 1, true) then
      child_states[#child_states + 1] = element_state
      local spot = spot_of(element_state.position)
      child_ids[element_state.name .. "@" .. spot] = element_id
      -- (and by its spot alone, with what it is: a part made into another, a belt into a faster one, is found there)
      child_at[spot] = { id = element_id, state = element_state }
    end
  end
  ctx.child_ids, ctx.child_at = child_ids, child_at
  ctx.definition, ctx.child_states = definition, child_states
  return true
end

local function stage_capture(player, ctx)
  ctx.parts = capture_parts(surface(), player.force, ctx.area)
  return true
end

local function stage_match(player, ctx)
  local open = state_root().open[player.index]
  local definition, child_states, parts = ctx.definition, ctx.child_states, ctx.parts
  local elements, element_tags = {}, {}
  local ignored_child_entities = 0
  local kept_ids = {}
  local child_part_ids = {}
  local reuse_id = reuse_finder(definition.elements)
  -- (the changes of parts of the designs inside, by link and the part's id there: see below; and the spots where one of their parts still stands)
  local part_changes, found_spots = {}, {}
  for _, entry in ipairs(parts) do
    local local_state = entry.state
    local_state.position = { x = local_state.position.x - open.origin.x, y = local_state.position.y - open.origin.y }
    -- A part that came from another design carries that design's tag, so it is told apart by
    -- the tag. Matching by name and position alone would take a child's ghost for this
    -- design's own identical part, or drop the part when the child is not linked yet.
    -- A child's part carries the child's element id ("child/part"), whatever design it is in.
    local tag_element = entry.tags and entry.tags.lb_el
    local tag_definition = entry.tags and entry.tags.lb_def
    local from_child = (tag_element ~= nil and string.find(tag_element, "/", 1, true) ~= nil)
      or (tag_definition ~= nil and tag_definition ~= definition.id)
      or lab.is_child_part(open, entry.world)
    if not from_child and tag_definition == nil then
      -- (on the spot of a part of a design inside, whatever it is now: a belt made faster there is that part, changed)
      from_child = ctx.child_at ~= nil and ctx.child_at[spot_of(local_state.position)] ~= nil
    end
    if not inside_outline(local_state.position, size_at(open.origin), shared.lead_at(open.origin)) then
      -- Captured because it overlaps the area, but outside the outline: not part of the design,
      -- and not saved. The warning above already says so.
    elseif from_child then
      ignored_child_entities = ignored_child_entities + 1
      -- What this design changed of the part (turned it, made it another of the same size): kept as a change of the link to the design inside, and
      -- applied when the design is built (see expand.lua). Saved, then opened again, the part was as the design inside has it.
      local spot = spot_of(local_state.position)
      local base = ctx.child_at and ctx.child_at[spot]
      if base then
        local link_id, rest = base.id:match("^([^/]+)/(.+)$")
        local changed = {}
        if local_state.name ~= base.state.name then
          changed.name = local_state.name
        end
        if (local_state.direction or 0) ~= (base.state.direction or 0) then
          changed.direction = local_state.direction or 0
        end
        local function recipe_of(state)
          local recipe = state.settings and state.settings.recipe
          return type(recipe) == "table" and recipe.name or recipe
        end
        local recipe = recipe_of(local_state)
        if recipe ~= nil and recipe ~= recipe_of(base.state) then
          changed.recipe = recipe
        end
        found_spots[spot] = true
        if link_id and next(changed) then
          part_changes[link_id] = part_changes[link_id] or {}
          part_changes[link_id][rest] = changed
        end
      end
      -- (a wire from a part of a design inside to another part is kept, under that part's id in this design)
      child_part_ids[entry] = ctx.child_ids and ctx.child_ids[local_state.name .. "@" .. spot] or nil
    else
      local element_id = reuse_id(local_state) or next_element_id()
      elements[element_id] = local_state
      kept_ids[entry] = element_id
      -- (other mods' tags: those read where it stands, or, built without them, those it was saved with, see state.foreign_tags)
      element_tags[element_id] = entry.foreign or (definition.element_tags and definition.element_tags[element_id]) or nil
    end
  end
  definition.wires = world.wires_between(parts, function(entry)
    return kept_ids[entry] or child_part_ids[entry]
  end)
  -- (a wire inside one design inside is that design's own, not this one's)
  local joining = {}
  for _, wire in ipairs(definition.wires) do
    local from, to = tostring(wire.a):match("^([^/]+)/"), tostring(wire.b):match("^([^/]+)/")
    if not (from and from == to) then
      joining[#joining + 1] = wire
    end
  end
  definition.wires = joining
  -- A linked child's parts must lie inside the outline too, or the design could not be opened again.
  for _, child_state in ipairs(child_states) do
    if not inside_outline(child_state.position, size_at(open.origin), shared.lead_at(open.origin)) then
      return finish(ctx, nil, { "lb.reason-child-outside" })
    end
  end
  definition.elements = elements
  definition.element_tags = next(element_tags) and element_tags or nil
  -- A part of a design inside that no longer stands in the editing area was taken away in this design: kept as such (it is not built). Not the
  -- parts that the editing area may not build at all (a drill with no ore under it, a pump with no water, a rail), which are missing for that.
  local function always_built(name)
    local prototype = prototypes.entity[name]
    return prototype ~= nil and not (prototype.type == "mining-drill" or prototype.type == "offshore-pump" or prototype.type:find("rail", 1, true)
      or prototype.type:find("wagon", 1, true) or prototype.type == "locomotive")
  end
  local found_of, missing_of = {}, {}
  for spot, base in pairs(ctx.child_at or {}) do
    local link_id, rest = base.id:match("^([^/]+)/(.+)$")
    if link_id and found_spots[spot] then
      found_of[link_id] = true
    elseif link_id and always_built(base.state.name) then
      missing_of[link_id] = true
      part_changes[link_id] = part_changes[link_id] or {}
      part_changes[link_id][rest] = { removed = true }
    end
  end
  -- A design inside none of whose parts is left is no longer inside this one: its link goes, as the editing area drops it once it has seen its
  -- parts go (see lab.prune_links). Taken away and saved before that look, it stayed, every part taken away: an empty box with its name.
  for link_id in pairs(missing_of) do
    if not found_of[link_id] then
      definition.children[link_id] = nil
      part_changes[link_id] = nil
    end
  end
  -- The parts of designs inside as this design has them now: what differs from the design inside is kept with its link, what is back as it was goes.
  for link_id, link in pairs(definition.children or {}) do
    link.part_overrides = part_changes[link_id]
  end
  -- The parameters, which parts use them, and what the child designs get from them.
  lab.apply_renames_to(open)
  local edited_params = open.meta and open.meta.params or definition.params or {}
  local bindings, released = lab.collect_bindings(open, parts, kept_ids, edited_params)
  definition.bindings = next(bindings) ~= nil and bindings or nil
  definition.params = #edited_params > 0 and edited_params or nil
  definition.param_counter = open.meta and open.meta.param_counter or definition.param_counter
  definition.ask_params = open.meta and open.meta.ask_params
  lab.apply_link_edits(open, definition)
  definition.version = definition.version + 1
  -- The metadata edited in the panel is saved with the parts.
  if open.meta then
    if open.meta.name and open.meta.name ~= "" then
      definition.name = open.meta.name
      -- (a name made from what it makes keeps following that, see lab.name_from_figures; one a player typed is kept from then on: the
      -- playtest's "Gear cell" went back to "Iron gear wheel" on the next look at what the blueprint makes)
      definition.auto_name = open.meta.auto_name and true or nil
    end
    definition.description = open.meta.description or ""
    definition.group = open.meta.group ~= "" and open.meta.group or nil
    definition.icons = open.meta.icons or {}
    -- (icons made from what it makes go on following that, as the name does: saved as if chosen, a chemical science design kept the gear wheel
    -- it was shown with when it made only gears)
    definition.auto_icons = open.meta.auto_icons
    definition.snap = open.meta.snap
    definition.surface = open.meta.surface
  end
  ctx.ignored_child_entities, ctx.released = ignored_child_entities, released
  ctx.parts, ctx.child_states, ctx.child_ids, ctx.child_at = nil, nil, nil, nil
  return true
end

-- The tiles a building on a space platform covers ("x,y" keys), where it needs floor and where it needs open space, by the rules its prototype
-- has (see TileBuildabilityRule: an asteroid collector's front row hangs over open space and 3 rows more in front of it must be open, a thruster
-- wants 88 tiles behind it): { body, floor, empty }, or nil for a building this game does not have.
function lab.platform_tiles(name, cx, cy, direction)
  local prototype = prototypes.entity[name]
  if not prototype then
    return nil
  end
  local function rotate(x, y)
    if direction == defines.direction.east then
      return -y, x
    elseif direction == defines.direction.south then
      return -x, -y
    elseif direction == defines.direction.west then
      return y, -x
    end
    return x, y
  end
  local function each_tile(box, visit)
    local lt = box.left_top or box[1]
    local rb = box.right_bottom or box[2]
    local x1, y1 = rotate(lt.x or lt[1], lt.y or lt[2])
    local x2, y2 = rotate(rb.x or rb[1], rb.y or rb[2])
    local left, right = math.min(x1, x2) + cx, math.max(x1, x2) + cx
    local top, bottom = math.min(y1, y2) + cy, math.max(y1, y2) + cy
    for x = math.floor(left + 0.01), math.ceil(right - 0.01) - 1 do
      for y = math.floor(top + 0.01), math.ceil(bottom - 0.01) - 1 do
        visit(x .. "," .. y)
      end
    end
  end
  local ok, rules = pcall(function()
    return prototype.tile_buildability_rules
  end)
  rules = ok and rules or nil
  local body, floor, empty = {}, {}, {}
  -- (a building with rules of its own stands on floor where they say: an asteroid collector's front stands over open space)
  each_tile(prototype.collision_box, function(spot)
    body[spot] = true
    if not (rules and #rules > 0) then
      floor[spot] = true
    end
  end)
  for _, rule in ipairs(rules or {}) do
    local layers = rule.required_tiles and (rule.required_tiles.layers or rule.required_tiles) or {}
    if layers.ground_tile then
      each_tile(rule.area, function(spot)
        floor[spot] = true
      end)
    elseif layers.empty_space then
      each_tile(rule.area, function(spot)
        empty[spot] = true
      end)
    end
  end
  return { body = body, floor = floor, empty = empty }
end

-- The edit (of a design for a space platform) whose editing area an entity stands in: the player's, or for a build by a script the one around it.
local function platform_edit(player_index, entity)
  local open = player_index and state_root().open[player_index]
  if not open and entity and entity.valid then
    for _, session in pairs(state_root().open or {}) do
      local area = session.origin and shared.area_at(session.origin)
      if area and entity.position.x >= area.left_top.x and entity.position.x <= area.right_bottom.x and entity.position.y >= area.left_top.y
        and entity.position.y <= area.right_bottom.y then
        open = session
      end
    end
  end
  if open and open.meta and open.meta.surface == "space-platform" and entity and entity.valid then
    return open
  end
  return nil
end

-- Where the stand-in for a platform's hub put down in the editing area goes: the design's corner, as the real hub is at 0, 0 of every platform
-- (nil when it stands there). `taken` when another stand-in is there already, or something stands in the way.
function lab.platform_hub_spot(player_index, entity)
  local open = platform_edit(player_index, entity)
  if not open then
    return nil
  end
  local spot = { x = open.origin.x, y = open.origin.y }
  if math.abs(entity.position.x - spot.x) < 0.01 and math.abs(entity.position.y - spot.y) < 0.01 then
    return nil
  end
  for _, other in pairs(entity.surface.find_entities_filtered({ name = "lb-platform-hub", position = spot })) do
    if other ~= entity then
      return nil, true
    end
  end
  local box = prototypes.entity["lb-platform-hub"].collision_box
  for _, other in pairs(entity.surface.find_entities_filtered({ area = { { spot.x + box.left_top.x, spot.y + box.left_top.y },
      { spot.x + box.right_bottom.x, spot.y + box.right_bottom.y } }, type = "resource", invert = true })) do
    if other ~= entity and other.type ~= "character" and other.name ~= "lb-platform-hub-proxy" and not other.name:find("^lb%-hit") then
      return nil, true
    end
  end
  return spot
end

-- A blueprint pasted into the editing area of a design for a space platform holds a platform's hub: the stand-in for it is put at the design's
-- corner (unless one is there), as the game makes no plan of the real hub off a platform. The stand-in, or nil.
function lab.paste_hub(player, stack)
  if not (stack and stack.valid_for_read and stack.is_blueprint and stack.is_blueprint_setup()) then
    return nil
  end
  local open = platform_edit(player.index, player.character or { valid = true, position = player.position })
  if not open then
    return nil
  end
  local has_hub = false
  for _, entity in pairs(stack.get_blueprint_entities() or {}) do
    has_hub = has_hub or entity.name == "space-platform-hub"
  end
  if not has_hub then
    return nil
  end
  local lab_surface = surface()
  local spot = { x = open.origin.x, y = open.origin.y }
  if #lab_surface.find_entities_filtered({ name = "lb-platform-hub", position = spot }) > 0 then
    return nil
  end
  return lab_surface.create_entity({ create_build_effect_smoke = false, name = "lb-platform-hub", position = spot, force = player.force, raise_built = true })
end

-- Whether a building put down in the editing area of a design for a space platform could not stand there on a platform: it wants open space
-- where another part stands (or needs floor), or it stands where another part wants open space. The game refuses such a blueprint on a
-- platform, so the editing area refuses the building: the part it clashes with, or nil.
function lab.platform_refusal(player_index, entity)
  local open = platform_edit(player_index, entity)
  if not open then
    return nil
  end
  if entity.type == "tile-ghost" or entity.name == "lb-platform-hub-proxy" then
    return nil
  end
  local name = entity.type == "entity-ghost" and entity.ghost_name or entity.name
  local position = entity.position
  local mine = lab.platform_tiles(name, position.x, position.y, entity.direction)
  if not mine then
    return nil
  end
  local lab_surface = entity.surface
  local function others_in(area, filter)
    local list = {}
    filter = filter or {}
    filter.area = area
    for _, other in pairs(lab_surface.find_entities_filtered(filter)) do
      -- (nor the hidden ore under the floor, see supply.FLOOR_ORE)
      if other ~= entity and other.valid and other.type ~= "character" and other.name ~= "lb-platform-hub-proxy" and other.type ~= "tile-ghost"
        and other.type ~= "resource" then
        list[#list + 1] = other
      end
    end
    return list
  end
  local function bounds(set)
    local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
    for spot in pairs(set) do
      local x, y = spot:match("^(-?%d+),(-?%d+)$")
      x, y = tonumber(x), tonumber(y)
      left, top, right, bottom = math.min(left, x), math.min(top, y), math.max(right, x), math.max(bottom, y)
    end
    return left < math.huge and { { left, top }, { right + 1, bottom + 1 } } or nil
  end
  local function tiles_of(other)
    local other_name = other.type == "entity-ghost" and other.ghost_name or other.name
    return lab.platform_tiles(other_name, other.position.x, other.position.y, other.direction), other_name
  end
  -- (what it wants open: nothing may stand there, and no floor be needed there)
  local open_area = bounds(mine.empty)
  if open_area then
    for _, other in ipairs(others_in({ { open_area[1][1] - 8, open_area[1][2] - 8 }, { open_area[2][1] + 8, open_area[2][2] + 8 } })) do
      local tiles, other_name = tiles_of(other)
      for spot in pairs(tiles and tiles.body or {}) do
        if mine.empty[spot] then
          return other_name
        end
      end
      for spot in pairs(tiles and tiles.floor or {}) do
        if mine.empty[spot] then
          return other_name
        end
      end
    end
  end
  -- (where it stands or needs floor: no other part wants that open)
  local area = shared.area_at(open.origin)
  -- (the buildings, then their ghosts)
  for _, filter in ipairs({ { type = { "asteroid-collector", "thruster" } }, { type = "entity-ghost", ghost_type = { "asteroid-collector", "thruster" } } }) do
    for _, other in ipairs(others_in(area, filter)) do
      local tiles, other_name = tiles_of(other)
      for spot in pairs(tiles and tiles.empty or {}) do
        if mine.body[spot] or mine.floor[spot] then
          return other_name
        end
      end
    end
  end
  return nil
end

-- The floor of a design built for a space platform, as the game will want it: platform foundation under every part (and the stand-in for the
-- hub), and where a part's rules want floor; none where a part needs open space (an asteroid collector's 4 tiles in front of it, a thruster's
-- 88 behind it: the rules each building has, see TileBuildabilityRule). A hole in the floor is filled (except where open space is wanted), and
-- a piece of floor apart from the rest is joined to it by the shortest way: foundation is only laid against foundation, and a design with a gap
-- could not be built. Adds the tiles to the definition. Returns the places where a part wants open space and another part or the floor is
-- there: { needs, x, y, with }.
function lab.platform_floor(definition)
  local floor, empty, holder = {}, {}, {}
  local function key(x, y)
    return x .. "," .. y
  end
  local function parse(spot)
    local x, y = spot:match("^(-?%d+),(-?%d+)$")
    return tonumber(x), tonumber(y)
  end
  local function place(name, cx, cy, direction)
    local tiles = lab.platform_tiles(name, cx, cy, direction)
    if not tiles then
      return
    end
    for spot in pairs(tiles.body) do
      holder[spot] = holder[spot] or name
    end
    for spot in pairs(tiles.floor) do
      floor[spot] = true
    end
    for spot in pairs(tiles.empty) do
      empty[spot] = empty[spot] or name
    end
  end
  for _, element in pairs(definition.elements or {}) do
    place(element.name, element.position.x, element.position.y, element.direction or 0)
  end
  local hub_key
  for _, part in ipairs(definition.tests or {}) do
    if part.name == "lb-platform-hub" and type(part.x) == "number" then
      place("space-platform-hub", part.x, part.y, defines.direction.north)
      hub_key = key(math.floor(part.x), math.floor(part.y))
    end
  end
  -- (where open space is wanted and something stands or floor is wanted: the design cannot be built as it is)
  local clashes = {}
  for spot, needs in pairs(empty) do
    if floor[spot] or (holder[spot] and holder[spot] ~= needs) then
      local x, y = parse(spot)
      clashes[#clashes + 1] = { needs = { "entity-name." .. needs }, x = x, y = y,
        with = holder[spot] and { "entity-name." .. holder[spot] } or { "lb.platform-floor" } }
    end
  end
  table.sort(clashes, function(a, b)
    if a.x ~= b.x then return a.x < b.x end
    return a.y < b.y
  end)
  if not next(floor) then
    return clashes
  end
  local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
  for spot in pairs(floor) do
    local x, y = parse(spot)
    left, right, top, bottom = math.min(left, x), math.max(right, x), math.min(top, y), math.max(bottom, y)
  end
  left, top, right, bottom = left - 1, top - 1, right + 1, bottom + 1
  local NEIGHBOURS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }
  -- Holes: what cannot be reached from outside without crossing floor (open space that a part wants stays open).
  local outside, queue = {}, {}
  for x = left, right do
    queue[#queue + 1] = { x, top }
    queue[#queue + 1] = { x, bottom }
  end
  for y = top, bottom do
    queue[#queue + 1] = { left, y }
    queue[#queue + 1] = { right, y }
  end
  local head = 1
  while queue[head] do
    local x, y = queue[head][1], queue[head][2]
    head = head + 1
    local spot = key(x, y)
    if x >= left and x <= right and y >= top and y <= bottom and not outside[spot] and not floor[spot] then
      outside[spot] = true
      for _, d in ipairs(NEIGHBOURS) do
        queue[#queue + 1] = { x + d[1], y + d[2] }
      end
    end
  end
  for x = left, right do
    for y = top, bottom do
      local spot = key(x, y)
      if not floor[spot] and not outside[spot] and not empty[spot] then
        floor[spot] = true
      end
    end
  end
  -- Pieces apart: each joined to the one with the hub (or the largest) by the shortest way that keeps clear of the open space parts want.
  local function piece_of(start)
    local piece, list = { [start] = true }, { start }
    local index = 1
    while list[index] do
      local x, y = parse(list[index])
      index = index + 1
      for _, d in ipairs(NEIGHBOURS) do
        local next_spot = key(x + d[1], y + d[2])
        if floor[next_spot] and not piece[next_spot] then
          piece[next_spot] = true
          list[#list + 1] = next_spot
        end
      end
    end
    return piece, #list
  end
  for _ = 1, 50 do
    local pieces, seen, spots = {}, {}, {}
    for spot in pairs(floor) do
      spots[#spots + 1] = spot
    end
    table.sort(spots)
    for _, spot in ipairs(spots) do
      if not seen[spot] then
        local piece, size = piece_of(spot)
        for member in pairs(piece) do
          seen[member] = true
        end
        pieces[#pieces + 1] = { tiles = piece, size = size }
      end
    end
    if #pieces <= 1 then
      break
    end
    local main = pieces[1]
    for _, piece in ipairs(pieces) do
      if hub_key and piece.tiles[hub_key] then
        main = piece
        break
      elseif piece.size > main.size then
        main = piece
      end
    end
    local other = pieces[1] == main and pieces[2] or pieces[1]
    -- (the shortest way from the other piece to the main one, over tiles that may be floored)
    local from, came, frontier = {}, {}, {}
    for spot in pairs(other.tiles) do
      from[spot] = true
      frontier[#frontier + 1] = spot
    end
    table.sort(frontier)
    local reached
    local index = 1
    while frontier[index] and not reached do
      local spot = frontier[index]
      index = index + 1
      local x, y = parse(spot)
      for _, d in ipairs(NEIGHBOURS) do
        local nx, ny = x + d[1], y + d[2]
        local next_spot = key(nx, ny)
        if not from[next_spot] and not empty[next_spot] and nx >= left - 8 and nx <= right + 8 and ny >= top - 8 and ny <= bottom + 8 then
          from[next_spot], came[next_spot] = true, spot
          if main.tiles[next_spot] then
            reached = next_spot
            break
          end
          frontier[#frontier + 1] = next_spot
        end
      end
    end
    if not reached then
      break
    end
    local step = came[reached]
    while step and not other.tiles[step] do
      floor[step] = true
      step = came[step]
    end
  end
  local have = {}
  for _, tile in ipairs(definition.tiles or {}) do
    have[key(tile.x, tile.y)] = true
  end
  definition.tiles = definition.tiles or {}
  local added = {}
  for spot in pairs(floor) do
    if not have[spot] then
      added[#added + 1] = spot
    end
  end
  table.sort(added)
  for _, spot in ipairs(added) do
    local x, y = parse(spot)
    definition.tiles[#definition.tiles + 1] = { name = "space-platform-foundation", x = x, y = y }
  end
  return clashes
end

local function stage_extras(player, ctx)
  local open = state_root().open[player.index]
  local lab_surface = surface()
  local definition = ctx.definition
  local stage = perf.stages("saving, extras")
  -- The test parts are kept with the design, apart from its parts.
  definition.tests = test_parts_in(lab_surface, open.origin)
  stage("tests")
  -- (and how its requester chests are filled in the editing area, where that is not the usual: see supply.requester_fill)
  local fills = {}
  for _, chest in ipairs(lab_surface.find_entities_filtered({ area = shared.area_at(open.origin), type = "logistic-container" })) do
    if shared.supply.is_requester(chest) then
      local fill, skip = shared.supply.requester_fill(chest)
      if not fill or next(skip) then
        fills[#fills + 1] = { x = chest.position.x - open.origin.x, y = chest.position.y - open.origin.y, fill = fill, skip = next(skip) and skip or nil }
      end
    end
  end
  table.sort(fills, function(a, b)
    if a.x ~= b.x then
      return a.x < b.x
    end
    return a.y < b.y
  end)
  definition.requester_fills = #fills > 0 and fills or nil
  stage("requester chests")
  -- (only the tiles inside the outline, by the test the parts are kept by (see stage_match): the search covers the whole band, and concrete laid
  -- outside the outline was saved with the design when the parts there were not)
  definition.tiles = {}
  for _, tile in ipairs(tiles_in(lab_surface, ctx.area, open.origin)) do
    if inside_outline({ x = tile.x + 0.5, y = tile.y + 0.5 }, size_at(open.origin), shared.lead_at(open.origin)) then
      definition.tiles[#definition.tiles + 1] = tile
    end
  end
  -- (and the trains standing in it: placed, moved or taken away in the editing area, they were never saved - the design kept the trains it was
  -- made with, and the editing area even asked about them as an unsaved change)
  stage("tiles")
  definition.trains = world.capture_trains(lab_surface, player.force, ctx.area, open.origin)
  stage("trains")
  if #definition.trains == 0 then
    definition.trains = nil
  end
  -- A design built for a space platform stands on platform foundation (see lab.platform_floor): so it can be built on a platform as it is.
  if open.meta and open.meta.surface == "space-platform" and prototypes.tile["space-platform-foundation"] then
    local clashes = lab.platform_floor(definition)
    -- (for tests: what the last save found)
    storage.lb.platform_clashes = clashes
    for index, clash in ipairs(clashes) do
      if index > 3 then
        player.print({ "", { "lb.prefix" }, " ", { "lb.platform-clash-more", #clashes - 3 } }, { color = { r = 0.98, g = 0.66, b = 0.22 } })
        break
      end
      player.print({ "", { "lb.prefix" }, " ", { "lb.platform-clash", clash.needs, clash.x, clash.y, clash.with } }, { color = { r = 0.98, g = 0.66, b = 0.22 } })
    end
  end
  return true
end

local function stage_check(player, ctx)
  local definition = ctx.definition
  -- Validate before anything is written: an invalid design is refused, and the lab stays
  -- open so the player can fix it.
  local candidate = looked_at()
  candidate[definition.id] = definition
  local problems = model.validate(candidate, definition.id)
  if #problems > 0 then
    return finish(ctx, { problems = problems })
  end

  -- A change must not make parts of the designs that contain this one lie on top of each other unnoticed: they
  -- would be rebuilt there blindly. The player is told, and may save anyway.
  if not ctx.force_overlaps then
    local current = looked_at()
    local hits = {}
    for container_id in pairs(candidate) do
      if container_id ~= definition.id and sync.depends_on(candidate, container_id, definition.id) then
        local added = overlap_count(candidate, container_id) - overlap_count(current, container_id)
        if added > 0 then
          hits[#hits + 1] = { name = candidate[container_id].name, count = added }
        end
      end
    end
    if #hits > 0 then
      table.sort(hits, function(a, b)
        return a.name < b.name
      end)
      return finish(ctx, { overlaps = hits })
    end
  end

  -- A design that contains this one must still open afterwards, so its new layout is checked too.
  for container_id in pairs(candidate) do
    if container_id ~= definition.id and sync.depends_on(candidate, container_id, definition.id)
      and beyond_outline(container_id, candidate) then
      return finish(ctx, { problems = { "container would not fit" } })
    end
  end
  return true
end

local function stage_write(player, ctx)
  -- (what it was is kept as a version of it: see runtime/library/versions.lua)
  library.write(ctx.definition, player.valid and player.index > 0 and player.index or true)
  -- (options of choice parameters renamed in this edit: renamed in the placements' choices too, see lab.apply_option_renames)
  local open = state_root().open[player.index]
  if open and open.option_renames then
    local ok, err = pcall(lab.apply_option_renames, ctx.definition.id, open.option_renames)
    if not ok then
      log("living-blueprints: renaming options in placements failed: " .. tostring(err))
    end
    open.option_renames = nil
  end
  -- (written: a new design is kept from now on, even when the steps after this one are dropped; it used to be counted as unsaved until the
  -- last step, so a save dropped in between - the player gone after a server restart - let the minute check delete what was just written)
  if storage.lb.fresh_designs then
    storage.lb.fresh_designs[ctx.definition.id] = nil
  end
  -- (a shared design may not be made of a private one: what was put in it is shared with it)
  if sharing.is_shared(ctx.definition.id) then
    sharing.share(ctx.definition.id)
  end
  return true
end

-- Empties the editing area, a few thousand parts a step (what clear_area does at once).
local function stage_clear(player, ctx, budget)
  local open = state_root().open[player.index]
  -- Others in the edit keep the area: it is built again from the stored design when this player has left (see stage_close).
  if shared.others_in(state_root(), player.index, open) then
    return true
  end
  local lab_surface = surface()
  if not ctx.doomed then
    ctx.doomed = {}
    -- (not the hidden ground under the floor, see supply.FLOOR_ORE)
    for _, entity in pairs(lab_surface.find_entities_filtered({ area = ctx.area, name = "lb-floor-ore", invert = true })) do
      ctx.doomed[#ctx.doomed + 1] = entity
    end
    ctx.index = 1
  end
  local last = math.min(#ctx.doomed, ctx.index + budget - 1)
  for number = ctx.index, last do
    local entity = ctx.doomed[number]
    if entity.valid and entity.type ~= "character" then
      shared.supply.destroy_part(entity)
    end
  end
  ctx.index = last + 1
  if ctx.index > #ctx.doomed then
    ctx.doomed = nil
    -- (what is left: the tiles laid there, and anything built meanwhile)
    clear_area(lab_surface, open.origin)
    return true
  end
  return false
end

local function stage_close(player, ctx)
  local root = state_root()
  local open = root.open[player.index]
  -- Others in the edit stay in it: this player goes up (their way back), and the working copy of the others is built again from the design that was
  -- just stored.
  local stay = {}
  for index, other in pairs(root.open) do
    if index ~= player.index and other == open then
      stay[#stay + 1] = index
    end
  end
  table.sort(stay)
  local stage = perf.stages("saving, closing")
  close_session(root, player.index)
  return_player(player, open)
  stage("session")
  if storage.lb.fresh_designs then
    storage.lb.fresh_designs[ctx.definition.id] = nil -- (saved: it is kept from now on)
  end
  -- (what the design takes and makes, as the figures of this edit had it: shown on the map, see map.show_info)
  if open.flow_summary then
    storage.lb.summaries = storage.lb.summaries or {}
    storage.lb.summaries[ctx.definition.id] = open.flow_summary
    library.refresh_auto(ctx.definition.id)
  end
  stage("name")
  -- (the placements of a design placed many times follow over the next ticks, see sync.definition_changed)
  local summary = sync.definition_changed(ctx.definition.id, SYNC_BUDGET)
  stage("placements")
  summary.ignored_child_entities = ctx.ignored_child_entities
  summary.released_bindings = ctx.released
  if #stay > 0 then
    local rebuilt = lab.rebuild_session(open, stay)
    summary.stayed = rebuilt and stay or nil
    summary.dropped = (not rebuilt) and stay or nil
  end
  -- The edits of designs that contain this one show its parts as they were: they are drawn again.
  lab.refresh_containers(ctx.definition.id)
  stage("containers")
  return finish(ctx, summary)
end

local COMMIT_STAGES = { stage_prepare, stage_capture, stage_match, stage_extras, stage_check, stage_write, stage_clear, stage_close }
-- (what the bar says of each step: the locale's stage-* texts)
local COMMIT_NAMES = { { "lb.stage-reading" }, { "lb.stage-reading-parts" }, { "lb.stage-matching" }, { "lb.stage-reading-extras" },
  { "lb.stage-checking" }, { "lb.stage-storing" }, { "lb.stage-clearing" }, { "lb.stage-updating" } }

-- Checks that the open design can be saved; nil and the reason, or the job to go on with.
function lab.commit_begin(player, force_overlaps)
  local root = state_root()
  local open = root.open[player.index]
  if not open then
    return nil, { "lb.reason-none-open" }
  end
  root.committing = root.committing or {}
  if root.committing[player.index] then
    return nil, { "lb.reason-save-first" }
  end
  -- Two players of one edit do not save at the same time: the second would capture the area while the first clears it.
  for index, other in pairs(root.committing) do
    if index ~= player.index and other.definition_id == open.definition then
      return nil, { "lb.reason-saving-elsewhere" }
    end
  end
  local ctx = { stage = 1, index = 1, force_overlaps = force_overlaps or false, definition_id = open.definition }
  root.committing[player.index] = ctx
  return ctx
end

-- Does the next piece. Returns whether the commit has ended; then ctx.result is { summary, reason }.
function lab.commit_step(player, ctx, budget)
  local timer = helpers.create_profiler()
  local stage = ctx.stage
  -- (a step that fails ends the save: its record goes, so the player is not told "save first" from then on, and they hear it did not work)
  local ok, done = pcall(COMMIT_STAGES[stage], player, ctx, budget or CLEAR_PER_STEP)
  if not ok then
    log("living-blueprints: saving failed in step " .. stage .. ": " .. tostring(done))
    ctx.result = { reason = { "lb.msg-click-failed" } }
  end
  timer.stop()
  shared.timing({ "", "living-blueprints: saving, step ", stage, ": ", timer })
  if ctx.result then
    state_root().committing[player.index] = nil
    state_root().last_commit_tick = game.tick
    return true
  end
  if done then
    ctx.stage, ctx.index = ctx.stage + 1, 1
  end
  return false
end

function lab.commit_progress(ctx)
  return (ctx.stage - 1) / #COMMIT_STAGES, COMMIT_NAMES[ctx.stage]
end

-- Commits the player's open lab definition and syncs its dependents, all at once.
function lab.commit(player, force_overlaps)
  local ctx, reason = lab.commit_begin(player, force_overlaps)
  if not ctx then
    return nil, reason
  end
  while not lab.commit_step(player, ctx, math.huge) do
  end
  return ctx.result.summary, ctx.result.reason
end

-- Starts saving a few steps at a time (see lab.commit_tick).
function lab.commit_async(player, force_overlaps)
  local ctx, reason = lab.commit_begin(player, force_overlaps)
  if not ctx then
    return false, reason
  end
  ctx.async = true
  return true
end

-- Every tick: a step of each save under way. Returns the ones that ended, { player =, summary =, reason = }.
function lab.commit_tick()
  return jobs.run(state_root().committing, {
    label = "lab.commit_step", title = "lb.saving-on", first = COMMIT_NAMES[1],
    -- (a save of a player who is gone is finished when its design is already written, not dropped half way: see lab.commit_abort)
    abort = function(index) lab.commit_abort(index) end,
    step = function(player, ctx)
      return lab.commit_step(player, ctx, per_step()) and { summary = ctx.result.summary, reason = ctx.result.reason } or nil
    end,
    progress = lab.commit_progress,
  })
end

-- A fresh element id (for designs made from outside the editing area, such as an import).
function lab.new_element_id()
  return next_element_id()
end

-- Creates a definition from an area of the world the player chooses.
-- `keep`, when given, is asked about each captured entry and drops those it answers false for.
-- `finish`, when given, is called with the definition before it is written.
function lab.capture(surface_ref, force, definition_id, name, area, keep, finish)
  local origin = { x = math.floor(area.left_top.x), y = math.floor(area.left_top.y) }
  local elements = {}
  local stage = perf.stages("making a design of an area")
  local captured, ids = world.capture(surface_ref, force, area), {}
  local element_tags = {}
  stage("reading the parts")
  for _, entry in ipairs(captured) do
    if keep and not keep(entry) then
      goto skip
    end
    local local_state = entry.state
    local_state.position = { x = local_state.position.x - origin.x, y = local_state.position.y - origin.y }
    ids[entry] = next_element_id()
    elements[ids[entry]] = local_state
    -- (other mods' tags, kept beside the part: see state.foreign_tags)
    element_tags[ids[entry]] = entry.foreign
    ::skip::
  end
  library.create(definition_id, name)
  local definition = library.read(definition_id)
  stage("ids and library")
  definition.wires = world.wires_between(captured, function(entry)
    return ids[entry]
  end)
  stage("wires")
  definition.elements = elements
  definition.element_tags = next(element_tags) and element_tags or nil
  definition.tiles = tiles_in(surface_ref, area, origin)
  stage("tiles")
  definition.trains = world.capture_trains(surface_ref, force, area, origin)
  stage("trains")
  if finish then
    finish(definition)
  end
  library.write(definition)
  stage("write")
  return definition
end

-- Brings back an earlier version of the design the player is editing (see runtime/library/versions.lua): it is stored as the design, as a save
-- stores it (what the design was until now becomes a version in its turn, so this too can be taken back), its placements follow, and the edit is
-- built again from it, the player standing where they were. What the edit had that was not saved is gone. The design keeps its name, icons and
-- folder. Not while another player is in the edit, nor while it is being saved or opened. Returns true, or nil and the reason.
function lab.restore_version(player, index)
  local root = state_root()
  local open = root.open[player.index]
  local definition_id = open and open.definition
  if not definition_id then
    return nil, { "lb.versions-not-editing" }
  end
  if lab.others_present(player) then
    return nil, { "lb.reason-someone-else" }
  end
  if (root.committing and root.committing[player.index]) or (root.opening and root.opening[player.index]) then
    return nil, { "lb.reason-save-first" }
  end
  local version = library.version(definition_id, index)
  local current = library.peek(definition_id)
  if not (version and current) then
    return nil, { "lb.versions-gone" }
  end
  local candidate = {}
  for key, value in pairs(version) do
    if not library.versions.META[key] then
      candidate[key] = value
    end
  end
  for key in pairs(library.versions.META) do
    candidate[key] = current[key]
  end
  candidate.version = (current.version or 1) + 1
  -- (not when a design inside it is gone since, or one that would hold itself; and a design that holds this one must still open)
  local all = looked_at()
  all[definition_id] = candidate
  if #model.validate(all, definition_id) > 0 then
    return nil, { "lb.versions-broken" }
  end
  for container_id in pairs(all) do
    if container_id ~= definition_id and sync.depends_on(all, container_id, definition_id) and beyond_outline(container_id, all) then
      return nil, { "lb.versions-broken" }
    end
  end
  library.write(candidate, player.index)
  if sharing.is_shared(definition_id) then
    sharing.share(definition_id)
  end
  sync.definition_changed(definition_id, SYNC_BUDGET)
  library.refresh_auto(definition_id)
  if not lab.rebuild_session(open, { player.index }) then
    return nil, { "lb.versions-reopen-failed" }
  end
  lab.refresh_containers(definition_id)
  return true
end

-- Drops a save that is under way (the player left). A save whose design is stored already is finished first (the area is emptied, the placements
-- follow): the others in the edit would be left in a half-emptied area otherwise. Returns the players the save ended the edit for, if it came to that.
function lab.commit_abort(player_index)
  local root = state_root()
  local ctx = root.committing and root.committing[player_index]
  if not ctx then
    return nil
  end
  local player = game.get_player(player_index)
  local ended
  if ctx.stage >= 7 and player and player.valid then
    local ok, err = pcall(function()
      while not lab.commit_step(player, ctx, math.huge) do
      end
    end)
    if not ok then
      log("living-blueprints: finishing a save of a player who left failed: " .. tostring(err))
    end
    ended = ctx.result and (ctx.result.summary or {}) or nil
  end
  root.committing[player_index] = nil
  return ended
end
