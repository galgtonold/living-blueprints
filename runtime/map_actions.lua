-- Clicks on the buttons drawn next to the placements in the map (see runtime/map.lua).
local map = require("runtime.map")

local map_actions = {}

local PANEL = "lb-ma-panel"

-- Windows of the mod that stay on screen without being a dialog: they never take the map's clicks away.
local PERSISTENT = { ["lb-banner"] = true, ["lb-toolbar"] = true, ["lb-return"] = true }

-- Whether a dialog is open, the mod's own or one of the game's (inventory, blueprint library, a chest...).
-- While one is, a click is for the dialog and the map's buttons are ignored.
function map_actions.dialog_open(player)
  -- The editing banner is "opened" for Escape's sake, but it is not a dialog: the buttons around the parts still work.
  local opened = player.opened
  if opened ~= nil and not (opened.object_name == "LuaGuiElement" and PERSISTENT[opened.name]) then
    return true
  end
  for _, child in pairs(player.gui.screen.children) do
    if child.name:sub(1, 3) == "lb-" and not PERSISTENT[child.name] then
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
    return false
  end
  press(player, { name = button.action, tags = button.tags, valid = true })
  return true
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
