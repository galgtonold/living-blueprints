local shared = require("runtime.lab_shared")
local library, expand, SURFACE_NAME, SLOT_SPACING, SLOT_SIZE, MARGIN = shared.library, shared.expand, shared.SURFACE_NAME, shared.SLOT_SPACING, shared.SLOT_SIZE, shared.MARGIN
local state_root, hide_from_surface_list = shared.state_root, shared.hide_from_surface_list

-- The hidden ground under the floor that lets a drill be built anywhere (see data-final-fixes.lua): laid by map generation with the floor. On a
-- surface made before there was any, it is laid once over all its chunks, and taken away again where the drills already there dig.
local FLOOR_ORE = "lb-floor-ore"
local function floor_ore_settings()
  return prototypes.entity[FLOOR_ORE] and { [FLOOR_ORE] = {} } or {}
end

local function lay_floor_ore(existing)
  local done = storage.lb.floor_ore_state
  if done == true or not prototypes.entity[FLOOR_ORE] then
    return
  end
  if not done then
    -- (the map generation told first, laid from the next tick on: laid in the same tick, the chunks made already got none)
    local settings = existing.map_gen_settings
    settings.autoplace_settings = settings.autoplace_settings or {}
    settings.autoplace_settings.entity = { treat_missing_as_default = false, settings = floor_ore_settings() }
    existing.map_gen_settings = settings
    storage.lb.floor_ore_state = game.tick
    return
  end
  if game.tick <= done then
    return
  end
  storage.lb.floor_ore_state = true
  -- (the chunks named: without them, the chunks made already got none. Measured: 331 chunks in 0.6 s, once; the save grew by 70 kB)
  local chunks = {}
  for chunk in existing.get_chunks() do
    if existing.is_chunk_generated(chunk) then
      chunks[#chunks + 1] = { chunk.x, chunk.y }
    end
  end
  existing.regenerate_entity({ FLOOR_ORE }, chunks)
  for _, drill in pairs(existing.find_entities_filtered({ type = "mining-drill" })) do
    local radius = drill.prototype.mining_drill_radius or 0.5
    local x, y = drill.position.x, drill.position.y
    for _, ore in pairs(existing.find_entities_filtered({ name = FLOOR_ORE, area = { { x - radius, y - radius }, { x + radius, y + radius } } })) do
      ore.destroy()
    end
  end
end

local function surface()
  local existing = game.surfaces[SURFACE_NAME]
  if existing then
    -- It is always day in the editing area, also on a surface made before that was set.
    if not existing.always_day then
      existing.always_day = true
    end
    hide_from_surface_list(existing)
    lay_floor_ore(existing)
    return existing
  end
  storage.lb.floor_ore_state = true
  local created = game.create_surface(SURFACE_NAME, {
    default_enable_all_autoplace_controls = false,
    autoplace_settings = {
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
  return created
end

-- The ground of an area is laid in steps (see lab_open.lua): `ground_plan` says what is to be done (nil: nothing, the slot has ground enough), `ground_step`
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
  -- (all but the hidden ground under the floor, see FLOOR_ORE: it stays, and comes back where a drill dug)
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
