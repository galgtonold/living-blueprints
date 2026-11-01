-- Conversion between blueprint entities / world entities and plain element states.
-- Element states are the unit the core compares: name, quality, direction,
-- position and settings (everything else the blueprint stores about an entity).
local state = {}

-- Fields that identify or position an entity rather than describe its settings.
local NOT_SETTINGS = {
  entity_number = true,
  name = true,
  position = true,
  direction = true,
  quality = true,
  tags = true,
  wires = true,
}

function state.from_blueprint_entity(entity)
  local settings = {}
  for key, value in pairs(entity) do
    if not NOT_SETTINGS[key] then
      settings[key] = value
    end
  end
  return {
    name = entity.name,
    quality = entity.quality or "normal",
    direction = entity.direction or 0,
    position = { x = entity.position.x, y = entity.position.y },
    settings = settings,
  }
end

-- Builds a blueprint entity table from an element state and its tags.
function state.to_blueprint_entity(element_state, entity_number, tags)
  local entity = {
    entity_number = entity_number,
    name = element_state.name,
    position = { x = element_state.position.x, y = element_state.position.y },
    direction = element_state.direction,
    quality = element_state.quality,
    tags = tags,
  }
  for key, value in pairs(element_state.settings or {}) do
    if entity[key] == nil then
      entity[key] = value
    end
  end
  return entity
end

function state.copy(element_state)
  local copy = {
    name = element_state.name,
    quality = element_state.quality,
    direction = element_state.direction,
    position = { x = element_state.position.x, y = element_state.position.y },
    settings = element_state.settings,
  }
  return copy
end

return state
