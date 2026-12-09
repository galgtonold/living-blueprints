-- A stand-in for the game world, for testing what runtime/flow/flow_graph.lua reads from it without a game: a surface holding plain entity tables
-- (belts, splitters, inserters, assembling machines, the mod's supplies and drains), the prototypes they are made from and the few globals the
-- reading touches. Only what the reading uses is there; a field it asks for that the stand-in lacks raises an error naming it, so a new case
-- shows at once what is missing.
--
--   local world = fake_world.new()
--   world:supply(0.5, 0.5, "east", { left = { "iron-plate" }, right = { "iron-plate" } })
--   world:belt(1.5, 0.5, "east") ...
--   local result = world:solve()            -- flow_graph.solve over the whole surface
local fake_world = {}

local NORTH, EAST, SOUTH, WEST = 0, 4, 8, 12
local DIRECTIONS = { north = NORTH, east = EAST, south = SOUTH, west = WEST }
fake_world.DIRECTIONS = DIRECTIONS

-- A table that errors on a field it does not have, naming it (so the stand-in grows only by what the reading needs).
local function strict(what, fields)
  return setmetatable(fields, { __index = function(_, key)
    error("fake world: " .. what .. " has no field '" .. tostring(key) .. "'", 2)
  end })
end
fake_world.strict = strict

-- ---- the globals the reading touches: defines (numbers by name), storage, settings, prototypes
local function install_globals(protos)
  local function enum(name)
    local values, next_value = {}, 100
    return setmetatable(values, { __index = function(t, key)
      next_value = next_value + 1
      rawset(t, key, next_value)
      return next_value
    end, __tostring = function() return name end })
  end
  defines = setmetatable({
    direction = { north = NORTH, northeast = 2, east = EAST, southeast = 6, south = SOUTH, southwest = 10, west = WEST, northwest = 14 },
  }, { __index = function(t, key)
    local value = enum("defines." .. key)
    rawset(t, key, value)
    return value
  end })
  storage = { lb = { supplies = {}, supply_settings = {} } }
  settings = { global = setmetatable({}, { __index = function() return nil end }) }
  prototypes = protos
  game = { tick = 0 }
  helpers = { write_file = function() end }
end

-- ---- prototypes: the vanilla ones a test needs, with only the fields the reading uses
local BELT_SPEED = { ["transport-belt"] = 0.03125, ["fast-transport-belt"] = 0.0625, ["express-transport-belt"] = 0.09375 }
local INSERTERS = {
  -- (rotation and extension speeds of the game's own: see data/base/prototypes/entity/entities.lua)
  ["burner-inserter"] = { rotation_speed = 0.01, extension_speed = 0.0214 },
  ["inserter"] = { rotation_speed = 0.014, extension_speed = 0.03 },
  ["long-handed-inserter"] = { rotation_speed = 0.02, extension_speed = 0.0457, long = true },
  ["fast-inserter"] = { rotation_speed = 0.04, extension_speed = 0.1 },
  ["bulk-inserter"] = { rotation_speed = 0.04, extension_speed = 0.1, bulk = true },
}
local MACHINES = { ["assembling-machine-1"] = 0.5, ["assembling-machine-2"] = 0.75, ["assembling-machine-3"] = 1.25 }
local RECIPES = {
  ["iron-gear-wheel"] = { energy = 0.5, ingredients = { { type = "item", name = "iron-plate", amount = 2 } },
    products = { { type = "item", name = "iron-gear-wheel", amount = 1 } } },
  ["copper-cable"] = { energy = 0.5, ingredients = { { type = "item", name = "copper-plate", amount = 1 } },
    products = { { type = "item", name = "copper-cable", amount = 2 } } },
  ["electronic-circuit"] = { energy = 0.5, ingredients = { { type = "item", name = "iron-plate", amount = 1 }, { type = "item", name = "copper-cable", amount = 3 } },
    products = { { type = "item", name = "electronic-circuit", amount = 1 } } },
}
local ITEMS = { "iron-plate", "copper-plate", "iron-gear-wheel", "copper-cable", "electronic-circuit" }

local function make_prototypes()
  local entity, recipe, item = {}, {}, {}
  for name, speed in pairs(BELT_SPEED) do
    entity[name] = { name = name, type = "transport-belt", belt_speed = speed }
  end
  for name, spec in pairs(INSERTERS) do
    entity[name] = { name = name, type = "inserter", rotation_speed = spec.rotation_speed, extension_speed = spec.extension_speed, bulk = spec.bulk or false,
      inserter_pickup_position = { 0, spec.long and -2 or -1 }, inserter_drop_position = { 0, spec.long and 2.2 or 1.2 } }
  end
  for name, speed in pairs(MACHINES) do
    entity[name] = { name = name, type = "assembling-machine", crafting_speed = speed, crafting_categories = { crafting = true },
      tile_width = 3, tile_height = 3, get_crafting_speed = function() return speed end, get_max_energy_usage = function() return 75000 / 60 end }
  end
  for name, spec in pairs(RECIPES) do
    recipe[name] = { name = name, category = "crafting", energy = spec.energy, ingredients = spec.ingredients, products = spec.products,
      allowed_effects = {}, hidden = false }
  end
  for _, name in ipairs(ITEMS) do
    item[name] = { name = name, type = "item", stack_size = name == "iron-gear-wheel" and 100 or 100, get_spoil_ticks = function() return 0 end,
      spoil_ticks = 0, spoil_result = nil, fuel_value = 0 }
  end
  return {
    entity = entity, recipe = recipe, item = item, fluid = {},
    quality = { normal = { name = "normal", level = 0, speed_multiplier = 1 } },
    mod_data = {}, utility_constants = {},
  }
end

-- ---- the world
local World = {}
World.__index = World

function fake_world.new()
  local protos = make_prototypes()
  install_globals(protos)
  local world = setmetatable({ entities = {}, next_unit = 1, protos = protos }, World)
  world.force = { name = "player", inserter_stack_size_bonus = 0, bulk_inserter_capacity_bonus = 0, belt_stack_size_bonus = 0,
    mining_drill_productivity_bonus = 0 }
  world.surface = world:make_surface()
  return world
end

local function direction_of(direction)
  return type(direction) == "string" and DIRECTIONS[direction] or direction or NORTH
end

-- An entity of the world: the fields every entity has, then its own.
function World:add(name, x, y, direction, fields)
  local prototype = self.protos.entity[name] or { name = name, type = fields and fields.type or name }
  local entity = {
    valid = true, name = name, type = prototype.type, prototype = prototype, unit_number = self.next_unit,
    position = { x = x, y = y }, direction = direction_of(direction), surface = self.surface, force = self.force,
    quality = { name = "normal", level = 0 },
  }
  self.next_unit = self.next_unit + 1
  for key, value in pairs(fields or {}) do
    entity[key] = value
  end
  self.entities[#self.entities + 1] = entity
  return entity
end

function World:belt(x, y, direction, name)
  return self:add(name or "transport-belt", x, y, direction)
end

-- A belt of `count` tiles from (x, y) on in its direction.
function World:belt_run(x, y, direction, count, name)
  local dx = ({ [NORTH] = 0, [EAST] = 1, [SOUTH] = 0, [WEST] = -1 })[direction_of(direction)]
  local dy = ({ [NORTH] = -1, [EAST] = 0, [SOUTH] = 1, [WEST] = 0 })[direction_of(direction)]
  local list = {}
  for i = 0, count - 1 do
    list[#list + 1] = self:belt(x + dx * i, y + dy * i, direction, name)
  end
  return list
end

-- The mod's supply: a belt tile that puts the items set for each lane on (see runtime/parts/supply.lua); `lanes` = { left = {...}, right = {...} },
-- `rate` = { left = n, right = n } (0 or none: as fast as the belt takes them). With no items it is a drain.
function World:supply(x, y, direction, lanes, rate)
  local entity = self:add("lb-supply", x, y, direction, { type = "transport-belt" })
  storage.lb.supply_settings[entity.unit_number] = { left = lanes and lanes.left or {}, right = lanes and lanes.right or {}, rate = rate }
  storage.lb.supplies[entity.unit_number] = { entity = entity }
  return entity
end

-- A splitter facing `direction`, standing across two belt tiles: (x, y) is its middle, on the line between them. `priority` "left" or "right"
-- for its output, `filter` an item name (with a priority side, as the game wants).
function World:splitter(x, y, direction, priority, filter, name)
  name = name or "splitter"
  self.protos.entity[name] = self.protos.entity[name] or { name = name, type = "splitter", belt_speed = 0.03125 }
  return self:add(name, x, y, direction, { splitter_output_priority = priority or "none", splitter_input_priority = "none",
    splitter_filter = filter and { name = filter, quality = "normal", comparator = "=" } or nil })
end

function World:machine(x, y, recipe, name)
  name = name or "assembling-machine-2"
  local entity = self:add(name, x, y, NORTH, { effects = {}, productivity_bonus = 0, speed_bonus = 0 })
  local recipe_prototype = recipe and self.protos.recipe[recipe]
  entity.get_recipe = function() return recipe_prototype, recipe_prototype and { name = "normal" } or nil end
  entity.crafting_speed = self.protos.entity[name].crafting_speed
  return entity
end

-- An inserter facing `direction`: it takes from the tile behind it and drops on the one in front (the game's inserter faces where it drops).
function World:inserter(x, y, direction, name)
  name = name or "inserter"
  local d = direction_of(direction)
  local reach = INSERTERS[name].long and 2 or 1
  local dx = ({ [NORTH] = 0, [EAST] = 1, [SOUTH] = 0, [WEST] = -1 })[d]
  local dy = ({ [NORTH] = -1, [EAST] = 0, [SOUTH] = 1, [WEST] = 0 })[d]
  local entity = self:add(name, x, y, d, {
    pickup_position = { x = x - dx * reach, y = y - dy * reach },
    drop_position = { x = x + dx * (reach + 0.2), y = y + dy * (reach + 0.2) },
    inserter_stack_size_override = 0, inserter_filter_mode = "whitelist", use_filters = false, filter_slot_count = 0,
  })
  entity.get_filter = function() return nil end
  -- (what it takes from and drops on, as the game gives them: whatever stands at those spots, looked up when asked so the order of building does
  -- not matter)
  local world = self
  setmetatable(entity, { __index = function(_, key)
    if key == "pickup_target" then
      return world:entity_at(entity.pickup_position, entity)
    elseif key == "drop_target" then
      return world:entity_at(entity.drop_position, entity)
    end
    return nil
  end })
  return entity
end

-- What stands at a spot (a belt on its tile, a machine anywhere on its footprint), other than `except`.
function World:entity_at(spot, except)
  for _, entity in ipairs(self.entities) do
    if entity ~= except and entity.valid and entity.type ~= "inserter" then
      local half_w = (entity.prototype.tile_width or 1) / 2
      local half_h = (entity.prototype.tile_height or 1) / 2
      if spot.x >= entity.position.x - half_w and spot.x < entity.position.x + half_w and spot.y >= entity.position.y - half_h
          and spot.y < entity.position.y + half_h then
        return entity
      end
    end
  end
  return nil
end

-- ---- the surface
local function inside(position, area)
  local lt = area.left_top or area[1]
  local rb = area.right_bottom or area[2]
  local left, top = lt.x or lt[1], lt.y or lt[2]
  local right, bottom = rb.x or rb[1], rb.y or rb[2]
  return position.x >= left and position.x <= right and position.y >= top and position.y <= bottom
end

local function as_set(value)
  if value == nil then
    return nil
  end
  local set = {}
  for _, v in ipairs(type(value) == "table" and value or { value }) do
    set[v] = true
  end
  return set
end

function World:make_surface()
  local world = self
  local surface = { name = "fake", valid = true, index = 1 }
  function surface.find_entities_filtered(filter)
    local types, names = as_set(filter.type), as_set(filter.name)
    local found = {}
    for _, entity in ipairs(world.entities) do
      local match = entity.valid
      if match and filter.area then
        match = inside(entity.position, filter.area)
      end
      if match and filter.position then
        local p = filter.position
        local px, py = p.x or p[1], p.y or p[2]
        local radius = filter.radius or 0.5
        match = (entity.position.x - px) ^ 2 + (entity.position.y - py) ^ 2 <= radius * radius
      end
      local kind_match = true
      if types then
        kind_match = types[entity.type] == true
      end
      if kind_match and names then
        kind_match = names[entity.name] == true
      end
      if filter.invert and (types or names) then
        kind_match = not kind_match
      end
      if match and kind_match then
        found[#found + 1] = entity
        if filter.limit and #found >= filter.limit then
          break
        end
      end
    end
    return found
  end
  function surface.count_entities_filtered(filter)
    return #surface.find_entities_filtered(filter)
  end
  function surface.find_entity(name, position)
    local px, py = position.x or position[1], position.y or position[2]
    for _, entity in ipairs(world.entities) do
      if entity.valid and entity.name == name and math.abs(entity.position.x - px) < 0.5 and math.abs(entity.position.y - py) < 0.5 then
        return entity
      end
    end
    return nil
  end
  return surface
end

-- The whole of what stands, as an area.
function World:area()
  local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
  for _, entity in ipairs(self.entities) do
    left, top = math.min(left, entity.position.x), math.min(top, entity.position.y)
    right, bottom = math.max(right, entity.position.x), math.max(bottom, entity.position.y)
  end
  return { left_top = { x = left - 3, y = top - 3 }, right_bottom = { x = right + 3, y = bottom + 3 } }
end

function World:solve(options)
  local flow_graph = require("runtime.flow.flow_graph")
  return flow_graph.solve(self.surface, self:area(), options or {})
end

return fake_world
