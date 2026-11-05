-- The windows of the supply and of the infinity pipe, which have none in the game: a few slots to choose what they put
-- out. They open with the key that opens an object's window (see the "lb-open-object" input in control.lua).
local shared = require("runtime.gui_shared")
local gui, open_window, destroy, title_bar = shared.gui, shared.open_window, shared.destroy, shared.title_bar
local supply = require("runtime.supply")

local SUPPLY_WINDOW = "lb-supply-window"
local PIPE_WINDOW = "lb-pipe-window"

local function remember(player, entity)
  storage.lb.object_open = storage.lb.object_open or {}
  storage.lb.object_open[player.index] = entity
end

-- Like the windows of the game's own machines: on the one panel, the status line (a dot and its words), the picture of the part in
-- a recessed frame, a thin line, then the settings.
local function entity_frame(frame, entity)
  local inner = frame.add({ type = "frame", style = "inside_shallow_frame", direction = "vertical" })
  local body = inner.add({ type = "flow", direction = "vertical" })
  body.style.padding = 12
  body.style.vertical_spacing = 8
  local flow = body.add({ type = "flow", direction = "horizontal" })
  flow.style.vertical_align = "center"
  flow.style.horizontal_spacing = 8
  flow.add({ type = "sprite", sprite = "utility/status_working" })
  flow.add({ type = "label", caption = { "entity-status.working" } })
  local deep = body.add({ type = "frame", style = "deep_frame_in_shallow_frame" })
  deep.style.horizontally_stretchable = true
  local preview = deep.add({ type = "entity-preview", style = "wide_entity_button" })
  preview.entity = entity
  preview.style.height = 96
  preview.style.horizontally_stretchable = true
  return body
end

-- The settings, as rows of a table on the panel (a caption, then the controls, in columns that line up).
local function section(body, columns)
  local grid = body.add({ type = "table", column_count = columns })
  grid.style.horizontal_spacing = 12
  grid.style.vertical_spacing = 8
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
    local function names(list)
      local out = {}
      for _, item in ipairs(list) do
        out[#out + 1] = item.name
      end
      return out
    end
    local left, right = names(items.left), names(items.right)
    storage.lb.supply_split = storage.lb.supply_split or {}
    local both = table.concat(left, ",") == table.concat(right, ",") and not storage.lb.supply_split[entity.unit_number]
    local grid = section(body, 2)
    -- A row of slots as the game's filters have it: the items chosen, then one empty slot to add another (up to three, which a lane holds).
    local function item_row(caption, prefix, chosen)
      row_label(grid, caption, { "lb.supply-hint" })
      local slots = grid.add({ type = "flow", direction = "horizontal" })
      slots.style.horizontal_spacing = 8
      for number = 1, math.min(#chosen + 1, 3) do
        slot(slots, { type = "choose-elem-button", name = prefix .. number, elem_type = "item", item = chosen[number],
          tooltip = { "lb.supply-items-tip" } })
      end
    end
    gap(grid)
    grid.add({ type = "checkbox", name = "lb-supply-both", state = both, caption = { "lb.supply-both" }, tooltip = { "lb.supply-both-tip" } })
    if both then
      item_row({ "lb.supply-item" }, "lb-supply-L", left)
    else
      item_row({ "lb.supply-left" }, "lb-supply-L", left)
      item_row({ "lb.supply-right" }, "lb-supply-R", right)
    end
    row_label(grid, { "lb.supply-stack" }, { "lb.supply-stack-tip" })
    local choices = {}
    for number = 1, supply.MAX_STACK do
      choices[number] = tostring(number)
    end
    -- How many items lie together on the belt: the stack height.
    local dropdown = grid.add({ type = "drop-down", name = "lb-supply-LS", items = choices, selected_index = items.stack.left,
      tooltip = { "lb.supply-stack-tip" } })
    dropdown.style.width = 60
    -- How many items a second each lane gets at most (nothing or 0: as fast as the belt takes them).
    row_label(grid, { "lb.supply-rate" }, { "lb.supply-rate-tip" })
    local field = grid.add({ type = "textfield", name = "lb-supply-LR", numeric = true, allow_decimal = true,
      text = items.rate.left > 0 and tostring(items.rate.left) or "", tooltip = { "lb.supply-rate-tip" } })
    field.style.width = 72
  else
    local pump = entity.type == "offshore-pump"
    local prefix = pump and "lb-pump-" or "lb-pipe-"
    local fluid = pump and supply.pump_fluid(entity) or supply.pipe_fluid(entity)
    local rate = pump and supply.pump_rate(entity) or supply.pipe_rate(entity)
    local grid = section(body, 2)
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
  local function value(name)
    local button = shared.find_named(frame, name)[1]
    return button and button.elem_value
  end
  local function lane(prefix)
    local out = {}
    for number = 1, 3 do
      local chosen = value(prefix .. number)
      if chosen then
        out[#out + 1] = chosen
      end
    end
    return out
  end
  local left = lane("lb-supply-L")
  local right = lane("lb-supply-R")
  local both_box = shared.find_named(frame, "lb-supply-both")[1]
  storage.lb.supply_split = storage.lb.supply_split or {}
  if both_box then
    storage.lb.supply_split[entity.unit_number] = not both_box.state or nil
  end
  -- (the other lane's slots are not there while both lanes are the same, and when they have only just been asked for they start as a copy)
  if (both_box and both_box.state) or not shared.find_named(frame, "lb-supply-R1")[1] then
    right = { table.unpack(left) }
  end
  local dropdown = shared.find_named(frame, "lb-supply-LS")[1]
  local field = shared.find_named(frame, "lb-supply-LR")[1]
  local number = dropdown and dropdown.selected_index or 1
  local per_second = field and tonumber(field.text) or 0
  supply.configure(entity, left, right, { left = number, right = number }, { left = per_second, right = per_second })
  -- A slot or the switch changed: the window is drawn again, with a slot to add another item, or the other lane's row.
  if element.name ~= "lb-supply-LS" and element.name ~= "lb-supply-LR" then
    gui.open_object_window(player, entity)
  end
end
