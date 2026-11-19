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

  local seen = {}
  local all_ids = {}
  for _, map in ipairs({ base, locals, master }) do
    for element_id in pairs(map) do
      if not seen[element_id] then
        seen[element_id] = true
        all_ids[#all_ids + 1] = element_id
      end
    end
  end
  table.sort(all_ids)

  -- Elements the plan removes or replaces stop occupying their old space.
  local vacated = {}

  for _, element_id in ipairs(all_ids) do
    local base_sig = base[element_id]
    local master_state = master[element_id]
    local local_state = locals[element_id]
    local master_sig = master_state and master_sigs[element_id]
    if master_state and not master_sig then
      master_sig = canonical.of(master_state)
      master_sigs[element_id] = master_sig -- (kept by the caller, for the next time)
    end
    local local_sig = local_state and canonical.of(local_state)

    if base_sig and master_sig and local_sig then
      if master_sig == base_sig and local_sig == base_sig then
        -- nothing changed anywhere
      elseif master_sig == base_sig then
        plan.local_changes[#plan.local_changes + 1] = element_id
      elseif local_sig == base_sig then
        plan.actions[#plan.actions + 1] = { op = "replace", element_id = element_id, state = master_state }
        vacated[element_id] = true
        plan.base_updates[element_id] = master_sig
      elseif local_sig == master_sig then
        plan.base_updates[element_id] = master_sig
      else
        conflict(element_id, "changed in both master and world", "changed_both")
      end

    elseif base_sig and master_sig and not local_sig then
      if master_sig == base_sig then
        -- removed by the player, master unchanged: respect the removal
      else
        conflict(element_id, "removed in world but changed in master", "world_removed")
      end

    elseif base_sig and not master_sig and local_sig then
      if local_sig == base_sig then
        plan.actions[#plan.actions + 1] = { op = "remove", element_id = element_id }
        vacated[element_id] = true
        plan.base_updates[element_id] = false
      else
        conflict(element_id, "removed in master but modified in world", "master_removed")
      end

    elseif base_sig and not master_sig and not local_sig then
      plan.base_updates[element_id] = false

    elseif not base_sig and master_sig and local_sig then
      if master_sig == local_sig then
        plan.base_updates[element_id] = master_sig
      else
        conflict(element_id, "world holds a different entity at a new master element", "different_entity")
      end

    elseif not base_sig and master_sig and not local_sig then
      plan.actions[#plan.actions + 1] = { op = "add", element_id = element_id, state = master_state }
    end
  end

  -- Adds and replaces must not land on anything the world keeps.
  local occupants = {}
  for _, element_id in ipairs(sorted_keys(locals)) do
    if not vacated[element_id] then
      occupants[#occupants + 1] = { element_id = element_id, state = locals[element_id] }
    end
  end
  for index, state in ipairs(extras) do
    occupants[#occupants + 1] = { element_id = "extra:" .. index, state = state }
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
  if half_extents then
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
    if not grid then
      return occupants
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
    plan.base_updates[item.element_id] = base[item.element_id] or nil
  end

  table.sort(plan.local_changes)
  return plan
end

return diff
