-- Everything that touches the actual surface: capturing states, scanning ghosts,
-- overlap tests and applying actions. Uses the blueprint API for capture and build,
-- because it carries settings and wires that a plain create_entity call would not.
local state = require("runtime.base.state")
local save_token = require("runtime.library.save_token")
local compat = require("runtime.parts.compat")

local world = {}

local function scratch()
  local stack = storage.lb.scratch
  if not (stack and stack.valid) then
    local inventory = game.create_inventory(1)
    stack = inventory[1]
    stack.set_stack({ name = "blueprint", count = 1 })
    storage.lb.scratch = stack
  end
  stack.clear_blueprint()
  return stack
end

-- The force of the ghost copies the snapping grid shows around a design in the editing area (see lab/outline.lua). It is a friend of the editor's
-- force, so its ghosts are taken into blueprints made there; they are left out again.
local PREVIEW = "lb-preview"

-- Takes the ghost copies out of a blueprint made just now (`mapping`: the blueprint's entity numbers to what they were made from), with their wires.
function world.strip_preview(stack, mapping)
  if not (stack and stack.valid_for_read and stack.is_blueprint_setup() and mapping) then
    return 0
  end
  local entities = stack.get_blueprint_entities() or {}
  local renumber, kept = {}, {}
  for _, entity in ipairs(entities) do
    local source = mapping[entity.entity_number]
    if not (source and source.valid and source.force.name == PREVIEW) then
      kept[#kept + 1] = entity
      renumber[entity.entity_number] = #kept
    end
  end
  if #kept == #entities then
    return 0
  end
  for _, entity in ipairs(kept) do
    entity.entity_number = renumber[entity.entity_number]
    if entity.wires then
      local wires = {}
      for _, wire in ipairs(entity.wires) do
        if renumber[wire[1]] and renumber[wire[3]] then
          wires[#wires + 1] = { renumber[wire[1]], wire[2], renumber[wire[3]], wire[4] }
        end
      end
      entity.wires = #wires > 0 and wires or nil
    end
  end
  if #kept > 0 then
    stack.set_blueprint_entities(kept)
  else
    stack.clear_blueprint()
  end
  return #entities - #kept
end

-- Captures every entity in the area. Returns a list of
-- {state = element state (absolute position), tags = entity tags, world = LuaEntity}.
-- With skip_ghosts, ghosts are left out (sync reads them with scan_ghosts instead).
function world.capture(surface, force, area, skip_ghosts)
  local stack = scratch()
  local mapping = stack.create_blueprint({
    surface = surface,
    force = force,
    area = area,
    include_entities = true,
    include_fuel = true,
    include_modules = true,
    include_station_names = true,
    include_trains = false,
  })
  local captured = {}
  if not stack.is_blueprint_setup() then
    -- An area of ghosts alone does not make a Factorio blueprint, so the ghosts are read directly.
    if not skip_ghosts then
      for _, entry in ipairs(world.scan_ghosts(surface, force, area)) do
        captured[#captured + 1] = { state = entry.state, tags = entry.tags, world = entry.world, foreign = state.foreign_tags(entry.tags) }
      end
    end
    return captured
  end
  for _, entity in ipairs(stack.get_blueprint_entities() or {}) do
    local world_entity = mapping[entity.entity_number]
    local is_ghost = world_entity and world_entity.valid and world_entity.type == "entity-ghost"
    -- (the ghost copies the snapping grid shows around a design are no part of anything: see world.strip_preview)
    local preview = world_entity and world_entity.valid and world_entity.force.name == PREVIEW
    if not (skip_ghosts and is_ghost) and not preview then
      captured[#captured + 1] = {
        state = state.from_blueprint_entity(entity),
        tags = entity.tags or {},
        world = world_entity,
        -- (other mods' tags: a plan's own, or what the mod would give a part standing there in a player's blueprint, see runtime/parts/compat.lua)
        foreign = state.foreign_tags(entity.tags) or (not is_ghost and compat.tags_of(world_entity)) or nil,
        -- The entity's number in the blueprint and its wires (tuples of numbers and connector ids), from which the
        -- design keeps the circuit wires between its parts (see wires_between).
        number = entity.entity_number,
        wires = entity.wires,
      }
    end
  end
  return captured
end

-- The circuit wires between captured parts, each once, as {a, ca, b, cb}: element ids and connector ids. `id_of`
-- gives the element id of an entry, or nil for one that is not part of the design.
function world.wires_between(entries, id_of)
  local by_number = {}
  for _, entry in ipairs(entries) do
    local id = id_of(entry)
    if id and entry.number then
      by_number[entry.number] = id
    end
  end
  local seen, list = {}, {}
  for _, entry in ipairs(entries) do
    local id = id_of(entry)
    if id and entry.wires then
      for _, wire in ipairs(entry.wires) do
        local other = by_number[wire[3]]
        if wire[1] == entry.number and other then
          local first, second = { id, wire[2] }, { other, wire[4] }
          if tostring(first[1]) .. ":" .. first[2] > tostring(second[1]) .. ":" .. second[2] then
            first, second = second, first
          end
          local key = first[1] .. ":" .. first[2] .. "|" .. second[1] .. ":" .. second[2]
          if not seen[key] then
            seen[key] = true
            list[#list + 1] = { a = first[1], ca = first[2], b = second[1], cb = second[2] }
          end
        end
      end
    end
  end
  table.sort(list, function(x, y)
    return x.a .. x.ca .. x.b .. x.cb < y.a .. y.ca .. y.b .. y.cb
  end)
  return list
end

-- The wires of a design as they are built (`elements`: the expanded parts by id, `wires` as expand.local_wires gives them): a wire to a part that is
-- no longer there is left out (a design inside was saved again and its poles have new ids), and the poles of the designs inside are joined to the
-- nearest pole they reach that is not in their network yet, as the editing area joins them (see lab/outline.lua, connect_child_poles). So the copies
-- of a repeated design stay joined after a pole was moved inside it.
local POLE_COPPER = defines.wire_connector_id.pole_copper

function world.with_child_pole_wires(elements, wires)
  local kept = {}
  for _, wire in ipairs(wires or {}) do
    if elements[wire.a] and elements[wire.b] then
      kept[#kept + 1] = wire
    end
  end
  local poles, reach = {}, {}
  for id, element_state in pairs(elements) do
    local prototype = prototypes.entity[element_state.name]
    if prototype and prototype.type == "electric-pole" then
      poles[#poles + 1] = id
      local ok, distance = pcall(prototype.get_max_wire_distance, element_state.quality or "normal")
      -- (2.1 has no max_wire_distance field: read, it is an error outside the guard; asked for a quality that is gone, the normal one)
      if not ok then
        ok, distance = pcall(prototype.get_max_wire_distance, "normal")
      end
      reach[id] = ok and distance or 7.5
    end
  end
  if #poles < 2 then
    return kept
  end
  table.sort(poles)
  -- (the networks the copper wires make, by a union of their poles)
  local parent = {}
  local function root(id)
    while parent[id] and parent[id] ~= id do
      id = parent[id]
    end
    return id
  end
  for _, id in ipairs(poles) do
    parent[id] = id
  end
  for _, wire in ipairs(kept) do
    if wire.ca == POLE_COPPER and wire.cb == POLE_COPPER and parent[wire.a] and parent[wire.b] then
      parent[root(wire.a)] = root(wire.b)
    end
  end
  for _, id in ipairs(poles) do
    if string.find(id, "/", 1, true) then
      local here = elements[id].position
      local best, best_distance
      for _, other in ipairs(poles) do
        if other ~= id and root(other) ~= root(id) then
          local there = elements[other].position
          local dx, dy = there.x - here.x, there.y - here.y
          local distance = math.sqrt(dx * dx + dy * dy)
          if distance <= math.min(reach[id], reach[other]) and (not best_distance or distance < best_distance) then
            best, best_distance = other, distance
          end
        end
      end
      if best then
        kept[#kept + 1] = { a = id, ca = POLE_COPPER, b = best, cb = POLE_COPPER }
        parent[root(best)] = root(id)
      end
    end
  end
  return kept
end

-- Connects the circuit wires of a design to the buildings (or their ghosts) standing at the parts' places. `states`
-- maps element ids to states with absolute positions. Wires with a part missing are left for when it exists.
function world.connect_wires(surface, force, wires, states)
  local function entity_of(element_state)
    local found = surface.find_entities_filtered({ position = element_state.position, radius = 0.3, name = element_state.name, force = force })[1]
    if found then
      return found
    end
    for _, ghost in pairs(surface.find_entities_filtered({ position = element_state.position, radius = 0.3, type = "entity-ghost", force = force })) do
      if ghost.ghost_name == element_state.name then
        return ghost
      end
    end
  end
  local cache = {}
  local function lookup(id)
    if cache[id] == nil then
      cache[id] = states[id] and entity_of(states[id]) or false
    end
    return cache[id]
  end
  local connected = 0
  for _, wire in ipairs(wires or {}) do
    local one, two = lookup(wire.a), lookup(wire.b)
    if one and two then
      pcall(function()
        local first = one.get_wire_connector(wire.ca, true)
        local second = two.get_wire_connector(wire.cb, true)
        if not first.is_connected_to(second, defines.wire_origin.player) then
          if first.connect_to(second, false, defines.wire_origin.player) then
            connected = connected + 1
          end
        end
      end)
    end
  end
  return connected
end

-- Takes away wires a design no longer has (`wires`, as connect_wires takes them) between the buildings standing at the parts' places: only a
-- connection made like the design's own (player origin), between the two parts it joined. Ends that are gone are left (nothing to undo there).
function world.disconnect_wires(surface, force, wires, states)
  local cache = {}
  local function lookup(id)
    if cache[id] == nil then
      local element_state = states[id]
      local found = element_state and surface.find_entities_filtered({ position = element_state.position, radius = 0.3, name = element_state.name,
        force = force })[1]
      if not found and element_state then
        for _, ghost in pairs(surface.find_entities_filtered({ position = element_state.position, radius = 0.3, type = "entity-ghost", force = force })) do
          if ghost.ghost_name == element_state.name then
            found = ghost
          end
        end
      end
      cache[id] = found or false
    end
    return cache[id]
  end
  local removed = 0
  for _, wire in ipairs(wires or {}) do
    local one, two = lookup(wire.a), lookup(wire.b)
    if one and two then
      pcall(function()
        local first = one.get_wire_connector(wire.ca, false)
        local second = two.get_wire_connector(wire.cb, false)
        if first and second and first.disconnect_from(second, defines.wire_origin.player) then
          removed = removed + 1
        end
      end)
    end
  end
  return removed
end

-- A text for one wire, the same whichever end is named first.
function world.wire_key(wire)
  local a, b = wire.a .. "#" .. tostring(wire.ca), wire.b .. "#" .. tostring(wire.cb)
  if a > b then
    a, b = b, a
  end
  return a .. "|" .. b
end

local VEHICLE_TYPES = { locomotive = true, ["cargo-wagon"] = true, ["fluid-wagon"] = true, ["artillery-wagon"] = true }
world.VEHICLE_TYPES = VEHICLE_TYPES

-- The trains standing in an area, as blueprint entities (fuel, schedule, orientation, couplings) with positions
-- relative to `origin` and numbers from 1. Trains are kept apart from a design's parts: they move, so a placement
-- never compares or rebuilds them; they come with the design's blueprint and the editing area.
function world.capture_trains(surface, force, area, origin)
  -- (most areas have none: the blueprint made of all of it to find them took 66 ms for a city block of the megabase)
  local types = {}
  for name in pairs(VEHICLE_TYPES) do types[#types + 1] = name end
  if surface.count_entities_filtered({ area = area, force = force, type = types, limit = 1 }) == 0 then
    return {}
  end
  local stack = scratch()
  stack.create_blueprint({ surface = surface, force = force, area = area, include_entities = true, include_fuel = true,
    include_modules = true, include_trains = true })
  local kept, renumber = {}, {}
  for _, entity in ipairs(stack.is_blueprint_setup() and stack.get_blueprint_entities() or {}) do
    local prototype = prototypes.entity[entity.name]
    if prototype and VEHICLE_TYPES[prototype.type] then
      renumber[entity.entity_number] = #kept + 1
      kept[#kept + 1] = entity
    end
  end
  for index, entity in ipairs(kept) do
    entity.entity_number = index
    entity.position = { x = entity.position.x - origin.x, y = entity.position.y - origin.y }
    entity.tags = nil
    local connections = entity.stock_connections
    if connections then
      local fixed = {}
      for key, number in pairs(connections) do
        fixed[key] = key == "stock" and index or renumber[number]
      end
      entity.stock_connections = fixed
    end
  end
  return kept
end

-- Ghosts in the area, as element-like entries without settings.
function world.scan_ghosts(surface, force, area)
  local entries = {}
  for _, ghost in pairs(surface.find_entities_filtered({ area = area, type = "entity-ghost", force = force })) do
    entries[#entries + 1] = {
      state = {
        name = ghost.ghost_name,
        quality = (ghost.quality and ghost.quality.name) or "normal",
        direction = ghost.direction,
        position = { x = ghost.position.x, y = ghost.position.y },
        settings = nil,
      },
      tags = ghost.tags or {},
      world = ghost,
      ghost = true,
    }
  end
  return entries
end

-- (The size of each kind of part, found once: prototypes do not change while the game runs.)
local box_sizes = {}

local function half_extents(element_state)
  local size = box_sizes[element_state.name]
  if not size then
    local ok, prototype = pcall(function()
      return prototypes.entity[element_state.name]
    end)
    size = { 0.5, 0.5 }
    if ok and prototype and prototype.collision_box then
      local box = prototype.collision_box
      size = { (box.right_bottom.x - box.left_top.x) / 2, (box.right_bottom.y - box.left_top.y) / 2 }
    end
    box_sizes[element_state.name] = size
  end
  local half_x, half_y = size[1], size[2]
  -- Directions are sixteenths of a turn: east and west (4 and 12) are quarter turns, so
  -- the box is turned on its side there.
  local quarter = (element_state.direction or 0) % 8
  if quarter == 4 then
    half_x, half_y = half_y, half_x
  end
  return half_x, half_y
end

-- Half the width and height of a part's footprint, as placed.
world.half_extents = half_extents

-- Geometric overlap of two element states using their collision boxes.
function world.overlaps(a, b)
  local ax, ay = half_extents(a)
  local bx, by = half_extents(b)
  return math.abs(a.position.x - b.position.x) < ax + bx and math.abs(a.position.y - b.position.y) < ay + by
end

-- Deconstruction is a plan, so the player or bots carry it out. A ghost has nothing
-- to deconstruct, so it is removed directly.
function world.mark_for_removal(world_entity, force)
  if not (world_entity and world_entity.valid) then
    return
  end
  if world_entity.type == "entity-ghost" then
    world_entity.destroy()
  else
    world_entity.order_deconstruction(force)
  end
end

-- Entities cannot be built on chunks that were never generated, which happens for
-- instances far from the player. Generate the chunk under the element first.
local function ensure_chunk(surface, position)
  local chunk = { x = math.floor(position.x / 32), y = math.floor(position.y / 32) }
  if not surface.is_chunk_generated(chunk) then
    surface.request_to_generate_chunks(position, 1)
    surface.force_generate_chunk_requests()
  end
end

-- True while a building that overlaps the part is marked for removal and has not gone yet (a part is not built over it).
function world.removal_pending(surface, force, element_state)
  local hx, hy = world.half_extents(element_state)
  local x, y = element_state.position.x, element_state.position.y
  for _, marked in pairs(surface.find_entities_filtered({ area = { { x - hx + 0.05, y - hy + 0.05 }, { x + hx - 0.05, y + hy - 0.05 } },
      to_be_deconstructed = true, force = force })) do
    if marked.valid and marked.type ~= "entity-ghost" then
      return true
    end
  end
  return false
end

-- True while an entity of this part still stands on its spot, including one marked for removal.
-- Captures leave marked entities out, so this is what keeps a replacement from being built on top.
function world.occupied(surface, element_state)
  return #surface.find_entities_filtered({
    position = element_state.position,
    radius = 0.5,
    name = element_state.name,
  }) > 0
end

-- Other mods' tags kept with a part of a design (see state.foreign_tags), by the design and the part's id in a placement ("link/part" for a part
-- of a design inside): filled in by library.lua, which knows the designs.
function world.element_tags(definition_id, element_id)
  return nil
end

-- Applies an element's settings (recipe, filters, circuit conditions...) to the entity already standing
-- there, the way a blueprint pasted over a machine does: in place, nothing is removed or rebuilt.
function world.apply_settings(surface, force, definition_id, element_id, element_state)
  local stack = scratch()
  -- (a part the game does not know, from a design made with other mods: the game refuses it with an error, which must not end the game)
  if not pcall(stack.set_blueprint_entities, {
    state.to_blueprint_entity(element_state, 1, { lb_def = definition_id, lb_el = element_id, lb_save = save_token.get() },
      world.element_tags(definition_id, element_id)),
  }) then
    return false
  end
  storage.lb.suppress_tracking = game.tick
  local ok = pcall(function()
    stack.build_blueprint({
      surface = surface,
      force = force,
      position = element_state.position,
      build_mode = defines.build_mode.normal,
      raise_built = false,
    })
  end)
  storage.lb.suppress_tracking = nil
  return ok
end

-- Gives a building standing on a surface of the mod's own (a picture of the merge window) the settings of a state, as a blueprint of it pasted
-- over it does: a splitter's priorities and filter, an inserter's filters, a machine's recipe, whatever the blueprint keeps. Tells no one.
function world.paste_settings(surface, force, element_state)
  local stack = scratch()
  if not pcall(stack.set_blueprint_entities, { state.to_blueprint_entity(element_state, 1, {}) }) then
    return false
  end
  storage.lb.suppress_tracking = game.tick
  local ok = pcall(function()
    stack.build_blueprint({ surface = surface, force = force, position = element_state.position, build_mode = defines.build_mode.normal,
      raise_built = false })
  end)
  storage.lb.suppress_tracking = nil
  return ok
end

-- Builds one element as a real building with its settings, telling no one (no mod hears of it, nothing is tracked): for the copies of designs the
-- mod builds out of sight to work out their figures (see flow/variants.lua). Returns the entity or nil.
function world.build_quietly(surface, force, element_state)
  local stack = scratch()
  if not pcall(stack.set_blueprint_entities, { state.to_blueprint_entity(element_state, 1, {}) }) then
    return nil
  end
  storage.lb.suppress_tracking = game.tick
  local ok, result = pcall(function()
    return stack.build_blueprint({ surface = surface, force = force, position = element_state.position, build_mode = defines.build_mode.forced,
      raise_built = false })
  end)
  storage.lb.suppress_tracking = nil
  local built
  for _, ghost in pairs(ok and result or {}) do
    if ghost.valid and ghost.type == "entity-ghost" then
      local _, revived = ghost.silent_revive({ raise_revive = false })
      built = built or revived
    elseif ghost.valid then
      built = built or ghost
    end
  end
  -- (and what the part asks to have put in - modules, mostly - put in at once: revived, a plan of a building with modules stood there without them,
  -- and the figures worked out from the copies left out modules and beacons: a beaconed column counted as a third of what it makes)
  if built and built.valid then
    local ok_find, proxies = pcall(surface.find_entities_filtered, { type = "item-request-proxy", position = built.position, radius = 0.5 })
    for _, proxy in pairs(ok_find and proxies or {}) do
      if proxy.valid and proxy.proxy_target == built then
        for _, plan in pairs(proxy.insert_plan or {}) do
          local id = plan.id
          local name = type(id) == "table" and id.name or id
          local quality = type(id) == "table" and id.quality or nil
          for _, place in pairs(plan.items and plan.items.in_inventory or {}) do
            pcall(function()
              local inventory = built.get_inventory(place.inventory)
              local slot = inventory and inventory[(place.stack or 0) + 1]
              if slot then
                slot.set_stack({ name = name, count = place.count or 1, quality = quality })
              else
                built.insert({ name = name, count = place.count or 1, quality = quality })
              end
            end)
          end
        end
        proxy.destroy()
      end
    end
  end
  -- (a drill with no ore under it, or a pump away from water, is refused as a plan: it is put there as it is, without its settings)
  if not built then
    local made
    pcall(function()
      made = surface.create_entity({ name = element_state.name, position = element_state.position, direction = element_state.direction,
        force = force, raise_built = false })
    end)
    built = made
  end
  return built
end

-- Builds one element as a real entity. Returns true, or false and a reason.
function world.build_element(surface, force, definition_id, element_id, element_state, mode)
  ensure_chunk(surface, element_state.position)
  local stack = scratch()
  local tags = { lb_def = definition_id, lb_el = element_id, lb_save = save_token.get() }
  local foreign = world.element_tags(definition_id, element_id)
  -- A single entity is re-centred by Factorio, which puts it on the build position.
  if not pcall(stack.set_blueprint_entities, {
    state.to_blueprint_entity(element_state, 1, tags, foreign),
  }) then
    return false, "could_not_build"
  end
  -- Our own builds must not be picked up as new player placements.
  storage.lb.suppress_tracking = game.tick
  local ok, result = pcall(function()
    return stack.build_blueprint({
      surface = surface,
      force = force,
      position = element_state.position,
      build_mode = mode or defines.build_mode.normal,
      raise_built = true,
    })
  end)
  storage.lb.suppress_tracking = nil
  -- A drill without ore or a pump away from the water cannot be built, but the plan for it can stand: it is left as a
  -- ghost. If even that is refused, the caller reports it as a conflict.
  local kind = prototypes.entity[element_state.name] and prototypes.entity[element_state.name].type
  if (not ok or not result or #result == 0) and (kind == "mining-drill" or kind == "offshore-pump") then
    local ghost
    pcall(function()
      ghost = surface.create_entity({ name = "entity-ghost", inner_name = element_state.name, position = element_state.position,
        direction = element_state.direction or defines.direction.north, force = force, raise_built = true,
        tags = state.to_blueprint_entity(element_state, 1, tags, foreign).tags })
    end)
    if ghost then
      return true
    end
  end
  if not ok then
    return false, tostring(result)
  end
  if not result or #result == 0 then
    return false, "nothing was built"
  end
  return true
end

return world
