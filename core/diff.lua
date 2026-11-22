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
local canonical = require("core.canonical")

local diff = {}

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
        conflict(element_id, "changed in both master and world", "changed_both")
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

  -- Conflicts keep their previous base so they persist until resolved.
  for _, item in ipairs(plan.conflicts) do
    plan.base_updates[item.element_id] = base_sig_of(item.element_id) or nil
  end

  table.sort(plan.local_changes)
  return plan
end

return diff
