-- The machine status of the editing area's figures: why each machine does less than it could, worked out from the flow graph and the solver's
-- answer (see flow_graph.lua, which builds the graph and calls this). A module of its own: the passes below are most of the reasoning about
-- machines, and they need nothing of the graph's building but what the built graph holds.

local diagnose = {}

-- Why a machine does less than it could, said by where the trouble is, not by what the steady state looks like (a machine that waits for an item whose
-- makers cannot get rid of it is not short of that item: the lane it goes on is clogged). Returns machine id -> { kind, item, items, producers }.
--   output_dead_end  the item has nowhere to go: the belt it is put on ends where nothing takes anything; `items` are what could pile up there
--   no_taker         the item is put on a belt that nothing takes it from
--   no_output        nothing takes what the machine makes out of it (no inserter, no loader): it fills up
--   missing          an ingredient nothing in the design gives at all (`items`): no supply brings it and no machine makes it
--   supplier_blocked the item the machine waits for is made by machines that are blocked themselves (`producers` of them), see their reasons
-- The diagnosis of a solving (what holds each machine back, see the passes below), worked out in steps so that a large design does not hold a tick
-- up for it: `diagnose.stepper(built, solution)` sets it up (the indexes) and returns a stepper; its `step()` does the next stage, or the next few
-- machines of a long one, and says whether it is done; then its `diagnosis` (machine id -> the reason above) and `links_of` are the answer, the
-- same as in one go.
function diagnose.stepper(built, solution)
  local graph = built.graph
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
  local readers, writers, producers_of = {}, {}, {}
  -- (the taps and drops of each machine, found once: looking for them through all the nodes for every machine and item, several times over, held
  -- the tick up for a third of a second in a design of fifty machines)
  local nodes_of = {}
  -- (the nodes in the order of their ids: which inserter or spot of a machine is named first, and in what order a lane's readers come, is then the
  -- same however the graph was put together; the diagnosis is kept in the game)
  local node_ids = {}
  for id in pairs(graph.nodes) do
    node_ids[#node_ids + 1] = id
  end
  table.sort(node_ids, function(a, b)
    return tostring(a) < tostring(b)
  end)
  for _, node_id in ipairs(node_ids) do
    local node = graph.nodes[node_id]
    local machine = (node.kind == "tap" or node.kind == "drop") and node.spec.machine
    if machine then
      nodes_of[machine] = nodes_of[machine] or {}
      nodes_of[machine][#nodes_of[machine] + 1] = node
    end
  end
  for _, id in ipairs(node_ids) do
    local node = graph.nodes[id]
    for _, edge in ipairs(inputs_of(node)) do
      readers[edge] = readers[edge] or {}
      readers[edge][#readers[edge] + 1] = node
    end
    for _, edge in ipairs(outputs_of(node)) do
      writers[edge] = writers[edge] or {}
      writers[edge][#writers[edge] + 1] = node
    end
    if node.kind == "drop" and node.spec.machine and graph.machines[node.spec.machine] then
      for item in pairs(graph.machines[node.spec.machine].outputs) do
        producers_of[item] = producers_of[item] or {}
        producers_of[item][node.spec.machine] = true
      end
    end
  end
  local function blocked(machine_id, item)
    local result = solution.machines[machine_id]
    local machine = graph.machines[machine_id]
    return result and machine and result.limited_by == "output:" .. item and result.crafts < machine.max * 0.95
  end
  -- Where each lane edge of a belt is (the tile of its segment), to point at a belt that is full or ends where nothing takes anything.
  local place_of = {}
  -- (and the kind of belt of each lane edge: the edges of a segment carry its id, "i<id>_<lane>", "p<id>_<lane>", "b<id>_<lane>", "j<from>_to_<id>")
  local belt_of, segment_by_id = {}, {}
  for _, segment in ipairs(built.list or {}) do
    segment_by_id[segment.id] = segment
    for lane = 1, 2 do
      local ok, edge = pcall(built.out_edge, segment, lane)
      if ok and edge then
        place_of[edge] = { x = segment.x, y = segment.y }
        belt_of[edge] = segment
      end
    end
  end
  local function segment_of(edge)
    if belt_of[edge] then
      return belt_of[edge]
    end
    local text = tostring(edge)
    local id = text:match("^[ipb](%d+_%d+)_%d+$") or text:match("_to_(%d+_%d+)$")
    return id and segment_by_id[id] or nil
  end
  -- The name of the belt of a lane edge (a transport belt, an underground, a splitter), or nil.
  local function belt_name(edge)
    local segment = segment_of(edge)
    return segment and segment.entity and segment.entity.valid and segment.entity.name or nil
  end
  -- Whether a lane of a belt carries all it can (not an inserter's hand, not a supply, which carries whatever is asked).
  local function at_capacity(edge)
    local lane, info = solution.lanes[edge], graph.edges[edge]
    local capacity = info and info.capacity
    if not (lane and capacity and capacity > 0 and capacity < 1e5) or tostring(edge):sub(1, 4) == "hand" then
      return false
    end
    local total = 0
    for _, flow in pairs(lane.flow or {}) do
      total = total + flow
    end
    return total >= capacity * 0.97, total
  end
  -- The machines that can bring a machine an item: going back along the lanes it takes from (belts, and inserters straight from another machine),
  -- the machines that put the item on them, and whether a supply does. Only these count as its makers, not every machine of the design that makes the
  -- item (the gear machine of the red science counted for the transport belts of the green, and its trouble was taken for theirs).
  local upstream_once
  local found_upstream = {}
  -- (each machine and item looked for once: the passes below ask for it again and again, and each time it went back through all of the graph)
  local function upstream(id, item)
    local key = id .. "|" .. item
    local found = found_upstream[key]
    if not found then
      found = { upstream_once(id, item) }
      found_upstream[key] = found
    end
    return found[1], found[2]
  end
  function upstream_once(id, item)
    local seen, stack, makers, supplied = {}, {}, {}, false
    for _, node in ipairs(nodes_of[id] or {}) do
      if node.kind == "tap" and node.spec.machine == id then
        stack[#stack + 1] = node.spec.from
      end
    end
    while #stack > 0 do
      local edge = table.remove(stack)
      if edge and not seen[edge] then
        seen[edge] = true
        for _, node in ipairs(writers[edge] or {}) do
          if node.kind == "drop" and node.spec.machine ~= id and graph.machines[node.spec.machine]
              and graph.machines[node.spec.machine].outputs[item] and (not node.spec.only or node.spec.only[item]) then
            makers[node.spec.machine] = true
          elseif node.kind == "source" and node.spec.items and node.spec.items[item] then
            supplied = true
          end
          for _, input in ipairs(inputs_of(node)) do
            stack[#stack + 1] = input
          end
        end
      end
    end
    return makers, supplied
  end
  local function ids(set)
    local list = {}
    for key in pairs(set) do
      list[#list + 1] = key
    end
    table.sort(list)
    return list
  end
  local diagnosis = {}
  -- Where each machine stands, by its id in the graph.
  local position_of = {}
  for _, machine in pairs(built.machines or {}) do
    if machine.entity and machine.entity.valid then
      position_of[machine.id] = { x = machine.entity.position.x, y = machine.entity.position.y, name = machine.entity.name }
      -- (a recycler's recipes, each a machine of the graph, stand where it stands)
      for _, sub in ipairs(machine.subs or {}) do
        position_of[sub.id] = position_of[machine.id]
        position_of[sub.follower] = position_of[machine.id]
      end
    end
  end
  local function under(id)
    local result, machine = solution.machines[id], graph.machines[id]
    return result and machine and result.crafts < machine.max * 0.95
  end
  -- Follows the lanes an item is put on by a machine to where they end: is there a dead end, does a machine take the item on the way, and what piles up.
  local traced = {}
  local trace_once
  -- (each machine and item followed once: it is asked for again and again)
  local function trace(id, item)
    local key = id .. "|" .. item
    local found = traced[key]
    if not found then
      found = { trace_once(id, item) }
      traced[key] = found
    end
    return found[1], found[2], found[3], found[4], found[5], found[6], found[7], found[8]
  end
  function trace_once(id, item)
    local seen, stack, takes, dead, piled, fluid_end, takers = {}, {}, false, false, {}, false, {}
    local drained, ends = false, {}
    for _, node in ipairs(nodes_of[id] or {}) do
      if node.kind == "drop" and node.spec.machine == id and (not node.spec.only or node.spec.only[item]) then
        stack[#stack + 1] = node.spec.to
      end
    end
    while #stack > 0 do
      local edge = table.remove(stack)
      if edge and not seen[edge] then
        seen[edge] = true
        for _, node in ipairs(readers[edge] or {}) do
          if node.kind == "tap" and node.spec.machine ~= id and graph.machines[node.spec.machine] and graph.machines[node.spec.machine].inputs[item] then
            takes = true
            takers[node.spec.machine] = true
          end
          if node.kind == "sink" and node.spec.drain == true then
            drained = true
          end
          if node.kind == "sink" and node.spec.drain == false and not node.spec.hand then
            dead = true
            if place_of[edge] then
              ends[#ends + 1] = place_of[edge]
            end
            fluid_end = fluid_end or node.spec.fluid == true
            for other in pairs(solution.lanes[edge] and solution.lanes[edge].up_to or {}) do
              piled[other] = true
            end
          end
          for _, out in ipairs(outputs_of(node)) do
            stack[#stack + 1] = out
          end
        end
      end
    end
    return dead, takes, piled, fluid_end, seen, takers, drained, ends
  end
  local function sorted(set)
    local list = {}
    for name in pairs(set) do
      list[#list + 1] = name
    end
    table.sort(list)
    return list
  end
  -- A machine waits for an item whose makers all work at full speed: there are too few of them. How many more it takes, of the same kind, for every
  -- machine they bring it to to have enough (the last military science machine waited for piercing rounds, and nothing said that a second and a
  -- third machine for them were wanted). nil when they are not all at full speed, or nothing is missing.
  local function too_few(id, item, makers)
    local made, each, name, at = 0, 0, nil, {}
    local takers = {}
    for _, maker in ipairs(ids(makers)) do
      local machine, result = graph.machines[maker], solution.machines[maker]
      if not (machine and result) or result.crafts < machine.max * 0.95 then
        return nil
      end
      local per_craft = (machine.outputs[item] or 0) * (machine.bonus or 1)
      made = made + result.crafts * per_craft
      each = math.max(each, machine.max * per_craft)
      local place = position_of[maker]
      if place then
        name = name or place.name
        if #at < 3 then
          at[#at + 1] = { x = place.x, y = place.y }
        end
      end
      local _, _, _, _, _, reached = trace(maker, item)
      for taker in pairs(reached) do
        takers[taker] = true
      end
    end
    takers[id] = true
    local wanted = 0
    for taker in pairs(takers) do
      local machine = graph.machines[taker]
      if machine and machine.inputs[item] then
        wanted = wanted + machine.max * machine.inputs[item]
      end
    end
    if each <= 0 or wanted <= made * 1.01 then
      return nil
    end
    return { kind = "short", item = item, links = ids(makers), more = math.ceil((wanted - made) / each - 1e-6), maker = name, at = at }
  end
  -- (the machines in a fixed order, which every pass below goes by: what one pass finds of a machine can depend on what it found of another
  -- before it, and the order of a table's keys is no order)
  local machine_ids = {}
  for id in pairs(solution.machines) do
    machine_ids[#machine_ids + 1] = id
  end
  table.sort(machine_ids)
  local CHUNK = 4
  local cursor = 1
  local stuck_items = {}
  local clogged = {} -- edge -> the stuck items whose lanes run through it (the lane is full of what cannot leave)
  local links_of = {}
  -- Whether anything in the world takes what a crafting machine makes out of it: an inserter that picks from it, or a loader at it. (Asked of the
  -- world, not the graph: a machine that puts its product back on the belt it takes from has no drop of its own there.)
  local entity_of
  local function takes_out(id)
    if not entity_of then
      entity_of = {}
      for _, entry in pairs(built.machines or {}) do
        entity_of[entry.id] = entry.entity
        for _, sub in ipairs(entry.subs or {}) do
          entity_of[sub.id] = entry.entity
          entity_of[sub.follower] = entry.entity
        end
      end
    end
    local entity = entity_of[id]
    if not (entity and entity.valid and (entity.type == "assembling-machine" or entity.type == "furnace")) then
      return true
    end
    local box = entity.bounding_box
    local area = { { box.left_top.x - 3, box.left_top.y - 3 }, { box.right_bottom.x + 3, box.right_bottom.y + 3 } }
    for _, inserter in pairs(entity.surface.find_entities_filtered({ area = area, type = "inserter" })) do
      if inserter.pickup_target == entity then
        return true
      end
    end
    for _, loader in pairs(entity.surface.find_entities_filtered({ area = area, type = { "loader", "loader-1x1" } })) do
      if loader.loader_container == entity and loader.loader_type == "input" then
        return true
      end
    end
    return false
  end
  local stages = {}
  stages[#stages + 1] = function()
    -- Pass 0, the gravest of all: an ingredient that nothing in the design gives at all, no supply and no machine making it (the electric furnaces of
    -- purple science that were never brought). That is said first, whatever else the machine also waits for (the rails it waited for came from
    -- machines that stood still because the science did).
    local available = {}
    for _, node in pairs(graph.nodes) do
      if node.kind == "source" then
        for item, rate in pairs(node.spec.items or {}) do
          if rate > 0 then
            available[item] = true
          end
        end
      end
    end
    for item in pairs(producers_of) do
      available[item] = true
    end
    for _, id in ipairs(machine_ids) do
      local machine = graph.machines[id]
      if machine and under(id) and not diagnosis[id] then
        local missing = {}
        for item in pairs(machine.inputs or {}) do
          if not available[item] then
            missing[#missing + 1] = item
          end
        end
        if #missing > 0 then
          table.sort(missing)
          diagnosis[id] = { kind = "missing", item = missing[1], items = missing, root = missing }
        end
      end
    end
    return true
  end
  stages[#stages + 1] = function()
    -- Pass 0b, the scarcest ingredient: what the whole design could make of each item at full speed, against what all its machines would use of it.
    -- A machine that waits is told of the ingredient that is shortest in that sense, when it is short at all and shorter than the one the solving
    -- named (the late purple science makers named the rails, of which the design makes more than it uses, when one furnace maker could not make a
    -- third of the electric furnaces they need). Only where those makers all work at full speed: then more of them are wanted, and how many is said.
    local supplied = {}
    for _, node in pairs(graph.nodes) do
      if node.kind == "source" then
        for item, rate in pairs(node.spec.items or {}) do
          if rate > 0 then
            supplied[item] = true
          end
        end
      end
    end
    local made, used = {}, {}
    for _, id in ipairs(machine_ids) do
      local machine = graph.machines[id]
      if machine then
        for item, amount in pairs(machine.outputs or {}) do
          made[item] = (made[item] or 0) + machine.max * amount * (machine.bonus or 1)
        end
        for item, amount in pairs(machine.inputs or {}) do
          used[item] = (used[item] or 0) + machine.max * amount
        end
      end
    end
    local function share(item)
      if supplied[item] or not used[item] or used[item] <= 0 then
        return math.huge
      end
      return (made[item] or 0) / used[item]
    end
    for _, id in ipairs(machine_ids) do
      local machine, result = graph.machines[id], solution.machines[id]
      if machine and under(id) and not diagnosis[id] then
        local kind, named = tostring(result.limited_by or ""):match("^(%a+):(.+)$")
        if kind == "input" then
          local scarcest, lowest = nil, 0.98
          for _, item in ipairs(sorted(machine.inputs or {})) do
            local value = share(item)
            if value < lowest then
              scarcest, lowest = item, value
            end
          end
          if scarcest and scarcest ~= named and lowest < share(named) * 0.9 then
            local makers = producers_of[scarcest] or {}
            local said = too_few(id, scarcest, makers)
            if said then
              diagnosis[id] = said
            end
          end
        end
      end
    end
    return true
  end
  stages[#stages + 1] = function()
    -- Pass 1, the root causes: an item that is put on a belt that ends in a dead end and that nothing takes (it can only pile up and fill the belt, however
    -- little the machine could do otherwise), and a machine whose output is limited by a belt that ends in a dead end.
    -- (a few machines a step: see CHUNK)
    local last = math.min(#machine_ids, cursor + CHUNK - 1)
    for number = cursor, last do
      local id = machine_ids[number]
      local result = solution.machines[id]
      local machine = graph.machines[id]
      if machine and under(id) then
        local mine, fluid_stuck = {}, false
        for item in pairs(machine.outputs) do
          local dead, takes, _, is_fluid, region = trace(id, item)
          if dead and not takes then
            mine[item] = true
            for edge in pairs(region) do
              clogged[edge] = clogged[edge] or {}
              clogged[edge][item] = true
            end
            fluid_stuck = fluid_stuck or is_fluid
            stuck_items[item] = true
          end
        end
        -- (a machine that has no inserter or loader to take what it makes out: it fills up and stops. That is its trouble, not what it waits for;
        -- a robot frame maker without an output inserter was said to wait for batteries)
        local made = {}
        for item in pairs(machine.outputs) do
          if not prototypes.fluid[item] then
            made[item] = true
          end
        end
        if next(made) and result and (result.crafts or 0) < (result.max or 0) * 0.95 and not takes_out(id) then
          diagnosis[id] = { kind = "no_output", item = sorted(made)[1], items = sorted(made), root = sorted(made) }
        elseif next(mine) then
          local at = {}
          for item in pairs(mine) do
            local _, _, _, _, _, _, _, ends = trace(id, item)
            for _, place in ipairs(ends) do
              if #at < 3 then
                at[#at + 1] = place
              end
            end
          end
          diagnosis[id] = { kind = "stuck", items = sorted(mine), item = sorted(mine)[1], root = sorted(mine), fluid = fluid_stuck, at = at }
        end
      end
    end
    cursor = last + 1
    if cursor <= #machine_ids then
      return false
    end
    cursor = 1
    return true
  end
  stages[#stages + 1] = function()
    -- The lane a machine puts something on is full: what flows along it is as much as a lane carries (more machines making for one lane than it takes,
    -- say). Whatever fills it, by the items that make at least a fifth of the flow, is the cause for the machine and for everything that waits on it.
    -- Looked at for every output of a machine that is held back, whatever the solver gives as its limit: a machine that is said to wait for an input
    -- is often the one that cannot get rid of its product.
    local function lane_full(id)
      local machine = graph.machines[id]
      local own = sorted(machine.outputs)[1]
      for _, node in ipairs(nodes_of[id] or {}) do
        if node.kind == "drop" and node.spec.machine == id then
          local lane, edge = solution.lanes[node.spec.to], graph.edges[node.spec.to]
          local capacity = edge and edge.capacity
          if lane and capacity and capacity > 0 and capacity < 1e5 then
            local total, shares = 0, {}
            for name, flow in pairs(lane.flow or {}) do
              total = total + flow
              shares[#shares + 1] = { name = name, flow = flow }
            end
            if total >= capacity * 0.9 then
              local others, mine = {}, nil
              for _, share in ipairs(shares) do
                if share.flow >= total * 0.2 then
                  if share.name ~= own then
                    others[#others + 1] = share.name
                  else
                    mine = share.name
                  end
                end
              end
              table.sort(others)
              -- (and where the machine puts onto that lane: the line of the machine status goes there, to the belt, not to the machines along it)
              return #others > 0 and others or { mine or own }, node.spec.at, belt_name(node.spec.to)
            end
          end
        end
      end
      return nil
    end
    -- (an inserter that hands a machine's product straight to another machine moves it over a lane as fast as it swings, see flow_graph.prepare: that
    -- lane full is the inserter too slow, not a belt that is full)
    local function hands_full(id)
      local at, name, item = {}, nil, nil
      for _, node in ipairs(nodes_of[id] or {}) do
        if node.kind == "drop" and node.spec.machine == id and node.spec.at and tostring(node.spec.to):sub(1, 4) == "hand" then
          local lane, edge = solution.lanes[node.spec.to], graph.edges[node.spec.to]
          local total = 0
          for _, flow in pairs(lane and lane.flow or {}) do
            total = total + flow
          end
          if edge and edge.capacity and edge.capacity > 0 and total >= edge.capacity * 0.9 then
            if #at < 3 then
              at[#at + 1] = node.spec.at
            end
            name = name or node.spec.inserter
            item = item or (lane and sorted(lane.flow or {})[1])
          end
        end
      end
      return #at > 0 and { at = at, inserter = name, item = item } or nil
    end
    for _, id in ipairs(machine_ids) do
      if graph.machines[id] and under(id) and not diagnosis[id] then
        local full, put_at, belt = lane_full(id)
        local hands = full and hands_full(id)
        local result = solution.machines[id]
        local kind = tostring(result and result.limited_by or ""):match("^(%a+):")
        if hands and kind == "output" then
          diagnosis[id] = { kind = "inserter", out = true, item = hands.item or full[1], at = hands.at, inserter = hands.inserter }
        elseif full then
          diagnosis[id] = { kind = "lane_full", item = full[1], items = full, root = full, at = put_at and { put_at } or nil, belt = belt }
        end
      end
    end
    return true
  end
  stages[#stages + 1] = function()
    -- The machines each held-back machine really depends on, whatever is said of it: the makers that bring it what it waits for (by its belts and
    -- inserters), or the takers of what cannot leave it. The overlay points along these (see root_cause.lua); without them it went by the recipes of the
    -- whole design, and pointed at a machine of another part of it.
    -- (a few machines a step: see CHUNK)
    local last = math.min(#machine_ids, cursor + CHUNK - 1)
    for number = cursor, last do
      local id = machine_ids[number]
      local result = solution.machines[id]
      if graph.machines[id] and under(id) then
        local kind, item = tostring(result.limited_by or ""):match("^(%a+):(.+)$")
        if kind == "input" then
          links_of[id] = ids(upstream(id, item))
        elseif kind == "output" then
          local _, _, _, _, _, takers = trace(id, item)
          takers[id] = nil
          links_of[id] = ids(takers)
        end
      end
    end
    cursor = last + 1
    if cursor <= #machine_ids then
      return false
    end
    cursor = 1
    return true
  end
  stages[#stages + 1] = function()
    -- A machine that waits for an item that passes it by on the belt it takes from: its inserters are what is too slow (more of it is there than
    -- they bring), not the machines that make it.
    for _, id in ipairs(machine_ids) do
      local result = solution.machines[id]
      local kind, item = tostring(result.limited_by or ""):match("^(%a+):(.+)$")
      if graph.machines[id] and under(id) and not diagnosis[id] and kind == "input" then
        local at, name, passing = {}, nil, false
        local carried, counted = 0, {}
        for _, node in ipairs(nodes_of[id] or {}) do
          -- (only inserters whose lane carries the item: not the one that hands the machine something else, gears from the machine beside it)
          local before = node.kind == "tap" and solution.lanes[node.spec.from]
          local carries = before and (((before.flow or {})[item] or 0) > 0.001 or ((before.up_to or {})[item] or 0) > 0.001)
          if node.kind == "tap" and node.spec.machine == id and node.spec.at and (not node.spec.only or node.spec.only[item]) and carries then
            -- (more of it there than the inserter takes: passing on, or piling up where the belt ends, as at the last machine of a main belt)
            local after = solution.lanes[node.spec.to]
            if after and ((((after.flow or {})[item]) or 0) > 0.01 or (((after.up_to or {})[item]) or 0) > 0.01) then
              passing = true
            end
            -- (handed straight from another machine: all it brings is taken, and the inserter swinging as fast as it can is the sign instead)
            if tostring(node.spec.from):sub(1, 4) == "hand" and node.spec.rate and ((before.flow or {})[item] or 0) >= node.spec.rate * 0.9 then
              passing = true
            end
            local known = false
            for _, place in ipairs(at) do
              known = known or (place.x == node.spec.at.x and place.y == node.spec.at.y)
            end
            if not known and #at < 3 then
              at[#at + 1] = node.spec.at
            end
            name = name or node.spec.inserter
            -- (each inserter once: it has a tap on each lane)
            local group = node.spec.group or (node.spec.at.x .. "," .. node.spec.at.y)
            if not counted[group] then
              counted[group] = true
              carried = carried + (node.spec.rate or math.huge)
            end
          end
        end
        -- (and only when they cannot carry what the machine needs at full speed: the blue science, whose inserters could bring twenty times the
        -- engines it uses, waited because there were too few engines, which could be seen further along the belt only as what could arrive)
        local machine = graph.machines[id]
        local needed = machine.max * (machine.inputs[item] or 0)
        if passing and #at > 0 and carried < needed * 0.98 then
          diagnosis[id] = { kind = "inserter", item = item, at = at, inserter = name }
        end
      end
    end
    return true
  end
  stages[#stages + 1] = function()
    -- A machine that waits for an item that a belt brings at all it can carry: the belt is what is too slow (a furnace stack on a yellow belt that
    -- wants a red one). Gone back along the lanes it takes from: a lane at its capacity, mostly of this item, and before it something that could give
    -- more (a supply, or makers held back by what they put on it). The machine is told of the belt, and its line goes to where the item runs out on
    -- it (the last spot the item still reaches), not to the machines along it: their mixture of states hid that the belt was the trouble.
    for _, id in ipairs(machine_ids) do
      local result = solution.machines[id]
      local kind, item = tostring(result.limited_by or ""):match("^(%a+):(.+)$")
      if graph.machines[id] and under(id) and not diagnosis[id] and kind == "input" and not prototypes.fluid[item] then
        local queue, seen, head = {}, {}, 1
        for _, node in ipairs(nodes_of[id] or {}) do
          if node.kind == "tap" and node.spec.machine == id and (not node.spec.only or node.spec.only[item]) then
            queue[#queue + 1] = node.spec.from
          end
        end
        local runs_out, full_edge
        while head <= #queue and not full_edge do
          local edge = queue[head]
          head = head + 1
          if edge and not seen[edge] then
            seen[edge] = true
            local flow = solution.lanes[edge] and solution.lanes[edge].flow or {}
            local mine = flow[item] or 0
            if not runs_out and mine > 0.01 and place_of[edge] then
              runs_out = place_of[edge]
            end
            local full, total = at_capacity(edge)
            if full and mine >= total * 0.5 and belt_name(edge) then
              full_edge = edge
            end
            for _, node in ipairs(writers[edge] or {}) do
              for _, input in ipairs(inputs_of(node)) do
                queue[#queue + 1] = input
              end
            end
          end
        end
        if full_edge then
          local makers, supplied = upstream(id, item)
          local more = supplied
          for maker in pairs(makers) do
            more = more or (maker ~= id and blocked(maker, item))
          end
          if more then
            diagnosis[id] = { kind = "belt", item = item, belt = belt_name(full_edge), root = { item },
              at = { runs_out or place_of[full_edge] or { x = segment_of(full_edge).x, y = segment_of(full_edge).y } } }
          end
        end
      end
    end
    return true
  end
  stages[#stages + 1] = function()
    -- A machine that does only as much as is used of what it makes: every product goes to machines that work at full speed (or that do only as much as is
    -- used themselves), and none to a drain (which would take any amount). Nothing is wrong with it: faster, it would only fill its belts (the
    -- transport belts of the green science, made at 42% because the science takes no more, were said to be held up).
    for _ = 1, 8 do
      local changed = false
      for _, id in ipairs(machine_ids) do
        local machine = graph.machines[id]
        -- (also one whose lane is full of its own product: a lane full because more is made than its takers use, rails for purple science, is
        -- doing as much as is used, not held up)
        local own_full = diagnosis[id] and diagnosis[id].kind == "lane_full" and #(diagnosis[id].items or {}) == 1
          and machine and machine.outputs[diagnosis[id].items[1]] ~= nil
        if machine and under(id) and (not diagnosis[id] or own_full) then
          local fine, any = true, false
          for item in pairs(machine.outputs) do
            local _, _, _, _, _, takers, drained = trace(id, item)
            if drained then
              fine = false
            end
            for taker in pairs(takers) do
              if taker ~= id then
                any = true
                -- (a taker that waits for something else, inserters for the green science say, takes no more of this however much is made: the
                -- transport belts made beside them were said to be held up by the end of their belt)
                local taker_kind, taker_item = tostring(solution.machines[taker] and solution.machines[taker].limited_by or ""):match("^(%a+):(.+)$")
                local held_out = diagnosis[taker] and (diagnosis[taker].kind == "stuck" or diagnosis[taker].kind == "lane_full"
                  or diagnosis[taker].kind == "output_dead_end" or diagnosis[taker].kind == "consumer_blocked")
                local elsewhere = taker_kind == "input" and taker_item ~= item and not held_out
                if under(taker) and not (diagnosis[taker] and diagnosis[taker].kind == "demand") and not elsewhere then
                  fine = false
                end
              end
            end
          end
          if fine and any then
            diagnosis[id] = { kind = "demand", item = sorted(machine.outputs)[1] }
            changed = true
          end
        end
      end
      if not changed then
        break
      end
    end
    return true
  end
  stages[#stages + 1] = function()
    -- A machine that cannot get rid of what it makes, while machines it goes to wait for just that: what is between them is too slow, the inserters
    -- that take it out of the machine (it was put on the machine itself, which was not at full speed either).
    local function waits_for(taker, item)
      local result = solution.machines[taker]
      -- (a taker whose own products cannot leave, its lane full of circuits say, is not short of this, whatever the solving says it waits for)
      local known = diagnosis[taker] and diagnosis[taker].kind
      return result and result.limited_by == "input:" .. item and under(taker)
        and not (known == "demand" or known == "stuck" or known == "lane_full" or known == "output_dead_end" or known == "consumer_blocked")
    end
    -- (the lane the inserter puts it on has room: a lane full of something else is what holds it up then, not the inserter)
    local function room_after(node)
      local lane, edge = solution.lanes[node.spec.to], graph.edges[node.spec.to]
      local capacity = edge and edge.capacity
      if not (lane and capacity and capacity > 0 and capacity < 1e5) then
        return true
      end
      local total = 0
      for _, flow in pairs(lane.flow or {}) do
        total = total + flow
      end
      return total < capacity * 0.8
    end
    for _, id in ipairs(machine_ids) do
      local result = solution.machines[id]
      local kind, item = tostring(result.limited_by or ""):match("^(%a+):(.+)$")
      if graph.machines[id] and under(id) and not diagnosis[id] and kind == "output" then
        -- (or it goes to a drain, which would take any amount: the belt is not full, that was looked at before, so the inserters are what is slow)
        local dead, _, piled, _, _, takers, drained = trace(id, item)
        local starved = drained
        -- (its way ends where other items pile up: the belt is clogged with those, which is the trouble, not the inserter; copper put on the gears' belt)
        for other in pairs(dead and piled or {}) do
          if other ~= item then
            starved = false
            takers = {}
          end
        end
        for taker in pairs(takers) do
          starved = starved or (taker ~= id and waits_for(taker, item))
        end
        if starved then
          local at, name = {}, nil
          local carried, counted = 0, {}
          for _, node in ipairs(nodes_of[id] or {}) do
            if node.kind == "drop" and node.spec.machine == id and node.spec.at and (not node.spec.only or node.spec.only[item]) and room_after(node) then
              local known = false
              for _, place in ipairs(at) do
                known = known or (place.x == node.spec.at.x and place.y == node.spec.at.y)
              end
              if not known and #at < 3 then
                at[#at + 1] = node.spec.at
              end
              name = name or node.spec.inserter
              local group = node.spec.group or (node.spec.at.x .. "," .. node.spec.at.y)
              if not counted[group] then
                counted[group] = true
                carried = carried + (node.spec.rate or math.huge)
              end
            end
          end
          local machine = graph.machines[id]
          local made = machine.max * (machine.outputs[item] or 0) * (machine.bonus or 1)
          if #at > 0 and carried < made * 0.98 then
            diagnosis[id] = { kind = "inserter", out = true, item = item, at = at, inserter = name }
          end
        end
      end
    end
    return true
  end
  stages[#stages + 1] = function()
    -- A machine said to wait for an item whose makers cannot get rid of it (the solving holds them back by that very item) is not short of it: the
    -- item is there, more than it takes. What holds both back then can be its own way out: the inserters that take its product out carry less than
    -- it would make, and are at their limit (one fast inserter for a rail maker). Those inserters are the cause, and the makers of the item are held
    -- back by this machine, not by their belt.
    local function cannot_leave(maker, item)
      local said = solution.machines[maker]
      return said and said.limited_by == "output:" .. item and under(maker)
    end
    local slow_out = {}
    for _, id in ipairs(machine_ids) do
      local result = solution.machines[id]
      local kind, item = tostring(result.limited_by or ""):match("^(%a+):(.+)$")
      local machine = graph.machines[id]
      if machine and under(id) and not diagnosis[id] and kind == "input" then
        local makers, stuck = 0, 0
        for maker in pairs(upstream(id, item)) do
          if maker ~= id then
            makers = makers + 1
            if cannot_leave(maker, item) then
              stuck = stuck + 1
            end
          end
        end
        if makers > 0 and stuck == makers then
          for product, per in pairs(machine.outputs) do
            local at, name, carried, counted = {}, nil, 0, {}
            for _, node in ipairs(nodes_of[id] or {}) do
              if node.kind == "drop" and node.spec.machine == id and node.spec.at and (not node.spec.only or node.spec.only[product]) then
                if #at < 3 then
                  at[#at + 1] = node.spec.at
                end
                name = name or node.spec.inserter
                local group = node.spec.group or (node.spec.at.x .. "," .. node.spec.at.y)
                if not counted[group] then
                  counted[group] = true
                  carried = carried + (node.spec.rate or math.huge)
                end
              end
            end
            local each = (per or 0) * (machine.bonus or 1)
            local made, now = machine.max * each, (result.crafts or 0) * each
            -- (they carry less than it would make, and as much as it makes now: they are what it waits for)
            if #at > 0 and carried < made * 0.98 and now >= carried * 0.95 then
              diagnosis[id] = { kind = "inserter", out = true, item = product, at = at, inserter = name }
              slow_out[item] = slow_out[item] or {}
              slow_out[item][id] = product
              break
            end
          end
        end
      end
    end
    -- (the makers: held back by what takes their item, when every machine that takes it and is held back is held back by its way out)
    for item, consumers in pairs(slow_out) do
      for _, maker in ipairs(machine_ids) do
        if not diagnosis[maker] and cannot_leave(maker, item) then
          local _, _, _, _, _, takers = trace(maker, item)
          local all, roots, linked = true, {}, {}
          for taker in pairs(takers) do
            if taker ~= maker then
              if consumers[taker] then
                roots[consumers[taker]] = true
                linked[taker] = true
              elseif under(taker) then
                all = false
              end
            end
          end
          if all and next(linked) then
            diagnosis[maker] = { kind = "consumer_blocked", item = item, root = sorted(roots), links = ids(linked) }
          end
        end
      end
    end
    return true
  end
  stages[#stages + 1] = function()
    -- Pass 2, what depends on them, a few rounds (a chain of machines): a machine that waits for an item whose makers are held up themselves, and a
    -- machine that cannot get rid of an item because every machine that takes it is held up.
    for _ = 1, 5 do
      for _, id in ipairs(machine_ids) do
        local result = solution.machines[id]
        local kind, item = tostring(result.limited_by or ""):match("^(%a+):(.+)$")
        if graph.machines[id] and under(id) and not diagnosis[id] and kind == "output" then
          local _, _, _, _, _, takers = trace(id, item)
          local count, roots, all, none_held = 0, {}, true, true
          for taker in pairs(takers) do
            if taker ~= id then
              count = count + 1
              none_held = none_held and not under(taker)
              if diagnosis[taker] and diagnosis[taker].root then
                for _, name in ipairs(diagnosis[taker].root) do
                  roots[name] = true
                end
              else
                all = false
              end
            end
          end
          if count > 0 and all then
            diagnosis[id] = { kind = "consumer_blocked", item = item, root = sorted(roots), links = ids(takers) }
          elseif count > 0 and none_held then
            -- (the machines that take it work as they can: it makes more than they use)
            diagnosis[id] = { kind = "surplus", item = item, root = { item } }
          end
        elseif graph.machines[id] and under(id) and not diagnosis[id] and kind == "input" then
          -- The lane the machine takes the item from runs through a region filled with what cannot leave: that is what holds it up (the item is
          -- missing because the lane is full of something else, not because nothing makes it).
          local clog_root
          for _, node in ipairs(nodes_of[id] or {}) do
            if node.kind == "tap" and node.spec.machine == id and node.spec.from and clogged[node.spec.from] then
              local list = {}
              for stuck in pairs(clogged[node.spec.from]) do
                if stuck ~= item then
                  list[#list + 1] = stuck
                end
              end
              if #list > 0 then
                table.sort(list)
                clog_root = list
                break
              end
            end
          end
          local makers, held, root = 0, 0, nil
          local connected = upstream(id, item)
          for maker in pairs(connected) do
            if maker ~= id then
              makers = makers + 1
              if diagnosis[maker] and diagnosis[maker].kind ~= "demand" then
                held = held + 1
                root = root or diagnosis[maker].root
              elseif blocked(maker, item) then
                held = held + 1
              end
            end
          end
          if clog_root then
            diagnosis[id] = { kind = "supplier_blocked", item = item, producers = held, root = clog_root, links = ids(connected) }
          elseif makers > 0 and held == makers then
            diagnosis[id] = { kind = "supplier_blocked", item = item, producers = held, root = root, links = ids(connected) }
          elseif makers > 0 and held == 0 then
            diagnosis[id] = too_few(id, item, connected)
          end
        end
      end
    end
    return true
  end
  stages[#stages + 1] = function()
    -- What is left of the machines held back by a product that has nowhere to go: the belt it is put on ends where nothing takes anything.
    for _, id in ipairs(machine_ids) do
      local result = solution.machines[id]
      local kind, item = tostring(result.limited_by or ""):match("^(%a+):(.+)$")
      if graph.machines[id] and under(id) and not diagnosis[id] and kind == "output" then
        local dead, takes, piled, is_fluid, _, takers, _, ends = trace(id, item)
        -- (a machine further along waits for this very item: it is made, and wanted, but the lane it goes on cannot carry it all there. The lane is
        -- full, not a dead end; six rail makers on one lane of a yellow belt, which carries 7.5 rails a second, for science that wants 8.6)
        local wanted_on = false
        for taker in pairs(takes and takers or {}) do
          local taker_result = solution.machines[taker]
          local said = diagnosis[taker]
          if taker ~= id and taker_result and taker_result.limited_by == "input:" .. item and not (said and said.item and said.item ~= item) then
            wanted_on = true
          end
        end
        -- (and when every machine that takes it waits for something else that is short, it does as much as is used: the rails piled up because the
        -- science stood still for its furnaces)
        local others_short, any_taker = true, false
        for taker in pairs(takes and takers or {}) do
          if taker ~= id then
            any_taker = true
            local said = diagnosis[taker]
            -- (each taker works at full speed, or waits for something else that is short: none of them wants more of this)
            local waits_elsewhere = said and said.item and said.item ~= item and (said.kind == "short" or said.kind == "missing")
            if not (waits_elsewhere or not under(taker)) then
              others_short = false
            end
          end
        end
        if wanted_on then
          diagnosis[id] = { kind = "lane_full", item = item, items = { item }, root = { item } }
        elseif any_taker and others_short then
          diagnosis[id] = { kind = "demand", item = item }
        elseif dead then
          local culprits = {}
          for other in pairs(piled) do
            if stuck_items[other] then
              culprits[other] = true
            end
          end
          local all = next(culprits) and culprits or next(piled) and piled or next(stuck_items) and stuck_items or { [item] = true }
          diagnosis[id] = { kind = "output_dead_end", item = item, items = sorted(piled), root = sorted(all), fluid = is_fluid, at = { ends[1], ends[2] } }
        end
      end
    end
    return true
  end
  stages[#stages + 1] = function()
    -- Last: a machine whose product goes only to machines that do as much as is used (found in the passes above) or that work at full speed does
    -- as much as is used too (the iron sticks for rail makers that waited for science that waited for its furnaces). Until nothing changes.
    for _ = 1, 8 do
      local changed = false
      for _, id in ipairs(machine_ids) do
        local result = solution.machines[id]
        local kind = tostring(result.limited_by or ""):match("^(%a+):")
        if graph.machines[id] and under(id) and not diagnosis[id] and kind == "output" then
          local fine, any = true, false
          for item in pairs(graph.machines[id].outputs) do
            local _, takes, _, _, _, takers, drained = trace(id, item)
            if drained then
              fine = false
            end
            for taker in pairs(takes and takers or {}) do
              if taker ~= id then
                any = true
                local said = diagnosis[taker]
                if under(taker) and not (said and said.kind == "demand") then
                  fine = false
                end
              end
            end
          end
          if fine and any then
            diagnosis[id] = { kind = "demand", item = sorted(graph.machines[id].outputs)[1] }
            changed = true
          end
        end
      end
      if not changed then
        break
      end
    end
    return true
  end
  local self = { diagnosis = diagnosis, links_of = links_of }
  local current = 1
  function self.step()
    if current <= #stages and stages[current]() then
      current = current + 1
    end
    return current > #stages
  end
  return self
end

return diagnose
