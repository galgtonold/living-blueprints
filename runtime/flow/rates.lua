-- What a design makes and needs: every machine with a recipe counts with its speed and its modules, and what one
-- machine makes another uses cancels out, so what is left is the design's input and output (like a rate calculator).
local rates = {}
local item_key = require("runtime.base.item_key")
local flow_graph = require("runtime.flow.flow_graph")

local CRAFTERS = { ["assembling-machine"] = true, furnace = true, ["rocket-silo"] = true }

local function key_of(entry)
  return (entry.type or "item") .. "/" .. entry.name
end

-- The speed and productivity the modules a plan asks for would give.
local function module_effects(requests)
  local speed, productivity = 0, 0
  for _, request in pairs(requests or {}) do
    local item = prototypes.item[request.name]
    local effects = item and item.module_effects
    if effects then
      speed = speed + (effects.speed or 0) * (request.count or 1)
      productivity = productivity + (effects.productivity or 0) * (request.count or 1)
    end
  end
  return speed, productivity
end

local function recipe_of(entity, ghost)
  local ok, recipe = pcall(function()
    return entity.get_recipe()
  end)
  if ok and recipe then
    return type(recipe) == "string" and prototypes.recipe[recipe] or recipe
  end
  if not ghost then
    -- A furnace shows what it last made when it stands idle.
    local previous
    ok, previous = pcall(function()
      return entity.previous_recipe
    end)
    if ok and previous then
      return prototypes.recipe[previous.name or previous]
    end
  end
  return nil
end

-- The most electric power a part can draw, in watts (its modules' consumption effect counts). Test parts and
-- parts without an electric source draw nothing.
local function max_power(entity, ghost)
  local ok, watts = pcall(function()
    local prototype = ghost and entity.ghost_prototype or entity.prototype
    if prototype.electric_energy_source_prototype == nil then
      return 0
    end
    local per_tick = prototype.get_max_energy_usage()
    if not per_tick or per_tick <= 0 then
      return 0
    end
    local bonus = 0
    if ghost then
      local _, requested = pcall(function()
        return entity.item_requests
      end)
      for _, request in pairs(requested or {}) do
        local effects = prototypes.item[request.name] and prototypes.item[request.name].module_effects
        bonus = bonus + (effects and effects.consumption or 0) * (request.count or 1)
      end
    else
      bonus = entity.consumption_bonus or 0
    end
    return per_tick * 60 * math.max(0.2, 1 + bonus)
  end)
  -- (what makes or stores power is no use of it: the editing area's power interface reports an endless draw, which made the panel's peak power
  -- infinite - "in MW" - once inputs and outputs were added)
  if not ok or watts ~= watts or watts >= 1e15 then
    return 0
  end
  local prototype_type = ghost and entity.ghost_type or entity.type
  if prototype_type == "electric-energy-interface" then
    return 0
  end
  return watts
end

-- The machines in an area of a surface. Returns {inputs, outputs, machines}: per second, each entry {key, type,
-- name, rate}, the largest first.
function rates.of_area(surface, area)
  local net = {}
  local machines = 0
  local power = 0
  -- One part that cannot be read must not stop the figures of all the others.
  local function tally(entity)
    local ghost = entity.type == "entity-ghost"
    power = power + max_power(entity, ghost)
    -- A built mining drill: the resource it digs, at its speed (modules and beacons) and productivity (which includes the force's mining
    -- productivity), and a tenth of the fluid the resource needs a cycle (as in flow_graph). A spring counts at its normal yield.
    if not ghost and entity.type == "mining-drill" then
      local target = entity.mining_target
      local resource = target and target.valid and target.prototype
      local mineable = resource and resource.mineable_properties
      if mineable and (mineable.mining_time or 0) > 0 then
        local ok_speed, speed_bonus = pcall(function() return entity.speed_bonus end)
        local cycles = (entity.prototype.mining_speed or 0.5) * (1 + (ok_speed and speed_bonus or 0)) / mineable.mining_time
        local bonus = entity.productivity_bonus or 0
        for _, product in pairs(mineable.products or {}) do
          local chance = product.probability or 1
          local amount = (product.amount or (((product.amount_min or 1) + (product.amount_max or 1)) / 2)) * chance
          local key = key_of(product)
          net[key] = (net[key] or 0) + amount * (1 + bonus) * cycles
        end
        if mineable.required_fluid and (mineable.fluid_amount or 0) > 0 then
          local key = "fluid/" .. mineable.required_fluid
          net[key] = (net[key] or 0) - mineable.fluid_amount / 10 * cycles
        end
      end
    end
    if CRAFTERS[ghost and entity.ghost_type or entity.type] then
      local recipe = recipe_of(entity, ghost)
      if recipe and recipe.energy and recipe.energy > 0 then
        local speed, productivity
        if ghost then
          local ok_speed, base = pcall(function()
            return entity.ghost_prototype.get_crafting_speed()
          end)
          base = ok_speed and base or 1
          local ok, requests = pcall(function()
            return entity.item_requests
          end)
          local bonus_speed, bonus_productivity = module_effects(ok and requests or {})
          -- (what the machine does by itself, added to the modules: an electromagnetic plant, a foundry and a biochamber are 50 % more productive;
          -- and the force's research for the recipe, all of it no more than the recipe allows, as for a built machine)
          local ok_base, base_effect = pcall(function()
            local receiver = entity.ghost_prototype.effect_receiver
            return receiver and receiver.base_effect
          end)
          if ok_base and type(base_effect) == "table" then
            bonus_speed = bonus_speed + (base_effect.speed or 0)
            bonus_productivity = bonus_productivity + (base_effect.productivity or 0)
          end
          local ok_research, research = pcall(function() return entity.force.recipes[recipe.name].productivity_bonus end)
          local ok_cap, cap = pcall(function() return recipe.maximum_productivity end)
          bonus_productivity = math.min(bonus_productivity + (ok_research and research or 0), (ok_cap and cap) or 3)
          speed, productivity = base * math.max(0.2, 1 + bonus_speed), bonus_productivity
        else
          -- (its own productivity and the force's research for the recipe, as the flow figures count it)
          speed, productivity = entity.crafting_speed, flow_graph.productivity_of(entity, recipe)
        end
        local crafts = speed / recipe.energy
        machines = machines + 1
        for _, ingredient in pairs(recipe.ingredients) do
          local key = key_of(ingredient)
          net[key] = (net[key] or 0) - ingredient.amount * crafts
        end
        -- (a rocket silo's parts go into its rockets: nothing comes out)
        for _, product in pairs((ghost and entity.ghost_type or entity.type) ~= "rocket-silo" and recipe.products or {}) do
          local key = key_of(product)
          net[key] = (net[key] or 0) + flow_graph.product_amount(product, productivity) * crafts
        end
      end
    end
  end
  for _, entity in pairs(surface.find_entities_filtered({ area = area, type = "resource", invert = true })) do
    local ok, err = pcall(tally, entity)
    if not ok then
      log("living-blueprints: rates skipped " .. tostring(entity.name) .. ": " .. tostring(err))
    end
  end
  local inputs, outputs = {}, {}
  for key, rate in pairs(net) do
    local type_name, name = key:match("^(%w+)/(.+)$")
    local entry = { key = key, type = type_name, name = name, rate = math.abs(rate) }
    if rate > 1e-6 then
      outputs[#outputs + 1] = entry
    elseif rate < -1e-6 then
      inputs[#inputs + 1] = entry
    end
  end
  local function larger(a, b)
    if a.rate ~= b.rate then
      return a.rate > b.rate
    end
    return a.key < b.key
  end
  table.sort(inputs, larger)
  table.sort(outputs, larger)
  return { inputs = inputs, outputs = outputs, machines = machines, power = power }
end

-- The same figures from the parts of a design (element states with their settings), without any building: what a
-- placement of the design makes, needs and draws once built. Returns gross production and consumption per item or
-- fluid (per second), the machine count, the most electric power in watts, and the parts counted by name. With `force`, the productivity its
-- research gives a recipe (steel plate productivity, say) counts too, up to what the recipe allows.
local NOT_CONSUMERS = { ["electric-energy-interface"] = true, accumulator = true, ["solar-panel"] = true, generator = true,
  ["burner-generator"] = true, ["lightning-attractor"] = true, ["fusion-generator"] = true }

-- The effects of the modules a part holds, from the blueprint's insert plans (a module of a better quality does more: its effects at its quality,
-- where the game tells them).
local function held_effects(element_state)
  local total = { speed = 0, productivity = 0, consumption = 0, quality = 0 }
  for _, plan in pairs(element_state.settings and element_state.settings.items or {}) do
    local id = plan.id
    local item = prototypes.item[type(id) == "table" and id.name or id]
    local module_quality = type(id) == "table" and item_key.quality_name(id.quality) or nil
    if not (module_quality and prototypes.quality[module_quality]) then
      module_quality = "normal"
    end
    local effects = item and item.module_effects
    if effects then
      local ok_effects, scaled = pcall(function() return item.get_module_effects(module_quality) end)
      if ok_effects and type(scaled) == "table" then
        effects = scaled
      end
      local count = #(plan.items and plan.items.in_inventory or {})
      for key in pairs(total) do
        total[key] = total[key] + (effects[key] or 0) * count
      end
    end
  end
  return total
end

-- The box a part covers: its collision box, turned with it (a quarter turn swaps width and height), around its position.
local function box_of(prototype, element_state)
  local box = prototype.collision_box
  local left, top, right, bottom = box.left_top.x, box.left_top.y, box.right_bottom.x, box.right_bottom.y
  if (element_state.direction or 0) % 8 == 4 then
    left, top, right, bottom = -bottom, left, -top, right
  end
  local x, y = element_state.position.x, element_state.position.y
  return x + left, y + top, x + right, y + bottom
end

-- What the beacons of a blueprint give each part they reach, by element id: { speed, productivity, consumption, quality }. As the game counts
-- it: a beacon reaches every machine whose box overlaps its own box grown by its supply distance; it passes on its modules' effects times its
-- distribution effectivity (more at a better quality), times its profile for the number of beacons that reach that machine.
local function beacon_effects(elements)
  local beacons = {}
  for _, element_state in pairs(elements) do
    local prototype = prototypes.entity[element_state.name]
    if prototype and prototype.type == "beacon" and element_state.position then
      local held = held_effects(element_state)
      if held.speed ~= 0 or held.productivity ~= 0 or held.consumption ~= 0 or held.quality ~= 0 then
        local quality = prototypes.quality[item_key.quality_name(element_state.quality) or "normal"] or prototypes.quality.normal
        local ok_reach, reach = pcall(function() return prototype.get_supply_area_distance(quality) end)
        reach = ok_reach and reach or 3
        local share = (prototype.distribution_effectivity or 1)
          + (prototype.distribution_effectivity_bonus_per_quality_level or 0) * (quality and quality.level or 0)
        local ok_profile, profile = pcall(function() return prototype.profile end)
        local left, top, right, bottom = box_of(prototype, element_state)
        beacons[#beacons + 1] = { left = left - reach, top = top - reach, right = right + reach, bottom = bottom + reach, held = held,
          share = share, profile = ok_profile and type(profile) == "table" and #profile > 0 and profile or nil }
      end
    end
  end
  local result = {}
  if #beacons == 0 then
    return result
  end
  for element_id, element_state in pairs(elements) do
    local prototype = prototypes.entity[element_state.name]
    local ok_receiver, receiver = pcall(function() return prototype.effect_receiver end)
    if prototype and prototype.type ~= "beacon" and element_state.position and ok_receiver and receiver and receiver.uses_beacon_effects ~= false then
      local left, top, right, bottom = box_of(prototype, element_state)
      local reaching = {}
      for _, beacon in ipairs(beacons) do
        if left < beacon.right - 0.01 and right > beacon.left + 0.01 and top < beacon.bottom - 0.01 and bottom > beacon.top + 0.01 then
          reaching[#reaching + 1] = beacon
        end
      end
      if #reaching > 0 then
        local total = { speed = 0, productivity = 0, consumption = 0, quality = 0 }
        for _, beacon in ipairs(reaching) do
          local factor = beacon.share * (beacon.profile and beacon.profile[math.min(#reaching, #beacon.profile)] or 1)
          for key in pairs(total) do
            total[key] = total[key] + beacon.held[key] * factor
          end
        end
        result[element_id] = total
      end
    end
  end
  return result
end

-- The resource a drill of a blueprint is counted on: what the editor lays under it at first (iron ore for drills of ore, crude oil for
-- those of fluid, see supply.default_resource). The Production tab puts the ore really under each placement in its place.
local function default_resource(prototype)
  local categories = prototype.resource_categories or {}
  if categories["basic-solid"] and prototypes.entity["iron-ore"] then
    return prototypes.entity["iron-ore"]
  elseif categories["basic-fluid"] and prototypes.entity["crude-oil"] then
    return prototypes.entity["crude-oil"]
  end
  for _, resource in pairs(prototypes.get_entity_filtered({ { filter = "type", type = "resource" } })) do
    if categories[resource.resource_category] and resource.name ~= "lb-floor-ore" then
      return resource
    end
  end
  return nil
end

function rates.of_elements(elements, force)
  local produced, consumed, parts = {}, {}, {}
  local machines, power = 0, 0
  local beaconed = beacon_effects(elements)
  for element_id, element_state in pairs(elements) do
    parts[element_state.name] = (parts[element_state.name] or 0) + 1
    local prototype = prototypes.entity[element_state.name]
    if prototype then
      -- (a part of a better quality is faster, and may draw more: the game's figures at its quality)
      local part_quality = item_key.quality_name(element_state.quality) or "normal"
      if not prototypes.quality[part_quality] then
        part_quality = "normal"
      end
      -- What the machine does by itself (a foundry, an electromagnetic plant and a biochamber are 50% more productive), then the modules the
      -- part holds, from the blueprint's insert plans.
      local speed, productivity, consumption, quality = 0, 0, 0, 0
      local ok_base, base_effect = pcall(function()
        local receiver = prototype.effect_receiver
        return receiver and receiver.base_effect
      end)
      if ok_base and type(base_effect) == "table" then
        speed = speed + (base_effect.speed or 0)
        productivity = productivity + (base_effect.productivity or 0)
        consumption = consumption + (base_effect.consumption or 0)
        quality = quality + (base_effect.quality or 0)
      end
      local held = held_effects(element_state)
      speed, productivity = speed + held.speed, productivity + held.productivity
      consumption, quality = consumption + held.consumption, quality + held.quality
      -- (and what the beacons around it give, see beacon_effects)
      local from_beacons = beaconed[element_id]
      if from_beacons then
        speed, productivity = speed + from_beacons.speed, productivity + from_beacons.productivity
        consumption, quality = consumption + from_beacons.consumption, quality + from_beacons.quality
      end
      local ok_power, watts = pcall(function()
        -- (what makes or stores power is no use of it: an interface of the editing area reports an endless draw)
        if prototype.electric_energy_source_prototype == nil or NOT_CONSUMERS[prototype.type] then
          return 0
        end
        return (prototype.get_max_energy_usage(part_quality) or 0) * 60 * math.max(0.2, 1 + consumption)
      end)
      -- (and a figure that is not finite is none)
      if ok_power and watts == watts and watts < 1e15 then
        power = power + watts
      end
      local recipe_name = element_state.settings and element_state.settings.recipe
      -- (a machine with no recipe set is a machine too: a furnace gets its recipe from what it is given)
      if CRAFTERS[prototype.type] and not (recipe_name and prototypes.recipe[recipe_name]) then
        machines = machines + 1
      end
      -- A mining drill: one cycle is the resource's mining time over the drill's mining speed (with its modules and beacons); it gives the
      -- resource's products times its productivity and the force's mining productivity, and takes a tenth of the fluid the resource needs (as
      -- the game counts it; the extra ore of productivity takes none). A spring counts at its normal yield.
      if prototype.type == "mining-drill" then
        local resource = default_resource(prototype)
        local mineable = resource and resource.mineable_properties
        if mineable and mineable.minable and (mineable.mining_time or 0) > 0 then
          local cycles = (prototype.mining_speed or 0.5) * math.max(0.2, 1 + speed) / mineable.mining_time
          local bonus = productivity + (force and force.mining_drill_productivity_bonus or 0)
          for _, product in pairs(mineable.products or {}) do
            local chance = product.probability or 1
            local amount = (product.amount or (((product.amount_min or 1) + (product.amount_max or 1)) / 2)) * chance
            local key = product.type == "fluid" and ("fluid/" .. product.name) or ("item/" .. item_key.of(product.name, "normal"))
            produced[key] = (produced[key] or 0) + amount * (1 + bonus) * cycles
          end
          if mineable.required_fluid and (mineable.fluid_amount or 0) > 0 then
            local key = "fluid/" .. mineable.required_fluid
            consumed[key] = (consumed[key] or 0) + mineable.fluid_amount / 10 * cycles
          end
        end
      end
      if recipe_name and CRAFTERS[prototype.type] then
        local recipe = prototypes.recipe[recipe_name]
        if recipe and recipe.energy and recipe.energy > 0 then
          local ok_speed, base = pcall(function()
            return prototype.get_crafting_speed(part_quality)
          end)
          local crafts = (ok_speed and base or 1) * (1 + speed) / recipe.energy
          machines = machines + 1
          local researched = 0
          if force then
            local ok_research, bonus = pcall(function() return force.recipes[recipe_name].productivity_bonus end)
            researched = ok_research and bonus or 0
          end
          local ok_cap, cap = pcall(function() return recipe.maximum_productivity end)
          local productivity = math.min(productivity + researched, (ok_cap and cap) or 3)
          -- (the recipe's quality: its ingredients are of it, and its products of it or better, as its quality modules give: see item_key.spread)
          local recipe_quality = item_key.quality_name(element_state.settings.recipe_quality)
          local function keyed(entry, quality_of)
            return entry.type == "item" and ("item/" .. item_key.of(entry.name, quality_of)) or key_of(entry)
          end
          for _, ingredient in pairs(recipe.ingredients) do
            local key = keyed(ingredient, recipe_quality)
            consumed[key] = (consumed[key] or 0) + ingredient.amount * crafts
          end
          local spread = item_key.spread(recipe_quality, quality, force)
          -- (a rocket silo's parts go into its rockets: nothing comes out)
          for _, product in pairs(prototype.type ~= "rocket-silo" and recipe.products or {}) do
            local made = flow_graph.product_amount(product, productivity) * crafts
            for _, share in ipairs(product.type == "item" and spread or { { recipe_quality, 1 } }) do
              local key = keyed(product, share[1])
              produced[key] = (produced[key] or 0) + made * share[2]
            end
          end
        end
      end
    end
  end
  return { produced = produced, consumed = consumed, machines = machines, power = power, parts = parts }
end

-- How many crafting machines stand in an area, and how many of them are working at this moment. Over time the
-- share says how well a design is balanced: machines that always work leave nothing idle.
function rates.activity(surface, area)
  local working, total = 0, 0
  for _, entity in pairs(surface.find_entities_filtered({ area = area, type = { "assembling-machine", "furnace" } })) do
    local ok, recipe = pcall(function()
      return entity.get_recipe() or entity.previous_recipe
    end)
    if ok and recipe then
      total = total + 1
      if entity.status == defines.entity_status.working then
        working = working + 1
      end
    end
  end
  return working, total
end

-- How much of its peak a solar panel makes on average over a day of `surface` (a LuaSurface, or nil for a planet's usual day): full by day, none
-- by night, the dusk and the dawn halfway - 70 % on a usual day. A space platform, or a surface that is always day, has no night.
function rates.daylight(surface)
  local dusk, evening, morning, dawn = 0.25, 0.45, 0.55, 0.75
  local always = false
  if surface then
    pcall(function()
      always = surface.always_day or surface.platform ~= nil
      dusk, evening, morning, dawn = surface.dusk, surface.evening, surface.morning, surface.dawn
    end)
  end
  if always then
    return 1
  end
  local share = dusk + (1 - dawn) + (evening - dusk) / 2 + (dawn - morning) / 2
  return (share == share and share > 0 and share <= 1) and share or 0.7
end

-- The same for a place a design is built for, by name ("nauvis", "vulcanus", "space-platform"): its surface where the game has one, else a usual
-- day (the editing area itself has no night, see lab/power.lua).
function rates.daylight_at(location)
  if location == "space-platform" then
    return 1
  end
  return rates.daylight(game.surfaces[location or "nauvis"])
end

-- What the producers among a design's parts (counted by name, see of_elements) make on average on `surface` (a LuaSurface, or nil for Nauvis),
-- watts: solar panels by the sun there (stronger on Vulcanus, a hundredth on Aquilo) over its day and night; generators, steam turbines and
-- fusion generators at their most, as the machines of these figures run at full speed.
local MAKERS = { ["solar-panel"] = true, generator = true, ["burner-generator"] = true, ["fusion-generator"] = true }
function rates.power_made(parts, surface)
  local made = 0
  for name, count in pairs(parts or {}) do
    local prototype = prototypes.entity[name]
    if prototype and MAKERS[prototype.type] then
      local most = 0
      pcall(function()
        most = (prototype.get_max_power_output("normal") or 0) * 60
      end)
      if most <= 0 then
        pcall(function()
          most = (prototype.get_max_energy_production("normal") or 0) * 60
        end)
      end
      if prototype.type == "solar-panel" then
        local sun, multiplier = 100, 1
        pcall(function()
          sun = surface and surface.get_property("solar-power") or 100
          multiplier = surface and surface.solar_power_multiplier or 1
        end)
        most = most * sun / 100 * multiplier * rates.daylight(surface)
      end
      if most == most and most < 1e15 then
        made = made + most * count
      end
    end
  end
  return made
end

return rates
