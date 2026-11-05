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

-- A settings section as in the game's side panels: a gray strip with the section's name, then the rows in a table (a caption, then
-- the controls, in columns that line up).
local function section(body, caption, columns)
  local inner = body.parent
  local header = inner.add({ type = "frame", style = "subheader_frame" })
  header.style.horizontally_stretchable = true
  header.add({ type = "label", style = "subheader_caption_label", caption = caption })
  local padded = inner.add({ type = "flow", direction = "vertical" })
  padded.style.padding = 12
  local grid = padded.add({ type = "table", column_count = columns })
  grid.style.horizontal_spacing = 12
  grid.style.vertical_spacing = 8
  grid.style.column_alignments[1] = "left"
  return grid
end

-- A caption for the first column of a row.
local function row_label(grid, caption, tooltip)
  local label = grid.add({ type = "label", caption = caption, tooltip = tooltip })
  label.style.minimal_width = 96
  label.style.vertical_align = "center"
  label.style.height = 40
  return label
end

-- A slot as the game draws it: the button inside a dark recessed frame.
local function slot(grid, button)
  local deep = grid.add({ type = "frame", style = "slot_button_deep_frame" })
  button.style = "slot_button"
  return deep.add(button)
end

-- An empty cell, to keep the columns lined up.
local function gap(grid)
  grid.add({ type = "empty-widget" })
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
    local grid = section(body, { "lb.supply-section" }, 4)
    gap(grid)
    gap(grid)
    grid.add({ type = "label", style = "bold_label", caption = { "lb.supply-stack" }, tooltip = { "lb.supply-stack-tip" } })
    grid.add({ type = "label", style = "bold_label", caption = { "lb.supply-rate" }, tooltip = { "lb.supply-rate-tip" } })
    row_label(grid, { "lb.supply-both" }, { "lb.supply-both-tip" })
    slot(grid, { type = "choose-elem-button", name = "lb-supply-B", elem_type = "item", item = same or nil, tooltip = { "lb.supply-both-tip" } })
    gap(grid)
    gap(grid)
    local choices = {}
    for number = 1, supply.MAX_STACK do
      choices[number] = tostring(number)
    end
    for _, lane in ipairs({ { "L", "left", "lb.supply-left" }, { "R", "right", "lb.supply-right" } }) do
      row_label(grid, { lane[3] }, { "lb.supply-hint" })
      slot(grid, { type = "choose-elem-button", name = "lb-supply-" .. lane[1] .. "1", elem_type = "item",
        item = items[lane[2]][1] and items[lane[2]][1].name, tooltip = { "lb.supply-hint" } })
      -- How many items lie together on the belt: the stack height.
      local dropdown = grid.add({ type = "drop-down", name = "lb-supply-" .. lane[1] .. "S", items = choices,
        selected_index = items.stack[lane[2]], tooltip = { "lb.supply-stack-tip" } })
      dropdown.style.width = 60
      -- How many items a second the lane gets at most (nothing or 0: as fast as the belt takes them).
      local field = grid.add({ type = "textfield", name = "lb-supply-" .. lane[1] .. "R", numeric = true, allow_decimal = true,
        text = items.rate[lane[2]] > 0 and tostring(items.rate[lane[2]]) or "", tooltip = { "lb.supply-rate-tip" } })
      field.style.width = 72
    end
  else
    local pump = entity.type == "offshore-pump"
    local prefix = pump and "lb-pump-" or "lb-pipe-"
    local fluid = pump and supply.pump_fluid(entity) or supply.pipe_fluid(entity)
    local rate = pump and supply.pump_rate(entity) or supply.pipe_rate(entity)
    local grid = section(body, { "lb.fluid-section" }, 2)
    row_label(grid, { "lb.fluid-name" }, { pump and "lb.pump-hint" or "lb.pipe-hint" })
    slot(grid, { type = "choose-elem-button", name = prefix .. "fluid", elem_type = "fluid", fluid = fluid,
      tooltip = { pump and "lb.pump-hint" or "lb.pipe-hint" } })
    row_label(grid, { "lb.fluid-rate" }, { "lb.fluid-rate-tip" })
    local field = grid.add({ type = "textfield", name = prefix .. "rate", numeric = true, allow_decimal = true,
      text = rate > 0 and tostring(rate) or "", tooltip = { "lb.fluid-rate-tip" } })
    field.style.width = 72
    field.style.top_margin = 6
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
