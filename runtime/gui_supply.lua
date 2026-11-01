-- The windows of the supply and of the infinity pipe, which have none in the game: a few slots to choose what they put
-- out. They open with the key that opens an object's window (see the "lb-open-object" input in control.lua).
local shared = require("runtime.gui_shared")
local gui, open_window, destroy, title_bar, dialog_content, muted = shared.gui, shared.open_window, shared.destroy, shared.title_bar, shared.dialog_content, shared.muted
local supply = require("runtime.supply")

local SUPPLY_WINDOW = "lb-supply-window"
local PIPE_WINDOW = "lb-pipe-window"
local LANE_SLOTS = 3

local function remember(player, entity)
  storage.lb.object_open = storage.lb.object_open or {}
  storage.lb.object_open[player.index] = entity
end

-- A row of slots under a heading.
local function lane_row(parent, caption, prefix, items)
  parent.add({ type = "label", caption = caption, style = "caption_label" })
  local deep = parent.add({ type = "frame", style = "slot_button_deep_frame" })
  local row = deep.add({ type = "flow", direction = "horizontal" })
  row.style.horizontal_spacing = 0
  for slot = 1, LANE_SLOTS do
    row.add({ type = "choose-elem-button", name = prefix .. slot, elem_type = "item", item = items[slot] and items[slot].name,
      style = "slot_button" })
  end
end

-- Opens the window of a supply or an infinity pipe: the item for each lane, or the fluid.
function gui.open_object_window(player, entity)
  destroy(player, SUPPLY_WINDOW)
  destroy(player, PIPE_WINDOW)
  if not (entity and entity.valid) then
    return
  end
  local name = entity.name == supply.NAME and SUPPLY_WINDOW or PIPE_WINDOW
  local frame = player.gui.screen.add({ type = "frame", name = name, direction = "vertical" })
  frame.auto_center = true
  title_bar(frame, { "entity-name." .. entity.name })
  open_window(player, frame)
  local inner = dialog_content(frame)
  if entity.name == supply.NAME then
    local items = supply.read(entity)
    lane_row(inner, { "lb.supply-left" }, "lb-supply-L", items.left)
    local right = inner.add({ type = "flow", direction = "vertical" })
    right.style.top_margin = 8
    lane_row(right, { "lb.supply-right" }, "lb-supply-R", items.right)
    muted(inner.add({ type = "label", caption = { "lb.supply-hint" } })).style.single_line = false
  else
    inner.add({ type = "label", caption = { "lb.pipe-fluid" }, style = "caption_label" })
    local deep = inner.add({ type = "frame", style = "slot_button_deep_frame" })
    deep.add({ type = "choose-elem-button", name = "lb-pipe-fluid", elem_type = "fluid", fluid = supply.pipe_fluid(entity),
      style = "slot_button" })
    muted(inner.add({ type = "label", caption = { "lb.pipe-hint" } })).style.single_line = false
  end
  remember(player, entity)
end

-- A slot of one of the windows was changed: what the part puts out follows.
function gui.object_changed(player, element)
  local entity = storage.lb.object_open and storage.lb.object_open[player.index]
  if not (entity and entity.valid) then
    return
  end
  if element.name == "lb-pipe-fluid" then
    supply.set_pipe_fluid(entity, element.elem_value)
    return
  end
  local frame = player.gui.screen[SUPPLY_WINDOW]
  if not frame then
    return
  end
  local left, right = {}, {}
  for _, side in ipairs({ { "L", left }, { "R", right } }) do
    for slot = 1, LANE_SLOTS do
      local button = shared.find_named(frame, "lb-supply-" .. side[1] .. slot)[1]
      if button and button.elem_value then
        side[2][#side[2] + 1] = button.elem_value
      end
    end
  end
  supply.configure(entity, left, right)
end
