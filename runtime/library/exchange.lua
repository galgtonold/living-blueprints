-- Moving designs in and out of the game as blueprint strings and books: a design's blueprint (with its name,
-- icons, description, snapping and circuit wires) is an ordinary blueprint, so it can be shared, kept in the blueprint
-- library ("My blueprints" is synchronised by the game between saves and over Steam) and imported again.
-- A script cannot add to the library itself: the player drops the book there.
local library = require("runtime.library.library")
local words = require("runtime.base.words")
local perf = require("runtime.base.perf")
local scratch = require("runtime.base.scratch")
local lab = require("runtime.lab")
local world = require("runtime.placements.world")
local state = require("runtime.base.state")
local model = require("core.model")
local fingerprint = require("core.fingerprint")
local sync = require("runtime.placements.sync")
local sharing = require("runtime.library.sharing")
local expand = require("core.expand")
local core_params = require("core.params")
local plain_params = require("core.plain_params")
local plain_blueprint = require("runtime.library.plain_blueprint")

local exchange = {}

-- A stable name for a design that survives sharing: the same design exported from two games has the same uuid, so
-- designs that contain it are linked to it again when imported.
function exchange.uuid_of(id)
  -- (looked at as stored, not copied: an export asks for it for every design and every link, and copying whole designs for it took seconds)
  local stored = library.peek(id)
  if stored and stored.uuid then
    return stored.uuid
  end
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
  local definitions = library.peek_all()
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
    return library.peek(a).name < library.peek(b).name
  end)
  return list
end

-- Everything about a design that its blueprint does not hold: the designs inside it (by uuid, with place and loop), its
-- test parts, its group and snapping. Positions are measured from the top left of the blueprint's parts, which is what
-- an import can find again.
local function meta_of(id, entities)
  -- (only read: what it holds goes into the blueprint's tags)
  local definition = library.peek(id)
  local left, top = math.huge, math.huge
  for _, entity in ipairs(entities) do
    left, top = math.min(left, entity.position.x), math.min(top, entity.position.y)
  end
  for _, tile in ipairs(definition.tiles or {}) do
    left, top = math.min(left, tile.x), math.min(top, tile.y)
  end
  local meta = { uuid = exchange.uuid_of(id), version = definition.version, group = definition.group, snap = definition.snap, surface = definition.surface,
    links = {}, tests = {} }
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
      x = link.position.x - left, y = link.position.y - top, rotation = link.rotation or 0, mirror = link.mirror or nil, loop = link.loop,
      params = link.params, when = link.when, design_param = link.design_param, part_overrides = link.part_overrides }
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

-- The parts of a design's blueprint as an export has them: everything it holds, and its data (links, parameters, bindings, its uuid) in the tags of
-- its first part. Library and book blueprints that carried that data keep it when the mod brings them up to date (see library.update_blueprints).
function exchange.export_entities(id)
  local source = library.editing_stack(id)
  local entities = source.get_blueprint_entities()
  if entities and #entities > 0 then
    entities[1].tags = entities[1].tags or {}
    entities[1].tags.lb_meta = meta_of(id, entities)
  end
  -- (and the blueprint they come from: its tiles, its label and its snapping go with them)
  return entities, source
end
library.export_entities_hook = exchange.export_entities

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
    for name in (library.peek(id).group or ""):gmatch("[^/]+") do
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
  return scratch.with_blueprint(function(stack)
    if #list == 1 and #ids == 1 and not (library.peek(list[1]).group or ""):find("%S") then
      put_blueprint(stack, list[1])
    else
      fill_book(stack, list, "Living Blueprints")
    end
    return stack.export_stack()
  end)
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
  return fill_book(player.cursor_stack, list, "Living Blueprints", spares)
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
    if stack.label and stack.label ~= "" and stack.label ~= "Living Blueprints"
        and stack.label ~= "Linked Blueprints" then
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

-- The data of an export as the import reads it: text from anywhere, so only what has the shape an export gives is kept (a value of the wrong
-- type would be stored in a design and break the lists and exports that read it later). Returns nil when there is nothing usable (the blueprint is
-- then a plain one).
local function scalars(source)
  local copy = {}
  for key, value in pairs(source) do
    local kind = type(value)
    if type(key) == "string" and (kind == "string" or kind == "number" or kind == "boolean") then
      copy[key] = value
    end
  end
  return copy
end

-- The test parts of the editing area, which a blueprint copied there has among its parts.
local IMPORTED_TEST_PARTS = { ["lb-supply"] = true, ["lb-supply-underground"] = true, ["lb-infinity-pipe"] = true, ["lb-infinity-pipe-h"] = true,
  ["infinity-pipe"] = true,
  ["electric-energy-interface"] = true, ["lb-power-pole"] = true, ["lb-robot-network"] = true, ["lb-infinity-pipe-under-north"] = true, ["lb-infinity-pipe-under-east"] = true,
  ["lb-infinity-pipe-under-south"] = true, ["lb-infinity-pipe-under-west"] = true }

local function plain_table(value)
  return type(value) == "table" and value or nil
end

-- Settings of a test part as plain data (what a supply puts on each lane, an infinity chest's filters, the heat of a heat interface): tables of plain
-- values, not deep and not large; anything else is left out. They are only ever set on the part inside a pcall (see make_test_part), so a shape that
-- does not fit does no harm; left out altogether, an imported design's supplies came without their items.
local function plain_copy(value, depth)
  local kind = type(value)
  if kind == "string" or kind == "number" or kind == "boolean" then
    return value
  end
  if kind ~= "table" or depth > 4 then
    return nil
  end
  local copy, count = {}, 0
  for key, inner in pairs(value) do
    count = count + 1
    if count > 64 then
      break
    end
    if type(key) == "string" or type(key) == "number" then
      copy[key] = plain_copy(inner, depth + 1)
    end
  end
  return copy
end

-- Shapes the parameters, conditions and loops of a design are read in (core/expand.lua, core/params.lua): anything that does not have the shape
-- is left out, since the expansion of a design runs on every placement and would raise an error on it.
local function is_scalar(value)
  local kind = type(value)
  return kind == "string" or kind == "number" or kind == "boolean"
end

local function is_step(value)
  return type(value) == "table" and type(value.x) == "number" and type(value.y) == "number"
end

local function clean_conditions(list)
  if list == nil then
    return nil
  end
  if type(list) ~= "table" then
    return false
  end
  local clean = {}
  for _, condition in ipairs(list) do
    if type(condition) ~= "table" or type(condition.param) ~= "string" or (condition.op ~= nil and type(condition.op) ~= "string")
        or (condition.value ~= nil and not is_scalar(condition.value)) then
      return false
    end
    clean[#clean + 1] = condition
  end
  return clean
end

local function clean_sets(list)
  if list == nil then
    return nil
  end
  if type(list) ~= "table" then
    return false
  end
  local clean = {}
  for _, set in ipairs(list) do
    -- (a value is set into the settings of a part, or its name or quality: not its place or direction)
    if type(set) ~= "table" or type(set.param) ~= "string" or type(set.path) ~= "string"
        or not (set.path == "name" or set.path == "quality" or set.path:sub(1, 9) == "settings.") then
      return false
    end
    -- (the map of a part of the belt family: names to names, or none)
    if set.kind ~= nil and type(set.kind) ~= "string" then
      return false
    end
    -- (what else a slot says, for when it is made again: see params.apply_sets)
    if set.base ~= nil then
      if type(set.base) ~= "table" then
        return false
      end
      for key, value in pairs(set.base) do
        if type(key) ~= "string" or not is_scalar(value) then
          return false
        end
      end
    end
    if set.map ~= nil then
      if type(set.map) ~= "table" then
        return false
      end
      for key, value in pairs(set.map) do
        if type(key) ~= "string" or type(value) ~= "string" then
          return false
        end
      end
    end
    clean[#clean + 1] = set
  end
  return clean
end

local function clean_loop(loop)
  if type(loop) ~= "table" or not (type(loop.id) == "string" or type(loop.id) == "number") or type(loop.index) ~= "number" then
    return nil
  end
  for _, key in ipairs({ "count", "gap" }) do
    if loop[key] ~= nil and type(loop[key]) ~= "number" then
      return nil
    end
  end
  for _, key in ipairs({ "direction", "count_param" }) do
    if loop[key] ~= nil and type(loop[key]) ~= "string" then
      return nil
    end
  end
  if loop.step ~= nil and not is_step(loop.step) then
    return nil
  end
  local grid = loop.grid
  if grid ~= nil then
    if type(grid) ~= "table" or not (type(grid.id) == "string" or type(grid.id) == "number") or type(grid.row) ~= "number"
        or (grid.rows ~= nil and type(grid.rows) ~= "number") or (grid.rows_param ~= nil and type(grid.rows_param) ~= "string")
        or (grid.step ~= nil and not is_step(grid.step)) then
      return nil
    end
  end
  return loop
end

local function clean_bindings(bindings)
  if type(bindings) ~= "table" then
    return nil
  end
  local clean = {}
  for id, binding in pairs(bindings) do
    local when, sets = nil, nil
    if type(id) == "string" and type(binding) == "table" then
      when, sets = clean_conditions(binding.when), clean_sets(binding.sets)
    end
    if type(id) == "string" and type(binding) == "table" and when ~= false and sets ~= false then
      clean[id] = binding
    end
  end
  return next(clean) ~= nil and clean or nil
end

local function plain_data(value, depth)
  if is_scalar(value) then
    return true
  end
  if type(value) ~= "table" or depth <= 0 then
    return false
  end
  for key, item in pairs(value) do
    if not (type(key) == "string" or type(key) == "number") or not plain_data(item, depth - 1) then
      return false
    end
  end
  return true
end

local PARAM_KINDS = { recipe = true, item = true, fluid = true, signal = true, entity = true, quality = true, number = true, boolean = true, choice = true, design = true }
local NAME_KINDS = { recipe = true, item = true, fluid = true, signal = true, entity = true, quality = true }

local function scalar_list(value, strings_only)
  if type(value) ~= "table" then
    return nil
  end
  local list = {}
  for _, item in ipairs(value) do
    if type(item) ~= "string" and (strings_only or type(item) ~= "number") then
      return nil
    end
    list[#list + 1] = item
  end
  return list
end

-- A parameter as the lists, the editor and the expansion read it: the fields it has by its kind, each of the type it is read as. Returns nil when it
-- is none (the kind is not one, or a field has the wrong type).
local function clean_param(param)
  if not PARAM_KINDS[param.type] then
    return nil
  end
  local kind = param.type
  local clean = { id = param.id, name = param.name, type = kind }
  local default = param.default
  if default ~= nil then
    if kind == "number" then
      clean.default = type(default) == "number" and default or nil
    elseif kind == "boolean" then
      clean.default = type(default) == "boolean" and default or nil
    elseif kind == "choice" then
      clean.default = is_scalar(default) and default or nil
    else
      -- (the name of a prototype or design: one the game here does not have is no default)
      local good = type(default) == "string"
      if good and NAME_KINDS[kind] and core_params.known and not core_params.known(kind, default, param) then
        good = false
      end
      clean.default = good and default or nil
    end
  end
  if kind == "number" then
    for _, key in ipairs({ "min", "max" }) do
      if param[key] ~= nil then
        if type(param[key]) ~= "number" then
          return nil
        end
        clean[key] = param[key]
      end
    end
    if param.integer ~= nil then
      clean.integer = param.integer == true
    end
    if param.formula ~= nil then
      if type(param.formula) ~= "string" then
        return nil
      end
      clean.formula = param.formula
    end
  elseif kind == "choice" or kind == "design" then
    if param.options ~= nil then
      clean.options = scalar_list(param.options, kind == "design")
      if clean.options == nil then
        return nil
      end
    end
  elseif NAME_KINDS[kind] then
    -- (the buildings a building parameter allows, when its maker narrowed them: see gui/params.lua)
    if param.options ~= nil then
      clean.options = scalar_list(param.options, true)
      if clean.options == nil then
        return nil
      end
    end
    if param.categories ~= nil then
      clean.categories = scalar_list(param.categories, true)
      if clean.categories == nil then
        return nil
      end
    end
    if param.entity_type ~= nil then
      if type(param.entity_type) ~= "string" then
        return nil
      end
      clean.entity_type = param.entity_type
    end
    -- (what a quality is of: see lab/params.lua)
    if kind == "quality" and (param.target == "building" or param.target == "recipe" or param.target == "filter") then
      clean.target = param.target
    end
  end
  -- The rules a parameter is worked out by: conditions on other parameters and the value each gives.
  if param.rules ~= nil then
    if type(param.rules) ~= "table" then
      return nil
    end
    local rules = {}
    for _, rule in ipairs(param.rules) do
      local when = type(rule) == "table" and clean_conditions(rule.when)
      -- (a rule whose value is not chosen yet - a new rule of a recipe, item or design parameter without a default - is kept without one; a rule
      -- that makes no sense is left out alone. Refusing the whole parameter dropped every parameter of the design with it.)
      if when and (rule.value == nil or type(rule.value) == "string" or type(rule.value) == "number" or type(rule.value) == "boolean") then
        rules[#rules + 1] = { when = when, value = rule.value }
      end
    end
    clean.rules = #rules > 0 and rules or nil
  end
  return clean
end

local function sanitize_meta(meta)
  if type(meta) ~= "table" or type(meta.uuid) ~= "string" then
    return nil
  end
  local clean = { uuid = meta.uuid, version = tonumber(meta.version) or 1, links = {}, tests = {} }
  if type(meta.group) == "string" then
    clean.group = meta.group
  end
  -- (where it is built: see lab.apply_location)
  if type(meta.surface) == "string" then
    clean.surface = meta.surface
  end
  local snap = meta.snap
  if type(snap) == "table" and type(snap.x) == "number" and type(snap.y) == "number" then
    clean.snap = { x = snap.x, y = snap.y, absolute = snap.absolute == true,
      rx = type(snap.rx) == "number" and snap.rx or nil, ry = type(snap.ry) == "number" and snap.ry or nil }
  end
  for _, link in ipairs(plain_table(meta.links) or {}) do
    if type(link) ~= "table" or type(link.x) ~= "number" or type(link.y) ~= "number" or type(link.id) ~= "string" or type(link.child) ~= "string" then
      return nil
    end
    local when = clean_conditions(link.when)
    local values = nil
    if type(link.params) == "table" and plain_data(link.params, 3) then
      values = link.params
      for _, binding in pairs(values) do
        if type(binding) ~= "table" or (binding.param ~= nil and type(binding.param) ~= "string") or (binding.value ~= nil and not is_scalar(binding.value)) then
          values = nil
          break
        end
      end
    end
    -- (what the design changes of the parts of this one: a direction and a name each, nothing else)
    local part_overrides
    if type(link.part_overrides) == "table" then
      part_overrides = {}
      for part_id, changed in pairs(link.part_overrides) do
        if type(part_id) == "string" and type(changed) == "table" then
          part_overrides[part_id] = { name = type(changed.name) == "string" and changed.name or nil,
            direction = type(changed.direction) == "number" and changed.direction or nil,
            recipe = type(changed.recipe) == "string" and changed.recipe or nil, removed = changed.removed == true or nil }
        end
      end
    end
    clean.links[#clean.links + 1] = { id = link.id, child = link.child, x = link.x, y = link.y,
      rotation = type(link.rotation) == "number" and link.rotation or 0, mirror = link.mirror == true or nil, loop = clean_loop(link.loop), params = values,
      when = when or nil, design_param = type(link.design_param) == "string" and link.design_param or nil, part_overrides = part_overrides }
  end
  for _, part in ipairs(plain_table(meta.tests) or {}) do
    if type(part) ~= "table" or type(part.x) ~= "number" or type(part.y) ~= "number" then
      return nil
    end
    local kept = scalars(part)
    kept.data = type(part.data) == "table" and plain_copy(part.data, 1) or nil
    clean.tests[#clean.tests + 1] = kept
  end
  if type(meta.params) == "table" then
    local params = {}
    for _, param in ipairs(meta.params) do
      if type(param) ~= "table" or type(param.id) ~= "string" or type(param.name) ~= "string" or type(param.type) ~= "string" then
        params = nil
        break
      end
      local clean_one = clean_param(param)
      -- (one parameter that makes no sense is left out alone: the others, and what is bound to them, stay)
      if clean_one then
        params[#params + 1] = clean_one
      end
    end
    if params and #params > 0 then
      clean.params = params
      clean.bindings = clean_bindings(meta.bindings)
      -- A name or quality is set only by a parameter that holds one (an entity or a quality): any other text would name a prototype that is not
      -- there, which the game refuses with an error where the part is built.
      local kind_of = {}
      for _, param in ipairs(params) do
        kind_of[param.id] = param.type
      end
      for _, binding in pairs(clean.bindings or {}) do
        if binding.sets then
          local kept = {}
          for _, set in ipairs(binding.sets) do
            local kind = kind_of[set.param]
            local fits = (set.path ~= "name" or kind == "entity") and (set.path ~= "quality" or kind == "quality")
            if fits and kind ~= nil then
              kept[#kept + 1] = set
            end
          end
          binding.sets = kept
        end
      end
      clean.param_counter = tonumber(meta.param_counter)
    end
  end
  return clean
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
  meta = sanitize_meta(meta)

  -- A blueprint the mod keeps up to date itself (a design's blueprint, in the hand or in the blueprint library) is the design that is here already.
  if not meta and #entities > 0 then
    local own = true
    for _, entity in ipairs(entities) do
      own = own and entity.tags ~= nil and entity.tags.lb_def ~= nil and not library.foreign(entity.tags)
    end
    if own then
      return nil
    end
  end

  local id = library.next_id()
  local label = stack.label
  -- (nothing is written to the library here: what to do with the design is decided first, see exchange.import)
  local base = label and label ~= "" and label or words.name("imported")
  local name, number = library.unused_name(base), 1
  while context.names[name] do
    number = number + 1
    name = library.unused_name(base .. " " .. number)
  end
  context.names[name] = true
  local definition = model.new_definition(id, name)
  local entries, ids = {}, {}
  -- The ids parts had where the blueprint was exported, for the bindings that name them.
  local renamed = {}
  definition.elements = {}
  definition.trains = {}
  local imported_tests = {}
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
    -- A blueprint copied in the editing area, test parts and all (no data of the mod with it): its supplies, infinity pipes and power interface are
    -- the design's test parts again, set as they were (the tag a copy keeps, see supply.tag_blueprint), not parts of the design; they came as parts,
    -- and the supplies without their items.
    -- (the game's own infinity pipe only when a copy from the editing area tagged it: one in a plain blueprint, from the map editor say, is a part
    -- like any other)
    local tagged_test = not (entity.name == "infinity-pipe" and not (entity.tags and entity.tags.lb_supply))
    if not meta and IMPORTED_TEST_PARTS[entity.name] and tagged_test then
      local settings = entity.tags and plain_copy(entity.tags.lb_supply, 0) or {}
      local data = {}
      if settings.kind == "belt" then
        data.supply = { left = settings.left, right = settings.right, stack = settings.stack, rate = settings.rate, fresh = settings.fresh }
      elseif settings.kind == "pipe" or (entity.infinity_settings and entity.infinity_settings.name) then
        -- (a pipe kept full has no rate: it is set by its filter, as when it was read, see read_test_part)
        local fluid = settings.fluid or entity.infinity_settings.name
        data.fluid, data.rate = fluid, tonumber(settings.rate) or 0
        data.filter = { name = fluid, percentage = 1, mode = "exactly" }
      elseif entity.name == "electric-energy-interface" then
        data.grid = true
      end
      if entity.name == "lb-supply-underground" then
        data.loader_type = entity.type
      end
      imported_tests[#imported_tests + 1] = { name = entity.name, x = entity.position.x + shift_x, y = entity.position.y + shift_y,
        direction = entity.direction or 0, data = data }
      goto continue
    end
    local element_state = state.from_blueprint_entity(entity)
    element_state.position = { x = element_state.position.x + shift_x, y = element_state.position.y + shift_y }
    local entry = { number = entity.entity_number, wires = entity.wires }
    entries[#entries + 1] = entry
    ids[entry] = lab.new_element_id()
    definition.elements[ids[entry]] = element_state
    -- (other mods' tags of the part, as the blueprint has them: see state.foreign_tags)
    local foreign = state.foreign_tags(entity.tags)
    if foreign then
      definition.element_tags = definition.element_tags or {}
      definition.element_tags[ids[entry]] = foreign
    end
    if entity.tags and entity.tags.lb_el then
      renamed[entity.tags.lb_el] = ids[entry]
    end
    ::continue::
  end
  definition.wires = world.wires_between(entries, function(entry)
    return ids[entry]
  end)
  if #imported_tests > 0 then
    definition.tests = imported_tests
  end
  -- (the game's own parameters of a plain blueprint become the design's; nothing was chosen, so those that stand for no item yet start empty)
  local parameters = not meta and plain_blueprint.parameters(stack)
  local translated = parameters and plain_blueprint.translate(parameters, definition.elements)
  if translated then
    definition.elements = plain_params.emptied(translated, definition.elements)
    definition.params, definition.bindings, definition.param_counter = translated.params, translated.bindings, #translated.params
    context.notes[#context.notes + 1] = { name = name, notes = translated.notes }
  end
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
    definition.surface = meta.surface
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
      definition.children[link.id] = { definition = child, rotation = link.rotation, mirror = link.mirror or nil,
        position = { x = link.x + item.left, y = link.y + item.top }, loop = link.loop,
        params = link.params, when = link.when, design_param = link.design_param, part_overrides = link.part_overrides }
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
    local context = { imported = {}, links = {}, pending = {}, order = {}, names = {}, notes = {} }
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

-- A design that replaces another keeps the ids the parts and links of the other had where they are the same (the same building at the same place):
-- the placements of the design follow the ids, so they change what differs in place instead of taking every part down and building it again.
-- Returns false when the design would then lie outside the area the editor keeps (it is then not replaced).
function exchange.keep_ids(incoming, existing)
  -- An import lays a design out from its own corner, so the whole of it lies somewhere else than the design it replaces: it is moved back to
  -- where that one lies. The move that makes most things coincide is the one: parts (by name), designs inside (by design) and tiles (by name),
  -- found from some of them.
  local function points(definition)
    local list = {}
    local ids = {}
    for id in pairs(definition.elements or {}) do
      ids[#ids + 1] = id
    end
    table.sort(ids)
    for _, id in ipairs(ids) do
      local element = definition.elements[id]
      list[#list + 1] = { group = "e/" .. element.name .. "/" .. (element.direction or 0), x = element.position.x, y = element.position.y }
    end
    local link_ids = {}
    for id in pairs(definition.children or {}) do
      link_ids[#link_ids + 1] = id
    end
    table.sort(link_ids)
    for _, id in ipairs(link_ids) do
      local link = definition.children[id]
      list[#list + 1] = { group = "l/" .. tostring(link.definition), x = link.position.x, y = link.position.y }
    end
    for _, tile in ipairs(definition.tiles or {}) do
      list[#list + 1] = { group = "t/" .. tile.name, x = tile.x, y = tile.y }
    end
    return list
  end
  local by_group, votes, best, best_votes = {}, {}, nil, 0
  for _, point in ipairs(points(existing)) do
    by_group[point.group] = by_group[point.group] or {}
    by_group[point.group][#by_group[point.group] + 1] = point
  end
  local mine = points(incoming)
  for index = 1, math.min(#mine, 60) do
    local point = mine[index]
    for _, other in ipairs(by_group[point.group] or {}) do
      local key = string.format("%g,%g", other.x - point.x, other.y - point.y)
      votes[key] = (votes[key] or 0) + 1
      if votes[key] > best_votes then
        best, best_votes = { x = other.x - point.x, y = other.y - point.y }, votes[key]
      end
    end
  end
  if not best then
    -- (nothing in common: the corners are put on each other)
    local left, top = fingerprint.origin(incoming)
    local old_left, old_top = fingerprint.origin(existing)
    best = { x = old_left - left, y = old_top - top }
  end
  if best.x ~= 0 or best.y ~= 0 then
    for _, element in pairs(incoming.elements or {}) do
      element.position = { x = element.position.x + best.x, y = element.position.y + best.y }
    end
    for _, tile in ipairs(incoming.tiles or {}) do
      tile.x, tile.y = tile.x + best.x, tile.y + best.y
    end
    for _, link in pairs(incoming.children or {}) do
      link.position = { x = link.position.x + best.x, y = link.position.y + best.y }
    end
    for _, part in ipairs(incoming.tests or {}) do
      part.x, part.y = part.x + best.x, part.y + best.y
    end
    for _, train in ipairs(incoming.trains or {}) do
      if train.position then
        train.position = { x = train.position.x + best.x, y = train.position.y + best.y }
      end
    end
  end
  -- (the editor keeps designs from a margin of 38 tiles before the corner of their slot)
  local low = -36
  local left, top = fingerprint.origin(incoming)
  if left < low or top < low then
    return false
  end
  local old_left, old_top = 0, 0
  left, top = 0, 0
  local by_key = {}
  for id, element in pairs(existing.elements or {}) do
    local key = fingerprint.key(element, old_left, old_top)
    if not by_key[key] then
      by_key[key] = id
    end
  end
  local renamed, used = {}, {}
  for id, element in pairs(incoming.elements or {}) do
    local target = by_key[fingerprint.key(element, left, top)]
    if target and not used[target] then
      renamed[id], used[target] = target, true
    end
  end
  local function name_of(id)
    return renamed[id] or id
  end
  local elements = {}
  for id, element in pairs(incoming.elements or {}) do
    elements[name_of(id)] = element
  end
  incoming.elements = elements
  for _, wire in ipairs(incoming.wires or {}) do
    wire.a, wire.b = name_of(wire.a), name_of(wire.b)
  end
  if incoming.bindings then
    local bindings = {}
    for id, binding in pairs(incoming.bindings) do
      bindings[name_of(id)] = binding
    end
    incoming.bindings = bindings
  end
  -- the links
  local link_by_key = {}
  for link_id, link in pairs(existing.children or {}) do
    local key = fingerprint.link_key(link, old_left, old_top)
    if not link_by_key[key] then
      link_by_key[key] = link_id
    end
  end
  local children, taken, unmatched = {}, {}, {}
  for link_id, link in pairs(incoming.children or {}) do
    local target = link_by_key[fingerprint.link_key(link, left, top)]
    if target and not taken[target] then
      children[target], taken[target] = link, true
    else
      unmatched[#unmatched + 1] = link_id
    end
  end
  -- (ids of links are made in the game that made the link, so two games may use one id for different links)
  table.sort(unmatched)
  for _, link_id in ipairs(unmatched) do
    local id, number = link_id, 1
    while children[id] do
      id = link_id .. "_i" .. number
      number = number + 1
    end
    children[id] = incoming.children[link_id]
  end
  incoming.children = children
  return true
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
  local context = { imported = {}, links = {}, pending = {}, order = {}, names = {}, notes = {} }
  for _, entry in ipairs(found) do
    design_from(entry.stack, entry.path, context)
  end
  stage("making the designs")
  if #context.order == 0 then
    return nil, "msg-import-nothing"
  end
  local report = { new = 0, same = 0, replaced = 0, skipped = 0, blocked = 0, conflicts = {} }

  -- The designs here with a uuid: the ones the incoming designs can be the same as.
  -- (what another player keeps private is not seen: it is neither matched nor linked to)
  local here = {}
  if not options.copies then
    for id, definition in pairs(library.peek_all()) do
      if definition.uuid and sharing.visible(definition, options.player) then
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

  -- A design is expanded once, with its own values, before anything is written: a design whose parameters, conditions or loops the expansion cannot
  -- read is imported without them (and not at all when it fails still), so that no placement of it ever raises an error.
  local candidate_all = {}
  for other_id, other in pairs(library.peek_all()) do
    candidate_all[other_id] = other
  end
  for pending_id, pending in pairs(context.pending) do
    candidate_all[pending_id] = pending
  end
  local function expands(id)
    return pcall(expand.local_elements, candidate_all, id)
  end
  local usable = {}
  for _, id in ipairs(context.order) do
    local ok = expands(id)
    if not ok and items[id] then
      local meta = items[id].meta
      meta.params, meta.bindings = nil, nil
      for _, link in ipairs(meta.links or {}) do
        link.loop, link.when, link.params, link.design_param = nil, nil, nil, nil
      end
      context.pending[id].params, context.pending[id].bindings = nil, nil
      attach(context.pending[id], items[id], first)
      ok = expands(id)
    end
    if ok then
      usable[#usable + 1] = id
    else
      context.pending[id] = nil
      candidate_all[id] = nil
    end
  end
  context.order = usable
  if #usable == 0 then
    return nil, "msg-import-invalid"
  end

  -- Which incoming design is what: the same as one here, a different version of one here, or new.
  local verdict = {}
  local seen_uuid = {}
  for _, id in ipairs(context.order) do
    local incoming = context.pending[id]
    local existing_id = incoming.uuid and here[incoming.uuid]
    local existing = existing_id and library.peek(existing_id)
    if existing and seen_uuid[incoming.uuid] then
      -- (the same design twice in a book: the first is the one that counts)
      verdict[id] = { kind = "same", existing = existing_id }
    elseif existing then
      seen_uuid[incoming.uuid] = true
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
      local opening = false
      for _, ctx in pairs(storage.lb.lab and storage.lb.lab.opening or {}) do
        opening = opening or ctx.definition_id == entry.existing
      end
      -- (a design that holds it and is being opened counts too)
      for _, ctx in pairs(storage.lb.lab and storage.lb.lab.opening or {}) do
        opening = opening or sync.depends_on(library.peek_all(), ctx.definition_id, entry.existing)
      end
      if opening or lab.is_open(entry.existing) or lab.container_open(entry.existing) then
        -- (being edited, or inside a design that is: the edit would be lost, or its save would undo the import)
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
  -- The designs that are new go in first, so that a design replaced afterwards can hold them.
  for _, id in ipairs(context.order) do
    local incoming, entry = context.pending[id], verdict[id]
    if not entry.drop and not entry.replace then
      if items[id] then
        attach(incoming, items[id], resolve)
      end
      if entry.fresh then
        incoming.uuid = nil
      end
      library.write(incoming)
      created[#created + 1] = id
      report.new = report.new + 1
    end
  end
  for _, id in ipairs(context.order) do
    local incoming, entry = context.pending[id], verdict[id]
    if not entry.drop and entry.replace then
      if items[id] then
        attach(incoming, items[id], resolve)
      end
      local existing = library.read(entry.existing)
      local before = library.read(entry.existing)
      local fits = exchange.keep_ids(incoming, existing)
      incoming.id, incoming.name, incoming.uuid, incoming.group = existing.id, existing.name, existing.uuid, existing.group
      incoming.version = (existing.version or 1) + 1
      incoming.ask_params = existing.ask_params
      -- (not into a design that would then hold itself)
      local candidate = {}
      for other_id, other in pairs(library.peek_all()) do
        candidate[other_id] = other
      end
      candidate[incoming.id] = incoming
      local problems = model.validate(candidate, incoming.id)
      if not fits or #problems > 0 then
        report.blocked = report.blocked + 1
      else
        -- (what it was is kept as a version of it, as at a save)
        library.write(incoming, true)
        replaced[#replaced + 1] = incoming.id
        report.replaced = report.replaced + 1
        -- (what it was, for taking the import back)
        report.before = report.before or {}
        report.before[#report.before + 1] = before
      end
    end
  end
  stage("writing the designs")
  for _, id in ipairs(replaced) do
    -- (the figures kept of the design before are not the new one's: its placements count it at full speed until it is opened in the editor)
    if storage.lb.summaries then
      storage.lb.summaries[id] = nil
    end
    local ok, err = pcall(sync.definition_changed, id)
    if not ok then
      log("living-blueprints: bringing placements up to date after an import failed: " .. tostring(err))
    end
  end
  stage("bringing placements up to date")
  report.created, report.replaced_ids = created, replaced
  for _, entry in ipairs(context.notes) do
    plain_blueprint.tell(options.player, entry.name, entry.notes)
  end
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
  local ok, created, reason, report = pcall(run, inventory[1], options)
  inventory.destroy()
  if not ok then
    log("living-blueprints: import failed: " .. tostring(created))
    return nil, "msg-import-invalid"
  end
  return created, reason, report
end

-- The same from a blueprint or book that lies somewhere (in the player's hand).
function exchange.import_item(stack, options)
  if not (stack and stack.valid_for_read and (stack.is_blueprint or stack.is_blueprint_book)) then
    return nil, "msg-import-no-item"
  end
  local inventory = game.create_inventory(1)
  inventory[1].set_stack(stack)
  local ok, created, reason, report = pcall(run, inventory[1], options)
  inventory.destroy()
  if not ok then
    log("living-blueprints: import failed: " .. tostring(created))
    return nil, "msg-import-invalid"
  end
  return created, reason, report
end

return exchange
