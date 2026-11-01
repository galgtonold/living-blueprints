-- Flattens a definition (with nested child links) into concrete element states.
--
-- A definition holds its own elements plus child links. A child link places
-- another definition at a local offset and rotation inside the parent.
-- Expansion resolves links recursively and prefixes child element ids with the
-- link id, so every flattened element keeps a stable, unique id.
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

local function expand_into(definitions, definition_id, active, result, prefix)
  if active[definition_id] then
    error("cyclic definition reference: " .. definition_id)
  end
  local definition = definitions[definition_id]
  if not definition then
    error("unknown definition: " .. tostring(definition_id))
  end

  active[definition_id] = true
  for element_id, state in pairs(definition.elements) do
    result[prefix .. element_id] = state
  end
  for link_id, link in pairs(definition.children or {}) do
    local child_result = {}
    expand_into(definitions, link.definition, active, child_result, "")
    for child_element_id, child_state in pairs(child_result) do
      local transformed = transform_state(child_state, {
        position = link.position,
        rotation = link.rotation or 0,
      })
      result[prefix .. link_id .. "/" .. child_element_id] = transformed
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

-- Returns a map of element id -> state, expressed in definition-local coordinates.
function expand.local_elements(definitions, definition_id)
  local result = {}
  expand_into(definitions, definition_id, {}, result, "")
  return result
end

-- Returns a map of element id -> state, placed at an instance transform.
function expand.instance_elements(definitions, definition_id, transform)
  local local_elements = expand.local_elements(definitions, definition_id)
  local placed = {}
  for element_id, state in pairs(local_elements) do
    placed[element_id] = transform_state(state, transform)
  end
  return placed
end

return expand
