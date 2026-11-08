-- Moving designs in and out of the game as blueprint strings and books: a design's blueprint (with its name,
-- icons, description, snapping and circuit wires) is an ordinary blueprint, so it can be shared, kept in the blueprint
-- library ("My blueprints" is synchronised by the game between saves and over Steam) and imported again.
-- A script cannot add to the library itself: the player drops the book there.
local library = require("runtime.library")
local perf = require("runtime.perf")
local lab = require("runtime.lab")
local world = require("runtime.world")
local state = require("runtime.state")
local model = require("core.model")
local fingerprint = require("core.fingerprint")
local sync = require("runtime.sync")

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
  local meta = { uuid = exchange.uuid_of(id), version = definition.version, group = definition.group, snap = definition.snap, links = {}, tests = {} }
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
  -- (nothing is written to the library here: what to do with the design is decided first, see exchange.import)
  local base = label and label ~= "" and label or "Imported design"
  local name, number = library.unused_name(base), 1
  while context.names[name] do
    number = number + 1
    name = base .. " " .. number
  end
  context.names[name] = true
  local definition = model.new_definition(id, name)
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
    definition.uuid = meta.uuid
    definition.version = tonumber(meta.version) or 1
    if meta.params then
      definition.param_counter = meta.param_counter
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
  context.pending[id] = definition
  context.order[#context.order + 1] = id
  return id
end

-- Puts the designs a design contains (and the designs a parameter may put in their place) in the place the uuids in its meta say. `resolve(uuid)`
-- gives the id of the design here with that uuid.
local function attach(definition, item, resolve)
  definition.children = {}
  for _, link in ipairs(item.meta.links or {}) do
    local child = resolve(link.child)
    if child and child ~= definition.id then
      definition.children[link.id] = { definition = child, rotation = link.rotation,
        position = { x = link.x + item.left, y = link.y + item.top }, loop = link.loop,
        params = link.params, when = link.when, design_param = link.design_param }
    end
  end
  if item.meta.params then
    definition.params = {}
    for index, param in ipairs(item.meta.params) do
      local entry = {}
      for key, value in pairs(param) do
        entry[key] = value
      end
      if param.type == "design" then
        entry.default = param.default and resolve(param.default) or nil
        if param.options then
          entry.options = {}
          for _, option in ipairs(param.options) do
            local found = resolve(option)
            if found then
              entry.options[#entry.options + 1] = found
            end
          end
        end
      end
      definition.params[index] = entry
    end
  end
end

-- The design here as an import of its export would make it (with new ids), to compare it with a design that comes in: both have been through a
-- blueprint then. `here` gives the id of the design here with a uuid.
local function as_imported(definition_id, here)
  local inventory = game.create_inventory(1)
  local result
  local ok = pcall(function()
    inventory[1].set_stack({ name = "blueprint", count = 1 })
    put_blueprint(inventory[1], definition_id)
    local found = {}
    collect(inventory[1], found)
    if #found == 0 then
      return
    end
    local context = { imported = {}, links = {}, pending = {}, order = {}, names = {} }
    local id = design_from(found[1].stack, found[1].path, context)
    if id and context.links[1] then
      attach(context.pending[id], context.links[1], function(uuid)
        return here[uuid]
      end)
    end
    result = id and context.pending[id]
  end)
  inventory.destroy()
  return ok and result or nil
end

-- What is done with a design that is here already and comes in again with other content:
--   replace  the design here becomes the one that comes in (its placements are brought up to date);
--   both     the one that comes in is kept as a design of its own;
--   skip     the one that comes in is left out.
exchange.DECISIONS = { "replace", "both", "skip" }

-- The designs of an item or string that is read: new ones are made, ones that are here already (the same uuid) and have the same content are
-- left as they are, and ones with other content are a conflict, decided by `options.decisions[uuid]` (or `options.default`). With a conflict
-- undecided nothing is changed and the conflicts are returned (the report's `conflicts`, each { uuid, name, existing, here_version, version }).
-- `options.copies`: every design is made new, even one that is here (for tests of what an export holds).
-- Returns the ids of the designs made, or nil and a reason key; the third value is the report { new, same, replaced, skipped, blocked, conflicts }.
local function run(stack, options)
  options = options or {}
  local stage = perf.stages("importing")
  local found = {}
  collect(stack, found)
  stage("finding the blueprints")
  local context = { imported = {}, links = {}, pending = {}, order = {}, names = {} }
  for _, entry in ipairs(found) do
    design_from(entry.stack, entry.path, context)
  end
  stage("making the designs")
  if #context.order == 0 then
    return nil, "msg-import-nothing"
  end
  local report = { new = 0, same = 0, replaced = 0, skipped = 0, blocked = 0, conflicts = {} }

  -- The designs here with a uuid: the ones the incoming designs can be the same as.
  local here = {}
  if not options.copies then
    for id, definition in pairs(library.peek_all()) do
      if definition.uuid then
        here[definition.uuid] = id
      end
    end
  end
  local function uuid_of(id)
    local definition = context.pending[id] or library.peek(id)
    return definition and definition.uuid or ("id:" .. tostring(id))
  end
  local first = function(uuid)
    return context.imported[uuid] or here[uuid]
  end
  local items = {}
  for _, item in ipairs(context.links) do
    items[item.id] = item
    attach(context.pending[item.id], item, first)
  end

  -- Which incoming design is what: the same as one here, a different version of one here, or new.
  local verdict = {}
  for _, id in ipairs(context.order) do
    local incoming = context.pending[id]
    local existing_id = incoming.uuid and here[incoming.uuid]
    local existing = existing_id and library.peek(existing_id)
    if existing then
      local theirs, ours = fingerprint.of(incoming, uuid_of), fingerprint.of(existing, uuid_of)
      if theirs ~= ours then
        -- The blueprint adds to the settings of a part what it takes for granted (a recipe's quality...), and a design made another way does not
        -- have that: the design here is compared as an import of its export would make it.
        local through = as_imported(existing_id, here)
        if through then
          ours = fingerprint.of(through, uuid_of)
        end
      end
      if theirs == ours then
        verdict[id] = { kind = "same", existing = existing_id }
      else
        verdict[id] = { kind = "conflict", existing = existing_id }
        -- (for tests: what differs)
        if options.debug then
          report.debug = report.debug or {}
          report.debug[existing.name] = { incoming = theirs, here = ours }
        end
      end
    else
      verdict[id] = { kind = "new" }
    end
  end
  stage("comparing with the designs here")

  -- The conflicts are decided before anything is changed.
  local undecided = false
  for _, id in ipairs(context.order) do
    local entry = verdict[id]
    if entry.kind == "conflict" then
      local incoming, existing = context.pending[id], library.peek(entry.existing)
      local choice = options.decisions and options.decisions[incoming.uuid] or options.default
      if choice == "replace" or choice == "both" or choice == "skip" then
        entry.choice = choice
      else
        undecided = true
      end
      report.conflicts[#report.conflicts + 1] = { uuid = incoming.uuid, name = existing.name, existing = entry.existing,
        here_version = existing.version, version = incoming.version }
    end
  end
  if undecided then
    return nil, "msg-import-conflicts", report
  end
  report.conflicts = {}

  -- What happens to each: the id its uuid has afterwards (for the designs that name it).
  local final = {}
  local taken = {}
  for _, definition in pairs(library.peek_all()) do
    if definition.uuid then
      taken[definition.uuid] = true
    end
  end
  for _, id in ipairs(context.order) do
    local incoming, entry = context.pending[id], verdict[id]
    local choice = entry.choice
    local uuid = incoming.uuid
    if entry.kind == "same" or choice == "skip" then
      final[uuid] = entry.existing
      local key = entry.kind == "same" and "same" or "skipped"
      report[key] = report[key] + 1
      entry.drop = true
    elseif choice == "replace" then
      final[uuid] = entry.existing
      if lab.is_open(entry.existing) then
        -- (being edited: the edit would be lost, or its save would undo the import)
        report.blocked = report.blocked + 1
        entry.drop = true
      else
        entry.replace = true
      end
    else
      if uuid then
        final[uuid] = id
        -- (a design of its own that is not the one here, or, as a copy, one that keeps its uuid only when no design has it)
        if choice == "both" or taken[uuid] then
          entry.fresh = true
        end
        taken[uuid] = true
      end
      entry.new = true
    end
  end
  local function resolve(uuid)
    return final[uuid] or here[uuid]
  end

  local created = {}
  local replaced = {}
  for _, id in ipairs(context.order) do
    local incoming, entry = context.pending[id], verdict[id]
    if not entry.drop then
      if items[id] then
        attach(incoming, items[id], resolve)
      end
      if entry.replace then
        local existing = library.read(entry.existing)
        incoming.id, incoming.name, incoming.uuid = existing.id, existing.name, existing.uuid
        incoming.version = (existing.version or 1) + 1
        -- (not into a design that would then hold itself)
        local candidate = library.read_all()
        candidate[incoming.id] = incoming
        local problems = model.validate(candidate, incoming.id)
        if #problems > 0 then
          report.blocked = report.blocked + 1
        else
          library.write(incoming)
          replaced[#replaced + 1] = incoming.id
          report.replaced = report.replaced + 1
        end
      else
        if entry.fresh then
          incoming.uuid = nil
        end
        library.write(incoming)
        created[#created + 1] = id
        report.new = report.new + 1
      end
    end
  end
  stage("writing the designs")
  for _, id in ipairs(replaced) do
    sync.definition_changed(id)
  end
  stage("bringing placements up to date")
  report.created, report.replaced_ids = created, replaced
  return created, nil, report
end

-- Makes designs from a blueprint string (a blueprint, or a book of them). See `run`.
function exchange.import(text, options)
  text = (text or ""):gsub("%s+", "")
  if text == "" then
    return nil, "msg-import-empty"
  end
  local inventory = game.create_inventory(1)
  local ok, code = pcall(function()
    return inventory[1].import_stack(text)
  end)
  if not ok or code == 1 or not inventory[1].valid_for_read then
    inventory.destroy()
    return nil, "msg-import-invalid"
  end
  local created, reason, report = run(inventory[1], options)
  inventory.destroy()
  return created, reason, report
end

-- The same from a blueprint or book that lies somewhere (in the player's hand).
function exchange.import_item(stack, options)
  if not (stack and stack.valid_for_read and (stack.is_blueprint or stack.is_blueprint_book)) then
    return nil, "msg-import-no-item"
  end
  local inventory = game.create_inventory(1)
  inventory[1].set_stack(stack)
  local created, reason, report = run(inventory[1], options)
  inventory.destroy()
  return created, reason, report
end

return exchange
