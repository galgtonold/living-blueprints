-- A small window with a bar at the top of a player's screen for work that takes a while (an editing area being opened, say).
local progress = {}

local FRAME = "lb-progress"

function progress.show(player, caption, fraction)
  if not (player and player.valid) then
    return
  end
  local frame = player.gui.screen[FRAME]
  if not frame then
    frame = player.gui.screen.add({ type = "frame", name = FRAME, direction = "vertical" })
    local width = player.display_resolution.width / (player.display_scale or 1)
    frame.location = { x = math.max(0, width / 2 - 170), y = 70 }
    frame.add({ type = "label", name = "what" })
    local bar = frame.add({ type = "progressbar", name = "bar", value = 0 })
    bar.style.horizontally_stretchable = true
    bar.style.minimal_width = 320
  end
  frame.what.caption = caption
  frame.bar.value = math.max(0, math.min(1, fraction or 0))
end

function progress.hide(player)
  local frame = player and player.valid and player.gui.screen[FRAME]
  if frame then
    frame.destroy()
  end
end

return progress
