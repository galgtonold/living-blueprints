-- Resolving a placement's conflicts: building the blueprint's version of a part ("master") or keeping what stands in the world ("local").
-- Used by the conflict windows (gui/click.lua, gui/edit.lua, gui/merge_part.lua) and the /lb-resolve command.
local library = require("runtime.library.library")
local instances = require("runtime.placements.instances")
local sync = require("runtime.placements.sync")
local map = require("runtime.placements.map")
local expand = require("core.expand")
local world = require("runtime.placements.world")

local conflicts = {}

local same_point, same_part = instances.same_point, instances.same_part

-- The conflict of a part: by its id, or, for a new part that takes the place of an old one (see core/diff.lua, "replaced"), by the old one's id too.
local function conflict_of(instance, element_id)
  for _, item in ipairs(instance.conflicts or {}) do
    if item.element_id == element_id or (item.replaces ~= nil and item.replaces == element_id) then
      return item
    end
  end
  return nil
end

-- Whether something the player keeps stands where a part goes: a building or a plan of theirs on its ground that is not ordered removed.
local function kept_on(surface, force, element_state)
  local hx, hy = world.half_extents(element_state)
  local p = element_state.position
  local area = { left_top = { x = p.x - hx - 0.5, y = p.y - hy - 0.5 }, right_bottom = { x = p.x + hx + 0.5, y = p.y + hy + 0.5 } }
  local entries = {}
  for _, entry in ipairs(world.capture(surface, force, area, true)) do
    entries[#entries + 1] = entry
  end
  for _, entry in ipairs(world.scan_ghosts(surface, force, area)) do
    entries[#entries + 1] = entry
  end
  for _, entry in ipairs(entries) do
    local standing = entry.world
    local going = standing and standing.valid and standing.type ~= "entity-ghost" and standing.to_be_deconstructed()
    if not going and world.overlaps(element_state, entry.state) then
      return true
    end
  end
  return false
end

-- Resolves a conflict for one element: "master" builds the master version,
-- "local" keeps what is in the world and stops flagging it.
-- Resolves one conflict on an instance. Returns {ok, key, detail, pending}.
-- `batch` (for many in a row, see gui_edit.resolve_all): the design's parts where they stand, worked out once for all of them, and the map not drawn
-- again for each (the caller does it once): resolving a hundred conflicts expanded the design and drew the map a hundred times.
-- `item`: the part's conflict, when it has one.
local function resolve_part(instance, element_id, choice, batch, item)
  local placed = batch and batch.placed
  if not placed then
    -- (each design copied when it is first looked at, not the whole library)
    placed = expand.instance_elements(library.read_lazily(), instance.definition, instances.transform(instance))
    if batch then
      batch.placed = placed
    end
  end
  local master = placed[element_id]
  if not master then
    -- The design removed this part. "Use design" removes the player's version of it;
    -- "Keep mine" stops tracking it and leaves it where it is.
    local base = instance.base[element_id]
    if not base then
      return { ok = false, key = "msg-element-missing" }
    end
    if choice == "master" then
      local surface = game.surfaces[instance.surface_index]
      local force = game.forces[instance.force]
      local area = {
        left_top = { x = base.position.x - 1, y = base.position.y - 1 },
        right_bottom = { x = base.position.x + 1, y = base.position.y + 1 },
      }
      for _, entry in ipairs(world.capture(surface, force, area, true)) do
        if entry.state.name == base.name and same_point(entry.state.position, base.position) then
          world.mark_for_removal(entry.world, force)
        end
      end
    end
    instance.base[element_id] = nil
    local remaining = {}
    for _, item in ipairs(instance.conflicts) do
      if item.element_id ~= element_id then
        remaining[#remaining + 1] = item
      end
    end
    instance.conflicts = remaining
    if not batch then
      map.refresh()
    end
    return { ok = true }
  end
  local surface = game.surfaces[instance.surface_index]
  local force = game.forces[instance.force]

  -- "Mine" for a part kept out by what stands on its spot keeps what stands there; the design's part then counts as taken (as if the player had
  -- removed it). Where nothing stands there any more, or what does is ordered removed (by the other choice of a merge, say), that would leave the
  -- spot empty and the part forgotten for good, with no conflict left to show it: the design's part is built instead.
  if choice == "local" and item and (item.code == "blocked" or item.code == "replaced") and not kept_on(surface, force, master) then
    choice = "master"
  end

  if choice == "master" then
    local area = {
      left_top = { x = master.position.x - 2, y = master.position.y - 2 },
      right_bottom = { x = master.position.x + 2, y = master.position.y + 2 },
    }
    -- Anything else on the footprint is in the way: it is ordered removed (a plan of it just goes), and the design's
    -- version is built once the way is clear. The player's own version of this part is removed the same way (so its items
    -- come back).
    local old = {}
    local entries = {}
    for _, entry in ipairs(world.capture(surface, force, area, true)) do
      entries[#entries + 1] = entry
    end
    for _, entry in ipairs(world.scan_ghosts(surface, force, area)) do
      entries[#entries + 1] = entry
    end
    local own_building
    for _, entry in ipairs(entries) do
      local is_own_version = same_point(entry.state.position, master.position)
        and same_part(entry.state.name, master.name)
      if is_own_version or world.overlaps(master, entry.state) then
        old[#old + 1] = entry.world
        if is_own_version and entry.state.name == master.name and entry.state.quality == master.quality and not entry.state.ghost
            and entry.world and entry.world.valid and entry.world.type ~= "entity-ghost" then
          own_building = entry.world
        end
      end
    end
    -- The player's version is the very building the design has there, differing only in its settings or the way it faces: changed in place,
    -- as a placement does with such a change (see sync), not taken down and built again.
    if own_building and #old == 1 and not own_building.to_be_deconstructed()
        and (own_building.direction == (master.direction or defines.direction.north) or pcall(function()
          own_building.direction = master.direction or defines.direction.north
          assert(own_building.direction == (master.direction or defines.direction.north))
        end))
        and world.apply_settings(surface, force, instance.definition, element_id, master) then
      old = {}
      if instance.pending then
        instance.pending[element_id] = nil
      end
      instance.base[element_id] = master
      local remaining = {}
      for _, item in ipairs(instance.conflicts) do
        if item.element_id ~= element_id then
          remaining[#remaining + 1] = item
        end
      end
      instance.conflicts = remaining
      if not batch then
        map.refresh()
      end
      return { ok = true }
    end
    -- (what is ordered removed already is not in a capture: the part waits for it all the same, rather than being refused for it)
    if #old > 0 or world.removal_pending(surface, force, master) then
      for _, world_entity in ipairs(old) do
        world.mark_for_removal(world_entity, force)
      end
      instance.pending = instance.pending or {}
      instance.pending[element_id] = true
      -- The decision is made; the placement now waits for the removal, and shows that.
      local remaining = {}
      for _, item in ipairs(instance.conflicts) do
        if item.element_id ~= element_id then
          remaining[#remaining + 1] = item
        end
      end
      instance.conflicts = remaining
      if not batch then
        map.refresh()
      end
      return { ok = true, pending = true }
    end
    sync.lay_foundation_for(instance, master)
    local built, reason = world.build_element(surface, force, instance.definition, element_id, master)
    if not built then
      -- Something the blueprint capture does not see is in the way (a rock, a tree): the way a blueprint is placed over it with Ctrl+Shift, it is
      -- marked for deconstruction and the part is placed as a plan.
      built, reason = world.build_element(surface, force, instance.definition, element_id, master, defines.build_mode.superforced)
    end
    if not built then
      return { ok = false, key = "msg-could-not-build", detail = tostring(reason) }
    end
  end

  -- "Keep mine" after a "Use design" that is still waiting: cancel the removal that was
  -- ordered, so the design's version is not built against the player's choice.
  if choice == "local" and instance.pending and instance.pending[element_id] then
    local surface = game.surfaces[instance.surface_index]
    local force = game.forces[instance.force]
    local area = {
      left_top = { x = master.position.x - 1, y = master.position.y - 1 },
      right_bottom = { x = master.position.x + 1, y = master.position.y + 1 },
    }
    -- Looked up directly: a blueprint capture does not reliably include entities marked for removal.
    for _, marked in pairs(surface.find_entities_filtered({ area = area, to_be_deconstructed = true,
      force = force })) do
      if marked.valid and same_part(marked.name, master.name) and same_point(marked.position, master.position) then
        marked.cancel_deconstruction(force)
      end
    end
    instance.pending[element_id] = nil
  end

  instance.base[element_id] = master
  local remaining = {}
  for _, item in ipairs(instance.conflicts) do
    if item.element_id ~= element_id then
      remaining[#remaining + 1] = item
    end
  end
  instance.conflicts = remaining
  if not batch then
    map.refresh()
  end
  return { ok = true }
end

function conflicts.resolve_core(instance, element_id, choice, batch)
  local item = conflict_of(instance, element_id)
  -- A new part that takes the place of an old one is one decision for both, made under the new part's id.
  if item and item.replaces then
    element_id = item.element_id
  end
  local result = resolve_part(instance, element_id, choice, batch, item)
  if result.ok and item and item.replaces then
    -- The old part's id is done with either way: the design's choice takes it down for the new part, and with the player's it stands as their
    -- version of the new part (matched to it by its place, see sync's match_locals).
    instance.base[item.replaces] = nil
    if instance.pending then
      instance.pending[item.replaces] = nil
    end
  end
  return result
end

-- Resolves one conflict. Returns {ok, key, detail, pending}. The interface uses this and
-- shows localised messages; the chat command below prints English.
-- `batch`: a table kept over many in a row (see resolve_core).
function conflicts.resolve_element(instance_id, element_id, choice, batch)
  local instance = instances.get(instance_id)
  if not (instance and element_id and (choice == "master" or choice == "local")) then
    return { ok = false, key = "msg-resolve-usage" }
  end
  return conflicts.resolve_core(instance, element_id, choice, batch)
end

-- Resolves the conflicts of a placement with a choice for each (element id -> "master" | "local"), as the merge windows apply them. Returns how many
-- were resolved, and the results that failed. The design's choices go first: what they take away is then gone (ordered removed) when a "Mine" next
-- to it is looked at, so that one cannot keep an empty spot (see resolve_part). In the order of the ids within each, so it is the same every time.
function conflicts.resolve_choices(instance_id, choices)
  local order = {}
  for element_id, choice in pairs(choices) do
    order[#order + 1] = { element_id = element_id, choice = choice }
  end
  table.sort(order, function(a, b)
    if a.choice ~= b.choice then
      return a.choice == "master"
    end
    return tostring(a.element_id) < tostring(b.element_id)
  end)
  -- (the design expanded once for all of them; the map is drawn again once, by the caller)
  local batch, done, failed = {}, 0, {}
  for _, entry in ipairs(order) do
    local result = conflicts.resolve_element(instance_id, entry.element_id, entry.choice, batch)
    if result.ok then
      done = done + 1
    else
      failed[#failed + 1] = result
    end
  end
  return done, failed
end

return conflicts
