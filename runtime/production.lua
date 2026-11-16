-- What all the placements together take in and give out. Each placement is a block: what its design takes from its supplies and gives to its
-- drains, as the editor worked it out (see lab_flow.flow_summary; a placement with values of its own has the figures of those, see variants.lua).
-- A design the editor has no figures of yet counts at full speed: what its machines make more of than they use, and the other way round
-- (see rates.of_elements). What one placement gives out and another takes in is made and used inside the factory.
local library = require("runtime.library")
local instances = require("runtime.instances")
local expand = require("core.expand")
local canonical = require("core.canonical")
local rates = require("runtime.rates")
local variants = require("runtime.variants")

local production = {}

-- What a design takes in and gives out each second, from the editor's figures: what passes through (coal on the belt the plates leave by) is
-- netted out. A fluid an infinity pipe gives, of which the figures say no amount, is taken in at an unknown rate.
local function flows_of_summary(summary)
  local produced, consumed, unknown = {}, {}, {}
  local made = {}
  for _, entry in ipairs(summary.makes or {}) do
    local key = entry.type .. "/" .. entry.name
    made[key] = (made[key] or 0) + entry.rate
  end
  for _, entry in ipairs(summary.takes or {}) do
    local key = entry.type .. "/" .. entry.name
    local net = entry.rate - (made[key] or 0)
    if entry.rate == 0 then
      unknown[key] = true
      consumed[key] = consumed[key] or 0
    elseif net > 0 then
      consumed[key] = (consumed[key] or 0) + net
    end
    made[key] = math.max(0, (made[key] or 0) - entry.rate)
  end
  for key, rate in pairs(made) do
    if rate > 1e-6 then
      produced[key] = rate
    end
  end
  return produced, consumed, unknown
end

-- The same at full speed, from the machines of the design: net per item.
local function flows_of_figures(figures)
  local produced, consumed = {}, {}
  local keys = {}
  for key in pairs(figures.produced) do
    keys[key] = true
  end
  for key in pairs(figures.consumed) do
    keys[key] = true
  end
  for key in pairs(keys) do
    local net = (figures.produced[key] or 0) - (figures.consumed[key] or 0)
    if net > 1e-6 then
      produced[key] = net
    elseif net < -1e-6 then
      consumed[key] = -net
    end
  end
  return produced, consumed, {}
end

-- Totals over every placement: what all of them give out (produced) and take in (consumed) per item or fluid per second, the items taken in at an
-- unknown rate, machines, the most electric power (watts), the placements with conflicts, and one entry per placed design (a placement with its own
-- values is an entry of its own): { key, id, name, count, figures (its machines), flows = { produced, consumed, unknown }, source = "editor" or
-- "full" }.
function production.totals()
  local definitions = library.read_all()
  local per_design = {}
  local result = { produced = {}, consumed = {}, unknown = {}, machines = 0, power = 0, placements = 0, conflicts = 0, designs = {} }
  for _, instance in ipairs(instances.sorted()) do
    local definition = definitions[instance.definition]
    if definition then
      local summary = variants.summary_for(instance)
      local measured = summary and (#(summary.takes or {}) + #(summary.makes or {})) > 0
      -- A placement with its own parameter values is a design of its own for the figures.
      local key = instance.definition .. (instance.params and canonical.of(instance.params) or "") .. (measured and "|editor" or "|full")
      local entry = per_design[key]
      if not entry then
        local ok, elements = pcall(expand.local_elements, definitions, instance.definition, instance.params)
        local figures = ok and rates.of_elements(elements) or { produced = {}, consumed = {}, machines = 0, power = 0, parts = {} }
        local produced, consumed, unknown
        if measured then
          produced, consumed, unknown = flows_of_summary(summary)
        else
          produced, consumed, unknown = flows_of_figures(figures)
        end
        entry = { key = key, id = instance.definition, name = definition.name, count = 0, figures = figures,
          flows = { produced = produced, consumed = consumed, unknown = unknown }, source = measured and "editor" or "full" }
        per_design[key] = entry
        result.designs[#result.designs + 1] = entry
      end
      entry.count = entry.count + 1
      result.placements = result.placements + 1
      if #instance.conflicts > 0 then
        result.conflicts = result.conflicts + 1
      end
    end
  end
  for _, entry in ipairs(result.designs) do
    for key, rate in pairs(entry.flows.produced) do
      result.produced[key] = (result.produced[key] or 0) + rate * entry.count
    end
    for key, rate in pairs(entry.flows.consumed) do
      result.consumed[key] = (result.consumed[key] or 0) + rate * entry.count
    end
    for key in pairs(entry.flows.unknown) do
      result.unknown[key] = true
    end
    result.machines = result.machines + entry.figures.machines * entry.count
    result.power = result.power + entry.figures.power * entry.count
  end
  table.sort(result.designs, function(a, b)
    return a.name < b.name
  end)
  return result
end

-- The items as rows {key, type, name, produced, consumed, balance, unknown}, the largest shortfall first.
function production.rows(totals)
  local keys = {}
  for key in pairs(totals.produced) do
    keys[key] = true
  end
  for key in pairs(totals.consumed) do
    keys[key] = true
  end
  local rows = {}
  for key in pairs(keys) do
    local type_name, name = key:match("^(%w+)/(.+)$")
    local made, used = totals.produced[key] or 0, totals.consumed[key] or 0
    rows[#rows + 1] = { key = key, type = type_name, name = name, produced = made, consumed = used, balance = made - used,
      unknown = totals.unknown and totals.unknown[key] or nil }
  end
  table.sort(rows, function(a, b)
    if a.balance ~= b.balance then
      return a.balance < b.balance
    end
    return a.key < b.key
  end)
  return rows
end

return production
