-- Moving designs in and out of the game as blueprint strings and books: a design's blueprint (with its name,
-- icons, description, snapping and circuit wires) is an ordinary blueprint, so it can be shared, kept in the blueprint
-- library ("My blueprints" is synchronised by the game between saves and over Steam) and imported again.
-- A script cannot add to the library itself: the player drops the book there.
local library = require("runtime.library")
local perf = require("runtime.perf")
local lab = require("runtime.lab")
local world = require("runtime.world")
local state = require("runtime.state")

local exchange = {}

-- A stable name for a design that survives sharing: the same design exported from two games has the same uuid, so
-- designs that contain it are linked to it again when imported.
function exchange.uuid_of(id)
  local definition = library.read(id)
  if definition and not definition.uuid then
    local seed = game.surfaces.nauvis and game.surfaces.nauvis.map_gen_settings.seed or 0
    definition.uuid = string.format("%x-%x-%x-%x", seed, game.tick, math.random(0, 2147483647), math.random(0, 2147483647))
    library.write(definition)
  end
  return library.read(id).uuid
end

-- The designs asked for and every design inside them, in the order of their names.
local function with_children(ids)
  local definitions = library.read_all()
  local wanted, order = {}, {}
  local function add(id)
    if definitions[id] and not wanted[id] then
      wanted[id] = true
      order[#order + 1] = id
      for _, link in pairs(definitions[id].children or {}) do
        add(link.definition)
      end
      -- So are the designs a parameter may put in the place of one inside.
      for _, param in ipairs(definitions[id].params or {}) do
        if param.type == "design" then
          if param.default then
            add(param.default)
          end
          for _, option in ipairs(param.options or {}) do
            add(option)
          end
        end
      end
    end
  end
  for _, id in ipairs(ids) do
    add(id)
  end
  local list = {}
  for _, id in ipairs(order) do
    -- (A design that is empty at its defaults, with everything behind a condition, has parts all the same.)
    local stack = library.editing_stack(id)
    if stack and stack.valid_for_read and stack.is_blueprint_setup() then
      list[#list + 1] = id
    end
  end
  table.sort(list, function(a, b)
    return library.read(a).name < library.read(b).name
  end)
  return list
end

-- Everything about a design that its blueprint does not hold: the designs inside it (by uuid, with place and loop), its
-- test parts, its group and snapping. Positions are measured from the top left of the blueprint's parts, which is what
-- an import can find again.
local function meta_of(id, entities)
  local definition = library.read(id)
  local left, top = math.huge, math.huge
  for _, entity in ipairs(entities) do
    left, top = math.min(left, entity.position.x), math.min(top, entity.position.y)
  end
  for _, tile in ipairs(definition.tiles or {}) do
    left, top = math.min(left, tile.x), math.min(top, tile.y)
  end
  local meta = { uuid = exchange.uuid_of(id), group = definition.group, snap = definition.snap, links = {}, tests = {} }
  -- The parameters, and which parts use them (by the ids the parts have in the blueprint's tags). A parameter that names
  -- designs names them by uuid, as the links do.
  if definition.params and #definition.params > 0 then
    meta.params = {}
    for _, param in ipairs(definition.params) do
      local copy = {}
      for key, value in pairs(param) do
        copy[key] = value
      end
      if param.type == "design" then
        copy.default = param.default and exchange.uuid_of(param.default) or nil
        if param.options then
          copy.options = {}
          for index, option in ipairs(param.options) do
            copy.options[index] = exchange.uuid_of(option)
          end
        end
      end
      meta.params[#meta.params + 1] = copy
    end
    meta.bindings = definition.bindings
    meta.param_counter = definition.param_counter
  end
  for link_id, link in pairs(definition.children or {}) do
    meta.links[#meta.links + 1] = { id = link_id, child = exchange.uuid_of(link.definition),
      x = link.position.x - left, y = link.position.y - top, rotation = link.rotation or 0, loop = link.loop,
      params = link.params, when = link.when, design_param = link.design_param }
  end
  table.sort(meta.links, function(a, b)
    return a.id < b.id
  end)
  for _, part in ipairs(definition.tests or {}) do
    local copy = {}
    for key, value in pairs(part) do
      copy[key] = value
    end
    copy.x, copy.y = part.x - left, part.y - top
    meta.tests[#meta.tests + 1] = copy
  end
  return meta
end

-- Puts a design's blueprint, with its data in the tags of its first part, into a stack of a book (or an empty stack).
local function put_blueprint(target, id)
  -- With everything the design has, whatever the conditions of its parameters would leave out.
  target.import_stack(library.editing_stack(id).export_stack())
  local entities = target.get_blueprint_entities()
  if entities and #entities > 0 then
    entities[1].tags = entities[1].tags or {}
    entities[1].tags.lb_meta = meta_of(id, entities)
    target.set_blueprint_entities(entities)
  end
end

-- Puts the designs into a book, one book inside it for each group (a group "Smelting/Iron" is a book "Iron" inside a
-- book "Smelting"). Returns how many blueprints went in.
-- With `spares`, a few empty blueprints are left at the end: a book of every design put in the blueprint library gets the designs made later in them
-- (see blueprint_book.sync; a script can change the records of the library but not add new ones).
local function fill_book(book, ids, label, spares)
  book.set_stack({ name = "blueprint-book", count = 1 })
  book.label = label
  local tree = { designs = {}, groups = {}, order = {} }
  for _, id in ipairs(ids) do
    local node = tree
    for name in (library.read(id).group or ""):gmatch("[^/]+") do
      name = name:match("^%s*(.-)%s*$")
      if name ~= "" then
        if not node.groups[name] then
          node.groups[name] = { designs = {}, groups = {}, order = {} }
          node.order[#node.order + 1] = name
        end
        node = node.groups[name]
      end
    end
    node.designs[#node.designs + 1] = id
  end
  local count = 0
  local function fill(stack, node)
    local inside = stack.get_inventory(defines.inventory.item_main)
    -- A book grows when something is put in it: the new item is the last one in it.
    local function add(item_name)
      local before = 0
      for slot = 1, #inside do
        if inside[slot].valid_for_read then
          before = before + 1
        end
      end
      inside.insert({ name = item_name, count = 1 })
      local seen = 0
      for slot = 1, #inside do
        if inside[slot].valid_for_read then
          seen = seen + 1
          if seen == before + 1 then
            return inside[slot]
          end
        end
      end
    end
    for _, id in ipairs(node.designs) do
      put_blueprint(add("blueprint"), id)
      count = count + 1
    end
    table.sort(node.order)
    for _, name in ipairs(node.order) do
      local slot = add("blueprint-book")
      slot.label = name
      fill(slot, node.groups[name])
    end
  end
  fill(book, tree)
  if spares then
    local inside = book.get_inventory(defines.inventory.item_main)
    for _ = 1, 10 do
      inside.insert({ name = "blueprint", count = 1 })
    end
  end
  return count
end

-- The blueprint string of one design, or of a book holding the given designs (and what they contain); nil when there
-- is none to export.
function exchange.export_string(ids)
  local list = with_children(ids)
  if #list == 0 then
    return nil
  end
  local inventory = game.create_inventory(1)
  local text
  if #list == 1 and #ids == 1 and not (library.read(list[1]).group or ""):find("%S") then
    inventory[1].set_stack({ name = "blueprint", count = 1 })
    put_blueprint(inventory[1], list[1])
  else
    fill_book(inventory[1], list, "Linked Blueprints")
  end
  text = inventory[1].export_stack()
  inventory.destroy()
  return text
end

-- Puts a book of the designs in the player's hand, to be dropped in the blueprint library.
function exchange.give_book(player, ids, spares)
  local list = with_children(ids)
  if #list == 0 then
    return 0
  end
  player.clear_cursor()
  if not player.cursor_stack or player.cursor_stack.valid_for_read then
    return 0
  end
  return fill_book(player.cursor_stack, list, "Linked Blueprints", spares)
end

-- The blueprints inside an item, going through books; each with the labels of the books it lies in.
local function collect(stack, found, path)
  path = path or {}
  if not (stack and stack.valid_for_read) then
    return
  end
  if stack.is_blueprint then
    if stack.is_blueprint_setup() then
      found[#found + 1] = { stack = stack, path = path }
    end
  elseif stack.is_blueprint_book then
    local inside = stack.get_inventory(defines.inventory.item_main)
    local deeper = path
    -- The book that holds everything of an export is not a group; the books inside it are.
    if stack.label and stack.label ~= "" and stack.label ~= "Linked Blueprints" then
      deeper = {}
      for _, name in ipairs(path) do
        deeper[#deeper + 1] = name
      end
      deeper[#deeper + 1] = stack.label
    end
    for slot = 1, #inside do
      collect(inside[slot], found, deeper)
    end
  end
end

-- A design from one blueprint: its parts, tiles, wires, name, description, icons and snapping.
local function design_from(stack, path, context)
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

  -- What an export of this mod added: the data the blueprint cannot hold (see meta_of).
  local meta
  for _, entity in ipairs(entities) do
    if entity.tags and entity.tags.lb_meta then
      meta = entity.tags.lb_meta
      break
    end
  end

  local id = library.next_id()
  local label = stack.label
  library.create(id, library.unused_name(label and label ~= "" and label or "Imported design"))
  local definition = library.read(id)
  local entries, ids = {}, {}
  -- The ids parts had where the blueprint was exported, for the bindings that name them.
  local renamed = {}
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
    -- The parts of the designs inside this one come with those designs, not as parts of this one.
    if meta and entity.tags and entity.tags.lb_el and string.find(entity.tags.lb_el, "/", 1, true) then
      goto continue
    end
    local element_state = state.from_blueprint_entity(entity)
    element_state.position = { x = element_state.position.x + shift_x, y = element_state.position.y + shift_y }
    local entry = { number = entity.entity_number, wires = entity.wires }
    entries[#entries + 1] = entry
    ids[entry] = lab.new_element_id()
    definition.elements[ids[entry]] = element_state
    if entity.tags and entity.tags.lb_el then
      renamed[entity.tags.lb_el] = ids[entry]
    end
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
  -- The group: kept in the data when there is some, else the books the blueprint lay in.
  if meta then
    definition.group = meta.group
    if meta.snap then
      definition.snap = meta.snap
    end
    definition.tests = {}
    for _, part in ipairs(meta.tests or {}) do
      local copy = {}
      for key, value in pairs(part) do
        copy[key] = value
      end
      copy.x, copy.y = part.x + left + shift_x, part.y + top + shift_y
      definition.tests[#definition.tests + 1] = copy
    end
    -- The same design imported again keeps its uuid only when no design here has it.
    local taken = false
    for _, other in pairs(library.read_all()) do
      taken = taken or other.uuid == meta.uuid
    end
    if not taken then
      definition.uuid = meta.uuid
    end
    if meta.params then
      definition.param_counter = meta.param_counter
      definition.params = meta.params
      definition.bindings = {}
      for old, binding in pairs(meta.bindings or {}) do
        if renamed[old] then
          definition.bindings[renamed[old]] = binding
        end
      end
      if next(definition.bindings) == nil then
        definition.bindings = nil
      end
    end
    context.imported[meta.uuid] = id
    context.links[#context.links + 1] = { id = id, meta = meta, left = left + shift_x, top = top + shift_y }
  elseif #path > 0 then
    definition.group = table.concat(path, "/")
  end
  library.write(definition)
  return id
end

-- Makes designs from a blueprint string (a blueprint, or a book of them). Returns the new ids, or nil and a reason
-- key when the text is not a blueprint string.
function exchange.import(text)
  local stage = perf.stages("importing")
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
  stage("reading the string")
  local found = {}
  collect(stack, found)
  stage("finding the blueprints")
  local created = {}
  local context = { imported = {}, links = {} }
  for _, entry in ipairs(found) do
    local id = design_from(entry.stack, entry.path, context)
    if id then
      created[#created + 1] = id
    end
  end
  stage("making the designs")
  -- The designs inside others are linked now that all of them exist: by uuid, to one imported with them or one that was
  -- here already.
  local here = {}
  for id, definition in pairs(library.peek_all()) do
    if definition.uuid then
      here[definition.uuid] = id
    end
  end
  for _, item in ipairs(context.links) do
    local definition = library.read(item.id)
    for _, link in ipairs(item.meta.links or {}) do
      local child = context.imported[link.child] or here[link.child]
      if child and child ~= item.id then
        definition.children[link.id] = { definition = child, rotation = link.rotation,
          position = { x = link.x + item.left, y = link.y + item.top }, loop = link.loop,
          params = link.params, when = link.when, design_param = link.design_param }
      end
    end
    -- A parameter that names designs: their uuids become the designs here.
    for _, param in ipairs(definition.params or {}) do
      if param.type == "design" then
        param.default = param.default and (context.imported[param.default] or here[param.default]) or nil
        if param.options then
          local options = {}
          for _, option in ipairs(param.options) do
            local found = context.imported[option] or here[option]
            if found then
              options[#options + 1] = found
            end
          end
          param.options = options
        end
      end
    end
    library.write(definition)
  end
  inventory.destroy()
  if #created == 0 then
    return nil, "msg-import-nothing"
  end
  return created
end

return exchange
