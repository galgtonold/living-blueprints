-- Keeps the book of every design (the one the window gives: "Linked Blueprints", see exchange.give_book) complete once it is in a player's blueprint
-- library. The designs already in it are kept up to date by library.update_blueprints like any blueprint of a design; a design made later is put
-- into one of the empty blueprints the book comes with (a script can change the records of the library but cannot add new ones). The library
-- of "game blueprints" is shared by everyone in a multiplayer game, so everyone then has the new design.
local save_token = require("runtime.library.save_token")
local blueprint_book = {}

local TITLE = "Living Blueprints"
-- (the label books had before the mod was called Living Blueprints: such a book is still the one)
local OLD_TITLES = { ["Linked Blueprints"] = true }

local function sorted(definitions)
  local list = {}
  for _, definition in pairs(definitions) do
    list[#list + 1] = definition
  end
  table.sort(list, function(a, b)
    if a.name ~= b.name then
      return a.name < b.name
    end
    return a.id < b.id
  end)
  return list
end

-- What is in a book of the library: the designs it holds (by the id in the tags of their blueprints) and its empty blueprints.
local function survey(record, present, free)
  for _, child in pairs(record.contents) do
    if child.valid then
      if child.type == "blueprint-book" then
        survey(child, present, free)
      elseif child.type == "blueprint" then
        if child.is_blueprint_setup() then
          -- (the tags of its first part alone: every part of every blueprint of the book was read at each save of a design)
          local tags
          local ok, design = pcall(child.get_blueprint_entity_tag, 1, "lb_def")
          if ok then
            local _, token = pcall(child.get_blueprint_entity_tag, 1, "lb_save")
            tags = design and { lb_def = design, lb_save = token } or nil
          else
            local entities = child.get_blueprint_entities()
            tags = entities and entities[1] and entities[1].tags
          end
          if tags and tags.lb_def and not save_token.foreign(tags) then
            present[tags.lb_def] = true
          end
        else
          free[#free + 1] = child
        end
      end
    end
  end
end

-- Puts the designs that are not in a book of ours into its empty blueprints. `records` is the top level of a library (player.blueprints or
-- game.blueprints); `stack_of(id)` is the blueprint of a design. Returns how many were added and how many had no place.
function blueprint_book.sync(records, definitions, stack_of, export_of)
  local added, without = 0, 0
  for _, record in ipairs(records) do
    if record.valid and record.type == "blueprint-book" and (record.label == TITLE or OLD_TITLES[record.label]) and record.valid_for_write then
      local present, free = {}, {}
      survey(record, present, free)
      for _, definition in ipairs(sorted(definitions)) do
        if not present[definition.id] then
          local source = stack_of(definition.id)
          if source and source.valid_for_read and source.is_blueprint_setup() then
            local place = table.remove(free, 1)
            if place then
              -- (with the design's data for importing it elsewhere, as the book was given: see exchange.export_entities)
              local ok, exported, exported_from = pcall(function()
                if export_of then
                  return export_of(definition.id)
                end
              end)
              if ok and exported and exported_from and exported_from.valid_for_read then
                source = exported_from
              end
              place.set_blueprint_entities((ok and exported) or source.get_blueprint_entities())
              place.set_blueprint_tiles(source.get_blueprint_tiles())
              place.label = definition.name
              added = added + 1
            else
              without = without + 1
            end
          end
        end
      end
    end
  end
  return added, without
end

return blueprint_book
