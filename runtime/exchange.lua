-- Moving designs in and out of the game as blueprint strings and books: a design's blueprint (with its name,
-- icons, description, snapping and circuit wires) is an ordinary blueprint, so it can be shared, kept in the blueprint
-- library ("My blueprints" is synchronised by the game between saves and over Steam) and imported again.
-- A script cannot add to the library itself: the player drops the book there.
local library = require("runtime.library")
local lab = require("runtime.lab")
local world = require("runtime.world")
local state = require("runtime.state")

local exchange = {}

local function sorted_ids(ids)
  local list = {}
  for _, id in ipairs(ids) do
    if library.stack(id) and library.stack(id).valid_for_read and library.stack(id).is_blueprint_setup() then
      list[#list + 1] = id
    end
  end
  table.sort(list, function(a, b)
    return library.read(a).name < library.read(b).name
  end)
  return list
end

-- Puts a book with the designs' blueprints into a stack. Returns the number of blueprints in it.
local function fill_book(book, ids)
  book.set_stack({ name = "blueprint-book", count = 1 })
  local inside = book.get_inventory(defines.inventory.item_main)
  local count = 0
  for _, id in ipairs(ids) do
    inside.insert({ name = "blueprint", count = 1 })
    local target = inside[#inside]
    for slot = 1, #inside do
      if inside[slot].valid_for_read and not inside[slot].is_blueprint_setup() then
        target = inside[slot]
        break
      end
    end
    target.import_stack(library.stack(id).export_stack())
    count = count + 1
  end
  book.label = "Linked Blueprints"
  return count
end

-- The blueprint string of one design, or of a book holding the given designs; nil when there is none to export.
function exchange.export_string(ids)
  local list = sorted_ids(ids)
  if #list == 0 then
    return nil
  end
  if #list == 1 then
    return library.stack(list[1]).export_stack()
  end
  local inventory = game.create_inventory(1)
  fill_book(inventory[1], list)
  local text = inventory[1].export_stack()
  inventory.destroy()
  return text
end

-- Puts a book of the designs in the player's hand, to be dropped in the blueprint library.
function exchange.give_book(player, ids)
  local list = sorted_ids(ids)
  if #list == 0 then
    return 0
  end
  player.clear_cursor()
  if not player.cursor_stack or player.cursor_stack.valid_for_read then
    return 0
  end
  return fill_book(player.cursor_stack, list)
end

-- The blueprints inside an item, going through books.
local function collect(stack, found)
  if not (stack and stack.valid_for_read) then
    return
  end
  if stack.is_blueprint then
    if stack.is_blueprint_setup() then
      found[#found + 1] = stack
    end
  elseif stack.is_blueprint_book then
    local inside = stack.get_inventory(defines.inventory.item_main)
    for slot = 1, #inside do
      collect(inside[slot], found)
    end
  end
end

-- A design from one blueprint: its parts, tiles, wires, name, description, icons and snapping.
local function design_from(stack)
  local entities = stack.get_blueprint_entities() or {}
  local tiles = stack.get_blueprint_tiles() or {}
  if #entities == 0 and #tiles == 0 then
    return nil
  end
  -- Blueprint positions are around the middle; a design lies in the area from its corner, with a margin.
  local left, top = math.huge, math.huge
  for _, entity in ipairs(entities) do
    left, top = math.min(left, entity.position.x), math.min(top, entity.position.y)
  end
  for _, tile in ipairs(tiles) do
    left, top = math.min(left, tile.position.x), math.min(top, tile.position.y)
  end
  local shift_x, shift_y = 2 - math.floor(left), 2 - math.floor(top)

  local id = library.next_id()
  local label = stack.label
  library.create(id, library.unused_name(label and label ~= "" and label or "Imported design"))
  local definition = library.read(id)
  local entries, ids = {}, {}
  definition.elements = {}
  definition.trains = {}
  local train_numbers = {}
  for _, entity in ipairs(entities) do
    local prototype = prototypes.entity[entity.name]
    if prototype and world.VEHICLE_TYPES[prototype.type] then
      -- Trains are kept apart from the parts (see world.capture_trains).
      train_numbers[entity.entity_number] = #definition.trains + 1
      local copy = {}
      for key, value in pairs(entity) do
        copy[key] = value
      end
      copy.tags = nil
      copy.position = { x = entity.position.x + shift_x, y = entity.position.y + shift_y }
      definition.trains[#definition.trains + 1] = copy
    end
  end
  for index, train in ipairs(definition.trains) do
    train.entity_number = index
    if train.stock_connections then
      local fixed = {}
      for key, number in pairs(train.stock_connections) do
        fixed[key] = key == "stock" and index or train_numbers[number]
      end
      train.stock_connections = fixed
    end
  end
  for _, entity in ipairs(entities) do
    local prototype = prototypes.entity[entity.name]
    if prototype and world.VEHICLE_TYPES[prototype.type] then
      goto continue
    end
    local element_state = state.from_blueprint_entity(entity)
    element_state.position = { x = element_state.position.x + shift_x, y = element_state.position.y + shift_y }
    local entry = { number = entity.entity_number, wires = entity.wires }
    entries[#entries + 1] = entry
    ids[entry] = lab.new_element_id()
    definition.elements[ids[entry]] = element_state
    ::continue::
  end
  definition.wires = world.wires_between(entries, function(entry)
    return ids[entry]
  end)
  definition.tiles = {}
  for _, tile in ipairs(tiles) do
    definition.tiles[#definition.tiles + 1] = { name = tile.name, x = tile.position.x + shift_x, y = tile.position.y + shift_y }
  end
  definition.description = stack.blueprint_description or ""
  definition.icons = {}
  for _, icon in ipairs(stack.preview_icons or {}) do
    definition.icons[#definition.icons + 1] = { type = icon.signal.type or "item", name = icon.signal.name }
  end
  local grid = stack.blueprint_snap_to_grid
  if grid then
    definition.snap = { x = grid.x, y = grid.y, absolute = stack.blueprint_absolute_snapping or false }
    if definition.snap.absolute then
      local relative = stack.blueprint_position_relative_to_grid
      definition.snap.rx, definition.snap.ry = relative and relative.x or 0, relative and relative.y or 0
    end
  end
  library.write(definition)
  return id
end

-- Makes designs from a blueprint string (a blueprint, or a book of them). Returns the new ids, or nil and a reason
-- key when the text is not a blueprint string.
function exchange.import(text)
  text = (text or ""):gsub("%s+", "")
  if text == "" then
    return nil, "msg-import-empty"
  end
  local inventory = game.create_inventory(1)
  local stack = inventory[1]
  local ok, code = pcall(function()
    return stack.import_stack(text)
  end)
  if not ok or code == 1 or not stack.valid_for_read then
    inventory.destroy()
    return nil, "msg-import-invalid"
  end
  local found = {}
  collect(stack, found)
  local created = {}
  for _, blueprint in ipairs(found) do
    local id = design_from(blueprint)
    if id then
      created[#created + 1] = id
    end
  end
  inventory.destroy()
  if #created == 0 then
    return nil, "msg-import-nothing"
  end
  return created
end

return exchange
