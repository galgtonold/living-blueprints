-- Three-way comparison between an instance's base, its current world state and
-- the master's desired state. Pure logic: no Factorio API calls.
--
--   base    : element id -> canonical signature of the state last synchronised
--   local   : element id -> state currently in the world (matched elements only)
--   extras  : list of states currently in the world that match no element id
--   master  : element id -> state the master now wants
--   options.overlaps(a, b) -> boolean, decides whether two states occupy the same space
--   options.half_extents(state) -> half width, half height: when given, only the parts near each new one are tried with overlaps (a placement of
--     hundreds of parts swapping a hundred of them tried each against every part, tens of thousands of tries)
--   input.base_states, input.base_sig(state): the base as states, its signatures worked out only when needed (in place of `base`)
--   options.same(a, b) -> true when two states are surely the same (as their signatures would say): most parts are unchanged, and comparing them
--     so is many times quicker than writing out their signatures; when it says no, the signatures decide
--
-- Returns a plan:
--   actions        : list of {op = "add" | "remove" | "replace", element_id, state}
--   conflicts      : list of {element_id, reason}
--   base_updates   : element id -> signature to store, or false to forget the element
--   local_changes  : list of element ids the player changed (kept as they are)
--
-- A conflict is { element_id, reason, code, ... }. Its codes: "changed_both", "world_removed", "master_removed", "different_entity", "blocked"
-- (blocker_id: what stands in the way) and "replaced" (replaces: the id of the old part the new one takes the place of, see pair_replacements).
-- Where both the base and the world's state of a part are known, `change` says what the player did to it (see diff.change_of).
local canonical = require("core.canonical")

local diff = {}

-- What a state is apart from where it stands, which way it faces and what it is: its settings and the rest, as text to compare.
local function rest_of(state)
  local copy = {}
  for key, value in pairs(state) do
    if key ~= "name" and key ~= "quality" and key ~= "position" and key ~= "direction" and key ~= "ghost" then
      copy[key] = value
    end
  end
  return canonical.of(copy)
end

local function close(a, b)
  return math.abs(a - b) < 0.01
end

-- What the player did to a part, from what was built (`before`) to what stands now: "turned" (only its direction), "settings" (only its settings),
-- "turned-settings" (both), "other" (another building, quality or place), or nil when nothing a player sees differs. The window says it in words,
-- so a part that was only turned by hand reads as turned, not as some change.
function diff.change_of(before, now)
  if not (before and now) then
    return nil
  end
  if before.name ~= now.name or before.quality ~= now.quality or not (before.position and now.position)
      or not close(before.position.x, now.position.x) or not close(before.position.y, now.position.y) then
    return "other"
  end
  -- (a state that does not say its direction faces north, direction 0)
  local turned = (before.direction or 0) ~= (now.direction or 0)
  local settings = rest_of(before) ~= rest_of(now)
  if turned and settings then
    return "turned-settings"
  elseif turned then
    return "turned"
  elseif settings then
    return "settings"
  end
  return nil
end

-- A part both the design and the player changed, where they changed different things of it: the design one setting of a splitter (its output
-- priority), the player another (its input priority). The part as the design has it with what the player changed kept, or nil when they changed
-- the same thing differently, or the part itself (another building, quality or place). Settings are compared one by one, the rest of the state
-- (its direction, a recipe) as a whole each.
local SAME_PART = { name = true, quality = true, position = true, ghost = true }
local function sig(value)
  return type(value) == "table" and canonical.of(value) or tostring(value)
end
local function merge_value(base, master, world)
  local b, m, w = sig(base), sig(master), sig(world)
  if m == b or m == w then
    return true, world
  elseif w == b then
    return true, master
  end
  return false
end
function diff.merge(base, master, world)
  if not (base and master and world) or base.name ~= master.name or base.name ~= world.name
      or sig(base.quality) ~= sig(master.quality) or sig(base.quality) ~= sig(world.quality) then
    return nil
  end
  for _, state in ipairs({ master, world }) do
    if not (base.position and state.position) or not close(base.position.x, state.position.x) or not close(base.position.y, state.position.y) then
      return nil
    end
  end
  local merged = {}
  for key, value in pairs(master) do
    merged[key] = value
  end
  local keys = {}
  for _, state in ipairs({ base, master, world }) do
    for key in pairs(state) do
      if not SAME_PART[key] then
        keys[key] = true
      end
    end
  end
  for key in pairs(keys) do
    local b, m, w = base[key], master[key], world[key]
    if key == "direction" then
      b, m, w = b or 0, m or 0, w or 0
    end
    if key == "settings" and (type(b) == "table" or b == nil) and (type(m) == "table" or m == nil) and (type(w) == "table" or w == nil)
        and (m ~= nil or w ~= nil) then
      -- (one setting at a time)
      b, m, w = b or {}, m or {}, w or {}
      local settings, names = {}, {}
      for _, map in ipairs({ b, m, w }) do
        for name in pairs(map) do
          names[name] = true
        end
      end
      for name in pairs(names) do
        local ok, value = merge_value(b[name], m[name], w[name])
        if not ok then
          return nil
        end
        settings[name] = value
      end
      merged.settings = next(settings) ~= nil and settings or (master.settings and {} or nil)
    else
      local ok, value = merge_value(b, m, w)
      if not ok then
        return nil
      end
      merged[key] = value
    end
  end
  return merged
end

local function default_overlaps(a, b)
  return a.name == b.name and a.position.x == b.position.x and a.position.y == b.position.y
end

local function sorted_keys(map)
  local keys = {}
  for key in pairs(map) do
    keys[#keys + 1] = key
  end
  table.sort(keys)
  return keys
end

function diff.plan(input, options)
  options = options or {}
  local overlaps = options.overlaps or default_overlaps

  local base, locals, extras, master = input.base or {}, input.locals or {}, input.extras or {}, input.master or {}
  local master_sigs = input.master_sigs or {}
  local base_states, same = input.base_states, options.same
  local function base_sig_of(element_id)
    local signature = base[element_id]
    if signature == nil and base_states and base_states[element_id] ~= nil then
      signature = input.base_sig(base_states[element_id])
      base[element_id] = signature
    end
    return signature
  end

  local plan = {
    actions = {},
    conflicts = {},
    base_updates = {},
    local_changes = {},
  }

  -- A conflict carries a stable code (for the interface) and a readable reason (for logs).
  -- When the part is known (a blocked addition), its name and position are kept too, so the
  -- window can name the part and point at it.
  local function conflict(element_id, reason, code, blocker_id, state)
    plan.conflicts[#plan.conflicts + 1] = {
      element_id = element_id,
      reason = reason,
      code = code,
      blocker_id = blocker_id,
      part = state and state.name,
      position = state and state.position,
    }
  end

  -- (every element once; the actions and conflicts are put in the order of their ids after, as if the elements were gone through in that order:
  -- sorting the ids of every part of a placement at every check cost more than the rest of the comparison)
  local seen = {}
  local all_ids = {}
  for _, map in ipairs({ base_states or base, locals, master }) do
    for element_id in pairs(map) do
      if not seen[element_id] then
        seen[element_id] = true
        all_ids[#all_ids + 1] = element_id
      end
    end
  end

  -- Elements the plan removes or replaces stop occupying their old space.
  local vacated = {}

  for _, element_id in ipairs(all_ids) do
    local base_state = base_states and base_states[element_id]
    local has_base = base_state ~= nil or base_sig_of(element_id) ~= nil
    local master_state = master[element_id]
    local local_state = locals[element_id]
    local master_sig, local_sig
    local function master_signature()
      if master_sig == nil then
        master_sig = master_sigs[element_id]
        if not master_sig then
          master_sig = canonical.of(master_state)
          master_sigs[element_id] = master_sig -- (kept by the caller, for the next time)
        end
      end
      return master_sig
    end
    local function local_signature()
      local_sig = local_sig or canonical.of(local_state)
      return local_sig
    end
    -- (whether master and base, local and base, local and master are the same)
    local function master_is_base()
      return (same ~= nil and base_state ~= nil and same(master_state, base_state)) or master_signature() == base_sig_of(element_id)
    end
    local function local_is_base()
      return (same ~= nil and base_state ~= nil and same(local_state, base_state)) or local_signature() == base_sig_of(element_id)
    end
    local function local_is_master()
      return (same ~= nil and same(local_state, master_state)) or local_signature() == master_signature()
    end

    if has_base and master_state and local_state then
      local master_same = master_is_base()
      if master_same and local_is_base() then
        -- nothing changed anywhere
      elseif master_same then
        plan.local_changes[#plan.local_changes + 1] = element_id
      elseif local_is_base() then
        plan.actions[#plan.actions + 1] = { op = "replace", element_id = element_id, state = master_state }
        vacated[element_id] = true
        plan.base_updates[element_id] = master_signature()
      elseif local_is_master() then
        plan.base_updates[element_id] = master_signature()
      else
        -- (changed on both sides, but different things of it: what the design changed is applied, what the player changed is kept, and the part
        -- stands as the player's change from then on)
        local merged = base_state and diff.merge(base_state, master_state, local_state)
        if merged then
          plan.actions[#plan.actions + 1] = { op = "replace", element_id = element_id, state = merged }
          vacated[element_id] = true
          plan.base_updates[element_id] = master_signature()
        else
          conflict(element_id, "changed in both master and world", "changed_both")
        end
      end

    elseif has_base and master_state and not local_state then
      if master_is_base() then
        -- removed by the player, master unchanged: respect the removal
      else
        conflict(element_id, "removed in world but changed in master", "world_removed")
      end

    elseif has_base and not master_state and local_state then
      if local_is_base() then
        plan.actions[#plan.actions + 1] = { op = "remove", element_id = element_id }
        vacated[element_id] = true
        plan.base_updates[element_id] = false
      else
        conflict(element_id, "removed in master but modified in world", "master_removed")
      end

    elseif has_base and not master_state and not local_state then
      plan.base_updates[element_id] = false

    elseif not has_base and master_state and local_state then
      if local_is_master() then
        plan.base_updates[element_id] = master_signature()
      else
        conflict(element_id, "world holds a different entity at a new master element", "different_entity")
      end

    elseif not has_base and master_state and not local_state then
      plan.actions[#plan.actions + 1] = { op = "add", element_id = element_id, state = master_state }
    end
  end
  local function by_id(a, b)
    return a.element_id < b.element_id
  end
  table.sort(plan.actions, by_id)
  table.sort(plan.conflicts, by_id)

  -- Adds and replaces must not land on anything the world keeps. (What is in the world is listed, and put on the grid, only when something is
  -- to be built: a check that builds nothing does neither.)
  local occupants
  local function list_occupants()
    occupants = {}
    for _, element_id in ipairs(sorted_keys(locals)) do
      if not vacated[element_id] then
        occupants[#occupants + 1] = { element_id = element_id, state = locals[element_id] }
      end
    end
    for index, state in ipairs(extras) do
      occupants[#occupants + 1] = { element_id = "extra:" .. index, state = state }
    end
  end

  -- (the occupants by the cells of a grid their boxes reach into: a new part is tried only with those in its own cells, in their order)
  local CELL = 8
  local half_extents = options.half_extents
  local function cells_of(state, visit)
    local hx, hy = half_extents(state)
    local x, y = state.position.x, state.position.y
    for cx = math.floor((x - hx) / CELL), math.floor((x + hx) / CELL) do
      for cy = math.floor((y - hy) / CELL), math.floor((y + hy) / CELL) do
        visit(cx .. "," .. cy)
      end
    end
  end
  local grid
  local function make_grid()
    grid = {}
    for index, occupant in ipairs(occupants) do
      cells_of(occupant.state, function(key)
        local list = grid[key]
        if not list then
          list = {}
          grid[key] = list
        end
        list[#list + 1] = index
      end)
    end
  end
  local function near(state)
    if not occupants then
      list_occupants()
    end
    if not half_extents then
      return occupants
    end
    if not grid then
      make_grid()
    end
    local indices, seen_index = {}, {}
    cells_of(state, function(key)
      for _, index in ipairs(grid[key] or {}) do
        if not seen_index[index] then
          seen_index[index] = true
          indices[#indices + 1] = index
        end
      end
    end)
    table.sort(indices)
    local list = {}
    for i, index in ipairs(indices) do
      list[i] = occupants[index]
    end
    return list
  end

  local accepted = {}
  for _, action in ipairs(plan.actions) do
    if action.op ~= "remove" then
      local blocked_by = nil
      for _, occupant in ipairs(near(action.state)) do
        if occupant.element_id ~= action.element_id and overlaps(action.state, occupant.state) then
          blocked_by = occupant.element_id
          break
        end
      end
      if blocked_by then
        conflict(action.element_id, "blocked by world entity " .. blocked_by, "blocked", blocked_by, action.state)
        plan.base_updates[action.element_id] = nil
      else
        accepted[#accepted + 1] = action
      end
    else
      accepted[#accepted + 1] = action
    end
  end
  plan.actions = accepted

  -- A part the design replaced at the very same place (the editor gives a part made another one, an inserter made a fast inserter, a new id) whose
  -- old part the player changed (turned it, say): the old id is removed in the design but changed here, and the new id is blocked by the old part.
  -- That is one decision, not two: shown as two, their defaults took the old part away and kept the new one out, and the spot stayed empty. One
  -- conflict under the new id, which names the old one (`replaces`): the design's choice builds the new part in place of what stands there, the
  -- player's keeps what stands there.
  local removed_at = {}
  local function spot(state)
    return math.floor(state.position.x * 100 + 0.5) .. "," .. math.floor(state.position.y * 100 + 0.5)
  end
  local function footprint(state)
    local hx, hy = half_extents(state)
    return math.min(hx, hy), math.max(hx, hy)
  end
  local function same_footprint(a, b)
    if not half_extents then
      return true
    end
    -- (turned either way: a part turned by the player, or in the design, covers the same ground)
    local a1, a2 = footprint(a)
    local b1, b2 = footprint(b)
    return close(a1, b1) and close(a2, b2)
  end
  for _, item in ipairs(plan.conflicts) do
    local standing = locals[item.element_id]
    if item.code == "master_removed" and standing then
      local key = spot(standing)
      removed_at[key] = removed_at[key] or {}
      table.insert(removed_at[key], item)
    end
  end
  if next(removed_at) then
    local paired = {}
    for _, item in ipairs(plan.conflicts) do
      local wanted = master[item.element_id]
      -- (a new part only: one the placement had already and the design moved there is not a replacement)
      if item.code == "blocked" and wanted and base_sig_of(item.element_id) == nil then
        for _, old in ipairs(removed_at[spot(wanted)] or {}) do
          local standing = locals[old.element_id]
          if not paired[old] and same_footprint(wanted, standing) and overlaps(wanted, standing) then
            paired[old] = true
            item.code = "replaced"
            item.reason = "replaced in master, changed in world"
            item.replaces = old.element_id
            item.blocker_id = old.element_id
            -- (the old part keeps its base, as a conflict does, until the decision is made)
            plan.base_updates[old.element_id] = base_sig_of(old.element_id) or nil
            break
          end
        end
      end
    end
    if next(paired) then
      local kept = {}
      for _, item in ipairs(plan.conflicts) do
        if not paired[item] then
          kept[#kept + 1] = item
        end
      end
      plan.conflicts = kept
    end
  end

  -- What the player did to the part in conflict, where what was built and what stands are both known.
  if base_states then
    for _, item in ipairs(plan.conflicts) do
      local own = item.replaces or item.element_id
      if item.code == "changed_both" or item.code == "master_removed" or item.code == "replaced" then
        item.change = diff.change_of(base_states[own], locals[own])
      end
    end
  end

  -- Conflicts keep their previous base so they persist until resolved.
  for _, item in ipairs(plan.conflicts) do
    plan.base_updates[item.element_id] = base_sig_of(item.element_id) or nil
  end

  table.sort(plan.local_changes)
  return plan
end

return diff
