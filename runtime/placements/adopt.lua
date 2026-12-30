-- A blueprint that is not one of our designs becomes one when a player places it: its parts are
-- gathered while the build events arrive, then made into a design with this placement as its first.
local library = require("runtime.library.library")
local instances = require("runtime.placements.instances")
local lab = require("runtime.lab")
local world = require("runtime.placements.world")
local canonical = require("core.canonical")
local sharing = require("runtime.library.sharing")
local copies = require("runtime.placements.copies")
local map = require("runtime.placements.map")
local params = require("core.params")
local expand = require("core.expand")
local plain_params = require("core.plain_params")
local plain_blueprint = require("runtime.library.plain_blueprint")

local adopt = {}

-- Events of one placement arrive within a few ticks of each other.
local SETTLE_TICKS = 4

local function pending()
  storage.lb.adopt = storage.lb.adopt or {}
  return storage.lb.adopt
end

local function enabled(player)
  local setting = settings.get_player_settings(player)["lb-adopt-blueprints"]
  return setting == nil or setting.value
end

-- Called when the player starts a build (the pre-build event, which comes from real input). The
-- held item tells whether it is a blueprint that is not one of ours; the buildings that follow in
-- the same moment are gathered into the group.
function adopt.begin(event)
  local player = event.player_index and game.get_player(event.player_index)
  if not (player and player.valid) then
    return
  end
  -- (the blueprint's parts are not read here: pasting one of five thousand parts read them all, at every paste of a drag; its count and the tags
  -- of its parts are asked one by one, and only when it may be adopted)
  local holder, count, label = lab.held_holder(player)
  -- How many parts the blueprint in the hand has, for the buildings that follow: a copy of one part
  -- of a design is not a new placement. (The build events of ghosts do not carry the blueprint.)
  storage.lb.held = storage.lb.held or {}
  storage.lb.held[event.player_index] = holder and { tick = game.tick, count = count } or nil
  -- Copy and paste (Ctrl+C, Ctrl+V) puts a temporary blueprint in the hand: loose buildings being
  -- moved around, not a blueprint someone chose to place, so it never becomes a design.
  local copied = false
  pcall(function()
    copied = player.cursor_stack_temporary == true
  end)
  local in_lab = player.surface.name == lab.surface_name()
  -- The whole blueprint of one design (the mod's, which it puts in the hand as a temporary one), pasted outside the editing area: looked at again
  -- once the paste settled, see adopt.relink.
  if holder and count >= 2 and not in_lab then
    pcall(function()
      local design = holder.get_blueprint_entity_tag(1, "lb_def")
      if design and holder.get_blueprint_entity_tag(1, "lb_total") == count and library.peek(design) then
        storage.lb.relink = storage.lb.relink or {}
        local list = storage.lb.relink
        -- (a drag pastes many times: only the first few of a moment are kept)
        if #list < 32 then
          list[#list + 1] = { design = design, tick = game.tick, surface_index = player.surface.index, force = player.force.name,
            position = { x = event.position.x, y = event.position.y }, player_index = player.index }
        end
      end
    end)
  end
  if copied then
    return
  end
  -- In the editing area a plain blueprint always nests: it becomes a design inside the open one.
  if not in_lab and not enabled(player) then
    return
  end
  if in_lab and not lab.open_for(player) then
    return
  end
  if not holder or count < 2 then
    return
  end
  -- A blueprint with any of our own tags is already a design, or a part of one. (Each part's tags asked alone: the parts are not read whole.)
  local ok_tags, ours = pcall(function()
    for index = 1, count do
      local design = holder.get_blueprint_entity_tag(index, "lb_def")
      if design ~= nil then
        local tags = { lb_def = design, lb_el = holder.get_blueprint_entity_tag(index, "lb_el"),
          lb_save = holder.get_blueprint_entity_tag(index, "lb_save"), lb_uuid = holder.get_blueprint_entity_tag(index, "lb_uuid") }
        if lab.tags_known(tags) then
          return true
        end
      end
    end
    return false
  end)
  if ok_tags and ours then
    return
  end
  -- (tags that could not be asked one by one: the parts are read whole, as before, rather than taking a design's blueprint for a new one)
  if not ok_tags then
    local entities = lab.held_blueprint(player)
    for _, entity in pairs(entities or {}) do
      if entity.tags and entity.tags.lb_def and lab.tags_known(entity.tags) then
        return
      end
    end
  end
  -- (and its grid: the design made of it snaps as the blueprint did)
  local snap = nil
  pcall(function()
    local grid = holder.blueprint_snap_to_grid
    if grid and grid.x > 0 and grid.y > 0 then
      snap = { x = grid.x, y = grid.y, absolute = holder.blueprint_absolute_snapping and true or false }
    end
  end)
  pending()[event.player_index] = { tick = game.tick, surface_index = player.surface.index,
    force = player.force.name, label = label, parts = {}, lab = in_lab or nil, snap = snap, count = count,
    position = event.position and { x = event.position.x, y = event.position.y } or nil }
  -- The game's own parameters: the hand still holds the blueprint with its stand-ins here, while what is built has what the player chose.
  local parameters = plain_blueprint.parameters(holder)
  if parameters then
    local group = pending()[event.player_index]
    group.parameters, group.entities = parameters, holder.get_blueprint_entities()
    group.turns = math.floor((event.direction or 0) / 4)
    group.flip_x, group.flip_y = event.flip_horizontal or nil, event.flip_vertical or nil
  end
end

-- How many parts the blueprint the player is building from has, when a build is going on.
function adopt.held_count(player_index, tick)
  local held = storage.lb.held and storage.lb.held[player_index]
  if held and tick - held.tick <= SETTLE_TICKS then
    return held.count
  end
  return nil
end

-- Called for every building the player places; those that belong to a started group are gathered.
function adopt.note(event)
  local entity = event.entity
  local group = event.player_index and pending()[event.player_index]
  if not (group and entity and entity.valid and event.tick - group.tick <= SETTLE_TICKS) then
    return
  end
  local name = entity.type == "entity-ghost" and entity.ghost_name or entity.name
  group.parts[#group.parts + 1] = { entity = entity, name = name, position = { x = entity.position.x, y = entity.position.y } }
end

-- A part that belongs to the group being gathered although it was made a little later than the rest (the drills of a pasted blueprint, which are
-- made once the game has placed the other parts). The group is still waiting for the next sweep.
function adopt.join(player_index, entity)
  local group = player_index and pending()[player_index]
  if not (group and entity and entity.valid) then
    return
  end
  local name = entity.type == "entity-ghost" and entity.ghost_name or entity.name
  group.parts[#group.parts + 1] = { entity = entity, name = name, position = { x = entity.position.x, y = entity.position.y } }
end

local function box_of(parts)
  local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
  local kept = {}
  for _, part in ipairs(parts) do
    if part.entity.valid then
      local box = part.entity.selection_box
      left, top = math.min(left, box.left_top.x), math.min(top, box.left_top.y)
      right, bottom = math.max(right, box.right_bottom.x), math.max(bottom, box.right_bottom.y)
      kept[#kept + 1] = part
    end
  end
  if left == math.huge then
    return nil
  end
  return { left_top = { x = math.floor(left), y = math.floor(top) },
           right_bottom = { x = math.ceil(right), y = math.ceil(bottom) } }, kept
end

-- The parts selected in the editing area become a design of their own, which the open design then contains: the
-- way to split a design that has grown into smaller ones. Returns {key, name} for the message to show.
function adopt.extract_in_lab(player, area)
  local open_id = lab.open_for(player)
  if not open_id then
    return { key = nil }
  end
  local lab_surface = player.surface
  local parts = {}
  for _, entry in ipairs(world.capture(lab_surface, player.force, area, true)) do
    if entry.world and entry.world.valid and not lab.is_test_part(entry.state.name) then
      parts[#parts + 1] = { entity = entry.world }
    end
  end
  if #parts == 0 then
    return { key = "msg-extract-empty" }
  end
  local id = library.next_id()
  local name = library.unused_name("Blueprint")
  lab.capture(lab_surface, player.force, id, name, area, function(entry)
    return entry.world and entry.world.valid and not lab.is_test_part(entry.state.name)
  end)
  name = library.name_new(id) or name
  sharing.claim(id, player)
  if not adopt.nest_in_lab(player, id, name, area, parts) then
    library.remove(id)
    return { key = "msg-extract-failed" }
  end
  return { key = "msg-extracted", name = name }
end

-- A blueprint pasted into the editing area: its buildings are replaced by the new design's plan, which
-- is added as a child of the open design when it is saved. `values`: what it is given for its parameters.
function adopt.nest_in_lab(player, id, name, area, parts, values)
  local parent = lab.open_for(player)
  if not parent then
    return false
  end
  local origin = lab.origin_of(parent)
  local anchor = { x = math.floor(area.left_top.x), y = math.floor(area.left_top.y) }
  if not lab.add_pending_link(player, id, anchor.x - origin.x, anchor.y - origin.y, 0, nil, values) then
    return false
  end
  for _, part in ipairs(parts) do
    if part.entity.valid then
      part.entity.destroy()
    end
  end
  -- The child is drawn as its plan, the way a design's own blueprint would be placed.
  local pending = lab.pending_links(player)
  lab.draw_child_plan(player, id, anchor, 0, "p:" .. pending[#pending].id, values)
  -- (undoing the paste takes it away again, see lab.tag_undo)
  lab.tag_undo(player, pending[#pending].id)
  pcall(function()
    player.create_local_flying_text({ text = { "lb.link-added", name }, create_at_cursor = true, time_to_live = 120 })
  end)
  return true
end

-- What a design's own parts are, as a sorted list of strings, to tell whether two blueprints are the same.
local function content_key(definition)
  local keys = {}
  for _, element_state in pairs(definition.elements) do
    keys[#keys + 1] = canonical.of(element_state)
  end
  table.sort(keys)
  return table.concat(keys, "|")
end

-- A design that already holds exactly these parts and nothing else, so a blueprint placed again is not
-- made into a second design (Blueprint 2, 3...) but is the same one.
-- (the key of each stored design kept with its version: every paste of a plain blueprint compared it with all of them, writing each one's parts
-- out again. Not saved, and only ever worked out from the stored designs, so a machine that joins later comes to the same keys.)
local stored_keys = {}
local function stored_key(id, definition)
  local kept = stored_keys[id]
  -- (the same version and the very same table of parts: a design written again, by an import say, is a new table)
  if kept and kept.version == definition.version and kept.elements == definition.elements then
    return kept.key
  end
  local key = content_key(definition)
  stored_keys[id] = { version = definition.version, elements = definition.elements, key = key }
  return key
end

local function same_design(definition)
  local wanted = content_key(definition)
  for id, other in pairs(library.peek_all()) do
    if id ~= definition.id and next(other.children or {}) == nil and stored_key(id, other) == wanted then
      return other
    end
  end
  return nil
end

-- The pastes of a design's blueprint (see adopt.begin) that made no placement, once settled: where its buildings stood there already, the game
-- built nothing and no part came as a placement. A copy of it found about the spot is made a placement, as Find copies links one: pasting a
-- blueprint over its own buildings links them again. Returns the placements made.
function adopt.relink(tick)
  local list = storage.lb.relink
  if not (list and #list > 0) then
    return {}
  end
  local made, kept = {}, {}
  for _, paste in ipairs(list) do
    if paste.tick + SETTLE_TICKS > tick then
      kept[#kept + 1] = paste
    else
      local surface = game.surfaces[paste.surface_index]
      local force = game.forces[paste.force]
      -- (a paste that made a placement of its own is not one over the design's buildings: its blueprint turned and put down over the placement it
      -- was taken from would else link the old buildings again, as they were turned before, beside the new placement)
      local made_own = storage.lb.paste_made and paste.player_index and (storage.lb.paste_made[paste.player_index] or -1) >= paste.tick
      if surface and force and library.peek(paste.design) and not made_own then
        local ok, match = pcall(copies.match_at, paste.design, surface, force, paste.position)
        if ok and match and not instances.find(paste.design, match.anchor, match.rotation, paste.surface_index, match.mirror) then
          local instance = copies.link(match, paste.design, paste.force)
          if instance then
            made[#made + 1] = instance
          end
        elseif not ok then
          log("living-blueprints: a pasted blueprint could not be linked to the buildings under it: " .. tostring(match))
        end
      end
    end
  end
  storage.lb.relink = kept
  return made
end

-- Whether every part gathered stands where a part of the same kind of one placement is (as that placement has it): a blueprint pasted again over its
-- placement, which builds only what was in the way the first time. Such parts are the placement's, not a new design.
local function on_placements(surface_index, parts, from)
  local spots = {}
  for _, part in ipairs(parts) do
    spots[part.name .. "@" .. part.entity.position.x .. "," .. part.entity.position.y] = false
  end
  local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
  for _, part in ipairs(parts) do
    local position = part.entity.position
    left, top = math.min(left, position.x), math.min(top, position.y)
    right, bottom = math.max(right, position.x), math.max(bottom, position.y)
  end
  local definitions = library.peek_all()
  for _, instance in pairs(instances.all()) do
    -- (a placement of the design made of this very blueprint, pasted again where it was pasted then: what was in the way the first time, now
    -- built, belongs to that placement too - though the design was made without it)
    local made_from = definitions[instance.definition] and definitions[instance.definition].adopted_from
    if from and from.position and made_from and made_from.offset and instance.surface_index == surface_index and made_from.count == from.count
        and (made_from.label or "") == (from.label or "") and (instance.rotation or 0) == 0 and not instance.mirror
        and math.abs(instance.anchor.x + made_from.offset.x - from.position.x) <= 1
        and math.abs(instance.anchor.y + made_from.offset.y - from.position.y) <= 1 then
      return true
    end
  end
  for _, instance in pairs(instances.all()) do
    if instance.surface_index == surface_index then
      local box_left, box_top, box_right, box_bottom = map.box_for(definitions, instance)
      if box_left and box_left <= right + 1 and left - 1 <= box_right and box_top <= bottom + 1 and top - 1 <= box_bottom then
        for _, element_state in pairs(instance.base or {}) do
          local key = element_state.name .. "@" .. element_state.position.x .. "," .. element_state.position.y
          if spots[key] == false then
            spots[key] = true
          end
        end
      end
    end
  end
  for _, found in pairs(spots) do
    if not found then
      return false
    end
  end
  return true
end

-- The game's parameters of the blueprint a group was built from, made the design's own (see core/plain_params.lua), with the values the player
-- chose as they stand in what was built. Returns the names of those that are not worked out as in the game.
local function take_parameters(group, definition)
  local states = plain_blueprint.states(group.entities or {})
  local translated = plain_blueprint.translate(group.parameters, states)
  if not translated then
    return nil
  end
  local match = plain_params.match(states, definition.elements, group.turns, group.flip_x, group.flip_y)
  local bindings, built = {}, {}
  for index, binding in pairs(translated.bindings) do
    local element_id = match[index]
    if element_id then
      bindings[element_id] = binding
      built[index] = definition.elements[element_id]
    end
  end
  plain_params.settle(translated, built)
  definition.params, definition.param_counter = translated.params, #translated.params
  definition.bindings = next(bindings) and bindings or nil
  return translated.notes
end

-- The design made of the same plain blueprint before, and the values it needs to be what was built now (none where they are its defaults): the
-- blueprint placed again with other choices is another placement of it. Nil when there is none, or when it was changed since.
local function same_plain(definition, signature)
  local wanted
  for id, other in pairs(library.peek_all()) do
    if id ~= definition.id and other.adopted_from and other.adopted_from.parameters == signature and next(other.children or {}) == nil then
      local chosen = {}
      for _, param in ipairs(definition.params) do
        chosen[param.id] = param.default
      end
      local values = params.sanitize(other, chosen, library.peek_all())
      local ok, parts = pcall(expand.local_elements, library.peek_all(), id, values)
      wanted = wanted or content_key(definition)
      if ok and content_key({ elements = parts }) == wanted then
        return other, next(values) and values or nil
      end
    end
  end
  return nil
end

-- Makes designs of the placements that have settled. Returns how many were made.
function adopt.resolve(tick)
  local made = 0
  for player_index, group in pairs(pending()) do
    if group.tick + SETTLE_TICKS <= tick then
      pending()[player_index] = nil
      local surface = game.surfaces[group.surface_index]
      -- A ghost built for real in the editing area is another entity by now: found again by its spot.
      for _, part in ipairs(group.parts) do
        if not part.entity.valid and surface then
          part.entity = surface.find_entities_filtered({ position = part.position, radius = 0.1, limit = 1, type = "resource", invert = true })[1] or part.entity
        end
      end
      -- (pasted into the editing area, the blueprint's test parts, a supply or the power interface, stay the open design's test parts where they
      -- landed: they are no part of the design made of it, which is built in the game too)
      local group_parts = group.parts
      if group.lab then
        group_parts = {}
        for _, part in ipairs(group.parts) do
          local part_name = part.entity.valid and (part.entity.type == "entity-ghost" and part.entity.ghost_name or part.entity.name) or part.name
          if not lab.is_test_part(part_name) then
            group_parts[#group_parts + 1] = part
          end
        end
      end
      local area, parts = box_of(group_parts)
      -- (pasted again over a placement of it, outside the editing area: what it built is that placement's, made no design of its own - pasting a
      -- solar field again with obstacles in the way the first time made a small design of the few panels that were left over)
      if surface and area and not group.lab and on_placements(group.surface_index, parts, { count = group.count, label = group.label, position = group.position }) then
        area = nil
      end
      if surface and area and #parts >= 2 and area.right_bottom.x - area.left_top.x <= 300
        and area.right_bottom.y - area.left_top.y <= 300 then
        local wanted = {}
        for _, part in ipairs(parts) do
          wanted[part.name .. "@" .. part.entity.position.x .. "," .. part.entity.position.y] = true
        end
        local id = library.next_id()
        local name = library.unused_name(group.label ~= nil and group.label ~= "" and group.label or "Blueprint")
        local notes
        local definition = lab.capture(surface, game.forces[group.force], id, name, area, function(entry)
          local found = entry.world
          if not (found and found.valid) then
            return false
          end
          local found_name = found.type == "entity-ghost" and found.ghost_name or found.name
          return wanted[found_name .. "@" .. found.position.x .. "," .. found.position.y]
        end, group.parameters and function(captured)
          notes = take_parameters(group, captured)
        end)
        local player = game.get_player(player_index)
        sharing.claim(id, player)
        -- The grid the blueprint snapped to is the design's: a plain blueprint with snapping made a design without it. In absolute snapping the
        -- design's origin lies where the placement's corner landed in a cell of the grid (the game put it there).
        -- (the blueprint it was made of, by its name and size: pasted again over its placement, it makes no second design, see on_placements)
        if group.count and not group.lab then
          -- (and where it was pasted, from the placement's corner)
          definition.adopted_from = { count = group.count, label = group.label, offset = group.position
            and { x = group.position.x - area.left_top.x, y = group.position.y - area.left_top.y } or nil }
          library.peek(id).adopted_from = definition.adopted_from
        end
        if group.snap then
          local snap = { x = group.snap.x, y = group.snap.y, absolute = group.snap.absolute }
          if snap.absolute then
            local origin = { x = math.floor(area.left_top.x), y = math.floor(area.left_top.y) }
            snap.rx, snap.ry = origin.x % snap.x, origin.y % snap.y
          end
          definition.snap = snap
          library.set_meta(id, { snap = snap })
        end
        local existing, values
        if notes and next(definition.elements) then
          -- (known by its parameters and their stand-ins, not by what was chosen this time)
          local signature = plain_blueprint.signature(group.parameters, group.count)
          existing, values = same_plain(definition, signature)
          definition.adopted_from = definition.adopted_from or {}
          definition.adopted_from.parameters = signature
          library.peek(id).adopted_from = definition.adopted_from
        elseif next(definition.elements) then
          existing = same_design(definition)
        end
        if not existing and next(definition.elements) then
          -- (an unlabelled blueprint: named after what it makes, as an area made a blueprint is)
          name = library.name_new(id) or name
        end
        if existing then
          -- The blueprint is a design we already have: the one made just now is dropped, the old one is used.
          library.remove(id)
          id, name = existing.id, existing.name
          definition = existing
        end
        if next(definition.elements) and group.lab then
          made = made + 1
          if not (player and adopt.nest_in_lab(player, id, name, area, parts, values)) and not existing then
            library.remove(id)
          end
        elseif next(definition.elements) then
          local origin = { x = area.left_top.x, y = area.left_top.y }
          instances.register(library.read_all(), id, surface, group.force, origin, 0, nil, values).seen = true
          made = made + 1
          if player then
            -- (the first time for a player: what happened, and how to turn it off, in a window; see gui.explain_adopted)
            storage.lb.adopt_explained = storage.lb.adopt_explained or {}
            if not storage.lb.adopt_explained[player.index] then
              storage.lb.adopt_explained[player.index] = true
              storage.lb.adopt_explain = storage.lb.adopt_explain or {}
              storage.lb.adopt_explain[player.index] = name
            else
              pcall(function()
                player.create_local_flying_text({ text = { "lb.msg-adopted", name }, position = { x = (area.left_top.x + area.right_bottom.x) / 2,
                  y = area.left_top.y }, time_to_live = 180 })
              end)
            end
          end
        else
          library.remove(id)
        end
        if not existing then
          plain_blueprint.tell(player, name, notes)
        end
      end
    end
  end
  return made
end

return adopt
