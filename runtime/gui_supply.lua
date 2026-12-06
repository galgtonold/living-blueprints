-- The windows of the supply and of the infinity pipe, which have none in the game: a few slots to choose what they put
-- out. They open with the key that opens an object's window (see the "lb-open-object" input in control.lua).
local shared = require("runtime.gui_shared")
local gui, open_window, destroy, title_bar = shared.gui, shared.open_window, shared.destroy, shared.title_bar
local supply = require("runtime.supply")
local flow_graph = require("runtime.flow_graph")
local item_key = require("runtime.item_key")
local format = require("runtime.format")

local SUPPLY_WINDOW = "lb-supply-window"
local PIPE_WINDOW = "lb-pipe-window"
local BELT_END_WINDOW = "lb-belt-end-window"
-- The most a second the rate slider of a lane goes to (a lane of the fastest belt carries about this much; more can be typed).
local SUPPLY_RATE_MAX = 40

local function remember(player, entity)
  storage.lb.object_open = storage.lb.object_open or {}
  storage.lb.object_open[player.index] = entity
end

-- Like the windows of the game's own machines: on the one panel, the status line (a dot and its words), the picture of the part in
-- a recessed frame, a thin line, then the settings.
local function entity_frame(frame, entity)
  local inner = frame.add({ type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical" })
  inner.style.vertically_stretchable = true
  local body = inner.add({ type = "flow", direction = "vertical" })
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

-- What arrives at the belt end of a supply or drain, every item by quality, as a table: the items down the side, the qualities across, how many
-- of each (the line drawn at the end of the belt adds the qualities up and names three items at most). Each cell says it as reads best (see
-- format.readable), with the exact rate a second as its tooltip.
local FIGURE_WIDTH = 92
local function arriving_table(parent, rates)
  local by_item, qualities, seen = {}, {}, {}
  for key, rate in pairs(rates or {}) do
    if rate > 1e-9 then
      local name, quality = item_key.split(key)
      quality = quality or "normal"
      by_item[name] = by_item[name] or {}
      by_item[name][quality] = (by_item[name][quality] or 0) + rate
      if not seen[quality] then
        seen[quality] = true
        qualities[#qualities + 1] = quality
      end
    end
  end
  if #qualities == 0 then
    parent.add({ type = "label", caption = { "lb.arriving-nothing" } })
    return
  end
  table.sort(qualities, function(a, b)
    local pa, pb = prototypes.quality[a], prototypes.quality[b]
    return (pa and pa.level or 0) < (pb and pb.level or 0)
  end)
  -- (the most plentiful item first, as on the belt's label)
  local names, sums = {}, {}
  for name, by_quality in pairs(by_item) do
    names[#names + 1] = name
    sums[name] = 0
    for _, rate in pairs(by_quality) do
      sums[name] = sums[name] + rate
    end
  end
  table.sort(names, function(a, b)
    if sums[a] ~= sums[b] then
      return sums[a] > sums[b]
    end
    return a < b
  end)
  -- (every figure column as wide as the longest figure can be, "every 53 min", so the table keeps its shape whatever it shows, and stretched to
  -- the panel's width when the panel is wider)
  local grid = parent.add({ type = "table", column_count = #qualities + 2, style = "bordered_table" })
  grid.style.horizontal_spacing = 8
  grid.style.horizontally_stretchable = true
  local function cell(caption, rate, bold)
    local label = grid.add({ type = "label", caption = caption, style = bold and "semibold_label" or nil,
      tooltip = rate and (format.rate(rate) .. "/s") or nil })
    label.style.horizontal_align = "right"
    label.style.minimal_width = FIGURE_WIDTH
    label.style.horizontally_stretchable = true
    label.style.right_padding = 4
    return label
  end
  grid.add({ type = "empty-widget" })
  for _, quality in ipairs(qualities) do
    local head = cell("[quality=" .. quality .. "]")
    head.tooltip = prototypes.quality[quality] and prototypes.quality[quality].localised_name
  end
  cell({ "lb.arriving-all" }, nil, true)
  local column_sum = {}
  for _, name in ipairs(names) do
    local prototype = prototypes.item[name] or prototypes.fluid[name]
    grid.add({ type = "label", caption = item_key.icon(name) .. " ", tooltip = prototype and prototype.localised_name })
    for _, quality in ipairs(qualities) do
      local rate = by_item[name][quality]
      local label = cell(rate and format.readable(rate) or "–", rate)
      if not rate then
        label.style.font_color = shared.TONE.muted
      end
      column_sum[quality] = (column_sum[quality] or 0) + (rate or 0)
    end
    cell(format.readable(sums[name]), sums[name], true)
  end
  -- (a last row with each quality added up over the items, when there is more than one item)
  if #names > 1 then
    grid.add({ type = "label", caption = { "lb.arriving-all" }, style = "semibold_label" })
    local all = 0
    for _, quality in ipairs(qualities) do
      cell(format.readable(column_sum[quality]), column_sum[quality], true)
      all = all + column_sum[quality]
    end
    cell(format.readable(all), all, true)
  end
end

local BELT_END_PANEL = "lb-belt-end-panel"
-- The most the panel's table takes in height: the supply's settings beside it, less the panel's header (measured: 485 and 45).
local BELT_END_HEIGHT = 436
local BELT_END_VIEW = "lb-belt-end-view"
local BELT_END_SCROLL = "lb-belt-end-scroll"

-- Whether what could arrive differs from what does (then the panel has a switch between the two).
local function up_to_differs(ends)
  for key, rate in pairs(ends.up_to or {}) do
    if math.abs(rate - ((ends.flow or {})[key] or 0)) > 1e-9 then
      return true
    end
  end
  return false
end

-- The table of the panel again, for what arrives or for what could (the player's choice, kept for the next window).
local function fill_belt_end(player, panel, ends)
  local scroll = panel[BELT_END_SCROLL]
  scroll.clear()
  local view = storage.lb.belt_end_view and storage.lb.belt_end_view[player.index]
  arriving_table(scroll, (view == "up_to" and up_to_differs(ends)) and ends.up_to or ends.flow)
end

-- A panel of its own beside the window's settings (the game's windows have such side panels): a gray header with what it shows and, when
-- they differ, a switch between what arrives and what could at most; under it the table, scrolled when there is a lot (scrap gives a dozen items).
local function belt_end_panel(player, row, ends)
  local panel = row.add({ type = "frame", name = BELT_END_PANEL, style = "inside_shallow_frame", direction = "vertical" })
  -- (as tall as the settings beside it, never taller: a long table scrolls)
  panel.style.vertically_stretchable = true
  local header = panel.add({ type = "frame", style = "subheader_frame" })
  header.style.horizontally_stretchable = true
  header.add({ type = "label", style = "subheader_caption_label", caption = { "lb.arriving-heading" } })
  local filler = header.add({ type = "empty-widget" })
  filler.style.horizontally_stretchable = true
  if up_to_differs(ends) then
    local view = storage.lb.belt_end_view and storage.lb.belt_end_view[player.index]
    header.add({ type = "switch", name = BELT_END_VIEW, switch_state = view == "up_to" and "right" or "left", allow_none_state = false,
      left_label_caption = { "lb.arriving-now" }, right_label_caption = { "lb.arriving-up-to" },
      left_label_tooltip = { "lb.arriving-now-tip" }, right_label_tooltip = { "lb.arriving-up-to-tip" } })
  end
  local scroll = panel.add({ type = "scroll-pane", name = BELT_END_SCROLL, horizontal_scroll_policy = "never", vertical_scroll_policy = "auto" })
  scroll.style.maximal_height = BELT_END_HEIGHT
  scroll.style.horizontally_stretchable = true
  scroll.style.padding = 8
  fill_belt_end(player, panel, ends)
end

-- Opens the window of a supply or an infinity pipe: the item for each lane, or the fluid.
function gui.open_object_window(player, entity)
  destroy(player, SUPPLY_WINDOW)
  destroy(player, PIPE_WINDOW)
  destroy(player, BELT_END_WINDOW)
  if entity and entity.valid and entity.type == "mining-drill" then
    return gui.open_drill_panel(player, entity)
  end
  if not (entity and entity.valid) then
    return
  end
  if not (supply.is_supply(entity.name) or supply.is_pipe(entity.name) or entity.type == "offshore-pump") then
    return gui.open_belt_end_window(player, entity)
  end
  local name = supply.is_supply(entity.name) and SUPPLY_WINDOW or PIPE_WINDOW
  local frame = player.gui.screen.add({ type = "frame", name = name, direction = "vertical" })
  frame.auto_center = true
  title_bar(frame, { "entity-name." .. entity.name })
  open_window(player, frame)
  local row = frame.add({ type = "flow", direction = "horizontal" })
  row.style.horizontal_spacing = 12
  local body = entity_frame(row, entity)
  if supply.is_supply(entity.name) then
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
    -- A row of slots as the game's filters have it: the three items a lane holds, all there from the start (and the same size whatever is chosen).
    local function item_row(caption, prefix, chosen, enabled)
      row_label(grid, caption, { "lb.supply-hint" })
      local slots = grid.add({ type = "flow", direction = "horizontal" })
      slots.style.horizontal_spacing = 8
      for number = 1, 3 do
        local button = slot(slots, { type = "choose-elem-button", name = prefix .. number, elem_type = "item", item = chosen[number],
          tooltip = { "lb.supply-items-tip" } })
        button.enabled = enabled
      end
    end
    -- Both lanes the same, or each with its own items: a switch as the game's filter windows have for white and black list. The right lane is
    -- shown either way (greyed out, with the left lane's items, while the lanes are the same), so the window does not change size.
    row_label(grid, { "lb.supply-lanes" }, { "lb.supply-both-tip" })
    grid.add({ type = "switch", name = "lb-supply-both", switch_state = both and "left" or "right", allow_none_state = false,
      left_label_caption = { "lb.supply-same" }, right_label_caption = { "lb.supply-separate" }, tooltip = { "lb.supply-both-tip" } })
    item_row({ "lb.supply-left" }, "lb-supply-L", left, true)
    item_row({ "lb.supply-right" }, "lb-supply-R", both and left or right, not both)
    -- Sliders with the value beside them, as the hand size of an inserter has: how many items lie together on the belt (the stack), and how
    -- many a second each lane gets at most (0: as fast as the belt takes them).
    local function slider_row(caption, tooltip, name, maximum, step, value, text)
      row_label(grid, caption, tooltip)
      local line = grid.add({ type = "flow", direction = "horizontal" })
      line.style.vertical_align = "center"
      line.style.horizontal_spacing = 8
      local slider = line.add({ type = "slider", name = name .. "s", minimum_value = step < 1 and 0 or 1, maximum_value = maximum,
        value = math.max(step < 1 and 0 or 1, math.min(maximum, value)), value_step = step, discrete_slider = true, tooltip = tooltip })
      slider.style.width = 200
      slider.style.horizontally_stretchable = true
      local field = line.add({ type = "textfield", name = name, style = "slider_value_textfield", numeric = true, allow_decimal = step < 1,
        text = text, tooltip = tooltip })
      field.style.width = 56
    end
    slider_row({ "lb.supply-stack" }, { "lb.supply-stack-tip" }, "lb-supply-LS", supply.MAX_STACK, 1, items.stack.left, tostring(items.stack.left))
    slider_row({ "lb.supply-rate" }, { "lb.supply-rate-tip" }, "lb-supply-LR", SUPPLY_RATE_MAX, 0.5, items.rate.left,
      items.rate.left > 0 and tostring(items.rate.left) or "0")
    -- How fresh it puts them on, in percent: only when something chosen spoils (Gleba's fruit), so other supplies' windows stay as they were.
    local any_spoils = false
    for _, list in ipairs({ left, right }) do
      for _, name in ipairs(list) do
        any_spoils = any_spoils or flow_graph.spoil_seconds(name) ~= nil
      end
    end
    if any_spoils then
      local percent = math.floor(items.fresh.left * 100 + 0.5)
      slider_row({ "lb.supply-fresh" }, { "lb.supply-fresh-tip" }, "lb-supply-LF", 100, 1, percent, tostring(percent))
      -- (the slider's lowest value: 0 %, not the 1 a whole-number slider starts at)
      local fresh_slider = shared.find_named(grid, "lb-supply-LFs")[1]
      if fresh_slider then
        fresh_slider.set_slider_minimum_maximum(0, 100)
        fresh_slider.slider_value = percent
      end
    end
    local ends = shared.lab.flow_end_at(player, entity.position)
    if ends then
      belt_end_panel(player, row, ends)
    end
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

-- The window of the last belt of a belt that ends with no supply or drain (opened with the key that opens an object's window): every item
-- and quality that arrives there, as the supply's window shows it.
function gui.open_belt_end_window(player, entity)
  destroy(player, BELT_END_WINDOW)
  local ends = entity and entity.valid and shared.lab.belt_end_at(player, entity.position)
  if not ends then
    return
  end
  local frame = player.gui.screen.add({ type = "frame", name = BELT_END_WINDOW, direction = "vertical" })
  frame.auto_center = true
  title_bar(frame, { "lb.belt-end-title" })
  open_window(player, frame)
  belt_end_panel(player, frame, ends)
  frame[BELT_END_PANEL].style.minimal_width = 360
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
        destroy(player, BELT_END_WINDOW)
      end
    end
  end
end

-- A number was typed in a value field of the supply window: the slider beside it follows.
local function follow_text(player, element)
  local frame = player.gui.screen[SUPPLY_WINDOW]
  local slider = frame and shared.find_named(frame, element.name .. "s")[1]
  local number = tonumber(element.text)
  if slider and number then
    slider.slider_value = math.max(slider.get_slider_minimum(), math.min(slider.get_slider_maximum(), number))
  end
end

-- A slot of one of the windows was changed: what the part puts out follows.
function gui.object_changed(player, element)
  local entity = storage.lb.object_open and storage.lb.object_open[player.index]
  if not (entity and entity.valid) then
    return
  end
  if element.name == "lb-supply-LS" or element.name == "lb-supply-LR" or element.name == "lb-supply-LF" then
    follow_text(player, element)
  end
  if element.name == BELT_END_VIEW then
    storage.lb.belt_end_view = storage.lb.belt_end_view or {}
    storage.lb.belt_end_view[player.index] = element.switch_state == "right" and "up_to" or nil
    local frame = player.gui.screen[SUPPLY_WINDOW] or player.gui.screen[BELT_END_WINDOW]
    local panel = frame and shared.find_named(frame, BELT_END_PANEL)[1]
    local ends = panel and (shared.lab.belt_end_at(player, entity.position) or shared.lab.flow_end_at(player, entity.position))
    if ends then
      fill_belt_end(player, panel, ends)
    end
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
      shared.warn(player, { "lb.drill-wrong-resource", { "entity-name." .. entity.name } })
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
  local same = not both_box or both_box.switch_state == "left"
  storage.lb.supply_split = storage.lb.supply_split or {}
  if both_box then
    storage.lb.supply_split[entity.unit_number] = not same or nil
  end
  -- (the right lane's slots are shown while both lanes are the same, but greyed out: the lane has what the left one has)
  if same then
    right = { table.unpack(left) }
  end
  local stack_field = shared.find_named(frame, "lb-supply-LS")[1]
  local field = shared.find_named(frame, "lb-supply-LR")[1]
  local number = stack_field and tonumber(stack_field.text) or 1
  local per_second = field and tonumber(field.text) or 0
  -- (freshness in percent in the window, a fraction in the supply; no field: as it was)
  local fresh_field = shared.find_named(frame, "lb-supply-LF")[1]
  local fresh_value = fresh_field and tonumber(fresh_field.text)
  local fresh = fresh_value and { left = fresh_value / 100, right = fresh_value / 100 } or nil
  supply.configure(entity, left, right, { left = number, right = number }, { left = per_second, right = per_second }, fresh)
  -- A slot or the switch changed: the window is drawn again, with a slot to add another item, or the other lane's row.
  -- (the value fields and sliders keep their place, not to take a slider out of the hand that drags it)
  if element.name ~= "lb-supply-LS" and element.name ~= "lb-supply-LR" and element.name ~= "lb-supply-LSs" and element.name ~= "lb-supply-LRs"
      and element.name ~= "lb-supply-LF" and element.name ~= "lb-supply-LFs" then
    gui.open_object_window(player, entity)
  end
end

-- A slider of the supply window was moved: its value field shows the number, and the supply follows.
function gui.supply_slider(player, element)
  local frame = player.gui.screen[SUPPLY_WINDOW]
  local field = frame and shared.find_named(frame, element.name:sub(1, -2))[1]
  if not field then
    return
  end
  local value = element.slider_value
  field.text = (value == math.floor(value)) and string.format("%d", value) or tostring(value)
  gui.object_changed(player, field)
end

