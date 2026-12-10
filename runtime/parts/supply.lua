-- The test parts that make or take away what a design is tried with, served by script:
--
--  * The supply: a belt tile (see data.lua). The item chosen for a lane is put on that lane as fast as the belt takes
--    it; in a lane with no item chosen everything that comes in is taken away. Put at the start of a belt it feeds the
--    belt, at the end it drains it.
--  * The infinity pipe: with a fluid chosen it holds that fluid (the game's own infinity pipe does that); with none
--    chosen it takes away all the fluid that comes in.
--
--  * The shoreline pump of the editing area: it is fed the fluid chosen for it (water at first), wherever it stands.
--  * The mining drill of the editing area: the ore (or the fluid spring) under it is chosen, as the ground has none.
--
-- None of them has a window in the game for this, so parts/supply.lua keeps what they are set to and gui/supply.lua shows the
-- settings.
local supply = {}

local LAB_SURFACE = "living-blueprints-lab"
local FLUID_AMOUNT = 1000
local RICH = 1000000 -- what a solid resource tile of the editing area holds
local SPRING = 300000 -- what a fluid spring holds (full yield)
-- The hidden ground under the editing area's floor that lets a drill be built anywhere there (see data-final-fixes.lua): not an ore of any drill.
local FLOOR_ORE = "lb-floor-ore"
supply.FLOOR_ORE = FLOOR_ORE

local NAME = "lb-supply"
local PIPE = "lb-infinity-pipe"
-- The infinity pipe joins front and back only (see data.lua): this one runs north to south, the other east to west.
local PIPE_H = "lb-infinity-pipe-h"
supply.NAME = NAME
-- The underground supply (see data.lua): a supply too, served the same way.
local UNDERGROUND = "lb-supply-underground"
supply.UNDERGROUND = UNDERGROUND
supply.NAMES = { NAME, UNDERGROUND }
function supply.is_supply(name)
  return name == NAME or name == UNDERGROUND
end
supply.PIPE = PIPE
supply.PIPE_H = PIPE_H

-- The underground infinity pipes (see data.lua), by the way their underground side faces.
local UNDER = { north = "lb-infinity-pipe-under-north", east = "lb-infinity-pipe-under-east", south = "lb-infinity-pipe-under-south",
  west = "lb-infinity-pipe-under-west" }
supply.PIPE_UNDER = UNDER
-- Every infinity pipe of the editing area, by name.
supply.PIPES = { PIPE, PIPE_H, UNDER.north, UNDER.east, UNDER.south, UNDER.west }

-- The game's infinity pipe built in the editing area (from its item, which the mod's pipes are placed by) made the mod's: the game's own joins on all
-- four sides, and is left as it is for the map editor and other mods. Its filter comes along. Returns the mod's pipe, or nil when nothing was done.
function supply.own_pipe(entity)
  if not (entity and entity.valid and entity.name == "infinity-pipe") then
    return nil
  end
  local surface, position, force, direction = entity.surface, entity.position, entity.force, entity.direction
  local filter = entity.get_infinity_pipe_filter()
  entity.destroy()
  local pipe = surface.create_entity({ create_build_effect_smoke = false, name = PIPE, position = position, force = force, direction = direction, raise_built = false })
  if pipe and filter then
    pcall(pipe.set_infinity_pipe_filter, filter)
  end
  return pipe
end
local PIPE_SET = {}
for _, name in ipairs(supply.PIPES) do
  PIPE_SET[name] = true
end

function supply.is_pipe(name)
  return PIPE_SET[name] == true
end

-- The infinity pipe turned the other way: the same pipe, set to the same fluid, now joined east to west or north to
-- south. Returns the new entity.
function supply.turn_pipe(entity)
  local fluid = entity.get_infinity_pipe_filter()
  local surface, position, force = entity.surface, entity.position, entity.force
  local name = entity.name == PIPE and PIPE_H or PIPE
  entity.destroy()
  local turned = surface.create_entity({ create_build_effect_smoke = false, name = name, position = position, force = force, raise_built = false })
  if turned then
    if fluid then
      turned.set_infinity_pipe_filter(fluid)
    end
    supply.register(turned)
  end
  return turned
end

local LANE_ITEMS = 3 -- items a lane can hold, taking turns

local function registry()
  storage.lb.supplies = storage.lb.supplies or {}
  return storage.lb.supplies
end

local function settings()
  storage.lb.supply_settings = storage.lb.supply_settings or {}
  return storage.lb.supply_settings
end

-- A supply that is never served (one of a copy built out of sight to work out its figures, see flow/variants.lua): what it is set to is kept, it is
-- only off the list of those served every tick; `forget` drops its settings too, when it goes.
function supply.idle(entity)
  if entity and entity.valid and entity.unit_number then
    registry()[entity.unit_number] = nil
  end
end

function supply.forget(entity)
  if entity and entity.valid and entity.unit_number then
    registry()[entity.unit_number] = nil
    settings()[entity.unit_number] = nil
  end
end

-- Remembers a supply or an infinity pipe so it is served every few ticks.
function supply.register(entity)
  if not (entity and entity.valid) then
    return
  end
  if supply.is_supply(entity.name) or supply.is_pipe(entity.name) then
    registry()[entity.unit_number] = { entity = entity, turn = { 0, 0 } }
  elseif entity.surface.name == LAB_SURFACE and entity.type == "asteroid-collector" then
    -- An asteroid collector of the editing area (no asteroids fly by there) is given chunks: it is kept stocked, as a source of them.
    settings()[entity.unit_number] = settings()[entity.unit_number] or { collector = true }
    registry()[entity.unit_number] = { entity = entity, turn = { 0, 0 } }
  elseif entity.name == "lb-robot-network" then
    -- The robots of the rest of the world (see data.lua): the chests of its network are served, see serve_robots.
    registry()[entity.unit_number] = { entity = entity, turn = { 0, 0 } }
  elseif entity.surface.name == LAB_SURFACE and supply.is_requester(entity) then
    -- (the stand-in for a platform's hub takes what inserters put in through an unseen proxy over it: see data-final-fixes.lua)
    local proxy = nil
    if entity.name == "lb-platform-hub" and prototypes.entity["lb-platform-hub-proxy"] then
      proxy = entity.surface.find_entities_filtered({ name = "lb-platform-hub-proxy", position = entity.position, limit = 1 })[1]
      proxy = proxy or entity.surface.create_entity({ create_build_effect_smoke = false, name = "lb-platform-hub-proxy", position = entity.position, force = entity.force,
        raise_built = false })
      if proxy then
        proxy.proxy_target_entity = entity
        proxy.proxy_target_inventory = defines.inventory.cargo_landing_pad_main
      end
    end
    -- A requester chest of the editing area has what it asks for, as the figures take it to (nobody's robots bring it there): it is kept filled,
    -- until that is switched off in the panel beside its window.
    settings()[entity.unit_number] = settings()[entity.unit_number] or { requester = true, fill = true }
    registry()[entity.unit_number] = { entity = entity, turn = { 0, 0 }, proxy = proxy }
  elseif entity.surface.name == LAB_SURFACE and (entity.type == "offshore-pump" or entity.type == "mining-drill") then
    -- Pumps and drills of the editing area start with water, or with the ground their kind of drill works on.
    local fresh = settings()[entity.unit_number] == nil
    if entity.type == "offshore-pump" then
      -- (what the seas of the place the design is built for hold, see supply.location_fluid: it is chosen in the pump's window)
      settings()[entity.unit_number] = settings()[entity.unit_number] or { fluid = supply.location_fluid(storage.lb.lab_location) }
      registry()[entity.unit_number] = { entity = entity, turn = { 0, 0 } }
    elseif fresh then
      settings()[entity.unit_number] = { drill = true }
      -- On ore already (a drill dragged on from another): the ore is spread over its whole area, so the next one of the drag
      -- finds ore under it too and the game keeps placing.
      supply.set_drill_resource(entity, supply.drill_resource(entity) or supply.default_resource(entity))
    end
  end
end

-- What a shoreline pump pumps where a design is built (`name`, a planet, "space-platform" or nil for Nauvis): the fluid of the tiles of that planet's
-- map that hold one, the most of them (lava on Vulcanus, heavy oil on Fulgora, ammoniacal solution on Aquilo); otherwise water, or in a game whose
-- mods have none, the first fluid there is.
local location_fluids = {}
function supply.location_fluid(name)
  name = name or "nauvis"
  if location_fluids[name] == nil then
    local counts = {}
    pcall(function()
      local location = prototypes.space_location[name]
      local tiles = location and location.map_gen_settings and location.map_gen_settings.autoplace_settings
        and location.map_gen_settings.autoplace_settings.tile and location.map_gen_settings.autoplace_settings.tile.settings
      for tile_name in pairs(tiles or {}) do
        local tile = prototypes.tile[tile_name]
        local fluid = tile and tile.fluid
        if fluid then
          counts[fluid.name] = (counts[fluid.name] or 0) + 1
        end
      end
    end)
    local best
    for fluid, count in pairs(counts) do
      if not best or count > counts[best] or (count == counts[best] and fluid < best) then
        best = fluid
      end
    end
    location_fluids[name] = best or (prototypes.fluid["water"] and "water") or next(prototypes.fluid) or false
  end
  return location_fluids[name] or nil
end

-- A requester or buffer chest (one that asks the logistic network for items).
function supply.is_requester(entity)
  -- (the stand-in for a platform's hub keeps what it asks for too: see data-final-fixes.lua)
  if entity.name == "lb-platform-hub" then
    return true
  end
  if entity.type ~= "logistic-container" then
    return false
  end
  local ok, mode = pcall(function()
    return entity.prototype.logistic_mode
  end)
  return ok and (mode == "requester" or mode == "buffer")
end

-- Whether a requester chest of the editing area is kept filled, and the items it is not filled with (the design brings those itself).
function supply.requester_fill(entity)
  local stored = settings()[entity.unit_number] or {}
  return stored.fill ~= false, stored.skip or {}
end

function supply.set_requester_fill(entity, fill, skip)
  if not (entity and entity.valid and supply.is_requester(entity)) then
    return false
  end
  local stored = settings()[entity.unit_number] or { requester = true }
  stored.requester, stored.fill = true, fill and true or false
  if skip ~= nil then
    stored.skip = next(skip) and skip or nil
  end
  settings()[entity.unit_number] = stored
  registry()[entity.unit_number] = registry()[entity.unit_number] or { entity = entity, turn = { 0, 0 } }
  return true
end

-- Has a requester chest ask for `items` (name -> the count a craft takes; asked for as a stack, at least five crafts' worth) that it does not
-- ask for yet, and keeps it filled with what it asks for except `skip` (name -> true). Returns how many requests it added.
function supply.request_for(chest, items, skip)
  local added = 0
  pcall(function()
    local asked = {}
    for _, filter in pairs(chest.get_requester_point().filters or {}) do
      asked[filter.name] = true
    end
    local sections = chest.get_logistic_sections()
    local section = sections.get_section(1) or sections.add_section()
    local names = {}
    for name in pairs(items) do
      names[#names + 1] = name
    end
    table.sort(names)
    for _, name in ipairs(names) do
      local item = prototypes.item[name]
      if item and not asked[name] then
        local slot = section.filters_count + 1
        section.set_slot(slot, { value = { name = name, quality = "normal" }, min = math.max(items[name] * 5, item.stack_size) })
        added = added + 1
      end
    end
  end)
  supply.set_requester_fill(chest, true, skip)
  return added
end

-- The chunks an asteroid collector of the editing area is given: those its chunk filter lets in (set in its own window, as on a platform), or
-- every kind of asteroid chunk there is when it has none.
local chunk_names
function supply.collector_chunks(entity)
  local stored = settings()[entity.unit_number] or {}
  if stored.chunks then
    return stored.chunks
  end
  local filtered = {}
  pcall(function()
    for slot = 1, entity.filter_slot_count do
      -- (the chunk's prototype, whose name is the chunk item's)
      local filter = entity.get_filter(slot)
      local name = filter and (type(filter) == "string" and filter or filter.name)
      if type(name) == "string" and prototypes.item[name] and not filtered[name] then
        filtered[name] = true
        filtered[#filtered + 1] = name
      end
    end
  end)
  if #filtered > 0 then
    table.sort(filtered)
    return filtered
  end
  if not chunk_names then
    chunk_names = {}
    for name in pairs(prototypes.item) do
      if name:match("%-asteroid%-chunk$") then
        chunk_names[#chunk_names + 1] = name
      end
    end
    table.sort(chunk_names)
  end
  return chunk_names
end

local function stock_collector(entity)
  pcall(function()
    local output = entity.get_inventory(defines.inventory.asteroid_collector_output)
    local chunks = supply.collector_chunks(entity)
    -- (chunks its filter no longer lets in are taken out: it would not have caught them)
    local wanted = {}
    for _, name in ipairs(chunks) do
      wanted[name] = true
    end
    for _, item in ipairs(output.get_contents()) do
      if not wanted[item.name] then
        output.remove({ name = item.name, quality = item.quality, count = item.count })
      end
    end
    if #chunks <= 1 then
      for _, name in ipairs(chunks) do
        local have = output.get_item_count(name)
        if have < 5 then
          output.insert({ name = name, count = 5 - have })
        end
      end
      return
    end
    -- (with several kinds, they take turns: all of them kept there, what takes from the collector took the first one only, again and again)
    if output.get_item_count() < 3 then
      storage.lb.chunk_turn = storage.lb.chunk_turn or {}
      local turn = (storage.lb.chunk_turn[entity.unit_number] or 0) % #chunks + 1
      storage.lb.chunk_turn[entity.unit_number] = turn
      output.insert({ name = chunks[turn], count = 5 })
    end
  end)
end

supply.stock_collector = stock_collector

-- Every second: the requester chests of the editing area that are kept filled get what they ask for (what the design brings itself excepted).
-- The robots of the rest of the world (the test robot network, see data.lua), as the figures take robots to work: at once, and as many as it
-- takes. A provider chest of its network hands the requester chests what they ask for and lack; what no requester of the network asks for is
-- taken away, and a storage chest is emptied, as robots would take it to storage elsewhere. (What no provider holds, requesters get from
-- outside: see fill_requester.)
local function serve_robots(port)
  local network = port.logistic_network
  if not network then
    return
  end
  local wanted = {}
  for _, chest in ipairs(network.requesters or {}) do
    if chest.valid and chest.type == "logistic-container" then
      local inventory = chest.get_inventory(defines.inventory.chest)
      for _, filter in pairs(chest.get_requester_point().filters or {}) do
        if filter.name and (filter.count or 0) > 0 and prototypes.item[filter.name] then
          local quality = filter.quality or "normal"
          local key = filter.name .. "/" .. quality
          wanted[key] = wanted[key] or {}
          local missing = filter.count - inventory.get_item_count({ name = filter.name, quality = quality })
          table.insert(wanted[key], { inventory = inventory, missing = math.max(0, missing) })
        end
      end
    end
  end
  for _, chest in ipairs(network.providers or {}) do
    local ok, mode = pcall(function()
      return chest.valid and chest.type == "logistic-container" and chest.prototype.logistic_mode
    end)
    if ok and (mode == "passive-provider" or mode == "active-provider" or mode == "storage") then
      local inventory = chest.get_inventory(defines.inventory.chest)
      for _, stack in ipairs(inventory.get_contents()) do
        local quality = stack.quality or "normal"
        local takers = mode ~= "storage" and wanted[stack.name .. "/" .. quality]
        if takers then
          local left = stack.count
          for _, taker in ipairs(takers) do
            local give = math.min(left, taker.missing)
            if give > 0 then
              local put = taker.inventory.insert({ name = stack.name, quality = quality, count = give })
              if put > 0 then
                inventory.remove({ name = stack.name, quality = quality, count = put })
                taker.missing, left = taker.missing - put, left - put
              end
            end
          end
        else
          inventory.remove({ name = stack.name, quality = quality, count = stack.count })
        end
      end
    end
  end
end

local function fill_requester(entity)
  local fill, skip = supply.requester_fill(entity)
  if not fill then
    return
  end
  pcall(function()
    local hub = entity.name == "lb-platform-hub"
    local inventory = entity.get_inventory(hub and defines.inventory.cargo_landing_pad_main or defines.inventory.chest)
    local asked = {}
    for _, filter in pairs(entity.get_requester_point().filters or {}) do
      asked[filter.name .. "/" .. (filter.quality or "normal")] = true
    end
    if hub then
      -- (a hub takes in what the platform makes: what it does not ask for is taken away, so it never fills up)
      for _, stack in ipairs(inventory.get_contents()) do
        if not asked[stack.name .. "/" .. (stack.quality or "normal")] then
          inventory.remove({ name = stack.name, quality = stack.quality, count = stack.count })
        end
      end
    end
    for _, filter in pairs(entity.get_requester_point().filters or {}) do
      if filter.name and not skip[filter.name] and (filter.count or 0) > 0 and prototypes.item[filter.name] then
        local quality = filter.quality or "normal"
        local have = inventory.get_item_count({ name = filter.name, quality = quality })
        if have < filter.count then
          inventory.insert({ name = filter.name, quality = quality, count = filter.count - have })
        end
      end
    end
  end)
end
supply.fill_requester = fill_requester

-- What a supply is set to: { left = { {name}... }, right = { ... } } (each item with a share of 1, for the way
-- a design's test parts are kept).
function supply.read(entity)
  local stored = settings()[entity.unit_number] or {}
  local result = { left = {}, right = {}, stack = { left = 1, right = 1 }, rate = { left = 0, right = 0 }, fresh = { left = 1, right = 1 } }
  for _, side in ipairs({ "left", "right" }) do
    for _, name in ipairs(stored[side] or {}) do
      result[side][#result[side] + 1] = { name = name, share = 1 }
    end
    result.stack[side] = stored.stack and stored.stack[side] or 1
    result.rate[side] = stored.rate and stored.rate[side] or 0
    result.fresh[side] = stored.fresh and stored.fresh[side] or 1
  end
  return result
end

local MAX_STACK = 4

local function stack_of(value)
  return math.max(1, math.min(MAX_STACK, math.floor(tonumber(value) or 1)))
end
supply.MAX_STACK = MAX_STACK

-- A rate as it is kept: items (or units of fluid) a second, 0 for "as fast as it is taken".
local function rate_of(value)
  local number = tonumber(value) or 0
  if number ~= number or number < 0 then
    return 0
  end
  return math.min(number, 100000)
end

-- How fresh a supply puts its items on, as it is kept: 1 is fresh, 0 spoiled (only items that spoil are put on less than fresh).
local function fresh_of(value)
  local number = tonumber(value) or 1
  if number ~= number then
    return 1
  end
  return math.max(0, math.min(1, number))
end
supply.fresh_of = fresh_of

-- Sets what a supply puts on each lane: lists of { name } (or of names), up to three items for a lane, the stack on each lane, the
-- items a second on each lane ({ left, right }; 0 or nothing: as fast as the belt takes them) and how fresh it puts them on ({ left, right },
-- 1 fresh; nothing: as before).
function supply.configure(entity, left, right, stack, rate, fresh)
  local function names(list)
    local out = {}
    for _, item in ipairs(list or {}) do
      local name = type(item) == "table" and item.name or item
      if name and #out < LANE_ITEMS then
        out[#out + 1] = name
      end
    end
    return out
  end
  -- The stack on each lane: how many items lie together on the belt (the belt stack size), 1 unless asked for.
  local previous = settings()[entity.unit_number]
  local kept = stack or (previous and previous.stack) or {}
  local kept_rate = rate or (previous and previous.rate) or {}
  local kept_fresh = fresh or (previous and previous.fresh) or {}
  settings()[entity.unit_number] = { left = names(left), right = names(right),
    stack = { left = stack_of(kept.left), right = stack_of(kept.right) },
    rate = { left = rate_of(kept_rate.left), right = rate_of(kept_rate.right) },
    fresh = { left = fresh_of(kept_fresh.left), right = fresh_of(kept_fresh.right) } }
  supply.register(entity)
  return true
end

-- The fluid an infinity pipe is set to, or nil when it drains.
function supply.pipe_fluid(entity)
  local filter = entity.get_infinity_pipe_filter()
  return filter and filter.name or nil
end

-- Units of fluid a second an infinity pipe puts out (0: it holds the fluid, so whatever is taken is replaced at once).
function supply.pipe_rate(entity)
  local stored = settings()[entity.unit_number]
  return stored and stored.rate or 0
end

-- A pipe with a rate does not keep itself full as the game's infinity pipe does: its filter only takes away what is above full ("at most"),
-- and this module feeds it what the rate allows, a little every tick, so what leaves it can never be more than the rate.
function supply.set_pipe_fluid(entity, fluid, rate)
  rate = rate_of(rate == nil and supply.pipe_rate(entity) or rate)
  if fluid and rate > 0 then
    entity.set_infinity_pipe_filter({ name = fluid, percentage = 1, mode = "at-most" })
    settings()[entity.unit_number] = { rate = rate }
  elseif fluid then
    entity.set_infinity_pipe_filter({ name = fluid, percentage = 1, mode = "exactly" })
    settings()[entity.unit_number] = nil
  else
    entity.set_infinity_pipe_filter(nil)
    settings()[entity.unit_number] = nil
  end
  supply.register(entity)
end

-- The fluid a shoreline pump is fed, or nil when it gets none.
function supply.pump_fluid(entity)
  local stored = settings()[entity.unit_number]
  return stored and stored.fluid or nil
end

function supply.pump_rate(entity)
  local stored = settings()[entity.unit_number]
  return stored and stored.rate or 0
end

function supply.set_pump_rate(entity, rate)
  local stored = settings()[entity.unit_number] or {}
  stored.rate = rate_of(rate)
  settings()[entity.unit_number] = stored
  supply.register(entity)
end

function supply.set_pump_fluid(entity, fluid)
  local stored = settings()[entity.unit_number] or {}
  if stored.fluid ~= fluid then
    pcall(entity.clear_fluid_inside)
  end
  stored.fluid = fluid
  settings()[entity.unit_number] = stored
  supply.register(entity)
end

-- The tiles a mining drill digs in, as an area; a drill of fluid takes the spring on the one tile under its middle.
local function dig_area(entity)
  local radius = entity.prototype.mining_drill_radius or 0.5
  local x, y = entity.position.x, entity.position.y
  return { { x - radius, y - radius }, { x + radius, y + radius } }
end

-- The tiles under a building, as tile numbers: left, top, and one past right and bottom.
local function footprint(entity)
  local box = entity.prototype.collision_box
  local x, y = entity.position.x, entity.position.y
  return math.floor(x + box.left_top.x + 0.05), math.floor(y + box.left_top.y + 0.05),
    math.ceil(x + box.right_bottom.x - 0.05), math.ceil(y + box.right_bottom.y - 0.05)
end

-- The resource under a mining drill (under the drill itself first, then in the ground it digs), or nil.
function supply.drill_resource(entity)
  local left, top, right, bottom = footprint(entity)
  for _, area in ipairs({ { { left, top }, { right, bottom } }, dig_area(entity) }) do
    for _, found in pairs(entity.surface.find_entities_filtered({ type = "resource", area = area })) do
      if found.name ~= FLOOR_ORE then
        return found.name
      end
    end
  end
  return nil
end

-- What a drill is given at first: iron ore for drills of ore, crude oil for those of fluid.
function supply.default_resource(entity)
  local categories = entity.prototype.resource_categories or {}
  if categories["basic-solid"] then
    return "iron-ore"
  elseif categories["basic-fluid"] then
    return "crude-oil"
  end
  for category in pairs(categories) do
    for name, resource in pairs(prototypes.get_entity_filtered({ { filter = "type", type = "resource" } })) do
      if resource.resource_category == category and name ~= FLOOR_ORE then
        return name
      end
    end
  end
  return nil
end

-- Lays the hidden ground under the editing area's floor again in `area` (where a drill went), while it is laid there (see lab/ground.lua): on
-- the floor's own tiles, where there is no ground yet and no other drill digs (it would dig it).
function supply.lay_floor_ore(surface, area, gone)
  if surface.name ~= LAB_SURFACE or not prototypes.entity[FLOOR_ORE] then
    return
  end
  local within = false
  for _, laid in pairs(storage.lb.floor_ore and storage.lb.floor_ore.laid or {}) do
    local box = laid.area
    if area[1][1] < box.right_bottom.x and area[2][1] > box.left_top.x and area[1][2] < box.right_bottom.y and area[2][2] > box.left_top.y then
      within = true
      break
    end
  end
  if not within then
    return
  end
  local diggers = {}
  local reach = 6
  for _, drill in pairs(surface.find_entities_filtered({ type = "mining-drill", area = { { area[1][1] - reach, area[1][2] - reach },
      { area[2][1] + reach, area[2][2] + reach } } })) do
    if drill ~= gone then
      diggers[#diggers + 1] = dig_area(drill)
    end
  end
  for x = math.floor(area[1][1] + 0.01), math.ceil(area[2][1] - 0.01) - 1 do
    for y = math.floor(area[1][2] + 0.01), math.ceil(area[2][2] - 0.01) - 1 do
      local cx, cy = x + 0.5, y + 0.5
      local dug = false
      for _, other in ipairs(diggers) do
        if cx > other[1][1] and cx < other[2][1] and cy > other[1][2] and cy < other[2][2] then
          dug = true
          break
        end
      end
      if not dug and surface.get_tile(x, y).name:find("^lb%-floor%-")
          and surface.count_entities_filtered({ type = "resource", position = { cx, cy }, radius = 0.4 }) == 0 then
        surface.create_entity({ name = FLOOR_ORE, position = { cx, cy }, amount = 1, raise_built = false })
      end
    end
  end
end

-- Takes a part of the editing area away without a trace (a design cleared or discarded); a drill gives the hidden ground of the floor back where
-- it dug, so a drill can be built there again.
function supply.destroy_part(entity)
  if not (entity and entity.valid) then
    return
  end
  if entity.type == "mining-drill" and entity.surface.name == LAB_SURFACE then
    local surface = entity.surface
    local left, top, right, bottom = footprint(entity)
    local area = dig_area(entity)
    entity.destroy()
    supply.lay_floor_ore(surface, { { math.min(left, area[1][1]), math.min(top, area[1][2]) },
      { math.max(right, area[2][1]), math.max(bottom, area[2][2]) } })
    return
  end
  entity.destroy()
end

-- Whether another mining drill stands over `position`.
local function under_other_drill(surface, position, entity)
  for _, other in pairs(surface.find_entities_filtered({ type = "mining-drill", position = position })) do
    if other ~= entity then
      return true
    end
  end
  return false
end

-- Puts `name` under a mining drill: on the tiles under the drill itself only, which is where nobody sees it, and clears
-- other ground in the area it digs (except what lies under another drill). Returns false and the reason when the drill
-- cannot work this resource. What was laid here is remembered, to go again with the drill (see supply.drill_removed).
function supply.set_drill_resource(entity, name)
  local surface = entity.surface
  local area = dig_area(entity)
  local resource = name and prototypes.entity[name]
  if resource and not (entity.prototype.resource_categories or {})[resource.resource_category] then
    return false, "category"
  end
  local stored = settings()[entity.unit_number] or {}
  local before = stored.laid or {}
  local laid, present = {}, {}
  local left, top, right, bottom = footprint(entity)
  local function inside(x, y)
    return x >= left and x < right and y >= top and y < bottom
  end
  for _, old in pairs(surface.find_entities_filtered({ type = "resource", area = area })) do
    local x, y = math.floor(old.position.x), math.floor(old.position.y)
    local key = x .. ":" .. y
    if old.name == name or (not inside(x, y) and under_other_drill(surface, old.position, entity)) then
      present[key] = old.name == name
      if old.name == name and before[key] then
        laid[key] = true
      end
    else
      old.destroy()
    end
  end
  if resource then
    if resource.infinite_resource or resource.resource_category == "basic-fluid" then
      local here = surface.find_entities_filtered({ type = "resource", name = name, position = entity.position, radius = 0.5 })
      if #here == 0 then
        surface.create_entity({ create_build_effect_smoke = false, name = name, position = entity.position, amount = SPRING, raise_built = false })
        laid.spring = true
      elseif before.spring then
        laid.spring = true
      end
    else
      for x = left, right - 1 do
        for y = top, bottom - 1 do
          local key = x .. ":" .. y
          if not present[key] then
            surface.create_entity({ create_build_effect_smoke = false, name = name, position = { x = x + 0.5, y = y + 0.5 }, amount = RICH, raise_built = false })
            laid[key] = true
          end
        end
      end
    end
  end
  settings()[entity.unit_number] = { drill = true, laid = laid }
  supply.wake_drills(surface, area)
  return true
end

-- A drill that goes takes with it the ground that was laid for it.
function supply.drill_removed(entity)
  local stored = entity and entity.valid and entity.type == "mining-drill" and settings()[entity.unit_number]
  if not stored then
    return
  end
  settings()[entity.unit_number] = nil
  for key in pairs(stored.laid or {}) do
    local position = entity.position
    if key == "spring" then
      for _, old in pairs(entity.surface.find_entities_filtered({ type = "resource", position = position, radius = 0.5 })) do
        old.destroy()
      end
    else
      local x, y = string.match(key, "^(-?%d+):(-?%d+)$")
      for _, old in pairs(entity.surface.find_entities_filtered({ type = "resource", position = { tonumber(x) + 0.5, tonumber(y) + 0.5 }, radius = 0.4 })) do
        old.destroy()
      end
    end
  end
  -- The ore under the drill goes with it too, whoever laid it (a drill made from a pasted blueprint found it there already), except what lies
  -- under another drill.
  -- (the editing area has no ore of its own, so what lies where the drill digs, under no other drill, was laid for drills)
  if entity.prototype.mining_drill_radius and entity.surface.name == LAB_SURFACE then
    for _, old in pairs(entity.surface.find_entities_filtered({ type = "resource", area = dig_area(entity) })) do
      if old.valid and not under_other_drill(entity.surface, old.position, entity) then
        old.destroy()
      end
    end
    -- (and the hidden ground of the floor comes back, so a drill can be built there again)
    local left, top, right, bottom = footprint(entity)
    local area = dig_area(entity)
    supply.lay_floor_ore(entity.surface, { { math.min(left, area[1][1]), math.min(top, area[1][2]) },
      { math.max(right, area[2][1]), math.max(bottom, area[2][2]) } }, entity)
  end
  supply.wake_drills(entity.surface, dig_area(entity))
end

-- A drill looks for its ore when it is built or moved, not when ore appears or goes under it: moving it to where it stands
-- makes it look again. Every drill near the changed ground does, not only the one that was set (the others share it).
function supply.wake_drills(surface, area)
  local reach = 4
  for _, drill in pairs(surface.find_entities_filtered({ type = "mining-drill",
      area = { { area[1][1] - reach, area[1][2] - reach }, { area[2][1] + reach, area[2][2] + reach } } })) do
    pcall(drill.teleport, drill.position)
  end
end

-- What a supply or infinity part is set to, as plain data to keep on a blueprint (nil for any other building).
function supply.settings_of(entity)
  if not (entity and entity.valid) then
    return nil
  end
  if supply.is_supply(entity.name) then
    local read = supply.read(entity)
    local function names(list)
      local out = {}
      for _, item in ipairs(list) do out[#out + 1] = item.name end
      return out
    end
    return { kind = "belt", left = names(read.left), right = names(read.right), stack = read.stack, rate = read.rate, fresh = read.fresh }
  elseif supply.is_pipe(entity.name) then
    return { kind = "pipe", fluid = supply.pipe_fluid(entity), rate = supply.pipe_rate(entity) }
  elseif entity.type == "offshore-pump" and entity.surface.name == LAB_SURFACE then
    return { kind = "pump", fluid = supply.pump_fluid(entity), rate = supply.pump_rate(entity) }
  elseif entity.type == "mining-drill" and entity.surface.name == LAB_SURFACE then
    return { kind = "drill", resource = supply.drill_resource(entity) }
  elseif entity.surface.name == LAB_SURFACE and supply.is_requester(entity) then
    local fill, skip = supply.requester_fill(entity)
    return { kind = "requester", fill = fill, skip = next(skip) and skip or nil }
  end
  return nil
end

-- Sets a building to what `data` (from supply.settings_of) says. Returns whether it applied.
function supply.apply_settings(entity, data)
  if not (entity and entity.valid and type(data) == "table") then
    return false
  end
  if data.kind == "belt" and supply.is_supply(entity.name) then
    return supply.configure(entity, data.left, data.right, data.stack, data.rate, data.fresh)
  elseif data.kind == "pipe" and supply.is_pipe(entity.name) then
    supply.set_pipe_fluid(entity, data.fluid, data.rate)
    return true
  elseif data.kind == "pump" and entity.type == "offshore-pump" then
    supply.set_pump_fluid(entity, data.fluid)
    supply.set_pump_rate(entity, data.rate)
    return true
  elseif data.kind == "drill" and entity.type == "mining-drill" and data.resource then
    supply.set_drill_resource(entity, data.resource)
    return true
  elseif data.kind == "requester" and entity.surface.name == LAB_SURFACE and supply.is_requester(entity) then
    -- (only in the editing area: in the world the robots bring what it asks for)
    local skip = {}
    for name, value in pairs(type(data.skip) == "table" and data.skip or {}) do
      if type(name) == "string" and value == true then
        skip[name] = true
      end
    end
    return supply.set_requester_fill(entity, data.fill ~= false, skip)
  end
  return false
end

-- A blueprint made of parts in the editing area keeps what each supply, pipe, pump and drill is set to (as a tag), so a copy pasted
-- later is set the same.
function supply.tag_blueprint(stack, mapping)
  if not (stack and stack.valid_for_read and mapping) then
    return
  end
  if mapping.get then
    mapping = mapping.get()
  end
  for index, entity in pairs(mapping) do
    local data = entity.valid and supply.settings_of(entity)
    if data then
      stack.set_blueprint_entity_tag(index, "lb_supply", data)
    end
  end
end

-- Settings copied from `source` to `destination` (Shift+right click, Shift+left click): the resource under a drill, the
-- fluid of a pump, the items of a supply. Returns whether the pair is one of those parts.
function supply.paste(source, destination)
  if not (source and source.valid and destination and destination.valid) then
    return false
  end
  if destination.surface.name ~= LAB_SURFACE then
    return false
  end
  if supply.is_supply(source.name) and supply.is_supply(destination.name) or (supply.is_pipe(source.name) and supply.is_pipe(destination.name)) then
    return supply.apply_settings(destination, supply.settings_of(source))
  elseif source.type == "mining-drill" and destination.type == "mining-drill" then
    local name = supply.drill_resource(source)
    if name then
      supply.set_drill_resource(destination, name)
    end
    return true
  elseif source.type == "offshore-pump" and destination.type == "offshore-pump" then
    supply.set_pump_fluid(destination, supply.pump_fluid(source))
    return true
  end
  return false
end

-- A supply can stand where an underground belt of a tiled design comes from, or goes to, in the next copy: right behind an underground exit that
-- has no entrance, facing the same way, it puts its items into that exit as if they came up from below; right after an underground entrance that
-- has no exit, facing the same way, it takes away what goes down there. Then neither half of the underground has to be part of the design.
-- Looked for again every second (what stands around changes when the player builds).
local DIRECTION_VECTOR = { [0] = { 0, -1 }, [4] = { 1, 0 }, [8] = { 0, 1 }, [12] = { -1, 0 } }
-- (the step one tile ahead for each of the four main directions; placements/map.lua and flow/flow_validation.lua use it too, and none changes it)
supply.DIRECTION_VECTOR = DIRECTION_VECTOR
local COUPLE_TICKS = 60
-- The underground of that kind (output ahead, `sign` 1; input behind, -1) the supply stands in for the other half of: the first underground
-- facing the same way along the line, if it has no other half and the supply is within its reach, as the other half would be. (What lies
-- between, a belt the underground passes under, does not matter.)
local SEARCH = 10
local function underground_along(entity, sign, kind)
  local vector = DIRECTION_VECTOR[entity.direction]
  if not vector then
    return nil
  end
  for step = 1, SEARCH do
    local found = entity.surface.find_entities_filtered({ type = "underground-belt", direction = entity.direction, limit = 1,
      position = { entity.position.x + vector[1] * step * sign, entity.position.y + vector[2] * step * sign } })[1]
    if found then
      local reach = found.prototype.max_underground_distance or 5
      if found.belt_to_ground_type == kind and not found.underground_belt_neighbour and step <= reach then
        return found
      end
      return nil
    end
  end
  return nil
end
supply.underground_along = underground_along

function supply.coupled(entity, tick)
  local entry = registry()[entity.unit_number]
  if not entry then
    return nil
  end
  tick = tick or game.tick
  local held = entry.coupled
  if entry.coupled_at and tick - entry.coupled_at < COUPLE_TICKS and (not held or (held.entity.valid and not held.entity.underground_belt_neighbour)) then
    return held
  end
  entry.coupled_at = tick
  local as = entity.name == UNDERGROUND and entity.belt_to_ground_type or nil
  -- (a plain supply that a belt runs into is the drain of that belt, nothing more: in a row of tiled undergrounds it stood a few tiles behind the
  -- next copy's exit, and was taken to feed it)
  if not as and #entity.belt_neighbours.inputs > 0 then
    entry.coupled = nil
    return nil
  end
  local exit = as ~= "output" and underground_along(entity, 1, "output")
  if exit then
    entry.coupled = { entity = exit, kind = "feeds" }
  else
    local entrance = as ~= "input" and underground_along(entity, -1, "input") or nil
    entry.coupled = entrance and { entity = entrance, kind = "drains" } or nil
  end
  return entry.coupled
end

-- Whether an item spoils (kept: asked for every item a supply puts on).
local spoiling = {}
local function spoils(name)
  local known = spoiling[name]
  if known == nil then
    local prototype = prototypes.item[name]
    local ok, ticks = pcall(function() return prototype and prototype.get_spoil_ticks() end)
    known = ok and ticks ~= nil and ticks > 0 or false
    spoiling[name] = known
  end
  return known
end

local function serve_belt(entry, tick)
  local entity = entry.entity
  local stored = settings()[entity.unit_number] or {}
  local coupled = supply.coupled(entity, tick)
  local elapsed = tick - (entry.last or tick)
  entry.last = tick
  entry.tokens = entry.tokens or { 0, 0 }
  for lane, side in ipairs({ "left", "right" }) do
    -- (feeding an exit: its lane is the one filled, the same side as the supply's own, as both face the same way)
    local line = (coupled and coupled.kind == "feeds") and coupled.entity.get_transport_line(lane) or entity.get_transport_line(lane)
    local items = stored[side] or {}
    if #items == 0 then
      -- No item chosen: this lane takes away what comes in (and counts it: what arrives at the end of a belt, by lane and item); after an
      -- entrance, what has gone down it on this side too (the part above ground and the part below).
      local lines = { line }
      if coupled and coupled.kind == "drains" then
        lines[#lines + 1] = coupled.entity.get_transport_line(lane)
        lines[#lines + 1] = coupled.entity.get_transport_line(lane + 2)
      end
      for _, each in ipairs(lines) do
        if each.get_item_count() > 0 then
          entry.removed = entry.removed or { {}, {} }
          for _, stack in pairs(each.get_contents()) do
            entry.removed[lane][stack.name] = (entry.removed[lane][stack.name] or 0) + stack.count
          end
          each.clear()
        end
      end
    else
      local count = stack_of(stored.stack and stored.stack[side])
      local rate = stored.rate and stored.rate[side] or 0
      if rate > 0 then
        -- A rate: what has come due since the last time is put on, no more (a second's worth at most is kept, so a full belt does
        -- not build up a burst).
        entry.tokens[lane] = math.min((entry.tokens[lane] or 0) + rate * elapsed / 60, math.max(count, rate))
      end
      -- At the very start of the tile, every tick: inserting "at the back" leaves a gap now and then, and the fastest belt
      -- then carries only three quarters of what it can.
      -- The whole tile is kept full, not only its start: with one item on it at a time, the tile stood empty for a tick whenever that one left
      -- and its contents (shown when the supply is hovered) blinked several times a second.
      for _, at in ipairs({ 0, 0.25, 0.5, 0.75, 0 }) do
        if (rate <= 0 or entry.tokens[lane] >= count) and line.can_insert_at(at) then
          entry.turn[lane] = entry.turn[lane] % #items + 1
          local put = { name = items[entry.turn[lane]], count = count }
          -- (as spoiled as it is set to, for an item that spoils)
          local fresh = stored.fresh and stored.fresh[side] or 1
          if fresh < 1 and spoils(put.name) then
            put.spoil_percent = 1 - fresh
          end
          line.insert_at(at, put, count)
          entry.emitted = entry.emitted or { {}, {} }
          entry.emitted[lane][items[entry.turn[lane]]] = (entry.emitted[lane][items[entry.turn[lane]]] or 0) + count
          if rate > 0 then
            entry.tokens[lane] = entry.tokens[lane] - count
          end
        end
      end
    end
  end
end

-- What a supply has put on the belt so far, like `removed`.
function supply.emitted(entity, reset)
  local entry = registry()[entity.unit_number]
  local emitted = entry and entry.emitted or { {}, {} }
  local result = { left = emitted[1], right = emitted[2] }
  if reset and entry then
    entry.emitted = { {}, {} }
  end
  return result
end

-- What a supply that takes away has taken away so far: { left = { item = count }, right = ... } (and it starts again from nothing with `reset`).
function supply.removed(entity, reset)
  local entry = registry()[entity.unit_number]
  local removed = entry and entry.removed or { {}, {} }
  local result = { left = removed[1], right = removed[2] }
  if reset and entry then
    entry.removed = { {}, {} }
  end
  return result
end

-- A tank another mod hides under a part of its own, of the editing area, that the part needs filled to work (AAI Loaders' lubricant): kept full
-- of the one fluid it takes, as the editing area gives power (see lab.make_real, which finds it). Its fluid comes from its prototype's filter.
function supply.keep_filled(entity)
  local prototype = entity and entity.valid and entity.surface.name == LAB_SURFACE and entity.prototype
  local boxes = prototype and prototype.fluidbox_prototypes or {}
  local filter = boxes[1] and boxes[1].filter
  if filter then
    registry()[entity.unit_number] = { entity = entity, turn = { 0, 0 }, keep_full = filter.name }
    entity.insert_fluid({ name = filter.name, amount = FLUID_AMOUNT })
    return true
  end
  return false
end

-- Serves one supply or infinity pipe (see supply.tick).
local function serve_one(unit, entry, tick)
  local entity = entry.entity
  if not entity.valid then
    if entry.proxy and entry.proxy.valid then
      entry.proxy.destroy()
    end
    registry()[unit] = nil
    settings()[unit] = nil
  elseif entry.keep_full then
    if tick % 60 == unit % 60 then
      entity.insert_fluid({ name = entry.keep_full, amount = FLUID_AMOUNT })
    end
  elseif entity.name == "lb-robot-network" then
    if tick % 60 == unit % 60 then
      serve_robots(entity)
    end
  elseif entity.type == "logistic-container" or entity.name == "lb-platform-hub" then
    if tick % 60 == unit % 60 then
      fill_requester(entity)
    end
  elseif entity.type == "asteroid-collector" then
    if tick % 20 == unit % 20 then
      stock_collector(entity)
    end
  elseif supply.is_supply(entity.name) then
    -- (for tests: what stands on the supply's tile before and after it is served, see api.supply_trace)
    local trace = storage.lb.supply_trace
    local before = trace and trace.unit == unit and entity.get_transport_line(1).get_item_count() .. "/" .. entity.get_transport_line(2).get_item_count()
    serve_belt(entry, tick)
    if before and #trace.counts < trace.ticks then
      trace.counts[#trace.counts + 1] = before .. ">" .. entity.get_transport_line(1).get_item_count() .. "/" .. entity.get_transport_line(2).get_item_count()
    end
  elseif entity.type == "offshore-pump" then
    local fluid = supply.pump_fluid(entity)
    if fluid then
      local rate = supply.pump_rate(entity)
      local elapsed = tick - (entry.last or tick)
      entry.last = tick
      entity.insert_fluid({ name = fluid, amount = rate > 0 and rate * elapsed / 60 or FLUID_AMOUNT })
    end
  else
    local rate = supply.pipe_rate(entity)
    if rate > 0 then
      -- Fed what the rate allows since the last time (the pipe holds nothing else: it has no filter of its own).
      local elapsed = tick - (entry.last or tick)
      entry.last = tick
      local fluid = supply.pipe_fluid(entity)
      if fluid and elapsed > 0 then
        entity.insert_fluid({ name = fluid, amount = rate * elapsed / 60 })
      end
    elseif tick % 6 == 0 and not entity.get_infinity_pipe_filter() then
      entity.clear_fluid_inside()
    end
  end
end

-- Serves every supply and every infinity pipe; called every few ticks. One that cannot be served (set to an item or fluid of a mod that is gone)
-- is written to the log once and left alone from then on; the others go on.
function supply.tick(tick)
  for unit, entry in pairs(registry()) do
    if not entry.failed then
      local ok, message = pcall(serve_one, unit, entry, tick)
      if not ok then
        entry.failed = true
        log("living-blueprints: a supply could not be served and is left alone: " .. tostring(message))
      end
    end
  end
end

return supply
