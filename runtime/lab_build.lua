local shared = require("runtime.lab_shared")
local lab, state_root, surface, insert_plans = shared.lab, shared.state_root, shared.surface, shared.insert_plans

-- Modules (and fuel) a ghost asks for are put into the building at once: nobody would deliver them here.
local function deliver_requests(entity, requests)
  for _, request in pairs(requests or {}) do
    pcall(function()
      local stack = { name = request.name, count = request.count, quality = request.quality }
      local item = prototypes.item[request.name]
      local modules = item and item.type == "module" and entity.get_module_inventory()
      if modules then
        modules.insert(stack)
      else
        entity.insert(stack)
      end
    end)
  end
end

-- Turns a ghost into the real building. Parts that need ground the lab does not have (a mining
-- drill without ore, an offshore pump) are created directly, which skips the placement rules.
function lab.make_real(ghost)
  local surface, name, position = ghost.surface, ghost.ghost_name, ghost.position
  local direction, force = ghost.direction, ghost.force
  local ok_requests, requests = pcall(function()
    return ghost.item_requests
  end)
  requests = ok_requests and requests or nil
  local ok_recipe, recipe = pcall(function()
    return ghost.recipe
  end)
  local _, revived, proxy = ghost.revive({ raise_revive = false, return_item_request_proxy = true })
  if revived and revived.valid then
    if proxy and proxy.valid then
      proxy.destroy()
    end
    deliver_requests(revived, requests)
    shared.supply.register(revived)
    return revived
  end
  if not ghost.valid then
    return nil
  end
  local ok, created = pcall(surface.create_entity, {
    name = name, position = position, direction = direction, force = force, raise_built = false,
    recipe = ok_recipe and recipe or nil,
  })
  if ok and created and created.valid then
    ghost.destroy()
    deliver_requests(created, requests)
    shared.supply.register(created)
    return created
  end
  return ghost
end

-- The editing area holds real buildings, not plans: a ghost placed there (from a blueprint, or by
-- hand) is built at once. A child design's ghosts are left as ghosts: they stand for the link, not
-- for buildings of this design.
function lab.realise(player_index, ghost)
  local session = state_root().open[player_index]
  if session and ghost and ghost.valid and ghost.type == "tile-ghost" then
    pcall(function() ghost.revive() end)
    return ghost
  end
  if not (session and ghost and ghost.valid and ghost.type == "entity-ghost") then
    return ghost
  end
  local tags = ghost.tags
  if tags and tags.lb_def and tags.lb_def ~= session.definition then
    return ghost
  end
  local real = lab.make_real(ghost)
  lab.connect_pole(real)
  return real
end

-- A pole made real from a ghost is not connected to the poles around it, as it would be when built by hand: it is joined
-- to the nearest pole of each network within its reach.
function lab.connect_pole(entity)
  if not (entity and entity.valid and entity.type == "electric-pole") then
    return
  end
  local mine = entity.get_wire_connector(defines.wire_connector_id.pole_copper, true)
  if not mine or mine.connection_count > 0 then
    return
  end
  local ok_reach, reach = pcall(function()
    return entity.prototype.get_max_wire_distance(entity.quality)
  end)
  reach = ok_reach and reach or 7.5
  local near = entity.surface.find_entities_filtered({ type = "electric-pole", position = entity.position, radius = reach })
  table.sort(near, function(a, b)
    local da = (a.position.x - entity.position.x) ^ 2 + (a.position.y - entity.position.y) ^ 2
    local db = (b.position.x - entity.position.x) ^ 2 + (b.position.y - entity.position.y) ^ 2
    return da < db
  end)
  local joined = {}
  for _, other in ipairs(near) do
    local network = other.electric_network_id or ("pole" .. other.unit_number)
    if other ~= entity and other.valid and not joined[network] then
      local ok = pcall(function()
        return mine.connect_to(other.get_wire_connector(defines.wire_connector_id.pole_copper, true))
      end)
      if ok then
        joined[network] = true
      end
    end
  end
end

-- The blueprint the player holds, whether an item, the active blueprint of a book, or one taken
-- from the blueprint library (held as a record, with an empty cursor stack). Returns its entities
-- and label, or nil.
function lab.held_blueprint(player)
  local ok, entities, label = pcall(function()
    local stack = player.cursor_stack
    if stack and stack.valid_for_read then
      if stack.is_blueprint_book then
        local inventory = stack.get_inventory(defines.inventory.item_main)
        local active = inventory and inventory[stack.active_index]
        stack = active and active.valid_for_read and active.is_blueprint and active or nil
      end
      if stack and stack.is_blueprint and stack.is_blueprint_setup() then
        return stack.get_blueprint_entities(), stack.label
      end
      return nil
    end
    local record = player.cursor_record
    if record and record.valid then
      if record.type == "blueprint-book" then
        record = record.get_selected_record(player)
      end
      if record and record.valid and record.type == "blueprint" and record.is_blueprint_setup() then
        return record.get_blueprint_entities(), record.label
      end
    end
    return nil
  end)
  if ok and entities then
    return entities, label
  end
  return nil
end

-- Parts the game refuses to build without ground they depend on (mining drills, offshore pumps) are
-- created directly when the player builds them in the editing area, from the hand or from a blueprint.
local NEEDS_GROUND = { ["mining-drill"] = true, ["offshore-pump"] = true }

local function snap(position, prototype)
  local function one(value, size)
    if size % 2 == 1 then
      return math.floor(value) + 0.5
    end
    return math.floor(value + 0.5)
  end
  local width = prototype.tile_width or 1
  local height = prototype.tile_height or 1
  return { x = one(position.x, width), y = one(position.y, height) }
end

local function direct_build(player, name, position, direction)
  local prototype = prototypes.entity[name]
  if not (prototype and NEEDS_GROUND[prototype.type]) then
    return
  end
  local spot = snap(position, prototype)
  -- The ground rules are skipped, but not the room: nothing is built on top of another building.
  local box = prototype.collision_box
  local area = {
    left_top = { x = spot.x + box.left_top.x + 0.05, y = spot.y + box.left_top.y + 0.05 },
    right_bottom = { x = spot.x + box.right_bottom.x - 0.05, y = spot.y + box.right_bottom.y - 0.05 },
  }
  if #player.surface.find_entities_filtered({ area = area }) == 0 then
    local made = player.surface.create_entity({ name = name, position = spot, direction = direction,
      force = player.force, raise_built = false })
    shared.supply.register(made)
    return made
  end
end

-- Whether the hand holds a drill or a pump (as an item or as a ghost): the game does not even try to build those where
-- there is no ore or water, so the click that places one is answered here (see the "lb-quick-build" input).
function lab.holds_ground_part(player)
  if lab.held_blueprint(player) then
    return false
  end
  local item
  local stack = player.cursor_stack
  if stack and stack.valid_for_read then
    item = stack.prototype
  else
    local ok, ghost = pcall(function() return player.cursor_ghost end)
    local named = ok and ghost and ghost.name
    item = type(named) == "string" and prototypes.item[named] or named
  end
  local place = item and item.place_result
  return place ~= nil and NEEDS_GROUND[place.type] == true
end

-- Returns the buildings made directly here (those that need ore or water), so a blueprint placed in the
-- editing area is taken whole: they raise no build event of their own.
function lab.pre_build(event, remember_only)
  local made = {}
  local player = game.get_player(event.player_index)
  if not (player and player.valid and state_root().open[event.player_index]
      and player.surface.name == lab.surface_name()) then
    return made
  end
  local entities = lab.held_blueprint(player)
  if entities then
    local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
    for _, entity in pairs(entities) do
      left, top = math.min(left, entity.position.x), math.min(top, entity.position.y)
      right, bottom = math.max(right, entity.position.x), math.max(bottom, entity.position.y)
    end
    if left == math.huge then
      return made
    end
    local centre = { x = (left + right) / 2, y = (top + bottom) / 2 }
    local turns = (event.direction or 0) / 4
    storage.lb.paste = { tick = event.tick, entries = {} }
    for _, entity in pairs(entities) do
      local prototype = prototypes.entity[entity.name]
      local dx, dy = entity.position.x - centre.x, entity.position.y - centre.y
      if event.flip_horizontal then dx = -dx end
      if event.flip_vertical then dy = -dy end
      for _ = 1, turns do
        dx, dy = -dy, dx
      end
      local position = { x = event.position.x + dx, y = event.position.y + dy }
      -- What a part carries beyond itself (an infinity chest's filters, a loader's direction, modules) is
      -- kept to be applied when it is built: a building made at once does not take it from the blueprint.
      if entity.infinity_settings or entity.items or (entity.tags and entity.tags.lb_setup)
          or (prototype and prototype.type == "loader") then
        local entries = storage.lb.paste.entries
        entries[#entries + 1] = { x = position.x, y = position.y, name = entity.name, blueprint = entity }
      end
      if prototype and NEEDS_GROUND[prototype.type] and not remember_only then
        made[#made + 1] = direct_build(player, entity.name, position, ((entity.direction or 0) + (event.direction or 0)) % 16)
      end
    end
  else
    -- An item in the hand, or one held as a ghost (the picker and the quick bar put items there as ghosts).
    local item
    local stack = player.cursor_stack
    if stack and stack.valid_for_read then
      item = stack.prototype
    else
      local ok, ghost = pcall(function() return player.cursor_ghost end)
      local named = ok and ghost and ghost.name
      item = type(named) == "string" and prototypes.item[named] or named
    end
    local place = item and item.place_result
    if place then
      -- Where the game builds the part itself (ore under the drill, a shore for the pump) it does so, with the way it
      -- turns the part to fit; only the rest is built here.
      local direction = event.direction or 0
      local ok, natively = pcall(player.can_build_from_cursor, { position = event.position, direction = direction })
      if not (ok and natively) then
        made[#made + 1] = direct_build(player, place.name, event.position, direction)
      end
    end
    -- Ground is laid wherever it is wanted: the game's own rules about what a tile may be laid over are skipped.
    local ground = item and item.place_as_tile_result
    if ground and not remember_only then
      local tile = ground.result
      pcall(function()
        player.surface.set_tiles({ { name = tile.name, position = { x = math.floor(event.position.x), y = math.floor(event.position.y) } } })
      end)
    end
  end
  return made
end

-- Applies what the pasted blueprint said about a part that was just built (see pre_build).
function lab.apply_pasted(entity, tick)
  local paste = storage.lb.paste
  if not (paste and entity and entity.valid and entity.type ~= "entity-ghost" and tick - paste.tick <= 2) then
    return
  end
  -- The blueprint's part of the same name that lies nearest (a pasted blueprint is snapped to the grid, so the place
  -- is only roughly where the blueprint said).
  local best, best_distance = nil, 1.6
  for index, entry in ipairs(paste.entries) do
    local distance = math.max(math.abs(entry.x - entity.position.x), math.abs(entry.y - entity.position.y))
    if entry.name == entity.name and distance < best_distance then
      best, best_distance = index, distance
    end
  end
  if not best then
    return
  end
  local bp = table.remove(paste.entries, best).blueprint
  pcall(function()
    if entity.name == "infinity-chest" then
      local settings = bp.infinity_settings or {}
      entity.infinity_container_filters = settings.filters or {}
      -- An output setup voids everything: its chest has no filters, and takes out whatever is put in.
      entity.remove_unfiltered_items = settings.remove_unfiltered_items or (bp.tags and bp.tags.lb_setup == "void") or false
    end
    if entity.type == "loader" then
      if bp.type then
        entity.loader_type = bp.type
      end
      for _, filter in pairs(bp.filters or {}) do
        entity.set_filter(filter.index, filter.name)
      end
    end
  end)
  insert_plans(entity, bp.items)
end
