-- The windows of the supply and of the infinity pipe, which have none in the game: a few slots to choose what they put
-- out. They open with the key that opens an object's window (see the "lb-open-object" input in control.lua).
local shared = require("runtime.gui_shared")
local gui, open_window, destroy, title_bar = shared.gui, shared.open_window, shared.destroy, shared.title_bar
local supply = require("runtime.supply")

local SUPPLY_WINDOW = "lb-supply-window"
local PIPE_WINDOW = "lb-pipe-window"
local LANE_SLOTS = 1

local function remember(player, entity)
  storage.lb.object_open = storage.lb.object_open or {}
  storage.lb.object_open[player.index] = entity
end

-- Like the windows of the game's own machines: the status under the title, the picture of the part, then its settings.
local function entity_frame(frame, entity)
  local inner = frame.add({ type = "frame", style = "inside_shallow_frame", direction = "vertical" })
  local status = inner.add({ type = "frame", style = "subheader_frame" })
  status.style.horizontally_stretchable = true
  local flow = status.add({ type = "flow", direction = "horizontal" })
  flow.style.vertical_align = "center"
  flow.style.horizontal_spacing = 8
  flow.add({ type = "sprite", sprite = "utility/status_working" })
  flow.add({ type = "label", caption = { "entity-status.working" } })
  local body = inner.add({ type = "flow", direction = "vertical" })
  body.style.padding = 12
  body.style.horizontal_align = "center"
  body.style.vertical_spacing = 8
  local preview = body.add({ type = "entity-preview", style = "wide_entity_button" })
  preview.entity = entity
  preview.style.height = 96
  preview.style.horizontally_stretchable = true
  return body
end

-- One slot with its caption above it.
local function labelled_slot(parent, caption, button)
  local column = parent.add({ type = "flow", direction = "vertical" })
  column.style.horizontal_align = "center"
  column.add({ type = "label", caption = caption })
  local deep = column.add({ type = "frame", style = "slot_button_deep_frame" })
  button.style = "slot_button"
  deep.add(button)
  return column
end

local DRILL_PANEL = "lb-drill-panel"

-- A panel beside the window of a mining drill (which stays as it is, for its statistics and modules): the resource under it.
function gui.open_drill_panel(player, entity)
  local old = player.gui.relative[DRILL_PANEL]
  if old then
    old.destroy()
  end
  if not (entity and entity.valid) then
    return
  end
  local frame = player.gui.relative.add({ type = "frame", name = DRILL_PANEL, direction = "vertical",
    caption = { "lb.drill-title" }, anchor = { gui = defines.relative_gui_type.mining_drill_gui,
      position = defines.relative_gui_position.right } })
  -- As the game's own side panels (the circuit connection): a gray subheader with what it is about, then the setting.
  local inner = frame.add({ type = "frame", style = "inside_shallow_frame", direction = "vertical" })
  local header = inner.add({ type = "frame", style = "subheader_frame" })
  header.style.horizontally_stretchable = true
  header.add({ type = "label", style = "subheader_caption_label", caption = { "lb.drill-resource" } })
  local body = inner.add({ type = "flow", direction = "vertical" })
  body.style.padding = 12
  local deep = body.add({ type = "frame", style = "slot_button_deep_frame" })
  deep.add({ type = "choose-elem-button", name = "lb-drill-resource", style = "slot_button", elem_type = "entity",
    entity = supply.drill_resource(entity), elem_filters = { { filter = "type", type = "resource" } },
    tooltip = { "lb.drill-hint" } })
  remember(player, entity)
end

-- Opens the window of a supply or an infinity pipe: the item for each lane, or the fluid.
function gui.open_object_window(player, entity)
  destroy(player, SUPPLY_WINDOW)
  destroy(player, PIPE_WINDOW)
  if entity and entity.valid and entity.type == "mining-drill" then
    return gui.open_drill_panel(player, entity)
  end
  if not (entity and entity.valid) then
    return
  end
  local name = entity.name == supply.NAME and SUPPLY_WINDOW or PIPE_WINDOW
  local frame = player.gui.screen.add({ type = "frame", name = name, direction = "vertical" })
  frame.auto_center = true
  title_bar(frame, { "entity-name." .. entity.name })
  open_window(player, frame)
  local body = entity_frame(frame, entity)
  if entity.name == supply.NAME then
    local items = supply.read(entity)
    -- One slot for the usual case, the same item on both lanes; it shows an item only while both lanes hold it alone.
    local same = items.left[1] and #items.left == 1 and #items.right == 1 and items.right[1].name == items.left[1].name and items.left[1].name
    labelled_slot(body, { "lb.supply-both" }, { type = "choose-elem-button", name = "lb-supply-B", elem_type = "item",
      item = same or nil, tooltip = { "lb.supply-both-tip" } })
    local row = body.add({ type = "flow", direction = "horizontal" })
    row.style.horizontal_spacing = 16
    for _, lane in ipairs({ { "L", "left", "lb.supply-left" }, { "R", "right", "lb.supply-right" } }) do
      local column = labelled_slot(row, { lane[3] }, { type = "choose-elem-button", name = "lb-supply-" .. lane[1] .. "1",
        elem_type = "item", item = items[lane[2]][1] and items[lane[2]][1].name, tooltip = { "lb.supply-hint" } })
      -- How many items lie together on the belt: the stack height.
      local stack = column.add({ type = "flow", direction = "horizontal" })
      stack.style.vertical_align = "center"
      stack.add({ type = "label", caption = { "lb.supply-stack" }, tooltip = { "lb.supply-stack-tip" } })
      local choices = {}
      local most = supply.MAX_STACK
      for number = 1, most do
        choices[number] = tostring(number)
      end
      local dropdown = stack.add({ type = "drop-down", name = "lb-supply-" .. lane[1] .. "S", items = choices,
        selected_index = items.stack[lane[2]], tooltip = { "lb.supply-stack-tip" } })
      dropdown.style.width = 56
      -- How many items a second the lane gets at most (nothing or 0: as fast as the belt takes them).
      local rate = column.add({ type = "flow", direction = "horizontal" })
      rate.style.vertical_align = "center"
      rate.add({ type = "label", caption = { "lb.supply-rate" }, tooltip = { "lb.supply-rate-tip" } })
      local field = rate.add({ type = "textfield", name = "lb-supply-" .. lane[1] .. "R", numeric = true, allow_decimal = true,
        text = items.rate[lane[2]] > 0 and tostring(items.rate[lane[2]]) or "", tooltip = { "lb.supply-rate-tip" } })
      field.style.width = 56
    end
  elseif entity.type == "offshore-pump" then
    labelled_slot(body, { "lb.pump-fluid" }, { type = "choose-elem-button", name = "lb-pump-fluid", elem_type = "fluid",
      fluid = supply.pump_fluid(entity), tooltip = { "lb.pump-hint" } })
    local rate = supply.pump_rate(entity)
    local row = body.add({ type = "flow", direction = "horizontal" })
    row.style.vertical_align = "center"
    row.add({ type = "label", caption = { "lb.fluid-rate" }, tooltip = { "lb.fluid-rate-tip" } })
    row.add({ type = "textfield", name = "lb-pump-rate", numeric = true, allow_decimal = true, text = rate > 0 and tostring(rate) or "",
      tooltip = { "lb.fluid-rate-tip" } }).style.width = 72
  else
    labelled_slot(body, { "lb.pipe-fluid" }, { type = "choose-elem-button", name = "lb-pipe-fluid", elem_type = "fluid",
      fluid = supply.pipe_fluid(entity), tooltip = { "lb.pipe-hint" } })
    local rate = supply.pipe_rate(entity)
    local row = body.add({ type = "flow", direction = "horizontal" })
    row.style.vertical_align = "center"
    row.add({ type = "label", caption = { "lb.fluid-rate" }, tooltip = { "lb.fluid-rate-tip" } })
    row.add({ type = "textfield", name = "lb-pipe-rate", numeric = true, allow_decimal = true, text = rate > 0 and tostring(rate) or "",
      tooltip = { "lb.fluid-rate-tip" } }).style.width = 72
  end
  remember(player, entity)
end

-- A window whose part has been removed closes itself.
function gui.close_stale_object_windows()
  local open = storage.lb.object_open
  if not open then
    return
  end
  for player_index, entity in pairs(open) do
    if not entity.valid then
      open[player_index] = nil
      local player = game.get_player(player_index)
      if player and player.valid then
        local panel = player.gui.relative[DRILL_PANEL]
        if panel then
          panel.destroy()
        end
        destroy(player, SUPPLY_WINDOW)
        destroy(player, PIPE_WINDOW)
      end
    end
  end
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
  if element.name == "lb-pipe-rate" then
    supply.set_pipe_fluid(entity, supply.pipe_fluid(entity), tonumber(element.text) or 0)
    return
  end
  if element.name == "lb-pump-rate" then
    supply.set_pump_rate(entity, tonumber(element.text) or 0)
    return
  end
  if element.name == "lb-pump-fluid" then
    supply.set_pump_fluid(entity, element.elem_value)
    return
  end
  if element.name == "lb-drill-resource" then
    local ok, reason = supply.set_drill_resource(entity, element.elem_value)
    if not ok then
      -- A drill of ore does not work a spring of fluid, nor the other way round.
      player.print({ "lb.drill-wrong-resource", { "entity-name." .. entity.name } })
      element.elem_value = supply.drill_resource(entity)
    end
    return
  end
  local frame = player.gui.screen[SUPPLY_WINDOW]
  if not frame then
    return
  end
  local both = shared.find_named(frame, "lb-supply-B")[1]
  if element.name == "lb-supply-B" then
    for _, side in ipairs({ "L", "R" }) do
      local button = shared.find_named(frame, "lb-supply-" .. side .. "1")[1]
      if button then
        button.elem_value = element.elem_value
      end
    end
  elseif both and (element.name == "lb-supply-L1" or element.name == "lb-supply-R1") then
    -- the shared slot follows the lanes
    local one = shared.find_named(frame, "lb-supply-L1")[1]
    local two = shared.find_named(frame, "lb-supply-R1")[1]
    if both and one and two then
      both.elem_value = one.elem_value == two.elem_value and one.elem_value or nil
    end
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
  local stack = {}
  for _, side in ipairs({ { "L", "left" }, { "R", "right" } }) do
    local dropdown = shared.find_named(frame, "lb-supply-" .. side[1] .. "S")[1]
    stack[side[2]] = dropdown and dropdown.selected_index or 1
  end
  local rate = {}
  for _, side in ipairs({ { "L", "left" }, { "R", "right" } }) do
    local field = shared.find_named(frame, "lb-supply-" .. side[1] .. "R")[1]
    rate[side[2]] = field and tonumber(field.text) or 0
  end
  supply.configure(entity, left, right, stack, rate)
end
