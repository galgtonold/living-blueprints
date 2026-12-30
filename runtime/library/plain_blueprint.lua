-- The game's own parameters of a plain blueprint, read from its text: the API does not give them. See core/plain_params.lua for what is made of
-- them.
local plain_params = require("core.plain_params")
local canonical = require("core.canonical")
local state = require("runtime.base.state")

local plain_blueprint = {}

-- The parameters of the blueprint `holder` (an item in a slot, or a record of the blueprint library), or nil when it has none.
function plain_blueprint.parameters(holder)
  local list
  pcall(function()
    local text = holder.object_name == "LuaRecord" and holder.export_record() or holder.export_stack()
    local plain = helpers.decode_string(string.sub(text, 2))
    -- (looked for before the text is read as data: most blueprints have none, and a large one takes a while)
    if plain and string.find(plain, '"parameters":[', 1, true) then
      local data = helpers.json_to_table(plain)
      list = data and data.blueprint and data.blueprint.parameters
    end
  end)
  if type(list) ~= "table" then
    return nil
  end
  -- (those the player left unticked in the game's window are no parameters)
  for _, entry in ipairs(list) do
    if type(entry) == "table" and not entry["not-parametrised"] then
      return list
    end
  end
  return nil
end

-- What a recipe parameter may take: a recipe that every machine it is set in can make.
local function add_categories(translated, states)
  for _, param in ipairs(translated.params) do
    if param.type == "recipe" then
      local common
      for key, binding in pairs(translated.bindings) do
        for _, set in ipairs(binding.sets) do
          local prototype = set.param == param.id and set.path == "settings.recipe" and prototypes.entity[states[key].name]
          local categories = prototype and prototype.crafting_categories
          if categories then
            local both = {}
            for category in pairs(categories) do
              if common == nil or common[category] then
                both[category] = true
              end
            end
            common = both
          end
        end
      end
      if common and next(common) then
        param.categories = {}
        for category in pairs(common) do
          param.categories[#param.categories + 1] = category
        end
        table.sort(param.categories)
      end
    end
  end
end

-- The parts of a blueprint as the design's parts are written, by their place in the list.
function plain_blueprint.states(entities)
  local states = {}
  for index, entity in ipairs(entities) do
    states[index] = state.from_blueprint_entity(entity)
  end
  return states
end

-- Our parameters for the game's (see plain_params.translate), or nil.
function plain_blueprint.translate(parameters, states)
  local translated = plain_params.translate(parameters, states)
  if translated then
    add_categories(translated, states)
  end
  return translated
end

-- What a blueprint is known by when it is placed again, with other values: its parameters and how many parts it has.
function plain_blueprint.signature(parameters, count)
  return canonical.of({ parameters = parameters, count = count })
end

-- Tells the player which parameters are no longer worked out as the game does.
function plain_blueprint.tell(player, name, notes)
  if player and player.valid and notes and #notes > 0 then
    player.print({ "lb.msg-params-fixed", name, table.concat(notes, ", ") })
  end
end

return plain_blueprint
