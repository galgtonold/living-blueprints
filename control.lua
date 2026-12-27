-- Entry point: wires Factorio events and console commands to the mod modules.
local instances = require("runtime.placements.instances")
local sync = require("runtime.placements.sync")
local undo = require("runtime.placements.undo")
local library = require("runtime.library.library")
local words = require("runtime.base.words")
local map = require("runtime.placements.map")
local console = require("runtime.commands")
-- (the test functions: only in a test run, with the probe mod; see the remote interface at the end)
local api = script.active_mods["lb-screenshot-probe"] and require("runtime.api") or nil
local gui = require("runtime.gui")
local tool = require("runtime.placements.tool")
local lab = require("runtime.lab")
local map_actions = require("runtime.placements.map_actions")
local alerts = require("runtime.placements.alerts")
local adopt = require("runtime.placements.adopt")
local infinity = require("runtime.parts.infinity")
local supply = require("runtime.parts.supply")
local nesting = require("runtime.placements.nesting")
local expand = require("core.expand")
local perf = require("runtime.base.perf")
local wire = require("runtime.parts.wire")
local sharing = require("runtime.library.sharing")
local world = require("runtime.placements.world")
local variants = require("runtime.flow.variants")
local lab_shared = require("runtime.lab.shared")
local production = require("runtime.flow.production")
local compat = require("runtime.parts.compat")
variants.connect(lab, lab_shared)
-- (every handler registered below is timed when profiling is on, see runtime/base/perf.lua)
local script = perf.timed(script)

-- Parts that cannot turn keep their direction in rotated placements (see core/expand.lua).
expand.is_rotatable = function(name)
  local ok, prototype = pcall(function()
    return prototypes.entity[name]
  end)
  if ok and prototype then
    return prototype.supports_direction ~= false
  end
  return true
end

-- (a property the game has only for some kinds of prototypes: reading it on another raises an error)
local function prototype_flag(prototype, key)
  local ok, value = pcall(function()
    return prototype[key]
  end)
  if ok then
    return value
  end
  return nil
end

-- What a flip or a turn does to a part, by its name, from the game's prototypes: worked out once a name (a placement of many parts asks for
-- each of them under eight ways of lying, see instances.cluster). The prototypes do not change while the game runs.
local how_parts_turn = {}
local function how_it_turns(name)
  local known = how_parts_turn[name or ""]
  if known then
    return known
  end
  local ok, prototype = pcall(function()
    return prototypes.entity[name]
  end)
  prototype = ok and prototype or nil
  known = { type = prototype and prototype.type or name }
  -- A steam engine or turbine looks the same both ways along its length, so does a tank that tells only two directions apart, and a straight
  -- track: the game reports them in the first of the two directions (see core/expand.lua).
  known.half = prototype ~= nil and (prototype.type == "generator" or prototype_flag(prototype, "two_direction_only") == true)
  -- What keeps a mirrored state of its own when a blueprint is flipped (the game's `mirror`): what the prototype says it mirrors (crafting
  -- machines made so, inserters, and since 2.1.7 mining drills and pumpjacks). Without that word from the prototype, the kinds measured in the
  -- game: crafting machines and inserters.
  local uses = prototype and prototype_flag(prototype, "use_mirroring")
  if uses ~= nil then
    known.mirror = uses == true
  else
    known.mirror = prototype ~= nil and ({ ["assembling-machine"] = true, furnace = true, ["rocket-silo"] = true, inserter = true })[prototype.type] == true
  end
  how_parts_turn[name or ""] = known
  return known
end

-- A flip moves the direction of some kinds of parts in their own way (signals, train stops, curved tracks: see core/expand.lua).
expand.part_type = function(name)
  return how_it_turns(name).type
end

local tracks_half = expand.direction_count
expand.direction_count = function(name)
  if how_it_turns(name).half then
    return 8
  end
  return tracks_half(name)
end

expand.can_mirror = function(name)
  return how_it_turns(name).mirror
end

-- A crafting machine without any pipes (an assembling machine 1, a furnace that Krastorio 2 makes an assembling machine needing a recipe): its
-- ghost turns with the blueprint, but robots (and other mods' drones) build it facing north, whatever its recipe (measured). The ghost's
-- direction still tells a turned placement from a flipped one, so only a built one facing north is let off (see instances.cluster).
local pipeless = {}
expand.built_facing_north = function(name)
  local known = pipeless[name or ""]
  if known == nil then
    local ok, prototype = pcall(function()
      return prototypes.entity[name]
    end)
    known = false
    if ok and prototype and (prototype.type == "assembling-machine" or prototype.type == "furnace") then
      local boxes = prototype_flag(prototype, "fluidbox_prototypes")
      known = not (boxes and #boxes > 0)
    end
    pipeless[name or ""] = known
  end
  return known
end

-- A machine with pipe connections set to a recipe that needs none of them has no direction: the game builds it facing north (measured: an
-- assembling machine 2 or 3, a foundry, a biochamber, an electromagnetic or cryogenic plant). A chemical plant or a refinery keeps its pipes
-- whatever the recipe, but has no recipe without fluids; one without a recipe keeps its direction as well, so a part without one is left as it is.
local recipe_fluids = {}
expand.ignores_direction = function(element_state)
  local settings = element_state and element_state.settings
  local recipe = settings and settings.recipe
  if type(recipe) ~= "string" then
    return false
  end
  local known = how_it_turns(element_state.name)
  if known.pipes == nil then
    local ok, prototype = pcall(function()
      return prototypes.entity[element_state.name]
    end)
    local boxes = ok and prototype and prototype.type == "assembling-machine" and prototype_flag(prototype, "fluidbox_prototypes")
    known.pipes = boxes ~= nil and boxes ~= false and #boxes > 0
  end
  if not known.pipes then
    return false
  end
  if recipe_fluids[recipe] == nil then
    local prototype = prototypes.recipe[recipe]
    local uses = false
    for _, list in ipairs(prototype and { prototype.ingredients, prototype.products } or {}) do
      for _, entry in pairs(list) do
        uses = uses or entry.type == "fluid"
      end
    end
    -- (a recipe the game does not know is taken as one with fluids: its machine keeps its direction, as before)
    if prototype then
      recipe_fluids[recipe] = uses
    else
      recipe_fluids[recipe] = true
    end
  end
  return not recipe_fluids[recipe]
end

-- Changes in the world (a building placed, mined or destroyed) queue the placements they touch for a
-- check, so a conflict appears and goes away without anyone pressing Recheck.
-- What is never a part of a placement: trees and rocks felled, corpses and remnants, ore, and what other forces build or lose (biters' nests and
-- worms, a neutral wreck). Their removal anywhere in the world, all the time, made a check of every placement's box every half second.
local NEVER_PARTS = { tree = true, ["simple-entity"] = true, corpse = true, ["character-corpse"] = true, fish = true, resource = true,
  ["entity-ghost"] = false, ["item-entity"] = true, ["deconstructible-tile-proxy"] = true, explosion = true, smoke = true, projectile = true,
  ["unit-spawner"] = true, unit = true, turret = false, ["spider-unit"] = true, segment = true, ["segmented-unit"] = true, ["asteroid"] = true }

-- A part in an editing area changed by hand (its window closed, settings pasted on it): where it is bound to a parameter, it sets the
-- parameter, and the parts that follow it are set to match.
local function lab_part_changed(entity)
  if entity and entity.valid and entity.surface.name == lab.surface_name() then
    local editor = lab.part_changed(entity)
    if editor then
      gui.refresh_params_editor(editor)
    end
  end
end

local function mark_changed(entity)
  if not (entity and entity.valid) or entity.surface.name == lab.surface_name() then
    return
  end
  if NEVER_PARTS[entity.type] then
    return
  end
  local force = entity.force
  if force and (force.name == "enemy" or force.name == "neutral") then
    return
  end
  -- (what a sync of a placement builds and removes itself is in step with the design already: see sync.instance)
  if storage.lb.syncing_tick == game.tick then
    return
  end
  local changed = storage.lb.changed
  if not changed then
    changed = {}
    storage.lb.changed = changed
  end
  if #changed < 2000 then
    -- (with the tiles it covers: a machine put partly over a part of a placement is a conflict with it, though its middle is beside it)
    local box = entity.bounding_box
    changed[#changed + 1] = { surface_index = entity.surface.index, x = entity.position.x, y = entity.position.y,
      left = math.floor(box.left_top.x + 1e-3), top = math.floor(box.left_top.y + 1e-3),
      right = math.ceil(box.right_bottom.x - 1e-3) - 1, bottom = math.ceil(box.right_bottom.y - 1e-3) - 1 }
  end
end

local RESOLVE_INTERVAL = 30
local SYNC_INTERVAL = 3600

local function ensure_storage()
  storage.lb = storage.lb or {}
  storage.lb.library = storage.lb.library or {}
  storage.lb.instances = storage.lb.instances or {}
  storage.lb.next_instance = storage.lb.next_instance or 1
  storage.lb.pending = storage.lb.pending or {}
  storage.lb.render = storage.lb.render or {}
  -- The per-player window state that is read often, keyed by player index. Other per-player tables (pick and
  -- bar requests, held items, overlay, ...) are created by the code that first writes them, and every reader
  -- copes with one missing, as does a save made before the key existed.
  for _, key in ipairs({ "top", "stack", "merge", "filter", "tabs", "panel", "design_view", "rate_unit", "picker",
      "edit_stack", "renaming_meta" }) do
    storage.lb[key] = storage.lb[key] or {}
  end
end

-- Player-placed ghosts carry their tags on the entity; event.tags is only set for some builds.
local function tags_of(entity, event_tags)
  if event_tags then
    return event_tags
  end
  local ok, tags = pcall(function()
    return entity.tags
  end)
  return ok and tags or nil
end

local function track(entity, tags, tick, player_index, stack)
  -- (builds of the mod's own, which set the tick they run in: only that tick counts, so a build that failed half way cannot leave the
  -- tracking of placed blueprints off)
  if storage.lb.suppress_tracking == game.tick or not tags or not tags.lb_def or library.foreign(tags) then
    return
  end
  if not (entity and entity.valid) then
    return
  end
  -- Placements in the lab edit a design; everything else is a tracked placement.
  if entity.surface.name == lab.surface_name() then
    nesting.note_lab_placement(player_index, tags, entity, tick)
    return
  end
  -- A copy of one part (copied from a placement) is not a new placement: only a copy of the whole
  -- design is tracked, so the blueprint has to hold all of the design's own parts. The size comes
  -- from the blueprint in the hand (the build events of ghosts do not carry it).
  local count
  if stack and stack.valid_for_read and stack.is_blueprint_setup() then
    count = stack.get_blueprint_entity_count()
  elseif player_index then
    count = adopt.held_count(player_index, tick)
  end
  if count then
    -- The part count the blueprint was made with; a blueprint saved before the design grew still
    -- counts as a whole copy. Older blueprints without it use the design's current own parts.
    local expected = tags.lb_total
    if not expected then
      expected = 0
      local definition = library.peek(tags.lb_def)
      for _ in pairs(definition and definition.elements or {}) do
        expected = expected + 1
      end
    end
    if count < expected then
      return
    end
  end
  instances.note_placement(tags.lb_def, tags.lb_el, entity, tick, player_index)
end

-- A building put in the editing area where a part bound to parameters was replaced by it (see lab.carry_bindings): the bindings go over to it,
-- and the players of that edit are told of those that do not fit it and were let go of.
local function carry_bindings(entity)
  for _, note in ipairs(lab.carry_bindings(entity)) do
    local player = game.get_player(note[1])
    if player and player.valid then
      gui.notify(player, { "lb.bind-lost-on-replace", note[2] })
    end
  end
end
-- (set while the editing area's own upgrade is carried out: its building is looked at after its settings are put back, not when it is built)
local upgrading_in_lab = false

local function ensure_buttons()
  for _, player in pairs(game.players) do
    gui.add_button(player)
  end
end

-- The mod's own surfaces (the editing area, the pictures of a merge, the copies worked out of sight) are no places of the game: hidden from every
-- force, so they are not listed with the planets once rockets go up (Space Age).
local function hide_own_surfaces()
  for _, surface in pairs(game.surfaces) do
    local name = surface.name
    if name == "living-blueprints-lab" or name:sub(1, 3) == "lb-" then
      for _, force in pairs(game.forces) do
        pcall(force.set_surface_hidden, surface, true)
      end
    end
  end
end

script.on_init(function()
  ensure_storage()
  ensure_buttons()
end)
script.on_event(defines.events.on_surface_created, function()
  hide_own_surfaces()
end)
-- A surface deleted (a space platform destroyed, a modded surface taken away): the placements on it are forgotten, so they no longer count in the
-- factory's totals or stand in the list. The editing area's own surface deleted (by another mod or a command): every edit ends, the players go back
-- to where they were, and what the mod knew of the area goes (it is made anew, empty, the next time it is needed).
script.on_event(defines.events.on_pre_surface_deleted, function(event)
  if not storage.lb then
    return
  end
  local surface = game.surfaces[event.surface_index]
  if surface and surface.name == lab.surface_name() then
    local root = storage.lb.lab or {}
    root.committing = {}
    for index in pairs(root.opening or {}) do
      lab.open_abort(index)
    end
    local editing = {}
    for index in pairs(root.open or {}) do
      editing[#editing + 1] = index
    end
    table.sort(editing)
    for _, index in ipairs(editing) do
      lab.abandon(index)
    end
    root.tiled = {}
  end
  local forgotten = 0
  for _, instance in ipairs(instances.sorted()) do
    if instance.surface_index == event.surface_index then
      sync.cancel_waiting(instance)
      instances.discard(instance.id)
      forgotten = forgotten + 1
    end
  end
  if forgotten > 0 then
    map.refresh()
    gui.refresh_open()
  end
end)
script.on_event(defines.events.on_force_created, function()
  hide_own_surfaces()
end)
script.on_configuration_changed(function()
  ensure_storage()
  ensure_buttons()
  -- (new technologies may have come with a mod change: the research of everything is looked at again)
  storage.lb.research_done, storage.lb.research_queue, storage.lb.research_left = nil, nil, nil
  -- (a mod change may have brought the hidden planet with lightning the editing area belongs to: see lab/ground.lua)
  storage.lb.lab_planet_tied = nil
  -- (and the editing area's permission groups made like their players' own again: see lab.refresh_key_groups)
  lab.refresh_key_groups()
  library.fill_auto_icons()
  hide_own_surfaces()
  -- (every design has a uuid, carried by its blueprints: those made before that was so are given theirs here, see library.write)
  library.give_uuids()
  -- (stored figures and settings of items a removed mod had: see production.prune_missing)
  production.prune_missing()
  -- (the undo bar of older versions: undo is the game's own queue now)
  storage.lb.undo = nil
  for _, player in pairs(game.players) do
    if player.gui.top["lb-undo-bar"] then
      player.gui.top["lb-undo-bar"].destroy()
    end
  end
end)

script.on_event(defines.events.on_permission_group_edited, function(event)
  if storage.lb then
    lab.permission_group_edited(event)
  end
end)

-- A player removed from the game: their private designs go to everyone (see sharing.release_owner).
script.on_event(defines.events.on_player_removed, function(event)
  if storage.lb then
    sharing.release_owner(event.player_index)
    -- (and what was kept for that player alone: the keys pressed, the picker's state, the production tab's choices, their permission group)
    -- (one list for all of them, kept in step with what the mod keeps per player: grep "storage.lb.<name>[player.index]")
    for _, key in ipairs({ "adopt_explain", "adopt_explained", "bar_request", "belt_end_view", "binding", "charted_at", "claimed_click", "components_key",
        "dash_go", "dash_tab", "dashboard_key", "design_pick", "design_view", "dragged", "edit_stack", "editor_origin", "efficiency",
        "efficiency_view", "escape_key", "filter", "folder_pick", "following", "gui_active", "gui_click_tick", "hand_before", "held",
        "info_closed", "lab_buttons", "last_key", "leaving", "map_buttons", "map_info", "map_mode", "merge", "merge_part",
        "merge_part_alt", "merge_part_location", "nav", "object_open", "object_request", "overlay", "own_group", "panel",
        "param_drags", "params_ui", "pastes", "pending_escape", "pick_request", "pick_toggle", "picker", "picker_closed", "placed",
        "prod_filter", "prod_item", "prod_show_excluded", "prod_sort", "prod_surface", "prod_unit", "quick_mining", "rate_unit",
        "rates_key", "renaming_meta", "reopen_main", "snap_buttons", "snap_corner", "tabs", "top", "next_conflict", "prod_goto", "stack" }) do
      if type(storage.lb[key]) == "table" then
        storage.lb[key][event.player_index] = nil
      end
    end
    -- (the surfaces the merge window showed that player's previews on: kept with their ground for the next look, never looked at again now)
    local previews = storage.lb.preview_surfaces and storage.lb.preview_surfaces[event.player_index]
    for name in pairs(previews or {}) do
      if game.surfaces[name] then
        game.delete_surface(name)
      end
    end
    if storage.lb.preview_surfaces then
      storage.lb.preview_surfaces[event.player_index] = nil
    end
  end
end)

-- The words of an item a design is named after, in the player's language (see library.name_from), and the patterns of the names the mod gives
-- (see words.name).
script.on_event(defines.events.on_string_translated, function(event)
  if storage.lb and words.translated(event) then
    return
  end
  if storage.lb and library.translated(event) then
    for _, player in pairs(game.connected_players) do
      gui.refresh_main(player)
    end
    -- (the names on the map's boxes follow: the map is otherwise drawn again only for the placements that changed)
    map.refresh()
  end
end)

script.on_event(defines.events.on_player_created, function(event)
  gui.add_button(game.get_player(event.player_index))
end)

script.on_event(defines.events.on_player_joined_game, function(event)
  local player = game.get_player(event.player_index)
  -- (words asked of a player who left before answering are asked again: see library's ask_words)
  storage.lb.asked_words = nil
  if player then
    lab.restore_force(player)
    gui.add_button(player)
    gui.on_join(player)
    words.ask_names(player)
    -- Boxes are drawn for the player straight away, not after the next refresh.
    map.refresh()
  end
end)

-- Which player used a window of the game last: a panel is not built again under a player who is using it (see the metadata below).
local function note_active(index)
  storage.lb.gui_active = storage.lb.gui_active or {}
  storage.lb.gui_active[index] = game.tick
end

script.on_event(defines.events.on_gui_click, function(event)
  note_active(event.player_index)
  local player = game.get_player(event.player_index)
  if player and event.element and event.element.valid then
    map_actions.note_gui_click(event.player_index, event.tick)
    gui.click_button = event.button
    -- (a click that fails is reported and logged, not raised: in a multiplayer game an error in an event ends the game for everyone; every
    -- machine runs the same code and fails the same way, so nothing diverges)
    local ok, err = pcall(gui.click, player, event.element)
    if not ok then
      log("living-blueprints: click failed: " .. tostring(err))
      gui.print_message(player, { "lb.msg-click-failed" }, "error")
    end
    gui.click_button = nil
  end
end)

-- A click on the blueprint slot of a design in the list (a native inventory slot): the same as a click on its name. The slot only shows the
-- blueprint; what it would do with the item (take it, split it) is switched off, and this event says what the player tried.
script.on_event(defines.events.on_gui_inventory_action, function(event)
  local player = game.get_player(event.player_index)
  if not (player and event.element and event.element.valid and (event.element.name:sub(1, 8) == "lb-peek-" or event.element.name:sub(1, 8) == "lb-slot-")) then
    return
  end
  local actions = defines.inventory_actions
  local right = event.action == actions.cursor_split or event.action == actions.stack_split or event.action == actions.inventory_split
    or event.action == actions.open_item or event.action == actions.open_mod_item
    or event.button == defines.mouse_button_type.right
  -- The game also did what a click on a slot does (took the blueprint into the hand, or swapped it with what the hand held): that is put right
  -- before the click is answered. The slot belongs to the library.
  local id = event.element.tags and event.element.tags.definition
  local inventory = id and library.mirror_inventory(id)
  if inventory then
    local slot, hand = inventory[1], player.cursor_stack
    if slot.valid_for_read and slot.name ~= "blueprint" then
      -- (the hand's own item went into the slot: it goes back to the hand)
      local foreign = { name = slot.name, count = slot.count, quality = slot.quality and slot.quality.name }
      slot.clear()
      if hand then
        hand.clear()
        pcall(function() hand.set_stack(foreign) end)
      end
    elseif not slot.valid_for_read and hand and hand.valid_for_read and hand.name == "blueprint" then
      hand.clear() -- (the library's own blueprint, taken from the slot)
    end
    library.restore_mirror(id)
  end
  gui.click_button = right and defines.mouse_button_type.right or defines.mouse_button_type.left
  gui.click_alt = event.alt
  -- (the game swapped what the hand held with the slot: the icon view goes by what was taken up before, see grid_order.hand)
  gui.grid_swapped = true
  -- (as a click on a button: a failure is told and logged, and the button state is cleared whatever happened, so the next click is not read as a
  -- right click or with Alt)
  local ok, err = pcall(gui.click, player, event.element)
  gui.click_button, gui.click_alt, gui.grid_swapped = nil, nil, nil
  if not ok then
    log("living-blueprints: click failed: " .. tostring(err))
    gui.print_message(player, { "lb.msg-click-failed" }, "error")
  end
end)

-- The pointer on a design icon of the list: the whole icon is shown as hovered, not only the one of its four slots the pointer is on.
local function highlight_icon(event, on)
  local element = event.element
  if element and element.valid and element.tags and element.tags.definition and element.parent and element.parent.parent
      and element.parent.parent.valid then
    local backing = element.parent.parent["lb-hl-" .. element.tags.definition]
    if backing and backing.valid then
      backing.toggled = on
    end
  end
end
script.on_event(defines.events.on_gui_hover, function(event)
  highlight_icon(event, true)
end)
script.on_event(defines.events.on_gui_leave, function(event)
  highlight_icon(event, false)
end)

-- A window of the game itself is open (the technology tree, the inventory, a building's window): the map behind it is not to be clicked or pointed
-- at through it. (The mod's own windows, which the game calls custom, are no such window.)
local function game_window_open(player)
  local kind = player.opened_gui_type
  return kind ~= nil and kind ~= defines.gui_type.none and kind ~= defines.gui_type.custom
end

script.on_event("lb-map-click", function(event)
  local player = game.get_player(event.player_index)
  -- (nor through any window under the mouse: the technology screen is no window the game says is open, and its clicks pressed the buttons behind it)
  if player and player.valid and not game_window_open(player) and not event.in_gui then
    -- (any click closes the window a click on a placement's name opened; a click on that same name again leaves it closed, see map.show_info)
    map.close_clicked_info(player, event.tick)
    -- A click on a button is the button's: the building under it is let go of, so that the game does not open its window with the same click.
    if map_actions.claims(player, event.cursor_position) then
      player.selected = nil
      storage.lb.claimed_click = storage.lb.claimed_click or {}
      storage.lb.claimed_click[event.player_index] = event.tick
    end
    map_actions.queue(player, event.cursor_position, event.tick)
  end
end)

-- The shortcut bar entry and its hotkey open and close the window.
local function toggle_window(player_index)
  local player = game.get_player(player_index)
  if player and player.valid then
    gui.click(player, { name = "lb-toggle", tags = {}, valid = true })
  end
end

script.on_event(defines.events.on_lua_shortcut, function(event)
  if event.prototype_name == "lb-window" then
    toggle_window(event.player_index)
  end
end)

-- The key that opens an object's window opens the window of the supply or the infinity pipe under the cursor.
script.on_event("lb-open-object", function(event)
  local player = game.get_player(event.player_index)
  local selected = player and player.selected
  local in_lab = player and player.valid and lab.open_for(player) and player.surface.name == lab.surface_name()
  -- (with something in the hand the click builds: a belt laid over the end of a belt opened what arrives there)
  local holding = player and player.valid and ((player.cursor_stack and player.cursor_stack.valid_for_read) or player.cursor_ghost ~= nil)
  if holding then
    return
  end
  if selected and selected.valid and (supply.is_supply(selected.name) or supply.is_pipe(selected.name)
      or (in_lab and selected.type == "offshore-pump")
      -- (in the editing area, the last belt of a belt that ends: what arrives there, item by quality)
      or (in_lab and (selected.type == "transport-belt" or selected.type == "underground-belt") and lab.belt_end_at(player, selected.position))) then
    -- Opened on the next tick: the game's own handling of the same key would close it again at once.
    storage.lb.object_request = storage.lb.object_request or {}
    storage.lb.object_request[event.player_index] = { entity = selected, tick = event.tick }
  end
end)

script.on_event("lb-quick-mine", function(event)
  local player = game.get_player(event.player_index)
  if not (player and player.valid and lab.open_for(player) and player.surface.name == lab.surface_name()) then
    return
  end
  local opened = player.opened
  if opened ~= nil and not (opened.object_name == "LuaGuiElement" and opened.name == "lb-banner") then
    return
  end
  lab.quick_mine(player)
  -- Held down and dragged over more buildings: each one under the cursor goes while the button stays down.
  storage.lb.quick_mining = storage.lb.quick_mining or {}
  storage.lb.quick_mining[event.player_index] = event.tick
end)

-- Dragged with the button held: the game stops "mining" for a moment after each building that went, so the button counts
-- as held for a few ticks after the last tick it was seen down, and a building the cursor reaches goes at once.
local HELD_GRACE = 6
local function still_held(player_index, tick)
  local mining = storage.lb.quick_mining
  local seen = mining and mining[player_index]
  local player = game.get_player(player_index)
  if not (seen and player and player.valid and lab.open_for(player) and player.surface.name == lab.surface_name()) then
    return false
  end
  local state = player.mining_state
  if state and state.mining then
    mining[player_index] = tick
    return true
  end
  return tick - seen <= HELD_GRACE
end

script.on_event(defines.events.on_selected_entity_changed, function(event)
  -- (pointing at the name of a placement shows its full name: see runtime/placements/map.lua)
  local pointing = game.get_player(event.player_index)
  if pointing and pointing.valid and storage.lb and not game_window_open(pointing) then
    map.hover(pointing)
  end
  -- (pointing at a machine in the editing area that is held back says why, in words: see lab.flow_hover)
  if pointing and pointing.valid and storage.lb then
    lab.flow_hover(pointing)
  end
  local mining = storage.lb and storage.lb.quick_mining
  if mining and mining[event.player_index] and still_held(event.player_index, event.tick) then
    lab.quick_mine(game.get_player(event.player_index))
  end
end)

-- A click with a mining drill or a shoreline pump in the hand: built here, since the game refuses to build one without
-- ore or water under it and sends no build at all.
script.on_event("lb-quick-build", function(event)
  local player = game.get_player(event.player_index)
  if not (player and player.valid and lab.open_for(player) and player.surface.name == lab.surface_name()) then
    return
  end
  local opened = player.opened
  if opened ~= nil and not (opened.object_name == "LuaGuiElement" and opened.name == "lb-banner") then
    return
  end
  -- (a blueprint the game refuses here, for what the editing area has not got: open space for an asteroid collector, a platform for its hub)
  if lab.force_paste(player, event.cursor_position, event.cursor_direction or 0) then
    return
  end
  if not lab.holds_ground_part(player) then
    return
  end
  local made = lab.pre_build({ player_index = event.player_index, position = event.cursor_position,
    direction = event.cursor_direction or 0, tick = event.tick })
  for _, entity in ipairs(made) do
    adopt.note({ player_index = event.player_index, entity = entity, tick = event.tick })
    mark_changed(entity)
  end
end)

-- R over an infinity pipe turns it: the pipe joins front and back only, so it is north to south or east to west.
script.on_event("lb-rotate-pipe", function(event)
  local player = game.get_player(event.player_index)
  local selected = player and player.valid and player.selected
  -- (the underground one faces its blueprint's pipe below ground: it is not turned)
  if not (selected and selected.valid and (selected.name == supply.PIPE or selected.name == supply.PIPE_H)) then
    return
  end
  if player.cursor_stack and player.cursor_stack.valid_for_read or player.cursor_ghost or player.cursor_record then
    return
  end
  supply.turn_pipe(selected)
end)

-- The hotkeys of the top bar's buttons, each as a click on its button (only at the editing area).
for hotkey, button in pairs({ wire = "lb-wire", research = "lb-research-open", status = "lb-efficiency", report = "lb-dashboard-open", clear = "lb-clear-items" }) do
  script.on_event("lb-hotkey-" .. hotkey, function(event)
    local player = game.get_player(event.player_index)
    if player and player.valid and lab.player_in_area(player) then
      gui.click(player, { name = button, tags = {}, valid = true })
    end
  end)
end

-- Looking at the map or another surface while a design is open: its windows give way to a button that returns to it.
-- (one handler for the event: a second one registered further down replaced this one, and the windows did not give way)
script.on_event(defines.events.on_player_controller_changed, function(event)
  local player = game.get_player(event.player_index)
  -- Leaving the camera view by any means (the Escape or map keys included) removes its window.
  if player and player.valid and player.controller_type ~= defines.controllers.remote then
    local frame = player.gui.screen["lb-return"]
    if frame then
      frame.destroy()
    end
  end
  if player and player.valid then
    gui.sync_away(player)
    -- (E in the editing area is the picker's alone: see lab.sync_key_permissions)
    lab.sync_key_permissions(player)
  end
end)
-- A chunk made in the editing area's surface: the hidden ground map generation lays there goes again (see runtime/lab/ground.lua).
script.on_event(defines.events.on_chunk_generated, function(event)
  if event.surface.name == lab.surface_name() then
    lab.floor_ore_chunk(event.position)
  end
end)

script.on_event(defines.events.on_player_changed_surface, function(event)
  local player = game.get_player(event.player_index)
  if player and player.valid then
    gui.sync_away(player)
    -- (the panel beside a requester chest's window, ready in the editing area: see infinity.sync_requester)
    infinity.sync_requester(player)
    -- (E in the editing area is the picker's alone: see lab.sync_key_permissions)
    lab.sync_key_permissions(player)
    -- (a shoreline pump in the hand: the copy without the marks in the editing area, the real one elsewhere, see lab.pump_hand)
    lab.pump_hand(player)
    -- (and the hidden ground a drill needs, laid while one is held there: see runtime/lab/ground.lua)
    lab.floor_ore_hand(player)
  end
end)

-- The mouse buttons of a browser go back and forward along the designs.
for control_name, delta_name in pairs({ ["lb-nav-back"] = "lb-nav-back", ["lb-nav-forward"] = "lb-nav-forward" }) do
  script.on_event(control_name, function(event)
    local player = game.get_player(event.player_index)
    if player and player.valid and lab.open_for(player) then
      local ok, err = pcall(gui.click, player, { name = delta_name, tags = {}, valid = true })
      if not ok then
        log("living-blueprints: navigation failed: " .. tostring(err))
      end
    end
  end)
end

script.on_event("lb-focus-search", function(event)
  local player = game.get_player(event.player_index)
  if player then
    gui.focus_search(player)
  end
end)

script.on_event("lb-toggle-window", function(event)
  toggle_window(event.player_index)
end)

-- Shift and a direction move the grid of the held blueprint: the game moves it after this event, so the design takes the new position in the
-- next tick (see library.take_grid_position).
for _, name in ipairs({ "lb-grid-up", "lb-grid-down", "lb-grid-left", "lb-grid-right" }) do
  script.on_event(name, function(event)
    if storage.lb then
      storage.lb.grid_moved = storage.lb.grid_moved or {}
      storage.lb.grid_moved[event.player_index] = true
    end
  end)
end

script.on_event(defines.events.on_player_configured_blueprint, function(event)
  local player = game.get_player(event.player_index)
  if player and player.valid and library.take_native_settings(player) then
    map.refresh()
  end
end)

script.on_event(defines.events.on_gui_text_changed, function(event)
  note_active(event.player_index)
  local player = game.get_player(event.player_index)
  if player and event.element and event.element.valid and not infinity.changed(player, event.element)
      and not gui.params_text(player, event.element) then
    gui.meta_text_changed(player, event.element)
  end
end)

script.on_event(defines.events.on_gui_value_changed, function(event)
  note_active(event.player_index)
  local player = game.get_player(event.player_index)
  if player and event.element and event.element.valid then
    if event.element.name:sub(1, 12) == "lb-research-" then
      gui.research_changed(player, event.element)
    elseif event.element.name == "lb-supply-LSs" or event.element.name == "lb-supply-LRs" or event.element.name == "lb-supply-LFs" then
      gui.supply_slider(player, event.element)
    else
      gui.params_slider(player, event.element)
    end
  end
end)

script.on_event(defines.events.on_gui_switch_state_changed, function(event)
  note_active(event.player_index)
  local player = game.get_player(event.player_index)
  if not (player and event.element and event.element.valid) then
    return
  end
  if not infinity.changed(player, event.element) and event.element.name:sub(1, 9) == "lb-merge-" then
    gui.click(player, event.element)
  elseif event.element.name == "lb-supply-both" or event.element.name == "lb-belt-end-view" then
    gui.object_changed(player, event.element)
  end
end)

-- In the editing area, marking something for deconstruction (Alt+D, or the planner) removes it at once:
-- there is nobody to carry the order out, and nothing is mined into the inventory.
script.on_event(defines.events.on_marked_for_deconstruction, function(event)
  local entity = event.entity
  if entity and entity.valid and entity.surface.name == lab.surface_name() then
    -- A part of a design inside that goes this way is remembered, so Ctrl+Z gives the design back (see lab.undo_removed_links). Only for the
    -- player who marked it: the removal is in that player's undo queue, not in the others' of the same edit. Marked by no player (a script, another
    -- mod), it is nobody's to take back with Ctrl+Z, so it is not remembered.
    local player = event.player_index and game.get_player(event.player_index)
    local open = player and lab.open_for(player) and storage.lb.lab.open[player.index]
    local owned = open and entity.unit_number and open.child_units and open.child_units[entity.unit_number]
    if owned then
      lab.note_removed_link(player, owned.key)
    end
    -- (a rail with a train on it cannot go yet: the rails of a selection are often marked before the train on them is taken away. It is tried
    -- again on the next ticks, see lab_removals below; it stood there marked for good.)
    if not entity.destroy() and entity.valid then
      storage.lb.lab_removals = storage.lb.lab_removals or {}
      table.insert(storage.lb.lab_removals, { entity = entity, until_tick = game.tick + 120 })
    end
  end
end)

-- What the editing area could not take away at once (see on_marked_for_deconstruction): tried again a tick later, for two seconds.
local function lab_removals()
  local list = storage.lb.lab_removals
  if not (list and #list > 0) then
    return
  end
  local left = {}
  for _, entry in ipairs(list) do
    local entity = entry.entity
    if entity and entity.valid and entity.to_be_deconstructed() and not entity.destroy() and entity.valid and game.tick < entry.until_tick then
      left[#left + 1] = entry
    end
  end
  storage.lb.lab_removals = #left > 0 and left or nil
end

-- Ctrl+Z (the game's own undo control, which this input only listens to): in the editing area it also gives back a design inside that
-- was just removed, and with it the link and what it was given.
script.on_event("lb-undo", function(event)
  local player = game.get_player(event.player_index)
  -- (only in the editor itself: from the remote view, looking at another surface, Ctrl+Z is the game's own there)
  if player and lab.open_for(player) and lab.player_in_area(player) and lab.undo_removed_links(player) > 0 then
    gui.build_banner(player)
  end
end)

-- In the editing area, an upgrade (the upgrade planner) is carried out at once, in place: nobody is there to do it.
script.on_event(defines.events.on_marked_for_upgrade, function(event)
  local entity, target = event.entity, event.target
  if not (entity and entity.valid and target and entity.surface.name == lab.surface_name()) then
    return
  end
  local surface, position, force = entity.surface, entity.position, entity.force
  local direction = event.direction or entity.direction
  local ghost = entity.type == "entity-ghost"
  -- (the quality it is to have: a building of better quality put over one, from a ghost in the hand, is an upgrade to that quality and the same
  -- building; it was built again at its old one, and nothing changed)
  local quality = event.quality
  if not quality then
    local _, wanted = entity.get_upgrade_target()
    quality = wanted or entity.quality
  end
  -- (what it is set to, put back after: a machine's recipe, a filter, a request)
  local before
  if not ghost then
    local box = entity.bounding_box
    for _, entry in ipairs(world.capture(surface, force, { { box.left_top.x + 0.01, box.left_top.y + 0.01 },
        { box.right_bottom.x - 0.01, box.right_bottom.y - 0.01 } }, true)) do
      if entry.world == entity then
        before = entry.state
      end
    end
  end
  local made
  -- (the bound parts that stand now: the one this upgrade replaces gives its bindings to the new building, see lab.carry_bindings)
  if not ghost then
    lab.note_bound_standing()
  end
  upgrading_in_lab = not ghost
  local ok = pcall(function()
    if ghost then
      entity.destroy()
      surface.create_entity({ name = "entity-ghost", ghost_name = target.name, position = position, direction = direction,
        force = force, quality = quality, raise_built = true })
    else
      made = surface.create_entity({ name = target.name, position = position, direction = direction, force = force,
        quality = quality, fast_replace = true, spill = false, raise_built = true })
    end
  end)
  if ok and made and made.valid and before and before.settings and target.name == before.name then
    before.position = made.position
    before.quality = made.quality.name
    world.apply_settings(surface, force, nil, nil, before)
  end
  upgrading_in_lab = false
  if ok and made and made.valid then
    carry_bindings(made)
  end
  if not ok and entity.valid then
    entity.cancel_upgrade(force)
  end
end)

script.on_event(defines.events.on_gui_elem_changed, function(event)
  note_active(event.player_index)
  local player = game.get_player(event.player_index)
  if player and event.element and event.element.valid and not infinity.changed(player, event.element) then
    local name = event.element.name
    if name == "lb-pipe-fluid" or name == "lb-pump-fluid" or name == "lb-drill-resource"
        or name:sub(1, 10) == "lb-supply-" then
      gui.object_changed(player, event.element)
    elseif gui.params_elem(player, event.element) then
      -- (a parameter's value)
    else
      gui.meta_icon_changed(player, event.element)
    end
  end
end)

script.on_event(defines.events.on_gui_confirmed, function(event)
  note_active(event.player_index)
  local player = game.get_player(event.player_index)
  if player and event.element and event.element.valid then
    gui.confirmed(player, event.element)
  end
end)

-- Putting the binding tool away brings the parameters window back.
script.on_event(defines.events.on_player_cursor_stack_changed, function(event)
  local player = game.get_player(event.player_index)
  if player then
    gui.check_binding_ended(player)
    gui.grid_hand_changed(player)
    lab.release_tool(player)
    lab.pump_hand(player)
    lab.floor_ore_hand(player)
  end
end)

script.on_event(defines.events.on_player_selected_area, function(event)
  if event.item == lab.BIND_TOOL then
    local player = game.get_player(event.player_index)
    if player then
      tool.bind(player, event.area, false)
    end
    return
  end
  if event.item ~= tool.ITEM then
    return
  end
  local player = game.get_player(event.player_index)
  if player then
    tool.select(player, event.area)
  end
end)

for _, selected in ipairs({ defines.events.on_player_alt_selected_area,
    defines.events.on_player_reverse_selected_area }) do
  script.on_event(selected, function(event)
    if event.item == lab.BIND_TOOL then
      local player = game.get_player(event.player_index)
      if player then
        tool.bind(player, event.area, true)
      end
      return
    end
    if event.item ~= tool.ITEM then
      return
    end
    local player = game.get_player(event.player_index)
    if player then
      tool.alt_select(player, event.area)
    end
  end)
end

-- A player who leaves mid-edit: their editing session ends, so the design is not left locked.
-- Before the player leaves, so their character and items are still there to be returned.
script.on_event(defines.events.on_pre_player_left_game, function(event)
  -- (tools/tests/mp_test.py keeps the editing area of a player whose game is loaded, which is what a joining player's game is like for the editor)
  if storage.lb and storage.lb.keep_editor_sessions then
    return
  end
  local leaving = game.get_player(event.player_index)
  -- (the edit the player is in, before a save of theirs that is finished takes them out of it)
  local edited = leaving and lab.open_for(leaving)
  lab.open_abort(event.player_index)
  local finished_save = lab.commit_abort(event.player_index)
  wire.abort(event.player_index)
  -- (the designs that waited for the edit the player was in are not picked up when they come back)
  if storage.lb.edit_stack then
    storage.lb.edit_stack[event.player_index] = nil
  end
  lab.abandon(event.player_index)
  if finished_save then
    -- (the save of the player who left was finished: the others' working copy is the saved design)
    map.refresh()
    gui.refresh_open()
    gui.rebuild_banners(finished_save.stayed)
    gui.edit_ended_for(finished_save.dropped, leaving and leaving.name or "?")
  end
  -- (the others in that edit no longer see the name)
  if edited then
    gui.refresh_editors(edited)
  end
end)

-- Escape closes the mod's windows, as it does for vanilla windows.
local CLOSABLE = { ["lb-frame"] = true, ["lb-panel"] = true,
  ["lb-confirm"] = true, ["lb-merge"] = true, ["lb-merge-part"] = true, ["lb-supply-window"] = true, ["lb-pipe-window"] = true, ["lb-belt-end-window"] = true,
  ["lb-picker"] = true, ["lb-repeat"] = true, ["lb-exchange-window"] = true, ["lb-tree-window"] = true,
  ["lb-folder-edit"] = true, ["lb-params"] = true, ["lb-pp"] = true, ["lb-research"] = true, ["lb-dashboard"] = true,
  ["lb-adopt-explain"] = true, ["lb-help"] = true, ["lb-area-export"] = true, ["lb-folder-window"] = true, ["lb-dpick"] = true,
  ["lb-copies"] = true }
-- Which game control was pressed this tick (see gui.key_pressed in gui/picker.lua): E in the editing area is the item picker's.
for key in pairs({ library = true, inventory = true, escape = true }) do
  script.on_event("lb-key-" .. key, function(event)
    gui.key_pressed(key, event)
  end)
end
-- (the picker's own key: in the editing area the game's inventory key is not raised, see data.lua)
script.on_event("lb-picker-key", function(event)
  local player = game.get_player(event.player_index)
  if player and player.valid and lab.player_in_area(player) then
    gui.key_pressed("inventory", event, true)
  end
end)

-- A quick bar button pressed in the editing area: the game takes the item from the inventory, which is empty here,
-- so the item of the slot is put in the hand as a ghost (placed, it is built at once like everything made here).
for number = 1, 10 do
  for _, suffix in ipairs({ "", "-secondary" }) do
    script.on_event("lb-bar-" .. number .. suffix, function(event)
      local player = game.get_player(event.player_index)
      if player and lab.player_in_area(player) then
        storage.lb.bar_request = storage.lb.bar_request or {}
        storage.lb.bar_request[event.player_index] = { tick = event.tick, slot = number }
      end
    end)
  end
end

local function opened_by_other_window(player_index, tick)
  local last = storage.lb.last_key and storage.lb.last_key[player_index]
  if last ~= nil and math.abs(tick - last.tick) <= 1 then
    return last.key
  end
  return nil
end

-- Decides what closed the editing panel: Escape discards, another window just takes over for a while.
script.on_event(defines.events.on_tick, function(event)
  -- Every tick: a belt moves its items on in a tick or two, and a supply served less often leaves gaps on the fastest ones.
  -- (each piece guarded on its own: one that fails, every tick, does not stop the ones after it, see perf.step)
  if storage.lb then
    perf.step("supply.tick", supply.tick, event.tick)
  end
  -- (Factorissimo: what was inside a factory building of a design, put inside once the building has its floor, see compat.factory_built)
  if storage.lb and storage.lb.factory_fills then
    perf.step("compat.tick", compat.tick)
  end
  if storage.lb and storage.lb.grid_moved then
    local moved = storage.lb.grid_moved
    storage.lb.grid_moved = nil
    for index in pairs(moved) do
      local player = game.get_player(index)
      if player and player.valid then
        perf.step("library.take_grid_position", library.take_grid_position, player)
      end
    end
  end
  if storage.lb then
    perf.step("lab.flow_step", lab.flow_step)
    local ended = perf.step("lab.open_tick", lab.open_tick)
    for _, result in ipairs(ended or {}) do
      perf.step("gui.opened", gui.opened, result.player, result.ok, result.reason)
    end
    for _, result in ipairs(perf.step("lab.commit_tick", lab.commit_tick) or {}) do
      perf.step("gui.committed", gui.committed, result.player, result.summary, result.reason)
    end
    for _, result in ipairs(perf.step("wire.tick", wire.tick) or {}) do
      perf.step("gui.wired", gui.wired, result.player, result.report)
    end
    perf.step("lab.background_research", lab.background_research)
    -- (the searches for copies of a blueprint in the world, see gui/copies.lua)
    if storage.lb.copy_search and next(storage.lb.copy_search) then
      perf.step("gui.copies_tick", gui.copies_tick)
    end
    if storage.lb.lab_removals then
      perf.step("lab removals", lab_removals)
    end
    -- (who may open the character's window, checked now and then as well: an edit opened or ended without a change of surface or controller)
    if event.tick % 30 == 0 then
      for _, player in pairs(game.connected_players) do
        perf.step("lab.sync_key_permissions", lab.sync_key_permissions, player)
      end
    end
    -- (the figures of placements with values of their own, a little a tick, see runtime/flow/variants.lua)
    perf.step("variants.tick", variants.tick, event.tick)
  end
  local mining = storage.lb and storage.lb.quick_mining
  if mining and next(mining) then
    for player_index in pairs(mining) do
      if still_held(player_index, event.tick) then
        lab.quick_mine(game.get_player(player_index))
      else
        mining[player_index] = nil
      end
    end
  end
  local bar = storage.lb and storage.lb.bar_request
  if bar and next(bar) then
    for player_index, request in pairs(bar) do
      if event.tick > request.tick then
        bar[player_index] = nil
        local player = game.get_player(player_index)
        if player and player.valid and lab.open_for(player) then
          gui.hotbar_pressed(player, request.slot)
        end
      end
    end
  end
  -- (E pressed in the editing area last tick: see gui.serve_pick_requests)
  gui.serve_pick_requests(event.tick)
  local pending = storage.lb and storage.lb.pending_escape
  if not (pending and next(pending)) then
    return
  end
  for player_index, tick in pairs(pending) do
    if event.tick > tick then
      pending[player_index] = nil
      local player = game.get_player(player_index)
      if player and player.valid and lab.open_for(player) then
        local other = opened_by_other_window(player_index, tick)
        if other == "inventory" then
          -- E: handled by the picker request (see above).
        elseif not other and player.opened == nil then
          -- Only the Escape key itself leaves the editing area; a window of the game that was opened over the panel and
          -- closed again just hands the panel back.
          local pressed = storage.lb.escape_key and storage.lb.escape_key[player_index]
          if pressed and math.abs(pressed - tick) <= 2 then
            gui.click(player, { name = "lb-discard", tags = {}, valid = true })
          end
          if player.gui.screen["lb-banner"] and player.opened == nil then
            player.opened = player.gui.screen["lb-banner"]
          end
        end
      end
    end
  end
end)

script.on_event(defines.events.on_gui_closed, function(event)
  local element = event.element
  -- (a building's window closed: its recipe, filters or conditions may have changed there; its placement is checked soon, as after a build)
  if event.entity and event.entity.valid and event.gui_type == defines.gui_type.entity then
    mark_changed(event.entity)
    lab_part_changed(event.entity)
  end
  if event.gui_type == defines.gui_type.item then
    local closing = game.get_player(event.player_index)
    if closing then
      gui.close_design_panel(closing)
    end
  end
  if event.entity and event.entity.valid and infinity.is_chest(event.entity.name) then
    infinity.close(game.get_player(event.player_index))
  end
  local top = storage.lb.top and storage.lb.top[event.player_index]
  local lab_player = game.get_player(event.player_index)
  -- A game window (library, inventory) the player opened over the editing panel has closed: the panel
  -- takes Escape again.
  -- (not when a game window is still open: closing the page of a blueprint book inside the blueprint library leaves the library open, and taking
  -- Escape back then would close it, where the game itself goes back to the library's list)
  if lab_player and not (element and element.valid) and lab.open_for(lab_player) and lab_player.opened == nil
      and lab_player.opened_gui_type == nil
      and storage.lb.switching ~= event.player_index and lab_player.gui.screen["lb-banner"] then
    lab_player.opened = lab_player.gui.screen["lb-banner"]
    return
  end
  -- Escape in a window with an open search ends the search; the window stays.
  if element and element.valid and lab_player and storage.lb.switching ~= event.player_index
      and (element.name == "lb-frame" or element.name == "lb-picker") and gui.escape_search(lab_player, element) then
    return
  end
  if element and element.valid and element.name == "lb-picker" then
    storage.lb.picker_closed = storage.lb.picker_closed or {}
    storage.lb.picker_closed[event.player_index] = event.tick
    -- Hidden, not destroyed: it opens again at once (see gui.open_picker).
    element.visible = false
    if lab_player and lab.open_for(lab_player) and lab_player.gui.screen["lb-banner"] then
      lab_player.opened = lab_player.gui.screen["lb-banner"]
    end
    return
  end
  if element and element.valid and element.name == "lb-banner" then
    -- Closed by Escape, or because the game opened another window over it (the library, the inventory, a
    -- machine's own window). Which one is only known a moment later, so it is decided on the next tick.
    local player = game.get_player(event.player_index)
    if player and storage.lb.switching ~= event.player_index and lab.open_for(player) then
      storage.lb.pending_escape = storage.lb.pending_escape or {}
      storage.lb.pending_escape[event.player_index] = event.tick
    end
    return
  end
  if element and element.valid and CLOSABLE[element.name] and top == element.name then
    if element.name == "lb-merge" and storage.lb.merge then
      storage.lb.merge[event.player_index] = nil
    end
    if element.name == "lb-merge-part" then
      gui.merge_part_close(game.get_player(event.player_index))
    end
    if element.name == "lb-copies" then
      gui.copies_close(game.get_player(event.player_index))
    end
    if element.name == "lb-params" and lab_player then
      gui.params_window_closed(lab_player)
    end
    -- (the visual merge's own close has taken its window away already)
    if element.valid then
      element.destroy()
    end
    storage.lb.top[event.player_index] = nil
    -- Escape goes back to the window this one was opened over, but only when nothing else has
    -- taken focus: a chest or another GUI the player just opened keeps it.
    local player = game.get_player(event.player_index)
    if player and player.opened == nil then
      gui.restore_under(player)
    end
  end
end)

-- Remembers where the player dragged the main window, so a rebuild keeps it there.
script.on_event(defines.events.on_gui_location_changed, function(event)
  if event.element and event.element.valid and event.element.name == "lb-frame" then
    storage.lb.placed = storage.lb.placed or {}
    local was = storage.lb.placed[event.player_index]
    local now = event.element.location
    storage.lb.placed[event.player_index] = now
    -- (the window is being dragged: it is not built again under the hand, see gui.refresh_open. Not when it was only put back where it was, as a
    -- rebuild does, nor when the game centred a window just opened: that held the refresh after it back as well)
    local centring = storage.lb.centring and storage.lb.centring[event.player_index]
    if centring then
      storage.lb.centring[event.player_index] = nil
    end
    if not centring and not (was and now and was.x == now.x and was.y == now.y) then
      storage.lb.dragged = storage.lb.dragged or {}
      storage.lb.dragged[event.player_index] = event.tick
    end
  end
end)

script.on_event(defines.events.on_gui_selection_state_changed, function(event)
  note_active(event.player_index)
  local player = game.get_player(event.player_index)
  if player and event.element and event.element.valid and event.element.name:sub(1, 10) == "lb-supply-" then
    gui.object_changed(player, event.element)
  elseif player and event.element and event.element.valid and gui.params_selected(player, event.element) then
    -- (a choice about a parameter)
  elseif player and event.element and event.element.valid and event.element.name == "lb-meta-surface" then
    gui.meta_surface_selected(player, event.element)
  elseif player and event.element and event.element.valid and event.element.name == "lb-prod-surface" then
    -- (the production of one surface, or of all)
    local index = (event.element.tags.surfaces or {})[event.element.selected_index]
    storage.lb.prod_surface = storage.lb.prod_surface or {}
    storage.lb.prod_surface[event.player_index] = index or nil
    gui.rebuild_tab(player, 3)
  elseif player and event.element and event.element.valid and event.element.name == "lb-design-sort" then
    storage.lb.design_view = storage.lb.design_view or {}
    storage.lb.design_view[event.player_index] = storage.lb.design_view[event.player_index] or {}
    storage.lb.design_view[event.player_index].sort = ({ "name", "placed", "size" })[event.element.selected_index]
    gui.rebuild_tab(player, 1)
  end
end)

script.on_event(defines.events.on_gui_selected_tab_changed, function(event)
  if event.element and event.element.valid and event.element.name == "lb-dash-tabs" then
    storage.lb.dash_tab = storage.lb.dash_tab or {}
    storage.lb.dash_tab[event.player_index] = event.element.selected_tab_index
  end
  if event.element and event.element.valid and event.element.name == "lb-tabs" then
    storage.lb.tabs = storage.lb.tabs or {}
    storage.lb.tabs[event.player_index] = event.element.selected_tab_index
    -- (a tab is built when it is first chosen)
    gui.fill_selected_tab(game.get_player(event.player_index))
  end
end)

script.on_event(defines.events.on_gui_checked_state_changed, function(event)
  note_active(event.player_index)
  local element = event.element
  if not (element and element.valid) then
    return
  end
  if element.name == "lb-overlay" then
    gui.set_overlay(game.get_player(event.player_index), element.state)
  elseif infinity.requester_checked(game.get_player(event.player_index), element) then
    -- (a requester chest kept filled in the editing area, or not)
  elseif gui.production_checked(game.get_player(event.player_index), element) then
    -- (the production tab's)
  elseif gui.copies_checked(game.get_player(event.player_index), element) then
    -- (the list of copies of a blueprint found in the world)
  elseif gui.params_checked(game.get_player(event.player_index), element) then
    -- (a parameter's value or setting)
  elseif element.name:sub(1, 8) == "lb-meta-" then
    gui.meta_state_changed(game.get_player(event.player_index), element)
  end
end)

-- A window opened over the editing panel (a machine's or a chest's own window, say) closes the panel as
-- far as the game is concerned. It is noted here, so that is not taken for Escape.
script.on_event(defines.events.on_gui_opened, function(event)
  local player = game.get_player(event.player_index)
  -- The window of a building that the very click on one of the mod's buttons opens: not wanted, closed before it is ever drawn.
  local claimed = storage.lb.claimed_click and storage.lb.claimed_click[event.player_index]
  if player and claimed == event.tick and event.entity then
    player.opened = nil
    return
  end
  if player and event.entity and event.entity.valid and infinity.is_chest(event.entity.name) then
    infinity.open(player, event.entity)
  end
  if player and event.entity and event.entity.valid and event.entity.type == "logistic-container" then
    infinity.open_requester(player, event.entity)
  end
  -- The game's blueprint window on a design's blueprint gets the design's panel beside it.
  if player and event.gui_type == defines.gui_type.item and event.item then
    gui.open_design_panel(player, event.item)
  end
  -- A part's own window in the editing area gets a panel beside it: its settings and the parameters that set them (any other closes it).
  if player and event.gui_type == defines.gui_type.entity then
    gui.open_part_params(player, event.entity)
  end
  -- A mining drill's own window gets a panel beside it for the resource under the drill.
  if player and event.entity and event.entity.valid and event.entity.type == "mining-drill" and lab.open_for(player)
      and event.entity.surface.name == lab.surface_name() then
    gui.open_drill_panel(player, event.entity)
  end
  if player and lab.open_for(player) then
    storage.lb.last_key = storage.lb.last_key or {}
    if event.gui_type == defines.gui_type.controller then
      -- (the character's window, opened by E in the editing area: the picker takes its place, see gui.picker_over_character)
      gui.picker_over_character(player, event)
    elseif not (event.element and event.element.valid and event.element.name:sub(1, 3) == "lb-") then
      storage.lb.last_key[event.player_index] = { key = "window", tick = event.tick }
    end
  end
end)

script.on_event(defines.events.on_pre_build, function(event)
  adopt.begin(event)
  -- (a blueprint with a platform's hub, pasted into the editing area of a design for a platform: the game makes no plan of the hub off a
  -- platform, so the stand-in is put at the design's corner, where the hub of the blueprint goes)
  local builder = game.get_player(event.player_index)
  if builder and builder.surface.name == lab.surface_name() then
    pcall(lab.paste_hub, builder, builder.cursor_stack)
    -- (a fast-replace or a blueprint pasted over bound parts: see lab.carry_bindings)
    lab.note_bound_standing()
  end
  -- Buildings made directly (drills and pumps need ore or water) raise no build event; they join the group.
  for _, entity in ipairs(lab.pre_build(event)) do
    adopt.note({ player_index = event.player_index, entity = entity, tick = event.tick })
  end
end)

-- In the editing area of a design for a space platform: a part that could not stand there on a platform is not built (an asteroid collector with
-- something in the open space in front of it, or something put there), and the stand-in for the hub goes to the design's corner, where the real
-- hub is on a platform (the game puts it at 0, 0: its grid is 256 tiles, which a mod's building cannot have). True when the build was dealt with.
local function platform_placed(event)
  local entity = event.entity
  if not (entity and entity.valid and entity.surface.name == lab.surface_name()) then
    return false
  end
  local player = event.player_index and game.get_player(event.player_index)
  local name = entity.type == "entity-ghost" and entity.ghost_name or entity.name
  local function refuse(text)
    if entity.type ~= "entity-ghost" and event.player_index then
      pcall(lab.refill, event.player_index, entity)
    end
    entity.destroy()
    if player then
      player.create_local_flying_text({ text = text, create_at_cursor = true })
      player.play_sound({ path = "utility/cannot_build" })
    end
    return true
  end
  if name == "lb-platform-hub" then
    local spot, taken = lab.platform_hub_spot(event.player_index, entity)
    if taken then
      return refuse({ "lb.platform-hub-taken" })
    end
    if spot then
      local force, surface = entity.force, entity.surface
      entity.destroy()
      local moved = surface.create_entity({ name = "lb-platform-hub", position = spot, force = force, raise_built = true })
      if player and moved then
        player.create_local_flying_text({ text = { "lb.platform-hub-moved" }, position = spot })
      end
      return true
    end
    return false
  end
  local clash = lab.platform_refusal(event.player_index, entity)
  if clash then
    return refuse({ "lb.platform-refused", { "entity-name." .. name }, { "entity-name." .. clash } })
  end
  return false
end

script.on_event(defines.events.on_built_entity, function(event)
  -- A design is open and the player builds somewhere else than its editing area (the editing area's picker gives any item as a ghost): that is
  -- not allowed, the ghost is taken away again.
  local builder_away = game.get_player(event.player_index)
  if builder_away and builder_away.valid and event.entity and event.entity.valid and event.entity.surface.name ~= lab.surface_name()
      and lab.open_for(builder_away) and (event.entity.type == "entity-ghost" or event.entity.type == "tile-ghost") then
    event.entity.destroy()
    return
  end
  -- (built where a ghost copy of the snapping grid stood: the game revives the ghost, which keeps its force. It is the design's part, of the builder's
  -- force; a ghost the player put over one is the builder's too.)
  if builder_away and builder_away.valid and event.entity and event.entity.valid and event.entity.force.name == "lb-preview" then
    pcall(function()
      event.entity.force = builder_away.force
      event.entity.destructible = true
      event.entity.minable = true
    end)
  end
  if platform_placed(event) then
    return
  end
  -- (the game's infinity pipe, built in the editing area from its item: the mod's own, which joins front and back only, takes its place)
  if event.entity and event.entity.valid and event.entity.surface.name == lab.surface_name() then
    event.entity = supply.own_pipe(event.entity) or event.entity
  end
  supply.register(event.entity)
  -- (a supply or infinity part pasted from a blueprint is set as the one copied was)
  local pasted = event.tags or (event.entity and event.entity.valid and event.entity.type ~= "entity-ghost" and tags_of(event.entity))
  if pasted and pasted.lb_supply then
    supply.apply_settings(event.entity, pasted.lb_supply)
  end
  track(event.entity, tags_of(event.entity, event.tags), event.tick, event.player_index, event.stack)
  compat.factory_built(event.entity, event.tags)
  adopt.note(event)
  mark_changed(event.entity)
  -- Editing has unlimited items: what a build used is given back.
  if event.entity and event.entity.valid and event.entity.surface.name == lab.surface_name() then
    lab.note_built(builder_away)
    lab.apply_pasted(event.entity, event.tick, event.player_index)
    local built = event.entity
    local pasted_tags = tags_of(event.entity, event.tags)
    -- (A build is what the game's undo takes back next, not a design inside that was removed before it.)
    local builder = game.get_player(event.player_index)
    if builder and not (pasted_tags and pasted_tags.lb_link) then
      lab.forget_removed_links(builder)
    end
    lab.note_paste_ghost(event.entity, event.tick, event.player_index)
    if event.entity.type == "entity-ghost" or event.entity.type == "tile-ghost" then
      -- Made real at once; what the pasted blueprint said about the part is applied to the building.
      built = lab.realise(event.player_index, event.entity)
      if built and built.valid and built.name == "infinity-pipe" then
        built = supply.own_pipe(built) or built
        supply.register(built)
      end
      lab.apply_pasted(built, event.tick, event.player_index)
      lab.grow_for_built(built)
    else
      lab.grow_for_built(event.entity)
      lab.refill(event.player_index, event.entity)
    end
    -- (A power source is put in by "Wire up", not when a pole is built.)
    -- A part cut or copied from a design inside is that design again (see lab.adopt_pasted_child).
    local pasting = pasted_tags and pasted_tags.lb_link and game.get_player(event.player_index)
    if pasting then
      lab.adopt_pasted_child(pasting, built, pasted_tags, event.tick)
    end
    -- (put over a part bound to parameters, as a fast-replace does: its bindings go over to the new building)
    carry_bindings(built)
  end
end)

-- Copying or cutting parts of a design inside in the editing area: the blueprint remembers what they belonged to.
script.on_event(defines.events.on_player_setup_blueprint, function(event)
  local player = game.get_player(event.player_index)
  if player and lab.open_for(player) and player.surface.name == lab.surface_name() then
    local stack = event.stack
    if not (stack and stack.valid_for_read) then
      stack = player.cursor_stack
    end
    lab.tag_copied_children(player, stack, event.mapping)
    -- (and what each supply, infinity pipe, pump and drill is set to)
    supply.tag_blueprint(stack, event.mapping)
    -- (last, as it numbers the parts anew: the ghost copies the snapping grid shows are taken out)
    world.strip_preview(stack, event.mapping.get())
    -- (the stand-in for a platform's hub is the real hub in it: the blueprint snaps to the hub as one from a platform does, and goes down on one)
    pcall(lab.real_hub_in, stack)
  end
end)

script.on_event(defines.events.on_robot_built_entity, function(event)
  supply.register(event.entity)
  compat.factory_built(event.entity, event.tags)
  track(event.entity, tags_of(event.entity, event.tags), event.tick)
  mark_changed(event.entity)
  carry_bindings(event.entity)
end)

script.on_event(defines.events.script_raised_built, function(event)
  if platform_placed(event) then
    return
  end
  supply.register(event.entity)
  track(event.entity, tags_of(event.entity), event.tick)
  compat.factory_built(event.entity, event.tags)
  mark_changed(event.entity)
  if not upgrading_in_lab then
    carry_bindings(event.entity)
  end
end)

-- A part revived by a script with the tags of its plan (the editing area tells the mod a part comes from so, see lab/build.lua tell_other_mod).
script.on_event(defines.events.script_raised_revive, function(event)
  compat.factory_built(event.entity, event.tags)
end)

for _, removed in ipairs({ defines.events.on_player_mined_entity, defines.events.on_robot_mined_entity,
    defines.events.on_entity_died, defines.events.script_raised_destroy }) do
  script.on_event(removed, function(event)
    supply.drill_removed(event.entity)
    lab.note_removed_binding(event.entity)
    lab.drop_machine_marks(event.entity)
    mark_changed(event.entity)
  end)
end

-- A ghost taken away (the deconstruction planner, Alt+D, or by hand) is a change in the world like a building mined: the placement it was part of is
-- checked again, and let go of when nothing of it is left.
script.on_event(defines.events.on_pre_ghost_deconstructed, function(event)
  mark_changed(event.ghost)
end)

-- Research that changes what designs make (more productive recipes or mining, larger inserter hands, items stacked higher on belts, faster or more
-- productive labs): the editing
-- force gets it too, the figures of the designs and placements are worked out again in the background (see variants.research_count), and an open
-- editing area works its figures out again.
local FIGURE_EFFECTS = { ["change-recipe-productivity"] = true, ["mining-drill-productivity-bonus"] = true, ["inserter-stack-size-bonus"] = true,
  ["bulk-inserter-capacity-bonus"] = true, ["belt-stack-size-bonus"] = true, ["unlock-quality"] = true, ["laboratory-speed"] = true,
  ["laboratory-productivity"] = true }
local function research_changed(event)
  local research = event.research
  local force = research and research.valid and research.force
  local editor = game.forces[lab_shared.EDITOR_FORCE]
  if not force or (editor and force == editor) then
    return
  end
  local counts = false
  for _, effect in pairs(research.prototype.effects or {}) do
    counts = counts or FIGURE_EFFECTS[effect.type] == true
  end
  if not counts then
    return
  end
  storage.lb.research_epoch = (storage.lb.research_epoch or 0) + 1
  if editor then
    lab.apply_research_settings(editor, force)
  end
  for _, player in pairs(game.connected_players) do
    if lab.open_for(player) then
      pcall(lab.refresh_flow, player)
    end
  end
end
script.on_event(defines.events.on_research_finished, research_changed)
script.on_event(defines.events.on_research_reversed, research_changed)
-- (a force's research reset or its effects taken back all at once, by a mod or a command: the figures are all looked at again)
local function research_reset(event)
  local force = event.force
  local editor = game.forces[lab_shared.EDITOR_FORCE]
  if not (force and force.valid) then
    return
  end
  -- (the editor force's own effects reset, by a mod or a command: what it unlocks without research is given again, see lab.background_research)
  if editor and force == editor then
    storage.lb.research_done, storage.lb.research_queue, storage.lb.research_totals = nil, nil, nil
    return
  end
  storage.lb.research_epoch = (storage.lb.research_epoch or 0) + 1
  if editor then
    lab.apply_research_settings(editor, force)
  end
end
-- Two forces merged (by a mod or a command): the placements of the one that goes are the other's, and go on following their blueprints.
script.on_event(defines.events.on_forces_merged, function(event)
  local destination = event.destination and event.destination.valid and event.destination.name
  if not destination then
    return
  end
  for _, instance in pairs(storage.lb.instances or {}) do
    if instance.force == event.source_name then
      instance.force = destination
    end
  end
end)
for _, name in ipairs({ "on_force_reset", "on_technology_effects_reset" }) do
  if defines.events[name] then
    script.on_event(defines.events[name], research_reset)
  end
end

-- Undoing the placing of a design (Ctrl+Z) forgets the placement and its map box (see runtime/placements/undo.lua).
script.on_event(defines.events.on_undo_applied, function(event)
  -- A marker of the window's own actions (a placement unlinked, a design deleted): taken away again, and what it stands for taken back.
  local player = game.get_player(event.player_index)
  -- (a paste that became a blueprint inside: undone, the blueprint inside goes with its parts, see nesting.tag_undo)
  if player and player.valid then
    nesting.undone(player, event.actions)
  end
  for _, action in ipairs(event.actions or {}) do
    -- A part that was bound to parameters and was built again by the undo is bound again.
    if player and player.valid and action.type == "removed-entity" and action.target and lab.open_for(player) then
      lab.rebind_after_undo(player, action.target)
    end
    -- A part of a placement that was let go of because everything of it was removed, built again: the placement is tracked again.
    if action.type == "removed-entity" and action.target and action.surface_index
        and instances.restore_emptied(action.surface_index, action.target) then
      map.refresh()
    end
    local id = action.tags and action.tags["lb-undo"]
    if id then
      local surface = action.surface_index and game.surfaces[action.surface_index]
      if surface and action.target and action.target.position then
        for _, found in pairs(surface.find_entities_filtered({ position = action.target.position, radius = 0.5 })) do
          if found.name == "lb-undo-marker" or (found.type == "entity-ghost" and found.ghost_name == "lb-undo-marker") then
            found.destroy()
          end
        end
      end
      if player and player.valid then
        gui.undo_from_queue(player, id)
      end
    end
  end
  undo.apply(event.actions)
end)

-- Ctrl+Y: a marker of the window's own actions that Ctrl+Z took back is done again (see gui.redo_from_queue). The game takes the marker away again
-- itself, as the action it redoes; any that is left is taken away.
script.on_event(defines.events.on_redo_applied, function(event)
  local player = game.get_player(event.player_index)
  for _, action in ipairs(event.actions or {}) do
    local id = action.tags and action.tags["lb-undo"]
    if id then
      local surface = action.surface_index and game.surfaces[action.surface_index]
      if surface and action.target and action.target.position then
        for _, found in pairs(surface.find_entities_filtered({ position = action.target.position, radius = 0.5 })) do
          if found.name == "lb-undo-marker" or (found.type == "entity-ghost" and found.ghost_name == "lb-undo-marker") then
            found.destroy()
          end
        end
      end
      if player and player.valid then
        gui.redo_from_queue(player, id)
      end
    end
  end
end)

script.on_event("lb-redo", function(event)
  local player = game.get_player(event.player_index)
  if player and player.valid then
    gui.redo_latest(player)
  end
end)

-- A turn, a flip or pasted settings change a building without building or removing it; the placement it
-- belongs to is checked soon after, like for a build.
script.on_event(defines.events.on_entity_settings_pasted, function(event)
  supply.paste(event.source, event.destination)
  mark_changed(event.destination)
  lab_part_changed(event.destination)
end)

for _, event_name in ipairs({ "on_player_rotated_entity", "on_player_flipped_entity" }) do
  if defines.events[event_name] then
    script.on_event(defines.events[event_name], function(event)
      mark_changed(event.entity or event.destination)
    end)
  end
end

-- A building moved by a mod (Even Pickier Dollies, or any that teleports it and says so): in the editing area the box round the design is drawn
-- again, and grows when it went beyond; in the world the placements where it was and where it is now are checked, as for a build and a removal.
local function moved(entity, from)
  if not (entity and entity.valid) then
    return
  end
  if entity.surface.name == lab.surface_name() then
    lab.grow_for_built(entity)
    lab.note_moved()
    return
  end
  mark_changed(entity)
  local changed = storage.lb.changed
  if from and changed and changed[#changed] and #changed < 2000 then
    -- (the tiles it covered where it stood before: those of where it is now, shifted back)
    local now = changed[#changed]
    local dx, dy = math.floor((from.x or from[1]) - entity.position.x + 0.5), math.floor((from.y or from[2]) - entity.position.y + 0.5)
    changed[#changed + 1] = { surface_index = now.surface_index, x = from.x or from[1], y = from.y or from[2],
      left = now.left + dx, top = now.top + dy, right = now.right + dx, bottom = now.bottom + dy }
  end
end

script.on_event(defines.events.script_raised_teleported, function(event)
  moved(event.entity, event.old_position)
end)

-- (Even Pickier Dollies' own event: in its transporter mode a belt or loader is cloned to the new place, not teleported, and only this is raised)
do
  local ok, dolly = pcall(function()
    return prototypes.custom_event["even-pickier-dollies-on-entity-moved"]
  end)
  if ok and dolly then
    script.on_event(dolly.event_id, function(event)
      moved(event.moved_entity, event.start_pos)
    end)
  end
end

-- (Bob's Adjustable Inserters' own event: where an inserter picks up and drops, changed with its keys, raises no event of the game; with its
-- window it is also seen when the window closes, see on_gui_closed)
do
  local ok, adjusted = pcall(function()
    return prototypes.custom_event["on_bobs_inserter_adjusted"]
  end)
  if ok and adjusted then
    script.on_event(adjusted.event_id, function(event)
      mark_changed(event.entity)
    end)
  end
end

-- Placements touched by recent changes (on the tiles of their parts) are queued for the sweep, which checks them a few at a time.
local function queue_changed()
  local changed = storage.lb.changed
  if not (changed and #changed > 0) then
    return
  end
  storage.lb.changed = nil
  -- (only read, so the stored designs as they are, not copies of them all: copying took milliseconds each time)
  local definitions = library.peek_all()
  local queue = storage.lb.sweep or {}
  local queued = {}
  for _, item in ipairs(queue) do
    -- (a strip of the sweep is no check of what changed here: the placement goes in again, for its region)
    if type(item) ~= "table" then
      queued[item] = true
    end
  end
  -- (and each touched placement notes when it was last built on: the sweep waits until that stops, see SWEEP_HOLD)
  storage.lb.sweep_hold = storage.lb.sweep_hold or {}
  storage.lb.sweep_region = storage.lb.sweep_region or {}
  -- (the changes by surface and chunk: each placement then looks only at those in the chunks its box covers, not at every change; with 715
  -- placements and 200 changes that was 143,000 comparisons every half second)
  local by_chunk = {}
  for _, spot in ipairs(changed) do
    local on_surface = by_chunk[spot.surface_index]
    if not on_surface then
      on_surface = {}
      by_chunk[spot.surface_index] = on_surface
    end
    local key = math.floor(spot.x / 32) .. "," .. math.floor(spot.y / 32)
    local list = on_surface[key]
    if not list then
      list = {}
      on_surface[key] = list
    end
    list[#list + 1] = spot
  end
  -- (all of them, in the order they are kept: sorting them for this held the tick up in a base with many)
  for _, instance in pairs(storage.lb.instances or {}) do
    local on_surface = by_chunk[instance.surface_index]
    local near = nil
    local left, top, right, bottom
    if on_surface then
      left, top, right, bottom = map.box_for(definitions, instance)
    end
    if left then
      for cx = math.floor((left - 1) / 32), math.floor((right + 1) / 32) do
        for cy = math.floor((top - 1) / 32), math.floor((bottom + 1) / 32) do
          for _, spot in ipairs(on_surface[cx .. "," .. cy] or {}) do
            near = near or {}
            near[#near + 1] = spot
          end
        end
      end
    end
    do
      local tiles
      for _, spot in ipairs(near or {}) do
        if spot.surface_index == instance.surface_index and spot.x >= left - 1 and spot.x <= right + 1
          and spot.y >= top - 1 and spot.y <= bottom + 1 then
          -- (and on a tile one of its parts covers: what is built beside its parts is no conflict with it)
          tiles = tiles or map.tiles_for(definitions, instance)
          local hit = false
          for tx = spot.left or math.floor(spot.x), spot.right or math.floor(spot.x) do
            for ty = spot.top or math.floor(spot.y), spot.bottom or math.floor(spot.y) do
              hit = hit or tiles[tx .. "," .. ty] == true
            end
          end
          if hit then
            storage.lb.sweep_hold[instance.id] = game.tick
            if not queued[instance.id] then
              queue[#queue + 1] = instance.id
              queued[instance.id] = true
            end
            -- (the area changed in it, which is all its check looks at: see sync.instance; false when it is to be checked whole)
            local regions = storage.lb.sweep_region
            if regions[instance.id] ~= false then
              local box = regions[instance.id]
              local left2, top2 = (spot.left or math.floor(spot.x)) - 1, (spot.top or math.floor(spot.y)) - 1
              local right2, bottom2 = (spot.right or math.floor(spot.x)) + 2, (spot.bottom or math.floor(spot.y)) + 2
              if box then
                box.left, box.top = math.min(box.left, left2), math.min(box.top, top2)
                box.right, box.bottom = math.max(box.right, right2), math.max(box.bottom, bottom2)
              else
                regions[instance.id] = { left = left2, top = top2, right = right2, bottom = bottom2 }
              end
            end
          end
        end
      end
    end
  end
  storage.lb.sweep = queue
end

-- Groups recent placements into instances once their entities are all reported.
script.on_nth_tick(RESOLVE_INTERVAL, function()
  perf.measure("30: update_blueprints", library.update_blueprints)
  -- Alerts fade after a few seconds, so those that still hold are raised again.
  if game.tick % (RESOLVE_INTERVAL * 2) == 0 then
    perf.measure("30: alerts", alerts.refresh)
  else
    perf.measure("30: alerts cleared", alerts.clear_resolved)
  end
  -- The panel lists the children waiting to be added; it is drawn again when that list changed.
  for _, player in pairs(game.connected_players) do
    if lab.open_for(player) then
      perf.measure("30: prune_links", lab.prune_links, player)
    end
    if lab.take_dirty(player.index) then
      perf.measure("30: banner", gui.build_banner, player)
    end
  end
  -- Placements touched by recent changes are queued for the sweep, which checks them a few at a time.
  perf.measure("30: changed", queue_changed)
  -- The orange box around an editing area follows what is placed in it. Kept in this handler, since
  -- Factorio keeps one handler per interval.
  perf.measure("30: update_outlines", lab.update_outlines)
  local made, owners, replaced = perf.measure("30: resolve_pending", instances.resolve_pending)
  -- (placements a new one was pasted over are let go: what they still waited for is taken back, and the map drawn again without their names)
  for _, instance in ipairs(replaced or {}) do
    sync.cancel_waiting(instance)
  end
  if replaced and #replaced > 0 then
    map.refresh()
  end
  if #made > 0 then
    -- (only the new placements are drawn: the others are as they were)
    local ids = {}
    for _, instance in ipairs(made) do
      ids[#ids + 1] = instance.id
    end
    if not (replaced and #replaced > 0) then
      perf.measure("30: map refresh", map.refresh, ids)
    end
    -- A design with parameters asks for their values when it is placed.
    for index, instance in ipairs(made) do
      local owner = owners[index] and game.get_player(owners[index])
      if owner then
        gui.params_placed(owner, instance)
      end
    end
  end
  -- (the drills of a pasted blueprint, once the game has placed the rest of it)
  for _, pasted in ipairs(perf.measure("30: finish_paste", lab.finish_paste, game.tick)) do
    for _, entity in ipairs(pasted.made) do
      adopt.join(pasted.index, entity)
      mark_changed(entity)
    end
  end
  if perf.measure("30: adopt", adopt.resolve, game.tick) > 0 then
    map.refresh()
  end
  -- (a design's blueprint pasted over its own buildings, which the game built nothing of: they are linked as a placement)
  local relinked = perf.measure("30: relink", adopt.relink, game.tick)
  if #relinked > 0 then
    local ids = {}
    for _, instance in ipairs(relinked) do
      ids[#ids + 1] = instance.id
    end
    map.refresh(ids)
  end
  -- (a player's first plain blueprint that was linked: what that means, once)
  local explain = storage.lb.adopt_explain
  if explain and next(explain) then
    storage.lb.adopt_explain = nil
    for player_index, name in pairs(explain) do
      local player = game.get_player(player_index)
      if player and player.valid and player.connected then
        gui.explain_adopted(player, name)
      end
    end
  end
  local outcomes = perf.measure("30: nesting", nesting.resolve_lab_placements)
  if #outcomes > 0 then
    map.refresh()
    -- Refresh the editing banner, so its count of waiting child designs is current.
    for _, outcome in ipairs(outcomes) do
      local player = outcome.player_index and game.get_player(outcome.player_index)
      if player then
        gui.build_banner(player)
      end
    end
  end
end)

-- Every other tick: the clicks on the map's buttons (see placements/map_actions.lua), windows of parts that are gone, the undo bar's time, and the dragging
-- of parameters.
script.on_nth_tick(2, function(event)
  map_actions.flush(event.tick, gui.click)
  -- (the hidden ground of the editing floor taken away where no drill is held any more, a few chunks at a time)
  lab.floor_ore_step()
  gui.close_stale_object_windows()
  gui.close_stale_params_windows()
  if storage.lb.param_drags and next(storage.lb.param_drags) then
    gui.flush_param_drags(event.tick)
  end
  local requests = storage.lb and storage.lb.object_request
  if requests and next(requests) then
    for player_index, request in pairs(requests) do
      if event.tick > request.tick then
        requests[player_index] = nil
        local player = game.get_player(player_index)
        if player and player.valid and request.entity.valid then
          gui.open_object_window(player, request.entity)
        end
      end
    end
  end
end)

script.on_nth_tick(10, function()
  map_actions.refresh()
  -- Item plans made in the editing area (modules, items for a chest) are carried out at once.
  if storage.lb.lab and next(storage.lb.lab.open) then
    lab.fulfil_requests()
  end
end)

-- The periodic sweep picks up changes made in the world: it queues every placement, then works through a few per step, so a
-- large base never does all its work in one tick.
local SWEEP_STEP = 6
local PER_STEP = 2
-- (and no more parts than these in a step: checking a placement takes about a millisecond for every 40 of its parts, and two large ones in one
-- tick were a stutter of 20 milliseconds once a minute)
local PARTS_PER_STEP = 300

-- Puts a placement in the sweep's queue to be checked whole. A large one goes in as strips of a few hundred parts, each checked in a step of its own:
-- checking five thousand parts at once (reading them from the world, matching and comparing them) held one tick up for a fifth of a second, once a
-- minute. A strip is a check of a region (see sync.instance), which is checked whole after all when the design changed since the last whole check;
-- the first strip looks after the placement's tiles too. (`queued`: the placements in the queue already, to be skipped.)
-- (the parts of a strip: a check of a region looks at every part of the placement once to find those in it, so a strip costs a few milliseconds over
-- what its parts cost; one strip is checked a step)
local STRIP_PARTS = 200
local function strips_of(instance, within)
  local parts = table_size(instance.base or {})
  if parts <= PARTS_PER_STEP then
    return nil
  end
  local left, top, right, bottom = map.box_for(library.peek_all(), instance)
  if not left then
    return nil
  end
  -- (a little beyond the box: what was built from it and stands at its edge is in a strip as well)
  left, top, right, bottom = left - 2, top - 2, right + 2, bottom + 2
  local count = math.ceil(parts / STRIP_PARTS)
  local height = (bottom - top) / count
  local strips = {}
  for index = 1, count do
    local region = { left = left, right = right, top = top + height * (index - 1), bottom = index == count and bottom or top + height * index }
    -- (only where the region looked at reaches, when there is one)
    if within then
      region.left, region.right = math.max(region.left, within.left), math.min(region.right, within.right)
      region.top, region.bottom = math.max(region.top, within.top), math.min(region.bottom, within.bottom)
    end
    if region.left < region.right and region.top < region.bottom then
      strips[#strips + 1] = { id = instance.id, region = region, tiles = (index == 1 and not within) or nil }
    end
  end
  return strips
end

local function queue_whole(queue, queued, instance)
  if queued and queued[instance.id] then
    return
  end
  if queued then
    queued[instance.id] = true
  end
  local strips = strips_of(instance)
  if not strips then
    queue[#queue + 1] = instance.id
    storage.lb.sweep_region = storage.lb.sweep_region or {}
    storage.lb.sweep_region[instance.id] = false
    return
  end
  for _, strip in ipairs(strips) do
    queue[#queue + 1] = strip
  end
end

-- The id of an entry of the sweep's queue: a placement's id, or a strip of one.
local function sweep_id(item)
  return type(item) == "table" and item.id or item
end

-- Every placement checked whole, now and then, for what went unnoticed: a queue of its own (storage.lb.sweep_background), taken a placement at a
-- time, at most one every BACKGROUND_STEP ticks and only when nothing that was seen to change waits (storage.lb.sweep). In a megabase with 715
-- placements, checking them all every minute cost a millisecond and a quarter a tick, and what had changed waited behind them; at one every half
-- second a round takes some six minutes there. An unfinished round is kept; a new one starts only when the last has finished.
local BACKGROUND_STEP = 30
script.on_nth_tick(SYNC_INTERVAL, function()
  local stage = perf.stages("the minute's check")
  -- (what the caches kept of placements that are gone: see map.prune_caches)
  map.prune_caches()
  stage("map caches")
  sync.prune_cache()
  stage("sync cache")
  -- (the edits of players who are not in the game: after a server restart the game says nothing of their leaving, and their edits held their
  -- blueprints locked and their supplies running)
  if not storage.lb.keep_editor_sessions then
    local gone = {}
    for index in pairs(storage.lb.lab and storage.lb.lab.open or {}) do
      -- (index 0: the stand-in of tests without a player, see api.lab_open; no player of the game)
      local player = index >= 1 and game.get_player(index)
      if index >= 1 and not (player and player.valid and player.connected) then
        gone[#gone + 1] = index
      end
    end
    table.sort(gone)
    for _, index in ipairs(gone) do
      perf.step("ending the edit of a player who is gone", lab.abandon, index)
    end
  end
  stage("absent players")
  if storage.lb.sweep_background and #storage.lb.sweep_background > 0 then
    return
  end
  local queue = {}
  storage.lb.sweep_region = storage.lb.sweep_region or {}
  local sorted = instances.sorted()
  stage("placements sorted")
  for _, instance in ipairs(sorted) do
    -- (checked whole: this is for what went unnoticed. Only the id: a large placement is cut into strips when its turn comes, see the sweep;
    -- cutting all of them here held this tick up for 5 ms with the megabase's 715 placements, and 40 more for a new one whose box was not
    -- known yet, and it grew with every placement)
    queue[#queue + 1] = instance.id
    storage.lb.sweep_region[instance.id] = false
  end
  stage("queued " .. #sorted)
  storage.lb.sweep_background = queue
end)

-- Checks one placement. Protected: one bad placement must not stop a sweep for everyone, so a failure is
-- logged and the plan is nil.
local function check_placement(id, definitions, what, region, with_tiles)
  local ok, plan = pcall(sync.instance, id, definitions, region, with_tiles)
  if not ok then
    log("living-blueprints: " .. what .. " failed for " .. id .. ": " .. tostring(plan))
    return nil
  end
  if plan and plan.emptied then
    instances.let_go_emptied(id)
    map.refresh()
  end
  return plan
end

-- The live scenes of the help window, while someone looks at one (see runtime/gui/help_scenes.lua).
local help_scenes = require("runtime.gui.help_scenes")
script.on_nth_tick(help_scenes.STEP, function()
  help_scenes.tick()
end)

-- (test sampling of belts, see runtime/flow/flow_validation.lua)
local flow_validation = script.active_mods["lb-screenshot-probe"] and require("runtime.flow.flow_validation") or nil
-- Where the other players of an edit are looking.
script.on_nth_tick(4, function()
  lab.update_views()
  lab.prepare_next_slot()
end)

if flow_validation then
  script.on_nth_tick(7, function()
    if storage.fv_sample then
      flow_validation.sample_tick()
    end
  end)
end

-- (the figures at the belt ends follow a change within a fraction of a second)
script.on_nth_tick(15, function(event)
  gui.flush_deferred_refresh()
  -- (the window a click on a placement's name opened goes after a few seconds, see runtime/placements/map.lua)
  map.expire_info(event.tick)
  for _, player in pairs(game.connected_players) do
    if lab.open_for(player) then
      lab.refresh_flow(player)
      gui.watch_part(player)
    end
  end
  -- (the hidden ground follows a player who holds a drill to another area, and goes when they leave: see runtime/lab/ground.lua)
  local ore = storage.lb.floor_ore
  if ore and (next(ore.holding) or next(ore.laid)) then
    lab.floor_ore_sync()
  end
end)

-- How many waiting parts are looked at a second (see the 60-tick handler), and whether one still waits: something at its place is still marked
-- for an upgrade or for removal.
local WAITING_LOOKS = 2000
local function still_waiting(surface, spot)
  local hx, hy = math.max((spot.hx or 0.5) - 0.05, 0.1), math.max((spot.hy or 0.5) - 0.05, 0.1)
  for _, found in pairs(surface.find_entities_filtered({ area = { { spot.x - hx, spot.y - hy }, { spot.x + hx, spot.y + hy } } })) do
    if found.valid and found.type ~= "entity-ghost" and (found.to_be_upgraded() or found.to_be_deconstructed()) then
      return true
    end
  end
  return false
end

script.on_nth_tick(60, function()
  -- The interfaces of the editing area give and take power: each second they are brought back to half full (see runtime/lab/power.lua).
  if storage.lb and storage.lb.lab and next(storage.lb.lab.open or {}) then
    lab.keep_grids()
    -- (and the labs use their packs, see lab.run_labs)
    lab.run_labs()
    -- A rocket that is ready goes up in the editing area once it is full (nobody is there to send it, and its next one is built only after), so
    -- what the silo does can be followed as the figures say it: full by weight, or, with nothing loaded into it for five seconds, a rocket of no
    -- cargo. (Sent up as soon as it was ready, it went with a few of the 2000 iron sticks it was to lift.)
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
  -- A blueprint cannot be placed on ground that is still black: the map around a player who holds one is generated and charted, a wide area, and
  -- again when the player (or the map view) has moved to another chunk. The generation goes on in the background.
  for _, player in pairs(game.connected_players) do
    local stack = player.cursor_stack
    if stack and stack.valid_for_read and stack.is_blueprint and not lab.open_for(player)
        and settings.get_player_settings(player)["lb-chart-for-blueprints"].value then
      local position = player.position
      local chunk = math.floor(position.x / 32) .. "," .. math.floor(position.y / 32)
      storage.lb.charted_at = storage.lb.charted_at or {}
      if storage.lb.charted_at[player.index] ~= chunk then
        storage.lb.charted_at[player.index] = chunk
        pcall(function()
          player.surface.request_to_generate_chunks(position, 7)
          player.force.chart(player.surface, { { position.x - 256, position.y - 256 }, { position.x + 256, position.y + 256 } })
        end)
      end
    end
  end
  -- Players who follow another go where that player is.
  gui.follow_step()
  -- Players in one edit share its name, description, icons and parameters: a change made by one is shown in the panels of the others.
  local meta_seen = {}
  for _, player in pairs(game.connected_players) do
    local open = lab.open_for(player) and storage.lb.lab.open[player.index]
    if open and open.meta and not meta_seen[open] then
      meta_seen[open] = true
      local key = helpers.table_to_json(open.meta)
      if open.meta_key == nil then
        open.meta_key = key
      elseif open.meta_key ~= key then
        open.meta_key = key
        open.meta_pending = open.meta_pending or {}
        for _, index in ipairs(lab.participants(open.definition)) do
          -- (not the one who made the change in their panel: it shows it, and building it again took the item picker away from under them)
          if index ~= open.meta_by then
            open.meta_pending[index] = true
          end
        end
      end
      open.meta_by = nil
      -- (a panel is built again once its player is not using the game's windows: not under their hands)
      for index in pairs(open.meta_pending or {}) do
        local active = storage.lb.gui_active and storage.lb.gui_active[index]
        if not (active and game.tick - active <= 90) then
          open.meta_pending[index] = nil
          gui.rebuild_banners({ index })
        end
      end
    end
  end
  -- The rates in the editing panel follow what is built in the editing area.
  for _, player in pairs(game.connected_players) do
    local open = lab.open_for(player) and storage.lb.lab.open[player.index]
    if open then
      -- (reading every machine of a large design takes tens of milliseconds: there it is done every three seconds, or when parts were built or
      -- removed)
      local big = (open.flow_count or 0) >= 400
      local seen = tostring(open.flow_count) .. ":" .. tostring(open.flow_signature)
      -- (what each player's panel last showed: players in one edit share the session)
      open.rates_by = open.rates_by or {}
      if not big or open.rates_by[player.index] ~= seen or game.tick % 1800 == 0 then
        open.rates_by[player.index] = seen
        perf.measure("60: rates", gui.update_rates, player)
        perf.measure("60: components", gui.update_components, player)
      end
    end
  end
  local changed = {}
  -- Placements with parts waiting (an upgrade or a removal the robots have not done yet): each waiting part is looked at where it stands, and
  -- only when its wait is over (nothing marked there any more) is the area around it checked, by the sweep, a few at a time. Checking every such
  -- placement whole here, all in one tick, cost about a second each second after a change that 100 placements waited for.
  local queue = storage.lb.sweep or {}
  local queued = nil
  local sorted = instances.sorted()
  -- (a budget of looks a second, taken up from where the last second stopped: one placement with thousands of waiting parts took all of it, and
  -- the placements after it were never looked at)
  local looks, count = 0, #sorted
  local start = math.min(storage.lb.waiting_cursor or 1, math.max(count, 1))
  for step = 0, count - 1 do
    if looks >= WAITING_LOOKS then
      storage.lb.waiting_cursor = (start + step - 1) % count + 1
      break
    end
    local instance = sorted[(start + step - 1) % count + 1]
    -- (what is kept of waits that are over is forgotten, also when none is left: a part that waits again later starts afresh)
    for _, kept in ipairs({ instance.pending_at or {}, instance.pending_resumed or {} }) do
      for element_id in pairs(kept) do
        if not (instance.pending and instance.pending[element_id]) then
          kept[element_id] = nil
        end
      end
    end
    if instance.pending and next(instance.pending) ~= nil then
      local surface = game.surfaces[instance.surface_index]
      local region = nil
      local resumed = instance.pending_resumed or {}
      -- (a placement with more waiting parts than the budget goes on from where it stopped: next(pending, last))
      local element_id = instance.pending_next
      if element_id ~= nil and instance.pending[element_id] == nil then
        element_id = nil
      end
      element_id = element_id or next(instance.pending)
      local seen = 0
      local total = table_size(instance.pending)
      while element_id ~= nil and seen < total do
        if looks >= WAITING_LOOKS then
          break
        end
        looks, seen = looks + 1, seen + 1
        -- (a wait that ended is checked once, and again only after ten seconds if it still shows as waiting: a wait the check cannot end - a
        -- removal the player called off - was queued every second, and kept the sweep from ever getting to anything else. The cheap test first.)
        if game.tick - (resumed[element_id] or -math.huge) >= 600 then
          -- (where it waits: the place kept when it began to wait, else the part the placement has there)
          local at = instance.pending_at and instance.pending_at[element_id]
          local part = instance.base and instance.base[element_id]
          local spot = at or (part and part.position and { x = part.position.x, y = part.position.y, hx = 0.5, hy = 0.5 })
          if surface and spot and not still_waiting(surface, spot) then
            resumed[element_id] = game.tick
            instance.pending_resumed = resumed
            local reach_x, reach_y = (spot.hx or 0.5) + 3, (spot.hy or 0.5) + 3
            local l, t, r, b = spot.x - reach_x, spot.y - reach_y, spot.x + reach_x, spot.y + reach_y
            -- (and where the placement had the old part, when that was elsewhere)
            if part and part.position then
              l, t = math.min(l, part.position.x - 3), math.min(t, part.position.y - 3)
              r, b = math.max(r, part.position.x + 3), math.max(b, part.position.y + 3)
            end
            if region then
              region.left, region.top = math.min(region.left, l), math.min(region.top, t)
              region.right, region.bottom = math.max(region.right, r), math.max(region.bottom, b)
            else
              region = { left = l, top = t, right = r, bottom = b }
            end
          end
        end
        element_id = next(instance.pending, element_id) or next(instance.pending)
      end
      instance.pending_next = element_id
      if region then
        if not queued then
          queued = {}
          for _, item in ipairs(queue) do
            if type(item) == "table" and item.waiting then
              queued[item.id] = true
            end
          end
        end
        -- (the area of the waits that ended, as an item of its own: kept apart from the whole check a background round asks for, which would
        -- have swallowed it, and checked as one region - it is a few tiles around each part)
        if not queued[instance.id] then
          queued[instance.id] = true
          queue[#queue + 1] = { id = instance.id, region = region, waiting = true }
        end
      end
    end
  end
  if looks < WAITING_LOOKS then
    storage.lb.waiting_cursor = 1
  end
  for _, instance in ipairs(sorted) do
    -- (a placement that began or stopped waiting, or whose conflicts came or went, without anything placed: its box in the other colour)
    local now = instances.get(instance.id)
    if now and map.stale(now) then
      changed[#changed + 1] = now.id
    end
  end
  storage.lb.sweep = queue
  -- Boxes are redrawn only when a box would change colour, not every second: and only those boxes.
  if #changed > 0 then
    map.refresh(changed)
    gui.refresh_open()
  end
end)

-- A placement that shows conflicts is looked at again every few seconds: a conflict often settles by itself
-- (a part moved into a sub-design, a removal that has happened), and it should not wait for the full sweep.
-- The placements in conflict are looked at again now and then (what was in the way may be gone): they are put in the sweep's queue, which checks a few
-- at a time. (Checked all at once here, a few large ones held one tick up for tens of milliseconds every five seconds.) Every half minute only: what
-- is removed from a part's tile makes its placement be checked at once (see queue_changed); this is for what goes unnoticed.
script.on_nth_tick(1800, function()
  local queue = storage.lb.sweep or {}
  local queued = {}
  for _, item in ipairs(queue) do
    queued[sweep_id(item)] = true
  end
  for _, instance in ipairs(instances.sorted()) do
    if #instance.conflicts > 0 then
      queue_whole(queue, queued, instance)
    end
  end
  storage.lb.sweep = queue
end)

-- What the map and the windows show about a placement: its conflicts and waiting parts.
local function shown_state(id)
  local instance = instances.get(id)
  if not instance then
    return ""
  end
  local waiting = 0
  for _ in pairs(instance.pending or {}) do
    waiting = waiting + 1
  end
  return #instance.conflicts .. "/" .. waiting
end

-- How long a placement that is being built on waits after the last change on it before it is checked (see the sweep): checking a large one takes
-- tens of milliseconds, and it was checked again every half second while the player ran along it building its belts.
local SWEEP_HOLD = 120
local unchanged_since_checked

-- A cheap print of what stands where a placement is: each building and ghost of its force in its box, by name, place and direction, as a count and a
-- checksum. The round for what went unnoticed takes it first and checks a placement whole only when it changed: a whole check of one of the
-- megabase's rows of 245 parts took 12 ms (reading them all from the world with their settings, matching, planning), the print about a tenth of
-- that. What the print cannot see (a setting changed by a script without an event, a circuit wire) is still found: every tenth round checks whole
-- anyway, and a building's window that was closed counts as a change there (see on_gui_closed).
local PRINT_PARTS = 300
local FULL_EVERY = 10
local name_codes = {}
local function name_code(name)
  local code = name_codes[name]
  if not code then
    code = 0
    for index = 1, #name do
      code = (code * 131 + name:byte(index)) % 1000003
    end
    name_codes[name] = code
  end
  return code
end

local function placement_print(instance)
  local surface = game.surfaces[instance.surface_index]
  if not surface then
    return nil
  end
  local left, top, right, bottom = map.box_for(library.peek_all(), instance)
  if not left then
    return nil
  end
  local found = surface.find_entities_filtered({ area = { { left - 1, top - 1 }, { right + 1, bottom + 1 } }, force = instance.force })
  local sum, count = 0, 0
  for _, entity in ipairs(found) do
    local kind = entity.type
    if kind ~= "character" and kind ~= "car" and kind ~= "spider-vehicle" then
      local position = entity.position
      local name = kind == "entity-ghost" and ("ghost:" .. entity.ghost_name) or entity.name
      sum = (sum * 31 + name_code(name) + math.floor(position.x * 2 + 0.5) * 7 + math.floor(position.y * 2 + 0.5) * 13 + (entity.direction or 0))
        % 2147483647
      count = count + 1
    end
  end
  return count .. ":" .. sum
end

-- Whether the round may pass over a placement: small enough for the print, nothing waiting or in conflict, the print as the last whole check
-- left the world (see remember_print), and not yet ten rounds passed over. Otherwise it is checked whole.
function unchanged_since_checked(instance)
  if table_size(instance.base or {}) > PRINT_PARTS or next(instance.pending or {}) or #(instance.conflicts or {}) > 0 or not instance.print then
    return false
  end
  local ok, print = pcall(placement_print, instance)
  if ok and print and print == instance.print and (instance.print_skips or 0) < FULL_EVERY then
    instance.print_skips = (instance.print_skips or 0) + 1
    return true
  end
  return false
end

-- The print of a placement as its whole check left the world (what it built or ordered taken away is in it), for the next rounds to compare with.
-- (taken before the check, it was of the world as the check found it, and a placement the check changed was passed over from then on)
local function remember_print(instance)
  if not (instance and table_size(instance.base or {}) <= PRINT_PARTS) then
    return
  end
  local ok, print = pcall(placement_print, instance)
  instance.print, instance.print_skips = ok and print or nil, 0
end

script.on_nth_tick(SWEEP_STEP, function()
  local queue = storage.lb.sweep
  if not queue or #queue == 0 then
    -- (nothing that was seen to change waits: the next placement of the round for what went unnoticed, when its turn has come)
    local background = storage.lb.sweep_background
    if not (background and #background > 0 and game.tick >= (storage.lb.sweep_background_next or 0)) then
      return
    end
    storage.lb.sweep_background_next = game.tick + BACKGROUND_STEP
    local id = table.remove(background, 1)
    local instance = instances.get(id)
    if instance and unchanged_since_checked(instance) then
      return
    end
    queue = { id }
    storage.lb.sweep_background_id = id
    storage.lb.sweep = queue
  end
  -- (the placements still being built on are passed over and stay in the queue; when every one waits, nothing is read)
  local hold = storage.lb.sweep_hold or {}
  local ready = false
  for _, item in ipairs(queue) do
    local id = sweep_id(item)
    if not (hold[id] and game.tick - hold[id] < SWEEP_HOLD) then
      ready = true
      break
    end
  end
  if not ready then
    return
  end
  -- (each design copied when it is first looked at: copying a whole large library held the tick up for a hundredth of a second, every few ticks
  -- while a sweep went on)
  local definitions = library.read_lazily()
  local waiting = {}
  local done, parts = 0, 0
  while done < PER_STEP and parts < PARTS_PER_STEP do
    local item = table.remove(queue, 1)
    if not item then
      break
    end
    local id = sweep_id(item)
    if hold[id] and game.tick - hold[id] < SWEEP_HOLD then
      waiting[#waiting + 1] = item
      goto next_id
    end
    hold[id] = nil
    done = done + 1
    local before = shown_state(id)
    local checked = instances.get(id)
    if checked then
      checked.checked_tick = game.tick
    end
    local result
    local regions = storage.lb.sweep_region or {}
    -- (a large placement to be checked whole, or in a large region, is checked a strip a step: the strips go first in the queue)
    local strips = type(item) ~= "table" and checked and strips_of(checked, regions[id] or nil)
    if strips then
      regions[id] = nil
      done = done - 1
      for index = #strips, 1, -1 do
        table.insert(queue, 1, strips[index])
      end
      goto next_id
    end
    if type(item) == "table" then
      -- (a strip of a large placement, see queue_whole)
      result = check_placement(id, definitions, "sweep", item.region, item.tiles)
      parts = parts + PARTS_PER_STEP
    else
      -- (only the area built on since its last check, when that is all that changed: see queue_changed)
      local region = regions[id] or nil
      regions[id] = nil
      result = check_placement(id, definitions, "sweep", region)
      if id == storage.lb.sweep_background_id and not region then
        storage.lb.sweep_background_id = nil
        remember_print(instances.get(id))
      end
      parts = parts + (checked and table_size(checked.base or {}) or 0)
    end
    if (result and #result.actions > 0) or shown_state(id) ~= before then
      storage.lb.sweep_changed = true
      storage.lb.sweep_changed_ids = storage.lb.sweep_changed_ids or {}
      storage.lb.sweep_changed_ids[#storage.lb.sweep_changed_ids + 1] = id
    end
    ::next_id::
  end
  for _, item in ipairs(waiting) do
    queue[#queue + 1] = item
  end
  if #queue == 0 then
    -- The map is redrawn only when the sweep changed something it shows; an unchanged base
    -- costs nothing here.
    if storage.lb.sweep_changed then
      storage.lb.sweep_changed = false
      -- (only the placements the sweep changed are drawn again)
      local ids = storage.lb.sweep_changed_ids
      storage.lb.sweep_changed_ids = nil
      map.refresh(ids)
      gui.refresh_open()
    end
  end
end)

-- The mod's remote interface: empty in a player's game. The test interface is only registered when the test-only harness mod is present;
-- every test run loads it, and a player's game never does.
local interface = {}
-- (and what the mod's tips-and-tricks simulations ask of it, see runtime/simulation.lua: only there, and in a test run. Among them is one that forgets
-- every placement and blueprint, which no other mod or console command of a real game may call)
local in_simulation = false
pcall(function()
  in_simulation = script.level.is_simulation == true
end)
if in_simulation or script.active_mods["lb-screenshot-probe"] then
  for name, handler in pairs(require("runtime.simulation").interface()) do
    interface[name] = handler
  end
end
if api then
  for name, handler in pairs(api) do
    interface[name] = handler
  end
end
remote.add_interface("living-blueprints", interface)

-- (each with its own help, which /help shows; and guarded as the event handlers are: a command that fails says so and the game goes on)
for _, name in ipairs(console.names()) do
  commands.add_command(name, { "lb-command." .. name }, function(command)
    local player = command.player_index and game.get_player(command.player_index)
    if player then
      perf.step("command " .. name, console.dispatch, name, player, command.parameter)
    end
  end)
end
