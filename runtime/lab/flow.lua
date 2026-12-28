local shared = require("runtime.lab.shared")
local lab = shared.lab
local flow_graph = require("runtime.flow.flow_graph")
local item_key = require("runtime.base.item_key")
local flow_core = require("core.flow")
local perf = require("runtime.base.perf")
local root_cause = require("runtime.flow.root_cause")
local format_rate = require("runtime.base.format").rate
local format_kept = require("runtime.base.format").kept
local words = require("runtime.base.words")
local flat = words.flat

local ARRIVING = { r = 1, g = 1, b = 1 }
local UP_TO = { r = 0.62, g = 0.62, b = 0.62 }
local DEAD_END = { r = 1, g = 0.6, b = 0.4 }

local open_of, state_root = shared.open_of, shared.state_root

local function number(rate)
  -- (a slow belt says 0.033/s, not 0/s: two significant digits below one, see format.rate)
  if rate > 0 and rate < 1 then
    return format_rate(rate)
  end
  local text = string.format("%.1f", rate)
  return (text:gsub("%.0$", ""))
end

-- Both lanes of a belt end added up: item key -> rate.
local function lanes_sum(left, right)
  local sum = {}
  for _, lane in ipairs({ left, right }) do
    for item, rate in pairs(lane) do
      sum[item] = (sum[item] or 0) + rate
    end
  end
  return sum
end

-- How many items a line names before the rest is only counted: more did not fit on a belt's end and could not be read.
local LINE_ITEMS = 3

-- "[item=iron-plate] 2.5/s  [item=copper-plate] 3/s", the most plentiful item first, all lanes together. The qualities of an item are added up,
-- with a mark that there are several (each is in the window of the supply or drain at that end, see gui.open_object_window), and past three items
-- the rest is "+ 4 more". Given how spoiled each lane's items are (item key -> 0 fresh .. 1 spoiled, see core/freshness.lua), an item that
-- spoils also says how fresh it is, on average over what both lanes bring: "[item=nutrients] 2.3/s (56 % fresh)".
local function line_of(left, right, spoiled_left, spoiled_right)
  local sum = lanes_sum(left, right)
  local by_name, qualities, spoil = {}, {}, {}
  for lane_index, lane in ipairs({ left, right }) do
    local spoiled = lane_index == 1 and spoiled_left or spoiled_right
    for key, rate in pairs(lane) do
      local s = spoiled and spoiled[key]
      if s and rate > 0 then
        local base = item_key.of((item_key.split(key)), nil)
        local entry = spoil[base] or { rate = 0, sum = 0 }
        entry.rate, entry.sum = entry.rate + rate, entry.sum + rate * s
        spoil[base] = entry
      end
    end
  end
  for key, rate in pairs(sum) do
    local name, quality = item_key.split(key)
    local base = item_key.of(name, nil)
    by_name[base] = (by_name[base] or 0) + rate
    qualities[base] = qualities[base] or {}
    qualities[base][quality or "normal"] = true
  end
  local names = {}
  for item in pairs(by_name) do
    names[#names + 1] = item
  end
  table.sort(names, function(a, b)
    if by_name[a] ~= by_name[b] then
      return by_name[a] > by_name[b]
    end
    return a < b
  end)
  local parts = {}
  for index, item in ipairs(names) do
    if index > LINE_ITEMS then
      parts[#parts + 1] = { "lb.flow-more", #names - LINE_ITEMS }
      break
    end
    local count = 0
    for _ in pairs(qualities[item]) do
      count = count + 1
    end
    local only = count == 1 and next(qualities[item]) or nil
    local icon = item_key.icon(item_key.of(item, only ~= "normal" and only or nil))
    local text = icon .. " " .. number(by_name[item]) .. "/s"
    local part = count > 1 and { "", text, " ", { "lb.flow-qualities", count } } or text
    local fresh = spoil[item]
    if fresh and fresh.rate > 0 then
      local percent = math.max(0, math.floor((1 - fresh.sum / fresh.rate) * 100 + 0.5))
      part = { "", part, " ", { "lb.flow-fresh", percent } }
    end
    parts[#parts + 1] = part
  end
  return words.join(parts, "  ")
end

-- A short text that changes when something that matters to the figures changes without anything being built or removed: a belt turned, a
-- splitter's priority or filter, a recipe, a supply's items. Read a few times a second, so it stays cheap; past a few thousand parts only the
-- count of them is used.
-- (what comes and goes by itself, never a change of the design: a rocket and its cargo pod, items on the ground, smoke)
local PASSING = { "rocket-silo-rocket", "rocket-silo-rocket-shadow", "cargo-pod", "item-entity", "smoke-with-trigger", "particle-source",
  "character-corpse", "corpse", "entity-ghost", "tile-ghost", "highlight-box", "speech-bubble", "flying-text", "projectile", "beam", "explosion",
  "sticker", "fire", "stream", "item-request-proxy", "resource", "proxy-container" }
local PASSING_SET = {}
for _, name in ipairs(PASSING) do
  PASSING_SET[name] = true
end
local OWN_PARTS = { ["lb-supply"] = true, ["lb-supply-underground"] = true, ["lb-infinity-pipe"] = true, ["lb-infinity-pipe-h"] = true, ["lb-platform-hub"] = true,
  ["lb-power-pole"] = true, ["lb-infinity-pipe-under-north"] = true, ["lb-infinity-pipe-under-east"] = true, ["lb-infinity-pipe-under-south"] = true,
  ["lb-infinity-pipe-under-west"] = true }
local SIGNATURE_TYPES = {
  "transport-belt", "underground-belt", "splitter", "loader", "loader-1x1", "linked-belt", "inserter", "assembling-machine", "furnace",
  "infinity-pipe", "infinity-container",
  -- (and what the power figures over the interfaces count: see lab/power.lua)
  "generator", "boiler", "solar-panel", "burner-generator", "electric-pole", "electric-energy-interface", "beacon", "mining-drill",
}
-- (what the signature reads besides: all but those, and the ground)
local OTHER_SKIPPED = { "resource" }
for _, type in ipairs(SIGNATURE_TYPES) do
  OTHER_SKIPPED[#OTHER_SKIPPED + 1] = type
end
local function area_box(area)
  return { { area.left_top.x, area.left_top.y }, { area.right_bottom.x, area.right_bottom.y } }
end

local function signature(surface, area)
  local box = area_box(area)
  local found = surface.find_entities_filtered({ area = box, type = SIGNATURE_TYPES })
  -- (the hand sizes of the editing area's research count too: the inserters move more or less with them)
  local force = shared.editor_force()
  local hands = force and (tostring(force.inserter_stack_size_bonus) .. "," .. tostring(force.bulk_inserter_capacity_bonus)) or ""
  local supplies = surface.find_entities_filtered({ area = box, name = shared.supply.NAMES })
  if #found + #supplies > 4000 then
    return tostring(#found + #supplies) .. "|" .. hands
  end
  local parts = {}
  for _, entity in ipairs(found) do
    local type = entity.type
    -- (the name too: an inserter swapped for a faster one, a belt for another speed, changes the figures)
    -- (and its quality: a better machine works faster; and where it stands: a part moved, taken away and put back within one look, kept the
    -- count of parts and the signature, and the figures of where it stood before were shown on)
    local position = entity.position
    local text = entity.name .. entity.quality.name .. entity.direction .. "@" .. position.x .. "," .. position.y
    if type == "splitter" then
      local ok, priority = pcall(function() return entity.splitter_output_priority .. entity.splitter_input_priority end)
      local filter = entity.splitter_filter
      -- (a filter of a quality alone has no name: changing it changed nothing here, and nothing was worked out again)
      text = text .. (ok and priority or "") .. (filter and (tostring(filter.name) .. tostring(filter.quality) .. tostring(filter.comparator)) or "")
    elseif type == "assembling-machine" then
      local recipe, quality = nil, nil
      if entity.get_recipe then
        recipe, quality = entity.get_recipe()
      end
      text = text .. (recipe and recipe.name or "") .. (quality and quality.name or "")
    elseif type == "furnace" then
      -- (not the recipe: a furnace takes one from the first ore put in, which is no change of the design and was guessed for the figures already;
      -- with it in the key, every furnace of a design set the whole working out going again as it smelted for the first time)
    elseif type == "infinity-pipe" then
      -- (the fluid of an infinity pipe, how full and how hot it is kept, or none: a drain)
      local ok, filter = pcall(function() return entity.get_infinity_pipe_filter() end)
      text = text .. (ok and filter and (filter.name .. tostring(filter.percentage) .. tostring(filter.temperature) .. tostring(filter.mode)) or "")
    elseif type == "infinity-container" then
      local ok, filters = pcall(function() return entity.infinity_container_filters end)
      for _, filter in ipairs(ok and filters or {}) do
        text = text .. filter.name .. tostring(filter.count) .. tostring(filter.mode)
      end
    elseif type == "inserter" then
      text = text .. tostring(entity.inserter_filter_mode) .. tostring(entity.inserter_stack_size_override) .. tostring(entity.use_filters)
      for slot = 1, entity.filter_slot_count do
        local filter = entity.get_filter(slot)
        if filter then
          text = text .. slot .. tostring(filter.name) .. tostring(filter.quality) .. tostring(filter.comparator)
        end
      end
    end
    -- (the modules of a machine, a beacon or a drill)
    if type == "assembling-machine" or type == "furnace" or type == "beacon" or type == "mining-drill" then
      local modules = entity.get_module_inventory()
      for _, stack in ipairs(modules and modules.get_contents() or {}) do
        text = text .. stack.name .. stack.quality .. stack.count
      end
    end
    parts[#parts + 1] = text
  end
  for _, entity in ipairs(supplies) do
    local settings = shared.supply.read(entity)
    local text = entity.direction
    for _, side in ipairs({ "left", "right" }) do
      for _, item in ipairs(settings[side]) do
        text = text .. item.name
      end
      text = text .. "/" .. tostring(settings.rate[side]) .. "/" .. tostring(settings.fresh[side])
    end
    parts[#parts + 1] = text
  end
  -- Everything else that stands there, by what it is and where (pipes, pumps, tanks, chests, the test parts: a pipe turned or swapped changed no
  -- count), with what the editing area keeps for it: how a requester chest or the hub's stand-in is filled, and what it asks for.
  -- (not the hidden ore under the floor, see supply.FLOOR_ORE: a hundred thousand of them in the editing area made each look take 85 ms)
  for _, entity in ipairs(surface.find_entities_filtered({ area = box, type = OTHER_SKIPPED, invert = true })) do
    -- (the mod's own helpers in the editing area, which move about, are no part of anything; its test parts are)
    local own_helper = entity.name:sub(1, 3) == "lb-" and not OWN_PARTS[entity.name]
    if not PASSING_SET[entity.type] and entity.type ~= "character" and not own_helper then
      local position = entity.position
      local text = entity.name .. entity.quality.name .. entity.direction .. "@" .. position.x .. "," .. position.y
      if entity.type == "logistic-container" or entity.name == "lb-platform-hub" then
        local ok, fill = pcall(shared.supply.requester_fill, entity)
        text = text .. tostring(ok and fill)
        pcall(function()
          for _, filter in pairs(entity.get_requester_point().filters or {}) do
            text = text .. filter.name .. tostring(filter.quality) .. tostring(filter.count)
          end
        end)
      end
      parts[#parts + 1] = text
    end
  end
  -- (and where the design is built, see lab.apply_location. Not the research: it catches up in the background after an edit is opened, and each
  -- technology then set the figures working again from the start; the recheck after a change sees what it changes, see lab.flow_step)
  local conditions = {}
  pcall(function()
    for name in pairs(prototypes.surface_property) do
      conditions[#conditions + 1] = name .. "=" .. tostring(surface.get_property(name))
    end
  end)
  table.sort(conditions)
  return table.concat(parts, ",") .. "|" .. hands .. "|" .. table.concat(conditions, ",")
end

-- The signature of a large design is read a band at a time: reading all of it took tens of milliseconds (a stutter every second and a half while a
-- design of thousands of parts was open), a band of a few hundred parts takes a few. Each look reads the next band; the signature is that of the
-- bands as last read, so a change of a setting is seen within a round of the bands (a part built or taken away changes the count, seen at once).
-- The bands are kept with the edit (storage): every machine reads the same band at the same look.
local BAND_PARTS = 250
local function band_area(area, index, bands)
  local top, bottom = area.left_top.y, area.right_bottom.y
  local height = (bottom - top) / bands
  return { left_top = { x = area.left_top.x, y = top + height * (index - 1) },
    right_bottom = { x = area.right_bottom.x, y = index == bands and bottom or top + height * index } }
end

local function rolling_signature(open, surface, area, count)
  local key = area.left_top.x .. ":" .. area.left_top.y .. ":" .. area.right_bottom.x .. ":" .. area.right_bottom.y
  local state = open.flow_bands
  local bands = state and state.key == key and state.bands
  -- (all bands at once the first time, when the editing area moved or grew, and when the design is now of quite another size)
  if not bands or count > bands * BAND_PARTS * 2 or count * 4 < bands * BAND_PARTS then
    bands = math.max(1, math.ceil(count / BAND_PARTS))
    state = { key = key, bands = bands, next = 1, sigs = {} }
    for index = 1, bands do
      state.sigs[index] = signature(surface, band_area(area, index, bands))
    end
    open.flow_bands = state
  else
    local index = state.next
    state.sigs[index] = signature(surface, band_area(area, index, bands))
    state.next = index % bands + 1
  end
  return table.concat(state.sigs, "#")
end

-- The signature as last seen: of the bands of a large design as last read (no part of it read again), of a small one read now.
local function known_signature(open, surface, area)
  local state = open.flow_bands
  if state then
    return table.concat(state.sigs, "#")
  end
  return signature(surface, area)
end

-- What each separate part of a design gave the last time, kept by what it is made of (not saved: it only saves work, the answer and the number
-- of slices are the same with or without it), one per player as a job spans many ticks.
local solve_caches = {}
-- The solving in progress for each player: the coroutine and the graph it was made from. Not saved either: after a load, or on a machine that
-- joined later, it is made again from the graph kept in the save (open.flow_job.graph) and brought to the same point by going through the same
-- number of slices, so that every machine finishes on the same tick.
local running = {}

-- How much of the reading of the world is done in a slice: belt tiles, machines, inserters, one for every forty units of the solving's slice (a unit of
-- reading is worth some forty of solving: with the slice of the solving, a phase of it held a large design's tick up for a sixtieth of a second).
-- The same number for a job's replay.
local READ_PER_SOLVE = 40
-- (how long after the figures of a change they are worked out once more: see lab.flow_step)
local RECHECK_TICKS = 300
-- How much the collection of garbage is moved on after a slice of the solving, in KB (see lab.flow_step).
local GC_STEP_KB = 1024
local function read_units(job)
  return math.max(1, math.min(job.slice, math.floor(job.slice / READ_PER_SOLVE)))
end

local function units_per_tick()
  -- (tests set their own, as a script cannot change a setting)
  if storage.lb and storage.lb.flow_units_override then
    return storage.lb.flow_units_override
  end
  local setting = settings.global["lb-flow-units-per-tick"]
  return setting and setting.value or 0
end

local function solve_options(player)
  solve_caches[player.index] = solve_caches[player.index] or {}
  -- (a budget, so that a large or awkward design cannot hold the game up: it is then shown as roughly right)
  local setting = settings.global["lb-flow-max-belts"]
  -- (a belt tile is about six parts of the graph; reading a design of many belts takes tenths of a second, once, when building has paused)
  local belts = (storage.lb and storage.lb.flow_max_belts_override) or (setting and setting.value) or 500
  -- (the work is spread over ticks, a slice a tick, so a larger budget is a longer wait for an awkward design, not a slower game: up to about 20
  -- seconds of game time for one part at the default slice)
  return { work = 200000, max_nodes = 6 * belts, cache = solve_caches[player.index] }
end

-- The options of the quick estimate shown while the real figures are worked out (see core/flow.lua, options.quick): no cache, so that an estimate
-- is never taken for the answer of a part.
local function quick_options(player)
  local options = solve_options(player)
  options.cache, options.quick = nil, true
  return options
end

-- The figures drawn are shown dimmed while they are out of date (the design was changed and the new ones are not worked out yet), and in their own
-- colours again when they are current.
local DIM_ALPHA = 0.3
-- The dark edge under the lines to a machine's trouble (premultiplied: half see-through black).
local EDGE = { r = 0, g = 0, b = 0, a = 0.6 }
-- The backdrop under what holds a machine back (premultiplied: dark, mostly opaque).
local BACKDROP = { r = 0.06, g = 0.06, b = 0.06, a = 0.78 }
local function set_stale(open, stale)
  if (open.flow_stale or false) == stale then
    return
  end
  open.flow_stale = stale
  for index, object in ipairs(open.flow_marks or {}) do
    local color = open.flow_mark_colors and open.flow_mark_colors[index]
    if object.valid and color then
      object.color = stale and { r = color.r, g = color.g, b = color.b, a = DIM_ALPHA } or color
    end
  end
end

-- A machine taken away in the editing area: its figure and the lines from it go at once, not dimmed until the new figures are in (in a large design
-- the dimmed figure of a machine that is no longer there was taken for the one beside it).
function lab.drop_machine_marks(entity)
  if not (entity and entity.valid and entity.surface.name == shared.SURFACE_NAME) then
    return
  end
  local box = entity.bounding_box
  for _, open in pairs(shared.state_root().open or {}) do
    for index, owner in pairs(open.flow_mark_owner or {}) do
      if owner.x >= box.left_top.x and owner.x <= box.right_bottom.x and owner.y >= box.left_top.y and owner.y <= box.right_bottom.y then
        local object = open.flow_marks and open.flow_marks[index]
        if object and object.valid then
          object.destroy()
        end
        open.flow_mark_owner[index] = nil
      end
    end
  end
end

-- An item or several by icon and name, for the longer words shown when the mouse is over a machine: "[item=nutrients] Nutrients".
local function named(list)
  local text = { "" }
  for index, key in ipairs(list or {}) do
    if index > 4 then
      break
    end
    if index > 1 then
      text[#text + 1] = ", "
    end
    text[#text + 1] = { "", item_key.icon(key), " ", item_key.localised(prototypes.fluid[item_key.name(key)] and "fluid" or "item", key) }
  end
  return text
end

-- The name of a kind of building (an inserter, a belt), as the game says it, with its icon.
local function entity_named(name, fallback)
  local prototype = name and prototypes.entity[name]
  if not prototype then
    return fallback or ""
  end
  return { "", "[entity=" .. name .. "] ", prototype.localised_name }
end

-- Whether a machine burns an item (a biochamber its nutrients): what it is missing is its fuel then.
-- Whether a machine puts what it makes in front of it itself (a mining drill, a recycler), with no inserter taking it out.
local function drops_itself(machine)
  local entity = machine.name and prototypes.entity[machine.name]
  return entity ~= nil and (entity.type == "mining-drill" or entity.vector_to_place_result ~= nil)
end

local function burns(machine, item)
  local entity = machine.name and prototypes.entity[machine.name]
  local burner = entity and entity.burner_prototype
  local fuel = prototypes.item[item_key.name(item or "")]
  if not (burner and fuel and (fuel.fuel_value or 0) > 0) then
    return false
  end
  local own = fuel.fuel_categories
  for _, category in ipairs(type(own) == "table" and own or { fuel.fuel_category }) do
    if burner.fuel_categories[category] then
      return true
    end
  end
  return false
end

-- The figure of a machine (its share of full speed) and, under it, what holds it back in a few signs; then the same in words, for when the
-- mouse is over the machine (see lab.flow_hover); nil for a machine that runs at full speed.
function lab.machine_efficiency_lines(machine)
  if not machine.recipe or (machine.max or 0) <= 0 then
    return nil
  end
  local percent = math.floor((machine.crafts or 0) / machine.max * 100 + 0.5)
  local kind, name = tostring(machine.limited_by or "speed"):match("^(%a+):(.+)$")
  local icon = name and item_key.icon(name) or ""
  local function icons(list)
    local text = {}
    for _, name in ipairs(list or {}) do
      text[#text + 1] = item_key.icon(name)
    end
    return table.concat(text)
  end
  -- One line under the share, at most: what the machine waits for (an arrow in) or what cannot leave it (an arrow out), and, when the trouble is
  -- further off, the item at the bottom of it after a dot. Where that is, a line drawn from the machine shows (see show); the words of the old
  -- overlay ("waits for ... held up by ... root cause: ...") ran over three or four lines and over the machines beside it.
  -- (the arrows of the signals: white with a light edge, seen on the dark floor and on machines alike; the interface arrows were black)
  local IN, OUT = "[virtual-signal=left-arrow]", "[virtual-signal=right-arrow]"
  local lines = { percent .. "%" }
  -- (a rocket silo: what it sends up a second, and how often it launches a rocket)
  if machine.rocket_parts and (machine.crafts or 0) > 0 then
    local sent = {}
    for _, load in ipairs(machine.cargo or {}) do
      if load.rate > 0 then
        sent[#sent + 1] = item_key.icon(load.item) .. " " .. number(load.rate) .. "/s"
      end
    end
    -- (with productivity a craft makes more than one part)
    local seconds = machine.rocket_parts / (machine.crafts * (machine.parts_per_craft or 1))
    local rockets = "[item=rocket-part] " .. (seconds >= 120 and string.format("%.1f/h", 3600 / seconds) or string.format("%.1f/min", 60 / seconds))
    lines[1] = lines[1] .. "  " .. (#sent > 0 and (table.concat(sent, " ") .. "  ") or "") .. rockets
  end
  -- (a recycler: what it recycles a second, the most first, each item of each quality on its own)
  if machine.recycler and (machine.crafts or 0) > 0 then
    local taken = {}
    for _, load in ipairs(machine.recycles or {}) do
      if load.rate > 0.0005 and #taken < 4 then
        taken[#taken + 1] = item_key.icon(load.item) .. " " .. number(load.rate) .. "/s"
      end
    end
    if #taken > 0 then
      lines[1] = lines[1] .. "  " .. table.concat(taken, " ")
    end
  end
  local diagnosis = machine.diagnosis
  -- (a rocket silo held back by its rockets, which wait for their cargo, does not do "as much as is used": its rockets are loaded only while they
  -- stand on the pad, and that is what holds it back)
  local fine = diagnosis and (diagnosis.kind == "demand" or diagnosis.kind == "surplus")
    and not (machine.cargo and machine.limited_by == "output:rocket-part")
  local why
  if percent < 100 and fine then
    -- (it does as much as is used of what it makes: nothing to fix)
    lines[2] = { "lb.flow-as-used" }
    why = { "lb.flow-why-as-used" }
  elseif percent < 100 then
    local text
    local root = diagnosis and diagnosis.root
    -- (a diagnosis that names the trouble itself, too few makers or none at all: the solver's item at the bottom is not added)
    local own = false
    if machine.cargo and machine.limited_by == "output:rocket-part" then
      -- (a rocket silo whose rockets wait for their cargo: what it waits for is the cargo, not room for its parts)
      local items = {}
      for _, load in ipairs(machine.cargo) do
        items[#items + 1] = load.item
      end
      text = { "lb.flow-cargo", IN .. icons(items) }
      why = { "lb.flow-why-cargo", named(items) }
      root, own = nil, true
    elseif diagnosis and diagnosis.kind == "stuck" then
      text = { "lb.flow-stuck", OUT .. icons(diagnosis.items) }
      why = { "lb.flow-why-stuck", named(diagnosis.items) }
    elseif diagnosis and diagnosis.kind == "lane_full" then
      -- (the belt it is put on carries all it can: named, so a faster one is seen to be the fix)
      text = { "lb.flow-full", OUT .. icons(diagnosis.root) .. (diagnosis.belt and (" [entity=" .. diagnosis.belt .. "]") or "") }
      why = { "lb.flow-why-full-out", named(diagnosis.root), entity_named(diagnosis.belt, { "lb.flow-why-a-belt" }) }
      root = nil
    elseif diagnosis and diagnosis.kind == "belt" then
      -- (the belt that brings it carries all it can, and more could be put on it: the belt is too slow; the line goes to where the item runs out)
      text = { "lb.flow-full", IN .. icons({ diagnosis.item }) .. (diagnosis.belt and (" [entity=" .. diagnosis.belt .. "]") or "") }
      why = { "lb.flow-why-full-in", named({ diagnosis.item }), entity_named(diagnosis.belt, { "lb.flow-why-a-belt" }) }
      root, own = nil, true
    elseif diagnosis and diagnosis.kind == "inserter" then
      -- (the item is there on the belt; the inserters that take it are too slow: the inserter is shown, and the line goes to it)
      -- (or the ones that take its product out: the arrow says which way)
      local item_icon = icons({ diagnosis.item })
      text = (diagnosis.out and OUT or IN) .. (item_icon ~= "" and item_icon or icon) .. " [entity=" .. (diagnosis.inserter or "inserter") .. "]"
      why = { diagnosis.out and "lb.flow-why-inserter-out" or diagnosis.theirs and "lb.flow-why-inserter-theirs" or "lb.flow-why-inserter-in",
        named({ diagnosis.item or name }),
        entity_named(diagnosis.inserter or "inserter") }
      if diagnosis.curve and not diagnosis.out then
        -- (it takes from a curve of belt, where an inserter picks up less: tools/flow/inserter_curve.py)
        why = { "", why, " ", { "lb.flow-why-inserter-curve" } }
      end
      root = nil
    elseif diagnosis and diagnosis.kind == "short" then
      -- (its makers all work at full speed: there are too few, and how many more of them it takes is said; the line goes to them)
      -- (the item is the diagnosis's, the scarcest one of the design: the solver's own limit may be another ingredient that the scarce one holds
      -- back further on, the rails of the science packs while the furnaces are too few)
      text = IN .. icons({ diagnosis.item }) .. " +" .. tostring(diagnosis.more or 1) .. (diagnosis.maker and (" [entity=" .. diagnosis.maker .. "]") or "")
      why = { "lb.flow-why-short", named({ diagnosis.item }), tostring(diagnosis.more or 1), entity_named(diagnosis.maker, { "lb.flow-why-machines" }) }
      root, own = nil, true
    elseif diagnosis and diagnosis.kind == "curve_blind" then
      -- (its slow inserter at a curve lets the items of the inner lane go by: the inserter is shown, and the line goes to it)
      text = IN .. icons({ diagnosis.item }) .. " [entity=" .. (diagnosis.inserter or "inserter") .. "]"
      why = { "lb.flow-why-curve-blind", named({ diagnosis.item }), entity_named(diagnosis.inserter or "inserter") }
      root, own = nil, true
    elseif diagnosis and diagnosis.kind == "locked_end" then
      -- (it comes, but stands at the end of its belt and spoils there, and nothing takes the spoilage: the belt stops; the line goes to its end)
      text = { "lb.flow-locked-end", IN .. icons({ diagnosis.item }) }
      why = { "lb.flow-why-locked-end", named({ diagnosis.item }) }
      root, own = nil, true
    elseif diagnosis and diagnosis.kind == "missing" then
      -- (nothing in the design gives it: no supply, no machine)
      text = { "lb.flow-none", IN .. icons(diagnosis.items) }
      why = { burns(machine, (diagnosis.items or {})[1]) and "lb.flow-why-no-fuel" or "lb.flow-why-missing", named(diagnosis.items) }
      root, own = nil, true
    elseif diagnosis and diagnosis.kind == "no_output" and drops_itself(machine) then
      -- (a drill or a recycler puts what it makes in front of it, with no inserter: nothing stands there to take it)
      text = OUT .. icons(diagnosis.items) .. " [entity=transport-belt]?"
      why = { "lb.flow-why-no-drop", named(diagnosis.items) }
      root = nil
    elseif diagnosis and diagnosis.kind == "no_pipe" then
      -- (a fluid it makes that nothing takes from its pipes)
      text = OUT .. icons(diagnosis.items) .. " [entity=pipe]?"
      why = { "lb.flow-why-no-pipe", named(diagnosis.items) }
      root = nil
    elseif diagnosis and diagnosis.kind == "no_output" then
      -- (nothing takes its product out: an inserter is missing)
      text = OUT .. icons(diagnosis.items) .. " [entity=inserter]?"
      why = { "lb.flow-why-no-output", named(diagnosis.items) }
      root = nil
    elseif diagnosis and diagnosis.kind == "no_taker" then
      text = { "lb.flow-unused", OUT .. icon }
      why = { "lb.flow-why-unused", named({ name }) }
    elseif diagnosis and (diagnosis.kind == "output_dead_end" or diagnosis.kind == "consumer_blocked") then
      text = OUT .. icon
      why = { diagnosis.kind == "output_dead_end" and "lb.flow-why-dead-end" or "lb.flow-why-consumer", named({ name }) }
    elseif diagnosis and diagnosis.kind == "supplier_blocked" then
      text = IN .. icon
      why = { "lb.flow-why-supplier", named({ name }) }
    elseif kind == "input" then
      text = IN .. icon
      why = { burns(machine, name) and "lb.flow-why-no-fuel" or "lb.flow-why-input", named({ name }) }
    elseif kind == "output" then
      text = OUT .. icon
      why = { "lb.flow-why-output", named({ name }) }
    end
    -- (the item at the bottom of it, when it is another one: the gears wait, and copper fills their belt)
    local bottom = not own and (machine.cause_item and not machine.cause_direct and machine.cause_item or (root and root[1]))
    -- (a cause named by a recipe, a machine too slow by itself, has no item to show)
    if text and bottom and bottom ~= name and item_key.prototype(bottom) then
      text = { "", text, " · " .. icons({ bottom }) }
      why = why and { "", why, "\n\n", { "lb.flow-why-bottom", named({ bottom }) } }
    end
    lines[2] = text
    -- (the dashed line, where one is drawn)
    if why and #lab.machine_trouble_places(machine) > 0 then
      why = { "", why, "\n\n", { "lb.flow-why-line" } }
    end
  end
  -- (a reactor: how much of its heat its heat exchangers take; it burns its fuel all the same)
  if machine.heat_used ~= nil then
    lines[#lines + 1] = { "lb.flow-heat-used", math.floor(machine.heat_used * 100 + 0.5) }
  end
  local color = percent >= 95 and { r = 0.55, g = 1, b = 0.55 } or fine and { r = 0.6, g = 0.8, b = 1 }
    or percent >= 50 and { r = 1, g = 0.9, b = 0.4 } or { r = 1, g = 0.55, b = 0.45 }
  return lines, color, percent, why and { "", { "lb.flow-why-title", percent }, "\n", why } or nil
end

-- Where the trouble of a machine is, to draw a line to: the machines at the bottom of it (see flow/root_cause.lua), or the ends of belts its products
-- pile up at (from the diagnosis). Positions { x, y }; none for a machine that is fine or whose trouble is in itself.
function lab.machine_trouble_places(machine)
  if not machine.recipe or (machine.max or 0) <= 0 or (machine.crafts or 0) >= machine.max * root_cause.HELD then
    return {}
  end
  local diagnosis = machine.diagnosis
  if diagnosis and (diagnosis.kind == "demand" or diagnosis.kind == "surplus") then
    return {}
  end
  local places = {}
  -- (a machine whose own output lane is full points at that belt, where it puts onto it, whatever else holds things up further on; one short of
  -- an ingredient whose makers are too few points at those makers, not at where the solver's own limit is held up)
  local own_place = diagnosis and (diagnosis.kind == "lane_full" or diagnosis.kind == "short" or diagnosis.kind == "belt")
  if own_place and diagnosis.at and #diagnosis.at > 0 then
    for _, place in ipairs(diagnosis.at) do
      places[#places + 1] = place
    end
    return places
  end
  for _, place in ipairs(machine.cause_at or {}) do
    places[#places + 1] = place
  end
  if #places == 0 then
    for _, place in pairs(diagnosis and diagnosis.at or {}) do
      places[#places + 1] = place
    end
  end
  return places
end

-- A short account of a design from its figures, kept to be shown on the map (see map.show_info): what it takes in (what the supplies put on, the
-- fluids the infinity pipes give), what it gives out (what arrives at the drains of items and of fluids), each a second, and what power it uses and
-- makes.
-- `origin`: where the design's own zero is (the editing area's corner; a copy for the figures of other values is built at 0, 0). Each drain is noted
-- there too, with what reaches it (`drains`: { x, y, items = { { type, name, rate } } }), for the markers of a placement in Alt mode (see placements/map.lua).
local function flow_summary(surface, area, result, power, origin)
  origin = origin or { x = 0, y = 0 }
  local drains = {}
  local takes, makes = {}, {}
  -- (`spoiled`: how spoiled an item that spoils is there, 0 fresh to 1; kept as the average over the rates)
  local function add(into, kind, name, rate, spoiled)
    if rate and rate > 1e-8 then
      local key = kind .. ":" .. name
      into[key] = into[key] or { type = kind, name = name, rate = 0 }
      into[key].rate = into[key].rate + rate
      if spoiled then
        into[key].spoiled_sum = (into[key].spoiled_sum or 0) + spoiled * rate
        into[key].spoiled_rate = (into[key].spoiled_rate or 0) + rate
      end
    end
  end
  local box = { area.left_top, area.right_bottom }
  -- (how much the belts a supply puts an item on can carry, a second: the most of it the design can take in, whatever its machines could use. Read
  -- by the figures of a placement whose furnaces smelt something else than the design was worked out with, see production.translate_flows)
  local caps = {}
  for _, entity in pairs(surface.find_entities_filtered({ area = box, name = shared.supply.NAMES })) do
    local tile = result.tiles[math.floor(entity.position.x) .. "," .. math.floor(entity.position.y)]
    local settings = shared.supply.read(entity)
    local lane_speed
    for _, belt in pairs(surface.find_entities_filtered({ position = entity.position, radius = 1.2,
        type = { "transport-belt", "underground-belt", "splitter" } })) do
      local ok, speed = pcall(function() return belt.prototype.belt_speed end)
      if ok and speed and speed > 0 and not (lane_speed and lane_speed <= speed * 240) then
        lane_speed = speed * 240
      end
    end
    for _, side in ipairs({ "left", "right" }) do
      -- (a lane carries its items stacked as the supply puts them, and no more than the rate it is set to)
      local lane = lane_speed and lane_speed * ((settings.stack or {})[side] or 1)
      local rate = (settings.rate or {})[side] or 0
      if lane and rate > 0 then
        lane = math.min(lane, rate)
      end
      for _, entry in ipairs(lane and settings[side] or {}) do
        local name = type(entry) == "table" and entry.name or entry
        if type(name) == "string" and not prototypes.fluid[name] then
          caps["item/" .. name] = (caps["item/" .. name] or 0) + lane
        end
      end
    end
    local drained, by_lane = {}, { left = {}, right = {} }
    for lane, side in ipairs({ "left", "right" }) do
      local lane_result = tile and tile[side]
      for name, rate in pairs(lane_result and lane_result.flow or {}) do
        local kind = prototypes.fluid[name] and "fluid" or "item"
        -- (how spoiled: as the supply puts it on, or as it reaches the drain)
        local spoiled = lane_result.spoiled and lane_result.spoiled[name]
        if #(settings[side] or {}) > 0 then
          spoiled = flow_graph.spoil_seconds(name) and (1 - ((settings.fresh or {})[side] or 1)) or nil
        end
        add(#(settings[side] or {}) > 0 and takes or makes, kind, name, rate, spoiled)
        if #(settings[side] or {}) == 0 and rate > 1e-8 then
          drained[name] = drained[name] or { type = kind, name = name, rate = 0 }
          drained[name].rate = drained[name].rate + rate
          by_lane[side][#by_lane[side] + 1] = { type = kind, name = name, rate = rate }
        end
      end
    end
    local function sorted_items(list)
      table.sort(list, function(a, b)
        return a.rate > b.rate or (a.rate == b.rate and a.name < b.name)
      end)
      return list
    end
    if #(settings.left or {}) == 0 and #(settings.right or {}) == 0 then
      local items = {}
      for _, entry in pairs(drained) do
        items[#items + 1] = entry
      end
      -- (and what reaches each lane, for drawing them as the supplies are: each lane on its side of the belt)
      drains[#drains + 1] = { x = entity.position.x - origin.x, y = entity.position.y - origin.y, items = sorted_items(items),
        left = sorted_items(by_lane.left), right = sorted_items(by_lane.right) }
    end
  end
  -- (what the design gives out is what its drains take: a belt that ends with no drain gives nothing out, what reaches its end only piles up there;
  -- and a drain at the end of a belt is counted once, above)
  for _, drain in ipairs(result.fluid_ends or {}) do
    add(makes, "fluid", drain.fluid, drain.flow)
    if drain.x and drain.y then
      drains[#drains + 1] = { x = drain.x - origin.x, y = drain.y - origin.y, items = { { type = "fluid", name = drain.fluid, rate = drain.flow or 0 } } }
    end
  end
  -- (the fluids the infinity pipes give: what the machines of their networks take of them, less what those make, see flow_graph's fluid_supplied;
  -- one the figures have no amount for is named all the same, at 0, which reads as not known)
  for fluid, rate in pairs(result.fluid_supplied or {}) do
    if rate > 0 then
      add(takes, "fluid", fluid, rate)
    end
  end
  for _, pipe in pairs(surface.find_entities_filtered({ area = box, name = shared.supply.PIPES })) do
    local fluid = shared.supply.pipe_fluid(pipe)
    if fluid then
      local key = "fluid:" .. fluid
      takes[key] = takes[key] or { type = "fluid", name = fluid, rate = 0 }
    end
  end
  local function list(map)
    local out = {}
    for _, entry in pairs(map) do
      entry.rate = format_kept(entry.rate) or 0
      if entry.spoiled_rate and entry.spoiled_rate > 0 then
        entry.spoiled = math.floor(entry.spoiled_sum / entry.spoiled_rate * 10000 + 0.5) / 10000
      end
      entry.spoiled_sum, entry.spoiled_rate = nil, nil
      out[#out + 1] = entry
    end
    table.sort(out, function(a, b)
      if a.rate ~= b.rate then
        return a.rate > b.rate
      end
      return a.name < b.name
    end)
    return out
  end
  local uses, made = 0, 0
  for _, group in ipairs(power and power.groups or {}) do
    uses, made = uses + group.uses, made + group.makes
  end
  -- (eggs that hatch in the design are named with the items that spoil on their way: see gui/banner.lua)
  local spoils = result.spoils
  for _, entry in ipairs(result.spoiling or {}) do
    if entry.hatches then
      spoils = spoils and { table.unpack(spoils) } or {}
      local named = false
      for _, spoil in ipairs(spoils) do
        named = named or (spoil.item == entry.item and spoil.hatches)
      end
      if not named then
        spoils[#spoils + 1] = { item = entry.item, x = entry.x, y = entry.y, hatches = true }
      end
    end
  end
  return { takes = list(takes), makes = list(makes), uses = uses, power_made = made, tick = game.tick, drains = drains, caps = caps, spoils = spoils,
    -- (the research the figures were worked out with: see variants.research_count)
    research = storage.lb.research_epoch or 0 }
end

-- What arrives at the end of a belt at `position` (a supply or drain there), as the last figures had it: { flow, up_to } (item key -> rate), or nil.
function lab.flow_end_at(player, position)
  local open = open_of(player)
  local best, distance = nil, 1.7
  for _, entry in ipairs(open and open.flow_ends or {}) do
    local d = math.max(math.abs(entry.x - position.x), math.abs(entry.y - position.y))
    if d < distance then
      best, distance = entry, d
    end
  end
  return best
end

-- The same for the last belt of a belt end itself (the belt at `position`, not one near it), or nil.
function lab.belt_end_at(player, position)
  local open = open_of(player)
  for _, entry in ipairs(open and open.flow_ends or {}) do
    if math.abs(entry.x - position.x) < 0.6 and math.abs(entry.y - position.y) < 0.6 then
      return entry
    end
  end
end

-- (also for the figures of a placement's own values, worked out out of sight: see flow/variants.lua)
lab.flow_summary = flow_summary

-- The belt ends side by side that face the same way (a row of drains, the belts out of a row of machines) as one label each row: their figures
-- drawn one per belt, a tile apart, ran into each other. One belt stays as it is; a row says what all of it carries and on how many belts.
-- (only the drawing: each end is still its own in open.flow_report.ends, for the windows and the tests)
local function grouped_ends(labels)
  local rows, single = {}, {}
  -- (only ends facing north or south: their labels stand side by side and run into each other. Those facing east or west each get a label
  -- beside their own belt, see show; merged, a dead end and the belt beside it read as one "up to ... on 2 belts", which said nothing of either.
  -- And only ends that agree: all live or all dead ends, with the same items.)
  local function items_of(label)
    local names = {}
    for item in pairs(label.flow_sum or {}) do names[#names + 1] = item end
    for item in pairs(label.up_sum or {}) do if not (label.flow_sum or {})[item] then names[#names + 1] = item end end
    table.sort(names)
    return table.concat(names, "+")
  end
  for _, label in ipairs(labels) do
    if label.forward and label.flow_sum and label.forward[2] ~= 0 then
      local along_x = true -- (facing north or south: the row runs east to west)
      local dead = label.arriving == "" and not label.drain and not label.emptied
      local key = "x:" .. label.forward[1] .. ":" .. label.forward[2] .. ":" .. tostring(label.drain or false) .. ":" .. tostring(dead) .. ":"
        .. items_of(label) .. ":" .. label.y
      rows[key] = rows[key] or { along_x = along_x, list = {} }
      table.insert(rows[key].list, label)
    else
      single[#single + 1] = label
    end
  end
  local keys = {}
  for key in pairs(rows) do keys[#keys + 1] = key end
  table.sort(keys)
  local out = {}
  for _, label in ipairs(single) do out[#out + 1] = label end
  for _, key in ipairs(keys) do
    local row = rows[key]
    local function at(label) return row.along_x and label.x or label.y end
    table.sort(row.list, function(a, b) return at(a) < at(b) end)
    local run = {}
    local function close()
      if #run == 1 then
        out[#out + 1] = run[1]
      elseif #run > 1 then
        local flow, up_to, x, y = {}, {}, 0, 0
        for _, label in ipairs(run) do
          for item, rate in pairs(label.flow_sum) do flow[item] = (flow[item] or 0) + rate end
          for item, rate in pairs(label.up_sum or {}) do up_to[item] = (up_to[item] or 0) + rate end
          x, y = x + label.x, y + label.y
        end
        local arriving, most = line_of(flow, {}), line_of(up_to, {})
        if arriving ~= "" then
          arriving = { "lb.flow-on-belts", run[1].approximate and { "", "~ ", arriving } or arriving, #run }
        end
        if most ~= "" then
          most = { "lb.flow-on-belts", most, #run }
        end
        out[#out + 1] = { x = x / #run, y = y / #run, arriving = arriving, up_to = most, drain = run[1].drain, emptied = run[1].emptied }
      end
      run = {}
    end
    for _, label in ipairs(row.list) do
      if #run > 0 and at(label) - at(run[#run]) > 1.05 then
        close()
      end
      run[#run + 1] = label
    end
    close()
  end
  return out
end

-- The dashed lines from machines to their trouble: { from, to, color, owner, place }. Machines next to each other with the same trouble (a row of
-- them waiting for the same thing) share one line, from the one of them nearest to it, and short links join them: fifty lines fanning out to one
-- place were more than could be followed.
local function trouble_lines(machine_labels)
  local lines = {}
  local groups, order = {}, {}
  for _, label in ipairs(machine_labels) do
    if label.places and #label.places > 0 then
      local keys = {}
      for _, place in ipairs(label.places) do keys[#keys + 1] = place.x .. "," .. place.y end
      table.sort(keys)
      local key = table.concat(keys, ";")
      if not groups[key] then
        groups[key] = {}
        order[#order + 1] = key
      end
      table.insert(groups[key], label)
    end
  end
  for _, key in ipairs(order) do
    local members = groups[key]
    -- (neighbours: within a machine and a half of each other, joined into clusters)
    local parent = {}
    local function root(i)
      while parent[i] do i = parent[i] end
      return i
    end
    for i = 1, #members do
      for j = i + 1, #members do
        local a, b = members[i], members[j]
        local reach = math.max(a.size or 3, b.size or 3) + 1.6
        if math.abs(a.from.x - b.from.x) <= reach and math.abs(a.from.y - b.from.y) <= reach then
          local ra, rb = root(i), root(j)
          if ra ~= rb then
            parent[rb] = ra
            -- (a link drawn along the cluster's spanning tree: each pair joined once)
            lines[#lines + 1] = { from = a.from, to = b.from, color = a.color, owner = b.from }
          end
        end
      end
    end
    local clusters, cluster_order = {}, {}
    for i, label in ipairs(members) do
      local r = root(i)
      if not clusters[r] then
        clusters[r] = {}
        cluster_order[#cluster_order + 1] = r
      end
      table.insert(clusters[r], label)
    end
    for _, r in ipairs(cluster_order) do
      local cluster = clusters[r]
      for _, place in ipairs(cluster[1].places) do
        local nearest, best = cluster[1], math.huge
        for _, label in ipairs(cluster) do
          local d = (label.from.x - place.x) ^ 2 + (label.from.y - place.y) ^ 2
          if d < best then
            nearest, best = label, d
          end
        end
        lines[#lines + 1] = { from = nearest.from, to = place, color = nearest.color, owner = nearest.from, place = true }
      end
    end
  end
  return lines
end

-- Where the ring of a machine's trouble goes: round the icon Alt mode draws on a machine there (its middle, moved by the prototype's
-- icon_draw_specification), or round the place itself. Returns the ring's middle and radius.
local ICON_MACHINES = { "assembling-machine", "furnace", "rocket-silo" }
local function alt_icon_ring(surface, at)
  local machine = surface.find_entities_filtered({ position = at, type = ICON_MACHINES, limit = 1 })[1]
  if not machine then
    return at, 0.42
  end
  local ok, spec = pcall(function() return machine.prototype.icon_draw_specification end)
  spec = ok and spec or {}
  local shift = spec.shift or { 0, 0 }
  local sx, sy = shift.x or shift[1] or 0, shift.y or shift[2] or 0
  local position = machine.position
  return { x = position.x + sx, y = position.y + sy }, 0.45 * (spec.scale or 1)
end

-- About how wide a line of machine figures is drawn at scale 0.75, in tiles, for the backdrop under it (the game does not measure drawn text):
-- a rich-text icon, a character, the words of the few texts it uses (their English length; others take a few letters' room).
local ICON_WIDTH, CHAR_WIDTH = 0.42, 0.13
local BACKDROP_PAD = 0.14
local WORDS = { ["lb.flow-as-used"] = "as used", ["lb.flow-cargo"] = " cargo", ["lb.flow-stuck"] = " stuck", ["lb.flow-full"] = " full",
  ["lb.flow-none"] = " none", ["lb.flow-unused"] = " unused", ["lb.flow-heat-used"] = "[i] % of its heat used" }
local function text_width(text)
  if type(text) == "string" then
    local icons = 0
    local rest = text:gsub("%[[%w%-]+=[^%]]*%]", function() icons = icons + 1 return "" end)
    rest = rest:gsub("%[i%]", function() icons = icons + 1 return "" end)
    return icons * ICON_WIDTH + #rest * CHAR_WIDTH
  elseif type(text) == "table" then
    local width = 0
    for index = 2, #text do
      width = width + text_width(text[index])
    end
    if text[1] ~= "" then
      width = width + text_width(WORDS[text[1]] or "xxxxx")
    end
    return width
  end
  return text and text_width(tostring(text)) or 0
end

-- Draws the answer at the belt ends, the machines and the interfaces of the groups of poles.
-- `provisional`: a quick estimate, shown until the real figures are there (machine figures marked "~", no machine status).
local function show(player, open, surface, result, provisional)
  -- (kept for the tests, which read the figures instead of the drawn text)
  open.flow_report = { fluid_ends = result.fluid_ends or {}, machines = result.machines or {}, trapped = result.trapped or {},
    spoiling = result.spoiling or {} }
  open.flow_ends = {}
  root_cause.resolve(result.machines)
  local labels = {}
  for _, tip in ipairs(result.ends) do
    local tile = result.tiles[tip.key]
    if tile then
      local arriving, up_to = line_of(tile.left.flow, tile.right.flow, tile.left.spoiled, tile.right.spoiled), line_of(tile.left.up_to, tile.right.up_to)
      -- (the same without freshness, to tell whether "up to" says anything more)
      local plain = line_of(tile.left.flow, tile.right.flow)
      -- (a figure the solver could not make consistent is marked as roughly right)
      if result.approximate and arriving ~= "" then
        arriving, plain = { "", "~ ", arriving }, { "", "~ ", plain }
      end
      -- (every item and quality that arrives, for the window of the supply or drain at the end: see gui.open_object_window)
      open.flow_ends = open.flow_ends or {}
      open.flow_ends[#open.flow_ends + 1] = { x = tip.x, y = tip.y, flow = lanes_sum(tile.left.flow, tile.right.flow),
        up_to = lanes_sum(tile.left.up_to, tile.right.up_to) }
      -- (nothing on it at all at the end of a belt that inserters empty: nothing to say, it is where that belt stops)
      if arriving ~= "" or up_to ~= "" or not (tip.drain or tip.emptied) then
        local forward = ({ [0] = { 0, -1 }, [4] = { 1, 0 }, [8] = { 0, 1 }, [12] = { -1, 0 } })[tip.direction % 16] or { 0, 0 }
        labels[#labels + 1] = { x = tip.x + forward[1] * 1.6, y = tip.y + forward[2] * 1.6, arriving = arriving, plain = plain, up_to = up_to, drain = tip.drain,
          emptied = tip.emptied,
          forward = forward, flow_sum = lanes_sum(tile.left.flow, tile.right.flow), up_sum = lanes_sum(tile.left.up_to, tile.right.up_to),
          approximate = result.approximate or nil, tip = { x = tip.x, y = tip.y } }
      end
    end
  end
  -- At the drains of fluids (an infinity pipe with no fluid chosen): what arrives, as at the end of a belt.
  for _, drain in ipairs(result.fluid_ends or {}) do
    local function amount(rate)
      return rate > 0 and ("[fluid=" .. drain.fluid .. "] " .. number(rate) .. "/s") or ""
    end
    labels[#labels + 1] = { x = drain.x, y = drain.y - 1.0, arriving = amount(drain.flow), up_to = amount(drain.up_to) }
  end
  -- What each machine does of what it could, and what holds it back (shown when the player asks for it).
  open.flow_report.ends = labels
  local machine_labels = {}
  -- (the words for each machine with a figure, by where it stands, for when the mouse is over it: see lab.flow_hover)
  open.flow_why = {}
  if storage.lb.efficiency_view and storage.lb.efficiency_view[player.index] then
    for _, machine in ipairs(result.machines or {}) do
      local lines, color, _, why = lab.machine_efficiency_lines(machine)
      if why and not provisional then
        open.flow_why[machine.x .. "," .. machine.y] = { text = why, x = machine.x, y = machine.y + (machine.height or 3) / 2, color = color }
      end
      if lines and provisional then
        lines = { { "", "~ ", lines[1] } }
      end
      if lines then
        -- (on the machine's upper part, not above it: above, a figure was taken for the machine to the north of it)
        machine_labels[#machine_labels + 1] = { x = machine.x, y = machine.y - (machine.height or 3) / 2 + 0.35, lines = lines, color = color,
          from = { x = machine.x, y = machine.y }, places = lab.machine_trouble_places(machine), size = machine.height or 3 }
      end
    end
  end
  -- Over each interface of a group of poles: what the group uses and makes (see lab/power.lua), and on each generator how much of the time it runs.
  local _, power_area = lab.editing_area(player)
  local ok_power, power = perf.try("power figures", lab.power_figures, surface, power_area, result.machines)
  power = ok_power and power or { groups = {}, generators = {} }
  open.flow_report.power = power
  -- (kept for the map, see map.show_info, for the design as it is saved: by Save, or when the edit is left with nothing changed, see
  -- lab.keep_flow_summary. Whether anything was changed is not asked here: reading the whole area for it took a sixth of a second.)
  local ok_summary, summary = perf.try("flow summary", flow_summary, surface, power_area, result, power, open.origin)
  if ok_summary and summary then
    open.flow_summary = summary
    lab.name_from_figures(player, open, summary)
  end
  local power_labels = {}
  for _, group in ipairs(power.groups) do
    local lines = {}
    local function line(word, value, most)
      if most > 0 then
        lines[#lines + 1] = value < most * 0.995 and { word .. "-most", lab.watts(value), lab.watts(most) } or { word, lab.watts(value) }
      end
    end
    line("lb.flow-power-makes", group.makes, group.makes_max)
    line("lb.flow-power-uses", group.uses, group.uses_max)
    if #lines > 0 then
      power_labels[#power_labels + 1] = { x = group.x, y = group.y - 1.3 - 0.4 * (#lines - 1), lines = lines }
    end
  end
  if storage.lb.efficiency_view and storage.lb.efficiency_view[player.index] then
    for _, generator in ipairs(power.generators) do
      local percent = generator.percent
      local color = percent >= 95 and { r = 0.55, g = 1, b = 0.55 } or percent >= 50 and { r = 1, g = 0.9, b = 0.4 } or { r = 1, g = 0.55, b = 0.45 }
      machine_labels[#machine_labels + 1] = { x = generator.x, y = generator.top + 0.35, lines = { percent .. "%" }, color = color }
    end
  end
  local parts = {}
  for _, label in ipairs(labels) do
    parts[#parts + 1] = label.x .. "," .. label.y .. "," .. flat(label.arriving) .. "," .. flat(label.up_to)
  end
  for _, entry in ipairs(result.spoiling or {}) do
    parts[#parts + 1] = "s:" .. entry.x .. "," .. entry.y .. "," .. entry.item .. "," .. tostring(entry.result) .. "," .. number(entry.rate)
  end
  for _, label in ipairs(machine_labels) do
    parts[#parts + 1] = "m:" .. label.x .. "," .. label.y .. "," .. flat(words.join(label.lines, "|"))
    for _, place in ipairs(label.places or {}) do
      parts[#parts + 1] = ">" .. place.x .. "," .. place.y
    end
  end
  for _, label in ipairs(power_labels) do
    parts[#parts + 1] = "p:" .. label.x .. "," .. label.y .. "," .. flat(words.join(label.lines, "|"))
  end
  for _, entry in ipairs(result.trapped or {}) do
    parts[#parts + 1] = "t:" .. entry.x .. "," .. entry.y .. "," .. entry.item .. "," .. entry.kind
  end
  local too_large = result.too_large
  if too_large then
    parts[#parts + 1] = "large:" .. too_large.belts .. "/" .. too_large.limit
  end
  local key = table.concat(parts, ";")
  if open.flow_key == key then
    set_stale(open, false)
    return
  end
  open.flow_key = key
  open.flow_stale = false
  open.flow_mark_colors = {}
  -- (the machine each mark is about, by where it stands: its marks go at once when it is taken away, see lab.drop_machine_marks)
  open.flow_mark_owner = {}
  lab.destroy_all(open.flow_marks)
  open.flow_marks = {}
  if too_large then
    -- (the figures are off for a design over the limit: said on the area itself, with the way to change it)
    local _, area = lab.editing_area(player)
    if area then
      open.flow_marks[1] = rendering.draw_text({
        text = { "lb.flow-too-large", too_large.belts, too_large.limit }, surface = surface,
        target = { x = (area.left_top.x + area.right_bottom.x) / 2, y = area.left_top.y + shared.lead_at(open.origin).y - 1.2 }, color = DEAD_END, scale = 1.2,
        alignment = "center", forces = { shared.EDITOR_FORCE }, use_rich_text = true,
      })
      open.flow_mark_colors[1] = DEAD_END
    end
  end
  -- A thin dashed line from the machine to where its trouble is (the machines at the bottom of it, or the end of a belt that fills up), in the
  -- colour of its figure: where it comes from is seen, not read. Neighbours with the same trouble share one line (see trouble_lines).
  -- (each drawn twice: a dark edge under the coloured line, so that it reads on the dark floor of the editing area as on belts and machines)
  local circled = {}
  for _, line in ipairs(trouble_lines(machine_labels)) do
    local c = line.color
    local bright = { r = c.r, g = c.g, b = c.b, a = 1 }
    local function mark(object, color)
      open.flow_marks[#open.flow_marks + 1] = object
      open.flow_mark_colors[#open.flow_marks] = color
      open.flow_mark_owner[#open.flow_marks] = line.owner
    end
    -- (a ring where the trouble is; on a machine it goes round the icon Alt mode draws on it, a little above its middle, and the line ends at the
    -- ring: round the middle it missed the icon and ran over the figures under it)
    local ring, radius, to = line.to, 0.42, line.to
    if line.place then
      ring, radius = alt_icon_ring(surface, line.to)
      local dx, dy = ring.x - line.from.x, ring.y - line.from.y
      local length = math.sqrt(dx * dx + dy * dy)
      to = length > radius and { x = ring.x - dx / length * radius, y = ring.y - dy / length * radius } or ring
    end
    mark(rendering.draw_line({ color = EDGE, width = 6, gap_length = 0.2, dash_length = 0.5, from = line.from, to = to, surface = surface,
      forces = { shared.EDITOR_FORCE } }), EDGE)
    mark(rendering.draw_line({ color = bright, width = 3, gap_length = 0.2, dash_length = 0.5, from = line.from, to = to, surface = surface,
      forces = { shared.EDITOR_FORCE } }), bright)
    local key = line.to.x .. "," .. line.to.y
    if line.place and not circled[key] then
      circled[key] = true
      mark(rendering.draw_circle({ color = EDGE, radius = radius, width = 6, filled = false, target = ring, surface = surface,
        forces = { shared.EDITOR_FORCE } }), EDGE)
      mark(rendering.draw_circle({ color = bright, radius = radius, width = 3, filled = false, target = ring, surface = surface,
        forces = { shared.EDITOR_FORCE } }), bright)
    end
  end
  for _, label in ipairs(machine_labels) do
    -- (a line each: a line break in one text is not drawn)
    -- (the share above the machine's middle, what holds it back below it: alt mode draws the recipe's icon in the middle, a little above it, and
    -- a second line right under the share ran over that icon)
    local below = label.from and (label.from.y + math.min(0.35, (label.size or 3) * 0.12)) or nil
    -- (what holds it back on a dark, plain backdrop: over the machine's picture its icons and words were hard to make out)
    if below and #label.lines > 1 then
      local width = 0
      for index = 2, #label.lines do
        width = math.max(width, text_width(label.lines[index]))
      end
      local half = width / 2 + BACKDROP_PAD
      open.flow_marks[#open.flow_marks + 1] = rendering.draw_rectangle({
        color = BACKDROP, filled = true, surface = surface, forces = { shared.EDITOR_FORCE },
        left_top = { x = label.x - half, y = below + 0.02 }, right_bottom = { x = label.x + half, y = below + (#label.lines - 2) * 0.32 + 0.42 },
      })
      open.flow_mark_colors[#open.flow_marks] = BACKDROP
      open.flow_mark_owner[#open.flow_marks] = label.from
    end
    for index, line in ipairs(label.lines) do
      local y = (index > 1 and below) and (below + (index - 2) * 0.32) or (label.y + (index - 1) * 0.32)
      -- (a line on the backdrop starts where its estimated width puts it: the game centres text with icons a little to the right of where it
      -- is asked to, so the backdrop had room on the left and its last icon stuck out on the right)
      local x, align = label.x, "center"
      if index > 1 and below then
        x, align = label.x - text_width(line) / 2 - 0.07, "left"
      end
      open.flow_marks[#open.flow_marks + 1] = rendering.draw_text({
        text = line, surface = surface, target = { x = x, y = y }, color = label.color, scale = 0.75, alignment = align,
        forces = { shared.EDITOR_FORCE }, use_rich_text = true,
      })
      open.flow_mark_colors[#open.flow_marks] = label.color
      open.flow_mark_owner[#open.flow_marks] = label.from or { x = label.x, y = label.y + 1 }
    end
  end
  -- Items put where nothing takes them away: they fill the belt in time and stop what puts them there (see flow.trap).
  for _, entry in ipairs(result.trapped or {}) do
    open.flow_marks[#open.flow_marks + 1] = rendering.draw_text({
      text = { entry.kind == "inserter" and "lb.flow-trapped-belt" or entry.kind == "locked" and "lb.flow-locked-machine" or "lb.flow-trapped-machine",
        item_key.icon(entry.item) }, surface = surface,
      target = { x = entry.x, y = entry.kind == "inserter" and entry.y - 0.9 or entry.y + 0.6 }, color = DEAD_END, scale = 0.75, alignment = "center",
      forces = { shared.EDITOR_FORCE },
      use_rich_text = true,
    })
    open.flow_mark_colors[#open.flow_marks] = DEAD_END
  end
  -- Items that spoil where they stand or go (see flow/flow_graph.lua, st.spoil_here): what they turn into, eggs that hatch as a warning. Items of
  -- different ages spoil over a stretch of belt, in many places: one label a stretch (places of one item no more than 8 tiles apart), at the
  -- place where most of it spoils, which is outlined, the label right under it; the stretch's other places only a dot.
  local groups = {}
  for _, entry in ipairs(result.spoiling or {}) do
    local kind = entry.item .. ">" .. tostring(entry.result) .. (entry.hatches and "!" or "")
    local joined = nil
    for _, group in ipairs(groups) do
      if group.kind == kind then
        for _, other in ipairs(group.entries) do
          if math.abs(other.x - entry.x) + math.abs(other.y - entry.y) <= 8 then
            joined = group
            break
          end
        end
      end
      if joined then break end
    end
    if not joined then
      joined = { kind = kind, entries = {} }
      groups[#groups + 1] = joined
    end
    joined.entries[#joined.entries + 1] = entry
  end
  for _, group in ipairs(groups) do
    local main = group.entries[1]
    for _, entry in ipairs(group.entries) do
      if (entry.rate or 0) > (main.rate or 0) then main = entry end
    end
    local color = main.hatches and DEAD_END or UP_TO
    local cx, cy = math.floor(main.x) + 0.5, math.floor(main.y) + 0.5
    local text
    if main.hatches then
      text = { "lb.flow-hatches", item_key.icon(main.item) }
    elseif main.result then
      text = { "lb.flow-spoils-into", item_key.icon(main.item), item_key.icon(main.result) }
    else
      text = { "lb.flow-spoils-away", item_key.icon(main.item) }
    end
    open.flow_marks[#open.flow_marks + 1] = rendering.draw_rectangle({
      left_top = { x = cx - 0.48, y = cy - 0.48 }, right_bottom = { x = cx + 0.48, y = cy + 0.48 }, color = color, width = 2, filled = false,
      surface = surface, forces = { shared.EDITOR_FORCE },
    })
    open.flow_mark_colors[#open.flow_marks] = color
    open.flow_marks[#open.flow_marks + 1] = rendering.draw_text({
      text = text, surface = surface, target = { x = cx, y = cy + 0.5 }, color = color, scale = 0.65, alignment = "center",
      forces = { shared.EDITOR_FORCE }, use_rich_text = true,
    })
    open.flow_mark_colors[#open.flow_marks] = color
    local dotted = { [cx .. "," .. cy] = true }
    for _, entry in ipairs(group.entries) do
      local ex, ey = math.floor(entry.x) + 0.5, math.floor(entry.y) + 0.5
      if not dotted[ex .. "," .. ey] then
        dotted[ex .. "," .. ey] = true
        open.flow_marks[#open.flow_marks + 1] = rendering.draw_circle({
          target = { x = ex, y = ey }, radius = 0.1, color = color, filled = true, surface = surface, forces = { shared.EDITOR_FORCE },
        })
        open.flow_mark_colors[#open.flow_marks] = color
      end
    end
  end
  for _, label in ipairs(power_labels) do
    for index, line in ipairs(label.lines) do
      open.flow_marks[#open.flow_marks + 1] = rendering.draw_text({
        text = line, surface = surface, target = { x = label.x, y = label.y + (index - 1) * 0.4 }, color = ARRIVING, scale = 0.9,
        alignment = "center", forces = { shared.EDITOR_FORCE },
      })
      open.flow_mark_colors[#open.flow_marks] = ARRIVING
    end
  end
  for _, label in ipairs(grouped_ends(labels)) do
    -- (a drain that nothing reaches is no dead end: it only shows what could arrive; nor is a belt that inserters empty, see flow_graph's ends)
    local dead = label.arriving == "" and not label.drain and not label.emptied
    local same = flat(label.up_to) == flat(label.plain or label.arriving)
    -- An end facing east or west: its label beside the belt, starting just past its end, on the belt's own row (the next belt's label is a tile
    -- further, clear of it). One facing north or south: above or below it, in the middle, as before.
    local side = label.tip and label.forward and label.forward[2] == 0 and label.forward[1] ~= 0
    local x, y1, y2, align = label.x, label.y - 0.35, label.y + 0.2, "center"
    if side then
      x, align = label.tip.x + label.forward[1] * 1.1, label.forward[1] > 0 and "left" or "right"
      y1, y2 = label.tip.y - 0.44, label.tip.y + 0.02
    end
    open.flow_marks[#open.flow_marks + 1] = rendering.draw_text({
      text = dead and { "lb.flow-dead-end" } or label.arriving, surface = surface, target = { x = x, y = y1 },
      color = dead and DEAD_END or ARRIVING, scale = side and 0.8 or 0.9, alignment = align, forces = { shared.EDITOR_FORCE }, use_rich_text = true,
    })
    open.flow_mark_colors[#open.flow_marks] = dead and DEAD_END or ARRIVING
    if not same and label.up_to ~= "" then
      open.flow_marks[#open.flow_marks + 1] = rendering.draw_text({
        text = { "lb.flow-up-to", label.up_to }, surface = surface, target = { x = x, y = y2 },
        color = UP_TO, scale = side and 0.65 or 0.75, alignment = align, forces = { shared.EDITOR_FORCE }, use_rich_text = true,
      })
      open.flow_mark_colors[#open.flow_marks] = UP_TO
    end
  end
end

-- A thin bar in the top panel of the editing area, always there: full when the figures are current, and while they follow a change it says how far
-- along the new ones are (by how much work the last figures took; it stays just short of full until they are done). The regular check that the
-- figures are still right does not touch it.
-- (the bars that show it are the GUI's: see lab.progress_listener in gui/dashboard.lua)
local function set_progress(player, value)
  if storage.lb and storage.lb.progress_log then
    -- (for measuring how the bar goes, see underground_supply_test.py: the tick and the value of every step)
    local log = storage.lb.progress_log
    log[#log + 1] = { game.tick, math.floor(value * 1000) / 1000 }
  end
  if lab.progress_listener and player and player.valid then
    lab.progress_listener(player, value)
  end
end

-- How far the work is, on the bar. After the wait before it starts (0 to 0.1), by the ticks of work done (reading the design, solving, working out
-- what holds the machines back: one step a tick each) against the ticks the last working-out of this edit took (see below for the solving), so that it moves evenly whatever the
-- stages take; towards the end it slows down rather than stand still or jump. The first time, with nothing to go by, each stage has a stretch of
-- its own (reading to 0.3, solving to 0.8, the rest to 0.98), gone through by what is known of it. It never goes back.
local STRETCH = { read = { 0.1, 0.3 }, solve = { 0.3, 0.8 }, finish = { 0.8, 0.98 } }
local function job_progress(player, open, job, stage, fraction)
  if not job.changed then
    return
  end
  -- (the solving counted by its units of work against the last time's, not by its ticks: a part found in the cache counts the units it took when it
  -- was worked out but is gone through at once, and by ticks the bar crept along and then jumped to the end)
  local last = open and open.flow_last_parts
  local expected = last and (last.reads + last.solve + last.finish)
  local done = 0
  if last then
    local solved = stage == "read" and 0 or stage == "solve" and math.max(0, math.min(1, fraction or 0)) or 1
    done = math.min(job.reads or 0, last.reads) + solved * last.solve + (job.finish_steps or 0)
  end
  local value
  if expected and expected > 10 then
    local share = done / expected
    if share > 0.9 then
      -- (past nine tenths of what it took last time: the rest goes ever more slowly, as it would take longer this time)
      share = 0.9 + 0.08 * (1 - 1 / (1 + (done - 0.9 * expected) / (0.1 * expected)))
    end
    value = 0.1 + 0.88 * share
  else
    local stretch = STRETCH[stage]
    value = stretch[1] + (stretch[2] - stretch[1]) * math.max(0, math.min(1, fraction or 0))
  end
  if job.shown and value < job.shown then
    value = job.shown
  end
  job.shown = value
  set_progress(player, value)
end

local function show_reading(player, job, reader, open)
  -- (by the steps the last reading took, when there is one: the phases of the reading are of very different lengths)
  local expected = open and open.flow_last_reads
  local done = expected and expected > 0 and math.min(0.98, job.reads / expected) or reader.progress()
  job_progress(player, open, job, "read", done)
end

local function show_progress(player, job, units, expected, open)
  local done = expected and expected > 0 and math.min(1, units / expected) or (1 - 1 / (1 + job.yields / 100))
  job_progress(player, open, job, "solve", done)
end

-- What is done with an answer (or a failure to find one).
local function conclude(player, open, surface, ok, result)
  if not ok or result.error then
    local reason = tostring(ok and result.error or result)
    if reason ~= open.flow_failed then
      log("living-blueprints: flow failed: " .. reason)
    end
    open.flow_failed = reason
    result = { tiles = {}, ends = {} }
  end
  -- A figure that took many rounds to settle is not worth working out every second.
  open.flow_wait = game.tick + ((result.iterations or 0) > 60 and 3600 or 0)
  show(player, open, surface, result)
  -- What is drawn from, kept (without the tiles that are no belt end) so that what is drawn over the figures can change without working them out again.
  local tiles = {}
  for _, tip in ipairs(result.ends or {}) do
    tiles[tip.key] = result.tiles and result.tiles[tip.key]
  end
  open.flow_result = { ends = result.ends, tiles = tiles, machines = result.machines, fluid_ends = result.fluid_ends,
    approximate = result.approximate, too_large = result.too_large }
  set_progress(player, 1)
  if lab.flow_listener and open.flow_report then
    lab.flow_listener(player, open.flow_report)
  end
end

-- How many things stand in the area, for whether the design changed: not what comes and goes by itself (see PASSING; each launch of a rocket set
-- the figures working again)
local COUNT_SKIPPED = { "rocket-silo-rocket", "rocket-silo-rocket-shadow", "cargo-pod", "item-entity", "smoke-with-trigger", "particle-source",
  "character-corpse", "corpse", "resource" }
local function count_parts(surface, area)
  return surface.count_entities_filtered({ area = area_box(area), type = COUNT_SKIPPED, invert = true })
end

-- Whether the design is still as it was when a job began (its count of parts and its signature as last seen): an answer for it still fits.
local function unchanged_since(job, open, surface, area)
  return surface and area and count_parts(surface, area) == job.count and known_signature(open, surface, area) == job.signature
end

-- The figures of the last few states of the design, by its count of parts and signature (what decides that it changed): a change undone, or a
-- switch back to an alternative tried a moment ago, shows its figures at once instead of working them out again. Kept with the edit, in storage
-- (every machine of a multiplayer game has the same), for as long as it is open, and not for a large design (its figures take room in the save).
local CACHE_STATES = 6
local CACHE_PARTS = 2000

local function cache_put(open, count, sign, result)
  if not (count and sign and result) or count > CACHE_PARTS or result.error then
    return
  end
  local key = count .. "#" .. sign
  local cache = open.flow_cache or {}
  for index = #cache, 1, -1 do
    if cache[index].key == key then
      table.remove(cache, index)
    end
  end
  table.insert(cache, 1, { key = key, result = result })
  for index = #cache, CACHE_STATES + 1, -1 do
    cache[index] = nil
  end
  open.flow_cache = cache
end

local function cache_get(open, count, sign)
  local key = count .. "#" .. sign
  for _, entry in ipairs(open.flow_cache or {}) do
    if entry.key == key then
      return entry.result
    end
  end
end

local function stop_job(player_index, open)
  running[player_index] = nil
  if open then
    open.flow_job = nil
  end
end

-- How long the building must have paused before the figures of a large design are worked out: half a second, a second from 480 parts on. (It
-- grew with the parts, an eighth of a tick each, from when reading the design was done in one tick: a mining outpost of 800 parts waited
-- seconds after every change. The reading and the solving are spread over ticks now, and a change while they run only drops the job.)
local function settle_ticks(count)
  return math.max(30, math.min(60, math.floor(count / 8)))
end

-- At the end of each belt in the editing area: what arrives (white), what could arrive at most if nothing else took any (grey), and when
-- the belt is a dead end, that nothing does. Redrawn only when the figures change.
function lab.refresh_flow(player)
  local open = open_of(player)
  local surface, area = lab.editing_area(player)
  if not (open and surface) then
    return
  end
  -- (not while Add inputs and outputs is still putting them in, a few a tick in a large design: each step was a change that dropped the figures
  -- under way, and the bar began again)
  local wiring = state_root().wiring
  if wiring and wiring[player.index] then
    return
  end
  -- Worked out again at once when something was built, removed or set differently, and otherwise only now and then; after a figure that took
  -- many rounds to settle, only after a while, unless something changed (then after half a second at the earliest).
  local count = count_parts(surface, area)
  -- The signature (what is turned, set or chosen) takes tens of milliseconds to read in a large design: there it is read a band at a time (see
  -- rolling_signature; a change of the number of parts is seen at once).
  -- (the hand sizes of the research count too: the inserters move more or less with them)
  local sign
  if count >= 400 then
    sign = rolling_signature(open, surface, area, count)
  else
    open.flow_bands = nil
    sign = signature(surface, area)
  end
  local changed = count ~= open.flow_count or sign ~= open.flow_signature
  -- (a state seen a moment ago: its figures at once, see cache_put; checked quietly a few seconds later all the same, as after any change, for what
  -- the signature does not read)
  local cached = changed and cache_get(open, count, sign)
  if cached then
    stop_job(player.index, open)
    open.flow_count, open.flow_signature, open.flow_last = count, sign, game.tick
    open.flow_changed_at, open.flow_seen = nil, nil
    set_stale(open, false)
    conclude(player, open, surface, true, cached)
    open.flow_recheck = game.tick + RECHECK_TICKS
    open.flow_cache_hits = (open.flow_cache_hits or 0) + 1
    return
  end
  if changed then
    -- (at once: the figures drawn are out of date from now until the new ones are worked out)
    set_stale(open, true)
    if not open.flow_job then
      -- (waiting for the building to pause: the first tenth of the bar, by how long the wait is)
      open.flow_changed_at = open.flow_changed_at or game.tick
      local wait = settle_ticks(count)
      set_progress(player, 0.02 + 0.08 * math.min(1, (game.tick - open.flow_changed_at) / wait))
    end
  end
  -- In a large design the figures are worked out once the building has paused (reading it takes tenths of a second): they follow a change after
  -- a wait that grows with the number of parts, and not at all while the player keeps building.
  if changed and count >= 400 and not open.flow_job then
    local state = count .. ":" .. sign
    if open.flow_seen ~= state then
      open.flow_seen, open.flow_seen_at = state, game.tick
      return
    end
    if game.tick < open.flow_seen_at + settle_ticks(count) then
      return
    end
  end
  if open.flow_job then
    -- (a job under way is dropped when the design changed, and goes on when it did not)
    if not changed then
      return
    end
    if storage.lb.flow_change_log then
      -- (for tests: what changed, by the count and the parts of the signature that differ)
      local before, now = {}, {}
      for piece in tostring(open.flow_signature or ""):gmatch("[^,|]+") do before[piece] = true end
      for piece in tostring(sign):gmatch("[^,|]+") do now[piece] = true end
      local gone, new = {}, {}
      for piece in pairs(before) do if not now[piece] then gone[#gone + 1] = piece end end
      for piece in pairs(now) do if not before[piece] then new[#new + 1] = piece end end
      log("living-blueprints: flow job dropped: count " .. tostring(open.flow_count) .. " -> " .. tostring(count) .. " gone "
        .. table.concat(gone, " ", 1, math.min(#gone, 5)) .. " new " .. table.concat(new, " ", 1, math.min(#new, 5)))
    end
    stop_job(player.index, open)
  end
  if changed then
    if game.tick < (open.flow_last or 0) + 30 then
      return
    end
  elseif not (open.flow_recheck and game.tick >= open.flow_recheck)
      and (game.tick < (open.flow_wait or 0) or game.tick < (open.flow_last or 0) + 1800) then
    return
  end
  -- (a recheck due: done now, once)
  open.flow_recheck = nil
  open.flow_count, open.flow_signature, open.flow_last = count, sign, game.tick
  -- (a design with no name of its own is named after what its machines make at once, before the figures come: see lab.name_from_parts)
  if changed then
    perf.try("naming by parts", lab.name_from_parts, player)
  end
  local slice = units_per_tick()
  if slice <= 0 then
    local ok, result = pcall(flow_graph.solve, surface, area_box(area), solve_options(player))
    conclude(player, open, surface, ok, result)
    if ok then
      cache_put(open, count, sign, result)
    end
    return
  end
  -- The reading of the world and then the solving are done a slice a tick (lab.flow_step), from here on.
  open.flow_job = { slice = slice, yields = 0, reads = 0, count = count, signature = sign, changed = changed }
  open.flow_changed_at = nil
  running[player.index] = { job = open.flow_job }
end

-- Makes the reading of a job again (after a load): the same steps as were done, so that it gets to the same graph on every machine.
local function resume_reader(player, job, surface, area)
  local reader = flow_graph.reader(surface, area_box(area), solve_options(player))
  for _ = 1, job.reads do
    if reader.early or reader.step(read_units(job), job.slice) then
      break
    end
  end
  return reader
end

-- Makes the solving of a job (again, after a load): the same job, brought to where it was by as many slices as were done.
local function resume_job(player, job)
  local stage = perf.stages("starting the solving")
  local work = flow_core.job(job.graph, solve_options(player))
  stage("job")
  for _ = 1, job.yields do
    if work:run(job.slice) then
      break
    end
  end
  local entry = { job = job, work = work }
  -- (the quick estimate first, when it was not done yet: brought to the same slice)
  if not job.quick_done then
    entry.quick = flow_core.job(job.graph, quick_options(player))
    for _ = 1, job.quick_yields or 0 do
      if entry.quick:run(job.slice) then
        break
      end
    end
  end
  if job.solved then
    -- (the slice the solving ended on, and the steps of the finishing that were done: see lab.flow_step)
    work:run(job.slice)
    local surface, area = lab.editing_area(player)
    entry.built = surface and flow_graph.prepare(surface, area_box(area), solve_options(player)).built
    entry.finisher = entry.built and flow_graph.finisher(entry.built, work.result) or nil
    for _ = 1, job.finish_steps or 0 do
      if not entry.finisher or entry.finisher.step() then
        break
      end
    end
  end
  return entry
end

-- The figures are worked out again at once (what is drawn over them changed, not the design).
function lab.flow_reset(player)
  local open = open_of(player)
  if open then
    open.flow_count, open.flow_key, open.flow_last = nil, nil, 0
    -- (what the figures were worked out under changed, where the design is built, say: the figures kept are of no use now)
    open.flow_cache = nil
  end
end

-- The mouse over a machine with a figure that holds it back: what the signs under the figure mean, in words, in a tooltip under the machine
-- (the drawn figures can have no tooltip of their own); gone when the mouse leaves it.
local WHY = "lb-flow-why"
function lab.flow_hover(player)
  local shown = player.gui.screen[WHY]
  if shown then
    shown.destroy()
  end
  local selected = player.selected
  local open = selected and selected.valid and open_of(player)
  local why = open and open.flow_why and open.flow_why[selected.position.x .. "," .. selected.position.y]
  if not (why and selected.surface == player.surface) then
    return
  end
  local frame = player.gui.screen.add({ type = "frame", name = WHY, direction = "vertical", style = "tooltip_frame" })
  frame.ignored_by_interaction = true
  local label = frame.add({ type = "label", caption = why.text })
  label.style.single_line = false
  label.style.maximal_width = 380
  -- (under the machine, where it is on the screen: the view is centred on the player, or on the place looked at from afar)
  local resolution, zoom, centre = player.display_resolution, player.zoom or 1, player.position
  local x = resolution.width / 2 + (why.x - centre.x) * 32 * zoom - 190 * player.display_scale
  local y = resolution.height / 2 + (why.y - centre.y) * 32 * zoom + 8
  frame.location = { x = math.max(0, math.min(x, resolution.width - 400 * player.display_scale)), y = math.max(0, math.min(y, resolution.height - 220 * player.display_scale)) }
end

-- What is drawn over the figures changed (the machine status was turned on or off): drawn again from the figures at hand, and worked out again only
-- when there are none that are current.
function lab.flow_redraw(player)
  local open = open_of(player)
  local surface = lab.editing_area(player)
  -- (the figures at hand are drawn again whatever is under way: a recheck that runs on goes on, and figures that are out of date stay dimmed until
  -- the new ones come; dropping the work under way made a toggle of the machine status start a design's figures over)
  if open and surface and open.flow_result then
    local stale = open.flow_stale
    open.flow_stale = false
    show(player, open, surface, open.flow_result)
    if stale then
      set_stale(open, true)
    end
    if lab.flow_listener and open.flow_report then
      lab.flow_listener(player, open.flow_report)
    end
  elseif open and not open.flow_job then
    lab.flow_reset(player)
  end
end

-- (for tests: as if the game had been saved and loaded, or joined late)
function lab.flow_forget_running()
  running = {}
end

-- One slice of every solving under way; the one that finishes shows its answer.
local flow_step_all

-- A tick of the figures' jobs. A job that fails (an error in the reading, the solving or the finishing) would fail again every tick: all the jobs
-- under way are stopped instead, and written to the log; each starts again with the next change to its design.
function lab.flow_step()
  if storage.lb.strict then
    return flow_step_all()
  end
  local ok, message = pcall(flow_step_all)
  if not ok then
    log("living-blueprints: the figures' work failed and is stopped: " .. tostring(message))
    for index, open in pairs(shared.state_root().open or {}) do
      if open.flow_job then
        stop_job(index, open)
      end
    end
  end
end

flow_step_all = function()
  -- (players editing the same design share one session and its job, which gets one slice a tick, not one for each of them: a machine that joins
  -- the game takes up a job by repeating exactly the slices it has had)
  local stepped_sessions = {}
  for index, open in pairs(shared.state_root().open or {}) do
    local job = open.flow_job
    local player = job and not stepped_sessions[open] and game.get_player(index)
    stepped_sessions[open] = true
    if job and player and player.valid and not job.graph then
      -- Reading the world into the graph, a piece a tick.
      local surface, area = lab.editing_area(player)
      local entry = running[index]
      if not (surface and area) then
        stop_job(index, open)
      else
        if not (entry and entry.job == job and entry.reader) then
          local made, reader = pcall(resume_reader, player, job, surface, area)
          entry = made and { job = job, reader = reader } or nil
          running[index] = entry
        end
        local reader = entry and entry.reader
        if not reader then
          stop_job(index, open) -- (the world changed under the replay)
        else
          local stepped, finished = true, reader.early ~= nil
          if not finished then
            -- (timed by the phase of the reading, when timing is on: see runtime/base/perf.lua)
            local label = storage.lb.perf and reader.phase and ("lab.read " .. reader.phase()) or "lab.read"
            stepped, finished = perf.measure(label, pcall, reader.step, read_units(job), job.slice)
            job.reads = job.reads + 1
          end
          if not stepped then
            -- (a part removed while the world was being read: the design changed, so the job is dropped and the next look starts again; anything
            -- else is a failure to report)
            local changed = not unchanged_since(job, open, surface, area)
            stop_job(index, open)
            if not changed then
              conclude(player, open, surface, false, finished)
            end
          elseif finished then
            -- (a design changed while it was read has a graph that does not fit: it is left, and the next look starts a new job)
            local unchanged = unchanged_since(job, open, surface, area)
            open.flow_last_reads = job.reads
            stop_job(index, open)
            if unchanged then
              if reader.early then
                conclude(player, open, surface, true, reader.early)
              else
                open.flow_job = { graph = reader.built.graph, slice = job.slice, yields = 0, reads = job.reads, count = job.count, signature = job.signature,
                  changed = job.changed, shown = job.shown }
                running[index] = { job = open.flow_job, built = reader.built }
              end
            end
          else
            show_reading(player, job, reader, open)
          end
        end
      end
    elseif job and player and player.valid then
      local entry = running[index]
      if not (entry and entry.job == job and entry.work) then
        local built = entry and entry.job == job and entry.built or nil
        entry = resume_job(player, job)
        -- (the graph read before, when there is one; a replay of a job being finished has made its own)
        entry.built = built or entry.built
        running[index] = entry
      end
      if not job.quick_done then
        -- First a quick estimate, a few ticks of work, drawn as provisional figures, so that what a change did can be seen at once; the real figures
        -- replace them when they are worked out. (Only after a change: figures worked out again for nothing new keep what is shown.)
        if not entry.quick then
          entry.quick = flow_core.job(job.graph, quick_options(player))
        end
        local done_quick = not job.changed or perf.measure("lab.quick", entry.quick.run, entry.quick, job.slice)
        if not done_quick then
          job.quick_yields = (job.quick_yields or 0) + 1
        else
          job.quick_done = true
          local surface, area = lab.editing_area(player)
          local unchanged = unchanged_since(job, open, surface, area)
          if job.changed and unchanged and entry.built and entry.quick.result then
            -- (the belt figures and machine figures, without the working out of what holds the machines back)
            local ok, estimate = pcall(flow_graph.finish, entry.built, entry.quick.result, false, { diagnosis = {}, links_of = {} })
            if ok and estimate then
              -- (only drawn: the report of the figures, which the dashboard and the tests read, keeps the last real one)
              local kept = open.flow_report
              perf.measure("lab.provisional", show, player, open, surface, estimate, true)
              open.flow_report = kept
              open.flow_provisional_tick = game.tick
            end
          end
          entry.quick = nil
        end
      elseif not job.solved then
        local done_now = perf.measure(job.yields == 0 and "lab.solve first" or "lab.solve", entry.work.run, entry.work, job.slice)
        -- (the collection of garbage is given a little work each tick: the solving makes many small tables, and left to itself the collection
        -- ended in one large step of tens of milliseconds every so often; it is the same work, spread out. It touches nothing of the game.)
        collectgarbage("step", GC_STEP_KB)
        if not done_now then
          job.yields = job.yields + 1
          if job.yields % 2 == 0 then
            show_progress(player, job, entry.work:units(), open.flow_last_units, open)
          end
        else
          -- Solved: what holds each machine back is worked out on the next ticks, a stage at a time (see flow_graph.finisher), and the figures are
          -- shown when that is done. (In the tick the solving ended it held the game up for a third of a second in a design of fifty machines.)
          open.flow_last_units = entry.work:units()
          job.solved, job.finish_steps = true, 0
        end
      else
        if not entry.finisher then
          local surface, area = lab.editing_area(player)
          local built = entry.built
          if not built and surface then
            built = flow_graph.prepare(surface, area_box(area), solve_options(player)).built
          end
          entry.built = built
          entry.finisher = built and flow_graph.finisher(built, entry.work.result) or nil
        end
        local finished = not entry.finisher or perf.measure("lab.finish", entry.finisher.step)
        job.finish_steps = job.finish_steps + 1
        job_progress(player, open, job, "finish", 1 - 1 / (1 + job.finish_steps / 12))
        if finished then
          open.flow_done = { tick = game.tick, yields = job.yields }
          -- (the ticks it all took, for the bar of the next time: see job_progress)
          if job.changed then
            open.flow_last_parts = { reads = job.reads or 0, solve = job.yields or 0, finish = job.finish_steps }
          end
          local surface, area = lab.editing_area(player)
          stop_job(index, open)
          -- (a design changed since the job began has an answer that no longer fits: it is left, and the next look starts a new job)
          local unchanged = unchanged_since(job, open, surface, area)
          if unchanged and entry.finisher and entry.finisher.result then
            perf.measure("lab.conclude", conclude, player, open, surface, true, entry.finisher.result)
            cache_put(open, job.count, job.signature, entry.finisher.result)
            -- After a change the figures are worked out once more a few seconds later, quietly (the parts that are the same come from the cache):
            -- what the game settles a moment after a build (how pipes join, say) or what no signature reads would otherwise stay on show until
            -- the look of every half minute. (A design grown bit by bit showed a machine at half its speed until then.)
            if job.changed then
              open.flow_recheck = game.tick + RECHECK_TICKS
            end
          end
        end
      end
    end
  end
end

-- The edit is left with nothing changed: the account of its figures is the design's (see map.show_info).
function lab.keep_flow_summary(player)
  local open = shared.state_root().open[player.index]
  if open and open.flow_summary and not open.flow_stale then
    storage.lb.summaries = storage.lb.summaries or {}
    storage.lb.summaries[open.definition] = open.flow_summary
  end
end
