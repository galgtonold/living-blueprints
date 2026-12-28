local shared = require("runtime.lab.shared")
local library, expand, SURFACE_NAME, SLOT_SPACING, SLOT_SIZE, MARGIN = shared.library, shared.expand, shared.SURFACE_NAME, shared.SLOT_SPACING, shared.SLOT_SIZE, shared.MARGIN
local state_root, hide_from_surface_list = shared.state_root, shared.hide_from_surface_list
local lab = shared.lab

-- The hidden ground under the floor that lets a drill be built anywhere (see data-final-fixes.lua). The game wants something to dig only where a
-- drill is placed by hand or from a blueprint (a drill made by script, or a ghost revived, needs none), so it is laid over an editing area only
-- while a player there holds a drill, or a blueprint or book with one, and taken away again afterwards. (Under every tile all the time, a
-- hundred thousand of them in an area, every look at the area went through them: the game ran at a third of its speed with an area open.)
local FLOOR_ORE = shared.supply.FLOOR_ORE
-- (chunks cleared of it a step, every other tick: a chunk takes about a millisecond)
local CLEAR_CHUNKS = 2

local function ore_state()
  local state = storage.lb.floor_ore
  if not state then
    state = { holding = {}, laid = {}, clear = {}, clearing = {} }
    storage.lb.floor_ore = state
  end
  return state
end

local function chunks_of(area)
  local chunks = {}
  for cx = math.floor(area.left_top.x / 32), math.ceil(area.right_bottom.x / 32) - 1 do
    for cy = math.floor(area.left_top.y / 32), math.ceil(area.right_bottom.y / 32) - 1 do
      chunks[#chunks + 1] = { cx, cy }
    end
  end
  return chunks
end

-- (first: chunks a player just stopped needing it in, ahead of chunks made in the background, which keep coming while an editing area is laid ahead)
local function queue_clear(state, chunks, first)
  state.clear_first = state.clear_first or {}
  local list = first and state.clear_first or state.clear
  for _, chunk in ipairs(chunks) do
    local key = chunk[1] .. ":" .. chunk[2]
    if not state.clearing[key] then
      state.clearing[key] = true
      list[#list + 1] = chunk
    end
  end
end

-- Map generation keeps the rule for the ground (regenerate_entity lays nothing that map generation does not), and what it lays in a chunk made
-- for an area is taken away again (see ground_step). A surface made before the ground was laid only while needed had it under every tile: it is
-- taken away a few chunks a tick.
-- (without a rule of map generation, with Space Exploration, the ground is laid by script: see data-final-fixes.lua)
local function by_map_gen()
  local ore = prototypes.entity[FLOOR_ORE]
  return ore ~= nil and ore.autoplace_specification ~= nil
end
local function floor_ore_settings()
  return by_map_gen() and { [FLOOR_ORE] = {} } or {}
end

-- Lays the ground by script on the floor's tiles of an area where there is none yet.
local function lay_by_script(lab_surface, area)
  local box = { area.left_top, area.right_bottom }
  local there = {}
  for _, ore in pairs(lab_surface.find_entities_filtered({ name = FLOOR_ORE, area = box })) do
    there[math.floor(ore.position.x) .. ":" .. math.floor(ore.position.y)] = true
  end
  local create = lab_surface.create_entity
  for _, tile in pairs(lab_surface.find_tiles_filtered({ area = box, name = { "lb-floor-1", "lb-floor-2" } })) do
    local x, y = tile.position.x, tile.position.y
    if not there[x .. ":" .. y] then
      create({ name = FLOOR_ORE, position = { x + 0.5, y + 0.5 }, amount = 1, raise_built = false })
    end
  end
end
local function forget_floor_ore(existing)
  if storage.lb.floor_ore_state == "when-held" then
    return
  end
  storage.lb.floor_ore_state = "when-held"
  local settings = existing.map_gen_settings
  settings.autoplace_settings = settings.autoplace_settings or {}
  settings.autoplace_settings.entity = { treat_missing_as_default = false, settings = floor_ore_settings() }
  existing.map_gen_settings = settings
  local chunks = {}
  for chunk in existing.get_chunks() do
    chunks[#chunks + 1] = { chunk.x, chunk.y }
  end
  queue_clear(ore_state(), chunks)
end

-- Whether what a player holds builds a mining drill: the item of one, its ghost, or a blueprint or book (a stack or one of the library) with one.
local function is_drill(name)
  local prototype = name and prototypes.entity[name]
  return prototype ~= nil and prototype.type == "mining-drill"
end
local function entities_drill(entities)
  for _, entity in pairs(entities or {}) do
    if is_drill(entity.name) then
      return true
    end
  end
  return false
end
local function stack_drill(stack, depth)
  if not (stack and stack.valid_for_read) or depth > 4 then
    return false
  end
  if stack.is_blueprint then
    return stack.is_blueprint_setup() and entities_drill(stack.get_blueprint_entities())
  elseif stack.is_blueprint_book then
    local inventory = stack.get_inventory(defines.inventory.item_main)
    for index = 1, inventory and #inventory or 0 do
      if stack_drill(inventory[index], depth + 1) then
        return true
      end
    end
    return false
  end
  local place = stack.prototype.place_result
  return place ~= nil and place.type == "mining-drill"
end
local function record_drill(record, depth)
  if not (record and record.valid) or depth > 4 then
    return false
  end
  if record.type == "blueprint-book" then
    for _, inner in pairs(record.contents or {}) do
      if record_drill(inner, depth + 1) then
        return true
      end
    end
    return false
  end
  return record.type == "blueprint" and entities_drill(record.get_blueprint_entities())
end
local function holds_drill(player)
  if stack_drill(player.cursor_stack, 0) then
    return true
  end
  local ghost = player.cursor_ghost
  if ghost then
    local name = type(ghost.name) == "string" and ghost.name or ghost.name.name
    local item = prototypes.item[name]
    if item and item.place_result and item.place_result.type == "mining-drill" then
      return true
    end
  end
  return record_drill(player.cursor_record, 0)
end

-- Lays the ground over an area (map generation's rule for it, a fraction of a second for a whole area), none where a drill already digs.
local function lay(state, lab_surface, area)
  local chunks = chunks_of(area)
  for _, chunk in ipairs(chunks) do
    state.clearing[chunk[1] .. ":" .. chunk[2]] = nil
  end
  local kept = {}
  for _, chunk in ipairs(state.clear) do
    if state.clearing[chunk[1] .. ":" .. chunk[2]] then
      kept[#kept + 1] = chunk
    end
  end
  state.clear = kept
  if by_map_gen() then
    lab_surface.regenerate_entity({ FLOOR_ORE }, chunks)
  else
    lay_by_script(lab_surface, area)
  end
  for _, drill in pairs(lab_surface.find_entities_filtered({ type = "mining-drill", area = { area.left_top, area.right_bottom } })) do
    local radius = drill.prototype.mining_drill_radius or 0.5
    local x, y = drill.position.x, drill.position.y
    for _, ore in pairs(lab_surface.find_entities_filtered({ name = FLOOR_ORE, area = { { x - radius, y - radius }, { x + radius, y + radius } } })) do
      ore.destroy()
    end
  end
end

-- Lays the ground over the editing areas of the players who hold a drill, and has it taken away where none does any more.
function lab.floor_ore_sync()
  if not prototypes.entity[FLOOR_ORE] then
    return
  end
  local state = ore_state()
  local wanted = {}
  for index in pairs(state.holding) do
    local player = game.get_player(index)
    local lab_surface, area = nil, nil
    if player and player.valid and player.connected and player.surface.name == SURFACE_NAME then
      lab_surface, area = lab.editing_area(player)
    end
    if lab_surface and area then
      wanted[area.left_top.x .. ":" .. area.left_top.y] = { surface = lab_surface, area = area }
    else
      state.holding[index] = nil
    end
  end
  for key, entry in pairs(wanted) do
    if not state.laid[key] then
      lay(state, entry.surface, entry.area)
      state.laid[key] = { area = { left_top = { x = entry.area.left_top.x, y = entry.area.left_top.y },
        right_bottom = { x = entry.area.right_bottom.x, y = entry.area.right_bottom.y } } }
    end
  end
  for key, laid in pairs(state.laid) do
    if not wanted[key] then
      state.laid[key] = nil
      queue_clear(state, chunks_of(laid.area), true)
    end
  end
end

-- What a player holds changed (or where they are): the ground follows.
function lab.floor_ore_hand(player)
  if not (player and player.valid) then
    return
  end
  local state = ore_state()
  local editing = state_root().open[player.index] ~= nil and player.surface.name == SURFACE_NAME
  local ok, holds = pcall(holds_drill, player)
  state.holding[player.index] = (editing and ok and holds) or nil
  if next(state.holding) or next(state.laid) then
    lab.floor_ore_sync()
  end
end

-- A chunk of the editing area's surface was made, with the hidden ground of map generation: it is taken away again (kept where it is laid).
function lab.floor_ore_chunk(position)
  queue_clear(ore_state(), { { position.x, position.y } })
end

-- Takes the ground away from a few chunks that are to be cleared (none of an area laid again meanwhile).
function lab.floor_ore_step()
  local state = storage.lb.floor_ore
  if not (state and (#state.clear > 0 or (state.clear_first and #state.clear_first > 0))) then
    return
  end
  local lab_surface = game.surfaces[SURFACE_NAME]
  for _ = 1, CLEAR_CHUNKS do
    local chunk = state.clear_first and table.remove(state.clear_first) or table.remove(state.clear)
    if not chunk then
      break
    end
    state.clearing[chunk[1] .. ":" .. chunk[2]] = nil
    -- (not in an area where it is laid: a chunk made for it while a drill was held)
    local x, y = chunk[1] * 32 + 16, chunk[2] * 32 + 16
    local kept = false
    for _, laid in pairs(state.laid) do
      local box = laid.area
      if x > box.left_top.x and x < box.right_bottom.x and y > box.left_top.y and y < box.right_bottom.y then
        kept = true
        break
      end
    end
    if lab_surface and not kept then
      for _, ore in pairs(lab_surface.find_entities_filtered({ name = FLOOR_ORE,
          area = { { chunk[1] * 32, chunk[2] * 32 }, { chunk[1] * 32 + 32, chunk[2] * 32 + 32 } } })) do
        ore.destroy()
      end
    end
  end
end

-- The editing area belongs to the hidden planet that has lightning (see data-final-fixes.lua), so lightning attractors can be built there; also a
-- surface made before that planet was.
local function tie_to_planet(lab_surface)
  if storage.lb.lab_planet_tied then
    return
  end
  storage.lb.lab_planet_tied = true
  local planet = game.planets and game.planets["lb-editing-area"]
  if planet and not planet.surface and not lab_surface.planet then
    -- (the conditions of the place the editing area is set to stay as they are)
    local kept = {}
    for name in pairs(prototypes.surface_property) do
      local ok, value = pcall(lab_surface.get_property, name)
      kept[name] = ok and value or nil
    end
    pcall(planet.associate_surface, lab_surface)
    for name, value in pairs(kept) do
      pcall(lab_surface.set_property, name, value)
    end
  end
end

local function surface()
  local existing = game.surfaces[SURFACE_NAME]
  if existing then
    tie_to_planet(existing)
    -- It is always day in the editing area, also on a surface made before that was set.
    if not existing.always_day then
      existing.always_day = true
    end
    -- (hidden once: this is asked for dozens of times a second, and a force made later hides it as it is made, see on_force_created)
    if not storage.lb.lab_hidden then
      hide_from_surface_list(existing)
      storage.lb.lab_hidden = true
    end
    forget_floor_ore(existing)
    return existing
  end
  storage.lb.floor_ore_state = "when-held"
  local created = game.create_surface(SURFACE_NAME, {
    default_enable_all_autoplace_controls = false,
    autoplace_settings = {
      -- (the hidden ground under the floor: taken away again from each chunk made, and laid only while it is needed, see FLOOR_ORE)
      entity = { treat_missing_as_default = false, settings = floor_ore_settings() },
      -- Only the editing floor is placed by map generation: no grass, water or anything else.
      tile = { treat_missing_as_default = false,
               settings = { ["lb-floor-1"] = {}, ["lb-floor-2"] = {} } },
    },
    property_expression_names = { lb_lab_floor = "1" },
    water = "none",
    seed = 1,
  })
  -- The editing area is a plain stage: no clouds drift over it.
  pcall(function()
    created.show_clouds = false
    created.always_day = true
  end)
  hide_from_surface_list(created)
  tie_to_planet(created)
  return created
end

-- The ground of an area is laid in steps (see lab/open.lua): `ground_plan` says what is to be done (nil: nothing, the slot has ground enough), `ground_step`
-- generates some of the chunks, the last step lays what map generation does not.
local function ground_plan(origin, needed)
  local root = state_root()
  root.tiled = root.tiled or {}
  local key = origin.x .. ":" .. origin.y
  if root.tiled[key] and root.tiled[key] >= needed then
    return nil
  end
  -- The radius is in chunks (32 tiles), not tiles; a tile radius would generate far too much.
  -- Every chunk the player can see is tiled, not only the editing area, so no grass shows around it.
  local reach = math.ceil(needed / 2 / 32) + 1
  local centre_x = math.floor((origin.x + needed / 2) / 32)
  local centre_y = math.floor((origin.y + needed / 2) / 32)
  local chunks = {}
  for cx = centre_x - reach - 1, centre_x + reach + 1 do
    for cy = centre_y - reach - 1, centre_y + reach + 1 do
      chunks[#chunks + 1] = { cx, cy }
    end
  end
  return { key = key, origin = { x = origin.x, y = origin.y }, needed = needed, reach = reach, centre_x = centre_x, centre_y = centre_y,
    chunks = chunks, index = 1 }
end

local function ground_step(lab_surface, plan, budget)
  local last = math.min(#plan.chunks, plan.index + budget - 1)
  for number = plan.index, last do
    local chunk = plan.chunks[number]
    lab_surface.request_to_generate_chunks({ x = chunk[1] * 32 + 16, y = chunk[2] * 32 + 16 }, 0)
  end
  lab_surface.force_generate_chunk_requests()
  plan.index = last + 1
  if plan.index <= #plan.chunks then
    return false
  end
  local root = state_root()
  local origin, needed, reach = plan.origin, plan.needed, plan.reach
  -- Map generation lays the editing floor by itself. A surface made before that (an older save) has
  -- grass instead, and is tiled by hand.
  local probe = lab_surface.get_tile(origin.x + math.floor(needed / 2), origin.y + math.floor(needed / 2))
  if probe.name:sub(1, 8) == "lb-floor" then
    root.tiled[plan.key] = needed
    return true
  end
  local tiles = {}
  for x = (plan.centre_x - reach) * 32, (plan.centre_x + reach + 1) * 32 - 1 do
    for y = (plan.centre_y - reach) * 32, (plan.centre_y + reach + 1) * 32 - 1 do
      -- The two lab tiles alternate like the checkerboard of the map editor's floor.
      tiles[#tiles + 1] = { name = (x + y) % 2 == 0 and "lab-dark-1" or "lab-dark-2", position = { x = x, y = y } }
    end
  end
  lab_surface.set_tiles(tiles)
  root.tiled[plan.key] = needed
  return true
end

-- Gives a slot buildable ground so entities can be placed on it. Only the area the
-- definition needs is tiled, and only once per slot: in multiplayer every client has
-- to replay this work, and a full slot on every open made clients fall behind.
local function ensure_ground(lab_surface, origin, needed)
  local plan = ground_plan(origin, needed)
  if plan then
    ground_step(lab_surface, plan, math.huge)
  end
end

-- A part's footprint must stay on the ground, so points are kept this far inside the outline's edges.
local FOOTPRINT = 2

-- The side of a slot's editing area: the default, or more when its design needs the room. Slots lie far enough
-- apart that the area can grow to MAX_SIZE.
local MAX_SIZE = SLOT_SPACING - 2 * MARGIN - 16

local function size_at(origin)
  local sizes = state_root().sizes
  return sizes and sizes[origin.x .. ":" .. origin.y] or SLOT_SIZE
end

-- How far the editing area reaches to the left of and above the design's square (the band around it, more when the design needs the room:
-- a loop that goes north, parts built further out), as {x, y}. To the right and below it is the band only, the square itself grows.
local MAX_LEAD = 800

local function lead_at(origin)
  local leads = state_root().leads
  local lead = leads and leads[origin.x .. ":" .. origin.y]
  return { x = lead and lead.x or MARGIN, y = lead and lead.y or MARGIN }
end

-- The whole editing area of a slot, the band around the square included.
local function area_at(origin)
  local lead, size = lead_at(origin), size_at(origin)
  return { left_top = { x = origin.x - lead.x, y = origin.y - lead.y },
    right_bottom = { x = origin.x + size + MARGIN, y = origin.y + size + MARGIN } }
end

-- Where the ground of a slot starts and how wide its square is (see ensure_ground).
local function ground_for(origin)
  local lead, size = lead_at(origin), size_at(origin)
  return { x = origin.x - lead.x, y = origin.y - lead.y }, math.max(lead.x, lead.y) + size + MARGIN
end

-- Makes the area reach at least `want_x` to the left and `want_y` above the square (never less than it did). Returns the lead.
local function grow_lead(lab_surface, origin, want_x, want_y, defer_ground)
  local root = state_root()
  local lead = lead_at(origin)
  local x = math.min(MAX_LEAD, math.max(lead.x, math.ceil((want_x or 0) / 40) * 40))
  local y = math.min(MAX_LEAD, math.max(lead.y, math.ceil((want_y or 0) / 40) * 40))
  if x ~= lead.x or y ~= lead.y then
    root.leads = root.leads or {}
    root.leads[origin.x .. ":" .. origin.y] = { x = x, y = y }
    if not defer_ground then
      shared.ensure_ground(lab_surface, ground_for(origin))
    end
  end
  return { x = x, y = y }
end

-- Makes the area of a slot at least `wanted` wide and tall (never smaller than it was). Returns the new size.
local function grow_area(lab_surface, origin, wanted, defer_ground)
  local root = state_root()
  root.sizes = root.sizes or {}
  local size = math.min(MAX_SIZE, math.max(size_at(origin), math.ceil(wanted / 40) * 40))
  if size ~= size_at(origin) then
    root.sizes[origin.x .. ":" .. origin.y] = size
    -- The ground under the larger area (only the new part is laid; see ensure_ground).
    if not defer_ground then
      shared.ensure_ground(lab_surface, shared.ground_for(origin))
    end
  end
  return size
end

-- True when a point (local to the slot origin) lies inside the outline, with room for its footprint.
local function inside_outline(position, size, lead)
  size = size or SLOT_SIZE
  local lead_x, lead_y = lead and lead.x or MARGIN, lead and lead.y or MARGIN
  return position.x >= -lead_x + FOOTPRINT and position.y >= -lead_y + FOOTPRINT
    and position.x <= size + MARGIN - FOOTPRINT and position.y <= size + MARGIN - FOOTPRINT
end

-- How large an area a design needs: its farthest part, with room around it.
local function needed_size(definition_id, definitions)
  local ok, elements = pcall(expand.local_elements, definitions or library.peek_all(), definition_id, nil, true)
  local far, near_x, near_y = 0, 0, 0
  for _, element_state in pairs(ok and elements or {}) do
    far = math.max(far, element_state.position.x, element_state.position.y)
    near_x, near_y = math.min(near_x, element_state.position.x), math.min(near_y, element_state.position.y)
  end
  return far + 2 * FOOTPRINT + 40, -near_x + 2 * FOOTPRINT, -near_y + 2 * FOOTPRINT
end

-- True when any part of a definition's expanded elements lies outside the outline. Such a design
-- cannot be laid out in the editing area, so it is refused rather than placed partly off the ground.
local function beyond_outline(definition_id, definitions)
  local size, lead_x, lead_y = needed_size(definition_id, definitions)
  return size > MAX_SIZE or lead_x > MAX_LEAD or lead_y > MAX_LEAD
end

-- The place of a design's editing area. A slot of a design that no longer exists is given to the next one, so
-- deleting designs does not use up places; new places lie in rows of 32 below the first one, far enough apart that an
-- area can grow, and within the limits of the map.
local SLOTS_PER_ROW = 32

local function slot_origin(definition_id)
  local root = state_root()
  if not root.slots[definition_id] then
    local reused
    for other_id, slot in pairs(root.slots) do
      if not library.exists(other_id) and not shared.lab.is_open(other_id) then
        reused = other_id
        break
      end
    end
    if reused then
      root.slots[definition_id] = root.slots[reused]
      root.slots[reused] = nil
    else
      local index = root.next_slot
      root.slots[definition_id] = { x = (index % SLOTS_PER_ROW) * SLOT_SPACING, y = (1 + math.floor(index / SLOTS_PER_ROW)) * SLOT_SPACING }
      root.next_slot = index + 1
    end
  end
  return root.slots[definition_id]
end

-- Empties a slot. What stands there was made from nothing (editing has unlimited items), so it is
-- removed without a trace: nothing goes into the player's inventory or onto the ground.
local function clear_area(lab_surface, origin)
  -- The whole editing area is cleared, so nothing is left behind. Slots are SLOT_SPACING tiles apart, so no
  -- other design's area is reached.
  local area = area_at(origin)
  -- (all but the hidden ground under the floor, see FLOOR_ORE: it stays while it is laid, and comes back where a drill dug)
  for _, entity in pairs(lab_surface.find_entities_filtered({ area = area, name = FLOOR_ORE, invert = true })) do
    if entity.valid and entity.type ~= "character" then
      shared.supply.destroy_part(entity)
    end
  end
  -- Tiles laid there (concrete, landfill...) go as well, or a discarded edit would leave them for the next one.
  -- (only the tiles that are not the editing area's own floor are asked for: asking for every tile of the area, to keep the few laid there, took
  -- 50 to 70 milliseconds, twice at every switch between designs - the area left and the one opened -, and the game stuttered in every client)
  local floor = {}
  for _, tile in pairs(lab_surface.find_tiles_filtered({ area = area, name = shared.FLOOR_NAMES, invert = true })) do
    floor[#floor + 1] = { name = (tile.position.x + tile.position.y) % 2 == 0 and "lb-floor-1" or "lb-floor-2",
      position = tile.position }
  end
  if #floor > 0 then
    lab_surface.set_tiles(floor)
  end
end

-- The ground of the slot the next new design will take is laid ahead: generating it when a design was made of an area took about a second, all
-- in the tick of the click (7 to 8 ms a chunk when the game is made to generate it at once). Its chunks are only asked for here, and the game
-- generates them in its own time, beside the game; once they are all there, the step that remains costs little. (A slot freed by a deleted
-- design, which a new design takes first, has its ground already.) Called every few ticks; does nothing once that slot is ready, and nothing
-- before the editing area exists.
function lab.prepare_next_slot()
  local root = state_root()
  local index = root.next_slot or 0
  if root.ground_ready_slot == index then
    return
  end
  local lab_surface = game.surfaces[SURFACE_NAME]
  if not lab_surface or (root.opening and next(root.opening)) then
    return
  end
  local plan = root.next_ground
  if not plan or plan.slot ~= index then
    local origin = { x = (index % SLOTS_PER_ROW) * SLOT_SPACING, y = (1 + math.floor(index / SLOTS_PER_ROW)) * SLOT_SPACING }
    plan = ground_plan(ground_for(origin))
    if not plan then
      root.next_ground, root.ground_ready_slot = nil, index
      return
    end
    plan.slot = index
    root.next_ground = plan
    -- (all asked at once: the game makes asked chunks a few at a time by itself, and asking a few at a time only waited longer - 2 at a time
    -- took 60 s for an area, 8 at a time 15 s)
    for _, chunk in ipairs(plan.chunks) do
      lab_surface.request_to_generate_chunks({ x = chunk[1] * 32 + 16, y = chunk[2] * 32 + 16 }, 0)
    end
    return
  end
  for _, chunk in ipairs(plan.chunks) do
    if not lab_surface.is_chunk_generated(chunk) then
      return
    end
  end
  ground_step(lab_surface, plan, math.huge)
  root.next_ground, root.ground_ready_slot = nil, index
end

-- Whether the slot a new design takes has its ground (see lab.prepare_next_slot): a freed slot, or the next one laid ahead.
function lab.next_slot_ready()
  local root = state_root()
  for other_id in pairs(root.slots) do
    if not library.exists(other_id) and not lab.is_open(other_id) then
      return true
    end
  end
  return root.ground_ready_slot == (root.next_slot or 0)
end

shared.surface = surface
shared.ensure_ground = ensure_ground
shared.ground_plan = ground_plan
shared.ground_step = ground_step
shared.inside_outline = inside_outline
shared.size_at = size_at
shared.lead_at = lead_at
shared.area_at = area_at
shared.ground_for = ground_for
shared.grow_lead = grow_lead
shared.grow_area = grow_area
shared.needed_size = needed_size
shared.MAX_SIZE = MAX_SIZE
-- (the largest area a blueprint can be made of: what the editing area grows to)
shared.lab.MAX_SIZE = MAX_SIZE
shared.beyond_outline = beyond_outline
shared.slot_origin = slot_origin
shared.clear_area = clear_area
