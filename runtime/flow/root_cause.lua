-- Which problem is at the bottom of each machine's shortfall, for the report and the lines on the map: the roots that core/flow_cause.lua found
-- for it (runtime/flow/flow_explain.lua gives them to each machine's diagnosis, as `roots`), grouped by kind and item. A cause that holds back many
-- machines, or holds them back far, loses much: the problem with the biggest loss is the one whose fixing brings the most.
local root_cause = {}

local HELD = require("core.flow_cause").HELD
root_cause.HELD = HELD -- (a machine below this share of its full speed is held back: one threshold for the report, the figures and the overview)

-- Takes the machines of a flow report (each with recipe, crafts, max, diagnosis). Gives
--   causes: a list { kind, item, lost, count, direct, machines = { entry } }, the one that loses most first; kind is "supply" (an item that comes from
--           outside and is not enough, or that nothing brings), "short" (the machines making it are too few), "lane" (a lane full of it), "blocked" (it
--           has nowhere to go), "inserter" / "inserter_out" (inserters too slow to bring it, to take it out);
--   entries: every machine with a recipe { machine, fraction, lost, causes = { key = cause }, direct }.
-- and sets machine.cause_kind / machine.cause_item / machine.cause_direct on the machines held back, machine.cause_at (where the causes are,
-- { x, y } each, the nearest few) for the overlay, and machine.cause_sources (the machines at the bottom of it, by id). A machine that does only as
-- much as is used of what it makes (diagnosis "demand") is not held back.
function root_cause.resolve(machines)
  local entries, by_key = {}, {}
  for _, machine in ipairs(machines or {}) do
    if machine.recipe and (machine.max or 0) > 0 then
      local fraction = math.min(1, (machine.crafts or 0) / machine.max)
      local diagnosis = machine.diagnosis
      local demand = diagnosis and diagnosis.kind == "demand"
      local entry = { machine = machine, fraction = fraction, lost = 1 - fraction, held = fraction < HELD and not demand, causes = {} }
      entries[#entries + 1] = entry
      local roots = entry.held and diagnosis and diagnosis.roots or {}
      if #roots > 0 then
        -- (its own trouble, said by its status - its inserters, its belt, too few makers - or one further away that the status only points to)
        entry.direct = diagnosis.kind ~= "supplier_blocked" and diagnosis.kind ~= "consumer_blocked"
        local keys, at, sources, seen = {}, {}, {}, {}
        for _, r in ipairs(roots) do
          local key = r.kind .. ":" .. tostring(r.item)
          if not entry.causes[key] then
            entry.causes[key] = { kind = r.kind, item = r.item }
            keys[#keys + 1] = key
          end
          -- (the lines go to where the first of its causes is - all its places, the inserters of a slow pair say - not to every root)
          if r.kind == roots[1].kind and r.item == roots[1].item then
            for _, place in ipairs(r.at or {}) do
              at[#at + 1] = { x = place.x, y = place.y }
            end
          end
          for _, source in ipairs(r.sources or {}) do
            if not seen[source] then
              seen[source] = true
              sources[#sources + 1] = source
            end
          end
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
        machine.cause_kind, machine.cause_item, machine.cause_direct = first.kind, first.item, entry.direct
        -- (the nearest few places are enough to point at)
        local mx, my = machine.x or 0, machine.y or 0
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
        while #at > 3 do
          table.remove(at)
        end
        machine.cause_at = at
        table.sort(sources, function(a, b) return tostring(a) < tostring(b) end)
        machine.cause_sources = #sources > 0 and sources or { machine.id }
      else
        machine.cause_kind, machine.cause_item, machine.cause_direct, machine.cause_at, machine.cause_sources = nil, nil, nil, nil, nil
      end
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
    return tostring(a.item) < tostring(b.item)
  end)
  return causes, entries
end

return root_cause
