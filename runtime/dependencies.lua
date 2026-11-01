-- How designs depend on each other: the designs one contains (and those they contain), the designs that contain it,
-- and, from the machines' recipes, which designs make what it needs and which use what it makes.
local library = require("runtime.library")
local expand = require("core.expand")
local rates = require("runtime.rates")

local dependencies = {}

-- The designs a design contains as a tree: {id, name, count, children}. A design met again further up the same
-- branch is shown once and not entered (a design cannot contain itself, but the tree must not depend on that).
local function contains_tree(definitions, definition_id, count, branch)
  local definition = definitions[definition_id]
  local node = { id = definition_id, name = definition and definition.name or definition_id, count = count, children = {} }
  if not definition or branch[definition_id] then
    return node
  end
  branch[definition_id] = true
  local counts, order = {}, {}
  for _, link in pairs(definition.children or {}) do
    if not counts[link.definition] then
      counts[link.definition] = 0
      order[#order + 1] = link.definition
    end
    counts[link.definition] = counts[link.definition] + 1
  end
  table.sort(order, function(a, b)
    local da, db = definitions[a], definitions[b]
    return (da and da.name or a) < (db and db.name or b)
  end)
  for _, child_id in ipairs(order) do
    node.children[#node.children + 1] = contains_tree(definitions, child_id, counts[child_id], branch)
  end
  branch[definition_id] = nil
  return node
end

-- The designs that contain this one, as a tree going upwards.
local function used_by_tree(definitions, definition_id, count, branch)
  local definition = definitions[definition_id]
  local node = { id = definition_id, name = definition and definition.name or definition_id, count = count, children = {} }
  if branch[definition_id] then
    return node
  end
  branch[definition_id] = true
  local parents, order = {}, {}
  for parent_id, parent in pairs(definitions) do
    for _, link in pairs(parent.children or {}) do
      if link.definition == definition_id then
        if not parents[parent_id] then
          parents[parent_id] = 0
          order[#order + 1] = parent_id
        end
        parents[parent_id] = parents[parent_id] + 1
      end
    end
  end
  table.sort(order, function(a, b)
    return definitions[a].name < definitions[b].name
  end)
  for _, parent_id in ipairs(order) do
    node.children[#node.children + 1] = used_by_tree(definitions, parent_id, parents[parent_id], branch)
  end
  branch[definition_id] = nil
  return node
end

-- What a design makes and uses on balance (per second), from its machines and everything it contains.
local function net_rates(definitions, definition_id)
  local ok, elements = pcall(expand.local_elements, definitions, definition_id)
  if not ok then
    return {}
  end
  local figures = rates.of_elements(elements)
  local net = {}
  for key, rate in pairs(figures.produced) do
    net[key] = (net[key] or 0) + rate
  end
  for key, rate in pairs(figures.consumed) do
    net[key] = (net[key] or 0) - rate
  end
  return net
end

-- {contains, used_by, needs, makes}: the trees, then for every item the design needs on balance the designs that make
-- it, and for every item it makes the designs that need it. Each of the last two is a list of {key, type, name, rate,
-- designs = {{id, name, rate}}}.
function dependencies.of(definition_id)
  local definitions = library.read_all()
  local own = net_rates(definitions, definition_id)
  local others = {}
  for id, definition in pairs(definitions) do
    if id ~= definition_id then
      others[#others + 1] = { id = id, name = definition.name, net = net_rates(definitions, id) }
    end
  end
  table.sort(others, function(a, b)
    return a.name < b.name
  end)
  local needs, makes = {}, {}
  for key, rate in pairs(own) do
    local type_name, name = key:match("^(%w+)/(.+)$")
    local entry = { key = key, type = type_name, name = name, rate = math.abs(rate), designs = {} }
    for _, other in ipairs(others) do
      local theirs = other.net[key] or 0
      -- A design that makes what this one lacks, or lacks what this one makes.
      if (rate < 0 and theirs > 1e-6) or (rate > 0 and theirs < -1e-6) then
        entry.designs[#entry.designs + 1] = { id = other.id, name = other.name, rate = math.abs(theirs) }
      end
    end
    if rate < -1e-6 then
      needs[#needs + 1] = entry
    elseif rate > 1e-6 then
      makes[#makes + 1] = entry
    end
  end
  local function by_key(a, b)
    return a.key < b.key
  end
  table.sort(needs, by_key)
  table.sort(makes, by_key)
  return {
    contains = contains_tree(definitions, definition_id, 1, {}),
    used_by = used_by_tree(definitions, definition_id, 1, {}),
    needs = needs,
    makes = makes,
  }
end

return dependencies
