-- Synchronises instances with their definitions.
--
-- For one instance: expand the current definition at the instance transform,
-- read the world inside the instance area, run the three-way plan from core.diff,
-- apply the actions and store the new base for everything that was applied.
local diff = require("core.diff")
local expand = require("core.expand")
local canonical = require("core.canonical")
local params = require("core.params")
local library = require("runtime.library.library")
local perf = require("runtime.base.perf")
local instances = require("runtime.placements.instances")
local world = require("runtime.placements.world")

local sync = {}

local MARGIN = 2

local function bounding_area(states)
  local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
  for _, element_state in pairs(states) do
    local p = element_state.position
    left, top = math.min(left, p.x), math.min(top, p.y)
    right, bottom = math.max(right, p.x), math.max(bottom, p.y)
  end
  return { left_top = { x = left - MARGIN, y = top - MARGIN }, right_bottom = { x = right + MARGIN, y = bottom + MARGIN } }
end

local function same_point(a, b)
  return math.abs(a.x - b.x) < 0.01 and math.abs(a.y - b.y) < 0.01
end

-- Two entity names are the same part when they are equal, or when they are in one
-- fast-replace group (an upgraded belt or pole is still the same placement).
local function same_part(name_a, name_b)
  if name_a == name_b then
    return true
  end
  local ok, group_a, group_b = pcall(function()
    return prototypes.entity[name_a].fast_replaceable_group, prototypes.entity[name_b].fast_replaceable_group
  end)
  return ok and group_a ~= nil and group_a == group_b
end

-- What a placed part is, leaving out whether it stands as a ghost: the text two parts are compared by.
local function plain(state_value)
  local copy = {}
  for key, value in pairs(state_value) do
    if key ~= "ghost" then
      copy[key] = value
    end
  end
  return canonical.of(copy)
end

-- Whether the building standing there can be upgraded in place to the one the design wants (the game's upgrade: same size, one fast-replace
-- group or the same building at another quality), and the state it has once that is done: what it is now, with the new name and quality. The
-- settings the design has beyond that (modules, say) follow when it stands, as any change of settings does.
local function upgrade_to(entity, current, target)
  if not (entity and entity.valid and entity.type ~= "entity-ghost" and current and target) then
    return nil
  end
  if current.name == target.name and (current.quality or "normal") == (target.quality or "normal") then
    return nil
  end
  if not same_point(current.position, target.position) or (current.direction or 0) ~= (target.direction or 0) then
    return nil
  end
  local old, new = prototypes.entity[current.name], prototypes.entity[target.name]
  if not (old and new and same_part(current.name, target.name) and old.tile_width == new.tile_width and old.tile_height == new.tile_height) then
    return nil
  end
  local state = {}
  for key, value in pairs(current) do
    state[key] = value
  end
  state.name, state.quality = target.name, target.quality
  return state
end

-- Orders the upgrade; or, when the design is back at what stands there while its upgrade waits, calls that off. Returns "ordered", "called off" or
-- nil (refused).
local function order_upgrade(entity, target, force)
  if entity.name == target.name and entity.quality.name == (target.quality or "normal") then
    local ok = pcall(function()
      entity.cancel_upgrade(force)
    end)
    return ok and "called off" or nil
  end
  local ok, done = pcall(function()
    return entity.order_upgrade({ force = force, target = { name = target.name, quality = target.quality or "normal" } })
  end)
  return (ok and done ~= false) and "ordered" or nil
end

-- Matches world entries to element ids. Base positions are tried first, so an
-- element the player has not moved still matches after the master changed it.
local function match_locals(base, master, entries)
  local locals, world_entities, extras = {}, {}, {}
  local used = {}

  -- An entity already marked for removal is matched last: when a replacement is built on the same
  -- spot, the new part must not be taken for the old one that is waiting to go.
  local rank, marked_ones, next_rank = {}, {}, 0
  for index, entry in ipairs(entries) do
    local world_entity = entry.world
    if world_entity ~= nil and world_entity.valid and world_entity.to_be_deconstructed() then
      marked_ones[#marked_ones + 1] = index
    else
      next_rank = next_rank + 1
      rank[index] = next_rank
    end
  end
  for _, index in ipairs(marked_ones) do
    next_rank = next_rank + 1
    rank[index] = next_rank
  end

  -- The entries by the square (1 x 1) they stand in, so a part is looked for only near its place.
  -- (by a number made of both coordinates, not a text: no string is made for each of the nine squares looked at for each part)
  local cells = {}
  local function cell_key(cx, cy)
    return cx * 4194304 + cy
  end
  local EMPTY = {}
  for index, entry in ipairs(entries) do
    local p = entry.state.position
    local key = cell_key(math.floor(p.x), math.floor(p.y))
    local cell = cells[key]
    if not cell then
      cell = {}
      cells[key] = cell
    end
    cell[#cell + 1] = index
  end

  local function find(element_state, element_id)
    local position = element_state.position
    local cx, cy = math.floor(position.x), math.floor(position.y)
    local best
    for dx = -1, 1 do
      for dy = -1, 1 do
        for _, index in ipairs(cells[cell_key(cx + dx, cy + dy)] or EMPTY) do
          local entry = entries[index]
          if not used[index] and (not best or rank[index] < rank[best]) and same_part(entry.state.name, element_state.name)
              and same_point(entry.state.position, position) then
            best = index
          end
        end
      end
    end
    if best then
      local entry = entries[best]
      used[best] = true
      local entry_state = entry.state
      if entry.ghost then
        -- Ghosts carry no settings; assume the intended ones.
        entry_state = {
          name = entry_state.name,
          quality = entry_state.quality,
          direction = entry_state.direction,
          position = entry_state.position,
          -- What was built from the design is what the ghost still holds, not the design's newer version.
          settings = (base[element_id] or master[element_id] or element_state).settings,
        }
      end
      locals[element_id] = entry_state
      world_entities[element_id] = entry.world
    end
  end

  for element_id, element_state in pairs(base) do
    find(element_state, element_id)
  end
  for element_id, element_state in pairs(master) do
    if not locals[element_id] then
      find(element_state, element_id)
    end
  end
  for index, entry in ipairs(entries) do
    if not used[index] then
      extras[#extras + 1] = entry.state
    end
  end
  return locals, world_entities, extras
end

-- The entity marked for removal that stands exactly where a part is wanted, or nil. (A search by place finds every entity whose box touches the
-- circle, so a large neighbour of the same kind would be taken for it.)
local function marked_at(surface, force, wanted)
  for _, found in ipairs(surface.find_entities_filtered({ position = wanted.position, radius = 0.5, name = wanted.name, force = force,
      to_be_deconstructed = true })) do
    if found.valid and math.abs(found.position.x - wanted.position.x) < 0.1 and math.abs(found.position.y - wanted.position.y) < 0.1 then
      return found
    end
  end
  return nil
end

-- The signature of a stored state, kept by the state itself (the states of a placement's base stay the same tables from one sync to the next, so
-- only what changed is worked out again; the cache is dropped with the tables, and not saved).
local signatures_of = setmetatable({}, { __mode = "k" })
-- The half sizes of stored states, kept by the state as the signatures are (see sync.instance, inside).
local extents_of = setmetatable({}, { __mode = "k" })
-- The parts of a placement's base that do not stand where its design has them, kept by the base (a check that changes nothing keeps the base).
local apart_of = setmetatable({}, { __mode = "k" })
-- The rows of the design's parts (see sync.instance): their height, and how far a part may reach out of its row.
local ROW = 8
local ROW_REACH = 6
-- What each placement's design made of it last time (see sync.instance).
local master_cache = {}

-- The entries of placements that are gone, dropped (see map.prune_caches).
function sync.prune_cache()
  local live = storage.lb and storage.lb.instances or {}
  for id in pairs(master_cache) do
    if live[id] == nil then
      master_cache[id] = nil
    end
  end
end

-- Parts the design now makes under other ids or in other places (a part became a part of a design inside it, the copies of a repeated design
-- moved): the very same part (name, place, direction, settings) that stands in the base under one id and is wanted under another is the same
-- part: it keeps what was known of it under the new id. Nothing is ordered removed and built again on a spot that is wanted as it stands.
-- Whether two states are the same as their signatures (canonical.of) would say, without writing the signatures out: most parts are as they were, and
-- comparing them field by field is many times quicker than writing out both (after a load no signature is known, and a sweep wrote thousands).
-- False when they differ, and when unsure: the signatures decide then.
local format = string.format
local function same_value(a, b)
  if a == b then
    return true
  end
  local kind = type(a)
  if kind ~= type(b) then
    return false
  end
  if kind == "number" then
    return format("%.12g", a) == format("%.12g", b) -- (as canonical.of writes them)
  end
  if kind ~= "table" then
    return false
  end
  local count = 0
  for key, value in pairs(a) do
    count = count + 1
    if not same_value(value, b[key]) then
      return false
    end
  end
  for _ in pairs(b) do
    count = count - 1
    if count < 0 then
      return false
    end
  end
  return count == 0
end

-- Two parts of a placement on the very same spot (a design holding a part where a design inside it has the same one, as a blueprint string or a
-- design made by script can have): one building stands there, and match_locals gave it to whichever came first. It goes to the part it fits
-- best: the one built as it stands (by name), then the one the design changed (to be upgraded, not taken for removed while it stands there).
-- The other is a part the world does not have, as before: with its design unchanged, nothing is done about it.
local function settle_stacked(base, master, locals, world_entities)
  local holders
  local function key(position)
    return math.floor(position.x * 2 + 0.5) * 4194304 + math.floor(position.y * 2 + 0.5)
  end
  local function score(element_id, name)
    local stored, wanted = base[element_id], master[element_id]
    return ((stored and stored.name == name) and 2 or 0) + ((stored and wanted and not same_value(stored, wanted)) and 1 or 0)
  end
  for element_id, stored in pairs(base) do
    if not locals[element_id] then
      -- (where every part stands, made only when one is missing: most checks find them all)
      if not holders then
        holders = {}
        for holder, state in pairs(locals) do
          local k = key(state.position)
          holders[k] = holders[k] or {}
          table.insert(holders[k], holder)
        end
      end
      for _, holder in ipairs(holders[key(stored.position)] or {}) do
        local state = locals[holder]
        if state and base[holder] and same_part(state.name, stored.name) and same_point(state.position, stored.position)
            and score(element_id, state.name) > score(holder, state.name) then
          locals[element_id], world_entities[element_id] = state, world_entities[holder]
          locals[holder], world_entities[holder] = nil, nil
          break
        end
      end
    end
  end
end

local function adopt_new_ids(instance, master, master_sigs)
  local base = instance.base
  local function master_sig(element_id)
    local signature = master_sigs[element_id]
    if signature == nil and master[element_id] then
      signature = canonical.of(master[element_id])
      master_sigs[element_id] = signature
    end
    return signature
  end
  local function base_sig(state)
    local signature = signatures_of[state]
    if signature == nil then
      signature = canonical.of(state)
      signatures_of[state] = signature
    end
    return signature
  end
  local stays, loose = {}, false
  for element_id, state in pairs(base) do
    local wanted = master[element_id]
    if wanted and (same_value(state, wanted) or master_sig(element_id) == base_sig(state)) then
      stays[element_id] = true
    else
      loose = true
    end
  end
  if not loose then
    return
  end
  -- What stands in the base but not as the design wants it under the same id, by what it is.
  local pool = {}
  for element_id, state in pairs(base) do
    if not stays[element_id] then
      local signature = base_sig(state)
      pool[signature] = pool[signature] or {}
      table.insert(pool[signature], element_id)
    end
  end
  local result, taken = {}, {}
  for element_id in pairs(stays) do
    result[element_id] = base[element_id]
  end
  for element_id in pairs(master) do
    if not stays[element_id] then
      local list = pool[master_sig(element_id)]
      if list and #list > 0 then
        local old = table.remove(list)
        result[element_id] = base[old]
        taken[old] = true
      end
    end
  end
  -- What was not taken over stays as it was (to be changed or removed as before), under its own id or, when that is used now, under a made one.
  for element_id, state in pairs(base) do
    if not stays[element_id] and not taken[element_id] then
      result[result[element_id] and (tostring(element_id) .. "~old") or element_id] = state
    end
  end
  for old in pairs(taken) do
    if instance.pending and instance.pending[old] then
      instance.pending[old] = nil
    end
  end
  instance.base = result
end

local function base_signature(element_state)
  local signature = signatures_of[element_state]
  if signature == nil then
    signature = canonical.of(element_state)
    signatures_of[element_state] = signature
  end
  return signature
end

-- The tiles a design lays (landfill, concrete...) with those of its child designs, as they lie for a placement.
-- Returns a list of {name, x, y} with the tile's centre.
local function design_tiles(definitions, definition_id, transform, active, result)
  local definition = definitions[definition_id]
  if not definition or active[definition_id] then
    return result
  end
  active[definition_id] = true
  for _, tile in ipairs(definition.tiles or {}) do
    local rotated = expand.transform_position({ x = tile.x + 0.5, y = tile.y + 0.5 }, transform)
    result[#result + 1] = { name = tile.name, x = rotated.x + transform.position.x, y = rotated.y + transform.position.y }
  end
  -- The designs inside are the ones the parameter values make of them (those left out lay no tiles).
  local values = params.values(definition, transform.params, definitions)
  for _, entry in ipairs(expand.child_links(definitions, definition, values, false, active)) do
    local child = expand.child_transform(entry.link, transform)
    child.params = entry.overrides
    design_tiles(definitions, entry.child_id, child, active, result)
  end
  active[definition_id] = nil
  return result
end

local function tile_ghost(surface, force, tile)
  local position = { x = math.floor(tile.x) + 0.5, y = math.floor(tile.y) + 0.5 }
  if surface.get_tile(position).name ~= tile.name
      and #surface.find_entities_filtered({ position = position, type = "tile-ghost", force = force }) == 0 then
    pcall(surface.create_entity, { name = "tile-ghost", ghost_name = tile.name, position = position, force = force })
  end
end

-- The tiles a design gained since the placement was last looked at are laid as ghosts (concrete, stone path...).
-- What the placement had before is not touched, so a tile the player took away stays away.
local function sync_tiles(instance, surface, force, tiles)
  -- A design with very many tiles is not followed tile by tile: remembering them all for every placement is too much.
  if #tiles > 4000 then
    instance.tiles_known = nil
    return
  end
  local known = {}
  local current = instance.tiles_known
  for _, tile in ipairs(tiles) do
    local key = tile.name .. "@" .. math.floor(tile.x) .. "," .. math.floor(tile.y)
    known[key] = true
    if current and not current[key] then
      tile_ghost(surface, force, tile)
    end
  end
  -- A placement made before tiles were followed, or just made, starts from what the design holds now.
  instance.tiles_known = known
end

-- A part built where the ground is missing (water, say) gets the foundation its design lays there, as a
-- blueprint places its tiles with its buildings: tile ghosts under the part's footprint.
local function lay_foundation(surface, force, tiles, element_state)
  local half_x, half_y = world.half_extents(element_state)
  local covered = {}
  for _, tile in ipairs(tiles) do
    if math.abs(tile.x - element_state.position.x) < half_x and math.abs(tile.y - element_state.position.y) < half_y then
      tile_ghost(surface, force, tile)
      covered[math.floor(tile.x) .. "," .. math.floor(tile.y)] = true
    end
  end
  -- Where the design lays nothing and the part would stand in water, landfill is laid, as a player would: a pump is the
  -- part that belongs in water.
  local prototype = prototypes.entity[element_state.name]
  if not prototypes.tile["landfill"] or (prototype and prototype.type == "offshore-pump") then
    return
  end
  local x, y = element_state.position.x, element_state.position.y
  for tx = math.floor(x - half_x + 0.01), math.ceil(x + half_x - 0.01) - 1 do
    for ty = math.floor(y - half_y + 0.01), math.ceil(y + half_y - 0.01) - 1 do
      if not covered[tx .. "," .. ty] then
        local ok, wet = pcall(function() return prototypes.tile[surface.get_tile(tx, ty).name].fluid ~= nil end)
        if ok and wet then
          tile_ghost(surface, force, { name = "landfill", x = tx + 0.5, y = ty + 0.5 })
        end
      end
    end
  end
end

-- Lays the foundation under a part about to be built for an instance (a resolved conflict builds one by itself).
function sync.lay_foundation_for(instance, element_state)
  local surface = game.surfaces[instance.surface_index]
  local force = game.forces[instance.force]
  if not (surface and force) then
    return
  end
  local tiles = design_tiles(library.peek_all(), instance.definition,
    instances.transform(instance), {}, {})
  lay_foundation(surface, force, tiles, element_state)
end

-- A building with an upgrade ordered (by an earlier sync, see order_upgrade below) is taken as what it is being upgraded to: the robots are on
-- their way, nothing is to be done about it meanwhile.
local function take_upgrades_under_way(world_entities, locals)
  for element_id, entity in pairs(world_entities) do
    if locals[element_id] and entity and entity.valid and entity.type ~= "entity-ghost" then
      local ok, wanted, quality = pcall(function()
        if entity.to_be_upgraded() then
          return entity.get_upgrade_target()
        end
      end)
      if ok and wanted then
        local state = {}
        for key, value in pairs(locals[element_id]) do
          state[key] = value
        end
        state.name = wanted.name
        state.quality = quality and quality.name or state.quality
        locals[element_id] = state
      end
    end
  end
end

-- A part the design replaced (a new id: an assembler swapped for a better one in the editor) that the world got already the same way (the old
-- part upgraded in place, modules and all): the new part is the one standing there, not a part blocked by the old one, which the design no
-- longer has and which was changed in the world. Matched by place and by being the very same.
local function match_replaced_parts(instance, base_view, full_master, master, locals, world_entities)
  local gone = {}
  for element_id, state in pairs(base_view) do
    if not full_master[element_id] and locals[element_id] then
      local p = state.position
      gone[p.x .. "," .. p.y] = gone[p.x .. "," .. p.y] or {}
      table.insert(gone[p.x .. "," .. p.y], element_id)
    end
  end
  if next(gone) then
    for element_id, wanted in pairs(master) do
      local here = not instance.base[element_id] and not locals[element_id] and gone[wanted.position.x .. "," .. wanted.position.y]
      -- (in a check of a region the view of the base is a part of it, kept apart: both are changed)
      if here then
        for index, old in ipairs(here) do
          if plain(locals[old]) == plain(wanted) then
            table.remove(here, index)
            locals[element_id], world_entities[element_id] = locals[old], world_entities[old]
            locals[old], world_entities[old] = nil, nil
            instance.base[old] = nil
            instance.base[element_id] = wanted
            base_view[old], base_view[element_id] = nil, wanted
            if instance.pending then
              instance.pending[old] = nil
            end
            break
          end
        end
      end
    end
  end
end

-- A part marked for removal by an earlier replacement, which the design now wants again exactly as it
-- stands there, is kept: the removal is called off. Found by place, since a part swapped and swapped back
-- in the editor has a new id.
-- A part starts waiting (an upgrade or a removal the robots have not done yet): where it waits is kept with it (instance.pending_at), so the
-- once-a-second look (control.lua) finds it even when the placement has no part under that id yet.
local function wait_for(instance, element_id, kind, element_state)
  instance.pending[element_id] = kind
  -- (a new wait is looked at afresh, whatever an earlier one under this id left)
  if instance.pending_resumed then
    instance.pending_resumed[element_id] = nil
  end
  if element_state and element_state.position then
    local hx, hy = world.half_extents(element_state)
    instance.pending_at = instance.pending_at or {}
    instance.pending_at[element_id] = { x = element_state.position.x, y = element_state.position.y, hx = hx, hy = hy }
  end
end

local function call_off_wanted_removals(surface, force, instance, master, locals, world_entities)
  for element_id, wanted in pairs(master) do
    -- (only a part the placement never had under this id: one it has, marked by the player with the deconstruction planner, is theirs to take
    -- down - captures leave marked parts out, so it only looks missing here)
    if not locals[element_id] and instance.base[element_id] == nil then
      local marked = marked_at(surface, force, wanted)
      if marked and marked.valid and marked.direction == (wanted.direction or defines.direction.north) then
        marked.cancel_deconstruction(force)
        world.apply_settings(surface, force, instance.definition, element_id, wanted)
        instance.base[element_id] = wanted
        locals[element_id] = wanted
        world_entities[element_id] = marked
      end
    end
  end
end

-- Name the blocking entity in conflicts, so players see what is in the way.
local function name_blockers(plan, extras, locals)
  for _, item in ipairs(plan.conflicts) do
    if item.code == "blocked" or item.code == "replaced" then
      local extra_index = tonumber(string.match(item.blocker_id or "", "^extra:(%d+)$"))
      local blocker = nil
      if extra_index and extras[extra_index] then
        blocker = extras[extra_index]
      elseif item.blocker_id and locals[item.blocker_id] then
        blocker = locals[item.blocker_id]
      end
      if blocker then
        item.blocker = blocker.name
      end
    end
  end
end

-- (pieces of sync.instance)
-- The design's circuit wires are connected between the parts that stand there (buildings or their ghosts): in a region, those that end in it
-- (`master` is the part of the design in the region, `full_master` all of it). Worked out once while the design stays as it is, kept with its
-- parts: see master_cache.
local function connect_design_wires(instance, definitions, master_key, master, full_master, region, surface, force)
  local kept = master_cache[instance.id]
  local ok_wires, wires = true, kept and kept.key == master_key and kept.wires
  if not wires then
    ok_wires, wires = pcall(expand.local_wires, definitions, instance.definition, instance.params)
    if ok_wires then
      wires = world.with_child_pole_wires(full_master, wires)
      if kept and kept.key == master_key then
        kept.wires = wires
      end
    end
  end
  if ok_wires and region then
    local touching = {}
    for _, wire in ipairs(wires) do
      if master[wire.a] or master[wire.b] then
        touching[#touching + 1] = wire
      end
    end
    wires = touching
  end
  if ok_wires and #wires > 0 then
    -- (the parts only looked up by id: not copied)
    world.connect_wires(surface, force, wires, full_master)
  end
  -- Wires the design had when last built here and has no longer (taken away or moved in the editor) are taken away here too: connecting alone
  -- left every old wire in every placement, and networks that should be apart were joined. Known per placement by the wires last built
  -- (instance.built_wires), so a wire the player added by hand is never touched. Worked out on checks of the whole placement.
  if ok_wires and not region then
    local now, by_key = {}, {}
    for _, wire in ipairs(wires) do
      local key = world.wire_key(wire)
      now[key] = true
      by_key[key] = wire
    end
    local gone = {}
    for key, wire in pairs(instance.built_wires or {}) do
      if not now[key] then
        gone[#gone + 1] = wire
      end
    end
    if #gone > 0 then
      -- (the old wire's ends by the old ids: the parts that stand there now, looked up in what the placement had)
      local states = {}
      for _, wire in ipairs(gone) do
        states[wire.a] = full_master[wire.a] or (instance.base and instance.base[wire.a])
        states[wire.b] = full_master[wire.b] or (instance.base and instance.base[wire.b])
      end
      world.disconnect_wires(surface, force, gone, states)
    end
    instance.built_wires = by_key
  end
end

-- After a check of a region: what is known of the parts outside it (`outside(element_id)`) stays, their conflicts and changes are kept, those of
-- the region are the new ones of `plan`.
local function keep_outside_region(instance, plan, outside)
  local conflicts, changes = {}, {}
  for _, item in ipairs(instance.conflicts or {}) do
    if outside(item.element_id) then
      conflicts[#conflicts + 1] = item
    end
  end
  for _, item in ipairs(plan.conflicts) do
    conflicts[#conflicts + 1] = item
  end
  for _, element_id in ipairs(instance.local_changes or {}) do
    if outside(element_id) then
      changes[#changes + 1] = element_id
    end
  end
  for _, element_id in ipairs(plan.local_changes) do
    changes[#changes + 1] = element_id
  end
  table.sort(changes)
  instance.conflicts = conflicts
  instance.local_changes = changes
end

-- A conflict whose two sides agree is none: the design and the world have the same part (a ghost of it, or the built one), so whichever the player
-- chose would change nothing. It is dropped, and the part counts as in step with the design (`agreed(element_id, design)` is told). Every
-- conflict left keeps its three sides, so they can be shown side by side: what was built from the design before, what the design says now, and
-- what stands in the world.
local function settle_conflicts(plan, instance, master, locals, agreed)
  local kept = {}
  for _, item in ipairs(plan.conflicts) do
    local element_id = item.element_id
    local design, mine = element_id and master[element_id], element_id and locals[element_id]
    -- (a part the design replaced is never this: the old part standing as the new one is matched to it before, see match_replaced_parts)
    if design and mine and plain(design) == plain(mine) and not item.replaces then
      agreed(element_id, design)
    else
      kept[#kept + 1] = item
    end
  end
  plan.conflicts = kept
  for _, item in ipairs(plan.conflicts) do
    local element_id = item.element_id
    if element_id then
      -- A part the design replaced (see core/diff.lua, "replaced"): what was built and what stands are those of the old part, which stands there.
      local own = item.replaces or element_id
      item.states = { base = instance.base[own], design = master[element_id], mine = locals[own] }
    end
  end
end

-- Applies one instance. Returns the plan that was executed.
-- `region` ({ left, top, right, bottom }, optional): only the parts of the placement in it are looked at, and only what stands there; what is known of
-- the others stays as it is. For a check after the player built or removed something there: checking all of a large placement for each change held the
-- tick up for twenty milliseconds. Only while the design is the one last checked (a changed design is checked whole).
function sync.instance(instance_id, definitions, region, with_tiles)
  -- (how many things sync did to the world: what is built, ordered removed or changed; a placement that only waits does none)
  local done = 0
  local instance = instances.get(instance_id)
  if not instance then
    return nil
  end
  -- A placement of a design that no longer exists is skipped, not an error.
  -- (whether the design exists, and its values, looked at in the stored designs: `definitions` copies a design when it is first looked up in it, and
  -- that is needed only when the design is worked out again; a check of a strip of a large placement copied all its thousands of parts each time)
  if not library.peek(instance.definition) then
    return nil
  end
  local surface = game.surfaces[instance.surface_index]
  local force = game.forces[instance.force]
  if not (surface and force) then
    return nil
  end

  -- Values chosen for parameters the design no longer has are forgotten.
  if instance.params then
    local kept = params.sanitize(library.peek(instance.definition), instance.params, library.peek_all())
    instance.params = next(kept) ~= nil and kept or nil
  end
  local stage = perf.stages("syncing a placement")
  local transform = instances.transform(instance)
  -- What the design makes of a placement only changes with the designs, the placement's values or its place: worked out again then and not at
  -- every sync (the sweeps look at a placement again and again), together with the signatures of its parts.
  local master_key = canonical.of({ instance.definition, instance.params or {}, transform, library.reach_stamp(instance.definition, instance.params) })
  local cached = master_cache[instance.id]
  local master, master_sigs
  -- (a check of a region only while what the design makes of the placement is the one its last whole check worked with: when anything changed,
  -- the parts may have other ids, which only a check of all of it brings over; the design's version alone did not show it when parts became a
  -- design inside. Told by what the placement keeps (`checked_key`), not by what this machine happens to have worked out already: after a load,
  -- or on a machine that joined, a check of a region stays one, and every machine decides alike.)
  if instance.checked_key ~= master_key then
    region = nil
  end
  local cache_hit = cached and cached.key == master_key
  if cache_hit then
    master, master_sigs = cached.master, cached.sigs
  else
    master = expand.instance_elements(definitions, instance.definition, transform)
    master_sigs = {}
    master_cache[instance.id] = { key = master_key, master = master, sigs = master_sigs }
  end
  stage("expanding the design")
  -- (the design's tiles, worked out when they are needed: a check of a strip that builds nothing needs none)
  local tiles
  local function design_tiles_now()
    -- (read from the stored designs as they are: only their tiles are looked at, and copying a large design to read them was tens of milliseconds)
    tiles = tiles or design_tiles(library.peek_all(), instance.definition, transform, {}, {})
    return tiles
  end
  if not region or with_tiles then
    sync_tiles(instance, surface, force, design_tiles_now())
  end
  local function build(element_id, target)
    lay_foundation(surface, force, design_tiles_now(), target)
    return world.build_element(surface, force, instance.definition, element_id, target)
  end
  -- (the area of all of it, when all of it is looked at; a check of a region looks at the region)
  local area
  if not region then
    area = bounding_area(master)
    for _, element_state in pairs(instance.base) do
      local p = element_state.position
      area.left_top.x, area.left_top.y = math.min(area.left_top.x, p.x - MARGIN), math.min(area.left_top.y, p.y - MARGIN)
      area.right_bottom.x, area.right_bottom.y = math.max(area.right_bottom.x, p.x + MARGIN), math.max(area.right_bottom.y, p.y + MARGIN)
    end
  end
  -- The part of it looked at: all of it, or the parts that reach into the region (with what stands in the region).
  local full_master, full_base = master, instance.base
  local function inside(state)
    if not region then
      return true
    end
    -- (the size of each part kept with it: a large placement checked a strip at a time looks at every part for each strip)
    local extent = extents_of[state]
    if not extent then
      local hx, hy = world.half_extents(state)
      extent = { hx, hy }
      extents_of[state] = extent
    end
    local hx, hy = extent[1], extent[2]
    local p = state.position
    return p.x + hx > region.left and p.x - hx < region.right and p.y + hy > region.top and p.y - hy < region.bottom
  end
  local base_view = instance.base
  if region then
    local kept_master, kept_base = {}, {}
    -- (the design's parts found by the rows they stand in, and the base's by those and by the few that do not stand where the design has them: a
    -- large placement is checked a strip at a time, and looking at all its parts for each strip cost more than the strip)
    local entry = master_cache[instance.id]
    local rows = entry and entry.rows
    if not rows then
      rows = {}
      for element_id, state in pairs(master) do
        local row = math.floor(state.position.y / ROW)
        rows[row] = rows[row] or {}
        table.insert(rows[row], element_id)
      end
      if entry then
        entry.rows = rows
      end
    end
    for row = math.floor((region.top - ROW_REACH) / ROW), math.floor((region.bottom + ROW_REACH) / ROW) do
      for _, element_id in ipairs(rows[row] or {}) do
        local state = master[element_id]
        if inside(state) then
          kept_master[element_id] = state
        end
        local stored = instance.base[element_id]
        if stored and inside(stored) then
          kept_base[element_id] = stored
        end
      end
    end
    local apart = apart_of[instance.base]
    if not apart then
      apart = {}
      for element_id, state in pairs(instance.base) do
        local wanted = master[element_id]
        if not (wanted and wanted.position.x == state.position.x and wanted.position.y == state.position.y) then
          apart[#apart + 1] = element_id
        end
      end
      apart_of[instance.base] = apart
    end
    for _, element_id in ipairs(apart) do
      local state = instance.base[element_id]
      if state and inside(state) then
        kept_base[element_id] = state
      end
    end
    master, base_view = kept_master, kept_base
    -- (what stands in the region, and a little around it: a part that reaches into it from outside is read whole)
    area = { left_top = { x = region.left - MARGIN, y = region.top - MARGIN }, right_bottom = { x = region.right + MARGIN, y = region.bottom + MARGIN } }
  end

  -- A design with no parts and nothing built from it has nothing to look at (the area would be infinite).
  if area.left_top.x == math.huge or area.left_top.x ~= area.left_top.x then
    instance.conflicts = {}
    return { actions = {}, conflicts = {}, base_updates = {}, local_changes = {} }
  end
  stage("tiles and area")
  local entries = {}
  for _, entry in ipairs(world.capture(surface, force, area, true)) do
    entries[#entries + 1] = entry
  end
  for _, entry in ipairs(world.scan_ghosts(surface, force, area)) do
    entries[#entries + 1] = entry
  end

  stage("reading the world")
  -- (parts the design gave new ids: only when the design changed, which is checked whole)
  if not region then
    adopt_new_ids(instance, master, master_sigs)
    -- (which gives the placement a new base: the one looked at is that one)
    base_view, full_base = instance.base, instance.base
  end
  local locals, world_entities, extras = match_locals(base_view, master, entries)
  settle_stacked(base_view, master, locals, world_entities)
  take_upgrades_under_way(world_entities, locals)
  match_replaced_parts(instance, base_view, full_master, master, locals, world_entities)
  stage("matching")
  -- Everything that was built from it is gone (removed, not destroyed: what is destroyed leaves a ghost) and nothing is waiting: there is nothing left
  -- to follow the design. The placement is let go of by the sweep (see control.lua, check_placement); the game's undo brings it back with its parts.
  -- (Only one that had something in the world once: one of which nothing was seen yet is not empty, only not there yet.)
  if next(locals) then
    instance.seen = true
  elseif not region and instance.seen and next(instance.base or {}) and next(master) and not next(instance.pending or {}) then
    return { actions = {}, conflicts = {}, base_updates = {}, local_changes = {}, emptied = true, done = 0 }
  end

  call_off_wanted_removals(surface, force, instance, master, locals, world_entities)

  -- A replacement waits until the old element is gone (deconstructed by the player or bots);
  -- only then is the new element built.
  instance.pending = instance.pending or {}
  local pending_failures = {}
  -- (a state as it is compared: whether it is a ghost or built does not count)
  local function same_state(a, b)
    return plain(a) == plain(b)
  end
  for element_id in pairs(instance.pending) do
    local wanted = master[element_id]
    if region and not wanted and full_master[element_id] then
      -- (a waiting part outside the region: left for its own check)
      goto next_pending
    end
    -- The design went back to what stands there: the waiting removal is called off, not carried out.
    local marked = wanted and marked_at(surface, force, wanted)
    if marked and marked.valid and marked.direction == (wanted.direction or defines.direction.north) then
      done = done + 1
      marked.cancel_deconstruction(force)
      instance.pending[element_id] = nil
      instance.base[element_id] = wanted
      world.apply_settings(surface, force, instance.definition, element_id, wanted)
    elseif not wanted then
      instance.pending[element_id] = nil
    elseif instance.pending[element_id] == "upgrade" and locals[element_id] then
      -- An upgrade under way: once the building stands as the new one (no upgrade waiting on it any more), it is in step but for what the
      -- design sets beyond that, which the plan below brings (modules, say).
      local entity = world_entities[element_id]
      local waiting = entity and entity.valid and select(2, pcall(function() return entity.to_be_upgraded() end)) == true
      if not waiting and locals[element_id].name == wanted.name then
        instance.pending[element_id] = nil
        instance.base[element_id] = locals[element_id]
        base_view[element_id] = locals[element_id]
      end
    elseif locals[element_id] and same_state(locals[element_id], wanted) then
      -- What the design wants stands there already (the removal was called off, or taken back): nothing is waiting any more.
      instance.pending[element_id] = nil
      instance.base[element_id] = wanted
    elseif not locals[element_id] and not world.occupied(surface, master[element_id])
        and not world.removal_pending(surface, force, master[element_id]) then
      -- The replacement is a ghost to build, like any other new part.
      local built, reason = build(element_id, master[element_id])
      instance.pending[element_id] = nil
      if built then
        done = done + 1
        instance.base[element_id] = master[element_id]
      else
        pending_failures[#pending_failures + 1] = {
          element_id = element_id,
          reason = "could not build replacement: " .. tostring(reason),
          code = "could_not_build",
        }
      end
    end
    ::next_pending::
  end

  -- A part whose replacement is waiting is not planned again: it is built by the pending step
  -- above once its old part is gone, so it does not reappear as a conflict every second.
  local function without_pending(map)
    -- (nothing waiting, as is usual: the map itself, not a copy of thousands of parts)
    if not next(instance.pending) then
      return map
    end
    local kept = {}
    for element_id, value in pairs(map) do
      if not instance.pending[element_id] then
        kept[element_id] = value
      end
    end
    return kept
  end
  stage("pending")
  local plan = diff.plan({
    -- (the base as states: their signatures are written out only for the parts that are not plainly the same, see same_value)
    base_states = without_pending(base_view),
    base_sig = base_signature,
    locals = without_pending(locals),
    extras = extras,
    master = without_pending(master),
    master_sigs = master_sigs,
  }, { overlaps = world.overlaps, half_extents = world.half_extents, same = same_value })

  stage("planning")
  name_blockers(plan, extras, locals)

  for _, failure in ipairs(pending_failures) do
    plan.conflicts[#plan.conflicts + 1] = failure
  end

  local conflicted = {}
  for _, item in ipairs(plan.conflicts) do
    conflicted[item.element_id] = true
  end

  -- (the new base, a copy of the old one made at the first change: a check that changes nothing, as most do, copies nothing; copying the base of a
  -- placement of thousands of parts at every check of each of its strips made more work for the collection of garbage than the check itself)
  local new_base, copied = instance.base, false
  local function writable()
    if not copied then
      local copy = {}
      for element_id, element_state in pairs(instance.base) do
        copy[element_id] = element_state
      end
      new_base, copied = copy, true
    end
    return new_base
  end

  -- (what is to go is ordered removed before what is to come is built: a part that takes the place of another, as when a parameter picks another
  -- design, would otherwise be built while the old one still stands, which is no conflict, only a wait)
  local ordered = {}
  for _, action in ipairs(plan.actions) do
    if action.op ~= "add" then
      ordered[#ordered + 1] = action
    end
  end
  for _, action in ipairs(plan.actions) do
    if action.op == "add" then
      ordered[#ordered + 1] = action
    end
  end
  -- What this sync builds and orders removed is in its new base already: the events the game raises for it do not queue the placement to be checked
  -- again (see mark_changed in control.lua; that check read the whole library and synced the placement once more, a twentieth of a second after a
  -- parameter swapped a hundred belts). Kept to this tick, so a sync that fails half way does not hide later changes.
  storage.lb.syncing_tick = game.tick
  -- (the plans of parts that are replaced are all taken away first, so that a new plan is not refused for the old one of the part next to it)
  local destroyed_ghost = {}
  for _, action in ipairs(plan.actions) do
    if action.op == "replace" then
      local old = world_entities[action.element_id]
      if old and old.valid and old.type == "entity-ghost" then
        old.destroy()
        destroyed_ghost[action.element_id] = true
      end
    end
  end
  -- A part the design took away and a new one at its very place (the editor gives a building swapped for a better one a new id): where the one
  -- standing there can be upgraded to the new one, it is, in place, with what is in it, as the game's upgrade planner does; not taken down and
  -- built again.
  local removal_at, upgrade_from, upgraded_away = {}, {}, {}
  -- (the parts upgraded now: their base is what stands once the upgrade is done, not the design's part, see below)
  local upgrading = {}
  for _, action in ipairs(ordered) do
    if action.op == "remove" and locals[action.element_id] then
      local p = locals[action.element_id].position
      removal_at[p.x .. "," .. p.y] = action.element_id
    end
  end
  for _, action in ipairs(ordered) do
    if action.op == "add" and master[action.element_id] then
      local p = master[action.element_id].position
      local old = removal_at[p.x .. "," .. p.y]
      if old and not upgraded_away[old] and upgrade_to(world_entities[old], locals[old], master[action.element_id]) then
        upgrade_from[action.element_id], upgraded_away[old] = old, true
      end
    end
  end
  for _, action in ipairs(ordered) do
    local element_id = action.element_id
    if action.op == "remove" and upgraded_away[element_id] then
      -- (it becomes the new part: see upgrade_from)
      writable()[element_id] = nil
    elseif action.op == "add" and upgrade_from[element_id] then
      local old = upgrade_from[element_id]
      local after = upgrade_to(world_entities[old], locals[old], master[element_id])
      local how = order_upgrade(world_entities[old], master[element_id], force)
      if how then
        done = done + 1
        writable()[element_id], upgrading[element_id] = after, true
        -- (an upgrade under way waits, as a replacement does: see the waiting parts above)
        if how == "ordered" then
          wait_for(instance, element_id, "upgrade", master[element_id])
        end
      else
        -- (refused: taken down and built again, as before)
        world.mark_for_removal(world_entities[old], force)
        local built = build(element_id, master[element_id])
        if built then
          writable()[element_id] = master[element_id]
        else
          wait_for(instance, element_id, true, master[element_id])
        end
      end
    elseif action.op == "remove" then
      done = done + 1
      world.mark_for_removal(world_entities[element_id], force)
      writable()[element_id] = nil
    elseif action.op == "replace" then
      local old = world_entities[element_id]
      local current = locals[element_id]
      -- (what the plan builds: the design's part, or it with what the player changed of it kept, see diff.merge; the base is the design's part
      -- either way, see the base updates below)
      local target = action.state or master[element_id]
      local marked = destroyed_ghost[element_id] and marked_at(surface, force, target)
      if marked and marked.valid and marked.direction == (target.direction or defines.direction.north) then
        -- A plan put over a building ordered removed, and the design went back to that building: the removal is called off instead
        done = done + 1
        marked.cancel_deconstruction(force)
        world.apply_settings(surface, force, instance.definition, element_id, target)
        writable()[element_id] = target
      elseif destroyed_ghost[element_id] then
        -- A plan, not a building: it is simply drawn again with the new settings.
        local built, reason = build(element_id, target)
        if built then
          done = done + 1
          writable()[element_id] = target
        else
          conflicted[element_id] = true
          plan.conflicts[#plan.conflicts + 1] = { element_id = element_id, reason = "could not build: " .. tostring(reason),
            code = "could_not_build" }
        end
      elseif old and old.valid and old.type ~= "entity-ghost" and select(2, pcall(function() return old.to_be_upgraded() end)) == true then
        -- (its upgrade is on the way: the settings follow once it stands, at a later check)
        writable()[element_id], upgrading[element_id] = base_view[element_id] or current, true
      elseif old and old.valid and current and current.name == target.name
        and same_point(current.position, target.position) and current.quality == target.quality
        and (current.direction == target.direction or pcall(function()
          -- Turned in place, as a player would rotate it: nothing is rebuilt.
          old.direction = target.direction
          assert(old.direction == target.direction)
        end)) then
        -- Only its settings or its direction changed: applied in place.
        done = done + 1
        world.apply_settings(surface, force, instance.definition, element_id, target)
        writable()[element_id] = target
      elseif upgrade_to(old, current, target) and order_upgrade(old, target, force) then
        -- Another building of the same kind and size (a better assembler, or a better quality of it): upgraded in place, with what is in it, as the
        -- game's upgrade planner does; the settings follow once it stands.
        done = done + 1
        writable()[element_id], upgrading[element_id] = upgrade_to(old, current, target), true
        wait_for(instance, element_id, "upgrade", target)
      else
        -- The old element is ordered deconstructed and the plan of the new one is put down over it at once, as a blueprint pasted over it does: the
        -- robots take both in one go (a stone furnace that a parameter made a steel furnace was taken away first, and the new plan came only after).
        -- Where the game refuses the plan while the old one stands, the new one is built once it is gone.
        done = done + 1
        world.mark_for_removal(old, force)
        local built = build(element_id, target)
        if built then
          writable()[element_id] = target
        else
          wait_for(instance, element_id, true, target)
        end
      end
    else
      local built, reason = build(element_id, master[element_id])
      if built then
        done = done + 1
        writable()[element_id] = master[element_id]
      elseif world.removal_pending(surface, force, master[element_id]) then
        -- Something that stands there is ordered removed: it is built once that is gone, as a replacement is (not a conflict meanwhile).
        wait_for(instance, element_id, true, master[element_id])
      else
        conflicted[element_id] = true
        plan.conflicts[#plan.conflicts + 1] = { element_id = element_id, reason = "could not build: " .. tostring(reason),
          code = "could_not_build" }
      end
    end
  end

  storage.lb.syncing_tick = nil

  for element_id, value in pairs(plan.base_updates) do
    if not conflicted[element_id] and not instance.pending[element_id] and not upgrading[element_id]
        and (not region or base_view[element_id] or master[element_id]) then
      if value == false then
        writable()[element_id] = nil
      elseif master[element_id] then
        writable()[element_id] = master[element_id]
      end
    end
  end

  settle_conflicts(plan, instance, master, locals, function(element_id, design)
    writable()[element_id] = design
  end)
  stage("applying")
  instance.base = new_base
  connect_design_wires(instance, definitions, master_key, master, full_master, region, surface, force)
  stage("wires")
  if region then
    keep_outside_region(instance, plan, function(element_id)
      local state = element_id and (full_master[element_id] or full_base[element_id])
      return not (state and inside(state))
    end)
  else
    instance.conflicts = plan.conflicts
    instance.local_changes = plan.local_changes
  end
  instance.synced_version = library.peek(instance.definition).version
  if not region then
    instance.checked_key = master_key
  end
  plan.done = done
  stage(string.format("checked %s, %d parts, %s", region and "a strip" or "whole", table_size(instance.base or {}), cache_hit and "cached" or "expanded"))
  return plan
end

-- Whether a design contains another, through its links or through a design parameter that may name it.
local function depends_on(definitions, definition_id, target)
  return expand.depends_on(definitions, definition_id, target)
end
sync.depends_on = depends_on

-- Cancels the removals still waiting for a placement, before it is stopped: the old parts stay
-- where they are, instead of being removed and never replaced.
function sync.cancel_waiting(instance)
  local surface = game.surfaces[instance.surface_index]
  local force = game.forces[instance.force]
  if not (surface and force) then
    return
  end
  for element_id in pairs(instance.pending or {}) do
    local base = instance.base[element_id]
    if base then
      local area = {
        left_top = { x = base.position.x - 1, y = base.position.y - 1 },
        right_bottom = { x = base.position.x + 1, y = base.position.y + 1 },
      }
      for _, marked in pairs(surface.find_entities_filtered({ area = area, to_be_deconstructed = true,
        force = force })) do
        -- Only the part this placement was replacing: a neighbour's removal is left alone.
        if marked.valid and same_part(marked.name, base.name) and same_point(marked.position, base.position) then
          marked.cancel_deconstruction(force)
        end
      end
    end
  end
  instance.pending = {}
end

-- Whether a placement has a design parameter set to the design (or to one that contains it).
function sync.names_design(definitions, instance, definition_id)
  local definition = definitions[instance.definition]
  for _, param in ipairs(definition and definition.params or {}) do
    local chosen = param.type == "design" and instance.params and instance.params[param.id]
    if chosen and (chosen == definition_id or depends_on(definitions, chosen, definition_id)) then
      return true
    end
  end
  return false
end

-- Brings every placement of the design (and of the designs that contain it) in step with it. With `budget` (a number of parts): placements are
-- synced at once while the parts synced stay within it, at least one; the rest go first in the sweep's queue, which checks a few a step (saving a
-- design placed many times synced all of them in the tick of the save, which held it up for a fraction of a second).
function sync.definition_changed(definition_id, budget)
  local definitions = library.read_all()
  -- (`ids`: every placement it concerns, for the map to draw again those alone, see gui/edit.lua; those queued are drawn again by the sweep)
  local summary = { instances = 0, conflicts = 0, ids = {} }
  local spent, later = 0, {}
  -- (which placements it concerns, from the stored designs as they are: through `definitions`, a copy of each design was made to look at its links,
  -- for every placement in the world, at each save)
  local stored = library.peek_all()
  local concerns = {}
  local function concerned(instance)
    local id = instance.definition
    if concerns[id] == nil then
      concerns[id] = id == definition_id or depends_on(stored, id, definition_id)
    end
    return concerns[id] or sync.names_design(stored, instance, definition_id)
  end
  for _, instance in ipairs(instances.sorted()) do
    if concerned(instance) then
      summary.instances = summary.instances + 1
      summary.ids[#summary.ids + 1] = instance.id
      local size = table_size(instance.base or {})
      if budget and spent > 0 and spent + size > budget then
        later[#later + 1] = instance.id
      else
        spent = spent + size
        sync.instance(instance.id, definitions)
        summary.conflicts = summary.conflicts + #instances.get(instance.id).conflicts
      end
    end
  end
  if #later > 0 then
    local queue = storage.lb.sweep or {}
    storage.lb.sweep_region = storage.lb.sweep_region or {}
    for index = #later, 1, -1 do
      table.insert(queue, 1, later[index])
      -- (checked whole: the design changed)
      storage.lb.sweep_region[later[index]] = false
    end
    storage.lb.sweep = queue
    summary.queued = #later
  end
  return summary
end

sync.same_part = same_part

return sync
