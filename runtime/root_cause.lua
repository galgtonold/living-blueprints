-- Which problem is at the bottom of a machine's shortfall. A machine says what holds it back right now (an ingredient that is missing, a product that
-- cannot leave); the ingredient is short because its makers are held back themselves, and they by what they wait for. This follows those links (the
-- machines that really bring it or take it, as the diagnosis of the figures found them by the belts; by the recipes of the design only where it named
-- none), until it reaches something that has no cause further down: an item nothing in the
-- design makes (it comes from outside and is not enough), makers that all work at full speed (and are too few), a lane that is full, a product
-- that has nowhere to go. A machine that waits for a held-back maker has that maker's cause as its own, and every machine on the way adds to the
-- loss of the cause: the problem with the biggest loss is the one whose fixing brings the most.
local root_cause = {}

local HELD = 0.95

local function add(list, key, entry)
  list[key] = list[key] or {}
  list[key][#list[key] + 1] = entry
end

-- Takes the machines of a flow report (each with recipe, crafts, max, limited_by, diagnosis). Gives
--   causes: a list { kind, item, lost, count, direct, machines = { entry } }, the one that loses most first; kind is "supply" (an item that comes from
--           outside and is not enough), "short" (the machines making it are too few), "lane" (a lane full of it) or "blocked" (it has nowhere to go);
--   entries: every machine with a recipe { machine, fraction, lost, causes = { key = cause }, direct }.
-- and sets machine.cause_kind / machine.cause_item / machine.cause_direct on the machines held back, and machine.cause_at (the machines at the bottom
-- of it, { x, y } each, not the machine itself) for the overlay. A machine that does only as much as is used of what it makes (diagnosis "demand") is
-- not held back.
function root_cause.resolve(machines)
  local makers, takers, entries, by_id = {}, {}, {}, {}
  for _, machine in ipairs(machines or {}) do
    local recipe = machine.recipe and prototypes.recipe[machine.recipe]
    if recipe and (machine.max or 0) > 0 then
      local fraction = math.min(1, (machine.crafts or 0) / machine.max)
      local demand = machine.diagnosis and machine.diagnosis.kind == "demand"
      local entry = { machine = machine, fraction = fraction, lost = 1 - fraction, held = fraction < HELD and not demand, causes = {}, edges = {},
        sources = {} }
      entries[#entries + 1] = entry
      if machine.id then
        by_id[machine.id] = entry
      end
      -- (a recycler is several machines of the graph, its recipes and what puts down their products: a link to any of them is to it)
      for _, part in ipairs(machine.parts or {}) do
        by_id[part] = entry
      end
      -- (by what it really takes and gives, quality and all, when the figures say: the epic steel a recycler gives is not the normal steel its
      -- recipe names; else by its recipe)
      if machine.gives and next(machine.gives) then
        for key in pairs(machine.gives) do
          add(makers, key, entry)
        end
      else
        for _, product in ipairs(recipe.products or {}) do
          add(makers, product.name, entry)
        end
      end
      if machine.takes and next(machine.takes) then
        for key in pairs(machine.takes) do
          add(takers, key, entry)
        end
      else
        for _, ingredient in ipairs(recipe.ingredients or {}) do
          add(takers, ingredient.name, entry)
        end
      end
    end
  end
  -- (only machines joined to this one by belts or pipes: a design beside it in the editing area that makes the same item is no cause of it)
  local function others(list, entry)
    local result, held = {}, {}
    local group = entry.machine.group
    for _, other in ipairs(list or {}) do
      if other ~= entry and (group == nil or other.machine.group == nil or other.machine.group == group) then
        result[#result + 1] = other
        if other.held then
          held[#held + 1] = other
        end
      end
    end
    return result, held
  end
  local function terminal(entry, kind, item)
    entry.direct = true
    entry.causes[kind .. ":" .. item] = { kind = kind, item = item }
    entry.sources[entry] = true
  end
  -- The machines the diagnosis says this one depends on (by the belts), when it names them.
  local function linked(entry)
    local links = entry.machine.links or (entry.machine.diagnosis and entry.machine.diagnosis.links)
    if not links then
      return nil
    end
    local list, seen = {}, {}
    for _, id in ipairs(links) do
      local other = by_id[id]
      if other and other ~= entry and not seen[other] then
        seen[other] = true
        list[#list + 1] = other
      end
    end
    return list
  end
  -- The machines that have their cause in themselves or in what is not part of the design, and the links of the others.
  for _, entry in ipairs(entries) do
    if entry.held then
      local machine = entry.machine
      local kind, item = tostring(machine.limited_by or ""):match("^(%a+):(.+)$")
      local diagnosis = machine.diagnosis
      -- (a belt that brings all it can of an ingredient, and is too slow, is a full lane too)
      local lane_item = diagnosis and (diagnosis.kind == "lane_full" or diagnosis.kind == "stuck" or diagnosis.kind == "output_dead_end"
        or diagnosis.kind == "belt")
        and ((diagnosis.root and diagnosis.root[1]) or (diagnosis.items and diagnosis.items[1]) or diagnosis.item)
      if lane_item then
        terminal(entry, "lane", lane_item)
      elseif diagnosis and diagnosis.kind == "inserter" then
        -- (its own inserters bring the item too slowly, or take its product out too slowly: the cause is at the machine)
        terminal(entry, diagnosis.out and "inserter_out" or "inserter", diagnosis.item)
      elseif kind == "input" then
        -- (the diagnosis may find the shortage further back: rails come too slowly because their makers wait for electric furnaces, which
        -- are too few; then the item it is short of is the furnace, and the rail makers, idle, are no cause)
        local deeper = diagnosis and diagnosis.kind == "short" and diagnosis.item and diagnosis.item ~= item and diagnosis.item
        if deeper then
          item = deeper
        end
        local all, held = others((not deeper and linked(entry)) or makers[item], entry)
        if #all == 0 then
          terminal(entry, "supply", item)
        elseif #held == 0 then
          terminal(entry, "short", item)
        else
          entry.edges = held
        end
      elseif kind == "output" then
        local all, held = others(linked(entry) or takers[item], entry)
        if #all == 0 or #held == 0 then
          terminal(entry, "blocked", item)
        else
          entry.edges = held
        end
      else
        -- (held back for no reason that is known: its own cause, that it does not work at full speed)
        terminal(entry, "short", machine.recipe)
      end
    end
  end
  -- What a machine has from the ones it waits for (a few rounds: the chain can run through all machines, and may be a ring).
  for _ = 1, #entries + 1 do
    local changed = false
    for _, entry in ipairs(entries) do
      for _, edge in ipairs(entry.edges) do
        for key, cause in pairs(edge.causes) do
          if not entry.causes[key] then
            entry.causes[key] = cause
            changed = true
          end
        end
        for source in pairs(edge.sources) do
          if not entry.sources[source] then
            entry.sources[source] = true
            changed = true
          end
        end
      end
    end
    if not changed then
      break
    end
  end
  local by_key = {}
  for _, entry in ipairs(entries) do
    if entry.held then
      local keys = {}
      for key in pairs(entry.causes) do
        keys[#keys + 1] = key
      end
      table.sort(keys)
      if #keys == 0 then
        -- (a ring of machines that wait for one another, none of them with a cause of its own)
        local machine = entry.machine
        local _, item = tostring(machine.limited_by or ""):match("^(%a+):(.+)$")
        terminal(entry, "short", item or machine.recipe)
        keys[1] = "short:" .. (item or machine.recipe)
      end
      for _, key in ipairs(keys) do
        local cause = entry.causes[key]
        local group = by_key[key] or { kind = cause.kind, item = cause.item, lost = 0, count = 0, direct = 0, machines = {} }
        by_key[key] = group
        -- (a machine that has several causes shares its loss among them)
        group.lost = group.lost + entry.lost / #keys
        group.count = group.count + 1
        group.direct = group.direct + (entry.direct and 1 or 0)
        group.machines[#group.machines + 1] = entry
      end
      local first = entry.causes[keys[1]]
      entry.machine.cause_kind, entry.machine.cause_item, entry.machine.cause_direct = first.kind, first.item, entry.direct or false
      local at = {}
      for source in pairs(entry.sources) do
        if source ~= entry then
          local diagnosis = source.machine.diagnosis
          if diagnosis and (diagnosis.kind == "inserter" or diagnosis.kind == "lane_full" or diagnosis.kind == "belt") and diagnosis.at and #diagnosis.at > 0 then
            -- (at the bottom of it are the inserters of that machine, too slow, or the full belt it puts on: the line goes there, not to the machine)
            for _, place in ipairs(diagnosis.at) do
              at[#at + 1] = { x = place.x, y = place.y }
            end
          else
            at[#at + 1] = { x = source.machine.x, y = source.machine.y }
          end
        end
      end
      local mx, my = entry.machine.x or 0, entry.machine.y or 0
      table.sort(at, function(a, b)
        local da, db = (a.x - mx) ^ 2 + (a.y - my) ^ 2, (b.x - mx) ^ 2 + (b.y - my) ^ 2
        if da ~= db then
          return da < db
        end
        if a.x ~= b.x then
          return a.x < b.x
        end
        return a.y < b.y
      end)
      -- (the nearest few are enough to point at)
      while #at > 3 do
        table.remove(at)
      end
      entry.machine.cause_at = at
      -- (and which machines they are, by id: the tests compare them with what the cause oracle finds, see tools/cause_compare.py)
      local ids = {}
      for source in pairs(entry.sources) do
        ids[#ids + 1] = source.machine.id
      end
      table.sort(ids, function(a, b) return tostring(a) < tostring(b) end)
      entry.machine.cause_sources = ids
    else
      entry.machine.cause_kind, entry.machine.cause_item, entry.machine.cause_direct, entry.machine.cause_at = nil, nil, nil, nil
      entry.machine.cause_sources = nil
    end
  end
  local causes = {}
  for _, group in pairs(by_key) do
    causes[#causes + 1] = group
  end
  table.sort(causes, function(a, b)
    if math.abs(a.lost - b.lost) > 1e-9 then
      return a.lost > b.lost
    end
    if a.kind ~= b.kind then
      return a.kind < b.kind
    end
    return a.item < b.item
  end)
  return causes, entries
end

return root_cause
