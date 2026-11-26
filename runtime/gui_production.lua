-- Tab: production of the main window (see gui_build.lua): what all the placements make and use together, from the designs they are made of, as one
-- table sorted by any of its columns; an item clicked opens its page (where it is made and used, and what the players set for it: left out of the
-- production, or used outside the designs too), a design clicked shows only what it makes and uses.
local shared = require("runtime.gui_shared")
local gui, library, production = shared.gui, shared.library, shared.production
local design_sprite, list_frame, short, muted = shared.design_sprite, shared.list_frame, shared.short, shared.muted
local search_of, answers, RATE_UNITS = shared.search_of, shared.answers, shared.RATE_UNITS
local format_rate = require("runtime.format").rate
local format = require("runtime.format")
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
  -- (what is made too slowly to read in the unit chosen, a legendary item or a rocket, in the unit it reads in: "5.0/h")
  return format.in_unit(rate, view.factor, production_number)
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


-- The columns of the table, and the order each one sorts in when it is first clicked (a second click turns it round). Sorted by how much of an
-- item is missing at first: the length of its bar (the share of what is used that is not made), the items missing all of it first, the left over
-- ones last; a share says the same for an item, a fluid and power, a rate in their units would not.
local COLUMNS = {
  { id = "name", caption = { "lb.col-item" }, descending = false },
  { id = "balance", caption = { "lb.col-balance" }, descending = false, right = true },
  { id = "made", caption = { "lb.col-made" }, descending = true, right = true },
  { id = "used", caption = { "lb.col-used" }, descending = true, right = true },
}
local DEFAULT_SORT = { column = "balance", descending = false }

-- The share of what is used that is missing (less than 0, down to -1) or of what is made that is left over (more than 0, up to 1): its bar.
local function bar_share(row)
  if row.balance < -EPSILON then
    return row.consumed > EPSILON and -math.min(1, -row.balance / row.consumed) or -1
  elseif row.balance > EPSILON then
    return row.produced > EPSILON and math.min(1, row.balance / row.produced) or 1
  end
  return 0
end

local function sort_value(row, column)
  if column == "name" then
    -- (by the name alone: fluids, items and power mixed, as they are shown)
    return row.type == "power" and "electricity" or tostring(row.name)
  elseif column == "made" then
    return row.produced
  elseif column == "used" then
    return row.consumed
  end
  -- (one whose use is not known is counted as missing half: among the missing ones, not lost among the balanced)
  return row.unknown and math.abs(row.balance) <= EPSILON and -0.5 or bar_share(row)
end

local function sort_rows(rows, sort)
  table.sort(rows, function(a, b)
    local x, y = sort_value(a, sort.column), sort_value(b, sort.column)
    if x ~= y then
      if sort.descending then
        return x > y
      end
      return x < y
    end
    if a.balance ~= b.balance then
      return a.balance < b.balance
    end
    return a.key < b.key
  end)
end

local function sort_of(player)
  return storage.lb.prod_sort and storage.lb.prod_sort[player.index] or DEFAULT_SORT
end

-- The headings of the table, each a button that sorts by its column; the column it is sorted by has the game's arrow.
local function sort_headers(list, sort, first)
  for _ = 1, first do
    list.add({ type = "empty-widget" })
  end
  for _, column in ipairs(COLUMNS) do
    local active = sort.column == column.id
    local cell = list.add({ type = "flow", direction = "horizontal" })
    cell.style.vertical_align = "center"
    cell.style.horizontal_spacing = 4
    if column.right then
      cell.style.horizontal_align = "right"
      cell.style.minimal_width = 72
    else
      cell.style.horizontally_stretchable = true
    end
    cell.add({ type = "button", name = "lb-prod-sort-" .. column.id, style = "lb_sort_header", caption = column.caption,
      tags = { column = column.id }, tooltip = { "lb.production-sort", column.caption } })
    if active then
      -- (the game's arrow at its size, 8: drawn in the caption it was as high as the text)
      local arrow = cell.add({ type = "sprite", sprite = "lb-sort-" .. (sort.descending and "down" or "up") })
      arrow.style.size = 8
      arrow.style.stretch_image_to_widget_size = true
    end
  end
end

-- One item as a row of the table: its slot, its name over a bar of how much
-- of it is missing (or left over), the balance, and what is made and used of it. Electric power, a fluid and an item are all shown the same way. A
-- click on it opens its page.
local function item_row(list, row, view, position)
  local tags = { key = row.key }
  local short_of = row.balance < -EPSILON
  local over = row.balance > EPSILON
  local sign = over and "+" or (short_of and "−" or "")
  local unknown = row.unknown and math.abs(row.balance) <= EPSILON
  local balance_text = unknown and "?" or (sign .. amount_text(view, row, math.abs(row.balance)))
  local tooltip = { "", "[font=default-semibold]", row_name(row), "[/font]  ", balance_text, "\n", { "lb.production-item-click" } }
  -- (a slot on light, as the game's slots there: its balance is told by the bar and the number, the same way for each row)
  local slot = list.add({ type = "sprite-button", name = "lb-prod-item-" .. position, sprite = row_sprite(row), tags = tags, tooltip = tooltip,
    style = "slot_button_in_shallow_frame" })
  slot.style.size = 36
  -- (an item of a quality: its quality in the corner, as the game shows it)
  local _, quality = item_key.split(row.name)
  if row.type == "item" and quality then
    pcall(function() slot.quality = quality end)
  end
  local middle = list.add({ type = "flow", name = "lb-prod-itemname-" .. position, direction = "vertical", tags = tags, tooltip = tooltip })
  middle.style.vertical_spacing = 2
  middle.style.horizontally_stretchable = true
  local name = middle.add({ type = "label", caption = row_name(row) })
  name.ignored_by_interaction = true
  name.style.minimal_width = 120
  if row.excluded then
    name.caption = { "", row_name(row), "  ", { "lb.production-left-out" } }
    name.style.font_color = shared.TONE.muted
  end
  local bar = middle.add({ type = "progressbar", value = math.abs(bar_share(row)) })
  bar.ignored_by_interaction = true
  bar.style.horizontally_stretchable = true
  bar.style.height = 6
  bar.style.bar_width = 6
  bar.style.color = short_of and shared.BAR.error or (over and shared.BAR.ok or shared.BAR.neutral)
  local net = list.add({ type = "label", caption = balance_text, style = "caption_label" })
  net.style.font_color = row.excluded and shared.TONE.muted or (short_of and shared.TONE.error or (over and shared.TONE.ok or shared.TONE.muted))
  local made = muted(list.add({ type = "label", caption = row.produced > EPSILON and amount_text(view, row, row.produced) or "–" }))
  local used_text = (row.unknown and row.consumed <= EPSILON) and "?" or (row.consumed > EPSILON and amount_text(view, row, row.consumed) or "–")
  local used = muted(list.add({ type = "label", caption = row.extra and { "", used_text, " *" } or used_text,
    tooltip = row.extra and { "lb.production-outside-tooltip", amount_text(view, row, row.extra) } or nil }))
  for _, cell in ipairs({ net, made, used }) do
    cell.style.minimal_width = 72
    cell.style.horizontal_align = "right"
  end
end

-- The unit buttons of the tab, in the subheader of the table and of an item's page.
local function unit_buttons(bar, view, unit)
  local belt_name = view.belt.name
  for _, choice in ipairs({ { "second", { "lb.unit-second" } }, { "minute", { "lb.unit-minute" } }, { "hour", { "lb.unit-hour" } },
      { "belts", "[entity=" .. belt_name .. "]", { "lb.unit-belts-tooltip", "[entity=" .. belt_name .. "]", { "entity-name." .. belt_name } } } }) do
    local button = bar.add({ type = "button", name = "lb-prod-unit-" .. choice[1], caption = choice[2], tooltip = choice[3],
      style = "tool_button", tags = { unit = choice[1] }, toggled = unit == choice[1] })
    button.style.minimal_width = 36
    button.style.horizontal_align = "center"
  end
end

-- A rate typed by the player in the tab's unit, as a rate a second (with full belts chosen: a second, as fluids are counted then).
function gui.production_typed_rate(player, text)
  local unit = (storage.lb.prod_unit and storage.lb.prod_unit[player.index]) or (storage.lb.rate_unit and storage.lb.rate_unit[player.index]) or "second"
  local number = tonumber(text)
  if not number or number < 0 then
    return nil
  end
  return unit == "belts" and number or number / (RATE_UNITS[unit] or 1)
end

local function typed_amount(view, rate)
  local value = view.belts and rate or rate * view.factor
  return value >= 100 and string.format("%.0f", value) or string.format("%.3g", value)
end

-- The page of an item: what is made and used of it in all, which designs make it and which use it (each with its share), and what the players set for
-- it: whether the production sees to it at all, and how much of it is used outside the designs.
local function item_page(content, row, totals, view, unit)
  local scroll = shared.light_frame(content, function(bar)
    local back = shared.tool_button(bar, "lb-prod-item-close", "utility/backward_arrow_black", { "lb.production-item-close" })
    back.style.right_margin = 4
    local icon = bar.add({ type = "sprite", sprite = row_sprite(row) })
    icon.style.size = 24
    icon.style.stretch_image_to_widget_size = true
    bar.add({ type = "label", caption = row_name(row), style = "subheader_caption_label" })
    shared.filler(bar)
    unit_buttons(bar, view, unit)
  end)
  -- What is made and used of it in all, and the balance with its bar.
  local short_of, over = row.balance < -EPSILON, row.balance > EPSILON
  local figures = scroll.add({ type = "table", column_count = 3 })
  figures.style.horizontal_spacing = 32
  for _, entry in ipairs({
      { "lb.col-made", row.produced > EPSILON and amount_text(view, row, row.produced) or "–" },
      { "lb.col-used", row.consumed > EPSILON and amount_text(view, row, row.consumed) or ((row.unknown and "?") or "–") },
      { "lb.col-balance", (over and "+" or (short_of and "−" or "")) .. amount_text(view, row, math.abs(row.balance)),
        short_of and shared.TONE.error or (over and shared.TONE.ok or nil) } }) do
    local cell = figures.add({ type = "flow", direction = "vertical" })
    cell.style.vertical_spacing = 0
    muted(cell.add({ type = "label", caption = { entry[1] } }))
    local number = cell.add({ type = "label", caption = entry[2], style = "heading_2_label" })
    if entry[3] then
      number.style.font_color = entry[3]
    end
  end
  local bar = scroll.add({ type = "progressbar", value = math.abs(bar_share(row)) })
  bar.style.horizontally_stretchable = true
  bar.style.height = 8
  bar.style.bar_width = 8
  bar.style.top_margin = 4
  bar.style.color = short_of and shared.BAR.error or (over and shared.BAR.ok or shared.BAR.neutral)
  muted(scroll.add({ type = "label", caption = short_of and { "lb.production-page-short" } or (over and { "lb.production-page-over" }
    or { "lb.production-page-even" }) })).style.top_margin = 2

  -- Made by and used by, side by side.
  local sides = scroll.add({ type = "flow", direction = "horizontal" })
  sides.style.horizontal_spacing = 24
  sides.style.top_margin = 12
  for _, side in ipairs({ { "produced", "lb.production-made-by", row.produced }, { "consumed", "lb.production-used-by", row.consumed } }) do
    local column = sides.add({ type = "flow", direction = "vertical" })
    column.style.horizontally_stretchable = true
    column.style.vertical_spacing = 4
    local title = column.add({ type = "flow", direction = "horizontal" })
    title.add({ type = "label", caption = { side[2] }, style = "caption_label" })
    shared.filler(title)
    muted(title.add({ type = "label", caption = side[3] > EPSILON and amount_text(view, row, side[3]) or "–" }))
    local entries = {}
    for _, entry in ipairs(totals.designs) do
      local rate = design_rate(entry, row.key, side[1])
      local unknown = side[1] == "consumed" and entry.flows.unknown and entry.flows.unknown[row.key]
      if rate > EPSILON or unknown then
        entries[#entries + 1] = { entry = entry, rate = rate, unknown = unknown }
      end
    end
    table.sort(entries, function(x, y)
      return x.rate > y.rate
    end)
    local list = column.add({ type = "table", column_count = 3, draw_horizontal_lines = true })
    list.style.horizontally_stretchable = true
    list.style.horizontal_spacing = 8
    list.style.vertical_spacing = 4
    list.style.column_alignments[3] = "right"
    for _, item in ipairs(entries) do
      -- (a click goes to its placements on the map, the next one each click: on this page, showing only what it makes changed the bars of the
      -- item, which said nothing new)
      local button = list.add({ type = "sprite-button", name = "lb-prod-goto-" .. side[1] .. "-" .. item.entry.key,
        sprite = design_sprite(library.peek(item.entry.id)), style = "slot_button_in_shallow_frame", tags = { definition = item.entry.id },
        tooltip = { "lb.production-goto" } })
      button.style.size = 32
      local text = list.add({ type = "flow", direction = "vertical" })
      text.style.vertical_spacing = 2
      text.style.horizontally_stretchable = true
      local top = text.add({ type = "flow", direction = "horizontal" })
      top.add({ type = "label", caption = short(item.entry.name, 26), tooltip = item.entry.name })
      muted(top.add({ type = "label", caption = "×" .. item.entry.count }))
      local share = side[3] > EPSILON and item.rate / side[3] or 0
      local share_bar = text.add({ type = "progressbar", value = math.min(1, share) })
      share_bar.style.horizontally_stretchable = true
      share_bar.style.height = 6
      share_bar.style.bar_width = 6
      share_bar.style.color = side[1] == "produced" and shared.BAR.ok or shared.BAR.warn
      local rate = list.add({ type = "label", caption = item.unknown and item.rate <= EPSILON and "?" or amount_text(view, row, item.rate), style = "caption_label" })
      rate.style.minimal_width = 64
      rate.style.horizontal_align = "right"
    end
    if side[1] == "consumed" and row.extra then
      local icon = list.add({ type = "sprite", sprite = "utility/export" })
      icon.style.size = 32
      icon.style.stretch_image_to_widget_size = true
      list.add({ type = "label", caption = { "lb.production-outside" } }).style.horizontally_stretchable = true
      local rate = list.add({ type = "label", caption = amount_text(view, row, row.extra), style = "caption_label" })
      rate.style.minimal_width = 64
      rate.style.horizontal_align = "right"
    end
    if #entries == 0 and not (side[1] == "consumed" and row.extra) then
      muted(column.add({ type = "label", caption = { "lb.production-item-none" } }))
    end
  end

  -- What the players set for this item: a section with its heading, as the game's own windows have.
  local section = scroll.add({ type = "frame", style = "bordered_frame", direction = "vertical", caption = { "lb.production-settings" } })
  section.style.horizontally_stretchable = true
  section.style.top_margin = 16
  local setting = production.setting(row.key)
  section.add({ type = "checkbox", name = "lb-prod-exclude", state = setting.excluded == true, caption = { "lb.production-exclude" },
    tooltip = { "lb.production-exclude-tooltip" }, tags = { key = row.key } })
  local extra = section.add({ type = "flow", direction = "horizontal" })
  extra.style.vertical_align = "center"
  extra.style.horizontal_spacing = 8
  extra.style.top_margin = 4
  extra.add({ type = "label", caption = { "lb.production-extra" }, tooltip = { "lb.production-extra-tooltip" } })
  local field = extra.add({ type = "textfield", name = "lb-prod-extra", text = setting.extra and typed_amount(view, setting.extra) or "",
    numeric = true, allow_decimal = true, allow_negative = false, lose_focus_on_confirm = true, tags = { key = row.key },
    tooltip = { "lb.production-extra-tooltip" } })
  field.style.width = 80
  muted(extra.add({ type = "label", caption = view.belts and "/s" or view.suffix }))
  shared.tool_button(extra, "lb-prod-extra-ok", "utility/check_mark", { "lb.production-extra-ok" }, { key = row.key })
end

-- A surface's name as players know it: the planet's (in their language), a space platform's own name, else the surface's.
local function surface_caption(index)
  local surface = game.surfaces[index]
  if not surface then
    return "?"
  end
  local ok, caption = pcall(function()
    if surface.platform then
      return surface.platform.name
    end
    if surface.planet then
      return { "space-location-name." .. surface.planet.name }
    end
    return nil
  end)
  if ok and caption then
    return caption
  end
  return surface.localised_name or surface.name
end

local function production_tab(content, player)
  -- (with placements on more than one surface, the tab shows those of one of them, or all: chosen at the top, each player their own)
  local surfaces = production.surfaces()
  local chosen_surface = storage.lb.prod_surface and storage.lb.prod_surface[player.index]
  local known = false
  for _, entry in ipairs(surfaces) do
    known = known or entry.index == chosen_surface
  end
  if not known then
    chosen_surface = nil
  end
  local totals = production.totals(chosen_surface)
  -- (the tab's own unit: a second, a minute, an hour, or full belts)
  local unit = (storage.lb.prod_unit and storage.lb.prod_unit[player.index]) or (storage.lb.rate_unit and storage.lb.rate_unit[player.index]) or "second"
  local belt_name, belt_rate = best_belt(player.force)
  local view = { belts = unit == "belts", factor = RATE_UNITS[unit] or 1, suffix = UNIT_SUFFIX[unit] or "/s", belt = { name = belt_name, rate = belt_rate } }

  if totals.placements == 0 then
    -- (in the same frame as the lists of the other tabs, so the window keeps its size)
    shared.list_note(list_frame(content), { "lb.production-empty" })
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
  if not chosen then
    -- (what the players set: the use outside the designs is no one design's)
    production.with_settings(rows)
  end

  local selected = storage.lb.prod_item and storage.lb.prod_item[player.index]
  for _, row in ipairs(rows) do
    if row.key == selected then
      item_page(content, row, totals, view, unit)
      return
    end
  end

  local show_excluded = storage.lb.prod_show_excluded and storage.lb.prod_show_excluded[player.index]
  local search = search_of(player)
  local shown, excluded = {}, 0
  for _, row in ipairs(rows) do
    local searched = row.type == "power" and (answers(search, "power") or answers(search, "electricity")) or answers(search, row.name)
    if row.excluded then
      excluded = excluded + 1
    end
    if searched and (show_excluded or not row.excluded) then
      shown[#shown + 1] = row
    end
  end
  local sort = sort_of(player)
  sort_rows(shown, sort)

  local scroll = shared.light_frame(content, function(bar)
    if #surfaces > 1 then
      local items, selected, indexes = { { "lb.production-all-surfaces" } }, 1, { false }
      for _, entry in ipairs(surfaces) do
        items[#items + 1] = { "", surface_caption(entry.index), " (", tostring(entry.count), ")" }
        indexes[#indexes + 1] = entry.index
        if entry.index == chosen_surface then
          selected = #items
        end
      end
      local dropdown = bar.add({ type = "drop-down", name = "lb-prod-surface", items = items, selected_index = selected,
        tooltip = { "lb.production-surface-tip" }, tags = { surfaces = indexes } })
      dropdown.style.right_margin = 8
    end
    local summary = bar.add({ type = "label", style = "subheader_caption_label", caption = { "lb.production-summary", tostring(totals.placements),
      tostring(#totals.designs), tostring(totals.machines), power_text(totals.power) } })
    -- (it gives way to the buttons when the window is narrow: they were pushed out of it)
    summary.style.horizontally_squashable = true
    if totals.conflicts > 0 then
      -- (a click opens the placements, where the blueprints with conflicts come first)
      local warn = bar.add({ type = "button", name = "lb-prod-conflicts", caption = { "lb.production-conflicts", tostring(totals.conflicts) },
        tooltip = { "lb.production-conflicts-tip" }, style = "lb_sort_header" })
      warn.style.font_color = shared.TONE.warn
      warn.style.left_margin = 12
    end
    shared.filler(bar)
    if excluded > 0 then
      local box = bar.add({ type = "checkbox", name = "lb-prod-show-excluded", state = show_excluded == true,
        caption = { "lb.production-show-left-out", tostring(excluded) }, tooltip = { "lb.production-show-left-out-tooltip" } })
      box.style.right_margin = 8
    end
    local info = bar.add({ type = "label", caption = "[img=info]", tooltip = { "lb.production-source-tooltip" } })
    info.style.right_margin = 6
    unit_buttons(bar, view, unit)
  end)

  local columns = scroll.add({ type = "flow", direction = "horizontal" })
  columns.style.horizontal_spacing = 12
  local left = columns.add({ type = "flow", direction = "vertical" })
  left.style.horizontally_stretchable = true
  left.style.vertical_spacing = 4
  if chosen then
    local note = left.add({ type = "flow", direction = "horizontal" })
    note.style.vertical_align = "center"
    note.add({ type = "label", caption = { "lb.production-only", chosen.name, tostring(chosen.count) } }).style.font_color = shared.TONE.warn
    local clear = note.add({ type = "sprite-button", name = "lb-prod-show-all", sprite = "utility/close_black", tooltip = { "lb.production-show-all" },
      style = "mini_button_aligned_to_text_vertically_when_centered" })
    clear.style.left_margin = 6
  end
  local list = left.add({ type = "table", name = "lb-prod-table", column_count = 5, draw_horizontal_lines = true })
  list.style.horizontally_stretchable = true
  list.style.horizontal_spacing = 8
  list.style.vertical_spacing = 2
  for index = 3, 5 do
    list.style.column_alignments[index] = "right"
  end
  sort_headers(list, sort, 1)
  for position, row in ipairs(shown) do
    item_row(list, row, view, position)
  end
  if #shown == 0 then
    muted(left.add({ type = "label", caption = { "lb.production-none-shown" } }))
  end

  -- The placed designs on the right, in a list box as the game's: a click shows only what one of them makes and uses.
  local right = columns.add({ type = "flow", direction = "vertical" })
  right.style.width = 290
  right.style.vertical_spacing = 4
  right.add({ type = "label", caption = { "lb.production-designs" }, style = "caption_label" })
  local box = right.add({ type = "frame", style = "deep_frame_in_shallow_frame", direction = "vertical" })
  box.style.horizontally_stretchable = true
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
      design_card(box, entry, chosen == entry, view)
    end
  end
end

shared.production_tab = production_tab
