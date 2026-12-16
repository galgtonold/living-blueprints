-- What holds each machine back, for the figures of the editor and the report: the causes core/flow_cause.lua reads from the solution, as the
-- machine status shows them (its `diagnosis`: what the machine itself meets) and as the report groups them (its roots, see runtime/flow/root_cause.lua).
--
-- A machine's diagnosis is its own side of it: its inserters too slow, the belt it takes from or puts on full, its makers too few, an ingredient
-- nothing brings, a dead end, or that it does as much as is used. When what holds it back lies further away (a maker that waits for something
-- itself), it says only which way (it waits for an ingredient, or cannot get rid of a product), and the roots say what is at the bottom.
local cause = require("core.flow_cause")

local explain = {}

-- Whether a name is a fluid's (false where the game's prototypes are not there, as in the tools that run this outside the game).
local function is_fluid(name)
  local ok, found = pcall(function() return prototypes.fluid[name] ~= nil end)
  return ok and found or false
end

-- (the order a machine's roots are named in when it has several: its own inserters first, then too few makers, then inserters of other
-- machines - in a chain at its limit a faster one of those alone does not help, another maker does - a belt, a dead end, a supply)
local PRIORITY = { inserter = 1, machine = 2, other_inserter = 3, lane = 4, dead_end = 5, supply = 6, missing = 7 }
local function rank(r, id)
  if r.kind == "inserter" and r.machine ~= id then
    return PRIORITY.other_inserter
  end
  return PRIORITY[r.kind] or 9
end
-- (the report's names for them, see runtime/flow/root_cause.lua and the dash-cause-* texts)
local KIND = { lane = "lane", machine = "short", dead_end = "blocked", supply = "supply", missing = "supply" }

function explain.stepper(built, solution)
  local graph = built.graph
  local self = { diagnosis = {}, links_of = {} }

  -- Where things are: a machine by its id, a belt lane by its edge (the belt segment it belongs to, by the edge's name), and what
  -- kind of belt it is.
  local machine_at, place_of, belt_of, segment_by_id = {}, {}, {}, {}
  for _, machine in pairs(built.machines or {}) do
    if machine.entity and machine.entity.valid then
      machine_at[machine.id] = { x = machine.entity.position.x, y = machine.entity.position.y, name = machine.entity.name }
    end
  end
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
    if built.edge_segment and built.edge_segment[edge] then
      return built.edge_segment[edge]
    end
    local text = tostring(edge)
    local id = text:match("^[ipbo](%d+_%d+)_%d+$") or text:match("_to_(%d+_%d+)$")
    return id and segment_by_id[id] or nil
  end
  -- (else where a node of the lane says it is: an edge named otherwise, inside a splitter or between joined lanes)
  local where_of = {}
  for _, node in pairs(graph.nodes) do
    local where = node.spec and node.spec.where
    if where then
      local x, y = tostring(where):match("^(-?[%d.]+),(-?[%d.]+)$")
      if x then
        for _, lane in ipairs({ node.spec.from, node.spec.to, node.spec.main, node.spec.side, node.spec.a, node.spec.b }) do
          if type(lane) == "string" and not where_of[lane] then
            where_of[lane] = { x = tonumber(x) + 0.5, y = tonumber(y) + 0.5 }
          end
        end
      end
    end
  end
  local function lane_place(edge)
    local segment = segment_of(edge)
    return place_of[edge] or (segment and { x = segment.x, y = segment.y }) or where_of[edge]
  end
  local function belt_name(edge)
    local segment = segment_of(edge)
    return segment and segment.entity and segment.entity.valid and segment.entity.name or nil
  end

  local function root_place(root)
    if root.kind == "inserter" and root.at then
      return { x = root.at.x, y = root.at.y }
    elseif root.kind == "machine" then
      local at = machine_at[root.key]
      return at and { x = at.x, y = at.y } or nil
    elseif root.kind == "lane" and root.near and machine_at[root.near] then
      -- (crowded out where its belt is side-loaded: to the maker whose belt it is)
      return { x = machine_at[root.near].x, y = machine_at[root.near].y }
    elseif root.kind == "lane" then
      return lane_place(root.key)
    elseif root.kind == "dead_end" and root.near and machine_at[root.near] then
      -- (a jam on the belt that brings an ingredient: to the maker whose belt it is)
      return { x = machine_at[root.near].x, y = machine_at[root.near].y }
    elseif root.kind == "dead_end" then
      return root.lane and lane_place(root.lane) or nil
    end
    return nil
  end

  -- How many more makers of an item it takes: what the machines short of it lack, over what one maker gives at full speed.
  local function more_makers(item, maker_id)
    local maker = graph.machines[maker_id]
    local per = maker and (maker.max or 0) * ((maker.outputs or {})[item] or 0) * (maker.bonus or 1) or 0
    if per <= 0 then
      return 1
    end
    -- (where the item spoils on its way, a `spoil` pseudo-machine takes it, as fast as anything could come: what is lacked there is what the
    -- machines that take what it turns into lack of that, the copper ore of copper bacteria for the furnaces. Its own speed meant millions.)
    -- (each machine once: there is a spoil point on each lane and at each belt end the item reaches, and all lead to the same furnaces)
    local counted = {}
    local function lacking(wanted, depth)
      local lack = 0
      for id, machine in pairs(graph.machines) do
        local done = solution.machines[id]
        if done and machine.inputs and machine.inputs[wanted] and not counted[id .. "|" .. wanted] then
          counted[id .. "|" .. wanted] = true
          if machine.spoil then
            for result in pairs(machine.outputs or {}) do
              if depth < 4 and result ~= wanted then
                lack = lack + lacking(result, depth + 1)
              end
            end
          elseif tostring(done.limited_by) == "input:" .. wanted then
            lack = lack + math.max(0, (done.max or 0) - (done.crafts or 0)) * machine.inputs[wanted]
          end
        end
      end
      return lack
    end
    return math.max(1, math.ceil(lacking(item, 0) / per - 1e-6))
  end

  -- (each machine's causes as its status shows them)
  local function convert(id, found)
    local machine = graph.machines[id]
    local roots = {}
    for _, r in ipairs(found.roots or {}) do
      roots[#roots + 1] = r
    end
    -- (of several ingredients it is short of, the roots of the one the solver found it waits for come first)
    local named = tostring((solution.machines[id] or {}).limited_by or ""):match("^input:(.+)$")
    table.sort(roots, function(a, b)
      -- (its own: an inserter of another machine carries that machine's item)
      local na = named ~= nil and a.item == named and (a.machine == nil or a.machine == id)
      local nb = named ~= nil and b.item == named and (b.machine == nil or b.machine == id)
      na, nb = na and a.kind == "inserter", nb and b.kind == "inserter"
      if na ~= nb then
        return na
      end
      local pa, pb = rank(a, id), rank(b, id)
      if pa ~= pb then
        return pa < pb
      end
      return (tostring(a.key) .. tostring(a.item)) < (tostring(b.key) .. tostring(b.item))
    end)
    -- (the roots as the report groups them: kind, item, where, which machines are at the bottom, whether it is the machine's own)
    local listed = {}
    for _, r in ipairs(roots) do
      local kind = r.kind == "inserter" and (r.side == "out" and "inserter_out" or "inserter") or KIND[r.kind]
      local named_item = r.by or r.item
      local sources = {}
      if r.machine then
        sources[1] = r.machine
      elseif r.kind == "machine" then
        sources[1] = r.key
      elseif r.near then
        sources[1] = r.near
      end
      local place = root_place(r)
      listed[#listed + 1] = { kind = kind, item = named_item, at = place and { place } or {}, sources = sources }
    end
    local diagnosis
    local first = roots[1]
    -- (of several full belts, one whose belt is known is named: a lane inside a splitter or between joined lanes has none of its own)
    if first and first.kind == "lane" and not belt_name(first.key) then
      for _, r in ipairs(roots) do
        if r.kind == "lane" and belt_name(r.key) then
          first = r
          break
        end
      end
    end
    -- (of several items that nothing gives more of, the one the machine itself waits for: a biochamber with no nutrients, whose mash is
    -- there but goes unused, waits for its nutrients)
    if first and named and (first.kind == "missing" or first.kind == "supply") and first.item ~= named then
      for _, r in ipairs(roots) do
        if (r.kind == "missing" or r.kind == "supply") and r.item == named then
          first = r
          break
        end
      end
    end
    local is_input = first and machine and machine.inputs and machine.inputs[first.item]
    local held_by
    if found.demand then
      diagnosis = { kind = "demand" }
    elseif not first then
      diagnosis = nil
    elseif first.kind == "inserter" and first.machine ~= id and first.side ~= "out" then
      -- (the inserter that brings another machine its ingredient: that machine, which makes what this one waits for, is held back itself, and the
      -- roots say by what. Red circuits waited for green circuits, whose cable inserters were too slow; as cables are an ingredient of red circuits
      -- too, they were said to get too few cables, from an inserter that took them out of the machine that makes them)
      local maker = graph.machines[first.machine]
      local item = named
      if not (maker and maker.outputs and item and maker.outputs[item]) then
        item = nil
        for product in pairs(maker and maker.outputs or {}) do
          if machine and machine.inputs and machine.inputs[product] and (item == nil or product < item) then
            item = product
          end
        end
      end
      item = item or (found.short or {})[1] or first.item
      diagnosis = { kind = "supplier_blocked", item = item, items = { item }, root = { first.item } }
    elseif first.kind == "inserter" and (first.machine == id or is_input) then
      -- (its own, or that of the machine that makes what it waits for, which takes it out too slowly: `theirs`, the line goes to it)
      local place = root_place(first)
      local theirs = first.machine ~= id
      diagnosis = { kind = "inserter", item = first.item, out = (not theirs and first.side == "out") or nil, inserter = first.inserter,
        at = place and { place } or nil, theirs = theirs or nil }
      if not diagnosis.inserter then
        local node = graph.nodes[first.key]
        diagnosis.inserter = node and node.spec and node.spec.inserter or nil
      end
      -- (one that takes from a curve of belt takes less there than beside a straight belt: said, as moving it is a fix)
      if first.side == "in" then
        for node_id, node in pairs(graph.nodes) do
          if node.kind == "tap" and node.spec and node.spec.curve and (node_id == first.key or node.spec.group == first.key) then
            diagnosis.curve = true
            break
          end
        end
      end
    elseif first.kind == "machine" and (function()
      -- (too few makers only where they run at full speed, or where nothing else is known of them: green circuit machines at a fifth of it, held
      -- back by their own cable inserters, which were among the roots, were said to be too few)
      local done = solution.machines[first.key]
      if not (done and (done.max or 0) > 0 and (done.crafts or 0) < done.max * 0.98) then
        return false
      end
      for _, r in ipairs(roots) do
        if r ~= first and r.machine == first.key then
          held_by = r.item
          return true
        end
      end
      return false
    end)() then
      diagnosis = { kind = "supplier_blocked", item = first.item, items = { first.item }, root = { held_by } }
    elseif first.kind == "machine" then
      local at = machine_at[first.key]
      diagnosis = { kind = "short", item = first.item, maker = at and at.name or nil, more = more_makers(first.item, first.key),
        at = at and { { x = at.x, y = at.y } } or nil }
    elseif first.kind == "lane" and first.by and is_input then
      -- (crowded out of its belt by something else, side-loaded with priority: it waits for it, and what crowds it is at the bottom)
      diagnosis = { kind = "supplier_blocked", item = first.item, items = { first.item }, root = { first.by } }
    elseif first.kind == "lane" and is_input then
      diagnosis = { kind = "belt", item = first.item, belt = belt_name(first.key), at = { lane_place(first.key) } }
    elseif first.kind == "lane" then
      diagnosis = { kind = "lane_full", root = { first.item }, belt = belt_name(first.key), at = { lane_place(first.key) } }
    elseif first.kind == "missing" or first.kind == "supply" then
      diagnosis = { kind = "missing", items = { first.item } }
    elseif first.kind == "dead_end" and is_fluid(first.item) then
      -- (a fluid it makes that nothing takes from its pipes: no inserter could, it is a pipe that is missing or leads nowhere)
      diagnosis = { kind = "no_pipe", items = { first.item }, root = { first.item } }
    elseif first.kind == "dead_end" and first.key == id then
      -- (nothing takes its product out at all: an inserter is missing)
      diagnosis = { kind = "no_output", items = { first.item }, root = { first.item } }
    elseif first.kind == "dead_end" and machine and machine.outputs and machine.outputs[first.item] then
      -- (its own product piles up where the belt ends: it is stuck)
      local place = root_place(first)
      diagnosis = { kind = "stuck", items = { first.item }, root = { first.item }, at = place and { place } or nil }
    elseif first.kind == "dead_end" then
      local place = root_place(first)
      diagnosis = { kind = "output_dead_end", items = { first.item }, root = { first.item }, at = place and { place } or nil }
    elseif #(found.short or {}) > 0 then
      -- (what holds it back lies further back: it waits for this; the roots say what is at the bottom)
      diagnosis = { kind = "supplier_blocked", item = found.short[1], items = found.short, root = { first.item } }
    else
      diagnosis = { kind = "consumer_blocked", item = (found.stuck or {})[1], items = found.stuck, root = { first.item } }
    end
    if diagnosis then
      diagnosis.roots = listed
      diagnosis.approximate = found.approximate or nil
      self.diagnosis[id] = diagnosis
    end
    -- (the machines its causes lie at, for what is joined to what)
    local links, seen = {}, {}
    for _, r in ipairs(listed) do
      for _, source in ipairs(r.sources) do
        if source ~= id and not seen[source] then
          seen[source] = true
          links[#links + 1] = source
        end
      end
    end
    table.sort(links)
    self.links_of[id] = #links > 0 and links or nil
  end

  -- In steps, so that a large design does not hold a tick up (in one go it took 47 ms): the index of the graph, then the causes a few machines a
  -- step, then what each machine's status shows, a few a step.
  local explainer, ids, index
  -- (how many machines a step: a machine costs about as much as the graph it has around it, nodes over machines. Ten a step for a design of
  -- beaconed chemical plants, a hundred nodes each, took 2 to 6 ms; a mining outpost of 221 drills, fifteen nodes each, went through 46 steps of
  -- 0.07 ms, 50 ticks of waiting for nothing. Worked out from the graph alone, so every machine of a game takes the same steps.)
  local node_count, machine_count = 0, 0
  for _ in pairs(graph.nodes or {}) do node_count = node_count + 1 end
  for _ in pairs(graph.machines or {}) do machine_count = machine_count + 1 end
  local A_STEP = math.max(10, math.min(200, math.floor(1000 * math.max(1, machine_count) / math.max(1, node_count))))
  function self.step()
    if not explainer then
      explainer = cause.explainer(graph, solution)
      return false
    end
    if not ids then
      if not explainer.step(A_STEP) then
        return false
      end
      ids = {}
      for id in pairs(explainer.result or {}) do
        ids[#ids + 1] = id
      end
      table.sort(ids)
      index = 1
      return false
    end
    local went = 0
    while index <= #ids and went < A_STEP do
      local id = ids[index]
      convert(id, explainer.result[id])
      index = index + 1
      went = went + 1
    end
    return index > #ids
  end
  return self
end

return explain
