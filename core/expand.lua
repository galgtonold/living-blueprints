-- Flattens a definition (with nested child links) into concrete element states.
--
-- A definition holds its own elements plus child links. A child link places
-- another definition at a local offset and rotation inside the parent.
-- Expansion resolves links recursively and prefixes child element ids with the
-- link id, so every flattened element keeps a stable, unique id.
local params = require("core.params")

local expand = {}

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

-- The direction a part has once its placement is turned. A part that cannot turn (a chest,
-- a pole) keeps its direction: the game reports it as 0 whatever the placement.
function expand.placed_direction(state, quarter_turns)
  if not expand.is_rotatable(state.name) then
    return state.direction
  end
  return rotate_direction(state.direction, quarter_turns)
end

-- Apply a transform {position = {x, y}, rotation = quarter turns} to a state.
local function transform_state(state, transform)
  local rotated = rotate_position(state.position, transform.rotation)
  return {
    name = state.name,
    quality = state.quality,
    direction = expand.placed_direction(state, transform.rotation),
    position = { x = rotated.x + transform.position.x, y = rotated.y + transform.position.y },
    settings = state.settings,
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
        local extra = {}
        for key, value in pairs(last) do
          extra[key] = value
        end
        extra.position = { x = last.position.x + (index - stored) * step.x, y = last.position.y + (index - stored) * step.y }
        extra.loop = { id = loop_id, index = index, count = count, direction = last.loop.direction, gap = last.loop.gap, step = step,
          count_param = last.loop.count_param }
        list[#list + 1] = { id = "loop_" .. tostring(loop_id) .. "_" .. index, link = extra }
      end
    end
  end
  return list
end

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
    local count = math.max(0, math.floor(tonumber(values[loop.count_param]) or 0))
    for _, member in ipairs(loop_links(loop.members, count, loop_id)) do
      list[#list + 1] = member
    end
  end
  return list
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

local function expand_into(definitions, definition_id, active, result, prefix, overrides, edit)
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
    if not binding then
      result[prefix .. element_id] = state
    elseif edit then
      result[prefix .. element_id] = state
    elseif params.all_hold(binding.when, values) then
      result[prefix .. element_id] = params.apply_sets(state, binding.sets, values)
    end
  end
  for _, entry in ipairs(active_links(definition, values, edit)) do
    local link = entry.link
    local child_id = link.definition
    if link.design_param and not edit and values[link.design_param] ~= nil
        and definitions[values[link.design_param]] then
      child_id = values[link.design_param]
    end
    local child_result = {}
    expand_into(definitions, child_id, active, child_result, "", child_overrides(link, values), edit)
    for child_element_id, child_state in pairs(child_result) do
      local transformed = transform_state(child_state, {
        position = link.position,
        rotation = link.rotation or 0,
      })
      result[prefix .. entry.id .. "/" .. child_element_id] = transformed
    end
  end
  active[definition_id] = nil
end

-- The circuit wires of a design and of the designs it contains, with element ids as in local_elements: a list of
-- {a, ca, b, cb} (two element ids and their connector ids).
local function wires_into(definitions, definition_id, active, result, prefix)
  local definition = definitions[definition_id]
  if not definition or active[definition_id] then
    return
  end
  active[definition_id] = true
  for _, wire in ipairs(definition.wires or {}) do
    result[#result + 1] = { a = prefix .. wire.a, ca = wire.ca, b = prefix .. wire.b, cb = wire.cb }
  end
  for link_id, link in pairs(definition.children or {}) do
    wires_into(definitions, link.definition, active, result, prefix .. link_id .. "/")
  end
  active[definition_id] = nil
end

function expand.local_wires(definitions, definition_id)
  local result = {}
  wires_into(definitions, definition_id, {}, result, "")
  return result
end

-- Returns a map of element id -> state, expressed in definition-local coordinates. `overrides` are the values of the
-- definition's parameters that differ from the defaults; `edit` leaves out every condition (the editing area shows all).
function expand.local_elements(definitions, definition_id, overrides, edit)
  local result = {}
  expand_into(definitions, definition_id, {}, result, "", overrides, edit)
  return result
end

-- Returns a map of element id -> state, placed at an instance transform ({ position, rotation, params }).
function expand.instance_elements(definitions, definition_id, transform)
  local local_elements = expand.local_elements(definitions, definition_id, transform.params)
  local placed = {}
  for element_id, state in pairs(local_elements) do
    placed[element_id] = transform_state(state, transform)
  end
  return placed
end

return expand
