-- The steady state of items moving through a factory: how much of each item reaches each point of a belt when the factory runs for
-- ever. Pure logic, no Factorio API: a description of lanes, machines and what joins them goes in, rates (items a second) come out.
--
-- The model, in short
--   * A LANE (called an edge here) carries a mix of items up to a capacity. A belt tile has two lanes; what a lane does is what the
--     graph is made of, so a belt that turns or goes underground is one edge. A lane of stacked items (`stack`, Space Age) has room for
--     capacity / stack slots a second: what a supply or a stack inserter puts on in stacks takes a slot a stack, anything else a slot an
--     item, and what is on it is counted in slots as it goes along (see forward).
--   * What happens on the way are NODES, each with the edges it reads and writes:
--       source    puts fixed rates in (what a supply or a machine far away gives)
--       sink      takes everything that arrives (the end of a belt that is drained), or nothing (a dead end)
--       tap       an inserter taking from a lane for a machine: at most its rate, at most what the machine still wants
--       drop      an inserter putting a machine's output on a lane: at most its rate, at most the room the lane has
--       splitter  one lane in, two out: an even split, with the overflow going where there is room; optionally a priority
--                 side, optionally a filter (an item, or a set of them, that goes to one side only)
--       merge     a side-load: the main lane goes first, the side lane fills what is left
--   * A MACHINE does crafts a second: as many as its speed allows, its scarcest ingredient allows, and the room for its products
--     allows. The ingredients come through taps, the products leave through drops.
--
-- How it is solved
--   A ROUND works out what flows when every machine is offered a given number of crafts: a potential pass (what could reach each lane), a
--   backward pass (what the nodes after each lane could take: a limit per item and one for the lane's total; things that draw on one limit
--   share it as the last round found, the taps of one machine fairly, the taps of one inserter in the proportions of the recipe), and a
--   forward pass (what really flows: splitters share evenly, overflow goes where there is room, priorities and filters apply, a side lane
--   gets what the main lane leaves). A loop of lanes is cut open at one lane and started from what it would carry.
--   The MACHINES are settled one after the other in the order the items meet them (so an upstream machine takes before one downstream, as a
--   belt does). Each is offered all it can do while the others keep what they have; what it then gets of its scarcest ingredient and can
--   place is what it does, offered again until that is something it really gets (machines sharing an inserter or a belt claim only a share).
--   The sweeps alternate direction and repeat until nothing moves. The whole thing is then tried a second time from the state in which every
--   machine is offered everything at once, and the better of the two (consistent first, then more crafts) is kept, since machines that hold
--   each other down have more than one steady state and the belts reach the highest. The method is a heuristic: it is not proven to find
--   the highest state, and in rare layouts (mixed lanes jammed by a dead end) the answer depends on the order of declaration.
--   `lost` lists where items went in and did not come out, where a dead end received flow and machines whose balance does not hold (a sign
--   the answer is only roughly right). A budget (`options.work`, in node-rounds) bounds the work; an exhausted budget is `unsettled`.
--
-- What it reports
--   For each lane: `flow` (item -> rate that really arrives) and `up_to` (what would arrive if every other branch took nothing: the
--   number that a splitter's two outputs share, shown beside the real one). For each machine: crafts a second and what limits it.
local flow = {}

local INF = math.huge
local EPSILON = 1e-12
-- (how often a round is made again with the taps held to what they got: a row of inserters on one belt hands the shortfall down one machine at a time)
local MAX_ATTEMPTS = 8
local MAX_POLISHES = 2
-- How often the graph is solved again for the machines that follow others (see Graph:follow): a loop that gives back a quarter of what goes round it
-- holds still to a millionth in ten.
local MAX_FOLLOW_ROUNDS = 16
-- (the key under which a machine's `placed` keeps what found no room, see forward; no item is called that)
local NO_ROOM = "\0no room"
-- (a source that gives at least this a second gives more than any belt lane can carry: it keeps its lanes packed)
local UNLIMITED_RATE = 1000
-- (the most units of work a part's solving may take, per unit of `options.work`: see solve_one)
local UNITS_PER_WORK = 10
-- (and the most a job with machines that follow others may take, in ceilings of a part: see flow.job)
local FOLLOW_WORK = 2
-- (a pass over a graph counts as more work the more items it carries: once more for each this many, at most this many times; see flow.job)
local ITEMS_PER_WEIGHT = 20
local MAX_PASS_WEIGHT = 5
-- The largest part, in nodes, whose answer is kept in the cache (see flow.job).
local CACHE_PART_NODES = 500
local DEFAULT_CAPACITY = 7.5 -- items a second on one lane of a yellow belt

local Graph = {}
Graph.__index = Graph

function flow.graph(options)
  return setmetatable({ nodes = {}, order = {}, edges = {}, machines = {}, default_capacity = options and options.capacity or DEFAULT_CAPACITY },
    Graph)
end

-- Declares a lane with a capacity (items a second), counted at `stack` items a slot (1 when not given). Lanes that are only named by a node
-- get the default.
function Graph:edge(id, capacity, stack)
  self.edges[id] = { id = id, capacity = capacity or self.default_capacity, stack = stack and stack > 1 and stack or nil }
  return self
end

-- (the slots a second each pass of `forward` found on its lanes, by its table of lanes: what the result's capacities are read from)
local SLOTS = setmetatable({}, { __mode = "k" })

local function add_node(graph, kind, id, spec)
  assert(graph.nodes[id] == nil, "node " .. id .. " is there twice")
  if kind == "source" then
    spec.items = spec.items or {}
  end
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

-- A machine that follows another: it makes, with no ingredients, as many crafts as the one it follows did when the graph was last solved, and the graph
-- is solved again until that holds still (see flow.job). It stands for what a machine puts down when what it puts down comes back to it through other
-- machines (the plates of an upcycling loop): solved in one go with the loop closed, the settling, which lowers one machine at a time to what the
-- others let it do, lowered each machine of the loop for the next until all stood still. (The machine it follows is not held back by what it makes
-- having no room: a recycler whose belt backs up is shown at the speed its ingredients allow.)
function Graph:follow(follower, leader)
  self.follows = self.follows or {}
  self.follows[follower] = leader
  -- (what it makes never holds it back: it puts down what there is room for, and the rest is not counted. Held back, it held back the one it follows
  -- the next time round, and through it every machine of the loop: the share of a lane that the inserters after it are counted to take is not
  -- always all they would take)
  self.machines[follower].spill = true
  return self
end

-- Machines that are one machine taking one item at a time (the recipes of a recycler): it keeps taking an item as long as it comes, so when
-- one of its items comes from a supply that keeps its lane packed, it takes only that one (the scrap the inserters bring fills its slot again
-- before it runs out, and the gears that came back wait on their lane for good). See flow.trap.
function Graph:one_at_a_time(machine, group)
  self.one_item_groups = self.one_item_groups or {}
  self.one_item_groups[machine] = group
  return self
end

-- A machine: inputs and outputs are item -> count a craft; `time` is the recipe's seconds; `speed` the crafting speed it has with its
-- modules and beacons; `productivity` the extra products (0.1 is 10%).
function Graph:machine(id, spec)
  self.machines[id] = {
    id = id,
    inputs = spec.inputs or {},
    outputs = spec.outputs or {},
    max = (spec.speed or 1) / math.max(spec.time or 1, 1e-6),
    bonus = 1 + (spec.productivity or 0),
    count = spec.count or 1,
    store = spec.store or false, -- (a chest: it takes whatever comes, so an inserter feeding it takes from the nearest lane first, whatever the item)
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
-- (the lanes a node reads and writes, for the modules that walk the graph too: core/flow_cause.lua, runtime/flow/flow_graph.lua)
flow.node_edges = node_edges

-- The nodes in the order the items meet them. A loop is cut open at one lane per turn (a "feedback" lane): the order is as if that lane were
-- read before it is written, and the solver repeats until what it gets back equals what it put in. Worked out in steps: `step(count)` goes
-- through about `count` nodes and says whether it is done, then `order` and `feedback` (the set of feedback lanes) are the answer. (In one go it
-- held a tick up for several milliseconds in a large part.)
local function ordered_stepper(graph)
  local self = {}
  local nodes, order = graph.nodes, graph.order
  local writer, readers = {}, {}
  local waiting, result, done, feedback = {}, {}, {}, {}
  -- (a queue with a head and a tail: taking the first of a list moved all the others each time)
  local queue, head, tail = {}, 1, 0
  local stage, cursor, scan = "index", 1, 1
  function self.step(count)
    if stage == "index" then
      local last = math.min(#order, cursor + count - 1)
      for number = cursor, last do
        local id = order[number]
        local ins, outs = node_edges(nodes[id])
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
      cursor = last + 1
      if cursor > #order then
        stage, cursor = "count", 1
      end
      return false
    elseif stage == "count" then
      local last = math.min(#order, cursor + count - 1)
      for number = cursor, last do
        local id = order[number]
        local ins = node_edges(nodes[id])
        local waits = 0
        for _, edge in ipairs(ins) do
          if writer[edge] then
            waits = waits + 1
          end
        end
        waiting[id] = waits
        if waits == 0 then
          tail = tail + 1
          queue[tail] = id
        end
      end
      cursor = last + 1
      if cursor > #order then
        stage = "sort"
      end
      return false
    end
    local steps = 0
    while #result < #order and steps < count do
      steps = steps + 1
      if head > tail then
        -- Only loops are left: open the first node that is still waiting, at the lanes it is waiting for.
        while done[order[scan]] or waiting[order[scan]] == 0 do
          scan = scan + 1
        end
        local cut = order[scan]
        for _, edge in ipairs((node_edges(nodes[cut]))) do
          if writer[edge] and not done[writer[edge]] then
            feedback[edge] = true
          end
        end
        waiting[cut] = 0
        tail = tail + 1
        queue[tail] = cut
      end
      local id = queue[head]
      head = head + 1
      done[id] = true
      result[#result + 1] = id
      local _, outs = node_edges(nodes[id])
      for _, edge in ipairs(outs) do
        local next_id = readers[edge]
        if next_id then
          if not done[next_id] and not feedback[edge] then
            waiting[next_id] = waiting[next_id] - 1
            if waiting[next_id] == 0 then
              tail = tail + 1
              queue[tail] = next_id
            end
          end
        end
      end
    end
    if #result >= #order then
      self.order, self.feedback = result, feedback
      return true
    end
    return false
  end
  return self
end

-- Chains of plain pass-through nodes (a belt tile after belt tile) do nothing but carry a lane on, so each chain is replaced by one pass node
-- with the smallest capacity of the chain; the lanes in between are given their figures afterwards (the same flow, and what could reach them).
-- In steps as ordered_stepper; then `graph` is the smaller graph and `chains` the chains: { from = edge, edges = { the lanes the chain wrote, in
-- order } }.
local function contract_stepper(graph, feedback)
  local self = {}
  local nodes, order = graph.nodes, graph.order
  local writer, reader = {}, {}
  local starts, absorbed, chains, replacement = {}, {}, {}, {}
  local smaller
  local stage, cursor = "index", 1
  local function is_pass(id)
    return id and nodes[id].kind == "pass"
  end
  function self.step(count)
    local last = math.min(#order, cursor + count - 1)
    if stage == "index" then
      for number = cursor, last do
        local id = order[number]
        local ins, outs = node_edges(nodes[id])
        for _, edge in ipairs(outs) do
          writer[edge] = id
        end
        for _, edge in ipairs(ins) do
          reader[edge] = id
        end
      end
      cursor = last + 1
      if cursor > #order then
        stage, cursor = "starts", 1
      end
      return false
    elseif stage == "starts" then
      for number = cursor, last do
        local id = order[number]
        if is_pass(id) and not is_pass(writer[nodes[id].spec.from]) then
          starts[id] = true
        end
      end
      cursor = last + 1
      if cursor > #order then
        stage, cursor = "chains", 1
      end
      return false
    elseif stage == "chains" then
      -- (a long chain is gone along to its end in one step, and counts for what it went through)
      local steps = 0
      while cursor <= #order and steps < count do
        local id = order[cursor]
        cursor = cursor + 1
        steps = steps + 1
        if starts[id] then
          local chain = { from = nodes[id].spec.from, edges = {}, first = id }
          local current = id
          local capacity, stack = INF, nil
          while true do
            local spec = nodes[current].spec
            chain.edges[#chain.edges + 1] = spec.to
            local this = graph.edges[spec.to] and graph.edges[spec.to].capacity or graph.default_capacity
            -- (the narrowest lane of the chain, in slots: its stack goes with it)
            local this_stack = graph.edges[spec.to] and graph.edges[spec.to].stack or 1
            if this / this_stack < capacity / (stack or 1) then
              capacity, stack = this, graph.edges[spec.to] and graph.edges[spec.to].stack
            end
            if current ~= id then
              absorbed[current] = true
            end
            steps = steps + 1
            local following = reader[spec.to]
            if is_pass(following) and not starts[following] and not absorbed[following] and following ~= id and not feedback[spec.to] then
              current = following
            else
              break
            end
          end
          if #chain.edges > 1 then
            chain.last = current
            chain.capacity, chain.stack = capacity, stack
            chains[#chains + 1] = chain
            replacement[id] = chain
          end
        end
      end
      if cursor > #order then
        if #chains == 0 then
          self.graph, self.chains = graph, {}
          return true
        end
        smaller = setmetatable({ nodes = {}, order = {}, edges = {}, machines = graph.machines, default_capacity = graph.default_capacity },
          getmetatable(graph))
        local removed = {}
        for _, chain in ipairs(chains) do
          for index = 1, #chain.edges - 1 do
            removed[chain.edges[index]] = true
          end
        end
        for id, edge in pairs(graph.edges) do
          if not removed[id] then
            smaller.edges[id] = edge
          end
        end
        stage, cursor = "build", 1
      end
      return false
    end
    for number = cursor, last do
      local id = order[number]
      if not absorbed[id] then
        local chain = replacement[id]
        if chain then
          local final = nodes[chain.last].spec
          smaller.nodes[id] = { kind = "pass", id = id, spec = { from = chain.from, to = final.to, where = nodes[id].spec.where } }
          smaller.edges[final.to] = { id = final.to, capacity = chain.capacity, stack = chain.stack }
        else
          smaller.nodes[id] = nodes[id]
        end
        smaller.order[#smaller.order + 1] = id
      end
    end
    cursor = last + 1
    if cursor > #order then
      self.graph, self.chains = smaller, chains
      return true
    end
    return false
  end
  return self
end

-- The keys of a table, sorted (`compare` as table.sort takes it; by_text for keys of more than one type).
local function sorted_keys(map, compare)
  local keys = {}
  for key in pairs(map) do
    keys[#keys + 1] = key
  end
  table.sort(keys, compare)
  return keys
end
local function by_text(a, b)
  return tostring(a) < tostring(b)
end

-- Vectors: item -> rate.
-- Whether a splitter's filter sends an item to its side: `item` names the one item, or `items` a set (an item of some qualities).
local function filter_takes(filter, item)
  if filter.items then
    return filter.items[item] or false
  end
  return filter.item == item
end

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

-- What a tap can take from a lane for a machine at this rate of crafts: its ingredients that are on the lane (all of them when `present` is
-- not given), at most the inserter's rate in all.
local function tap_wants(machine, crafts, rate, present, only)
  local wants = {}
  for item, count in pairs(machine.inputs) do
    if (not only or only[item]) and (not present or (present[item] or 0) > EPSILON) then
      wants[item] = crafts * count
    end
  end
  local sum = total(wants)
  if rate and sum > rate then
    wants = scaled(wants, rate / sum)
  end
  return wants
end

-- What each tap is entitled to: the taps that feed one machine with one item share what the machine wants fairly (a tap that cannot use its
-- share, because less could ever reach it, leaves the rest to the others), so a machine fed from two belts takes from both and not all from
-- the one that happens to be met first. `pot` is what could reach every lane (the potential pass).
local function entitlements(graph, order, crafts, pot, caps)
  local ent = {}
  local by = {}
  local groups = {}
  local records = {} -- tap id -> item -> its record in `by`
  for _, id in ipairs(order) do
    local node = graph.nodes[id]
    if node.kind == "tap" then
      ent[id] = {}
      records[id] = {} -- (a tap that takes none of its machine's items, one on a lane that has locked, has none)
      local spec = node.spec
      local machine = graph.machines[spec.machine]
      if spec.group then
        groups[spec.group] = groups[spec.group] or { rate = spec.rate or INF, taps = {} }
        groups[spec.group].taps[#groups[spec.group].taps + 1] = id
      end
      for item, count in pairs(machine.inputs) do
        if spec.only and not spec.only[item] then
          goto skip_item
        end
        local key = spec.machine .. "|" .. item
        by[key] = by[key] or { item = item, count = count, taps = {}, id = spec.machine }
        local available = pot[spec.from] and pot[spec.from][item] or 0
        if caps and caps[id] and caps[id][item] then
          available = math.min(available, caps[id][item])
        end
        -- (the taps of an inserter are limited together, below, in the proportions of what they would take; a tap on its own by its rate)
        local record = { id = id, key = key, group_record = spec.group and groups[spec.group] or nil, available = spec.group and available or math.min(available, spec.rate or INF), raw = available,
          spare = spec.spare }
        by[key].taps[#by[key].taps + 1] = record
        records[id] = records[id] or {}
        records[id][item] = record
        ::skip_item::
      end
    end
  end
  local function fill()
    for _, entry in pairs(by) do
      local left = crafts[entry.id] * entry.count
      -- (by what each has to give, the least first; a handful of taps, so an insertion sort)
      local taps = entry.taps
      for i = 2, #taps do
        local tap, value = taps[i], taps[i].available
        local j = i - 1
        while j >= 1 and taps[j].available > value do
          taps[j + 1] = taps[j]
          j = j - 1
        end
        taps[j + 1] = tap
      end
      -- (a `spare` tap takes only what the machine's other taps cannot give it, after them: an inserter beside a belt whose end its items stand
      -- back to, which takes there what passed it before, see runtime/flow/flow_graph.lua st.spoil_here)
      local fair = 0
      for _, tap in ipairs(taps) do
        if not tap.spare then
          fair = fair + 1
        end
      end
      local index = 0
      for _, tap in ipairs(taps) do
        if not tap.spare then
          index = index + 1
          local give = math.min(tap.available, left / (fair - index + 1))
          ent[tap.id][entry.item] = give
          left = left - give
        end
      end
      for _, tap in ipairs(taps) do
        if tap.spare then
          local give = math.min(tap.available, left)
          ent[tap.id][entry.item] = give
          left = left - give
        end
      end
    end
  end
  -- The taps of one inserter share its rate in the proportions of what they would ask for (what the machine wants of each, not what each lane
  -- happens to have), so a recipe that takes three of one and one of the other gets them three to one.
  if next(groups) ~= nil then
    for _, entry in pairs(by) do
      for _, tap in ipairs(entry.taps) do
        tap.kept = tap.available
        tap.available = tap.raw > EPSILON and INF or 0 -- (an item that is not on the lane is not asked for there)
      end
    end
    -- An inserter takes from the lane nearest to it first (measured), so where the near lane has the item the far lane is not asked for it.
    local near_of = {}
    for _, group in pairs(groups) do
      for _, id in ipairs(group.taps) do
        if graph.nodes[id].spec.near then
          near_of[group] = id
        end
      end
    end
    -- (the taps on far lanes are not asked at first; what the near lanes of all inserters cannot give is asked of them below)
    for _, group in pairs(groups) do
      local near = near_of[group]
      if near then
        for _, id in ipairs(group.taps) do
          if id ~= near then
            for _, record in pairs(records[id]) do
              record.far, record.available = true, 0
            end
          end
        end
      end
    end
    fill() -- (ent is now what each tap is asked for)
    -- (what the near lanes could not give of an item is asked of the far lanes of other inserters too)
    local shortfall = {}
    for key, entry in pairs(by) do
      local asked = 0
      for _, tap in ipairs(entry.taps) do
        if not tap.far then
          asked = asked + (ent[tap.id][entry.item] or 0)
        end
      end
      shortfall[key] = math.max(0, crafts[entry.id] * entry.count - asked)
    end
    for _, group in pairs(groups) do
      local near = near_of[group]
      if near then
        -- the near lane's taps are served first from the inserter's rate
        group.budget = group.rate
        group.ask_near, group.kept_near = ent[near], {}
        local sum = 0
        for _, value in pairs(group.ask_near) do
          sum = sum + value
        end
        -- (the inserter's rate is shared out over everything it moves, below, once the far lanes have been asked too; what it asks of its near
        -- lane is held to its rate here, so that what it cannot move is left to the far lanes of the other inserters)
        local scale = sum > group.rate and group.rate / sum or 1
        for item, value in pairs(group.ask_near) do
          local record = records[near][item]
          group.kept_near[item] = math.min(record.raw, value * scale)
          record.kept = group.kept_near[item]
          group.budget = group.budget - group.kept_near[item]
          shortfall[record.key] = (shortfall[record.key] or 0) + math.max(0, value - record.kept)
        end
      else
        local sum = 0
        for _, id in ipairs(group.taps) do
          for _, value in pairs(ent[id]) do
            sum = sum + value
          end
        end
        local scale = sum > group.rate and group.rate / sum or 1
        group.budget = group.rate
        for _, id in ipairs(group.taps) do
          for item, value in pairs(ent[id]) do
            local record = records[id][item]
            record.kept = math.min(record.raw, value * scale)
            group.budget = group.budget - record.kept
            shortfall[record.key] = (shortfall[record.key] or 0) + math.max(0, value - record.kept)
          end
        end
      end
    end
    -- what a tap on a near lane could not take of its share goes first to the other near lanes that have more of the item to give
    for key, entry in pairs(by) do
      local remaining = shortfall[key] or 0
      if remaining > EPSILON then
        for _, tap in ipairs(entry.taps) do
          local group = tap.group_record
          if not tap.far and group and group.budget then
            local spare = math.min(tap.raw - (tap.kept or 0), group.budget, remaining)
            if spare > EPSILON then
              tap.kept = (tap.kept or 0) + spare
              group.budget = group.budget - spare
              remaining = remaining - spare
            end
          end
        end
        shortfall[key] = remaining
      end
    end
    for _, group in pairs(groups) do
      local near = near_of[group]
      if near then
        for _, id in ipairs(group.taps) do
          if id ~= near then
            local asks = {}
            for item, record in pairs(records[id]) do
              asks[item] = math.min(record.raw, shortfall[record.key] or 0)
            end
            for item, record in pairs(records[id]) do
              record.kept = asks[item]
            end
          end
        end
      end
    end
    -- A slow arm that takes from both lanes loses time going between them (measured, see flow_graph.lane_mix): it goes for what its near lane
    -- brings, and what it takes from the far lane is held to the time left.
    for _, group in pairs(groups) do
      local near = near_of[group]
      local mix = near and graph.nodes[near].spec.mix
      if mix and group.rate > EPSILON then
        local near_sum, near_raw, far_sum = 0, 0, 0
        for _, id in ipairs(group.taps) do
          for _, record in pairs(records[id]) do
            if id == near then
              near_sum, near_raw = near_sum + (record.kept or 0), near_raw + (record.raw or 0)
            else
              far_sum = far_sum + (record.kept or 0)
            end
          end
        end
        -- (only while it takes all its near lane brings: it waits for those items. Where they stand there, backed up, it waits for nothing)
        if near_sum > EPSILON and far_sum > EPSILON and near_sum >= near_raw - 1e-6 then
          local x = math.min(1, near_sum / group.rate) * 10
          local index = math.min(10, math.floor(x))
          local share = mix[index + 1] + ((mix[index + 2] or mix[index + 1]) - mix[index + 1]) * (x - index)
          local allowed = math.max(0, group.rate * share - near_sum)
          if far_sum > allowed then
            for _, id in ipairs(group.taps) do
              if id ~= near then
                for _, record in pairs(records[id]) do
                  record.kept = (record.kept or 0) * allowed / far_sum
                end
              end
            end
          end
        end
      end
    end
    -- An inserter moves what the machine asks of it in the proportions it asks, whichever lane each item is on, up to its rate.
    for _, group in pairs(groups) do
      if near_of[group] then
        local sum = 0
        for _, id in ipairs(group.taps) do
          for _, record in pairs(records[id]) do
            sum = sum + (record.kept or 0)
          end
        end
        if sum > group.rate then
          -- What the machines of the inserter ask for is cut in proportion; a chest takes whatever it meets, so what is left of the rate goes to
          -- the items of the nearest lane first.
          local fixed, store_sum = 0, 0
          for _, id in ipairs(group.taps) do
            for item, record in pairs(records[id]) do
              if graph.machines[graph.nodes[id].spec.machine].store then
                store_sum = store_sum + (record.kept or 0)
              else
                fixed = fixed + (record.kept or 0)
              end
            end
          end
          if store_sum > EPSILON and fixed < group.rate then
            -- (the machines keep all they ask, as it fits in the rate; the chests share what is left, the near lane's first)
            local left = group.rate - fixed
            local near_id = near_of[group]
            local in_order = { near_id }
            for _, other in ipairs(group.taps) do
              if other ~= near_id then
                in_order[#in_order + 1] = other
              end
            end
            for _, id in ipairs(in_order) do
              for _, record in pairs(records[id]) do
                if graph.machines[graph.nodes[id].spec.machine].store then
                  local give = math.min(record.kept or 0, left)
                  record.kept = give
                  left = left - give
                else
                  record.kept = record.kept or 0
                end
              end
            end
          else
            for _, id in ipairs(group.taps) do
              for _, record in pairs(records[id]) do
                record.kept = (record.kept or 0) * group.rate / sum
              end
            end
          end
        end
      end
    end
    for _, entry in pairs(by) do
      for _, tap in ipairs(entry.taps) do
        tap.available = tap.kept
      end
    end
  end
  fill()
  return ent
end

-- The items that can ever be on each lane: what the sources put on, what the machines place (through the drops that take them), carried on by
-- everything between. A superset is fine; the backward pass only needs limits for items that can really be there. Kept with the graph.
-- In steps as ordered_stepper (it goes through the nodes again until nothing changes, `count` nodes a step); `reach_of` does it in one go.
local function reach_stepper(graph)
  local self = {}
  local reach = {}
  local function add(edge, item)
    reach[edge] = reach[edge] or {}
    if not reach[edge][item] then
      reach[edge][item] = true
      return true
    end
    return false
  end
  local changed, cursor = false, 1
  function self.step(count)
    if graph.reach then
      return true
    end
    local last = math.min(#graph.order, cursor + count - 1)
    for number = cursor, last do
      local id = graph.order[number]
      local node = graph.nodes[id]
      local spec = node.spec
      if node.kind == "source" then
        for item in pairs(spec.items) do
          changed = add(spec.out, item) or changed
        end
      else
        local ins, outs = node_edges(node)
        for _, edge in ipairs(ins) do
          for item in pairs(reach[edge] or {}) do
            for _, out in ipairs(outs) do
              changed = add(out, item) or changed
            end
          end
        end
        if node.kind == "drop" then
          for item in pairs(graph.machines[spec.machine].outputs) do
            if not spec.only or spec.only[item] then
              changed = add(spec.to, item) or changed
            end
          end
        end
      end
    end
    cursor = last + 1
    if cursor > #graph.order then
      -- (a whole round through the nodes: done when it changed nothing, else once more)
      if not changed then
        graph.reach = reach
        return true
      end
      changed, cursor = false, 1
    end
    return false
  end
  return self
end

local function reach_of(graph)
  local stepper = reach_stepper(graph)
  while not stepper.step(math.huge) do
  end
  return graph.reach
end

-- Backward: for every lane, the most of each item the nodes after it could take away or hold (a limit only where there is one). `before` is the
-- last round (its lanes and what its taps took): where several things draw on one limit (the taps of one machine, the two sides of a join,
-- the side of a merge) each gets what the others left, as that round found it.
local function accepts(graph, order, crafts, feedback, before, ent)
  local accept = {}
  -- (besides the limit per item, the most of everything together that a lane can still take on: a lane of 7.5 an item is not 15 of two)
  local totals = {}
  for edge in pairs(feedback) do
    -- (a lane that is read before it is written: what the last round found)
    accept[edge] = before and before.accept and before.accept[edge] or nil
    totals[edge] = before and before.totals and before.totals[edge] or nil
  end
  local function total_of(edge)
    return totals[edge] or INF
  end
  local function limits_of(edge)
    accept[edge] = accept[edge] or {}
    return accept[edge]
  end
  local function unlimited(limits, item)
    local value = limits[item]
    return value == nil and INF or value
  end
  local reach = reach_of(graph)
  local none = {}
  graph.tap_items = graph.tap_items or {}
  local tap_items = graph.tap_items
  -- The taps of each machine and of each inserter, in the order the items meet them.
  local by_machine, by_group = {}, {}
  for _, id in ipairs(order) do
    local node = graph.nodes[id]
    if node.kind == "tap" then
      local machine, group = node.spec.machine, node.spec.group
      by_machine[machine] = by_machine[machine] or {}
      by_machine[machine][#by_machine[machine] + 1] = id
      if group then
        by_group[group] = by_group[group] or {}
        by_group[group][#by_group[group] + 1] = id
      end
    end
  end
  local function previous_lane(edge)
    return before and before.lanes and before.lanes[edge] or {}
  end
  -- (the slots and the items a slot of a lane as the last round found them: see forward)
  local previous_slots = before and before.lanes and SLOTS[before.lanes] or {}
  local function previous_used(edge)
    local declared = graph.edges[edge]
    return previous_slots[edge] or total(previous_lane(edge)) / (declared and declared.stack or 1)
  end
  local function previous_density(edge)
    local items, count = total(previous_lane(edge)), previous_used(edge)
    if items > EPSILON and count > EPSILON then
      return items / count
    end
    local declared = graph.edges[edge]
    return declared and declared.stack or 1
  end
  -- (the most a lane holds of what it carried last round, stacked as it was)
  local function capacity_carrying(edge)
    local declared = graph.edges[edge]
    if not declared.stack then
      return declared.capacity
    end
    return declared.capacity / declared.stack * previous_density(edge)
  end
  for index = #order, 1, -1 do
    local id = order[index]
    local node = graph.nodes[id]
    local spec = node.spec
    if node.kind == "sink" then
      local limits = limits_of(spec.from)
      for item in pairs(reach[spec.from] or none) do
        limits[item] = spec.drain == false and 0 or INF
      end
      totals[spec.from] = spec.drain == false and 0 or INF
    elseif node.kind == "tap" then
      local out = limits_of(spec.to)
      local into = limits_of(spec.from)
      local machine = graph.machines[spec.machine]
      local allowed = 0
      -- (the items that can be on the lane, and those the machine wants even if they cannot be)
      local wanted_here = tap_items[id]
      if not wanted_here then
        wanted_here = {}
        for item in pairs(reach[spec.from] or none) do wanted_here[item] = true end
        for item in pairs(machine.inputs) do wanted_here[item] = true end
        tap_items[id] = wanted_here
      end
      for item in pairs(wanted_here) do
        local want = 0
        if machine.inputs[item] then
          want = ent and ent[id] and (ent[id][item] or 0) or crafts[spec.machine] * machine.inputs[item]
        end
        into[item] = unlimited(out, item) + want
        allowed = allowed + want
      end
      totals[spec.from] = total_of(spec.to) + allowed
    elseif node.kind == "drop" or node.kind == "pass" then
      local out = limits_of(spec.to)
      local into = limits_of(spec.from)
      for item in pairs(reach[spec.from] or none) do
        into[item] = unlimited(out, item)
      end
      totals[spec.from] = total_of(spec.to)
    elseif node.kind == "join" then
      local out = limits_of(spec.to)
      local lanes = { spec.a, spec.b }
      for number, edge in ipairs(lanes) do
        local into = limits_of(edge)
        local other = previous_lane(lanes[3 - number])
        for item in pairs(reach[edge] or none) do
          local limit = unlimited(out, item)
          if limit < INF then
            -- The room that is left when the other lane has taken its part (half of it at least, or all of it for a priority lane).
            local floor = spec.priority == number and limit or (spec.priority and 0 or limit / 2)
            limit = math.max(floor, limit - (other[item] or 0))
          end
          into[item] = limit
        end
        local room = total_of(spec.to)
        if room < INF then
          local other_total = total(other)
          local floor = spec.priority == number and room or (spec.priority and 0 or room / 2)
          room = math.max(floor, room - other_total)
        end
        totals[edge] = room
      end
    elseif node.kind == "splitter" then
      local first, second = limits_of(spec.to[1]), limits_of(spec.to[2])
      local into = limits_of(spec.from)
      for item in pairs(reach[spec.from] or none) do
        if spec.filter and filter_takes(spec.filter, item) and spec.filter.overflow then
          -- (an inserter between belts: what it does not pick up goes on along the belt)
          into[item] = unlimited(first, item) + unlimited(second, item)
        elseif spec.filter and filter_takes(spec.filter, item) then
          into[item] = unlimited(spec.filter.side == 1 and first or second, item)
        elseif spec.filter then
          into[item] = unlimited(spec.filter.side == 1 and second or first, item)
        else
          into[item] = unlimited(first, item) + unlimited(second, item)
        end
      end
      totals[spec.from] = total_of(spec.to[1]) + total_of(spec.to[2])
    elseif node.kind == "merge" then
      local out = limits_of(spec.to)
      -- The side lane only gets the room the main lane leaves (as the last round found it).
      -- (in slots: those the main lane's items took, and the side lane's items fill the rest as they are stacked)
      local main_flow = previous_lane(spec.main)
      local declared = graph.edges[spec.to]
      local room = math.max(0, declared.capacity / (declared.stack or 1) - previous_used(spec.main)) * previous_density(spec.side)
      room = math.max(0, math.min(room, total_of(spec.to) - total(main_flow)))
      for _, edge in ipairs({ spec.main, spec.side }) do
        local into = limits_of(edge)
        for item in pairs(reach[edge] or none) do
          into[item] = unlimited(out, item)
          if edge == spec.side then
            -- (never below nothing: a main lane that carried more of the item than the lane after it can take, as the last round found it,
            -- left a negative limit that went upstream, and the polish lowered every machine before it to nothing; a splitter whose two
            -- outputs side-load onto one belt did that)
            into[item] = math.max(0, math.min(into[item] - (main_flow[item] or 0) * (into[item] < INF and 1 or 0), room))
          end
        end
        totals[edge] = edge == spec.side and math.min(total_of(spec.to), room) or total_of(spec.to)
      end
    end
    -- A lane never holds more than its capacity of anything, nor less than nothing.
    local ins = node_edges(node)
    for _, edge in ipairs(ins) do
      local limits = limits_of(edge)
      local capacity = capacity_carrying(edge)
      for item in pairs(limits) do
        limits[item] = math.max(0, math.min(limits[item], capacity))
      end
      totals[edge] = math.max(0, math.min(total_of(edge), capacity))
    end
  end
  return accept, totals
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

-- What the machines after each lane take of what it carries, as solved: what the taps take, added up going back against the flow (at a splitter
-- both sides, at a merge or join shared by what each input brings, at a drop less what the machine puts on itself).
local function used_after(graph, order, lanes, tap_take)
  local used = {}
  for index = #order, 1, -1 do
    local id = order[index]
    local node = graph.nodes[id]
    local spec, kind = node.spec, node.kind
    if kind == "tap" then
      used[spec.from] = plus(used[spec.to] or {}, tap_take[id] or {})
    elseif kind == "pass" then
      used[spec.from] = used[spec.to] or {}
    elseif kind == "drop" then
      local after, into, out = used[spec.to] or {}, lanes[spec.from] or {}, lanes[spec.to] or {}
      local before = {}
      for item, rate in pairs(after) do
        local own = math.max(0, (out[item] or 0) - (into[item] or 0))
        if rate - own > EPSILON then
          before[item] = rate - own
        end
      end
      used[spec.from] = before
    elseif kind == "splitter" then
      used[spec.from] = plus(used[spec.to[1]] or {}, used[spec.to[2]] or {})
    elseif kind == "merge" or kind == "join" then
      local a, b = kind == "merge" and spec.main or spec.a, kind == "merge" and spec.side or spec.b
      local after, from_a, from_b = used[spec.to] or {}, lanes[a] or {}, lanes[b] or {}
      local share_a, share_b = {}, {}
      for item, rate in pairs(after) do
        local fa, fb = from_a[item] or 0, from_b[item] or 0
        if fa + fb > EPSILON then
          share_a[item], share_b[item] = rate * fa / (fa + fb), rate * fb / (fa + fb)
        end
      end
      used[a], used[b] = share_a, share_b
    end
  end
  return used
end

-- What the ingredients that reached a machine allow it, and what the room for its products allows (each against the crafts it was offered).
-- (two items that hold it back as much: the first by name, so that the reason is the same whatever order the table is gone through in; it was
-- one or the other from one run to the next)
local function input_limit(machine, crafts, taken)
  local rate, chosen = crafts, nil
  for item, count in pairs(machine.inputs) do
    local possible = (taken[item] or 0) / count
    if possible < rate * (1 - 1e-9) then
      rate, chosen = possible, item
    elseif chosen and possible <= rate * (1 + 1e-9) and item < chosen then
      rate, chosen = math.min(rate, possible), item
    end
  end
  return math.max(0, rate), chosen and "input:" .. chosen or nil
end

-- The drops after all the taps of their machine, in the order the items meet them, for a graph with loops (see forward): { drop id = true }.
local after_taps_cache = setmetatable({}, { __mode = "k" })
local function drops_after_taps(graph, order)
  local known = after_taps_cache[order]
  if known then
    return known
  end
  local taps_left, has_taps = {}, {}
  for _, id in ipairs(order) do
    local node = graph.nodes[id]
    if node and node.kind == "tap" and node.spec.machine then
      taps_left[node.spec.machine] = (taps_left[node.spec.machine] or 0) + 1
      has_taps[node.spec.machine] = true
    end
  end
  known = {}
  for _, id in ipairs(order) do
    local node = graph.nodes[id]
    if node and node.kind == "tap" and node.spec.machine then
      taps_left[node.spec.machine] = taps_left[node.spec.machine] - 1
    elseif node and node.kind == "drop" and has_taps[node.spec.machine] and taps_left[node.spec.machine] == 0 then
      known[id] = true
    end
  end
  after_taps_cache[order] = known
  return known
end

-- (the node that reads each lane along a belt: a pass, tap or drop; for following a lane on from a drop, see the queues in forward)
local function lane_readers(graph)
  if not graph.lane_reader then
    local reader = {}
    for id, node in pairs(graph.nodes) do
      if (node.kind == "pass" or node.kind == "tap" or node.kind == "drop") and node.spec.from then
        reader[node.spec.from] = id
      end
    end
    graph.lane_reader = reader
  end
  return graph.lane_reader
end

-- Forward: what flows on every lane, for these machine rates. `potential` leaves out the limits other branches put on a splitter's output.
-- `actual` (with `potential` true): { lanes = the lanes as solved, used = what the machines after each lane take of it (see used_after) }. Then
-- what could reach a lane at most is worked out as the flow with all that is not used sent there: at a splitter each side could get what
-- arrives less what the machines on the other side really take (they take what they take, however the rest is sent; what only runs on to an
-- end there could come this way instead), and never less than it gets.
local function forward(graph, order, crafts, accept, potential, feedback, before, ent, totals, produced, actual)
  local lanes = {}
  for edge in pairs(feedback) do
    lanes[edge] = before and before[edge] or {}
  end
  local taken, placed, notes = {}, {}, {}
  local remaining, pool, budget = {}, {}, {}
  local tap_take = {}
  -- (with loops: the drops that come after all the taps of their machine, and the machines whose output was held to what they took)
  local looped = next(feedback) and not potential and drops_after_taps(graph, order) or nil
  local supported = {}
  -- Where machines put what they make on a lane that is backed up from where it is taken off, the inserters along the queue wait for the gaps
  -- that the taking opens, and share them, an inserter about as many as another (measured): not the first in line all it wants. An inserter
  -- that puts on a lane where nothing of another machine comes by (the start of a belt) finds room at once and is not in the queue. `owner`:
  -- the machine that put everything on a lane, false when it holds others' too; `queue_share`: what each drop in a queue may put down.
  local owner, queue_share = {}, {}
  -- (inserters that take from the nearest lane first: the groups of taps with a near one)
  local near_groups = {}
  if potential == "entitle" then
    for _, node in pairs(graph.nodes) do
      if node.kind == "tap" and node.spec.near and node.spec.group then
        near_groups[node.spec.group] = true
      end
    end
  end
  for id, machine in pairs(graph.machines) do
    remaining[id], pool[id] = {}, {}
    for item, count in pairs(machine.inputs) do
      remaining[id][item] = crafts[id] * count
    end
    for item, count in pairs(machine.outputs) do
      pool[id][item] = (produced or crafts)[id] * count * machine.bonus
    end
    taken[id] = taken[id] or {}
    placed[id] = {}
  end
  local function capacity_of(edge)
    -- (what the lane holds, or what the nodes after it can take on, if that is less)
    local capacity = graph.edges[edge].capacity
    if not potential and totals and totals[edge] then
      capacity = math.min(capacity, totals[edge])
    end
    return capacity
  end
  local function limits_of(edge)
    return not potential and accept[edge] or nil
  end
  -- Slots: what a lane carries, counted in the slots of the belt a second (see the top). `slots[edge]`: those its items take, as they were
  -- put on (a stack a slot, or an item a slot) and carried along; a lane not counted takes them at its own stack.
  local slots = {}
  local slots_before = before and SLOTS[before]
  for edge in pairs(feedback) do
    slots[edge] = slots_before and slots_before[edge] or nil
  end
  local function stack_of(edge)
    local declared = graph.edges[edge]
    return declared and declared.stack or 1
  end
  local function used(edge)
    local count = slots[edge]
    if count == nil then
      count = total(lanes[edge] or {}) / stack_of(edge)
    end
    return count
  end
  -- (items a slot of what is on a lane)
  local function density(edge)
    local items, count = total(lanes[edge] or {}), used(edge)
    if items > EPSILON and count > EPSILON then
      return items / count
    end
    return stack_of(edge)
  end
  -- (the items at `per_slot` a slot that a lane holds, or that the nodes after it can take on, if that is less)
  local function capacity_at(edge, per_slot)
    local declared = graph.edges[edge]
    local capacity = declared.capacity / (declared.stack or 1) * per_slot
    if not potential and totals and totals[edge] then
      capacity = math.min(capacity, totals[edge])
    end
    return capacity
  end
  -- Where a machine has several inserters putting what it makes somewhere, they take it in turns, so each gets the same share (one that can take
  -- less leaves the rest to the others) and not all of it to the first in line.
  local fair = {}
  if not potential then
    local drops_of = {}
    for _, id in ipairs(order) do
      local node = graph.nodes[id]
      if node.kind == "drop" then
        drops_of[node.spec.machine] = drops_of[node.spec.machine] or {}
        table.insert(drops_of[node.spec.machine], id)
      end
    end
    for machine, ids in pairs(drops_of) do
      if #ids > 1 then
        for item, amount in pairs(pool[machine]) do
          local list = {}
          for _, id in ipairs(ids) do
            local spec = graph.nodes[id].spec
            if amount > EPSILON and (not spec.only or spec.only[item]) then
              local limit = limits_of(spec.to) and limits_of(spec.to)[item]
              -- (less what came along its lane from further up the round before: what is taken of the item further on, and the room, are
              -- partly theirs. An inserter whose belt another machine fills waits with its hand full, and the machine's other inserters take
              -- the rest. A gear assembler with one inserter onto a belt that the assembler before it filled and one into a motor assembler
              -- gave the motors half its gears, the belt took none of the other half, and it was held to what it put down: half of that the
              -- next round, and so on to nothing, where in the game the motors got them all)
              local before_it = graph.drop_upstream and graph.drop_upstream[id] or {}
              if limit ~= nil then
                limit = math.max(0, limit - (before_it[item] or 0))
              end
              list[#list + 1] = { id = id, cap = math.min(spec.rate or INF, limit == nil and INF or limit,
                math.max(0, capacity_of(spec.to) - total(before_it))) }
            end
          end
          table.sort(list, function(x, y) return x.cap < y.cap end)
          local left = amount
          for index, entry in ipairs(list) do
            local give = math.min(entry.cap, left / (#list - index + 1))
            fair[entry.id] = fair[entry.id] or {}
            fair[entry.id][item] = give
            left = left - give
          end
        end
      end
    end
  end
  -- (the lanes a source keeps packed: it offers more than goes on, so what does not leaves no gap. Along belts and what machines put on them, with
  -- nothing taken off and no splitter or side-load on the way, there is no gap for a machine to put anything into: see the drops)
  local packed = {}
  -- (what the drops of each inserter are offered together, for the share of its hand each drop gets: see the drops)
  local group_offer, group_items = {}, {}
  -- (the inserters that take from a belt's two lanes: their share is worked out otherwise, by the lane they reach first)
  local belt_groups = {}
  for _, node in pairs(graph.nodes) do
    if node.kind == "tap" and node.spec.group and node.spec.near then
      belt_groups[node.spec.group] = true
    end
  end
  for _, id in ipairs(order) do
    local node = graph.nodes[id]
    if node.kind == "drop" and node.spec.group then
      local key = "d:" .. node.spec.group
      for item, rate in pairs(pool[node.spec.machine] or {}) do
        if rate > EPSILON and (not node.spec.only or node.spec.only[item]) then
          group_offer[key] = (group_offer[key] or 0) + rate
          group_items[key] = group_items[key] or {}
          group_items[key][item] = (group_items[key][item] or 0) + rate
        end
      end
    end
  end
  for _, id in ipairs(order) do
    local node = graph.nodes[id]
    local spec = node.spec
    if node.kind == "source" then
      local vector = {}
      for item, rate in pairs(spec.items) do
        vector[item] = rate
      end
      local per_slot = spec.stack or stack_of(spec.out)
      local fraction = fraction_through(vector, limits_of(spec.out), capacity_at(spec.out, per_slot))
      lanes[spec.out] = scaled(vector, fraction)
      slots[spec.out] = total(lanes[spec.out]) / per_slot
      local offered = total(vector)
      packed[spec.out] = offered > EPSILON and (offered > total(lanes[spec.out]) + 1e-6 or offered >= graph.edges[spec.out].capacity) or nil
    elseif node.kind == "pass" then
      local arriving = lanes[spec.from] or {}
      local fraction = fraction_through(arriving, limits_of(spec.to), capacity_at(spec.to, density(spec.from)))
      lanes[spec.to] = scaled(arriving, fraction)
      slots[spec.to] = used(spec.from) * fraction
      owner[spec.to] = owner[spec.from]
      packed[spec.to] = packed[spec.from]
    elseif node.kind == "join" then
      local a, b = lanes[spec.a] or {}, lanes[spec.b] or {}
      -- (shared in slots: a lane of stacks takes as much of the room as a lane of single items with as many slots)
      local items_a, items_b = total(a), total(b)
      local sum_a, sum_b = used(spec.a), used(spec.b)
      local declared = graph.edges[spec.to]
      local capacity = declared.capacity / (declared.stack or 1)
      if not potential and totals and totals[spec.to] and items_a + items_b > EPSILON and sum_a + sum_b > EPSILON then
        capacity = math.min(capacity, totals[spec.to] / ((items_a + items_b) / (sum_a + sum_b)))
      end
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
      local out_slots = (sum_a > EPSILON and share_a or 0) + (sum_b > EPSILON and share_b or 0)
      local per_slot = out_slots > EPSILON and total(out) / out_slots or stack_of(spec.to)
      local fraction = fraction_through(out, limits_of(spec.to), capacity_at(spec.to, per_slot))
      lanes[spec.to] = scaled(out, fraction)
      slots[spec.to] = out_slots * fraction
    elseif node.kind == "tap" then
      local arriving = lanes[spec.from] or {}
      local machine = graph.machines[spec.machine]
      -- Taps of one inserter (it takes from both lanes of a belt) share its rate: a group.
      local group = spec.group and ("t:" .. spec.group)
      if group and budget[group] == nil then
        budget[group] = spec.rate or INF
      end
      -- (with entitlements the inserter's rate has been shared out already, in the proportions of the whole inserter: not again here by this lane's items alone)
      local cap = group and budget[group] or spec.rate
      if group and spec.rate and not belt_groups[spec.group] and group_offer["d:" .. spec.group] and group_offer["d:" .. spec.group] > EPSILON then
        -- (an inserter that carries several items from a machine to another takes each its share of its hand too, as it puts them down: see the
        -- drops)
        local made = 0
        for item in pairs(arriving) do
          made = made + ((group_items["d:" .. spec.group] or {})[item] or 0)
        end
        cap = math.min(cap, spec.rate * math.min(1, made / group_offer["d:" .. spec.group]))
      end
      local wants = tap_wants(machine, crafts[spec.machine], ent and ent[id] and INF or cap, arriving, spec.only)
      if ent and ent[id] then
        for item in pairs(wants) do
          wants[item] = math.min(wants[item], ent[id][item] or 0)
        end
      end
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
      -- (what could reach the machines after it: the far lane of an inserter that takes from its near lane first is only taken from once that one
      -- is empty, so for the most that could arrive further on, the inserter leaves it be)
      if potential == "entitle" and spec.group and near_groups[spec.group] and not spec.near then
        lanes[spec.to] = arriving
      else
        lanes[spec.to] = minus(arriving, take)
      end
      local before_tap = total(arriving)
      slots[spec.to] = before_tap > EPSILON and used(spec.from) * total(lanes[spec.to]) / before_tap or 0
      tap_take[id] = take
      owner[spec.to] = owner[spec.from]
    elseif node.kind == "drop" then
      local arriving = lanes[spec.from] or {}
      local machine = graph.machines[spec.machine]
      if looped and machine and not supported[spec.machine] and looped[id] then
        -- In a graph with loops a machine puts down no more than what it took lets it make: offered more than it gets (a turn, a sweep's round
        -- of everything), it made the rest of nothing, and what goes round a loop carried that into the next round - three wood makers that
        -- get back 99 saws of 100 kept their loop full with no saw maker at all.
        local offered = (produced or crafts)[spec.machine] or 0
        local can = input_limit(machine, offered, taken[spec.machine] or {})
        supported[spec.machine] = true
        if can < offered * (1 - 1e-9) and offered > 0 then
          for item, rate in pairs(pool[spec.machine]) do
            pool[spec.machine][item] = rate * can / offered
          end
        end
      end
      local offer = {}
      for item, rate in pairs(pool[spec.machine]) do
        if rate > EPSILON and (not spec.only or spec.only[item]) then
          offer[item] = fair[id] and fair[id][item] and math.min(rate, fair[id][item]) or rate
        end
      end
      -- (room in slots, filled at the inserter's stack: a stack inserter puts several items in a slot, any other one an item a slot)
      local per_slot = math.max(1, math.min(spec.stack or 1, spec.hand or INF))
      local declared_to = graph.edges[spec.to]
      local room = math.max(0, declared_to.capacity / (declared_to.stack or 1) - used(spec.from)) * per_slot
      if not potential and totals and totals[spec.to] then
        room = math.min(room, math.max(0, totals[spec.to] - total(arriving)))
      end
      -- Drops of one inserter (several items of a chest) share its rate too.
      local group = spec.group and ("d:" .. spec.group)
      if group and budget[group] == nil then
        budget[group] = spec.rate or INF
      end
      local limit_rate = group and budget[group] or spec.rate or INF
      if group and group_offer[group] and group_offer[group] > EPSILON and spec.rate then
        -- (each item its share of the hand, by what is offered of it: in turn, the first item's drop took all of it, and an assembler whose rare
        -- chests then had no way out stood still, and the recycler loop of four of them with it)
        -- (by what is made of it, not what is offered: the offer is held to last round's share already, and it halved round by round)
        -- (from what the machine made before any drop took of it: a second inserter's share came out of what the first had left)
        local made = 0
        for item, rate in pairs(group_items[group] or {}) do
          if not spec.only or spec.only[item] then
            made = made + rate
          end
        end
        limit_rate = math.min(limit_rate, spec.rate * math.min(1, made / group_offer[group]))
      end
      if not potential and queue_share[id] == nil and total(arriving) > EPSILON and owner[spec.from] ~= spec.machine then
        -- (the first drop in a queue: every drop after it along the lane, up to where something is taken off or it is not a belt any more,
        -- shares the room that is left)
        local members, reader, edge, steps = {}, lane_readers(graph), spec.from, 0
        local last_edge = spec.to
        while edge and steps < 400 do
          local next_id = reader[edge]
          local next_node = next_id and graph.nodes[next_id]
          -- (a tap ends the queue: it is where the gaps open, and what comes after it is another stretch)
          if not next_node or next_node.kind == "tap" then
            break
          end
          if next_node.kind == "drop" and queue_share[next_id] == nil then
            local nspec = next_node.spec
            local made = 0
            for item, rate in pairs(pool[nspec.machine] or {}) do
              if not nspec.only or nspec.only[item] then
                made = made + ((fair[next_id] and fair[next_id][item]) or rate)
              end
            end
            members[#members + 1] = { id = next_id, want = math.min(nspec.rate or INF, made) }
          end
          last_edge = next_node.spec.to or last_edge
          edge, steps = next_node.spec.to, steps + 1
        end
        -- (only where what is taken off at the end is less than the lane carries: the lane stands and the gaps come back along it. Where the lane
        -- itself is the limit it moves on packed, there are no gaps, and the first in line puts down all it can: measured, both)
        local lane_capacity = graph.edges[last_edge] and graph.edges[last_edge].capacity or INF
        -- (each drop of the stretch is looked at once a pass: no queue is false, so the next drop along does not walk the lane again)
        for _, member in ipairs(members) do
          queue_share[member.id] = false
        end
        if #members > 1 and capacity_of(last_edge) < lane_capacity * 0.98 then
          table.sort(members, function(a, b) return a.want < b.want end)
          local left, wanted = room, 0
          for index, member in ipairs(members) do
            local give = math.min(member.want, left / (#members - index + 1))
            queue_share[member.id] = give
            left = left - give
            wanted = wanted + member.want
          end
          -- (a queue that uses all the room: its drops wait for their turn, and their lane is full where the queue ends, for what the machines
          -- are told, see flow_cause. Once the rounds have settled each wants just its share, so it is the queue as a whole that says so)
          if wanted >= room - 1e-6 then
            for _, member in ipairs(members) do
              notes[#notes + 1] = { kind = "queue", drop = member.id, lane = last_edge }
            end
          end
        end
      end
      if queue_share[id] then
        limit_rate = math.min(limit_rate, queue_share[id])
      end
      local add
      packed[spec.to] = packed[spec.from]
      if machine and machine.spill and packed[spec.from] and not potential then
        -- (a machine that puts down what it makes on a belt a supply keeps packed finds no gap: nothing goes down, and all it made had no room)
        add = {}
        placed[spec.machine][NO_ROOM] = total(offer)
      elseif packed[spec.from] and not potential then
        -- (so does any inserter: it holds what it has, and the machine stops once its output is full. Measured: a biochamber's spoilage put
        -- on the half of a filter splitter that a supply keeps backed up was never put down, and the jelly in it spoiled no more)
        add = {}
      elseif machine and machine.spill and limits_of(spec.to) then
        -- A machine that puts down what it makes wherever there is room (a recycler, see Graph:follow) puts down each item as far as there is room
        -- for that item, not all of them only as far as the tightest: in an upcycling loop the uncommon plates that go back to the recycler have
        -- no room until it takes them, and that held the plates it sends out at nothing too. (What can never be taken away stops it: flow.trap.)
        local limits, capped = limits_of(spec.to), {}
        for item, rate in pairs(offer) do
          local limit = limits[item]
          capped[item] = limit ~= nil and math.max(0, math.min(rate, limit)) or rate
        end
        add = scaled(capped, fraction_through(capped, nil, math.min(room, limit_rate)))
        -- (what found no room on the lane, of what could be taken away: the last drop of the machine says what is left over, see flow.job)
        placed[spec.machine][NO_ROOM] = math.max(0, total(capped) - total(add))
      else
        add = scaled(offer, fraction_through(offer, limits_of(spec.to), math.min(room, limit_rate)))
      end
      if not potential and graph.drop_upstream then
        -- (what came along the lane before this drop, for its share of the machine's products next round: see `fair`)
        graph.drop_upstream[id] = arriving
      end
      if group then
        budget[group] = budget[group] - total(add)
      end
      for item, rate in pairs(add) do
        -- (what could reach a lane: each drop of a machine could be the one that gets what it makes, so one drop does not use it up for the next)
        if not potential then
          pool[spec.machine][item] = pool[spec.machine][item] - rate
        end
        placed[spec.machine][item] = (placed[spec.machine][item] or 0) + rate
      end
      lanes[spec.to] = plus(arriving, add)
      slots[spec.to] = used(spec.from) + total(add) / per_slot
      if total(arriving) <= EPSILON then
        owner[spec.to] = total(add) > EPSILON and spec.machine or nil
      else
        owner[spec.to] = owner[spec.from] == spec.machine and spec.machine or false
      end
    elseif node.kind == "splitter" then
      local arriving = lanes[spec.from] or {}
      local outs = { {}, {} }
      if spec.filter then
        local matching, others = {}, {}
        for item, rate in pairs(arriving) do
          if filter_takes(spec.filter, item) then matching[item] = rate else others[item] = rate end
        end
        local side, other = spec.filter.side, 3 - spec.filter.side
        outs[side] = scaled(matching, fraction_through(matching, limits_of(spec.to[side]), capacity_at(spec.to[side], density(spec.from))))
        if spec.filter.overflow then
          -- (an inserter between belts takes what it can of what its filter lets through; the rest goes on along the belt)
          if potential == "entitle" then
            -- (for what could reach the machines after it, all of it goes on, as a tap's far lane does above: the hand fills to its
            -- capacity in this pass, and the machines further along the belt were entitled to only what was left, which starved them
            -- while the hand put down far less than it could carry)
            others = plus(others, matching)
          else
            others = plus(others, minus(matching, outs[side]))
          end
        end
        outs[other] = scaled(others, fraction_through(others, limits_of(spec.to[other]), capacity_at(spec.to[other], density(spec.from))))
      else
        local s1, s2 = split_fractions(arriving, { limits_of(spec.to[1]), limits_of(spec.to[2]) },
          { capacity_at(spec.to[1], density(spec.from)), capacity_at(spec.to[2], density(spec.from)) }, spec, potential)
        outs = { scaled(arriving, s1), scaled(arriving, s2) }
      end
      if potential == true and actual then
        for side = 1, 2 do
          local mine = actual.lanes[spec.to[side]] or {}
          local other, other_use = actual.lanes[spec.to[3 - side]] or {}, actual.used[spec.to[3 - side]] or {}
          local limited = {}
          for item, rate in pairs(outs[side]) do
            local held = math.min(other[item] or 0, other_use[item] or 0)
            local could = math.max(mine[item] or 0, (arriving[item] or 0) - held)
            if math.min(rate, could) > EPSILON then
              limited[item] = math.min(rate, could)
            end
          end
          outs[side] = limited
        end
      end
      lanes[spec.to[1]], lanes[spec.to[2]] = outs[1], outs[2]
      local before_split = total(arriving)
      for side = 1, 2 do
        slots[spec.to[side]] = before_split > EPSILON and used(spec.from) * total(outs[side]) / before_split or 0
      end
      if not potential and total(arriving) - total(outs[1]) - total(outs[2]) > 1e-6 then
        notes[#notes + 1] = { node = id, kind = "blocked", lost = total(arriving) - total(outs[1]) - total(outs[2]) }
      end
    elseif node.kind == "merge" then
      local main, side = lanes[spec.main] or {}, lanes[spec.side] or {}
      -- (the side lane gets the slots the main lane leaves, filled as its items are stacked: single items side-loaded onto a lane of stacks
      -- find as many gaps as there are slots free, not as many as the stacks would leave room for)
      local main_fraction = fraction_through(main, limits_of(spec.to), capacity_at(spec.to, density(spec.main)))
      local main_through = scaled(main, main_fraction)
      local main_slots = used(spec.main) * main_fraction
      local declared = graph.edges[spec.to]
      local side_per_slot = density(spec.side)
      local room = math.max(0, declared.capacity / (declared.stack or 1) - main_slots) * side_per_slot
      if not potential and totals and totals[spec.to] then
        room = math.min(room, math.max(0, totals[spec.to] - total(main_through)))
      end
      local side_through = scaled(side, fraction_through(side, limits_of(spec.to), room))
      lanes[spec.to] = plus(main_through, side_through)
      slots[spec.to] = main_slots + total(side_through) / side_per_slot
    elseif node.kind == "sink" then
      -- (what arrives is already in the lane)
    end
  end
  -- What could reach a lane is never more than what is put in: sources and what the machines make. (A loop that gives its content back to
  -- itself must not count the same items again and again.)
  if potential then
    local most = {}
    for _, node in pairs(graph.nodes) do
      if node.kind == "source" then
        for item, rate in pairs(node.spec.items or {}) do
          most[item] = (most[item] or 0) + rate
        end
      end
    end
    for id, machine in pairs(graph.machines) do
      for item, count in pairs(machine.outputs) do
        most[item] = (most[item] or 0) + (produced or crafts)[id] * count * machine.bonus
      end
    end
    for _, vector in pairs(lanes) do
      for item, rate in pairs(vector) do
        if rate > (most[item] or 0) then
          vector[item] = most[item] or 0
        end
      end
    end
  end
  SLOTS[lanes] = slots
  return lanes, taken, placed, notes, tap_take
end

-- The machines that are part of a ring: one makes what another takes, and so on round to itself (a recycler that gives back plates to the
-- assembler that made the gears; a loop of quality). By recipe, whether or not the belts join them: a ring counted where there is none only
-- leaves a machine its full speed to start from. { machine id = true }.
local function machine_rings(graph)
  local takers = {}
  for id, m in pairs(graph.machines) do
    for item in pairs(m.inputs or {}) do
      takers[item] = takers[item] or {}
      takers[item][#takers[item] + 1] = id
    end
  end
  local ids = sorted_keys(graph.machines, by_text)
  local index, low, on_stack, stack, counter, ring = {}, {}, {}, {}, 0, {}
  local function connect(v)
    counter = counter + 1
    index[v], low[v] = counter, counter
    stack[#stack + 1] = v
    on_stack[v] = true
    for item in pairs(graph.machines[v].outputs or {}) do
      for _, w in ipairs(takers[item] or {}) do
        if not index[w] then
          connect(w)
          low[v] = math.min(low[v], low[w])
        elseif on_stack[w] then
          low[v] = math.min(low[v], index[w])
        end
      end
    end
    if low[v] == index[v] then
      local members = {}
      repeat
        local w = table.remove(stack)
        on_stack[w] = nil
        members[#members + 1] = w
      until w == v
      -- (a component of one is a ring only when the machine takes what it makes itself; a chest passes on what it is given, which is no ring)
      local self_loop = false
      for item in pairs(graph.machines[v].outputs or {}) do
        if (graph.machines[v].inputs or {})[item] and not graph.machines[v].store then
          self_loop = true
        end
      end
      if #members > 1 or self_loop then
        for _, w in ipairs(members) do
          ring[w] = true
        end
      end
    end
  end
  for _, id in ipairs(ids) do
    if not index[id] then
      connect(id)
    end
  end
  return ring
end

-- Who reads each lane: { lane = { node, ... } }. (Made by each pass that walks the lanes and handed on, not kept with the graph: a cache of them
-- lived on until the garbage collector came, and a long game's ticks went over their budget.)
local function readers_of(graph)
  local readers = {}
  for _, node in pairs(graph.nodes) do
    for _, lane in ipairs((node_edges(node))) do
      readers[lane] = readers[lane] or {}
      readers[lane][#readers[lane] + 1] = node
    end
  end
  return readers
end

-- Which items can reach each lane at all: from the supplies, and from the machines that can still make something (`running`), along every way
-- on (an inserter that takes from a lane lets the rest go on). Whether, not how much: what machines before a machine on a belt take does not
-- count, so it is no bound that sharing can make too low. { lane = { item = true } }.
local function reachable(graph, running, readers)
  local reach, todo = {}, {}
  local function add(lane, item)
    if lane and not (reach[lane] and reach[lane][item]) then
      reach[lane] = reach[lane] or {}
      reach[lane][item] = true
      todo[#todo + 1] = { lane, item }
    end
  end
  readers = readers or readers_of(graph)
  for _, node in pairs(graph.nodes) do
    if node.kind == "source" then
      for item, rate in pairs(node.spec.items or {}) do
        if rate > 0 then
          add(node.spec.out, item)
        end
      end
    elseif node.kind == "drop" and running[node.spec.machine] then
      local machine = graph.machines[node.spec.machine]
      for item in pairs(machine and machine.outputs or {}) do
        if not node.spec.only or node.spec.only[item] then
          add(node.spec.to, item)
        end
      end
    end
  end
  while #todo > 0 do
    local lane, item = table.unpack(table.remove(todo))
    for _, node in ipairs(readers[lane] or {}) do
      local filter = node.kind == "splitter" and node.spec.filter
      if filter and not filter.overflow then
        -- (a filter splitter sends the item it filters to its side only, and every other item to the other side only)
        local side = filter_takes(filter, item) and filter.side or 3 - filter.side
        add(node.spec.to[side], item)
      else
        local _, outs = node_edges(node)
        for _, out in ipairs(outs or {}) do
          add(out, item)
        end
      end
    end
  end
  return reach
end

-- Loops that lock up: a machine that only makes an item puts it onto a belt that goes round with no way off for it (no drain; only machines
-- take it), machines on that belt put the item back (a catalyst: a saw that comes back from the plank makers), and what holds the maker back
-- is the room on that belt. It adds more than the loop loses, so the loop fills; full, the maker takes the gaps the machines that put back
-- need, they keep the item in their output and stop, and so does everything: in the game a saw maker feeding a saw loop jammed it within an
-- hour (tools/flow/loop_validation.py). `crafts`/`why` are a settled state. Gives { id = "output:item" } of the maker and the machines that put back,
-- or nil. (A loop topped up by a supply, or one where the maker runs short of something else, is not counted: only room holds the maker.)
local function loop_locks(graph, crafts, why)
  local readers, drops = readers_of(graph), {}
  for _, node in pairs(graph.nodes) do
    if node.kind == "drop" and node.spec.machine then
      drops[node.spec.machine] = drops[node.spec.machine] or {}
      table.insert(drops[node.spec.machine], node)
    end
  end
  -- (the lanes an item can go on to from a lane, past what takes it; false when it can reach a drain)
  local function round(lane)
    local seen, stack = {}, { lane }
    while #stack > 0 do
      local here = table.remove(stack)
      if here and not seen[here] then
        seen[here] = true
        for _, node in ipairs(readers[here] or {}) do
          if node.kind == "sink" and node.spec.drain ~= false and not node.spec.hand then
            return false
          end
          local _, outs = node_edges(node)
          for _, out in ipairs(outs or {}) do
            stack[#stack + 1] = out
          end
        end
      end
    end
    return seen
  end
  local ids = sorted_keys(graph.machines, by_text)
  local locked
  for _, id in ipairs(ids) do
    local m = graph.machines[id]
    local item = tostring(why[id] or ""):match("^output:(.+)$")
    if item and not m.store and not m.spill and not (m.inputs or {})[item] and (m.outputs or {})[item] then
      for _, drop in ipairs(drops[id] or {}) do
        local lanes = (not drop.spec.only or drop.spec.only[item]) and round(drop.spec.to)
        if lanes then
          local back = {}
          for _, other in ipairs(ids) do
            local o = graph.machines[other]
            if other ~= id and (o.inputs or {})[item] and (o.outputs or {})[item] and (crafts[other] or 0) > 0 then
              for _, d in ipairs(drops[other] or {}) do
                if lanes[d.spec.to] and (not d.spec.only or d.spec.only[item]) then
                  back[#back + 1] = other
                  break
                end
              end
            end
          end
          if #back > 0 then
            locked = locked or {}
            locked[id] = "output:" .. item
            for _, other in ipairs(back) do
              locked[other] = "output:" .. item
            end
          end
        end
      end
    end
  end
  return locked
end

-- The machines that cannot run in the long run, whatever the belts carry: an ingredient that can reach them from no supply and no machine that
-- runs, or products that can reach no way out - a drain or a machine that runs and takes them. A chest that nothing takes from is no way out,
-- nor is the end of a belt: in the long run both are full. Whether, not how much, so that a belt shared with others cannot
-- make it look dead; repeated until no more are found. Machines in a ring (see machine_rings) are left be: what holds a ring is found by the
-- settling. Gives { id = true }, { id = "input:item" or "output:item" }.
local function dead_machines(graph)
  local ring = machine_rings(graph)
  local dead, why = {}, {}
  local readers, taps, drops = readers_of(graph), {}, {}
  for _, node in pairs(graph.nodes) do
    local machine = (node.kind == "tap" or node.kind == "drop") and node.spec.machine
    if machine then
      local list = node.kind == "tap" and taps or drops
      list[machine] = list[machine] or {}
      table.insert(list[machine], node)
    end
  end
  -- (whether an item put on a lane reaches a way out: along every way on, past machines that do not take it)
  local function way_out(lane, item, seen)
    if not lane or seen[lane] then
      return false
    end
    seen[lane] = true
    for _, node in ipairs(readers[lane] or {}) do
      if node.kind == "sink" then
        -- (a drain takes any amount; a dead end fills up like a chest, and an inserter's hand ends nowhere)
        if node.spec.drain ~= false and not node.spec.hand then
          return true
        end
      elseif node.kind == "tap" and graph.machines[node.spec.machine] and (graph.machines[node.spec.machine].inputs or {})[item]
          and not dead[node.spec.machine] and (not node.spec.only or node.spec.only[item]) then
        return true
      else
        local _, outs = node_edges(node)
        for _, out in ipairs(outs or {}) do
          if way_out(out, item, seen) then
            return true
          end
        end
      end
    end
    return false
  end
  local ids = sorted_keys(graph.machines, by_text)
  for _ = 1, #ids + 1 do
    local running = {}
    for _, id in ipairs(ids) do
      running[id] = not dead[id]
    end
    local reach = reachable(graph, running, readers)
    local found = false
    for _, id in ipairs(ids) do
      local m = graph.machines[id]
      if not dead[id] and not ring[id] then
        for item in pairs(m.inputs or {}) do
          if not dead[id] and item ~= "lb-time" then -- (a recycler's time, see runtime/flow/flow_graph.lua: no lane brings it)
            local can = false
            for _, tap in ipairs(taps[id] or {}) do
              -- (a filtered inserter's tap says what it lets through in `only`, as everywhere else a tap is read)
              if reach[tap.spec.from] and reach[tap.spec.from][item] and (not tap.spec.only or tap.spec.only[item]) then
                can = true
              end
            end
            if not can then
              dead[id], why[id], found = true, "input:" .. item, true
            end
          end
        end
        if not dead[id] and not m.spill and not m.store then
          for item in pairs(m.outputs or {}) do
            if not dead[id] then
              local out = false
              for _, drop in ipairs(drops[id] or {}) do
                if (not drop.spec.only or drop.spec.only[item]) and way_out(drop.spec.to, item, {}) then
                  out = true
                end
              end
              if not out then
                dead[id], why[id], found = true, "output:" .. item, true
              end
            end
          end
        elseif not dead[id] and m.store and next(m.outputs or {}) then
          -- (a chest: dead when nothing can take from it, so it fills; what it is given then has no way out. One that gives nothing - a chest
          -- nothing takes from, a provider chest - is a drain: it takes all it is given)
          local out = false
          for item in pairs(m.outputs or {}) do
            for _, drop in ipairs(drops[id] or {}) do
              if (not drop.spec.only or drop.spec.only[item]) and way_out(drop.spec.to, item, {}) then
                out = true
              end
            end
          end
          if not out then
            dead[id], why[id], found = true, "output:" .. (next(m.outputs or {}) or "?"), true
          end
        end
      end
    end
    if not found then
      break
    end
  end
  return dead, why
end
-- (for the tests: the settling finds the same machines stopped in the end, only slower, so this is where a wrong answer shows)
flow.dead_machines = dead_machines

-- (the sweeps after which a machine moves only part of the way, and that part: see finish_machine in solve_one)
local DAMP_AFTER, DAMPING = 3, 0.5
-- (a sweep has settled only when what goes round the loops changes by less than this, items a second, over the sweep)
local LOOP_STILL = 1e-4

local function output_limit(machine, crafts, placed)
  if machine.spill then
    return crafts, nil
  end
  local rate, chosen = crafts, nil
  for item, count in pairs(machine.outputs) do
    local possible = (placed[item] or 0) / (count * machine.bonus)
    if possible < rate * (1 - 1e-9) then
      rate, chosen = possible, item
    elseif chosen and possible <= rate * (1 + 1e-9) and item < chosen then
      rate, chosen = math.min(rate, possible), item
    end
  end
  return math.max(0, rate), chosen and "output:" .. chosen or nil
end

local function copy(vector)
  local result = {}
  for key, value in pairs(vector) do
    result[key] = value
  end
  return result
end

-- How much two sets of lanes differ, item by item (the mix on a lane can keep moving when its total does not).
local function lanes_change(now, before)
  local change = 0
  for id, vector in pairs(now) do
    local other = before and before[id] or {}
    for item, rate in pairs(vector) do
      change = math.max(change, math.abs(rate - (other[item] or 0)))
    end
    for item, rate in pairs(other) do
      change = math.max(change, math.abs(rate - (vector[item] or 0)))
    end
  end
  return change
end

-- The order of a graph and the graph contracted, as solve_one works on them: in two steps (`prepare(graph, options, prepared)` does the next and
-- says whether both are done), so that a large part has them on ticks of their own (see flow.job).
-- (the nodes a step of the preparing goes through: about a millisecond)
local PREPARE_NODES = 400

local function prepare(graph, options, prepared, count)
  count = count or math.huge
  if not prepared.order then
    -- (the order of the parts is worked out on the whole graph and kept for the smaller one, so that contracting changes no answer)
    prepared.orderer = prepared.orderer or ordered_stepper(graph)
    if prepared.orderer.step(count) then
      prepared.order, prepared.feedback = prepared.orderer.order, prepared.orderer.feedback
      prepared.graph, prepared.chains = graph, {}
      prepared.orderer = nil
    end
    return false
  end
  if not prepared.contracted then
    if options and options.compact == false then
      prepared.contracted = true
      return false
    end
    prepared.contractor = prepared.contractor or contract_stepper(graph, prepared.feedback)
    if not prepared.contractor.step(count) then
      return false
    end
    local contracted, chains = prepared.contractor.graph, prepared.contractor.chains
    prepared.contractor, prepared.contracted = nil, true
    prepared.graph, prepared.chains = contracted, chains
    if #chains > 0 then
      local kept = {}
      for _, id in ipairs(prepared.order) do
        if contracted.nodes[id] then
          kept[#kept + 1] = id
        end
      end
      prepared.order = kept
    end
    return false
  end
  -- (which items can reach each lane: the first round wants it, and it held that tick up for milliseconds in a large part)
  prepared.reacher = prepared.reacher or reach_stepper(prepared.graph)
  if prepared.reacher.step(count) then
    prepared.reacher = nil
    return true
  end
  return false
end

-- A round: what the lanes carry when the machines ask for `offered` (and make `produced`), made a pass over the graph at a time, so that a large
-- graph does not hold a tick up for a whole round (up to some twenty passes: one pass of what could be had, then for each attempt the
-- entitlements, what is accepted and the pass itself, and passes that let held taps take more). `round_begin` starts it, `round_advance` does the
-- next pass and says whether it is done; then `lanes`, `taken`, `placed`, `notes`, `tap_take`, `accept` and `last` are its answer, the same as the
-- whole round in one go gave.
local function round_engine(graph, order, feedback, options)
  -- (what the last round was asked, `asked_offered`/`asked_produced`: a turn of a machine often asks for the round the turn before ended on, see
  -- start_round; `loops_moved`: how much what goes round the loops changed in the last round: while it does, a round asked again is made again,
  -- a lap further on; `iterations`: the rounds made, counted by the solving too)
  local E = { loops_moved = 0, iterations = 0 }
  local meter = options and options.meter
  local pass_cost = math.max(#graph.order, 1) * (options and options.weight or 1)
  function E.charge()
    if meter then
      meter.total = meter.total + pass_cost
    end
  end
  function E.round_begin(offered, produced)
    E.R = { offered = offered, produced = produced, stage = "pot", attempt = 0, polishes = 0 }
  end
  local function finish_round()
    E.change = lanes_change(E.lanes, E.last and E.last.lanes)
    E.loops_moved = 0
    for edge in pairs(feedback) do
      E.loops_moved = math.max(E.loops_moved, lanes_change({ x = E.lanes[edge] or {} }, { x = E.last and E.last.lanes and E.last.lanes[edge] or {} }))
    end
    E.last = { lanes = E.lanes, accept = E.accept, tap_take = E.tap_take, pot = E.R.pot, totals = E.R.totals }
    E.asked_offered, E.asked_produced = copy(E.R.offered), E.R.produced and copy(E.R.produced) or nil
    E.R = nil
    return true
  end
  function E.round_advance()
    local offered, produced = E.R.offered, E.R.produced
    E.charge()
    if E.R.stage == "pot" then
      E.R.pot = forward(graph, order, offered, {}, "entitle", feedback, E.last and E.last.lanes, nil, nil, produced)
      E.R.stage = "entitle"
      return false
    elseif E.R.stage == "entitle" then
      E.R.attempt = E.R.attempt + 1
      E.R.ent = entitlements(graph, order, offered, E.R.pot, E.R.caps)
      E.R.last_ent = E.R.ent
      E.R.stage = "accept"
      return false
    elseif E.R.stage == "accept" then
      E.accept, E.R.totals = accepts(graph, order, offered, feedback, E.last, E.R.ent)
      E.R.stage = "forward"
      return false
    elseif E.R.stage == "forward" then
      E.lanes, E.taken, E.placed, E.notes, E.tap_take = forward(graph, order, offered, E.accept, false, feedback, E.last and E.last.lanes, E.R.ent, E.R.totals, produced)
      if E.R.attempt == MAX_ATTEMPTS then
        return finish_round()
      end
      -- Taps that are asked for more than they can get (several of them draw on what one machine makes, or on one lane) leave the rest to the
      -- others: the round is made again with those taps held to what they got.
      local again = false
      for tap_id, wanted in pairs(E.R.ent) do
        local got = E.tap_take[tap_id] or {}
        for item, value in pairs(wanted) do
          if value > EPSILON and (got[item] or 0) < value - 1e-6 then
            E.R.caps = E.R.caps or {}
            E.R.caps[tap_id] = E.R.caps[tap_id] or {}
            if E.R.caps[tap_id][item] == nil or (got[item] or 0) < E.R.caps[tap_id][item] - 1e-6 then
              E.R.caps[tap_id][item] = got[item] or 0
              again = true
            end
          end
        end
      end
      if again then
        E.iterations = E.iterations + 1
        E.R.stage = "entitle"
        return false
      end
      E.R.polishes = E.R.polishes + 1
      if E.R.caps and E.R.polishes <= MAX_POLISHES then
        E.R.stage = "open"
        return false
      end
      return finish_round()
    elseif E.R.stage == "open" then
      -- A tap held to what it got once may have been held too hard (the lane it took from was drained by taps that were then held back
      -- themselves): where its machine still wants an item and the lane still has some after the tap, it is allowed to take that (the
      -- inserters upstream first, as the belt meets them), and the round is made again.
      local caps = E.R.caps
      local raised = false
      -- (what is left on the lanes after every tap, not cut down to what the taps after them are asked for)
      local open = forward(graph, order, offered, {}, false, feedback, E.last and E.last.lanes, E.R.last_ent, nil, produced)
      -- (an inserter that moves all it can has nothing to be allowed more of)
      local moved_by = {}
      for tap_id, took in pairs(E.tap_take) do
        local group = graph.nodes[tap_id].spec.group
        if group then
          for _, amount in pairs(took) do
            moved_by[group] = (moved_by[group] or 0) + amount
          end
        end
      end
      local unmet = {}
      for machine_id, m in pairs(graph.machines) do
        unmet[machine_id] = {}
        for item, count in pairs(m.inputs) do
          unmet[machine_id][item] = math.max(0, offered[machine_id] * count - ((E.taken[machine_id] or {})[item] or 0))
        end
      end
      for _, node_id in ipairs(order) do
        local node = graph.nodes[node_id]
        if node.kind == "tap" and caps[node_id] and (not node.spec.group or (moved_by[node.spec.group] or 0) < (node.spec.rate or INF) - 1e-6) then
          local after = open[node.spec.to] or {}
          for item, cap in pairs(caps[node_id]) do
            local more = (after[item] or 0) > 1e-6 and (unmet[node.spec.machine][item] or 0) or 0
            if more > 1e-6 then
              caps[node_id][item] = cap + more
              unmet[node.spec.machine][item] = unmet[node.spec.machine][item] - more
              raised = true
            end
          end
        end
      end
      if not raised then
        return finish_round()
      end
      E.iterations = E.iterations + 1
      E.R.stage = "entitle"
      return false
    end
  end
  return E
end

-- The machines are settled one after the other in the order the items meet them, each offered all it can do while the others keep what they
-- have (at first: all they can do): what it then gets and can place is what it does. A machine upstream takes what it needs before one
-- downstream, as the belt does; going round again settles what a machine downstream changed for the ones before it (what it uses, what it
-- leaves room for) until nothing moves.
local function sweep_order(graph, order, feedback)
  local position = {}
  for index, id in ipairs(order) do
    local node = graph.nodes[id]
    local machine = node.spec.machine
    if machine and position[machine] == nil then
      position[machine] = index
    end
  end
  local sequence = {}
  for id in pairs(graph.machines) do
    sequence[#sequence + 1] = id
  end
  table.sort(sequence, function(x, y)
    local px, py = position[x] or math.huge, position[y] or math.huge
    if px ~= py then
      return px < py
    end
    return x < y
  end)
  local node_count = 0
  for _ in pairs(graph.nodes) do
    node_count = node_count + 1
  end
  -- Whether one sweep in the order of the machines settles them: a row of machines on belts (a stack of furnaces), where what a machine gets
  -- depends only on the machines before it on its belts. So: no loop, no splitter (what it sends one way depends on what is taken further on the
  -- other), no machine fed by another over a lane that ends in a dead end (what that one can place then depends on what is taken of it), and every machine that takes from or puts on a lane
  -- before one of this machine's inserters comes before it in the order of the sweep. Then the sweep back that would confirm the first finds what it
  -- found (unless a machine is short of room for what it makes: see "sweep_end").
  local one_sweep = not next(feedback)
  local preds_of, taps_of = {}, {} -- (for the batched sweep: the machines before each one on its belts, and its inserters that take)
  if one_sweep then
    local writer, reader = {}, {}
    for node_id, node in pairs(graph.nodes) do
      if node.kind == "splitter" then
        one_sweep = false
      end
      local ins, outs = node_edges(node)
      for _, edge in ipairs(outs) do
        writer[edge] = node_id
      end
      for _, edge in ipairs(ins) do
        reader[edge] = node_id
      end
    end
    -- (whether a lane leads to a dead end: what is put on it then waits for what is taken further on)
    local dead = {}
    local function to_dead_end(edge)
      if dead[edge] == nil then
        dead[edge] = false
        local node = graph.nodes[reader[edge]]
        local result = false
        if node then
          if node.kind == "sink" then
            result = node.spec.drain == false
          else
            local _, outs = node_edges(node)
            for _, out in ipairs(outs) do
              result = result or to_dead_end(out)
            end
          end
        end
        dead[edge] = result
      end
      return dead[edge]
    end
    local rank = {}
    for index, machine_id in ipairs(sequence) do
      rank[machine_id] = index
    end
    -- (the machines that take from or put on the lanes before an edge, and whether one of them puts on a lane that waits at a dead end)
    local before, dropped = {}, {}
    local function upstream(edge)
      if before[edge] then
        return before[edge], dropped[edge]
      end
      local set, drop = {}, false
      before[edge], dropped[edge] = set, drop
      local node_id = writer[edge]
      local node = node_id and graph.nodes[node_id]
      if node then
        local ins = node_edges(node)
        for _, input in ipairs(ins) do
          local above, put = upstream(input)
          for machine_id in pairs(above) do
            set[machine_id] = true
          end
          drop = drop or put
        end
        if node.spec.machine then
          set[node.spec.machine] = true
          drop = drop or (node.kind == "drop" and to_dead_end(node.spec.to))
        end
      end
      dropped[edge] = drop
      return set, drop
    end
    local after = {} -- machine -> the machines whose lanes come after it
    local needs = {} -- machine -> how many machines come before it
    for _, machine_id in ipairs(sequence) do
      after[machine_id], needs[machine_id] = {}, 0
    end
    for _, node_id in ipairs(order) do
      local node = graph.nodes[node_id]
      local own = node.spec.machine
      if own and after[own] and (node.kind == "tap" or node.kind == "drop") then
        local above, put = upstream(node.spec.from)
        if put and node.kind == "tap" then
          one_sweep = false
          break
        end
        for machine_id in pairs(above) do
          if machine_id ~= own and after[machine_id] and not after[machine_id][own] then
            after[machine_id][own] = true
            needs[own] = needs[own] + 1
            preds_of[own] = preds_of[own] or {}
            preds_of[own][#preds_of[own] + 1] = machine_id
          end
        end
        if node.kind == "tap" then
          taps_of[own] = taps_of[own] or {}
          taps_of[own][#taps_of[own] + 1] = node_id
        end
      end
    end
    -- (the machines in the order their belts give them, the order of the sweep where it leaves a choice; none when they go round in a circle)
    if one_sweep then
      local ready, placed_in_order = {}, {}
      for _, machine_id in ipairs(sequence) do
        if needs[machine_id] == 0 then
          ready[#ready + 1] = machine_id
        end
      end
      while #ready > 0 do
        table.sort(ready, function(x, y) return rank[x] > rank[y] end)
        local machine_id = table.remove(ready)
        placed_in_order[#placed_in_order + 1] = machine_id
        for next_id in pairs(after[machine_id]) do
          needs[next_id] = needs[next_id] - 1
          if needs[next_id] == 0 then
            ready[#ready + 1] = next_id
          end
        end
      end
      if #placed_in_order == #sequence then
        sequence = placed_in_order
      else
        one_sweep = false
      end
    end
  end
  return position, sequence, node_count, one_sweep, preds_of, taps_of
end

-- The answer of solve_one put together a few hundred lanes and nodes a step (in one go it held a tick up for milliseconds in a large part): the
-- figures of each lane, the lanes inside the contracted chains, what went astray, and each machine. `a`: the solved graph and its rounds (graph,
-- E, up_to, chains, original, crafts, why, settled). `step(count)` -> done, how much it went through; `result` is the answer being filled in.
local function result_assembler(a)
  local graph, E, up_to, chains, original, crafts, why = a.graph, a.E, a.up_to, a.chains, a.original, a.crafts, a.why
  if not a.settled then
    E.notes[#E.notes + 1] = { kind = "unsettled" }
  end
  local result = { lanes = {}, machines = {}, notes = E.notes, iterations = E.iterations, lost = {} }
  local stage, key, index = "lanes", nil, 1
  -- (a lane's capacity in items as what it carries is stacked: its slots at the items a slot it carries; the declared one when it is empty)
  local counted = SLOTS[E.lanes] or {}
  local function capacity_carrying(edge, items, count)
    if edge.stack and items > EPSILON and count and count > EPSILON then
      return edge.capacity / edge.stack * (items / count)
    end
    return edge.capacity
  end
  local self = { result = result }
  function self.step(count)
    local went = 0
    while went < count do
      if stage == "lanes" then
        local id, edge = next(graph.edges, key)
        if id == nil then
          stage, index = "chains", 1
        else
          key = id
          local arriving = E.lanes[id] or {}
          local possible = up_to[id] or {}
          -- (and how much more the nodes after it could take away, as the last round found it: none left is a lane backed up, the ledger the
          -- causes are read from, see core/flow_cause.lua)
          local most = E.last and E.last.totals and E.last.totals[id]
          result.lanes[id] = { flow = arriving, total = total(arriving), up_to = possible, up_to_total = total(possible),
            capacity = capacity_carrying(edge, total(arriving), counted[id]), slots = counted[id],
            room = most and math.max(0, most - total(arriving)) or nil }
          went = went + 1
        end
      elseif stage == "chains" then
        -- The lanes inside a contracted chain carry what the chain carries; what could reach them is found by going along the chain.
        local chain = chains[index]
        if chain == nil then
          stage, key = "nodes", nil
        else
          index = index + 1
          local last = result.lanes[chain.edges[#chain.edges]]
          local possible = result.lanes[chain.from] and result.lanes[chain.from].up_to or {}
          for position = 1, #chain.edges - 1 do
            local edge = original.edges[chain.edges[position]] or { capacity = original.default_capacity }
            possible = scaled(possible, fraction_through(possible, nil, edge.capacity))
            local capacity = capacity_carrying(edge, last.total, last.slots)
            result.lanes[chain.edges[position]] = { flow = last.flow, total = last.total, up_to = possible, up_to_total = total(possible),
              capacity = capacity, slots = last.slots, room = last.room and math.min(last.room, math.max(0, capacity - last.total)) or nil }
          end
          -- (and the last lane's capacity is its own)
          local own = original.edges[chain.edges[#chain.edges]]
          last.capacity = own and capacity_carrying(own, last.total, last.slots) or last.capacity
          went = went + #chain.edges
        end
      elseif stage == "nodes" then
        -- Where items went in and did not come out, or reached a dead end that cannot hold them, or where a machine took or placed other than
        -- its crafts say: signs that the answer is only roughly right.
        local id, node = next(graph.nodes, key)
        if id == nil then
          stage, key = "machines", nil
        else
          key = id
          if node.kind == "pass" or node.kind == "join" or node.kind == "merge" or node.kind == "splitter" then
            local ins, outs = node_edges(node)
            local into, out = 0, 0
            for _, edge in ipairs(ins) do into = into + (result.lanes[edge] and result.lanes[edge].total or 0) end
            for _, edge in ipairs(outs) do out = out + (result.lanes[edge] and result.lanes[edge].total or 0) end
            if into - out > 1e-6 then
              result.lost[#result.lost + 1] = { node = id, kind = node.kind, where = node.spec.where, into = into, out = out }
            end
          elseif node.kind == "sink" and node.spec.drain == false then
            local arrived = result.lanes[node.spec.from] and result.lanes[node.spec.from].total or 0
            if arrived > 1e-6 then
              result.lost[#result.lost + 1] = { node = id, kind = "dead end", where = node.spec.where, into = arrived, out = 0 }
            end
          end
          went = went + 1
        end
      else
        local id, machine = next(graph.machines, key)
        if id == nil then
          return true, went
        end
        key = id
        local by_input = input_limit(machine, crafts[id], E.taken[id] or {})
        local by_room = output_limit(machine, crafts[id], E.placed[id] or {})
        local tolerance = 1e-5 * math.max(1, machine.max)
        if by_input < crafts[id] - tolerance or by_room < crafts[id] - tolerance then
          result.lost[#result.lost + 1] = { node = id, kind = "machine", into = crafts[id], out = math.min(by_input, by_room) }
        end
        local reason = "speed"
        if crafts[id] < machine.max - 1e-6 * math.max(1, machine.max) then
          reason = why[id] or "speed"
        end
        if machine.locked or machine.held then
          reason = "output:" .. (machine.locked or machine.held)
        end
        result.machines[id] = { crafts = crafts[id], max = machine.base_max or machine.max, limited_by = reason, locked = machine.locked,
          no_room = machine.spill and (E.placed[id] or {})[NO_ROOM] or nil, taken = E.taken[id], placed = E.placed[id] }
        went = went + 2
      end
    end
    return false, went
  end
  return self
end

-- Solves the graph. Returns { lanes = { id = { flow, total, up_to, up_to_total, capacity } }, machines = { id = { crafts, max, limited_by } },
-- notes = {...}, lost = {...}, iterations = n }.
--
-- A machine's crafts start at the most it can do. Each round it is offered a little more than it does (so it can find out whether more is
-- there), and what it really got and could place sets where it goes next (half way, so that machines competing for the same belt settle). That
-- goes up as well as down, so a machine that was starved only by another's early plans recovers. At the end the lanes are worked out at the
-- crafts themselves, and every machine's balance (what it took and what it put out against its crafts) is checked.
local function solve_one(graph, options, prepared)
  for id, node in pairs(graph.nodes) do
    if (node.kind == "tap" or node.kind == "drop") and not graph.machines[node.spec.machine] then
      error("node " .. id .. " refers to machine " .. tostring(node.spec.machine) .. ", which is not declared")
    end
  end
  local original = graph
  if not prepared then
    prepared = {}
    while not prepare(graph, options, prepared) do
    end
  end
  local order, feedback, chains = prepared.order, prepared.feedback, prepared.chains
  graph = prepared.graph
  -- (the rounds: what the lanes carry for what the machines are offered, see round_engine; `E.lanes`, `E.taken` ... are the last one's answer)
  local E = round_engine(graph, order, feedback, options)
  -- (what reached each drop along its lane in the last round, see `fair` in the rounds)
  graph.drop_upstream = {}
  local crafts, why = {}, {}
  for id, machine in pairs(graph.machines) do
    crafts[id] = machine.max
  end
  -- A loop starts from what it would carry if nothing held it back, not from empty: a machine that reads a lane before anything has been put on it
  -- must not conclude that there is nothing to read. (Seeded a pass a step, in the phase "seed": up to a hundred passes in one go held a tick up.)
  local seed, seeds = nil, 0
  -- `offered` is what each machine asks for (its ingredients); `produced` what it makes (the same unless given).
  -- (work is counted in units, about one node handled once: a pass over the graph costs as many as it has nodes)
  local meter = options and options.meter
  -- (the order of the sweeps and what each machine's turn looks at, see sweep_order)
  local position, sequence, node_count, one_sweep, preds_of, taps_of = sweep_order(graph, order, feedback)
  -- (a budget of work, in nodes handled: a round costs about as much as the graph is big; once it is used up the answer so far is given)
  local sweeps, budget = 0, (options and options.work and options.work / math.max(node_count, 1)) or 3000
  -- (and a ceiling on the work itself, in units: a round of a graph with loops in it takes many passes, and the polishing gives each machine that
  -- is short a round of its own. A scrap recycler of five qualities, some sixty machines on one looped belt, went on for millions of units, in the
  -- game minutes of a third of every tick. Past the ceiling the answer so far is finished off and is unsettled.)
  local units_start, units_cap = meter and meter.total or 0, (options and options.work or 100000) * UNITS_PER_WORK
  local over, cut_short = false, false
  local moved = 0

  local grouped = {} -- machines fed by an inserter that reaches into more than one lane
  for _, node in pairs(graph.nodes) do
    if node.kind == "tap" and node.spec.group then
      grouped[node.spec.machine] = true
    end
  end
  local potential_crafts = {}
  -- The solving is a machine that goes one step at a time (a step is a round or two), so that a caller can do it a few milliseconds at a time:
  -- `step()` does the next step and says whether it is the last. All it remembers is in these variables and in `phase`; there is no coroutine to
  -- keep (the game has none), and the same steps in the same order always follow, so a machine brought to the same step number from the same
  -- graph is in the same state.
  local start = {}
  local dead, dead_why -- (the machines that cannot run in the long run, and why, see dead_machines)
  -- (what the loops carry where they are cut open, as the last round left it; and as it was when a sweep began)
  local loop_start, loop_before
  local function loop_lanes()
    local at = {}
    for edge in pairs(feedback) do
      at[edge] = E.last and E.last.lanes and E.last.lanes[edge] or {}
    end
    return at
  end
  local fixed = options and options.fixed
  local phase = next(feedback) and "seed" or "begin"
  local after_settle
  local settled
  local first, first_why, bad_first, sum_first, first_settled
  -- (the settling of the crafts: which sweep, which machine, and where in the machine's turn)
  local count, number, id, machine, offer, wanted, value, reason, first_reason, tries, low, high, bisecting
  local bisect_input, settled_again

  local final, batch_tries, turn_pending = {}, {}, false -- (see batch_after)
  local function finish_machine()
    -- (after a few sweeps that did not settle, each machine moves only part of the way to what its turn found: machines that take turns -
    -- gear makers that take all the iron, belt makers that then get none, the gears that back up, the iron that then reaches the belt
    -- makers - swing from sweep to sweep as they do in the game, and the sweeps stopped wherever the swing was; moved by half, the swing dies
    -- down to its middle, the long-run average)
    if count > DAMP_AFTER and not one_sweep then
      value = crafts[id] + DAMPING * (value - crafts[id])
    end
    moved = math.max(moved, math.abs(value - crafts[id]) / math.max(machine.max, 1e-12))
    crafts[id] = value
    why[id] = first_reason
    final[id] = true
    number = number + 1
    phase = "machine"
  end

  -- The batched sweep of a part that one sweep settles (see one_sweep): instead of a turn of each machine, a round at what every machine is
  -- offered settles every machine whose machines before it are settled and that gets what it is offered and could not get more (it runs at full
  -- speed, or an ingredient it takes is all taken where its inserters reach, or its inserters move all they can). The others are offered what they
  -- got, or everything again when they got all they asked; the first one not settled after a few rounds gets a turn of its own, as in the sweep.
  -- A stack of furnaces: the ones at full speed, then the one at the frontier, then the starved ones are settled in a few rounds, not one each.
  local BATCH_TRIES = 3
  -- (whether a machine could get no more of `item` than it took in the last round: none of it gets past its inserters, or they move all they can)
  local function used_up(machine_id, item)
    local moved_by = {}
    for _, tap_id in ipairs(taps_of[machine_id] or {}) do
      local group = graph.nodes[tap_id].spec.group
      if group then
        for _, amount in pairs(E.tap_take[tap_id] or {}) do
          moved_by[group] = (moved_by[group] or 0) + amount
        end
      end
    end
    for _, tap_id in ipairs(taps_of[machine_id] or {}) do
      local spec = graph.nodes[tap_id].spec
      -- (an inserter whose filter does not let the item through has no say in whether it is used up)
      if not spec.only or spec.only[item] then
        local took = 0
        for _, amount in pairs(E.tap_take[tap_id] or {}) do
          took = took + amount
        end
        local saturated = (spec.group and (moved_by[spec.group] or 0) or took) >= (spec.rate or INF) * (1 - 1e-6)
        -- (what could reach the lane after it, not what does: a belt that ends in a dead end carries only what is taken from it)
        local left = ((E.last and E.last.pot or E.lanes)[spec.to] or {})[item] or 0
        if not saturated and left > 1e-9 then
          return false
        end
      end
    end
    return true
  end
  local function batch_after()
    local hand = nil
    for index = number, #sequence do
      local machine_id = sequence[index]
      if not final[machine_id] then
        local m = graph.machines[machine_id]
        local o = crafts[machine_id]
        local ready = true
        for _, before in ipairs(preds_of[machine_id] or {}) do
          ready = ready and final[before] == true
        end
        local by_input, input_reason = input_limit(m, o, E.taken[machine_id] or {})
        local by_room = output_limit(m, o, E.placed[machine_id] or {})
        if ready and by_room < o * (1 - 1e-9) then
          -- (short of room: a turn of its own, as the sweep gives it)
          if index == number then hand = index end
          break
        end
        if by_input >= o * (1 - 1e-9) then
          if ready then
            local scarce = nil
            if o < m.max * (1 - 1e-9) then
              -- (the first by name of the items used up: the same in any order)
              for item in pairs(m.inputs) do
                if (not scarce or item < scarce) and used_up(machine_id, item) then
                  scarce = item
                end
              end
            end
            if o >= m.max * (1 - 1e-9) or scarce then
              final[machine_id] = true
              why[machine_id] = scarce and ("input:" .. scarce) or input_reason
            else
              crafts[machine_id] = m.max
              batch_tries[machine_id] = (batch_tries[machine_id] or 0) + 1
            end
          end
        else
          crafts[machine_id] = by_input
          if ready then
            batch_tries[machine_id] = (batch_tries[machine_id] or 0) + 1
          end
        end
        if ready and not final[machine_id] and (batch_tries[machine_id] or 0) > BATCH_TRIES and index == number then
          hand = index
          break
        end
      end
      if final[machine_id] and index == number then
        number = number + 1
      end
    end
    if hand then
      number, turn_pending = hand, true
    end
    phase = "machine"
  end

  -- How well the crafts hold together (every machine takes and places what its crafts say) and how much they add up to.
  -- (after a round at the crafts themselves: see the phases that ask for it)
  local function quality()
    local inconsistent = 0
    local sum = 0
    for machine_id, m in pairs(graph.machines) do
      local tolerance = 1e-5 * math.max(1, m.max)
      if input_limit(m, crafts[machine_id], E.taken[machine_id] or {}) < crafts[machine_id] - tolerance or output_limit(m, crafts[machine_id], E.placed[machine_id] or {}) < crafts[machine_id] - tolerance then
        inconsistent = inconsistent + 1
      end
      sum = sum + crafts[machine_id] / math.max(m.max, 1e-12)
    end
    return inconsistent, sum
  end

  -- A machine that cannot take what its crafts say, or place what it makes, is brought down to what it can (the hopeful offers of the sweeps
  -- above can leave one there), one at a time, each seen again after the one before has been lowered, until the crafts hold together.
  local function limit_of(machine_id)
    local m = graph.machines[machine_id]
    local by_input, input_reason = input_limit(m, crafts[machine_id], E.taken[machine_id] or {})
    local by_room, room_reason = output_limit(m, crafts[machine_id], E.placed[machine_id] or {})
    if by_room < by_input then
      return by_room, room_reason
    end
    return by_input, input_reason
  end

  local polishing, finals = 0, 0
  local lock_checked = false -- (see loop_locks)
  local flagged, flag_index
  -- A phase that needs a round starts it and names the phase that goes on with its answer: the phase "round" then does a pass a step until it is
  -- done. (What a phase does before its round is done once, and what it does with the answer once, as when the round was done in one go.)
  local after_round
  -- The turns of the machines ask for a round that was just made: a machine offered all it can do, with the one before it at what it settled on,
  -- is the round that one's turn ended with (in a row of furnaces, every other round). Its answer is the same, so it is taken as it is. (Not in the
  -- rounds that repeat until the lanes hold still, which go on from the round before.)
  local REUSED = { sweep_after = true, offer_taken = true, offer_placed = true, bisect_taken = true, bisect_placed = true }
  local function same_vector(a, b)
    if (a == nil) ~= (b == nil) then
      return false
    end
    if a == nil then
      return true
    end
    for key, value in pairs(a) do
      if b[key] ~= value then
        return false
      end
    end
    for key in pairs(b) do
      if a[key] == nil then
        return false
      end
    end
    return true
  end
  local function start_round(offered, produced, next_phase)
    after_round = next_phase
    if REUSED[next_phase] and E.asked_offered and E.loops_moved < LOOP_STILL and same_vector(offered, E.asked_offered)
      and same_vector(produced, E.asked_produced) then
      phase = next_phase
      return
    end
    E.round_begin(offered, produced)
    phase = "round"
  end
  -- The phases of the solving, one function each (see `phase`): each does its part and sets the next; true when all is done.
  local phases = {}
  phases.round = function()
    if E.round_advance() then
      phase = after_round
    end
    return false
  end
  phases.seed = function()
    E.charge()
    seeds = seeds + 1
    if not seed then
      seed = forward(graph, order, crafts, {}, true, feedback, nil)
    else
      local again = forward(graph, order, crafts, {}, true, feedback, seed)
      local shift = lanes_change(again, seed)
      seed = again
      if shift < 1e-7 or seeds > 100 then
        E.last = { lanes = seed, tap_take = {} }
        phase = "begin"
      end
    end
    return false
  end
  phases.begin = function()
    if options and options.quick then
      -- A quick estimate (options.quick, see lab/flow.lua: shown while the real figures are worked out): every machine offered all it can do at
      -- once, each then set to what that round says it could do, and one round at those crafts. Two rounds instead of hundreds; rough.
      local all = {}
      for machine_id, m in pairs(graph.machines) do
        all[machine_id] = m.max
      end
      E.iterations = E.iterations + 1
      start_round(all, nil, "quick_after")
      return false
    end
    if fixed then
      -- (for checking a state somebody else found, such as one measured in the game: no settling, only the balance of each machine)
      for machine_id in pairs(graph.machines) do crafts[machine_id] = fixed[machine_id] or 0 end
      settled = true
      phase = "after_first"
    else
      after_settle = "after_first"
      phase = "bound_init"
    end
  end
  phases.bound_init = function()
    -- The machines that cannot run in the long run at all (see dead_machines): they start at nothing and are not settled turn after turn. A
    -- chain of machines that feed each other through chests whose end products have nowhere to go stops all along it; settling one machine at
    -- a time took thousands of rounds to slide there and showed the figures of wherever it was stopped.
    dead, dead_why = dead_machines(graph)
    for machine_id in pairs(dead) do
      start[machine_id] = 0
    end
    -- (for tools: the settling started from given crafts, see tools/flow/settle_cases.py)
    for machine_id, v in pairs(options and options.start or {}) do
      if graph.machines[machine_id] then
        start[machine_id] = v
      end
    end
    phase = "settle"
  end
  phases.settle = function()
    -- Settles the crafts from `start` by going through the machines one after the other until nothing moves.
    for machine_id, m in pairs(graph.machines) do
      crafts[machine_id] = start[machine_id] or m.max
    end
    count = 0
    final, batch_tries = {}, {}
    phase = "sweep"
  end
  phases.sweep = function()
    count = count + 1
    sweeps = sweeps + 1
    moved = 0
    loop_before, loop_start = loop_start, loop_lanes()
    -- What each machine could do if everything were offered at once (a guide to what the consumers of a machine could take).
    local all = {}
    for machine_id, m in pairs(graph.machines) do
      all[machine_id] = m.max
    end
    E.iterations = E.iterations + 1
    budget = budget - 1
    start_round(all, nil, "sweep_after")
  end
  phases.sweep_after = function()
    local everything = true
    for machine_id, m in pairs(graph.machines) do
      potential_crafts[machine_id] = math.min((input_limit(m, m.max, E.taken[machine_id] or {})), (output_limit(m, m.max, E.placed[machine_id] or {})))
      everything = everything and crafts[machine_id] >= m.max * (1 - 1e-9) and potential_crafts[machine_id] >= m.max * (1 - 1e-9)
    end
    number = 1
    phase = "machine"
    if everything then
      -- (every machine runs at full speed and gets all it needs and room for all it makes with every other one at full speed too: a turn of
      -- each would offer it just that and find it so, sweep after sweep. A row of machines on a belt that carries enough, in one round.)
      moved, count = 0, math.max(count, 2)
      phase = "sweep_end"
    end
  end
  phases.batch_after = function()
    batch_after()
  end
  phases.machine = function()
    if one_sweep and count == 1 and not turn_pending and budget > 0 then
      while number <= #sequence and final[sequence[number]] do
        number = number + 1
      end
      if number > #sequence then
        phase = "sweep_end"
        return false
      end
      E.iterations = E.iterations + 1
      budget = budget - 1
      start_round(copy(crafts), nil, "batch_after")
      return false
    end
    turn_pending = false
    -- (one sweep forward through the order, the next backward, so that what a machine downstream changes reaches the ones before it quickly)
    if number > #sequence or budget <= 0 then
      phase = "sweep_end"
      return false
    end
    id = sequence[count % 2 == 1 and number or (#sequence + 1 - number)]
    machine = graph.machines[id]
    if dead and dead[id] then
      -- (it cannot run in the long run, see dead_machines: no turn to find that out again, sweep after sweep)
      value, first_reason = 0, dead_why[id]
      finish_machine()
      return false
    end
    offer, wanted = {}, {}
    for other, v in pairs(crafts) do
      offer[other] = v
      -- what the others could take of what this one makes: what they do, or more if they would with plentiful inputs
      wanted[other] = math.max(v, potential_crafts[other] or 0)
    end
    offer[id], wanted[id] = machine.max, machine.max
    value, reason, first_reason = nil, nil, nil
    tries = 0
    phase = "offer"
  end
  phases.offer = function()
    -- Offered all it can do, then what it got: machines that share one inserter's rate or one belt's room only claim a share of it, so
    -- the result is offered again until it is something the machine really gets.
    tries = tries + 1
    E.iterations = E.iterations + 2
    budget = budget - 2
    start_round(offer, nil, "offer_taken")
  end
  phases.offer_taken = function()
    local by_input, input_reason = input_limit(machine, offer[id], E.taken[id] or {})
    value, reason = by_input, input_reason
    wanted[id] = offer[id]
    -- (when the machine could already place all it makes, the round with the others wanting more cannot give it less room: it is not made, and
    -- what it would have said is what this round says. A third of the work of the solving, the same answers.)
    if output_limit(machine, offer[id], E.placed[id] or {}) >= offer[id] * (1 - 1e-9) then
      phase = "offer_placed"
      return false
    end
    start_round(wanted, offer, "offer_placed")
  end
  phases.offer_placed = function()
    local by_room, room_reason = output_limit(machine, offer[id], E.placed[id] or {})
    if by_room < value then
      value, reason = by_room, room_reason
    end
    first_reason = first_reason or reason
    if value >= offer[id] * (1 - 1e-9) or budget <= 0 or tries >= 5 then
      phase = "bisect_begin"
    else
      offer[id] = value
      phase = "offer"
    end
  end
  phases.bisect_begin = function()
    -- An inserter's rate shared over several lanes, with some of the items short on their lane, gives less when offered all the machine can
    -- do than the machine really gets at the lower rate it then settles at; so what is feasible is looked for between the two.
    if grouped[id] and value < machine.max * (1 - 1e-6) and budget > 0 and tostring(first_reason):sub(1, 5) == "input" then
      low, high = value, machine.max
      bisecting = 0
      phase = "bisect"
    else
      finish_machine()
    end
  end
  phases.bisect = function()
    bisecting = bisecting + 1
    -- (the first try is just above what it got: when even that is more than it can have, as when what it waits for is short everywhere, the
    -- search ends there instead of halving nine times to find the same; a fiftieth of the way is all it can miss by)
    local middle = bisecting == 1 and (low + (high - low) * 0.02) or (low + high) / 2
    E.iterations = E.iterations + 2
    budget = budget - 2
    offer[id], wanted[id] = middle, middle
    start_round(offer, nil, "bisect_taken")
  end
  phases.bisect_taken = function()
    bisect_input = input_limit(machine, offer[id], E.taken[id] or {})
    -- (the same: room for all it makes already, the second round is not made)
    if output_limit(machine, offer[id], E.placed[id] or {}) >= offer[id] * (1 - 1e-6) then
      phase = "bisect_placed"
      return false
    end
    start_round(wanted, offer, "bisect_placed")
  end
  phases.bisect_placed = function()
    local middle = offer[id]
    local by_room = output_limit(machine, middle, E.placed[id] or {})
    local feasible = math.min(bisect_input, by_room) >= middle * (1 - 1e-6)
    if feasible then
      low = middle
    else
      high = middle
    end
    if bisecting >= 9 or (bisecting == 1 and not feasible) then
      value = low
      finish_machine()
    else
      phase = "bisect"
    end
  end
  phases.quick_after = function()
    for machine_id, m in pairs(graph.machines) do
      local by_input, input_reason = input_limit(m, m.max, E.taken[machine_id] or {})
      local by_room, room_reason = output_limit(m, m.max, E.placed[machine_id] or {})
      crafts[machine_id] = math.min(by_input, by_room)
      why[machine_id] = by_room < by_input and room_reason or input_reason
    end
    E.iterations = E.iterations + 1
    start_round(crafts, nil, "quick_done")
  end
  phases.quick_done = function()
    return true
  end
  phases.sweep_end = function()
    local short_of_room = false
    if one_sweep and count == 1 then
      for _, machine_id in ipairs(sequence) do
        short_of_room = short_of_room or tostring(why[machine_id]):sub(1, 6) == "output"
      end
    end
    local swept = one_sweep and count == 1 and not short_of_room
    -- (and what goes round the loops stands still too: a loop fills or runs dry one lap a round, and while it fills the machine that tops it
    -- up finds room, sweep after sweep, though in the long run it has room only for what the loop loses. Or comes back to where it was two
    -- sweeps before: the turns, each machine offered all it can do, top a full loop up a little, and the sweeps after take it off again)
    local loops_now = loop_lanes()
    local still = moved < 1e-5 and (lanes_change(loops_now, loop_start) < LOOP_STILL
      or (count >= 3 and lanes_change(loops_now, loop_before) < LOOP_STILL))
    if (still and count >= 2) or swept or count >= 60 or budget <= 0 then
      settled = still or swept
      phase = after_settle
    else
      phase = "sweep"
    end
  end
  phases.after_first = function()
    -- Machines that hold each other down (a maker and the one that uses what it makes, each limited by the other) have more than one steady
    -- state; the belts reach the highest. So it is tried again from the state in which every machine is offered all it can do at once, and the
    -- result that holds together and does more is taken.
    local lowered = false
    for machine_id, m in pairs(graph.machines) do
      lowered = lowered or crafts[machine_id] < m.max * (1 - 1e-6)
    end
    -- (not where one sweep settles the machines: each then does what the ones before it leave it, from wherever it starts, so there is one
    -- steady state)
    if lowered and budget > 0 and not fixed and not (one_sweep and settled) then
      first, first_why, first_settled = {}, {}, settled
      for machine_id, v in pairs(crafts) do first[machine_id], first_why[machine_id] = v, why[machine_id] end
      E.iterations = E.iterations + 1
      start_round(crafts, nil, "after_first_quality")
    else
      phase = "polish"
    end
  end
  phases.after_first_quality = function()
    bad_first, sum_first = quality()
    local all = {}
    for machine_id, m in pairs(graph.machines) do
      all[machine_id] = m.max
    end
    E.iterations = E.iterations + 1
    start_round(all, nil, "after_first_start")
  end
  phases.after_first_start = function()
    local same = first_settled
    for machine_id, m in pairs(graph.machines) do
      start[machine_id] = math.min((input_limit(m, m.max, E.taken[machine_id] or {})), (output_limit(m, m.max, E.placed[machine_id] or {})))
      same = same and math.abs(start[machine_id] - first[machine_id]) <= 1e-6 * math.max(1, m.max)
    end
    if same then
      -- (the second try would start where the first one settled, and a settled state stays where it is: a row of machines on one belt, where
      -- everyone offered everything at once already gets what the belt order gives. Half the work of such a design, the same answer.)
      settled = first_settled
      phase = "polish"
      return false
    end
    after_settle = "after_second"
    phase = "settle"
  end
  phases.after_second = function()
    settled_again = settled
    E.iterations = E.iterations + 1
    start_round(crafts, nil, "after_second_quality")
  end
  phases.after_second_quality = function()
    local bad_second, sum_second = quality()
    if bad_second > bad_first or (bad_second == bad_first and sum_second <= sum_first + 1e-9) then
      for machine_id, v in pairs(first) do crafts[machine_id], why[machine_id] = v, first_why[machine_id] end
      settled = first_settled
    else
      settled = settled_again
    end
    phase = "polish"
  end
  phases.polish = function()
    polishing = polishing + 1
    if over and not cut_short then
      -- (cut short: every machine brought down to what it can do at once, in one round, rather than left where the sweeps left it, which could
      -- be its full speed with nothing to work on; together they can come out lower than one at a time would give)
      cut_short = true
      E.iterations = E.iterations + 1
      start_round(crafts, nil, "cut_short")
      return false
    end
    if polishing > 40 or over then
      E.change = 0
      phase = "final"
      return false
    end
    E.iterations = E.iterations + 1
    start_round(crafts, nil, "polish_flag")
  end
  phases.cut_short = function()
    for _, machine_id in ipairs(sequence) do
      local limit, why_not = limit_of(machine_id)
      if limit < crafts[machine_id] then
        crafts[machine_id], why[machine_id] = limit, why_not or why[machine_id]
      end
    end
    phase = "polish"
  end
  phases.polish_flag = function()
    flagged = {}
    -- (the items some machine takes: one that needs an item that none takes and none reaches it is brought down at once, with the others like
    -- it, since lowering others leaves it no more; a scrap recycler's sixty-odd machines of items that never came, each lowered after a round of
    -- its own, took most of a million units)
    local taken_by_any = {}
    for _, got in pairs(E.taken) do
      for item, rate in pairs(got) do
        if rate > EPSILON then
          taken_by_any[item] = true
        end
      end
    end
    for _, machine_id in ipairs(sequence) do
      local m = graph.machines[machine_id]
      local limit, why_not = limit_of(machine_id)
      local item = limit <= 1e-12 and type(why_not) == "string" and why_not:match("^input:(.+)$")
      if item and not taken_by_any[item] and crafts[machine_id] > 1e-5 * math.max(1, m.max) then
        crafts[machine_id], why[machine_id] = 0, why_not
      elseif limit < crafts[machine_id] - 1e-5 * math.max(1, m.max) then
        flagged[#flagged + 1] = machine_id
      end
    end
    if #flagged == 0 then
      E.change = 0
      phase = "final"
      return false
    end
    flag_index = 1
    phase = "polish_lower"
  end
  phases.polish_lower = function()
    -- (each flagged machine seen again after the one before has been lowered: a round at the crafts before each but the first)
    if flag_index > #flagged then
      phase = "polish"
    elseif over then
      phase = "polish"
    elseif flag_index > 1 then
      E.iterations = E.iterations + 1
      budget = budget - 1
      start_round(crafts, nil, "polish_lowered")
    else
      phase = "polish_lowered"
    end
  end
  phases.polish_lowered = function()
    local machine_id = flagged[flag_index]
    local limit, why_not = limit_of(machine_id)
    if limit < crafts[machine_id] - 1e-5 * math.max(1, graph.machines[machine_id].max) then
      crafts[machine_id], why[machine_id] = limit, why_not or why[machine_id]
    end
    flag_index = flag_index + 1
    phase = "polish_lower"
  end
  phases.final = function()
    -- The lanes at the crafts themselves.
    finals = finals + 1
    E.iterations = E.iterations + 1
    budget = budget - 1
    start_round(crafts, nil, "final_after")
  end
  phases.final_after = function()
    if E.change < 1e-7 or budget < -20 or finals >= 100 or over then
      settled = settled and E.change < 1e-7 and not over
      -- (a loop that fills until it jams, see loop_locks: its machines stand still, and the rest is settled again around them; once)
      local locked = not lock_checked and not fixed and not over and next(feedback) and loop_locks(graph, crafts, why)
      lock_checked = true
      if locked then
        dead, dead_why = dead or {}, dead_why or {}
        for machine_id, reason in pairs(locked) do
          dead[machine_id], dead_why[machine_id] = true, reason
        end
        for machine_id, v in pairs(crafts) do
          start[machine_id] = dead[machine_id] and 0 or v
        end
        after_settle, polishing, finals = "after_first", 0, 0
        phase = "settle"
        return false
      end
      return true
    end
    phase = "final"
  end
  local function step()
    if not over and meter and phase ~= "round" and meter.total - units_start > units_cap then
      over, budget = true, math.min(budget, 0)
    end
    -- (a phase that ends without saying is not done)
    return phases[phase]() or false
  end

  local solved, up_to, up_rounds, up_done = false, nil, 0, false
  local actual
  local result, assemble

  -- (the answer is put together a few hundred items a step, see result_assembler; each step is charged for what it went through, so that the
  -- steps fall on ticks of their own as the rounds do)
  local RESULT_ITEMS = 400

  local function step_all()
    if not solved then
      solved = step()
      return false
    end
    if not up_done then
      -- What could reach each lane at most (the grey figures), once the crafts are settled: a pass through the graph, and around a feedback loop one
      -- pass a step until it no longer changes (up to a hundred: in one go they held a tick up for fifteen milliseconds).
      E.charge()
      if not up_to then
        actual = actual or { lanes = E.lanes, used = used_after(graph, order, E.lanes, E.tap_take or {}) }
        up_to = forward(graph, order, crafts, E.accept, true, feedback, nil, nil, nil, nil, actual)
        up_done = not next(feedback)
        return false
      end
      local again = forward(graph, order, crafts, E.accept, true, feedback, up_to, nil, nil, nil, actual)
      local shift = lanes_change(again, up_to)
      up_to = again
      budget = budget - 0.5
      up_rounds = up_rounds + 1
      up_done = shift < 1e-7 or budget < -40 or up_rounds >= 100 or (over and up_rounds >= 20)
      return false
    end
    if not assemble then
      assemble = result_assembler({ graph = graph, E = E, up_to = up_to, chains = chains, original = original, crafts = crafts, why = why,
        settled = settled })
      result = assemble.result
    end
    local done, went = assemble.step(RESULT_ITEMS)
    if meter then
      meter.total = meter.total + math.ceil(went / 2)
    end
    return done
  end

  local function build_result()
    return result
  end

  return { step = step_all, result = build_result }
end

-- Parts of a graph that share no lane and no machine do not affect each other, and a round costs as much as the graph is big: so each is solved on
-- its own (a part of ten nodes is not gone through again for every round of a part of a thousand), and the answers are put together. The parts
-- keep the order they were declared in, so each gives what it would give in the whole graph.
-- The parts of a graph that nothing joins, worked out a piece at a time: `step(count)` goes through about `count` nodes and says
-- whether it is done, then `parts` is the answer. (In one go it held a tick up for tens of milliseconds in a large
-- design.)
local function components_stepper(graph)
  local parent = {}
  local function find(key)
    local root = key
    while parent[root] ~= root do
      root = parent[root]
    end
    while parent[key] ~= root do
      parent[key], key = root, parent[key]
    end
    return root
  end
  local function join(a, b)
    parent[a] = parent[a] or a
    parent[b] = parent[b] or b
    local ra, rb = find(a), find(b)
    if ra ~= rb then
      parent[rb] = ra
    end
  end
  local stepper = { parts = nil }
  local phase, cursor = "check", 1
  local parts, index = {}, {}
  local order = graph.order
  function stepper.step(count)
    local done = 0
    while done < count do
      if phase == "check" then
        local id = order[cursor]
        if id == nil then
          phase, cursor = "join", 1
        else
          local node = graph.nodes[id]
          if node and (node.kind == "tap" or node.kind == "drop") and not graph.machines[node.spec.machine] then
            error("node " .. id .. " refers to machine " .. tostring(node.spec.machine) .. ", which is not declared")
          end
          cursor = cursor + 1
        end
      elseif phase == "join" then
        local id = order[cursor]
        if id == nil then
          phase, cursor = "collect", 1
        else
          local node = graph.nodes[id]
          local ins, outs = node_edges(node)
          local key = "n:" .. id
          parent[key] = parent[key] or key
          for _, edge in ipairs(ins) do join(key, "e:" .. edge) end
          for _, edge in ipairs(outs) do join(key, "e:" .. edge) end
          if node.spec.machine then
            join(key, "m:" .. node.spec.machine)
          end
          cursor = cursor + 1
        end
      elseif phase == "collect" then
        local id = order[cursor]
        if id == nil then
          phase = "machines"
        else
          local root = find("n:" .. id)
          if not index[root] then
            index[root] = #parts + 1
            parts[#parts + 1] = { ids = {}, machines = {} }
          end
          local part = parts[index[root]]
          part.ids[#part.ids + 1] = id
          cursor = cursor + 1
        end
      else
        local machine_ids = sorted_keys(graph.machines)
        for _, id in ipairs(machine_ids) do
          local key = "m:" .. id
          local part
          if parent[key] then
            part = parts[index[find(key)]]
          else
            part = { ids = {}, machines = {} } -- (a machine nothing is joined to)
            parts[#parts + 1] = part
          end
          part.machines[#part.machines + 1] = id
        end
        stepper.parts = parts
        return true
      end
      done = done + 1
    end
    return false
  end
  return stepper
end

-- A text that says what a part is made of (the same text for the same part, however its tables were built).
local function key_of(sub, work)
  local out = { tostring(work), tostring(sub.default_capacity) }
  local function put(value)
    local kind = type(value)
    if kind == "table" then
      local keys = {}
      for key in pairs(value) do
        keys[#keys + 1] = key
      end
      table.sort(keys, function(x, y)
        local tx, ty = type(x), type(y)
        if tx ~= ty then
          return tx < ty
        end
        return x < y
      end)
      out[#out + 1] = "{"
      for _, key in ipairs(keys) do
        put(key)
        out[#out + 1] = "="
        put(value[key])
        out[#out + 1] = ";"
      end
      out[#out + 1] = "}"
    elseif kind == "number" then
      out[#out + 1] = string.format("%.12g", value)
    else
      out[#out + 1] = tostring(value)
    end
  end
  for _, id in ipairs(sub.order) do
    put(sub.nodes[id])
  end
  for _, id in ipairs(sorted_keys(sub.machines)) do
    put(sub.machines[id])
  end
  for _, id in ipairs(sorted_keys(sub.edges)) do
    out[#out + 1] = id .. ":" .. string.format("%.12g", sub.edges[id].capacity) .. (sub.edges[id].stack and ("x" .. sub.edges[id].stack) or "") .. ","
  end
  return table.concat(out)
end

-- How many nodes the splitting into parts goes through for one unit of work (it is far lighter than solving a node).
local SPLIT_PER_UNIT = 2

-- Items that are put on a belt from which nothing ever takes them (a quality that no machine further on uses, on a belt that ends): in the
-- game they ride to the end of the lane and stay there, and in time the lane is full of them and carries nothing. So, before the solving:
-- an inserter between belts that would put such an item down jams (its hand moves nothing), and a machine that makes an item that none of its
-- inserters can get away stops (the recycler of an upcycling loop that sends uncommon plates back to an assembler set to normal). What is
-- trapped and where is in `graph.trapped` (and the result's notes). The same however often it is done.
local ALL = "*"
function flow.trap(graph)
  if graph.trapped then
    return graph.trapped
  end
  -- (only where it can happen: an inserter between belts, or a machine that puts down whatever room there is. Gone through for every design,
  -- the working out held a large one's tick up for a fifth of a second)
  local needed = false
  for _, machine in pairs(graph.machines) do
    needed = needed or machine.spill == true
  end
  if not needed then
    for _, node in pairs(graph.nodes) do
      if node.kind == "splitter" and node.spec.filter and node.spec.filter.overflow then
        needed = true
        break
      end
    end
  end
  if not needed then
    graph.trapped = {}
    return graph.trapped
  end
  local reach = reach_of(graph)
  local reader, writer, lanes = {}, {}, {}
  for id, node in pairs(graph.nodes) do
    local ins, outs = node_edges(node)
    for _, edge in ipairs(ins) do
      reader[edge], lanes[edge] = id, true
    end
    for _, edge in ipairs(outs) do
      writer[edge], lanes[edge] = id, true
    end
  end
  -- (a lane's capacity: one not declared has the default)
  local function capacity(edge)
    local declared = graph.edges[edge]
    return declared and declared.capacity or graph.default_capacity
  end
  local function close(edge)
    graph.edges[edge] = graph.edges[edge] or { id = edge }
    graph.edges[edge].capacity = 0
  end
  local function add(set, item)
    if set[ALL] or set[item] then
      return false
    end
    set[item] = true
    return true
  end
  local function merged_into(set, other)
    local grew = false
    for item in pairs(other or {}) do
      grew = add(set, item) or grew
    end
    return grew
  end
  -- What can be taken off each lane further on: item -> true, or ALL (a drain). Worked out until it holds still (lanes go round in loops).
  local removable
  -- (a lane that carries nothing, as the hand of a jammed inserter, takes nothing off)
  local function work_out_removable()
    removable = {}
    for edge in pairs(lanes) do
      removable[edge] = {}
    end
    -- (a work list: a lane is looked at again when one after it changed, until none does)
    local queue, queued = {}, {}
    for edge in pairs(lanes) do
      queue[#queue + 1] = edge
      queued[edge] = true
    end
    table.sort(queue)
    while #queue > 0 do
      local edge = table.remove(queue)
      queued[edge] = nil
      local set = removable[edge]
      local grew = false
      local node = graph.nodes[reader[edge]]
      if node and capacity(edge) > 0 then
        local spec = node.spec
        if node.kind == "sink" then
          if spec.drain ~= false then
            grew = add(set, ALL) or grew
          end
        elseif node.kind == "tap" then
          local machine = graph.machines[spec.machine]
          for item in pairs(machine and not machine.starved and machine.inputs or {}) do
            if not spec.only or spec.only[item] then
              grew = add(set, item) or grew
            end
          end
          grew = merged_into(set, removable[spec.to]) or grew
        elseif node.kind == "splitter" then
          if spec.filter and not spec.filter.overflow then
            -- (a filter splitter: its items one way, the rest the other. A drain on one side takes only what goes that way: each item that can
            -- come, not all; the normal gears of a loop that sends its legendary ones to a drain could all leave by it otherwise)
            local side = spec.filter.side
            local function each(list, wanted)
              for item in pairs(list or {}) do
                if item == ALL then
                  for come in pairs(reach[edge] or {}) do
                    if (filter_takes(spec.filter, come) and true or false) == wanted then grew = add(set, come) or grew end
                  end
                elseif (filter_takes(spec.filter, item) and true or false) == wanted then
                  grew = add(set, item) or grew
                end
              end
            end
            each(removable[spec.to[side]], true)
            each(removable[spec.to[3 - side]], false)
          elseif spec.filter then
            -- (an inserter between belts: what goes on along the belt, and of its own items what its hand can get away)
            grew = merged_into(set, removable[spec.to[1]]) or grew
            for item in pairs(removable[spec.to[2]] or {}) do
              if item == ALL then
                for named in pairs(spec.filter.items or { [spec.filter.item or ""] = true }) do
                  grew = add(set, named) or grew
                end
              elseif filter_takes(spec.filter, item) then
                grew = add(set, item) or grew
              end
            end
          else
            grew = merged_into(set, removable[spec.to[1]]) or grew
            grew = merged_into(set, removable[spec.to[2]]) or grew
          end
        elseif spec.to then
          grew = merged_into(set, removable[spec.to]) or grew
        end
      end
      if grew then
        local before = graph.nodes[writer[edge]]
        if before then
          local ins = node_edges(before)
          for _, input in ipairs(ins) do
            if not queued[input] then
              queued[input] = true
              queue[#queue + 1] = input
            end
          end
        end
      end
    end
  end
  work_out_removable()
  local function can_leave(edge, item)
    local set = removable[edge] or {}
    return set[ALL] or set[item] or false
  end
  -- What can reach each lane (sources, what machines put down), worked out the same way forward. (`unlimited`: only what supplies that keep
  -- their lanes packed give)
  local function work_out_arrives(unlimited)
    local arrives = {}
    for edge in pairs(lanes) do
      arrives[edge] = {}
    end
    local queue, queued = {}, {}
    for edge in pairs(lanes) do
      queue[#queue + 1] = edge
      queued[edge] = true
    end
    table.sort(queue)
    while #queue > 0 do
      local edge = table.remove(queue)
      queued[edge] = nil
      local set = arrives[edge]
      local grew = false
      local node = graph.nodes[writer[edge]]
      if node then
        local spec = node.spec
        if node.kind == "source" then
          for item, rate in pairs(spec.items or {}) do
            if rate > 0 and (not unlimited or rate >= math.min(capacity(edge), UNLIMITED_RATE)) then grew = add(set, item) or grew end
          end
        elseif node.kind == "drop" then
          local machine = graph.machines[spec.machine]
          for item, count in pairs(not unlimited and machine and machine.outputs or {}) do
            if count > 0 and (not spec.only or spec.only[item]) then grew = add(set, item) or grew end
          end
          grew = merged_into(set, arrives[spec.from]) or grew
        elseif node.kind == "splitter" then
          local side = edge == spec.to[2] and 2 or 1
          for item in pairs(arrives[spec.from] or {}) do
            local matched = spec.filter and filter_takes(spec.filter, item)
            local passes
            if not spec.filter then
              passes = true
            elseif spec.filter.overflow then
              passes = side == 1 or matched
            else
              passes = matched == (side == spec.filter.side)
            end
            if passes then grew = add(set, item) or grew end
          end
        else
          local ins = node_edges(node)
          for _, input in ipairs(ins) do
            grew = merged_into(set, arrives[input]) or grew
          end
        end
      end
      if grew then
        local after = graph.nodes[reader[edge]]
        if after then
          local _, outs = node_edges(after)
          for _, output in ipairs(outs) do
            if not queued[output] then
              queued[output] = true
              queue[#queue + 1] = output
            end
          end
        end
      end
    end
    return arrives
  end
  -- Machines that take one item at a time (a recycler's recipes) and get one of their items from a supply that keeps its lane packed take only that
  -- item: the others take nothing, and what only they would take off a lane stays there (see Graph:one_at_a_time).
  if graph.one_item_groups then
    local packed = work_out_arrives(true)
    local fed = {}
    for _, node in pairs(graph.nodes) do
      if node.kind == "tap" then
        local group = graph.one_item_groups[node.spec.machine]
        local machine = graph.machines[node.spec.machine]
        if group and machine then
          for item in pairs(packed[node.spec.from] or {}) do
            if item ~= ALL and machine.inputs[item] then
              fed[group] = fed[group] or {}
              fed[group][item] = true
            end
          end
        end
      end
    end
    local starved_any = false
    for machine_id, group in pairs(graph.one_item_groups) do
      local machine = graph.machines[machine_id]
      if fed[group] and machine then
        local takes_fed = false
        for item in pairs(machine.inputs) do
          takes_fed = takes_fed or fed[group][item] == true
        end
        if not takes_fed then
          machine.max, machine.starved = 0, true
          starved_any = true
        end
      end
    end
    if starved_any then
      work_out_removable()
    end
  end
  local arrives = work_out_arrives(false)
  local trapped = {}
  -- Inserters between belts: the hand of one (an overflowing filter splitter's filtered side, joined, side-loaded) that takes an item that cannot
  -- leave where it is put down jams.
  local ids = sorted_keys(graph.nodes)
  for _, id in ipairs(ids) do
    local node = graph.nodes[id]
    if node.kind == "splitter" and node.spec.filter and node.spec.filter.overflow then
      local hand = node.spec.to[2]
      local items = {}
      for item in pairs(arrives[node.spec.from] or {}) do
        items[#items + 1] = item
      end
      table.sort(items)
      for _, item in ipairs(items) do
        if filter_takes(node.spec.filter, item) and not can_leave(hand, item) then
          trapped[#trapped + 1] = { item = item, where = node.spec.where, kind = "inserter" }
          close(hand)
          local join = graph.nodes[reader[hand]]
          if join and join.kind == "join" then
            close(join.spec.to)
          end
          break
        end
      end
    end
  end
  if #trapped > 0 then
    work_out_removable()
  end
  -- Machines that put down what they make whatever room there is (see Graph:follow) but whose inserters cannot get one of their items away: they
  -- stop, and the machine they follow with them.
  local drops_of = {}
  for _, id in ipairs(ids) do
    local node = graph.nodes[id]
    if node.kind == "drop" then
      drops_of[node.spec.machine] = drops_of[node.spec.machine] or {}
      table.insert(drops_of[node.spec.machine], node)
    end
  end
  for _, machine_id in ipairs(sorted_keys(graph.machines)) do
    local machine = graph.machines[machine_id]
    local drops = drops_of[machine_id]
    -- (not one that follows a recipe that never runs: see Graph:one_at_a_time)
    local follows = graph.follows and graph.follows[machine_id]
    if drops and machine.spill and not (follows and graph.machines[follows] and graph.machines[follows].starved) then
      local items = {}
      for item, count in pairs(machine.outputs) do
        if count > 0 then
          items[#items + 1] = item
        end
      end
      table.sort(items)
      for _, item in ipairs(items) do
        local away = false
        for _, drop in ipairs(drops) do
          if (not drop.spec.only or drop.spec.only[item]) and capacity(drop.spec.to) > 0 and can_leave(drop.spec.to, item) then
            away = true
          end
        end
        if not away then
          trapped[#trapped + 1] = { item = item, machine = machine_id, kind = "machine" }
          machine.spill = false
          local leader = graph.follows and graph.follows[machine_id] and graph.machines[graph.follows[machine_id]]
          if leader then
            leader.max, leader.trapped = 0, item
          end
          break
        end
      end
    end
  end
  graph.trapped = trapped
  return trapped
end

-- A solving that can be done a little at a time: `job:run(slice)` goes on for about `slice` units of work (a unit is about one node handled once)
-- and says whether it is done, then `job.result` is the answer. It is the same solving as `flow.solve` however it is cut up, and the cuts fall at
-- the same steps every time, so a job taken to the same number of slices from the same graph is in the same state (the game has no coroutines to
-- keep, and a joining player must be able to catch up). `options.cache` keeps what each part gave, by what it is made of; a part found there
-- counts the units it took when it was worked out, so the cache changes the time it takes and nothing else.
function flow.job(graph, options)
  options = options or {}
  flow.trap(graph)
  local meter = { total = 0 }
  local own = setmetatable({ meter = meter }, { __index = options })
  -- (the parts are found in the first slices, a piece a slice: see components_stepper; a node that names a machine not declared is an error there)
  local parts = nil
  local splitting = components_stepper(graph)
  local cache = options.cache
  if cache then
    cache.old, cache.new = cache.last or {}, {}
  end
  local job = { index = 1, result = nil }
  local result = { lanes = {}, machines = {}, notes = {}, lost = {}, iterations = 0, units = 0 }
  -- (the machines that follow others: solved again until they hold still, see Graph:follow)
  local follow_rounds = 0
  -- What this job has found of the machines that follow others and the ones they follow (their speed, and whether what they make held them
  -- back), kept by the job and put on the machines of the graph each time it runs: the quick estimate and the real figures are two jobs on one
  -- graph, and with it on the machines the real job went on from where the quick one had locked a loop, while a machine that joined the game,
  -- which makes the real job alone, did not (and the two sides of a game came apart).
  local follow_state = {}
  for follower, leader in pairs(graph.follows or {}) do
    follow_state[follower] = { max = 0 }
    -- (a machine held back because what it makes had no room, the last time, starts again from its own speed)
    local led = graph.machines[leader]
    if led.base_max == nil then
      led.base_max = led.max
    end
    follow_state[leader] = { max = (led.trapped or led.starved) and 0 or led.base_max }
  end
  local function put_follow_state()
    for id, state in pairs(follow_state) do
      local machine = graph.machines[id]
      machine.max, machine.held, machine.locked = state.max, state.held, state.locked
    end
  end
  local function keep_follow_state()
    for id, state in pairs(follow_state) do
      local machine = graph.machines[id]
      state.max, state.held, state.locked = machine.max, machine.held, machine.locked
    end
  end
  local function within_follow()
    return meter.total < (options.work or 100000) * UNITS_PER_WORK * FOLLOW_WORK
  end
  -- Sets each follower to what the one it follows did; whether anything moved.
  local function follow()
    local moved = false
    for follower, leader in pairs(graph.follows) do
      local led = result.machines[leader]
      local machine = graph.machines[follower]
      -- What it made that found no room holds the one it follows back to what does (in the game what has no room stays in the machine, and
      -- it stops until there is). Still without room once held back, the room shrinks with what it does: a belt that only moves as it takes
      -- from it (its own return loop on a belt that ends, or a belt a supply keeps full), and it locks up.
      local leader_machine = graph.machines[leader]
      local done = result.machines[follower]
      local made = 0
      for _, count in pairs(machine.outputs) do
        made = made + count * (machine.bonus or 1)
      end
      made = made * (done and done.crafts or 0)
      local short = done and done.no_room or 0
      if made > 1e-12 and short > 1e-3 * made and not leader_machine.trapped and not leader_machine.locked then
        local top, top_count = nil, -1
        for item, count in pairs(machine.outputs) do
          if count > top_count or (count == top_count and item < top) then
            top, top_count = item, count
          end
        end
        if leader_machine.held or short >= made * 0.999 then
          leader_machine.max, leader_machine.locked = 0, top
        else
          -- (held to what found room of what the follower made, not of what the one it follows did since: the follower is a round behind, and
          -- in a loop that grows round by round the one it follows had grown on, so it was held to more than there was room for, the
          -- follower was short again, and the loop locked up at nothing)
          leader_machine.held = top
          leader_machine.max = math.min(leader_machine.base_max or leader_machine.max, (done and done.crafts or 0) * math.max(0, 1 - short / made))
        end
        moved = true
      end
      -- (and the follower no more than the one it follows is now held to: one round at what it did before being held, and it was short again)
      local crafts = math.min(led and led.crafts or 0, leader_machine.max)
      if math.abs(crafts - machine.max) > 1e-6 * math.max(1, crafts) then
        machine.max = crafts
        moved = true
      end
    end
    keep_follow_state()
    return moved
  end
  local task, key, mark, marks, replaying
  local preparing -- (a large part being ordered and contracted, a step a tick)

  local function take(one)
    for id, lane in pairs(one.lanes) do result.lanes[id] = lane end
    for id, machine in pairs(one.machines) do result.machines[id] = machine end
    for _, note in ipairs(one.notes) do result.notes[#result.notes + 1] = note end
    for _, lost in ipairs(one.lost) do result.lost[#result.lost + 1] = lost end
    result.iterations = result.iterations + one.iterations
    result.units = result.units + (one.units or 0)
  end

  -- The graph of one part (the whole graph when there is only one).
  local function sub_of(part)
    if #parts <= 1 then
      return graph
    end
    local sub = flow.graph({ capacity = graph.default_capacity })
    for _, id in ipairs(part.ids) do
      sub.nodes[id] = graph.nodes[id]
      sub.order[#sub.order + 1] = id
      local ins, outs = node_edges(graph.nodes[id])
      for _, list in ipairs({ ins, outs }) do
        for _, edge in ipairs(list) do
          sub.edges[edge] = graph.edges[edge]
        end
      end
    end
    for _, id in ipairs(part.machines) do
      sub.machines[id] = graph.machines[id]
    end
    return sub
  end

  -- The units of work done so far (to show how far along it is).
  function job:units()
    return meter.total
  end

  -- (a unit is a node handled once, but a node costs more the more items its lanes carry: a pass over a scrap recycler's graph of ninety items
  -- took some eleven microseconds a node, a smelting column's three. A pass is counted as that much more work, so the ceilings of the work stop
  -- such a graph's solving sooner, and a tick's slice holds fewer passes; one pass is the least a slice does.)
  local kinds = {}
  for _, machine in pairs(graph.machines) do
    for _, list in ipairs({ machine.inputs, machine.outputs }) do
      for item in pairs(list) do
        kinds[item] = true
      end
    end
  end
  local kind_count = 0
  for _ in pairs(kinds) do
    kind_count = kind_count + 1
  end
  own.weight = math.min(MAX_PASS_WEIGHT, math.max(1, kind_count / ITEMS_PER_WEIGHT))
  function job:run(slice)
    local started = meter.total
    -- (this job's, whatever another job on the graph left there)
    put_follow_state()
    if not parts then
      -- (the splitting counts no units: the cuts of the solving fall where they would, however the splitting was cut up)
      if not splitting.step(slice == math.huge and math.huge or math.max(1, slice) * SPLIT_PER_UNIT) then
        return false
      end
      parts, splitting = splitting.parts, nil
      if slice ~= math.huge then
        return false
      end
    end
    while true do
      if replaying then
        -- (a part found in the cache goes through the same steps, at the units each took when it was worked out: the cuts fall where they would)
        replaying.step = replaying.step + 1
        meter.total = replaying.base + (replaying.marks[replaying.step] or replaying.units)
        if replaying.step >= #replaying.marks then
          take(replaying.hit)
          replaying, job.index = nil, job.index + 1
        end
      elseif preparing then
        -- (as many nodes as the slice has units, at least a few hundred: a node of the preparing costs about what a unit of the solving does)
        if prepare(preparing.sub, own, preparing.prepared, math.max(PREPARE_NODES, slice)) then
          task, mark, marks = solve_one(preparing.sub, own, preparing.prepared), meter.total, {}
          preparing = nil
        end
        return false
      elseif not task then
        -- (the first round always: before it the followers make nothing. Then only while the job is within its ceiling: each round solves the parts
        -- with followers again, and a large loop's settling went on for millions of units)
        local within = follow_rounds == 0 or within_follow()
        if job.index > #parts and graph.follows and follow_rounds < MAX_FOLLOW_ROUNDS and within and follow() then
          -- (once more, with the followers at what the ones they follow did: a part that did not change is found in the cache)
          follow_rounds = follow_rounds + 1
          result = { lanes = {}, machines = {}, notes = {}, lost = {}, iterations = result.iterations, units = result.units }
          job.index = 1
        end
        if job.index > #parts then
          if cache then
            cache.last = cache.new
          end
          if graph.follows and (follow_rounds >= MAX_FOLLOW_ROUNDS or not within_follow()) then
            result.notes[#result.notes + 1] = { kind = "unsettled", text = "machines that follow others did not hold still" }
          end
          job.result = result
          return true
        end
        local sub = sub_of(parts[job.index])
        -- (a part's key is a copy of all of it in text: made for a large part, it held a tick up for a fifth of a second, and a large part is seldom
        -- one that is there twice; the cache is for the small ones a design of repeated cells is made of)
        -- (the weight of a pass is in the key too: a part's marks recorded under another weight would put the ends of its steps elsewhere, and a
        -- machine that joined the game later, with no cache, would solve it fresh and finish on another tick than the others)
        key = cache and #sub.order <= CACHE_PART_NODES and key_of(sub, tostring(options.work) .. "|" .. tostring(own.weight))
        local hit = key and (cache.old[key] or (follow_rounds > 0 and cache.new[key]))
        if hit then
          cache.new[key] = hit
          replaying = { hit = hit, marks = hit.marks, units = hit.units or 0, step = 0, base = meter.total }
          if #hit.marks == 0 then
            take(hit)
            replaying, job.index = nil, job.index + 1
          end
        elseif #sub.order > CACHE_PART_NODES and slice ~= math.huge then
          -- (a large part, never in the cache: copied out on this tick, ordered and contracted on the next ones, so that no tick does all three;
          -- only such a part, so that the cuts of a part that is in the cache fall where they would without it)
          preparing = { sub = sub, prepared = {} }
          return false
        else
          -- (each part has the whole budget: what a part is given must not depend on the others, or on whether it was found in the cache)
          task, mark, marks = solve_one(sub, own), meter.total, {}
        end
      else
        local done = task.step()
        marks[#marks + 1] = meter.total - mark
        if done then
          local one = task.result()
          one.units, one.marks = meter.total - mark, marks
          if key then
            cache.new[key] = one
          end
          take(one)
          task, job.index = nil, job.index + 1
        end
      end
      if meter.total - started >= slice and not (task == nil and not replaying and job.index > #parts) then
        return false
      end
    end
  end
  return job
end

-- Which machines are joined by belts, pipes or what they put down for one another: machine id -> the number of its group. Machines of different
-- groups never touch what the others do (three designs side by side in one editing area), so nothing about one is the cause of the other.
function flow.machine_groups(graph)
  local parent = {}
  local function find(key)
    local root = key
    while parent[root] and parent[root] ~= root do
      root = parent[root]
    end
    while parent[key] and parent[key] ~= root do
      parent[key], key = root, parent[key]
    end
    parent[root] = parent[root] or root
    return root
  end
  local function join(a, b)
    local ra, rb = find(a), find(b)
    if ra ~= rb then
      if ra < rb then parent[rb] = ra else parent[ra] = rb end
    end
  end
  local ids = sorted_keys(graph.nodes)
  for _, id in ipairs(ids) do
    local node = graph.nodes[id]
    local ins, outs = node_edges(node)
    local first = nil
    for _, list in ipairs({ ins, outs }) do
      for _, edge in ipairs(list) do
        local key = "e:" .. edge
        if first then join(first, key) else first = find(key) end
      end
    end
    if node.spec.machine and first then
      join(first, "m:" .. node.spec.machine)
    end
  end
  for follower, leader in pairs(graph.follows or {}) do
    join("m:" .. follower, "m:" .. leader)
  end
  local groups, numbers, count = {}, {}, 0
  for _, id in ipairs(sorted_keys(graph.machines)) do
    local root = find("m:" .. id)
    if not numbers[root] then
      count = count + 1
      numbers[root] = count
    end
    groups[id] = numbers[root]
  end
  return groups
end

function flow.solve(graph, options)
  local job = flow.job(graph, options)
  job:run(math.huge)
  return job.result
end

return flow
