-- Clicks on the buttons drawn next to the placements in the map (see runtime/map.lua).
local map = require("runtime.map")
local gui = require("runtime.gui")

local map_actions = {}

local PANEL = "lb-ma-panel"

-- Windows of the mod that stay on screen without being a dialog: they never take the map's clicks away.
-- (and the window about a placement, see map.show_info: it shows while the mouse points at a name or a button, and must not keep that button from
-- being clicked)
local PERSISTENT = { ["lb-banner"] = true, ["lb-toolbar"] = true, ["lb-return"] = true, ["lb-merge-part"] = true, ["lb-undo-bar"] = true,
  ["lb-bind-strip"] = true, ["lb-map-info"] = true }
-- Windows that are opened (Escape closes them) but are a report beside the work, not a dialog: the buttons around the parts work while they are
-- open, outside the window (see under_window).
local BESIDE = { ["lb-dashboard"] = true }

-- Whether a dialog is open, the mod's own or one of the game's (inventory, blueprint library, a chest...).
-- While one is, a click is for the dialog and the map's buttons are ignored.
function map_actions.dialog_open(player)
  -- The editing banner is "opened" for Escape's sake, but it is not a dialog: the buttons around the parts still work.
  local opened = player.opened
  if opened ~= nil and not (opened.object_name == "LuaGuiElement" and (PERSISTENT[opened.name] or BESIDE[opened.name])) then
    return true
  end
  -- (the player's own inventory and some other windows of the game have nothing as `opened`, but a kind of window)
  if opened == nil and player.opened_gui_type ~= nil and player.opened_gui_type ~= defines.gui_type.none then
    return true
  end
  for _, child in pairs(player.gui.screen.children) do
    -- (A window that is only hidden, like the item picker kept for its next use, is no dialog.)
    if child.visible and child.name:sub(1, 3) == "lb-" and not PERSISTENT[child.name] and not BESIDE[child.name] then
      return true
    end
  end
  return false
end

-- Whether a click at a map position lands on a window of the mod that stays over the game (the editing panel at the left, the visual merge): such a
-- window takes the click away from what is drawn behind it, which the game itself does not tell. The place on the screen is worked out from the view
-- (the player's place and zoom); the windows are taken a little larger than they are, as it is only about what is behind them.
local MERGE_BASE_WIDTH, MERGE_BASE_HEIGHT, MERGE_ROW = 3 * 230 + 90, 540, 70

function map_actions.under_window(player, position)
  local banner = player.gui.screen["lb-banner"]
  local merge = player.gui.screen["lb-merge-part"]
  local report = player.gui.screen["lb-dashboard"]
  if not ((banner and banner.visible) or (merge and merge.visible) or (report and report.visible)) then
    return false
  end
  local resolution, scale, zoom = player.display_resolution, player.display_scale or 1, player.zoom or 1
  local centre = player.position
  local sx = resolution.width / 2 + (position.x - centre.x) * 32 * zoom
  local sy = resolution.height / 2 + (position.y - centre.y) * 32 * zoom
  if banner and banner.visible and sx >= 0 and sx <= 400 * scale then
    return true
  end
  -- (the report: where it was put and the size it was made, see gui.open_dashboard)
  -- (where it is now: it can be dragged)
  local box = report and report.visible and report.tags and report.tags.box
  local at = box and report.location
  if at and sx >= at.x and sx <= at.x + box.width and sy >= at.y and sy <= at.y + box.height then
    return true
  end
  if merge and merge.visible then
    local at = merge.location
    local session = storage.lb.merge_part and storage.lb.merge_part[player.index]
    local rows = session and #session.group or 1
    if at and sx >= at.x and sx <= at.x + MERGE_BASE_WIDTH * scale and sy >= at.y and sy <= at.y + (MERGE_BASE_HEIGHT + MERGE_ROW * rows) * scale then
      return true
    end
  end
  return false
end

local function corner_armed(player)
  return storage.lb.snap_corner and storage.lb.snap_corner[player.index] and player.surface.name == "linked-blueprints-lab" or false
end

-- The button a click at a position would press right now (nothing of the mod's dialogs open, nothing in the hand in the game view), or nil: the click is
-- then the button's, and the building under it is not to be selected or opened by it.
function map_actions.claims(player, position)
  if not position then
    return nil
  end
  if not map.in_map(player) and (player.cursor_stack and player.cursor_stack.valid_for_read or player.cursor_record or player.cursor_ghost) then
    return nil
  end
  if map_actions.dialog_open(player) or map_actions.under_window(player, position) then
    return nil
  end
  -- (while the grid's "Set corner" waits for a click in the editing area, any click there is its, on a building or a ghost too)
  if corner_armed(player) then
    return { action = "lb-snap-corner-set" }
  end
  return map.button_at(player, position)
end

-- Turns a click on the map or in the game view into the button's action. Returns true when a button was hit.
function map_actions.click(player, position, press, dialog_before)
  if not position then
    return false
  end
  -- In the game view a click with something in the hand is a build or a placement, never a button.
  if not map.in_map(player) and (player.cursor_stack and player.cursor_stack.valid_for_read
      or player.cursor_record or player.cursor_ghost) then
    return false
  end
  -- (a window that stays over the game, like the editing panel, is clicked first: what it covers gets no click through it)
  if map_actions.under_window(player, position) then
    return false
  end
  local button = map.button_at(player, position)
  -- A click while the grid's "Set corner" waits for one, in the editing area: on a building or a ghost too (its window, opened by the same click, is
  -- closed again). Not when a window was open before the click.
  if not button and corner_armed(player) and not dialog_before then
    if player.opened_gui_type == defines.gui_type.entity then
      player.opened = nil
    end
    if not map_actions.dialog_open(player) then
      press(player, { name = "lb-snap-corner-set", tags = { x = position.x, y = position.y }, valid = true })
      return true
    end
  end
  -- (a dialog of the mod over the game is clicked first; the window of a building that the very click on a button opened is none: it is closed)
  if map_actions.dialog_open(player) then
    if button and dialog_before == false and player.opened_gui_type == defines.gui_type.entity then
      player.opened = nil
      if map_actions.dialog_open(player) then
        return false
      end
    else
      return false
    end
  end
  -- A button is drawn over what is under it, so it is what the click is for, not the building beneath it (which the game opens at the same click: its
  -- window is closed again below). Anywhere else, what is under the cursor is clicked first.
  -- (with something in the hand a click on a building is for the building, button or not)
  local holding = player.cursor_stack and player.cursor_stack.valid_for_read or player.cursor_record ~= nil or player.cursor_ghost ~= nil
  if (not button or holding) and player.selected and player.selected.valid then
    return false
  end
  if not button then
    return false
  end
  press(player, { name = button.action, tags = button.tags, valid = true })
  -- (the building under the button opened its own window at the same click: not wanted)
  if player.opened_gui_type == defines.gui_type.entity then
    player.opened = nil
  end
  return true
end

-- A click on a dialog's button can raise the map's click as well, in either order, and a dialog that the click closes
-- would no longer be open when the map's click is looked at. So the map's click waits a moment, and is dropped when a
-- click on a window was made in the same tick.
function map_actions.note_gui_click(player_index, tick)
  storage.lb.gui_click_tick = storage.lb.gui_click_tick or {}
  storage.lb.gui_click_tick[player_index] = tick
end

function map_actions.queue(player, position, tick)
  if not position then
    return
  end
  -- What is under the cursor now is what the click is for; it is looked at with the click's own position later.
  -- (not blocked when it is on one of the mod's buttons: they are drawn over buildings)
  local armed = storage.lb.snap_corner and storage.lb.snap_corner[player.index]
  local holding = player.cursor_stack and player.cursor_stack.valid_for_read or player.cursor_record ~= nil or player.cursor_ghost ~= nil
  local blocked = player.selected ~= nil and player.selected.valid and (map.button_at(player, position) == nil or holding) and not armed
  storage.lb.map_clicks = storage.lb.map_clicks or {}
  table.insert(storage.lb.map_clicks, { player_index = player.index, position = { x = position.x, y = position.y },
    tick = tick, blocked = blocked, dialog_before = map_actions.dialog_open(player) })
end

-- A click on a part that is ringed for a conflict opens the visual merge of it. The part's own window may open as well
-- (a machine), so this is looked at whatever is selected; any window of the mod other than the merge itself gets
-- the click instead.
function map_actions.conflict_click(player, position)
  if not position or player.surface.name == "linked-blueprints-lab" then
    return false
  end
  if not map.in_map(player) and (player.cursor_stack and player.cursor_stack.valid_for_read or player.cursor_record or player.cursor_ghost) then
    return false
  end
  for _, child in pairs(player.gui.screen.children) do
    if child.visible and child.name:sub(1, 3) == "lb-" and not PERSISTENT[child.name] and child.name ~= "lb-frame" and child.name ~= "lb-panel" then
      return false
    end
  end
  -- The small button next to a conflicted part, in the game view and in the map.
  local button = map.button_at(player, position)
  if button and button.action == "lb-merge-part-open" then
    gui.build_merge_part(player, button.tags.instance, button.tags.element)
    return true
  end
  if map.in_map(player) then
    return false
  end
  local instance, item = gui.conflict_at(player, position)
  if not instance then
    return false
  end
  gui.build_merge_part(player, instance.id, item.element_id)
  return true
end

function map_actions.flush(tick, press)
  local queue = storage.lb.map_clicks
  if not queue or #queue == 0 then
    return
  end
  storage.lb.map_clicks = {}
  for _, entry in ipairs(queue) do
    local player = game.get_player(entry.player_index)
    local clicked = storage.lb.gui_click_tick and storage.lb.gui_click_tick[entry.player_index]
    if player and player.valid and not (clicked and clicked >= entry.tick) then
      if not map_actions.conflict_click(player, entry.position) and not entry.blocked then
        map_actions.click(player, entry.position, press, entry.dialog_before)
      end
    end
  end
end

-- Removes the floating panel an earlier version left on screen, and redraws the boxes when a
-- player enters or leaves the map, since the buttons are drawn only while it is open.
function map_actions.refresh()
  storage.lb.map_mode = storage.lb.map_mode or {}
  -- The drawings are kept in the save, so after a load or an update they are the old ones until redrawn.
  local changed = storage.lb.drawn_version ~= map.VERSION
  storage.lb.drawn_version = map.VERSION
  for _, player in pairs(game.players) do
    if player.valid and player.gui.screen[PANEL] then
      player.gui.screen[PANEL].destroy()
    end
    if player.valid and player.connected then
      local in_map = map.in_map(player)
      if (storage.lb.map_mode[player.index] or false) ~= in_map then
        storage.lb.map_mode[player.index] = in_map
        changed = true
      end
    end
  end
  if changed then
    map.refresh()
  end
end

return map_actions
