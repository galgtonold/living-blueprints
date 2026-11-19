-- Tab: production of the main window (see gui_build.lua): what all the placements make and use together, from the designs they are made of; an
-- item clicked shows where it is made and used, a design clicked shows only what it makes and uses.
local shared = require("runtime.gui_shared")
local library, production = shared.library, shared.production
local design_sprite, list_frame, short, muted = shared.design_sprite, shared.list_frame, shared.short, shared.muted
local search_of, answers, RATE_UNITS = shared.search_of, shared.answers, shared.RATE_UNITS
local format_rate = require("runtime.format").rate
local item_key = require("runtime.item_key")

local function production_number(amount)
  if amount >= 1000 then
    return string.format("%.1fk", amount / 1000)
  end
  -- (two significant digits below one: see format.rate)
  return format_rate(amount)
end

local function power_text(watts)
  if watts >= 1e9 then
    return string.format("%.2f GW", watts / 1e9)
  elseif watts >= 1e6 then
    return string.format("%.2f MW", watts / 1e6)
  end
  return string.format("%.0f kW", watts / 1e3)
end

local UNIT_SUFFIX = { second = "/s", minute = "/min", hour = "/h" }
local EPSILON = 1e-6

-- An item or fluid as rich text, and its name.
-- (an item of a quality is its own row: "iron-plate@rare", see item_key)
local function item_text(type_name, name)
  return item_key.rich(type_name, name)
end
local function item_name(type_name, name)
  return item_key.localised(type_name, name)
end

-- What a placed design makes ("produced") or uses ("consumed") of an item, or of electric power (key "power"), all its placements together, a second.
local function design_rate(entry, key, side)
  if key == "power" then
    return ((side == "produced" and entry.power_made or entry.power_used) or 0) * entry.count
  end
  return (entry.flows[side][key] or 0) * entry.count
end

-- The fastest belt the force can make, and how many items a second it carries on both lanes (for "how many belts of it").
-- (the belts of the game, the fastest first: looked up once, the prototypes do not change while a game runs)
local belts_by_speed
local function best_belt(force)
  if not belts_by_speed then
    belts_by_speed = {}
    for name, prototype in pairs(prototypes.get_entity_filtered({ { filter = "type", type = "transport-belt" } })) do
      belts_by_speed[#belts_by_speed + 1] = { name = name, speed = prototype.belt_speed or 0 }
    end
    table.sort(belts_by_speed, function(a, b)
      if a.speed ~= b.speed then
        return a.speed > b.speed
      end
      return a.name < b.name
    end)
  end
  local best, speed = nil, 0
  for _, belt in ipairs(belts_by_speed) do
    local recipe = force and force.recipes[belt.name]
    if recipe and recipe.enabled then
      best, speed = belt.name, belt.speed
      break
    end
  end
  if not best then
    best, speed = "transport-belt", prototypes.entity["transport-belt"] and prototypes.entity["transport-belt"].belt_speed or 0.03125
  end
  -- (a belt moves belt_speed tiles a tick, with four items a tile on each of its two lanes)
  return best, speed * 60 * 8
end

-- A rate as the tab shows it: in the chosen unit (a second, a minute, an hour), or as full belts of the best belt for an item when belts are
-- chosen (a fluid stays a second then); electric power always in watts.
local function amount_text(view, row, rate)
  if row.type == "power" then
    return power_text(rate)
  elseif view.belts and row.type == "item" then
    local count = rate / view.belt.rate
    -- (a part of a belt with two significant digits: see format.rate)
    return count >= 1 and string.format(count >= 10 and "%.0f" or "%.1f", count) or format_rate(count)
  elseif view.belts then
    return production_number(rate) .. "/s"
  end
  return production_number(rate * view.factor)
end

local function row_name(row)
  if row.type == "power" then
    return { "lb.production-power" }
  end
  return item_name(row.type, row.name)
end

local function row_sprite(row)
  return row.type == "power" and "tooltip-category-electricity" or item_key.sprite(row.type, row.name)
end

-- The number a slot of the production tab shows: the balance in the chosen unit (full belts of an item when belts are chosen, watts for power).
local function slot_number(view, row, rate)
  if row.type == "power" then
    return rate
  elseif view.belts and row.type == "item" then
    return rate / view.belt.rate
  elseif view.belts then
    return rate
  end
  return rate * view.factor
end

-- One group of items (what has to be brought in, what is left over, what is made and used inside), in a light frame with its heading: each item
-- a slot coloured by its balance, with the balance on it, its name over a bar of how much of it is missing (or left over), and what is made and
-- used of it. A click on an item shows where it is made and used.
local function item_group(parent, title, hint, rows, view, selected, number)
  if #rows == 0 then
    return
  end
  local card = parent.add({ type = "frame", style = "inside_shallow_frame", direction = "vertical" })
  card.style.horizontally_stretchable = true
  card.style.padding = 8
  card.style.bottom_margin = 8
  local head = card.add({ type = "flow", direction = "horizontal" })
  head.style.vertical_align = "center"
  head.add({ type = "label", caption = { title }, style = "caption_label" })
  muted(head.add({ type = "label", caption = "(" .. #rows .. ")" }))
  shared.filler(head)
  muted(head.add({ type = "label", caption = { hint } }))
  local list = card.add({ type = "table", column_count = 4, draw_horizontal_lines = true })
  list.style.horizontally_stretchable = true
  list.style.horizontal_spacing = 8
  list.style.vertical_spacing = 2
  list.style.top_margin = 4
  list.style.column_alignments[3] = "right"
  list.style.column_alignments[4] = "right"
  for index, heading in ipairs({ "", "lb.col-item", "lb.col-made", "lb.col-used" }) do
    local label = muted(list.add({ type = "label", caption = heading ~= "" and { heading } or "" }))
    label.style.font = "default-small-semibold"
    if index >= 3 then
      label.style.horizontal_align = "right"
      label.style.minimal_width = 72
    end
  end
  for position, row in ipairs(rows) do
    local is_selected = selected == row.key
    local tags = { key = row.key }
    local short_of = row.balance < -EPSILON
    local over = row.balance > EPSILON
    local sign = over and "+" or (short_of and "−" or "")
    local balance_text = (row.unknown and math.abs(row.balance) <= EPSILON) and "?" or (sign .. amount_text(view, row, math.abs(row.balance)))
    local slot = list.add({ type = "sprite-button", name = "lb-prod-item-" .. number .. "-" .. position, sprite = row_sprite(row),
      style = short_of and "red_slot" or (over and "green_slot" or "slot_button"), tags = tags, toggled = is_selected,
      number = math.abs(row.balance) > EPSILON and slot_number(view, row, math.abs(row.balance)) or nil,
      tooltip = { "", "[font=default-semibold]", row_name(row), "[/font]  ", balance_text, "\n", { "lb.production-item-click" } } })
    slot.style.size = 40
    -- (an item of a quality: its quality in the corner, as the game shows it)
    local _, quality = item_key.split(row.name)
    if row.type == "item" and quality then
      pcall(function() slot.quality = quality end)
    end
    local middle = list.add({ type = "flow", name = "lb-prod-itemname-" .. number .. "-" .. position, direction = "vertical", tags = tags })
    middle.style.vertical_spacing = 2
    middle.style.horizontally_stretchable = true
    local name_row = middle.add({ type = "flow", direction = "horizontal" })
    name_row.ignored_by_interaction = true
    local name = name_row.add({ type = "label", caption = row_name(row) })
    name.style.minimal_width = 120
    if is_selected then
      name.style.font = "default-bold"
      name.style.font_color = { r = 1, g = 0.9, b = 0.75 }
    end
    shared.filler(name_row)
    local net = name_row.add({ type = "label", caption = balance_text, style = "caption_label" })
    net.style.font_color = short_of and shared.TONE.error or (over and { r = 0.55, g = 0.9, b = 0.45 } or shared.TONE.muted)
    -- (how much of what is used is missing, or how much of what is made is left over)
    local base = short_of and row.consumed or row.produced
    local share = base > EPSILON and math.min(1, math.abs(row.balance) / base) or (short_of and 1 or 0)
    local bar = middle.add({ type = "progressbar", value = share })
    bar.ignored_by_interaction = true
    bar.style.horizontally_stretchable = true
    bar.style.height = 6
    bar.style.bar_width = 6
    bar.style.color = short_of and { r = 0.89, g = 0.37, b = 0.31 } or (over and { r = 0.45, g = 0.8, b = 0.4 } or { r = 0.5, g = 0.5, b = 0.5 })
    local made = muted(list.add({ type = "label", caption = row.produced > EPSILON and amount_text(view, row, row.produced) or "–" }))
    local used = muted(list.add({ type = "label", caption = row.unknown and row.consumed <= EPSILON and "?"
      or (row.consumed > EPSILON and amount_text(view, row, row.consumed) or "–") }))
    for _, cell in ipairs({ made, used }) do
      cell.style.minimal_width = 72
      cell.style.horizontal_align = "right"
    end
  end
end

-- What a design gives out (see production.totals), the most first.
local function outputs_of(flows)
  local list = {}
  for key, rate in pairs(flows.produced) do
    if rate > EPSILON then
      local type_name, name = key:match("^(%w+)/(.+)$")
      list[#list + 1] = { type = type_name, name = name, rate = rate }
    end
  end
  table.sort(list, function(x, y)
    return x.rate > y.rate
  end)
  return list
end

-- One placed design on the right, as a button clicked anywhere on it (it then shows only what that design makes and uses): its picture, its name
-- and how often it is placed, its machines and power, and what it gives out.
local function design_card(parent, entry, chosen, view)
  local card = parent.add({ type = "button", name = "lb-prod-design-" .. entry.key, style = "list_box_item", tags = { key = entry.key },
    toggled = chosen, tooltip = { chosen and "lb.production-show-all" or "lb.production-show-one" } })
  card.style.horizontally_stretchable = true
  -- (as high as what is on it: a button does not grow with what it holds, so the lines it shows are counted)
  local outputs_shown = #outputs_of(entry.flows) > 0 or (entry.power_made or 0) > 0
  card.style.height = 12 + 22 + 20 + (entry.source == "full" and 18 or 0) + (outputs_shown and 24 or 0)
  card.style.padding = 6
  card.style.bottom_margin = 2
  local inside = card.add({ type = "flow", direction = "horizontal" })
  inside.ignored_by_interaction = true
  inside.style.vertical_align = "center"
  local picture = inside.add({ type = "sprite", sprite = design_sprite(library.peek(entry.id)) })
  picture.style.size = 36
  picture.style.stretch_image_to_widget_size = true
  local text = inside.add({ type = "flow", direction = "vertical" })
  text.style.vertical_spacing = 0
  text.style.left_margin = 6
  local top = text.add({ type = "flow", direction = "horizontal" })
  top.add({ type = "label", caption = short(entry.name, 24), style = "caption_label" })
  muted(top.add({ type = "label", caption = "×" .. entry.count }))
  if entry.label then
    -- (these placements work on something else than the design was worked out with: their figures are read for that, see production.translation)
    top.add({ type = "label", caption = { "lb.production-on", entry.label } }).style.left_margin = 4
  end
  muted(text.add({ type = "label", caption = { "lb.production-design-line", tostring(entry.figures.machines * entry.count),
    power_text((entry.power_used or entry.figures.power) * entry.count) } }))
  if entry.source == "full" then
    -- (no figures of the editor yet: its machines at full speed, which says nothing of furnaces, whose recipe comes from what they are given)
    local note = text.add({ type = "label", caption = { "lb.production-full-speed" } })
    note.style.maximal_width = 220
    note.style.font = "default-small"
    note.style.font_color = shared.TONE.warn
  end
  local outputs = outputs_of(entry.flows)
  if #outputs > 0 or (entry.power_made or 0) > 0 then
    local icons = text.add({ type = "flow", direction = "horizontal" })
    icons.style.horizontal_spacing = 2
    icons.style.top_margin = 2
    if (entry.power_made or 0) > 0 then
      local sprite = icons.add({ type = "sprite", sprite = "tooltip-category-electricity" })
      sprite.style.size = 20
      sprite.style.stretch_image_to_widget_size = true
    end
    for index, output in ipairs(outputs) do
      if index > 7 then
        muted(icons.add({ type = "label", caption = "+" .. (#outputs - 7) }))
        break
      end
      local sprite = icons.add({ type = "sprite", sprite = item_key.sprite(output.type, output.name) })
      sprite.style.size = 20
      sprite.style.stretch_image_to_widget_size = true
    end
  end
end

-- The right side when an item is chosen: where it is made and where it is used, design by design, with each one's share.
local function item_detail(parent, row, designs, view)
  parent = parent.add({ type = "frame", style = "inside_shallow_frame", direction = "vertical" })
  parent.style.horizontally_stretchable = true
  parent.style.padding = 8
  local head = parent.add({ type = "flow", direction = "horizontal" })
  head.style.vertical_align = "center"
  head.style.top_margin = 4
  local icon = head.add({ type = "sprite", sprite = row_sprite(row) })
  icon.style.size = 24
  icon.style.stretch_image_to_widget_size = true
  head.add({ type = "label", caption = row_name(row), style = "caption_label" })
  shared.filler(head)
  head.add({ type = "sprite-button", name = "lb-prod-item-close", sprite = "utility/close", style = "mini_button_aligned_to_text_vertically_when_centered",
    tooltip = { "lb.production-item-close" } })
  for _, side in ipairs({ { "produced", "lb.production-made-by", row.produced }, { "consumed", "lb.production-used-by", row.consumed } }) do
    local entries = {}
    for _, entry in ipairs(designs) do
      local rate = design_rate(entry, row.key, side[1])
      local unknown = side[1] == "consumed" and entry.flows.unknown and entry.flows.unknown[row.key]
      if rate > EPSILON or unknown then
        entries[#entries + 1] = { entry = entry, rate = rate, unknown = unknown }
      end
    end
    table.sort(entries, function(x, y)
      return x.rate > y.rate
    end)
    local title = parent.add({ type = "flow", direction = "horizontal" })
    title.style.top_margin = 6
    title.add({ type = "label", caption = { side[2] }, style = "caption_label" })
    shared.filler(title)
    muted(title.add({ type = "label", caption = side[3] > EPSILON and amount_text(view, row, side[3]) or "–" }))
    local card = parent.add({ type = "flow", direction = "vertical" })
    card.style.horizontally_stretchable = true
    card.style.vertical_spacing = 4
    if #entries == 0 then
      muted(card.add({ type = "label", caption = { "lb.production-item-none" } }))
    end
    for _, item in ipairs(entries) do
      local line = card.add({ type = "flow", direction = "horizontal" })
      line.style.vertical_align = "center"
      local button = line.add({ type = "sprite-button", name = "lb-prod-design-" .. item.entry.key, sprite = design_sprite(library.peek(item.entry.id)),
        style = "slot_button", tags = { key = item.entry.key }, tooltip = { "lb.production-show-one" } })
      button.style.size = 28
      local text = line.add({ type = "flow", direction = "vertical" })
      text.style.vertical_spacing = 0
      local top = text.add({ type = "flow", direction = "horizontal" })
      top.add({ type = "label", caption = short(item.entry.name, 18), tooltip = item.entry.name })
      muted(top.add({ type = "label", caption = "×" .. item.entry.count }))
      local share = side[3] > EPSILON and item.rate / side[3] or 0
      local bar = text.add({ type = "progressbar", value = math.min(1, share) })
      bar.style.width = 150
      bar.style.height = 6
      bar.style.bar_width = 6
      bar.style.color = side[1] == "produced" and { r = 0.45, g = 0.8, b = 0.4 } or { r = 0.93, g = 0.6, b = 0.3 }
      shared.filler(line)
      line.add({ type = "label", caption = item.unknown and item.rate <= EPSILON and "?" or amount_text(view, row, item.rate), style = "caption_label" })
    end
  end
end

local function production_tab(content, player)
  local totals = production.totals()
  -- (the tab's own unit: a second, a minute, an hour, or full belts)
  local unit = (storage.lb.prod_unit and storage.lb.prod_unit[player.index]) or (storage.lb.rate_unit and storage.lb.rate_unit[player.index]) or "minute"
  local belt_name, belt_rate = best_belt(player.force)
  local view = { belts = unit == "belts", factor = RATE_UNITS[unit] or 1, suffix = UNIT_SUFFIX[unit] or "/s", belt = { name = belt_name, rate = belt_rate } }

  if totals.placements == 0 then
    -- (in the same frame as the lists of the other tabs, so the window keeps its size)
    local scroll = list_frame(content)
    local box = scroll.add({ type = "frame", style = "inside_shallow_frame" })
    box.style.padding = 8
    box.style.horizontally_stretchable = true
    local empty = muted(box.add({ type = "label", caption = { "lb.production-empty" } }))
    empty.style.single_line = false
    empty.style.maximal_width = 560
    return
  end

  -- A design chosen on the right: only what its placements make and use. (One no longer placed is forgotten.)
  local filters = storage.lb.prod_filter or {}
  local chosen
  for _, entry in ipairs(totals.designs) do
    if entry.key == filters[player.index] then
      chosen = entry
    end
  end
  local rows
  local power_used, power_made = totals.power, totals.power_made
  if chosen then
    local scaled = { produced = {}, consumed = {} }
    for side, list in pairs({ produced = chosen.flows.produced, consumed = chosen.flows.consumed }) do
      for key, rate in pairs(list) do
        scaled[side][key] = rate * chosen.count
      end
    end
    scaled.unknown = chosen.flows.unknown
    rows = production.rows(scaled)
    power_used = (chosen.power_used or chosen.figures.power) * chosen.count
    power_made = (chosen.power_made or 0) * chosen.count
  else
    rows = production.rows(totals)
  end
  -- Electric power is one of the rows: made by the placements that have generators, used by all.
  if power_used > EPSILON or power_made > EPSILON then
    rows[#rows + 1] = { key = "power", type = "power", name = "electricity", produced = power_made, consumed = power_used, balance = power_made - power_used }
  end
  local brought, delivered, inside = {}, {}, {}
  local search = search_of(player)
  local selected = storage.lb.prod_item and storage.lb.prod_item[player.index]
  local selected_row
  for _, row in ipairs(rows) do
    if row.key == selected then
      selected_row = row
    end
    local searched = row.type == "power" and (answers(search, "power") or answers(search, "electricity")) or answers(search, row.name)
    if not searched then
      -- (left out by the search)
    elseif row.balance < -EPSILON or row.unknown then
      brought[#brought + 1] = row
    elseif row.balance > EPSILON then
      delivered[#delivered + 1] = row
    else
      inside[#inside + 1] = row
    end
  end
  table.sort(brought, function(x, y)
    return x.balance < y.balance
  end)
  -- (left over: the most first)
  table.sort(delivered, function(x, y)
    return x.balance > y.balance
  end)

  local scroll = list_frame(content, function(bar)
    bar.style.vertical_align = "center"
    local summary = bar.add({ type = "label", style = "subheader_caption_label", caption = { "lb.production-summary", tostring(totals.placements),
      tostring(#totals.designs), tostring(totals.machines), power_text(totals.power) } })
    summary.style.left_margin = 4
    -- (it gives way to the buttons when the window is narrow: they were pushed out of it)
    summary.style.horizontally_squashable = true
    if totals.conflicts > 0 then
      local warn = bar.add({ type = "label", caption = { "lb.production-conflicts", tostring(totals.conflicts) } })
      warn.style.font_color = shared.TONE.warn
      warn.style.left_margin = 12
    end
    shared.filler(bar)
    local info = bar.add({ type = "label", caption = "[img=info]", tooltip = { "lb.production-source-tooltip" } })
    info.style.right_margin = 6
    for _, choice in ipairs({ { "second", { "lb.unit-second" } }, { "minute", { "lb.unit-minute" } }, { "hour", { "lb.unit-hour" } },
        { "belts", "[entity=" .. belt_name .. "]", { "lb.unit-belts-tooltip", "[entity=" .. belt_name .. "]", { "entity-name." .. belt_name } } } }) do
      local button = bar.add({ type = "button", name = "lb-prod-unit-" .. choice[1], caption = choice[2], tooltip = choice[3],
        style = "tool_button", tags = { unit = choice[1] }, toggled = unit == choice[1] })
      button.style.minimal_width = 36
      button.style.horizontal_align = "center"
    end
  end)

  local columns = scroll.add({ type = "flow", direction = "horizontal" })
  columns.style.horizontal_spacing = 12
  local left = columns.add({ type = "flow", direction = "vertical" })
  left.style.horizontally_stretchable = true
  left.style.vertical_spacing = 2
  if chosen then
    local note = left.add({ type = "frame", style = "inside_shallow_frame", direction = "horizontal" })
    note.style.horizontally_stretchable = true
    note.style.padding = 8
    note.style.vertical_align = "center"
    note.style.bottom_margin = 4
    note.add({ type = "label", caption = { "lb.production-only", chosen.name, tostring(chosen.count) } }).style.font_color = shared.TONE.warn
    local clear = note.add({ type = "sprite-button", name = "lb-prod-show-all", sprite = "utility/close", tooltip = { "lb.production-show-all" },
      style = "mini_button_aligned_to_text_vertically_when_centered" })
    clear.style.left_margin = 6
  end
  item_group(left, "lb.production-brought-in", "lb.production-brought-in-hint", brought, view, selected, 1)
  item_group(left, "lb.production-delivered", "lb.production-delivered-hint", delivered, view, selected, 2)
  item_group(left, "lb.production-inside", "lb.production-inside-hint", inside, view, selected, 3)

  local right = columns.add({ type = "flow", direction = "vertical" })
  right.style.width = 300
  right.style.vertical_spacing = 4
  if selected_row then
    item_detail(right, selected_row, totals.designs, view)
    return
  end
  local panel = right.add({ type = "frame", style = "inside_shallow_frame", direction = "vertical" })
  panel.style.horizontally_stretchable = true
  panel.style.padding = 8
  local head = panel.add({ type = "label", caption = { "lb.production-designs" }, style = "caption_label" })
  head.style.top_margin = 4
  local designs = {}
  for _, entry in ipairs(totals.designs) do
    designs[#designs + 1] = entry
  end
  table.sort(designs, function(x, y)
    if x.count ~= y.count then
      return x.count > y.count
    end
    return x.name < y.name
  end)
  for _, entry in ipairs(designs) do
    if answers(search, entry.name) or chosen == entry then
      design_card(panel, entry, chosen == entry, view)
    end
  end
end

shared.production_tab = production_tab
