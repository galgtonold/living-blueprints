-- Reads the belts, splitters, supplies, inserters and machines in an area of a surface into a flow graph (core/flow.lua) and solves it:
-- what really arrives at the end of each belt, what could arrive at most, and what holds each machine back.
--
-- What it understands: belts (straight, curved, side-loaded), undergrounds, splitters (priority, filter, two inputs), the mod's supplies
-- (an item at a rate on a lane) and drains, inserters between a belt and a machine, loaders (as inserters as fast as their belt), machines
-- with a recipe (speed and productivity from modules and beacons), chests (also infinity chests), requester chests fed by robots, loops. What it
-- leaves out, and says so in `notes`:
-- fluids, power, circuit conditions, trains, mining, a side-load onto an underground belt, an inserter at a splitter.
local flow = require("core.flow")
local freshness = require("core.freshness")
local item_key = require("runtime.base.item_key")
local format_kept = require("runtime.base.format").kept
local perf = require("runtime.base.perf")
local supply = require("runtime.parts.supply")
-- (the machine status, why each machine does less than it could, read from the solution: see flow/flow_explain.lua and core/flow_cause.lua)
local diagnoser = require("runtime.flow.flow_explain").stepper

local flow_graph = {}

-- The products of a recipe that always come out fresh, whatever its ingredients (pentapod eggs, bacteria cultivation: the game's
-- reset_freshness_on_craft), by item name; nil when there are none.
function flow_graph.fresh_products(recipe)
  local fresh = nil
  for _, product in ipairs(recipe.products or {}) do
    if product.reset_freshness_on_craft then
      fresh = fresh or {}
      fresh[product.name] = true
    end
  end
  return fresh
end

-- Seconds an item (an item key, of any quality) takes to spoil, or nil when it does not.
function flow_graph.spoil_seconds(key)
  local name = item_key.split(key)
  local prototype = type(name) == "string" and prototypes.item[name]
  if not prototype then
    return nil
  end
  local ok, ticks = pcall(function() return prototype.get_spoil_ticks() end)
  if ok and ticks and ticks > 0 then
    return ticks / 60
  end
  return nil
end

-- What an item (an item key) turns into when it spoils, as an item key of its quality (nil when it turns into nothing), and whether it hatches
-- (a pentapod egg: its spoiling sets off something, an enemy, instead of leaving an item).
function flow_graph.spoil_result(key)
  local name, quality = item_key.split(key)
  local prototype = type(name) == "string" and prototypes.item[name]
  if not prototype then
    return nil, false
  end
  local result, trigger
  pcall(function() result = prototype.spoil_result end)
  pcall(function() trigger = prototype.spoil_to_trigger_result end)
  return result and item_key.of(result.name, quality) or nil, trigger ~= nil
end

-- Seconds an item takes to cross a belt tile (a belt's lane), or to go from an underground entrance to its exit. None on a supply: it puts its
-- items on where its belt starts (and its lane, as fast as anything is taken, is no belt that backs up).
local function crossing_seconds(st, segment)
  if supply.is_supply(segment.entity.name) then
    return 0
  end
  local ok, speed = pcall(function() return segment.entity.prototype.belt_speed end)
  if not (ok and speed and speed > 0) then
    return 0
  end
  local tiles = 1
  local entity = segment.entity
  if entity.type == "underground-belt" and entity.belt_to_ground_type == "input" then
    local target = st.target_of(segment)
    if target then
      tiles = math.max(1, math.abs(target.x - segment.x) + math.abs(target.y - segment.y))
    end
  end
  return tiles / (speed * 60)
end

-- (the supplies: the belt tile, and the underground one that stands in for the other half of an underground belt, see parts/supply.lua)
local IS_SUPPLY = { ["lb-supply"] = true, ["lb-supply-underground"] = true }
local CRAFTERS = { ["assembling-machine"] = true, furnace = true, ["rocket-silo"] = true }
-- A rocket silo builds the parts of a rocket and launches it as soon as it is whole: the parts go into the rocket, nothing comes out. It builds the
-- next rocket's parts while one goes up, but a rocket goes up at most every 27 seconds or so (the launch, the doors, the next rocket rising: 2.2
-- rockets a minute measured with full inserter research, 2000 iron sticks in each; the 38 seconds taken before were of a silo whose parts came
-- slower), so a silo fast enough to build them sooner waits.
local SILO_CYCLE_SECONDS = 1640 / 60
-- (and the time from the start of a launch until the next rocket rises, from when cargo can go in again: 940 ticks measured; it goes up at
-- the earliest the cycle above after the last)
local PAD_AWAY_SECONDS = 940 / 60
-- The time of a recycler, as an item its recipes take (see the recyclers in the builder): never on a belt, never shown.
flow_graph.TIME = "lb-time"
-- The heat of reactors, as an item carried by heat pipes (see the heat networks below): a unit is a megajoule, so a reactor of 40 MW puts 40 a second
-- into its network and a heat exchanger of 10 MW takes 10. Never on a belt; shown with the heat pipe's icon (see item_key.icon).
flow_graph.HEAT = "lb-heat"
local CHESTS = { container = true, ["logistic-container"] = true, ["infinity-container"] = true, ["asteroid-collector"] = true,
  -- (the stand-in for a platform's hub: what it asks for it has, the rest it takes in; see data-final-fixes.lua)
  ["cargo-landing-pad"] = true,
  -- (and the unseen proxy over it, which takes what inserters put in: a chest nothing takes from, so it takes all that comes)
  ["proxy-container"] = true }
-- What a chest holds without end: an infinity chest's filters, and the chunks an asteroid collector of the editing area is given (see parts/supply.lua),
-- as filters that keep some of each.
local function endless_filters(chest)
  if chest.type == "infinity-container" then
    return chest.infinity_container_filters or {}
  end
  if chest.type == "asteroid-collector" and chest.surface.name == "living-blueprints-lab" then
    local list = {}
    for index, name in ipairs(supply.collector_chunks(chest)) do
      list[#list + 1] = { index = index, name = name, quality = "normal", mode = "exactly", count = 5 }
    end
    return list
  end
  return {}
end
-- (a loader is a belt tile too: the end of a belt that loads into what is in front of it, or the start of one that unloads it, see add_loader)
local LOADERS = { loader = true, ["loader-1x1"] = true }
local BELT_TYPES = { ["transport-belt"] = true, ["underground-belt"] = true, splitter = true, ["linked-belt"] = true, loader = true,
  ["loader-1x1"] = true }
-- The rotation speed the measured rates were taken with (see flow/inserter_rates.lua) (the game's own inserters: a mod may change an inserter's speed, see data-final-fixes.lua).
local BASE_ROTATION = { inserter = 0.014, ["long-handed-inserter"] = 0.02, ["fast-inserter"] = 0.04, ["bulk-inserter"] = 0.04,
  ["burner-inserter"] = 0.013, ["stack-inserter"] = 0.04 }

-- Items a second an inserter moves in the long run, from what was measured in the game (tools/flow/inserter_matrix.py, runtime/flow/inserter_rates.lua): by kind,
-- by the hand it has (the force's stack size bonus, the bulk capacity bonus for bulk and stack inserters, or the hand it is set to) and by what is at
-- its ends (chest or machine on both sides, a belt to drop on, a belt to take from). Between the measured hand sizes the rate is interpolated, beyond
-- them it goes on with the last slope.
local MEASURED = require("runtime.flow.inserter_rates")
-- And for an inserter whose pickup and drop spots were moved (Bob's Adjustable Inserters) with a belt at an end: what it moves at every spot within
-- three tiles, by the way the belt runs (tools/flow/inserter_geometry_belts.py, runtime/flow/inserter_belt_rates.lua). Where the items come from along the
-- belt matters a lot: the same spots move three times as much when the belt brings the items to the side the hand swings to.
local BELT_RIGS = require("runtime.flow.inserter_belt_rates")
-- And what an inserter takes from a curve of belt, as a share of what it takes beside a straight one (tools/flow/inserter_curve.py,
-- runtime/flow/inserter_curve_rates.lua): a tenth less on the outer side across from where the belt comes in at any hand, and up to a quarter less on
-- either outer side with a big hand. (A yellow inserter beside a red curve in a user's design took 16 % less than the table's straight belt said,
-- and the machine it fed stalled.)
local CURVE = require("runtime.flow.inserter_curve_rates")
local CURVE_BELTS = nil -- { { speed, name } } of the measured belts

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

-- And what an inserter moves from and to belts of every speed, with items in stacks or not, normal and legendary (tools/flow/inserter_belts.py,
-- runtime/flow/inserter_belt_speed_rates.lua). The table above was measured on a yellow belt, which brings and takes at most 15 items a second:
-- a bulk inserter took 14 from it with any big hand, the belt's limit, and so was figured at 14 beside a turbo belt of stacks, where a legendary
-- one takes 60 (a user's gear machine, 45 a second in the game, was figured at 14).
local BELT_SPEED_RATES = require("runtime.flow.inserter_belt_speed_rates")
local belt_speed_list = nil -- { { speed, index } } of the measured belts this game has, by speed

-- (a row of rates by hand: the hand's, between two measured hands the mix, beyond the last on with its slope)
local function by_hand(row, hand)
  local last = #row
  if hand >= last then
    local slope = last > 2 and (row[last] - row[last - 2]) / 2 or 0
    return row[last] + math.max(0, slope) * (hand - last)
  end
  local low = math.max(1, math.floor(hand))
  return row[low] + (row[low + 1] - row[low]) * (hand - low)
end

-- (how far between normal and legendary an inserter's quality swings it: 0 normal, 1 legendary, more for a mod's better quality; nil when the
-- game does not say)
local quality_share_cache = {}
local function quality_share(inserter)
  local ok, quality = pcall(function() return inserter.quality end)
  local name = ok and quality and (quality.name or quality) or "normal"
  if name == "normal" then
    return 0
  end
  local key = inserter.name .. "/" .. name
  if quality_share_cache[key] == nil then
    local share = false
    pcall(function()
      local prototype = prototypes.entity[inserter.name]
      local normal, legendary, own = prototype.get_inserter_rotation_speed("normal"), prototype.get_inserter_rotation_speed("legendary"),
        prototype.get_inserter_rotation_speed(name)
      if legendary > normal then
        share = (own - normal) / (legendary - normal)
      end
    end)
    quality_share_cache[key] = share
  end
  return quality_share_cache[key] or nil
end

-- What an inserter of a measured kind moves from (side "from_belt") or onto ("to_belt") `belt` with `hand`, items lying there in stacks of `stack`:
-- by the belt's speed between the measured belts and by the stack between the measured stacks; at a quality between normal and legendary as far
-- as it swings between them. Nil for a kind not measured, or a belt whose speed is not known.
local function belt_speed_rate(kind, inserter, side, hand, belt, stack)
  local qualities = BELT_SPEED_RATES.rates[kind]
  if not qualities then
    return nil
  end
  if not belt_speed_list then
    belt_speed_list = {}
    for index, name in ipairs(BELT_SPEED_RATES.belts) do
      local prototype = prototypes.entity[name]
      if prototype then
        belt_speed_list[#belt_speed_list + 1] = { prototype.belt_speed, index }
      end
    end
    table.sort(belt_speed_list, function(a, b) return a[1] < b[1] end)
  end
  if #belt_speed_list == 0 then
    return nil
  end
  local ok, speed = pcall(function() return belt.prototype.belt_speed end)
  if not (ok and speed and speed > 0) then
    return nil
  end
  -- (the two measured belts it lies between, and how far: a belt slower than the slowest counts as that one, faster than the fastest as that one)
  local low, high, part = belt_speed_list[1], belt_speed_list[1], 0
  if speed >= belt_speed_list[#belt_speed_list][1] then
    low, high = belt_speed_list[#belt_speed_list], belt_speed_list[#belt_speed_list]
  else
    for index = 2, #belt_speed_list do
      if speed < belt_speed_list[index][1] then
        low, high = belt_speed_list[index - 1], belt_speed_list[index]
        part = math.max(0, (speed - low[1]) / (high[1] - low[1]))
        break
      end
    end
  end
  local function at(quality)
    local stacks = qualities[quality] and qualities[quality][side]
    if not stacks then
      return nil
    end
    local most = #stacks
    local s = math.max(1, math.min(most, stack or 1))
    local s_low = math.floor(s)
    local s_high = math.min(most, s_low + 1)
    local function one(n)
      return by_hand(stacks[n][low[2]], hand) * (1 - part) + by_hand(stacks[n][high[2]], hand) * part
    end
    return one(s_low) + (one(s_high) - one(s_low)) * (s - s_low)
  end
  local normal = at("normal")
  if not normal then
    return nil
  end
  local share = quality_share(inserter) or 0
  if share <= 0 then
    return normal
  end
  local legendary = at("legendary") or normal
  if share <= 1 then
    return normal + (legendary - normal) * share
  end
  -- (a mod's quality past legendary: on as far as it swings faster still)
  return legendary * (1 + (share - 1) * (legendary - normal) / math.max(legendary, 0.001))
end

-- (how much faster than a normal one an inserter of its quality swings: 1 normal, 2.5 legendary)
local function quality_speedup(inserter)
  local ok, quality = pcall(function() return inserter.quality end)
  local name = ok and quality and (quality.name or quality) or "normal"
  if name == "normal" then
    return 1
  end
  local found = 1
  pcall(function()
    local prototype = prototypes.entity[inserter.name]
    local normal = prototype.get_inserter_rotation_speed("normal")
    if normal > 0 then
      found = prototype.get_inserter_rotation_speed(name) / normal
    end
  end)
  return found
end

-- How long one way of an inserter's swing takes, in ticks, from where it picks up to where it drops (spots relative to it): it turns and reaches
-- out at once, the slower of the two sets the time, in whole ticks. Measured with Bob's Adjustable Inserters for every pickup and drop within three
-- tiles (tools/flow/inserter_geometry.py, tools/flow/inserter_geometry.json): a hand of one moves 30 / this items a second chest to chest, within 2 % for
-- most spots and 15 % for the shortest swings (a swing of a tick or two takes about 1.25).
local function swing_ticks(pickup, drop, rotation, extension)
  local px, py = pickup.x or pickup[1], pickup.y or pickup[2]
  local dx, dy = drop.x or drop[1], drop.y or drop[2]
  local turn = math.abs((math.atan2(dy, dx) - math.atan2(py, px) + math.pi) % (2 * math.pi) - math.pi) / (2 * math.pi)
  local reach = math.abs(math.sqrt(dx * dx + dy * dy) - math.sqrt(px * px + py * py))
  return math.max(1.25, math.floor(math.max(turn / rotation, reach / extension) + 0.02))
end
flow_graph.swing_ticks = swing_ticks

-- How fast each inserter swings and its own reach, by name (see data-final-fixes.lua), read from the game once: every read of a mod-data's
-- `data` makes a new copy of the whole table, and the figures ask for every inserter.
local inserter_speeds_cache
local function inserter_speeds(name)
  if inserter_speeds_cache == nil then
    local data = prototypes.mod_data and prototypes.mod_data["lb-inserter-speeds"]
    inserter_speeds_cache = data and data.data or false
  end
  return inserter_speeds_cache and inserter_speeds_cache[name]
end

-- An inserter's own speeds and reach (see data-final-fixes.lua), and where it picks up and drops now, relative to it, when a mod moved them (Bob's
-- Adjustable Inserters); nil for a loader, for one whose data is missing and for one that picks up and drops where it was made to.
local function moved_spots(inserter, record)
  if record and record.loader then
    return nil
  end
  local own = inserter_speeds(inserter.name)
  if not (own and own.pickup and own.insert and (own.rotation or 0) > 0 and (own.extension or 0) > 0) then
    return nil
  end
  local position = record and record.position or inserter.position
  local ok, pickup, drop = pcall(function()
    return record and record.pickup_position or inserter.pickup_position, record and record.drop_position or inserter.drop_position
  end)
  if not (ok and pickup and drop and position) then
    return nil
  end
  pickup, drop = { pickup.x - position.x, pickup.y - position.y }, { drop.x - position.x, drop.y - position.y }
  local function same(a, b)
    local bx, by = b.x or b[1], b.y or b[2]
    return math.abs(a[1] - bx) < 0.01 and math.abs(a[2] - by) < 0.01
  end
  -- (its own reach, in any of the four ways it can face: not moved)
  for _, step in ipairs({ 0, 4, 8, 12 }) do
    local angle = step * math.pi / 8
    local function rot(spot)
      local x, y = spot.x or spot[1], spot.y or spot[2]
      return { x * math.cos(angle) - y * math.sin(angle), x * math.sin(angle) + y * math.cos(angle) }
    end
    if same(pickup, rot(own.pickup)) and same(drop, rot(own.insert)) then
      return nil
    end
  end
  return own, pickup, drop
end

-- How much faster (above 1) or slower an inserter moves than with its own reach, chest to chest, when its pickup and drop spots were moved (Bob's
-- Adjustable Inserters): the measured rates are for its own reach. 1 for one that picks up and drops where it was made to.
function flow_graph.reach_factor(inserter, record)
  local own, pickup, drop = moved_spots(inserter, record)
  if not own then
    return 1
  end
  return swing_ticks(own.pickup, own.insert, own.rotation, own.extension) / swing_ticks(pickup, drop, own.rotation, own.extension)
end

-- (one way of the swing from a belt: the inserter grabs an item coming along the belt a little before it reaches the pickup spot, up to `back` of a
-- tile upstream (`way`: where the belt runs), wherever that makes the swing shortest; measured, see tools/flow/inserter_geometry_belts.py)
local function belt_swing_ticks(pickup, drop, way, back, rotation, extension)
  local best
  for step = 0, 6 do
    local shift = back * step / 6
    local ticks = swing_ticks({ pickup[1] - way[1] * shift, pickup[2] - way[2] * shift }, drop, rotation, extension)
    best = best and math.min(best, ticks) or ticks
  end
  return best
end

-- (which way a belt runs, as a vector; nil if the game does not say)
local function belt_way(belt)
  local ok, direction = pcall(function() return belt.direction end)
  if not (ok and direction) then
    return nil
  end
  local angle = direction * math.pi / 8
  return { math.sin(angle), -math.cos(angle) }
end

-- (the turns and mirrors of the square, as {xx, xy, yx, yy}: a placed inserter's spots and belt are matched to a measured rig by one of them)
local SYMMETRIES = { { 1, 0, 0, 1 }, { 0, -1, 1, 0 }, { -1, 0, 0, -1 }, { 0, 1, -1, 0 }, { -1, 0, 0, 1 }, { 1, 0, 0, -1 }, { 0, 1, 1, 0 },
  { 0, -1, -1, 0 } }

-- (what an inserter of `kind` moves at these spots, relative to it, with the belt running `way`, as measured; nil where no rig was measured)
local function rig_rate(kind, side, pickup, drop, way, hand)
  local entry = BELT_RIGS[kind] and BELT_RIGS[kind][side]
  if not (entry and way) then
    return nil
  end
  local function tile(v)
    return math.floor(v + 0.5)
  end
  local p, d, w = { tile(pickup[1]), tile(pickup[2]) }, { tile(drop[1]), tile(drop[2]) }, { tile(way[1]), tile(way[2]) }
  for _, m in ipairs(SYMMETRIES) do
    local function at(v)
      return (m[1] * v[1] + m[2] * v[2]) .. "," .. (m[3] * v[1] + m[4] * v[2])
    end
    local rates = entry.rigs[at(p) .. "," .. at(d) .. "," .. at(w)]
    if rates then
      local hands = entry.hands
      if hand >= hands[#hands] then
        local last = hands[#hands]
        return rates[#rates] * (measured(kind, side, hand) or 1) / (measured(kind, side, last) or 1)
      end
      for index = 1, #hands - 1 do
        if hand <= hands[index + 1] then
          local low, high = hands[index], hands[index + 1]
          local fraction = math.max(0, (hand - low) / (high - low))
          return rates[index] + (rates[index + 1] - rates[index]) * fraction
        end
      end
    end
  end
  return nil
end

-- (how many items an inserter's hand holds: the force's stack size bonus, the bulk capacity bonus for a bulk inserter, or what it is set to)
local function inserter_hand(inserter)
  local override = inserter.inserter_stack_size_override
  -- (a bulk inserter by what the game says of it, a mod's own as well: its hand takes the bulk bonus)
  local is_bulk, flag = pcall(function()
    return inserter.prototype.bulk
  end)
  local big = (is_bulk and flag == true) or inserter.name == "bulk-inserter" or inserter.name == "stack-inserter"
  return math.max(1, (override and override > 0) and override
    or (1 + ((big and inserter.force.bulk_inserter_capacity_bonus or inserter.force.inserter_stack_size_bonus) or 0)))
end

-- (the hand of an arm that takes or puts items, for the figures: none for a loader or anything else that is no inserter)
local function arm_hand(entity)
  return entity and entity.valid and entity.type == "inserter" and inserter_hand(entity) or nil
end

-- What a slow arm moves from a belt when it takes from both lanes: it goes for the items the near lane brings and fills its hand from the far
-- lane between them, and loses time going to and fro (tools/flow/inserter_lane_share.py, runtime/flow/inserter_lane_mix.lua). As eleven values: of its
-- rate, what it moves in all when it takes 0, 0.1 ... 1 of it from the near lane. Nil for a fast arm (it hardly loses any) and for a loader.
local LANE_MIX = require("runtime.flow.inserter_lane_mix")
local lane_mix_cache = {}
function flow_graph.lane_mix(inserter, record)
  if record and record.loader then
    return nil
  end
  local kind = inserter.name == "burner-inserter" and "inserter" or (MEASURED[inserter.name] and inserter.name or "inserter")
  local curves = LANE_MIX[kind]
  if not curves then
    return nil
  end
  -- (a mod's own inserter that swings much faster than the one whose table it takes: no loss)
  local speed = inserter_speeds(inserter.name)
  if speed and speed.rotation and BASE_ROTATION[kind] and speed.rotation > 1.5 * BASE_ROTATION[kind] then
    return nil
  end
  local hand = inserter_hand(inserter)
  local key = kind .. "/" .. hand
  if lane_mix_cache[key] then
    return lane_mix_cache[key]
  end
  local hands = {}
  for h in pairs(curves) do
    hands[#hands + 1] = h
  end
  table.sort(hands)
  local function at(points, x)
    for index = 2, #points do
      local a, b = points[index - 1], points[index]
      if x <= b[1] then
        return b[1] > a[1] and a[2] + (b[2] - a[2]) * (x - a[1]) / (b[1] - a[1]) or b[2]
      end
    end
    return 1
  end
  -- (between two measured hands, the two curves mixed; beyond the last, its curve)
  local low, high = hands[1], hands[#hands]
  for _, h in ipairs(hands) do
    if h <= hand then
      low = h
    end
  end
  for index = #hands, 1, -1 do
    if hands[index] >= hand then
      high = hands[index]
    end
  end
  high = math.max(high, low)
  local fraction = high > low and (hand - low) / (high - low) or 0
  local out = {}
  for step = 0, 10 do
    local x = step / 10
    out[step + 1] = at(curves[low], x) * (1 - fraction) + at(curves[high], x) * fraction
  end
  lane_mix_cache[key] = out
  return out
end

-- (where an inserter stands at the curve `belt`: "facing_in" or "facing_out" (see flow/inserter_curve_rates.lua), the measured belt nearest in speed, and
-- the curve's inner lane; nil on a straight belt, on the inner side of a curve (where the belts in and out are; only a long arm reaches over
-- one) and for a belt that is no transport belt)
local function curve_place(inserter, belt)
  local ok, shape = pcall(function() return belt.type == "transport-belt" and belt.belt_shape end)
  if not (ok and shape and shape ~= "straight") then
    return nil
  end
  local out = belt_way(belt)
  if not out then
    return nil
  end
  out = { math.floor(out[1] + 0.5), math.floor(out[2] + 0.5) }
  -- (the way the items come in: a right turn turns them clockwise)
  local into = shape == "right" and { out[2], -out[1] } or { -out[2], out[1] }
  local dx, dy = inserter.position.x - belt.position.x, inserter.position.y - belt.position.y
  local side = math.abs(dx) >= math.abs(dy) and { dx > 0 and 1 or -1, 0 } or { 0, dy > 0 and 1 or -1 }
  local name = side[1] == into[1] and side[2] == into[2] and "facing_in" or side[1] == -out[1] and side[2] == -out[2] and "facing_out" or nil
  if not name then
    return nil
  end
  if not CURVE_BELTS then
    CURVE_BELTS = {}
    for _, belt_name in ipairs({ "transport-belt", "fast-transport-belt", "express-transport-belt" }) do
      local prototype = prototypes.entity[belt_name]
      if prototype then
        CURVE_BELTS[#CURVE_BELTS + 1] = { prototype.belt_speed, belt_name }
      end
    end
  end
  local speed = belt.prototype.belt_speed
  local nearest, distance = "transport-belt", math.huge
  for _, entry in ipairs(CURVE_BELTS) do
    if math.abs(entry[1] - speed) < distance then
      nearest, distance = entry[2], math.abs(entry[1] - speed)
    end
  end
  return name, nearest, shape == "left" and 1 or 2
end

-- (the share of the straight belt's rate that an inserter of `kind` with `hand` takes from the curve `belt`: 1 where it is not at a curve's outer side)
function flow_graph.curve_share(kind, inserter, belt, hand)
  local name, nearest = curve_place(inserter, belt)
  local rows = name and (CURVE.share[kind] or CURVE.share.inserter)
  local points = rows and rows[nearest] and rows[nearest][name]
  if not points then
    return 1
  end
  local low_hand, low, high_hand, high = points[1], points[2], points[3], points[4]
  local fraction = math.max(0, math.min(1, (hand - low_hand) / (high_hand - low_hand)))
  return low + (high - low) * fraction
end

-- (the lane of the curve `belt` that the inserter takes nothing from as long as the items on it move: the inner one, for a slow arm (yellow, long)
-- on a fast belt; nil where it catches them. Measured with items one by one: every one went by, with or without research. A burner inserter, or
-- a mod's own one slower than the yellow, counts as a yellow one)
function flow_graph.curve_blind_lane(inserter, belt)
  if not (inserter and inserter.valid and belt and belt.valid) then
    return nil
  end
  local kind = inserter.name
  if not CURVE.share[kind] then
    local speed = inserter_speeds(kind)
    kind = (kind == "burner-inserter" or not (speed and speed.rotation) or speed.rotation <= BASE_ROTATION.inserter * 1.01) and "inserter" or nil
  end
  local blind = kind and CURVE.inner_blind[kind]
  if not blind then
    return nil
  end
  local name, nearest, inner = curve_place(inserter, belt)
  return name and blind[nearest] and blind[nearest][name] and inner or nil
end

-- (`record`: what the reader has read of it already, see inserter_record: whether its ends are belts)
function flow_graph.inserter_rate(inserter, record)
  local hand = inserter_hand(inserter)
  local function belt_end(target)
    return target and target.valid and (BELT_TYPES[target.type] ~= nil or IS_SUPPLY[target.name])
  end
  local takes_belt, drops_belt
  if record then
    takes_belt, drops_belt = record.pickup_belt, record.drop_belt
  else
    takes_belt, drops_belt = belt_end(inserter.pickup_target), belt_end(inserter.drop_target)
  end
  local scenario = (takes_belt and drops_belt) and "both" or drops_belt and "to_belt" or takes_belt and "from_belt" or "direct"
  -- (a mod's own inserter, or one whose rotation a mod changed: the basic one's table, scaled by how much faster it swings)
  local kind = MEASURED[inserter.name] and inserter.name or "inserter"
  local scale = 1
  local speed = inserter_speeds(inserter.name)
  if speed and speed.rotation and BASE_ROTATION[kind] then
    scale = speed.rotation / BASE_ROTATION[kind]
  elseif inserter.name == "burner-inserter" then
    scale = 0.6 / 0.86
  end
  local own, pickup, drop = moved_spots(inserter, record)
  local function rate_for(side)
    local rate = measured(kind, side, hand) * scale
    -- (a belt at that end: what was measured beside belts of its speed, its stack and the arm's quality; chest to chest, the arm's quality
    -- swings it faster as much)
    if side == "direct" then
      rate = rate * quality_speedup(inserter)
    else
      local belt = side == "from_belt" and (record and record.pickup or inserter.pickup_target) or (record and record.drop or inserter.drop_target)
      local stack = 1
      if side == "from_belt" then
        stack = record and record.pickup_stack or 1
      else
        pcall(function() stack = 1 + (inserter.force.belt_stack_size_bonus or 0) end)
      end
      local found = belt and belt.valid and belt_speed_rate(kind, inserter, side, hand, belt, stack)
      if found then
        rate = found * scale
      else
        rate = rate * quality_speedup(inserter)
      end
    end
    if not own then
      return rate
    end
    -- (its spots moved: the swing a longer or shorter way. Chest to chest the time scales with the swing; with a belt at an end the inserter also
    -- waits for the items or for room, a time of its own that the table's rate holds besides its usual swing: that is kept, the swing changed)
    local leg_own, leg_now = swing_ticks(own.pickup, own.insert, own.rotation, own.extension), swing_ticks(pickup, drop, own.rotation, own.extension)
    if side == "direct" then
      return rate * leg_own / leg_now
    end
    -- (a measured rig of its spots and belt: that rate; else the swing worked out, see below)
    local belt = side == "from_belt" and (record and record.pickup or inserter.pickup_target) or (record and record.drop or inserter.drop_target)
    local found = math.abs(scale - 1) < 0.001 and belt and belt.valid and rig_rate(kind, side, pickup, drop, belt_way(belt), hand)
    if found then
      return found
    end
    if side == "from_belt" then
      local back = kind == "long-handed-inserter" and 0.5 or 0.75
      local target = record and record.pickup or inserter.pickup_target
      local way = target and target.valid and belt_way(target)
      local px, py = own.pickup.x or own.pickup[1], own.pickup.y or own.pickup[2]
      -- (the table's rigs: the belt across the arm)
      local across = math.abs(px) >= math.abs(py) and { 0, 1 } or { 1, 0 }
      leg_own = belt_swing_ticks({ px, py }, own.insert, across, back, own.rotation, own.extension)
      if way then
        leg_now = belt_swing_ticks(pickup, drop, way, back, own.rotation, own.extension)
      end
    end
    local wait = 60 * hand / rate - 2 * leg_own
    return 60 * hand / math.max(2 * leg_now + wait, 2.5)
  end
  -- (taking from a curve: less, see CURVE; the record keeps that it does, for the reason shown when the inserter is too slow)
  local share = 1
  if takes_belt then
    local belt = record and record.pickup or inserter.pickup_target
    share = belt and belt.valid and flow_graph.curve_share(kind, inserter, belt, hand) or 1
    if record then
      record.curve = share < 0.995 or nil
    end
  end
  if scenario == "both" then
    return math.min(rate_for("to_belt"), rate_for("from_belt") * share)
  end
  return rate_for(scenario) * (scenario == "from_belt" and share or 1)
end

-- An arm that takes a machine's products out never holds more than the machine's output holds: a machine stops with its output full, at as many
-- crafts as its input holds (see core/freshness.lua's buffered_crafts), and the arm takes what is there. So its hand counts as at most that
-- (`spec.hand` of the drop, which the freshness figures read). And a product made by chance (copper bacteria, one craft in ten) that fills the
-- output before the arm's hand is full stops the machine each time: the arm, busy with the other products, finishes its swing and comes back
-- (in the game 1.75 s, about one and a half of its swings), and the arm that feeds the machine, held back while it stood, catches up (1.5 s short
-- of mash, about one of its swings). Bacteria behind an arm with a hand of ten: 3.3 s every 3, the machine made 1.10 crafts a second of its 1.25.
local function swing_seconds(spec, hand)
  local kind = MEASURED[spec.inserter] and spec.inserter or "inserter"
  local full, now = measured(kind, "to_belt", spec.hand or 1), measured(kind, "to_belt", hand)
  local rate = (spec.rate or 0) * ((full and now and full > 0) and now / full or 1)
  return rate > 0 and hand / rate or 0
end
function flow_graph.held_hands(graph)
  local feeding = {}
  for _, node in pairs(graph.nodes) do
    if node.kind == "tap" and node.spec.machine and node.spec.inserter and (node.spec.rate or 0) > 0 then
      local id = node.spec.machine
      feeding[id] = math.max(feeding[id] or 0, (node.spec.hand or 1) / node.spec.rate)
    end
  end
  for _, node in pairs(graph.nodes) do
    local spec = node.spec
    local machine = node.kind == "drop" and spec.hand and spec.machine and graph.machines[spec.machine]
    if machine and not machine.spoil and (machine.max or 0) > 0 then
      local each = machine.max / (machine.count or 1) -- (crafts a second of one machine)
      local held = freshness.buffered_crafts(1 / each)
      local most = 0
      for item, amount in pairs(machine.outputs or {}) do
        if not spec.only or spec.only[item] then
          most = math.max(most, math.ceil(amount - 1e-9))
        end
      end
      local cap = held * math.max(1, most)
      if spec.hand > cap then
        local stop = 0
        for item, amount in pairs(machine.outputs or {}) do
          if amount < 1 and (not spec.only or spec.only[item]) and not machine.held_back then
            local fill = cap / (each * amount * (machine.bonus or 1))
            stop = 1.5 * swing_seconds(spec, cap) + (feeding[spec.machine] or 0)
            machine.max = machine.max * fill / (fill + stop)
            machine.held_back = true
          end
        end
        spec.hand = cap
      end
    end
  end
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

-- (whether a segment is a drain: a supply with nothing chosen on either lane, which takes away what comes)
local function is_drain(segment)
  if not IS_SUPPLY[segment.entity.name] then
    return false
  end
  local settings = supply.read(segment.entity)
  return #settings.left == 0 and #settings.right == 0
end

-- (the lane of a segment that a spot over it is on: 1 the left, 2 the right, and 2 too in the middle (measured, see the drills))
local function lane_under(segment, spot)
  local forward = vector(segment.direction)
  local lateral = (spot.x - segment.x) * forward[2] + (spot.y - segment.y) * -forward[1]
  return lateral > 0.001 and 1 or 2
end

-- (the entities on a spot of a surface, within `radius` of it)
local function entities_at(surface, x, y, radius)
  return surface.find_entities_filtered({ area = { { x - radius, y - radius }, { x + radius, y + radius } }, type = "resource", invert = true })
end

-- (adds the items a requester chest, a buffer chest or a hub asks for to the set `into`; nothing for a chest that asks for nothing)
local function add_requested(chest, into)
  pcall(function()
    for _, filter in pairs(chest.get_requester_point().filters or {}) do
      into[item_key.of(filter.name, filter.quality)] = true
    end
  end)
end

local heat_neighbours, heat_networks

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

-- The fuel of a burner that can only burn what spoils (a biochamber's nutrients), and its energy: such a machine cannot be fuelled by hand for
-- long, so with no inserter bringing it fuel it does not run. Nil when anything it burns keeps (coal can be put in by hand once in a while).
-- (by the categories, joined; the prototypes do not change while the game runs)
local spoiling_fuels = {}
local function spoiling_fuel(categories)
  local names = {}
  for category in pairs(categories) do
    names[#names + 1] = category
  end
  table.sort(names)
  local key = table.concat(names, ",")
  if spoiling_fuels[key] == nil then
    local best, best_value, keeps = nil, nil, false
    for name, prototype in pairs(prototypes.item) do
      local burns = false
      if (prototype.fuel_value or 0) > 0 then
        local own = prototype.fuel_categories
        for _, category in ipairs(type(own) == "table" and own or { prototype.fuel_category }) do
          burns = burns or categories[category] == true
        end
      end
      if burns then
        local ok, ticks = pcall(function() return prototype.get_spoil_ticks() end)
        if not (ok and ticks and ticks > 0) then
          keeps = true
        elseif not best_value or prototype.fuel_value > best_value then
          best, best_value = name, prototype.fuel_value
        end
      end
    end
    spoiling_fuels[key] = (best and not keeps) and { name = best, value = best_value } or false
  end
  return spoiling_fuels[key] or nil
end

-- Where the heat connections of a heat entity are and where each leads: { from = "x,y" (the tile of the connection), to = "x,y" (the tile it joins) }.
local function heat_connections(entity)
  local ok, connections = pcall(function()
    local prototype = entity.prototype
    local buffer = prototype.heat_buffer_prototype or prototype.heat_energy_source_prototype
    return buffer and buffer.connections
  end)
  local out = {}
  local turns = math.floor((entity.direction or 0) / 4) % 4
  for _, connection in ipairs(ok and connections or {}) do
    local x, y = connection.position.x or connection.position[1], connection.position.y or connection.position[2]
    for _ = 1, turns do
      x, y = -y, x
    end
    local way = ((connection.direction or 0) + turns * 4) % 16
    local step = VECTORS[way] or { 0, 0 }
    local fx, fy = math.floor(entity.position.x + x), math.floor(entity.position.y + y)
    out[#out + 1] = { from = fx .. "," .. fy, to = (fx + step[1]) .. "," .. (fy + step[2]) }
  end
  return out
end

-- The heat entities a heat entity shares heat with (each joined connection, both ways), of a type when `only` is given.
local function heat_joins(entities)
  local at = {} -- tile -> the entities with a connection on it, and where it leads
  for _, entity in ipairs(entities) do
    for _, connection in ipairs(heat_connections(entity)) do
      at[connection.from] = at[connection.from] or {}
      table.insert(at[connection.from], { entity = entity, to = connection.to })
    end
  end
  local joins = {}
  for _, entity in ipairs(entities) do
    for _, connection in ipairs(heat_connections(entity)) do
      for _, other in ipairs(at[connection.to] or {}) do
        if other.entity ~= entity and other.to == connection.from then
          joins[entity.unit_number] = joins[entity.unit_number] or {}
          joins[entity.unit_number][other.entity.unit_number] = other.entity
        end
      end
    end
  end
  return joins
end

-- (`joins`: heat_joins(entities) when the caller has it already: worked out for each reactor anew, it read every heat entity's connections
-- once per reactor)
function heat_neighbours(entity, entities, only, joins)
  local list = {}
  for _, other in pairs((joins or heat_joins(entities))[entity.unit_number] or {}) do
    if not only or other.type == only then
      list[#list + 1] = other
    end
  end
  return list
end

-- The heat entities in networks: those joined by their heat connections, each network a list.
function heat_networks(entities)
  local joins = heat_joins(entities)
  local seen, networks = {}, {}
  for _, entity in ipairs(entities) do
    if not seen[entity.unit_number] then
      local network, stack = {}, { entity }
      seen[entity.unit_number] = true
      while #stack > 0 do
        local current = table.remove(stack)
        network[#network + 1] = current
        local next_ones = {}
        for _, other in pairs(joins[current.unit_number] or {}) do next_ones[#next_ones + 1] = other end
        table.sort(next_ones, function(a, b) return a.unit_number < b.unit_number end)
        for _, other in ipairs(next_ones) do
          if not seen[other.unit_number] then
            seen[other.unit_number] = true
            stack[#stack + 1] = other
          end
        end
      end
      networks[#networks + 1] = network
    end
  end
  return networks
end

-- A machine's recipe and the quality it is made at (nil for normal). `chosen`: unit number -> recipe name, or "name@quality" (see item_key), for the
-- furnaces that have not smelted yet (see guess_recipes).
local function recipe_of(entity, chosen)
  if chosen and chosen[entity.unit_number] then
    local name, quality = item_key.split(chosen[entity.unit_number])
    return prototypes.recipe[name], quality
  end
  local ok, recipe, quality = pcall(function()
    return entity.get_recipe()
  end)
  if ok and recipe then
    return type(recipe) == "string" and prototypes.recipe[recipe] or recipe, item_key.quality_name(quality)
  end
  local previous_quality
  ok, recipe = pcall(function()
    local previous = entity.previous_recipe
    local name = type(previous) == "table" and previous.name or previous
    previous_quality = type(previous) == "table" and previous.quality or nil
    previous_quality = item_key.quality_name(previous_quality)
    name = type(name) == "table" and name.name or name
    return name and prototypes.recipe[name] or nil
  end)
  return ok and recipe or nil, ok and recipe and previous_quality or nil
end

-- A machine's chance of making its products a quality better (0.1: 10%), from its modules and beacons.
local function quality_chance(entity)
  local ok, effects = pcall(function() return entity.effects end)
  return ok and effects and math.max(0, effects.quality or 0) or 0
end

-- Whether a machine is a recycler: it takes whatever it is given that it can recycle, a recipe for each item (see the recyclers in the builder).
local function is_recycler(entity)
  local ok, categories = pcall(function() return entity.prototype.crafting_categories end)
  return ok and categories and categories.recycling and entity.type == "furnace" or false
end

-- Where a machine that puts its products in front of it (a recycler) puts them: its place result's spot, turned with the machine (nil for none).
local function place_spot(entity)
  local ok, vector_to = pcall(function() return entity.prototype.vector_to_place_result end)
  if not ok or not vector_to then
    return nil
  end
  local vx, vy = vector_to[1] or vector_to.x, vector_to[2] or vector_to.y
  if not (vx and vy) then
    return nil
  end
  local direction, x, y = entity.direction % 16, vx, vy
  if direction == 4 then
    x, y = -vy, vx
  elseif direction == 8 then
    x, y = -vx, -vy
  elseif direction == 12 then
    x, y = vy, -vx
  end
  return { x = entity.position.x + x, y = entity.position.y + y }
end

-- The recipes of a crafting category that take one item, by that item: what a furnace smelts or a recycler recycles of it.
local by_ingredient = {} -- category -> item -> recipe name
local function recipes_taking(category)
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
  return by_ingredient[category]
end

-- How many of a product one craft gives on average, with a productivity bonus (0.1: 10%) on the part it counts for.
function flow_graph.product_amount(product, bonus)
  -- (a product's chance: `probability` before 2.1; in 2.1 an independent roll and a share of one roll it has with other products)
  local chance = (product.independent_probability or product.probability or 1)
  if product.shared_probability then
    chance = chance * math.max(0, (product.shared_probability.max or 1) - (product.shared_probability.min or 0))
  end
  -- (2.1: a fraction of one more on average, what recycling gives: a gear, two plates, gives 0 and half of one more)
  local amount = ((product.amount or ((product.amount_min + product.amount_max) / 2)) + (product.extra_count_fraction or 0)) * chance
  local ignored = math.min(amount, (product.ignored_by_productivity or 0) * chance)
  return (amount - ignored) * (1 + (bonus or 0)) + ignored
end

-- A machine's productivity for a recipe: its own (modules, beacons) and the force's research for the recipe, which the game adds to it and the
-- machine does not report; together no more than the recipe allows.
function flow_graph.productivity_of(entity, recipe)
  local bonus = entity.productivity_bonus or 0
  local ok_research, research = pcall(function() return entity.force.recipes[recipe.name].productivity_bonus end)
  if ok_research and research then
    local ok_cap, cap = pcall(function() return recipe.maximum_productivity end)
    bonus = math.min(bonus + research, (ok_cap and cap) or 3)
  end
  return bonus
end

-- What one craft of a recipe takes and gives, by item key: the ingredients at the recipe's quality, the products spread over the qualities the
-- machine's quality chance gives them, its productivity (with the force's research for the recipe, processing unit productivity, say) counted.
local function recipe_flows(entity, recipe, quality)
  local inputs, outputs = {}, {}
  -- (a fluid is an ingredient or a product like any other, in units; it travels by pipe, see the fluid networks below; it has no quality)
  for _, ingredient in pairs(recipe.ingredients) do
    local key = ingredient.type == "item" and item_key.of(ingredient.name, quality) or ingredient.name
    inputs[key] = (inputs[key] or 0) + ingredient.amount
  end
  local bonus = flow_graph.productivity_of(entity, recipe)
  local spread = item_key.spread(quality, quality_chance(entity), entity.force)
  for _, product in pairs(recipe.products) do
    local made = flow_graph.product_amount(product, bonus)
    if product.type == "item" then
      for _, share in ipairs(spread) do
        local key = item_key.of(product.name, share[1])
        outputs[key] = (outputs[key] or 0) + made * share[2]
      end
    else
      outputs[product.name] = (outputs[product.name] or 0) + made
    end
  end
  return inputs, outputs
end

-- Whether an item (a key, see item_key) passes a filter of an inserter or a splitter: its name, and its quality when the filter names one, compared
-- as the filter says ("=", ">", "<", ">=", "<=", "!="). A filter with no quality lets every quality of its item through.
local COMPARE = {
  ["="] = function(a, b) return a == b end, ["=="] = function(a, b) return a == b end,
  ["!="] = function(a, b) return a ~= b end, ["≠"] = function(a, b) return a ~= b end,
  [">"] = function(a, b) return a > b end, ["<"] = function(a, b) return a < b end,
  [">="] = function(a, b) return a >= b end, ["≥"] = function(a, b) return a >= b end,
  ["<="] = function(a, b) return a <= b end, ["≤"] = function(a, b) return a <= b end,
}
local function filter_matches(filter, key)
  local wanted = type(filter) == "table" and filter.name or filter
  wanted = type(wanted) == "string" and wanted or item_key.quality_name(wanted)
  local name, quality = item_key.split(key)
  local filter_quality = type(filter) == "table" and filter.quality or nil
  filter_quality = item_key.quality_name(filter_quality)
  -- (a filter of a quality alone, with no item, takes every item of that quality, as an upcycling loop's "legendary only" inserter has it)
  if not wanted and not filter_quality then
    return false
  end
  if wanted and wanted ~= name then
    return false
  end
  if not filter_quality then
    return true
  end
  local have, want = prototypes.quality[quality or "normal"], prototypes.quality[filter_quality]
  if not (have and want) then
    return true
  end
  local compare = COMPARE[type(filter) == "table" and filter.comparator or "="] or COMPARE["="]
  return compare(have.level, want.level)
end
flow_graph.filter_matches = filter_matches

-- (the filters set in an inserter's or a loader's `slots` filter slots, as a list)
local function set_filters(entity, slots)
  local filters = {}
  for slot = 1, slots do
    local fine, filter = pcall(entity.get_filter, slot)
    if fine and filter then
      filters[#filters + 1] = filter
    end
  end
  return filters
end

-- An inserter's filters as the game has them: { filters = { filter... }, blacklist = true or false }, or nil when it moves anything.
local function inserter_filters(inserter)
  local ok, slots = pcall(function() return inserter.filter_slot_count end)
  if not ok or not slots or slots == 0 then
    return nil
  end
  -- (filters set but switched off count for nothing)
  local fine_use, use = pcall(function() return inserter.use_filters end)
  if fine_use and use == false then
    return nil
  end
  local filters = set_filters(inserter, slots)
  if #filters == 0 then
    return nil
  end
  local fine, mode = pcall(function() return inserter.inserter_filter_mode end)
  return { filters = filters, blacklist = fine and mode == "blacklist" }
end

-- A loader's filters, in the same form: its mode is a loader's own ("none" lets everything through, whatever filters it has).
local function loader_filters(loader)
  local ok, slots = pcall(function() return loader.filter_slot_count end)
  if not ok or not slots or slots == 0 then
    return nil
  end
  local fine_mode, mode = pcall(function() return loader.loader_filter_mode end)
  if fine_mode and mode == "none" then
    return nil
  end
  local filters = set_filters(loader, slots)
  if #filters == 0 then
    return nil
  end
  return { filters = filters, blacklist = fine_mode and mode == "blacklist" or false }
end

-- A loader whose filters are one for each lane (a prototype with per_lane_filters: Miniloader Redux's lane filter mode): { [1] = filter or false,
-- [2] = ..., blacklist = true or nil }, the first slot the left lane's, the second the right's. In its filter mode "none", or with none set, it is an
-- ordinary loader (nil). With one set, as a whitelist the lane whose slot is empty gets nothing and gives nothing (measured: a loader putting out
-- puts each item only on its lane, one taking in takes only from it); as a blacklist each lane takes all but what its slot names.
local function loader_lane_filters(loader)
  local ok, per_lane = pcall(function() return loader.prototype.per_lane_filters end)
  if not (ok and per_lane) then
    return nil
  end
  local fine_mode, mode = pcall(function() return loader.loader_filter_mode end)
  if not fine_mode or mode == "none" then
    return nil
  end
  local lanes, any = { blacklist = mode == "blacklist" or nil }, false
  for lane = 1, 2 do
    local fine, filter = pcall(loader.get_filter, lane)
    lanes[lane] = fine and filter or false
    any = any or lanes[lane] ~= false
  end
  return any and lanes or nil
end

-- Of `candidates`, the items a lane-filter loader's lane takes (see loader_lane_filters), as a set (empty: none).
local function lane_allows(lane_filters, lane, candidates)
  local allowed = {}
  local filter = lane_filters[lane]
  for _, item in ipairs(candidates) do
    local named = filter and filter_matches(filter, item) or false
    if named ~= (lane_filters.blacklist == true) then
      allowed[item] = true
    end
  end
  return allowed
end

-- (both: what a filter lets through, nil for anything, narrowed to a set)
local function narrowed(only, allowed)
  local result = {}
  for item in pairs(allowed) do
    if only == nil or only[item] then
      result[item] = true
    end
  end
  return result
end

-- The items an inserter's filter lets through, out of `candidates` (nil: it moves anything), as a set. `record` (see inserter_record): its filters
-- are read from the game once and kept there (relay_belts asks again every round, the inserters' phase for every store at its ends).
local function inserter_filtered(inserter, candidates, record)
  local read
  if record then
    if record.filters == nil then
      record.filters = inserter_filters(inserter) or false
    end
    read = record.filters or nil
  else
    read = inserter_filters(inserter)
  end
  if not read then
    return nil
  end
  local filters, blacklist = read.filters, read.blacklist
  local allowed = {}
  for _, item in ipairs(candidates) do
    local named = false
    for _, filter in ipairs(filters) do
      named = named or filter_matches(filter, item)
    end
    if named ~= blacklist then
      allowed[item] = true
    end
  end
  return allowed
end

-- What the phases ask of an inserter, read once: its ends (each a new object from the game, and every field of it a call into the game), where it
-- picks up and drops and where it stands. The passes below went over every inserter's targets again for each lab, each recycler, each round of
-- the chests and of the belts. A loader is one too (see loader_record), so the passes that follow what an inserter moves follow a loader as well.
local function inserter_record(inserter)
  local ok, pickup, drop = pcall(function() return inserter.pickup_target, inserter.drop_target end)
  if not ok then
    pickup, drop = nil, nil
  end
  return { entity = inserter, name = inserter.name, unit_number = inserter.unit_number, position = inserter.position,
    pickup = pickup, drop = drop, pickup_unit = pickup and pickup.unit_number, drop_unit = drop and drop.unit_number,
    pickup_position = inserter.pickup_position, drop_position = inserter.drop_position,
    pickup_belt = pickup and is_belt_like(pickup) or false, drop_belt = drop and is_belt_like(drop) or false,
    pickup_chest = pickup and CHESTS[pickup.type] or false }
end

-- A loader as an inserter (see inserter_record): an input loader picks up from its own belt tile (the segment the belt runs into) and puts into what
-- is in front of it, an output loader picks up from that and puts on its belt tile. It moves as much as its belt's lanes carry: `rate` both lanes
-- together (a loader takes from both), `lane_rate` each (it fills both, see the inserters' phase). Nil when it loads nothing.
local function loader_record(loader)
  local segment, container, input = loader.segment, loader.container, loader.input
  if not (container and container.valid) then
    return nil
  end
  local spot = { x = segment.x, y = segment.y }
  local lane_filters = loader_lane_filters(loader.entity)
  local record = { entity = loader.entity, name = loader.entity.name, unit_number = loader.entity.unit_number, position = loader.entity.position,
    loader = true, rate = 2 * segment.capacity, lane_rate = segment.capacity,
    filters = not lane_filters and loader_filters(loader.entity) or false, lane_filters = lane_filters,
    pickup_position = spot, drop_position = spot }
  if input then
    record.pickup, record.drop = loader.entity, container
    record.pickup_belt, record.drop_belt, record.pickup_chest = true, is_belt_like(container) or false, false
  else
    record.pickup, record.drop = container, loader.entity
    record.pickup_belt, record.drop_belt, record.pickup_chest = is_belt_like(container) or false, true, CHESTS[container.type] or false
  end
  record.pickup_unit, record.drop_unit = record.pickup.unit_number, record.drop.unit_number
  return record
end

-- (the items that can reach what an inserter picks up from: a belt's, a machine's products, a chest's; once the phases have read them)
local function items_picked_up(st, record)
  if record.pickup_belt then
    local spot = record.pickup_position
    local segment = st.by_tile[tile_key(spot.x, spot.y)]
    return segment and st.items_upstream(segment) or {}
  elseif st.machine_of[record.pickup_unit] then
    return st.outputs_of(st.machine_of[record.pickup_unit].id)
  elseif st.chest_items[record.pickup_unit] then
    return st.chest_items[record.pickup_unit]
  end
  return {}
end

-- (the stack size of the items on the belt an inserter takes from, for its rate: see belt_speed_rate; kept in its record)
local function note_pickup_stack(st, record)
  if record.pickup_belt and record.pickup_stack == nil and record.pickup_position then
    local segment = st.by_tile[tile_key(record.pickup_position.x, record.pickup_position.y)]
    record.pickup_stack = segment and segment.stack or 1
  end
end

-- (the phases of flow_graph.builder) The belts: the parts read, the belt tiles joined into segments (a run of belt with nothing joining it on the way), the segments and their lanes as edges, and stacked belts.
local function belt_phases(st)
  st.phases[#st.phases + 1] = function(budget)
    st.stage = perf.stages("building the flow graph")
    st.graph = flow.graph()
    st.notes = {}
    st.counter = 0
    st.new_id = function(kind)
      st.counter = st.counter + 1
      return kind .. st.counter
    end
    -- (`stack`: items a slot that the capacity counts on, see the stacked belts: the lane has capacity / stack slots a second)
    st.edge = function(id, capacity, stack)
      st.graph:edge(id, capacity, stack)
      return id
    end

    -- Every belt-like piece, by the tile it fills: a segment is one tile of belt, or one half of a splitter.
    st.edge_segment = {} -- the belt tile of a lane named only by a number (between the inserters of one tile)
    st.edge_lane = {} -- and which of its lanes (see st.spoil_here)
    st.segments, st.by_tile, st.list, st.machine_entities, st.inserters, st.splitters, st.chests = {}, {}, {}, {}, {}, {}, {}
    st.drill_entities, st.boilers, st.labs = {}, {}, {}
    st.loaders = {} -- { entity, segment, container, input }: a belt's end that loads into what is in front of it, or a start that unloads it
    st.fluid_entities = {} -- infinity pipes, offshore pumps and drills, which put fluid in a network or take it out
    st.unknown_fluid = {} -- other buildings with fluid in them
    st.pumps = {} -- pumps between pipes: what one side's machines leave over goes on to the other side (see the fluid networks below)
    st.heat_entities = {} -- reactors, heat pipes, heat exchangers and heat interfaces: joined into heat networks (see heat_networks)
    st.generators = {} -- steam engines and turbines: they use the steam of their pipes (see the boilers)
    st.add_segment = function(entity, half, x, y)
      local segment = { entity = entity, half = half, x = x, y = y, direction = entity.direction, capacity = lane_capacity(entity),
        id = entity.unit_number .. "_" .. half, feeders = {}, perpendicular = {}, sides = {}, drops = {}, taps = {},
        -- (whether it is a supply, read once: items_upstream asks it of every segment it passes, many times over)
        is_supply = IS_SUPPLY[entity.name] or false }
      st.segments[segment.id] = segment
      st.by_tile[tile_key(x, y)] = segment
      st.list[#st.list + 1] = segment
      return segment
    end
    -- A loader: one segment, on the tile its belt joins (a 2x1 loader's other tile, the one at the chest, is no tile of a belt), running the way
    -- its items go: an input loader's into what is in front of it, an output loader's out of it. Which side that is the loader's container says
    -- (wherever it faces); without one, it is taken that the loader faces the way its items go. What it loads and unloads is moved as an inserter
    -- moves it (see loader_record).
    st.add_loader = function(entity)
      local axis = vector(entity.direction)
      local ok_type, kind = pcall(function() return entity.loader_type end)
      local input = not (ok_type and kind == "output")
      local ok_container, container = pcall(function() return entity.loader_container end)
      container = ok_container and container or nil
      -- (+1: the container is on the side the loader's direction points to)
      local toward = input and 1 or -1
      if container and container.valid then
        toward = ((container.position.x - entity.position.x) * axis[1] + (container.position.y - entity.position.y) * axis[2]) >= 0 and 1 or -1
      end
      -- (its length along that line, in tiles: 2 for the game's loaders, 1 for a 1x1 one)
      local length = entity.type == "loader-1x1" and 1 or 2
      pcall(function()
        local box = entity.bounding_box
        local extent = math.abs((box.right_bottom.x - box.left_top.x) * axis[1]) + math.abs((box.right_bottom.y - box.left_top.y) * axis[2])
        length = math.max(1, math.floor(extent + 0.5))
      end)
      local back = (length - 1) / 2
      local segment = st.add_segment(entity, 1, entity.position.x - toward * axis[1] * back, entity.position.y - toward * axis[2] * back)
      -- (the way its items go: towards the container for an input loader, away from it for an output loader)
      local way = input and toward or -toward
      for direction, step in pairs(VECTORS) do
        if step[1] == axis[1] * way and step[2] == axis[2] * way then
          segment.direction = direction
        end
      end
      segment.loader = { input = input }
      st.loaders[#st.loaders + 1] = { entity = entity, segment = segment, container = container, input = input }
      return segment
    end
    -- (no ground: what a drill digs is read for it, and the editing area's floor has hidden ground under every tile, see supply.FLOOR_ORE)
    st.found = st.surface.find_entities_filtered({ area = st.area, type = "resource", invert = true })
    return true
  end
  st.phases[#st.phases + 1] = function(budget)
    local spent = 0
    while st.cursor <= #st.found do
      local entity = st.found[st.cursor]
      st.cursor = st.cursor + 1
      spent = spent + 1
      if entity.type == "splitter" then
        local forward = vector(entity.direction)
        local sideways = { -forward[2], forward[1] }
        -- Half 1 is on the left of the direction of travel.
        local first = st.add_segment(entity, 1, entity.position.x - sideways[1] * 0.5, entity.position.y - sideways[2] * 0.5)
        local second = st.add_segment(entity, 2, entity.position.x + sideways[1] * 0.5, entity.position.y + sideways[2] * 0.5)
        first.splitter, second.splitter = true, true
        -- (each half's output gets what comes into either half: see items_upstream)
        first.partner, second.partner = second, first
        st.splitters[#st.splitters + 1] = { entity = entity, first = first, second = second }
      elseif LOADERS[entity.type] then
        st.add_loader(entity)
      elseif is_belt_like(entity) then
        st.add_segment(entity, 1, entity.position.x, entity.position.y)
      elseif CRAFTERS[entity.type] then
        st.machine_entities[#st.machine_entities + 1] = entity
      elseif entity.type == "boiler" then
        st.boilers[#st.boilers + 1] = entity
        st.heat_entities[#st.heat_entities + 1] = entity
      elseif entity.type == "lab" then
        st.labs[#st.labs + 1] = entity
      elseif entity.type == "mining-drill" then
        st.drill_entities[#st.drill_entities + 1] = entity
        st.fluid_entities[#st.fluid_entities + 1] = entity
      elseif supply.is_pipe(entity.name) or entity.type == "offshore-pump" then
        st.fluid_entities[#st.fluid_entities + 1] = entity
      elseif entity.type == "pump" then
        st.pumps[#st.pumps + 1] = entity
      elseif entity.type == "generator" then
        st.generators[#st.generators + 1] = entity
      elseif entity.type == "reactor" or entity.type == "heat-pipe" or entity.type == "heat-interface" then
        st.heat_entities[#st.heat_entities + 1] = entity
      elseif entity.type == "pipe" or entity.type == "pipe-to-ground" or entity.type == "storage-tank" or entity.type == "valve" then
        -- (these only carry fluid: what they join is what counts)
      elseif CHESTS[entity.type] and not IS_SUPPLY[entity.name] then
        st.chests[#st.chests + 1] = entity
      elseif entity.type == "inserter" then
        st.inserters[#st.inserters + 1] = entity
      else
        local ok, count = pcall(function() return entity.fluids_count end)
        if ok and count and count > 0 then
          st.unknown_fluid[#st.unknown_fluid + 1] = entity -- (a boiler, a turret ...: not modelled)
        end
      end
      if spent >= budget then
        return false
      end
    end
    st.cursor = 1
    st.found = nil
    return true
  end
  st.phases[#st.phases + 1] = function(budget)

    -- Where a segment's items go: the exit of an underground belt for its entrance, anything else the tile ahead.
    st.target_of = function(segment)
      local entity = segment.entity
      if segment.loader and segment.loader.input then
        -- (an input loader puts what comes into what is in front of it, never on a belt there: see loader_record)
        return nil
      end
      if IS_SUPPLY[entity.name] then
        -- A supply behind an underground exit that has no entrance feeds that exit, whatever lies between (see supply.coupled). The underground
        -- supply built as an entrance feeds only such an exit, and built as an exit (a drain) leads nowhere.
        local forward = vector(segment.direction)
        local tunnel = entity.type == "underground-belt"
        if not (tunnel and entity.belt_to_ground_type == "output") then
          for step = 1, 10 do
            local other = st.by_tile[tile_key(segment.x + forward[1] * step, segment.y + forward[2] * step)]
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
        return st.by_tile[tile_key(segment.x + forward[1], segment.y + forward[2])]
      end
      if entity.type == "underground-belt" and entity.belt_to_ground_type == "input" then
        -- (The game does not say which exit an entrance is paired with: it is the first underground of the same kind ahead that is not
        -- another entrance facing the same way, within the reach of the belt.)
        local forward = vector(segment.direction)
        local reach = entity.prototype.max_underground_distance or 5
        for step = 1, reach do
          local other = st.by_tile[tile_key(segment.x + forward[1] * step, segment.y + forward[2] * step)]
          if other and other.entity.type == "underground-belt" and other.entity.name == entity.name and other.direction == segment.direction then
            if other.entity.belt_to_ground_type == "output" then
              return other
            end
            return nil
          end
        end
        -- (no exit: a supply after the entrance, within its reach and facing the same way, takes what goes down, see supply.coupled)
        for step = 1, reach do
          local after = st.by_tile[tile_key(segment.x + forward[1] * step, segment.y + forward[2] * step)]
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
          return st.by_tile[tile_key(other.position.x, other.position.y)]
        end
        return nil
      end
      local forward = vector(segment.direction)
      return st.by_tile[tile_key(segment.x + forward[1], segment.y + forward[2])]
    end

    st.read = {} -- segment id -> true, when a later segment reads the output lanes
    return true
  end
  st.phases[#st.phases + 1] = function(budget)
    local spent = 0
    while st.cursor <= #st.list do
      local segment = st.list[st.cursor]
      st.cursor = st.cursor + 1
      spent = spent + 1
      local target = st.target_of(segment)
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
            st.read[segment.id] = true
          elseif turned == 4 or turned == 12 then
            -- (a belt from the side: one lane of it gets on, see `incoming`)
            target.perpendicular[#target.perpendicular + 1] = { segment = segment, turned = turned }
            st.read[segment.id] = true
          end
        elseif turned == 0 then
          target.feeders[#target.feeders + 1] = segment
          st.read[segment.id] = true
        elseif (turned == 4 or turned == 12) and not (target.splitter or target.loader) then
          -- (a loader, like a splitter, takes only a belt that runs straight into it: a belt that ends at its side is no curve into it and
          -- feeds it nothing, as far as known the game does not side-load a loader (not checked in the game); read as a curve, both lanes of a
          -- belt from the side went straight in)
          -- (an underground entrance or exit takes a side-load too, but only from one lane of the side belt: see `incoming`)
          target.perpendicular[#target.perpendicular + 1] = { segment = segment, turned = turned }
          st.read[segment.id] = true
        end
      end
      if spent >= budget then
        return false
      end
    end
    st.cursor = 1
    return true
  end
  st.phases[#st.phases + 1] = function(budget)
    local spent = 0
    while st.cursor <= #st.list do
      local segment = st.list[st.cursor]
      st.cursor = st.cursor + 1
      spent = spent + 1
      local across = segment.perpendicular
      -- (a loader has no belts from the side, see the links above: none curves into it)
      if #across == 1 and #segment.feeders == 0 and segment.entity.type ~= "underground-belt" and not segment.loader then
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
    st.cursor = 1

    st.out_edge = function(segment, lane)
      return "o" .. segment.id .. "_" .. lane
    end

    st.stage("belts")
    return true
  end
  -- Stacked belts (Space Age's stacking research): a supply set to put items on in stacks fills the belts it feeds with stacks, and a lane of
  -- them carries that many times as much. Carried along the belts it feeds, up to where the research allows. (Counted at one item a slot, a
  -- silo's cargo belt of stacks of four was taken to bring 45 iron sticks a second where the game brought 73.)
  st.phases[#st.phases + 1] = function()
    -- (what the research allows the force whose belts these are, the editing force, read from the belts themselves: read from the first
    -- "lb-supply" found, a design whose supplies were all underground ones was never stacked)
    local allowed = 1
    pcall(function()
      allowed = 1 + (st.list[1].entity.force.belt_stack_size_bonus or 0)
    end)
    if allowed <= 1 then
      return true
    end
    local after, queue, stack = {}, {}, {}
    for _, segment in ipairs(st.list) do
      for _, feeder in ipairs(segment.feeders) do
        after[feeder.id] = after[feeder.id] or {}
        table.insert(after[feeder.id], segment)
      end
      -- (and onto a belt from the side: a stack stays a stack where it is put onto the side of another belt)
      for _, side in ipairs(segment.sides) do
        after[side.segment.id] = after[side.segment.id] or {}
        table.insert(after[side.segment.id], segment)
      end
      if IS_SUPPLY[segment.entity.name] then
        local ok, settings = pcall(supply.read, segment.entity)
        local most = ok and settings and math.max(settings.stack.left or 1, settings.stack.right or 1) or 1
        if most > 1 then
          stack[segment.id] = math.min(most, allowed)
          queue[#queue + 1] = segment
        end
      end
    end
    -- An inserter that puts stacks onto a belt (Space Age's stack inserter: four at most, by its prototype) stacks the belt it puts onto, and
    -- the belts after it. (Counted at one item a slot, two legendary stack inserters filling a turbo belt with gears were held to 60 a second
    -- where the game took 110.)
    for _, inserter in ipairs(st.inserters) do
      local most = 1
      pcall(function()
        most = inserter.prototype.inserter_max_belt_stack_size or 1
      end)
      if most > 1 then
        local spot = inserter.drop_position
        local segment = spot and st.by_tile[tile_key(spot.x, spot.y)]
        if segment and not IS_SUPPLY[segment.entity.name] and (stack[segment.id] or 1) < math.min(most, allowed) then
          stack[segment.id] = math.min(most, allowed)
          queue[#queue + 1] = segment
        end
      end
    end
    local index = 1
    while queue[index] do
      local segment = queue[index]
      index = index + 1
      for _, next_segment in ipairs(after[segment.id] or {}) do
        if (stack[next_segment.id] or 1) < stack[segment.id] then
          stack[next_segment.id] = stack[segment.id]
          queue[#queue + 1] = next_segment
        end
      end
    end
    st.allowed_stack = allowed
    for _, segment in ipairs(st.list) do
      segment.stack = stack[segment.id]
      if stack[segment.id] and not IS_SUPPLY[segment.entity.name] then
        segment.capacity = segment.capacity * stack[segment.id]
        -- (what its lanes carry is counted in slots by the solver: single items put on by other inserters take a slot each, see core/flow.lua)
        segment.slot_stack = stack[segment.id]
      end
    end
    return true
  end
end

-- (what a boiler or a heat exchanger takes and gives, and how much a second, as the game says for it: its fluid boxes' filters, its power
-- (`per_tick`; read here when nil) and the heat it puts into the fluid; water to steam at `rate` when that cannot be read)
local function boiler_fluids(boiler, per_tick, rate)
  local takes, gives = "water", "steam"
  pcall(function()
    -- (by the entity's own reading of its filters: LuaEntity has no fluidbox in 2.1, and reading it failed here, the energy below with it)
    local input, output = boiler.get_fluid_filter(1), boiler.get_fluid_filter(2)
    takes, gives = input and (input.name or input) or takes, output and (output.name or output) or gives
    local fluid = prototypes.fluid[gives]
    local rise = boiler.prototype.target_temperature - (prototypes.fluid[takes] and prototypes.fluid[takes].default_temperature or 15)
    local per_second = (per_tick or boiler.prototype.get_max_energy_usage(boiler.quality)) * 60 / (fluid.heat_capacity * rise)
    if per_second > 0 and per_second < math.huge then
      rate = per_second
    end
  end)
  return takes, gives, rate
end

-- (the phases of flow_graph.builder) The machines and chests: what each makes and takes, a chest as a pass-through per item.
local function machine_phases(st)
  st.phases[#st.phases + 1] = function(budget)
    -- Machines, and chests: a chest is one pass-through "machine" per item (what comes in goes out, as fast as the inserters move it); an
    -- infinity chest with a filter is also a source of that item, or a drain for it.
    st.machine_of = {}
    st.stores = {} -- unit number -> list of { id, takes = { item }, gives = { item } }
    st.note = function(text)
      st.notes[#st.notes + 1] = text
    end
    -- The inserters, and the loaders as inserters, read once (see inserter_record), in the order they were found; and by what they put into.
    st.movers, st.movers_into = {}, {}
    for _, inserter in ipairs(st.inserters) do
      st.movers[#st.movers + 1] = inserter_record(inserter)
    end
    for _, loader in ipairs(st.loaders) do
      st.movers[#st.movers + 1] = loader_record(loader)
    end
    -- An inserter that drops onto the ground where another picks up hands its items over there, one at a time: the two are one move, from where
    -- the first picks up to where the second drops (eggs put back into their biochamber that way). (by the speed of the first)
    local from_ground = {}
    for index, record in ipairs(st.movers) do
      if not record.loader and not record.pickup and record.pickup_position then
        from_ground[tile_key(math.floor(record.pickup_position.x) + 0.5, math.floor(record.pickup_position.y) + 0.5)] = index
      end
    end
    if next(from_ground) then
      local gone = {}
      for _ = 1, 4 do -- (a hand-over to one that hands over again, a few times)
        local joined = false
        for index, record in ipairs(st.movers) do
          if not gone[index] and not record.loader and not record.drop and record.drop_position then
            local next_index = from_ground[tile_key(math.floor(record.drop_position.x) + 0.5, math.floor(record.drop_position.y) + 0.5)]
            local after = next_index and next_index ~= index and not gone[next_index] and st.movers[next_index]
            if after and after.pickup == nil then
              record.drop, record.drop_unit, record.drop_belt, record.drop_position = after.drop, after.drop_unit, after.drop_belt, after.drop_position
              gone[next_index], joined = true, true
            end
          end
        end
        if not joined then
          break
        end
      end
      if next(gone) then
        local kept = {}
        for index, record in ipairs(st.movers) do
          if not gone[index] then
            kept[#kept + 1] = record
          end
        end
        st.movers = kept
      end
    end
    for _, record in ipairs(st.movers) do
      if record.drop_unit then
        st.movers_into[record.drop_unit] = st.movers_into[record.drop_unit] or {}
        table.insert(st.movers_into[record.drop_unit], record)
      end
    end
    st.pending = {} -- furnaces that have not smelted yet: no recipe to read
    st.recyclers, st.recycler_gives = {}, {}
    for _, entity in ipairs(st.machine_entities) do
      local recipe, quality = nil, nil
      if is_recycler(entity) then
        -- (its clock: see the recyclers, after the belts are followed)
        st.recyclers[#st.recyclers + 1] = entity
        local id = "m" .. entity.unit_number
        st.machine_of[entity.unit_number] = { id = id, entity = entity, recipe = nil, recycler = true, subs = {}, recycles = {}, seconds = 1,
          speed = entity.crafting_speed or 1 }
        st.stores[entity.unit_number] = {}
        st.recycler_gives[id] = {}
      else
        recipe, quality = recipe_of(entity, st.chosen)
      end
      if not recipe and entity.type == "furnace" and not is_recycler(entity) then
        st.pending[#st.pending + 1] = entity
      end
      if recipe and recipe.energy and recipe.energy > 0 then
        local inputs, outputs = recipe_flows(entity, recipe, quality)
        local id = "m" .. entity.unit_number
        local speed, rocket_parts, silo_bonus = entity.crafting_speed, nil, nil
        if entity.type == "rocket-silo" then
          local ok_parts, parts = pcall(function() return entity.prototype.rocket_parts_required end)
          rocket_parts = ok_parts and parts or 50
          outputs = {}
          -- (its productivity makes more than one part a craft: a rocket takes fewer crafts, and so fewer ingredients, and the silo may craft that
          -- much slower before it waits for the launch)
          silo_bonus = flow_graph.productivity_of(entity, recipe)
          speed = math.min(speed or 1, rocket_parts / (1 + silo_bonus) * recipe.energy / SILO_CYCLE_SECONDS)
        end
        st.graph:machine(id, { inputs = inputs, outputs = outputs, time = recipe.energy, speed = speed })
        st.graph.machines[id].fresh = flow_graph.fresh_products(recipe)
        st.machine_of[entity.unit_number] = { id = id, entity = entity, recipe = recipe.name, quality = quality, burner = burner_of(entity),
          seconds = recipe.energy / math.max(speed or 1, 1e-9), rocket_parts = rocket_parts, parts_per_craft = 1 + (silo_bonus or 0) }
        local takes, gives = {}, {}
        for item in pairs(inputs) do takes[#takes + 1] = item end
        for item in pairs(outputs) do gives[#gives + 1] = item end
        -- (and what its ingredients turn into where they spoil in it, see flow_graph.spoil_points: an inserter that takes only that, the spoilage
        -- of a biochamber's mash, takes from it)
        local outputs_too = nil
        for item in pairs(inputs) do
          local spoils = st.spoil_points and st.spoil_points["leak:" .. id .. ":" .. item] and flow_graph.spoil_result(item)
          if spoils and not outputs[spoils] then
            outputs_too = outputs_too or {}
            if not outputs_too[spoils] then
              outputs_too[spoils] = true
              gives[#gives + 1] = spoils
            end
          end
        end
        st.stores[entity.unit_number] = { { id = id, takes = takes, gives = gives } }
      end
    end

    -- Boilers: a machine that turns water into steam at its full capacity (60 a second at 1.8 MW; the steam engines and turbines that would take
    -- it are not modelled, so what it makes is taken to be used). Its fuel comes in like that of any burner machine.
    st.steam_out = {} -- boiler unit number -> true
    st.heat_users, st.heat_makers = {}, {} -- unit number -> { id, heat a second }: heat exchangers, reactors
    st.steam_users = {} -- unit number -> { id, fluid }: steam engines and turbines
    for _, boiler in ipairs(st.boilers) do
      local burner = burner_of(boiler)
      if burner then
        local id = "b" .. boiler.unit_number
        -- (water to steam, 60 a second, the base game's, when the game's figures cannot be read)
        local takes, gives, rate = boiler_fluids(boiler, nil, 60)
        st.graph:machine(id, { inputs = { [takes] = rate }, outputs = { [gives] = rate }, time = 1, speed = 1 })
        st.machine_of[boiler.unit_number] = { id = id, entity = boiler, recipe = "boiler", burner = burner, seconds = 1 }
        st.stores[boiler.unit_number] = { { id = id, takes = {}, gives = {} } }
        st.steam_out[boiler.unit_number] = true
      else
        -- A heat exchanger: a boiler heated by heat pipes. It takes its power as heat from its heat network (see heat_networks) instead of fuel.
        local ok_heat, heat_source = pcall(function() return boiler.prototype.heat_energy_source_prototype end)
        local ok_power, per_tick = pcall(function() return boiler.prototype.get_max_energy_usage(boiler.quality) end)
        if ok_heat and heat_source and ok_power and per_tick and per_tick > 0 then
          local id = "b" .. boiler.unit_number
          local takes, gives, rate = boiler_fluids(boiler, per_tick, 103.09)
          local heat = per_tick * 60 / 1e6
          st.graph:machine(id, { inputs = { [takes] = rate, [flow_graph.HEAT] = heat }, outputs = { [gives] = rate }, time = 1, speed = 1 })
          st.machine_of[boiler.unit_number] = { id = id, entity = boiler, recipe = "heat-exchanger", seconds = 1 }
          st.stores[boiler.unit_number] = { { id = id, takes = {}, gives = {} } }
          st.steam_out[boiler.unit_number] = true
          st.heat_users[boiler.unit_number] = { id = id, heat = heat }
        end
      end
    end
    -- Reactors: a machine that burns its fuel at its full power whether the heat is used or not, as in the game, and puts the heat into its heat
    -- network, more for each reactor next to it that it shares heat with (the neighbour bonus: twice as much with one, three times with two).
    local reactor_joins -- (who shares heat with whom: the same for every reactor, found at the first)
    for _, entity in ipairs(st.heat_entities) do
      if entity.type == "reactor" then
        local burner = burner_of(entity)
        local ok_power, per_tick = pcall(function() return entity.prototype.get_max_energy_usage(entity.quality) end)
        if ok_power and per_tick and per_tick > 0 then
          local id = "r" .. entity.unit_number
          local ok_bonus, bonus = pcall(function() return entity.prototype.neighbour_bonus end)
          reactor_joins = reactor_joins or heat_joins(st.heat_entities)
          local heat = per_tick * 60 / 1e6 * (1 + (ok_bonus and bonus or 0) * #heat_neighbours(entity, st.heat_entities, "reactor", reactor_joins))
          st.graph:machine(id, { inputs = {}, outputs = { [flow_graph.HEAT] = heat }, time = 1, speed = 1 })
          st.machine_of[entity.unit_number] = { id = id, entity = entity, recipe = "reactor", burner = burner, seconds = 1 }
          st.stores[entity.unit_number] = { { id = id, takes = {}, gives = {} } }
          st.heat_makers[entity.unit_number] = { id = id, heat = heat }
        end
      end
    end
    -- Steam engines and turbines: a machine that uses the steam of its pipes at its full rate (the power it makes is taken to be used: the editing
    -- area's power interfaces take what is made). Where there are some, the steam of their pipes is theirs, and boilers and heat exchangers make
    -- only what they use: a reactor with one turbine has a seventh of its heat used, not all of it.
    for _, entity in ipairs(st.generators) do
      local ok, per_tick = pcall(function() return entity.prototype.get_fluid_usage_per_tick(entity.quality) end)
      if ok and per_tick and per_tick > 0 then
        local id = "g" .. entity.unit_number
        local fluid = "steam"
        pcall(function()
          local filter = entity.get_fluid_filter(1)
          fluid = filter and (filter.name or filter) or fluid
        end)
        st.graph:machine(id, { inputs = { [fluid] = per_tick * 60 }, outputs = {}, time = 1, speed = 1 })
        st.machine_of[entity.unit_number] = { id = id, entity = entity, recipe = "generator", seconds = 1 }
        st.stores[entity.unit_number] = { { id = id, takes = {}, gives = {} } }
        st.steam_users[entity.unit_number] = { id = id, fluid = fluid }
      end
    end

    -- Labs: a machine that takes one of each science pack it is fed for each unit of research, at its research speed (with its modules, beacons and
    -- the force's lab research speed) over the seconds a unit takes, which the research of the moment decides: the setting gives the one assumed
    -- (see flow_graph.lab_unit_seconds). The packs are those it holds, else those its inserters bring (guessed as a furnace's recipe is). A lab fed
    -- only by other labs (a chain of labs, passing the packs on) is counted with the lab that feeds it: that one takes the packs of both.
    st.lab_of = {}
    if #st.labs > 0 then
      local is_lab, from_labs, from_elsewhere = {}, {}, {}
      for _, lab in ipairs(st.labs) do
        is_lab[lab.unit_number] = lab
      end
      for _, record in ipairs(st.movers) do
        local pickup, drop = record.pickup, record.drop
        if drop and is_lab[record.drop_unit] then
          if pickup and is_lab[record.pickup_unit] then
            from_labs[record.drop_unit] = from_labs[record.drop_unit] or {}
            table.insert(from_labs[record.drop_unit], record.pickup_unit)
          elseif pickup then
            from_elsewhere[record.drop_unit] = true
          end
        end
      end
      -- (each lab fed only by labs, to the first lab up its chain that is fed from elsewhere)
      local function head_of(unit, seen)
        if from_elsewhere[unit] then
          return unit
        end
        seen = seen or {}
        seen[unit] = true
        local feeders = from_labs[unit] or {}
        table.sort(feeders)
        for _, feeder in ipairs(feeders) do
          if not seen[feeder] then
            local head = head_of(feeder, seen)
            if head then
              return head
            end
          end
        end
        return nil
      end
      local speed_of, packs_of, members_of = {}, {}, {}
      for _, lab in ipairs(st.labs) do
        local head = head_of(lab.unit_number)
        if head then
          speed_of[head] = (speed_of[head] or 0) + flow_graph.lab_speed(lab)
          packs_of[head] = packs_of[head] or {}
          members_of[head] = members_of[head] or {}
          members_of[head][lab.unit_number] = true
          -- (what it holds says what the research takes; of its quality, as every item of the figures: a rare pack is not a normal one)
          local ok, contents = pcall(function() return lab.get_inventory(defines.inventory.lab_input).get_contents() end)
          for _, stack in ipairs(ok and contents or {}) do
            packs_of[head][item_key.of(stack.name, stack.quality)] = true
          end
        end
      end
      -- (the labs that research for their chains, with their speed, the packs they hold and the labs of the chain; the packs their inserters
      -- bring are added once what reaches belts and chests is known, see lab_machines)
      st.lab_heads = {}
      for _, lab in ipairs(st.labs) do
        if speed_of[lab.unit_number] then
          st.lab_heads[#st.lab_heads + 1] = { entity = lab, speed = speed_of[lab.unit_number], packs = packs_of[lab.unit_number],
            members = members_of[lab.unit_number] }
        end
      end
    end

    -- Mining drills: a machine with no ingredients. One cycle takes the mining time of a resource under the drill (the average over what is there,
    -- by tiles: measured, a drill on two ores gives them in the proportions of their tiles in its area) over the drill's mining speed, and makes the
    -- products of that resource, times the productivity (which includes the force's mining productivity). A resource that needs a fluid to be
    -- mined (uranium ore, sulfuric acid) takes a tenth of its fluid amount a cycle, as the game counts it (the extra ore of productivity takes
    -- none): an ingredient the drill's pipes bring, see the fluid networks. (Not counted, it mined with or without the acid, and its pipes were
    -- taken to give whatever any machine on them asked for.)
    st.drill_of = {}
    st.fluid_out = {} -- drill unit number -> the fluid it pumps (a pumpjack)
    st.fluid_in = {} -- drill unit number -> the fluids it needs to mine (a set: ores under one drill may need different ones)
    for _, drill in ipairs(st.drill_entities) do
      local radius = drill.prototype.mining_drill_radius or 0.5
      local counts, total, held = {}, 0, {}
      for _, resource in pairs(st.surface.find_entities_filtered({ type = "resource", area = { { drill.position.x - radius, drill.position.y - radius },
          { drill.position.x + radius, drill.position.y + radius } } })) do
        -- (not the hidden ground under the editing area's floor, see supply.FLOOR_ORE)
        if resource.name ~= "lb-floor-ore" then
          counts[resource.name] = (counts[resource.name] or 0) + 1
          held[resource.name] = (held[resource.name] or 0) + resource.amount
          total = total + 1
        end
      end
      local outputs, cycle, fluid, needs = {}, 0, false, {}
      for name, count in pairs(counts) do
        local mineable = prototypes.entity[name].mineable_properties
        local weight = count / total
        cycle = cycle + weight * (mineable.mining_time or 1)
        if mineable.required_fluid and (mineable.fluid_amount or 0) > 0 then
          needs[mineable.required_fluid] = (needs[mineable.required_fluid] or 0) + weight * mineable.fluid_amount / 10
          st.fluid_in[drill.unit_number] = st.fluid_in[drill.unit_number] or {}
          st.fluid_in[drill.unit_number][mineable.required_fluid] = true
        end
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
            st.fluid_out[drill.unit_number] = product.name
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
        local speed = (drill.prototype.mining_speed or 0.5) * (1 + (ok_speed and speed_bonus or 0))
        st.graph:machine(id, { inputs = needs, outputs = outputs, time = cycle, speed = speed })
        st.machine_of[drill.unit_number] = { id = id, entity = drill, recipe = "mining", burner = burner_of(drill),
          seconds = cycle / math.max(speed, 1e-9) }
        st.drill_of[drill.unit_number] = st.machine_of[drill.unit_number]
        local gives = {}
        for item in pairs(outputs) do
          if item ~= st.fluid_out[drill.unit_number] then gives[#gives + 1] = item end
        end
        st.stores[drill.unit_number] = { { id = id, takes = {}, gives = gives } }
      elseif total > 0 then
        st.note("fluids of " .. drill.name .. " at " .. drill.position.x .. "," .. drill.position.y .. " are not counted")
      end
    end

    st.stage("machines and drills")
    return true
  end
end

-- (the phases of flow_graph.builder) Fluids: the networks of pipes, what goes into each and what is taken from it.
local function fluid_phases(st)
  st.phases[#st.phases + 1] = function(budget)
    -- Fluid networks: the pipes that are joined are one network (the game numbers them), and in one a machine that takes a fluid draws on what the
    -- machines that make it, the pumps and the infinity pipes put in; what nobody takes backs up, so producers are held to what is used. In the
    -- graph a network of one fluid is a lane of its own: the sources first, then what is made, then what is taken, and a dead end.
    st.networks = {} -- segment id -> fluid -> { producers, consumers, source, unlimited, void, unknown }
    st.fluid_sources = {} -- a network fed by infinity pipes or pumps: { fluid, consumers, producers, cap }
    st.fluid_ends = {} -- where a drain takes a network's fluid away: { edge, fluid, pipes } (what arrives there is the figure shown, as at the end of a belt)
    st.void_pipes = {} -- network -> the drains (infinity pipes with no fluid chosen) in it, as { x, y }
    st.network = function(segment_id, fluid)
      st.networks[segment_id] = st.networks[segment_id] or {}
      st.networks[segment_id][fluid] = st.networks[segment_id][fluid] or { producers = {}, consumers = {}, source = 0, unlimited = false, void = false }
      return st.networks[segment_id][fluid]
    end
    -- The network a fluid storage of a building belongs to. A pipe, a tank or a pump has a segment of its own; the fluidbox of a machine is a
    -- buffer beside the pipes it touches, so it is in the network of the pipe it is joined to. Boxes with no segment joined to each other
    -- directly (machines side by side, a row of uranium drills fed by one pipe at its end, a chemical plant making acid right at a drill) pass
    -- their fluid on among them: all of them are one network, that of the first pipe found along them, or, joined to no pipe, a network of their
    -- own (see box_network). (Read as pairs, each drill of a row was a network of its own and all but the first had no acid; and a plant beside a
    -- row of drills was read as a pair with the first drill while the drills were one network: the plant and the drills showed nothing made.)
    st.box_networks = {} -- "unit_index" of a box with no segment -> the network found for all the boxes joined to it, walked once per reading
    st.box_network = function(entity, index)
      local start = entity.unit_number .. "_" .. index
      if st.box_networks[start] == nil then
        local queue, seen, members, head, lowest, found = { { entity = entity, index = index } }, { [start] = true }, {}, 1, start, nil
        while queue[head] and head <= 1000 do
          local box = queue[head]
          head = head + 1
          members[#members + 1] = box.entity.unit_number .. "_" .. box.index
          local ok_n, neighbours = pcall(function() return box.entity.get_fluid_box_neighbours(box.index) end)
          for _, neighbour in pairs(ok_n and neighbours or {}) do
            local other = neighbour.entity
            if other and other.valid and neighbour.index then
              local key = other.unit_number .. "_" .. neighbour.index
              if not seen[key] then
                seen[key] = true
                local ok_s, id = pcall(function() return other.get_fluid_segment_id(neighbour.index) end)
                if ok_s and id then
                  found = found or id
                elseif other.type ~= "pump" then
                  -- (a pump parts two networks: what is behind it is not this one, see the pumps below)
                  lowest = key < lowest and key or lowest
                  queue[#queue + 1] = { entity = other, index = neighbour.index }
                end
              end
            end
          end
        end
        local network = found or ("boxes:" .. lowest)
        for _, key in ipairs(members) do
          st.box_networks[key] = network
        end
        st.box_networks[start] = network
      end
      return st.box_networks[start]
    end
    st.segment_of = function(entity, index)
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
        -- (no pipe beside it: the network of the boxes joined to it, if any is)
        for _, neighbour in pairs(neighbours) do
          if neighbour.entity and neighbour.entity.valid and neighbour.index and neighbour.entity.type ~= "pump" then
            return st.box_network(entity, index)
          end
        end
      end
      return nil
    end
    st.fluid_machines = {}
    for _, entity in ipairs(st.machine_entities) do st.fluid_machines[#st.fluid_machines + 1] = entity end
    for _, entity in ipairs(st.drill_entities) do
      if st.fluid_out[entity.unit_number] or (st.fluid_in[entity.unit_number] and st.drill_of[entity.unit_number]) then
        st.fluid_machines[#st.fluid_machines + 1] = entity
      end
    end
    for _, entity in ipairs(st.generators) do
      if st.steam_users[entity.unit_number] then st.fluid_machines[#st.fluid_machines + 1] = entity end
    end
    for _, entity in ipairs(st.boilers) do
      if st.steam_out[entity.unit_number] then st.fluid_machines[#st.fluid_machines + 1] = entity end
    end
    for _, entity in ipairs(st.fluid_machines) do
      local made = st.machine_of[entity.unit_number]
      local ok_count, count = pcall(function() return entity.fluids_count end)
      for index = 1, made and ok_count and type(count) == "number" and count or 0 do
        local ok, box = pcall(function() return entity.get_fluid_box_prototype(index) end)
        local ok_filter, filter = pcall(function() return entity.get_fluid_filter(index) end)
        local kind = ok and box and (box.production_type or (type(box) == "table" and box[1] and box[1].production_type)) or nil
        local fluid = ok_filter and filter and filter.name or st.fluid_out[entity.unit_number]
          or (st.steam_users[entity.unit_number] and st.steam_users[entity.unit_number].fluid)
        if not fluid and st.steam_out[entity.unit_number] then
          fluid = kind == "output" and "steam" or "water"
        end
        -- (a drill over ores that need different fluids takes each: its box holds whichever the pipes bring)
        local fluids = { fluid }
        if not fluid and st.fluid_in[entity.unit_number] then
          for needed in pairs(st.fluid_in[entity.unit_number]) do fluids[#fluids + 1] = needed end
          table.sort(fluids)
        end
        local id = st.segment_of(entity, index)
        local machine = st.graph.machines[made.id]
        for _, fluid in ipairs(id and machine and fluids or {}) do
          -- (a drill's box the fluid it mines with passes through is "input-output"; one whose kind cannot be read takes, as an engine's does)
          if (kind == "input" or kind == "input-output"
              or ((st.steam_users[entity.unit_number] or st.fluid_in[entity.unit_number]) and kind == nil)) and machine.inputs[fluid] then
            table.insert(st.network(id, fluid).consumers, made.id)
            if st.steam_users[entity.unit_number] then
              st.network(id, fluid).generators = true
            end
          elseif kind == "output" and machine.outputs[fluid] then
            table.insert(st.network(id, fluid).producers, made.id)
            if st.steam_out[entity.unit_number] then
              st.network(id, fluid).void = true -- (the engines are not modelled: the steam is used)
            end
          end
        end
      end
    end
    st.voids = {} -- network -> true: an infinity pipe with no fluid chosen takes away whatever comes in (an output of the test setup)
    for _, entity in ipairs(st.fluid_entities) do
      local id = st.segment_of(entity, 1)
      if id then
        if supply.is_pipe(entity.name) then
          local fluid = supply.pipe_fluid(entity)
          if not fluid then
            st.voids[id] = true
            st.void_pipes[id] = st.void_pipes[id] or {}
            table.insert(st.void_pipes[id], { x = entity.position.x, y = entity.position.y })
          else
            local rate = supply.pipe_rate(entity)
            local info = st.network(id, fluid)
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
            local info = st.network(id, fluid)
            local rate = supply.pump_rate(entity)
            if rate > 0 then
              info.source = info.source + rate
            else
              info.unlimited = true
            end
          end
        elseif not st.fluid_out[entity.unit_number] and not (st.fluid_in[entity.unit_number] and st.drill_of[entity.unit_number]) then
          -- (a drill that mines with a fluid takes it as an ingredient, see the fluid machines above)
          st.note("fluids of " .. entity.name .. " at " .. entity.position.x .. "," .. entity.position.y .. " are not counted")
          -- (a failed read is no count: its error text would be the loop's limit)
          local ok_count, count = pcall(function() return entity.fluids_count end)
          for index = 1, ok_count and type(count) == "number" and count or 0 do
            local segment = st.segment_of(entity, index)
            if segment then
              for _, info in pairs(st.networks[segment] or {}) do info.unlimited = true end
              st.networks[segment] = st.networks[segment] or {}
              st.networks[segment]["*unknown"] = st.networks[segment]["*unknown"] or { producers = {}, consumers = {}, source = 0, unlimited = true, void = false }
            end
          end
        end
      end
    end
    for _, entity in ipairs(st.unknown_fluid) do
      st.note("fluids of " .. entity.name .. " at " .. entity.position.x .. "," .. entity.position.y .. " are not counted")
    end

    st.stage("fluids")
    return true
  end
end

-- (the pieces of item_phases, one after the other on the same state `st`)
local function item_names(st)
  -- Every item that can be on a belt or in a chest here.
  st.item_names = {}
  for _, entry in pairs(st.machine_of) do
    -- (a recycler is no machine of the graph itself: its recipes are, see the recyclers below)
    for item in pairs(st.graph.machines[entry.id] and st.graph.machines[entry.id].inputs or {}) do st.item_names[item] = true end
    for item in pairs(st.graph.machines[entry.id] and st.graph.machines[entry.id].outputs or {}) do st.item_names[item] = true end
  end
  for _, segment in ipairs(st.list) do
    if IS_SUPPLY[segment.entity.name] then
      local settings = supply.read(segment.entity)
      for _, side in ipairs({ settings.left, settings.right }) do
        for _, item in ipairs(side) do st.item_names[item.name] = true end
      end
    end
  end
  for _, chest in ipairs(st.chests) do
    if chest.type == "logistic-container" or chest.type == "cargo-landing-pad" then
      add_requested(chest, st.item_names)
    end
  end
  for _, chest in ipairs(st.chests) do
    for _, filter in pairs(endless_filters(chest)) do
      st.item_names[item_key.of(filter.name, filter.quality)] = true
    end
  end
  -- A chest that nothing takes from (no inserter, not a logistic chest) is where its items end up: it takes all that comes, as a drain does.
  st.has_exit = {}
  for _, record in ipairs(st.movers) do
    if record.pickup and record.pickup_chest then
      st.has_exit[record.pickup_unit] = true
    end
  end
end

local function item_reach(st)
  -- Which items can reach each chest (so that it is not given a pseudo-machine for every item there is): what its inserters can pick up,
  -- worked out by following belts back to the supplies and machines that put things on them, and chests into chests until nothing new turns up.
  st.outputs_of = function(machine_id)
    if st.recycler_gives[machine_id] then
      return st.recycler_gives[machine_id]
    end
    local result = {}
    for item in pairs(st.graph.machines[machine_id].outputs) do
      result[item] = true
    end
    return result
  end
  st.put_on = {} -- segment id -> items that machines' inserters put on it
  -- (what is put on any segment, counted up each time it grows: what items_upstream found holds while it stays the same, see there)
  st.put_on_version = st.put_on_version or 0
  -- Puts an item on a segment; true when it was not there yet.
  st.put_item = function(segment_id, item)
    local set = st.put_on[segment_id]
    if not set then
      set = {}
      st.put_on[segment_id] = set
    end
    if set[item] then
      return false
    end
    set[item] = true
    st.put_on_version = st.put_on_version + 1
    return true
  end
  for _, record in ipairs(st.movers) do
    local pickup, drop = record.pickup, record.drop
    if pickup and drop and st.machine_of[record.pickup_unit] and record.drop_belt then
      local spot = record.drop_position
      local segment = st.by_tile[tile_key(spot.x, spot.y)]
      if segment then
        for item in pairs(st.outputs_of(st.machine_of[record.pickup_unit].id)) do
          st.put_item(segment.id, item)
        end
      end
    end
  end
  -- What spoils on a lane (see flow_graph.spoil_points) is put on it too: the spoilage of a nutrient ring's spoiling place reaches the filter
  -- inserter that takes it off the ring, which is no inserter of the ring without it.
  for key, points in pairs(st.spoil_points or {}) do
    local segment_id = key:match("^([^:]+):%d+$") or key:match("^([^:]+):%d+:after$")
    if segment_id and st.segments[segment_id] then
      for _, point in ipairs(points) do
        local item = type(point) == "table" and point.item or point
        local result = item and flow_graph.spoil_result(item)
        if result then
          st.put_item(segment_id, result)
        end
      end
    end
  end
  -- Inserters from a belt to a belt put on the belt they drop on what they can pick up and their filters let through (a quality filter sends the
  -- legendary plates of an upcycling loop out and the rest back). Over and over, as what they pass on can come round to them again.
  local belt_pairs = nil -- (the inserters from a belt to a belt, found once: most designs have none)
  st.relay_belts = function()
    if not belt_pairs then
      belt_pairs = {}
      for _, record in ipairs(st.movers) do
        if record.pickup and record.drop and record.pickup_belt and record.drop_belt and not record.loader then
          local from = st.by_tile[tile_key(record.pickup_position.x, record.pickup_position.y)]
          local to = st.by_tile[tile_key(record.drop_position.x, record.drop_position.y)]
          if from and to then
            belt_pairs[#belt_pairs + 1] = { record = record, from = from, to = to }
          end
        end
      end
    end
    if #belt_pairs == 0 then
      return false
    end
    local grew_any = false
    for _ = 1, 8 do
      local grew_now = false
      for _, pair in ipairs(belt_pairs) do
        local record, list = pair.record, {}
        for item in pairs(st.items_upstream(pair.from)) do
          list[#list + 1] = item
        end
        table.sort(list)
        local allowed = inserter_filtered(record.entity, list, record)
        for _, item in ipairs(list) do
          if (not allowed or allowed[item]) and st.put_item(pair.to.id, item) then
            grew_now = true
          end
        end
      end
      grew_any = grew_any or grew_now
      if not grew_now then
        break
      end
    end
    return grew_any
  end
  -- The items that can reach a segment: what the supplies and inserters put on it and on every segment before it. It is asked for every
  -- inserter in each round of the belts, the chests, the recyclers and the labs, so what it found is kept for each segment until something new is
  -- put on any segment (st.put_item) or a new step of the reading begins (the world may have changed since). The set given back is shared: it is
  -- read, never changed.
  st.upstream_found = {} -- segment id -> { version, step, found }
  -- (what a supply puts on its lanes, by segment: read once a step, as the rest)
  st.supply_names = {} -- segment id -> { step, names }
  local function supply_names(segment)
    local known = st.supply_names[segment.id]
    if known and known.step == st.step_number then
      return known.names
    end
    local names = {}
    local settings = supply.read(segment.entity)
    for _, side in ipairs({ settings.left, settings.right }) do
      for _, item in ipairs(side) do names[#names + 1] = item.name end
    end
    st.supply_names[segment.id] = { step = st.step_number, names = names }
    return names
  end
  st.items_upstream = function(start)
    local kept = st.upstream_found[start.id]
    if kept and kept.version == st.put_on_version and kept.step == st.step_number then
      return kept.found
    end
    local found, seen, queue = {}, { [start.id] = true }, { start }
    while #queue > 0 do
      local segment = table.remove(queue)
      if segment.is_supply then
        for _, name in ipairs(supply_names(segment)) do found[name] = true end
      end
      for item in pairs(st.put_on[segment.id] or {}) do
        found[item] = true
      end
      -- (a splitter mixes what comes into its two halves: what is fed into the other half can come out of this one too, as the plates of an
      -- upcycling loop that come back into the half beside the supply's)
      for _, feeder in ipairs(segment.feeders) do
        if not seen[feeder.id] then
          seen[feeder.id] = true
          queue[#queue + 1] = feeder
        end
      end
      for _, side in ipairs(segment.sides) do
        local feeder = side.segment
        if not seen[feeder.id] then
          seen[feeder.id] = true
          queue[#queue + 1] = feeder
        end
      end
      local partner = segment.partner
      if partner and not seen[partner.id] then
        seen[partner.id] = true
        queue[#queue + 1] = partner
      end
    end
    st.upstream_found[start.id] = { version = st.put_on_version, step = st.step_number, found = found }
    return found
  end
end

local function recyclers(st)
  -- Recyclers: a recycler takes whatever its inserters bring that it can recycle, each item (of each quality) with a recipe of its own, one after the
  -- other as they come. So each item it can get is a machine of its own, and they share the recycler's time: a lane of its own carries its seconds
  -- of work (as many a second as its speed), which each recipe takes as one more ingredient (its seconds a craft), and what is not used is let go.
  -- How much of it is used is how busy the recycler is. (Given by a machine that works as much as its recipes ask, the time held them all at
  -- nothing in an upcycling loop: the recipes asked for time only once gears came, and the gears came only once the recycler took them.) What
  -- can reach it is found as for a chest, over and over, since what it gives can come back to it (an upcycling loop: the gears it does not keep
  -- go back to the recycler, the plates it gives back to the assembler).
  local function arriving_at(entity, seen)
    local found_here = {}
    seen[entity.unit_number] = true
    -- (the inserters into it, from the list by what they put into: going through every inserter for every recycler and chest, round after round,
    -- was most of the reading of an upcycling design)
    for _, record in ipairs(st.movers_into[entity.unit_number] or {}) do
      local pickup = record.pickup
      if pickup then
        local items = {}
        if record.pickup_belt then
          local spot = record.pickup_position
          local segment = st.by_tile[tile_key(spot.x, spot.y)]
          items = segment and st.items_upstream(segment) or {}
        elseif st.machine_of[record.pickup_unit] then
          items = st.outputs_of(st.machine_of[record.pickup_unit].id)
        elseif record.pickup_chest and not seen[record.pickup_unit] then
          -- (a chest: what its own inserters bring it)
          items = arriving_at(pickup, seen)
        end
        for item in pairs(items) do
          found_here[item] = true
        end
      end
    end
    return found_here
  end
  st.relay_belts()
  local grew, rounds_left = #st.recyclers > 0, 8
  while grew and rounds_left > 0 do
    grew, rounds_left = false, rounds_left - 1
    for _, entity in ipairs(st.recyclers) do
      local made = st.machine_of[entity.unit_number]
      for key in pairs(arriving_at(entity, {})) do
        if made.recycles[key] == nil and key ~= flow_graph.TIME then
          made.recycles[key] = false
          local name, quality = item_key.split(key)
          local recipe_name
          for category in pairs(entity.prototype.crafting_categories) do
            recipe_name = recipe_name or recipes_taking(category)[name]
          end
          local recipe = recipe_name and prototypes.recipe[recipe_name]
          if recipe and (recipe.energy or 0) > 0 then
            local inputs, outputs = recipe_flows(entity, recipe, quality)
            local per_craft = inputs[key] or 1
            inputs[flow_graph.TIME] = recipe.energy
            local sub = made.id .. "_" .. (#made.subs + 1)
            -- (what it makes is put down by a twin of it that follows it: as many crafts as it did when the graph was last solved, solved again
            -- until that holds still, see flow.follow. The plates of an upcycling loop go back to the machine that makes the gears the
            -- recycler takes, and solved in one with the loop closed, the settling lowered each machine of the loop for the others until all
            -- stood still)
            local follower = sub .. "_out"
            st.graph:machine(sub, { inputs = inputs, outputs = {}, time = recipe.energy, speed = entity.crafting_speed or 1 })
            st.graph:machine(follower, { inputs = {}, outputs = outputs, time = 1, speed = 0 })
            st.graph:follow(follower, sub)
            st.graph:one_at_a_time(sub, made.id)
            made.subs[#made.subs + 1] = { id = sub, follower = follower, item = key, recipe = recipe.name, per_craft = per_craft }
            made.recycles[key] = true
            local gives = {}
            for item in pairs(outputs) do
              gives[#gives + 1] = item
              st.recycler_gives[made.id][item] = true
              st.item_names[item] = true
            end
            table.sort(gives)
            local entries = st.stores[entity.unit_number]
            entries[#entries + 1] = { id = sub, takes = { key }, gives = {} }
            entries[#entries + 1] = { id = follower, takes = {}, gives = gives }
            grew = true
          end
        end
      end
    end
    if grew then
      -- (what the recyclers give is on the belts they put it on, or their inserters drop it on, for what comes after them)
      for _, entity in ipairs(st.recyclers) do
        local spot = place_spot(entity)
        local segment = spot and st.by_tile[tile_key(spot.x, spot.y)]
        if segment then
          for item in pairs(st.recycler_gives[st.machine_of[entity.unit_number].id]) do
            st.put_item(segment.id, item)
          end
        end
      end
      for _, record in ipairs(st.movers) do
        local pickup, drop = record.pickup, record.drop
        local made = pickup and st.machine_of[record.pickup_unit]
        if made and made.recycler and drop and record.drop_belt then
          local spot = record.drop_position
          local segment = st.by_tile[tile_key(spot.x, spot.y)]
          if segment then
            for item in pairs(st.recycler_gives[made.id]) do
              st.put_item(segment.id, item)
            end
          end
        end
      end
      st.relay_belts()
    end
  end
  for _, entity in ipairs(st.recyclers) do
    local made = st.machine_of[entity.unit_number]
    if #made.subs > 0 then
      local at = { x = entity.position.x, y = entity.position.y }
      local between = st.edge(st.new_id("clock"), 1e6)
      st.graph:source(st.new_id("clock_time"), { out = between, items = { [flow_graph.TIME] = made.speed } })
      for _, sub in ipairs(made.subs) do
        local after = st.edge(st.new_id("clock"), 1e6)
        st.graph:tap(st.new_id("clock_tap"), { from = between, to = after, machine = sub.id, rate = 1e6, group = st.new_id("clock"), at = at })
        between = after
      end
      st.graph:sink(st.new_id("clock_end"), { from = between, drain = true, hand = true })
    end
  end
end

local function burner_fuel(st)
  -- A burner machine uses fuel while it works: its power times the time of a craft, over the energy of the fuel it burns. Where an inserter brings
  -- it items that can burn (the best of them), they become one more ingredient, so a lane that runs out of fuel starves the machine. A machine
  -- that no belt or chest brings fuel to is taken to be fuelled by hand.
  st.fuelled = {} -- unit number -> true
  st.assign_fuel = function(entity, entry, available)
    local made = st.machine_of[entity.unit_number]
    if not (made and made.burner) or st.fuelled[entity.unit_number] then
      return
    end
    local best, best_value
    for item in pairs(available) do
      local prototype = prototypes.item[item_key.name(item)]
      if prototype and (prototype.fuel_value or 0) > 0 then
        for _, category in ipairs(type(prototype.fuel_categories) == "table" and prototype.fuel_categories or {}) do
          if made.burner.categories[category] and (not best_value or prototype.fuel_value > best_value) then
            best, best_value = item, prototype.fuel_value
          end
        end
      end
    end
    if best then
      st.fuelled[entity.unit_number] = true
      local machine = st.graph.machines[made.id]
      local burnt = made.burner.power * made.seconds / (best_value * made.burner.effectivity)
      machine.inputs[best] = (machine.inputs[best] or 0) + burnt
      -- (what of that is burnt, not crafted with: a craft is not as spoiled as its fuel, see core/freshness.lua)
      machine.burns = machine.burns or {}
      machine.burns[best] = (machine.burns[best] or 0) + burnt
      -- (a fuel that leaves something behind when it burns, such as ash: one for each item burnt, and it has to be taken out like a product)
      local leaves = prototypes.item[item_key.name(best)].burnt_result
      -- (however long it can keep what it leaves, a reactor 50 depleted cells: the figures are of the long run, where it stops when they are not
      -- taken out)
      if leaves then
        machine.outputs[leaves.name] = (machine.outputs[leaves.name] or 0) + burnt
      end
      entry.takes[#entry.takes + 1] = best
    end
  end
  st.chest_items = {}
  for _, chest in ipairs(st.chests) do
    st.chest_items[chest.unit_number] = {}
    for _, filter in pairs(endless_filters(chest)) do
      st.chest_items[chest.unit_number][item_key.of(filter.name, filter.quality)] = true
    end
    if chest.type == "logistic-container" or chest.type == "cargo-landing-pad" then
      add_requested(chest, st.chest_items[chest.unit_number])
    end
  end
  -- (what a recycler puts into a chest in front of it)
  for _, entity in ipairs(st.recyclers) do
    local spot = place_spot(entity)
    if spot and not st.by_tile[tile_key(spot.x, spot.y)] then
      for _, found_here in pairs(entities_at(st.surface, spot.x, spot.y, 0.05)) do
        if found_here.unit_number and st.chest_items[found_here.unit_number] then
          for item in pairs(st.recycler_gives[st.machine_of[entity.unit_number].id]) do
            st.chest_items[found_here.unit_number][item] = true
          end
        end
      end
    end
  end
  -- What the inserters carry into the chests, chest to chest as far as it goes: each inserter into a chest once, and again only when the chest
  -- it takes from got something new (rounds over every inserter, as many as there were chests, were a stall in a large design).
  local from_chest, work, head = {}, {}, 1
  for _, record in ipairs(st.movers) do
    if record.pickup and record.drop and st.chest_items[record.drop_unit] then
      work[#work + 1] = record
      if record.pickup_unit and st.chest_items[record.pickup_unit] then
        from_chest[record.pickup_unit] = from_chest[record.pickup_unit] or {}
        table.insert(from_chest[record.pickup_unit], record)
      end
    end
  end
  while work[head] do
    local record = work[head]
    head = head + 1
    local into, grew = st.chest_items[record.drop_unit], false
    for item in pairs(items_picked_up(st, record)) do
      if not into[item] then
        into[item] = true
        grew = true
      end
    end
    if grew then
      for _, next_record in ipairs(from_chest[record.drop_unit] or {}) do
        work[#work + 1] = next_record
      end
    end
  end
end

-- The labs, now that what reaches the belts and the chests is known: the packs a lab takes are those it holds and those its inserters (and those of
-- the labs of its chain) pick up, from a belt, a machine or a chest. Each is a machine of the graph from here (see the labs in the machines). (Only
-- from belts, a lab that an assembler of science packs fed through an inserter was no machine at all, and the assembler showed its output blocked.)
local function lab_machines(st)
  for _, head in ipairs(st.lab_heads or {}) do
    local lab, unit = head.entity, head.entity.unit_number
    local ok_inputs, accepted = pcall(function() return lab.prototype.lab_inputs end)
    local takes_pack = {}
    for _, pack in ipairs(ok_inputs and accepted or {}) do
      takes_pack[pack] = true
    end
    -- (only what moves into the labs of the chain: going over every inserter for each lab was a stall in a large design)
    for member in pairs(head.members) do
      for _, record in ipairs(st.movers_into[member] or {}) do
        if record.pickup then
          for item in pairs(items_picked_up(st, record)) do
            if takes_pack[item_key.name(item)] then
              head.packs[item] = true
            end
          end
        end
      end
    end
    if next(head.packs) then
      local inputs, takes = {}, {}
      for pack in pairs(head.packs) do
        inputs[pack] = 1
        takes[#takes + 1] = pack
      end
      table.sort(takes)
      local id = "l" .. unit
      local seconds = flow_graph.lab_unit_seconds()
      st.graph:machine(id, { inputs = inputs, outputs = {}, time = seconds, speed = head.speed })
      st.machine_of[unit] = { id = id, entity = lab, recipe = "research", seconds = seconds / math.max(head.speed, 1e-9), lab = true }
      st.stores[unit] = { { id = id, takes = takes, gives = {} } }
      st.lab_of[unit] = st.machine_of[unit]
    end
  end
end

local function robot_chests(st)
  -- Robots between the chests of the design: what its requester (and buffer) chests ask for, and what can reach its provider chests. A
  -- provider chest whose item a requester of the design asks for hands it on to that requester; one whose item nothing here asks for is a chest
  -- like any other (it fills up, or what takes from it takes it); a requester whose item no provider here holds gets it from outside.
  st.asked_here, st.held_here = {}, {}
  for _, chest in ipairs(st.chests) do
    if chest.type == "logistic-container" then
      local _, mode = pcall(function()
        return chest.prototype.logistic_mode
      end)
      if mode == "requester" or mode == "buffer" then
        add_requested(chest, st.asked_here)
      elseif mode == "passive-provider" or mode == "active-provider" then
        for item in pairs(st.chest_items[chest.unit_number] or {}) do
          st.held_here[item] = true
        end
      end
    end
  end
  for _, chest in ipairs(st.chests) do
    local filters = {}
    for _, filter in pairs(endless_filters(chest)) do
      filters[item_key.of(filter.name, filter.quality)] = filter
    end
    -- A requester (or buffer) chest has what it asks for from outside, as many robots as it takes, unless a provider chest of the design holds
    -- it: then it gets what that provider is given (see the robots phase). A provider chest hands on to the requesters of the design what they
    -- ask for; what nothing here asks for stays in it, as in any chest. A storage chest takes all it is given.
    local mode
    if chest.type == "logistic-container" then
      pcall(function()
        mode = chest.prototype.logistic_mode
      end)
    end
    local asks = {}
    if mode == "requester" or mode == "buffer" or chest.type == "cargo-landing-pad" then
      add_requested(chest, asks)
    end
    local provider = mode == "passive-provider" or mode == "active-provider"
    local provides = mode == "storage" or chest.type == "cargo-landing-pad"
    local entries = {}
    for item in pairs(st.chest_items[chest.unit_number]) do
      local id = "c" .. chest.unit_number .. "_" .. item
      local filter = filters[item]
      local makes = filter and (filter.mode == "exactly" or filter.mode == "at-least") and (filter.count or 0) > 0
      makes = makes or (asks[item] and not st.held_here[item]) or false
      local voids = filter and (filter.mode == "at-most" or (filter.mode == "exactly" and (filter.count or 0) == 0))
      voids = voids or provides or ((not provider or not st.asked_here[item]) and not st.has_exit[chest.unit_number]
        and (chest.type ~= "logistic-container" or provider))
      st.graph:machine(id, { inputs = (not makes) and { [item] = 1 } or {}, outputs = (not voids) and { [item] = 1 } or {}, time = 1e-3, store = true })
      -- (what of an item that hatches stands in it when it is full, see flow_graph.spoil_points: all its slots but the one its inserters fill
      -- and empty)
      local life = not makes and not voids and flow_graph.spoil_seconds(item)
      local result, hatches = nil, false
      if life then
        result, hatches = flow_graph.spoil_result(item)
      end
      if life and hatches and not result then
        pcall(function()
          local inventory = chest.get_inventory(defines.inventory.chest)
          local slots = math.min(#inventory, inventory.get_bar() - 1)
          local stack = prototypes.item[item_key.split(item)].stack_size
          if slots > 1 then
            st.chest_hold = st.chest_hold or {}
            st.chest_hold[id] = { items = (slots - 1) * stack, x = chest.position.x, y = chest.position.y }
          end
        end)
      end
      entries[#entries + 1] = { id = id, takes = (not makes) and { item } or {}, gives = (not voids) and { item } or {} }
    end
    st.stores[chest.unit_number] = entries
  end
end

local function silo_cargo(st)
  -- A rocket silo's cargo: what its inserters bring that is not an ingredient of its rocket parts. For each item a loading takes a whole rocket
  -- (its parts, which the silo hands over) and as many of the item as a rocket lifts (by weight: 1000 kg in Space Age), so a rocket of mixed cargo
  -- is shared by weight. Cargo that does not come fast enough holds the finished rockets, and the silo stops building, as it does in the game.
  local lift
  pcall(function()
    lift = prototypes.utility_constants.default_rocket_lift_weight
  end)
  -- (should the game not tell it: what a rocket of Space Age lifts, in grams)
  lift = lift or 1000000
  for unit_number, made in pairs(st.machine_of) do
    if made.rocket_parts and made.entity.valid then
      local silo = made.entity
      local ingredients = {}
      for item in pairs(st.graph.machines[made.id].inputs) do
        ingredients[item] = true
      end
      local cargo = {}
      -- (what the inserters into the silo move of each item a second: cargo goes in only while a rocket stands on the pad, see below)
      local loading = {}
      for _, record in ipairs(st.movers_into[silo.unit_number] or {}) do
        if record.pickup then
          local arriving = items_picked_up(st, record)
          local moves = false
          for item in pairs(arriving) do
            if not ingredients[item] and prototypes.item[item_key.name(item)] then
              cargo[item] = true
              moves = true
            end
          end
          if moves then
            note_pickup_stack(st, record)
            local rate = record.rate or flow_graph.inserter_rate(record.entity, record)
            for item in pairs(arriving) do
              if cargo[item] then
                loading[item] = (loading[item] or 0) + rate
              end
            end
          end
        end
      end
      local items = {}
      for item in pairs(cargo) do
        items[#items + 1] = item
      end
      table.sort(items)
      if #items > 0 then
        -- (the silo gives out its parts, to be loaded into rockets with the cargo)
        st.graph.machines[made.id].outputs["rocket-part"] = made.parts_per_craft or 1
        made.cargo = {}
        local start = st.edge(st.new_id("rocket"), 1e6)
        st.graph:source(st.new_id("rocket_empty"), { out = start, items = {} })
        local between = st.edge(st.new_id("rocket"), 1e6)
        st.graph:drop(st.new_id("rocket_drop"), { from = start, to = between, machine = made.id, rate = 1e6, group = st.new_id("silo"),
          only = { ["rocket-part"] = true }, at = { x = silo.position.x, y = silo.position.y } })
        for _, item in ipairs(items) do
          local weight = prototypes.item[item_key.name(item)].weight
          local per_rocket = (weight and weight > 0) and math.max(1, math.floor(lift / weight + 1e-9)) or prototypes.item[item_key.name(item)].stack_size
          local id = "r" .. unit_number .. "_" .. item
          -- Cargo goes in only while a rocket stands on the pad: from the start of a launch until the next rocket stands there (about 27
          -- seconds, measured: the launch, the doors, the rising) nothing is loaded, and a rocket waits until it is full. So a rocket at
          -- most every 27 seconds and the time its inserters take to fill it; loaded the whole time, 2000 iron sticks were shown going up
          -- at 0.9 rockets a minute where the game sent 0.6.
          local load_rate = loading[item] or 0
          local speed = 1000
          if load_rate > 0 then
            speed = 1e-3 / math.max(SILO_CYCLE_SECONDS, PAD_AWAY_SECONDS + per_rocket / load_rate)
          end
          st.graph:machine(id, { inputs = { ["rocket-part"] = made.rocket_parts, [item] = per_rocket }, outputs = {}, time = 1e-3, speed = speed })
          made.cargo[#made.cargo + 1] = { id = id, item = item, per_rocket = per_rocket }
          local entries = st.stores[unit_number]
          entries[#entries + 1] = { id = id, takes = { item }, gives = {} }
          local after = st.edge(st.new_id("rocket"), 1e6)
          st.graph:tap(st.new_id("rocket_tap"), { from = between, to = after, machine = id, rate = 1e6, group = st.new_id("silo"),
            at = { x = silo.position.x, y = silo.position.y } })
          between = after
        end
        st.graph:sink(st.new_id("rocket_end"), { from = between, drain = false, hand = true })
      end
    end
  end
end

-- (the phases of flow_graph.builder) What items can be where: on each belt, in each chest; recyclers, fuel, the rocket silo.
local function item_phases(st)
  st.phases[#st.phases + 1] = function(budget)
    item_names(st)
    item_reach(st)
    recyclers(st)
    burner_fuel(st)
    -- (after the fuel: what can reach each chest is worked out there, and a lab takes from chests too)
    lab_machines(st)
    robot_chests(st)
    silo_cargo(st)
    st.stage("chests and fuel")
    return true
  end
end

-- (what an inserter, as read once (see inserter_record), puts on a lane of a belt from the machine or chest `entry`)
-- (how many items a slot an inserter puts on a belt: a stack inserter as many as its prototype and the research allow, any other one)
local function belt_stack_of(entity)
  local stack = 1
  pcall(function()
    local most = entity.prototype.inserter_max_belt_stack_size or 1
    if most > 1 then
      stack = math.min(most, 1 + (entity.force.belt_stack_size_bonus or 0))
    end
  end)
  return stack > 1 and stack or nil
end

local function belt_drop(st, inserter, entry, rate, lane, group)
  return { machine = entry.id, rate = rate, lane = lane, group = group, only = st.filtered(inserter, entry.gives),
    at = { x = inserter.position.x, y = inserter.position.y }, inserter = inserter.name, hand = arm_hand(inserter.entity),
    stack = inserter.entity and inserter.entity.valid and inserter.entity.type == "inserter" and belt_stack_of(inserter.entity) or nil }
end

-- (a hand of its own from one machine or chest to another: an empty lane with room for `rate` that `drop` (a drop's spec, without its lanes)
-- puts items on and `tap` takes off)
local function hand_between(st, rate, drop, tap)
  local start, between, rest = st.edge(st.new_id("hand"), rate), st.edge(st.new_id("hand"), rate), st.edge(st.new_id("hand"), rate)
  st.graph:source(st.new_id("hand_empty"), { out = start, items = {} })
  drop.from, drop.to = start, between
  st.graph:drop(st.new_id("hand_drop"), drop)
  tap.from, tap.to = between, rest
  st.graph:tap(st.new_id("hand_tap"), tap)
  st.graph:sink(st.new_id("hand_end"), { from = rest, drain = false, hand = true })
end

-- (the phases of flow_graph.builder) Inserters: between belts, machines and chests.
local function inserter_phases(st)
  st.phases[#st.phases + 1] = function(budget)
    -- Inserters: between belts, machines and chests. From a belt it taps; onto a belt it drops, on the lane far from it; between two stores
    -- it moves what the one makes and the other takes over a lane of its own that has room for just that.
    -- (an inserter in line with the belt, behind it or in front of it, puts what it drops on the right lane: measured, both ways)
    st.lane_far_from = function(inserter, segment, dropping)
      local forward = vector(segment.direction)
      local left = { forward[2], -forward[1] }
      -- (an inserter drops on the lane its drop spot is over: the far one for the game's own inserters, the near one, or either, with Bob's
      -- Adjustable Inserters; on the belt's middle, the far one)
      local spot = dropping and inserter.drop_position
      if spot then
        local side = (spot.x - segment.x) * left[1] + (spot.y - segment.y) * left[2]
        if math.abs(side) > 0.01 then
          return side > 0 and 1 or 2
        end
      end
      local on_left = (inserter.position.x - segment.x) * left[1] + (inserter.position.y - segment.y) * left[2]
      if dropping and math.abs(on_left) <= 0.01 then
        return 2
      end
      return on_left > 0.01 and 2 or 1
    end
    -- (of an inserter as read once, see inserter_record: its filters are kept there)
    st.filtered = function(record, candidates)
      return inserter_filtered(record.entity, candidates, record)
    end
    -- (whether the filter lets anything of these through)
    st.passes = function(inserter, candidates)
      local only = st.filtered(inserter, candidates)
      return only == nil or next(only) ~= nil
    end
    -- (an inserter that reaches a loader where it has no belt tile: a 2x1 loader's tile at its chest is none, see add_loader. Before loaders
    -- were belts such an inserter was noted as not counted; with no segment there it was left out without a word)
    st.missed_loader = function(inserter, pickup, drop)
      if LOADERS[pickup.type] or LOADERS[drop.type] then
        st.note("an inserter at " .. inserter.position.x .. "," .. inserter.position.y .. " between " .. pickup.name .. " and " .. drop.name
          .. " is not counted")
      end
    end
    return true
  end
  st.phases[#st.phases + 1] = function(budget)
    local spent = 0
    while st.cursor <= #st.movers do
      -- (an inserter as read once, see inserter_record: it has the fields of the inserter read here; or a loader)
      local inserter = st.movers[st.cursor]
      st.cursor = st.cursor + 1
      spent = spent + 1
      local pickup, drop = inserter.pickup, inserter.drop
      if pickup and drop then
        note_pickup_stack(st, inserter)
        local rate = inserter.rate or flow_graph.inserter_rate(inserter.entity, inserter)
        local group = "i" .. inserter.unit_number
        local from_store, to_store = st.stores[inserter.pickup_unit], st.stores[inserter.drop_unit]
        if inserter.pickup_belt then
          -- (any inserter taking from a belt, into whatever: see emptied_by_inserters)
          local spot = inserter.pickup_position
          local picked = st.by_tile[tile_key(spot.x, spot.y)]
          if picked then
            picked.picked_from = true
          end
        end
        if inserter.pickup_belt and to_store then
          local spot = inserter.pickup_position
          local segment = st.by_tile[tile_key(spot.x, spot.y)]
          -- (an inserter at a splitter takes from the belt of the half next to it, after the split: measured)
          if segment then
            local arriving_items = st.items_upstream(segment)
            for _, entry in ipairs(to_store) do
              st.assign_fuel(drop, entry, arriving_items)
              local only = #entry.takes > 0 and st.filtered(inserter, entry.takes)
              -- (a filter that lets none of what the machine or chest takes through: no tap)
              if #entry.takes > 0 and (only == nil or next(only) ~= nil) then
                -- (a loader takes from both lanes alike: no near one)
                segment.taps[#segment.taps + 1] = { machine = entry.id, rate = rate, group = group,
                  near_lane = not inserter.loader and (3 - st.lane_far_from(inserter, segment)) or nil,
                  mix = flow_graph.lane_mix(inserter.entity, inserter),
                  only = only, at = { x = inserter.position.x, y = inserter.position.y }, inserter = inserter.name,
                  hand = arm_hand(inserter.entity), curve = inserter.curve,
                  blind = not inserter.loader and flow_graph.curve_blind_lane(inserter.entity, inserter.pickup) or nil }
                local tap = segment.taps[#segment.taps]
                -- (a lane-filter loader takes from each lane only what its lane's filter names: see loader_lane_filters)
                if inserter.lane_filters then
                  tap.lane_only = { narrowed(only, lane_allows(inserter.lane_filters, 1, entry.takes)),
                    narrowed(only, lane_allows(inserter.lane_filters, 2, entry.takes)) }
                end
                if tap.blind then
                  -- (what it would take from that belt: for the reason, see the report)
                  tap.blind_items = {}
                  for _, item in ipairs(entry.takes) do
                    if arriving_items[item] and (not only or only[item]) then
                      tap.blind_items[#tap.blind_items + 1] = item
                    end
                  end
                  table.sort(tap.blind_items)
                end
              end
            end
          else
            st.missed_loader(inserter, pickup, drop)
          end
        elseif from_store and inserter.drop_belt then
          local spot = inserter.drop_position
          local segment = st.by_tile[tile_key(spot.x, spot.y)]
          if segment and inserter.loader then
            -- (a loader fills both lanes of its belt, each as fast as the lane moves)
            for _, entry in ipairs(from_store) do
              if #entry.gives > 0 and st.passes(inserter, entry.gives) then
                for lane = 1, 2 do
                  local drop = belt_drop(st, inserter, entry, inserter.lane_rate, lane, group .. "_" .. lane)
                  -- (a lane-filter loader puts on each lane only what its lane's filter names: see loader_lane_filters)
                  if inserter.lane_filters then
                    drop.only = narrowed(drop.only, lane_allows(inserter.lane_filters, lane, entry.gives))
                  end
                  if not drop.only or next(drop.only) ~= nil then
                    segment.drops[#segment.drops + 1] = drop
                  end
                end
              end
            end
          elseif segment and is_drain(segment) then
            -- (what an inserter puts straight on a drain is taken away)
            for _, entry in ipairs(from_store) do
              if #entry.gives > 0 and st.passes(inserter, entry.gives) then
                segment.drops[#segment.drops + 1] = belt_drop(st, inserter, entry, rate, 1, group)
              end
            end
          elseif segment and IS_SUPPLY[segment.entity.name] and not segment.splitter then
            st.note("an inserter at a supply at " .. spot.x .. "," .. spot.y .. " is not counted")
          elseif segment then
            -- (on a splitter too: what an inserter puts on one joins the lane going through it, before the split)
            for _, entry in ipairs(from_store) do
              if #entry.gives > 0 and st.passes(inserter, entry.gives) then
                segment.drops[#segment.drops + 1] = belt_drop(st, inserter, entry, rate, st.lane_far_from(inserter, segment, true), group)
              end
            end
          else
            st.missed_loader(inserter, pickup, drop)
          end
        elseif inserter.pickup_belt and inserter.drop_belt then
          -- From a belt to a belt: on each lane it reaches, what its filter lets through goes into its hand as far as there is room there (a
          -- splitter whose filtered side may overflow: what it does not pick up goes on along the belt); the two lanes share its rate, the near one
          -- first; and its hand is put on the lane it drops on where there is room (a side-load). On a drain it is taken away.
          local from = st.by_tile[tile_key(inserter.pickup_position.x, inserter.pickup_position.y)]
          local to = st.by_tile[tile_key(inserter.drop_position.x, inserter.drop_position.y)]
          local to_drain = to and is_drain(to)
          if not (from and to) or IS_SUPPLY[from.entity.name] or from.splitter or to.splitter or (IS_SUPPLY[to.entity.name] and not to_drain) then
            st.note("an inserter at " .. inserter.position.x .. "," .. inserter.position.y .. " between two belts is not counted here")
          else
            local list = {}
            for item in pairs(st.items_upstream(from)) do
              list[#list + 1] = item
            end
            table.sort(list)
            local allowed = st.filtered(inserter, list)
            local carries = {}
            for _, item in ipairs(list) do
              if not allowed or allowed[item] then
                carries[item] = true
              end
            end
            if next(carries) then
              local key = "b" .. inserter.unit_number
              local near = 3 - st.lane_far_from(inserter, from)
              local hand = st.edge("hand_" .. key, rate)
              local lanes_in = { st.edge("hand_" .. key .. "_1", rate), st.edge("hand_" .. key .. "_2", rate) }
              st.graph:join(st.new_id("hand_join"), { a = lanes_in[near], b = lanes_in[3 - near], to = hand, priority = 1 })
              from.picks = from.picks or {}
              from.picks[#from.picks + 1] = { lanes = lanes_in, items = carries, at = { x = inserter.position.x, y = inserter.position.y } }
              if to_drain then
                st.graph:sink(st.new_id("hand_drained"), { from = hand, drain = true })
              else
                to.puts = to.puts or {}
                to.puts[#to.puts + 1] = { hand = hand, lane = st.lane_far_from(inserter, to, true) }
              end
            end
          end
        elseif from_store and to_store then
          local brought = {}
          for _, from in ipairs(from_store) do
            for _, item in ipairs(from.gives) do brought[item] = true end
          end
          for _, to in ipairs(to_store) do
            st.assign_fuel(drop, to, brought)
          end
          for _, from in ipairs(from_store) do
            for _, to in ipairs(to_store) do
              local shared, only = false, {}
              local allowed = st.filtered(inserter, from.gives)
              for _, item in ipairs(from.gives) do
                for _, wanted in ipairs(to.takes) do
                  if item == wanted and (not allowed or allowed[item]) then
                    shared, only[item] = true, true
                  end
                end
              end
              if shared then
                local at = { x = inserter.position.x, y = inserter.position.y }
                hand_between(st, rate, { machine = from.id, rate = rate, group = group, only = only, at = at, inserter = inserter.name },
                  { machine = to.id, rate = rate, group = group, at = at, inserter = inserter.name })
              end
            end
          end
        else
          st.note((inserter.loader and "a loader at " or "an inserter at ") .. inserter.position.x .. "," .. inserter.position.y .. " between "
            .. pickup.name .. " and " .. drop.name .. " is not counted")
        end
      end
      if spent >= budget then
        return false
      end
    end
    st.cursor = 1
    st.stage("inserters")
    return true
  end
end

-- (the phases of flow_graph.builder) Drills: what they mine and where they put it.
local function drill_phases(st)
  st.phases[#st.phases + 1] = function(budget)
    -- A drill puts what it mines where it drops: on a belt, on the lane its drop point is on (the right one when it is in the middle: measured),
    -- or straight into a machine or a chest.
    for _, drill in ipairs(st.drill_entities) do
      local entry = st.drill_of[drill.unit_number]
      local drop = entry and drill.drop_target
      if entry and not drop then
        -- (the game keeps the drop target from when the drill was built: look at what is on the drop point now)
        local spot = drill.drop_position
        for _, found in pairs(entities_at(st.surface, spot.x, spot.y, 0.05)) do
          if found ~= drill and found.type ~= "resource" and (is_belt_like(found) or st.stores[found.unit_number]) then
            drop = found
            break
          end
        end
      end
      if entry and not drop then
        st.note("a drill at " .. drill.position.x .. "," .. drill.position.y .. " drops on nothing the model knows (" .. drill.drop_position.x .. "," .. drill.drop_position.y .. ")")
      end
      if drop then
        local spot = drill.drop_position
        if is_belt_like(drop) then
          local segment = st.by_tile[tile_key(spot.x, spot.y)]
          if segment and not IS_SUPPLY[segment.entity.name] then
            segment.drops[#segment.drops + 1] = { machine = entry.id, lane = lane_under(segment, spot) }
          elseif segment then
            st.note("a drill at " .. drill.position.x .. "," .. drill.position.y .. " drops on a supply, which is not counted")
          elseif LOADERS[drop.type] then
            -- (a 2x1 loader's tile at its chest is no belt tile, see add_loader)
            st.note("a drill at " .. drill.position.x .. "," .. drill.position.y .. " drops on " .. drop.name .. ", which is not counted")
          end
        elseif st.stores[drop.unit_number] then
          for _, to in ipairs(st.stores[drop.unit_number]) do
            local only, shared = {}, false
            for _, item in ipairs(st.stores[drill.unit_number][1].gives) do
              for _, wanted in ipairs(to.takes) do
                if item == wanted then
                  shared, only[item] = true, true
                end
              end
            end
            if shared then
              hand_between(st, 1e6, { machine = entry.id, only = only }, { machine = to.id })
            end
          end
        end
      end
    end

    -- Recyclers put what they make in front of them, as a drill does: on a belt, or into a chest or a machine (what an inserter takes out of one is
    -- counted with the inserters).
    for _, entity in ipairs(st.recyclers) do
      local made = st.machine_of[entity.unit_number]
      local spot = place_spot(entity)
      if spot and #made.subs > 0 then
        local segment = st.by_tile[tile_key(spot.x, spot.y)]
        if segment and not IS_SUPPLY[segment.entity.name] then
          local lane = lane_under(segment, spot)
          for _, sub in ipairs(made.subs) do
            segment.drops[#segment.drops + 1] = { machine = sub.follower, lane = lane }
          end
        elseif not segment then
          for _, found_here in pairs(entities_at(st.surface, spot.x, spot.y, 0.05)) do
            if found_here ~= entity and found_here.unit_number and st.stores[found_here.unit_number] then
              for _, sub in ipairs(made.subs) do
                local gives = st.graph.machines[sub.follower].outputs
                for _, to in ipairs(st.stores[found_here.unit_number]) do
                  local only, shared = {}, false
                  for _, wanted in ipairs(to.takes) do
                    if gives[wanted] then
                      shared, only[wanted] = true, true
                    end
                  end
                  if shared then
                    hand_between(st, 1e6, { machine = sub.follower, only = only }, { machine = to.id })
                  end
                end
              end
              break
            end
          end
        end
      end
    end

    -- Pumps between pipes: a pump takes what the machines of the pipes before it leave over, up to its speed, and gives it to the pipes after
    -- it. That is how a pump switched on by the level of the pipes or tank before it works (the usual way to give the machines there the first
    -- share: lubricant before cracking, cracking before the light oil goes on), and near enough how a pump without a condition does where the
    -- fluid suffices. Each pump is a lane of its speed from the end of the one network's line to the start of the other's.
    local pumped_out, pumped_in = {}, {} -- network -> fluid -> lanes
    for _, pump in ipairs(st.pumps) do
      local from, to
      local ok, connections = pcall(function() return pump.get_fluid_box_pipe_connections(1) end)
      for _, connection in ipairs(ok and connections or {}) do
        local target = connection.target
        if target and target.valid and connection.target_fluidbox_index then
          local segment = st.segment_of(target, connection.target_fluidbox_index)
          if connection.flow_direction == "input" then
            from = from or segment
          elseif connection.flow_direction == "output" then
            to = to or segment
          end
        end
      end
      if from and to and from ~= to then
        -- (a pump of a better quality moves more: the speed is the prototype's at the pump's quality, a tick)
        local ok_speed, speed = pcall(function() return pump.prototype.get_pumping_speed(pump.quality) end)
        local rate = (ok_speed and type(speed) == "number" and speed or 20) * 60
        -- (the fluids the pipes after it take, and those the pipes before it hold: the pump moves whatever is there)
        local fluids = {}
        for fluid in pairs(st.networks[to] or {}) do
          if fluid ~= "*unknown" then fluids[fluid] = true end
        end
        for fluid in pairs(st.networks[from] or {}) do
          if fluid ~= "*unknown" and (st.networks[to] or {})[fluid] == nil then fluids[fluid] = true end
        end
        local names = {}
        for fluid in pairs(fluids) do names[#names + 1] = fluid end
        table.sort(names)
        for _, fluid in ipairs(names) do
          st.network(from, fluid)
          st.network(to, fluid)
          local lane = st.edge(st.new_id("pump"), rate)
          pumped_out[from] = pumped_out[from] or {}
          pumped_out[from][fluid] = pumped_out[from][fluid] or {}
          table.insert(pumped_out[from][fluid], lane)
          pumped_in[to] = pumped_in[to] or {}
          pumped_in[to][fluid] = pumped_in[to][fluid] or {}
          table.insert(pumped_in[to][fluid], lane)
        end
      end
    end
    -- (the names of the machines' ingredients and products that are fluids: no inserter carries them, see core/flow_cause.lua)
    st.graph.fluids = {}
    for _, machine in pairs(st.graph.machines) do
      for _, side in ipairs({ machine.inputs or {}, machine.outputs or {} }) do
        for name in pairs(side) do
          if prototypes.fluid[name] then
            st.graph.fluids[name] = true
          end
        end
      end
    end
    for segment_id, fluids in pairs(st.networks) do
      local assumed = fluids["*unknown"] ~= nil -- (a drill or something else not modelled is in the network: whatever is asked for is given)
      for fluid, info in pairs(fluids) do
        local outs = pumped_out[segment_id] and pumped_out[segment_id][fluid] or {}
        local ins = pumped_in[segment_id] and pumped_in[segment_id][fluid] or {}
        if fluid ~= "*unknown" and (#info.producers > 0 or #info.consumers > 0 or info.source > 0 or info.unlimited or #outs > 0 or #ins > 0) then
          local current = st.edge(st.new_id("f"), 1e9)
          local supply_rate = (info.unlimited or assumed) and 1e6 or info.source
          st.graph:source(st.new_id("fsource"), { out = current, items = supply_rate > 0 and { [fluid] = supply_rate } or {} })
          -- (what pumps bring from the pipes before them comes in at the start of the line)
          for _, lane in ipairs(ins) do
            local after = st.edge(st.new_id("f"), 1e9)
            st.graph:merge(st.new_id("fpumped"), { main = current, side = lane, to = after })
            current = after
          end
          for _, id in ipairs(info.producers) do
            local after = st.edge(st.new_id("f"), 1e9)
            st.graph:drop(st.new_id("fdrop"), { from = current, to = after, machine = id, only = { [fluid] = true }, fluid = true })
            current = after
          end
          for _, id in ipairs(info.consumers) do
            local after = st.edge(st.new_id("f"), 1e9)
            st.graph:tap(st.new_id("ftap"), { from = current, to = after, machine = id, only = { [fluid] = true } })
            current = after
          end
          -- (what the machines leave goes on through the pumps, each up to its speed, the first first)
          for _, lane in ipairs(outs) do
            local rest = st.edge(st.new_id("f"), 1e9)
            st.graph:splitter(st.new_id("fpump"), { from = current, to = { lane, rest }, priority = 1 })
            current = rest
          end
          -- (steam no engine or turbine is there to use is taken to be used; where there are some, it is theirs, and what they leave backs up)
          st.graph:sink(st.new_id("fend"), { from = current, drain = (info.void and not info.generators) or st.voids[segment_id] or false, fluid = true })
          if info.unlimited or info.source > 0 then
            -- (what the infinity pipes and pumps give the network is worked out from what its machines take: see fluid_sources below)
            st.fluid_sources[#st.fluid_sources + 1] = { fluid = fluid, consumers = info.consumers, producers = info.producers, cap = (not info.unlimited)
              and info.source or nil }
          end
          if st.voids[segment_id] and st.void_pipes[segment_id] then
            st.fluid_ends[#st.fluid_ends + 1] = { edge = current, fluid = fluid, pipes = st.void_pipes[segment_id] }
          end
        end
      end
    end

    -- Heat networks: the reactors put their heat in, the heat exchangers take theirs out, the first first; what is left is lost (a reactor burns
    -- its fuel all the same). A heat interface of the editing area gives as much as is taken.
    st.heat_networks = {}
    for _, network in ipairs(heat_networks(st.heat_entities)) do
      local makers, users, endless = {}, {}, false
      for _, entity in ipairs(network) do
        if st.heat_makers[entity.unit_number] then makers[#makers + 1] = st.heat_makers[entity.unit_number] end
        if st.heat_users[entity.unit_number] then users[#users + 1] = st.heat_users[entity.unit_number] end
        endless = endless or entity.type == "heat-interface"
      end
      if #users > 0 or #makers > 0 then
        local current = st.edge(st.new_id("h"), 1e9)
        st.graph:source(st.new_id("hsource"), { out = current, items = endless and { [flow_graph.HEAT] = 1e6 } or {} })
        for _, maker in ipairs(makers) do
          local after = st.edge(st.new_id("h"), 1e9)
          st.graph:drop(st.new_id("hdrop"), { from = current, to = after, machine = maker.id, only = { [flow_graph.HEAT] = true } })
          current = after
        end
        for _, user in ipairs(users) do
          local after = st.edge(st.new_id("h"), 1e9)
          st.graph:tap(st.new_id("htap"), { from = current, to = after, machine = user.id, only = { [flow_graph.HEAT] = true } })
          current = after
        end
        st.graph:sink(st.new_id("hend"), { from = current, drain = true })
        st.heat_networks[#st.heat_networks + 1] = { makers = makers, users = users }
      end
    end

    st.stage("drills")
    return true
  end
end

-- (the phases of flow_graph.builder) Robots: from the provider chests of the design to the requester chests that ask for what they hold.
local function robot_phases(st)
  st.phases[#st.phases + 1] = function(budget)
    -- Robots: a requester (or buffer) chest gets the items it asks for from the provider chests, at no limit (as many robots as it takes).
    st.providers, st.requesters = {}, {}
    for _, chest in ipairs(st.chests) do
      if chest.type == "logistic-container" then
        local _, mode = pcall(function()
          return chest.prototype.logistic_mode
        end)
        if mode == "passive-provider" or mode == "active-provider" then
          st.providers[#st.providers + 1] = chest
        end
        if mode == "requester" or mode == "buffer" then
          local ok, asked = pcall(function()
            local names = {}
            for _, filter in pairs(chest.get_requester_point().filters or {}) do
              names[item_key.of(filter.name, filter.quality)] = true
            end
            return names
          end)
          if ok then
            st.requesters[#st.requesters + 1] = { chest = chest, items = asked }
          end
        end
      end
    end
    if #st.requesters > 0 or #st.providers > 0 then
      st.note("robots are counted as instant and unlimited: provider chests hand on what requester chests of the design ask for, and requesters "
        .. "whose item no provider here holds get it from outside")
    end
    -- For each item a requester of the design asks for and a provider of it holds: a lane the robots carry it on, no limit to it, from every
    -- provider that holds it to every requester that asks for it; what no requester takes stays in the providers (the lane ends in nothing).
    local robot_items = {}
    for item in pairs(st.asked_here) do
      if st.held_here[item] then
        robot_items[#robot_items + 1] = item
      end
    end
    table.sort(robot_items)
    for _, item in ipairs(robot_items) do
      local lane = st.edge(st.new_id("robots"), 1e9)
      st.graph:source(st.new_id("robots_empty"), { out = lane, items = {} })
      local function at(chest)
        return { x = chest.position.x, y = chest.position.y }
      end
      for _, chest in ipairs(st.providers) do
        for _, entry in ipairs(st.stores[chest.unit_number] or {}) do
          for _, given in ipairs(entry.gives) do
            if given == item then
              local after = st.edge(st.new_id("robots"), 1e9)
              st.graph:drop(st.new_id("robots_drop"), { from = lane, to = after, machine = entry.id, rate = 1e9, only = { [item] = true }, at = at(chest),
                inserter = "logistic-robot" })
              lane = after
            end
          end
        end
      end
      for _, request in ipairs(st.requesters) do
        if request.items[item] then
          for _, entry in ipairs(st.stores[request.chest.unit_number] or {}) do
            for _, taken in ipairs(entry.takes) do
              if taken == item then
                local after = st.edge(st.new_id("robots"), 1e9)
                st.graph:tap(st.new_id("robots_tap"), { from = lane, to = after, machine = entry.id, rate = 1e9, at = at(request.chest),
                  inserter = "logistic-robot" })
                lane = after
              end
            end
          end
        end
      end
      st.graph:sink(st.new_id("robots_end"), { from = lane, drain = false, hand = true })
    end

    st.stage("robots")
    return true
  end
end

-- (a splitter's output priority, as the side it names (1 left, 2 right, nil none), and its filter (nil none), as far as the game says)
local function splitter_settings(entity)
  local ok_priority, priority = pcall(function() return entity.splitter_output_priority end)
  local ok_filter, filter = pcall(function() return entity.splitter_filter end)
  return ok_priority and (priority == "left" and 1 or priority == "right" and 2) or nil, ok_filter and filter or nil
end

-- (a tap of an inserter's `tap` (see the inserters' phase) on `lane` from `from` to `to`, of the items `only` (its filter's when nil))
-- (a lane-filter loader's tap takes on each lane only what that lane's filter names: see loader_lane_filters)
local function lane_tap(tap, lane, from, to, only)
  if tap.lane_only then
    only = narrowed(only or tap.only, tap.lane_only[lane])
  end
  return { from = from, to = to, machine = tap.machine, rate = tap.rate, group = tap.group, only = only or tap.only,
    near = tap.near_lane == lane or nil, mix = tap.mix, at = tap.at, inserter = tap.inserter, hand = tap.hand, curve = tap.curve, blind = tap.blind }
end

-- (the phases of flow_graph.builder) The lanes wired together: what each segment's lanes get from behind and from the side, splitters, and the dead ends.
local function lane_phases(st)
  st.phases[#st.phases + 1] = function(budget)
    -- (a new lane between two nodes on a segment's lane: its belt and lane kept, see st.edge_segment)
    st.lane_edge = function(segment, lane)
      local edge = st.edge(st.new_id("e"), segment.capacity, segment.slot_stack)
      st.edge_segment[edge], st.edge_lane[edge] = segment, lane
      return edge
    end
    -- What a segment's lane gets from behind it: the lane of the belt straight behind, the side-loads on top of that.
    st.incoming = function(segment, lane)
      local result = st.edge("i" .. segment.id .. "_" .. lane, segment.capacity, segment.slot_stack)
      local main
      if segment.feeders[1] then
        main = st.edge("p" .. segment.id .. "_" .. lane, segment.capacity, segment.slot_stack)
        st.graph:pass(st.new_id("pass"), { from = st.out_edge(segment.feeders[1], lane), to = main, where = tile_key(segment.x, segment.y) })
      end
      local sides = {}
      for _, side in ipairs(segment.sides) do
        if side.lane == lane then
          local joined = st.edge("j" .. side.segment.id .. "_to_" .. segment.id, segment.capacity, segment.slot_stack)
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
            st.graph:pass(st.new_id("pass"), { from = st.out_edge(side.segment, passing), to = joined, where = tile_key(segment.x, segment.y) })
            st.graph:sink(st.new_id("blocked"), { from = st.out_edge(side.segment, 3 - passing), drain = false })
          else
            st.graph:join(st.new_id("join"), { a = st.out_edge(side.segment, 1), b = st.out_edge(side.segment, 2), to = joined, priority = first,
              where = tile_key(segment.x, segment.y) })
          end
          sides[#sides + 1] = joined
        end
      end
      if main and #sides == 0 then
        st.graph:pass(st.new_id("pass"), { from = main, to = result, where = tile_key(segment.x, segment.y) })
      elseif main then
        st.graph:merge(st.new_id("merge"), { main = main, side = sides[1], to = result, where = tile_key(segment.x, segment.y) })
      elseif #sides == 1 then
        st.graph:pass(st.new_id("pass"), { from = sides[1], to = result })
      elseif #sides == 2 then
        st.graph:join(st.new_id("join"), { a = sides[1], b = sides[2], to = result })
      else
        st.graph:source(st.new_id("empty"), { out = result, items = {} })
      end
      return result
    end

    -- A lane on which an inserter puts what a machine makes, and from which inserters take for machines.
    st.with_inserters = function(segment, lane, from, to, taps_only)
      local current = from
      local steps = {}
      for _, drop in ipairs(taps_only and {} or segment.drops) do
        if drop.lane == lane then
          steps[#steps + 1] = { "drop", drop }
        end
      end
      for _, put in ipairs(taps_only and {} or segment.puts or {}) do
        if put.lane == lane then
          steps[#steps + 1] = { "put", put }
        end
      end
      for _, tap in ipairs(segment.taps) do
        -- (a slow arm at a curve takes nothing from its inner lane while the items move: see curve_blind_lane; a lane-filter loader, only
        -- what that lane's filter names)
        local lane_only = tap.lane_only and tap.lane_only[lane]
        if lane_only then
          if next(lane_only) ~= nil then
            local copy = {}
            for key, value in pairs(tap) do
              copy[key] = value
            end
            copy.only = lane_only
            steps[#steps + 1] = { "tap", copy }
          end
        elseif tap.blind ~= lane then
          steps[#steps + 1] = { "tap", tap }
        end
      end
      for _, pick in ipairs(segment.picks or {}) do
        steps[#steps + 1] = { "pick", pick }
      end
      for index, step in ipairs(steps) do
        local target = index == #steps and to or st.edge(st.new_id("e"), segment.capacity, segment.slot_stack)
        -- (the lane between two inserters of one tile: its belt, for what a machine waiting on it is told, see flow/flow_explain.lua)
        st.edge_segment[target] = st.edge_segment[target] or segment
        st.edge_lane[target] = st.edge_lane[target] or lane
        if step[1] == "put" then
          -- (an inserter from another belt puts its hand on this lane where there is room)
          st.graph:merge(st.new_id("put"), { main = current, side = step[2].hand, to = target, where = tile_key(segment.x, segment.y) })
        elseif step[1] == "pick" then
          st.graph:splitter(st.new_id("pick"), { from = current, to = { target, step[2].lanes[lane] }, filter = { items = step[2].items, side = 2, overflow = true },
            where = tile_key(segment.x, segment.y) })
        else
          st.graph[step[1]](st.graph, st.new_id(step[1]),
            { from = current, to = target, machine = step[2].machine, rate = step[2].rate, group = step[2].group, only = step[2].only,
              near = step[1] == "tap" and step[2].near_lane == lane or nil, mix = step[1] == "tap" and step[2].mix or nil, at = step[2].at, inserter = step[2].inserter,
              hand = step[2].hand, curve = step[1] == "tap" and step[2].curve or nil, stack = step[1] == "drop" and step[2].stack or nil })
        end
        current = target
      end
      if #steps == 0 then
        st.graph:pass(st.new_id("pass"), { from = from, to = to })
      end
    end

    -- Items that spoil where they are: each item a pseudo-machine (a `spoil` one, which the figures leave out of the machines they show) taking it
    -- off the lane and putting what it turns into back on (nothing for an egg that hatches). `standing`: the items a belt end holds as they stand
    -- and wait, which spoil one after the other, as many a second as it holds over the item's life; none: all that comes spoils here (where they
    -- were found to spoil on the way, see flow_graph.reader). `retap`: the inserters of the tile take from what it turns into too (at a belt end
    -- the items wait behind them: the copper ore of copper bacteria is taken by the furnace's inserter there).
    st.spoilers = st.spoilers or {}
    st.spoil_here = function(segment, lane, from, items, standing, retap, along, parts)
      local current = from
      local any_result = false
      local results = {}
      for _, entry in ipairs(items) do
        -- (an item key, or { item, speed }: a share of it that spoils here, as many a second, see flow_graph.spoil_points)
        local key = type(entry) == "table" and entry.item or entry
        local share_speed = type(entry) == "table" and entry.speed or nil
        local life = flow_graph.spoil_seconds(key)
        if life and not (share_speed and share_speed <= 1e-9) then
          local result, hatches = flow_graph.spoil_result(key)
          local id = st.new_id("spoil")
          st.graph:machine(id, { inputs = { [key] = 1 }, outputs = result and { [result] = 1 } or {}, time = 1,
            speed = share_speed or standing and standing / life or 1e6 })
          st.graph.machines[id].spoil = key
          local taken = st.lane_edge(segment, lane)
          st.graph:tap(st.new_id("spoil_tap"), { from = current, to = taken, machine = id, rate = 1e6, only = { [key] = true } })
          current = taken
          if result then
            local put = st.lane_edge(segment, lane)
            st.graph:drop(st.new_id("spoil_drop"), { from = current, to = put, machine = id, rate = 1e6 })
            current = put
            any_result = true
            results[result] = true
          end
          st.spoilers[#st.spoilers + 1] = { id = id, item = key, result = result, hatches = hatches, x = segment.x, y = segment.y,
            at_end = standing ~= nil, along = along, lane = lane, segment = segment.id, parts = parts, life = life }
        end
      end
      if retap and any_result then
        -- (the items stand all along the lane back from the end, and spoil there: what they turn into is taken by the inserters all along it, the
        -- furnaces of a row beside a belt of copper bacteria that ends past them)
        -- (those of the end tile take what stands there, as they did; those further back only what the items turn into: what did not spoil
        -- was there for them before, and is not taken twice)
        for _, tap in ipairs(segment.taps) do
          if not (tap.lane_only and next(tap.lane_only[lane]) == nil) then
            local after = st.lane_edge(segment, lane)
            st.graph:tap(st.new_id("tap"), lane_tap(tap, lane, current, after))
            current = after
          end
        end
        for _, stretch in ipairs(along or {}) do
          for _, tap in ipairs(stretch ~= segment and stretch.taps or {}) do
            local only = {}
            local machine = st.graph.machines[tap.machine]
            for result in pairs(results) do
              if (not tap.only or tap.only[result]) and machine and machine.inputs and machine.inputs[result] then
                only[result] = true
              end
            end
            if tap.lane_only then
              only = narrowed(only, tap.lane_only[lane])
            end
            if next(only) then
              local after = st.lane_edge(segment, lane)
              local spec = lane_tap(tap, lane, current, after, only)
              spec.spare = true
              st.graph:tap(st.new_id("tap"), spec)
              current = after
            end
          end
        end
      end
      return current
    end
    -- How many items stand on a lane up to a belt end, back to where they are put on it (an inserter, a side-load, a supply, a splitter): the
    -- lane's items a second times the time to cross each tile. And the belts they stand on, from the end back.
    st.standing_items = function(segment, lane)
      local total, seen, current, along, parts = 0, {}, segment, {}, {}
      for _ = 1, 400 do
        if not current or seen[current.id] then
          break
        end
        seen[current.id] = true
        along[#along + 1] = current
        -- (a supply's tile holds its items as a belt's does, though they are put on there: four a lane)
        local seconds = crossing_seconds(st, current)
        parts[#parts + 1] = seconds > 0 and (current.capacity or 0) * seconds or 4
        total = total + parts[#parts]
        local puts = false
        for _, drop in ipairs(current.drops) do
          if drop.lane == lane then
            puts = true
          end
        end
        if puts or #current.feeders ~= 1 or #current.sides > 0 or supply.is_supply(current.entity.name) then
          break
        end
        current = current.feeders[1]
      end
      return total, along, parts
    end

    -- What of a lane standing at a belt end spoils where something can take what it turns into: back from the inserter nearest the end that takes
    -- it (past it what it turns into has nowhere to go, and stands there for good: the copper ore of bacteria that end past the last furnace of a
    -- row), or all of it when none does. The items that spoil a second there, and the belts.
    st.standing_for = function(segment, lane, result)
      local _, along, parts = st.standing_items(segment, lane)
      local first = 1
      for index, stretch in ipairs(along) do
        local takes = false
        for _, tap in ipairs(stretch.taps) do
          local machine = st.graph.machines[tap.machine]
          if result and machine and machine.inputs and machine.inputs[result] and (not tap.only or tap.only[result]) then
            takes = true
          end
        end
        if takes then
          first = index
          break
        end
      end
      local standing, kept, kept_parts = 0, {}, {}
      for index = first, #along do
        standing = standing + parts[index]
        kept[#kept + 1] = along[index]
        kept_parts[#kept_parts + 1] = parts[index]
      end
      return standing, kept, kept_parts
    end

    -- (segment id -> { pair, number }: the half of which splitter it is, the first or the second)
    st.splitter_halves = {}
    for _, pair in ipairs(st.splitters) do
      st.splitter_halves[pair.first.id], st.splitter_halves[pair.second.id] = { pair = pair, number = 1 }, { pair = pair, number = 2 }
    end

    -- Which items can come down a lane from a filter splitter behind it (back along single belts): its filtered items on the filter's side, the
    -- others on the other. (items_upstream finds all that is put on before it, either side: a belt end behind the spoilage side of a splitter
    -- that takes the spoilage off a line of copper bacteria never gets bacteria, so none spoil there.)
    st.filtered_upstream = function(segment)
      local current, seen = segment, {}
      for _ = 1, 400 do
        if not current or seen[current.id] then
          break
        end
        seen[current.id] = true
        local half = st.splitter_halves[current.id]
        if half then
          local side, filter = splitter_settings(half.pair.entity)
          if not (filter and side) then
            break
          end
          local on_filter_side = half.number == side
          return function(item)
            return filter_matches(filter, item) == on_filter_side
          end
        end
        if #current.feeders ~= 1 or #current.sides > 0 then
          break
        end
        current = current.feeders[1]
      end
      return function() return true end
    end

    st.items_of = function(entity, lane)
      local settings = supply.read(entity)
      local side = lane == 1 and "left" or "right"
      return settings[side], settings.stack[side], settings.rate[side], settings.fresh[side]
    end

    return true
  end
  st.phases[#st.phases + 1] = function(budget)
    local spent = 0
    while st.cursor <= #st.list do
      local segment = st.list[st.cursor]
      st.cursor = st.cursor + 1
      if not st.splitter_halves[segment.id] then
        local entity = segment.entity
        for lane = 1, 2 do
          local here = st.incoming(segment, lane)
          local out = st.edge(st.out_edge(segment, lane), segment.capacity, segment.slot_stack)
          st.edge_lane[out] = lane
          -- (how long an item takes along it: how spoiled items are where they go, see core/freshness.lua)
          st.graph.edges[out].seconds = crossing_seconds(st, segment)
          if IS_SUPPLY[entity.name] then
            local chosen, put_stack, rate, fresh = st.items_of(entity, lane)
            if #chosen == 0 then
              segment.shown = segment.shown or {}
              segment.shown[lane] = here -- a drain shows what it takes in
              st.graph:sink(st.new_id("drain"), { from = here, drain = true })
              if lane == 1 then
                for _, drop in ipairs(segment.drops) do
                  local start, landed = st.edge(st.new_id("drained"), 1e6), st.edge(st.new_id("drained"), 1e6)
                  st.graph:source(st.new_id("drained_empty"), { out = start, items = {} })
                  st.graph:drop(st.new_id("drained_drop"), { from = start, to = landed, machine = drop.machine, rate = drop.rate, group = drop.group, only = drop.only })
                  st.graph:sink(st.new_id("drained_end"), { from = landed, drain = true })
                end
              end
              st.graph:source(st.new_id("empty"), { out = out, items = {} })
            else
              st.graph:sink(st.new_id("blocked"), { from = here, drain = false })
              local each = (rate > 0 and rate or 1e4) / #chosen
              local items, spoiled = {}, nil
              for _, item in ipairs(chosen) do
                items[item.name] = each
                -- (put on as spoiled as the supply is set to)
                if fresh < 1 then
                  spoiled = spoiled or {}
                  spoiled[item.name] = 1 - fresh
                end
              end
              -- (put on in stacks as it is set to, as far as the research allows: each a slot of the belt, see core/flow.lua)
              local in_stacks = math.min(put_stack or 1, st.allowed_stack or 1)
              st.graph:source(st.new_id("supply"), { out = out, items = items, spoiled = spoiled, stack = in_stacks > 1 and in_stacks or nil })
            end
          else
            -- (where what comes was found to spoil on its way, it does so as it comes onto this tile: see flow_graph.reader)
            local spoiling = st.spoil_points and st.spoil_points[segment.id .. ":" .. lane]
            if spoiling then
              here = st.spoil_here(segment, lane, here, spoiling, nil, false)
            end
            -- (and what an inserter of the tile puts on spoiled, after it: copper bacteria that spoiled waiting for a hand that never filled)
            local after = st.spoil_points and st.spoil_points[segment.id .. ":" .. lane .. ":after"]
            if after then
              local put = st.lane_edge(segment, lane)
              st.with_inserters(segment, lane, here, put)
              st.graph:pass(st.new_id("pass"), { from = st.spoil_here(segment, lane, put, after, nil, false), to = out })
            else
              st.with_inserters(segment, lane, here, out)
            end
          end
        end
      end
      spent = spent + 1
      if spent >= budget then
        return false
      end
    end
    st.cursor = 1
    return true
  end
  st.phases[#st.phases + 1] = function(budget)
    local spent = 0
    while st.cursor <= #st.splitters do
      local pair = st.splitters[st.cursor]
      st.cursor = st.cursor + 1
      spent = spent + 1
      local entity = pair.entity
      local side, filter = splitter_settings(entity)
      local filter_item = filter and (type(filter) == "table" and filter.name or filter) or nil
      filter_item = type(filter_item) == "string" and filter_item or item_key.quality_name(filter_item)
      -- (a filter of a quality alone, no item: every item of that quality, "legendary only" as an upcycling loop has it)
      local filter_quality = type(filter) == "table" and filter.quality or nil
      local filtered = filter_item ~= nil or filter_quality ~= nil
      if filtered and not side then
        st.note("the filter of a splitter at " .. entity.position.x .. "," .. entity.position.y .. " has no side, so it is ignored")
      end
      local ok_input, input_priority = pcall(function()
        return entity.splitter_input_priority
      end)
      local input_side = ok_input and (input_priority == "left" and 1 or input_priority == "right" and 2) or nil
      for lane = 1, 2 do
        local a, b = st.incoming(pair.first, lane), st.incoming(pair.second, lane)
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
              local landed = st.edge(st.new_id("e"), half.capacity, half.slot_stack)
              st.edge_segment[landed] = half
              st.graph:drop(st.new_id("drop"), { from = source, to = landed, machine = drop.machine, rate = drop.rate, group = drop.group, only = drop.only,
                hand = drop.hand, stack = drop.stack })
              source = landed
            end
            if half == pair.first then a = source else b = source end
          end
        end
        local both = st.edge("b" .. pair.first.id .. "_" .. lane, pair.first.capacity * 2, pair.first.slot_stack)
        st.graph:join(st.new_id("join"), { a = a, b = b, to = both, priority = input_side, where = tile_key(pair.entity.position.x, pair.entity.position.y) })
        -- (what inserters take from a half of the splitter comes off its output lane, after the split)
        local outs = {}
        for number, half in ipairs({ pair.first, pair.second }) do
          local final = st.edge(st.out_edge(half, lane), pair.first.capacity, pair.first.slot_stack)
          if #half.taps > 0 then
            local before = st.edge(st.new_id("s"), pair.first.capacity, pair.first.slot_stack)
            st.with_inserters(half, lane, before, final, true)
            outs[number] = before
          else
            outs[number] = final
          end
        end
        local spec = { where = tile_key(pair.entity.position.x, pair.entity.position.y), from = both, to = outs }
        if filtered and side then
          -- (every quality of the item the filter lets through: those that can be here)
          local items = { [filter_item or ""] = filter_item and filter_matches(filter, filter_item) or nil }
          for key in pairs(st.item_names) do
            if filter_matches(filter, key) then
              items[key] = true
            end
          end
          spec.filter = { items = items, side = side }
        elseif side then
          spec.priority = side
        end
        st.graph:splitter(st.new_id("splitter"), spec)
      end
      if spent >= budget then
        return false
      end
    end
    st.cursor = 1
    st.stage("lane nodes")
    return true
  end
  st.phases[#st.phases + 1] = function(budget)
    -- Output lanes that nobody reads are the ends of belts: a dead end.
    if st.cursor == 1 then
      st.ends, st.open_ends = {}, {}
    end
    local spent = 0
    while st.cursor <= #st.list do
      local segment = st.list[st.cursor]
      st.cursor = st.cursor + 1
      spent = spent + 1
      -- A supply that puts something on every lane is a start, not an end.
      -- An input loader's belt ends in the chest or machine it loads: no belt end (nor a dead end when nothing arrives); its lanes still end in
      -- the graph, where what the loader does not take stays.
      local input_loader = segment.loader and segment.loader.input
      if not st.read[segment.id] and input_loader then
        for lane = 1, 2 do
          st.graph:sink(st.new_id("end"), { from = st.out_edge(segment, lane), drain = false })
        end
      elseif not st.read[segment.id] and (not IS_SUPPLY[segment.entity.name] or segment.shown) then
        st.ends[#st.ends + 1] = segment
        -- A belt that simply ends is a dead end: nothing takes its items, the belt fills up and what arrives overflows to wherever else there
        -- is room. Only a supply tile at the end (a drain, as Wire up places) takes everything. `open_ends` lists the ends where a drain
        -- could be put (nothing in the way), for the test tools.
        local forward = vector(segment.direction)
        local free = st.by_tile[tile_key(segment.x + forward[1], segment.y + forward[2])] == nil
        for _, ahead in pairs(entities_at(st.surface, segment.x + forward[1], segment.y + forward[2], 0.2)) do
          if not NOT_BLOCKING[ahead.type] then
            free = false
          end
        end
        -- (an input loader's end is the chest or machine it loads, never a place for a drain: it is no end, see above; an output loader's is
        -- the tile ahead, as a belt's)
        if free and not IS_SUPPLY[segment.entity.name] then
          st.open_ends[#st.open_ends + 1] = { x = segment.x + forward[1], y = segment.y + forward[2], direction = segment.direction }
        end
        -- What stands at a belt end and spoils turns into what it spoils into there, which the inserters of that tile may take (copper bacteria
        -- left standing become copper ore for a furnace).
        local spoiling = {}
        if not IS_SUPPLY[segment.entity.name] then
          local lets_through = st.filtered_upstream(segment)
          for item in pairs(st.items_upstream(segment)) do
            if flow_graph.spoil_seconds(item) and lets_through(item) then
              spoiling[#spoiling + 1] = item
            end
          end
          table.sort(spoiling)
        end
        for lane = 1, 2 do
          local last = st.out_edge(segment, lane)
          if #spoiling > 0 then
            for _, item in ipairs(spoiling) do
              local standing, along, parts = st.standing_for(segment, lane, flow_graph.spoil_result(item))
              -- (as many as the solving before found to wait long enough, see flow_graph.spoil_points)
              local waited = st.spoil_points and st.spoil_points["end:" .. segment.id .. ":" .. lane .. ":" .. item]
              last = st.spoil_here(segment, lane, last, { waited and { item = item, speed = waited[1].speed } or item }, standing, true, along, parts)
            end
          end
          -- (a slow arm at a curve that lets the moving items of its inner lane go by, see curve_blind_lane, still takes those that stand: the
          -- ones the lane backs up with from this dead end, what nothing further on took. Its tap goes here, last: along a plain run of belt
          -- back from the end, where the lane stays the same)
          local current, seen = segment, {}
          while current and not seen[current.id] do
            seen[current.id] = true
            for _, tap in ipairs(current.taps) do
              if tap.blind == lane then
                local after = st.lane_edge(segment, lane)
                local spec = lane_tap(tap, lane, last, after)
                spec.blind_items, spec.standing = tap.blind_items, true
                st.graph:tap(st.new_id("tap"), spec)
                last = after
              end
            end
            if #current.feeders ~= 1 or #current.sides > 0 then
              break
            end
            current = current.feeders[1]
          end
          st.graph:sink(st.new_id("end"), { from = last, drain = false })
        end
      end
      if spent >= budget then
        return false
      end
    end
    st.cursor = 1
    return true
  end
end

-- The graph of an area of a surface, with the bookkeeping that reads the solution back in terms of belts.
-- The reader of the world, in steps: `flow_graph.builder(surface, area, chosen)` makes a builder, `builder.step(budget)` does the next piece of the reading
-- (a budget of entries; the pieces that go through a long list stop and go on in the next step) and says whether the graph is ready, then
-- `builder.result` is what `flow_graph.build` returns. The pieces are the phases, added by the groups above (belt_phases ... lane_phases); what
-- they share - the graph being built and what each phase found for the ones after it - is the one table `st`.
function flow_graph.builder(surface, area, chosen, spoil_points)
  -- What the phases share: the graph being built and what each phase found for the ones after it (see the phases above for what each holds).
  -- (`cursor`: where the phase that goes through a long list is in it; each such phase puts it back to 1 when done)
  -- (`step_number`: which step of the reading this is; what is kept from reading the game, see items_upstream, holds for one step, as the world
  -- may change between them)
  local st = { surface = surface, area = area, chosen = chosen, spoil_points = spoil_points, phases = {}, result = nil, cursor = 1, step_number = 0 }
  belt_phases(st)
  machine_phases(st)
  fluid_phases(st)
  item_phases(st)
  inserter_phases(st)
  drill_phases(st)
  robot_phases(st)
  lane_phases(st)
  st.phases[#st.phases + 1] = function(budget)
    st.stage("belt ends")
    -- A burner that only burns what spoils and that no inserter brings fuel to: the fuel is an ingredient nothing brings, so it does not run.
    -- (one that gets it from its own products, a loop, runs as if it had been filled once: see the rings of core/flow.lua)
    for unit, made in pairs(st.machine_of) do
      local machine = made.burner and not st.fuelled[unit] and st.graph.machines[made.id]
      local fuel = machine and spoiling_fuel(made.burner.categories)
      if fuel and made.seconds then
        local burnt = made.burner.power * made.seconds / (fuel.value * made.burner.effectivity)
        machine.inputs[fuel.name] = (machine.inputs[fuel.name] or 0) + burnt
        machine.burns = machine.burns or {}
        machine.burns[fuel.name] = (machine.burns[fuel.name] or 0) + burnt
      end
    end
    -- A belt end that locks (see flow_graph.spoil_points): what spoils there stands where it is taken from, and nothing gets past it again.
    for _, spoiler in ipairs(st.spoilers) do
      if spoiler.at_end and st.spoil_points and st.spoil_points["lock:" .. spoiler.segment .. ":" .. spoiler.lane] then
        spoiler.locks = true
        local stretch = {}
        for _, segment in ipairs(spoiler.along or {}) do
          stretch[segment.id] = true
        end
        for _, node in pairs(st.graph.nodes) do
          local segment = node.kind == "tap" and st.edge_segment[node.spec.to]
          if segment and stretch[segment.id] and st.edge_lane[node.spec.to] == spoiler.lane
              and not (st.graph.machines[node.spec.machine] or {}).spoil then
            node.spec.only = {}
          end
        end
      end
    end
    -- What spoils in a machine's input (see flow_graph.spoil_points): a `spoil` pseudo-machine beside it, fed by its inserters (each one's own
    -- hand, after it on its lane) and emptied by those that take its products, of what it turns into (an inserter that hands it straight to a
    -- machine only if that machine takes it, a chest always).
    st.stage("locks")
    local leak_keys = {}
    for key in pairs(st.spoil_points or {}) do
      if key:sub(1, 5) == "leak:" then
        leak_keys[#leak_keys + 1] = key
      end
    end
    table.sort(leak_keys)
    if #leak_keys > 0 then
      local where = {}
      for _, made in pairs(st.machine_of) do
        if made.entity and made.entity.valid then
          where[made.id] = made.entity.position
        end
      end
      local reader_of = {}
      for _, node in pairs(st.graph.nodes) do
        if node.spec.from then
          reader_of[node.spec.from] = node
        end
      end
      local node_ids = {}
      for id in pairs(st.graph.nodes) do
        node_ids[#node_ids + 1] = id
      end
      table.sort(node_ids)
      local function after(node, kind, spec)
        local between = st.edge(st.new_id("e"), (st.graph.edges[node.spec.to] or {}).capacity, (st.graph.edges[node.spec.to] or {}).stack)
        st.edge_segment[between], st.edge_lane[between] = st.edge_segment[node.spec.to], st.edge_lane[node.spec.to]
        spec.from, spec.to = between, node.spec.to
        node.spec.to = between
        if kind == "tap" then
          st.graph:tap(st.new_id("leak_tap"), spec)
        else
          st.graph:drop(st.new_id("leak_drop"), spec)
        end
      end
      for _, key in ipairs(leak_keys) do
        local machine_id, item = key:match("^leak:(.-):(.+)$")
        local point = st.spoil_points[key][1]
        if machine_id and st.graph.machines[machine_id] and point and point.speed and point.speed > 1e-9 then
          local result, hatches = flow_graph.spoil_result(item)
          local id = st.new_id("spoil")
          st.graph:machine(id, { inputs = { [item] = 1 }, outputs = result and { [result] = 1 } or {}, time = 1, speed = point.speed })
          st.graph.machines[id].spoil = item
          for _, node_id in ipairs(node_ids) do
            local node = st.graph.nodes[node_id]
            local only = node.spec.only
            if node.spec.machine == machine_id and node.kind == "tap" and (not only or only[item]) and not (only and next(only) == nil) then
              after(node, "tap", { machine = id, rate = node.spec.rate, group = node.spec.group, only = { [item] = true }, at = node.spec.at,
                inserter = node.spec.inserter, hand = node.spec.hand, near = node.spec.near, mix = node.spec.mix, curve = node.spec.curve })
            elseif result and node.spec.machine == machine_id and node.kind == "drop" and (not only or only[result]) then
              local reader = not st.edge_segment[node.spec.to] and reader_of[node.spec.to]
              local taker = reader and reader.kind == "tap" and st.graph.machines[reader.spec.machine]
              if not reader or (taker and (taker.store or taker.inputs[result])) then
                after(node, "drop", { machine = id, rate = node.spec.rate, group = node.spec.group, only = { [result] = true }, at = node.spec.at })
              end
            end
          end
          local position = where[machine_id] or (st.chest_hold or {})[machine_id] or {}
          st.spoilers[#st.spoilers + 1] = { id = id, item = item, result = result, hatches = hatches, x = position.x, y = position.y,
            in_machine = true, life = flow_graph.spoil_seconds(item) }
        end
      end
    end
    st.stage("leaks")
    -- (no inserter carries a fluid: one that takes from a machine that makes a fluid as well, an empty barrel with its water, takes the rest)
    local fluids = st.graph.fluids or {}
    if next(fluids) then
      for _, node in pairs(st.graph.nodes) do
        local spec = node.spec
        local machine = node.kind == "drop" and spec.only == nil and not spec.fluid and spec.machine and st.graph.machines[spec.machine]
        if machine then
          local solid, has_fluid = {}, false
          for name in pairs(machine.outputs or {}) do
            if fluids[name] then
              has_fluid = true
            else
              solid[name] = true
            end
          end
          if has_fluid then
            spec.only = solid
          end
        end
      end
    end
    flow_graph.held_hands(st.graph)
    st.stage("held hands")
    st.result = { graph = st.graph, list = st.list, edge_segment = st.edge_segment, by_tile = st.by_tile, ends = st.ends, open_ends = st.open_ends, machines = st.machine_of, notes = st.notes, out_edge = st.out_edge,
      pending = st.pending, fluid_ends = st.fluid_ends or {}, fluid_sources = st.fluid_sources or {}, heat_networks = st.heat_networks or {},
      spoilers = st.spoilers, edge_lane = st.edge_lane, chest_hold = st.chest_hold or {} }
    return true
  end
  local builder = { phase = 1, steps = 0, count = #st.phases }
  function builder.step(budget)
    -- (done already: the reader asks again while the furnaces' recipes are guessed over several slices)
    if builder.phase > #st.phases then
      builder.result = st.result
      return true
    end
    builder.steps = builder.steps + 1
    st.step_number = builder.steps
    if st.phases[builder.phase](budget or math.huge) then
      builder.phase = builder.phase + 1
    end
    if builder.phase > #st.phases then
      builder.result = st.result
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
  return flow_graph.dump_built(flow_graph.build_guessing(surface, area))
end

-- The same of a graph already built.
function flow_graph.dump_built(built)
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
    lines[#lines + 1] = edge.stack and string.format("g:edge(%q, %s, %s)", id, literal(edge.capacity), literal(edge.stack))
      or string.format("g:edge(%q, %s)", id, literal(edge.capacity))
    -- (and how long it takes to cross, which the spoiling is worked out from: see core/freshness.lua)
    if edge.seconds then
      lines[#lines + 1] = string.format("g.edges[%q].seconds = %s", id, literal(edge.seconds))
    end
  end
  for id, machine in pairs(built.graph.machines) do
    lines[#lines + 1] = string.format("g.machines[%q] = %s", id, literal(machine))
  end
  for _, id in ipairs(built.graph.order) do
    local node = built.graph.nodes[id]
    lines[#lines + 1] = string.format("g:%s(%q, %s)", node.kind, id, literal(node.spec))
  end
  if built.graph.one_item_groups then
    lines[#lines + 1] = "g.one_item_groups = " .. literal(built.graph.one_item_groups)
  end
  if built.graph.follows then
    lines[#lines + 1] = "g.follows = " .. literal(built.graph.follows)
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
    result[item] = format_kept(rate)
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
  -- (each side on its own, not core/flow.lua's node_edges: this runs for every node of every lane while the figures are finished, and building
  -- both lists each time is work it does not need)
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
  -- (put there by a machine but not flowing: counted as a little, so that what does flow still comes first)
  local function a_little(here, item)
    if not here[item] or here[item] <= 0 then
      here[item] = 0.001
    end
  end
  for _, segment in ipairs(built.list) do
    for lane = 1, 2 do
      local edge = segment.shown and segment.shown[lane] or built.out_edge(segment, lane)
      local result = solution.lanes[edge]
      local here = present[tile_key(segment.x, segment.y)] or {}
      if result then
        for item, rate in pairs(result.up_to or {}) do
          here[item] = (here[item] or 0) + rate
        end
      end
      for item in pairs(put[edge] or {}) do
        a_little(here, item)
      end
      present[tile_key(segment.x, segment.y)] = here
    end
  end
  -- (and what is put on the lanes inside a tile, after its last lane: what spoils standing at a belt end, the copper ore of copper bacteria there)
  for edge, items in pairs(put) do
    local segment = built.edge_segment and built.edge_segment[edge]
    if segment then
      local key = tile_key(segment.x, segment.y)
      local here = present[key] or {}
      for item in pairs(items) do
        a_little(here, item)
      end
      present[key] = here
    end
  end
  -- (and what spoils standing at a belt end all along the belt it stands on: the furnaces of a row beside a belt of copper bacteria that ends past them)
  for _, spoiler in ipairs(built.spoilers or {}) do
    if spoiler.result and spoiler.along then
      for _, segment in ipairs(spoiler.along) do
        local key = tile_key(segment.x, segment.y)
        local here = present[key] or {}
        a_little(here, spoiler.result)
        present[key] = here
      end
    end
  end
  local chosen = {}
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
        local taking = recipes_taking(category)
        for item, rate in pairs(nearby) do
          -- (an item of a quality is smelted at that quality: the furnace's recipe, with it)
          local name, quality = item_key.split(item)
          if taking[name] and rate > best_rate then
            best, best_rate = item_key.of(taking[name], quality), rate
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

-- The seconds one unit of research takes in the figures of labs: what the research of the moment asks for is not known, so it is assumed (the
-- setting; 30 seconds, as the most of the early and middle research).
function flow_graph.lab_unit_seconds()
  local setting = settings.global["lb-lab-unit-seconds"]
  return math.max(1, setting and setting.value or 30)
end

-- How fast a lab researches: its research speed, with its modules and beacons and the force's lab speed research.
function flow_graph.lab_speed(lab)
  local ok, speed = pcall(function()
    local base = lab.prototype.get_researching_speed(lab.quality) or 1
    local effects = lab.effects or {}
    return base * math.max(0.2, 1 + (effects.speed or 0)) * (1 + (lab.force.laboratory_speed_modifier or 0))
  end)
  return ok and speed or 1
end

function flow_graph.build_guessing(surface, area, options)
  local built = flow_graph.build(surface, area)
  local chosen = flow_graph.guess_recipes(built, options)
  if not chosen then
    return built
  end
  return flow_graph.build(surface, area, chosen)
end

-- Whether anything in a graph spoils: a source that puts on an item that does, or a machine that takes or makes one.
function flow_graph.has_spoiling(graph)
  for _, machine in pairs(graph.machines) do
    for item in pairs(machine.outputs) do
      if flow_graph.spoil_seconds(item) then return true end
    end
    for item in pairs(machine.inputs) do
      if flow_graph.spoil_seconds(item) then return true end
    end
  end
  for _, node in pairs(graph.nodes) do
    if node.kind == "source" then
      for item in pairs(node.spec.items or {}) do
        if flow_graph.spoil_seconds(item) then return true end
      end
    end
  end
  return false
end

-- How many items stand for good at the front of a belt's last lane-tile that an inserter takes from: it takes those nearest it, the ones that
-- have just come, and leaves those ahead of them. Measured in 2.1 (the near lane, an inserter on the last tile, plates from a supply): a hand of
-- 1 or 2 left 3 of the tile's 4, 3 left 2, 4 to 6 left 1, 8 none; a bulk inserter with 4 or more none, with 2 three.
function flow_graph.front_standing(hand, name)
  -- (a loader has no hand: it takes all that comes)
  if not hand then
    return 0
  end
  if name and (name:find("bulk", 1, true) or name:find("stack", 1, true)) and hand >= 4 then
    return 0
  end
  if hand <= 2 then
    return 3
  elseif hand == 3 then
    return 2
  elseif hand <= 6 then
    return 1
  end
  return 0
end

-- Where items spoil on their way in a solved graph, as the places to read the design again with (see st.spoil_here): "segment id:lane" ->
-- { item keys }, or nil when nothing does. (A machine whose craft takes an item spoiled is no such place: that stays a warning.)
function flow_graph.spoil_points(built, solution)
  local timed = perf.stages("spoil places") -- (with /lb-profile: how long each part takes)
  local ok, fresh = pcall(freshness.compute, built.graph, solution, flow_graph.spoil_seconds, flow_graph.spoil_result)
  timed("freshness")
  if not (ok and fresh) then
    return nil
  end
  local points = nil
  -- (the edges inserters put items on: what spoils as it comes onto one spoils after the inserter, not before the tile)
  local dropped = {}
  for _, node in pairs(built.graph.nodes) do
    if node.kind == "drop" and node.spec.to then
      dropped[node.spec.to] = true
    end
  end
  -- (a lane standing back from a belt end is the end's: its items spoil there as they stand, see below, not once more where the backed-up lane
  -- has them spoil on their way)
  local standing_stretch = {}
  for _, spoiler in ipairs(built.spoilers or {}) do
    if spoiler.at_end and spoiler.along then
      for _, stretch in ipairs(spoiler.along) do
        standing_stretch[tostring(stretch.id) .. ":" .. tostring(spoiler.lane) .. ":" .. spoiler.item] = true
      end
    end
  end
  for _, spoil in ipairs(fresh.crossings or fresh.spoils) do
    if spoil.lane then
      local segment, lane = built.edge_segment[spoil.lane], built.edge_lane and built.edge_lane[spoil.lane]
      local id = segment and segment.id
      if not id then
        local named, side = spoil.lane:match("^[iop](.+)_(%d)$")
        id, lane = named, tonumber(side)
      end
      -- (only where it stands: bacteria put on a belt to a dead end turn on their way when the end takes what comes as it comes; their
      -- crossing was dropped, and the furnaces beside the belt got no ore)
      local result = solution.lanes[spoil.lane]
      local stands = id and standing_stretch[tostring(id) .. ":" .. tostring(lane) .. ":" .. spoil.item] and result and (result.room or 0) < 1e-3
      if id and lane and not stands then
        points = points or {}
        local key = id .. ":" .. lane .. (dropped[spoil.lane] and ":after" or "")
        points[key] = points[key] or {}
        -- (a part of all of it: as many a second as that part of what the lane carried in this solving, where none had spoiled yet, not the
        -- share of what reaches the place, which the earlier places have thinned: with it the last furnace of a row got the most ore; all that
        -- is left as fast as it comes)
        local part = spoil.part
        if spoil.loop then
          flow_graph.spoils_on_loop = true
        end
        local carried = result and result.flow or {}
        -- (with no part, all of it: as many as the lane carried, not more; a place found on a lane that stands still, eggs on a belt that ends
        -- at a stopped biochamber, took 7.5 a second as a sink of its own and drew the supply's full belt through)
        table.insert(points[key], { item = spoil.item, speed = (part or 1) * (carried[spoil.item] or 0) })
      end
    end
  end
  timed("crossings")
  -- Items standing at a belt end are taken first come, first served by the inserters there: they wait as many seconds as stand there over
  -- what is taken a second, and spoil only if that is longer than they keep. So of those from the inserter nearest the end that takes them back,
  -- as many spoil a second as stand there over their life less what is taken, none when that is less (the eggs of a supply belt that a
  -- biochamber takes from faster than they hatch); those past it stand for good and spoil all the same.
  local taps_of = {} -- segment id .. ":" .. lane -> { tap nodes }
  for _, node in pairs(built.graph.nodes) do
    local machine = node.kind == "tap" and built.graph.machines[node.spec.machine]
    local segment = machine and not machine.spoil and built.edge_segment[node.spec.to]
    local lane = segment and built.edge_lane and built.edge_lane[node.spec.to]
    if lane then
      local key = segment.id .. ":" .. lane
      taps_of[key] = taps_of[key] or {}
      table.insert(taps_of[key], node)
    end
  end
  -- (what a tap node took of an item a second in the solving)
  local function taken_by(node, item)
    local before = solution.lanes[node.spec.from] and solution.lanes[node.spec.from].flow or {}
    local after = solution.lanes[node.spec.to] and solution.lanes[node.spec.to].flow or {}
    return (before[item] or 0) - (after[item] or 0)
  end
  for _, spoiler in ipairs(built.spoilers or {}) do
    if spoiler.at_end and spoiler.parts and spoiler.life and spoiler.along then
      local taken, nearest, taker = 0, nil, nil
      for index, stretch in ipairs(spoiler.along) do
        for _, node in ipairs(taps_of[stretch.id .. ":" .. spoiler.lane] or {}) do
          local took = taken_by(node, spoiler.item)
          if took > 1e-9 then
            taken = taken + took
            if not nearest then
              nearest, taker = index, node
            end
          end
        end
      end
      if nearest then
        local past, waiting = 0, 0
        for index, part in ipairs(spoiler.parts) do
          if index < nearest then
            past = past + part
          else
            waiting = waiting + part
          end
        end
        -- (and the items at the front of its own tile: it takes the ones nearest it, which are those that have just come, so the front ones
        -- stand for good unless its hand is big enough to clear the tile)
        local front = math.min(waiting, flow_graph.front_standing(taker.spec.hand, taker.spec.inserter))
        past, waiting = past + front, waiting - front
        -- (as fresh as they come onto the lane: a supply may put them on part spoiled already)
        -- (the freshest place of the stretch: where they come on, or next to it when a supply's own tile has no figure)
        local arrived = nil
        local on_stretch = {}
        for _, stretch in ipairs(spoiler.along) do
          on_stretch[stretch] = true
        end
        for edge, segment in pairs(built.edge_segment) do
          if on_stretch[segment] and built.edge_lane[edge] == spoiler.lane then
            local value = fresh.lanes[edge] and fresh.lanes[edge][spoiler.item]
            if value and (not arrived or value < arrived) then
              arrived = value
            end
          end
        end
        arrived = arrived or 0
        local life_left = spoiler.life * math.max(0, 1 - arrived)
        -- (those that stand for good are each replaced, when one spoils, by the next that comes: one that has waited its way up the queue
        -- already, as old as the items where the inserter takes them. Counted as fresh, the eggs at the front of a supply belt that a biochamber
        -- takes 0.026 a second from hatched half as often as in the game: 3 standing, 13 waiting behind them, half their 900 s gone)
        local at_front = fresh.lanes[taker.spec.from] and fresh.lanes[taker.spec.from][spoiler.item] or arrived
        local standing = spoiler.life * math.max(0.1, 1 - math.max(arrived, at_front))
        points = points or {}
        points["end:" .. spoiler.segment .. ":" .. spoiler.lane .. ":" .. spoiler.item] = {
          { item = spoiler.item, speed = past / standing + math.max(0, waiting - taken * spoiler.life) / spoiler.life } }
        -- What spoils while it waits stands where the inserters take from, and they take only what their machine uses: unless something along
        -- the lane takes what it turns into (a filter inserter taking spoilage away), each item that spoils there takes one of the places they
        -- reach for good, until none is left and the lane stops (measured: the nutrients a biochamber burns, on a belt that ends at it, waited
        -- longer than they keep while the chamber stood with its output full; their spoilage filled the tile, and the chamber never ran again).
        -- Eggs that hatch leave nothing behind.
        local result_taken = spoiler.result == nil
        for _, stretch in ipairs(spoiler.along) do
          for _, node in ipairs(taps_of[stretch.id .. ":" .. spoiler.lane] or {}) do
            if spoiler.result and taken_by(node, spoiler.result) > 1e-9 then
              result_taken = true
            end
          end
        end
        if not result_taken and waiting > 1e-9 and taken * life_left < waiting then
          points["lock:" .. spoiler.segment .. ":" .. spoiler.lane] = true
        end
      end
      -- (a locked lane stands still, all of it spoiled: nothing more comes to spoil there)
      if spoiler.at_end and (spoiler.locks or (points and points["lock:" .. spoiler.segment .. ":" .. spoiler.lane])) then
        points = points or {}
        points["lock:" .. spoiler.segment .. ":" .. spoiler.lane] = true
        points["end:" .. spoiler.segment .. ":" .. spoiler.lane .. ":" .. spoiler.item] = { { item = spoiler.item, speed = 1e-6 } }
      end
    end
  end
  timed("belt ends")
  -- What spoils in a machine's input: its inserters keep it filled to about as many crafts as freshness.buffered_crafts says, and the items of one
  -- kind there share one slot, which ages as a whole and spoils all at once when it is as old as they keep (the 8 mash of a biochamber that has
  -- no nutrients turned to spoilage together every 3 minutes, and were put in again). What they turn into goes into the output (measured: not
  -- the trash slots), where the inserters that take its products take it too; with none that can, it stays, and the inserters bring no more
  -- (the input stood empty after the first 8). Nothing is put in again until the output is empty, and what comes in while the slot fills keeps
  -- it younger: a cycle is the time they keep, half the filling and the emptying (30 mash of a bioflux chamber with no jelly: 180 s, 16 and 36,
  -- 0.129 a second; the game 0.13). A machine that crafts slowly keeps them longer, the slot growing younger by what it takes (with c taken a
  -- second, H held and L their life: H / c times -ln(1 - cL/H) instead of L), and none spoil once it takes them faster than they spoil. Not
  -- the ingredient that holds it back: of that the slot is nearly empty. Its fuel too, if an inserter brings it and it spoils: 5 nutrients
  -- in a biochamber (measured), over their 5 minutes. Items taken from where they stand at a belt end are counted for their whole life: their
  -- place on the belt is counted there already, and the egg slot of a chamber fed from such a belt added only what it holds over 15 minutes.
  local FUEL_HELD = 5
  local made_of = {}
  for _, made in pairs(built.machines or {}) do
    made_of[made.id] = made
  end
  local carries, empties = {}, {} -- machine id -> the taps that bring it items, and the drops that take its products
  for _, node in pairs(built.graph.nodes) do
    if node.kind == "tap" and node.spec.machine and not (node.spec.only and next(node.spec.only) == nil) then
      carries[node.spec.machine] = carries[node.spec.machine] or {}
      table.insert(carries[node.spec.machine], node)
    elseif node.kind == "drop" and node.spec.machine then
      empties[node.spec.machine] = empties[node.spec.machine] or {}
      table.insert(empties[node.spec.machine], node)
    end
  end
  local function rate_of(nodes, item)
    local sum = 0
    for _, node in ipairs(nodes or {}) do
      if not node.spec.only or node.spec.only[item] then
        if not node.spec.rate or node.spec.rate >= 1e5 then
          return nil
        end
        sum = sum + node.spec.rate
      end
    end
    return sum > 1e-9 and sum or nil
  end
  for id, machine in pairs(built.graph.machines) do
    local made = made_of[id]
    local result = solution.machines[id]
    if made and made.recipe and not machine.spoil and not machine.store and not machine.spill and carries[id] and result then
      local count = machine.count or 1
      local max = result.max or machine.max or 0
      local each = (result.crafts or 0) / count
      local crafts_held = freshness.buffered_crafts(max > 1e-9 and count / max or nil)
      local fuel = made.burner and spoiling_fuel(made.burner.categories)
      for item, amount in pairs(machine.inputs) do
        local life = flow_graph.spoil_seconds(item)
        local brought, arrived, standing = false, nil, false
        for _, node in ipairs(carries[id]) do
          if not node.spec.only or node.spec.only[item] then
            brought = true
            local value = fresh.lanes[node.spec.from] and fresh.lanes[node.spec.from][item]
            if value and (not arrived or value < arrived) then
              arrived = value
            end
            local segment, side = built.edge_segment[node.spec.from], built.edge_lane and built.edge_lane[node.spec.from]
            if segment and standing_stretch[tostring(segment.id) .. ":" .. tostring(side) .. ":" .. item] then
              standing = true
            end
          end
        end
        local is_fuel = fuel and fuel.name == item
        if life and brought and amount > 0 and result.limited_by ~= "input:" .. item then
          local held = is_fuel and FUEL_HELD or crafts_held * amount
          local taken = each * amount -- a second, one machine
          local keeps = life * math.max(0, 1 - ((not standing and arrived) or 0))
          local share = keeps > 1e-9 and taken * keeps / held or 0
          local cycle = nil
          if keeps <= 1e-9 then
            cycle = nil
          elseif taken <= 1e-9 then
            cycle = keeps
          elseif share < 1 then
            cycle = held / taken * -math.log(1 - share)
          end
          if cycle then
            local filling = rate_of(carries[id], item)
            local spoils_into = flow_graph.spoil_result(item)
            local emptying = spoils_into and rate_of(empties[id], spoils_into)
            cycle = cycle + (filling and held / filling / 2 or 0) + (emptying and held / emptying or 0)
            local speed = count * held / cycle
            if speed > 1e-6 then
              points = points or {}
              points["leak:" .. id .. ":" .. item] = { { item = item, speed = speed } }
            end
          end
        end
      end
    end
  end
  timed("machines")
  -- A chest is filled and emptied at one slot: its inserters put into the first slot with room and take from the last that holds something.
  -- Once it stands full, all its other slots stand for good: what spoils there into something stays, and what hatches leaves its slot empty,
  -- which is filled again (measured: 31 stacks of eggs in an iron chest stood while the 32nd went through; they hatched, about 0.6 a second).
  -- So a full chest of what hatches takes as many a second as its other slots hold over their life. Full: the lane that feeds it stands
  -- backed up behind its inserter.
  for id, hold in pairs(built.chest_hold or {}) do
    local machine = built.graph.machines[id]
    local item = machine and next(machine.inputs)
    local life = item and flow_graph.spoil_seconds(item)
    if life and carries[id] then
      local full, arrived, standing = false, nil, false
      for _, node in ipairs(carries[id]) do
        local lane = solution.lanes[node.spec.from]
        local declared = built.graph.edges[node.spec.from]
        local capacity = (lane and lane.capacity) or (declared and declared.capacity) or 0
        if lane and lane.room ~= nil and lane.room <= 1e-6 * math.max(1, capacity)
            and (lane.total or 0) < (lane.up_to_total or lane.total or 0) * (1 - 1e-3) then
          full = true
        end
        local segment, side = built.edge_segment[node.spec.from], built.edge_lane and built.edge_lane[node.spec.from]
        if segment and standing_stretch[tostring(segment.id) .. ":" .. tostring(side) .. ":" .. item] then
          full = true
          standing = true
        end
        local value = fresh.lanes[node.spec.from] and fresh.lanes[node.spec.from][item]
        if value and (not arrived or value < arrived) then
          arrived = value
        end
      end
      -- (taken from where they stand at a belt end: for their whole life, as for a machine above)
      local keeps = life * math.max(0, 1 - ((not standing and arrived) or 0))
      if full and keeps > 1e-9 then
        points = points or {}
        points["leak:" .. id .. ":" .. item] = { { item = item, speed = hold.items / keeps } }
      end
    end
  end
  return points
end

-- How many rounds of guessing furnace recipes there are at most (a chain of furnaces, each smelting what the one before makes).
local GUESS_ROUNDS = 3

-- (a copy of the solving's options, for a solving of its own)
local function options_copy(options)
  local copy = {}
  for key, value in pairs(options or {}) do
    copy[key] = value
  end
  return copy
end

-- The reading of an area for solving, in steps (`reader.step(budget)` until it says true, then `reader.built`, or `reader.early` when there is
-- nothing to solve because the design is too large). The same as `prepare`, which is this in one go. A furnace that has not smelted yet is
-- guessed from a solving of the first graph, which is one stretch of work (it happens only for furnaces without a recipe).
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
  local spoil_checked, spoil_job = false, nil -- (the round that finds where items spoil on their way: see below)
  local spoil_found = nil -- (the places it found, kept when the design is read again)
  local spoil_rounds = 0
  local timed = perf.stages("reading a design") -- (with /lb-profile: how long each round of the guessing and the spoil solving took)
  -- How far the reading is, 0 to 1 (the phases of the builder; a second pass comes when recipes were guessed).
  -- (within a phase, the steps it has taken so far move it on towards the next a little, ever less: a long phase, the items of a large design,
  -- stood still on the bar for seconds)
  local seen_phase, phase_steps = nil, 0
  function reader.progress()
    if builder.phase ~= seen_phase then
      seen_phase, phase_steps = builder.phase, 0
    end
    local creep = 1 - 1 / (1 + phase_steps / 20)
    local part = builder.count > 0 and math.min(1, (builder.phase - 1 + 0.9 * creep) / builder.count) or 0
    return guessed and (0.5 + 0.5 * part) or (0.5 * part)
  end
  -- (which phase of the reading is next, for timing it: see flow/variants.lua)
  function reader.phase()
    return (guessed and "again " or "") .. (guessing and "guessing" or tostring(builder.phase))
  end
  -- `solve_budget`: the units of the solving the furnaces are guessed from that a step may do (as the main solving has a tick; the budget of the
  -- reading is worth some forty of them, and with it the guessing of a smelter array took thirty seconds).
  function reader.step(budget, solve_budget)
    reader.steps = reader.steps + 1
    phase_steps = phase_steps + 1
    if not builder.step(budget) then
      return false
    end
    local built = builder.result
    if not guessed then
      if #built.pending > 0 then
        if not guessing then
          -- (a quick estimate is enough to see which items reach which furnace: what the lanes could carry is what the recipes are guessed from, not
          -- how much the machines settle at. The full solving here, before the real one, was the most of a smelting design's wait)
          local quick = options_copy(options)
          quick.quick, quick.cache = true, nil
          if storage.lb and storage.lb.dump_spoil_rounds then
            helpers.write_file("guess_round_" .. (rounds + 1) .. "_" .. spoil_rounds .. ".lua", flow_graph.dump_built(built), false)
          end
          local ok, job = pcall(flow.job, built.graph, quick)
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
          timed("guessing round " .. rounds)
          local added = false
          for unit, recipe in pairs(chosen or {}) do
            if not known[unit] then
              known[unit], added = recipe, true
            end
          end
          if added then
            -- (read again with what is known; a further round only when furnaces are still left without a recipe)
            builder = flow_graph.builder(surface, area, known, spoil_found)
            if rounds >= GUESS_ROUNDS then
              guessed = true
            end
            return false
          end
        end
      end
      guessed = true
    end
    -- Items that spoil on their way (a long belt, one that backs up) turn into what they spoil into where they do: a quick solving says where
    -- that is, by how spoiled each item is along the lanes, and the design is read again with those places (see st.spoil_here). Once.
    if not spoil_checked then
      if spoil_job == nil then
        spoil_job = false
        if flow_graph.has_spoiling(built.graph) then
          local quick = options_copy(options)
          -- (the full solving: how old items are hangs on how fast the machines take them, which the quick one does not settle; it had the mash
          -- of a dead-end belt fresh, and the copper bacteria made of it never spoiled on their way, as they do)
          quick.cache = nil
          -- (for the tools: each spoil round's graph written out, to solve it away from the game)
          if storage.lb and storage.lb.dump_spoil_rounds then
            helpers.write_file("spoil_round_" .. (spoil_rounds + 1) .. ".lua", flow_graph.dump_built(built), false)
          end
          local ok, job = pcall(flow.job, built.graph, quick)
          spoil_job = ok and job or false
        end
      end
      if spoil_job then
        local ok, done = pcall(spoil_job.run, spoil_job, budget == math.huge and math.huge or (solve_budget or budget))
        if ok and not done then
          return false
        end
        timed("spoil solving " .. (spoil_rounds + 1))
        flow_graph.spoils_on_loop = false
        local points = ok and spoil_job.result and flow_graph.spoil_points(built, spoil_job.result) or nil
        spoil_job, spoil_checked = nil, true
        local count = 0
        for _ in pairs(points or {}) do
          count = count + 1
        end
        timed("spoil round " .. (spoil_rounds + 1) .. ", " .. count .. " places")
        -- (a lane that locks stops the machines it fed, and what they took no longer goes: the places are found once more on the graph with
        -- the lock, a few times while new ones turn up. A lock found stays.)
        -- (so is a machine whose input spoils: what it takes no longer goes on, and what it turns into comes out of it. One found stays, with
        -- what the latest solving says it takes: the first, before any belt end's standing items were found, had eggs taken from where they
        -- stand count for what was left of their life, not all of it)
        local new_lock = false
        for key in pairs(points or {}) do
          local kind = key:sub(1, 5)
          if (kind == "lock:" or kind == "leak:") and not (spoil_found and spoil_found[key]) then
            new_lock = true
          end
        end
        for key, value in pairs(spoil_found or {}) do
          local kind = key:sub(1, 5)
          if kind == "lock:" or (kind == "leak:" and not (points and points[key])) then
            points = points or {}
            points[key] = value
          end
        end
        spoil_rounds = spoil_rounds + 1
        -- (and once more after the first when something spoils on a loop of belts: how many it holds hangs on where what it spoils into is taken
        -- off, by filter inserters that are there only once it is known to be on the loop; a ring of 36 tiles read 0.40 where the game spoils
        -- 0.35 a second, read again 0.36)
        if (new_lock or (flow_graph.spoils_on_loop and spoil_rounds == 1)) and spoil_rounds < 4 then
          spoil_checked = false
        end
        if points then
          spoil_found = points
          builder = flow_graph.builder(surface, area, known, points)
          -- (what spoils on the way turns into what furnaces further on take, which no lane carried when their recipes were guessed: guessed
          -- once more, with it, a furnace row beside a long belt of copper bacteria made of old mash)
          if #built.pending > 0 then
            guessed, rounds = false, math.max(rounds, GUESS_ROUNDS - 1)
          end
          return false
        end
      end
      spoil_checked = true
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

-- What holds each machine of a solved graph back, in one go (see flow/flow_explain.lua for the stepper).
local function diagnose(built, solution)
  local stepper = diagnoser(built, solution)
  while not stepper.step() do
  end
  return stepper.diagnosis, stepper.links_of
end

-- The answer in tiles and machines, from the graph and what the solver found.
-- `light`: only what an account of the design needs (the figures at its supplies and drains, its machines' crafts, its fluid drains), not every tile,
-- the caps at the ends of belts or why each machine does less than it could (see flow/variants.lua: a copy worked out in the background).
function flow_graph.finish(built, solution, light, diagnosed)
  -- (what a rocket silo sends up, a second, by item: what its loadings take)
  local function cargo_of(machine)
    if not machine.cargo then
      return nil
    end
    local list = {}
    for _, load in ipairs(machine.cargo) do
      local result = solution.machines[load.id]
      list[#list + 1] = { item = load.item, rate = result and math.floor(result.crafts * load.per_rocket * 1000 + 0.5) / 1000 or 0,
        per_rocket = load.per_rocket }
    end
    return list
  end
  -- How spoiled the items are where they go (nil when nothing in the design spoils; a failure leaves the figures without it).
  local timed = perf.stages("finishing the figures") -- (with /lb-profile)
  local ok_fresh, fresh = pcall(freshness.compute, built.graph, solution, flow_graph.spoil_seconds, flow_graph.spoil_result)
  timed("freshness")
  if not ok_fresh then
    log("living-blueprints: freshness failed: " .. tostring(fresh))
    fresh = nil
  end
  local tiles = {}
  for _, segment in ipairs(built.list) do
    if light and not IS_SUPPLY[segment.entity.name] then
      goto next_segment
    end
    local entry = {}
    for lane, name in ipairs({ "left", "right" }) do
      local edge = segment.shown and segment.shown[lane] or built.out_edge(segment, lane)
      local lane_result = solution.lanes[edge]
      entry[name] = lane_result and { flow = rounded(lane_result.flow), up_to = rounded(lane_result.up_to) } or { flow = {}, up_to = {} }
      -- (how spoiled each item that spoils is as it leaves the tile: 0 fresh, 1 spoiled)
      local spoiled = fresh and fresh.lanes[edge]
      if spoiled and next(spoiled) then
        local kept = {}
        for item, value in pairs(spoiled) do
          if (entry[name].flow[item] or 0) > 0 then
            kept[item] = math.floor(value * 10000 + 0.5) / 10000
          end
        end
        entry[name].spoiled = next(kept) and kept or nil
      end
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
  -- Whether inserters take from the belt that leads to an end, back along it to where belts join (a splitter's half included): a belt that only
  -- brings things to inserters, and ends after them, is no dead end when nothing is left at its end.
  local function emptied_by_inserters(segment)
    local seen = {}
    while segment and not seen[segment] do
      seen[segment] = true
      if segment.picked_from or (segment.taps and #segment.taps > 0) then
        return true
      end
      if #segment.feeders ~= 1 or (segment.entity.valid and segment.entity.type == "splitter") then
        return false
      end
      segment = segment.feeders[1]
    end
    return false
  end
  local ends = {}
  for _, segment in ipairs(built.ends) do
    -- (whether it ends in a drain, a supply with nothing chosen: the end of any other belt is a dead end, said so even when nothing could arrive,
    -- but for one that inserters empty)
    ends[#ends + 1] = { key = tile_key(segment.x, segment.y), x = segment.x, y = segment.y, direction = segment.direction,
      drain = segment.entity.valid and IS_SUPPLY[segment.entity.name] or nil, emptied = emptied_by_inserters(segment) or nil }
  end
  local machines = {}
  local ok_diagnosis, diagnosis, links_of = false, nil, nil
  if diagnosed then
    -- (worked out before, in steps: see flow_graph.finisher)
    ok_diagnosis, diagnosis, links_of = true, diagnosed.diagnosis, diagnosed.links_of
  elseif not light then
    timed("before the diagnosis")
    ok_diagnosis, diagnosis, links_of = pcall(diagnose, built, solution)
    timed("diagnosis")
  end
  links_of = ok_diagnosis and links_of or {}
  diagnosis = ok_diagnosis and diagnosis or {}
  -- (a recycler: how busy it is, from what its recipes take of its time, and what it recycles a second, by item, from its recipes; what one second of its work takes and gives,
  -- for what it could do at full speed; what holds it back is what it waits for, the item it gets least of)
  local function recycler_report(machine)
    local recycles, takes, gives = {}, {}, {}
    -- (its seconds of work a second: what its recipes take of its time)
    local busy = 0
    for _, sub in ipairs(machine.subs) do
      local done = solution.machines[sub.id]
      local spec = built.graph.machines[sub.id]
      busy = busy + (done and done.crafts or 0) * (spec and spec.inputs[flow_graph.TIME] or 0)
    end
    local top, top_rate = nil, -1
    for _, sub in ipairs(machine.subs) do
      local done = solution.machines[sub.id]
      local crafts = done and done.crafts or 0
      local rate = crafts * sub.per_craft
      recycles[#recycles + 1] = { item = sub.item, rate = math.floor(rate * 1000 + 0.5) / 1000, recipe = sub.recipe }
      if rate > top_rate then
        top, top_rate = sub, rate
      end
      local spec, made_by = built.graph.machines[sub.id], built.graph.machines[sub.follower]
      if spec and made_by and busy > 1e-9 then
        for item, count in pairs(spec.inputs) do
          if item ~= flow_graph.TIME then
            takes[item] = (takes[item] or 0) + count * crafts / busy
          end
        end
        for item, count in pairs(made_by.outputs) do
          gives[item] = (gives[item] or 0) + count * made_by.bonus * crafts / busy
        end
      end
    end
    table.sort(recycles, function(a, b) return a.rate > b.rate or (a.rate == b.rate and a.item < b.item) end)
    local limited_by = nil
    -- (held back because what it makes has no room, or locked up by that: see flow.job)
    local held, locked, trapped_item = nil, nil, nil
    for _, sub in ipairs(machine.subs) do
      local done = solution.machines[sub.id]
      local spec = built.graph.machines[sub.id]
      if spec and spec.trapped then
        trapped_item = trapped_item or spec.trapped
      end
      if done and done.locked then
        locked = locked or done.locked
      elseif done and type(done.limited_by) == "string" and done.limited_by:sub(1, 7) == "output:" then
        held = held or done.limited_by
      end
    end
    if locked or trapped_item then
      limited_by = "output:" .. (locked or trapped_item)
    elseif busy < machine.speed * 0.999 then
      limited_by = held or (top and ("input:" .. top.item)) or nil
    end
    return recycles, top and top.recipe or nil, limited_by, busy > 1e-9 and takes or nil, busy > 1e-9 and gives or nil, busy, locked
  end
  local locked_machines = {}
  -- (which machines are joined to which: a diagnosis looks for causes only among its own, see root_cause)
  local groups = flow.machine_groups(built.graph)
  for _, machine in pairs(built.machines) do
    local result = solution.machines[machine.id]
    if machine.entity.valid and machine.recycler then
      local recycles, recipe, limited_by, takes, gives, busy, locked = recycler_report(machine)
      -- (its recipes are machines of the graph, each with a follower that puts down what it makes: the diagnosis names those, and they are all
      -- this recycler; what they depend on is what it depends on)
      local parts, links, seen = {}, {}, {}
      for _, sub in ipairs(machine.subs) do
        parts[#parts + 1] = sub.id
        parts[#parts + 1] = sub.follower
      end
      for _, part in ipairs(parts) do
        for _, link in ipairs(links_of[part] or {}) do
          if not seen[link] then
            seen[link] = true
            links[#links + 1] = link
          end
        end
      end
      table.sort(links)
      if locked then
        locked_machines[#locked_machines + 1] = { item = locked, kind = "locked", x = machine.entity.position.x, y = machine.entity.position.y }
      end
      machines[#machines + 1] = { id = machine.id, name = machine.entity.name, recipe = recipe, recycler = true, recycles = recycles,
        x = machine.entity.position.x, y = machine.entity.position.y,
        crafts = math.floor(busy * 1000 + 0.5) / 1000, max = math.floor(machine.speed * 1000 + 0.5) / 1000,
        limited_by = limited_by, height = machine.entity.prototype.tile_height or 1, takes = takes, gives = gives,
        group = machine.subs[1] and groups[machine.subs[1].id] or nil, parts = parts, links = #links > 0 and links or nil }
    elseif machine.entity.valid then
      machines[#machines + 1] = { id = machine.id, name = machine.entity.name, recipe = machine.recipe, quality = machine.quality,
        x = machine.entity.position.x, y = machine.entity.position.y,
        crafts = result and math.floor(result.crafts * 1000 + 0.5) / 1000 or 0, max = result and math.floor(result.max * 1000 + 0.5) / 1000 or 0,
        limited_by = result and result.limited_by or nil, height = machine.entity.prototype.tile_height or 1,
        diagnosis = diagnosis[machine.id], links = links_of[machine.id], rocket_parts = machine.rocket_parts, parts_per_craft = machine.parts_per_craft,
        cargo = cargo_of(machine),
        -- (what one craft takes and gives, productivity counted: for what the machines could do at full speed, see gui.shown_rates)
        takes = built.graph.machines[machine.id] and built.graph.machines[machine.id].inputs,
        gives = built.graph.machines[machine.id] and built.graph.machines[machine.id].outputs, group = groups[machine.id] }
    end
  end
  -- A belt end that locks (see flow_graph.spoil_points): the machines that go without its item are told so, where the solving only finds that
  -- nothing brings it. (A nutrient belt whose end stood, burnt by nothing that ran, told all the biochambers it fed that no nutrients came, where
  -- in the game the nutrients came, stood and spoiled, and the chambers burnt out.)
  local locked_ends = {}
  for _, spoiler in ipairs(built.spoilers or {}) do
    if spoiler.locks and not locked_ends[spoiler.item] then
      locked_ends[spoiler.item] = { x = spoiler.x, y = spoiler.y }
    end
  end
  if next(locked_ends) then
    for _, entry in ipairs(machines) do
      local found = entry.diagnosis
      local items = found and found.kind == "missing" and found.items or {}
      for _, item in ipairs(items) do
        local place = locked_ends[item]
        if place then
          entry.diagnosis = { kind = "locked_end", item = item, at = place.x and { place } or nil,
            roots = { { kind = "locked_end", item = item, at = place.x and { place } or {}, sources = {} } } }
          break
        end
      end
    end
  end
  -- A machine whose slow inserter takes from the inner lane of a curve (see curve_blind_lane) gets only what backs up from the belt's end there, and
  -- below full speed that is what holds it back: told so, whatever else the solving found to follow from it (an egg biochamber whose eggs went by
  -- to the science chamber at the belt end; with no eggs it stopped, and then its nutrients stood and spoiled).
  local blind_of = {}
  for _, node in pairs(built.graph.nodes) do
    local spec = node.kind == "tap" and node.spec
    if spec and spec.standing and spec.blind_items and #spec.blind_items > 0 and not blind_of[spec.machine] then
      blind_of[spec.machine] = spec
    end
  end
  for _, entry in ipairs(machines) do
    local spec = blind_of[entry.id]
    if spec and (entry.max or 0) > 0 and (entry.crafts or 0) < 0.99 * entry.max then
      local place = spec.at and { x = spec.at.x, y = spec.at.y } or nil
      entry.diagnosis = { kind = "curve_blind", item = spec.blind_items[1], inserter = spec.inserter, at = place and { place } or nil,
        roots = { { kind = "curve_blind", item = spec.blind_items[1], at = place and { place } or {}, sources = {} } } }
    end
  end
  -- How much of the heat of each heat network its heat exchangers take, on its reactors: a reactor burns its fuel all the same, so heat not taken
  -- is fuel lost.
  local by_id = {}
  for _, entry in ipairs(machines) do by_id[entry.id] = entry end
  for _, network in ipairs(built.heat_networks or {}) do
    local made, used = 0, 0
    for _, maker in ipairs(network.makers) do
      made = made + ((solution.machines[maker.id] or {}).crafts or 0) * maker.heat
    end
    for _, user in ipairs(network.users) do
      used = used + ((solution.machines[user.id] or {}).crafts or 0) * user.heat
    end
    for _, maker in ipairs(network.makers) do
      if by_id[maker.id] then
        by_id[maker.id].heat_used = made > 0 and math.min(1, used / made) or 0
        by_id[maker.id].heat_made = made
      end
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
  -- What the infinity pipes and pumps give each fluid network: what its machines take of the fluid, less what its machines make of it (no more than
  -- the sources are set to). A fluid a second, by fluid, with no position: the pipes of a network share it.
  local fluid_supplied = {}
  local function done_of(id, side, fluid)
    local spec, done = built.graph.machines[id], solution.machines[id]
    if not (spec and done) then
      return 0
    end
    return (done.crafts or 0) * ((spec[side] or {})[fluid] or 0) * (side == "outputs" and (spec.bonus or 1) or 1)
  end
  for _, source in ipairs(built.fluid_sources or {}) do
    local taken = 0
    for _, id in ipairs(source.consumers) do
      taken = taken + done_of(id, "inputs", source.fluid)
    end
    for _, id in ipairs(source.producers) do
      taken = taken - done_of(id, "outputs", source.fluid)
    end
    taken = math.max(0, source.cap and math.min(taken, source.cap) or taken)
    fluid_supplied[source.fluid] = (fluid_supplied[source.fluid] or 0) + math.floor(taken * 1000 + 0.5) / 1000
  end
  local unsettled = false
  for _, note in ipairs(solution.notes or {}) do
    unsettled = unsettled or note.kind == "unsettled"
  end
  -- Items that are put where nothing takes them away (see flow.trap), with where: the inserter's tile, or the machine.
  local trapped, trapped_at = {}, {}
  for _, entry in ipairs(built.graph.trapped or {}) do
    local x, y
    if entry.where then
      local tx, ty = tostring(entry.where):match("^(-?[%d.]+),(-?[%d.]+)$")
      x, y = tonumber(tx), tonumber(ty)
      x, y = x and x + 0.5, y and y + 0.5
    elseif entry.machine then
      local base = entry.machine:match("^(.-)_") or entry.machine
      for _, machine in pairs(built.machines or {}) do
        if (machine.id == entry.machine or machine.id == base) and machine.entity and machine.entity.valid then
          x, y = machine.entity.position.x, machine.entity.position.y
        end
      end
    end
    -- (one label a place: a recycler's recipes are machines of their own, and each that is stopped would say so)
    local key = x and y and (x .. "," .. y .. "," .. entry.kind)
    if key and not trapped_at[key] then
      trapped_at[key] = true
      trapped[#trapped + 1] = { item = entry.item, kind = entry.kind, x = x, y = y }
    end
  end
  for _, entry in ipairs(locked_machines) do
    trapped[#trapped + 1] = entry
  end
  -- Where an item spoils on its way through the design (see core/freshness.lua): the belt tile it spoils on, or the machine that holds it until it does.
  local spoils = nil
  if fresh and #fresh.spoils > 0 then
    spoils = {}
    local segment_of = {}
    for _, segment in ipairs(built.list) do
      segment_of[built.out_edge(segment, 1)], segment_of[built.out_edge(segment, 2)] = segment, segment
    end
    for _, entry in ipairs(fresh.spoils) do
      local x, y
      local segment = entry.lane and (segment_of[entry.lane] or (built.edge_segment or {})[entry.lane])
      if segment then
        x, y = segment.x, segment.y
      elseif entry.machine then
        for _, machine in pairs(built.machines or {}) do
          if machine.id == entry.machine and machine.entity and machine.entity.valid then
            x, y = machine.entity.position.x, machine.entity.position.y
          end
        end
      end
      spoils[#spoils + 1] = { item = entry.item, x = x, y = y, machine = entry.machine and true or nil }
    end
  end
  -- Where items spoil as they stand or go (see st.spoil_here): what into, how many a second; an egg that hatches is a warning.
  local spoiling = nil
  for _, spoiler in ipairs(built.spoilers or {}) do
    local crafts = solution.machines[spoiler.id] and solution.machines[spoiler.id].crafts or 0
    if crafts > 1e-6 then
      spoiling = spoiling or {}
      spoiling[#spoiling + 1] = { item = spoiler.item, result = spoiler.result, hatches = spoiler.hatches or nil, x = spoiler.x, y = spoiler.y,
        rate = crafts, at_end = spoiler.at_end or nil, in_machine = spoiler.in_machine or nil }
    end
  end
  return { tiles = tiles, ends = ends, machines = machines, fluid_ends = fluid_ends, fluid_supplied = fluid_supplied, notes = built.notes, lost = solution.lost, unsettled = unsettled,
    approximate = unsettled or #solution.lost > 0, iterations = solution.iterations, open_ends = built.open_ends, trapped = trapped, spoils = spoils,
    spoiling = spoiling }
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
          log("living-blueprints: the diagnosis failed: " .. tostring(made))
          diagnosed = { failed = true }
          return false
        end
        stepper = made
        return false
      end
      local ok, done = pcall(stepper.step)
      if not ok then
        log("living-blueprints: the diagnosis failed: " .. tostring(done))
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
  local timed = perf.stages("solving a design") -- (with /lb-profile)
  if storage.lb and storage.lb.dump_spoil_rounds then
    helpers.write_file("final.lua", flow_graph.dump_built(prepared.built), false)
  end
  timed("read")
  local ok, solution = pcall(flow.solve, prepared.built.graph, options)
  timed("solved")
  if not ok then
    return { error = tostring(solution), notes = prepared.built.notes }
  end
  local result = flow_graph.finish(prepared.built, solution)
  timed("finished")
  return result
end

return flow_graph
