-- Finds buildings in the world that look like copies of a design but are not placements of it: built from a plain blueprint, by hand, or before
-- the design existed. The player starts a search from the editor (gui/copies.lua) and then chooses which of the copies found become placements.
--
-- How: a search done a little each tick, a few milliseconds' worth (see BUDGET), in stages:
-- - shapes: the design worked out in each of its 8 orientations (4 turns, each also flipped) at position 0,0, one a tick: a copy anywhere is the
--   same shape moved.
-- - anchors: of the design's weightier kinds of part, those the force has fewest of (the game's own count), up to three, a further one only when
--   it does not give many more places to look at (a kind whose direction counts, an inserter say, costs a quarter: its direction leaves two of
--   the eight orientations). Every building of such a kind is a place the design may stand: the design's anchor part put on it says where
--   the rest would be.
-- - scanning: the map read in cells of 128 tiles, ring by ring out from the middle, until a dozen rings in a row have no generated ground
--   (reading all of a kind at once made the game stop for tens of milliseconds). Each anchor found is checked in every orientation its direction allows.
-- - each place is checked part by part, the weightiest first. A part is found when a building (or a ghost) of the same kind, or of its upgrade
--   group, stands exactly there; its direction and recipe count too. The check stops as soon as the place can no longer reach the score asked for,
--   or when less than half of what was looked at is there: most places are dropped after one or two looks.
-- - settling: copies on buildings that are a placement's already are dropped, and of copies that overlap only the best is kept.
local expand = require("core.expand")
local library = require("runtime.library.library")
local instances = require("runtime.placements.instances")
local map = require("runtime.placements.map")

local copies = {}

-- How alike a copy must be (by weight of its parts) to be shown.
copies.THRESHOLD = 0.8
local MAX_ANCHOR_KINDS = 3
-- Kinds counted for the choice of anchors, the weightiest.
local MAX_COUNTED_KINDS = 5
local CELL = 128
local MAX_RING = 400
-- Rings in a row with no generated ground after which a surface is done (an outpost may lie beyond a stretch never explored).
local GAP_RINGS = 12

-- The work of a tick, in microseconds as measured on a large test base (tools/tests/copies_test.py with LB_COPIES_SCALE=1 sets what each stage
-- was reckoned to cost against the time it took): a search at a point about 8, a cell read 60 and 30 for each building it gives, a copy found
-- settled 70.
local BUDGET = 1500
local COST = { look = 8, place = 3, cell = 60, found = 30, chunk = 1, settle = 70, instance = 1 }
-- A further kind of anchor is looked at only when it gives at most this many times the places of the first.
local ANCHOR_SPREAD = 16

-- What a found part earns of its weight: that it is there, that it faces the same way, that it makes the same.
local FOUND, FACING, MAKING = 0.7, 0.15, 0.15

-- What a part weighs, by its kind: the machines make a build what it is, belts and poles are what is moved most often.
local WEIGHT = {
  ["assembling-machine"] = 10, ["furnace"] = 10, ["rocket-silo"] = 10, ["lab"] = 8, ["mining-drill"] = 8, ["beacon"] = 6,
  ["reactor"] = 8, ["boiler"] = 6, ["generator"] = 6, ["fusion-reactor"] = 8, ["fusion-generator"] = 6, ["agricultural-tower"] = 8,
  ["inserter"] = 4, ["splitter"] = 3, ["underground-belt"] = 3, ["loader"] = 3, ["loader-1x1"] = 3, ["lane-splitter"] = 3,
  ["pump"] = 3, ["storage-tank"] = 3, ["container"] = 3, ["logistic-container"] = 3, ["roboport"] = 3,
  ["arithmetic-combinator"] = 2, ["decider-combinator"] = 2, ["constant-combinator"] = 2, ["selector-combinator"] = 2,
  ["transport-belt"] = 1, ["pipe"] = 1, ["pipe-to-ground"] = 1, ["heat-pipe"] = 1, ["lamp"] = 0.5,
  ["electric-pole"] = 0.5, ["wall"] = 0.5, ["gate"] = 0.5,
}

local ORIENTATIONS = {
  { rotation = 0 }, { rotation = 1 }, { rotation = 2 }, { rotation = 3 },
  { rotation = 0, mirror = true }, { rotation = 1, mirror = true }, { rotation = 2, mirror = true }, { rotation = 3, mirror = true },
}
copies.ORIENTATIONS = ORIENTATIONS

local function kind_of(name)
  local prototype = prototypes.entity[name]
  return prototype and prototype.type
end

local function weight_of(name)
  return WEIGHT[kind_of(name) or ""] or 2
end

-- The upgrade group of a kind of building (a fast inserter stands where an inserter was): the same part, upgraded. (Not saved: the prototypes
-- are the same on every machine.)
local groups = {}
local function group_of(name)
  local group = groups[name]
  if group == nil then
    local prototype = prototypes.entity[name]
    group = prototype and prototype.fast_replaceable_group or false
    if group == "" then
      group = false
    end
    groups[name] = group
  end
  return group
end

local function same_part(wanted, found)
  if wanted == found then
    return true
  end
  local group = group_of(wanted)
  return group ~= false and group == group_of(found)
end

-- The other kinds of a part's upgrade group, looked for where the part itself is not.
local others_cache = {}
local function others_of(name)
  local others = others_cache[name]
  if not others then
    others = {}
    local group = group_of(name)
    if group then
      for other in pairs(prototypes.entity) do
        if other ~= name and group_of(other) == group then
          others[#others + 1] = other
        end
      end
      table.sort(others)
    end
    others_cache[name] = others
  end
  return others
end

-- Whether the way a part faces tells copies apart: not for a machine whose recipe has no fluids (its pipes are not used), nor for one without
-- a recipe of its own (a furnace).
local CRAFTERS = { ["assembling-machine"] = true, ["furnace"] = true, ["rocket-silo"] = true }
local function facing_counts(name, recipe)
  if not CRAFTERS[kind_of(name) or ""] then
    return true
  end
  local prototype = recipe and prototypes.recipe[recipe]
  if not prototype then
    return false
  end
  for _, list in ipairs({ prototype.ingredients or {}, prototype.products or {} }) do
    for _, item in ipairs(list) do
      if item.type == "fluid" then
        return true
      end
    end
  end
  return false
end

-- The design's parts in one orientation, at position 0,0, the weightiest first: {id, name, x, y, direction, recipe, weight, facing} each, with
-- the total weight and the box of their positions.
local function shape_of(definition_id, orientation)
  local placed = expand.instance_elements(library.peek_all(), definition_id,
    { position = { x = 0, y = 0 }, rotation = orientation.rotation, mirror = orientation.mirror })
  local ids = {}
  for element_id, element_state in pairs(placed) do
    if prototypes.entity[element_state.name] then
      ids[#ids + 1] = element_id
    end
  end
  table.sort(ids)
  local parts, by_id, total = {}, {}, 0
  local box = { left = math.huge, top = math.huge, right = -math.huge, bottom = -math.huge }
  for _, element_id in ipairs(ids) do
    local element_state = placed[element_id]
    local recipe = element_state.settings and element_state.settings.recipe or nil
    local part = { id = element_id, name = element_state.name, x = element_state.position.x, y = element_state.position.y,
      direction = element_state.direction or 0, recipe = recipe, weight = weight_of(element_state.name),
      facing = facing_counts(element_state.name, recipe) }
    parts[#parts + 1] = part
    by_id[element_id] = part
    total = total + part.weight
    box.left, box.top = math.min(box.left, part.x), math.min(box.top, part.y)
    box.right, box.bottom = math.max(box.right, part.x), math.max(box.bottom, part.y)
  end
  -- (the weightiest first; among equals the one nearest the middle, which a copy cut short at its edge still has)
  local middle_x, middle_y = (box.left + box.right) / 2, (box.top + box.bottom) / 2
  table.sort(parts, function(a, b)
    if a.weight ~= b.weight then
      return a.weight > b.weight
    end
    local da = math.abs(a.x - middle_x) + math.abs(a.y - middle_y)
    local db = math.abs(b.x - middle_x) + math.abs(b.y - middle_y)
    if da ~= db then
      return da < db
    end
    return a.id < b.id
  end)
  return { parts = parts, by_id = by_id, total = total, box = box }
end

function copies.shapes(definition_id)
  local shapes = {}
  for index, orientation in ipairs(ORIENTATIONS) do
    shapes[index] = shape_of(definition_id, orientation)
  end
  return shapes
end

-- The surfaces a search looks at: the force's own, not the mod's (the editing area, help pictures, figures).
local function searched_surfaces(lab_surface)
  local list = {}
  for _, surface in pairs(game.surfaces) do
    if surface.name ~= lab_surface and surface.name:sub(1, 3) ~= "lb-" then
      list[#list + 1] = surface.index
    end
  end
  table.sort(list)
  return list
end

-- The kinds of part worth counting for anchors: the weightiest the design has (belts and poles only when there is nothing else).
local function counted_kinds(shape)
  local seen, kinds = {}, {}
  for _, part in ipairs(shape.parts) do
    if not seen[part.name] then
      seen[part.name] = true
      kinds[#kinds + 1] = { name = part.name, id = part.id, weight = part.weight, facing = part.facing, count = 0 }
    end
  end
  table.sort(kinds, function(a, b)
    if a.weight ~= b.weight then
      return a.weight > b.weight
    end
    return a.name < b.name
  end)
  local kept = {}
  for _, kind in ipairs(kinds) do
    if #kept < MAX_COUNTED_KINDS and (kind.weight >= 2 or #kept < 2) then
      kept[#kept + 1] = kind
    end
  end
  return kept
end

local function records()
  storage.lb.copy_search = storage.lb.copy_search or {}
  return storage.lb.copy_search
end

function copies.records()
  return records()
end

-- Starts a search for copies of a design among the buildings of a force, for a player (its progress shows in the bar, its result in
-- gui.copies_found). Whether there is anything to look for.
function copies.start(player, definition_id, lab_surface, force)
  local first = shape_of(definition_id, ORIENTATIONS[1])
  if #first.parts < 2 then
    return false
  end
  local surfaces = searched_surfaces(lab_surface)
  -- (how many buildings of each kind the force has: the game keeps the count, so asking costs nothing; counting over a surface took tens of
  -- milliseconds on a large map)
  local kinds = counted_kinds(first)
  for _, kind in ipairs(kinds) do
    local ok, count = pcall(force.get_entity_count, kind.name)
    kind.count = ok and count or 0
  end
  records()[player.index] = {
    async = true, definition = definition_id, force = force.name, stage = "shapes", shapes = { first }, kinds = kinds, surfaces = surfaces, surface_index = 1, ring = 0, cells = nil, cell_index = 1, ground = false,
    pending = {}, pending_index = 1, looked = {}, matches = {}, settle_index = 1, places = 0, looks = 0, ticks = 0,
  }
  return true
end

local function aligned(value)
  return math.abs(value - math.floor(value + 0.5)) < 0.01
end

-- What stands at a point as the part wanted there: the building (or ghost) of that kind or of its upgrade group, of the force, standing exactly
-- there. Counts its searches in `counter`.
-- Timers of the parts of a tick's work, kept only while profiling is on (see copies.step): searches at points, the score of what was found, cell
-- reads, the checks of places. (Not saved: they are made and logged within one tick.)
local timers

local function timed(name, fn, ...)
  if not timers then
    return fn(...)
  end
  local clock = timers[name]
  clock.restart()
  local a, b, c = fn(...)
  clock.stop()
  return a, b, c
end

local function exact(entity, force_index, x, y)
  if not (entity and entity.force_index == force_index) then
    return false
  end
  local position = entity.position
  return math.abs(position.x - x) < 0.01 and math.abs(position.y - y) < 0.01
end

-- (one table for every search at a point: the game reads it at once, and a new one each time was most of what a search left for the collector)
local position = { 0, 0 }

local function find_at(surface, force, part, x, y, counter)
  position[1], position[2] = x, y
  local force_index = force.index
  counter.cost = counter.cost + COST.look
  local entity = surface.find_entity(part.name, position)
  if exact(entity, force_index, x, y) then
    return entity
  end
  counter.cost = counter.cost + COST.look
  local ghost = surface.find_entity("entity-ghost", position)
  if exact(ghost, force_index, x, y) and same_part(part.name, ghost.ghost_name) then
    return ghost
  end
  for _, other in ipairs(others_of(part.name)) do
    counter.cost = counter.cost + COST.look
    entity = surface.find_entity(other, position)
    if exact(entity, force_index, x, y) then
      return entity
    end
  end
  return nil
end

-- What a found part earns: it is there, faces the same way (where that counts), makes the same.
local function earned(part, entity)
  local gained = FOUND
  if not part.facing or (entity.direction or 0) == part.direction then
    gained = gained + FACING
  end
  if part.recipe == nil then
    gained = gained + MAKING
  else
    local ok, recipe = pcall(entity.get_recipe)
    if ok and recipe and recipe.name == part.recipe then
      gained = gained + MAKING
    end
  end
  return gained
end

-- How alike the world at `anchor` (the design's position 0,0 there) is to the design in an orientation. Returns the score and how many
-- parts were missing or different, or nil when the place was dropped early.
local function score_at(surface, force, shape, anchor, counter)
  local total = shape.total
  local allowed = (1 - copies.THRESHOLD) * total
  local lost, checked, missing, different, named = 0, 0, 0, 0, 0
  for _, part in ipairs(shape.parts) do
    local entity = timed("finding", find_at, surface, force, part, anchor.x + part.x, anchor.y + part.y, counter)
    local gained = entity and timed("scoring", earned, part, entity) or 0
    if gained == 0 then
      missing = missing + 1
    else
      named = named + 1
      if gained < 1 then
        different = different + 1
      end
    end
    lost = lost + part.weight * (1 - gained)
    checked = checked + part.weight
    -- (out of reach of the score, or under half of what was looked at so far there: not a copy)
    if lost > allowed or (checked > part.weight and lost > checked / 2) then
      return nil
    end
  end
  if named < 2 then
    return nil
  end
  return (total - lost) / total, missing, different
end

-- The cells of a ring round the middle: ring 0 is the four cells about 0,0, ring r the cells just outside ring r - 1.
local function ring_cells(ring)
  local cells = {}
  local low, high = -ring - 1, ring
  for cx = low, high do
    for cy = low, high do
      if cx == low or cx == high or cy == low or cy == high then
        cells[#cells + 1] = { cx, cy }
      end
    end
  end
  return cells
end

-- Whether any chunk of a cell is generated (nothing can stand where none is).
local function generated(surface, cell, counter)
  local per = CELL / 32
  for dx = 0, per - 1 do
    for dy = 0, per - 1 do
      counter.cost = counter.cost + COST.chunk
      if surface.is_chunk_generated({ cell[1] * per + dx, cell[2] * per + dy }) then
        return true
      end
    end
  end
  return false
end

-- The anchors of a cell, as places to look at: position, kind and direction (not the entities: what is kept in storage stays small).
local function read_cell(ctx, surface, force, cell, counter)
  local area = { { cell[1] * CELL, cell[2] * CELL }, { (cell[1] + 1) * CELL, (cell[2] + 1) * CELL } }
  for _, filter in ipairs({ { area = area, name = ctx.anchor_names, force = force },
      { area = area, ghost_name = ctx.anchor_names, force = force } }) do
    local found = surface.find_entities_filtered(filter)
    counter.cost = counter.cost + COST.cell + COST.found * #found
    for _, entity in ipairs(found) do
      local position = entity.position
      local ghost = entity.type == "entity-ghost"
      ctx.pending[#ctx.pending + 1] = { x = position.x, y = position.y, name = ghost and entity.ghost_name or entity.name,
        direction = entity.direction or 0 }
    end
  end
end

-- Checks the places an anchor gives, in each orientation its direction allows.
local function check_anchor(ctx, surface, force, found, counter)
  local anchor_id = ctx.anchors[found.name]
  for orientation_index, shape in ipairs(ctx.shapes) do
    local part = shape.by_id[anchor_id]
    counter.cost = counter.cost + COST.place
    if part and (not part.facing or part.direction == found.direction) then
      local anchor = { x = found.x - part.x, y = found.y - part.y }
      -- (a design stands on whole tiles; a place that puts it between them is the anchor part matched to the wrong part's spot)
      if aligned(anchor.x) and aligned(anchor.y) then
        anchor.x, anchor.y = math.floor(anchor.x + 0.5), math.floor(anchor.y + 0.5)
        -- (a number for the place and orientation, not a string: a key a place, made for every place, was garbage)
        local key = ((anchor.x + 1048576) * 2097152 + (anchor.y + 1048576)) * 8 + orientation_index - 1
        local looked = ctx.looked[ctx.surface_index]
        if not looked then
          looked = {}
          ctx.looked[ctx.surface_index] = looked
        end
        if not looked[key] then
          looked[key] = true
          ctx.places = ctx.places + 1
          local before = counter.cost
          local score, missing, different = score_at(surface, force, shape, anchor, counter)
          ctx.looks = ctx.looks + math.floor((counter.cost - before) / COST.look + 0.5)
          if score then
            local box = shape.box
            local orientation = ORIENTATIONS[orientation_index]
            ctx.matches[#ctx.matches + 1] = {
              surface_index = ctx.surfaces[ctx.surface_index], anchor = anchor, orientation = orientation_index,
              rotation = orientation.rotation, mirror = orientation.mirror, score = score, missing = missing, different = different,
              parts = #shape.parts,
              box = { left = anchor.x + box.left, top = anchor.y + box.top, right = anchor.x + box.right, bottom = anchor.y + box.bottom },
            }
          end
        end
      end
    end
  end
end

-- The anchors, from the counts: the kinds with the fewest places to look at.
local function pick_anchors(ctx)
  local ranked = {}
  for _, kind in ipairs(ctx.kinds) do
    if kind.count > 0 then
      ranked[#ranked + 1] = kind
    end
  end
  local function cost(kind)
    return kind.count * (kind.facing and 2 or 8)
  end
  table.sort(ranked, function(a, b)
    if cost(a) ~= cost(b) then
      return cost(a) < cost(b)
    end
    if a.weight ~= b.weight then
      return a.weight > b.weight
    end
    return a.name < b.name
  end)
  ctx.anchors, ctx.anchor_names = {}, {}
  for index = 1, math.min(MAX_ANCHOR_KINDS, #ranked) do
    if index == 1 or cost(ranked[index]) <= ANCHOR_SPREAD * cost(ranked[1]) then
      ctx.anchors[ranked[index].name] = ranked[index].id
      ctx.anchor_names[#ctx.anchor_names + 1] = ranked[index].name
    end
  end
end

-- Whether a copy stands on buildings of a placement already: the placements whose box meets it, then their parts.
local function on_placement(match, shape, definitions, counter)
  local spots
  for _, instance in pairs(instances.all()) do
    counter.cost = counter.cost + COST.instance
    if instance.surface_index == match.surface_index then
      local left, top, right, bottom = map.box_for(definitions, instance)
      if left and left <= match.box.right + 1 and match.box.left - 1 <= right and top <= match.box.bottom + 1 and match.box.top - 1 <= bottom then
        if not spots then
          spots = {}
          for _, part in ipairs(shape.parts) do
            spots[(match.anchor.x + part.x) .. "," .. (match.anchor.y + part.y)] = true
          end
        end
        for _, element_state in pairs(instance.base or {}) do
          counter.cost = counter.cost + COST.instance
          if spots[element_state.position.x .. "," .. element_state.position.y] then
            return true
          end
        end
      end
    end
  end
  return false
end

local function overlaps(a, b)
  return a.surface_index == b.surface_index and a.frame.left < b.frame.right and b.frame.left < a.frame.right
    and a.frame.top < b.frame.bottom and b.frame.top < a.frame.bottom
end

-- Of the copies left, those that overlap: only the best (then the plainest orientation) is kept.
local function best_apart(list)
  table.sort(list, function(a, b)
    if a.score ~= b.score then
      return a.score > b.score
    end
    if a.surface_index ~= b.surface_index then
      return a.surface_index < b.surface_index
    end
    if a.orientation ~= b.orientation then
      return a.orientation < b.orientation
    end
    if a.anchor.y ~= b.anchor.y then
      return a.anchor.y < b.anchor.y
    end
    return a.anchor.x < b.anchor.x
  end)
  local kept = {}
  for _, match in ipairs(list) do
    local clear = true
    for _, other in ipairs(kept) do
      if overlaps(match, other) then
        clear = false
        break
      end
    end
    if clear then
      kept[#kept + 1] = match
    end
  end
  return kept
end

-- The box a copy covers as the map draws a placement's (see map.box_worked_out): the frame shown round it.
local function frame_of(ctx, match, definitions)
  local left, top, right, bottom = map.box_worked_out(definitions,
    { definition = ctx.definition, anchor = match.anchor, rotation = match.rotation, mirror = match.mirror })
  if not left then
    return { left = match.box.left - 0.5, top = match.box.top - 0.5, right = match.box.right + 0.5, bottom = match.box.bottom + 0.5 }
  end
  return { left = left, top = top, right = right, bottom = bottom }
end

local step

-- One tick's share of a search. Returns the result table when it is done, else nil. (With profiling on, what the tick was reckoned to cost is
-- kept beside the stage, for tools/tests/copies_test.py to set against the time it took.)
function copies.step(player, ctx)
  local counter = { cost = 0 }
  local stage = ctx.stage
  if storage.lb.perf then
    timers = {}
    for _, name in ipairs({ "finding", "scoring", "ground", "reading", "all" }) do
      timers[name] = helpers.create_profiler(true)
    end
    timers.all.restart()
  end
  local result = step(player, ctx, counter)
  if timers then
    timers.all.stop()
    log({ "", "living-blueprints: copies parts tick ", tostring(game.tick), " all ", timers.all, " finding ", timers.finding, " scoring ",
      timers.scoring, " ground ", timers.ground, " reading ", timers.reading })
    timers = nil
  end
  if storage.lb.perf then
    ctx.costs = ctx.costs or {}
    ctx.costs[#ctx.costs + 1] = { tick = game.tick, cost = counter.cost, stage = stage, ring = ctx.ring, cell = ctx.cell_index,
      pending = #ctx.pending - ctx.pending_index + 1 }
  end
  if result then
    result.costs = ctx.costs
  end
  return result
end

step = function(player, ctx, counter)
  local force = game.forces[ctx.force]
  if not (force and library.peek(ctx.definition)) then
    return { definition = ctx.definition, force = ctx.force, matches = {}, places = ctx.places, looks = ctx.looks, ticks = ctx.ticks }
  end
  ctx.ticks = ctx.ticks + 1
  while counter.cost < BUDGET do
    if ctx.stage == "shapes" then
      local index = #ctx.shapes + 1
      ctx.shapes[index] = shape_of(ctx.definition, ORIENTATIONS[index])
      if index == #ORIENTATIONS then
        pick_anchors(ctx)
        ctx.stage = #ctx.anchor_names > 0 and "scanning" or "settling"
      end
      -- (a large design's expansion is a few milliseconds: one a tick)
      return nil
    elseif ctx.stage == "scanning" then
      local surface = game.surfaces[ctx.surfaces[ctx.surface_index] or 0]
      if not surface then
        ctx.stage = "settling"
      elseif ctx.pending_index <= #ctx.pending then
        -- (the list is read through, not emptied from the front: a list with holes at its start has no length to go by)
        local found = ctx.pending[ctx.pending_index]
        ctx.pending_index = ctx.pending_index + 1
        check_anchor(ctx, surface, force, found, counter)
      else
        ctx.pending, ctx.pending_index = {}, 1
        if not ctx.cells then
          ctx.cells, ctx.cell_index, ctx.ground = ring_cells(ctx.ring), 1, false
        end
        local cell = ctx.cells[ctx.cell_index]
        if cell then
          ctx.cell_index = ctx.cell_index + 1
          if timed("ground", generated, surface, cell, counter) then
            ctx.ground = true
            timed("reading", read_cell, ctx, surface, force, cell, counter)
          end
        else
          ctx.empty_rings = ctx.ground and 0 or (ctx.empty_rings or 0) + 1
          if ctx.empty_rings < GAP_RINGS and ctx.ring < MAX_RING then
            ctx.ring, ctx.cells = ctx.ring + 1, nil
          else
            -- (rings with no generated ground for a while: the surface is done)
            ctx.rings = ctx.rings or {}
            ctx.rings[#ctx.rings + 1] = ctx.ring
            ctx.surface_index, ctx.ring, ctx.cells, ctx.empty_rings = ctx.surface_index + 1, 0, nil, 0
          end
        end
      end
    elseif ctx.stage == "settling" then
      local match = ctx.matches[ctx.settle_index]
      if not match then
        local free = {}
        for _, item in ipairs(ctx.matches) do
          if not item.taken then
            free[#free + 1] = item
          end
        end
        return { definition = ctx.definition, force = ctx.force, matches = best_apart(free), places = ctx.places, looks = ctx.looks,
          ticks = ctx.ticks, anchors = ctx.anchor_names, kinds = ctx.kinds, rings = ctx.rings }
      end
      ctx.settle_index = ctx.settle_index + 1
      local definitions = library.peek_all()
      counter.cost = counter.cost + COST.settle
      match.taken = on_placement(match, ctx.shapes[match.orientation], definitions, counter) or nil
      match.frame = frame_of(ctx, match, definitions)
    end
  end
  return nil
end

function copies.progress(ctx)
  if ctx.stage == "shapes" then
    return 0.1 * #ctx.shapes / #ORIENTATIONS
  elseif ctx.stage == "scanning" then
    local surfaces = math.max(1, #ctx.surfaces)
    -- (how far out the base reaches is not known before: each ring a little less of the rest)
    local within = 1 - 1 / (1 + (ctx.ring + (ctx.cells and (ctx.cell_index - 1) / math.max(1, #ctx.cells) or 0)) / 6)
    return 0.1 + 0.8 * math.min(1, ((ctx.surface_index - 1) + within) / surfaces)
  end
  return 0.9 + 0.1 * (ctx.settle_index - 1) / math.max(1, #ctx.matches)
end

-- The whole search at once (tests).
function copies.run_now(player, definition_id, lab_surface, force)
  if not copies.start(player, definition_id, lab_surface, force) then
    return nil
  end
  local ctx = records()[player.index]
  local result
  repeat
    result = copies.step(player, ctx)
  until result
  records()[player.index] = nil
  return result
end

-- For finding out why a copy is missed: every place in an area that a part of the design standing there suggests, in every orientation, scored
-- whole (without dropping it early), the best first, with what was found for each part of the best.
function copies.explain(definition_id, surface, force, area)
  local shapes = copies.shapes(definition_id)
  local results, seen = {}, {}
  local counter = { cost = 0 }
  for _, entity in ipairs(surface.find_entities_filtered({ area = area, force = force })) do
    local name = entity.type == "entity-ghost" and entity.ghost_name or entity.name
    for index, shape in ipairs(shapes) do
      for _, part in ipairs(shape.parts) do
        if part.name == name then
          local anchor = { x = entity.position.x - part.x, y = entity.position.y - part.y }
          local key = index .. "|" .. anchor.x .. "|" .. anchor.y
          if not seen[key] then
            seen[key] = true
            local lost, notes = 0, {}
            for _, wanted in ipairs(shape.parts) do
              local x, y = anchor.x + wanted.x, anchor.y + wanted.y
              local here = find_at(surface, force, wanted, x, y, counter)
              local gained = here and earned(wanted, here) or 0
              lost = lost + wanted.weight * (1 - gained)
              notes[#notes + 1] = wanted.name .. "@" .. x .. "," .. y .. " d" .. wanted.direction .. " -> "
                .. (here and ((here.type == "entity-ghost" and here.ghost_name or here.name) .. " d" .. tostring(here.direction)) or "nothing")
                .. " (" .. gained .. ")"
            end
            results[#results + 1] = { orientation = index, anchor = anchor, score = (shape.total - lost) / shape.total, notes = notes }
          end
        end
      end
    end
  end
  table.sort(results, function(a, b)
    return a.score > b.score
  end)
  local top = {}
  for index = 1, math.min(6, #results) do
    top[index] = results[index]
    if index > 1 then
      top[index].notes = nil
    end
  end
  return top
end

-- A blueprint of the design pasted at `position` over buildings that are a copy of it already: the game builds nothing where the same building
-- stands, so no part of the paste came as a placement of it. The best copy about that spot (the design in every orientation, put on each part of
-- its rarest kind nearby), as a match for copies.link, when it is alike enough and not on a placement's buildings already; else nil.
function copies.match_at(definition_id, surface, force, position)
  local shapes = copies.shapes(definition_id)
  local definitions = library.peek_all()
  local counter = { cost = 0 }
  local best = nil
  for index, shape in ipairs(shapes) do
    if #shape.parts >= 2 then
      local counts = {}
      for _, part in ipairs(shape.parts) do
        counts[part.name] = (counts[part.name] or 0) + 1
      end
      local rare = shape.parts[1]
      for _, part in ipairs(shape.parts) do
        if counts[part.name] < counts[rare.name] or (counts[part.name] == counts[rare.name] and part.weight > rare.weight) then
          rare = part
        end
      end
      -- (the paste's position is the middle of the blueprint, or a corner of it with snapping: the design's box from there either way)
      local reach = math.max(shape.box.right - shape.box.left, shape.box.bottom - shape.box.top) + 2
      local area = { { position.x - reach, position.y - reach }, { position.x + reach, position.y + reach } }
      local found = surface.find_entities_filtered({ area = area, name = rare.name, force = force })
      for _, entity in ipairs(found) do
        local anchor = { x = entity.position.x - rare.x, y = entity.position.y - rare.y }
        if aligned(anchor.x) and aligned(anchor.y) and (not rare.facing or (entity.direction or 0) == rare.direction) then
          anchor.x, anchor.y = math.floor(anchor.x + 0.5), math.floor(anchor.y + 0.5)
          local score, missing, different = score_at(surface, force, shape, anchor, counter)
          if score and (not best or score > best.score) then
            local orientation = ORIENTATIONS[index]
            local box = shape.box
            local match = { surface_index = surface.index, anchor = anchor, rotation = orientation.rotation, mirror = orientation.mirror,
              score = score, missing = missing, different = different,
              box = { left = anchor.x + box.left, top = anchor.y + box.top, right = anchor.x + box.right, bottom = anchor.y + box.bottom } }
            if not on_placement(match, shape, definitions, counter) then
              best = match
            end
          end
        end
      end
    end
  end
  return best
end

-- Makes a copy found a placement of the design. What differs there stays as it is: the placement starts out as the design, so a part that is
-- missing counts as removed there and a part that differs as changed there (see core/diff.lua), and nothing is built or taken away.
function copies.link(match, definition_id, force_name)
  local surface = game.surfaces[match.surface_index]
  if not (surface and library.peek(definition_id)) then
    return nil
  end
  local instance = instances.register(library.read_all(), definition_id, surface, force_name, match.anchor, match.rotation, match.mirror)
  instance.seen = true
  return instance
end

return copies
