-- The selection tool's behaviour. Control.lua calls these from the selection events;
-- tests call them directly, since the real selection needs a player at the mouse.
local gui = require("runtime.gui")
local lab = require("runtime.lab")
local adopt = require("runtime.adopt")

local tool = {}

tool.ITEM = "lb-selection-tool"

-- Plain select: show the placements inside the area; where there are none, the buildings in it
-- become a new design. (Alt-select is taken by the Factoriopedia on many setups, so it is not needed.)
function tool.select(player, area)
  -- In the editing area a selection turns the parts in it into a design of their own.
  if player.surface.name == lab.surface_name() then
    return tool.alt_select(player, area)
  end
  if gui.show_selection(player, area) then
    return
  end
  tool.alt_select(player, area)
end

-- The binding tool: the parts in the area are bound to (or, with `release`, let go of) the parameter the player armed.
function tool.bind(player, area, release)
  if not lab.open_for(player) then
    return
  end
  local before = lab.snapshot_params(player)
  local done, skipped = lab.bind_area(player, area, release)
  -- (in the game's undo queue only: a bar for every box drawn would be in the way)
  if before and done > 0 then
    gui.offer_undo(player, { release and "lb.undo-param-released" or "lb.undo-param-bound" }, "params", before, true)
  end
  if done == 0 and skipped == 0 then
    player.print({ "", { "lb.prefix" }, " ", { "lb.bind-nothing" } })
  elseif release then
    player.print({ "", { "lb.prefix" }, " ", { "lb.bind-released", done } })
  else
    local armed = lab.armed_binding(player)
    local sets, whens = 0, 0
    if armed then
      sets, whens = lab.param_uses(player, armed.param)
    end
    player.print({ "", { "lb.prefix" }, " ", { "lb.bind-done", done, skipped, sets + whens } })
  end
  gui.refresh_params_editor(player)
  gui.update_bind_strip(player)
end

-- Alt-select: name a new design from the area.
function tool.alt_select(player, area)
  -- In the editing area the selected parts become a new design inside the one being edited.
  if player.surface.name == lab.surface_name() then
    local result = adopt.extract_in_lab(player, area)
    player.print({ "", { "lb.prefix" }, " ", result.key and { "lb." .. result.key, result.name } or { "lb.msg-not-in-editor" } })
    return
  end
  gui.build_capture(player, area)
end

return tool
