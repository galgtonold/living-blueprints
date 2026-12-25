-- Flattens a definition (with nested child links) into concrete element states.
--
-- A definition holds its own elements plus child links. A child link places
-- another definition at a local offset and rotation inside the parent.
-- Expansion resolves links recursively and prefixes child element ids with the
-- link id, so every flattened element keeps a stable, unique id.
local params = require("core.params")

local expand = {}

-- (a copy of the table's own keys, one level deep)
local function copy_of(table_in)
  local copy = {}
  for key, value in pairs(table_in) do
    copy[key] = value
  end
  return copy
end

local ROTATION_STEPS = 4 -- quarter turns in Factorio's 16-direction system
local DIRECTIONS = 16

-- Rotate a position clockwise by `quarter_turns` quarter turns (screen space,
-- y grows downward, so a clockwise turn maps (x, y) to (-y, x)).
local function rotate_position(position, quarter_turns)
  local x, y = position.x, position.y
  for _ = 1, quarter_turns % 4 do
    x, y = -y, x
  end
  return { x = x, y = y }
end

local function rotate_direction(direction, quarter_turns)
  return (direction + quarter_turns * ROTATION_STEPS) % DIRECTIONS
end

expand.rotate_position = rotate_position
expand.rotate_direction = rotate_direction

-- Whether a part turns with its placement. The runtime replaces this with a check against
-- the game's prototypes; by default every part is treated as turnable.
expand.is_rotatable = function()
  return true
end

-- The kind of a part as the game's prototypes say (a rail signal, a curved rail): a flip moves some kinds' directions differently from the rest.
-- The runtime replaces this with the prototype's type; by default the name is taken, as the game's own rails, signals and stops are named so.
expand.part_type = function(name)
  return name
end

-- Kinds the game reports in the first half of the directions, as they look the same turned half round: a straight track (also a half diagonal
-- one, also raised), the pillar under a raised track.
local HALF_DIRECTIONS = { ["straight-rail"] = true, ["elevated-straight-rail"] = true, ["half-diagonal-rail"] = true,
  ["elevated-half-diagonal-rail"] = true, ["rail-support"] = true }

-- How many of the sixteen directions a part tells apart: a steam engine or a straight track looks the same both ways along its length, and the
-- game reports it in the first of the two (8 for those, 16 for the rest). The runtime adds the game's prototypes (generators, two-way tanks).
expand.direction_count = function(name)
  return HALF_DIRECTIONS[expand.part_type(name)] and 8 or 16
end

-- What a flip adds to the plain reflection of a part's direction (in sixteenths of a turn), where the game's flipped part does not simply face
-- the mirrored way:
-- - a rail signal or a train stop stands on the right of the track for the trains it is for. Mirrored, it stands on their left, so it is for the
--   trains that come the other way: turned half round.
-- - a curved track (and a half diagonal one) is numbered by its pieces: the mirror image of the piece "north" (straight end below, bending to the
--   left) is the piece "north-east" (bending to the right), one step on, not "north" again. Seen in the game's rail pictures
--   (base/prototypes/entity/rail-pictures.lua with graphics/entity/rails/rail/rail-metals.png): curves N<->NE, E<->NW, SE<->W, S<->SW, half
--   diagonals N (north-north-west) <-> NE (north-north-east), E <-> SE. The old curved rail of 1.1 pairs up the same way.
-- - a storage tank that tells two directions apart has its pipes at two opposite corners: mirrored they are at the other two, which is the
--   tank turned a quarter.
-- (Worked out from the game's data, not yet measured: tools/tests/flip_rails_test.py places such a blueprint flipped both ways.)
local FLIP_TURN = { ["rail-signal"] = 8, ["rail-chain-signal"] = 8, ["train-stop"] = 8,
  ["curved-rail-a"] = 2, ["curved-rail-b"] = 2, ["elevated-curved-rail-a"] = 2, ["elevated-curved-rail-b"] = 2, ["legacy-curved-rail"] = 2,
  ["half-diagonal-rail"] = 2, ["elevated-half-diagonal-rail"] = 2 }
local TWO_WAY_TANK_TURN = 4
expand.FLIP_TURN = FLIP_TURN

-- Whether a part keeps a mirrored state of its own when its placement is flipped (a crafting machine, an inserter: the game's `mirror`). The runtime
-- replaces this with a check against the game's prototypes.
expand.can_mirror = function()
  return false
end

-- Whether a part has no direction of its own as it is set: the game builds a machine with pipe connections that its recipe needs none of
-- (an assembling machine 2 making gear wheels) facing north, whatever way the blueprint is turned or flipped (it turns its ghost, but leaves it
-- north when the blueprint is flipped, and the blueprint of it says no direction). The runtime replaces this with a check against the game's
-- prototypes and recipes.
expand.ignores_direction = function()
  return false
end

-- Whether a part is built facing north by robots whatever way its ghost faces (a crafting machine without pipes). The runtime replaces this with a
-- check against the game's prototypes.
expand.built_facing_north = function()
  return false
end

-- Whether a part found facing `actual` fits a part of a placement that should face `expected`: the same direction, a part with no direction of its
-- own as set, or one that robots build facing north and that stands built so (a ghost of it still has to face the way the placement turns it).
function expand.direction_fits(state, expected, actual, is_ghost)
  if expected == actual or expand.ignores_direction(state) then
    return true
  end
  return not is_ghost and (actual or 0) == 0 and expand.built_facing_north(state.name)
end

-- A placement can be flipped as well as turned (the player flips a blueprint before placing it): flipped left to right first, then turned. A flip
-- top to bottom is the same as one left to right and a half turn.
local function mirror_position(position)
  return { x = -position.x, y = position.y }
end

-- Where a position of a design lies in a placement turned (and flipped) so, before the placement's own position is added.
function expand.transform_position(position, transform)
  return rotate_position(transform.mirror and mirror_position(position) or position, transform.rotation or 0)
end

-- The transform of a design inside, from its link and the transform of the design it is in: turned by its link the other way when that one is
-- flipped (a flip turns a turn round), and flipped when one of the two is (a link can be flipped too: two flips are none).
function expand.child_transform(link, transform)
  local offset = expand.transform_position(link.position, transform)
  local turn = transform.mirror and ((transform.rotation or 0) - (link.rotation or 0)) or ((transform.rotation or 0) + (link.rotation or 0))
  local mirror = (transform.mirror and true or false) ~= (link.mirror and true or false)
  return { position = { x = offset.x + transform.position.x, y = offset.y + transform.position.y }, rotation = turn % 4, mirror = mirror or nil }
end

-- The direction a part has once its placement is turned (and flipped). A part that cannot turn (a chest, a pole) keeps its direction: the game
-- reports it as 0 whatever the placement.
function expand.placed_direction(state, quarter_turns, mirror)
  if not expand.is_rotatable(state.name) then
    return state.direction
  end
  if expand.ignores_direction(state) then
    return 0
  end
  local direction = state.direction or 0
  local kind = expand.part_type(state.name)
  local count = expand.direction_count(state.name)
  if mirror then
    direction = (DIRECTIONS - direction + (FLIP_TURN[kind] or 0)) % DIRECTIONS
    if kind == "storage-tank" and count == 8 then
      direction = direction + TWO_WAY_TANK_TURN
    end
  end
  direction = rotate_direction(direction, quarter_turns)
  if kind == "legacy-straight-rail" and direction % 4 == 0 then
    -- (the straight track of 1.1: along an axis it looks the same both ways and is reported in the first; its diagonal pieces are four apart)
    return direction % 8
  end
  return direction % count
end

-- The settings of a part in a flipped placement: what is on its left is on its right (a splitter's priorities), and a part that keeps a mirrored
-- state of its own has it the other way.
local function mirror_settings(state)
  local settings = copy_of(state.settings or {})
  local other = { left = "right", right = "left" }
  for _, key in ipairs({ "output_priority", "input_priority" }) do
    if other[settings[key]] then
      settings[key] = other[settings[key]]
    end
  end
  if expand.can_mirror(state.name) then
    settings.mirror = not settings.mirror or nil
  end
  return settings
end

-- The settings that are a spot relative to the part: where an inserter picks up and drops, when a mod lets them be changed (Bob's Adjustable
-- Inserters). Stored as the blueprint has them, as the design lies; a turned or flipped placement has them turned and flipped as its parts.
local VECTOR_SETTINGS = { "pickup_position", "drop_position" }
local function vector_settings(settings, transform)
  if type(settings) ~= "table" or not (settings.pickup_position or settings.drop_position)
      or ((transform.rotation or 0) % 4 == 0 and not transform.mirror) then
    return settings
  end
  local copy = copy_of(settings)
  for _, key in ipairs(VECTOR_SETTINGS) do
    local value = settings[key]
    if type(value) == "table" then
      local x, y = value.x or value[1], value.y or value[2]
      if type(x) == "number" and type(y) == "number" then
        local turned = expand.transform_position({ x = x, y = y }, transform)
        -- (in the shape it came in: the blueprint's list of two, or x and y)
        copy[key] = value.x ~= nil and { x = turned.x, y = turned.y } or { turned.x, turned.y }
      end
    end
  end
  return copy
end
expand.vector_settings = vector_settings

-- Apply a transform {position = {x, y}, rotation = quarter turns, mirror = flipped or not} to a state.
local function transform_state(state, transform)
  local placed = expand.transform_position(state.position, transform)
  return {
    name = state.name,
    quality = state.quality,
    direction = expand.placed_direction(state, transform.rotation or 0, transform.mirror),
    position = { x = placed.x + transform.position.x, y = placed.y + transform.position.y },
    settings = vector_settings(transform.mirror and mirror_settings(state) or state.settings, transform),
  }
end

-- The copies a loop of links makes under a count parameter: the stored ones up to the count, and more laid on along the
-- loop's step when the count is larger than what is stored. Returns a list of { id, link }.
local function loop_links(members, count, loop_id)
  table.sort(members, function(a, b)
    return a.link.loop.index < b.link.loop.index
  end)
  local list = {}
  -- (The copies are counted by their place in the row, whatever number the first one has.)
  for rank, member in ipairs(members) do
    if rank <= count then
      list[#list + 1] = member
    end
  end
  local stored = #members
  if count > stored and stored >= 1 then
    local last = members[stored].link
    local step = last.loop.step
    if not step and stored >= 2 then
      local before = members[stored - 1].link
      step = { x = last.position.x - before.position.x, y = last.position.y - before.position.y }
    end
    if step then
      for index = stored + 1, count do
        local extra = copy_of(last)
        extra.position = { x = last.position.x + (index - stored) * step.x, y = last.position.y + (index - stored) * step.y }
        extra.loop = { id = loop_id, index = index, count = count, direction = last.loop.direction, gap = last.loop.gap, step = step,
          count_param = last.loop.count_param, grid = last.loop.grid }
        list[#list + 1] = { id = "loop_" .. tostring(loop_id) .. "_" .. index, link = extra }
      end
    end
  end
  return list
end

-- How many copies a repeat has for a value of its count: a whole number from 0 to MAX_REPEATS. A count with no maximum of its own could be typed or
-- worked out as millions (or as infinite), and every expansion of the design, on every machine of a game, would make that many.
local MAX_REPEATS = 1000
local function repeats(value)
  local number = tonumber(value) or 0
  if number ~= number or number < 0 then
    return 0
  end
  -- (a hair over, so a count worked out as 0.3 / 0.1 = 2.9999999999999996 is the 3 it means)
  return math.min(MAX_REPEATS, math.floor(number + 1e-9))
end
expand.MAX_REPEATS = MAX_REPEATS
-- The most copies a grid of copies has in all (its rows times the copies of a row): see active_links.
local MAX_GRID_COPIES = 100000
expand.MAX_GRID_COPIES = MAX_GRID_COPIES

-- The links of a definition as they stand for the given parameter values: those whose conditions fail are left out,
-- loops with a count parameter have as many copies as it says. `edit` shows everything the design holds.
local function active_links(definition, values, edit)
  local list, loops = {}, {}
  for link_id, link in pairs(definition.children or {}) do
    if edit or params.all_hold(link.when, values) then
      local count_param = link.loop and link.loop.count_param
      if count_param and not edit and values[count_param] ~= nil then
        local loop = loops[link.loop.id]
        if not loop then
          loop = { members = {}, count_param = count_param }
          loops[link.loop.id] = loop
        end
        loop.members[#loop.members + 1] = { id = link_id, link = link }
      else
        list[#list + 1] = { id = link_id, link = link }
      end
    end
  end
  for loop_id, loop in pairs(loops) do
    local count = repeats(values[loop.count_param])
    for _, member in ipairs(loop_links(loop.members, count, loop_id)) do
      list[#list + 1] = member
    end
  end
  if edit then
    return list
  end
  -- A grid of copies whose number of rows is a parameter: the rows stored up to the number, and more laid on along the rows' step when it is larger.
  local grids, kept = {}, {}
  for _, member in ipairs(list) do
    local grid = member.link.loop and member.link.loop.grid
    if grid and grid.rows_param and values[grid.rows_param] ~= nil then
      local entry = grids[grid.id]
      if not entry then
        entry = { param = grid.rows_param, rows = {}, order = {} }
        grids[grid.id] = entry
      end
      if not entry.rows[grid.row] then
        entry.rows[grid.row] = {}
        entry.order[#entry.order + 1] = grid.row
      end
      table.insert(entry.rows[grid.row], member)
    else
      kept[#kept + 1] = member
    end
  end
  for grid_id, entry in pairs(grids) do
    table.sort(entry.order)
    local wanted = repeats(values[entry.param])
    -- (a guard against runaway values only - a thousand rows of a thousand copies were a million expansions at every sync, on every machine of a
    -- game -, far above any real grid: a 50 x 50 field of solar panels is 2,500 copies, and a limit of 1,000 copies cut it to 20 rows, whose
    -- other 30 the sync then took down)
    local widest = 1
    for _, row in ipairs(entry.order) do
      widest = math.max(widest, #entry.rows[row])
    end
    wanted = math.min(wanted, math.floor(MAX_GRID_COPIES / widest))
    for rank, row in ipairs(entry.order) do
      if rank <= wanted then
        for _, member in ipairs(entry.rows[row]) do
          kept[#kept + 1] = member
        end
      end
    end
    local stored = #entry.order
    local last = stored >= 1 and entry.rows[entry.order[stored]] or nil
    local step = last and last[1] and last[1].link.loop.grid.step
    if step and wanted > stored then
      for index = stored + 1, wanted do
        for _, member in ipairs(last) do
          local extra = copy_of(member.link)
          extra.position = { x = member.link.position.x + (index - stored) * step.x, y = member.link.position.y + (index - stored) * step.y }
          local grid = copy_of(member.link.loop.grid)
          grid.row, grid.rows = index - 1, wanted
          extra.loop = copy_of(member.link.loop)
          extra.loop.grid = grid
          extra.loop.id = tostring(member.link.loop.id) .. "_r" .. index
          kept[#kept + 1] = { id = "grid_" .. tostring(grid_id) .. "_" .. index .. "_" .. tostring(member.id), link = extra }
        end
      end
    end
  end
  return kept
end

local function child_overrides(link, values)
  local overrides = {}
  for child_param, binding in pairs(link.params or {}) do
    if binding.param ~= nil then
      overrides[child_param] = values[binding.param]
    elseif binding.value ~= nil then
      overrides[child_param] = binding.value
    end
  end
  return overrides
end

-- The values a link hands to the design it places, for the placing design's own values: { [child parameter id] = value }.
expand.link_overrides = child_overrides

-- The designs that a definition may place besides the ones it links: the candidates of its design parameters.
local function candidates(definition)
  local list = {}
  for _, param in ipairs(definition.params or {}) do
    if param.type == "design" then
      if param.default then
        list[#list + 1] = param.default
      end
      for _, option in ipairs(param.options or {}) do
        list[#list + 1] = option
      end
      -- (and the ones its rules pick: a rule may name any design, not only an option)
      for _, rule in ipairs(param.rules or {}) do
        if rule.value ~= nil then
          list[#list + 1] = rule.value
        end
      end
    end
  end
  return list
end
expand.candidates = candidates

-- Whether `from` is, or contains (through its links or the designs a parameter may name), a design in `targets`.
local function reaches(definitions, from, targets, seen)
  if targets[from] then
    return true
  end
  if seen[from] then
    return false
  end
  seen[from] = true
  local definition = definitions[from]
  if not definition then
    return false
  end
  for _, link in pairs(definition.children or {}) do
    if reaches(definitions, link.definition, targets, seen) then
      return true
    end
  end
  for _, candidate in ipairs(candidates(definition)) do
    if reaches(definitions, candidate, targets, seen) then
      return true
    end
  end
  return false
end

-- Whether a design contains another one, through its links or through a design parameter.
function expand.depends_on(definitions, definition_id, target)
  if definition_id == target then
    return false
  end
  return reaches(definitions, definition_id, { [target] = true }, {})
end

-- The designs a definition places, for the given parameter values: { id, link, child_id, overrides }. A design named by a
-- parameter takes the place of the link's own, unless it would contain a design that is being expanded already.
function expand.child_links(definitions, definition, values, edit, active)
  local list = {}
  for _, entry in ipairs(active_links(definition, values, edit)) do
    local link = entry.link
    local child_id = link.definition
    local chosen = link.design_param and not edit and values[link.design_param]
    if chosen and definitions[chosen] and not reaches(definitions, chosen, active or {}, {}) then
      child_id = chosen
    end
    list[#list + 1] = { id = entry.id, link = link, child_id = child_id, overrides = child_overrides(link, values) }
  end
  return list
end

-- (`transform`: where the parts are to lie, the turns of the links above composed into one, so that each part is placed once and not once more at
-- every level of the designs it is inside; nil for where the design itself has them)
local IDENTITY = { position = { x = 0, y = 0 }, rotation = 0 }
local function expand_into(definitions, definition_id, active, result, prefix, overrides, edit, transform)
  if active[definition_id] then
    error("cyclic definition reference: " .. definition_id)
  end
  local definition = definitions[definition_id]
  if not definition then
    error("unknown definition: " .. tostring(definition_id))
  end

  active[definition_id] = true
  local values = params.values(definition, overrides, definitions)
  for element_id, state in pairs(definition.elements) do
    local binding = definition.bindings and definition.bindings[element_id]
    local placed
    if not binding or edit then
      placed = state
    elseif params.all_hold(binding.when, values) then
      placed = params.apply_sets(state, binding.sets, values)
    end
    if placed then
      result[prefix .. element_id] = transform and transform_state(placed, transform) or placed
    end
  end
  for _, entry in ipairs(expand.child_links(definitions, definition, values, edit, active)) do
    local link = entry.link
    local here = transform or IDENTITY
    local child_result = {}
    -- (the parts of the design inside come back where they lie in the end: each is a table of its own, which is changed here as needed)
    expand_into(definitions, entry.child_id, active, child_result, "", entry.overrides, edit, expand.child_transform(link, here))
    -- (what the design containing it changed of a part of the design inside, a belt turned or made faster there: `part_overrides`, by the part's
    -- id in the design inside, its direction and name as in this design. Left out with `edit` "base": what the design inside says by itself)
    local part_overrides = edit ~= "base" and link.part_overrides or nil
    for child_element_id, transformed in pairs(child_result) do
      local changed = part_overrides and part_overrides[child_element_id]
      if type(changed) == "table" then
        transformed.name = type(changed.name) == "string" and changed.name or transformed.name
        if type(changed.direction) == "number" then
          -- (a direction as in this design, turned as this design lies)
          transformed.direction = expand.placed_direction({ name = transformed.name, direction = changed.direction }, here.rotation or 0, here.mirror)
        end
        if type(changed.recipe) == "string" then
          -- (another recipe: the part's settings with that one)
          local settings = copy_of(transformed.settings or {})
          settings.recipe = changed.recipe
          transformed.settings = settings
        end
      end
      -- (a part the design containing it took away is not there)
      if not (type(changed) == "table" and changed.removed) then
        result[prefix .. entry.id .. "/" .. child_element_id] = transformed
      end
    end
  end
  active[definition_id] = nil
end

-- The circuit wires of a design and of the designs it contains, with element ids as in local_elements: a list of
-- {a, ca, b, cb} (two element ids and their connector ids).
local function wires_into(definitions, definition_id, active, result, prefix, overrides, edit)
  local definition = definitions[definition_id]
  if not definition or active[definition_id] then
    return
  end
  active[definition_id] = true
  for _, wire in ipairs(definition.wires or {}) do
    result[#result + 1] = { a = prefix .. wire.a, ca = wire.ca, b = prefix .. wire.b, cb = wire.cb }
  end
  local values = params.values(definition, overrides, definitions)
  for _, entry in ipairs(expand.child_links(definitions, definition, values, edit, active)) do
    wires_into(definitions, entry.child_id, active, result, prefix .. entry.id .. "/", entry.overrides, edit)
  end
  active[definition_id] = nil
end

function expand.local_wires(definitions, definition_id, overrides, edit)
  local result = {}
  wires_into(definitions, definition_id, {}, result, "", overrides, edit)
  return result
end

local function mismatches_into(definitions, definition_id, overrides, active, result)
  local definition = definitions[definition_id]
  if not definition or active[definition_id] then
    return
  end
  active[definition_id] = true
  local values = params.values(definition, overrides, definitions)
  for _, entry in ipairs(expand.child_links(definitions, definition, values, false, active)) do
    local child = definitions[entry.child_id]
    for child_param_id, value in pairs(entry.overrides) do
      local child_param = params.find(child, child_param_id)
      local binding = entry.link.params and entry.link.params[child_param_id]
      if child_param and binding and binding.param and not params.derived(child_param) then
        local taken = params.coerce(child_param, value, definitions)
        if taken ~= value then
          result[#result + 1] = { design = definition_id, child = entry.child_id, child_param = child_param.name,
            parent_param = binding.param, value = value, taken = taken }
        end
      end
    end
    mismatches_into(definitions, entry.child_id, entry.overrides, active, result)
  end
  active[definition_id] = nil
end

-- The values a design hands down that the design inside does not take as they are (a building it cannot hold, a number
-- out of its range): a list of { design, child, child_param, parent_param, value, taken }, for the given values.
function expand.mismatches(definitions, definition_id, overrides)
  local result = {}
  mismatches_into(definitions, definition_id, overrides, {}, result)
  return result
end

-- Returns a map of element id -> state, expressed in definition-local coordinates. `overrides` are the values of the
-- definition's parameters that differ from the defaults; `edit` leaves out every condition (the editing area shows all).
function expand.local_elements(definitions, definition_id, overrides, edit)
  local result = {}
  expand_into(definitions, definition_id, {}, result, "", overrides, edit)
  return result
end

-- Which design inside each test part of a design belongs to: for each of definition.tests (by its index), the id of the link whose parts are
-- nearest to it (within 3 tiles, so a drain beside a pipe out of a large machine counts too), or false (the design's own parts are nearer, or
-- nothing is near). Worked out on the layout as stored (every copy of a repeat), which is where the test parts were placed.
local ANCHOR_REACH = 3.2
function expand.test_anchors(definitions, definition_id)
  local definition = definitions[definition_id]
  local anchors = {}
  local tests = definition and definition.tests or {}
  if #tests == 0 then
    return anchors
  end
  local ok, elements = pcall(expand.local_elements, definitions, definition_id, nil, true)
  if not ok then
    elements = {}
  end
  local best = {}
  for element_id, element in pairs(elements) do
    local position = element.position
    for index, part in ipairs(tests) do
      local dx, dy = position.x - (tonumber(part.x) or 0), position.y - (tonumber(part.y) or 0)
      local distance = dx * dx + dy * dy
      local kept = best[index]
      if distance <= ANCHOR_REACH * ANCHOR_REACH
        and (not kept or distance < kept.distance or (distance == kept.distance and element_id < kept.id)) then
        best[index] = { distance = distance, id = element_id }
      end
    end
  end
  for index = 1, #tests do
    local found = best[index]
    local link_id = found and found.id:match("^([^/]+)/")
    anchors[index] = (link_id and (definition.children or {})[link_id]) and link_id or false
  end
  return anchors
end

-- How far a test part beside the last copy of a repeat whose count is a parameter (or beside the last row of a grid whose number of rows is) is
-- to move for the given values: the end of the row moves with the count, and what is to be brought or taken away there with it. { x, y }.
local function anchor_shift(definition, link_id, values)
  local link = (definition.children or {})[link_id]
  local loop = link and link.loop
  local dx, dy = 0, 0
  if type(loop) ~= "table" then
    return dx, dy
  end
  -- (the place of copy `rank` of a row whose stored copies are `members`, by their place in it: past the stored ones, along the step)
  local function place(members, rank, step)
    local stored = #members
    if rank >= 1 and rank <= stored then
      return members[rank]
    end
    if not step then
      return rank < 1 and members[1] or members[stored]
    end
    if rank > stored then
      local last = members[stored]
      return { x = last.x + (rank - stored) * step.x, y = last.y + (rank - stored) * step.y }
    end
    return { x = members[1].x - (1 - rank) * step.x, y = members[1].y - (1 - rank) * step.y }
  end
  if loop.count_param and values[loop.count_param] ~= nil then
    local members = {}
    for _, other in pairs(definition.children) do
      if type(other.loop) == "table" and other.loop.id == loop.id and other.loop.count_param == loop.count_param then
        members[#members + 1] = other
      end
    end
    table.sort(members, function(a, b) return (a.loop.index or 0) < (b.loop.index or 0) end)
    if members[#members] == link then
      local step = loop.step
      if not step and #members >= 2 then
        local before = members[#members - 1].position
        step = { x = link.position.x - before.x, y = link.position.y - before.y }
      end
      local spots = {}
      for rank, member in ipairs(members) do
        spots[rank] = member.position
      end
      local from, to = place(spots, #members, step), place(spots, repeats(values[loop.count_param]), step)
      dx, dy = dx + to.x - from.x, dy + to.y - from.y
    end
  end
  local grid = loop.grid
  if type(grid) == "table" and grid.rows_param and values[grid.rows_param] ~= nil then
    -- (each row by where its first copy stands)
    local firsts, widest, counts = {}, 1, {}
    for _, other in pairs(definition.children) do
      local other_grid = type(other.loop) == "table" and other.loop.grid
      if type(other_grid) == "table" and other_grid.id == grid.id and other_grid.row ~= nil then
        local row = other_grid.row
        counts[row] = (counts[row] or 0) + 1
        widest = math.max(widest, counts[row])
        if not firsts[row] or (other.loop.index or 0) < (firsts[row].loop.index or 0) then
          firsts[row] = other
        end
      end
    end
    local rows = {}
    for row in pairs(firsts) do
      rows[#rows + 1] = row
    end
    table.sort(rows)
    if rows[#rows] == grid.row then
      local spots = {}
      for rank, row in ipairs(rows) do
        spots[rank] = firsts[row].position
      end
      local wanted = math.min(repeats(values[grid.rows_param]), math.floor(MAX_GRID_COPIES / widest))
      local from, to = place(spots, #rows, grid.step), place(spots, wanted, grid.step)
      dx, dy = dx + to.x - from.x, dy + to.y - from.y
    end
  end
  return dx, dy
end

-- The test parts of a design (its supplies, drains and infinity pipes) as they stand for the given values: a copy of each of definition.tests,
-- moved with the end of the repeat it is beside (see anchor_shift); `stored_x`, `stored_y` is where it was placed in the editor. `anchors` as
-- expand.test_anchors gives them (worked out here when not given).
function expand.local_tests(definitions, definition_id, overrides, anchors)
  local definition = definitions[definition_id]
  local list = {}
  if not (definition and definition.tests) then
    return list
  end
  anchors = anchors or expand.test_anchors(definitions, definition_id)
  local values = params.values(definition, overrides, definitions)
  local shifts = {}
  for index, part in ipairs(definition.tests) do
    local copy = copy_of(part)
    copy.stored_x, copy.stored_y = part.x, part.y
    local link_id = anchors[index]
    if link_id then
      local shift = shifts[link_id]
      if not shift then
        local dx, dy = anchor_shift(definition, link_id, values)
        shift = { dx, dy }
        shifts[link_id] = shift
      end
      copy.x, copy.y = (tonumber(part.x) or 0) + shift[1], (tonumber(part.y) or 0) + shift[2]
    end
    list[#list + 1] = copy
  end
  return list
end

-- Returns a map of element id -> state, placed at an instance transform ({ position, rotation, params }).
function expand.instance_elements(definitions, definition_id, transform)
  local placed = {}
  expand_into(definitions, definition_id, {}, placed, "", transform.params, nil, transform)
  return placed
end

return expand
