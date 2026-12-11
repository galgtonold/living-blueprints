-- The selection tool's behaviour. Control.lua calls these from the selection events;
-- tests call them directly, since the real selection needs a player at the mouse.
local gui = require("runtime.gui")
local lab = require("runtime.lab")
local adopt = require("runtime.placements.adopt")

local tool = {}

tool.ITEM = "lb-selection-tool"

-- Plain select: the buildings in the area become a new design, whether or not they belong to a placement, and nothing selected opens an empty
-- one (a quick way to start a design). (Alt-select is taken by the Factoriopedia on many setups, so it is not needed.)
function tool.select(player, area)
  tool.alt_select(player, area)
end

-- The binding tool: the parts in the area are bound to (or, with `release`, let go of) the parameter the player armed.
function tool.bind(player, area, release)
  if not lab.open_for(player) then
    return
  end
  local before = lab.snapshot_params(player)
  local done, skipped, chests = lab.bind_area(player, area, release)
  -- (in the game's undo queue only: a bar for every box drawn would be in the way)
  if before and done > 0 then
    gui.offer_undo(player, { release and "lb.undo-param-released" or "lb.undo-param-bound" }, "params", before)
  end
  if chests and #chests > 0 and done == 0 then
    -- (requester chests in the box of a recipe parameter: they make no recipe; their own window says what each slot asks for, and offers
    -- parameters for the recipe's ingredients)
    gui.print_message(player, { "lb.bind-requester-hint" }, "warn")
  elseif done == 0 and skipped == 0 then
    gui.print_message(player, { "lb.bind-nothing" }, "warn")
  elseif release then
    gui.notify(player, { "lb.bind-released", done })
  else
    local armed = lab.armed_binding(player)
    local sets, whens = 0, 0
    if armed then
      sets, whens = lab.param_uses(player, armed.param)
    end
    gui.notify(player, { "lb.bind-done", done, skipped, sets + whens })
  end
  gui.refresh_params_editor(player)
  gui.update_bind_strip(player)
end

-- Alt-select: name a new design from the area.
function tool.alt_select(player, area)
  -- In the editing area the selected parts become a new design inside the one being edited.
  if player.surface.name == lab.surface_name() then
    local result = adopt.extract_in_lab(player, area)
    -- (done: a few words at the cursor; refused: said as a refusal, see gui.say)
    if result.key == "msg-extracted" then
      gui.notify(player, { "lb.msg-extracted", result.name })
    else
      gui.say(player, result.key or "msg-not-in-editor")
    end
    return
  end
  gui.build_capture(player, area)
end

return tool
