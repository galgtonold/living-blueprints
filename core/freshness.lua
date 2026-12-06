-- How spoiled the items of a solved flow graph are where they go (Space Age's spoiling items): for every lane and machine, a fraction by item,
-- 0 for fresh and 1 for spoiled (the game's spoil percent), from what the supplies put on, how long each lane takes to cross, how long items
-- wait in machines, and how a craft passes its ingredients' spoiling on. Pure Lua, no game calls; worked out after flow.solve.
--
-- Measured in the game (a biochamber, 2.1):
--  * a crafted item starts as spoiled as its spoiling ingredients are on average, each counted as many times as the recipe takes it (15 mash at
--    60% and 12 jelly at 0% made bioflux at 33.5%), and goes on spoiling from the start of the craft;
--  * a product the recipe marks to come out fresh (reset_freshness_on_craft: pentapod eggs, bacteria cultivation) is fresh at the end of the
--    craft, however spoiled its ingredients were;
--  * the spoil percent is passed on as it is, whatever the spoil time of the product (yumako at 60% gave mash at 60%).
-- Items of one kind put together in one slot (a machine's input) share their spoiling: a slot is a well mixed store, so what a machine takes from
-- it has waited, on average, as long as what the slot holds takes to be used (Little's law). On a belt that moves freely an item takes the lane's
-- crossing time; on one backed up from where it is taken off, the lane stands packed and moves only as fast as it is emptied, so the crossing
-- takes as much longer as the lane carries less than it could.
local flow = require("core.flow")

local freshness = {}

local EPSILON = 1e-9
-- (a machine's inserters fill it up to about one craft and what 1.166 seconds of work take, as the game's automated insertion limit has it)
local INSERTION_SECONDS = 1.166
-- (a lane that carries next to nothing while backed up would take for ever: held to this many times its crossing time)
local MOST_SLOWER = 1000

-- Crafts of one machine that its inserters keep in its input: one, and as many more as 1.166 seconds of work take.
local function buffered_crafts(cycle)
  if not cycle or cycle <= 0 then
    return 1
  end
  return 1 + math.ceil(INSERTION_SECONDS / cycle - 1e-9)
end
freshness.buffered_crafts = buffered_crafts

-- Seconds an item waits in a machine before a craft takes it, and after the craft before it is taken away. `machine` is the graph's, `result` the
-- solver's. Running at full speed or held back by room for its products, its input stands full: an item waits for the crafts it holds to be done.
-- Held back by an ingredient, the input is nearly empty: an item waits half a craft for the rest. A machine held back by room keeps its products
-- as long again.
local function waits(machine, result)
  local count = machine.count or 1
  local max = (result and result.max) or machine.base_max or machine.max or 0
  local crafts = result and result.crafts or 0
  if max <= EPSILON or crafts <= EPSILON then
    return 0, 0, 0
  end
  local cycle = count / max -- seconds of one craft of one machine
  local each = crafts / count -- crafts a second of one machine
  local reason = result and result.limited_by or "speed"
  local held = buffered_crafts(cycle)
  local input_wait, output_wait
  if reason == "speed" or reason:sub(1, 7) == "output:" then
    input_wait = math.max(0, held - 0.5) / each
  else
    input_wait = 0.5 / each
  end
  if reason:sub(1, 7) == "output:" then
    output_wait = held / each
  else
    output_wait = 0
  end
  return input_wait, cycle, output_wait
end
freshness.waits = waits

-- The order to go through the nodes and machines in: each after what it reads, as far as loops allow (a loop is cut at the first node, in the
-- order the graph declares them, that is left).
local function ordered(graph)
  local writer = {}
  for _, id in ipairs(graph.order) do
    local _, outs = flow.node_edges(graph.nodes[id])
    for _, edge in ipairs(outs) do
      if edge then writer[edge] = id end
    end
  end
  local deps, after, keys = {}, {}, {}
  local function depends(key, on)
    if on and on ~= key then
      deps[key] = deps[key] or {}
      if not deps[key][on] then
        deps[key][on] = true
        after[on] = after[on] or {}
        table.insert(after[on], key)
      end
    end
  end
  local machine_ids = {}
  for id in pairs(graph.machines) do machine_ids[#machine_ids + 1] = id end
  table.sort(machine_ids)
  for _, id in ipairs(graph.order) do
    keys[#keys + 1] = id
    local node = graph.nodes[id]
    local ins = flow.node_edges(node)
    for _, edge in ipairs(ins) do
      if edge then depends(id, writer[edge]) end
    end
    if node.kind == "tap" and node.spec.machine then
      depends("m:" .. node.spec.machine, id)
    elseif node.kind == "drop" and node.spec.machine then
      depends(id, "m:" .. node.spec.machine)
    end
  end
  for _, id in ipairs(machine_ids) do
    keys[#keys + 1] = "m:" .. id
  end
  local left, order, done = {}, {}, {}
  for index, key in ipairs(keys) do
    local n = 0
    for _ in pairs(deps[key] or {}) do n = n + 1 end
    left[key] = n
  end
  local ready, head = {}, 1
  for _, key in ipairs(keys) do
    if left[key] == 0 then ready[#ready + 1] = key end
  end
  local cursor = 1
  while #order < #keys do
    local key = ready[head]
    if key then
      head = head + 1
    else
      -- (a loop: the first left in the declared order goes next)
      while done[keys[cursor]] do cursor = cursor + 1 end
      key = keys[cursor]
    end
    if not done[key] then
      done[key] = true
      order[#order + 1] = key
      for _, next_key in ipairs(after[key] or {}) do
        left[next_key] = left[next_key] - 1
        if left[next_key] == 0 and not done[next_key] then
          ready[#ready + 1] = next_key
        end
      end
    end
  end
  return order
end

-- `solution` is what flow.solve gave for `graph`. `spoil(item)` is the seconds an item of that kind takes to spoil (nil: it never does).
-- Read from the graph as well: a lane's `seconds` (to cross it at the belt's speed; none: at once), a source's `spoiled` (item -> fraction it is
-- put on with) and a machine's `fresh` (true, or the set of its products that always come out fresh: the game's reset_freshness_on_craft).
-- Returns { lanes = { edge -> { item -> fraction, as the items leave the lane } }, machines = { id -> { inputs, outputs } (as a craft takes
-- them; as they are taken away) }, spoils = { { lane or machine, item }, ... } (where an item first spoils on its way) } or nil when nothing
-- in the graph spoils.
function freshness.compute(graph, solution, spoil)
  local spoils_here = {}
  local any = false
  local function seconds_of(item)
    local known = spoils_here[item]
    if known == nil then
      known = spoil(item) or false
      if known and known <= 0 then known = false end
      spoils_here[item] = known
    end
    return known
  end
  local function flow_of(edge)
    local lane = solution.lanes[edge]
    return lane and lane.flow or {}
  end
  for edge in pairs(graph.edges) do
    for item, rate in pairs(flow_of(edge)) do
      if rate > EPSILON and seconds_of(item) then any = true break end
    end
    if any then break end
  end
  if not any then
    return nil
  end
  -- (how long each lane takes to cross: its own seconds, longer where it stands backed up)
  local crossing = {}
  local function crossing_of(edge)
    local known = crossing[edge]
    if known then return known end
    local declared = graph.edges[edge]
    local seconds = declared and declared.seconds or 0
    local lane = solution.lanes[edge]
    if seconds > 0 and lane and lane.room ~= nil and lane.total > EPSILON then
      local capacity = lane.capacity or (declared and declared.capacity) or 0
      -- (backed up: nothing after it can take more, and less goes along it than could come to it, so what feeds it is held back. With no room
      -- but all that could come, it is a belt whose takers use all it brings, moving freely: a machine short of what it brings has no room
      -- left for more either)
      local could = lane.up_to_total or lane.total
      if lane.room <= 1e-6 * math.max(1, capacity) and lane.total < capacity * (1 - 1e-3) and lane.total < could * (1 - 1e-3) then
        seconds = seconds * math.min(MOST_SLOWER, capacity / lane.total)
      end
    end
    crossing[edge] = seconds
    return seconds
  end
  local start, finish = {}, {} -- edge -> item -> fraction, where items come onto the lane and where they leave it
  local machine_in, machine_out = {}, {}
  local function set_start(edge, values)
    if not edge then return end
    start[edge] = values
    local seconds = crossing_of(edge)
    local out = {}
    for item, value in pairs(values) do
      local life = seconds_of(item)
      if life then
        out[item] = value + seconds / life
      end
    end
    finish[edge] = out
  end
  -- (only the spoiling items that are there: what a lane carries, by flow)
  local function spoiling_flow(edge)
    local out = {}
    for item, rate in pairs(flow_of(edge)) do
      if rate > EPSILON and seconds_of(item) then out[item] = rate end
    end
    return out
  end
  local function mixed(parts)
    -- parts: { { values, weights } }: the flow-weighted average of each item
    local sum, weight = {}, {}
    for _, part in ipairs(parts) do
      for item, w in pairs(part[2]) do
        local value = part[1] and part[1][item]
        if value and w > EPSILON then
          sum[item] = (sum[item] or 0) + value * w
          weight[item] = (weight[item] or 0) + w
        end
      end
    end
    local out = {}
    for item, w in pairs(weight) do out[item] = sum[item] / w end
    return out
  end
  -- (what each tap takes, by item: what reaches it less what goes on)
  local taps_of = {}
  for _, id in ipairs(graph.order) do
    local node = graph.nodes[id]
    if node.kind == "tap" and node.spec.machine then
      taps_of[node.spec.machine] = taps_of[node.spec.machine] or {}
      table.insert(taps_of[node.spec.machine], node)
    end
  end
  local function taken(node)
    local into, on = flow_of(node.spec.from), flow_of(node.spec.to)
    local out = {}
    for item, rate in pairs(into) do
      local took = rate - (on[item] or 0)
      if took > EPSILON and seconds_of(item) then out[item] = took end
    end
    return out
  end
  -- (a product that always comes out fresh: `fresh` is true for all of a machine's products, or a set of item names, of any quality)
  local function always_fresh(machine, item)
    local fresh = machine.fresh
    if fresh == true then return true end
    if type(fresh) ~= "table" then return false end
    return fresh[item] or fresh[(item:match("^(.-)@") or item)] or false
  end
  local function machine_step(id)
    local machine = graph.machines[id]
    local result = solution.machines[id]
    local parts = {}
    for _, tap in ipairs(taps_of[id] or {}) do
      parts[#parts + 1] = { finish[tap.spec.from], taken(tap) }
    end
    local arrived = mixed(parts)
    if machine.store then
      -- (a chest hands on what it gets as it gets it)
      machine_in[id], machine_out[id] = arrived, arrived
      return
    end
    if machine.spoil then
      -- (an item spoiling where it stands, see flow_graph.lua: what it turns into is new, fresh; and it is no machine that waits or is warned of)
      local out = {}
      for item in pairs(machine.outputs) do
        if seconds_of(item) then out[item] = 0 end
      end
      machine_in[id], machine_out[id] = {}, out
      return
    end
    local input_wait, cycle, output_wait = waits(machine, result)
    local at_start = {}
    for item, value in pairs(arrived) do
      at_start[item] = value + input_wait / seconds_of(item)
    end
    local sum, count = 0, 0
    for item, amount in pairs(machine.inputs) do
      if seconds_of(item) then
        sum = sum + (at_start[item] or 0) * amount
        count = count + amount
      end
    end
    local base = count > 0 and sum / count or 0
    local out = {}
    for item in pairs(machine.outputs) do
      local life = seconds_of(item)
      if life then
        if always_fresh(machine, item) then
          out[item] = output_wait / life
        else
          out[item] = base + (cycle + output_wait) / life
        end
      end
    end
    machine_in[id], machine_out[id] = at_start, out
  end
  local function node_step(id)
    local node = graph.nodes[id]
    local spec = node.spec
    local kind = node.kind
    if kind == "source" then
      local values = {}
      for item in pairs(spoiling_flow(spec.out)) do
        values[item] = spec.spoiled and spec.spoiled[item] or 0
      end
      set_start(spec.out, values)
    elseif kind == "splitter" then
      local values = finish[spec.from] or {}
      set_start(spec.to[1], values)
      set_start(spec.to[2], values)
    elseif kind == "merge" then
      set_start(spec.to, mixed({ { finish[spec.main], spoiling_flow(spec.main) }, { finish[spec.side], spoiling_flow(spec.side) } }))
    elseif kind == "join" then
      set_start(spec.to, mixed({ { finish[spec.a], spoiling_flow(spec.a) }, { finish[spec.b], spoiling_flow(spec.b) } }))
    elseif kind == "drop" then
      local before, after = spoiling_flow(spec.from), spoiling_flow(spec.to)
      local put = {}
      for item, rate in pairs(after) do
        local added = rate - (before[item] or 0)
        if added > EPSILON then put[item] = added end
      end
      set_start(spec.to, mixed({ { finish[spec.from], before }, { machine_out[spec.machine], put } }))
    elseif kind ~= "sink" and spec.to then
      -- (a pass or a tap: what is not taken goes on as it is)
      set_start(spec.to, finish[spec.from] or {})
    end
  end
  local order = ordered(graph)
  local function changed(before, now)
    for item, value in pairs(now or {}) do
      local was = before and before[item]
      if not was or math.abs(was - value) > 1e-7 then return true end
    end
    return false
  end
  for _ = 1, 200 do
    local moved = false
    for _, key in ipairs(order) do
      if key:sub(1, 2) == "m:" then
        local id = key:sub(3)
        local was = machine_out[id]
        machine_step(id)
        moved = moved or changed(was, machine_out[id])
      else
        local node = graph.nodes[key]
        local _, outs = flow.node_edges(node)
        local was = {}
        for index, edge in ipairs(outs) do was[index] = edge and finish[edge] end
        node_step(key)
        for index, edge in ipairs(outs) do
          if edge and changed(was[index], finish[edge]) then moved = true end
        end
      end
    end
    if not moved then break end
  end
  -- Where each item first spoils on its way: a lane it comes onto still good and leaves spoiled, or a machine whose craft takes it spoiled.
  local spoils, named = {}, {}
  -- (and every lane an item comes onto good and leaves spoiled, not only the first: the places it turns into what it spoils into)
  local crossings = {}
  for _, key in ipairs(order) do
    if key:sub(1, 2) == "m:" then
      local id = key:sub(3)
      for item, value in pairs(machine_in[id] or {}) do
        if value >= 1 and not named[item] then
          named[item] = true
          spoils[#spoils + 1] = { machine = id, item = item }
        end
      end
    else
      local _, outs = flow.node_edges(graph.nodes[key])
      for _, edge in ipairs(outs) do
        for item, value in pairs(edge and finish[edge] or {}) do
          if value >= 1 and (start[edge][item] or 0) < 1 then
            crossings[#crossings + 1] = { lane = edge, item = item }
            if not named[item] then
              named[item] = true
              spoils[#spoils + 1] = { lane = edge, item = item }
            end
          end
        end
      end
    end
  end
  local machines = {}
  for id in pairs(graph.machines) do
    if machine_in[id] or machine_out[id] then
      machines[id] = { inputs = machine_in[id] or {}, outputs = machine_out[id] or {} }
    end
  end
  return { lanes = finish, machines = machines, spoils = spoils, crossings = crossings }
end

return freshness
