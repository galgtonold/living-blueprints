local shared = require("runtime.lab.shared")
local world, lab, TEST_SET, test_names = shared.world, shared.lab, shared.TEST_SET, shared.test_names
local read_test_part, clear_children = shared.read_test_part, shared.clear_children
local state_root, EDITOR_FORCE, surface, clear_area = shared.state_root, shared.EDITOR_FORCE, shared.surface, shared.clear_area

-- Removes what an edit has drawn (its outline, the boxes of the designs inside, the flow figures).
local function release_drawings(session, index)
  clear_children(session, index)
  shared.clear_snap(session)
  if storage.lb.snap_buttons then
    storage.lb.snap_buttons[index] = nil
  end
  -- (a "Set corner" still waiting for its click ends with the edit: the next edit would start with it waiting, and its button would call it off)
  if storage.lb.snap_corner then
    storage.lb.snap_corner[index] = nil
  end
  -- (and a renaming of the design's name that was left open)
  if storage.lb.renaming_meta then
    storage.lb.renaming_meta[index] = nil
  end
  lab.destroy_all(session.edge)
  lab.destroy_all(session.flow_marks)
  for _, view in pairs(session.views or {}) do
    shared.destroy_view(view)
  end
  session.views = nil
end
shared.release_drawings = release_drawings

-- Whether another player is in the same edit: everyone editing a design shares one session table (root.open[index] is the same table for each of
-- them); what belongs to one player alone (where they came from, their force, hand and view) is in session.members[index] (the first editor's is
-- in the session itself).
local function others_in(root, index, session)
  for other, open in pairs(root.open) do
    if other ~= index and open == session then
      return true
    end
  end
  return false
end

-- Takes a player out of their edit. The outline and the rest of what is drawn go only when nobody else is in it; returns whether that was so.
local function close_session(root, index)
  local session = root.open[index]
  if session and others_in(root, index, session) then
    root.open[index] = nil
    if storage.lb.lab_buttons then
      storage.lb.lab_buttons[index] = nil
    end
    return false
  end
  if session then
    shared.release_drawings(session, index)
  end
  root.open[index] = nil
  return true
end

-- The underground belts of every kind in the inventory of a player in the editing area. Dragging a faster belt over an underground pair upgrades
-- the pair only when the player carries the matching underground belts, as in the game; with nothing in the inventory the game said "Missing
-- underground belt" and left the pair. Taken out again when the edit ends (see return_player): they are made out of nothing.
local UNDERGROUND_STOCK = 50
local function underground_items()
  local names = {}
  for name, prototype in pairs(prototypes.get_entity_filtered({ { filter = "type", type = "underground-belt" } })) do
    if name:sub(1, 3) ~= "lb-" then
      for _, item in pairs(prototype.items_to_place_this or {}) do
        local item_name = type(item) == "table" and item.name or item
        if prototypes.item[item_name] then
          names[item_name] = true
        end
      end
    end
  end
  return names
end

function lab.stock_undergrounds(player)
  local inventory = player.valid and player.get_main_inventory()
  if not inventory then
    return
  end
  for name in pairs(underground_items()) do
    local have = inventory.get_item_count(name)
    if have < UNDERGROUND_STOCK then
      pcall(inventory.insert, { name = name, count = UNDERGROUND_STOCK - have })
    end
  end
end

function lab.unstock_undergrounds(player)
  local inventory = player.valid and player.get_main_inventory()
  if not inventory then
    return
  end
  for name in pairs(underground_items()) do
    local have = inventory.get_item_count(name)
    if have > 0 then
      inventory.remove({ name = name, count = have })
    end
  end
end

-- What of an edit is one player's own way back (where they came from, their force, hand and view), as a record of its own: the edit's fields for
-- the one who opened it, a member's for one who joined it (see lab.switch_in_place, lab.rebuild_session).
local function way_back(record)
  return { original_force = record.original_force, cheat = record.cheat, character = record.character, return_to = record.return_to,
    view = record.view, zoom = record.zoom, held = record.held, controller = record.controller }
end

-- Puts the player back where they were before the lab edit started.
local function return_player(player, session)
  -- (what is the player's own: theirs if they joined an edit, else the session's, which is the first editor's)
  local open = session.members and session.members[player.index] or session
  local function restore_force()
    local original = open.original_force and game.forces[open.original_force]
    if player.valid and original then
      player.force = original
      -- The character is left behind in the editing area's force while the player is a god; it is set too.
      local character = open.character or player.character
      if character and character.valid then
        character.force = original
      end
    end
  end
  restore_force()
  -- Whatever the editing left in the hand is items made out of nothing: it goes away, not into the
  -- character's inventory. Only for a player the edit made a god (see to_god_controller): one who was a god already (sandbox) had the hand and
  -- the underground belts as their own, and the edit neither put the hand away nor stocked the belts; they were taken from them.
  -- (open.controller is god only for a player who was one when the edit began: a session of any save has it)
  local made_god = open.controller ~= defines.controllers.god
  if made_god and player.valid and player.controller_type == defines.controllers.god then
    if player.cursor_stack then
      player.cursor_stack.clear()
    end
    lab.unstock_undergrounds(player)
  end
  local back = open.return_to
  local target = back and game.surfaces[back.surface_index]
  -- Looking through the camera (Show) must end first: a teleport in camera view moves only the
  -- camera, and the character would be left in the editing area with no session open.
  local character = open.character or player.character
  -- The player first moves to the return spot, and the character to the same place, so control is
  -- only handed back when both are on the same surface.
  if player.valid and target then
    player.teleport(back.position, target)
  end
  local held = open.held
  if player.valid and character and character.valid then
    if target then
      character.teleport(back.position, target)
    end
    -- (it could not be killed while parked, see to_god_controller)
    if held and held.destructible ~= nil then
      character.destructible = held.destructible
    end
    if player.controller_type ~= defines.controllers.character then
      player.set_controller({ type = defines.controllers.character, character = character })
    end
  elseif player.valid and open.character ~= nil and player.controller_type ~= defines.controllers.character then
    -- The player had a character, and it is gone (a save from before it was kept safe, or another mod removed it): a new one where the
    -- player comes back, or at the spawn when that place is gone too.
    if not target then
      local nauvis = game.surfaces.nauvis
      player.teleport(player.force.get_spawn_position(nauvis), nauvis)
    end
    pcall(player.create_character)
  end
  -- A player who had no character (god, or the game's map editor) gets that controller back, where they were.
  if player.valid and open.character == nil and open.controller == defines.controllers.editor
      and player.controller_type ~= defines.controllers.editor then
    pcall(player.set_controller, { type = defines.controllers.editor })
  end
  -- A player who opened the edit from the remote view looks through it again, where they were (not at their character).
  local view = open.view
  local view_surface = view and game.surfaces[view.surface_index]
  if player.valid and view_surface and player.character then
    pcall(player.set_controller, { type = defines.controllers.remote, position = view.position, surface = view_surface })
  end
  -- Last, so a teleport or a camera change cannot reset the zoom the player had before.
  if player.valid and open.zoom then
    player.zoom = open.zoom
  end
  if player.valid and open.cheat ~= nil then
    player.cheat_mode = open.cheat
  end
  -- Taking the character back can bring its force along; the player's own is set again last.
  restore_force()
  -- The hand holds again what it held before the editing started: the stack itself, put away when the edit began (see to_god_controller).
  local parked = held and held.parked
  if parked and parked.valid then
    local stack = parked[1]
    if player.valid and stack.valid_for_read then
      if player.cursor_stack and not player.cursor_stack.valid_for_read then
        player.cursor_stack.swap_stack(stack)
      else
        -- (the hand is not free: into the inventory, else on the ground at the player)
        local inserted = player.insert(stack)
        if inserted < stack.count then
          stack.count = stack.count - inserted
          player.surface.spill_item_stack({ position = player.position, stack = stack, force = player.force, allow_belts = false })
        end
      end
    end
    parked.destroy()
  elseif player.valid and held and player.cursor_stack and not player.cursor_stack.valid_for_read then
    -- (a session of a save from before: what it kept of the hand)
    if held.string then
      player.cursor_stack.import_stack(held.string)
    elseif held.count then
      player.cursor_stack.set_stack(held.count)
    end
  end
end

-- The parts standing in the editing area, without the test parts: those are kept apart.
local function capture_parts(lab_surface, force, area)
  local parts = {}
  for _, entry in ipairs(world.capture(lab_surface, force, area)) do
    if not TEST_SET[entry.state.name] then
      parts[#parts + 1] = entry
    end
  end
  return parts
end

-- (tiles and test parts in a fixed order: by place, then by name)
local function by_place(a, b)
  if a.x ~= b.x then return a.x < b.x end
  if a.y ~= b.y then return a.y < b.y end
  return a.name < b.name
end

-- Tiles a player can place (concrete, landfill...) in an area, relative to an origin. Natural ground is not
-- one of them, so a design is not made of the terrain it happened to stand on.
-- (the editing area's own floor and the lab floor it is made from, which nothing places: left out of the search itself. Reading every tile of the
-- area, the floor too, to keep the few laid there took 100 to 200 milliseconds on a large area - at every look whether an edit has changes, so at
-- every step into a design inside and back, in every player's game.)
-- (the names of the tiles a player can place, the same in every game of a save: worked out once)
local placeable_tiles = nil
local function placeable_tile_names(without_floor)
  if not placeable_tiles then
    placeable_tiles = {}
    for name, prototype in pairs(prototypes.tile) do
      local place = prototype.items_to_place_this
      if place and #place > 0 then
        placeable_tiles[#placeable_tiles + 1] = name
      end
    end
    table.sort(placeable_tiles)
  end
  if not without_floor then
    return placeable_tiles
  end
  local floor = {}
  for _, name in ipairs(shared.FLOOR_NAMES) do
    floor[name] = true
  end
  local names = {}
  for _, name in ipairs(placeable_tiles) do
    if not floor[name] then
      names[#names + 1] = name
    end
  end
  return names
end

local function tiles_in(surface_ref, area, origin, without_floor)
  local list = {}
  -- (only the tiles that can be placed, found by the game: every tile of the area was read and its prototype asked, a quarter of a second at each
  -- save of a design)
  local names = placeable_tile_names(without_floor)
  if #names == 0 then
    return list
  end
  for _, tile in ipairs(surface_ref.find_tiles_filtered({ area = area, name = names })) do
    list[#list + 1] = { name = tile.name, x = tile.position.x - origin.x, y = tile.position.y - origin.y }
  end
  table.sort(list, by_place)
  return list
end

local function tiles_key(list)
  local keys = {}
  for _, tile in ipairs(list or {}) do
    keys[#keys + 1] = tile.name .. "@" .. tile.x .. "," .. tile.y
  end
  return table.concat(keys, "|")
end

-- How many placeable tiles an area holds.
function lab.tile_count(surface_ref, area)
  return #tiles_in(surface_ref, area, { x = 0, y = 0 })
end

-- The test parts standing in the editing area, as data relative to the slot.
local function test_parts_in(lab_surface, origin)
  local list = {}
  local found = lab_surface.find_entities_filtered({
    area = shared.area_at(origin),
    name = test_names(),
  })
  for _, entity in ipairs(found) do
    if entity.valid then
      list[#list + 1] = read_test_part(entity, origin)
    end
  end
  table.sort(list, by_place)
  return list
end

local function next_element_id()
  storage.lb.element_counter = (storage.lb.element_counter or 0) + 1
  return "e" .. storage.lb.element_counter
end

-- Element ids are reused for parts that are still at the same place: the previous elements are indexed once by name and place (a design of tens of
-- thousands of parts took minutes to save when each part looked through all of them).
local function reuse_finder(previous)
  local index = {}
  local function key(name, x, y)
    return name .. "|" .. math.floor(x * 100 + 0.5) .. "|" .. math.floor(y * 100 + 0.5)
  end
  for element_id, old in pairs(previous) do
    local k = key(old.name, old.position.x, old.position.y)
    -- (the smallest id of those at one place, so that the choice does not depend on the order of a table)
    if index[k] == nil or element_id < index[k] then
      index[k] = element_id
    end
  end
  return function(element_state)
    return index[key(element_state.name, element_state.position.x, element_state.position.y)]
  end
end

-- Ends an editing session whose player has left the game: the slot is emptied and the
-- session dropped, so the design is not left locked.
function lab.abandon(player_index)
  local root = state_root()
  local open = root.open[player_index]
  if not open then
    return
  end
  local leaving = game.get_player(player_index)
  -- (others in the same edit go on in it: only the last one out empties the area)
  local last = not others_in(root, player_index, open)
  if last then
    clear_area(surface(), open.origin)
  end
  -- The character goes back to where the edit started, leaving camera view first, so the player
  -- does not rejoin stranded on the editing ground.
  -- (guarded: a player the game no longer has connected may refuse some of it, and the session is closed all the same)
  if leaving and leaving.valid then
    local ok, message = pcall(return_player, leaving, open)
    if not ok then
      log("living-blueprints: bringing a player back from an edit that ended without them: " .. tostring(message))
    end
  end
  close_session(root, player_index)
  if last then
    lab.drop_unsaved_new(open.definition)
  end
end

-- The players in the edit of a design, by index.
function lab.participants(definition_id)
  local list = {}
  for index, open in pairs(state_root().open) do
    if open.definition == definition_id then
      list[#list + 1] = index
    end
  end
  table.sort(list)
  return list
end

-- Whether someone else is in the same edit as the player.
function lab.others_present(player)
  local root = state_root()
  local open = root.open[player.index]
  return open ~= nil and others_in(root, player.index, open)
end

-- A player found on the editor force with no edit open (an edit that ended while they were away) goes back to their own force.
function lab.restore_force(player)
  if player.force.name == EDITOR_FORCE and not state_root().open[player.index] then
    local origin = storage.lb.editor_origin and storage.lb.editor_origin[player.index]
    player.force = game.forces[origin or "player"] or game.forces.player
  end
end

-- The force a player belongs to outside the editor (in it they are on the editor's own force).
function lab.home_force(player)
  if player.force.name == EDITOR_FORCE then
    local origin = storage.lb.editor_origin and storage.lb.editor_origin[player.index]
    return game.forces[origin or "player"] or game.forces.player
  end
  return player.force
end

function lab.open_for(player)
  local open = state_root().open[player.index]
  return open and open.definition or nil
end

shared.others_in = others_in
shared.close_session = close_session
shared.return_player = return_player
shared.way_back = way_back
shared.capture_parts = capture_parts
shared.tiles_in = tiles_in
shared.tiles_key = tiles_key
shared.test_parts_in = test_parts_in
shared.next_element_id = next_element_id
shared.reuse_finder = reuse_finder

-- In the editing area E is the item picker's key. The game itself would open the character's window for it as well, which the picker then
-- replaced: in a game with a server the window is opened on the player's own computer at once and taken away only when the server's answer
-- comes, so it was seen, and a quick run of presses could leave it standing. So while the player is in the editing area the game is not let open
-- it: the player is in a permission group like their own but for that one action, and back in their own group outside.
local EDITOR_GROUP = "lb-editing-area"

local function editor_group_for(base)
  local name = EDITOR_GROUP .. (base and base.name ~= "Default" and (":" .. base.name) or "")
  local group = game.permissions.get_group(name)
  if not group then
    group = game.permissions.create_group(name)
    if not group then
      return nil
    end
  end
  -- (the same as the player's own group, kept so when that one changes)
  for _, action in pairs(defines.input_action) do
    local allowed = (not base) or base.allows_action(action)
    if action == defines.input_action.open_character_gui then
      allowed = false
    end
    if group.allows_action(action) ~= allowed then
      group.set_allows_action(action, allowed)
    end
  end
  return group
end

-- The editing area's groups made like their players' own again (after the game or a mod changed, an admin's group may allow other things now).
-- (A note for whoever takes the mod out: a player in the editing area at that moment stays in its group, which only lacks opening the character's
-- window; /permissions puts them back.)
function lab.refresh_key_groups()
  -- (each of the editing area's groups once, made from the group its name says: "lb-editing-area:Admins" from Admins, the plain one from Default)
  for _, group in pairs(game.permissions.groups) do
    if group.name:sub(1, #EDITOR_GROUP) == EDITOR_GROUP then
      local base_name = group.name:match("^" .. EDITOR_GROUP:gsub("%-", "%%-") .. ":(.+)$")
      -- (the plain one is made from Default: without a group to copy it allowed every action, admin ones too, after every update of the game or
      -- a mod; and one whose own group is gone takes what Default allows)
      local base = base_name and game.permissions.get_group(base_name) or nil
      if not base then
        base = game.permissions.get_group("Default")
      end
      local ok, err = pcall(editor_group_for, base)
      if not ok then
        log("living-blueprints: the editing area's permission group " .. group.name .. " could not be made again: " .. tostring(err))
      end
    end
  end
end

-- A group of the game changed by an admin (/permissions) while a player of it is in the editing area: that player's copy of it follows.
function lab.permission_group_edited(event)
  local group = event.group
  if not (group and group.valid) or group.name:sub(1, #EDITOR_GROUP) == EDITOR_GROUP then
    return
  end
  -- (the game names the kinds of change with dashes: "add-permission"; with underscores, as this compared them first, none ever matched)
  if event.type == "rename" and event.old_name then
    -- A group renamed while its players are in the editing area: they go back to it by its new name, and its copy is named after it.
    for index, own in pairs(storage.lb.own_group or {}) do
      if own == event.old_name then
        storage.lb.own_group[index] = group.name
      end
    end
    local old_copy = game.permissions.get_group(EDITOR_GROUP .. ":" .. event.old_name)
    if old_copy and group.name ~= "Default" then
      -- (in a guard: a group of the new name left from before would make the game refuse the name, and an error here stops every player's game)
      local ok = pcall(function() old_copy.name = EDITOR_GROUP .. ":" .. group.name end)
      if not ok then
        pcall(editor_group_for, group)
      end
    end
    return
  end
  if event.type == "add-permission" or event.type == "remove-permission" or event.type == "enable-all" or event.type == "disable-all" then
    local copy = game.permissions.get_group(EDITOR_GROUP .. (group.name ~= "Default" and (":" .. group.name) or ""))
    if copy then
      pcall(editor_group_for, group)
    end
  end
end

function lab.sync_key_permissions(player)
  if not (player and player.valid) then
    return
  end
  storage.lb.own_group = storage.lb.own_group or {}
  local current = player.permission_group
  local ours = current and current.name:sub(1, #EDITOR_GROUP) == EDITOR_GROUP
  local inside = lab.player_in_area(player)
  if inside and not ours then
    local ok, group = pcall(editor_group_for, current)
    if ok and group then
      storage.lb.own_group[player.index] = current and current.name or false
      group.add_player(player)
    end
  elseif not inside and ours then
    local own = storage.lb.own_group[player.index]
    local back = own and game.permissions.get_group(own) or game.permissions.get_group("Default")
    if back then
      back.add_player(player)
    end
    storage.lb.own_group[player.index] = nil
  end
end
