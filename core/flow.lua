-- The steady state of items moving through a factory: how much of each item reaches each point of a belt when the factory runs for
-- ever. Pure logic, no Factorio API: a description of lanes, machines and what joins them goes in, rates (items a second) come out.
--
-- The model, in short
--   * A LANE (called an edge here) carries a mix of items up to a capacity. A belt tile has two lanes; what a lane does is what the
--     graph is made of, so a belt that turns or goes underground is one edge.
--   * What happens on the way are NODES, each with the edges it reads and writes:
--       source    puts fixed rates in (what a supply or a machine far away gives)
--       sink      takes everything that arrives (the end of a belt that is drained), or nothing (a dead end)
--       tap       an inserter taking from a lane for a machine: at most its rate, at most what the machine still wants
--       drop      an inserter putting a machine's output on a lane: at most its rate, at most the room the lane has
--       splitter  one lane in, two out: an even split, with the overflow going where there is room; optionally a priority
--                 side, optionally a filter (an item that goes to one side only)
--       merge     a side-load: the main lane goes first, the side lane fills what is left
--   * A MACHINE does crafts a second: as many as its speed allows, its scarcest ingredient allows, and the room for its products
--     allows. The ingredients come through taps, the products leave through drops.
--
-- How it is solved
--   The belts form a graph without cycles (a loop is refused, for now). The machines tie it together: how many crafts a machine does
--   decides how much it takes and puts out. Starting with every machine at full speed, a backward pass finds what each lane could take
--   in (a dead end takes nothing), a forward pass finds what flows given that, and each machine is lowered to what it actually got
--   and could place. That is repeated until nothing changes: the highest steady state the factory can keep up.
--
-- What it reports
--   For each lane: `flow` (item -> rate that really arrives) and `up_to` (what would arrive if every other branch took nothing: the
--   number that a splitter's two outputs share, shown beside the real one). For each machine: crafts a second and what limits it.
local flow = {}

local INF = math.huge
local EPSILON = 1e-9
local DEFAULT_CAPACITY = 7.5 -- items a second on one lane of a yellow belt

local Graph = {}
Graph.__index = Graph

function flow.graph(options)
  return setmetatable({ nodes = {}, order = {}, edges = {}, machines = {}, default_capacity = options and options.capacity or DEFAULT_CAPACITY },
    Graph)
end

-- Declares a lane with a capacity (items a second). Lanes that are only named by a node get the default.
function Graph:edge(id, capacity)
  self.edges[id] = { id = id, capacity = capacity or self.default_capacity }
  return self
end

local function add_node(graph, kind, id, spec)
  assert(graph.nodes[id] == nil, "node " .. id .. " is there twice")
  local node = { kind = kind, id = id, spec = spec }
  graph.nodes[id] = node
  graph.order[#graph.order + 1] = id
  return graph
end

function Graph:source(id, spec) return add_node(self, "source", id, spec) end
function Graph:sink(id, spec) return add_node(self, "sink", id, spec) end
function Graph:tap(id, spec) return add_node(self, "tap", id, spec) end
function Graph:drop(id, spec) return add_node(self, "drop", id, spec) end
function Graph:splitter(id, spec) return add_node(self, "splitter", id, spec) end
function Graph:merge(id, spec) return add_node(self, "merge", id, spec) end
-- A lane that goes on as it is (the end of one belt tile into the next).
function Graph:pass(id, spec) return add_node(self, "pass", id, spec) end
-- Two lanes that meet with no one first (or with `priority` = 1 or 2: that one first): each gets half of the room, and what one cannot use goes to the other (two lanes of a side-loading
-- belt, or the two inputs of a splitter).
function Graph:join(id, spec) return add_node(self, "join", id, spec) end

-- A machine: inputs and outputs are item -> count a craft; `time` is the recipe's seconds; `speed` the crafting speed it has with its
-- modules and beacons; `productivity` the extra products (0.1 is 10%).
function Graph:machine(id, spec)
  self.machines[id] = {
    id = id,
    inputs = spec.inputs or {},
    outputs = spec.outputs or {},
    max = (spec.speed or 1) / (spec.time or 1),
    bonus = 1 + (spec.productivity or 0),
    count = spec.count or 1,
  }
  self.machines[id].max = self.machines[id].max * self.machines[id].count
  return self
end

local function node_edges(node)
  local spec = node.spec
  if node.kind == "source" then
    return {}, { spec.out }
  elseif node.kind == "sink" then
    return { spec.from }, {}
  elseif node.kind == "splitter" then
    return { spec.from }, { spec.to[1], spec.to[2] }
  elseif node.kind == "merge" then
    return { spec.main, spec.side }, { spec.to }
  elseif node.kind == "join" then
    return { spec.a, spec.b }, { spec.to }
  end
  return { spec.from }, { spec.to }
end

-- The nodes in the order the items meet them. A loop is cut open at one lane per turn (a "feedback" lane): the order is as if that lane were
-- read before it is written, and the solver repeats until what it gets back equals what it put in. Returns the order and the set of
-- feedback lanes.
local function ordered(graph)
  local writer, readers = {}, {}
  for _, id in ipairs(graph.order) do
    local ins, outs = node_edges(graph.nodes[id])
    for _, edge in ipairs(outs) do
      assert(writer[edge] == nil, "lane " .. edge .. " is written by two nodes: use a merge")
      writer[edge] = id
    end
    for _, edge in ipairs(ins) do
      assert(readers[edge] == nil, "lane " .. edge .. " is read by two nodes: use a splitter")
      readers[edge] = id
    end
    for _, edge in ipairs(ins) do
      graph.edges[edge] = graph.edges[edge] or { id = edge, capacity = graph.default_capacity }
    end
    for _, edge in ipairs(outs) do
      graph.edges[edge] = graph.edges[edge] or { id = edge, capacity = graph.default_capacity }
    end
  end
  local waiting, result, queue, done, feedback = {}, {}, {}, {}, {}
  for _, id in ipairs(graph.order) do
    local ins = node_edges(graph.nodes[id])
    local count = 0
    for _, edge in ipairs(ins) do
      if writer[edge] then
        count = count + 1
      end
    end
    waiting[id] = count
    if count == 0 then
      queue[#queue + 1] = id
    end
  end
  local cursor = 1
  while #result < #graph.order do
    if #queue == 0 then
      -- Only loops are left: open the first node that is still waiting, at the lanes it is waiting for.
      while done[graph.order[cursor]] or waiting[graph.order[cursor]] == 0 do
        cursor = cursor + 1
      end
      local cut = graph.order[cursor]
      for _, edge in ipairs((node_edges(graph.nodes[cut]))) do
        if writer[edge] and not done[writer[edge]] then
          feedback[edge] = true
        end
      end
      waiting[cut] = 0
      queue[#queue + 1] = cut
    end
    local id = table.remove(queue, 1)
    done[id] = true
    result[#result + 1] = id
    local _, outs = node_edges(graph.nodes[id])
    for _, edge in ipairs(outs) do
      local next_id = readers[edge]
      if next_id then
        if not done[next_id] and not feedback[edge] then
          waiting[next_id] = waiting[next_id] - 1
          if waiting[next_id] == 0 then
            queue[#queue + 1] = next_id
          end
        end
      end
    end
  end
  return result, feedback
end

-- Vectors: item -> rate.
local function total(vector)
  local sum = 0
  for _, rate in pairs(vector) do
    sum = sum + rate
  end
  return sum
end

local function scaled(vector, factor)
  local result = {}
  for item, rate in pairs(vector) do
    if rate * factor > EPSILON then
      result[item] = rate * factor
    end
  end
  return result
end

local function plus(a, b)
  local result = {}
  for item, rate in pairs(a) do
    result[item] = rate
  end
  for item, rate in pairs(b) do
    result[item] = (result[item] or 0) + rate
  end
  return result
end

local function minus(a, b)
  local result = {}
  for item, rate in pairs(a) do
    local left = rate - (b[item] or 0)
    if left > EPSILON then
      result[item] = left
    end
  end
  return result
end

-- The most of a vector that a limit per item and a total capacity let through, as a fraction of it (1: all of it).
local function fraction_through(vector, limits, capacity)
  local sum = total(vector)
  if sum <= EPSILON then
    return 1
  end
  local fraction = math.min(1, capacity / sum)
  for item, rate in pairs(vector) do
    local limit = limits and limits[item]
    if limit ~= nil and rate > EPSILON then
      fraction = math.min(fraction, limit / rate)
    end
  end
  return math.max(0, fraction)
end

-- What a tap can take from a lane for a machine at this rate of crafts: its ingredients, at most the inserter's rate in all.
local function tap_wants(machine, crafts, rate)
  local wants = {}
  for item, count in pairs(machine.inputs) do
    wants[item] = crafts * count
  end
  local sum = total(wants)
  if rate and sum > rate then
    wants = scaled(wants, rate / sum)
  end
  return wants
end

-- Backward: for every lane, the most of each item the nodes after it could take away or hold (a limit only where there is one).
local function accepts(graph, order, crafts, feedback, before)
  local accept = {}
  for edge in pairs(feedback) do
    -- (a lane that is read before it is written: what the last round found)
    accept[edge] = before and before.accept and before.accept[edge] or nil
  end
  local function limits_of(edge)
    accept[edge] = accept[edge] or {}
    return accept[edge]
  end
  local function unlimited(limits, item)
    local value = limits[item]
    return value == nil and INF or value
  end
  local items = {}
  for _, machine in pairs(graph.machines) do
    for item in pairs(machine.inputs) do items[item] = true end
    for item in pairs(machine.outputs) do items[item] = true end
  end
  for _, node in pairs(graph.nodes) do
    if node.kind == "source" then
      for item in pairs(node.spec.items) do items[item] = true end
    end
  end
  for index = #order, 1, -1 do
    local node = graph.nodes[order[index]]
    local spec = node.spec
    if node.kind == "sink" then
      local limits = limits_of(spec.from)
      for item in pairs(items) do
        limits[item] = spec.drain == false and 0 or INF
      end
    elseif node.kind == "tap" then
      local out = limits_of(spec.to)
      local into = limits_of(spec.from)
      local wants = tap_wants(graph.machines[spec.machine], crafts[spec.machine], spec.rate)
      for item in pairs(items) do
        into[item] = unlimited(out, item) + (wants[item] or 0)
      end
    elseif node.kind == "drop" or node.kind == "pass" then
      local out = limits_of(spec.to)
      local into = limits_of(spec.from)
      for item in pairs(items) do
        into[item] = unlimited(out, item)
      end
    elseif node.kind == "join" then
      local out = limits_of(spec.to)
      for _, edge in ipairs({ spec.a, spec.b }) do
        local into = limits_of(edge)
        for item in pairs(items) do
          into[item] = unlimited(out, item)
        end
      end
    elseif node.kind == "splitter" then
      local first, second = limits_of(spec.to[1]), limits_of(spec.to[2])
      local into = limits_of(spec.from)
      for item in pairs(items) do
        if spec.filter and spec.filter.item == item then
          into[item] = unlimited(spec.filter.side == 1 and first or second, item)
        elseif spec.filter then
          into[item] = unlimited(spec.filter.side == 1 and second or first, item)
        else
          into[item] = unlimited(first, item) + unlimited(second, item)
        end
      end
    elseif node.kind == "merge" then
      local out = limits_of(spec.to)
      -- The side lane only gets the room the main lane leaves (as the last round found it).
      local main_flow = before and before.lanes and before.lanes[spec.main]
      local room = main_flow and math.max(0, graph.edges[spec.to].capacity - total(main_flow)) or INF
      for _, edge in ipairs({ spec.main, spec.side }) do
        local into = limits_of(edge)
        for item in pairs(items) do
          into[item] = unlimited(out, item)
          if edge == spec.side then
            into[item] = math.min(into[item], room)
          end
        end
      end
    end
    -- A lane never holds more than its capacity of anything.
    local _, outs = node_edges(node)
    local ins = node_edges(node)
    for _, edge in ipairs(ins) do
      local limits = limits_of(edge)
      for item in pairs(limits) do
        limits[item] = math.min(limits[item], graph.edges[edge].capacity)
      end
    end
  end
  return accept
end

-- The split of a lane's flow between two outputs, as fractions that add up to at most 1.
local function split_fractions(vector, limits, capacities, spec, potential)
  local sum = total(vector)
  local c = {
    fraction_through(vector, limits[1], capacities[1]),
    fraction_through(vector, limits[2], capacities[2]),
  }
  if sum <= EPSILON then
    return 0, 0
  end
  if potential then
    -- What each output would get if the other took nothing.
    return c[1], c[2]
  end
  local priority = spec.priority
  if priority == 1 then
    local s1 = c[1]
    return s1, math.min(1 - s1, c[2])
  elseif priority == 2 then
    local s2 = c[2]
    return math.min(1 - s2, c[1]), s2
  end
  local s1, s2 = math.min(0.5, c[1]), math.min(0.5, c[2])
  local left = 1 - s1 - s2
  if left > EPSILON then
    local give = math.min(left, c[1] - s1)
    s1 = s1 + give
    left = left - give
    s2 = s2 + math.min(left, c[2] - s2)
  end
  return s1, s2
end

-- Forward: what flows on every lane, for these machine rates. `potential` leaves out the limits other branches put on a splitter's output.
local function forward(graph, order, crafts, accept, potential, feedback, before)
  local lanes = {}
  for edge in pairs(feedback) do
    lanes[edge] = before and before[edge] or {}
  end
  local taken, placed, notes = {}, {}, {}
  local remaining, pool, budget = {}, {}, {}
  for id, machine in pairs(graph.machines) do
    remaining[id], pool[id] = {}, {}
    for item, count in pairs(machine.inputs) do
      remaining[id][item] = crafts[id] * count
      taken[id] = taken[id] or {}
    end
    for item, count in pairs(machine.outputs) do
      pool[id][item] = crafts[id] * count * machine.bonus
    end
    taken[id] = taken[id] or {}
    placed[id] = {}
  end
  local function capacity_of(edge)
    return graph.edges[edge].capacity
  end
  local function limits_of(edge)
    return not potential and accept[edge] or nil
  end
  for _, id in ipairs(order) do
    local node = graph.nodes[id]
    local spec = node.spec
    if node.kind == "source" then
      local vector = {}
      for item, rate in pairs(spec.items) do
        vector[item] = rate
      end
      local fraction = fraction_through(vector, limits_of(spec.out), capacity_of(spec.out))
      lanes[spec.out] = scaled(vector, fraction)
    elseif node.kind == "pass" then
      local arriving = lanes[spec.from] or {}
      lanes[spec.to] = scaled(arriving, fraction_through(arriving, limits_of(spec.to), capacity_of(spec.to)))
    elseif node.kind == "join" then
      local a, b = lanes[spec.a] or {}, lanes[spec.b] or {}
      local capacity = capacity_of(spec.to)
      local sum_a, sum_b = total(a), total(b)
      local share_a, share_b = math.min(sum_a, capacity / 2), math.min(sum_b, capacity / 2)
      if spec.priority == 1 then
        share_a = math.min(sum_a, capacity)
        share_b = math.min(sum_b, capacity - share_a)
      elseif spec.priority == 2 then
        share_b = math.min(sum_b, capacity)
        share_a = math.min(sum_a, capacity - share_b)
      elseif sum_a < capacity / 2 then
        share_b = math.min(sum_b, capacity - sum_a)
      elseif sum_b < capacity / 2 then
        share_a = math.min(sum_a, capacity - sum_b)
      end
      local out = plus(scaled(a, sum_a > EPSILON and share_a / sum_a or 0), scaled(b, sum_b > EPSILON and share_b / sum_b or 0))
      lanes[spec.to] = scaled(out, fraction_through(out, limits_of(spec.to), capacity))
    elseif node.kind == "tap" then
      local arriving = lanes[spec.from] or {}
      local machine = graph.machines[spec.machine]
      -- Taps of one inserter (it takes from both lanes of a belt) share its rate: a group.
      local group = spec.group and ("t:" .. spec.group)
      if group and budget[group] == nil then
        budget[group] = spec.rate or INF
      end
      local wants = tap_wants(machine, crafts[spec.machine], group and budget[group] or spec.rate)
      local take = {}
      for item, want in pairs(wants) do
        local amount = math.min(arriving[item] or 0, want, remaining[spec.machine][item] or 0)
        if amount > EPSILON then
          take[item] = amount
          remaining[spec.machine][item] = remaining[spec.machine][item] - amount
          taken[spec.machine][item] = (taken[spec.machine][item] or 0) + amount
          if group then
            budget[group] = budget[group] - amount
          end
        end
      end
      lanes[spec.to] = minus(arriving, take)
    elseif node.kind == "drop" then
      local arriving = lanes[spec.from] or {}
      local machine = graph.machines[spec.machine]
      local offer = {}
      for item, rate in pairs(pool[spec.machine]) do
        if rate > EPSILON then
          offer[item] = rate
        end
      end
      local room = math.max(0, capacity_of(spec.to) - total(arriving))
      -- Drops of one inserter (several items of a chest) share its rate too.
      local group = spec.group and ("d:" .. spec.group)
      if group and budget[group] == nil then
        budget[group] = spec.rate or INF
      end
      local limit_rate = group and budget[group] or spec.rate or INF
      local fraction = fraction_through(offer, limits_of(spec.to), math.min(room, limit_rate))
      local add = scaled(offer, fraction)
      if group then
        budget[group] = budget[group] - total(add)
      end
      for item, rate in pairs(add) do
        pool[spec.machine][item] = pool[spec.machine][item] - rate
        placed[spec.machine][item] = (placed[spec.machine][item] or 0) + rate
      end
      lanes[spec.to] = plus(arriving, add)
    elseif node.kind == "splitter" then
      local arriving = lanes[spec.from] or {}
      local outs = { {}, {} }
      if spec.filter then
        local matching, others = {}, {}
        for item, rate in pairs(arriving) do
          if item == spec.filter.item then matching[item] = rate else others[item] = rate end
        end
        local side, other = spec.filter.side, 3 - spec.filter.side
        outs[side] = scaled(matching, fraction_through(matching, limits_of(spec.to[side]), capacity_of(spec.to[side])))
        outs[other] = scaled(others, fraction_through(others, limits_of(spec.to[other]), capacity_of(spec.to[other])))
      else
        local s1, s2 = split_fractions(arriving, { limits_of(spec.to[1]), limits_of(spec.to[2]) },
          { capacity_of(spec.to[1]), capacity_of(spec.to[2]) }, spec, potential)
        outs = { scaled(arriving, s1), scaled(arriving, s2) }
      end
      lanes[spec.to[1]], lanes[spec.to[2]] = outs[1], outs[2]
      if not potential and total(arriving) - total(outs[1]) - total(outs[2]) > 1e-6 then
        notes[#notes + 1] = { node = id, kind = "blocked", lost = total(arriving) - total(outs[1]) - total(outs[2]) }
      end
    elseif node.kind == "merge" then
      local main, side = lanes[spec.main] or {}, lanes[spec.side] or {}
      local capacity = capacity_of(spec.to)
      local main_through = scaled(main, fraction_through(main, limits_of(spec.to), capacity))
      local room = math.max(0, capacity - total(main_through))
      local side_through = scaled(side, fraction_through(side, limits_of(spec.to), room))
      lanes[spec.to] = plus(main_through, side_through)
    elseif node.kind == "sink" then
      -- (what arrives is already in the lane)
    end
  end
  return lanes, taken, placed, notes
end

-- What a machine can do given what its taps took and its drops could place.
local function machine_limit(machine, crafts, taken, placed)
  local rate, why = crafts, "speed"
  for item, count in pairs(machine.inputs) do
    local possible = (taken[item] or 0) / count
    if possible < rate - EPSILON then
      rate, why = possible, "input:" .. item
    end
  end
  for item, count in pairs(machine.outputs) do
    local possible = (placed[item] or 0) / (count * machine.bonus)
    if possible < rate - EPSILON then
      rate, why = possible, "output:" .. item
    end
  end
  return math.max(0, rate), why
end

-- Solves the graph. Returns { lanes = { id = { flow, total, up_to, up_to_total, capacity } }, machines = { id = { crafts, max, limited_by } },
-- notes = {...}, iterations = n }.
function flow.solve(graph)
  local order, feedback = ordered(graph)
  local crafts, why = {}, {}
  for id, machine in pairs(graph.machines) do
    crafts[id], why[id] = machine.max, "speed"
  end
  local lanes, taken, placed, notes, accept
  local iterations = 0
  local last = nil
  local change
  repeat
    iterations = iterations + 1
    accept = accepts(graph, order, crafts, feedback, last)
    lanes, taken, placed, notes = forward(graph, order, crafts, accept, false, feedback, last and last.lanes)
    change = 0
    -- What the lanes did since the last round (loops and side-loads settle over several rounds).
    for id, vector in pairs(lanes) do
      change = math.max(change, math.abs(total(vector) - total(last and last.lanes[id] or {})))
    end
    last = { lanes = lanes, accept = accept }
    for id, machine in pairs(graph.machines) do
      local before = crafts[id]
      local rate, reason = machine_limit(machine, before, taken[id] or {}, placed[id] or {})
      change = math.max(change, before - rate)
      crafts[id] = math.min(before, rate)
      if rate < before - EPSILON then
        why[id] = reason
      end
    end
  until change < 1e-7 or iterations > 400
  if change >= 1e-7 then
    notes[#notes + 1] = { kind = "unsettled" }
  end
  local up_to = forward(graph, order, crafts, accept, true, feedback, nil)
  if next(feedback) then
    for _ = 1, 100 do
      local again = forward(graph, order, crafts, accept, true, feedback, up_to)
      local shift = 0
      for id, vector in pairs(again) do
        shift = math.max(shift, math.abs(total(vector) - total(up_to[id] or {})))
      end
      up_to = again
      if shift < 1e-7 then
        break
      end
    end
  end
  local result = { lanes = {}, machines = {}, notes = notes, iterations = iterations }
  for id, edge in pairs(graph.edges) do
    local arriving = lanes[id] or {}
    local possible = up_to[id] or {}
    result.lanes[id] = { flow = arriving, total = total(arriving), up_to = possible, up_to_total = total(possible), capacity = edge.capacity }
  end
  for id, machine in pairs(graph.machines) do
    result.machines[id] = { crafts = crafts[id], max = machine.max, limited_by = crafts[id] >= machine.max - EPSILON and "speed" or why[id] }
  end
  return result
end

return flow
