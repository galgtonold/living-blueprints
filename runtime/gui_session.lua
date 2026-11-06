local shared = require("runtime.gui_shared")
local instances, library, map, expand, gui = shared.instances, shared.library, shared.map, shared.expand, shared.gui
local PICKER, FRAME = shared.PICKER, shared.FRAME

-- Ctrl+F: the search field of the window on top (the item picker, else the main window's designs list) opens.
function gui.focus_search(player)
  for _, entry in ipairs({ { PICKER, "lb-picker-search" }, { FRAME, "lb-design-search" } }) do
    local frame = player.gui.screen[entry[1]]
    if frame and frame.visible and shared.find_named(frame, entry[2])[1] then
      shared.open_search(frame, entry[2])
      return
    end
  end
end

function gui.escape_search(player, frame)
  return shared.escape_search(player, frame)
end

-- The map overlay is each player's own choice.
function gui.set_overlay(player, state)
  map.set(player, state)
end

-- After a confirmation closes (by Cancel, Escape or its X), the window underneath is the one
-- Escape closes again. Escape goes to the nearest window beneath the closed one that is still open. Windows that
-- were closed in the meantime are skipped, so Escape never points at a window that is gone.
function gui.restore_under(player)
  local stack = storage.lb.stack and storage.lb.stack[player.index] or {}
  while #stack > 0 do
    local name = table.remove(stack)
    local element = player.gui.screen[name]
    if element then
      storage.lb.top = storage.lb.top or {}
      storage.lb.top[player.index] = name
      player.opened = element
      return
    end
  end
  if storage.lb.top then
    storage.lb.top[player.index] = nil
  end
end

-- An editing area that was being opened a few steps at a time is open, or could not be (see open_for_editing).
function gui.opened(player, ok, reason)
  return shared.opened(player, ok, reason)
end

-- A design that was being saved a few steps at a time has been saved, or could not be (see commit_edit_waiting): the rest of the Save button.
function gui.committed(player, summary, reason)
  if shared.after_commit(player, summary, reason) then
    shared.resume_parent(player)
  end
end

-- A wiring up that was done in steps has ended.
function gui.wired(player, report)
  shared.after_wire(player, report)
end

function gui.on_join(player)
  -- Rebuilt only when an edit is still open (a session can survive a host restart).
  gui.build_banner(player)
end

-- Opens the panel for the tracked placements inside an area (used by the selection tool).
function gui.show_selection(player, area)
  local inside = {}
  local definitions = library.read_all()
  for _, instance in ipairs(instances.sorted()) do
    if definitions[instance.definition] and instance.surface_index == player.surface.index then
      local placed = expand.instance_elements(definitions, instance.definition, instances.transform(instance))
      for _, state_value in pairs(placed) do
        if state_value.position.x >= area.left_top.x and state_value.position.x <= area.right_bottom.x
          and state_value.position.y >= area.left_top.y and state_value.position.y <= area.right_bottom.y then
          inside[#inside + 1] = instance
          break
        end
      end
    end
  end
  if #inside == 0 then
    return false
  end
  storage.lb.panel = storage.lb.panel or {}
  local ids = {}
  for _, instance in ipairs(inside) do
    ids[#ids + 1] = instance.id
  end
  storage.lb.panel[player.index] = ids
  gui.build_panel(player, inside)
  return true
end
