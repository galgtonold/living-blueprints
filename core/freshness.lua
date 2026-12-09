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

-- Seconds a product waits in a machine's output before an inserter takes it, by product (measured in the game, copper bacteria, made one craft
-- in ten, with spoilage every craft): what stands there of it over how many of it are made a second (Little's law). An inserter with a hand of
-- more than one waits for a full hand of an item from a working machine: half a hand stands there on average (a hand of 3: 1.6 bacteria, they
-- left 26 % spoiled where the figures had 7 %). Held back by room, the output stands full: of a product every craft, the crafts it holds
-- (`output_wait`, as before); of one that comes by chance, a couple stand there all the same, replaced as slowly as it comes (2.1 bacteria behind
-- a slow inserter: 48 % spoiled on the belt, the figures had 15 %). Also the seconds a full hand takes to be made (`fill`), or none.
local function product_wait(machine, result, item, output_wait, hand)
  local crafts = result and result.crafts or 0
  local count = machine.count or 1
  local amount = machine.outputs[item] or 0
  local made = crafts / count * amount * (machine.bonus or 1) -- of this item a second, one machine
  if made <= EPSILON then
    return output_wait
  end
  local standing, fill = 0, nil
  if hand and hand > 1 then
    standing = hand / 2
    fill = hand / made
  end
  local limited = result and type(result.limited_by) == "string" and result.limited_by:sub(1, 7) == "output:"
  if limited and amount < 1 then
    local cycle = count / math.max((result and result.max) or machine.max or 0, EPSILON)
    standing = math.max(standing, buffered_crafts(cycle) - 1)
  end
  return math.max(output_wait, standing / made), fill
end
freshness.product_wait = product_wait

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
  for _, key in ipairs(keys) do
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

-- `solution` is what flow.solve gave for `graph`. `spoil(item)` is the seconds an item of that kind takes to spoil (nil: it never does);
-- `turns_into(item)`, optional, what it spoils into (else read from the graph's spoil pseudo-machines).
-- Read from the graph as well: a lane's `seconds` (to cross it at the belt's speed; none: at once), a source's `spoiled` (item -> fraction it is
-- put on with) and a machine's `fresh` (true, or the set of its products that always come out fresh: the game's reset_freshness_on_craft).
-- Returns { lanes = { edge -> { item -> fraction, as the items leave the lane } }, machines = { id -> { inputs, outputs } (as a craft takes
-- them; as they are taken away) }, spoils = { { lane or machine, item }, ... } (where an item first spoils on its way), crossings (where it
-- turns, see below), loops (belt loops it spoils on), spread } or nil when nothing in the graph spoils.
function freshness.compute(graph, solution, spoil, turns_into)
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
  -- (how far the items of a lane spread around that, half the width, by item: a supply puts all on alike; a machine's products wait in it for
  -- a hand or for room, some none and some twice as long as on average, see product_wait; a merge holds the oldest and the youngest of both)
  local spread = {}
  local machine_spread = {}
  local held_wait = {} -- machine -> product -> what of its freshness is waiting for room
  local wait_scale = {} -- machine -> how much shorter it waits for room than the solving says, see the loops below
  -- (the lanes of a belt loop, by item: how spoiled what goes round in it is on average, see loops below; none until they are found)
  local looped = {}
  local function set_start(edge, values, spreads)
    if not edge then return end
    spread[edge] = spreads or {}
    local seconds = crossing_of(edge)
    local out = {}
    local round = looped[edge]
    if round then
      local mixed_in = {}
      for item, value in pairs(values) do
        mixed_in[item] = round[item] or value
      end
      values = mixed_in
      spread[edge] = {}
    end
    start[edge] = values
    for item, value in pairs(values) do
      local life = seconds_of(item)
      if life then
        out[item] = (round and round[item]) or (value + seconds / life)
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
    -- parts: { { values, weights, spreads } }: the flow-weighted average of each item, and how far the oldest and the youngest of all lie from it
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
    local out, spreads = {}, {}
    for item, w in pairs(weight) do out[item] = sum[item] / w end
    for _, part in ipairs(parts) do
      for item, w in pairs(part[2]) do
        local value = part[1] and part[1][item]
        if value and w > EPSILON and out[item] then
          local reach = math.abs(value - out[item]) + ((part[3] or {})[item] or 0)
          spreads[item] = math.max(spreads[item] or 0, reach)
        end
      end
    end
    return out, spreads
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
  -- (the largest hand of the inserters that take each machine's products out, by item: see product_wait)
  local hand_of = {}
  for _, id in ipairs(graph.order) do
    local node = graph.nodes[id]
    if node.kind == "drop" and node.spec.machine and node.spec.hand then
      local machine = graph.machines[node.spec.machine]
      hand_of[node.spec.machine] = hand_of[node.spec.machine] or {}
      for item in pairs(machine and machine.outputs or {}) do
        if not node.spec.only or node.spec.only[item] then
          hand_of[node.spec.machine][item] = math.max(hand_of[node.spec.machine][item] or 0, node.spec.hand)
        end
      end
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
      parts[#parts + 1] = { finish[tap.spec.from], taken(tap), spread[tap.spec.from] }
    end
    local arrived, arrived_spread = mixed(parts)
    if machine.store then
      -- (a chest hands on what it gets as it gets it)
      machine_in[id], machine_out[id], machine_spread[id] = arrived, arrived, arrived_spread
      return
    end
    if machine.spoil then
      -- (an item spoiling where it stands, see flow/flow_graph.lua: what it turns into is new, fresh; and it is no machine that waits or is warned of)
      local out = {}
      for item in pairs(machine.outputs) do
        if seconds_of(item) then out[item] = 0 end
      end
      machine_in[id], machine_out[id], machine_spread[id] = {}, out, {}
      return
    end
    local input_wait, cycle, output_wait = waits(machine, result)
    local at_start = {}
    for item, value in pairs(arrived) do
      at_start[item] = value + input_wait / seconds_of(item)
    end
    -- (only what a craft is made of: its fuel, burnt, passes no spoiling on: nutrients from bioflux are as spoiled as the bioflux, however old
    -- the nutrients it burns. A machine's `burns` is what of its inputs is fuel.)
    local burns = machine.burns or {}
    local sum, count = 0, 0
    for item, amount in pairs(machine.inputs) do
      local made_with = amount - (burns[item] or 0)
      if seconds_of(item) and made_with > EPSILON then
        sum = sum + (at_start[item] or 0) * made_with
        count = count + made_with
      end
    end
    local base = count > 0 and sum / count or 0
    -- (the ingredients' spread, as far as the oldest and youngest of them lie from what a craft takes on average)
    local base_spread = 0
    for item, amount in pairs(machine.inputs) do
      if seconds_of(item) and at_start[item] and amount - (burns[item] or 0) > EPSILON then
        base_spread = math.max(base_spread, math.abs(at_start[item] - base) + (arrived_spread[item] or 0))
      end
    end
    local out, out_spread = {}, {}
    for item in pairs(machine.outputs) do
      local life = seconds_of(item)
      if life then
        local wait, fill = product_wait(machine, result, item, output_wait, hand_of[id] and hand_of[id][item])
        local held_back = result and type(result.limited_by) == "string" and result.limited_by:sub(1, 7) == "output:"
        -- (a machine that fills a loop waits less for room where the loop's spoiling makes room faster, see the loops below)
        if held_back and wait_scale[id] then
          wait = wait * wait_scale[id]
        end
        -- (what waits in the output for a hand or for room waits from none to about twice as long as on average)
        local waited = wait > output_wait + EPSILON and wait / life or 0
        local made_at = always_fresh(machine, item) and 0 or base + cycle / life
        if fill and fill >= 1.5 * (1 - made_at) * life then
          -- (a hand that takes well longer to fill than its items last: as many stand there as are made while one lasts, fewer than a hand, and
          -- what leaves is spoiled. Well longer: what comes by chance comes in bursts that fill it now and then, a hand of three made in 24 s of
          -- the 23 the bacteria had left still went on, as in the game.
          -- Copper bacteria behind a hand of eleven: the game's first furnace beside their belt smelted all the ore. Just short of 1, so that
          -- they turn on the first lane they come onto, as what they turn into leaves the machine: at 1 they were never found to cross it)
          out[item] = 1 - 1e-3
          out_spread[item] = 0
        elseif always_fresh(machine, item) then
          out[item] = wait / life
          out_spread[item] = waited
        else
          out[item] = base + (cycle + wait) / life
          out_spread[item] = base_spread + waited
        end
        -- (of that, what waits for room: shorter as what it gives is taken faster, see the loops below)
        held_wait[id] = held_wait[id] or {}
        held_wait[id][item] = held_back and out[item] < 1 - 1e-3 and wait / life or 0
      end
    end
    machine_in[id], machine_out[id], machine_spread[id] = at_start, out, out_spread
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
      set_start(spec.to[1], values, spread[spec.from])
      set_start(spec.to[2], values, spread[spec.from])
    elseif kind == "merge" then
      set_start(spec.to, mixed({ { finish[spec.main], spoiling_flow(spec.main), spread[spec.main] },
        { finish[spec.side], spoiling_flow(spec.side), spread[spec.side] } }))
    elseif kind == "join" then
      set_start(spec.to, mixed({ { finish[spec.a], spoiling_flow(spec.a), spread[spec.a] }, { finish[spec.b], spoiling_flow(spec.b), spread[spec.b] } }))
    elseif kind == "drop" then
      local before, after = spoiling_flow(spec.from), spoiling_flow(spec.to)
      local put = {}
      for item, rate in pairs(after) do
        local added = rate - (before[item] or 0)
        if added > EPSILON then put[item] = added end
      end
      set_start(spec.to, mixed({ { finish[spec.from], before, spread[spec.from] }, { machine_out[spec.machine], put, machine_spread[spec.machine] } }))
    elseif kind ~= "sink" and spec.to then
      -- (a pass or a tap: what is not taken goes on as it is)
      set_start(spec.to, finish[spec.from] or {}, spread[spec.from])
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
  local function settle()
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
  end
  settle()
  -- Belt loops: items that go round and round on lanes that lead back to themselves (a ring of nutrients that the biochambers beside it burn
  -- from, its chamber filling every gap) are not aged once round but for as long as they stay. The inserters along it take what passes them
  -- by chance, so how long an item stays is spread as a chance of leaving each second: of those that come on, as many reach the end of their
  -- life as are not taken before it, e = exp(-c L / N) of them (c taken off a second, N going round, L the life they have left as they come
  -- on), and as many spoil a second as come on less what is taken: c e / (1 - e) (all N over L when nothing is taken). What goes round is as
  -- spoiled as those still good on average, and where it comes on, the spoiling ones turn (see `loops`, for flow_graph.spoil_points).
  -- (measured, a Gleba book's bioflux row: its nutrient ring spoiled 1.08 a second to a filter inserter where the figures had none, as the
  -- average of the ring was more than one life everywhere and no lane was found where it crossed)
  local loops = {}
  do
    -- (which lanes lead to which, through belts, splitters and inserters' places, not through machines)
    local next_of, edge_list = {}, {}
    for _, id in ipairs(graph.order) do
      local node = graph.nodes[id]
      if node.kind ~= "source" and node.kind ~= "sink" then
        local ins, outs = flow.node_edges(node)
        for _, a in ipairs(ins) do
          for _, b in ipairs(outs) do
            if a and b then
              if not next_of[a] then
                next_of[a] = {}
                edge_list[#edge_list + 1] = a
              end
              table.insert(next_of[a], b)
            end
          end
        end
      end
    end
    -- (strongly connected lanes, Tarjan's, without recursion: a long belt is thousands of lanes deep)
    local index, low, on_stack, stack, counter = {}, {}, {}, {}, 0
    local components = {}
    for _, root in ipairs(edge_list) do
      if not index[root] then
        local work = { { root, 1 } }
        counter = counter + 1
        index[root], low[root] = counter, counter
        stack[#stack + 1], on_stack[root] = root, true
        while #work > 0 do
          local top = work[#work]
          local v, i = top[1], top[2]
          local nexts = next_of[v] or {}
          if i <= #nexts then
            top[2] = i + 1
            local w = nexts[i]
            if not index[w] then
              counter = counter + 1
              index[w], low[w] = counter, counter
              stack[#stack + 1], on_stack[w] = w, true
              work[#work + 1] = { w, 1 }
            elseif on_stack[w] then
              low[v] = math.min(low[v], index[w])
            end
          else
            work[#work] = nil
            if #work > 0 then
              local parent = work[#work][1]
              low[parent] = math.min(low[parent], low[v])
            end
            if low[v] == index[v] then
              local members = {}
              repeat
                local w = table.remove(stack)
                on_stack[w] = nil
                members[#members + 1] = w
              until w == v
              local closed = #members > 1
              if not closed then
                for _, w in ipairs(next_of[v] or {}) do
                  if w == v then closed = true end
                end
              end
              if closed then
                components[#components + 1] = members
              end
            end
          end
        end
      end
    end
    local writer_of = {}
    for _, id in ipairs(graph.order) do
      local _, outs = flow.node_edges(graph.nodes[id])
      for _, edge in ipairs(outs) do
        if edge then writer_of[edge] = graph.nodes[id] end
      end
    end
    -- (the nodes that read or write each lane, in the graph's order: a loop looks only at those of its lanes)
    local nodes_at, position = {}, {}
    for number, id in ipairs(graph.order) do
      position[id] = number
      local ins, outs = flow.node_edges(graph.nodes[id])
      for _, list in ipairs({ ins, outs }) do
        for _, edge in ipairs(list) do
          if edge then
            nodes_at[edge] = nodes_at[edge] or {}
            table.insert(nodes_at[edge], id)
          end
        end
      end
    end
    for number, members in ipairs(components) do
      local inside = {}
      for _, edge in ipairs(members) do inside[edge] = true end
      table.sort(members)
      local touching, seen = {}, {}
      for _, edge in ipairs(members) do
        for _, id in ipairs(nodes_at[edge] or {}) do
          if not seen[id] then
            seen[id] = true
            touching[#touching + 1] = id
          end
        end
      end
      table.sort(touching, function(a, b) return position[a] < position[b] end)
      -- (is it full: what comes on stands backed up before it, or waits in its machine for room. Then its lanes stand packed, whatever little
      -- the solving has go round: a ring fed faster than it is emptied holds four items a tile and lane in the game)
      local full = false
      for _, id in ipairs(touching) do
        local node = graph.nodes[id]
        local ins, outs = flow.node_edges(node)
        local onto = false
        for _, edge in ipairs(outs) do
          if edge and inside[edge] then onto = true end
        end
        if onto then
          for _, edge in ipairs(ins) do
            local lane = edge and not inside[edge] and solution.lanes[edge]
            local capacity = lane and (lane.capacity or (graph.edges[edge] and graph.edges[edge].capacity)) or 0
            if lane and lane.room ~= nil and lane.total > EPSILON and lane.room <= 1e-6 * math.max(1, capacity)
                and lane.total < (lane.up_to_total or lane.total) * (1 - 1e-3) then
              full = true
            end
          end
          if node.kind == "drop" and node.spec.machine then
            local result = solution.machines[node.spec.machine]
            if result and type(result.limited_by) == "string" and result.limited_by:sub(1, 7) == "output:" then
              full = true
            end
          end
        end
      end
      -- (what goes round, by item, and how many of each are on it: by what the lanes carry and how long they take, or, full, all they hold)
      local held = {}
      for _, edge in ipairs(members) do
        local lane = solution.lanes[edge]
        local declared = graph.edges[edge]
        local total = lane and lane.total or 0
        for item, rate in pairs(flow_of(edge)) do
          if rate > EPSILON and seconds_of(item) then
            local on_lane = rate * crossing_of(edge)
            if full and total > EPSILON then
              local capacity = (lane and lane.capacity) or (declared and declared.capacity) or 0
              on_lane = math.max(on_lane, capacity * (declared and declared.seconds or 0) * rate / total)
            end
            held[item] = (held[item] or 0) + on_lane
          end
        end
      end
      for item, on_it in pairs(held) do
        -- (what comes on and where, how spoiled; what is taken off: by inserters, splitters out of it, belts that leave it. An item's own spoiling
        -- place on it, see flow/flow_graph.lua, is neither)
        local came, came_value, came_wait, taken_off, entry, entry_rate = 0, 0, 0, 0, nil, 0
        local feeding, feeders = {}, {} -- (the standing lanes before it and the machines that fill it, held back by room)
        local takeoffs = {} -- (where it is taken off: the lane read there and how many a second)
        for _, id in ipairs(touching) do
          local node = graph.nodes[id]
          local machine = node.spec.machine and graph.machines[node.spec.machine]
          if not (machine and machine.spoil) and node.kind ~= "source" then
            local ins, outs = flow.node_edges(node)
            local rate_in, rate_out, touches, outside_value, outside_rate = 0, 0, false, 0, 0
            for _, edge in ipairs(ins) do
              local rate = edge and flow_of(edge)[item] or 0
              if edge and inside[edge] then
                rate_in, touches = rate_in + rate, true
              elseif edge and rate > EPSILON and finish[edge] and finish[edge][item] then
                outside_value, outside_rate = outside_value + finish[edge][item] * rate, outside_rate + rate
              end
            end
            local into = nil
            for _, edge in ipairs(outs) do
              if edge and inside[edge] then
                rate_out, touches, into = rate_out + (flow_of(edge)[item] or 0), true, edge
              end
            end
            if touches then
              local change = rate_out - rate_in
              if change > EPSILON and into then
                local from_machine = node.kind == "drop" and machine_out[node.spec.machine] and machine_out[node.spec.machine][item]
                local value = from_machine or (outside_rate > EPSILON and outside_value / outside_rate) or 0
                local waiting = from_machine and held_wait[node.spec.machine] and held_wait[node.spec.machine][item] or 0
                if from_machine and waiting > 0 then
                  feeders[#feeders + 1] = node.spec.machine
                end
                if not from_machine then
                  local path = {}
                  -- (brought by a belt from a machine held back by room: that belt stands too, and moves as fast as the loop takes. All of its
                  -- age from the machine's waiting on is counted as waiting)
                  local source = nil
                  for _, edge in ipairs(ins) do
                    if edge and not inside[edge] and (flow_of(edge)[item] or 0) > EPSILON then source = edge end
                  end
                  for _ = 1, 500 do
                    local back = source and writer_of[source]
                    if not back then break end
                    path[#path + 1] = source
                    if back.kind == "drop" and back.spec.machine and held_wait[back.spec.machine] and (held_wait[back.spec.machine][item] or 0) > 0
                      and machine_out[back.spec.machine][item] then
                      waiting = math.max(0, value - (machine_out[back.spec.machine][item] - held_wait[back.spec.machine][item]))
                      feeders[#feeders + 1] = back.spec.machine
                      for _, edge in ipairs(path) do feeding[#feeding + 1] = edge end
                      break
                    elseif back.kind == "source" then
                      break
                    end
                    -- (through a belt joining another, up the one that brings most of it)
                    local before, most = nil, EPSILON
                    for _, edge in ipairs((flow.node_edges(back))) do
                      local rate = edge and flow_of(edge)[item] or 0
                      if rate > most then before, most = edge, rate end
                    end
                    source = before
                  end
                end
                came, came_value, came_wait = came + change, came_value + value * change, came_wait + waiting * change
                if change > entry_rate then
                  entry, entry_rate = into, change
                end
              elseif change < -EPSILON then
                taken_off = taken_off + (-change)
                for _, edge in ipairs(ins) do
                  if edge and inside[edge] and (flow_of(edge)[item] or 0) > EPSILON then
                    takeoffs[#takeoffs + 1] = { edge = edge, rate = -change }
                    break
                  end
                end
              end
            end
          end
        end
        if came > EPSILON and entry then
          local life = seconds_of(item)
          -- (what comes on waited in its machine for room, as long as the loop is full: when some spoil, room comes faster, the machine gives
          -- more and what it gives waits less. So the spoiling is found where both agree, as many spoiling as that leaves: one more spoiling a
          -- second leaves fewer, so it is halved towards it)
          local waiting = came_wait / came
          local fixed = came_value / came - waiting
          local function arrived_at(spoiled)
            local rate = math.max(taken_off + spoiled, came)
            return math.min(1 - 1e-3, fixed + waiting * came / rate)
          end
          local living = on_it
          local function spoiling(spoiled)
            local left = 1 - arrived_at(spoiled) -- (of a life, as they come on)
            local k = taken_off * life * left / math.max(living, EPSILON)
            if taken_off <= EPSILON or k < 1e-6 then
              return living / (life * left), left / 2
            end
            local e = math.exp(-k)
            -- (how long those still good have been on it: the chance of leaving each second, cut at the life they have)
            return taken_off * e / (1 - e), living / (taken_off * life) - left * e / (1 - e)
          end
          local function settle_spoiling()
            local low, high = 0, spoiling(0)
            if waiting > 1e-9 then
              for _ = 1, 60 do
                local middle = (low + high) / 2
                if spoiling(middle) > middle then low = middle else high = middle end
              end
            else
              low = high
            end
            return low
          end
          local low = settle_spoiling()
          -- (a full loop is not packed: where items are taken off a gap opens, and goes round until what comes on fills it; what spoils takes
          -- a place until it is taken off, and leaves a gap that goes on to where items come on. So it holds as many fewer as are taken a second
          -- times the seconds from there to where they come on; what spoils, from anywhere on it, half a lap on average to where its spoilage is
          -- taken off and on from there. Measured: a ring of 36 tiles held 128 to 139 nutrients, not 144; its spoilage filter just past where they
          -- come on, so its gaps went nearly all the way round)
          if full then
            local distance, lap = { [entry] = 0 }, nil
            local queue, head = { entry }, 1
            while head <= #queue do
              local edge = queue[head]
              head = head + 1
              local seconds = distance[edge] + ((graph.edges[edge] and graph.edges[edge].seconds) or 0)
              for _, after in ipairs(next_of[edge] or {}) do
                if after == entry then
                  lap = lap and math.max(lap, seconds) or seconds
                elseif inside[after] and not distance[after] then
                  distance[after] = seconds
                  queue[#queue + 1] = after
                end
              end
            end
            local function to_entry(edge)
              if not (lap and distance[edge]) then return 0 end
              return math.max(0, lap - distance[edge] - ((graph.edges[edge] and graph.edges[edge].seconds) or 0))
            end
            local result_off = turns_into and turns_into(item)
            for _, id in ipairs(touching) do
              local machine = graph.nodes[id].spec.machine and graph.machines[graph.nodes[id].spec.machine]
              if machine and machine.spoil and machine.inputs[item] then
                result_off = next(machine.outputs)
              end
            end
            local spoilage_back = nil
            if result_off then
              for _, id in ipairs(touching) do
                local node = graph.nodes[id]
                local machine = node.spec.machine and graph.machines[node.spec.machine]
                if not (machine and machine.spoil) then
                  local ins, outs = flow.node_edges(node)
                  local into, out_of, read = 0, 0, nil
                  for _, edge in ipairs(ins) do
                    if edge and inside[edge] then
                      local rate = flow_of(edge)[result_off] or 0
                      into = into + rate
                      if rate > EPSILON then read = edge end
                    end
                  end
                  for _, edge in ipairs(outs) do
                    if edge and inside[edge] then out_of = out_of + (flow_of(edge)[result_off] or 0) end
                  end
                  -- (or set to take it off before any has spoiled: a filter of an inserter or a splitter that leads off the loop)
                  local leaves = false
                  for _, edge in ipairs(outs) do
                    if edge and not inside[edge] then leaves = true end
                  end
                  local spec = node.spec
                  local wants = (spec.only and spec.only[result_off]) or (spec.filter and spec.filter.items and spec.filter.items[result_off])
                  if not read and wants and leaves then
                    for _, edge in ipairs(ins) do
                      if edge and inside[edge] then read = edge end
                    end
                    into = read and 1 or 0
                  end
                  if read and into - out_of > EPSILON then
                    spoilage_back = math.max(spoilage_back or 0, to_entry(read))
                  end
                end
              end
            end
            local burnt_gaps = 0
            for _, off in ipairs(takeoffs) do
              burnt_gaps = burnt_gaps + off.rate * to_entry(off.edge)
            end
            if lap and lap > 0 then
              for _ = 1, 4 do
                local gaps = burnt_gaps + low * (lap / 2 + (spoilage_back or 0))
                living = math.max(on_it / 2, on_it - gaps)
                low = settle_spoiling()
              end
            end
          end
          local spoiled, average = spoiling(low)
          local value = math.min(1 - 1e-3, arrived_at(low) + math.max(0, average))
          -- (and what fills it, as fast as that: the lanes that stand before it move faster, its machine waits less for room)
          local factor = came / math.max(taken_off + low, came)
          if factor < 1 - 1e-9 then
            for _, edge in ipairs(feeding) do
              local own = graph.edges[edge] and graph.edges[edge].seconds or 0
              local now = crossing_of(edge)
              if now > own * (1 + 1e-6) then
                crossing[edge] = math.max(own, now * factor)
              end
            end
            for _, id in ipairs(feeders) do
              wait_scale[id] = math.min(wait_scale[id] or 1, factor)
            end
          end
          for _, edge in ipairs(members) do
            looped[edge] = looped[edge] or {}
            looped[edge][item] = value
          end
          if spoiled > 1e-6 then
            loops[#loops + 1] = { lane = entry, item = item, speed = spoiled, number = number, came = came, taken = taken_off, held = living,
              arrived = arrived_at(low), waiting = waiting }
          end
        end
      end
    end
  end
  if #loops > 0 or next(looped) then
    settle()
  end
  -- Where each item first spoils on its way: a lane it comes onto still good and leaves spoiled, or a machine whose craft takes it spoiled.
  local spoils, named = {}, {}
  -- And where it turns into what it spoils into: the oldest first, where its average and spread reach 1, the youngest last; the share of all
  -- of it that spoils on each lane (`gone`: how much of it has, from 0 to 1, by the average). Shares of a few percent along one belt are gathered
  -- into one place (no more than about eight a stretch), which says how much of what reaches it turns there (`share`, 1 for the rest), and how
  -- much of all of it, as it was before any spoiled (`part`, none for the rest).
  local function gone(value, half)
    if half <= 1e-6 then
      return value >= 1 and 1 or 0
    end
    return math.max(0, math.min(1, (value + half - 1) / (2 * half)))
  end
  local readers = {}
  for _, id in ipairs(graph.order) do
    local ins = flow.node_edges(graph.nodes[id])
    for _, edge in ipairs(ins) do
      if edge then readers[edge] = (readers[edge] or 0) + 1 end
    end
  end
  local GATHER = 0.0625
  local gathered = {} -- edge -> item -> { share = gathered so far, began = gone where the gathering began, middle = where it turns }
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
      local node = graph.nodes[key]
      local ins, outs = flow.node_edges(node)
      -- (a belt goes on through a pass or an inserter: what was gathered on the lane before goes on gathering)
      local carried = (#ins == 1 and ins[1] and #outs == 1) and gathered[ins[1]] or nil
      for _, edge in ipairs(outs) do
        local here = {}
        for item, value in pairs(edge and finish[edge] or {}) do
          local half = (spread[edge] or {})[item] or 0
          local was = gone(start[edge][item] or 0, half)
          local now = gone(value, half)
          if value >= 1 and (start[edge][item] or 0) < 1 and not named[item] then
            named[item] = true
            spoils[#spoils + 1] = { lane = edge, item = item }
          end
          local before = carried and carried[item]
          local share = (before and before.share or 0) + math.max(0, now - was)
          local began = before and before.began or was
          -- (a gathered stretch turns where half of it has spoiled, its middle, not at its end: there the ore of a stretch past two furnaces
          -- went all to the second)
          local middle = before and before.middle or (share >= GATHER / 2 and edge or nil)
          if share > 1e-6 then
            local last = now >= 1 - 1e-6 or (readers[edge] or 0) ~= 1
            if last or share >= GATHER then
              crossings[#crossings + 1] = { lane = now < 1 - 1e-6 and middle or edge, item = item, share = now >= 1 - 1e-6 and 1 or math.min(1, share / math.max(1e-6, 1 - began)),
                part = now < 1 - 1e-6 and share or nil }
            else
              here[item] = { share = share, began = began, middle = middle }
            end
          end
        end
        if edge then gathered[edge] = here end
      end
    end
  end
  local machines = {}
  for id in pairs(graph.machines) do
    if machine_in[id] or machine_out[id] then
      machines[id] = { inputs = machine_in[id] or {}, outputs = machine_out[id] or {} }
    end
  end
  -- (a loop's spoiling place: as many a second as `part` of what its lane carries, see flow_graph.spoil_points)
  for _, loop in ipairs(loops) do
    local carried = flow_of(loop.lane)[loop.item] or 0
    if carried > EPSILON then
      crossings[#crossings + 1] = { lane = loop.lane, item = loop.item, part = math.min(1, loop.speed / carried), loop = true }
    end
  end
  return { lanes = finish, spread = spread, machines = machines, spoils = spoils, crossings = crossings, loops = loops }
end

return freshness
