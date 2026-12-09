-- How designs depend on each other: the designs one contains (and those they contain), the designs that contain it,
-- and, from the machines' recipes, which designs make what it needs and which use what it makes.
local library = require("runtime.library.library")
local expand = require("core.expand")
local rates = require("runtime.flow.rates")
local sharing = require("runtime.library.sharing")

local dependencies = {}

-- The designs a design places: through its links (how many of each), and those a design parameter of it can pick (`picked`: the default, the
-- options and the ones its rules name, see expand.candidates), which count once and only where no link places them already. Only designs
-- `shown` lets through (the player's view: not another player's private designs).
local function placed_by(definitions, definition, shown)
  local counts, picked, order = {}, {}, {}
  for _, link in pairs(definition.children or {}) do
    local id = link.definition
    if shown(id) then
      if not counts[id] then
        counts[id] = 0
        order[#order + 1] = id
      end
      counts[id] = counts[id] + 1
    end
  end
  for _, id in ipairs(expand.candidates(definition)) do
    if type(id) == "string" and definitions[id] and not counts[id] and shown(id) then
      counts[id] = 1
      picked[id] = true
      order[#order + 1] = id
    end
  end
  return counts, picked, order
end

local function by_name(definitions)
  return function(a, b)
    local da, db = definitions[a], definitions[b]
    local na, nb = da and da.name or a, db and db.name or b
    if na ~= nb then
      return na < nb
    end
    return a < b
  end
end

-- The designs a design contains as a tree: {id, name, count, picked, children}. A design met again further up the same branch is shown once and
-- not entered (a design cannot contain itself, but the tree must not depend on that).
local function contains_tree(definitions, definition_id, count, branch, shown, picked)
  local definition = definitions[definition_id]
  local node = { id = definition_id, name = definition and definition.name or definition_id, count = count, picked = picked, children = {} }
  if not definition or branch[definition_id] then
    return node
  end
  branch[definition_id] = true
  local counts, picked_ids, order = placed_by(definitions, definition, shown)
  table.sort(order, by_name(definitions))
  for _, child_id in ipairs(order) do
    node.children[#node.children + 1] = contains_tree(definitions, child_id, counts[child_id], branch, shown, picked_ids[child_id])
  end
  branch[definition_id] = nil
  return node
end

-- The designs that contain this one, as a tree going upwards (through a link, or a design parameter that can pick it: `picked`).
local function used_by_tree(definitions, definition_id, count, branch, shown, picked)
  local definition = definitions[definition_id]
  local node = { id = definition_id, name = definition and definition.name or definition_id, count = count, picked = picked, children = {} }
  if branch[definition_id] then
    return node
  end
  branch[definition_id] = true
  local parents, picked_by, order = {}, {}, {}
  for parent_id, parent in pairs(definitions) do
    if shown(parent_id) then
      local counts, picked_ids = placed_by(definitions, parent, shown)
      if counts[definition_id] then
        parents[parent_id] = counts[definition_id]
        picked_by[parent_id] = picked_ids[definition_id]
        order[#order + 1] = parent_id
      end
    end
  end
  table.sort(order, by_name(definitions))
  for _, parent_id in ipairs(order) do
    node.children[#node.children + 1] = used_by_tree(definitions, parent_id, parents[parent_id], branch, shown, picked_by[parent_id])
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
-- designs = {{id, name, rate}}}. With `player`, only the designs that player sees (see sharing.visible): another player's private designs are not
-- named to them; without one (the test hooks), all of them.
function dependencies.of(definition_id, player)
  local definitions = library.read_all()
  local function shown(id)
    return player == nil or sharing.visible(id, player)
  end
  local own = net_rates(definitions, definition_id)
  local others = {}
  for id, definition in pairs(definitions) do
    if id ~= definition_id and shown(id) then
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
    contains = contains_tree(definitions, definition_id, 1, {}, shown),
    used_by = used_by_tree(definitions, definition_id, 1, {}, shown),
    needs = needs,
    makes = makes,
  }
end

return dependencies
