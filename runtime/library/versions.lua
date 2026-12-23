-- Earlier versions of each design: what it was before each save (and before an import replaced it, or a version was brought back), so that a
-- player who comes back to a design can go back to how it was. The game's own undo queue cannot do that: it is emptied whenever the player goes
-- into the editing area or out of it (the controller changes, measured 2026-12-23).
--
-- Kept cheaply. The library writes a design anew at every save anyway (see library.write): the table that was stored becomes the version, nothing
-- is copied. Of its parts a version keeps only those that differ from the version after it (or from the design, for the newest): `delta`, a part
-- by its id, or false for one the save after it added. A version as a whole is put together only when it is wanted (versions.get): the design's
-- parts, with the deltas from the newest version back to it laid over them. (Keeping all parts in each version, even as tables shared with the
-- design, made the save 580 kB larger for twenty versions of a design of 10000 parts with ten parts changed in each: the list of 10000 parts of
-- each. With the deltas it is the changed parts only.) The rest of the design (wires, tiles, designs inside, parameters) a version keeps whole,
-- as the same table as the version after it while it did not change. A write of the design that is not a version (its name, a design linked
-- in from the world) carries the parts it changed into the newest version's delta, so the chain stays true.
--
-- There are at most MAX_PER_DESIGN versions of a design, and the versions of all designs together hold at most BUDGET parts of their own (a long
-- list of wires or tiles counts as some parts): the oldest go first, those of designs that are gone before all others.
local versions = {}

local MAX_PER_DESIGN = 20
local BUDGET = 50000
-- (a test may set a smaller one: kept in storage, so that every machine of a game has the same)
local function budget()
  return storage.lb.versions_budget or BUDGET
end
versions.MAX_PER_DESIGN = MAX_PER_DESIGN

-- What a version does not keep: what names and sorts a design rather than what it is (renaming a design is not a version of it, and a version
-- brought back keeps the name the design has now).
local META = { id = true, uuid = true, name = true, description = true, icons = true, auto_name = true, auto_icons = true, group = true,
  snap = true, version = true, adopted_from = true, ask_params = true }
versions.META = META

local function root()
  storage.lb.versions = storage.lb.versions or {}
  return storage.lb.versions
end

local function same(a, b)
  if a == b then
    return true
  end
  if type(a) ~= "table" or type(b) ~= "table" then
    return false
  end
  for key, value in pairs(a) do
    if not same(value, b[key]) then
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
versions.same = same

local function count(list)
  local n = 0
  for _ in pairs(list or {}) do
    n = n + 1
  end
  return n
end

local function total()
  return storage.lb.versions_cost or 0
end

local function drop(id, index)
  local list = root()[id]
  local entry = list and table.remove(list, index)
  if entry then
    storage.lb.versions_cost = math.max(0, total() - (entry.cost or 0))
  end
  if list and #list == 0 then
    root()[id] = nil
  end
end

local function forget(id)
  local list = root()[id]
  while list and #list > 0 do
    drop(id, 1)
    list = root()[id]
  end
end
versions.forget = forget

function versions.forget_all()
  storage.lb.versions = nil
  storage.lb.versions_cost = nil
end

-- Whether a list of versions still belongs to a design that exists (an id given out again, after a design was deleted, is another design).
local function belongs(id, list, definitions)
  local current = definitions[id]
  local first = list[1]
  return current ~= nil and first ~= nil and first.uuid == current.uuid
end

-- Versions are dropped until they fit the budget: first those of designs that are gone, then the oldest of a design that has more than one,
-- then the oldest at all; never the newest of `keep` (the design just saved: one design larger than the whole budget still has its last version).
local function prune(definitions, keep)
  if total() <= budget() then
    return
  end
  for id, list in pairs(root()) do
    if not belongs(id, list, definitions) then
      forget(id)
    end
  end
  while total() > budget() do
    local best_id, best_tick, best_single
    for id, list in pairs(root()) do
      local single = #list == 1
      if not (single and id == keep) then
        local tick = list[1].tick
        if best_id == nil or (best_single and not single) or (best_single == single and tick < best_tick) then
          best_id, best_tick, best_single = id, tick, single
        end
      end
    end
    if not best_id then
      return
    end
    drop(best_id, 1)
  end
end

-- The parts of `previous` and `stored` (two states of a design, the second the newer): those that are the same are made the same tables (what the
-- second holds); gives what the first has where they differ (a part, or false where only the second has one) and how many were added,
-- removed and changed.
local function element_delta(previous, stored)
  local delta, added, removed, changed = {}, 0, 0, 0
  local new_elements, old_elements = stored.elements or {}, previous.elements or {}
  if new_elements == old_elements then
    return delta, 0, 0, 0
  end
  for element_id, element in pairs(new_elements) do
    local before = old_elements[element_id]
    if before == nil then
      added = added + 1
      delta[element_id] = false
    elseif same(element, before) then
      new_elements[element_id] = before
    else
      changed = changed + 1
      delta[element_id] = before
    end
  end
  for element_id, element in pairs(old_elements) do
    if new_elements[element_id] == nil then
      removed = removed + 1
      delta[element_id] = element
    end
  end
  return delta, added, removed, changed
end

-- What a long table that a version holds alone costs, in parts.
local function weight(value)
  return type(value) == "table" and math.ceil(count(value) / 8) or 0
end

-- The design was written anew (`stored`, what the library holds now) over `previous`, and that is a version of it (a save, an import, a version
-- brought back): when what the design is changed (not only its name), `previous` is kept as a version. Returns whether it was. `by` is the player
-- who did it, if any.
function versions.record(previous, stored, by, definitions)
  if not (previous and stored) or previous == stored then
    return false
  end
  local delta, added, removed, changed = element_delta(previous, stored)
  local own = removed + changed + added
  local differs = own > 0
  -- (the other tables of the design as a whole: wires, tiles, trains, designs inside, parameters...)
  for key, value in pairs(stored) do
    if key ~= "elements" and not META[key] then
      local before = previous[key]
      if before ~= value then
        if type(value) == "table" and same(value, before) then
          stored[key] = before
        else
          differs = true
          own = own + weight(before)
        end
      end
    end
  end
  for key in pairs(previous) do
    if not META[key] and stored[key] == nil then
      differs = true
    end
  end
  if not differs then
    return false
  end
  local id = stored.id
  local list = root()[id]
  if list and list[1] and list[1].uuid ~= stored.uuid then
    forget(id)
    list = nil
  end
  if not list then
    list = {}
    root()[id] = list
  end
  -- (the version keeps its own parts as the delta, the rest of the design as it was; and nothing of the name: see META)
  local kept = {}
  for key, value in pairs(previous) do
    if key ~= "elements" and not META[key] then
      kept[key] = value
    end
  end
  -- (newest last; `cost` is what it holds that the version after it does not, `parts` how many it has)
  list[#list + 1] = { definition = kept, delta = delta, uuid = stored.uuid, tick = game and game.tick or 0, by = by,
    parts = count(previous.elements), cost = own + 1, added = added, removed = removed, changed = changed }
  storage.lb.versions_cost = total() + own + 1
  while #list > MAX_PER_DESIGN do
    drop(id, 1)
  end
  prune(definitions, id)
  return true
end

-- The design was written anew without that being a version of it (its name, a design linked in from the world, a value renamed): the parts that
-- write changed go into the newest version's delta, as they were before it, so that the versions are still put together right.
function versions.carry(previous, stored)
  local list = previous and stored and previous ~= stored and root()[stored.id]
  local newest = list and list[#list]
  if not newest or newest.uuid ~= stored.uuid then
    return
  end
  local delta = element_delta(previous, stored)
  local more = 0
  for element_id, element in pairs(delta) do
    if newest.delta[element_id] == nil then
      newest.delta[element_id] = element
      more = more + 1
    end
  end
  if more > 0 then
    newest.cost = (newest.cost or 0) + more
    storage.lb.versions_cost = total() + more
  end
end

-- The versions of a design, newest first: { index, tick, by, parts, added, removed, changed } (index is what versions.get takes).
-- (added, removed and changed: what the save after it did to its parts)
function versions.of(id, current)
  local list = root()[id]
  local out = {}
  if not (list and current and belongs(id, list, { [id] = current })) then
    return out
  end
  for index = #list, 1, -1 do
    local entry = list[index]
    out[#out + 1] = { index = index, tick = entry.tick, by = entry.by, parts = entry.parts, added = entry.added, removed = entry.removed,
      changed = entry.changed }
  end
  return out
end

-- A version as a whole (put together from the design and the deltas: a table of its own, but its parts are those the design and the versions hold,
-- not to be changed), or nil.
function versions.get(id, index, current)
  local list = root()[id]
  if not (list and current and belongs(id, list, { [id] = current }) and list[index]) then
    return nil
  end
  local elements = {}
  for element_id, element in pairs(current.elements or {}) do
    elements[element_id] = element
  end
  for number = #list, index, -1 do
    for element_id, element in pairs(list[number].delta or {}) do
      elements[element_id] = element or nil
    end
  end
  local whole = {}
  for key, value in pairs(list[index].definition) do
    whole[key] = value
  end
  whole.elements = elements
  return whole
end

-- (for tests and the measuring tools) how much is kept: versions, own parts, designs with versions.
function versions.stats()
  local designs, entries = 0, 0
  for _, list in pairs(root()) do
    designs = designs + 1
    entries = entries + #list
  end
  return { designs = designs, entries = entries, cost = total(), budget = budget() }
end

-- (for tests) a smaller budget, or nil for the usual one.
function versions.set_budget(value)
  storage.lb.versions_budget = value
end

return versions
