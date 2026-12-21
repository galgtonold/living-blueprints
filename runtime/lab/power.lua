-- Electricity in the editing area: each group of poles (an electric network) with something on it that uses or makes power gets one electric
-- interface, which is the rest of the world to it: it gives what the group is short of and takes what it makes too much of. So the machines of a
-- design run as they would with enough power, and its steam engines, turbines and solar panels make what they can, as if all of it were used.
--
-- Over each interface the group's figures are drawn, like those at the ends of belts: what it uses and what it makes, and what it would at most.
-- Uses: for a machine the flow figures know, its share of the time running times its working power, plus what it draws standing (a machine
-- with modules uses more or less, as the game has it); an inserter as busy as the machine it serves; the rest (beacons, radars, lamps...) at full.
-- Makes: a generator at full, as much as the steam the boilers can heat lets it (all of it from an infinity pipe of steam); solar panels on average
-- over the day and night of the place the design is built for (the editing area has no night: their peak is the most they make).
local shared = require("runtime.lab.shared")
local lab = shared.lab
local rates = require("runtime.flow.rates")

local INTERFACE = "electric-energy-interface"
-- How much the interface holds, kept at half (see lab.keep_grids) so it can always give and take: a second of 2 GW either way.
local GRID_BUFFER = 4e9
local PRODUCERS = { generator = true, ["solar-panel"] = true, ["burner-generator"] = true, ["fusion-generator"] = true }
-- On a network, but neither using nor making power for the figures.
local NEUTRAL = { ["electric-pole"] = true, [INTERFACE] = true, accumulator = true, ["power-switch"] = true }
-- Machines whose share of the time running the flow figures know; one of these with no figure stands idle.
local FLOW_TYPES = { ["assembling-machine"] = true, furnace = true, ["mining-drill"] = true, ["rocket-silo"] = true, boiler = true }

local function network_of(entity)
  local ok, id = pcall(function()
    return entity.electric_network_id
  end)
  return ok and id or nil
end

-- The groups of poles in an area: { [network id] = { members = n, producers = n, interface = entity or nil, poles = { pole, ... } } }.
function lab.power_groups(lab_surface, area)
  local groups = {}
  local function group(id)
    groups[id] = groups[id] or { members = 0, producers = 0, poles = {}, entities = {} }
    return groups[id]
  end
  for _, entity in pairs(lab_surface.find_entities_filtered({ area = area, force = shared.EDITOR_FORCE })) do
    if entity.valid and entity.type ~= "entity-ghost" and entity.name:sub(1, 7) ~= "lb-hit-" then
      local id = network_of(entity)
      if id then
        local entry = group(id)
        if entity.type == "electric-pole" then
          entry.poles[#entry.poles + 1] = entity
        elseif entity.name == INTERFACE then
          entry.interface = entry.interface or entity
        elseif not NEUTRAL[entity.type] then
          entry.members = entry.members + 1
          entry.entities[#entry.entities + 1] = entity
          if PRODUCERS[entity.type] then
            entry.producers = entry.producers + 1
          end
        end
      end
    end
  end
  return groups
end

-- An interface set up as the rest of the world: it makes and uses nothing itself, and holds half of what it can, to give and to take.
function lab.grid_setup(interface)
  pcall(function()
    interface.power_production = 0
    interface.power_usage = 0
    interface.electric_buffer_size = GRID_BUFFER
    interface.energy = GRID_BUFFER / 2
  end)
  storage.lb.grids = storage.lb.grids or {}
  storage.lb.grids[interface.unit_number] = true
end

-- The interfaces of the open edits are brought back to half full (what they gave or took since is made good).
function lab.keep_grids()
  storage.lb.grids = storage.lb.grids or {}
  local lab_surface = game.surfaces[lab.surface_name()]
  if not lab_surface then
    return
  end
  local seen = {}
  for _, open in pairs(storage.lb.lab and storage.lb.lab.open or {}) do
    if open.origin and not seen[open] then
      seen[open] = true
      local area = shared.area_at(open.origin)
      for _, interface in pairs(lab_surface.find_entities_filtered({ area = area, name = INTERFACE, force = shared.EDITOR_FORCE })) do
        -- Every interface in the editing area is the rest of the world to its group: also one that came in a pasted or imported blueprint, or
        -- back with an undo (as the blueprint had it: often empty, and then every machine of the group stood still), is set up as one.
        if not storage.lb.grids[interface.unit_number] then
          lab.grid_setup(interface)
        end
        pcall(function()
          interface.energy = GRID_BUFFER / 2
        end)
      end
    end
  end
end

local watts = require("runtime.base.format").watts
lab.watts = watts

-- What an entity uses working, and standing (watts).
local function consumption(entity)
  local prototype = entity.prototype
  local active, drain = 0, 0
  pcall(function()
    active = prototype.get_max_energy_usage(entity.quality) * 60
  end)
  pcall(function()
    local source = prototype.electric_energy_source_prototype
    drain = source and source.drain * 60 or 0
  end)
  -- (modules and beacons change what a machine uses, never below a fifth)
  pcall(function()
    local bonus = entity.consumption_bonus
    if bonus then
      active = active * math.max(0.2, 1 + bonus)
    end
  end)
  -- A beacon uses what it uses all the time, working or not: its whole use counted as standing use, once. (The prototype's drain of a beacon is
  -- reported as its whole use as well, and added to it every beacon counted twice: 960 kW for the game's 480.)
  if prototype.type == "beacon" then
    return 0, active
  end
  return active, drain
end

local function max_output(entity)
  local value = 0
  pcall(function()
    value = entity.prototype.get_max_power_output(entity.quality) * 60
  end)
  if value <= 0 then
    -- (the game tells the most output of generators only: a solar panel's or a fusion generator's is the energy it makes at most)
    pcall(function()
      value = (entity.prototype.get_max_energy_production(entity.quality) or 0) * 60
    end)
  end
  -- (a solar panel makes as much as the sun of the place gives: the editing area has the conditions of where the design is built, see
  -- lab.apply_location; on Vulcanus four times as much as on Nauvis, on Aquilo a hundredth)
  if entity.type == "solar-panel" then
    pcall(function()
      value = value * entity.surface.get_property("solar-power") / 100
    end)
  end
  return value
end

local function segment_of(entity, index)
  local segment
  pcall(function()
    segment = entity.get_fluid_segment_id(index)
  end)
  return type(segment) == "number" and segment or nil
end

-- The figures of every group with an interface, and how much of the time each generator runs.
-- `machines`: the flow figures' machines ({ name, x, y, crafts, max }), or nil. Returns { groups = { { x, y, uses, uses_max, makes, makes_max } },
-- generators = { { x, y, top, percent } } }.
function lab.power_figures(lab_surface, area, machines)
  local running = {}
  for _, machine in ipairs(machines or {}) do
    if (machine.max or 0) > 0 then
      running[machine.name .. "@" .. machine.x .. "," .. machine.y] = math.min(1, (machine.crafts or 0) / machine.max)
    end
  end
  local function share_of(entity)
    return entity and entity.valid and running[entity.name .. "@" .. entity.position.x .. "," .. entity.position.y]
  end
  -- The steam the boilers can heat, by the fluid segment it goes into (watts of heat), and the segments that have an infinity pipe of steam.
  local heat, endless = {}, {}
  for _, boiler in pairs(lab_surface.find_entities_filtered({ area = area, type = "boiler", force = shared.EDITOR_FORCE })) do
    for index = 1, boiler.fluids_count do
      local ok, box = pcall(boiler.get_fluid_box_prototype, index)
      box = ok and box and (box.production_type and box or box[1])
      -- (the steam outlet of a boiler is a segment of no one: where its steam goes is found through its connection, the engine or pipe it joins)
      local segment
      if box and box.production_type == "output" then
        segment = segment_of(boiler, index)
        if not segment then
          local ok_connections, connections = pcall(boiler.get_fluid_box_pipe_connections, index)
          for _, connection in ipairs(ok_connections and connections or {}) do
            local target = connection.target
            if not segment and target and target.valid then
              for target_index = 1, target.fluids_count do
                segment = segment or segment_of(target, target_index)
              end
            end
          end
        end
      end
      if segment then
        local active = 0
        pcall(function()
          active = boiler.prototype.get_max_energy_usage(boiler.quality) * 60
        end)
        heat[segment] = (heat[segment] or 0) + active * (share_of(boiler) or 0)
      end
    end
  end
  for _, pipe in pairs(lab_surface.find_entities_filtered({ area = area, name = shared.supply.PIPES, force = shared.EDITOR_FORCE })) do
    local filter = pipe.get_infinity_pipe_filter()
    local segment = filter and filter.name == "steam" and segment_of(pipe, 1)
    if segment then
      endless[segment] = true
    end
  end
  local result = { groups = {}, generators = {} }
  local by_segment = {}
  local daylight = rates.daylight_at(storage.lb.lab_location)
  for _, entry in pairs(lab.power_groups(lab_surface, area)) do
    if entry.interface then
      local figures = { x = entry.interface.position.x, y = entry.interface.position.y, uses = 0, uses_max = 0, makes = 0, makes_max = 0 }
      result.groups[#result.groups + 1] = figures
      for _, entity in ipairs(entry.entities) do
        if entity.type == "generator" then
          local most = max_output(entity)
          local segment = segment_of(entity, 1)
          figures.makes_max = figures.makes_max + most
          local key = segment or ("lone" .. entity.unit_number)
          by_segment[key] = by_segment[key] or { generators = {}, most = 0, segment = segment, figures = {} }
          local list = by_segment[key]
          list.generators[#list.generators + 1] = { entity = entity, most = most, figures = figures }
          list.most = list.most + most
        elseif PRODUCERS[entity.type] then
          local most = max_output(entity)
          -- (a solar panel: on average over the day and night of the place the design is built for, its peak only as the most)
          local average = most
          if entity.type == "solar-panel" then
            average = most * daylight
          end
          figures.makes, figures.makes_max = figures.makes + average, figures.makes_max + most
        else
          local active, drain = consumption(entity)
          local share = share_of(entity)
          if not share then
            if entity.type == "inserter" then
              share = math.max(share_of(entity.drop_target) or 0, share_of(entity.pickup_target) or 0)
            elseif FLOW_TYPES[entity.type] then
              share = 0
            else
              share = 1
            end
          end
          figures.uses = figures.uses + drain + share * active
          figures.uses_max = figures.uses_max + drain + active
        end
      end
    end
  end
  -- Generators fed by one segment of steam share what it brings: each runs that share of its most.
  for _, list in pairs(by_segment) do
    local available = list.segment and (endless[list.segment] and math.huge or (heat[list.segment] or 0)) or 0
    local share = list.most > 0 and math.min(1, available / list.most) or 0
    for _, generator in ipairs(list.generators) do
      generator.figures.makes = generator.figures.makes + generator.most * share
      local box = generator.entity.bounding_box
      result.generators[#result.generators + 1] = { x = generator.entity.position.x, y = generator.entity.position.y, top = box.left_top.y,
        percent = math.floor(share * 100 + 0.5) }
    end
  end
  return result
end

return lab
