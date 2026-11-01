-- Plain data model for definitions and instances. No Factorio API calls.
--
-- Definition:
--   id, name, description, icons, version, elements = {[element_id] = state}, children = {[link_id] = link}
--   link = {definition = <definition id>, position = {x, y}, rotation = quarter turns}
--
-- Instance:
--   id, definition, version (last synchronised), anchor = {x, y}, rotation,
--   base = {[element_id] = signature}, conflicts = {...}
local canonical = require("core.canonical")
local expand = require("core.expand")

local model = {}

function model.new_definition(id, name)
  return {
    id = id,
    name = name,
    -- Shown with the blueprint: a free text, and up to four icons ({type, name} each).
    description = "",
    icons = {},
    -- Tiles the player placed (concrete...), each {name, x, y} relative to the design.
    tiles = {},
    version = 1,
    elements = {},
    children = {},
  }
end

-- Returns a list of human-readable problems, empty when the definition is valid.
function model.validate(definitions, definition_id)
  local problems = {}
  local definition = definitions[definition_id]
  if not definition then
    return { "unknown definition " .. tostring(definition_id) }
  end
  for link_id, link in pairs(definition.children or {}) do
    if not definitions[link.definition] then
      problems[#problems + 1] = "link " .. link_id .. " references unknown definition " .. tostring(link.definition)
    end
  end
  local ok, err = pcall(expand.local_elements, definitions, definition_id)
  if not ok then
    problems[#problems + 1] = tostring(err)
  end
  return problems
end

-- Signature stored in an instance's base for one element state.
function model.signature(state)
  return canonical.of(state)
end

return model
