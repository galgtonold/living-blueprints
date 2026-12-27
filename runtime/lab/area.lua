local shared = require("runtime.lab.shared")
local library, world, expand, canonical, lab, SURFACE_NAME = shared.library, shared.world, shared.expand, shared.canonical, shared.lab, shared.SURFACE_NAME
local state_root, surface, slot_origin, clear_area = shared.state_root, shared.surface, shared.slot_origin, shared.clear_area
local close_session, return_player, capture_parts, tiles_in, tiles_key, test_parts_in = shared.close_session, shared.return_player, shared.capture_parts, shared.tiles_in, shared.tiles_key, shared.test_parts_in
local TEST_SET = shared.TEST_SET

-- The surface and the area of the design being edited, or nil. The area reaches the margin around the design's square (the same as what is
-- saved and compared: parts can stand there too, and wiring up, clearing and the figures must see them).
function lab.editing_area(player)
  local open = state_root().open[player.index]
  if not open then
    return nil
  end
  return game.surfaces[SURFACE_NAME], shared.area_at(open.origin)
end

-- Puts what insert plans name into their places in the target (the plans of a proxy, or of a blueprint's entity).
local function insert_plans(target, plans, skip)
  for _, plan in pairs(plans or {}) do
    local id = plan.id
    local name = type(id) == "table" and id.name or id
    local quality = type(id) == "table" and id.quality or nil
    for _, position in pairs(plan.items and plan.items.in_inventory or {}) do
      if not (skip and skip[position.inventory .. ":" .. (position.stack or 0)]) then
        pcall(function()
          local inventory = target.get_inventory(position.inventory)
          local slot = inventory and inventory[(position.stack or 0) + 1]
          local stack = { name = name, count = position.count or 1, quality = quality }
          if slot and slot.valid_for_read then
            slot.clear()
          end
          if slot then
            slot.set_stack(stack)
          else
            target.insert(stack)
          end
        end)
      end
    end
  end
end

-- A plan to insert items (modules into a machine, items into a chest) is carried out at once in the editing area:
-- nobody is there to deliver it, and the ghost of an item is not what the design should hold.
function lab.fulfil_requests()
  local lab_surface = game.surfaces[SURFACE_NAME]
  if not lab_surface then
    return
  end
  -- A tile ghost (concrete, landfill) is laid as the tile at once, as buildings are built.
  for _, ghost in pairs(lab_surface.find_entities_filtered({ type = "tile-ghost" })) do
    pcall(function()
      ghost.silent_revive()
    end)
  end
  for _, proxy in pairs(lab_surface.find_entities_filtered({ type = "item-request-proxy" })) do
    local target = proxy.proxy_target
    if target and target.valid then
      -- What was marked to be taken out (a right click on a module) goes first, then what is put in. A right click is
      -- for taking out: whatever the request also holds for a place that is being emptied is not put in there.
      local emptied = {}
      for _, plan in pairs(proxy.removal_plan or {}) do
        for _, position in pairs(plan.items and plan.items.in_inventory or {}) do
          emptied[position.inventory .. ":" .. (position.stack or 0)] = true
          pcall(function()
            local inventory = target.get_inventory(position.inventory)
            local slot = inventory and inventory[(position.stack or 0) + 1]
            if slot and slot.valid_for_read then
              slot.clear()
            end
          end)
        end
      end
      insert_plans(target, proxy.insert_plan, emptied)
    end
    proxy.destroy()
  end
end

-- The metadata being edited for the open design, or nil.
function lab.meta(player)
  local open = state_root().open[player.index]
  return open and open.meta
end

-- What stands in the editing area now, as the components list shows it: { name, count } for each kind of part, the design's own and those of
-- the designs inside it (not the test parts), the most first. Follows what the player builds and removes.
function lab.live_components(player)
  local open = state_root().open[player.index]
  local surface, area = lab.editing_area(player)
  local list = {}
  if not (open and surface) then
    return list
  end
  local tests = {}
  for _, name in ipairs(lab.test_parts()) do
    tests[name] = true
  end
  local counts, order = {}, {}
  for _, entity in pairs(surface.find_entities_filtered({ area = { area.left_top, area.right_bottom }, force = player.force })) do
    -- (not the mod's own helpers: what catches a click on a part, the unseen part of the stand-in for a hub, listed as a component with no icon)
    if entity.valid and entity.type ~= "character" and entity.type ~= "entity-ghost" and entity.type ~= "resource"
        and not tests[entity.name] and not entity.name:find("^lb%-") then
      if not counts[entity.name] then
        counts[entity.name] = 0
        order[#order + 1] = entity.name
      end
      counts[entity.name] = counts[entity.name] + 1
    end
  end
  table.sort(order, function(a, b)
    if counts[a] ~= counts[b] then return counts[a] > counts[b] end
    return a < b
  end)
  for _, name in ipairs(order) do
    list[#list + 1] = { name = name, count = counts[name] }
  end
  return list
end

-- The banner (panel and toolbar) needs drawing again: something it lists changed.
function lab.take_dirty(player_index)
  local open = state_root().open[player_index]
  if open and open.dirty then
    open.dirty = nil
    return true
  end
  return false
end

-- The places a design can be built for: the planets, and a space platform (with Space Age). { name, caption }, Nauvis first.
function lab.locations()
  local list = { { name = "nauvis", caption = { "space-location-name.nauvis" } } }
  for name, location in pairs(prototypes.space_location) do
    if name ~= "nauvis" and location.type == "planet" and location.surface_properties and not location.hidden then
      list[#list + 1] = { name = name, caption = { "space-location-name." .. name } }
    end
  end
  table.sort(list, function(a, b)
    if a.name == "nauvis" or b.name == "nauvis" then
      return a.name == "nauvis"
    end
    return a.name < b.name
  end)
  if prototypes.surface and prototypes.surface["space-platform"] then
    list[#list + 1] = { name = "space-platform", caption = { "lb.surface-platform" } }
  end
  return list
end

-- The editing area takes the conditions of the place a design is built for (gravity, pressure, magnetic field, day and night...): a recipe or a
-- building that is only allowed there works there. (The editing area is one for all designs: the one opened last decides.)
function lab.apply_location(name)
  local lab_surface = surface()
  if not lab_surface then
    return
  end
  -- (kept: a shoreline pump built now pumps what that place's seas hold, see supply.location_fluid)
  storage.lb.lab_location = name or "nauvis"
  local properties
  if name == "space-platform" and prototypes.surface and prototypes.surface["space-platform"] then
    properties = prototypes.surface["space-platform"].surface_properties
  else
    local location = prototypes.space_location[name or "nauvis"] or prototypes.space_location["nauvis"]
    properties = location and location.surface_properties
  end
  for property_name, property in pairs(prototypes.surface_property) do
    local value = properties and properties[property_name]
    if value == nil then
      value = property.default_value
    end
    pcall(lab_surface.set_property, property_name, value)
  end
end

-- The conditions of a place (as lab.apply_location gives them to the editing area), by property name.
local function location_properties(name)
  local properties
  if name == "space-platform" and prototypes.surface and prototypes.surface["space-platform"] then
    properties = prototypes.surface["space-platform"].surface_properties
  else
    local location = prototypes.space_location[name or "nauvis"]
    properties = location and location.surface_properties
  end
  local all = {}
  for property_name, property in pairs(prototypes.surface_property) do
    local value = properties and properties[property_name]
    if value == nil then
      value = property.default_value
    end
    all[property_name] = value
  end
  return all
end

local function lightning_planets()
  local data = prototypes.mod_data and prototypes.mod_data["lb-lightning-planets"]
  local set = {}
  for _, name in ipairs(data and data.data and data.data.names or {}) do
    set[name] = true
  end
  return set
end

-- Whether a building can be built at a place: its surface conditions are met there, and a lightning attractor's place has lightning. (The editing
-- area builds anything anywhere, see lab.is_direct_part, and has lightning wherever it is set: this is the place's own rule.)
local function fits(prototype, name, lightning)
  if prototype.type == "lightning-attractor" and next(lightning) and not lightning[name] then
    return false
  end
  local ok, conditions = pcall(function() return prototype.surface_conditions end)
  if not (ok and conditions and #conditions > 0) then
    return true
  end
  local properties = location_properties(name)
  for _, condition in pairs(conditions) do
    local value = properties[condition.property]
    if value == nil or (condition.min and value < condition.min) or (condition.max and value > condition.max) then
      return false
    end
  end
  return true
end

-- Where a building that cannot be built where the editing area is set could be (nil when it can be built there, or nowhere): the first place of
-- the panel's list that fits it.
function lab.location_for(prototype)
  if not prototype then
    return nil
  end
  local lightning = lightning_planets()
  local current = storage.lb.lab_location or "nauvis"
  if fits(prototype, current, lightning) then
    return nil
  end
  for _, place in ipairs(lab.locations()) do
    if fits(prototype, place.name, lightning) then
      return place
    end
  end
  return nil
end

-- A building put down in the editing area that can only be built somewhere else (a thruster, only on a space platform; a lightning rod, only
-- where there is lightning): the design is set to be built there, as if chosen in the panel, and the player is told.
function lab.follow_building(player, prototype)
  local open = state_root().open[player.index]
  local place = open and open.meta and lab.location_for(prototype)
  if not place then
    return
  end
  lab.set_location(player, place.name)
  -- (the panel of the one who built it is built again too: its choice of place was not made there)
  open.meta_by = nil
  pcall(player.create_local_flying_text, { text = { "lb.location-followed", prototype.localised_name, place.caption },
    create_at_cursor = true })
end

-- How far the editing area of a design for a space platform reaches to the left of and above its corner, where the stand-in for the hub snaps to
-- (see data-final-fixes.lua): the parts of a platform lie around its hub.
lab.PLATFORM_LEAD = 120

-- Where the design being edited is built, as chosen in the panel: the editing area takes that place's conditions (and, for a space platform,
-- room around the hub's place).
function lab.set_location(player, name)
  lab.set_meta(player, "surface", name ~= "nauvis" and name or nil)
  lab.apply_location(name)
  local open = state_root().open[player.index]
  if name == "space-platform" and open and open.origin and surface() then
    shared.grow_lead(surface(), open.origin, lab.PLATFORM_LEAD, lab.PLATFORM_LEAD)
  end
end

function lab.set_meta(player, key, value)
  local open = state_root().open[player.index]
  if open and open.meta then
    open.meta[key] = value
    -- (made in this player's own panel, which shows it already: only the others' panels are built again, see control.lua)
    open.meta_by = player.index
    -- (a name the player typed is theirs: no longer made from what the design makes)
    if key == "name" then
      open.meta.auto_name = nil
    elseif key == "icons" then
      -- (false, not nil: kept with the design, see lab/open.lua, where a design saved before this was kept counts as following)
      open.meta.auto_icons = false
    end
  end
end

local function snap_equal(a, b)
  a, b = a or {}, b or {}
  return a.x == b.x and a.y == b.y and (a.absolute or false) == (b.absolute or false)
    and (a.rx or 0) == (b.rx or 0) and (a.ry or 0) == (b.ry or 0)
end

local function icons_equal(a, b)
  if #a ~= #b then
    return false
  end
  for index = 1, #a do
    if a[index].type ~= b[index].type or a[index].name ~= b[index].name then
      return false
    end
  end
  return true
end

-- What a machine holds that comes and goes by itself (fuel an inserter put in, burnt results, items in its crafting slots) is not part of a design's
-- settings for this comparison: a design that is only open, with its inserters and machines running, would otherwise count as changed. What stays is
-- what the player sets: modules.
local MODULE_INVENTORIES
local function without_runtime_items(element_state)
  local settings_here = element_state.settings
  -- (a furnace takes its recipe from what it is given, and has none until it has smelted: the recipe of a stored furnace is not found again in
  -- the world, so it is no sign of an edit either)
  local prototype = prototypes.entity[element_state.name]
  if settings_here and prototype and prototype.type == "furnace" and (settings_here.recipe or settings_here.recipe_quality) then
    local settings = {}
    for key, value in pairs(settings_here) do
      if key ~= "recipe" and key ~= "recipe_quality" then
        settings[key] = value
      end
    end
    local result = {}
    for key, value in pairs(element_state) do result[key] = value end
    result.settings = settings
    element_state = result
  end
  local items = element_state.settings and element_state.settings.items
  if type(items) ~= "table" or #items == 0 then
    return element_state
  end
  if not MODULE_INVENTORIES then
    MODULE_INVENTORIES = {}
    for key, value in pairs(defines.inventory) do
      if string.find(key, "module", 1, true) then
        MODULE_INVENTORIES[value] = true
      end
    end
  end
  local kept = {}
  for _, plan in ipairs(items) do
    local stacks = plan.items and plan.items.in_inventory
    local modules = {}
    for _, stack in ipairs(stacks or {}) do
      if MODULE_INVENTORIES[stack.inventory] then
        modules[#modules + 1] = stack
      end
    end
    if #modules > 0 or (plan.items and plan.items.grid_count) then
      local copy = {}
      for key, value in pairs(plan) do copy[key] = value end
      copy.items = {}
      for key, value in pairs(plan.items) do copy.items[key] = value end
      copy.items.in_inventory = #modules > 0 and modules or nil
      kept[#kept + 1] = copy
    end
  end
  local settings = {}
  for key, value in pairs(element_state.settings) do settings[key] = value end
  settings.items = #kept > 0 and kept or nil
  local result = {}
  for key, value in pairs(element_state) do result[key] = value end
  result.settings = settings
  return result
end

-- The name of the blueprint open for the player as the edit has it now (typed in, or made from what it makes), else its saved one; nil when none
-- is open.
function lab.edit_name(player)
  local open = state_root().open[player.index]
  local definition = open and library.read(open.definition)
  return open and open.meta and open.meta.name or (definition and definition.name) or nil
end

-- True when what stands in the editing area differs from the stored design: parts added, removed or
-- changed, or child designs waiting to be linked. Used to skip the "discard changes?" question when
-- there is nothing to lose. (A second value names what differs, for tests.)
-- (`ignore_meta`: name, description, folder and icons do not count: asked what a save would do to placements)
function lab.has_changes(player, ignore_meta)
  local open = state_root().open[player.index]
  local definition = open and library.read(open.definition)
  if not definition then
    return false
  end
  -- (a name made from what the design makes is no change of the player's: it alone does not ask to be saved)
  if not ignore_meta and open.meta and ((open.meta.name ~= definition.name and not open.meta.auto_name) or open.meta.surface ~= definition.surface or (open.meta.description or "") ~= (definition.description or "")
      or (open.meta.group or "") ~= (definition.group or "")
      or (not icons_equal(open.meta.icons or {}, definition.icons or {}) and not open.meta.auto_icons)) then
    return true, "meta"
  end
  if #lab.pending_links(player) > 0 or next(open.removed or {}) ~= nil then
    return true, "links"
  end
  if open.params_key and lab.params_key(open) ~= open.params_key then
    return true, "params"
  end
  if open.meta and not snap_equal(open.meta.snap, definition.snap) then
    return true, "snap"
  end
  local area = shared.area_at(open.origin)
  local now, names_of = {}, {}
  for _, entry in ipairs(capture_parts(surface(), player.force, area)) do
    local tags = entry.tags or {}
    -- Parts of child designs belong to their own designs and are not part of this comparison.
    local from_child = (tags.lb_el ~= nil and string.find(tags.lb_el, "/", 1, true) ~= nil)
      or (tags.lb_def ~= nil and tags.lb_def ~= definition.id)
      or lab.is_child_part(open, entry.world)
    if not from_child then
      local local_state = entry.state
      local_state.position = { x = local_state.position.x - open.origin.x, y = local_state.position.y - open.origin.y }
      local signature = canonical.of(without_runtime_items(local_state))
      now[signature] = (now[signature] or 0) + 1
      names_of[signature] = local_state.name
    end
  end
  local stored = {}
  for _, element_state in pairs(definition.elements) do
    if not TEST_SET[element_state.name] then
      local signature = canonical.of(without_runtime_items(element_state))
      stored[signature] = (stored[signature] or 0) + 1
      names_of[signature] = element_state.name
    end
  end
  -- Test parts count as a change when they were added, removed or set differently from how they stood when the
  -- design was opened (a design made from a blueprint can hold chests and loaders as parts; they become test parts).
  if open.tests_key and lab.tests_key(open) ~= open.tests_key then
    return true, "tests"
  end
  if tiles_key(tiles_in(surface(), area, open.origin, true)) ~= tiles_key(definition.tiles) then
    return true, "tiles"
  end
  if #world.capture_trains(surface(), player.force, area, open.origin) ~= #(definition.trains or {}) then
    return true, "trains"
  end
  for signature, count in pairs(now) do
    if stored[signature] ~= count then
      return true, "parts:" .. tostring(names_of[signature]), signature
    end
  end
  for signature, count in pairs(stored) do
    if now[signature] ~= count then
      return true, "parts:" .. tostring(names_of[signature]), signature
    end
  end
  return false
end

-- Throws away the open design's lab edits; the stored definition is unchanged.
function lab.discard(player)
  local root = state_root()
  local open = root.open[player.index]
  if not open then
    return false, { "lb.reason-none-open" }
  end
  -- Not while it is being saved, a few steps a tick: the save would go on with the area cleared under it.
  for _, saving in pairs(root.committing or {}) do
    if saving.definition_id == open.definition then
      return false, { "lb.reason-saving" }
    end
  end
  -- Others in the same edit go on in it: for this player the editing only ends (what they built stays for the rest); the area is cleared and the
  -- edit thrown away when the last one leaves.
  if shared.others_in(root, player.index, open) then
    close_session(root, player.index)
    return_player(player, open)
    return true, "left"
  end
  clear_area(surface(), open.origin)
  close_session(root, player.index)
  return_player(player, open)
  lab.drop_unsaved_new(open.definition)
  return true
end

-- A design made by "new design" that was never saved is not kept when its editing is thrown away (it is only made when it is first saved).
function lab.drop_unsaved_new(definition_id)
  local fresh = storage.lb.fresh_designs
  if fresh and fresh[definition_id] then
    fresh[definition_id] = nil
    if library.exists(definition_id) then
      library.remove(definition_id)
    end
  end
end

-- Where a design's slot starts on the lab surface.
function lab.origin_of(definition_id)
  return slot_origin(definition_id)
end

function lab.surface_name()
  return SURFACE_NAME
end

-- A design is open for the player and the player is at its editing area (not looking at the map or another surface): what the editing area offers,
-- the item picker, the quick bar and building at once, is for there only.
function lab.player_in_area(player)
  return lab.open_for(player) ~= nil and player.surface.name == SURFACE_NAME
end

-- The outer edges of a design's parts, in its own coordinates: left, top, right, bottom; nil for an empty design.
function lab.extent(definition_id)
  return library.extent(library.read_all(), definition_id)
end

-- Draws a child design as its plan (ghosts) in the editing area, with its own origin at the world position `anchor`
-- and turned by `rotation` quarter turns (flipped left to right first when `mirror`), the way the design's own blueprint would be placed.
function lab.draw_child_plan(player, child_id, anchor, rotation, key, overrides, part_overrides, mirror)
  rotation = rotation or 0
  local turn = { rotation = rotation, mirror = mirror or nil }
  local ok, contents = pcall(expand.local_elements, library.read_all(), child_id, overrides)
  local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
  for _, element_state in pairs(ok and contents or {}) do
    left, top = math.min(left, element_state.position.x), math.min(top, element_state.position.y)
    right, bottom = math.max(right, element_state.position.x), math.max(bottom, element_state.position.y)
  end
  if left == math.huge then
    return
  end
  local centre = expand.transform_position({ x = (left + right) / 2, y = (top + bottom) / 2 }, turn)
  -- The design's parts go before the editing area's test parts (supplies, infinity pipes and chests, power interfaces, loaders): one in the way is
  -- taken away, so that every part of the design stands (wiring up puts what is needed back). Other buildings are left: the plan is built over them
  -- as the game builds a blueprint.
  -- (the editor's surface, not the player's: one who looks at another surface through the remote view has that as theirs)
  local lab_surface = surface()
  for _, element_state in pairs(contents) do
    local at = expand.transform_position(element_state.position, turn)
    local half_x, half_y = world.half_extents({ name = element_state.name, direction = expand.placed_direction(element_state, rotation, mirror) })
    local x, y = anchor.x + at.x, anchor.y + at.y
    for _, found in pairs(lab_surface.find_entities_filtered({ area = { { x - half_x + 0.05, y - half_y + 0.05 }, { x + half_x - 0.05, y + half_y - 0.05 } }, type = "resource", invert = true })) do
      local name = found.type == "entity-ghost" and found.ghost_name or found.name
      if found.valid and TEST_SET[name] and found.force.name ~= "lb-preview" then
        found.destroy()
      end
    end
  end
  storage.lb.suppress_tracking = game.tick
  -- (flipped, it is built from a blueprint of the design flipped: the game's build_blueprint has no flip of its own)
  local child_stack = (overrides or mirror) and library.stack_with_values(child_id, overrides, mirror) or library.stack(child_id)
  if not child_stack then
    return
  end
  local grid = child_stack.blueprint_snap_to_grid
  child_stack.blueprint_snap_to_grid = nil
  -- (the game centres the blueprint on its parts' boxes, not on the middle of their positions: if that put the plan to one side, it is drawn again
  -- shifted back, so that it lies where the design has its parts)
  local ok_built, built = lab.build_aligned(child_stack, { surface = lab_surface, force = player.force,
    position = { x = anchor.x + centre.x, y = anchor.y + centre.y }, direction = rotation * 4, build_mode = defines.build_mode.forced,
    raise_built = false }, ok and contents or nil, function(element)
    local at = expand.transform_position(element.position, turn)
    return { x = anchor.x + at.x, y = anchor.y + at.y }
  end)
  -- What the design containing it changed of its parts (see expand.lua, part_overrides): turned, or made another of the same size, as it was saved.
  if ok_built and part_overrides and next(part_overrides) then
    local kept = {}
    for _, entity in pairs(built or {}) do
      local tags = entity.valid and entity.tags or nil
      local changed = tags and tags.lb_el and part_overrides[tags.lb_el]
      if type(changed) == "table" and changed.removed then
        -- (taken away in the design containing it)
        entity.destroy()
      elseif type(changed) == "table" then
        local name = entity.type == "entity-ghost" and entity.ghost_name or entity.name
        local direction = type(changed.direction) == "number" and changed.direction or entity.direction
        if type(changed.name) == "string" and changed.name ~= name and prototypes.entity[changed.name] then
          local position, force = entity.position, entity.force
          entity.destroy()
          local made = lab_surface.create_entity({ create_build_effect_smoke = false, name = "entity-ghost", inner_name = changed.name, position = position, direction = direction,
            force = force, tags = tags, raise_built = false })
          if made then
            kept[#kept + 1] = made
          end
        else
          pcall(function()
            entity.direction = direction
          end)
          kept[#kept + 1] = entity
        end
        local made = kept[#kept]
        if type(changed.recipe) == "string" and made and made.valid then
          pcall(function()
            made.set_recipe(changed.recipe)
          end)
        end
      elseif entity.valid then
        kept[#kept + 1] = entity
      end
    end
    built = kept
  end
  storage.lb.suppress_tracking = nil
  if ok_built and key then
    lab.adopt_ghosts(player, key, built)
  end
  -- (its poles are joined to the ones near them again, see lab.update_outlines: a design inside drawn anew has poles with no wires to the others)
  storage.lb.child_poles_dirty = true
  if grid then
    child_stack.blueprint_snap_to_grid = grid
  end
end

-- A linked child's parts stand in the editing area as real buildings, so the design can be run there. They belong to
-- the child: each is remembered with the link it came from (key "s:<saved link>" or "p:<waiting link>"), so saving and
-- comparing leave them out, and taking the link away takes them away.
function lab.track_child(open, entity, key)
  open.child_units = open.child_units or {}
  open.child_units[entity.unit_number] = { entity = entity, key = key }
end

-- Whether an entity is a part of a linked child (see track_child).
function lab.is_child_part(open, entity)
  local entry = entity and entity.valid and entity.unit_number and open and open.child_units
    and open.child_units[entity.unit_number]
  return entry ~= nil and entry ~= false
end

-- The child parts of one link that still stand.
function lab.child_parts_of(open, key)
  local found = {}
  for _, entry in pairs(open.child_units or {}) do
    if entry.key == key and entry.entity.valid then
      found[#found + 1] = entry.entity
    end
  end
  return found
end

-- Builds ghosts of a child's parts as real buildings and remembers them under the link's key.
function lab.adopt_ghosts(player, key, ghosts)
  local open = state_root().open[player.index]
  if not open then
    return
  end
  for _, ghost in pairs(ghosts or {}) do
    if ghost.valid and ghost.type == "entity-ghost" then
      local real = lab.make_real(ghost)
      if real and real.valid and real.type ~= "entity-ghost" then
        lab.track_child(open, real, key)
      end
    end
  end
end

-- What the test parts of the open design are, as one text, to tell whether they changed.
function lab.tests_key(open)
  local keys = {}
  for _, part in ipairs(test_parts_in(surface(), open.origin)) do
    keys[#keys + 1] = part.name .. "@" .. part.x .. "," .. part.y .. "/" .. part.direction .. "=" .. serpent.line(part.data, { sort = true })
  end
  return table.concat(keys, "|")
end

-- Takes away the pollution over the editing area (it goes slowly by itself, and stays over a design that makes much of it long after), chunk by
-- chunk; returns how much there was, rounded. Part of clearing the items (see lab.clear_items): both start a test afresh.
function lab.clear_pollution(player)
  local surface, area = lab.editing_area(player)
  if not surface then
    return 0
  end
  local cleared = 0
  for cx = math.floor(area.left_top.x / 32), math.ceil(area.right_bottom.x / 32) - 1 do
    for cy = math.floor(area.left_top.y / 32), math.ceil(area.right_bottom.y / 32) - 1 do
      local spot = { cx * 32 + 16, cy * 32 + 16 }
      local amount = surface.get_pollution(spot)
      if amount > 0 then
        surface.pollute(spot, -amount)
        cleared = cleared + amount
      end
    end
  end
  return math.floor(cleared + 0.5)
end

-- Takes everything loose out of the editing area: items on belts and in machines and chests, fluids, and items on
-- the ground, so a design that was changed can be tried again from empty, and the pollution over it. The test setups are left as they are.
-- Returns how many things were emptied.
function lab.clear_items(player)
  lab.clear_pollution(player)
  local surface, area = lab.editing_area(player)
  if not surface then
    return 0
  end
  local emptied = 0
  for _, entity in pairs(surface.find_entities_filtered({ area = area, type = "resource", invert = true })) do
    if entity.valid then
      if entity.type == "item-entity" then
        entity.destroy()
        emptied = emptied + 1
      elseif entity.type ~= "character" and entity.type ~= "entity-ghost" and not lab.is_test_part(entity.name) then
        -- The modules in a building's module slots are part of the building, not items passing through it: they stay.
        local kept = {}
        pcall(function()
          local modules = entity.get_module_inventory()
          for index = 1, modules and #modules or 0 do
            local stack = modules[index]
            if stack.valid_for_read then
              kept[#kept + 1] = { index = index, name = stack.name, count = stack.count, quality = stack.quality and stack.quality.name }
            end
          end
        end)
        local ok = pcall(function()
          entity.clear_items_inside()
        end)
        if #kept > 0 then
          pcall(function()
            local modules = entity.get_module_inventory()
            for _, item in ipairs(kept) do
              modules[item.index].set_stack({ name = item.name, count = item.count, quality = item.quality })
            end
          end)
        end
        -- (belts, undergrounds, splitters and loaders: every transport line is emptied on its own as well, whatever clear_items_inside left)
        pcall(function()
          for line = 1, entity.get_max_transport_line_index() do
            entity.get_transport_line(line).clear()
          end
        end)
        pcall(function()
          entity.clear_fluid_inside()
        end)
        emptied = emptied + (ok and 1 or 0)
      elseif lab.is_test_part(entity.name) then
        -- (a supply keeps its settings, but the items on its own piece of belt go: they were left after a clear and ran on into the design)
        pcall(function()
          local any = false
          for line = 1, entity.get_max_transport_line_index() do
            local transport = entity.get_transport_line(line)
            any = any or #transport > 0
            transport.clear()
          end
          emptied = emptied + (any and 1 or 0)
        end)
      end
    end
  end
  return emptied
end

shared.insert_plans = insert_plans
