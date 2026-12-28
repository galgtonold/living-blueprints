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
local flow_graph = require("runtime.flow.flow_graph")
local supply = require("runtime.parts.supply")

local perf = require("runtime.base.perf")
local jobs = require("runtime.base.jobs")
local function shared_root()
  return storage.lb.lab
end
local wire = {}

local BELT_TYPES = { ["transport-belt"] = true, ["underground-belt"] = true, splitter = true }
local VECTOR = {
  [defines.direction.north] = { x = 0, y = -1 }, [defines.direction.east] = { x = 1, y = 0 },
  [defines.direction.south] = { x = 0, y = 1 }, [defines.direction.west] = { x = -1, y = 0 },
}
local BELT_KINDS = { ["transport-belt"] = true, ["underground-belt"] = true }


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
      join(belt, belt.underground_belt_neighbour)
    end
  end
  local lines = {}
  for _, belt in ipairs(belts) do
    local id = find(belt.unit_number)
    lines[id] = lines[id] or { belts = {}, set = {}, starts = {}, ends = {}, items = {}, wants = false, producers = false }
    local line = lines[id]
    line.belts[#line.belts + 1] = belt
    line.set[belt.unit_number] = belt
    local neighbours = belt.belt_neighbours
    local entrance = belt.type == "underground-belt" and belt.belt_to_ground_type == "input"
    local exit = belt.type == "underground-belt" and belt.belt_to_ground_type == "output"
    -- An underground with no other half (in a tiled design that half is in the next copy): its items come up from below here, or go down
    -- here and away. A supply behind such an exit feeds it, one after such an entrance drains it (see supply.coupled).
    local unpaired = belt.type == "underground-belt" and not belt.underground_belt_neighbour
    if exit and unpaired then
      local vector = VECTOR[belt.direction]
      local behind
      for step = 1, vector and (belt.prototype.max_underground_distance or 5) or 0 do
        behind = belt.surface.find_entities_filtered({ name = supply.NAMES, limit = 1, direction = belt.direction,
          position = { belt.position.x - vector.x * step, belt.position.y - vector.y * step } })[1]
        -- (not the drain of another line, which a belt runs into: see supply.coupled)
        if behind and behind.name ~= supply.UNDERGROUND and #behind.belt_neighbours.inputs > 0 then
          behind = nil
        end
        if behind then
          break
        end
      end
      if behind then
        line.feeder = line.feeder or behind
        line.feeders = line.feeders or {}
        line.feeders[belt.unit_number] = behind
      end
    end
    -- A supply behind the belt is not a belt that feeds it: the belt still starts there, and the supply is kept to be
    -- set again to what the line needs now.
    local fed = 0
    for _, other in ipairs(neighbours.inputs) do
      if supply.is_supply(other.name) then
        line.feeder = line.feeder or other
        line.feeders = line.feeders or {}
        line.feeders[belt.unit_number] = other
      else
        fed = fed + 1
      end
    end
    if fed == 0 and (not exit or unpaired) then
      line.starts[#line.starts + 1] = belt
    end
    if #neighbours.outputs == 0 and (not entrance or unpaired) then
      line.ends[#line.ends + 1] = belt
    end
  end
  return lines
end

-- The fuel a burner machine is given: coal when it burns that, else the first item of its fuel categories that burns, one that leaves nothing
-- behind before one that does (a nuclear reactor burns only uranium fuel cells, which leave a depleted cell: it got no fuel at all); nil for a
-- machine that does not burn fuel.
local function fuel_of(machine)
  local ok, burner = pcall(function()
    return machine.prototype.burner_prototype
  end)
  if not (ok and burner and burner.fuel_categories) then
    return nil
  end
  local best, leaves = nil, nil
  for name, item in pairs(prototypes.item) do
    if (item.fuel_value or 0) > 0 and item.burnt_result then
      local burns = false
      for _, category in ipairs(type(item.fuel_categories) == "table" and item.fuel_categories or {}) do
        burns = burns or burner.fuel_categories[category]
      end
      if burns and (not leaves or name < leaves) then
        leaves = name
      end
    end
    if (item.fuel_value or 0) > 0 and not item.burnt_result then
      local burns = false
      for _, category in ipairs(type(item.fuel_categories) == "table" and item.fuel_categories or {}) do
        burns = burns or burner.fuel_categories[category]
      end
      if burns then
        if name == "coal" then
          return name
        end
        if not best or name < best then
          best = name
        end
      end
    end
  end
  return best or leaves
end

-- What the supply of a belt line already puts on that a rocket silo does not build its parts from: the silo's cargo, or nil when there is none.
local function cargo_on(line, silo)
  local feeder = line.feeder
  if not (feeder and feeder.valid) then
    return nil
  end
  local ingredients = {}
  pcall(function()
    local recipe = silo.get_recipe() or silo.prototype.fixed_recipe
    for _, ingredient in ipairs(recipe.ingredients) do
      ingredients[ingredient.name] = true
    end
  end)
  local found, seen = {}, {}
  local config = supply.read(feeder)
  for _, side in ipairs({ config.left or {}, config.right or {} }) do
    for _, entry in ipairs(side) do
      local name = entry.name or entry
      if not ingredients[name] and not seen[name] then
        seen[name] = true
        found[#found + 1] = name
      end
    end
  end
  return #found > 0 and found or nil
end

-- The items a machine takes in that nothing in the design brings it: `supplied` is what reaches it already.
-- (`recipe_given`: the recipe to go by when the machine has none of its own, see `recipe_of` in scan)
local function wanted_items(target, supplied, recipe_given)
  local names = {}
  if not (target and target.valid) then
    return names
  end
  local ok, recipe = pcall(function()
    return target.get_recipe()
  end)
  recipe = (ok and recipe) or recipe_given
  if recipe then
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
  -- A burner machine needs fuel as well, unless the design brings it.
  local fuel = fuel_of(target)
  if fuel and not supplied[fuel] then
    names[#names + 1] = fuel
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

-- Items per second a machine takes of an ingredient.
local function demand_of(machine, name, recipe_given)
  -- (fuel: the machine's power over the energy a piece gives)
  if name == fuel_of(machine) then
    local ok_fuel, rate = pcall(function()
      local burner = machine.prototype.burner_prototype
      return machine.prototype.get_max_energy_usage(machine.quality) * 60 / (prototypes.item[name].fuel_value * (burner.effectivity or 1))
    end)
    if ok_fuel and rate then
      return rate
    end
  end
  local ok, value = pcall(function()
    local recipe = machine.get_recipe() or recipe_given
    for _, ingredient in pairs(recipe.ingredients) do
      if ingredient.name == name and ingredient.type == "item" then
        return ingredient.amount * machine.crafting_speed / recipe.energy
      end
    end
    return 0
  end)
  return ok and value or 0
end

-- Items per second an inserter moves (its swing speed, and what it carries in one swing).
local INSERTER_SPEED = { inserter = 0.83, ["long-handed-inserter"] = 1.15, ["fast-inserter"] = 2.31,
  ["bulk-inserter"] = 4.62, ["stack-inserter"] = 4.62 }

local function inserter_throughput(inserter)
  -- (a loader, a table and not an entity, see loader_as_inserter: as much as its belt carries)
  if type(inserter) == "table" then
    return inserter.rate
  end
  -- (the figure the flow model uses, hand size included)
  local ok, rate = pcall(flow_graph.inserter_rate, inserter)
  return ok and rate or INSERTER_SPEED[inserter.name] or 0.83
end

-- Whether what is put on a belt is worth putting there: not when it only reaches belts that machines put items on (a belt that starts with
-- nothing feeding it to make another a side-load, with nothing taking from where it leads). A belt that leads to an inserter that takes from
-- it (`picked`: belt unit number -> true), or to nothing at all, is kept. (`dropped`: the belts inserters put items on.)
local function useful_start(start, picked, dropped)
  local seen, stack = {}, { start }
  local reaches_dropped = false
  while #stack > 0 do
    local belt = table.remove(stack)
    if belt.valid and not seen[belt.unit_number] then
      seen[belt.unit_number] = true
      if picked[belt.unit_number] then
        return 2
      end
      reaches_dropped = reaches_dropped or dropped[belt.unit_number] == true
      for _, other in ipairs(belt.belt_neighbours.outputs) do
        stack[#stack + 1] = other
      end
      if belt.type == "underground-belt" and belt.belt_to_ground_type == "input" and belt.underground_belt_neighbour then
        stack[#stack + 1] = belt.underground_belt_neighbour
      end
    end
  end
  return reaches_dropped and 0 or 1
end

-- Whether a belt start leads, along its own stretch (before it joins another belt or reaches a splitter), to a belt that a drill or a machine
-- puts its products on directly: that is the machine's output belt, never a place for a supply (a recycler drops on the second belt of its
-- output stretch, and the supply put at the first filled the belt it was to put its products on).
local function machine_output_start(start, machine_dropped)
  local belt, steps = start, 0
  while belt and belt.valid and steps < 400 do
    if machine_dropped[belt.unit_number] then
      return true
    end
    steps = steps + 1
    local outputs = belt.belt_neighbours.outputs
    local nxt = outputs[1]
    if belt.type == "underground-belt" and belt.belt_to_ground_type == "input" then
      nxt = belt.underground_belt_neighbour
    elseif #outputs ~= 1 then
      return false
    end
    if nxt and nxt.valid and machine_dropped[nxt.unit_number] then
      return true
    end
    if not nxt or nxt.type == "splitter" or #nxt.belt_neighbours.inputs > 1 then
      return false
    end
    belt = nxt
  end
  return false
end

-- The tiles a belt piece fills: one, or the two of a splitter (side by side, across its direction).
local function tiles_of(belt)
  if belt.type ~= "splitter" then
    return { { x = belt.position.x, y = belt.position.y } }
  end
  local vector = VECTOR[belt.direction]
  if not vector then
    return {}
  end
  local side = { x = -vector.y * 0.5, y = vector.x * 0.5 }
  return { { x = belt.position.x - side.x, y = belt.position.y - side.y }, { x = belt.position.x + side.x, y = belt.position.y + side.y } }
end

-- The lanes a supply at a start must leave free, going along the belt from the start until it joins another belt from the side (or ends, or
-- reaches a splitter): a lane that a machine's inserter puts its items on along the way carries those (gears put on the belt that is to bring
-- the copper too got the copper on both lanes, and no gear ever got on). Returns { [lane] = true } and whether the stretch then joins another
-- belt from the side: both its lanes go onto one lane there, so with anything put on it, the whole stretch is that item's.
-- Whether something comes along a belt that joins another: an inserter puts items on it or on a belt before it, or a supply feeds it.
local function carries_items(belt, dropped_lanes)
  local queue, seen, index = { belt }, {}, 1
  while queue[index] and index <= 500 do
    local here = queue[index]
    index = index + 1
    if here.valid and not seen[here.unit_number] then
      seen[here.unit_number] = true
      if dropped_lanes[here.unit_number] and next(dropped_lanes[here.unit_number]) then
        return true
      end
      for _, other in ipairs(here.belt_neighbours.inputs) do
        if supply.is_supply(other.name) then
          return true
        end
        queue[#queue + 1] = other
      end
      if here.type == "underground-belt" and here.belt_to_ground_type == "output" and here.underground_belt_neighbour then
        queue[#queue + 1] = here.underground_belt_neighbour
      end
    end
  end
  return false
end

local function stretch_lanes(start, dropped_lanes)
  local blocked, sideloads = {}, false
  local belt, steps, seen = start, 0, {}
  while belt and belt.valid and steps < 2000 and not seen[belt.unit_number] do
    seen[belt.unit_number] = true
    steps = steps + 1
    for lane in pairs(dropped_lanes[belt.unit_number] or {}) do
      blocked[lane] = true
    end
    -- (a belt that joins this one from the side puts what it carries on the lane on its side: a supply's items there would stop it, as circuits
    -- on both lanes stopped the batteries side-loaded onto a robot frame belt)
    local forward = VECTOR[belt.direction]
    if forward and belt.type == "transport-belt" and belt.belt_shape == "straight" then
      for _, other in ipairs(belt.belt_neighbours.inputs) do
        if other.direction ~= belt.direction and not supply.is_supply(other.name) and carries_items(other, dropped_lanes) then
          local dx, dy = other.position.x - belt.position.x, other.position.y - belt.position.y
          -- (looking along the belt, its left is the forward direction turned a quarter against the clock: north's left is west)
          local on_left = dx * forward.y - dy * forward.x > 0
          blocked[on_left and 1 or 2] = true
        end
      end
    end
    if belt.type == "splitter" then
      break
    end
    local nextone
    if belt.type == "underground-belt" and belt.belt_to_ground_type == "input" then
      nextone = belt.underground_belt_neighbour
    else
      nextone = belt.belt_neighbours.outputs[1]
    end
    if not (nextone and nextone.valid) then
      break
    end
    -- (a belt that turns carries its lanes on; one met from its side, going straight on, takes the stretch's items onto one of its lanes)
    if nextone.type == "transport-belt" and nextone.direction ~= belt.direction and nextone.belt_shape == "straight" then
      sideloads = true
      break
    end
    if nextone.type ~= "transport-belt" and nextone.type ~= "underground-belt" and nextone.direction ~= belt.direction then
      sideloads = true
      break
    end
    belt = nextone
  end
  return blocked, sideloads
end

-- The supply of a belt line: the belt tile behind its start, set to put the item chosen for each lane on that lane
-- (a lane with no item would take away what comes in). It adds nothing else to the design; it is a test part. `entries`
-- says for each item its lane (1 left, 2 right, or both). Returns 1 when it was placed, else 0.
local function place_supply(surface, force, line, entries, report, dropped_lanes)
  local line_left, line_right = {}, {}
  for _, entry in ipairs(entries) do
    for _, lane in ipairs(entry.lanes) do
      table.insert(lane == 1 and line_left or line_right, entry.item)
    end
  end
  -- A supply already standing behind a start of the line (from an earlier wire-up, maybe for machines that are gone) is set to what the line
  -- needs now, and nothing is placed beside it. Every other start of the line gets a supply of its own: a line that has two belts side-loading
  -- onto the belt that is used (two undergrounds, say) needs both of them fed.
  local function names(list)
    local out = {}
    for _, item in ipairs(list) do
      out[#out + 1] = item.name or item
    end
    return table.concat(out, ",")
  end
  local placed = 0
  for _, start in ipairs(line.starts) do
    local feeder = line.feeders and line.feeders[start.unit_number]
    -- (what an inserter puts on the start's stretch has its lane: see stretch_lanes)
    local blocked, sideloads = stretch_lanes(start, dropped_lanes or {})
    local left, right = line_left, line_right
    -- A lane an inserter puts its product on gets nothing from the supply. What was meant for it goes on the other lane when that one is free and
    -- empty (the only way left to bring it: one item a side, as the lanes are planned); else it is told that the belt cannot bring it.
    local function names_of(list)
      local out = {}
      for _, item in ipairs(list) do
        out[#out + 1] = "[item=" .. (item.name or item) .. "]"
      end
      return table.concat(out, " ")
    end
    local function cannot(list, other)
      -- (an item the other side carries as well is brought there: nothing is missing)
      local on_other = {}
      for _, item in ipairs(other or {}) do
        on_other[item.name or item] = true
      end
      local missing = {}
      for _, item in ipairs(list) do
        if not on_other[item.name or item] then
          missing[#missing + 1] = item
        end
      end
      list = missing
      if #list > 0 then
        report.skipped[#report.skipped + 1] = { "lb.wire-inserter-side", names_of(list) }
      end
    end
    if blocked[1] and not blocked[2] then
      if #right == 0 then
        right = left
      else
        cannot(left, right)
      end
      left = {}
    elseif blocked[2] and not blocked[1] then
      if #left == 0 then
        left = right
      else
        cannot(right, left)
      end
      right = {}
    elseif blocked[1] and blocked[2] then
      cannot(left)
      cannot(right)
      left, right = {}, {}
    end
    if sideloads and next(blocked) or (#left == 0 and #right == 0) then
      -- Nothing to bring here: a supply from an earlier wiring up goes.
      if feeder and feeder.valid then
        supply.forget(feeder)
        feeder.destroy()
        report.removed = (report.removed or 0) + 1
      end
    elseif feeder and feeder.valid then
      local current = supply.read(feeder)
      if names(current.left) ~= names(left) or names(current.right) ~= names(right) then
        supply.configure(feeder, left, right)
        report.reconfigured = (report.reconfigured or 0) + 1
        for _, item in ipairs(left) do report.items[#report.items + 1] = item end
        for _, item in ipairs(right) do report.items[#report.items + 1] = item end
      end
    else
      local vector = VECTOR[start.direction]
      if not vector then
        report.skipped[#report.skipped + 1] = { "lb.wire-curve-start" }
      else
        -- A splitter takes two belts: a supply goes behind each of its sides that nothing feeds.
        local here = 0
        for _, tile in ipairs(tiles_of(start)) do
          local at = { x = tile.x - vector.x, y = tile.y - vector.y }
          -- (the exit of an underground that comes from the next copy: an underground supply goes where the entrance would, the first free
          -- tile within reach, and looks like one; the belt it passes under is left as it is)
          local name, kind = supply.NAME, nil
          -- (only an exit: an entrance a line starts at is fed by a plain supply behind it, as a belt is)
          if start.type == "underground-belt" and start.belt_to_ground_type == "output" and not start.underground_belt_neighbour then
            name, kind = supply.UNDERGROUND, "input"
            for step = 1, start.prototype.max_underground_distance or 5 do
              local spot = { x = tile.x - vector.x * step, y = tile.y - vector.y * step }
              if free(surface, name, spot, start.direction, force) then
                at = spot
                break
              end
            end
          end
          if free(surface, name, at, start.direction, force) then
            local entity = surface.create_entity({ name = name, position = at, direction = start.direction, force = force, type = kind,
              raise_built = false })
            if entity then
              supply.configure(entity, left, right)
              here = here + 1
            end
          elseif start.type ~= "splitter" then
            report.skipped[#report.skipped + 1] = { "lb.wire-no-room-supply" }
          end
        end
        placed = placed + here
        if here > 0 then
          for _, item in ipairs(left) do report.items[#report.items + 1] = item end
          for _, item in ipairs(right) do report.items[#report.items + 1] = item end
        end
      end
    end
  end
  return placed
end

-- The drain of a belt line: the same tile beyond its end, with no item chosen, so it takes away what arrives.
local function place_drain(surface, force, belt)
  local vector = VECTOR[belt.direction]
  if not vector then
    return false
  end
  -- (a splitter has two ends: both are drained, where nothing continues)
  local placed, reason = 0, nil
  for _, tile in ipairs(tiles_of(belt)) do
    local at = { x = tile.x + vector.x, y = tile.y + vector.y }
    -- (after an underground entrance with no exit, a drain from an earlier wiring up is kept: the game does not count it as what the belt leads
    -- to; and a new one goes on the first free tile within reach, as the exit would)
    -- (only after an entrance, whose items go down: at an exit the items come up and on, and a line that ends there ends in a plain drain in front
    -- of it, as a belt does; an underground drain there was taken for the feeder of the line behind it)
    local standing
    local name, kind = supply.NAME, nil
    if belt.type == "underground-belt" and belt.belt_to_ground_type == "input" then
      name, kind = supply.UNDERGROUND, "output"
      for step = 1, belt.prototype.max_underground_distance or 5 do
        local spot = { x = tile.x + vector.x * step, y = tile.y + vector.y * step }
        standing = surface.find_entities_filtered({ name = supply.NAMES, limit = 1, position = spot, direction = belt.direction })[1]
        if standing then
          break
        end
        if free(surface, name, spot, belt.direction, force) then
          at = spot
          break
        end
      end
    end
    if standing then
      supply.configure(standing, {}, {})
      placed = placed + 1
    elseif free(surface, name, at, belt.direction, force) then
      local entity = surface.create_entity({ name = name, position = at, direction = belt.direction, force = force, type = kind,
        raise_built = false })
      if entity then
        supply.configure(entity, {}, {})
        placed = placed + 1
      end
    elseif belt.type ~= "splitter" then
      reason = { "lb.wire-no-room" }
    end
  end
  return placed > 0, reason
end

-- The lane (1 left, 2 right, looking along the belt) an inserter puts its items on: the one on the far side of the belt from the inserter.
local function drop_lane(inserter)
  -- (a loader fills both lanes)
  if type(inserter) == "table" then
    return nil
  end
  local target = inserter.drop_target
  if not (target and target.valid and BELT_KINDS[target.type]) then
    return nil
  end
  local vector = VECTOR[target.direction]
  if not vector or target.type == "splitter" then
    return nil
  end
  local drop = inserter.drop_position
  local across = (drop.x - target.position.x) * vector.y + (drop.y - target.position.y) * -vector.x
  return across > 0 and 1 or 2
end

-- The one item an inserter puts on a belt, when it is known: what a machine it takes from makes, or its filter. nil when there is no telling.
local function item_dropped(inserter, recipe_of)
  local source = inserter.pickup_target
  if not (source and source.valid) then
    return nil
  end
  local filter = inserter.filter_slot_count > 0 and inserter.get_filter(1)
  if filter then
    return filter.name or filter
  end
  local ok, recipe = pcall(function()
    return source.get_recipe and source.get_recipe()
  end)
  recipe = (ok and recipe) or (recipe_of and recipe_of(source)) or nil
  if recipe then
    local made = {}
    for _, product in ipairs(recipe.products) do
      if product.type == "item" then
        made[#made + 1] = product.name
      end
    end
    if #made == 1 then
      return made[1]
    end
  end
  return nil
end

-- Which lane each item of a line goes on. The heaviest items are placed first, each on the lane with less demand so
-- far; an item one lane cannot carry goes on both. Warns where a lane still cannot carry what is wanted.
-- Where an item stands in the game's lists (its group, subgroup and order): items that are wanted alike go on a belt in that order (a lab's packs:
-- red and green first, as research goes, when only two fit).
local function item_rank(name)
  local ok, rank = pcall(function()
    local item = prototypes.item[name]
    return item.group.order .. "|" .. item.subgroup.order .. "|" .. item.order
  end)
  return ok and rank or "~"
end

local function plan_lanes(line, report)
  local items = {}
  for name, rate in pairs(line.items) do
    items[#items + 1] = { item = name, rate = rate, rank = item_rank(name) }
  end
  table.sort(items, function(a, b)
    if a.rate ~= b.rate then
      return a.rate > b.rate
    end
    if a.rank ~= b.rank then
      return a.rank < b.rank
    end
    return a.item < b.item
  end)
  local load = { 0, 0 }
  local entries = {}
  -- A lane an inserter already puts its items on is fixed: the supply puts nothing else there, and what the line needs of that item is made by the
  -- machine. The items that are left go on the lanes that are free.
  local free_lanes = {}
  for lane = 1, 2 do
    if not (line.fixed and line.fixed[lane]) then
      free_lanes[#free_lanes + 1] = lane
    end
  end
  local rest = {}
  for _, item in ipairs(items) do
    local fixed_here = line.fixed and (line.fixed[1] == item.item or line.fixed[2] == item.item)
    if not fixed_here then
      rest[#rest + 1] = item
    end
  end
  items = rest
  -- At most one item on each side of a belt: items mixed on a lane would not reach the machines in the right ratio. A
  -- third item has no place on this belt; the heaviest two are kept and the others are told.
  for position, item in ipairs(items) do
    local lane = free_lanes[position]
    if not lane then
      local taken = line.fixed and (line.fixed[1] or line.fixed[2]) or nil
      report.skipped[#report.skipped + 1] = taken
        and { "lb.wire-lane-taken", "[item=" .. item.item .. "]", "[item=" .. taken .. "]" }
        or { "lb.wire-two-items", "[item=" .. item.item .. "]" }
    else
      local entry = { item = item.item, lanes = { lane }, share = 1 }
      load[lane] = item.rate
      entries[#entries + 1] = entry
    end
  end
  -- (a lane that carries less than its machines want is not told here either: the machine status shows the machines it holds back)
  return entries
end

local PIPE_TYPES = { pipe = true, ["pipe-to-ground"] = true, ["storage-tank"] = true, pump = true, valve = true,
  ["infinity-pipe"] = true }

local function tile_of(position)
  return { x = math.floor(position.x) + 0.5, y = math.floor(position.y) + 0.5 }
end

-- The tile an open connection leads to, with whether the connection runs east to west.
local function end_of(connection)
  local tile = tile_of(connection.target_position)
  tile.horizontal = math.abs(connection.target_position.x - connection.position.x) > 0.1
  return tile
end

-- Where the other half of an underground pipe with none would be (its underground side `connection` open, as in a tiled design whose other half
-- is in the next copy): the first free tile within its reach, with the underground infinity pipe that faces back to it. nil when there is none.
local function underground_end(surface, force, entity, connection)
  local dx, dy = connection.target_position.x - connection.position.x, connection.target_position.y - connection.position.y
  local length = math.sqrt(dx * dx + dy * dy)
  if length < 0.1 then
    return nil
  end
  dx, dy = math.floor(dx / length + 0.5), math.floor(dy / length + 0.5)
  local name = (dx > 0 and supply.PIPE_UNDER.west) or (dx < 0 and supply.PIPE_UNDER.east) or (dy > 0 and supply.PIPE_UNDER.north) or supply.PIPE_UNDER.south
  local reach = 10
  pcall(function()
    for _, prototype in pairs(entity.prototype.fluidbox_prototypes[1].pipe_connections) do
      if prototype.connection_type == "underground" and prototype.max_underground_distance then
        reach = prototype.max_underground_distance
      end
    end
  end)
  for step = 1, reach do
    local spot = { x = entity.position.x + dx * step, y = entity.position.y + dy * step, under = name }
    if free(surface, name, spot, 0, force) then
      return spot
    end
  end
  return nil
end

local function place_infinity_pipe(surface, force, position, fluid, kind, report)
  -- It joins front and back only, so it lies along the line the pipe it joins comes from (the underground one: facing back to its pipe).
  local name = position.under or (position.horizontal and supply.PIPE_H or supply.PIPE)
  if not free(surface, name, position, 0, force) then
    return false
  end
  local pipe = surface.create_entity({ name = name, position = position, force = force, raise_built = false })
  if not pipe then
    return false
  end
  -- An input holds the fluid; an output has none chosen, so it takes away what comes in (see parts/supply.lua).
  if kind == "input" then
    supply.set_pipe_fluid(pipe, fluid)
  else
    supply.register(pipe)
  end
  local key = kind == "input" and "fluid_inputs" or "fluid_outputs"
  report[key] = report[key] + 1
  return true
end

-- The pipes joined to a start, and the open ends among them, best first: where an underground pipe comes out above
-- the ground, then the straight on end of a pipe that is the last of its line, then any other open side. A pipe line
-- that already holds an infinity pipe has its supply (or drain) and is left alone.
local function pipe_network(start, surface, force)
  local seen, supplied = {}, false
  -- (the machines the pipes join, besides the pipes: what they make or use of the fluid, see wire_fluids)
  local machines = {}
  -- (an underground pipe whose other half is not there: fed below ground, after a plain end of a line and before any other open side)
  local best, middle, deep, rest = {}, {}, {}, {}
  local queue = { start }
  seen[start.unit_number] = true
  while #queue > 0 do
    local entity = table.remove(queue)
    if supply.is_pipe(entity.name) then
      supplied = true
    end
    local joined, open = {}, {}
    for index = 1, entity.fluids_count do
      local ok, connections = pcall(entity.get_fluid_box_pipe_connections, index)
      for _, connection in ipairs(ok and connections or {}) do
        local target = connection.target
        if target and target.valid then
          joined[#joined + 1] = connection
          if PIPE_TYPES[target.type] and not seen[target.unit_number] then
            seen[target.unit_number] = true
            queue[#queue + 1] = target
          elseif not PIPE_TYPES[target.type] then
            machines[target.unit_number] = target
          end
        elseif connection.connection_type ~= "underground" then
          open[#open + 1] = connection
        elseif surface then
          deep[#deep + 1] = underground_end(surface, force, entity, connection)
        end
      end
    end
    if entity.type == "pipe-to-ground" then
      for _, connection in ipairs(open) do
        best[#best + 1] = end_of(connection)
      end
    elseif #joined == 1 and #open > 0 then
      -- The last pipe of a line: straight on from the pipe it is joined to.
      local from = joined[1].target_position
      local ahead = { x = 2 * entity.position.x - from.x, y = 2 * entity.position.y - from.y }
      local straight
      for _, connection in ipairs(open) do
        local tp = connection.target_position
        if math.abs(tp.x - ahead.x) < 0.1 and math.abs(tp.y - ahead.y) < 0.1 then
          straight = connection
        end
      end
      middle[#middle + 1] = end_of(straight or open[1])
      -- (and its other open sides after that: straight on may be taken, by a belt, say, where a side is free)
      for _, connection in ipairs(open) do
        if connection ~= (straight or open[1]) then
          rest[#rest + 1] = end_of(connection)
        end
      end
    else
      for _, connection in ipairs(open) do
        rest[#rest + 1] = end_of(connection)
      end
    end
  end
  local ends = {}
  for _, list in ipairs({ best, middle, deep, rest }) do
    for _, position in ipairs(list) do
      ends[#ends + 1] = position
    end
  end
  return ends, supplied, seen, machines
end

-- Whether a machine makes (`kind` "output") or uses ("input") a fluid at one of its fluid boxes: the acid plant whose pipe leads to the battery plant
-- supplies that plant's acid, no infinity pipe is wanted for it.
local function machine_fluid(machine, fluid, kind)
  for index = 1, machine.valid and machine.fluids_count or 0 do
    local ok_filter, filter = pcall(machine.get_fluid_filter, index)
    local name = ok_filter and filter and (filter.name or filter)
    local prototype = machine.get_fluid_box_prototype(index)
    prototype = prototype and (prototype.production_type and prototype or prototype[1])
    if name == fluid and prototype and prototype.production_type == kind then
      return true
    end
  end
  return false
end

-- A part that burns a fluid (its energy source is of type "fluid": other mods' fluid-fuelled inserters, machines, drills): which of its boxes
-- that is, and the fluid to feed it, by prototype name; false for a part with none. The box's own filter, else a fluid that burns (the one with
-- the most energy, the same every time). A part that takes a fluid's heat instead of burning it gets one only by its filter.
local fuel_boxes = {}
local fuel_fluid
local function fuel_box(entity)
  local known = fuel_boxes[entity.name]
  if known ~= nil then
    return known
  end
  local found = false
  pcall(function()
    local source = entity.prototype.fluid_energy_source_prototype
    if source and source.fluid_box then
      local filter = source.fluid_box.filter
      found = { index = source.fluid_box.index, filter = filter and (filter.name or filter) or nil, burns = source.burns_fluid }
    end
  end)
  fuel_boxes[entity.name] = found
  return found
end
local function default_fuel()
  if fuel_fluid == nil then
    fuel_fluid = false
    local best
    for name, fluid in pairs(prototypes.fluid) do
      if (fluid.fuel_value or 0) > 0 and not fluid.hidden
          and (not best or fluid.fuel_value > best.fuel_value or (fluid.fuel_value == best.fuel_value and name < best.name)) then
        best = fluid
      end
    end
    fuel_fluid = best and best.name or false
  end
  return fuel_fluid or nil
end
-- The fuel to feed a part's box `index`, or nil when it is not its fuel box: its filter, what is in it now, or a fluid that burns.
local function fuel_of(machine, index)
  local fuel = fuel_box(machine)
  if not fuel then
    return nil
  end
  local ok, box = pcall(machine.get_fluid_box_prototype, index)
  box = ok and box and (box.production_type and box or box[1]) or nil
  if not (box and box.index == fuel.index) then
    return nil
  end
  if fuel.filter then
    return fuel.filter
  end
  local ok_now, now = pcall(machine.get_fluid, index)
  if ok_now and now and now.name then
    return now.name
  end
  return fuel.burns and default_fuel() or nil
end

-- An infinity pipe for each fluid a machine takes in or puts out: on its open connection, or, where pipes already
-- lead away from it, at an open end of those pipes (normal or underground), so a line of pipes is fed or drained at
-- its far end.
local function wire_fluids(surface, force, machines, report, ctx, budget)
  local done = ctx.done
  local last = math.min(#machines, ctx.index + budget - 1)
  for number = ctx.index, last do
    local machine = machines[number]
    for index = 1, machine.valid and machine.fluids_count or 0 do
      local ok, connections = pcall(machine.get_fluid_box_pipe_connections, index)
      local ok_filter, filter = pcall(machine.get_fluid_filter, index)
      local fluid = ok_filter and filter and (filter.name or filter)
      local prototype = machine.get_fluid_box_prototype(index)
      prototype = prototype and (prototype.production_type and prototype or prototype[1])
      local kind = prototype and prototype.production_type
      -- (the box a part burns its fuel from: it takes that fuel in, whatever kind of box it is)
      local fuel = fuel_of(machine, index)
      if fuel then
        fluid, kind = fuel, "input"
      end
      -- (boilers side by side pass their water on to each other: one infinity pipe for the row of them, not one each)
      local segment
      if machine.type == "boiler" and kind == "input" then
        pcall(function()
          segment = machine.get_fluid_segment_id(index)
        end)
        ctx.segments = ctx.segments or {}
      end
      if segment and ctx.segments[segment] then
        ok = false
      elseif segment then
        ctx.segments[segment] = true
      end
      if ok and fluid and (kind == "input" or kind == "output") then
        -- Pipes already leading away from any of the connections come first: a connection left open next to them
        -- is an alternative place for the same pipe, not one more to supply or drain.
        local ordered = {}
        local piped, open = {}, {}
        for _, connection in ipairs(connections) do
          local target = connection.target
          table.insert(target and target.valid and piped or open, connection)
        end
        for _, connection in ipairs(piped) do
          ordered[#ordered + 1] = connection
        end
        for _, connection in ipairs(open) do
          ordered[#ordered + 1] = connection
        end
        for number_of, connection in ipairs(ordered) do
          local fits = (kind == "input" and connection.flow_direction ~= "output")
            or (kind == "output" and connection.flow_direction ~= "input")
          local target = connection.target
          local already = target and target.valid and done[target.unit_number]
          if fits and not (target and target.valid) then
            if place_infinity_pipe(surface, force, end_of(connection), fluid, kind, report) then
              break
            end
            -- (said once, when no open connection had room: an inserter's fuel box is open on all four sides, most of them taken)
            if number_of == #ordered then
              report.skipped[#report.skipped + 1] = { "lb.wire-no-room-fluid", "[fluid=" .. fluid .. "]", "[entity=" .. machine.name .. "]" }
            end
          elseif fits and PIPE_TYPES[target.type] then
            local ends, supplied, seen, joined = pipe_network(target, surface, force)
            for unit in pairs(seen) do
              done[unit] = true
            end
            -- (another machine on these pipes makes the fluid this one takes, or takes what this one makes: they are each other's supply)
            for unit, other in pairs(joined) do
              if unit ~= machine.unit_number and machine_fluid(other, fluid, kind == "input" and "output" or "input") then
                supplied = true
              end
            end
            if not supplied and not already then
              local placed = false
              for _, position in ipairs(ends) do
                if place_infinity_pipe(surface, force, position, fluid, kind, report) then
                  placed = true
                  break
                end
              end
              if not placed then
                report.skipped[#report.skipped + 1] = { "lb.wire-no-pipe-end", "[fluid=" .. fluid .. "]", "[entity=" .. machine.name .. "]" }
              end
            end
            break
          elseif fits and target and target.valid and machine_fluid(target, fluid, kind == "input" and "output" or "input") then
            -- (joined straight to a machine that makes what it takes, or takes what it makes, with no pipe between)
            break
          end
        end
      end
    end
  end
  ctx.index = last + 1
  return ctx.index > #machines
end

-- The smelting recipe to go by for a furnace that has none yet (it picks one from what it is given): one that makes something a machine
-- downstream takes (`needs`: item name -> true), else iron plate when the furnace can make it, else the first it can. nil when it smelts nothing.
local function smelting_recipe(furnace, needs)
  local ok, categories = pcall(function()
    return furnace.prototype.crafting_categories
  end)
  if not (ok and categories) then
    return nil
  end
  local names = {}
  for name, recipe in pairs(furnace.force.recipes) do
    local ok_category, fits = pcall(function()
      local prototype = recipe.prototype
      if not recipe.enabled or prototype.hidden then
        return false
      end
      for _, category in ipairs(prototype.categories) do
        if categories[category] then
          return true
        end
      end
      return false
    end)
    if ok_category and fits then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  local fallback
  for _, name in ipairs(names) do
    local recipe = furnace.force.recipes[name]
    for _, product in ipairs(recipe.products) do
      if needs and needs[product.name] then
        return recipe
      end
    end
    if name == "iron-plate" then
      fallback = recipe
    end
  end
  return fallback or (names[1] and furnace.force.recipes[names[1]]) or nil
end

-- Wires up the design the player is editing, in steps like opening or saving one (see lab/open.lua): `wire.run` does them all at once, `wire.begin`
-- and `wire.step` a few at a time with a bar. The scan of the area is one step; the fluid connections follow, a few machines a step. Returns {inputs, outputs, fluid_inputs, fluid_outputs, items, skipped}.
local CRAFTER_TYPES = { ["assembling-machine"] = true, furnace = true, ["rocket-silo"] = true }

-- Puts on the belts of the design what its machines want (`requests`: for each machine, the items it wants with their rates, and a slot for each belt it
-- takes from, with what its inserters there can still bring): each line's `items` gets the items and how much of each.
local function allocate_items(requests)
  -- Each item on as few belts as can bring it: the belt that reaches the most of the machines still wanting it is taken first (one that carries it
  -- already before one that does not, then one with a side free), until every machine that wants it has a belt for it. Chosen machine by machine,
  -- a machine reaching two belts put an item on the one the next machine did not use, and the item ended on both (circuits on both belts of a
  -- robot frame row, where one would do; the side-loaded batteries were blocked by them). A belt carries two items at most, one a side.
  local function carried(line)
    local count = 0
    for _ in pairs(line.items) do
      count = count + 1
    end
    -- (and the sides that what machines put on it take: those carry nothing from a supply)
    local taken = 0
    for lane = 1, 2 do
      if line.fixed and line.fixed[lane] then
        taken = taken + 1
      end
    end
    if taken == 0 and line.intermediate then
      taken = 1
    end
    return count + taken
  end
  local function line_key(line)
    return line.belts[1] and line.belts[1].valid and line.belts[1].unit_number or 0
  end
  local totals, order = {}, {}
  for _, request in ipairs(requests) do
    request.remaining = {}
    for _, item in ipairs(request.wanted) do
      if not totals[item.name] then
        totals[item.name] = 0
        order[#order + 1] = item.name
      end
      totals[item.name] = totals[item.name] + item.rate
    end
  end
  table.sort(order, function(a, b)
    if totals[a] ~= totals[b] then
      return totals[a] > totals[b]
    end
    return a < b
  end)
  for _, name in ipairs(order) do
    local open = {}
    for _, request in ipairs(requests) do
      for _, item in ipairs(request.wanted) do
        if item.name == name then
          open[#open + 1] = { request = request, rate = item.rate }
        end
      end
    end
    -- (a machine whose inserters on another belt can bring it all it needs gets it there, not from the belt it puts its own products on, though
    -- that one reaches more machines: a nutrient biochamber fed by a bulk inserter from its mash belt got its mash through the small inserter
    -- that puts its nutrients back, from the nutrients' belt the bioflux chamber takes mash from)
    local function own_line(want, line)
      return want.request.unit and line.makers and line.makers[want.request.unit]
    end
    local function usable(want, slot)
      if not own_line(want, slot.line) then
        return true
      end
      for _, other in ipairs(want.request.slots) do
        if not own_line(want, other.line) and other.left >= want.rate * (1 - 1e-6) then
          return false
        end
      end
      return true
    end
    while #open > 0 do
      local candidates, keys = {}, {}
      for _, want in ipairs(open) do
        for _, slot in ipairs(want.request.slots) do
          if usable(want, slot) then
            local entry = candidates[slot.line]
            if not entry then
              entry = { line = slot.line, count = 0, room = 0, capable = 0 }
              candidates[slot.line] = entry
              keys[#keys + 1] = entry
            end
            entry.count = entry.count + 1
            -- (a machine whose inserters on this belt can bring it all it needs of the item, after what they bring already)
            if slot.left >= want.rate * (1 - 1e-6) then
              entry.capable = entry.capable + 1
            end
            entry.room = entry.room + math.max(slot.left, 0)
          end
        end
      end
      if #keys == 0 then
        break
      end
      for _, entry in ipairs(keys) do
        entry.has = entry.line.items[name] ~= nil
        entry.fits = entry.has or carried(entry.line) < 2
      end
      table.sort(keys, function(a, b)
        if a.fits ~= b.fits then
          return a.fits
        end
        -- (the belt whose inserters can bring the most machines all they need of it first: of two ways to lay the items, the one that works)
        if a.capable ~= b.capable then
          return a.capable > b.capable
        end
        if a.count ~= b.count then
          return a.count > b.count
        end
        if a.has ~= b.has then
          return a.has
        end
        if (a.line.intermediate or false) ~= (b.line.intermediate or false) then
          return not a.line.intermediate
        end
        if a.room ~= b.room then
          return a.room > b.room
        end
        return line_key(a.line) < line_key(b.line)
      end)
      local chosen = keys[1].line
      local still = {}
      for _, want in ipairs(open) do
        local slot
        for _, candidate in ipairs(want.request.slots) do
          if candidate.line == chosen and usable(want, candidate) then
            slot = candidate
          end
        end
        if slot then
          local share = math.min(want.rate, math.max(slot.left, 0))
          chosen.items[name] = (chosen.items[name] or 0) + share
          slot.left = slot.left - share
          want.request.remaining[name] = want.rate - share
        else
          still[#still + 1] = want
        end
      end
      open = still
    end
  end
  -- Only what a machine's inserters on its chosen belt cannot bring is then spread over its other belts that have room for it.
  local function by_room(a, b)
    if a.left ~= b.left then
      return a.left > b.left
    end
    return line_key(a.line) < line_key(b.line)
  end
  for _, request in ipairs(requests) do
    for _, item in ipairs(request.wanted) do
      local rest = request.remaining[item.name] or 0
      if rest > 1e-6 then
        table.sort(request.slots, by_room)
        for _, slot in ipairs(request.slots) do
          -- (not onto a belt between two machines of the design for this: that one gets an item only where it is the belt chosen for it above)
          local fits = slot.line.items[item.name] or (carried(slot.line) < 2 and not slot.line.intermediate)
          local share = math.min(rest, math.max(slot.left, 0))
          if fits and share > 0 then
            slot.line.items[item.name] = (slot.line.items[item.name] or 0) + share
            slot.left = slot.left - share
            rest = rest - share
          end
          if rest <= 1e-9 then
            break
          end
        end
        -- (what the inserters cannot bring is not told here: the machine status says it from the figures, which see what really arrives, and points at
        -- the inserter that is too slow; this estimate, made before anything moves, rang inserters that were not the trouble)
      end
    end
  end
end

-- A loader between a belt and a machine (or a chest) does what an inserter does there, as fast as its belt: one that loads into the machine takes from the
-- belt that runs into it, one that unloads it puts on the belt that runs out of it. It is read as an inserter with those targets (the fields wiring
-- up asks an inserter for), so the belt behind a loader into a machine gets a supply with what the machine needs, and the belt after one out of it a
-- drain. nil for a loader with no belt or nothing in front of it, and for one that serves a test part (an infinity chest).
local function loader_as_inserter(loader)
  local ok, container = pcall(function()
    return loader.loader_container
  end)
  if not (ok and container and container.valid) or lab.is_test_part(container.name) then
    return nil
  end
  local neighbours = loader.belt_neighbours
  local input = loader.loader_type == "input"
  local belt = (input and neighbours.inputs or neighbours.outputs)[1]
  -- (nothing on its belt side, or only a supply or drain: its belt side is an open end itself, see open_loaders in scan)
  if not (belt and belt.valid) or supply.is_supply(belt.name) then
    return nil, { loader = loader, container = container, input = input, feeder = belt and belt.valid and belt or nil }
  end
  -- (only a whitelist names what it takes; a blacklist or no filtering lets anything through)
  local ok_mode, mode = pcall(function()
    return loader.loader_filter_mode
  end)
  local slots = (ok_mode and mode == "whitelist") and loader.filter_slot_count or 0
  local ok_speed, speed = pcall(function()
    return loader.prototype.belt_speed
  end)
  return { loader = loader, valid = true, name = loader.name, position = loader.position, unit_number = loader.unit_number,
    pickup_target = input and belt or container, drop_target = input and container or belt, filter_slot_count = slots,
    get_filter = function(slot)
      return loader.get_filter(slot)
    end,
    -- (both lanes: a belt moves `belt_speed` tiles a tick, four items to a tile on each lane)
    rate = (ok_speed and speed or 0.03125) * 60 * 8 }
end

-- Where a machine that puts what it makes straight in front of it (a recycler) puts it, nil for any other.
local function place_spot(machine)
  local ok, at = pcall(function()
    return machine.prototype.vector_to_place_result and machine.drop_position
  end)
  return ok and at or nil
end

-- What is given a test pole when no pole reaches it (see power_unreached): machines first, then inserters and lamps, which the machines' poles
-- often reach already.
local POWERED_TYPES = { ["assembling-machine"] = 1, furnace = 1, ["rocket-silo"] = 1, ["mining-drill"] = 1, lab = 1, beacon = 1,
  pump = 1, radar = 1, ["agricultural-tower"] = 1, inserter = 2, lamp = 2 }

-- A design need not have its own poles: one placed beside the world's gets its power from those. In the editing area a part that uses
-- electricity and that no pole reaches (none of the design's, no test pole) gets a test pole beside it (lb-power-pole, never part of the design;
-- also in the picker's test parts), which ensure_power then gives a source like any other group. One pole serves every machine it reaches.
-- Of the free spots round the machine the pole takes the one that also reaches the most inserters no pole reaches (those that serve the machine).
-- (`parts`: the design's parts of POWERED_TYPES; `inserters`: its inserters.)
local function power_unreached(surface, force, parts, inserters)
  if not prototypes.entity["lb-power-pole"] then
    return
  end
  table.sort(parts, function(a, b)
    if POWERED_TYPES[a.type] ~= POWERED_TYPES[b.type] then
      return POWERED_TYPES[a.type] < POWERED_TYPES[b.type]
    end
    return a.unit_number < b.unit_number
  end)
  -- (whether a pole reaches a part is its network id: the game's is_connected_to_electric_network says no while the network has no source, as every
  -- one has before its interface is put in. A pole put in now joins the network only on the next tick: what the poles placed here reach is worked
  -- out from their supply areas.)
  local placed = {}
  local reach = prototypes.entity["lb-power-pole"].get_supply_area_distance()
  local function covers(at, box)
    return at.x + reach > box.left_top.x and at.x - reach < box.right_bottom.x and at.y + reach > box.left_top.y and at.y - reach < box.right_bottom.y
  end
  local function reached(box)
    for _, at in ipairs(placed) do
      if covers(at, box) then
        return true
      end
    end
    return false
  end
  local dark = {}
  for _, inserter in ipairs(inserters) do
    local ok, unpowered = pcall(function()
      return inserter.valid and inserter.electric_network_id == nil and inserter.prototype.electric_energy_source_prototype ~= nil
    end)
    if ok and unpowered then
      dark[#dark + 1] = inserter.bounding_box
    end
  end
  for _, part in ipairs(parts) do
    local ok, wants = pcall(function()
      return part.valid and part.prototype.electric_energy_source_prototype ~= nil and part.electric_network_id == nil
        and not reached(part.bounding_box)
    end)
    if ok and wants then
      -- (the first free tile just outside the part, which the pole's supply area takes in: along the top and bottom, then the sides)
      local box = part.bounding_box
      local left, top = math.floor(box.left_top.x) - 1, math.floor(box.left_top.y) - 1
      local right, bottom = math.ceil(box.right_bottom.x), math.ceil(box.right_bottom.y)
      local spots = {}
      for x = left, right do
        spots[#spots + 1] = { x = x + 0.5, y = top + 0.5 }
        spots[#spots + 1] = { x = x + 0.5, y = bottom + 0.5 }
      end
      for y = top + 1, bottom - 1 do
        spots[#spots + 1] = { x = left + 0.5, y = y + 0.5 }
        spots[#spots + 1] = { x = right + 0.5, y = y + 0.5 }
      end
      local best, best_score = nil, -1
      for _, spot in ipairs(spots) do
        if free(surface, "lb-power-pole", spot, nil, force) then
          local score = 0
          for _, box in ipairs(dark) do
            if covers(spot, box) and not reached(box) then
              score = score + 1
            end
          end
          if score > best_score then
            best, best_score = spot, score
          end
        end
      end
      local pole = best and surface.create_entity({ name = "lb-power-pole", position = best, force = force, raise_built = false,
        create_build_effect_smoke = false })
      if pole and pole.valid then
        placed[#placed + 1] = best
      end
    end
  end
end

local function scan(player, ctx)
  local surface, area = lab.editing_area(player)
  local report = { inputs = 0, outputs = 0, fluid_inputs = 0, fluid_outputs = 0, items = {}, skipped = {}, slow = {} }
  ctx.report, ctx.machines = report, {}
  if not surface then
    return report
  end
  local force = player.force
  local stage = perf.stages("wiring up")

  -- A supply or drain with no belt left beside it (the belts it served were removed with a design that was taken out) is of no use and would
  -- only be saved with the design: it is taken away, and wiring up places what the design needs now.
  for _, part in ipairs(surface.find_entities_filtered({ name = supply.NAMES, area = area })) do
    -- (a supply is a belt tile itself: it does not count as a belt beside it)
    local served = false
    for _, other in ipairs(surface.find_entities_filtered({ type = { "transport-belt", "underground-belt", "splitter" }, position = part.position, radius = 1.6 })) do
      served = served or not supply.is_supply(other.name)
    end
    -- (nor is the supply or drain on a loader's belt side, see open_loaders below)
    served = served or surface.find_entities_filtered({ type = { "loader", "loader-1x1" }, position = part.position, radius = 1.6, limit = 1 })[1] ~= nil
    -- (nor is the drain where a recycler puts what it makes, see below)
    for _, machine in ipairs(served and {} or surface.find_entities_filtered({ type = "furnace", position = part.position, radius = 4 })) do
      local at = place_spot(machine)
      served = served or (at and math.abs(at.x - part.position.x) < 0.6 and math.abs(at.y - part.position.y) < 0.6) or false
    end
    if not served then
      part.destroy()
    end
  end
  local belts, inserters, drills, machines, bare, placers, powered, open_loaders = {}, {}, {}, {}, {}, {}, {}, {}
  for _, entity in pairs(surface.find_entities_filtered({ area = area, type = "resource", invert = true })) do
    -- (a loader, the game's hidden one too, which is a test part: between a belt and a machine it is an inserter, see loader_as_inserter)
    if entity.type == "loader" or entity.type == "loader-1x1" then
      local proxy, open = loader_as_inserter(entity)
      inserters[#inserters + 1] = proxy
      open_loaders[#open_loaders + 1] = open
    end
    if entity.type ~= "entity-ghost" and not lab.is_test_part(entity.name) then
      if POWERED_TYPES[entity.type] then
        powered[#powered + 1] = entity
      end
      if BELT_TYPES[entity.type] then
        belts[#belts + 1] = entity
      elseif entity.type == "inserter" then
        inserters[#inserters + 1] = entity
      elseif entity.type == "mining-drill" then
        drills[#drills + 1] = entity
      end
      -- (only crafting machines have a recipe: asking every belt and inserter took a call and a closure each, the largest part of reading a large design)
      if CRAFTER_TYPES[entity.type] then
        -- (a machine that puts what it makes straight onto what stands in front of it, as a recycler does: like a drill, see below)
        local ok_place, vector = pcall(function()
          return entity.prototype.vector_to_place_result
        end)
        if ok_place and vector then
          placers[#placers + 1] = entity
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
        elseif entity.type == "furnace" and not (ok_place and vector and entity.prototype.crafting_categories.recycling) then
          -- (a recycler is no furnace to infer a recipe for: it recycles whatever it is given, see the feeds below)
          bare[#bare + 1] = entity
        end
      end
      -- A boiler (and a heat exchanger) has no recipe, but water in and steam out: it gets its infinity pipes like a machine. So does a part that
      -- burns a fluid, for its fuel (once: a crafting machine with a recipe is in the list already).
      if entity.type == "boiler" then
        machines[#machines + 1] = entity
      elseif fuel_box(entity) and machines[#machines] ~= entity then
        machines[#machines + 1] = entity
      end
    end
  end

  stage("reading the area")
  local lines = belt_lines(belts)
  stage("finding the belt lines")
  -- (which line each belt part is on, found once: looking through all the lines for every inserter made wiring up slow on large designs)
  local owner = {}
  for _, line in pairs(lines) do
    for unit in pairs(line.set) do
      owner[unit] = owner[unit] or line
    end
  end
  local function line_of(target)
    if target and target.valid and BELT_TYPES[target.type] then
      return owner[target.unit_number]
    end
  end
  -- A furnace without a recipe picks one from what it is given, so one is inferred: what the machines it feeds (by an inserter into them, or
  -- onto a belt they take from) need; when that says nothing, plain smelting (iron plate). The supply then brings its ingredients.
  local inferred = {}
  if #bare > 0 then
    local into_machine, taken_by = {}, {}
    local function real_recipe(target)
      local ok, recipe = pcall(function()
        return target and target.valid and target.get_recipe()
      end)
      return ok and recipe or nil
    end
    for _, inserter in ipairs(inserters) do
      local pickup, drop = inserter.pickup_target, inserter.drop_target
      local picks = line_of(pickup)
      if picks and drop and drop.valid then
        local recipe = real_recipe(drop)
        if recipe then
          taken_by[picks] = taken_by[picks] or {}
          taken_by[picks][#taken_by[picks] + 1] = recipe
        end
      elseif pickup and pickup.valid and pickup.unit_number then
        into_machine[pickup.unit_number] = into_machine[pickup.unit_number] or {}
        local list = into_machine[pickup.unit_number]
        local recipe = real_recipe(drop)
        if recipe then
          list[#list + 1] = recipe
        elseif line_of(drop) then
          list[#list + 1] = line_of(drop)
        end
      end
    end
    for _, furnace in ipairs(bare) do
      local needs = {}
      for _, entry in ipairs(into_machine[furnace.unit_number] or {}) do
        local recipes = entry.ingredients and { entry } or taken_by[entry] or {}
        for _, recipe in ipairs(recipes) do
          for _, ingredient in ipairs(recipe.ingredients) do
            needs[ingredient.name] = true
          end
        end
      end
      inferred[furnace.unit_number] = smelting_recipe(furnace, needs)
    end
  end
  local function recipe_of(target)
    local ok, recipe = pcall(function()
      return target and target.valid and target.get_recipe()
    end)
    if ok and recipe then
      return recipe
    end
    return target and target.valid and target.unit_number and inferred[target.unit_number] or nil
  end
  -- What a machine of the design makes reaches the next one by an inserter, or by a belt: both count as supplied.
  local function products_of(target)
    local recipe = recipe_of(target)
    return recipe and recipe.products or nil
  end
  local direct = {}
  for _, inserter in ipairs(inserters) do
    local products = products_of(inserter.pickup_target)
    if products then
      local drops = line_of(inserter.drop_target)
      local into = inserter.drop_target
      if drops then
        drops.products = drops.products or {}
        -- (and the machines that put them there: see allocate_items)
        drops.makers = drops.makers or {}
        if inserter.pickup_target.valid and inserter.pickup_target.unit_number then
          drops.makers[inserter.pickup_target.unit_number] = true
        end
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
  -- What a chest gives a machine by an inserter is supplied too: what an infinity chest is set to hold, what a requester chest asks for, what a chest
  -- holds. (A rocket silo fed its ingredients from a requester chest got a supply of them on its cargo belt as well.)
  for _, inserter in ipairs(inserters) do
    local chest, into = inserter.pickup_target, inserter.drop_target
    if chest and chest.valid and into and into.valid and into.unit_number
        and (chest.type == "container" or chest.type == "logistic-container" or chest.type == "infinity-container") then
      local names = {}
      pcall(function()
        for _, filter in pairs(chest.type == "infinity-container" and chest.infinity_container_filters or {}) do
          names[#names + 1] = filter.name
        end
      end)
      pcall(function()
        for _, filter in pairs(chest.type == "logistic-container" and chest.get_requester_point().filters or {}) do
          names[#names + 1] = filter.name
        end
      end)
      pcall(function()
        for _, stack in ipairs(chest.get_inventory(defines.inventory.chest).get_contents()) do
          names[#names + 1] = stack.name
        end
      end)
      if #names > 0 then
        direct[into.unit_number] = direct[into.unit_number] or {}
        for _, name in ipairs(names) do
          direct[into.unit_number][name] = true
        end
      end
    end
  end
  stage("products")
  -- Requester (and buffer) chests that feed a machine by an inserter: they are to ask for what the machine needs, and are kept filled with it in the
  -- editing area (see supply.set_requester_fill), except what something of the design puts into a provider chest: the design's own robots
  -- bring that.
  local provided = {}
  local function logistic_mode(entity)
    local ok, mode = pcall(function()
      return entity.type == "logistic-container" and entity.prototype.logistic_mode
    end)
    return ok and mode or nil
  end
  for _, inserter in ipairs(inserters) do
    local into, from = inserter.drop_target, inserter.pickup_target
    local mode = into and into.valid and logistic_mode(into)
    if mode == "passive-provider" or mode == "active-provider" or mode == "storage" or mode == "buffer" then
      for _, product in pairs(products_of(from) or {}) do
        if product.type == "item" then
          provided[product.name] = true
        end
      end
    end
  end
  report.requests = 0
  local asked_by = {}
  for _, inserter in ipairs(inserters) do
    local chest, target = inserter.pickup_target, inserter.drop_target
    local mode = chest and chest.valid and logistic_mode(chest)
    local recipe = (mode == "requester" or mode == "buffer") and recipe_of(target)
    if recipe then
      local wants = asked_by[chest.unit_number] or { chest = chest, items = {}, skip = {} }
      asked_by[chest.unit_number] = wants
      for _, ingredient in pairs(recipe.ingredients) do
        if ingredient.type == "item" then
          -- (asked for either way; what a provider of the design holds is not filled from outside: robots bring it, see lab.ensure_robots)
          if provided[ingredient.name] then
            wants.skip[ingredient.name] = true
          end
          wants.items[ingredient.name] = math.max(wants.items[ingredient.name] or 0, ingredient.amount)
        end
      end
    end
  end
  for _, wants in pairs(asked_by) do
    report.requests = report.requests + supply.request_for(wants.chest, wants.items, wants.skip)
  end
  -- What each machine takes from belts, and by which inserters. An item goes on the belt whose inserters can bring the
  -- most of it: a machine fed from two belts does not get everything from both.
  local feeds, feed_order = {}, {}
  local picked_belts, dropped_belts = {}, {}
  -- belt unit number -> { [lane] = true }: the lanes (of that belt) that a machine's inserter puts its items on
  local dropped_lanes = {}
  for _, inserter in ipairs(inserters) do
    if inserter.pickup_target and inserter.pickup_target.valid and inserter.pickup_target.unit_number then
      picked_belts[inserter.pickup_target.unit_number] = true
    end
    if inserter.drop_target and inserter.drop_target.valid and inserter.drop_target.unit_number then
      dropped_belts[inserter.drop_target.unit_number] = true
    end
    local picks = line_of(inserter.pickup_target)
    if picks then
      local filters = {}
      for slot = 1, inserter.filter_slot_count do
        local filter = inserter.get_filter(slot)
        if filter then
          filters[#filters + 1] = filter.name or filter
        end
      end
      picks.wants = true
      local target = inserter.drop_target
      if #filters > 0 then
        for _, name in ipairs(filters) do
          picks.items[name] = picks.items[name] or 0
        end
      elseif target and target.valid and target.type == "rocket-silo" and cargo_on(picks, target) then
        -- (the belt of a rocket silo's cargo: what its supply puts on stays, as for an inserter with filters, and the parts' ingredients go on the
        -- other belts; four bulk inserters on it made it the silo's fastest belt, and the cargo was taken off for processing units)
        for _, name in ipairs(cargo_on(picks, target)) do
          picks.items[name] = picks.items[name] or 0
        end
      elseif target and target.valid and target.unit_number then
        local feed = feeds[target.unit_number]
        if not feed then
          feed = { target = target, lines = {}, inserters = {} }
          feeds[target.unit_number] = feed
          feed_order[#feed_order + 1] = feed
        end
        feed.lines[picks] = (feed.lines[picks] or 0) + inserter_throughput(inserter)
        feed.inserters[#feed.inserters + 1] = inserter
      end
    end
    local drops = line_of(inserter.drop_target)
    -- (an inserter that moves items from one belt to another makes nothing: the belt it puts them on is no output for that, unless what it moves
    -- is what machines made; an ore belt topped up from another belt so got a drain at one of its ends)
    if drops and picks and not (picks.products and next(picks.products)) then
      drops = nil
    end
    if drops then
      drops.producers = true
      drops.drop_belts = drops.drop_belts or {}
      drops.drop_belts[#drops.drop_belts + 1] = inserter.drop_target
      -- What an inserter puts on a lane of the belt is fixed there: no supply is to put another item on that lane (see plan_lanes).
      local lane, item = drop_lane(inserter), item_dropped(inserter, recipe_of)
      if lane and item then
        drops.fixed = drops.fixed or {}
        drops.fixed[lane] = drops.fixed[lane] or item
      end
      -- (and the lane of that very belt, which a supply at the start of its stretch keeps free: see place_supply)
      if lane then
        local unit = inserter.drop_target.unit_number
        dropped_lanes[unit] = dropped_lanes[unit] or {}
        dropped_lanes[unit][lane] = true
      end
    end
  end
  stage("feeds")
  -- A belt that carries what a machine of the design makes to the machine that uses it is an intermediate belt: nothing else is put on it
  -- (a machine's other ingredients go on its other belts, when it has any).
  for _, feed in ipairs(feed_order) do
    local recipe = recipe_of(feed.target)
    for line in pairs(feed.lines) do
      for _, ingredient in pairs(recipe and recipe.ingredients or {}) do
        if line.products and line.products[ingredient.name] then
          line.intermediate = true
        end
      end
    end
  end
  local without_recipe = {}
  local requests = {}
  -- A recycler has no recipe until something reaches it: it recycles what it is given. One the wiring up feeds gets what the design's other
  -- recyclers are given by their supplies (a second recycler beside one that recycles steel recycles steel too); with none, it is told.
  local function is_recycler(target)
    local ok, categories = pcall(function()
      return target.prototype.crafting_categories
    end)
    return ok and categories and categories.recycling and true or false
  end
  local recycled = {}
  for _, feed in ipairs(feed_order) do
    if feed.target.valid and is_recycler(feed.target) then
      for line in pairs(feed.lines) do
        local feeder = line.feeder
        if feeder and feeder.valid then
          local config = supply.read(feeder)
          for _, side in ipairs({ config.left or {}, config.right or {} }) do
            for _, entry in ipairs(side) do
              recycled[#recycled + 1] = entry.name or entry
            end
          end
        end
      end
    end
  end
  recycled = sorted_unique(recycled)
  -- (with no other recycler to go by: scrap, what a recycler is first built for)
  local first_feed = feed_order[1] and feed_order[1].target
  if #recycled == 0 and first_feed and first_feed.valid and first_feed.force.recipes["scrap-recycling"] then
    recycled = { "scrap" }
  end
  for _, feed in ipairs(feed_order) do
    local target = feed.target
    local supplied = setmetatable({}, { __index = function(_, name)
      for line in pairs(feed.lines) do
        if line.products and line.products[name] then
          return true
        end
      end
      return direct[target.unit_number] and direct[target.unit_number][name]
    end })
    local names = wanted_items(target, supplied, recipe_of(target))
    local recycler = not recipe_of(target) and is_recycler(target)
    local recipe_for = {}
    if recycler then
      for _, name in ipairs(recycled) do
        local recipe = target.force.recipes[name .. "-recycling"]
        if recipe and not supplied[name] then
          names[#names + 1] = name
          recipe_for[name] = recipe
        end
      end
    end
    if recycler and #recycled == 0 then
      report.skipped[#report.skipped + 1] = { "lb.wire-recycler-unknown", target.position.x, target.position.y }
    elseif target.type == "assembling-machine" or (target.type == "furnace" and not recycler) then
      -- A chest, a wagon or the like needs nothing; a machine without a recipe is something to tell.
      if not recipe_of(target) then
        without_recipe[target.name] = (without_recipe[target.name] or 0) + 1
      end
    end
    -- Heaviest first, each onto the belt with the most inserter capacity left; what one belt's inserters cannot bring
    -- goes on the next belt too.
    local wanted = {}
    for _, name in ipairs(names) do
      wanted[#wanted + 1] = { name = name, rate = demand_of(target, name, recipe_of(target) or recipe_for[name]) }
    end
    table.sort(wanted, function(a, b)
      if a.rate ~= b.rate then
        return a.rate > b.rate
      end
      return a.name < b.name
    end)
    -- (every belt the machine takes from; one that brings what a machine of the design makes is chosen only for its side that is free, and after
    -- another that reaches as many machines: see below)
    local left = {}
    for line, throughput in pairs(feed.lines) do
      left[#left + 1] = { line = line, left = throughput }
    end
    -- What the machine already gets from a belt that has a supply from an earlier wiring up stays where it is: those items are counted on that belt,
    -- and only what is still missing is put on the other belts (a machine given fuel and an ingredient by one belt gets its second ingredient on
    -- the belt added later, not the ingredient again).
    do
      local settled = {}
      for _, slot in ipairs(left) do
        local feeder = slot.line.feeder
        if feeder and feeder.valid then
          local config = supply.read(feeder)
          for _, side in ipairs({ config.left or {}, config.right or {} }) do
            for _, entry in ipairs(side) do
              local name = entry.name or entry
              for _, item in ipairs(wanted) do
                if item.name == name and not settled[name] then
                  local share = math.min(item.rate, math.max(slot.left, 0))
                  slot.line.items[name] = (slot.line.items[name] or 0) + share
                  slot.left = slot.left - share
                  settled[name] = true
                end
              end
            end
          end
        end
      end
      if next(settled) then
        local still = {}
        for _, item in ipairs(wanted) do
          if not settled[item.name] then
            still[#still + 1] = item
          end
        end
        wanted = still
      end
    end
    -- (which belts are chosen for which items is decided for all the machines together, below)
    requests[#requests + 1] = { wanted = wanted, slots = left, unit = target.valid and target.unit_number or nil }
  end
  allocate_items(requests)
  stage("allocating")
  -- belt unit number -> true: the belts drills and machines put their products on directly (no inserter)
  local machine_dropped = {}
  for _, drill in ipairs(drills) do
    -- (a drill's drop_target is not always set, so the belt at the point it drops on is looked for)
    local target = drill.drop_target
    if not (target and target.valid) then
      target = surface.find_entities_filtered({ position = drill.drop_position, radius = 0.6, type = { "transport-belt", "underground-belt", "splitter", "loader", "loader-1x1", "linked-belt" } })[1]
    end
    local drops = line_of(target)
    if drops then
      drops.producers = true
      drops.drop_belts = drops.drop_belts or {}
      drops.drop_belts[#drops.drop_belts + 1] = target
      machine_dropped[target.unit_number] = true
    end
  end
  for _, machine in ipairs(placers) do
    local ok, at = pcall(function()
      return machine.drop_position
    end)
    local target = ok and at and surface.find_entities_filtered({ position = at, radius = 0.6, type = { "transport-belt", "underground-belt", "splitter" } })[1]
    local drops = line_of(target)
    if drops then
      drops.producers = true
      drops.drop_belts = drops.drop_belts or {}
      drops.drop_belts[#drops.drop_belts + 1] = target
      machine_dropped[target.unit_number] = true
    end
  end
  -- The ends of a line that what machines put on it reaches, going along the belts from where they put it (a line split in two by a splitter whose
  -- belts end apart has an end on each side: both are drained).
  local function reached_ends(line)
    local is_end = {}
    for _, belt in ipairs(line.ends) do
      is_end[belt.unit_number] = true
    end
    local seen, found, queue = {}, {}, {}
    for _, belt in ipairs(line.drop_belts or {}) do
      if belt.valid and line.set[belt.unit_number] then
        queue[#queue + 1] = belt
      end
    end
    local index = 1
    while queue[index] do
      local belt = queue[index]
      index = index + 1
      if not seen[belt.unit_number] then
        seen[belt.unit_number] = true
        if is_end[belt.unit_number] then
          found[#found + 1] = belt
        end
        for _, other in ipairs(belt.belt_neighbours.outputs) do
          if line.set[other.unit_number] then
            queue[#queue + 1] = other
          end
        end
        if belt.type == "underground-belt" and belt.belt_to_ground_type == "input" then
          local exit = belt.underground_belt_neighbour
          if exit and line.set[exit.unit_number] then
            queue[#queue + 1] = exit
          end
        end
      end
    end
    table.sort(found, function(a, b)
      return a.unit_number < b.unit_number
    end)
    return found
  end

  local ordered = {}
  for _, line in pairs(lines) do
    ordered[#ordered + 1] = line
  end
  table.sort(ordered, function(a, b)
    return a.belts[1].unit_number < b.belts[1].unit_number
  end)
  for name, count in pairs(without_recipe) do
    report.skipped[#report.skipped + 1] = { "lb.wire-no-recipe", count, "[entity=" .. name .. "]" }
  end
  report.lines = #ordered
  stage("ordering")
  for _, line in ipairs(ordered) do
    if line.wants then
      report.wanting = (report.wanting or 0) + 1
    end
    if line.wants and #line.starts > 0 then
      report.startable = (report.startable or 0) + 1
    end
    if line.producers then
      report.producing = (report.producing or 0) + 1
    end
  end
  report.feeds = #feed_order
  report.existing = surface.count_entities_filtered({ name = supply.NAMES, area = area })
  for _, line in ipairs(ordered) do
    -- A start whose items only reach belts that machines put items on is not a place for a supply (a belt that starts with nothing
    -- feeding it to make another a side-load, say).
    -- (the starts that lead to an inserter that takes from a belt come first; with none of those, the ones that do not only lead to belts
    -- that machines put items on)
    local outside = {}
    for _, start in ipairs(line.starts) do
      if not machine_output_start(start, machine_dropped) then
        outside[#outside + 1] = start
      end
    end
    line.starts = outside
    for _, wanted in ipairs({ 2, 1 }) do
      local kept = {}
      for _, start in ipairs(line.starts) do
        if useful_start(start, picked_belts, dropped_belts) >= wanted then
          kept[#kept + 1] = start
        end
      end
      if #kept > 0 then
        line.starts = kept
        break
      end
    end
    -- A belt that already has a supply or a drain next to it has a tile there that is not in the list of belts, so its
    -- end is not an end any more and nothing is placed twice.
    if line.wants and next(line.items) and #line.starts > 0 then
      local names = {}
      for name in pairs(line.items) do
        names[#names + 1] = name
      end
      names = sorted_unique(names)
      if #names > 1 then
        report.inputs = report.inputs + place_supply(surface, force, line, plan_lanes(line, report), report, dropped_lanes)
      else
        -- One item: it goes on both lanes.
        report.inputs = report.inputs + place_supply(surface, force, line, { { item = names[1], lanes = { 1, 2 } } }, report, dropped_lanes)
      end
    end
    -- (an intermediate belt ends where it ends: a drain there would take what the next machine is to use)
    local reached = line.producers and not line.intermediate and reached_ends(line) or {}
    if #reached > 1 then
      for _, belt in ipairs(reached) do
        local placed, reason = place_drain(surface, force, belt)
        if placed then
          report.outputs = report.outputs + 1
        elseif reason then
          report.skipped[#report.skipped + 1] = { "lb.wire-no-output", reason }
        end
      end
    elseif line.producers and not line.intermediate and #line.ends > 0 then
      local placed, reason = place_drain(surface, force, reached[1] or line.ends[1])
      if placed then
        report.outputs = report.outputs + 1
      elseif reason then
        report.skipped[#report.skipped + 1] = { "lb.wire-no-output", reason }
      end
      -- (every other end of the line that is a splitter is an output too)
      for index = 2, #line.ends do
        if line.ends[index].type == "splitter" and place_drain(surface, force, line.ends[index]) then
          report.outputs = report.outputs + 1
        end
      end
    end
  end
  -- A recycler with nothing where it puts what it makes stops at once: a drain goes there, which takes it all away (as one at the end of its belt
  -- would). One standing there from an earlier wiring up is kept.
  for _, machine in ipairs(placers) do
    local at = machine.valid and place_spot(machine)
    if at and not surface.find_entities_filtered({ position = at, radius = 0.4, limit = 1, collision_mask = "object" })[1] then
      if free(surface, supply.NAME, at, machine.direction, force) then
        local entity = surface.create_entity({ name = supply.NAME, position = at, direction = machine.direction, force = force, raise_built = false })
        if entity then
          supply.configure(entity, {}, {})
          report.outputs = report.outputs + 1
        end
      else
        report.skipped[#report.skipped + 1] = { "lb.wire-no-output", { "lb.wire-no-room" } }
      end
    end
  end
  -- A loader into a machine with nothing on its belt side is an open start, as a belt is: a supply goes there with what the machine needs (one item on
  -- both lanes, more taking turns on the two); one out of a machine with nothing after it is an open end and gets a drain. A loader that fills or
  -- empties a chest gets nothing: a chest says nothing of what it needs (an infinity chest in its place does that). One standing there from an
  -- earlier wiring up is kept, and set again to what the machine needs now.
  for _, open in ipairs(open_loaders) do
    local loader, target = open.loader, open.container
    local vector = loader.valid and target.valid and VECTOR[loader.direction]
    if vector and (open.input and (CRAFTER_TYPES[target.type] or target.type == "lab") or not open.input and target.type ~= "container") then
      local reach = (loader.type == "loader-1x1" and 0.5 or 1) + 0.5
      local sign = open.input and -1 or 1
      local at = { x = loader.position.x + sign * vector.x * reach, y = loader.position.y + sign * vector.y * reach }
      local left, right = {}, {}
      if open.input then
        local names = wanted_items(target, setmetatable({}, { __index = function(_, name)
          return direct[target.unit_number] and direct[target.unit_number][name]
        end }), recipe_of(target))
        if #names == 0 and not recipe_of(target) and is_recycler(target) then
          names = #recycled > 0 and recycled or { "scrap" }
        end
        if #names == 1 then
          left, right = { names[1] }, { names[1] }
        else
          for index, name in ipairs(names) do
            table.insert(index % 2 == 1 and left or right, name)
          end
        end
      end
      local feeder = open.feeder
      if feeder and feeder.valid then
        local current = supply.read(feeder)
        local function joined(list)
          local out = {}
          for _, item in ipairs(list or {}) do
            out[#out + 1] = item.name or item
          end
          return table.concat(out, ",")
        end
        if joined(current.left) ~= joined(left) or joined(current.right) ~= joined(right) then
          supply.configure(feeder, left, right)
          report.reconfigured = (report.reconfigured or 0) + 1
        end
      elseif open.input and #left + #right == 0 then
        -- (a machine with no recipe, or one given all it needs otherwise: nothing to bring)
      elseif free(surface, supply.NAME, at, loader.direction, force) then
        local entity = surface.create_entity({ name = supply.NAME, position = at, direction = loader.direction, force = force, raise_built = false })
        if entity then
          supply.configure(entity, left, right)
          if open.input then
            report.inputs = report.inputs + 1
            for _, name in ipairs(left) do report.items[#report.items + 1] = name end
            for _, name in ipairs(right) do report.items[#report.items + 1] = name end
          else
            report.outputs = report.outputs + 1
          end
        end
      else
        report.skipped[#report.skipped + 1] = open.input and { "lb.wire-no-room-supply" } or { "lb.wire-no-output", { "lb.wire-no-room" } }
      end
    end
  end
  stage("placing supplies and drains")
  -- Every group of poles with something on it gets an interface, here and only here; one with no room for it is said. A machine no pole reaches gets
  -- a test pole first. (after the supplies and drains: a pole or an interface put first took the tile behind a belt's start)
  power_unreached(surface, force, powered, inserters)
  local sources, missing = lab.ensure_power(player)
  report.power = sources or 0
  for _, group in ipairs(missing or {}) do
    report.skipped[#report.skipped + 1] = { "lb.wire-no-room-power", group.x, group.y, group.members }
  end
  stage("powering poles")
  -- (and logistic chests in no network get the robots of the rest of the world, see lab.ensure_robots)
  report.robots = lab.ensure_robots(player) and 1 or 0
  ctx.machines = machines
  return report
end

local FLUIDS_PER_STEP = 60

function wire.begin(player)
  local root = shared_root()
  root.wiring = root.wiring or {}
  -- (a wiring done at once that ended in an error was never taken off the list: it would block every later one, and nothing would be wired up
  -- again; only one done in steps is really under way)
  if root.wiring[player.index] and root.wiring[player.index].async then
    return nil
  end
  local ctx = { stage = 1, index = 1, done = {} }
  root.wiring[player.index] = ctx
  return ctx
end

-- The next piece; returns the report when the wiring has ended.
function wire.step(player, ctx, budget)
  if ctx.stage == 1 then
    scan(player, ctx)
    ctx.stage = 2
    return nil
  end
  local surface = lab.editing_area(player)
  if surface and wire_fluids(surface, player.force, ctx.machines, ctx.report, ctx, budget or FLUIDS_PER_STEP) or not surface then
    local report = ctx.report
    report.items = sorted_unique(report.items)
    shared_root().wiring[player.index] = nil
    return report
  end
  return nil
end

function wire.progress(ctx)
  if ctx.stage == 1 then
    return 0.1, { "lb.stage-reading" }
  end
  return 0.1 + 0.9 * (ctx.index / math.max(#ctx.machines, 1)), { "lb.stage-joining-fluids" }
end

-- Wires up the design the player is editing. Returns {inputs, outputs, fluid_inputs, fluid_outputs, items, skipped}.
function wire.run(player)
  local ctx = wire.begin(player)
  if not ctx then
    return { inputs = 0, outputs = 0, fluid_inputs = 0, fluid_outputs = 0, items = {}, skipped = {}, slow = {} }
  end
  while true do
    local ok, report = pcall(wire.step, player, ctx, math.huge)
    if not ok then
      shared_root().wiring[player.index] = nil
      error(report, 0)
    end
    if report then
      return report
    end
  end
end

-- Starts wiring a few steps at a time (see wire.tick).
function wire.start_async(player)
  local ctx = wire.begin(player)
  if ctx then
    ctx.async = true
  end
  return ctx ~= nil
end

-- Every tick: a step of each wiring under way. Returns the ones that ended, { player =, report = }.
function wire.tick()
  return jobs.run(shared_root().wiring, {
    label = "wire.step", title = "lb.wiring-on", first = { "lb.stage-reading" },
    step = function(player, ctx)
      local report = wire.step(player, ctx, storage.lb.parts_per_step or FLUIDS_PER_STEP)
      return report and { report = report } or nil
    end,
    progress = wire.progress,
  })
end

-- Drops a wiring that is under way (the player left).
function wire.abort(player_index)
  local root = shared_root()
  if root.wiring then
    root.wiring[player_index] = nil
  end
end

wire.useful_start = useful_start

return wire
