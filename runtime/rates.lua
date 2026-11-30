-- What a design makes and needs: every machine with a recipe counts with its speed and its modules, and what one
-- machine makes another uses cancels out, so what is left is the design's input and output (like a rate calculator).
local rates = {}
local item_key = require("runtime.item_key")
local flow_graph = require("runtime.flow_graph")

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
          speed, productivity = base * (1 + bonus_speed), bonus_productivity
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
  for _, entity in pairs(surface.find_entities_filtered({ area = area })) do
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

function rates.of_elements(elements, force)
  local produced, consumed, parts = {}, {}, {}
  local machines, power = 0, 0
  for _, element_state in pairs(elements) do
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
      for _, plan in pairs(element_state.settings and element_state.settings.items or {}) do
        local id = plan.id
        local item = prototypes.item[type(id) == "table" and id.name or id]
        -- (a module of a better quality does more: its effects at its quality, where the game tells them)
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
          speed = speed + (effects.speed or 0) * count
          productivity = productivity + (effects.productivity or 0) * count
          consumption = consumption + (effects.consumption or 0) * count
          quality = quality + (effects.quality or 0) * count
        end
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

return rates
