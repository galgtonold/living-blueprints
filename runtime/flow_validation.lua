-- Test helpers for tools/flow_validation.py: build a blueprint from a string on nauvis, find where items go in and out of it, and read what its
-- machines have made. Not used by the mod itself.
local validation = {}
-- (required here: a require inside a function stops the game, Factorio allows it only while control.lua loads)
local supply = require("runtime.supply")

local inventory

local function flatten(stack, out)
  if stack.is_blueprint_book then
    local inside = stack.get_inventory(defines.inventory.item_main)
    for index = 1, #inside do
      if inside[index].valid_for_read then
        flatten(inside[index], out)
      end
    end
  elseif stack.is_blueprint and stack.is_blueprint_setup() then
    out[#out + 1] = stack
  end
end

local function stacks_of(text)
  if inventory and inventory.valid then
    inventory.destroy()
  end
  inventory = game.create_inventory(1)
  local ok = pcall(function()
    return inventory[1].import_stack(text)
  end)
  local out = {}
  if ok and inventory[1].valid_for_read then
    flatten(inventory[1], out)
  end
  return out
end

-- The blueprints in a string (a book gives several): { index, label, entities }.
function validation.list(text)
  local result = {}
  for index, stack in ipairs(stacks_of(text)) do
    local names = {}
    for _, entity in pairs(stack.get_blueprint_entities() or {}) do
      names[entity.name] = (names[entity.name] or 0) + 1
    end
    local types = {}
    for name in pairs(names) do
      local prototype = prototypes.entity[name]
      types[name] = prototype and prototype.type or "unknown"
    end
    result[#result + 1] = { index = index, label = stack.label, names = names, types = types, count = stack.get_blueprint_entity_count() }
  end
  return result
end

local DIRECTION_VECTORS = { [0] = { 0, -1 }, [4] = { 1, 0 }, [8] = { 0, 1 }, [12] = { -1, 0 } }

-- Builds blueprint `index` of the string with its top left near (x, y) on nauvis. Returns the area it fills, where belts take items in and
-- put them out, and how many of each part there are.
function validation.build(text, index, x, y)
  local stack = stacks_of(text)[index]
  local surface = game.surfaces.nauvis
  local force = game.forces.player
  force.enable_all_recipes()
  local entities = stack.get_blueprint_entities() or {}
  local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
  for _, entity in pairs(entities) do
    left, top = math.min(left, entity.position.x), math.min(top, entity.position.y)
    right, bottom = math.max(right, entity.position.x), math.max(bottom, entity.position.y)
  end
  local area = { { x, y }, { x + (right - left) + 7, y + (bottom - top) + 7 } }
  -- Bare, buildable ground, and nothing left from an earlier blueprint.
  local tiles = {}
  for tx = math.floor(area[1][1]) - 2, math.ceil(area[2][1]) + 2 do
    for ty = math.floor(area[1][2]) - 2, math.ceil(area[2][2]) + 2 do
      tiles[#tiles + 1] = { name = "grass-1", position = { x = tx, y = ty } }
    end
  end
  surface.set_tiles(tiles)
  for _, old in pairs(surface.find_entities_filtered({ area = { { area[1][1] - 3, area[1][2] - 3 }, { area[2][1] + 3, area[2][2] + 3 } } })) do
    if old.valid and old.type ~= "character" then
      old.destroy()
    end
  end
  stack.build_blueprint({ surface = surface, force = force, position = { x = (area[1][1] + area[2][1]) / 2, y = (area[1][2] + area[2][2]) / 2 },
    build_mode = defines.build_mode.forced, raise_built = true })
  for _ = 1, 4 do
    for _, ghost in pairs(surface.find_entities_filtered({ area = area, type = "entity-ghost" })) do
      pcall(function()
        -- (a supply of the blueprint keeps its settings: items, rate, freshness)
        local tags = ghost.tags
        local _, built = ghost.revive({ raise_revive = true })
        if built and built.valid and tags and tags.lb_supply then
          supply.apply_settings(built, tags.lb_supply)
        end
      end)
    end
  end
  -- (labels a design puts at its inputs and outputs stand where the supplies and drains go: taken away)
  for _, label in pairs(surface.find_entities_filtered({ area = area, type = { "display-panel", "lamp" } })) do
    label.destroy()
  end
  -- An underground half whose other half is outside the blueprint (a tileable design's belt that comes in or goes out under its edge) is
  -- an ordinary belt here, so that a supply can feed it or a drain take from it.
  for _, half in pairs(surface.find_entities_filtered({ area = area, type = "underground-belt" })) do
    if half.valid and not half.underground_belt_neighbour then
      local spec = { name = (half.name:gsub("underground%-belt", "transport-belt")), position = half.position, direction = half.direction,
        force = half.force }
      if prototypes.entity[spec.name] then
        half.destroy()
        surface.create_entity(spec)
      end
    end
  end
  local leftover = #surface.find_entities_filtered({ area = area, type = "entity-ghost" })
  local counts = {}
  for _, entity in pairs(surface.find_entities_filtered({ area = area })) do
    counts[entity.name] = (counts[entity.name] or 0) + 1
  end
  return { area = area, counts = counts, ghosts = leftover }
end

-- Where belts of the built blueprint take items in and put them out. An input is a belt nothing leads into, with a free tile behind it and no
-- inserter putting items on it; an output is a belt that leads nowhere and that no inserter takes from. Each has the tile just outside.
local function occupied(surface, spot)
  return #surface.find_entities_filtered({ area = { { spot.x - 0.2, spot.y - 0.2 }, { spot.x + 0.2, spot.y + 0.2 } } }) > 0
end

local useful_start = require("runtime.wire").useful_start

function validation.ends(area)
  local surface = game.surfaces.nauvis
  local inputs, outputs = {}, {}
  local picked, dropped = {}, {}
  for _, inserter in pairs(surface.find_entities_filtered({ area = area, type = "inserter" })) do
    if inserter.pickup_target then picked[inserter.pickup_target.unit_number] = true end
    if inserter.drop_target then dropped[inserter.drop_target.unit_number] = true end
  end
  for _, belt in pairs(surface.find_entities_filtered({ area = area, type = { "transport-belt", "underground-belt" } })) do
    local vector = DIRECTION_VECTORS[belt.direction % 16]
    local neighbours = belt.belt_neighbours
    local is_exit = belt.type == "underground-belt" and belt.belt_to_ground_type == "output"
    local is_entrance = belt.type == "underground-belt" and belt.belt_to_ground_type == "input"
    if #neighbours.inputs == 0 and not is_exit and not dropped[belt.unit_number] then
      local behind = { x = belt.position.x - vector[1], y = belt.position.y - vector[2] }
      if not occupied(surface, behind) then
        inputs[#inputs + 1] = { x = behind.x, y = behind.y, direction = belt.direction, capacity = belt.prototype.belt_speed * 240,
          tier = useful_start(belt, picked, dropped) }
      end
    end
    if #neighbours.outputs == 0 and not is_entrance and not picked[belt.unit_number] then
      local ahead = { x = belt.position.x + vector[1], y = belt.position.y + vector[2] }
      if not occupied(surface, ahead) then
        outputs[#outputs + 1] = { x = ahead.x, y = ahead.y, direction = belt.direction }
      end
    end
  end
  -- A splitter's free output sides count as exits (its free input sides stay unused: a balancer is often fed on some of them only).
  for _, splitter in pairs(surface.find_entities_filtered({ area = area, type = "splitter" })) do
    local vector = DIRECTION_VECTORS[splitter.direction % 16]
    local sideways = { -vector[2], vector[1] }
    -- A splitter with nothing on either input side is fed from outside: one supply on its first side.
    local first_behind = { x = splitter.position.x - sideways[1] * 0.5 - vector[1], y = splitter.position.y - sideways[2] * 0.5 - vector[2] }
    local second_behind = { x = splitter.position.x + sideways[1] * 0.5 - vector[1], y = splitter.position.y + sideways[2] * 0.5 - vector[2] }
    if not occupied(surface, first_behind) and not occupied(surface, second_behind) then
      inputs[#inputs + 1] = { x = first_behind.x, y = first_behind.y, direction = splitter.direction, capacity = splitter.prototype.belt_speed * 240, tier = 2 }
    end
    for _, offset in ipairs({ -0.5, 0.5 }) do
      local base = { x = splitter.position.x + sideways[1] * offset, y = splitter.position.y + sideways[2] * offset }
      local behind = { x = base.x - vector[1], y = base.y - vector[2] }
      local ahead = { x = base.x + vector[1], y = base.y + vector[2] }
      if not occupied(surface, ahead) then
        outputs[#outputs + 1] = { x = ahead.x, y = ahead.y, direction = splitter.direction }
      end
    end
  end
  -- (the starts that lead to an inserter that takes from a belt are the places for supplies; with none of those, the starts that do not only
  -- lead to belts that machines put items on; with none of those, all)
  local candidates = inputs
  for _, wanted in ipairs({ 2, 1 }) do
    local kept = {}
    for _, input in ipairs(candidates) do
      if input.tier >= wanted then kept[#kept + 1] = input end
    end
    if #kept > 0 then
      inputs = kept
      break
    end
  end
  return { inputs = inputs, outputs = outputs, candidates = candidates }
end

-- Machines that need an item from outside: recipe ingredients that no machine in the area makes.
function validation.externals(area)
  local surface = game.surfaces.nauvis
  local made, needed = {}, {}
  for _, machine in pairs(surface.find_entities_filtered({ area = area, type = { "assembling-machine", "furnace" } })) do
    local recipe = machine.get_recipe()
    if recipe then
      for _, product in pairs(recipe.products) do made[product.name] = true end
      for _, ingredient in pairs(recipe.ingredients) do
        if ingredient.type == "item" then needed[ingredient.name] = true end
      end
    end
  end
  local result = {}
  for item in pairs(needed) do
    if not made[item] then result[#result + 1] = item end
  end
  table.sort(result)
  return result
end

-- Power for every separate electric network of the poles in the area: an energy source beside one pole of each.
function validation.power(area)
  local surface = game.surfaces.nauvis
  local done, count = {}, 0
  local ends = validation.ends(area)
  for _, pole in pairs(surface.find_entities_filtered({ area = area, type = "electric-pole" })) do
    local network = pole.electric_network_id
    if network and not done[network] then
      -- (not on the tile before a belt's start or after its end: that is where its supply or drain goes)
      local spots = {}
      local px, py = math.floor(pole.position.x + 0.5), math.floor(pole.position.y + 0.5)
      for d = 1, 4 do
        for dx = -d, d do
          for dy = -d, d do
            if math.max(math.abs(dx), math.abs(dy)) == d then
              local spot = { x = px + dx, y = py + dy }
              local free = true
              for _, list in ipairs({ ends.candidates, ends.outputs }) do
                for _, at in ipairs(list) do
                  if math.abs(at.x - spot.x) < 2.2 and math.abs(at.y - spot.y) < 2.2 then
                    free = false
                  end
                end
              end
              if free and surface.can_place_entity({ name = "electric-energy-interface", position = spot, force = game.forces.player }) then
                spots[#spots + 1] = spot
              end
            end
          end
        end
      end
      for _, spot in ipairs(spots) do
        if spot then
          local source = surface.create_entity({ name = "electric-energy-interface", position = spot, force = game.forces.player })
          if source then
            if source.electric_network_id == network then
              source.electric_buffer_size = 1e12
              source.power_production = 1e12 / 60
              source.power_usage = 0
              done[network] = true
              count = count + 1
              break
            end
            source.destroy()
          end
        end
      end
    end
  end
  return count
end

-- Machines and inserters that no pole of the design reaches (the blueprint relies on poles that are not in it): a pole of their own beside each,
-- joined to what is there, and a source on its network when it is on its own, so that what the game does is not decided by a missing pole.
function validation.power_gaps(area)
  local surface = game.surfaces.nauvis
  local added = 0
  for _, entity in pairs(surface.find_entities_filtered({ area = area, type = { "inserter", "assembling-machine", "furnace" } })) do
    if entity.status == defines.entity_status.no_power or entity.status == defines.entity_status.low_power then
      local spot = surface.find_non_colliding_position("medium-electric-pole", entity.position, 2.5, 0.5)
      local pole = spot and surface.create_entity({ name = "medium-electric-pole", position = spot, force = entity.force })
      if pole then
        added = added + 1
        for _, radius in ipairs({ 1.5, 2.5 }) do
          local place = surface.find_non_colliding_position("electric-energy-interface", pole.position, radius, 0.5)
          local source = place and surface.create_entity({ name = "electric-energy-interface", position = place, force = entity.force })
          if source then
            if source.electric_network_id == pole.electric_network_id then
              source.electric_buffer_size = 1e12
              source.power_production = 1e12 / 60
              source.power_usage = 0
              break
            end
            source.destroy()
          end
        end
      end
    end
  end
  return added
end

-- Fuel for burner machines (stone furnaces and the like), topped up so they never run dry.
function validation.fuel(area)
  for _, entity in pairs(game.surfaces.nauvis.find_entities_filtered({ area = area })) do
    if entity.valid and entity.burner and entity.burner.inventory then
      pcall(function()
        if entity.burner.inventory.get_item_count("coal") < 20 then
          entity.burner.inventory.insert({ name = "coal", count = 40 })
        end
      end)
    end
  end
end

-- Fills the output slots of the machines at the given spots with their products, as far as they go: the state a machine that cannot get
-- rid of its products ends up in, which a minute of play would only just start to reach.
function validation.prefill(area, spots)
  local surface = game.surfaces.nauvis
  local filled = 0
  for _, spot in ipairs(spots) do
    local machine = surface.find_entities_filtered({ position = { spot[1], spot[2] }, radius = 0.5, type = { "assembling-machine", "furnace" } })[1]
    local recipe = machine and machine.get_recipe()
    if recipe then
      for _, product in pairs(recipe.products) do
        if product.type == "item" then
          pcall(function()
            machine.get_output_inventory().insert({ name = product.name, count = 10000 })
          end)
        end
      end
      filled = filled + 1
    end
  end
  return filled
end

-- What the machines of an area have finished so far, by recipe and place. (`finished` counts the crafts productivity gives too: a biochamber's
-- 50 % made 1.5 for each craft the figures count; `bonus` is that productivity.)
function validation.machines(area)
  local result = {}
  for _, machine in pairs(game.surfaces.nauvis.find_entities_filtered({ area = area, type = { "assembling-machine", "furnace" } })) do
    local recipe = machine.get_recipe()
    -- What sits in the output slots (of the first product), in crafts: a machine that cannot get rid of its products piles them up, which
    -- is not a rate it can keep.
    local stock, per_craft = 0, 1
    if recipe then
      local product = recipe.products[1]
      if product and product.type == "item" then
        per_craft = math.max(0.01, ((product.amount or 1) * (product.probability or 1)) * (1 + (machine.productivity_bonus or 0)))
        stock = machine.get_output_inventory().get_item_count(product.name) / per_craft
      end
    end
    result[#result + 1] = { x = machine.position.x, y = machine.position.y, name = machine.name, recipe = recipe and recipe.name or nil,
      finished = machine.products_finished, stock = stock, status = tostring(machine.status), bonus = machine.productivity_bonus or 0 }
  end
  return result
end

-- Sampling of belts for tools/flow_trace.py: how many items lie on each lane of each belt tile of an area, averaged over many ticks. With the
-- speed of the belt that gives the flow where the belt is not backed up.
function validation.sample_start(area)
  local surface = game.surfaces.nauvis
  local tiles = {}
  for _, belt in pairs(surface.find_entities_filtered({ area = area, type = "transport-belt" })) do
    tiles[#tiles + 1] = { entity = belt, key = math.floor(belt.position.x) .. "," .. math.floor(belt.position.y), sum = { 0, 0 }, full = { 0, 0 },
      speed = belt.prototype.belt_speed * 60 }
  end
  storage.fv_sample = { tiles = tiles, count = 0 }
  return #tiles
end

function validation.sample_tick()
  local sample = storage.fv_sample
  if not sample then
    return
  end
  sample.count = sample.count + 1
  for _, tile in ipairs(sample.tiles) do
    if tile.entity.valid then
      for lane = 1, 2 do
        local held = tile.entity.get_transport_line(lane).get_item_count()
        tile.sum[lane] = tile.sum[lane] + held
        if held >= 4 then
          tile.full[lane] = tile.full[lane] + 1
        end
      end
    end
  end
end

function validation.sample_read()
  local sample = storage.fv_sample
  local result = {}
  for _, tile in ipairs(sample and sample.tiles or {}) do
    result[tile.key] = { left = tile.sum[1] / math.max(1, sample.count), right = tile.sum[2] / math.max(1, sample.count),
      full_left = tile.full[1] / math.max(1, sample.count), full_right = tile.full[2] / math.max(1, sample.count), speed = tile.speed }
  end
  storage.fv_sample = nil
  return result
end

-- A pipe on every open fluid connection of the machines in the area: an infinity pipe holding the fluid of an input (as much as is asked), one with
-- nothing chosen, which takes away what comes, on an output. Returns how many of each.
function validation.fluids(area)
  local surface = game.surfaces.nauvis
  local force = game.forces.player
  local inputs, outputs = 0, 0
  for _, machine in pairs(surface.find_entities_filtered({ area = area, type = { "assembling-machine", "furnace" } })) do
    local count = machine.fluids_count or 0
    for index = 1, count do
      local ok_filter, filter = pcall(function() return machine.get_fluid_filter(index) end)
      local ok_box, box = pcall(function() return machine.get_fluid_box_prototype(index) end)
      local kind = ok_box and box and box.production_type or nil
      local ok, connections = pcall(function() return machine.get_fluid_box_pipe_connections(index) end)
      for _, connection in ipairs(ok and connections or {}) do
        if not (connection.target and connection.target.valid) and connection.connection_type ~= "underground" and connection.target_position then
          local spot = { x = math.floor(connection.target_position.x) + 0.5, y = math.floor(connection.target_position.y) + 0.5 }
          local horizontal = math.abs(connection.target_position.x - connection.position.x) > 0.1
          local name = horizontal and supply.PIPE_H or supply.PIPE
          local pipe = surface.can_place_entity({ name = name, position = spot, force = force }) and surface.create_entity({ name = name, position = spot, force = force, raise_built = false })
          if pipe then
            if kind == "input" and ok_filter and filter then
              supply.set_pipe_fluid(pipe, filter.name)
              inputs = inputs + 1
            elseif kind == "output" then
              supply.register(pipe)
              outputs = outputs + 1
            else
              pipe.destroy()
            end
          end
        end
      end
    end
  end
  return { inputs = inputs, outputs = outputs }
end

return validation
