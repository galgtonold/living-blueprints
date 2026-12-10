-- Why each machine does less than it could, read from the solution of the flow graph (core/flow.lua): one rule for every machine, in place of
-- patterns matched one layout at a time.
--
-- Every limit of the design has a slack in the solution: an inserter hand group moves at most its rate, a belt lane carries at most its
-- capacity, a machine crafts at most its speed, and a lane can take on only what the nodes after it take away (the solver's `room`). A limit with
-- no slack left is tight. A machine held back is either short of an ingredient (every inserter that could bring more of it is at its rate, or
-- already takes all of it that arrives) or cannot get rid of a product (every inserter that takes it out is at its rate, or the lane it puts it
-- on has no room). From there the cause is followed along the belts to the limits that are tight in themselves, the roots:
--   short of X:  back along the lane: a full lane, an inserter of a maker at its rate, a maker at its full speed (too few makers), what holds a
--                maker back that is itself held back, a supply from outside, or nothing that brings X at all (missing).
--   no room:     on along the lane: a full lane with room after it, a dead end, an inserter of a taker at its rate, what holds a taker back,
--                or a taker at its full speed: then the machine does as much as is used (demand), which is no fault.
-- A machine's cause is the set of its roots; a solve that did not settle marks them as approximate.
--
-- Pure Lua, no game API: the mod uses it (runtime/flow/flow_graph.lua) and so do the tools that check it against the cause oracle offline
-- (tools/flow/cause_bench.py).
local cause = {}

local TIGHT = 0.03   -- within this share of a limit counts as at it
local HELD = 0.95    -- a machine below this share of its full speed is held back
cause.HELD = HELD    -- (the one threshold: the report, the figures and the overview use it too)
local EPS = 1e-6
local WALK_STEPS = 20000 -- (past this many steps of one explain a walk cut by a loop is kept all the same: see why_less)
local UNLIMITED = 1000 -- (a supply of this much a second or more gives whatever is asked)

-- The lanes a node reads and the lanes it writes (as core/flow.lua's node_edges; a copy of its own, local to the walks below, which call it
-- for every node they pass: with the shared one the slow design's figures went over their tick budget now and then, see params_test.py).
local function ends_of(node)
  local spec = node.spec
  local kind = node.kind
  if kind == "source" then
    return {}, { spec.out }
  elseif kind == "sink" then
    return { spec.from }, {}
  elseif kind == "splitter" then
    return { spec.from }, { spec.to[1], spec.to[2] }
  elseif kind == "merge" then
    return { spec.main, spec.side }, { spec.to }
  elseif kind == "join" then
    return { spec.a, spec.b }, { spec.to }
  end
  return { spec.from }, { spec.to }
end

-- A stepper: `step(count)` goes through the next `count` machines of a pass (two passes, see pass below) and says whether all is done, then
-- `result` is { machine id = { roots, demand, approximate, unexplained, short, stuck } } for every machine held back. Made, it builds the index
-- of the graph (a pass over its nodes); in the game the steps fall on ticks of their own.
function cause.explainer(graph, result)
  local lanes = result.lanes or {}
  local solved = result.machines or {}
  local approximate = false
  -- (a drop held back in a queue along a backed-up lane, see flow.forward: its lane is the one where the queue ends, full there)
  local queue_lane = {}
  for _, note in ipairs(result.notes or {}) do
    if note.kind == "unsettled" then
      approximate = true
    elseif note.kind == "queue" then
      queue_lane[note.drop] = note.lane
    end
  end

  -- (nothing held back: nothing to explain, and no index to build)
  local any_held = false
  for _, m in pairs(solved) do
    if (m.max or 0) > 0 and (m.crafts or 0) < m.max * HELD then
      any_held = true
      break
    end
  end
  if not any_held then
    return { step = function() return true end, result = {} }
  end

  -- Who writes and reads each lane, the taps and drops of each machine, and how much each inserter hand group moves.
  local writers, readers, taps, drops, groups = {}, {}, {}, {}, {}
  -- The drops of machine `id` that can carry `item`: a drop for some things only (a fluid's way out of a machine into its pipes, a filtered
  -- one) is no way out for the rest, and an inserter carries no fluid.
  local function drops_for(id, item)
    local fluid = (graph.fluids and graph.fluids[item]) or false
    for _, drop in ipairs(drops[id] or {}) do
      local spec = graph.nodes[drop].spec
      fluid = fluid or (spec.fluid and spec.only and spec.only[item]) or false
    end
    local list = {}
    for _, drop in ipairs(drops[id] or {}) do
      local spec = graph.nodes[drop].spec
      if (spec.only == nil and not fluid) or (spec.only and spec.only[item] and (spec.fluid or not fluid)) then
        list[#list + 1] = drop
      end
    end
    return list
  end
  local order = graph.order or {}
  if #order == 0 then
    for id in pairs(graph.nodes) do
      order[#order + 1] = id
    end
    table.sort(order)
  end
  local function flow_of(lane, item)
    local l = lanes[lane]
    if not l then
      return 0
    end
    if item then
      return (l.flow or {})[item] or 0
    end
    return l.total or 0
  end
  for _, id in ipairs(order) do
    local node = graph.nodes[id]
    if node then
      local ins, outs = ends_of(node)
      for _, lane in ipairs(ins) do
        if lane then
          readers[lane] = readers[lane] or {}
          table.insert(readers[lane], id)
        end
      end
      for _, lane in ipairs(outs) do
        if lane then
          writers[lane] = writers[lane] or {}
          table.insert(writers[lane], id)
        end
      end
      local spec = node.spec
      if node.kind == "tap" or node.kind == "drop" then
        local list = node.kind == "tap" and taps or drops
        list[spec.machine] = list[spec.machine] or {}
        table.insert(list[spec.machine], id)
        local key = spec.group or id
        local group = groups[key] or { moved = 0, took = 0, put = 0, rate = 0, side = node.kind == "tap" and "in" or "out", machine = spec.machine,
          at = spec.at, inserter = spec.inserter, members = {} }
        groups[key] = group
        group.members[#group.members + 1] = id
        group.rate = math.max(group.rate, spec.rate or 0)
        -- (one inserter that hands from one machine straight into another is a drop and a tap of one group: what it moves is counted once)
        if node.kind == "tap" then
          group.took = group.took + math.abs(flow_of(spec.from) - flow_of(spec.to))
        else
          group.put = group.put + math.abs(flow_of(spec.to) - flow_of(spec.from))
        end
        group.moved = math.max(group.took, group.put)
      end
    end
  end

  -- (the items some machine of the design takes)
  local taken_anywhere = {}
  for _, machine in pairs(graph.machines) do
    for item in pairs(machine.inputs or {}) do
      taken_anywhere[item] = true
    end
  end
  -- (as the solution found it: a lane of stacks holds less of single items put among them, see core/flow.lua)
  local function capacity(lane)
    local solved = lanes[lane]
    if solved and solved.capacity then
      return solved.capacity
    end
    local edge = graph.edges[lane]
    return edge and edge.capacity or graph.default_capacity or math.huge
  end
  local function hand(lane)
    return tostring(lane):sub(1, 4) == "hand"
  end
  -- (an inserter's hand, from one machine straight into another, is no belt: its rate is the inserter's, found as the inserter)
  local function full(lane)
    local cap = capacity(lane)
    return cap < 1e5 and not hand(lane) and flow_of(lane) >= cap * (1 - TIGHT)
  end
  -- (a lane that can take on no more: the nodes after it take nothing more away)
  local function backed(lane)
    local l = lanes[lane]
    if not l then
      return false
    end
    if l.room ~= nil then
      return l.room <= math.max(EPS, TIGHT * math.min(capacity(lane), math.max(l.total or 0, 1)))
    end
    return full(lane)
  end
  local function group_tight(key)
    local group = groups[key]
    return group and group.rate > 0 and group.moved >= group.rate * (1 - TIGHT)
  end
  local function held(id)
    local m = solved[id]
    return m and (m.max or 0) > 0 and (m.crafts or 0) < m.max * HELD
  end

  local function root(set, r)
    local key = r.kind .. ":" .. tostring(r.key) .. ":" .. tostring(r.item)
    set[key] = set[key] or r
  end
  local function union(set, other)
    for key, r in pairs(other or {}) do
      set[key] = set[key] or r
    end
  end

  -- Where an item goes from a lane, along every way on past machines that do not take it: the first dead end it reaches, { id, lane }, or nil.
  -- (the solving lets items flow on into a dead end, counted lost, and holds back a machine whose product can only go there: no lane on the way
  -- shows a jam)
  local function dead_end_ahead(lane, item)
    local todo, seen_end, steps = { lane }, {}, 0
    while #todo > 0 and steps < 3000 do
      steps = steps + 1
      local here_lane = table.remove(todo, 1)
      if here_lane and not seen_end[here_lane] then
        seen_end[here_lane] = true
        for _, node_id in ipairs(readers[here_lane] or {}) do
          local node = graph.nodes[node_id]
          local spec = node.spec
          if node.kind == "sink" then
            if spec.drain == false and not spec.hand then
              return { id = node_id, lane = here_lane }
            end
          elseif node.kind == "tap" then
            local taker = graph.machines[spec.machine]
            if not (taker and taker.inputs and taker.inputs[item]) then
              todo[#todo + 1] = spec.to
            end
          else
            local _, outs = ends_of(node)
            for _, out in ipairs(outs) do
              todo[#todo + 1] = out
            end
          end
        end
      end
    end
    return nil
  end

  -- The nearest maker of an item back along the belts from a lane, whose belt it is (the line from a machine goes to it), or nil.
  local function maker_before(lane, item)
    local near, back, seen_back = nil, { lane }, {}
    while #back > 0 and not near do
      local here_lane = table.remove(back, 1)
      if here_lane and not seen_back[here_lane] then
        seen_back[here_lane] = true
        for _, node_id in ipairs(writers[here_lane] or {}) do
          local node = graph.nodes[node_id]
          local maker = node.kind == "drop" and graph.machines[node.spec.machine]
          if maker and maker.outputs and maker.outputs[item] then
            near = node.spec.machine
          elseif node.kind ~= "source" then
            local ins = ends_of(node)
            for _, input in ipairs(ins) do
              back[#back + 1] = input
            end
          end
        end
      end
    end
    return near
  end

  -- One pass over the machines. `prior` is what the pass before found each machine short of: whether a taker further on wants more of an
  -- item (see wanted) is read from it, not worked out again inside the walk, which went round and round through rings of machines.
  local function pass(prior, prior_out)
    local sides = {} -- (the ingredients each machine is short of and the products it cannot get rid of, as decided for its roots)
    local roots_of -- (a machine's own roots, defined below: the causes of what is held back further on are found through it)

    -- Why a lane carries no more of an item: back along the belts to what is tight in itself. Gives the roots found and whether something on the
    -- way could give more of it (a supply from outside that gives what is asked, a maker that waits for its products to be taken): then the
    -- lane is not short of it at all, it carries what is taken.
    local lacking_before -- (defined below)
    local why_stuck -- (defined below)
    -- (what a walk back found from a lane is kept and used again by the next machine that comes this way - the machines of a long row walk the
    -- same belts - when it did not depend on the machine it was walked for, nor on where the walk had been)
    -- (a walk cut short by a loop is not kept, as it depends on where it began; but in a design of many loops, belts round and round between
    -- splitters, then almost nothing was kept and the walks of each machine went down every path again: a rocket fuel blueprint's diagnosis
    -- ran for hours. Past WALK_STEPS steps a walk is kept all the same, a little less exact there)
    local impure, walked, walk_steps = 0, {}, 0
    local why_less_walk
    local function why_less(lane, item, seen, depth, target)
      local key = lane and (lane .. "|" .. item)
      if key and walked[key] and not seen[lane] then
        return walked[key][1], walked[key][2]
      end
      local before = impure
      walk_steps = walk_steps + 1
      local set, slack = why_less_walk(lane, item, seen, depth, target)
      if key and (impure == before or walk_steps > WALK_STEPS) then
        walked[key] = { set, slack }
      end
      return set, slack
    end
    why_less_walk = function(lane, item, seen, depth, target)
      local set, slack = {}, false
      if not lane or seen[lane] or depth > 400 then
        impure = impure + 1
        return set, slack
      end
      seen[lane] = true
      if full(lane) then
        -- (full, but mostly of something else that is jammed there - copper on the gears' belt that piles up at its end: what jams it is the
        -- cause, not how fast the belt is)
        local here = lanes[lane] or {}
        local other, most = nil, 0
        for what, rate in pairs(here.flow or {}) do
          if what ~= item and (rate > most or (rate == most and other and what < other)) then
            other, most = what, rate
          end
        end
        if other and most > flow_of(lane, item) then
          -- (where it goes: along every way on, past machines that do not take it, to a dead end, where it piles up - the solving lets
          -- it flow on into the end, counted lost)
          local dead = dead_end_ahead(lane, other)
          if dead then
            -- (and the maker of the item it waits for that puts it on this belt: the line from the machine goes to it, whose belt is clogged)
            local near = maker_before(lane, item)
            root(set, { kind = "dead_end", key = dead.id, item = other, lane = dead.lane, near = near })
            return set, false
          end
        end
        if other and ((here.up_to or {})[item] or 0) <= 1e-9 then
          -- (full of something else, and nothing could bring the item onto it at all: not the belt is too slow, nothing brings it. A science
          -- biochamber whose egg inserter takes from the nutrients' belt was told its belt for eggs carried all it could)
          root(set, { kind = "missing", key = item, item = item })
          return set, false
        end
        root(set, { kind = "lane", key = lane, item = item })
        return set, false
      end
      for _, id in ipairs(writers[lane] or {}) do
        local node = graph.nodes[id]
        local spec = node.spec
        if node.kind == "source" then
          -- (a supply from outside the design that gives a limited amount: one as much as a belt takes is no limit)
          local rate = spec.items and spec.items[item] or 0
          if rate >= UNLIMITED or rate >= capacity(spec.out) * (1 - TIGHT) then
            -- (as much as asked, or as much as its belt carries: what holds it back is the belt, found where it is full)
            slack = true
          elseif rate > 0 then
            root(set, { kind = "supply", key = id, item = item })
          end
        elseif node.kind == "drop" then
          local maker = graph.machines[spec.machine]
          local reach = "all"
          local busy = group_tight(spec.group or id)
          if not busy and maker and held(spec.machine) then
            local theirs = roots_of(spec.machine)
            -- (held back by an inserter of its own: whether a faster one reaches this far, or more makers are needed, is the question. Not when
            -- it is idle, waiting for its products to be taken, nor when a jam or a belt holds it, which lets its whole output through when fixed)
            busy = theirs ~= nil and next(theirs) ~= nil
            for _, r in pairs(theirs or {}) do
              if r.kind ~= "inserter" then
                busy = false
              end
            end
          end
          if target and maker and maker.outputs and maker.outputs[item] and busy then
            -- (what the maker would give more at its full speed goes first to the machines before the target on the belt: when that is not
            -- left over for the target, whatever holds the maker back, too few makers is the target's root; when some is, both)
            impure = impure + 1
            local mm = solved[spec.machine]
            local spare = (mm.max - mm.crafts) * maker.outputs[item] * (maker.bonus or 1)
            local before = lacking_before(spec.to, item, target)
            local tm = solved[target]
            local need = (tm.max - tm.crafts) * ((graph.machines[target].inputs or {})[item] or 1)
            if before then
              if spare <= before * (1 + TIGHT) then
                reach = "none"
              elseif spare < (before + need) * (1 - TIGHT) then
                reach = "part"
              end
            end
          end
          if reach ~= "all" then
            root(set, { kind = "machine", key = spec.machine, item = item })
          end
          if reach == "none" then
            -- (nothing of a faster maker gets this far)
          elseif maker and maker.outputs and maker.outputs[item] then
            -- (one inserter that takes it from the maker and puts it straight into the machine: it is the machine's own inserter that is slow -
            -- when the maker has more to give. A maker short of it itself, a chest filled no faster than it is emptied, passes on its causes)
            local maker_short = false
            if group_tight(spec.group or id) and target and hand(spec.to) and held(spec.machine) then
              local theirs = roots_of(spec.machine)
              local side = sides[spec.machine]
              if theirs ~= nil and next(theirs) and side and next(side.short or {}) then
                maker_short = true
                union(set, theirs)
              end
            end
            if maker_short then
              -- (its causes are this machine's)
            elseif group_tight(spec.group or id) and target and hand(spec.to) then
              root(set, { kind = "inserter", key = spec.group or id, machine = target, side = "in", at = spec.at, item = item })
            elseif group_tight(spec.group or id) then
              root(set, { kind = "inserter", key = spec.group or id, machine = spec.machine, side = "out", at = spec.at, item = item })
            elseif held(spec.machine) then
              local theirs = roots_of(spec.machine)
              if theirs == nil then
                impure = impure + 1
                -- (a ring: what holds it is found where the ring was entered)
              elseif not next(theirs) or (sides[spec.machine] and next(sides[spec.machine].stuck or {}) and not next(sides[spec.machine].short or {})) then
                -- (it waits for its products to be taken - takers that do as much as is used, or that cannot get rid of their own: it could give
                -- more, and what holds those takers is no shortage of this)
                slack = true
              else
                union(set, theirs)
              end
            else
              root(set, { kind = "machine", key = spec.machine, item = item })
            end
          end
          local more, more_slack = why_less(spec.from, item, seen, depth + 1, target)
          union(set, more)
          slack = slack or more_slack
        else
          -- (two lanes joined into one, a side-load onto a lane: what comes in on the side without priority is crowded out when the side with
          -- priority could fill the lane alone - ore side-loaded with priority onto the lane that should bring coal, the coal never gets on)
          local first, second
          if node.kind == "merge" then
            first, second = spec.main, spec.side
          elseif node.kind == "join" then
            if spec.priority == 2 then first, second = spec.b, spec.a else first, second = spec.a, spec.b end
          end
          local crowded = false
          if first and second then
            local could = (lanes[first] or {}).up_to_total or 0
            crowded = could >= capacity(spec.to) * (1 - TIGHT) and ((lanes[first] or {}).up_to or {})[item] == nil
          end
          local ins = ends_of(node)
          for _, input in ipairs(ins) do
            if crowded and input == second then
              -- (what crowds it out, the most of what can come on the side with priority, and the maker of this item on the crowded side, whose
              -- belt it is: the line goes there)
              local by, most = nil, 0
              for what, rate in pairs((lanes[first] or {}).up_to or {}) do
                if rate > most or (rate == most and by and what < by) then
                  by, most = what, rate
                end
              end
              root(set, { kind = "lane", key = spec.to, item = item, by = by, near = maker_before(second, item) })
            else
              local more, more_slack = why_less(input, item, seen, depth + 1, target)
              union(set, more)
              slack = slack or more_slack
            end
          end
        end
      end
      return set, slack
    end

    local DEMAND = { kind = "demand", key = "demand" }
    -- Why a lane can take on no more of an item: on along the belts to what is tight in itself.
    -- (`run`: the first of the full lanes the walk has come along without a break, up to this one)
    why_stuck = function(lane, item, seen, depth, from, passed, run)
      local set = {}
      if not lane or seen[lane] or depth > 400 then
        return set
      end
      seen[lane] = true
      run = full(lane) and (run or lane) or nil
      -- (a lane full of other things than the machine's products: it cannot put them on, whatever takes them further on)
      if full(lane) then
        local own, other = 0, 0
        local outputs = graph.machines[from] and graph.machines[from].outputs or {}
        for what, rate in pairs((lanes[lane] or {}).flow or {}) do
          if outputs[what] then
            own = own + rate
          else
            other = other + rate
          end
        end
        if other > own then
          root(set, { kind = "lane", key = lane, item = item })
          return set
        end
      end
      local after_backed = false
      for _, id in ipairs(readers[lane] or {}) do
        local node = graph.nodes[id]
        local spec = node.spec
        if node.kind == "sink" then
          if spec.drain == false and not spec.hand then
            -- (a jam where something else piles up, or where nothing in the design takes the item: else the end only takes what the takers
            -- before it leave, and the machine does as much as is used)
            local foreign = nil
            local here = lanes[lane] or {}
            for _, vector in ipairs({ here.flow or {}, here.up_to or {} }) do
              for other, rate in pairs(vector) do
                if rate > EPS and not (graph.machines[from] and graph.machines[from].outputs and graph.machines[from].outputs[other]) then
                  -- (a jammed belt carries nothing in the solution: what piles there is what could reach it; named, the first by name)
                  if not foreign or other < foreign then
                    foreign = other
                  end
                end
              end
            end
            if foreign then
              root(set, { kind = "dead_end", key = id, item = foreign, lane = lane })
            elseif not passed then
              root(set, { kind = "dead_end", key = id, item = item, lane = lane })
            else
              root(set, DEMAND)
            end
          end
        elseif node.kind == "tap" then
          local taker = graph.machines[spec.machine]
          if taker and taker.inputs and taker.inputs[item] and spec.machine ~= from then
            -- (a taker of it at full speed, or one that waits for another ingredient: the machine does as much as is used, nothing is wrong with
            -- it. A taker that cannot get rid of what it makes itself - a dead end, a full belt - holds this one up too: its roots, as the pass
            -- before found them, are this one's, and it is told what is at the bottom)
            local theirs = prior and held(spec.machine) and prior[spec.machine]
            local found_before = prior_out and prior_out[spec.machine]
            local short_of_other = false
            for other in pairs(theirs and theirs.short or {}) do
              if other ~= item then
                short_of_other = true
              end
            end
            if theirs and next(theirs.stuck or {}) and not short_of_other and found_before and #found_before.roots > 0 then
              for _, r in ipairs(found_before.roots) do
                root(set, r)
              end
            else
              root(set, DEMAND)
            end
          end
          if backed(spec.to) then
            after_backed = true
            union(set, why_stuck(spec.to, item, seen, depth + 1, from, passed or (taker and taker.inputs and taker.inputs[item] and true), run))
          end
        else
          local _, outs = ends_of(node)
          for _, out in ipairs(outs) do
            if backed(out) then
              after_backed = true
              union(set, why_stuck(out, item, seen, depth + 1, from, passed, run))
            end
          end
        end
      end
      -- (a full lane with nothing found further on that holds it - room after it, or only belts to the end - is the narrow place itself: the
      -- first of the full lanes before it, where it fills up. A side-load that fills a lane was named at the end of the belt, where it had
      -- been full for a long way)
      if full(lane) and not next(set) then
        root(set, { kind = "lane", key = run or lane, item = item })
      end
      return set
    end

    -- Whether a machine further on along a lane that seems to have no room would take more of the item: it waits for it (it is short of it),
    -- so the lane has no room only because it takes what it is given. (The solver's room is what the nodes after a lane take at their crafts
    -- now: a taker short of the item takes all that comes, and the lane then shows none.)
    local function wanted(lane, item, seen, depth)
      if not lane or seen[lane] or depth > 400 then
        return false
      end
      seen[lane] = true
      for _, id in ipairs(readers[lane] or {}) do
        local node = graph.nodes[id]
        local spec = node.spec
        if node.kind == "tap" then
          local taker = graph.machines[spec.machine]
          if taker and taker.inputs and taker.inputs[item] and held(spec.machine) then
            -- (short of it by its own causes, as the pass before found them; in the first pass, by what the solver found it waits for)
            if prior then
              -- (short of several at once, the one the solver found it waits for is what it would take more of)
              local side = prior[spec.machine]
              local count = 0
              for _ in pairs(side and side.short or {}) do
                count = count + 1
              end
              -- (and not one that does as much as is used itself: it waits for its own takers, not for this)
              local idle = prior_out and prior_out[spec.machine] and prior_out[spec.machine].demand
              if side and side.short and side.short[item] and not idle
                  and (count == 1 or tostring((solved[spec.machine] or {}).limited_by) == "input:" .. item) then
                return true
              end
            elseif tostring((solved[spec.machine] or {}).limited_by) == "input:" .. item then
              return true
            end
          end
          if wanted(spec.to, item, seen, depth + 1) then
            return true
          end
        elseif node.kind ~= "sink" then
          local _, outs = ends_of(node)
          for _, out in ipairs(outs) do
            if wanted(out, item, seen, depth + 1) then
              return true
            end
          end
        end
      end
      return false
    end

    -- (a ring of machines that wait for one another is cut where it is entered: what a machine of a ring has is found entering at itself, and is
    -- not kept for the others, so it is the same in whatever order the machines are gone through)
    -- What of an item goes on past a machine: along the belt from where one of its inserters lets it go by, past the machine's other inserters
    -- on the same belt (two inserters on one lane: what the first leaves, the second takes).
    local function beyond(lane, item, machine_id, depth)
      local readers_here = readers[lane] or {}
      if depth < 60 and #readers_here == 1 then
        local node = graph.nodes[readers_here[1]]
        if node.kind == "pass" then
          return beyond(node.spec.to, item, machine_id, depth + 1)
        elseif node.kind == "tap" and node.spec.machine == machine_id then
          return beyond(node.spec.to, item, machine_id, depth + 1)
        end
      end
      return flow_of(lane, item)
    end

    -- What of an item is left over at the ends of the belts from a lane, after every machine on the way has taken its share: what passes a
    -- machine is no surplus when the machines further on use it up (the solver keeps it for them), only what reaches a drain or an end.
    local leftover_known, leftover_cuts, leftover_steps = {}, 0, 0
    local function left_over(lane, item, seen, depth)
      if not lane or depth > 400 then
        return 0
      end
      local key = lane .. "|" .. item
      if leftover_known[key] then
        return leftover_known[key]
      end
      leftover_steps = leftover_steps + 1
      if seen[lane] then
        leftover_cuts = leftover_cuts + 1 -- (round a loop: what is found from here depends on where it was entered, and is not kept)
        return 0
      end
      seen[lane] = true
      local cuts_before = leftover_cuts
      local readers_here = readers[lane] or {}
      local sum = 0
      if #readers_here == 0 then
        sum = flow_of(lane, item)
      end
      for _, node_id in ipairs(readers_here) do
        local node = graph.nodes[node_id]
        if node.kind == "sink" then
          sum = sum + flow_of(lane, item)
        else
          local _, outs = ends_of(node)
          for _, out in ipairs(outs) do
            sum = sum + left_over(out, item, seen, depth + 1)
          end
        end
      end
      if leftover_cuts == cuts_before or leftover_steps > WALK_STEPS then
        leftover_known[key] = sum
      end
      return sum
    end

    -- How much of an item the machines along the belt from a lane, up to (not with) a machine's inserters, lack: what they would take more of if
    -- they had it. A maker's spare goes to them first.
    lacking_before = function(lane, item, machine_id)
      local todo, seen, lack, found = { lane }, {}, 0, false
      local steps = 0
      while #todo > 0 and steps < 2000 do
        steps = steps + 1
        local here = table.remove(todo, 1)
        if here and not seen[here] then
          seen[here] = true
          for _, node_id in ipairs(readers[here] or {}) do
            local node = graph.nodes[node_id]
            local spec = node.spec
            if node.kind == "tap" and spec.machine == machine_id then
              found = true
            else
              if node.kind == "tap" then
                local taker = graph.machines[spec.machine]
                local m2 = solved[spec.machine]
                if taker and m2 and taker.inputs and taker.inputs[item] and held(spec.machine)
                    and tostring(m2.limited_by) == "input:" .. item then
                  lack = lack + (m2.max - m2.crafts) * taker.inputs[item]
                end
              end
              local _, outs = ends_of(node)
              for _, out in ipairs(outs) do
                todo[#todo + 1] = out
              end
            end
          end
        end
      end
      return found and lack or nil
    end

    local memo, visiting, cuts = {}, {}, 0
    roots_of = function(id)
      if memo[id] then
        return memo[id]
      end
      if visiting[id] then
        cuts = cuts + 1
        return nil -- (cut: nothing known of it from here, neither a cause nor that it could give more)
      end
      local cuts_before = cuts
      visiting[id] = true
      local set = {}
      local machine = graph.machines[id]
      local m = solved[id]
      if machine and m and held(id) then
        local starved, blocked = {}, {}
        local short_roots = {}
        for item in pairs(machine.inputs or {}) do
          -- (what it makes itself and gets back, the nutrients a biochamber burns from its own loop: there is as much as it makes, and back along
          -- the loop is the machine itself, which looked like nothing to give more - "missing". Unless the solver found it waits for just that.)
          local own = machine.outputs and machine.outputs[item] and tostring(m.limited_by) ~= "input:" .. item
          if own then
            goto next_input
          end
          -- (short of it: every inserter that could bring more of it is at its rate with more to take (the inserter is the root), or nothing back
          -- along its belt could give more (the roots found there))
          local found, short, any = {}, true, false
          -- (an amount that counts: a share of what it takes at full speed; a trace left over by the solving is none)
          local some = math.max(EPS, TIGHT * (m.max or 0) * (machine.inputs[item] or 1))
          for _, tap in ipairs(taps[id] or {}) do
            local spec = graph.nodes[tap].spec
            local tight = group_tight(spec.group or tap)
            local passes = math.min(beyond(spec.to, item, id, 0), left_over(spec.to, item, {}, 0))
            if passes > some and not tight then
              short = false
            else
              local back, slack = why_less(spec.from, item, {}, 0, id)
              if flow_of(spec.from, item) > EPS or next(back) or slack then
                any = true
              end
              if tight and (slack or passes > some) then
                root(found, { kind = "inserter", key = spec.group or tap, machine = id, side = "in", at = spec.at, item = item })
              elseif slack then
                short = false
              else
                union(found, back)
              end
            end
          end
          if short then
            if not next(found) then
              root(found, { kind = "missing", key = item, item = item })
            end
            starved[item] = taps[id] or {}
            short_roots[item] = found
          end
          ::next_input::
        end
        for item in pairs(machine.outputs or {}) do
          local mine, stuck = {}, true
          for _, drop in ipairs(drops_for(id, item)) do
            local spec = graph.nodes[drop].spec
            local here = queue_lane[drop] or spec.to
            -- (no room: a full lane, or one whose takers take no more - unless a taker further on is short of this very item and takes all it gets)
            -- (one held back in a queue along a backed-up lane waits for its turn: no room for it, whatever the lane shows)
            if not queue_lane[drop] and not group_tight(spec.group or drop) and not full(here) and (not backed(here) or wanted(here, item, {}, 0)) then
              stuck = false
            end
            mine[#mine + 1] = drop
          end
          if stuck and not machine.store then
            blocked[item] = mine
          end
        end
        -- (both sides at their limit: the side whose inserters, all at their rate, allow fewer crafts holds it back; the solver names the input
        -- side on a tie, which made output inserters slower than the machine read as its inputs)
        local function supports(list, amount)
          local seen, rate = {}, 0
          for _, node_id in ipairs(list) do
            local spec = graph.nodes[node_id].spec
            local key = spec.group or node_id
            if not group_tight(key) then
              -- (or the inserter of a maker that hands it over straight, at its rate: the one lane between them is its only writer)
              local feeding = writers[spec.from] or {}
              local before = #feeding == 1 and graph.nodes[feeding[1]]
              if before and before.kind == "drop" and group_tight(before.spec.group or feeding[1]) then
                key = before.spec.group or feeding[1]
              else
                return nil
              end
            end
            if not seen[key] then
              seen[key] = true
              rate = rate + groups[key].rate
            end
          end
          return #list > 0 and rate / math.max(amount, EPS) or nil
        end
        local decided = false
        -- (a product that cannot be put on its belt because the belt is full: more of an ingredient would not help, it only looks short because the
        -- machine takes just what it can get rid of)
        if next(starved) and next(blocked) then
          for item, list in pairs(blocked) do
            for _, drop in ipairs(list) do
              if full(queue_lane[drop] or graph.nodes[drop].spec.to) then
                starved, decided = {}, true
              end
            end
          end
        end
        if next(starved) and next(blocked) and not decided then
          local fewest_in, fewest_out
          for item, list in pairs(starved) do
            local s = supports(list, machine.inputs[item])
            fewest_in = s and math.min(fewest_in or math.huge, s) or fewest_in
          end
          for item, list in pairs(blocked) do
            local s = supports(list, machine.outputs[item])
            fewest_out = s and math.min(fewest_out or math.huge, s) or fewest_out
          end
          if fewest_in and fewest_out then
            if fewest_out < fewest_in * 0.99 then
              starved = {}
              decided = true
            elseif fewest_in < fewest_out * 0.99 then
              blocked = {}
              decided = true
            end
          end
        end
        for item in pairs(starved) do
          union(set, short_roots[item])
        end
        sides[id] = { short = starved, stuck = blocked }
        for item, list in pairs(blocked) do
          local found = {}
          for _, drop in ipairs(list) do
            local spec = graph.nodes[drop].spec
            local lane = queue_lane[drop] or spec.to
            -- (at its rate with room after it, or handing straight into the next machine: the inserter is what is too slow. A belt that ends
            -- reads backed up, but when a taker on it is short of this item and takes all it gets, there is room all the same: the nutrients
            -- of a biochamber's dead-end belt that an egg biochamber waits for)
            if not queue_lane[drop] and group_tight(spec.group or drop) and (not backed(spec.to) or hand(spec.to) or wanted(spec.to, item, {}, 0)) then
              root(found, { kind = "inserter", key = spec.group or drop, machine = id, side = "out", at = spec.at, item = item })
            else
              local further = why_stuck(lane, item, {}, 0, id)
              -- (the belt it puts on is full itself, and only full belts further on are found: named where it puts on, the place to make wider)
              local only_lanes = next(further) ~= nil
              for _, r in pairs(further) do
                if r.kind ~= "lane" then
                  only_lanes = false
                end
              end
              if only_lanes and full(lane) then
                further = {}
                root(further, { kind = "lane", key = lane, item = item })
              end
              union(found, further)
            end
          end
          if #list == 0 then
            root(found, { kind = "dead_end", key = id, item = item })
          end
          union(set, found)
        end
      end
      -- (nothing found on either side: the ingredient the solver found it waits for, followed back for what is tight whatever could give more,
      -- else it is missing - rather than no cause at all)
      if machine and m and held(id) and not next(set) then
        local side, named = tostring(m.limited_by or ""):match("^(%a+):(.+)$")
        if side == "input" and machine.inputs and machine.inputs[named] then
          for _, tap in ipairs(taps[id] or {}) do
            local spec = graph.nodes[tap].spec
            if group_tight(spec.group or tap) then
              root(set, { kind = "inserter", key = spec.group or tap, machine = id, side = "in", at = spec.at, item = named })
            else
              union(set, (why_less(spec.from, named, {}, 0, id)))
            end
          end
          if not next(set) then
            root(set, { kind = "missing", key = named, item = named })
          end
          sides[id] = sides[id] or { short = {}, stuck = {} }
          sides[id].short[named] = taps[id] or {}
        elseif side == "output" and machine.outputs and machine.outputs[named] then
          sides[id] = sides[id] or { short = {}, stuck = {} }
          sides[id].stuck[named] = drops_for(id, named)
          -- (the solver found it cannot get rid of it, though a lane of it still shows a little room: on along each way out)
          for _, drop in ipairs(drops_for(id, named)) do
            local spec = graph.nodes[drop].spec
            if group_tight(spec.group or drop) and (not backed(spec.to) or hand(spec.to)) then
              root(set, { kind = "inserter", key = spec.group or drop, machine = id, side = "out", at = spec.at, item = named })
            else
              union(set, why_stuck(spec.to, named, {}, 0, id))
            end
          end
          if not next(set) then
            -- (nothing on the way jammed: the solver holds it back because what it makes can only go to a dead end)
            for _, drop in ipairs(drops_for(id, named)) do
              local dead = dead_end_ahead(graph.nodes[drop].spec.to, named)
              if dead then
                root(set, { kind = "dead_end", key = dead.id, item = named, lane = dead.lane })
              end
            end
          end
        end
      end
      visiting[id] = nil
      if cuts == cuts_before then
        memo[id] = set
      end
      return set
    end

    local out = {}
    local ids = {}
    for id in pairs(graph.machines) do
      ids[#ids + 1] = id
    end
    table.sort(ids)
    local index = 1
    local self = {}
    -- (the next `count` machines; true when all are done)
    function self.step(count)
      local went = 0
      while index <= #ids and went < count do
        local id = ids[index]
        index = index + 1
        went = went + 1
        if held(id) then
          local set = roots_of(id) or {}
          local list = {}
          local demand = false
          for _, r in pairs(set) do
            if r.kind == "demand" then
              demand = true
            else
              list[#list + 1] = r
            end
          end
          table.sort(list, function(a, b)
            return (a.kind .. tostring(a.key) .. tostring(a.item)) < (b.kind .. tostring(b.key) .. tostring(b.item))
          end)
          local side = sides[id] or {}
          local short, stuck = {}, {}
          for item in pairs(side.short or {}) do
            short[#short + 1] = item
          end
          for item in pairs(side.stuck or {}) do
            stuck[#stuck + 1] = item
          end
          table.sort(short)
          table.sort(stuck)
          out[id] = { roots = list, demand = demand and #list == 0, approximate = approximate, unexplained = #list == 0 and not demand,
            short = short, stuck = stuck }
        end
      end
      return index > #ids
    end
    function self.result()
      return out, sides
    end
    return self
  end
  local first = pass(nil)
  local second = nil
  local self = { result = nil }
  -- (the second pass reads what the first found, once it is done)
  function self.step(count)
    if not second then
      if not first.step(count) then
        return false
      end
      local first_out, first_sides = first.result()
      second = pass(first_sides, first_out)
      return false
    end
    if not second.step(count) then
      return false
    end
    self.result = second.result()
    return true
  end
  return self
end

-- The same in one go.
function cause.explain(graph, result)
  local stepper = cause.explainer(graph, result)
  while not stepper.step(math.huge) do
  end
  return stepper.result
end

return cause
