-- Reads the belts, splitters, supplies, inserters and machines in an area of a surface into a flow graph (core/flow.lua) and solves it:
-- what really arrives at the end of each belt, what could arrive at most, and what holds each machine back.
--
-- What it understands: belts (straight, curved, side-loaded), undergrounds, splitters (priority, filter, two inputs), the mod's supplies
-- (an item at a rate on a lane) and drains, inserters between a belt and a machine, machines with a recipe (speed and productivity from
-- modules and beacons), chests (also infinity chests), requester chests fed by robots, loops. What it leaves out, and says so in `notes`:
-- fluids, power, circuit conditions, trains, mining, a side-load onto an underground belt, an inserter at a splitter.
local flow = require("core.flow")
local perf = require("runtime.perf")
local supply = require("runtime.supply")

local flow_graph = {}

local SUPPLY = "lb-supply"
-- (the supplies: the belt tile, and the underground one that stands in for the other half of an underground belt, see supply.lua)
local IS_SUPPLY = { ["lb-supply"] = true, ["lb-supply-underground"] = true }
local CRAFTERS = { ["assembling-machine"] = true, furnace = true }
local CHESTS = { container = true, ["logistic-container"] = true, ["infinity-container"] = true }
local BELT_TYPES = { ["transport-belt"] = true, ["underground-belt"] = true, splitter = true, ["linked-belt"] = true }
-- Items a second an inserter moves from a belt into a machine and back, one item to a swing (a stack bonus multiplies it).
local INSERTER_RATE = { inserter = 0.86, ["long-handed-inserter"] = 1.23, ["fast-inserter"] = 2.52, ["bulk-inserter"] = 2.52,
  ["burner-inserter"] = 0.6, ["stack-inserter"] = 2.52 }  -- (bulk and stack inserters swing as fast as the fast one; measured chest to belt, bulk: 2.5)

-- The rotation speed the rates above were measured with (the game's own inserters: a mod may change an inserter's speed, see data-final-fixes.lua).
local BASE_ROTATION = { inserter = 0.014, ["long-handed-inserter"] = 0.02, ["fast-inserter"] = 0.04, ["bulk-inserter"] = 0.04,
  ["burner-inserter"] = 0.013, ["stack-inserter"] = 0.04 }

-- Items a second an inserter of this kind swings at one item to a swing: the measured rate, scaled by how much faster (or slower) a mod has made
-- its rotation; an inserter the base game does not have is as fast as the basic one at its rotation speed.
local function swing_rate(name)
  local data = prototypes.mod_data and prototypes.mod_data["lb-inserter-speeds"]
  local speed = data and data.data and data.data[name]
  local rotation = speed and speed.rotation
  if not rotation then
    return INSERTER_RATE[name] or 0.86
  end
  if INSERTER_RATE[name] and BASE_ROTATION[name] then
    return INSERTER_RATE[name] * rotation / BASE_ROTATION[name]
  end
  return INSERTER_RATE.inserter * rotation / BASE_ROTATION.inserter
end

-- Items a second an inserter moves in the long run, from what was measured in the game (tools/inserter_matrix.py, runtime/inserter_rates.lua): by kind,
-- by the hand it has (the force's stack size bonus, the bulk capacity bonus for bulk and stack inserters, or the hand it is set to) and by what is at
-- its ends (chest or machine on both sides, a belt to drop on, a belt to take from). Between the measured hand sizes the rate is interpolated, beyond
-- them it goes on with the last slope.
local MEASURED = require("runtime.inserter_rates")

local function measured(kind, scenario, hand)
  local row = MEASURED[kind] and MEASURED[kind][scenario]
  if not row then
    return nil
  end
  local last = 0
  for index in pairs(row) do
    last = math.max(last, index)
  end
  if hand >= last then
    local slope = last > 2 and (row[last] - row[last - 2]) / 2 or 0
    return row[last] + slope * (hand - last)
  end
  local low = math.max(1, math.floor(hand))
  local fraction = hand - low
  return row[low] + (row[low + 1] - row[low]) * fraction
end

function flow_graph.inserter_rate(inserter)
  local override = inserter.inserter_stack_size_override
  local big = inserter.name == "bulk-inserter" or inserter.name == "stack-inserter"
  local hand = math.max(1, (override and override > 0) and override
    or (1 + ((big and inserter.force.bulk_inserter_capacity_bonus or inserter.force.inserter_stack_size_bonus) or 0)))
  local function belt_end(target)
    return target and target.valid and (BELT_TYPES[target.type] ~= nil or IS_SUPPLY[target.name])
  end
  local takes_belt, drops_belt = belt_end(inserter.pickup_target), belt_end(inserter.drop_target)
  local scenario = (takes_belt and drops_belt) and "both" or drops_belt and "to_belt" or takes_belt and "from_belt" or "direct"
  -- (a mod's own inserter, or one whose rotation a mod changed: the basic one's table, scaled by how much faster it swings)
  local kind = MEASURED[inserter.name] and inserter.name or "inserter"
  local scale = 1
  local data = prototypes.mod_data and prototypes.mod_data["lb-inserter-speeds"]
  local speed = data and data.data and data.data[inserter.name]
  if speed and speed.rotation and BASE_ROTATION[kind] then
    scale = speed.rotation / BASE_ROTATION[kind]
  elseif inserter.name == "burner-inserter" then
    scale = 0.6 / 0.86
  end
  local rate
  if scenario == "both" then
    rate = math.min(measured(kind, "to_belt", hand), measured(kind, "from_belt", hand))
  else
    rate = measured(kind, scenario, hand)
  end
  return rate * scale
end

-- Things that stand on a tile without stopping a belt from going on.
local NOT_BLOCKING = { resource = true, corpse = true, character = true, ["entity-ghost"] = true, ["item-entity"] = true,
  ["transport-belt"] = true, ["underground-belt"] = true, splitter = true, ["tile-ghost"] = true, ["highlight-box"] = true }

-- Unit vectors by direction (north, east, south, west) in the 16 directions of Factorio 2.x.
local VECTORS = { [0] = { 0, -1 }, [4] = { 1, 0 }, [8] = { 0, 1 }, [12] = { -1, 0 } }

local function vector(direction)
  return VECTORS[direction % 16] or VECTORS[0]
end

local function tile_key(x, y)
  return math.floor(x) .. "," .. math.floor(y)
end

local function is_belt_like(entity)
  return IS_SUPPLY[entity.name] or BELT_TYPES[entity.type] ~= nil
end

-- The items a second one lane of a belt of this kind carries.
local function lane_capacity(entity)
  if IS_SUPPLY[entity.name] then
    -- A supply puts on and takes off whatever is asked of it, as fast as the belt next to it moves.
    return 1e6
  end
  local ok, speed = pcall(function()
    return entity.prototype.belt_speed
  end)
  return ok and speed and speed * 240 or 7.5
end

-- What a burner machine burns: its power while it works, the share of the fuel's energy that is used, and the fuel categories it takes (nil for
-- anything not burning fuel).
local function burner_of(entity)
  local ok, burner = pcall(function() return entity.prototype.burner_prototype end)
  if not (ok and burner) then
    return nil
  end
  local ok_power, per_tick = pcall(function() return entity.prototype.get_max_energy_usage(entity.quality) end)
  if not (ok_power and per_tick and per_tick > 0) then
    return nil
  end
  return { power = per_tick * 60, effectivity = burner.effectivity or 1, categories = burner.fuel_categories or {} }
end

local function recipe_of(entity, chosen)
  if chosen and chosen[entity.unit_number] then
    return prototypes.recipe[chosen[entity.unit_number]]
  end
  local ok, recipe = pcall(function()
    return entity.get_recipe()
  end)
  if ok and recipe then
    return type(recipe) == "string" and prototypes.recipe[recipe] or recipe
  end
  ok, recipe = pcall(function()
    local previous = entity.previous_recipe
    local name = type(previous) == "table" and previous.name or previous
    name = type(name) == "table" and name.name or name
    return name and prototypes.recipe[name] or nil
  end)
  return ok and recipe or nil
end

-- The graph of an area of a surface, with the bookkeeping that reads the solution back in terms of belts.
-- The reader of the world, in steps: `flow_graph.builder(surface, area, chosen)` makes a builder, `builder.step(budget)` does the next piece of the reading
-- (a budget of entries; the pieces that go through a long list stop and go on in the next step) and says whether the graph is ready, then
-- `builder.result` is what `flow_graph.build` returns. The pieces are the phases of the old single function, which kept its locals in one scope:
-- they are declared here and the phases are closures over them, so that the code of a phase is what it was.
function flow_graph.builder(surface, area, chosen)
  local stage, graph, notes, counter, new_id, edge, segments, by_tile
  local list, machine_entities, inserters, splitters, chests, drill_entities, boilers, fluid_entities
  local unknown_fluid, add_segment, target_of, read, out_edge, machine_of, stores, note
  local pending, steam_out, drill_of, fluid_out, networks, network, segment_of, fluid_machines
  local fluid_ends, void_pipes
  local voids, item_names, has_exit, outputs_of, put_on, items_upstream, fuelled, assign_fuel
  local chest_items, changed, rounds, lane_far_from, filtered, providers, requesters, incoming
  local with_inserters, splitter_halves, items_of, ends, open_ends, found
  local phases, result = {}, nil
  local cursor = 1 -- (where the phase that goes through a long list is in it; each such phase puts it back to 1 when done)
  phases[#phases + 1] = function(budget)
    stage = perf.stages("building the flow graph")
    graph = flow.graph()
    notes = {}
    counter = 0
    new_id = function(kind)
      counter = counter + 1
      return kind .. counter
    end
    edge = function(id, capacity)
      graph:edge(id, capacity)
      return id
    end

    -- Every belt-like piece, by the tile it fills: a segment is one tile of belt, or one half of a splitter.
    segments, by_tile, list, machine_entities, inserters, splitters, chests = {}, {}, {}, {}, {}, {}, {}
    drill_entities, boilers = {}, {}
    fluid_entities = {} -- infinity pipes, offshore pumps and drills, which put fluid in a network or take it out
    unknown_fluid = {} -- other buildings with fluid in them
    add_segment = function(entity, half, x, y)
      local segment = { entity = entity, half = half, x = x, y = y, direction = entity.direction, capacity = lane_capacity(entity),
        id = entity.unit_number .. "_" .. half, feeders = {}, perpendicular = {}, sides = {}, drops = {}, taps = {} }
      segments[segment.id] = segment
      by_tile[tile_key(x, y)] = segment
      list[#list + 1] = segment
      return segment
    end
    found = surface.find_entities_filtered({ area = area })
    return true
  end
  phases[#phases + 1] = function(budget)
    local spent = 0
    while cursor <= #found do
      local entity = found[cursor]
      cursor = cursor + 1
      spent = spent + 1
      if entity.type == "splitter" then
        local forward = vector(entity.direction)
        local sideways = { -forward[2], forward[1] }
        -- Half 1 is on the left of the direction of travel.
        local first = add_segment(entity, 1, entity.position.x - sideways[1] * 0.5, entity.position.y - sideways[2] * 0.5)
        local second = add_segment(entity, 2, entity.position.x + sideways[1] * 0.5, entity.position.y + sideways[2] * 0.5)
        first.splitter, second.splitter = true, true
        splitters[#splitters + 1] = { entity = entity, first = first, second = second }
      elseif is_belt_like(entity) then
        add_segment(entity, 1, entity.position.x, entity.position.y)
      elseif CRAFTERS[entity.type] then
        machine_entities[#machine_entities + 1] = entity
      elseif entity.type == "boiler" then
        boilers[#boilers + 1] = entity
      elseif entity.type == "mining-drill" then
        drill_entities[#drill_entities + 1] = entity
        fluid_entities[#fluid_entities + 1] = entity
      elseif supply.is_pipe(entity.name) or entity.type == "offshore-pump" then
        fluid_entities[#fluid_entities + 1] = entity
      elseif entity.type == "pipe" or entity.type == "pipe-to-ground" or entity.type == "pump" or entity.type == "storage-tank" or entity.type == "valve" then
        -- (these only carry fluid: what they join is what counts)
      elseif CHESTS[entity.type] and not IS_SUPPLY[entity.name] then
        chests[#chests + 1] = entity
      elseif entity.type == "inserter" then
        inserters[#inserters + 1] = entity
      else
        local ok, count = pcall(function() return entity.fluids_count end)
        if ok and count and count > 0 then
          unknown_fluid[#unknown_fluid + 1] = entity -- (a boiler, a turret ...: not modelled)
        end
      end
      if spent >= budget then
        return false
      end
    end
    cursor = 1
    found = nil
    return true
  end
  phases[#phases + 1] = function(budget)

    -- Where a segment's items go: the exit of an underground belt for its entrance, anything else the tile ahead.
    target_of = function(segment)
      local entity = segment.entity
      if IS_SUPPLY[entity.name] then
        -- A supply behind an underground exit that has no entrance feeds that exit, whatever lies between (see supply.coupled). The underground
        -- supply built as an entrance feeds only such an exit, and built as an exit (a drain) leads nowhere.
        local forward = vector(segment.direction)
        local tunnel = entity.type == "underground-belt"
        if not (tunnel and entity.belt_to_ground_type == "output") then
          for step = 1, 10 do
            local other = by_tile[tile_key(segment.x + forward[1] * step, segment.y + forward[2] * step)]
            if other and other.entity.type == "underground-belt" and not IS_SUPPLY[other.entity.name] and other.direction == segment.direction then
              if other.entity.belt_to_ground_type == "output" and not other.entity.underground_belt_neighbour
                  and step <= (other.entity.prototype.max_underground_distance or 5) then
                return other
              end
              break
            end
          end
        end
        if tunnel then
          return nil
        end
        return by_tile[tile_key(segment.x + forward[1], segment.y + forward[2])]
      end
      if entity.type == "underground-belt" and entity.belt_to_ground_type == "input" then
        -- (The game does not say which exit an entrance is paired with: it is the first underground of the same kind ahead that is not
        -- another entrance facing the same way, within the reach of the belt.)
        local forward = vector(segment.direction)
        local reach = entity.prototype.max_underground_distance or 5
        for step = 1, reach do
          local other = by_tile[tile_key(segment.x + forward[1] * step, segment.y + forward[2] * step)]
          if other and other.entity.type == "underground-belt" and other.entity.name == entity.name and other.direction == segment.direction then
            if other.entity.belt_to_ground_type == "output" then
              return other
            end
            return nil
          end
        end
        -- (no exit: a supply after the entrance, within its reach and facing the same way, takes what goes down, see supply.coupled)
        for step = 1, reach do
          local after = by_tile[tile_key(segment.x + forward[1] * step, segment.y + forward[2] * step)]
          if after and IS_SUPPLY[after.entity.name] and after.direction == segment.direction then
            return after
          end
        end
        return nil
      end
      if entity.type == "linked-belt" and entity.linked_belt_type == "input" then
        -- A linked belt's entrance hands over to the exit it is paired with, wherever that is (if it is not in the area, nothing is read).
        local ok, other = pcall(function() return entity.linked_belt_neighbour end)
        if ok and other and other.valid and other.surface == entity.surface then
          return by_tile[tile_key(other.position.x, other.position.y)]
        end
        return nil
      end
      local forward = vector(segment.direction)
      return by_tile[tile_key(segment.x + forward[1], segment.y + forward[2])]
    end

    read = {} -- segment id -> true, when a later segment reads the output lanes
    return true
  end
  phases[#phases + 1] = function(budget)
    local spent = 0
    while cursor <= #list do
      local segment = list[cursor]
      cursor = cursor + 1
      spent = spent + 1
      local target = target_of(segment)
      if target and target ~= segment then
        local turned = (target.direction - segment.direction) % 16
        local entity = target.entity
        local exit = (entity.type == "underground-belt" and entity.belt_to_ground_type == "output")
          or (entity.type == "linked-belt" and entity.linked_belt_type == "output")
        if exit then
          -- An underground exit takes from its entrance only (a linked belt's, from its pair, whichever way that faces).
          -- (or from a supply right behind it, facing the same way, when it has no entrance: see supply.coupled)
          if (segment.entity.type == "underground-belt" and segment.entity.belt_to_ground_type == "input" and turned == 0)
              or segment.entity.type == "linked-belt"
              or (IS_SUPPLY[segment.entity.name] and turned == 0 and entity.type == "underground-belt" and not entity.underground_belt_neighbour) then
            target.feeders[#target.feeders + 1] = segment
            read[segment.id] = true
          elseif turned == 4 or turned == 12 then
            -- (a belt from the side: one lane of it gets on, see `incoming`)
            target.perpendicular[#target.perpendicular + 1] = { segment = segment, turned = turned }
            read[segment.id] = true
          end
        elseif target.splitter then
          if turned == 0 then
            target.feeders[#target.feeders + 1] = segment
            read[segment.id] = true
          end
        elseif turned == 0 then
          target.feeders[#target.feeders + 1] = segment
          read[segment.id] = true
        elseif turned == 4 or turned == 12 then
          -- (an underground entrance or exit takes a side-load too, but only from one lane of the side belt: see `incoming`)
          target.perpendicular[#target.perpendicular + 1] = { segment = segment, turned = turned }
          read[segment.id] = true
        end
      end
      if spent >= budget then
        return false
      end
    end
    cursor = 1
    return true
  end
  phases[#phases + 1] = function(budget)
    local spent = 0
    while cursor <= #list do
      local segment = list[cursor]
      cursor = cursor + 1
      spent = spent + 1
      local across = segment.perpendicular
      if #across == 1 and #segment.feeders == 0 and segment.entity.type ~= "underground-belt" then
        segment.feeders[1] = across[1].segment -- a curve: the lanes go on as they are
      else
        for _, side in ipairs(across) do
          -- A belt that comes from the left of the direction of travel (and turns right into this one) lands on the left lane.
          segment.sides[#segment.sides + 1] = { segment = side.segment, lane = side.turned == 12 and 1 or 2 }
        end
      end
      if spent >= budget then
        return false
      end
    end
    cursor = 1

    out_edge = function(segment, lane)
      return "o" .. segment.id .. "_" .. lane
    end

    stage("belts")
    return true
  end
  phases[#phases + 1] = function(budget)
    -- Machines, and chests: a chest is one pass-through "machine" per item (what comes in goes out, as fast as the inserters move it); an
    -- infinity chest with a filter is also a source of that item, or a drain for it.
    machine_of = {}
    stores = {} -- unit number -> list of { id, takes = { item }, gives = { item } }
    note = function(text)
      notes[#notes + 1] = text
    end
    pending = {} -- furnaces that have not smelted yet: no recipe to read
    for _, entity in ipairs(machine_entities) do
      local recipe = recipe_of(entity, chosen)
      if not recipe and entity.type == "furnace" then
        pending[#pending + 1] = entity
      end
      if recipe and recipe.energy and recipe.energy > 0 then
        local inputs, outputs = {}, {}
        -- (a fluid is an ingredient or a product like any other, in units; it travels by pipe, see the fluid networks below)
        for _, ingredient in pairs(recipe.ingredients) do
          inputs[ingredient.name] = (inputs[ingredient.name] or 0) + ingredient.amount
        end
        -- (the machine's own productivity, from its modules and beacons, and the force's research for this recipe, which the game adds to it and
        -- the machine does not report: processing unit productivity, say; together no more than the recipe allows)
        local bonus = entity.productivity_bonus or 0
        local ok_research, research = pcall(function() return entity.force.recipes[recipe.name].productivity_bonus end)
        if ok_research and research then
          local ok_cap, cap = pcall(function() return recipe.maximum_productivity end)
          bonus = math.min(bonus + research, (ok_cap and cap) or 3)
        end
        for _, product in pairs(recipe.products) do
          do
            -- (a product's chance: `probability` before 2.1; in 2.1 an independent roll and a share of one roll it has with other products)
            local chance = (product.independent_probability or product.probability or 1)
            if product.shared_probability then
              chance = chance * math.max(0, (product.shared_probability.max or 1) - (product.shared_probability.min or 0))
            end
            local amount = (product.amount or ((product.amount_min + product.amount_max) / 2)) * chance
            local ignored = math.min(amount, (product.ignored_by_productivity or 0) * chance)
            outputs[product.name] = (outputs[product.name] or 0) + (amount - ignored) * (1 + bonus) + ignored
          end
        end
        local id = "m" .. entity.unit_number
        graph:machine(id, { inputs = inputs, outputs = outputs, time = recipe.energy, speed = entity.crafting_speed })
        machine_of[entity.unit_number] = { id = id, entity = entity, recipe = recipe.name, burner = burner_of(entity),
          seconds = recipe.energy / math.max(entity.crafting_speed or 1, 1e-9) }
        local takes, gives = {}, {}
        for item in pairs(inputs) do takes[#takes + 1] = item end
        for item in pairs(outputs) do gives[#gives + 1] = item end
        stores[entity.unit_number] = { { id = id, takes = takes, gives = gives } }
      end
    end

    -- Boilers: a machine that turns water into steam at its full capacity (60 a second at 1.8 MW; the steam engines and turbines that would take
    -- it are not modelled, so what it makes is taken to be used). Its fuel comes in like that of any burner machine.
    steam_out = {} -- boiler unit number -> true
    for _, boiler in ipairs(boilers) do
      local burner = burner_of(boiler)
      if burner then
        local id = "b" .. boiler.unit_number
        graph:machine(id, { inputs = { water = 60 }, outputs = { steam = 60 }, time = 1, speed = 1 })
        machine_of[boiler.unit_number] = { id = id, entity = boiler, recipe = "boiler", burner = burner, seconds = 1 }
        stores[boiler.unit_number] = { { id = id, takes = {}, gives = {} } }
        steam_out[boiler.unit_number] = true
      end
    end

    -- Mining drills: a machine with no ingredients. One cycle takes the mining time of a resource under the drill (the average over what is there,
    -- by tiles: measured, a drill on two ores gives them in the proportions of their tiles in its area) over the drill's mining speed, and makes the
    -- products of that resource, times the productivity (which includes the force's mining productivity).
    drill_of = {}
    fluid_out = {} -- drill unit number -> the fluid it pumps (a pumpjack)
    for _, drill in ipairs(drill_entities) do
      local radius = drill.prototype.mining_drill_radius or 0.5
      local counts, total, held = {}, 0, {}
      for _, resource in pairs(surface.find_entities_filtered({ type = "resource", area = { { drill.position.x - radius, drill.position.y - radius },
          { drill.position.x + radius, drill.position.y + radius } } })) do
        counts[resource.name] = (counts[resource.name] or 0) + 1
        held[resource.name] = (held[resource.name] or 0) + resource.amount
        total = total + 1
      end
      local outputs, cycle, fluid = {}, 0, false
      for name, count in pairs(counts) do
        local mineable = prototypes.entity[name].mineable_properties
        local weight = count / total
        cycle = cycle + weight * (mineable.mining_time or 1)
        for _, product in pairs(mineable.products or {}) do
          if product.type == "fluid" then
            -- (a spring gives its amount a cycle at its yield: what it holds over its normal amount, never below the minimum)
            local prototype = prototypes.entity[name]
            local normal = prototype.normal_resource_amount or 0
            local yield = 1
            if normal > 0 then
              yield = math.max(held[name] / count, prototype.minimum_resource_amount or 0) / normal
            end
            outputs[product.name] = (outputs[product.name] or 0) + weight * (product.amount or 10) * yield * (1 + (drill.productivity_bonus or 0))
            fluid_out[drill.unit_number] = product.name
            fluid = true
          else
            local chance = product.probability or 1
            local amount = (product.amount or (((product.amount_min or 1) + (product.amount_max or 1)) / 2)) * chance
            outputs[product.name] = (outputs[product.name] or 0) + weight * amount * (1 + (drill.productivity_bonus or 0))
          end
        end
      end
      if total > 0 and next(outputs) then
        local ok_speed, speed_bonus = pcall(function() return drill.speed_bonus end)
        local id = "d" .. drill.unit_number
        graph:machine(id, { inputs = {}, outputs = outputs, time = cycle,
          speed = (drill.prototype.mining_speed or 0.5) * (1 + (ok_speed and speed_bonus or 0)) })
        machine_of[drill.unit_number] = { id = id, entity = drill, recipe = "mining", burner = burner_of(drill),
          seconds = cycle / math.max((drill.prototype.mining_speed or 0.5) * (1 + (ok_speed and speed_bonus or 0)), 1e-9) }
        drill_of[drill.unit_number] = machine_of[drill.unit_number]
        local gives = {}
        for item in pairs(outputs) do
          if item ~= fluid_out[drill.unit_number] then gives[#gives + 1] = item end
        end
        stores[drill.unit_number] = { { id = id, takes = {}, gives = gives } }
      elseif total > 0 then
        note("fluids of " .. drill.name .. " at " .. drill.position.x .. "," .. drill.position.y .. " are not counted")
      end
    end

    stage("machines and drills")
    return true
  end
  phases[#phases + 1] = function(budget)
    -- Fluid networks: the pipes that are joined are one network (the game numbers them), and in one a machine that takes a fluid draws on what the
    -- machines that make it, the pumps and the infinity pipes put in; what nobody takes backs up, so producers are held to what is used. In the
    -- graph a network of one fluid is a lane of its own: the sources first, then what is made, then what is taken, and a dead end.
    networks = {} -- segment id -> fluid -> { producers, consumers, source, unlimited, void, unknown }
    fluid_ends = {} -- where a drain takes a network's fluid away: { edge, fluid, pipes } (what arrives there is the figure shown, as at the end of a belt)
    void_pipes = {} -- network -> the drains (infinity pipes with no fluid chosen) in it, as { x, y }
    network = function(segment_id, fluid)
      networks[segment_id] = networks[segment_id] or {}
      networks[segment_id][fluid] = networks[segment_id][fluid] or { producers = {}, consumers = {}, source = 0, unlimited = false, void = false }
      return networks[segment_id][fluid]
    end
    -- The network a fluid storage of a building belongs to. A pipe, a tank or a pump has a segment of its own; the fluidbox of a machine is a
    -- buffer beside the pipes it touches, so it is in the network of the pipe it is joined to (or, two machines joined directly, of the pair).
    segment_of = function(entity, index)
      local ok, id = pcall(function() return entity.get_fluid_segment_id(index) end)
      if ok and id then
        return id
      end
      local ok_n, neighbours = pcall(function() return entity.get_fluid_box_neighbours(index) end)
      if ok_n and neighbours then
        for _, neighbour in pairs(neighbours) do
          local ok_s, segment = pcall(function() return neighbour.entity.get_fluid_segment_id(neighbour.index) end)
          if ok_s and segment then
            return segment
          end
        end
        for _, neighbour in pairs(neighbours) do
          if neighbour.entity and neighbour.entity.valid then
            local mine, theirs = entity.unit_number .. "_" .. index, neighbour.entity.unit_number .. "_" .. neighbour.index
            return "pair:" .. (mine < theirs and (mine .. "/" .. theirs) or (theirs .. "/" .. mine))
          end
        end
      end
      return nil
    end
    fluid_machines = {}
    for _, entity in ipairs(machine_entities) do fluid_machines[#fluid_machines + 1] = entity end
    for _, entity in ipairs(drill_entities) do
      if fluid_out[entity.unit_number] then fluid_machines[#fluid_machines + 1] = entity end
    end
    for _, entity in ipairs(boilers) do
      if steam_out[entity.unit_number] then fluid_machines[#fluid_machines + 1] = entity end
    end
    for _, entity in ipairs(fluid_machines) do
      local made = machine_of[entity.unit_number]
      local count = made and select(2, pcall(function() return entity.fluids_count end)) or 0
      for index = 1, type(count) == "number" and count or 0 do
        local ok, box = pcall(function() return entity.get_fluid_box_prototype(index) end)
        local ok_filter, filter = pcall(function() return entity.get_fluid_filter(index) end)
        local kind = ok and box and (box.production_type or (type(box) == "table" and box[1] and box[1].production_type)) or nil
        local fluid = ok_filter and filter and filter.name or fluid_out[entity.unit_number]
        if not fluid and steam_out[entity.unit_number] then
          fluid = kind == "output" and "steam" or "water"
        end
        local id = segment_of(entity, index)
        if id and fluid then
          local machine = graph.machines[made.id]
          if (kind == "input" or kind == "input-output") and machine.inputs[fluid] then
            table.insert(network(id, fluid).consumers, made.id)
          elseif kind == "output" and machine.outputs[fluid] then
            table.insert(network(id, fluid).producers, made.id)
            if steam_out[entity.unit_number] then
              network(id, fluid).void = true -- (the engines are not modelled: the steam is used)
            end
          end
        end
      end
    end
    voids = {} -- network -> true: an infinity pipe with no fluid chosen takes away whatever comes in (an output of the test setup)
    for _, entity in ipairs(fluid_entities) do
      local id = segment_of(entity, 1)
      if id then
        if supply.is_pipe(entity.name) then
          local fluid = supply.pipe_fluid(entity)
          if not fluid then
            voids[id] = true
            void_pipes[id] = void_pipes[id] or {}
            table.insert(void_pipes[id], { x = entity.position.x, y = entity.position.y })
          end
          if fluid then
            local rate = supply.pipe_rate(entity)
            local info = network(id, fluid)
            if rate > 0 then
              info.source = info.source + rate
            else
              info.unlimited = true
            end
          end
        elseif entity.type == "offshore-pump" then
          local fluid = supply.pump_fluid(entity)
          if not fluid then
            local ok, filter = pcall(function() return entity.get_fluid_filter(1) end)
            fluid = ok and filter and filter.name or nil
          end
          if fluid then
            local info = network(id, fluid)
            local rate = supply.pump_rate(entity)
            if rate > 0 then
              info.source = info.source + rate
            else
              info.unlimited = true
            end
          end
        elseif not fluid_out[entity.unit_number] then
          note("fluids of " .. entity.name .. " at " .. entity.position.x .. "," .. entity.position.y .. " are not counted")
          for index = 1, select(2, pcall(function() return entity.fluids_count end)) or 0 do
            local segment = segment_of(entity, index)
            if segment then
              for _, fluids in pairs({ networks[segment] or {} }) do
                for _, info in pairs(fluids) do info.unlimited = true end
              end
              networks[segment] = networks[segment] or {}
              networks[segment]["*unknown"] = networks[segment]["*unknown"] or { producers = {}, consumers = {}, source = 0, unlimited = true, void = false }
            end
          end
        end
      end
    end
    for _, entity in ipairs(unknown_fluid) do
      note("fluids of " .. entity.name .. " at " .. entity.position.x .. "," .. entity.position.y .. " are not counted")
    end

    stage("fluids")
    return true
  end
  phases[#phases + 1] = function(budget)
    -- Every item that can be on a belt or in a chest here.
    item_names = {}
    for _, entry in pairs(machine_of) do
      for item in pairs(graph.machines[entry.id].inputs) do item_names[item] = true end
      for item in pairs(graph.machines[entry.id].outputs) do item_names[item] = true end
    end
    for _, segment in ipairs(list) do
      if IS_SUPPLY[segment.entity.name] then
        local settings = supply.read(segment.entity)
        for _, side in ipairs({ settings.left, settings.right }) do
          for _, item in ipairs(side) do item_names[item.name] = true end
        end
      end
    end
    for _, chest in ipairs(chests) do
      if chest.type == "logistic-container" then
        pcall(function()
          for _, filter in pairs(chest.get_requester_point().filters or {}) do
            item_names[filter.name] = true
          end
        end)
      end
    end
    for _, chest in ipairs(chests) do
      for _, filter in pairs(chest.type == "infinity-container" and chest.infinity_container_filters or {}) do
        item_names[filter.name] = true
      end
    end
    -- A chest that nothing takes from (no inserter, not a logistic chest) is where its items end up: it takes all that comes, as a drain does.
    has_exit = {}
    for _, inserter in ipairs(inserters) do
      local source = inserter.pickup_target
      if source and CHESTS[source.type] then
        has_exit[source.unit_number] = true
      end
    end
    -- Which items can reach each chest (so that it is not given a pseudo-machine for every item there is): what its inserters can pick up,
    -- worked out by following belts back to the supplies and machines that put things on them, and chests into chests until nothing new turns up.
    outputs_of = function(machine_id)
      local result = {}
      for item in pairs(graph.machines[machine_id].outputs) do
        result[item] = true
      end
      return result
    end
    put_on = {} -- segment id -> items that machines' inserters put on it
    for _, inserter in ipairs(inserters) do
      local pickup, drop = inserter.pickup_target, inserter.drop_target
      if pickup and drop and machine_of[pickup.unit_number] and is_belt_like(drop) then
        local spot = inserter.drop_position
        local segment = by_tile[tile_key(spot.x, spot.y)]
        if segment then
          put_on[segment.id] = put_on[segment.id] or {}
          for item in pairs(outputs_of(machine_of[pickup.unit_number].id)) do
            put_on[segment.id][item] = true
          end
        end
      end
    end
    items_upstream = function(start)
      local found, seen, queue = {}, { [start.id] = true }, { start }
      while #queue > 0 do
        local segment = table.remove(queue)
        if IS_SUPPLY[segment.entity.name] then
          local settings = supply.read(segment.entity)
          for _, side in ipairs({ settings.left, settings.right }) do
            for _, item in ipairs(side) do found[item.name] = true end
          end
        end
        for item in pairs(put_on[segment.id] or {}) do
          found[item] = true
        end
        local before = {}
        for _, feeder in ipairs(segment.feeders) do before[#before + 1] = feeder end
        for _, side in ipairs(segment.sides) do before[#before + 1] = side.segment end
        for _, feeder in ipairs(before) do
          if not seen[feeder.id] then
            seen[feeder.id] = true
            queue[#queue + 1] = feeder
          end
        end
      end
      return found
    end
    -- A burner machine uses fuel while it works: its power times the time of a craft, over the energy of the fuel it burns. Where an inserter brings
    -- it items that can burn (the best of them), they become one more ingredient, so a lane that runs out of fuel starves the machine. A machine
    -- that no belt or chest brings fuel to is taken to be fuelled by hand.
    fuelled = {} -- unit number -> true
    assign_fuel = function(entity, entry, available)
      local made = machine_of[entity.unit_number]
      if not (made and made.burner) or fuelled[entity.unit_number] then
        return
      end
      local best, best_value
      for item in pairs(available) do
        local prototype = prototypes.item[item]
        if prototype and (prototype.fuel_value or 0) > 0 then
          for _, category in ipairs(type(prototype.fuel_categories) == "table" and prototype.fuel_categories or {}) do
            if made.burner.categories[category] and (not best_value or prototype.fuel_value > best_value) then
              best, best_value = item, prototype.fuel_value
            end
          end
        end
      end
      if best then
        fuelled[entity.unit_number] = true
        local machine = graph.machines[made.id]
        local burnt = made.burner.power * made.seconds / (best_value * made.burner.effectivity)
        machine.inputs[best] = (machine.inputs[best] or 0) + burnt
        -- (a fuel that leaves something behind when it burns, such as ash: one for each item burnt, and it has to be taken out like a product)
        local leaves = prototypes.item[best].burnt_result
        if leaves then
          machine.outputs[leaves.name] = (machine.outputs[leaves.name] or 0) + burnt
        end
        entry.takes[#entry.takes + 1] = best
      end
    end
    chest_items = {}
    for _, chest in ipairs(chests) do
      chest_items[chest.unit_number] = {}
      if chest.type == "infinity-container" then
        for _, filter in pairs(chest.infinity_container_filters or {}) do
          chest_items[chest.unit_number][filter.name] = true
        end
      end
      if chest.type == "logistic-container" then
        pcall(function()
          for _, filter in pairs(chest.get_requester_point().filters or {}) do
            chest_items[chest.unit_number][filter.name] = true
          end
        end)
      end
    end
    changed = true
    rounds = 0
    while changed and rounds < #chests + 2 do
      changed = false
      rounds = rounds + 1
      for _, inserter in ipairs(inserters) do
        local pickup, drop = inserter.pickup_target, inserter.drop_target
        if pickup and drop and chest_items[drop.unit_number] then
          local arriving = {}
          if is_belt_like(pickup) then
            local spot = inserter.pickup_position
            local segment = by_tile[tile_key(spot.x, spot.y)]
            arriving = segment and items_upstream(segment) or {}
          elseif machine_of[pickup.unit_number] then
            arriving = outputs_of(machine_of[pickup.unit_number].id)
          elseif chest_items[pickup.unit_number] then
            arriving = chest_items[pickup.unit_number]
          end
          for item in pairs(arriving) do
            if not chest_items[drop.unit_number][item] then
              chest_items[drop.unit_number][item] = true
              changed = true
            end
          end
        end
      end
    end
    for _, chest in ipairs(chests) do
      local filters = {}
      if chest.type == "infinity-container" then
        for _, filter in pairs(chest.infinity_container_filters or {}) do
          filters[filter.name] = filter
        end
      end
      -- A requester (or buffer) chest always has what it asks for, and a provider chest is always emptied: the logistic network around the
      -- design is taken to keep up, so that only the inserters at the chest can hold a machine back, never what the robots bring.
      local mode
      if chest.type == "logistic-container" then
        pcall(function()
          mode = chest.prototype.logistic_mode
        end)
      end
      local asks = {}
      if mode == "requester" or mode == "buffer" then
        pcall(function()
          for _, filter in pairs(chest.get_requester_point().filters or {}) do
            asks[filter.name] = true
          end
        end)
      end
      local provides = mode == "passive-provider" or mode == "active-provider" or mode == "storage"
      local entries = {}
      for item in pairs(chest_items[chest.unit_number]) do
        local id = "c" .. chest.unit_number .. "_" .. item
        local filter = filters[item]
        local makes = filter and (filter.mode == "exactly" or filter.mode == "at-least") and (filter.count or 0) > 0
        makes = makes or asks[item] or false
        local voids = filter and (filter.mode == "at-most" or (filter.mode == "exactly" and (filter.count or 0) == 0))
        voids = voids or provides or (not has_exit[chest.unit_number] and chest.type ~= "logistic-container")
        graph:machine(id, { inputs = (not makes) and { [item] = 1 } or {}, outputs = (not voids) and { [item] = 1 } or {}, time = 1e-3, store = true })
        entries[#entries + 1] = { id = id, takes = (not makes) and { item } or {}, gives = (not voids) and { item } or {} }
      end
      stores[chest.unit_number] = entries
    end

    stage("chests and fuel")
    return true
  end
  phases[#phases + 1] = function(budget)
    -- Inserters: between belts, machines and chests. From a belt it taps; onto a belt it drops, on the lane far from it; between two stores
    -- it moves what the one makes and the other takes over a lane of its own that has room for just that.
    -- (an inserter in line with the belt, behind it or in front of it, puts what it drops on the right lane: measured, both ways)
    lane_far_from = function(inserter, segment, dropping)
      local forward = vector(segment.direction)
      local left = { forward[2], -forward[1] }
      local on_left = (inserter.position.x - segment.x) * left[1] + (inserter.position.y - segment.y) * left[2]
      if dropping and math.abs(on_left) <= 0.01 then
        return 2
      end
      return on_left > 0.01 and 2 or 1
    end
    -- The items an inserter's filter lets through, out of `candidates` (nil: it moves anything), as a set.
    filtered = function(inserter, candidates)
      local ok, slots = pcall(function() return inserter.filter_slot_count end)
      if not ok or not slots or slots == 0 then
        return nil
      end
      local named = {}
      local any = false
      for slot = 1, slots do
        local fine, filter = pcall(inserter.get_filter, slot)
        local name = fine and filter and (type(filter) == "table" and filter.name or filter)
        if name then
          named[name], any = true, true
        end
      end
      if not any then
        return nil
      end
      local fine, mode = pcall(function() return inserter.inserter_filter_mode end)
      local blacklist = fine and mode == "blacklist"
      local allowed = {}
      for _, item in ipairs(candidates) do
        if (named[item] or false) ~= blacklist then
          allowed[item] = true
        end
      end
      return allowed
    end
    return true
  end
  phases[#phases + 1] = function(budget)
    local spent = 0
    while cursor <= #inserters do
      local inserter = inserters[cursor]
      cursor = cursor + 1
      spent = spent + 1
      local pickup, drop = inserter.pickup_target, inserter.drop_target
      if pickup and drop then
        local rate = flow_graph.inserter_rate(inserter)
        local group = "i" .. inserter.unit_number
        local from_store, to_store = stores[pickup.unit_number], stores[drop.unit_number]
        if is_belt_like(pickup) and to_store then
          local spot = inserter.pickup_position
          local segment = by_tile[tile_key(spot.x, spot.y)]
          -- (an inserter at a splitter takes from the belt of the half next to it, after the split: measured)
          if segment then
            local arriving_items = items_upstream(segment)
            for _, entry in ipairs(to_store) do
              assign_fuel(drop, entry, arriving_items)
              if #entry.takes > 0 then
                segment.taps[#segment.taps + 1] = { machine = entry.id, rate = rate, group = group, near_lane = 3 - lane_far_from(inserter, segment),
                  only = filtered(inserter, entry.takes), at = { x = inserter.position.x, y = inserter.position.y }, inserter = inserter.name }
              end
            end
          end
        elseif from_store and is_belt_like(drop) then
          local spot = inserter.drop_position
          local segment = by_tile[tile_key(spot.x, spot.y)]
          local is_drain = false
          if segment and IS_SUPPLY[segment.entity.name] then
            local settings = supply.read(segment.entity)
            is_drain = #settings.left == 0 and #settings.right == 0
          end
          if segment and is_drain then
            -- (what an inserter puts straight on a drain is taken away)
            for _, entry in ipairs(from_store) do
              if #entry.gives > 0 then
                segment.drops[#segment.drops + 1] = { machine = entry.id, rate = rate, lane = 1, group = group, only = filtered(inserter, entry.gives),
                  at = { x = inserter.position.x, y = inserter.position.y }, inserter = inserter.name }
              end
            end
          elseif segment and segment.splitter then
            -- (what an inserter puts on a splitter joins the lane going through it, before the split)
            for _, entry in ipairs(from_store) do
              if #entry.gives > 0 then
                segment.drops[#segment.drops + 1] = { machine = entry.id, rate = rate, lane = lane_far_from(inserter, segment, true), group = group,
                  only = filtered(inserter, entry.gives), at = { x = inserter.position.x, y = inserter.position.y }, inserter = inserter.name }
              end
            end
          elseif segment and IS_SUPPLY[segment.entity.name] then
            note("an inserter at a supply at " .. spot.x .. "," .. spot.y .. " is not counted")
          elseif segment then
            for _, entry in ipairs(from_store) do
              if #entry.gives > 0 then
                segment.drops[#segment.drops + 1] = { machine = entry.id, rate = rate, lane = lane_far_from(inserter, segment, true), group = group,
                  only = filtered(inserter, entry.gives), at = { x = inserter.position.x, y = inserter.position.y }, inserter = inserter.name }
              end
            end
          end
        elseif from_store and to_store then
          local brought = {}
          for _, from in ipairs(from_store) do
            for _, item in ipairs(from.gives) do brought[item] = true end
          end
          for _, to in ipairs(to_store) do
            assign_fuel(drop, to, brought)
          end
          for _, from in ipairs(from_store) do
            for _, to in ipairs(to_store) do
              local shared, only = false, {}
              local allowed = filtered(inserter, from.gives)
              for _, item in ipairs(from.gives) do
                for _, wanted in ipairs(to.takes) do
                  if item == wanted and (not allowed or allowed[item]) then
                    shared, only[item] = true, true
                  end
                end
              end
              if shared then
                local start, between, rest = edge(new_id("hand"), rate), edge(new_id("hand"), rate), edge(new_id("hand"), rate)
                graph:source(new_id("hand_empty"), { out = start, items = {} })
                local at = { x = inserter.position.x, y = inserter.position.y }
                graph:drop(new_id("hand_drop"), { from = start, to = between, machine = from.id, rate = rate, group = group, only = only, at = at,
                  inserter = inserter.name })
                graph:tap(new_id("hand_tap"), { from = between, to = rest, machine = to.id, rate = rate, group = group, at = at, inserter = inserter.name })
                graph:sink(new_id("hand_end"), { from = rest, drain = false, hand = true })
              end
            end
          end
        else
          note("an inserter at " .. inserter.position.x .. "," .. inserter.position.y .. " between " .. pickup.name .. " and " .. drop.name
            .. " is not counted")
        end
      end
      if spent >= budget then
        return false
      end
    end
    cursor = 1
    stage("inserters")
    return true
  end
  phases[#phases + 1] = function(budget)
    -- A drill puts what it mines where it drops: on a belt, on the lane its drop point is on (the right one when it is in the middle: measured),
    -- or straight into a machine or a chest.
    for _, drill in ipairs(drill_entities) do
      local entry = drill_of[drill.unit_number]
      local drop = entry and drill.drop_target
      if entry and not drop then
        -- (the game keeps the drop target from when the drill was built: look at what is on the drop point now)
        local spot = drill.drop_position
        for _, found in pairs(surface.find_entities_filtered({ area = { { spot.x - 0.05, spot.y - 0.05 }, { spot.x + 0.05, spot.y + 0.05 } } })) do
          if found ~= drill and found.type ~= "resource" and (is_belt_like(found) or stores[found.unit_number]) then
            drop = found
            break
          end
        end
      end
      if entry and not drop then
        note("a drill at " .. drill.position.x .. "," .. drill.position.y .. " drops on nothing the model knows (" .. drill.drop_position.x .. "," .. drill.drop_position.y .. ")")
      end
      if drop then
        local spot = drill.drop_position
        if is_belt_like(drop) then
          local segment = by_tile[tile_key(spot.x, spot.y)]
          if segment and not IS_SUPPLY[segment.entity.name] then
            local forward = vector(segment.direction)
            local lateral = (spot.x - segment.x) * forward[2] + (spot.y - segment.y) * -forward[1]
            segment.drops[#segment.drops + 1] = { machine = entry.id, lane = lateral > 0.001 and 1 or 2 }
          elseif segment then
            note("a drill at " .. drill.position.x .. "," .. drill.position.y .. " drops on a supply, which is not counted")
          end
        elseif stores[drop.unit_number] then
          for _, to in ipairs(stores[drop.unit_number]) do
            local only, shared = {}, false
            for _, item in ipairs(stores[drill.unit_number][1].gives) do
              for _, wanted in ipairs(to.takes) do
                if item == wanted then
                  shared, only[item] = true, true
                end
              end
            end
            if shared then
              local start, between, rest = edge(new_id("hand"), 1e6), edge(new_id("hand"), 1e6), edge(new_id("hand"), 1e6)
              graph:source(new_id("hand_empty"), { out = start, items = {} })
              graph:drop(new_id("hand_drop"), { from = start, to = between, machine = entry.id, only = only })
              graph:tap(new_id("hand_tap"), { from = between, to = rest, machine = to.id })
              graph:sink(new_id("hand_end"), { from = rest, drain = false, hand = true })
            end
          end
        end
      end
    end

    for segment_id, fluids in pairs(networks) do
      local assumed = fluids["*unknown"] ~= nil -- (a drill or something else not modelled is in the network: whatever is asked for is given)
      for fluid, info in pairs(fluids) do
        if fluid ~= "*unknown" and (#info.producers > 0 or #info.consumers > 0 or info.source > 0 or info.unlimited) then
          local current = edge(new_id("f"), 1e9)
          local supply_rate = (info.unlimited or assumed) and 1e6 or info.source
          graph:source(new_id("fsource"), { out = current, items = supply_rate > 0 and { [fluid] = supply_rate } or {} })
          for _, id in ipairs(info.producers) do
            local after = edge(new_id("f"), 1e9)
            graph:drop(new_id("fdrop"), { from = current, to = after, machine = id, only = { [fluid] = true } })
            current = after
          end
          for _, id in ipairs(info.consumers) do
            local after = edge(new_id("f"), 1e9)
            graph:tap(new_id("ftap"), { from = current, to = after, machine = id, only = { [fluid] = true } })
            current = after
          end
          graph:sink(new_id("fend"), { from = current, drain = info.void or voids[segment_id] or false, fluid = true })
          if voids[segment_id] and void_pipes[segment_id] then
            fluid_ends[#fluid_ends + 1] = { edge = current, fluid = fluid, pipes = void_pipes[segment_id] }
          end
        end
      end
    end

    stage("drills")
    return true
  end
  phases[#phases + 1] = function(budget)
    -- Robots: a requester (or buffer) chest gets the items it asks for from the provider chests, at no limit (as many robots as it takes).
    providers, requesters = {}, {}
    for _, chest in ipairs(chests) do
      if chest.type == "logistic-container" then
        local _, mode = pcall(function()
          return chest.prototype.logistic_mode
        end)
        if mode == "passive-provider" or mode == "active-provider" then
          providers[#providers + 1] = chest
        end
        if mode == "requester" or mode == "buffer" then
          local ok, asked = pcall(function()
            local names = {}
            for _, filter in pairs(chest.get_requester_point().filters or {}) do
              names[filter.name] = true
            end
            return names
          end)
          if ok then
            requesters[#requesters + 1] = { chest = chest, items = asked }
          end
        end
      end
    end
    if #requesters > 0 or #providers > 0 then
      note("requester chests are counted as always having what they ask for, and provider chests as always emptied by the robots")
    end
    -- (no robots are carried between the chests of the design itself: a requester already has all it asks for)

    stage("robots")
    return true
  end
  phases[#phases + 1] = function(budget)
    -- What a segment's lane gets from behind it: the lane of the belt straight behind, the side-loads on top of that.
    incoming = function(segment, lane)
      local result = edge("i" .. segment.id .. "_" .. lane, segment.capacity)
      local main
      if segment.feeders[1] then
        main = edge("p" .. segment.id .. "_" .. lane, segment.capacity)
        graph:pass(new_id("pass"), { from = out_edge(segment.feeders[1], lane), to = main, where = tile_key(segment.x, segment.y) })
      end
      local sides = {}
      for _, side in ipairs(segment.sides) do
        if side.lane == lane then
          local joined = edge("j" .. side.segment.id .. "_to_" .. segment.id, segment.capacity)
          -- Of the two lanes of a side-loading belt, the one on the upstream side of the belt it loads onto goes first (measured), the other gets
          -- what is left.
          local across = vector(side.segment.direction)
          local along = vector(segment.direction)
          local first = (across[2] * along[1] - across[1] * along[2]) < 0 and 1 or 2
          if segment.entity.type == "underground-belt" then
            -- Onto an underground belt only one lane of the side belt gets in (measured): the one on the open side of the tile, which is
            -- the upstream side for an entrance and the downstream side for an exit. The other lane is stopped.
            local left_along = across[2] * along[1] - across[1] * along[2] -- (the left lane's offset along the belt, with its sign)
            local upstream_lane = left_along < 0 and 1 or 2
            local entrance = segment.entity.belt_to_ground_type == "input"
            local passing = entrance and upstream_lane or (3 - upstream_lane)
            graph:pass(new_id("pass"), { from = out_edge(side.segment, passing), to = joined, where = tile_key(segment.x, segment.y) })
            graph:sink(new_id("blocked"), { from = out_edge(side.segment, 3 - passing), drain = false })
          else
            graph:join(new_id("join"), { a = out_edge(side.segment, 1), b = out_edge(side.segment, 2), to = joined, priority = first,
              where = tile_key(segment.x, segment.y) })
          end
          sides[#sides + 1] = joined
        end
      end
      if main and #sides == 0 then
        graph:pass(new_id("pass"), { from = main, to = result, where = tile_key(segment.x, segment.y) })
      elseif main then
        graph:merge(new_id("merge"), { main = main, side = sides[1], to = result, where = tile_key(segment.x, segment.y) })
      elseif #sides == 1 then
        graph:pass(new_id("pass"), { from = sides[1], to = result })
      elseif #sides == 2 then
        graph:join(new_id("join"), { a = sides[1], b = sides[2], to = result })
      else
        graph:source(new_id("empty"), { out = result, items = {} })
      end
      return result
    end

    -- A lane on which an inserter puts what a machine makes, and from which inserters take for machines.
    with_inserters = function(segment, lane, from, to, taps_only)
      local current = from
      local steps = {}
      for _, drop in ipairs(taps_only and {} or segment.drops) do
        if drop.lane == lane then
          steps[#steps + 1] = { "drop", drop }
        end
      end
      for _, tap in ipairs(segment.taps) do
        steps[#steps + 1] = { "tap", tap }
      end
      for index, step in ipairs(steps) do
        local target = index == #steps and to or edge(new_id("e"), segment.capacity)
        graph[step[1] == "drop" and "drop" or "tap"](graph, new_id(step[1]),
          { from = current, to = target, machine = step[2].machine, rate = step[2].rate, group = step[2].group, only = step[2].only,
            near = step[1] == "tap" and step[2].near_lane == lane or nil, at = step[2].at, inserter = step[2].inserter })
        current = target
      end
      if #steps == 0 then
        graph:pass(new_id("pass"), { from = from, to = to })
      end
    end

    splitter_halves = {}
    for _, pair in ipairs(splitters) do
      splitter_halves[pair.first.id], splitter_halves[pair.second.id] = true, true
    end

    items_of = function(entity, lane)
      local settings = supply.read(entity)
      local side = lane == 1 and "left" or "right"
      return settings[side], settings.stack[side], settings.rate[side]
    end

    return true
  end
  phases[#phases + 1] = function(budget)
    local spent = 0
    while cursor <= #list do
      local segment = list[cursor]
      cursor = cursor + 1
      if not splitter_halves[segment.id] then
        local entity = segment.entity
        for lane = 1, 2 do
          local here = incoming(segment, lane)
          local out = edge(out_edge(segment, lane), segment.capacity)
          if IS_SUPPLY[entity.name] then
            local chosen, _, rate = items_of(entity, lane)
            if #chosen == 0 then
              segment.shown = segment.shown or {}
              segment.shown[lane] = here -- a drain shows what it takes in
              graph:sink(new_id("drain"), { from = here, drain = true })
              if lane == 1 then
                for _, drop in ipairs(segment.drops) do
                  local start, landed = edge(new_id("drained"), 1e6), edge(new_id("drained"), 1e6)
                  graph:source(new_id("drained_empty"), { out = start, items = {} })
                  graph:drop(new_id("drained_drop"), { from = start, to = landed, machine = drop.machine, rate = drop.rate, group = drop.group, only = drop.only })
                  graph:sink(new_id("drained_end"), { from = landed, drain = true })
                end
              end
              graph:source(new_id("empty"), { out = out, items = {} })
            else
              graph:sink(new_id("blocked"), { from = here, drain = false })
              local each = (rate > 0 and rate or 1e4) / #chosen
              local items = {}
              for _, item in ipairs(chosen) do
                items[item.name] = each
              end
              graph:source(new_id("supply"), { out = out, items = items })
            end
          else
            with_inserters(segment, lane, here, out)
          end
        end
      end
      spent = spent + 1
      if spent >= budget then
        return false
      end
    end
    cursor = 1
    return true
  end
  phases[#phases + 1] = function(budget)
    local spent = 0
    while cursor <= #splitters do
      local pair = splitters[cursor]
      cursor = cursor + 1
      spent = spent + 1
      local entity = pair.entity
      local ok_priority, priority = pcall(function()
        return entity.splitter_output_priority
      end)
      local ok_filter, filter = pcall(function()
        return entity.splitter_filter
      end)
      local side = ok_priority and (priority == "left" and 1 or priority == "right" and 2) or nil
      local filter_item = ok_filter and filter and (type(filter) == "table" and filter.name or filter) or nil
      if filter_item and not side then
        notes[#notes + 1] = "the filter of a splitter at " .. entity.position.x .. "," .. entity.position.y .. " has no side, so it is ignored"
      end
      local ok_input, input_priority = pcall(function()
        return entity.splitter_input_priority
      end)
      local input_side = ok_input and (input_priority == "left" and 1 or input_priority == "right" and 2) or nil
      for lane = 1, 2 do
        local a, b = incoming(pair.first, lane), incoming(pair.second, lane)
        for _, half in ipairs({ pair.first, pair.second }) do
          local drops = {}
          for _, drop in ipairs(half.drops) do
            if drop.lane == lane then
              drops[#drops + 1] = drop
            end
          end
          if #drops > 0 then
            local source = half == pair.first and a or b
            for _, drop in ipairs(drops) do
              local landed = edge(new_id("e"), half.capacity)
              graph:drop(new_id("drop"), { from = source, to = landed, machine = drop.machine, rate = drop.rate, group = drop.group, only = drop.only })
              source = landed
            end
            if half == pair.first then a = source else b = source end
          end
        end
        local both = edge("b" .. pair.first.id .. "_" .. lane, pair.first.capacity * 2)
        graph:join(new_id("join"), { a = a, b = b, to = both, priority = input_side, where = tile_key(pair.entity.position.x, pair.entity.position.y) })
        -- (what inserters take from a half of the splitter comes off its output lane, after the split)
        local outs = {}
        for number, half in ipairs({ pair.first, pair.second }) do
          local final = edge(out_edge(half, lane), pair.first.capacity)
          if #half.taps > 0 then
            local before = edge(new_id("s"), pair.first.capacity)
            with_inserters(half, lane, before, final, true)
            outs[number] = before
          else
            outs[number] = final
          end
        end
        local spec = { where = tile_key(pair.entity.position.x, pair.entity.position.y), from = both, to = outs }
        if filter_item and side then
          spec.filter = { item = filter_item, side = side }
        elseif side then
          spec.priority = side
        end
        graph:splitter(new_id("splitter"), spec)
      end
      if spent >= budget then
        return false
      end
    end
    cursor = 1
    stage("lane nodes")
    return true
  end
  phases[#phases + 1] = function(budget)
    -- Output lanes that nobody reads are the ends of belts: a dead end.
    if cursor == 1 then
      ends, open_ends = {}, {}
    end
    local spent = 0
    while cursor <= #list do
      local segment = list[cursor]
      cursor = cursor + 1
      spent = spent + 1
      -- A supply that puts something on every lane is a start, not an end.
      if not read[segment.id] and (not IS_SUPPLY[segment.entity.name] or segment.shown) then
        ends[#ends + 1] = segment
        -- A belt that simply ends is a dead end: nothing takes its items, the belt fills up and what arrives overflows to wherever else there
        -- is room. Only a supply tile at the end (a drain, as Wire up places) takes everything. `open_ends` lists the ends where a drain
        -- could be put (nothing in the way), for the test tools.
        local forward = vector(segment.direction)
        local free = by_tile[tile_key(segment.x + forward[1], segment.y + forward[2])] == nil
        for _, ahead in pairs(surface.find_entities_filtered({ area = { { segment.x + forward[1] - 0.2, segment.y + forward[2] - 0.2 }, { segment.x + forward[1] + 0.2, segment.y + forward[2] + 0.2 } } })) do
          if not NOT_BLOCKING[ahead.type] then
            free = false
          end
        end
        if free and not IS_SUPPLY[segment.entity.name] then
          open_ends[#open_ends + 1] = { x = segment.x + forward[1], y = segment.y + forward[2], direction = segment.direction }
        end
        for lane = 1, 2 do
          graph:sink(new_id("end"), { from = out_edge(segment, lane), drain = false })
        end
      end
      if spent >= budget then
        return false
      end
    end
    cursor = 1
    return true
  end
  phases[#phases + 1] = function(budget)
    result = { graph = graph, list = list, by_tile = by_tile, ends = ends, open_ends = open_ends, machines = machine_of, notes = notes, out_edge = out_edge,
      pending = pending, fluid_ends = fluid_ends or {} }
    return true
  end
  local builder = { phase = 1, steps = 0, count = #phases }
  function builder.step(budget)
    -- (done already: the reader asks again while the furnaces' recipes are guessed over several slices)
    if builder.phase > #phases then
      builder.result = result
      return true
    end
    builder.steps = builder.steps + 1
    if phases[builder.phase](budget or math.huge) then
      builder.phase = builder.phase + 1
    end
    if builder.phase > #phases then
      builder.result = result
      return true
    end
    return false
  end
  return builder
end

-- The graph of an area, read in one go.
function flow_graph.build(surface, area, chosen)
  local builder = flow_graph.builder(surface, area, chosen)
  while not builder.step(math.huge) do
  end
  return builder.result
end

-- For test tools: the ingredients that machines further along take from the belts that start at each of some spots (the tile a belt there
-- would start on is the one in front of the spot), so a test can put the right items on each input. Returns a list of lists of item names.
function flow_graph.needs(surface, area, spots)
  local built = flow_graph.build(surface, area)
  local following = {}
  for _, segment in ipairs(built.list) do
    local before = {}
    for _, feeder in ipairs(segment.feeders) do before[#before + 1] = feeder end
    for _, side in ipairs(segment.sides) do before[#before + 1] = side.segment end
    for _, feeder in ipairs(before) do
      following[feeder.id] = following[feeder.id] or {}
      following[feeder.id][#following[feeder.id] + 1] = segment
    end
  end
  local result = {}
  for index, spot in ipairs(spots) do
    local forward = vector(spot.direction)
    local start = built.by_tile[tile_key(spot.x + forward[1], spot.y + forward[2])]
    local found, seen, queue = {}, {}, { start }
    while #queue > 0 do
      local segment = table.remove(queue)
      if segment and not seen[segment.id] then
        seen[segment.id] = true
        for _, tap in ipairs(segment.taps) do
          for item in pairs(built.graph.machines[tap.machine].inputs) do
            if not prototypes.fluid[item] then -- (a fluid comes by pipe, not on a belt)
              found[item] = true
            end
          end
        end
        for _, next_segment in ipairs(following[segment.id] or {}) do
          queue[#queue + 1] = next_segment
        end
      end
    end
    local names = {}
    for item in pairs(found) do names[#names + 1] = item end
    table.sort(names)
    result[index] = names
  end
  return result
end

-- The graph of an area as Lua source (to replay it away from the game, for finding out why an answer is what it is).
function flow_graph.dump(surface, area)
  local built = flow_graph.build_guessing(surface, area)
  local function literal(value)
    if type(value) == "table" then
      local parts = {}
      for key, item in pairs(value) do
        parts[#parts + 1] = "[" .. literal(key) .. "]=" .. literal(item)
      end
      table.sort(parts)
      return "{" .. table.concat(parts, ",") .. "}"
    elseif type(value) == "string" then
      return string.format("%q", value)
    elseif type(value) == "number" and value == math.huge then
      return "math.huge"
    end
    return tostring(value)
  end
  local lines = { "local flow = require('core.flow')", "local g = flow.graph()" }
  for id, edge in pairs(built.graph.edges) do
    lines[#lines + 1] = string.format("g:edge(%q, %s)", id, literal(edge.capacity))
  end
  for id, machine in pairs(built.graph.machines) do
    lines[#lines + 1] = string.format("g.machines[%q] = %s", id, literal(machine))
  end
  for _, id in ipairs(built.graph.order) do
    local node = built.graph.nodes[id]
    lines[#lines + 1] = string.format("g:%s(%q, %s)", node.kind, id, literal(node.spec))
  end
  local where = {}
  for _, machine in pairs(built.machines) do
    where[#where + 1] = string.format("[%q]={x=%s,y=%s,recipe=%q}", machine.id, machine.entity.position.x, machine.entity.position.y, tostring(machine.recipe))
  end
  table.sort(where)
  lines[#lines + 1] = "g.where = {" .. table.concat(where, ",") .. "}"
  lines[#lines + 1] = "return g"
  return table.concat(lines, "\n")
end

local function rounded(vector_of_items)
  local result = {}
  for item, rate in pairs(vector_of_items or {}) do
    if rate > 0.005 then
      result[item] = math.floor(rate * 100 + 0.5) / 100
    end
  end
  return result
end

-- Solves the area and reads the answer back: for every belt tile what arrives on each lane (`flow`) and what could at most (`up_to`),
-- for every machine its crafts and what holds it back, and the notes of what was not counted.
-- Returns { tiles = { ["x,y"] = { left = { flow, up_to }, right = ... } }, ends = { { key, x, y, direction }... }, machines = {...}, notes = {...} } or { error = text }.
-- A furnace that has not smelted yet has no recipe: it takes one from the first ore an inserter puts in. So the graph is built without
-- it, solved to see what arrives on the belts around it, and built again with the recipe of the most plentiful item there that it could smelt.
function flow_graph.guess_recipes(built, options)
  if #built.pending == 0 then
    return nil
  end
  local ok, solution = pcall(flow.solve, built.graph, options)
  if not ok then
    return nil
  end
  return flow_graph.guess_from(built, solution)
end

-- The recipes of the furnaces that have none, from a solving of the graph (see guess_recipes): what can reach each furnace is what its own inserters
-- pick up, where they pick it up; only a furnace with no inserter that feeds it is guessed from all that passes near it. (From all that passed near
-- it, the last furnaces of a row took the plates on the belt beside them, more of them than the ore left, for what they smelt: steel.)
function flow_graph.guess_from(built, solution)
  -- What the machines with a recipe put on the lanes, all the way along them (not only what the solving lets flow: plates that have nowhere to go yet,
  -- as the furnaces that are to take them have no recipe, flow nowhere, and a furnace beside their belt would never be seen to get them).
  local graph = built.graph
  local readers, put = {}, {}
  local function outputs_of(node)
    local spec = node.spec
    if node.kind == "source" then
      return { spec.out }
    elseif node.kind == "splitter" then
      return { spec.to[1], spec.to[2] }
    elseif node.kind == "tap" or node.kind == "drop" or node.kind == "pass" or node.kind == "merge" or node.kind == "join" then
      return { spec.to }
    end
    return {}
  end
  local function inputs_of(node)
    local spec = node.spec
    if node.kind == "sink" or node.kind == "tap" or node.kind == "drop" or node.kind == "pass" or node.kind == "splitter" then
      return { spec.from }
    elseif node.kind == "merge" then
      return { spec.main, spec.side }
    elseif node.kind == "join" then
      return { spec.a, spec.b }
    end
    return {}
  end
  for _, node in pairs(graph.nodes) do
    for _, edge in ipairs(inputs_of(node)) do
      readers[edge] = readers[edge] or {}
      readers[edge][#readers[edge] + 1] = node
    end
  end
  for _, node in pairs(graph.nodes) do
    local machine = node.kind == "drop" and graph.machines[node.spec.machine]
    if machine then
      local stack, seen = { node.spec.to }, {}
      while #stack > 0 do
        local edge = table.remove(stack)
        if edge and not seen[edge] then
          seen[edge] = true
          put[edge] = put[edge] or {}
          for item in pairs(machine.outputs or {}) do
            if not node.spec.only or node.spec.only[item] then
              put[edge][item] = true
            end
          end
          for _, reader_node in ipairs(readers[edge] or {}) do
            for _, out in ipairs(outputs_of(reader_node)) do
              stack[#stack + 1] = out
            end
          end
        end
      end
    end
  end
  local present = {} -- tile key -> item -> rate
  for _, segment in ipairs(built.list) do
    for lane, name in ipairs({ "left", "right" }) do
      local edge = segment.shown and segment.shown[lane] or built.out_edge(segment, lane)
      local result = solution.lanes[edge]
      local here = present[tile_key(segment.x, segment.y)] or {}
      if result then
        for item, rate in pairs(result.up_to or {}) do
          here[item] = (here[item] or 0) + rate
        end
      end
      -- (put there by a machine but not flowing: counted as a little, so that what does flow still comes first)
      for item in pairs(put[edge] or {}) do
        if not here[item] or here[item] <= 0 then
          here[item] = 0.001
        end
      end
      present[tile_key(segment.x, segment.y)] = here
    end
  end
  local chosen = {}
  local by_ingredient = {} -- category -> item -> recipe name
  for _, entity in ipairs(built.pending) do
    local ok_categories, categories = pcall(function() return entity.prototype.crafting_categories end)
    if ok_categories and categories then
      local nearby = {}
      local fed = false
      for _, inserter in pairs(entity.surface.find_entities_filtered({ type = "inserter", position = entity.position, radius = 6 })) do
        local ok_target, target = pcall(function() return inserter.drop_target end)
        if ok_target and target and target.valid and target.unit_number == entity.unit_number then
          fed = true
          local at = inserter.pickup_position
          for item, rate in pairs(present[tile_key(at.x, at.y)] or {}) do
            nearby[item] = (nearby[item] or 0) + rate
          end
        end
      end
      if not fed then
        for x = math.floor(entity.position.x) - 3, math.floor(entity.position.x) + 3 do
          for y = math.floor(entity.position.y) - 3, math.floor(entity.position.y) + 3 do
            for item, rate in pairs(present[tile_key(x + 0.5, y + 0.5)] or {}) do
              nearby[item] = (nearby[item] or 0) + rate
            end
          end
        end
      end
      local best, best_rate = nil, 0
      for category in pairs(categories) do
        if not by_ingredient[category] then
          by_ingredient[category] = {}
          for name, recipe in pairs(prototypes.recipe) do
            local in_category = false
            local ok_category, found = pcall(function() return recipe.category end)
            if ok_category then
              in_category = found == category
            else
              local ok_list, list = pcall(function() return recipe.categories end)
              in_category = ok_list and list and (list[category] or false) ~= false or false
              if ok_list and type(list) == "table" then
                for _, listed in pairs(list) do
                  in_category = in_category or listed == category
                end
              end
            end
            if in_category and #recipe.ingredients == 1 and recipe.ingredients[1].type == "item" and not by_ingredient[category][recipe.ingredients[1].name] then
              by_ingredient[category][recipe.ingredients[1].name] = name
            end
          end
        end
        for item, rate in pairs(nearby) do
          if by_ingredient[category][item] and rate > best_rate then
            best, best_rate = by_ingredient[category][item], rate
          end
        end
      end
      chosen[entity.unit_number] = best
    end
  end
  if next(chosen) == nil then
    return nil
  end
  return chosen
end

function flow_graph.build_guessing(surface, area, options)
  local built = flow_graph.build(surface, area)
  local chosen = flow_graph.guess_recipes(built, options)
  if not chosen then
    return built
  end
  return flow_graph.build(surface, area, chosen)
end

-- The reading of an area for solving, in steps (`reader.step(budget)` until it says true, then `reader.built`, or `reader.early` when there is
-- nothing to solve because the design is too large). The same as `prepare`, which is this in one go. A furnace that has not smelted yet is
-- guessed from a solving of the first graph, which is one stretch of work (it happens only for furnaces without a recipe).
-- How many rounds of guessing furnace recipes there are at most (a chain of furnaces, each smelting what the one before makes).
local GUESS_ROUNDS = 3

function flow_graph.reader(surface, area, options)
  local reader = { steps = 0 }
  local belts_found = 0
  local function too_large(text)
    return { tiles = {}, ends = {}, machines = {}, notes = { "too large to work out here (" .. text .. ")" }, lost = {}, approximate = true, open_ends = {},
      too_large = { belts = belts_found, limit = options and options.max_nodes and math.floor(options.max_nodes / 6) or 0 } }
  end
  if options and options.max_nodes then
    local belts = surface.count_entities_filtered({ area = area, type = { "transport-belt", "underground-belt", "splitter", "linked-belt", "loader", "loader-1x1" } })
    if belts * 6 > options.max_nodes then
      belts_found = belts
      reader.early = too_large(belts .. " belts")
      return reader
    end
  end
  local builder, guessed = flow_graph.builder(surface, area), false
  -- The furnaces' recipes are guessed in rounds: a furnace that smelts what other furnaces of the design make (steel from the plates of the row
  -- beside it) can only be told once those have a recipe and their plates are seen on its belt. Each round solves the design with what is known
  -- so far; it goes on while a round finds new ones, up to a few.
  local guessing -- (the solving the furnaces' recipes are guessed from, in slices as the main one: in one go it held the game up)
  local known, rounds = {}, 0
  -- How far the reading is, 0 to 1 (the phases of the builder; a second pass comes when recipes were guessed).
  function reader.progress()
    local part = builder.count > 0 and math.min(1, (builder.phase - 1) / builder.count) or 0
    return guessed and (0.5 + 0.5 * part) or (0.5 * part)
  end
  -- (which phase of the reading is next, for timing it: see variants.lua)
  function reader.phase()
    return (guessed and "again " or "") .. (guessing and "guessing" or tostring(builder.phase))
  end
-- `solve_budget`: the units of the solving the furnaces are guessed from that a step may do (as the main solving has a tick; the budget of the
  -- reading is worth some forty of them, and with it the guessing of a smelter array took thirty seconds).
  function reader.step(budget, solve_budget)
    reader.steps = reader.steps + 1
    if not builder.step(budget) then
      return false
    end
    local built = builder.result
    if not guessed then
      if #built.pending > 0 then
        if not guessing then
          local ok, job = pcall(flow.job, built.graph, options)
          guessing = ok and job or false
        end
        if guessing then
          local ok, done = pcall(guessing.run, guessing, budget == math.huge and math.huge or (solve_budget or budget))
          if ok and not done then
            return false
          end
          local chosen = ok and guessing.result and flow_graph.guess_from(built, guessing.result) or nil
          guessing = nil
          rounds = rounds + 1
          local added = false
          for unit, recipe in pairs(chosen or {}) do
            if not known[unit] then
              known[unit], added = recipe, true
            end
          end
          if added then
            -- (read again with what is known; a further round only when furnaces are still left without a recipe)
            builder = flow_graph.builder(surface, area, known)
            if rounds >= GUESS_ROUNDS then
              guessed = true
            end
            return false
          end
        end
      end
      guessed = true
    end
    local nodes = 0
    for _ in pairs(built.graph.nodes) do
      nodes = nodes + 1
    end
    if options and options.max_nodes and nodes > options.max_nodes then
      belts_found = #built.list
      reader.early = too_large(nodes .. " parts")
    else
      reader.built = built
    end
    return true
  end
  return reader
end

-- The graph of an area, ready to be solved: { built = ... }, or { early = answer } when there is nothing to solve (too large).
function flow_graph.prepare(surface, area, options)
  local reader = flow_graph.reader(surface, area, options)
  while not reader.early and not reader.step(math.huge) do
  end
  if reader.early then
    return { early = reader.early }
  end
  return { built = reader.built }
end

-- Why a machine does less than it could, said by where the trouble is, not by what the steady state looks like (a machine that waits for an item whose
-- makers cannot get rid of it is not short of that item: the lane it goes on is clogged). Returns machine id -> { kind, item, items, producers }.
--   output_dead_end  the item has nowhere to go: the belt it is put on ends where nothing takes anything; `items` are what could pile up there
--   no_taker         the item is put on a belt that nothing takes it from
--   no_output        nothing takes what the machine makes out of it (no inserter, no loader): it fills up
--   missing          an ingredient nothing in the design gives at all (`items`): no supply brings it and no machine makes it
--   supplier_blocked the item the machine waits for is made by machines that are blocked themselves (`producers` of them), see their reasons
-- The diagnosis of a solving (what holds each machine back, see the passes below), worked out in steps so that a large design does not hold a tick
-- up for it: `diagnoser(built, solution)` sets it up (the indexes), `step()` does the next stage, or the next few machines of a long one, and says
-- whether it is done; then `diagnosis` and `links_of` are the answer, the same as in one go.
local function diagnoser(built, solution)
  local graph = built.graph
  local function inputs_of(node)
    local spec = node.spec
    if node.kind == "sink" or node.kind == "tap" or node.kind == "drop" or node.kind == "pass" or node.kind == "splitter" then
      return { spec.from }
    elseif node.kind == "merge" then
      return { spec.main, spec.side }
    elseif node.kind == "join" then
      return { spec.a, spec.b }
    end
    return {}
  end
  local function outputs_of(node)
    local spec = node.spec
    if node.kind == "source" then
      return { spec.out }
    elseif node.kind == "splitter" then
      return { spec.to[1], spec.to[2] }
    elseif node.kind == "tap" or node.kind == "drop" or node.kind == "pass" or node.kind == "merge" or node.kind == "join" then
      return { spec.to }
    end
    return {}
  end
  local readers, writers, producers_of = {}, {}, {}
  -- (the taps and drops of each machine, found once: looking for them through all the nodes for every machine and item, several times over, held
  -- the tick up for a third of a second in a design of fifty machines)
  local nodes_of = {}
  for _, node in pairs(graph.nodes) do
    local machine = (node.kind == "tap" or node.kind == "drop") and node.spec.machine
    if machine then
      nodes_of[machine] = nodes_of[machine] or {}
      nodes_of[machine][#nodes_of[machine] + 1] = node
    end
  end
  for id, node in pairs(graph.nodes) do
    for _, edge in ipairs(inputs_of(node)) do
      readers[edge] = readers[edge] or {}
      readers[edge][#readers[edge] + 1] = node
    end
    for _, edge in ipairs(outputs_of(node)) do
      writers[edge] = writers[edge] or {}
      writers[edge][#writers[edge] + 1] = node
    end
    if node.kind == "drop" and node.spec.machine and graph.machines[node.spec.machine] then
      for item in pairs(graph.machines[node.spec.machine].outputs) do
        producers_of[item] = producers_of[item] or {}
        producers_of[item][node.spec.machine] = true
      end
    end
  end
  local function blocked(machine_id, item)
    local result = solution.machines[machine_id]
    local machine = graph.machines[machine_id]
    return result and machine and result.limited_by == "output:" .. item and result.crafts < machine.max * 0.95
  end
  -- Where each lane edge of a belt is (the tile of its segment), to point at a belt that is full or ends where nothing takes anything.
  local place_of = {}
  for _, segment in ipairs(built.list or {}) do
    for lane = 1, 2 do
      local ok, edge = pcall(built.out_edge, segment, lane)
      if ok and edge then
        place_of[edge] = { x = segment.x, y = segment.y }
      end
    end
  end
  -- The machines that can bring a machine an item: going back along the lanes it takes from (belts, and inserters straight from another machine),
  -- the machines that put the item on them, and whether a supply does. Only these count as its makers, not every machine of the design that makes the
  -- item (the gear machine of the red science counted for the transport belts of the green, and its trouble was taken for theirs).
  local upstream_once
  local found_upstream = {}
  -- (each machine and item looked for once: the passes below ask for it again and again, and each time it went back through all of the graph)
  local function upstream(id, item)
    local key = id .. "|" .. item
    local found = found_upstream[key]
    if not found then
      found = { upstream_once(id, item) }
      found_upstream[key] = found
    end
    return found[1], found[2]
  end
  function upstream_once(id, item)
    local seen, stack, makers, supplied = {}, {}, {}, false
    for _, node in ipairs(nodes_of[id] or {}) do
      if node.kind == "tap" and node.spec.machine == id then
        stack[#stack + 1] = node.spec.from
      end
    end
    while #stack > 0 do
      local edge = table.remove(stack)
      if edge and not seen[edge] then
        seen[edge] = true
        for _, node in ipairs(writers[edge] or {}) do
          if node.kind == "drop" and node.spec.machine ~= id and graph.machines[node.spec.machine]
              and graph.machines[node.spec.machine].outputs[item] and (not node.spec.only or node.spec.only[item]) then
            makers[node.spec.machine] = true
          elseif node.kind == "source" and node.spec.items and node.spec.items[item] then
            supplied = true
          end
          for _, input in ipairs(inputs_of(node)) do
            stack[#stack + 1] = input
          end
        end
      end
    end
    return makers, supplied
  end
  local function ids(set)
    local list = {}
    for key in pairs(set) do
      list[#list + 1] = key
    end
    table.sort(list)
    return list
  end
  local diagnosis = {}
  -- Where each machine stands, by its id in the graph.
  local position_of = {}
  for _, machine in pairs(built.machines or {}) do
    if machine.entity and machine.entity.valid then
      position_of[machine.id] = { x = machine.entity.position.x, y = machine.entity.position.y, name = machine.entity.name }
    end
  end
  local function under(id)
    local result, machine = solution.machines[id], graph.machines[id]
    return result and machine and result.crafts < machine.max * 0.95
  end
  -- Follows the lanes an item is put on by a machine to where they end: is there a dead end, does a machine take the item on the way, and what piles up.
  local traced = {}
  local trace_once
  -- (each machine and item followed once: it is asked for again and again)
  local function trace(id, item)
    local key = id .. "|" .. item
    local found = traced[key]
    if not found then
      found = { trace_once(id, item) }
      traced[key] = found
    end
    return found[1], found[2], found[3], found[4], found[5], found[6], found[7], found[8]
  end
  function trace_once(id, item)
    local seen, stack, takes, dead, piled, fluid_end, takers = {}, {}, false, false, {}, false, {}
    local drained, ends = false, {}
    for _, node in ipairs(nodes_of[id] or {}) do
      if node.kind == "drop" and node.spec.machine == id and (not node.spec.only or node.spec.only[item]) then
        stack[#stack + 1] = node.spec.to
      end
    end
    while #stack > 0 do
      local edge = table.remove(stack)
      if edge and not seen[edge] then
        seen[edge] = true
        for _, node in ipairs(readers[edge] or {}) do
          if node.kind == "tap" and node.spec.machine ~= id and graph.machines[node.spec.machine] and graph.machines[node.spec.machine].inputs[item] then
            takes = true
            takers[node.spec.machine] = true
          end
          if node.kind == "sink" and node.spec.drain == true then
            drained = true
          end
          if node.kind == "sink" and node.spec.drain == false and not node.spec.hand then
            dead = true
            if place_of[edge] then
              ends[#ends + 1] = place_of[edge]
            end
            fluid_end = fluid_end or node.spec.fluid == true
            for other in pairs(solution.lanes[edge] and solution.lanes[edge].up_to or {}) do
              piled[other] = true
            end
          end
          for _, out in ipairs(outputs_of(node)) do
            stack[#stack + 1] = out
          end
        end
      end
    end
    return dead, takes, piled, fluid_end, seen, takers, drained, ends
  end
  local function sorted(set)
    local list = {}
    for name in pairs(set) do
      list[#list + 1] = name
    end
    table.sort(list)
    return list
  end
  -- A machine waits for an item whose makers all work at full speed: there are too few of them. How many more it takes, of the same kind, for every
  -- machine they bring it to to have enough (the last military science machine waited for piercing rounds, and nothing said that a second and a
  -- third machine for them were wanted). nil when they are not all at full speed, or nothing is missing.
  local function too_few(id, item, makers)
    local made, each, name, at = 0, 0, nil, {}
    local takers = {}
    for maker in pairs(makers) do
      local machine, result = graph.machines[maker], solution.machines[maker]
      if not (machine and result) or result.crafts < machine.max * 0.95 then
        return nil
      end
      local per_craft = (machine.outputs[item] or 0) * (machine.bonus or 1)
      made = made + result.crafts * per_craft
      each = math.max(each, machine.max * per_craft)
      local place = position_of[maker]
      if place then
        name = name or place.name
        if #at < 3 then
          at[#at + 1] = { x = place.x, y = place.y }
        end
      end
      local _, _, _, _, _, reached = trace(maker, item)
      for taker in pairs(reached) do
        takers[taker] = true
      end
    end
    takers[id] = true
    local wanted = 0
    for taker in pairs(takers) do
      local machine = graph.machines[taker]
      if machine and machine.inputs[item] then
        wanted = wanted + machine.max * machine.inputs[item]
      end
    end
    if each <= 0 or wanted <= made * 1.01 then
      return nil
    end
    return { kind = "short", item = item, links = ids(makers), more = math.ceil((wanted - made) / each - 1e-6), maker = name, at = at }
  end
  -- The machines in a fixed order, for the stages done a few machines at a time.
  local machine_ids = {}
  for id in pairs(solution.machines) do
    machine_ids[#machine_ids + 1] = id
  end
  table.sort(machine_ids)
  local CHUNK = 4
  local cursor = 1
  local stuck_items = {}
  local clogged = {} -- edge -> the stuck items whose lanes run through it (the lane is full of what cannot leave)
  local links_of = {}
  -- Whether anything in the world takes what a crafting machine makes out of it: an inserter that picks from it, or a loader at it. (Asked of the
  -- world, not the graph: a machine that puts its product back on the belt it takes from has no drop of its own there.)
  local entity_of
  local function takes_out(id)
    if not entity_of then
      entity_of = {}
      for _, entry in pairs(built.machines or {}) do
        entity_of[entry.id] = entry.entity
      end
    end
    local entity = entity_of[id]
    if not (entity and entity.valid and (entity.type == "assembling-machine" or entity.type == "furnace")) then
      return true
    end
    local box = entity.bounding_box
    local area = { { box.left_top.x - 3, box.left_top.y - 3 }, { box.right_bottom.x + 3, box.right_bottom.y + 3 } }
    for _, inserter in pairs(entity.surface.find_entities_filtered({ area = area, type = "inserter" })) do
      if inserter.pickup_target == entity then
        return true
      end
    end
    for _, loader in pairs(entity.surface.find_entities_filtered({ area = area, type = { "loader", "loader-1x1" } })) do
      if loader.loader_container == entity and loader.loader_type == "input" then
        return true
      end
    end
    return false
  end
  local stages = {}
  stages[#stages + 1] = function()
    -- Pass 0, the gravest of all: an ingredient that nothing in the design gives at all, no supply and no machine making it (the electric furnaces of
    -- purple science that were never brought). That is said first, whatever else the machine also waits for (the rails it waited for came from
    -- machines that stood still because the science did).
    local available = {}
    for _, node in pairs(graph.nodes) do
      if node.kind == "source" then
        for item, rate in pairs(node.spec.items or {}) do
          if rate > 0 then
            available[item] = true
          end
        end
      end
    end
    for item in pairs(producers_of) do
      available[item] = true
    end
    for _, id in ipairs(machine_ids) do
      local machine = graph.machines[id]
      if machine and under(id) and not diagnosis[id] then
        local missing = {}
        for item in pairs(machine.inputs or {}) do
          if not available[item] then
            missing[#missing + 1] = item
          end
        end
        if #missing > 0 then
          table.sort(missing)
          diagnosis[id] = { kind = "missing", item = missing[1], items = missing, root = missing }
        end
      end
    end
    return true
  end
  stages[#stages + 1] = function()
    -- Pass 1, the root causes: an item that is put on a belt that ends in a dead end and that nothing takes (it can only pile up and fill the belt, however
    -- little the machine could do otherwise), and a machine whose output is limited by a belt that ends in a dead end.
    -- (a few machines a step: see CHUNK)
    local last = math.min(#machine_ids, cursor + CHUNK - 1)
    for number = cursor, last do
      local id = machine_ids[number]
      local result = solution.machines[id]
      local machine = graph.machines[id]
      if machine and under(id) then
        local mine, fluid_stuck = {}, false
        for item in pairs(machine.outputs) do
          local dead, takes, _, is_fluid, region = trace(id, item)
          if dead and not takes then
            mine[item] = true
            for edge in pairs(region) do
              clogged[edge] = clogged[edge] or {}
              clogged[edge][item] = true
            end
            fluid_stuck = fluid_stuck or is_fluid
            stuck_items[item] = true
          end
        end
        -- (a machine that has no inserter or loader to take what it makes out: it fills up and stops. That is its trouble, not what it waits for;
        -- a robot frame maker without an output inserter was said to wait for batteries)
        local made = {}
        for item in pairs(machine.outputs) do
          if not prototypes.fluid[item] then
            made[item] = true
          end
        end
        if next(made) and result and (result.crafts or 0) < (result.max or 0) * 0.95 and not takes_out(id) then
          diagnosis[id] = { kind = "no_output", item = sorted(made)[1], items = sorted(made), root = sorted(made) }
        elseif next(mine) then
          local at = {}
          for item in pairs(mine) do
            local _, _, _, _, _, _, _, ends = trace(id, item)
            for _, place in ipairs(ends) do
              if #at < 3 then
                at[#at + 1] = place
              end
            end
          end
          diagnosis[id] = { kind = "stuck", items = sorted(mine), item = sorted(mine)[1], root = sorted(mine), fluid = fluid_stuck, at = at }
        end
      end
    end
    cursor = last + 1
    if cursor <= #machine_ids then
      return false
    end
    cursor = 1
    return true
  end
  stages[#stages + 1] = function()
    -- The lane a machine puts something on is full: what flows along it is as much as a lane carries (more machines making for one lane than it takes,
    -- say). Whatever fills it, by the items that make at least a fifth of the flow, is the cause for the machine and for everything that waits on it.
    -- Looked at for every output of a machine that is held back, whatever the solver gives as its limit: a machine that is said to wait for an input
    -- is often the one that cannot get rid of its product.
    local function lane_full(id)
      local machine = graph.machines[id]
      local own = sorted(machine.outputs)[1]
      for _, node in ipairs(nodes_of[id] or {}) do
        if node.kind == "drop" and node.spec.machine == id then
          local lane, edge = solution.lanes[node.spec.to], graph.edges[node.spec.to]
          local capacity = edge and edge.capacity
          if lane and capacity and capacity > 0 and capacity < 1e5 then
            local total, shares = 0, {}
            for name, flow in pairs(lane.flow or {}) do
              total = total + flow
              shares[#shares + 1] = { name = name, flow = flow }
            end
            if total >= capacity * 0.9 then
              local others, mine = {}, nil
              for _, share in ipairs(shares) do
                if share.flow >= total * 0.2 then
                  if share.name ~= own then
                    others[#others + 1] = share.name
                  else
                    mine = share.name
                  end
                end
              end
              table.sort(others)
              -- (and where the machine puts onto that lane: the line of the machine status goes there, to the belt, not to the machines along it)
              return #others > 0 and others or { mine or own }, node.spec.at
            end
          end
        end
      end
      return nil
    end
    -- (an inserter that hands a machine's product straight to another machine moves it over a lane as fast as it swings, see flow_graph.prepare: that
    -- lane full is the inserter too slow, not a belt that is full)
    local function hands_full(id)
      local at, name, item = {}, nil, nil
      for _, node in ipairs(nodes_of[id] or {}) do
        if node.kind == "drop" and node.spec.machine == id and node.spec.at and tostring(node.spec.to):sub(1, 4) == "hand" then
          local lane, edge = solution.lanes[node.spec.to], graph.edges[node.spec.to]
          local total = 0
          for _, flow in pairs(lane and lane.flow or {}) do
            total = total + flow
          end
          if edge and edge.capacity and edge.capacity > 0 and total >= edge.capacity * 0.9 then
            if #at < 3 then
              at[#at + 1] = node.spec.at
            end
            name = name or node.spec.inserter
            item = item or (lane and next(lane.flow or {}))
          end
        end
      end
      return #at > 0 and { at = at, inserter = name, item = item } or nil
    end
    for id in pairs(solution.machines) do
      if graph.machines[id] and under(id) and not diagnosis[id] then
        local full, put_at = lane_full(id)
        local hands = full and hands_full(id)
        local result = solution.machines[id]
        local kind = tostring(result and result.limited_by or ""):match("^(%a+):")
        if hands and kind == "output" then
          diagnosis[id] = { kind = "inserter", out = true, item = hands.item or full[1], at = hands.at, inserter = hands.inserter }
        elseif full then
          diagnosis[id] = { kind = "lane_full", item = full[1], items = full, root = full, at = put_at and { put_at } or nil }
        end
      end
    end
    return true
  end
  stages[#stages + 1] = function()
    -- The machines each held-back machine really depends on, whatever is said of it: the makers that bring it what it waits for (by its belts and
    -- inserters), or the takers of what cannot leave it. The overlay points along these (see root_cause.lua); without them it went by the recipes of the
    -- whole design, and pointed at a machine of another part of it.
    -- (a few machines a step: see CHUNK)
    local last = math.min(#machine_ids, cursor + CHUNK - 1)
    for number = cursor, last do
      local id = machine_ids[number]
      local result = solution.machines[id]
      if graph.machines[id] and under(id) then
        local kind, item = tostring(result.limited_by or ""):match("^(%a+):(.+)$")
        if kind == "input" then
          links_of[id] = ids(upstream(id, item))
        elseif kind == "output" then
          local _, _, _, _, _, takers = trace(id, item)
          takers[id] = nil
          links_of[id] = ids(takers)
        end
      end
    end
    cursor = last + 1
    if cursor <= #machine_ids then
      return false
    end
    cursor = 1
    return true
  end
  stages[#stages + 1] = function()
    -- A machine that waits for an item that passes it by on the belt it takes from: its inserters are what is too slow (more of it is there than
    -- they bring), not the machines that make it.
    for id, result in pairs(solution.machines) do
      local kind, item = tostring(result.limited_by or ""):match("^(%a+):(.+)$")
      if graph.machines[id] and under(id) and not diagnosis[id] and kind == "input" then
        local at, name, passing = {}, nil, false
        local carried, counted = 0, {}
        for _, node in ipairs(nodes_of[id] or {}) do
          -- (only inserters whose lane carries the item: not the one that hands the machine something else, gears from the machine beside it)
          local before = node.kind == "tap" and solution.lanes[node.spec.from]
          local carries = before and (((before.flow or {})[item] or 0) > 0.001 or ((before.up_to or {})[item] or 0) > 0.001)
          if node.kind == "tap" and node.spec.machine == id and node.spec.at and (not node.spec.only or node.spec.only[item]) and carries then
            -- (more of it there than the inserter takes: passing on, or piling up where the belt ends, as at the last machine of a main belt)
            local after = solution.lanes[node.spec.to]
            if after and ((((after.flow or {})[item]) or 0) > 0.01 or (((after.up_to or {})[item]) or 0) > 0.01) then
              passing = true
            end
            -- (handed straight from another machine: all it brings is taken, and the inserter swinging as fast as it can is the sign instead)
            if tostring(node.spec.from):sub(1, 4) == "hand" and node.spec.rate and ((before.flow or {})[item] or 0) >= node.spec.rate * 0.9 then
              passing = true
            end
            local known = false
            for _, place in ipairs(at) do
              known = known or (place.x == node.spec.at.x and place.y == node.spec.at.y)
            end
            if not known and #at < 3 then
              at[#at + 1] = node.spec.at
            end
            name = name or node.spec.inserter
            -- (each inserter once: it has a tap on each lane)
            local group = node.spec.group or (node.spec.at.x .. "," .. node.spec.at.y)
            if not counted[group] then
              counted[group] = true
              carried = carried + (node.spec.rate or math.huge)
            end
          end
        end
        -- (and only when they cannot carry what the machine needs at full speed: the blue science, whose inserters could bring twenty times the
        -- engines it uses, waited because there were too few engines, which could be seen further along the belt only as what could arrive)
        local machine = graph.machines[id]
        local needed = machine.max * (machine.inputs[item] or 0)
        if passing and #at > 0 and carried < needed * 0.98 then
          diagnosis[id] = { kind = "inserter", item = item, at = at, inserter = name }
        end
      end
    end
    return true
  end
  stages[#stages + 1] = function()
    -- A machine that does only as much as is used of what it makes: every product goes to machines that work at full speed (or that do only as much as is
    -- used themselves), and none to a drain (which would take any amount). Nothing is wrong with it: faster, it would only fill its belts (the
    -- transport belts of the green science, made at 42% because the science takes no more, were said to be held up).
    for _ = 1, 8 do
      local changed = false
      for id in pairs(solution.machines) do
        local machine = graph.machines[id]
        -- (also one whose lane is full of its own product: a lane full because more is made than its takers use, rails for purple science, is
        -- doing as much as is used, not held up)
        local own_full = diagnosis[id] and diagnosis[id].kind == "lane_full" and #(diagnosis[id].items or {}) == 1
          and machine and machine.outputs[diagnosis[id].items[1]] ~= nil
        if machine and under(id) and (not diagnosis[id] or own_full) then
          local fine, any = true, false
          for item in pairs(machine.outputs) do
            local _, _, _, _, _, takers, drained = trace(id, item)
            if drained then
              fine = false
            end
            for taker in pairs(takers) do
              if taker ~= id then
                any = true
                -- (a taker that waits for something else, inserters for the green science say, takes no more of this however much is made: the
                -- transport belts made beside them were said to be held up by the end of their belt)
                local taker_kind, taker_item = tostring(solution.machines[taker] and solution.machines[taker].limited_by or ""):match("^(%a+):(.+)$")
                local held_out = diagnosis[taker] and (diagnosis[taker].kind == "stuck" or diagnosis[taker].kind == "lane_full"
                  or diagnosis[taker].kind == "output_dead_end" or diagnosis[taker].kind == "consumer_blocked")
                local elsewhere = taker_kind == "input" and taker_item ~= item and not held_out
                if under(taker) and not (diagnosis[taker] and diagnosis[taker].kind == "demand") and not elsewhere then
                  fine = false
                end
              end
            end
          end
          if fine and any then
            diagnosis[id] = { kind = "demand", item = sorted(machine.outputs)[1] }
            changed = true
          end
        end
      end
      if not changed then
        break
      end
    end
    return true
  end
  stages[#stages + 1] = function()
    -- A machine that cannot get rid of what it makes, while machines it goes to wait for just that: what is between them is too slow, the inserters
    -- that take it out of the machine (it was put on the machine itself, which was not at full speed either).
    local function waits_for(taker, item)
      local result = solution.machines[taker]
      -- (a taker whose own products cannot leave, its lane full of circuits say, is not short of this, whatever the solving says it waits for)
      local known = diagnosis[taker] and diagnosis[taker].kind
      return result and result.limited_by == "input:" .. item and under(taker)
        and not (known == "demand" or known == "stuck" or known == "lane_full" or known == "output_dead_end" or known == "consumer_blocked")
    end
    -- (the lane the inserter puts it on has room: a lane full of something else is what holds it up then, not the inserter)
    local function room_after(node)
      local lane, edge = solution.lanes[node.spec.to], graph.edges[node.spec.to]
      local capacity = edge and edge.capacity
      if not (lane and capacity and capacity > 0 and capacity < 1e5) then
        return true
      end
      local total = 0
      for _, flow in pairs(lane.flow or {}) do
        total = total + flow
      end
      return total < capacity * 0.8
    end
    for id, result in pairs(solution.machines) do
      local kind, item = tostring(result.limited_by or ""):match("^(%a+):(.+)$")
      if graph.machines[id] and under(id) and not diagnosis[id] and kind == "output" then
        -- (or it goes to a drain, which would take any amount: the belt is not full, that was looked at before, so the inserters are what is slow)
        local dead, _, piled, _, _, takers, drained = trace(id, item)
        local starved = drained
        -- (its way ends where other items pile up: the belt is clogged with those, which is the trouble, not the inserter; copper put on the gears' belt)
        for other in pairs(dead and piled or {}) do
          if other ~= item then
            starved = false
            takers = {}
          end
        end
        for taker in pairs(takers) do
          starved = starved or (taker ~= id and waits_for(taker, item))
        end
        if starved then
          local at, name = {}, nil
          local carried, counted = 0, {}
          for _, node in ipairs(nodes_of[id] or {}) do
            if node.kind == "drop" and node.spec.machine == id and node.spec.at and (not node.spec.only or node.spec.only[item]) and room_after(node) then
              local known = false
              for _, place in ipairs(at) do
                known = known or (place.x == node.spec.at.x and place.y == node.spec.at.y)
              end
              if not known and #at < 3 then
                at[#at + 1] = node.spec.at
              end
              name = name or node.spec.inserter
              local group = node.spec.group or (node.spec.at.x .. "," .. node.spec.at.y)
              if not counted[group] then
                counted[group] = true
                carried = carried + (node.spec.rate or math.huge)
              end
            end
          end
          local machine = graph.machines[id]
          local made = machine.max * (machine.outputs[item] or 0) * (machine.bonus or 1)
          if #at > 0 and carried < made * 0.98 then
            diagnosis[id] = { kind = "inserter", out = true, item = item, at = at, inserter = name }
          end
        end
      end
    end
    return true
  end
  stages[#stages + 1] = function()
    -- Pass 2, what depends on them, a few rounds (a chain of machines): a machine that waits for an item whose makers are held up themselves, and a
    -- machine that cannot get rid of an item because every machine that takes it is held up.
    for _ = 1, 5 do
      for id, result in pairs(solution.machines) do
        local kind, item = tostring(result.limited_by or ""):match("^(%a+):(.+)$")
        if graph.machines[id] and under(id) and not diagnosis[id] and kind == "output" then
          local _, _, _, _, _, takers = trace(id, item)
          local count, roots, all, none_held = 0, {}, true, true
          for taker in pairs(takers) do
            if taker ~= id then
              count = count + 1
              none_held = none_held and not under(taker)
              if diagnosis[taker] and diagnosis[taker].root then
                for _, name in ipairs(diagnosis[taker].root) do
                  roots[name] = true
                end
              else
                all = false
              end
            end
          end
          if count > 0 and all then
            diagnosis[id] = { kind = "consumer_blocked", item = item, root = sorted(roots), links = ids(takers) }
          elseif count > 0 and none_held then
            -- (the machines that take it work as they can: it makes more than they use)
            diagnosis[id] = { kind = "surplus", item = item, root = { item } }
          end
        elseif graph.machines[id] and under(id) and not diagnosis[id] and kind == "input" then
          -- The lane the machine takes the item from runs through a region filled with what cannot leave: that is what holds it up (the item is
          -- missing because the lane is full of something else, not because nothing makes it).
          local clog_root
          for _, node in ipairs(nodes_of[id] or {}) do
            if node.kind == "tap" and node.spec.machine == id and node.spec.from and clogged[node.spec.from] then
              local list = {}
              for stuck in pairs(clogged[node.spec.from]) do
                if stuck ~= item then
                  list[#list + 1] = stuck
                end
              end
              if #list > 0 then
                table.sort(list)
                clog_root = list
                break
              end
            end
          end
          local makers, held, root = 0, 0, nil
          local connected = upstream(id, item)
          for maker in pairs(connected) do
            if maker ~= id then
              makers = makers + 1
              if diagnosis[maker] and diagnosis[maker].kind ~= "demand" then
                held = held + 1
                root = root or diagnosis[maker].root
              elseif blocked(maker, item) then
                held = held + 1
              end
            end
          end
          if clog_root then
            diagnosis[id] = { kind = "supplier_blocked", item = item, producers = held, root = clog_root, links = ids(connected) }
          elseif makers > 0 and held == makers then
            diagnosis[id] = { kind = "supplier_blocked", item = item, producers = held, root = root, links = ids(connected) }
          elseif makers > 0 and held == 0 then
            diagnosis[id] = too_few(id, item, connected)
          end
        end
      end
    end
    return true
  end
  stages[#stages + 1] = function()
    -- What is left of the machines held back by a product that has nowhere to go: the belt it is put on ends where nothing takes anything.
    for id, result in pairs(solution.machines) do
      local kind, item = tostring(result.limited_by or ""):match("^(%a+):(.+)$")
      if graph.machines[id] and under(id) and not diagnosis[id] and kind == "output" then
        local dead, _, piled, is_fluid, _, _, _, ends = trace(id, item)
        if dead then
          local culprits = {}
          for other in pairs(piled) do
            if stuck_items[other] then
              culprits[other] = true
            end
          end
          local all = next(culprits) and culprits or next(piled) and piled or next(stuck_items) and stuck_items or { [item] = true }
          diagnosis[id] = { kind = "output_dead_end", item = item, items = sorted(piled), root = sorted(all), fluid = is_fluid, at = { ends[1], ends[2] } }
        end
      end
    end
    return true
  end
  local self = { diagnosis = diagnosis, links_of = links_of }
  local current = 1
  function self.step()
    if current <= #stages and stages[current]() then
      current = current + 1
    end
    return current > #stages
  end
  return self
end

-- The same in one go.
local function diagnose(built, solution)
  local stepper = diagnoser(built, solution)
  while not stepper.step() do
  end
  return stepper.diagnosis, stepper.links_of
end

-- The answer in tiles and machines, from the graph and what the solver found.
-- `light`: only what an account of the design needs (the figures at its supplies and drains, its machines' crafts, its fluid drains), not every tile,
-- the caps at the ends of belts or why each machine does less than it could (see variants.lua: a copy worked out in the background).
function flow_graph.finish(built, solution, light, diagnosed)
  local tiles = {}
  for _, segment in ipairs(built.list) do
    if light and not IS_SUPPLY[segment.entity.name] then
      goto next_segment
    end
    local entry = {}
    for lane, name in ipairs({ "left", "right" }) do
      local lane_result = solution.lanes[segment.shown and segment.shown[lane] or built.out_edge(segment, lane)]
      entry[name] = lane_result and { flow = rounded(lane_result.flow), up_to = rounded(lane_result.up_to) } or { flow = {}, up_to = {} }
    end
    tiles[tile_key(segment.x, segment.y)] = entry
    ::next_segment::
  end
  -- What could arrive at the end of a belt is never more than all the machines make of it: a splitter hands the whole of "what could" to each of its
  -- outputs (either may get it all), and the two lanes of a belt would each claim a full lane. Items that a supply provides are left as they are.
  local supplied, producible = {}, {}
  for _, node in pairs(light and {} or built.graph.nodes) do
    if node.kind == "source" then
      for name in pairs(node.spec.items or {}) do
        supplied[name] = true
      end
    end
  end
  for _, machine in pairs(light and {} or built.graph.machines) do
    for name, count in pairs(machine.outputs) do
      producible[name] = (producible[name] or 0) + machine.max * machine.bonus * count
    end
  end
  for _, segment in ipairs(light and {} or built.ends) do
    local entry = tiles[tile_key(segment.x, segment.y)]
    if entry then
      for name, cap in pairs(producible) do
        local left, right = entry.left.up_to[name] or 0, entry.right.up_to[name] or 0
        if not supplied[name] and left + right > cap * 1.001 then
          local scale = cap / (left + right)
          if left > 0 then entry.left.up_to[name] = math.floor(left * scale * 1000 + 0.5) / 1000 end
          if right > 0 then entry.right.up_to[name] = math.floor(right * scale * 1000 + 0.5) / 1000 end
        end
      end
    end
  end
  local ends = {}
  for _, segment in ipairs(built.ends) do
    -- (whether it ends in a drain, a supply with nothing chosen: the end of any other belt is a dead end, said so even when nothing could arrive)
    ends[#ends + 1] = { key = tile_key(segment.x, segment.y), x = segment.x, y = segment.y, direction = segment.direction,
      drain = segment.entity.valid and IS_SUPPLY[segment.entity.name] or nil }
  end
  local machines = {}
  local ok_diagnosis, diagnosis, links_of = false, nil, nil
  if diagnosed then
    -- (worked out before, in steps: see flow_graph.finisher)
    ok_diagnosis, diagnosis, links_of = true, diagnosed.diagnosis, diagnosed.links_of
  elseif not light then
    ok_diagnosis, diagnosis, links_of = pcall(diagnose, built, solution)
  end
  links_of = ok_diagnosis and links_of or {}
  diagnosis = ok_diagnosis and diagnosis or {}
  for _, machine in pairs(built.machines) do
    local result = solution.machines[machine.id]
    if machine.entity.valid then
    machines[#machines + 1] = { id = machine.id, name = machine.entity.name, recipe = machine.recipe, x = machine.entity.position.x, y = machine.entity.position.y,
      crafts = result and math.floor(result.crafts * 1000 + 0.5) / 1000 or 0, max = result and math.floor(result.max * 1000 + 0.5) / 1000 or 0,
      limited_by = result and result.limited_by or nil, height = machine.entity.prototype.tile_height or 1,
      diagnosis = diagnosis[machine.id], links = links_of[machine.id] }
    end
  end
  -- The fluid that arrives at each drain (an infinity pipe with no fluid chosen), as the figure at the end of a belt: what really arrives and what could
  -- at most. Several drains in one network share what arrives.
  local fluid_ends = {}
  for _, drain in ipairs(built.fluid_ends or {}) do
    local lane = solution.lanes[drain.edge]
    local share = math.max(1, #drain.pipes)
    local flow = lane and lane.flow[drain.fluid] or 0
    local up_to = lane and lane.up_to[drain.fluid] or 0
    for _, pipe in ipairs(drain.pipes) do
      fluid_ends[#fluid_ends + 1] = { x = pipe.x, y = pipe.y, fluid = drain.fluid, flow = math.floor(flow / share * 10 + 0.5) / 10,
        up_to = math.floor(up_to / share * 10 + 0.5) / 10 }
    end
  end
  local unsettled = false
  for _, note in ipairs(solution.notes or {}) do
    unsettled = unsettled or note.kind == "unsettled"
  end
  return { tiles = tiles, ends = ends, machines = machines, fluid_ends = fluid_ends, notes = built.notes, lost = solution.lost, unsettled = unsettled,
    approximate = unsettled or #solution.lost > 0, iterations = solution.iterations, open_ends = built.open_ends }
end

-- The same as flow_graph.finish, in steps (`step()` says whether it is done, then `result` is the answer): the diagnosis of what holds each machine back
-- a stage or a few machines a step, and the figures made of it on a step of their own. In one go it held a tick up for a third of a second in a design
-- of fifty machines. A failure of the diagnosis leaves the figures without it, as in one go.
function flow_graph.finisher(built, solution, light)
  local self = {}
  local stepper, diagnosed
  function self.step()
    if not light and not diagnosed then
      if not stepper then
        local ok, made = pcall(diagnoser, built, solution)
        if not ok then
          log("linked-blueprints: the diagnosis failed: " .. tostring(made))
          diagnosed = { failed = true }
          return false
        end
        stepper = made
        return false
      end
      local ok, done = pcall(stepper.step)
      if not ok then
        log("linked-blueprints: the diagnosis failed: " .. tostring(done))
        diagnosed = { failed = true }
      elseif done then
        diagnosed = { diagnosis = stepper.diagnosis, links_of = stepper.links_of }
      end
      return false
    end
    if diagnosed and diagnosed.failed then
      self.result = flow_graph.finish(built, solution, true)
    else
      self.result = flow_graph.finish(built, solution, light, diagnosed)
    end
    return true
  end
  return self
end

function flow_graph.solve(surface, area, options)
  local prepared = flow_graph.prepare(surface, area, options)
  if prepared.early then
    return prepared.early
  end
  local ok, solution = pcall(flow.solve, prepared.built.graph, options)
  if not ok then
    return { error = tostring(solution), notes = prepared.built.notes }
  end
  return flow_graph.finish(prepared.built, solution)
end

-- (for tests) the diagnosis in one go
flow_graph.diagnose = function(built, solution) return diagnose(built, solution) end

return flow_graph
