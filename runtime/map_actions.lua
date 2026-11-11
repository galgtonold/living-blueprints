-- Clicks on the buttons drawn next to the placements in the map (see runtime/map.lua).
local map = require("runtime.map")
local gui = require("runtime.gui")

local map_actions = {}

local PANEL = "lb-ma-panel"

-- Windows of the mod that stay on screen without being a dialog: they never take the map's clicks away.
local PERSISTENT = { ["lb-banner"] = true, ["lb-toolbar"] = true, ["lb-return"] = true, ["lb-merge-part"] = true, ["lb-undo-bar"] = true,
  ["lb-bind-strip"] = true }

-- Whether a dialog is open, the mod's own or one of the game's (inventory, blueprint library, a chest...).
-- While one is, a click is for the dialog and the map's buttons are ignored.
function map_actions.dialog_open(player)
  -- The editing banner is "opened" for Escape's sake, but it is not a dialog: the buttons around the parts still work.
  local opened = player.opened
  if opened ~= nil and not (opened.object_name == "LuaGuiElement" and PERSISTENT[opened.name]) then
    return true
  end
  for _, child in pairs(player.gui.screen.children) do
    -- (A window that is only hidden, like the item picker kept for its next use, is no dialog.)
    if child.visible and child.name:sub(1, 3) == "lb-" and not PERSISTENT[child.name] then
      return true
    end
  end
  return false
end

-- Turns a click on the map or in the game view into the button's action. Returns true when a button was hit.
function map_actions.click(player, position, press)
  if not position then
    return false
  end
  -- In the game view a click with something in the hand is a build or a placement, never a button.
  if not map.in_map(player) and (player.cursor_stack and player.cursor_stack.valid_for_read
      or player.cursor_record or player.cursor_ghost) then
    return false
  end
  -- The buttons come last: anything else under the cursor (an entity, one of the mod's dialogs) is clicked first.
  if player.selected and player.selected.valid then
    return false
  end
  if map_actions.dialog_open(player) then
    return false
  end
  local button = map.button_at(player, position)
  if not button then
    -- (a click while the grid's "Set corner" waits for one, in the editing area)
    if storage.lb.snap_corner and storage.lb.snap_corner[player.index] and player.surface.name == "linked-blueprints-lab" then
      press(player, { name = "lb-snap-corner-set", tags = { x = position.x, y = position.y }, valid = true })
      return true
    end
    return false
  end
  press(player, { name = button.action, tags = button.tags, valid = true })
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
  local blocked = player.selected ~= nil and player.selected.valid
  storage.lb.map_clicks = storage.lb.map_clicks or {}
  table.insert(storage.lb.map_clicks, { player_index = player.index, position = { x = position.x, y = position.y },
    tick = tick, blocked = blocked })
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
        map_actions.click(player, entry.position, press)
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
