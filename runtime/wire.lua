-- Wires a design up for testing: finds where items would come in and go out and places the test setups there, so the
-- design can be run without building the supply by hand.
--
--  * A belt line that machines take from, and that nothing feeds, gets an input at its start: an infinity chest and
--    a loader of the belt's speed, the chest set to the items those machines need that the design does not make.
--  * A belt line that machines put onto gets an output at its end: a loader taking everything into a voiding chest.
--  * A machine's open fluid connections get an infinity pipe: set to the fluid for an input, draining it for an output.
--
-- What cannot be decided (a furnace without a recipe, a curved belt start, no room) is reported, not guessed.
local lab = require("runtime.lab")

local wire = {}

local BELT_TYPES = { ["transport-belt"] = true, ["underground-belt"] = true, splitter = true }
local LOADER_OF_BELT = {
  ["transport-belt"] = "loader", ["fast-transport-belt"] = "fast-loader", ["express-transport-belt"] = "express-loader",
  ["turbo-transport-belt"] = "turbo-loader",
}
local VECTOR = {
  [defines.direction.north] = { x = 0, y = -1 }, [defines.direction.east] = { x = 1, y = 0 },
  [defines.direction.south] = { x = 0, y = 1 }, [defines.direction.west] = { x = -1, y = 0 },
}

local function loader_for(belt)
  local base = belt.name:gsub("splitter", "transport-belt")
  base = base:gsub("underground%-belt", "transport-belt")
  local name = LOADER_OF_BELT[belt.name] or LOADER_OF_BELT[base]
  if name and prototypes.entity[name] then
    return name
  end
  for _, candidate in ipairs({ "turbo-loader", "express-loader", "fast-loader", "loader" }) do
    if prototypes.entity[candidate] then
      return candidate
    end
  end
  return "loader"
end

local function free(surface, name, position, direction, force)
  local ok, can = pcall(surface.can_place_entity, { name = name, position = position, direction = direction, force = force })
  return ok and can
end

-- Union of the belts that lead into one another.
local function belt_lines(belts)
  local parent = {}
  local function find(id)
    while parent[id] ~= id do
      parent[id] = parent[parent[id]]
      id = parent[id]
    end
    return id
  end
  for _, belt in ipairs(belts) do
    parent[belt.unit_number] = belt.unit_number
  end
  local function join(a, b)
    if a and b and parent[a.unit_number] and parent[b.unit_number] then
      parent[find(a.unit_number)] = find(b.unit_number)
    end
  end
  for _, belt in ipairs(belts) do
    local neighbours = belt.belt_neighbours
    for _, other in ipairs(neighbours.inputs) do
      join(belt, other)
    end
    for _, other in ipairs(neighbours.outputs) do
      join(belt, other)
    end
    if belt.type == "underground-belt" then
      join(belt, belt.neighbours)
    end
  end
  local lines = {}
  for _, belt in ipairs(belts) do
    local id = find(belt.unit_number)
    lines[id] = lines[id] or { belts = {}, set = {}, starts = {}, ends = {}, consumers = {}, producers = false }
    local line = lines[id]
    line.belts[#line.belts + 1] = belt
    line.set[belt.unit_number] = belt
    local neighbours = belt.belt_neighbours
    local entrance = belt.type == "underground-belt" and belt.belt_to_ground_type == "input"
    local exit = belt.type == "underground-belt" and belt.belt_to_ground_type == "output"
    if #neighbours.inputs == 0 and not exit then
      line.starts[#line.starts + 1] = belt
    end
    if #neighbours.outputs == 0 and not entrance then
      line.ends[#line.ends + 1] = belt
    end
  end
  return lines
end

-- The items a machine takes in that nothing in the design brings it: `supplied` is what reaches it already.
local function wanted_items(target, supplied)
  local names = {}
  if not (target and target.valid) then
    return names
  end
  local ok, recipe = pcall(function()
    return target.get_recipe()
  end)
  if ok and recipe then
    for _, ingredient in pairs(recipe.ingredients) do
      if ingredient.type == "item" and not supplied[ingredient.name] then
        names[#names + 1] = ingredient.name
      end
    end
  elseif target.type == "lab" then
    local ok_lab, packs = pcall(function()
      return target.prototype.lab_inputs
    end)
    for _, pack in ipairs(ok_lab and packs or {}) do
      names[#names + 1] = pack
    end
  end
  return names
end

local function sorted_unique(list)
  local seen, out = {}, {}
  for _, name in ipairs(list) do
    if not seen[name] then
      seen[name] = true
      out[#out + 1] = name
    end
  end
  table.sort(out)
  return out
end

-- One end of a belt: where the loader and the chest of a setup go, going outwards. `sign` is -1 behind a start,
-- +1 beyond an end.
local function setup_places(belt, sign)
  local vector = VECTOR[belt.direction]
  if not vector then
    return nil
  end
  local function at(distance)
    return { x = belt.position.x + vector.x * distance * sign, y = belt.position.y + vector.y * distance * sign }
  end
  return { loader = at(1.5), chest = at(3), direction = belt.direction }
end

-- The loader and the chest of a setup, at the given places. An input provides the items; an output voids them.
local function place_pair(surface, force, belt, places, kind, items)
  local loader = loader_for(belt)
  local loader_type = kind == "input" and "output" or "input"
  if not (free(surface, loader, places.loader, places.direction, force) and free(surface, "infinity-chest", places.chest, 0, force)) then
    return false, "no room"
  end
  local created = surface.create_entity({ name = loader, position = places.loader, direction = places.direction, force = force,
    type = loader_type, raise_built = false })
  local chest = surface.create_entity({ name = "infinity-chest", position = places.chest, force = force, raise_built = false })
  if not (created and chest) then
    return false, "not placed"
  end
  if kind == "input" then
    local filters = {}
    for index, name in ipairs(items) do
      if index <= 5 then
        filters[#filters + 1] = { name = name, count = prototypes.item[name].stack_size, mode = "exactly", index = index }
      end
    end
    chest.infinity_container_filters = filters
  else
    chest.remove_unfiltered_items = true
  end
  return true
end

local function place_setup(surface, force, belt, sign, kind, items)
  local places = setup_places(belt, sign)
  if not places then
    return false, "belt direction"
  end
  return place_pair(surface, force, belt, places, kind, items)
end

local DIRECTION_OF = {}
for direction, vector in pairs(VECTOR) do
  DIRECTION_OF[vector.x .. "," .. vector.y] = direction
end

-- The first tiles of a belt line, from its start, as far as it runs straight.
local function first_tiles(line)
  local tiles = { line.starts[1] }
  while #tiles < 12 do
    local follow = tiles[#tiles].belt_neighbours.outputs[1]
    if not (follow and line.set[follow.unit_number] and follow.direction == tiles[1].direction) then
      break
    end
    tiles[#tiles + 1] = follow
  end
  return tiles
end

-- Several items on one belt: a chest holds one item in practice (the loader takes from its first slot), so each
-- item gets its own loader at the side of the belt, which fills the lane on that side. The sides alternate, so
-- two items fill one lane each; more share lanes. Tries the first tiles of the line for room.
local function place_side_inputs(surface, force, line, items, report)
  local tiles = first_tiles(line)
  local vector = VECTOR[tiles[1].direction]
  local sides = { { x = -vector.y, y = vector.x }, { x = vector.y, y = -vector.x } }
  local placed = 0
  for index, item in ipairs(items) do
    local done = false
    for attempt = 0, 1 do
      local side = sides[(index + attempt - 1) % 2 + 1]
      for _, belt in ipairs(tiles) do
        local toward = DIRECTION_OF[(-side.x) .. "," .. (-side.y)]
        local places = {
          loader = { x = belt.position.x + side.x * 1.5, y = belt.position.y + side.y * 1.5 },
          chest = { x = belt.position.x + side.x * 3, y = belt.position.y + side.y * 3 },
          direction = toward,
        }
        if place_pair(surface, force, belt, places, "input", { item }) then
          done = true
          break
        end
      end
      if done then
        break
      end
    end
    if done then
      placed = placed + 1
      report.items[#report.items + 1] = item
    else
      report.skipped[#report.skipped + 1] = "no room beside the belt for the " .. item .. " supply"
    end
  end
  return placed
end

-- Whether a supply already stands at the start of a line, so running the wiring again does not add a second one.
local function has_supply(surface, tiles)
  local vector = VECTOR[tiles[1].direction] or { x = 0, y = 0 }
  local spots = { { x = tiles[1].position.x - vector.x * 3, y = tiles[1].position.y - vector.y * 3 } }
  for _, belt in ipairs(tiles) do
    for _, side in ipairs({ { x = -vector.y, y = vector.x }, { x = vector.y, y = -vector.x } }) do
      spots[#spots + 1] = { x = belt.position.x + side.x * 3, y = belt.position.y + side.y * 3 }
    end
  end
  for _, spot in ipairs(spots) do
    if #surface.find_entities_filtered({ name = "infinity-chest", position = spot, radius = 0.6 }) > 0 then
      return true
    end
  end
  return false
end

local PIPE_TYPES = { pipe = true, ["pipe-to-ground"] = true, ["storage-tank"] = true, pump = true, valve = true,
  ["infinity-pipe"] = true }

local function tile_of(position)
  return { x = math.floor(position.x) + 0.5, y = math.floor(position.y) + 0.5 }
end

local function place_infinity_pipe(surface, force, position, fluid, kind, report)
  if not free(surface, "infinity-pipe", position, 0, force) then
    return false
  end
  local pipe = surface.create_entity({ name = "infinity-pipe", position = position, force = force, raise_built = false })
  if not pipe then
    return false
  end
  pipe.set_infinity_pipe_filter({ name = fluid, percentage = kind == "input" and 1 or 0, mode = "exactly" })
  local key = kind == "input" and "fluid_inputs" or "fluid_outputs"
  report[key] = report[key] + 1
  return true
end

-- The pipes joined to a start, and the open ends among them. A pipe line that already holds an infinity pipe has its
-- supply (or drain) and is left alone.
local function pipe_network(start)
  local seen, ends, supplied = {}, {}, false
  local queue = { start }
  seen[start.unit_number] = true
  while #queue > 0 do
    local entity = table.remove(queue)
    if entity.name == "infinity-pipe" then
      supplied = true
    end
    for index = 1, entity.fluids_count do
      local ok, connections = pcall(entity.get_fluid_box_pipe_connections, index)
      for _, connection in ipairs(ok and connections or {}) do
        local target = connection.target
        if target and target.valid then
          if PIPE_TYPES[target.type] and not seen[target.unit_number] then
            seen[target.unit_number] = true
            queue[#queue + 1] = target
          end
        elseif connection.connection_type ~= "underground" then
          ends[#ends + 1] = tile_of(connection.target_position)
        end
      end
    end
  end
  return ends, supplied, seen
end

-- An infinity pipe for each fluid a machine takes in or puts out: on its open connection, or, where pipes already
-- lead away from it, at an open end of those pipes (normal or underground), so a line of pipes is fed or drained at
-- its far end.
local function wire_fluids(surface, force, machines, report)
  local done = {}
  for _, machine in ipairs(machines) do
    for index = 1, machine.fluids_count do
      local ok, connections = pcall(machine.get_fluid_box_pipe_connections, index)
      local ok_filter, filter = pcall(machine.get_fluid_filter, index)
      local fluid = ok_filter and filter and (filter.name or filter)
      local prototype = machine.get_fluid_box_prototype(index)
      prototype = prototype and (prototype.production_type and prototype or prototype[1])
      local kind = prototype and prototype.production_type
      if ok and fluid and (kind == "input" or kind == "output") then
        for _, connection in ipairs(connections) do
          local fits = (kind == "input" and connection.flow_direction ~= "output")
            or (kind == "output" and connection.flow_direction ~= "input")
          local target = connection.target
          if fits and not (target and target.valid) then
            if place_infinity_pipe(surface, force, tile_of(connection.target_position), fluid, kind, report) then
              break
            end
            report.skipped[#report.skipped + 1] = "no room for the " .. fluid .. " connection of " .. machine.name
          elseif fits and PIPE_TYPES[target.type] and not done[target.unit_number] then
            local ends, supplied, seen = pipe_network(target)
            for unit in pairs(seen) do
              done[unit] = true
            end
            if not supplied then
              local placed = false
              for _, position in ipairs(ends) do
                if place_infinity_pipe(surface, force, position, fluid, kind, report) then
                  placed = true
                  break
                end
              end
              if not placed then
                report.skipped[#report.skipped + 1] = "no open end of the pipes for the " .. fluid .. " of " .. machine.name
              end
            end
            break
          end
        end
      end
    end
  end
end

-- Wires up the design the player is editing. Returns {inputs, outputs, fluid_inputs, fluid_outputs, items, skipped}.
function wire.run(player)
  local surface, area = lab.editing_area(player)
  local report = { inputs = 0, outputs = 0, fluid_inputs = 0, fluid_outputs = 0, items = {}, skipped = {} }
  if not surface then
    return report
  end
  local force = player.force

  local belts, inserters, drills, machines = {}, {}, {}, {}
  for _, entity in pairs(surface.find_entities_filtered({ area = area })) do
    if entity.type ~= "entity-ghost" and not lab.is_test_part(entity.name) then
      if BELT_TYPES[entity.type] then
        belts[#belts + 1] = entity
      elseif entity.type == "inserter" then
        inserters[#inserters + 1] = entity
      elseif entity.type == "mining-drill" then
        drills[#drills + 1] = entity
      end
      local ok, count = pcall(function()
        return entity.fluids_count
      end)
      local ok_recipe, recipe = pcall(function()
        return entity.get_recipe()
      end)
      if ok_recipe and recipe then
        if ok and count and count > 0 then
          machines[#machines + 1] = entity
        end
      end
    end
  end

  local lines = belt_lines(belts)
  local function line_of(target)
    if target and target.valid and BELT_TYPES[target.type] then
      for _, line in pairs(lines) do
        if line.set[target.unit_number] then
          return line
        end
      end
    end
  end
  -- What a machine of the design makes reaches the next one by an inserter, or by a belt: both count as supplied.
  local function products_of(target)
    local ok, recipe = pcall(function()
      return target and target.valid and target.get_recipe()
    end)
    return ok and recipe and recipe.products or nil
  end
  local direct = {}
  for _, inserter in ipairs(inserters) do
    local products = products_of(inserter.pickup_target)
    if products then
      local drops = line_of(inserter.drop_target)
      local into = inserter.drop_target
      if drops then
        drops.products = drops.products or {}
      elseif into and into.valid and into.unit_number then
        direct[into.unit_number] = direct[into.unit_number] or {}
      end
      for _, product in pairs(products) do
        if drops then
          drops.products[product.name] = true
        elseif into and into.valid and into.unit_number then
          direct[into.unit_number][product.name] = true
        end
      end
    end
  end
  for _, inserter in ipairs(inserters) do
    local picks = line_of(inserter.pickup_target)
    if picks then
      local filters = {}
      for slot = 1, inserter.filter_slot_count do
        local filter = inserter.get_filter(slot)
        if filter then
          filters[#filters + 1] = filter.name or filter
        end
      end
      local target = inserter.drop_target
      local supplied = setmetatable({}, { __index = function(_, name)
        return (picks.products and picks.products[name])
          or (target and target.valid and target.unit_number and direct[target.unit_number] and direct[target.unit_number][name])
      end })
      local wanted = #filters > 0 and filters or wanted_items(target, supplied)
      if #wanted == 0 then
        report.skipped[#report.skipped + 1] = "an inserter takes from a belt but what it needs is not known"
      end
      picks.consumers[#picks.consumers + 1] = wanted
    end
    local drops = line_of(inserter.drop_target)
    if drops then
      drops.producers = true
    end
  end
  for _, drill in ipairs(drills) do
    local drops = line_of(drill.drop_target)
    if drops then
      drops.producers = true
    end
  end

  local ordered = {}
  for _, line in pairs(lines) do
    ordered[#ordered + 1] = line
  end
  table.sort(ordered, function(a, b)
    return a.belts[1].unit_number < b.belts[1].unit_number
  end)
  for _, line in ipairs(ordered) do
    if #line.consumers > 0 and #line.starts > 0 and not has_supply(surface, first_tiles(line)) then
      local items = {}
      for _, wanted in ipairs(line.consumers) do
        for _, name in ipairs(wanted) do
          items[#items + 1] = name
        end
      end
      items = sorted_unique(items)
      local start = line.starts[1]
      if start.belt_shape and start.belt_shape ~= "straight" then
        report.skipped[#report.skipped + 1] = "a belt line starts in a curve"
      elseif #items > 1 then
        report.inputs = report.inputs + place_side_inputs(surface, force, line, items, report)
      else
        local placed, reason = place_setup(surface, force, start, -1, "input", items)
        if placed then
          report.inputs = report.inputs + 1
          for _, name in ipairs(items) do
            report.items[#report.items + 1] = name
          end
        else
          report.skipped[#report.skipped + 1] = "an input was not placed: " .. tostring(reason)
        end
      end
    end
    if line.producers and #line.ends > 0 then
      local finish = line.ends[1]
      if finish.belt_shape and finish.belt_shape ~= "straight" then
        report.skipped[#report.skipped + 1] = "a belt line ends in a curve"
      else
        local placed, reason = place_setup(surface, force, finish, 1, "output")
        if placed then
          report.outputs = report.outputs + 1
        else
          report.skipped[#report.skipped + 1] = "an output was not placed: " .. tostring(reason)
        end
      end
    end
  end
  wire_fluids(surface, force, machines, report)
  report.items = sorted_unique(report.items)
  return report
end

return wire
