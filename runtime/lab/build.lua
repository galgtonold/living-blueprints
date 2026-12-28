local shared = require("runtime.lab.shared")
local lab, state_root, surface, insert_plans = shared.lab, shared.state_root, shared.surface, shared.insert_plans
local library = shared.library
local flow_graph = require("runtime.flow.flow_graph")
local perf = require("runtime.base.perf")
local scratch = require("runtime.base.scratch")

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

-- Whether a part comes from a mod other than the game's own and this one: such a mod may add hidden parts of its own when it hears it was built
-- (Miniloader Redux makes the loader that does the work, AAI Loaders the tank of lubricant), so it is told (script_raised_revive, which this mod
-- does not follow: the editing area's own building stays unseen by it). Kept by name for as long as the game runs (the same answer every time).
local OWN_MODS = { core = true, base = true, ["space-age"] = true, quality = true, ["elevated-rails"] = true, ["living-blueprints"] = true }
local foreign_parts = {}
local function from_other_mod(name)
  local known = foreign_parts[name]
  if known == nil then
    local prototype = prototypes.entity[name]
    local ok, history = pcall(prototypes.get_history, prototype and prototype.type or "", name)
    known = ok and history ~= nil and not OWN_MODS[history.created] or false
    foreign_parts[name] = known
  end
  return known
end

-- Tells the mod a part comes from that it was built (see from_other_mod), with the tags its plan had (the mod's own among them: Miniloader Redux
-- reads its lane filter mode from them). A hidden tank it puts under the part (that only it uses) is kept full: the part would stand still
-- without (see supply.keep_filled).
local function tell_other_mod(entity, tags)
  if not (entity and entity.valid and from_other_mod(entity.name)) then
    return
  end
  local surface, area, unit = entity.surface, entity.bounding_box, entity.unit_number
  pcall(script.raise_script_revive, { entity = entity, tags = tags })
  if not entity.valid then
    return
  end
  for _, hidden in pairs(surface.find_entities_filtered({ area = area, type = "storage-tank" })) do
    if hidden.unit_number ~= unit and hidden.prototype.hidden and from_other_mod(hidden.name) then
      shared.supply.keep_filled(hidden)
    end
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
  local ok_tags, tags = pcall(function()
    return ghost.tags
  end)
  tags = ok_tags and tags or nil
  local _, revived, proxy = ghost.silent_revive({ raise_revive = false, return_item_request_proxy = true })
  if revived and revived.valid then
    if proxy and proxy.valid then
      proxy.destroy()
    end
    deliver_requests(revived, requests)
    shared.supply.register(revived)
    tell_other_mod(revived, tags)
    return revived
  end
  if not ghost.valid then
    return nil
  end
  local ok, created = pcall(surface.create_entity, {
    create_build_effect_smoke = false, name = name, position = position, direction = direction, force = force, raise_built = false,
    recipe = ok_recipe and recipe or nil,
  })
  if ok and created and created.valid then
    ghost.destroy()
    deliver_requests(created, requests)
    shared.supply.register(created)
    tell_other_mod(created, tags)
    return created
  end
  return ghost
end

-- Whether tags a blueprint's part carries name a part of a design that this game has. A blueprint from another game (or of a design that was
-- changed since, or deleted) names parts that are not here: it is a plain blueprint then.
function lab.tags_known(tags)
  -- (a blueprint of another save names its own designs: see library/save_token.lua)
  if library.foreign(tags) then
    return false
  end
  local definition = tags and tags.lb_def and library.peek(tags.lb_def)
  if not definition then
    return false
  end
  local element = tags.lb_el
  if element == nil then
    return false
  end
  return string.find(element, "/", 1, true) ~= nil or (definition.elements and definition.elements[element] ~= nil) or false
end

-- The editing area holds real buildings, not plans: a ghost placed there (from a blueprint, or by
-- hand) is built at once. A child design's ghosts are left as ghosts: they stand for the link, not
-- for buildings of this design.
function lab.realise(player_index, ghost)
  local session = state_root().open[player_index]
  if session and ghost and ghost.valid and ghost.type == "tile-ghost" then
    pcall(function() ghost.silent_revive() end)
    return ghost
  end
  if not (session and ghost and ghost.valid and ghost.type == "entity-ghost") then
    return ghost
  end
  -- (a shoreline pump from the hand: the copy without the marks of where it can go, see lab.pump_hand; the real pump is built in its place)
  if ghost.ghost_name:find("^lb%-nogrid%-") then
    local real = ghost.ghost_name:sub(11)
    local position, direction, force, ghost_surface, quality = ghost.position, ghost.direction, ghost.force, ghost.surface, ghost.quality
    ghost.destroy()
    if not prototypes.entity[real] then
      return nil
    end
    local ok, pump = pcall(ghost_surface.create_entity, { create_build_effect_smoke = false, name = real, position = position, direction = direction,
      force = force, quality = quality and quality.name, raise_built = false })
    if ok and pump and pump.valid then
      shared.supply.register(pump)
      return pump
    end
    return nil
  end
  -- (the real hub of a platform, from a blueprint of one: the stand-in for it is built there, as the game builds the real one only on a platform)
  if ghost.ghost_name == "space-platform-hub" then
    local position, force, ghost_surface = ghost.position, ghost.force, ghost.surface
    ghost.destroy()
    if prototypes.entity["lb-platform-hub"] and #ghost_surface.find_entities_filtered({ name = "lb-platform-hub", position = position }) == 0 then
      local ok, stand = pcall(ghost_surface.create_entity, { create_build_effect_smoke = false, name = "lb-platform-hub", position = position, force = force, raise_built = false })
      if ok and stand and stand.valid then
        shared.supply.register(stand)
        return stand
      end
    end
    return nil
  end
  local tags = ghost.tags
  if tags and tags.lb_def and tags.lb_def ~= session.definition and lab.tags_known(tags) then
    return ghost
  end
  local real = lab.make_real(ghost)
  if real and real.valid and tags and tags.lb_supply then
    shared.supply.apply_settings(real, tags.lb_supply)
  end
  -- (a power interface pasted in is the editing area's power for its poles, as the one a design keeps: see lab/power.lua)
  if real and real.valid and real.name == "electric-energy-interface" then
    pcall(lab.grid_setup, real)
  end
  lab.connect_pole(real)
  return real
end

-- A pole made real from a ghost is not connected to the poles around it, as it would be when built by hand: it is joined
-- to the nearest pole of each network within its reach.
function lab.connect_pole(entity)
  if not (entity and entity.valid and entity.type == "electric-pole") then
    return
  end
  local mine = shared.pole_connector(entity)
  if not mine or mine.connection_count > 0 then
    return
  end
  local reach = shared.pole_reach(entity)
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
        return mine.connect_to(shared.pole_connector(other))
      end)
      if ok then
        joined[network] = true
      end
    end
  end
end

-- The blueprint the player holds, whether an item, the active blueprint of a book, or one taken from the blueprint library (held as a record,
-- with an empty cursor stack): the stack or the record, or nil. (Not guarded: the callers below call it in a pcall.)
local function held(player)
  local stack = player.cursor_stack
  if stack and stack.valid_for_read then
    if stack.is_blueprint_book then
      local inventory = stack.get_inventory(defines.inventory.item_main)
      local active = inventory and inventory[stack.active_index]
      stack = active and active.valid_for_read and active.is_blueprint and active or nil
    end
    if stack and stack.is_blueprint and stack.is_blueprint_setup() then
      return stack
    end
    return nil
  end
  local record = player.cursor_record
  if record and record.valid then
    if record.type == "blueprint-book" then
      record = record.get_selected_record(player)
    end
    if record and record.valid and record.type == "blueprint" and record.is_blueprint_setup() then
      return record
    end
  end
  return nil
end

-- The blueprint (an item or a library record) the player builds from, without reading its parts: the holder, its part count and its label.
function lab.held_holder(player)
  local ok, holder, count, label = pcall(function()
    local holder = held(player)
    if holder then
      return holder, holder.get_blueprint_entity_count(), holder.label
    end
    return nil
  end)
  if ok and holder then
    return holder, count, label
  end
  return nil
end

-- The parts and the label of the blueprint the player holds (see held), or nil.
function lab.held_blueprint(player)
  local ok, entities, label = pcall(function()
    local holder = held(player)
    if holder then
      return holder.get_blueprint_entities(), holder.label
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

-- Parts the game would refuse to build in the editing area are made directly (see direct_build): those that need ground (ore, water) and those that
-- may only be built where the surface has the right conditions (what can be built only on a space platform, say). The editing area builds anything
-- anywhere.
local function direct_part(prototype)
  if not prototype then
    return false
  end
  if NEEDS_GROUND[prototype.type] then
    return true
  end
  -- (and the stand-in for a platform's hub, a cargo landing pad, of which the game builds only one on a surface: the editing areas of all
  -- designs share one, so where any design had a hub no other could be placed - nothing appeared)
  if prototype.name == "lb-platform-hub" then
    return true
  end
  local ok, conditions = pcall(function() return prototype.surface_conditions end)
  return ok and conditions ~= nil and #conditions > 0
end
lab.is_direct_part = direct_part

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

-- (`quality`: its quality's name, or the prototype; none: normal)
local function direct_build(player, name, position, direction, quality)
  local prototype = prototypes.entity[name]
  if not direct_part(prototype) then
    return
  end
  local spot = snap(position, prototype)
  -- The ground rules are skipped, but not the room: nothing is built on top of another building.
  local box = prototype.collision_box
  local area = {
    left_top = { x = spot.x + box.left_top.x + 0.05, y = spot.y + box.left_top.y + 0.05 },
    right_bottom = { x = spot.x + box.right_bottom.x - 0.05, y = spot.y + box.right_bottom.y - 0.05 },
  }
  -- (the ghost copies the grid shows are no obstacle)
  local blocked = false
  for _, found in pairs(player.surface.find_entities_filtered({ area = area, type = "resource", invert = true })) do
    blocked = blocked or not shared.is_preview(found)
  end
  if not blocked then
    if type(quality) == "table" or type(quality) == "userdata" then
      quality = quality.name
    end
    local made = player.surface.create_entity({ create_build_effect_smoke = false, name = name, position = spot, direction = direction,
      force = player.force, raise_built = false, quality = quality })
    shared.supply.register(made)
    return made
  end
end

-- A shoreline pump held in the editing area, where it can go anywhere, drew the marks of where it can go on every tile: there the hand holds a
-- ghost of a copy without them instead (see data-final-fixes.lua), which is built as the real pump (lab.realise). Out of the editing area the
-- hand gets the real pump back.
local NOGRID = "lb-nogrid-"
function lab.pump_hand(player)
  if not (player and player.valid) then
    return
  end
  local editing = state_root().open[player.index] ~= nil and player.surface.name == lab.surface_name()
  local stack = player.cursor_stack
  local held, quality, as_items
  if stack and stack.valid_for_read then
    held, quality, as_items = stack.name, stack.quality, true
  else
    local ok, ghost = pcall(function() return player.cursor_ghost end)
    if ok and ghost then
      held = type(ghost.name) == "string" and ghost.name or ghost.name.name
      quality = ghost.quality
    end
  end
  if not held then
    return
  end
  quality = quality and (type(quality) == "string" and quality or quality.name) or "normal"
  if editing then
    local item = prototypes.item[held]
    local place = item and item.place_result
    if place and place.type == "offshore-pump" and prototypes.item[NOGRID .. place.name] then
      if as_items and not player.clear_cursor() then
        return
      end
      player.cursor_ghost = { name = NOGRID .. place.name, quality = quality }
    end
  elseif held:sub(1, #NOGRID) == NOGRID then
    local real = prototypes.entity[held:sub(#NOGRID + 1)]
    local items = real and real.items_to_place_this
    if as_items then
      player.clear_cursor()
    end
    player.cursor_ghost = items and items[1] and { name = items[1].name, quality = quality } or nil
  end
end

-- A blueprint copied or cut in the editing area holds the real hub of a platform where the stand-in for it stood: it snaps to the hub as a
-- blueprint from a platform does (pasted back, the stand-in goes to the design's corner, see lab.paste_hub), and it goes down on a platform.
function lab.real_hub_in(stack)
  if not (stack and stack.valid_for_read and stack.is_blueprint and stack.is_blueprint_setup()) or not prototypes.entity["space-platform-hub"] then
    return
  end
  local entities = stack.get_blueprint_entities() or {}
  local changed = false
  for _, entity in pairs(entities) do
    if entity.name == "lb-platform-hub" then
      entity.name = "space-platform-hub"
      entity.request_filters = nil
      changed = true
    end
  end
  if changed then
    stack.set_blueprint_entities(entities)
  end
end

-- A blueprint in the hand that the game will not build in the editing area of a design for a platform (an asteroid collector wants open space
-- in front, which the editing area's ground is not; a platform's hub is built only on a platform), where it would build it forced (as
-- Shift+click): built that way, its plans are made real as usual (the collector directly, the hub as its stand-in). True when it was.
function lab.force_paste(player, position, direction)
  if not (lab.held_blueprint(player) and position) then
    return false
  end
  local open = state_root().open[player.index]
  if not (open and open.meta and open.meta.surface == "space-platform") then
    return false
  end
  local ok, normal = pcall(player.can_build_from_cursor, { position = position, direction = direction })
  if not ok or normal then
    return false
  end
  local ok_forced, forced = pcall(player.can_build_from_cursor, { position = position, direction = direction, build_mode = defines.build_mode.forced })
  if not (ok_forced and forced) then
    return false
  end
  -- (with a platform's hub: it goes down at the design's corner, as on a platform at 0, 0, and the rest where it stands from the hub)
  -- (an error there is recorded, and the blueprint is not pasted a second time: part of it may stand already)
  local finished = false
  local on_hub = perf.step("pasting onto the hub", function()
    local result = lab.paste_on_hub(player, direction)
    finished = true
    return result
  end)
  if on_hub or not finished then
    return true
  end
  return pcall(player.build_from_cursor, { position = position, direction = direction, build_mode = defines.build_mode.forced })
end

-- Builds the blueprint in the hand with its platform's hub (the real one, or the stand-in) at the corner of the design being edited, the rest
-- where it stands from the hub (turned as the hand is), wherever the click was: the stand-in for the hub is put at the corner, the plans made
-- real. True when the blueprint had a hub.
function lab.paste_on_hub(player, direction)
  local entities = lab.held_blueprint(player)
  local open = state_root().open[player.index]
  if not (entities and open) then
    return false
  end
  local hub, others, dropped = nil, {}, {}
  for _, entity in pairs(entities) do
    if entity.name == "space-platform-hub" or entity.name == "lb-platform-hub" then
      hub = entity
      dropped[entity.entity_number] = true
    end
  end
  if not hub then
    return false
  end
  for _, entity in pairs(entities) do
    if not dropped[entity.entity_number] then
      local copy = {}
      for key, value in pairs(entity) do
        copy[key] = value
      end
      -- (wires to the hub go with it)
      if copy.wires then
        local wires = {}
        for _, wire in ipairs(copy.wires) do
          if not (dropped[wire[1]] or dropped[wire[3]]) then
            wires[#wires + 1] = wire
          end
        end
        copy.wires = wires
      end
      others[#others + 1] = copy
    end
  end
  -- (numbered anew from 1, the wires with them: a blueprint's parts are numbered without gaps)
  local number_of = {}
  for index, entity in ipairs(others) do
    number_of[entity.entity_number] = index
  end
  for index, entity in ipairs(others) do
    entity.entity_number = index
    for _, wire in ipairs(entity.wires or {}) do
      wire[1], wire[3] = number_of[wire[1]], number_of[wire[3]]
    end
  end
  local lab_surface = surface()
  local corner = { x = open.origin.x, y = open.origin.y }
  local function put_hub()
    return lab.paste_hub(player, { valid_for_read = true, is_blueprint = true, is_blueprint_setup = function() return true end,
      get_blueprint_entities = function() return { hub } end })
  end
  if #others == 0 then
    put_hub()
    return true
  end
  -- (in a blueprint of its own, taken away again however this ends)
  return scratch.with_blueprint(function(stack)
    local ok = pcall(stack.set_blueprint_entities, others)
    if not ok then
      return false
    end
    local turns = (direction or 0) / 4
    local function from_hub(entity)
      local dx, dy = entity.position.x - hub.position.x, entity.position.y - hub.position.y
      for _ = 1, turns do
        dx, dy = -dy, dx
      end
      return { x = corner.x + dx, y = corner.y + dy }
    end
    -- (a script's blueprint makes no plans where there is no gravity, as on a platform: the editing area has some while it is built; the parts
    -- that are only built without it are put in directly after)
    local function build(at, trial)
      local gravity = lab_surface.get_property("gravity")
      if gravity == 0 then
        pcall(lab_surface.set_property, "gravity", 1)
      end
      local ok_build, made = pcall(stack.build_blueprint, { surface = lab_surface, force = player.force, position = at, direction = direction,
        build_mode = defines.build_mode.forced, raise_built = not trial })
      pcall(lab_surface.set_property, "gravity", gravity)
      return ok_build and made or {}
    end
    -- (the game builds a blueprint only where the force has seen the map: it is measured where the player is, by whole pairs of tiles from the
    -- corner, so it lies on the grid the same way)
    local near = { x = corner.x + math.floor((player.position.x - corner.x) / 2) * 2, y = corner.y + math.floor((player.position.y - corner.y) / 2) * 2 }
    -- (where the game puts a blueprint is its middle: built once where nothing stands in the way (not on the hub at the corner, which is put in
    -- after), the shift to where its parts belong is measured, and it is built there)
    local best
    for _, step in ipairs({ { 0, 0 }, { 16, 0 }, { 0, 16 }, { -16, 0 }, { 0, -16 }, { 24, 24 } }) do
      local offset = { near.x - corner.x + step[1], near.y - corner.y + step[2] }
      local at = { x = corner.x + offset[1], y = corner.y + offset[2] }
      local trial = build(at, true)
      -- (the parts carry no ids here: each ghost is matched with every part of its name, and the shift most of them agree on is the one)
      local votes = lab.shift_votes()
      for index, ghost in ipairs(trial) do
        if index > 30 then
          break
        end
        if ghost.valid and ghost.type == "entity-ghost" then
          for _, entity in ipairs(others) do
            if entity.name == ghost.ghost_name then
              local want = from_hub(entity)
              votes.add(ghost.position.x - (want.x + offset[1]), ghost.position.y - (want.y + offset[2]))
            end
          end
        end
      end
      best = votes.best
      lab.destroy_all(trial)
      if best then
        break
      end
    end
    if not best then
      -- (nothing could be built to measure by: pasted as the game would, forced)
      return false
    end
    local made = build({ x = corner.x - best.x, y = corner.y - best.y })
    put_hub()
    local planned = {}
    for _, ghost in pairs(made) do
      if ghost.valid and ghost.type == "entity-ghost" then
        planned[ghost.ghost_name .. "@" .. ghost.position.x .. "," .. ghost.position.y] = true
      end
    end
    for _, entity in ipairs(others) do
      local at = from_hub(entity)
      if not planned[entity.name .. "@" .. at.x .. "," .. at.y] and direct_part(prototypes.entity[entity.name]) then
        local direct = direct_build(player, entity.name, at, ((entity.direction or 0) + (direction or 0)) % 16, entity.quality)
        if direct and direct.valid then
          made[#made + 1] = direct
        end
      end
    end
    for _, ghost in pairs(made) do
      if ghost.valid and (ghost.type == "entity-ghost" or ghost.type == "tile-ghost") then
        local real = lab.realise(player.index, ghost)
        if real and real.valid and real.type ~= "entity-ghost" then
          pcall(lab.grow_for_built, real)
        end
      end
    end
    return true
  end)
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
  return place ~= nil and direct_part(place) == true
end

-- In the editing area an inserter is built over another (a long-handed one over a fast one, say), which the game does not do by itself: the one
-- standing there is mined into the hand's inventory first, so the new one takes its place.
local function replace_inserter(player, event)
  local name
  local stack = player.cursor_stack
  if stack and stack.valid_for_read then
    local result = stack.prototype.place_result
    name = result and result.type == "inserter" and result.name
  elseif player.cursor_ghost then
    local ghost = player.cursor_ghost
    local item = prototypes.item[type(ghost.name) == "table" and ghost.name.name or ghost.name]
    local result = item and item.place_result
    name = result and result.type == "inserter" and result.name
  end
  if not name then
    return
  end
  local x, y = math.floor(event.position.x) + 0.5, math.floor(event.position.y) + 0.5
  for _, found in pairs(player.surface.find_entities_filtered({ position = { x, y }, type = "inserter" })) do
    if found.valid and found.name ~= name then
      if not player.mine_entity(found, true) and found.valid then
        found.destroy({ raise_destroy = true })
      end
    end
  end
  for _, found in pairs(player.surface.find_entities_filtered({ position = { x, y }, ghost_type = "inserter" })) do
    if found.valid and found.ghost_name ~= name then
      found.destroy({ raise_destroy = true })
    end
  end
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
  if not entities then
    replace_inserter(player, event)
  end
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
    -- (one record for each player: two players pasting in their edits in the same moments do not take each other's)
    storage.lb.pastes = storage.lb.pastes or {}
    -- (and how the blueprint was turned and flipped: a design inside cut or copied with it is turned and flipped with it, see
    -- lab.adopt_pasted_child)
    local paste = { tick = event.tick, entries = {}, direction = event.direction or 0, flip_horizontal = event.flip_horizontal or nil,
      flip_vertical = event.flip_vertical or nil }
    storage.lb.pastes[event.player_index] = paste
    -- A blueprint with other parts besides drills and pumps: the game puts those where it centres the blueprint, which is not exactly where the
    -- middle of the parts' positions is, so the drills built there would stand in the way of the belts and poles. They are made once the game has
    -- placed the others (see lab.finish_paste), at the place those have. (With nothing else in it, they are made here.)
    local others = 0
    for _, entity in pairs(entities) do
      local prototype = prototypes.entity[entity.name]
      if not direct_part(prototype) then
        others = others + 1
      end
    end
    local later = others > 0 and not remember_only
    if later then
      paste.later = { player_index = event.player_index, drills = {}, others = {}, ghosts = {}, direction = event.direction or 0,
        flip_horizontal = event.flip_horizontal, flip_vertical = event.flip_vertical, centre = centre, position = event.position }
    end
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
        local entries = paste.entries
        entries[#entries + 1] = { x = position.x, y = position.y, name = entity.name, blueprint = entity }
      end
      if direct_part(prototype) and not remember_only then
        if later then
          local drills = paste.later.drills
          drills[#drills + 1] = { name = entity.name, x = entity.position.x, y = entity.position.y, direction = entity.direction or 0, quality = entity.quality }
        else
          made[#made + 1] = direct_build(player, entity.name, position, ((entity.direction or 0) + (event.direction or 0)) % 16, entity.quality)
        end
      elseif later then
        local others_list = paste.later.others
        others_list[#others_list + 1] = { name = entity.name, x = entity.position.x, y = entity.position.y }
      end
    end
  else
    -- An item in the hand, or one held as a ghost (the picker and the quick bar put items there as ghosts).
    local item, quality
    local stack = player.cursor_stack
    if stack and stack.valid_for_read then
      item, quality = stack.prototype, stack.quality
    else
      local ok, ghost = pcall(function() return player.cursor_ghost end)
      local named = ok and ghost and ghost.name
      item = type(named) == "string" and prototypes.item[named] or named
      quality = ok and ghost and ghost.quality
    end
    local place = item and item.place_result
    if place then
      -- Where the game builds the part itself (ore under the drill, a shore for the pump) it does so, with the way it
      -- turns the part to fit; only the rest is built here. (Asked before the place is followed below: the game decided by where the editing
      -- area was set when the click came, and a thruster that only fits once it is set to a platform would otherwise be built by nobody.)
      local direction = event.direction or 0
      local ok, natively = pcall(player.can_build_from_cursor, { position = event.position, direction = direction })
      -- (a building that can only be built somewhere else sets the design to be built there)
      if not remember_only then
        lab.follow_building(player, place)
      end
      if not (ok and natively) then
        made[#made + 1] = direct_build(player, place.name, event.position, direction, quality)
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

-- Where the game really put a blueprint built from a design, against where the design has its parts: the shift { x, y } most of the ghosts agree on,
-- or nil when it is none. The game centres a blueprint on the bounding box of its parts' collision boxes, which is not the middle of their positions
-- (a drill is three tiles wide and a belt one), so a design built at the middle of its positions stands a little to one side. `expected` gives where
-- an element of the design should stand, `contents` is the design's elements by id (the ids the ghosts carry as the tag lb_el).
function lab.build_shift(ghosts, contents, expected)
  local votes = lab.shift_votes()
  for _, ghost in pairs(ghosts or {}) do
    if ghost.valid and ghost.type == "entity-ghost" then
      local tags = ghost.tags
      local element = tags and tags.lb_el and contents[tags.lb_el]
      if element then
        local want = expected(element)
        if votes.add(ghost.position.x - want.x, ghost.position.y - want.y) >= 60 then
          break
        end
      end
    end
  end
  local best = votes.best
  if best and (math.abs(best.x) > 0.01 or math.abs(best.y) > 0.01) then
    return best
  end
  return nil
end

-- A count of the shifts ghosts were found at, for the one most agree on: `add(dx, dy)` counts one and returns how many were counted; `best` is
-- the shift with the most so far (the first of those, on a tie).
function lab.shift_votes()
  local votes = { seen = 0 }
  local by_key, best_count = {}, 0
  function votes.add(dx, dy)
    local key = string.format("%.2f:%.2f", dx, dy)
    local vote = by_key[key]
    if not vote then
      vote = { shift = { x = dx, y = dy }, count = 0 }
      by_key[key] = vote
    end
    vote.count = vote.count + 1
    if vote.count > best_count then
      votes.best, best_count = vote.shift, vote.count
    end
    votes.seen = votes.seen + 1
    return votes.seen
  end
  return votes
end

-- Builds the blueprint of a design so that its parts stand where `expected(element)` says (see lab.build_shift): built once at
-- `options.position`, and when the game put it to one side, built again shifted back. `contents` nil: built once, not measured. Returns as
-- pcall does: ok, and the entities built or the error.
function lab.build_aligned(stack, options, contents, expected)
  local at = options.position
  local ok, built = pcall(stack.build_blueprint, options)
  local shift = ok and contents and lab.build_shift(built, contents, expected)
  if shift then
    lab.destroy_all(built)
    options.position = { x = at.x - shift.x, y = at.y - shift.y }
    ok, built = pcall(stack.build_blueprint, options)
    options.position = at
  end
  return ok, built
end

local finish_one

-- A ghost the game placed for the blueprint pasted just now (see pre_build): where it stands tells where the game put the blueprint.
function lab.note_paste_ghost(entity, tick, player_index)
  local paste = storage.lb.pastes and storage.lb.pastes[player_index]
  local later = paste and paste.later
  if later and tick == paste.tick and entity and entity.valid and entity.type == "entity-ghost" then
    later.ghosts[#later.ghosts + 1] = { name = entity.ghost_name, x = entity.position.x, y = entity.position.y }
  end
end

-- The drills and pumps of the blueprints pasted (one for each player at most), made after the game has placed the rest of them. Returns, for each,
-- { made = what was made, index = the player's index }.
function lab.finish_paste(tick)
  local done = {}
  for index, paste in pairs(storage.lb.pastes or {}) do
    if paste.later and tick > paste.tick then
      local made, player_index = finish_one(paste, tick)
      done[#done + 1] = { made = made, index = player_index or index }
    end
  end
  return done
end

finish_one = function(paste, tick)
  local later = paste.later
  paste.later = nil
  local player = game.get_player(later.player_index)
  local made = {}
  if not (player and player.valid and state_root().open[later.player_index] and player.surface.name == lab.surface_name()) then
    return made, later.player_index
  end
  local turns = (later.direction or 0) / 4
  local function turned(x, y)
    if later.flip_horizontal then x = -x end
    if later.flip_vertical then y = -y end
    for _ = 1, turns do
      x, y = -y, x
    end
    return x, y
  end
  -- The way the game turned the blueprint: each ghost it placed says where a part of that name could have been, and the shift that most of them
  -- agree on is the one. With no ghosts to go by, the middle of the parts is put at the click.
  local votes = lab.shift_votes()
  for index, ghost in ipairs(later.ghosts) do
    if index > 20 then
      break
    end
    for _, other in ipairs(later.others) do
      if other.name == ghost.name then
        local ox, oy = turned(other.x, other.y)
        votes.add(ghost.x - ox, ghost.y - oy)
      end
    end
  end
  local best = votes.best
  if not best then
    local cx, cy = turned(later.centre.x, later.centre.y)
    best = { x = later.position.x - cx, y = later.position.y - cy }
  end
  for _, drill in ipairs(later.drills) do
    local x, y = turned(drill.x, drill.y)
    made[#made + 1] = direct_build(player, drill.name, { x = x + best.x, y = y + best.y }, (drill.direction + (later.direction or 0)) % 16, drill.quality)
  end
  return made, later.player_index
end

-- Applies what the pasted blueprint said about a part that was just built (see pre_build).
function lab.apply_pasted(entity, tick, player_index)
  local paste = storage.lb.pastes and storage.lb.pastes[player_index]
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
    if entity.type == "infinity-container" then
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

-- ---------------------------------------------------------------------------------------------------------------------
-- Power for the poles of the design

-- A free place for the source where a pole's supply area reaches, as far from the middle of the design as there is room.
local function source_spot(lab_surface, force, pole, centre, limits)
  local ok, reach = pcall(function()
    return pole.prototype.get_supply_area_distance(pole.quality)
  end)
  reach = ok and reach or 2.5
  local best, best_distance
  local steps = math.ceil(reach) + 1
  for dx = -steps, steps do
    for dy = -steps, steps do
      local x, y = math.floor(pole.position.x + dx + 0.5), math.floor(pole.position.y + dy + 0.5)
      -- It must touch the supply area (the source is 2 x 2).
      if math.abs(x - pole.position.x) < reach + 1 and math.abs(y - pole.position.y) < reach + 1
          and x >= limits.left and x <= limits.right and y >= limits.top and y <= limits.bottom
          and lab_surface.can_place_entity({ name = "electric-energy-interface", position = { x = x, y = y }, force = force }) then
        local distance = (x - centre.x) ^ 2 + (y - centre.y) ^ 2
        if not best_distance or distance > best_distance then
          best, best_distance = { x = x, y = y }, distance
        end
      end
    end
  end
  return best
end

-- The power source where there is room, up to this far from a pole of the group, with the test pole (lb-power-pole) beside it wired to that pole:
-- for a group whose poles have no free spot in reach. Gives the source, or nil.
local FAR_REACH = 60

local function far_source(lab_surface, force, pole, limits)
  if not prototypes.entity["lb-power-pole"] then
    return nil
  end
  local x0, y0 = math.floor(pole.position.x + 0.5), math.floor(pole.position.y + 0.5)
  -- (rings outward from the pole: the nearest room first; the source is 2 x 2 at (x, y), the test pole at (x + 1.5, y - 0.5), in its reach)
  for radius = 2, FAR_REACH do
    for dx = -radius, radius do
      for dy = -radius, radius do
        if math.max(math.abs(dx), math.abs(dy)) == radius then
          local x, y = x0 + dx, y0 + dy
          local at_pole = { x = x + 1.5, y = y - 0.5 }
          if x >= limits.left and x <= limits.right and y >= limits.top and y <= limits.bottom
              and (at_pole.x - pole.position.x) ^ 2 + (at_pole.y - pole.position.y) ^ 2 <= FAR_REACH ^ 2
              and lab_surface.can_place_entity({ name = "electric-energy-interface", position = { x = x, y = y }, force = force })
              and lab_surface.can_place_entity({ name = "lb-power-pole", position = at_pole, force = force }) then
            local interface = lab_surface.create_entity({ create_build_effect_smoke = false, name = "electric-energy-interface", position = { x = x, y = y }, force = force,
              raise_built = false })
            local test_pole = interface and lab_surface.create_entity({ create_build_effect_smoke = false, name = "lb-power-pole", position = at_pole, force = force, raise_built = false })
            if test_pole then
              local wired = test_pole.get_wire_connector(defines.wire_connector_id.pole_copper, true)
                .connect_to(pole.get_wire_connector(defines.wire_connector_id.pole_copper, true), false)
              if wired and interface.electric_network_id == pole.electric_network_id then
                lab.grid_setup(interface)
                return interface
              end
              test_pole.destroy()
            end
            if interface and interface.valid then
              interface.destroy()
            end
          end
        end
      end
    end
  end
  return nil
end

-- A rocket that is ready goes up in the editing area once it is full (nobody is there to send it, and its next one is built only after), so
-- what the silo does can be followed as the figures say it: full by weight, or, with nothing loaded into it for five seconds, a rocket of no
-- cargo. (Sent up as soon as it was ready, it went with a few of the 2000 iron sticks it was to lift.)
function lab.launch_ready_rockets()
  local surface = game.surfaces[lab.surface_name()]
  storage.lb.silo_ready = storage.lb.silo_ready or {}
  local ready_since = storage.lb.silo_ready
  local present = {}
  for _, silo in pairs(surface and surface.find_entities_filtered({ type = "rocket-silo" }) or {}) do
    local unit = silo.unit_number
    present[unit] = true
    if silo.rocket_silo_status == defines.rocket_silo_status.rocket_ready then
      local cargo = silo.get_inventory(defines.inventory.rocket_silo_rocket)
      local count = cargo and cargo.get_item_count() or 0
      local seen = ready_since[unit]
      if not seen or seen.count ~= count then
        seen = { tick = game.tick, count = count }
        ready_since[unit] = seen
      end
      local full = cargo ~= nil and cargo.max_weight ~= nil and cargo.max_weight > 0 and cargo.weight >= cargo.max_weight * 0.999
      if not full and cargo and count > 0 then
        -- (or none of what it holds fits any more)
        full = true
        for _, stack in ipairs(cargo.get_contents()) do
          if cargo.get_insertable_count({ name = stack.name, quality = stack.quality }) > 0 then
            full = false
          end
        end
      end
      if full or game.tick - seen.tick >= 300 then
        pcall(silo.launch_rocket)
        ready_since[unit] = nil
      end
    else
      ready_since[unit] = nil
    end
  end
  -- (and what was noted of silos that are gone: the edit they stood in ended)
  for unit in pairs(ready_since) do
    if not present[unit] then
      ready_since[unit] = nil
    end
  end
end

-- Labs in the editing area use their science packs as the figures say (see flow_graph's labs): the editor's force has researched everything, so a
-- lab there never researches and would only fill up. Once a second each lab with power takes one of each pack it has been given for every unit
-- of research it does at its speed (a unit of the seconds the setting gives); without one of them it waits, as a lab waits for a pack the
-- research needs. So a lab setup is tried out with its belts and inserters moving as they would. (The labs remember the packs they were given:
-- one run empty of a pack waits for it.)
function lab.run_labs()
  local lab_surface = game.surfaces[lab.surface_name()]
  if not lab_surface then
    return
  end
  local root = state_root()
  -- (the packs each lab has been given, the part of a unit it is into, and the units it has done: see the tests)
  root.lab_packs, root.lab_units, root.lab_done = root.lab_packs or {}, root.lab_units or {}, root.lab_done or {}
  local seconds = flow_graph.lab_unit_seconds()
  local seen = {}
  for _, open in pairs(root.open or {}) do
    if open.origin and not seen[open.origin] then
      seen[open.origin] = true
      for _, entity in pairs(lab_surface.find_entities_filtered({ area = shared.area_at(open.origin), type = "lab" })) do
        local inventory = entity.get_inventory(defines.inventory.lab_input)
        local unit = entity.unit_number
        local packs = root.lab_packs[unit] or {}
        root.lab_packs[unit] = packs
        for _, stack in ipairs(inventory and inventory.get_contents() or {}) do
          packs[stack.name] = true
        end
        if inventory and next(packs) and entity.energy > 0 then
          -- (what is left of a unit carries over, but no more than a second's worth: a lab that waited does not catch up)
          local rate = flow_graph.lab_speed(entity) / seconds
          local due = math.min((root.lab_units[unit] or 0) + rate, 1 + rate)
          local whole = math.floor(due)
          for pack in pairs(packs) do
            whole = math.min(whole, inventory.get_item_count(pack))
          end
          if whole > 0 then
            for pack in pairs(packs) do
              inventory.remove({ name = pack, count = whole })
            end
            due = due - whole
            root.lab_done[unit] = (root.lab_done[unit] or 0) + whole
          end
          root.lab_units[unit] = due
        end
      end
    end
  end
end

-- The logistic chests of the editing area that are in no logistic network get the robots of the rest of the world (the test part "test robot
-- network", see data.lua), by them: no alert that they are in none, and providers and requesters are served as the figures take robots to work.
-- Not where the design has roboports of its own: its network is being planned, and one over the whole area would hide where it does not reach.
-- Returns whether one was put in.
function lab.ensure_robots(player)
  local open = state_root().open[player.index]
  if not (open and open.origin and prototypes.entity["lb-robot-network"]) then
    return false
  end
  local lab_surface = surface()
  local area = shared.area_at(open.origin)
  if lab_surface.count_entities_filtered({ area = area, type = "roboport" }) > 0 then
    return false
  end
  local alone = {}
  for _, chest in ipairs(lab_surface.find_entities_filtered({ area = area, type = "logistic-container" })) do
    if chest.valid and chest.name ~= "lb-platform-hub" and not chest.logistic_network then
      alone[#alone + 1] = chest
    end
  end
  if #alone == 0 then
    return false
  end
  local centre = { x = 0, y = 0 }
  for _, chest in ipairs(alone) do
    centre.x, centre.y = centre.x + chest.position.x / #alone, centre.y + chest.position.y / #alone
  end
  local spot = lab_surface.find_non_colliding_position("lb-robot-network", centre, 64, 1, true)
  local port = spot and lab_surface.create_entity({ create_build_effect_smoke = false, name = "lb-robot-network", position = spot, force = player.force,
    raise_built = false })
  if not (port and port.valid) then
    return false
  end
  shared.supply.register(port)
  return true
end

-- Every group of poles in the editing area that has nothing making electricity gets a power source (the test part
-- "electric energy interface") by one of its poles, so what the design runs on works when it is tried. Returns how many
-- were put in.
function lab.ensure_power(player)
  local open = state_root().open[player.index]
  if not (open and open.origin and prototypes.entity["electric-energy-interface"]) then
    return 0
  end
  local lab_surface = surface()
  local size = shared.size_at(open.origin)
  -- (the poles and the parts count over the margin around the design square too: parts stand there as well)
  local area = shared.area_at(open.origin)
  -- Every group of poles with something on it that uses or makes power gets one interface (see lab/power.lua); a group of poles alone none.
  local groups = lab.power_groups(lab_surface, area)
  local poles = {}
  for _, entry in pairs(groups) do
    for _, pole in ipairs(entry.poles) do
      poles[#poles + 1] = pole
    end
  end
  if #poles == 0 then
    return 0
  end
  -- The middle of the poles, to put the interface toward the edge of the design.
  local centre = { x = 0, y = 0 }
  for _, pole in ipairs(poles) do
    centre.x, centre.y = centre.x + pole.position.x / #poles, centre.y + pole.position.y / #poles
  end
  local limits = { left = open.origin.x + 2, right = open.origin.x + size - 2, top = open.origin.y + 2, bottom = open.origin.y + size - 2 }
  local wide = { left = area.left_top.x + 2, right = area.right_bottom.x - 2, top = area.left_top.y + 2, bottom = area.right_bottom.y - 2 }
  local placed, missing = 0, {}
  for _, entry in pairs(groups) do
    if entry.members > 0 and not entry.interface then
      for _, pole in ipairs(entry.poles) do
        if not entry.interface then
          -- (inside the design square when there is room, else beside a pole that stands in the margin)
          local spot = source_spot(lab_surface, player.force, pole, centre, limits)
            or source_spot(lab_surface, player.force, pole, centre, wide)
          if spot then
            local interface = lab_surface.create_entity({ create_build_effect_smoke = false, name = "electric-energy-interface", position = spot, force = player.force,
              raise_built = false })
            if interface and interface.valid then
              lab.grid_setup(interface)
              entry.interface = interface
              placed = placed + 1
            end
          end
        end
      end
      -- (no free 2 x 2 spot where any pole of the group reaches, all of them walled in by beacons and machines: the source stands where there
      -- is room, with a test pole of long reach beside it wired to a pole of the group)
      if not entry.interface then
        -- (from the first few poles: the search goes wide, and one of them finds room if any does)
        for index = 1, math.min(3, #entry.poles) do
          entry.interface = entry.interface or far_source(lab_surface, player.force, entry.poles[index], wide)
        end
        if entry.interface then
          placed = placed + 1
        end
      end
      -- (not even that: the group stays without power, which is said)
      if not entry.interface and entry.poles[1] then
        local pole = entry.poles[1].position
        missing[#missing + 1] = { x = math.floor(pole.x - open.origin.x), y = math.floor(pole.y - open.origin.y), members = entry.members }
      end
    end
  end
  return placed, missing
end

-- Something was built in the editing area, but just beyond where it reaches (the player builds on the floor around it, which is ground too): the
-- area grows to take it in, so it is part of the design and the outline goes round it. Only a little beyond: a part far away is not a part of it.
local GROW_NEAR = 100

function lab.grow_for_built(entity)
  if not (entity and entity.valid) or entity.type == "character" then
    return
  end
  local box = entity.selection_box or { left_top = entity.position, right_bottom = entity.position }
  for _, open in pairs(state_root().open) do
    local origin = open.origin
    if origin then
      local area = shared.area_at(origin)
      local near = entity.position.x > area.left_top.x - GROW_NEAR and entity.position.x < area.right_bottom.x + GROW_NEAR
        and entity.position.y > area.left_top.y - GROW_NEAR and entity.position.y < area.right_bottom.y + GROW_NEAR
      if near then
        local lab_surface = surface()
        local reach = math.max(box.right_bottom.x - origin.x, box.right_bottom.y - origin.y)
        if reach + 40 > shared.size_at(origin) then
          shared.grow_area(lab_surface, origin, reach + 40)
        end
        shared.grow_lead(lab_surface, origin, origin.x - box.left_top.x + 4, origin.y - box.left_top.y + 4)
        return
      end
    end
  end
end

-- In the editing area a building under the cursor is taken away at once by the right mouse button, whatever is in the
-- hand; what is mined is not kept, since editing has unlimited items.
function lab.quick_mine(player, target)
  local selected = target or player.selected
  -- Ore and springs are not taken by the instant removal: they are laid and taken away through their drill's window.
  if not (selected and selected.valid) or selected.type == "resource" then
    return
  end
  -- With something in the hand too: the game mines slowly then, and this is instant.
  if selected.type == "entity-ghost" or selected.type == "tile-ghost" then
    selected.destroy({ raise_destroy = true })
  elseif selected.minable then
    -- Mined by script at once (the game's own mining of a big building, a rocket silo, is slow), which still puts it in the undo queue, so
    -- Ctrl+Z builds it again. What is mined is not kept: editing has unlimited items, so whatever came into the inventory goes again.
    local inventory = player.get_main_inventory()
    local before = {}
    if inventory then
      for _, stack in pairs(inventory.get_contents()) do
        local key = stack.name .. "/" .. (stack.quality or "normal")
        before[key] = (before[key] or 0) + stack.count
      end
    end
    local ok, mined = pcall(function()
      return player.mine_entity(selected, true)
    end)
    if not (ok and mined) and selected.valid then
      selected.destroy({ raise_destroy = true })
    end
    if inventory then
      for _, stack in pairs(inventory.get_contents()) do
        local extra = stack.count - (before[stack.name .. "/" .. (stack.quality or "normal")] or 0)
        if extra > 0 then
          inventory.remove({ name = stack.name, count = extra, quality = stack.quality })
        end
      end
    end
  end
end
