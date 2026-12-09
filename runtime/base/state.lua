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

-- The tags of other mods among a blueprint entity's (all but this mod's own, lb_...), as a copy, or nil when there are none. A design keeps them with
-- its parts, beside their states (definition.element_tags: never compared, so a part built without them is the same part), and gives them back
-- to what it builds: a mod reads its part's settings from them (Miniloader Redux, its lane filter mode).
function state.foreign_tags(tags)
  local result = nil
  for key, value in pairs(type(tags) == "table" and tags or {}) do
    if type(key) ~= "string" or string.sub(key, 1, 3) ~= "lb_" then
      result = result or {}
      result[key] = value
    end
  end
  return result
end

-- Builds a blueprint entity table from an element state and its tags (with `foreign`, other mods' tags kept with the part: see foreign_tags).
function state.to_blueprint_entity(element_state, entity_number, tags, foreign)
  if foreign and next(foreign) then
    local merged = {}
    for key, value in pairs(foreign) do
      merged[key] = value
    end
    for key, value in pairs(tags or {}) do
      merged[key] = value
    end
    tags = merged
  end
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
