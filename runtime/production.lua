-- What all the placements together make and use: the figures of each design (see rates.of_elements), counted once
-- for every placement of it. This is the factory seen as the designs it is made of.
local library = require("runtime.library")
local instances = require("runtime.instances")
local expand = require("core.expand")
local canonical = require("core.canonical")
local rates = require("runtime.rates")

local production = {}

-- Totals over every placement: gross production and consumption per item or fluid (per second), machines, the most
-- electric power (watts), the placements with conflicts, and one entry per placed design.
function production.totals()
  local definitions = library.read_all()
  local per_design = {}
  local result = { produced = {}, consumed = {}, machines = 0, power = 0, placements = 0, conflicts = 0, designs = {} }
  for _, instance in ipairs(instances.sorted()) do
    local definition = definitions[instance.definition]
    if definition then
      -- A placement with its own parameter values is a design of its own for the figures.
      local key = instance.definition .. (instance.params and canonical.of(instance.params) or "")
      local entry = per_design[key]
      if not entry then
        local ok, elements = pcall(expand.local_elements, definitions, instance.definition, instance.params)
        local figures = ok and rates.of_elements(elements) or { produced = {}, consumed = {}, machines = 0, power = 0, parts = {} }
        entry = { id = instance.definition, name = definition.name, count = 0, figures = figures }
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
    local figures = entry.figures
    for key, rate in pairs(figures.produced) do
      result.produced[key] = (result.produced[key] or 0) + rate * entry.count
    end
    for key, rate in pairs(figures.consumed) do
      result.consumed[key] = (result.consumed[key] or 0) + rate * entry.count
    end
    result.machines = result.machines + figures.machines * entry.count
    result.power = result.power + figures.power * entry.count
  end
  table.sort(result.designs, function(a, b)
    return a.name < b.name
  end)
  return result
end

-- The items as rows {key, type, name, produced, consumed, balance}, the largest shortfall first.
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
    rows[#rows + 1] = { key = key, type = type_name, name = name, produced = made, consumed = used, balance = made - used }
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
