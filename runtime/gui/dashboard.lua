-- The efficiency dashboard of the editing area: what the machines of the design could make at most, what they make, and what holds them back, from
-- the last figures of the flow solver (open.flow_report). An analysis window of its own, apart from the design's editing: it shows the biggest
-- problems first (machines grouped by what holds them back, with how much of a machine each loses), then the machines, then what the design makes and
-- uses of each item.
local shared = require("runtime.gui.shared")
local words = require("runtime.base.words")
local gui, open_window, destroy, title_bar = shared.gui, shared.open_window, shared.destroy, shared.title_bar
local lab = shared.lab
local root_cause = require("runtime.flow.root_cause")
local flow_graph = require("runtime.flow.flow_graph")

local item_key = require("runtime.base.item_key")
local WINDOW = "lb-dashboard"
local WIDTH = 640

local function item_icon(name)
  return item_key.icon(name)
end

-- (see format.rate: two significant digits below one)
local rate_text = require("runtime.base.format").rate

local function item_label(name)
  return item_key.localised(prototypes.fluid[name] and "fluid" or "item", name)
end

-- An item (or fluid) by its picture, with its name in the tooltip.
local function item_button(parent, name, tooltip)
  local button = parent.add({ type = "sprite-button", sprite = (prototypes.fluid[item_key.name(name)] and "fluid/" or "item/") .. item_key.name(name), style = "slot_button_in_shallow_frame", tooltip = tooltip })
  -- (an item of a quality: the quality in the corner)
  local _, quality = item_key.split(name)
  if quality then
    pcall(function() button.quality = quality end)
  end
  button.style.size = 36
  return button
end

-- A bar for how much of what is possible is done.
local function ratio_bar(parent, fraction, width, tooltip)
  local bar = parent.add({ type = "progressbar", value = math.max(0, math.min(1, fraction)), tooltip = tooltip })
  bar.style.width = width
  bar.style.height = 12
  bar.style.bar_width = 12
  bar.style.color = shared.share_bar(fraction)
  return bar
end

-- One line of text for the reason a machine is held back (the overlay's own text, on one line).
local function reason_of(machine)
  local lines = lab.machine_efficiency_lines(machine)
  if not lines then
    return ""
  end
  return words.join({ table.unpack(lines, 2) }, " ")
end

-- What a machine makes and takes, a second, at the rate it works and at the most it could: { item = { actual, max } } for each side.
local function flows_of(machine)
  local recipe = machine.recipe and prototypes.recipe[machine.recipe]
  local made, used = {}, {}
  if not recipe then
    return made, used
  end
  -- (what one craft gives as the solver counted it, productivity included: an electromagnetic plant's own 50 % with its modules and the research
  -- for the recipe; by item, all qualities together)
  local given = {}
  for key, amount in pairs(machine.gives or {}) do
    local name = item_key.name(key)
    given[name] = (given[name] or 0) + amount
  end
  for _, product in ipairs(recipe.products or {}) do
    local per = given[product.name] or flow_graph.product_amount(product)
    made[product.name] = { actual = per * (machine.crafts or 0), max = per * (machine.max or 0) }
  end
  for _, ingredient in ipairs(recipe.ingredients or {}) do
    used[ingredient.name] = { actual = ingredient.amount * (machine.crafts or 0), max = ingredient.amount * (machine.max or 0) }
  end
  return made, used
end

-- The analysis of a report: the machines with what they lose, the groups of machines held back by the same thing, and the totals by item.
local function analyse(report)
  local machines, made_total, used_total = {}, {}, {}
  local working = 0
  for _, machine in ipairs(report.machines or {}) do
    if machine.recipe and (machine.max or 0) > 0 then
      local fraction = math.min(1, (machine.crafts or 0) / machine.max)
      local made, used = flows_of(machine)
      local entry = { machine = machine, fraction = fraction, lost = 1 - fraction, made = made, used = used, reason = reason_of(machine) }
      machines[#machines + 1] = entry
      if fraction >= root_cause.HELD then
        working = working + 1
      end
      for name, flow in pairs(made) do
        made_total[name] = made_total[name] or { actual = 0, max = 0 }
        made_total[name].actual = made_total[name].actual + flow.actual
        made_total[name].max = made_total[name].max + flow.max
      end
      for name, flow in pairs(used) do
        used_total[name] = used_total[name] or { actual = 0, max = 0 }
        used_total[name].actual = used_total[name].actual + flow.actual
        used_total[name].max = used_total[name].max + flow.max
      end
    end
  end
  table.sort(machines, function(a, b)
    if a.lost ~= b.lost then
      return a.lost > b.lost
    end
    return a.machine.x < b.machine.x
  end)
  -- The problems at the bottom of it all, the one whose fixing brings most first (the loss counts every machine that waits on it, however far down).
  local list = root_cause.resolve(report.machines)
  return { machines = machines, groups = list, working = working, made = made_total, used = used_total }
end

local function names_sorted(set)
  local names = {}
  for name in pairs(set) do
    names[#names + 1] = name
  end
  table.sort(names)
  return names
end

local function heading(parent, caption)
  local label = parent.add({ type = "label", caption = caption, style = "caption_label" })
  label.style.top_margin = 8
  return label
end

local function percent_label(parent, fraction)
  local percent = math.floor(fraction * 100 + 0.5)
  local label = parent.add({ type = "label", caption = percent .. "%" })
  label.style.width = 44
  label.style.horizontal_align = "right"
  label.style.font_color = shared.percent_tone(percent)
  return label
end

local function flows_text(flows, separator)
  local parts = {}
  for _, name in ipairs(names_sorted(flows)) do
    parts[#parts + 1] = item_icon(name) .. " " .. rate_text(flows[name].actual) .. " / " .. rate_text(flows[name].max)
  end
  return table.concat(parts, separator or "  ")
end

-- What a bar and its "now of at most" say, for its tooltip: the amount now, the most there could be, and the share.
local function flow_tip(flow)
  local share = flow.max > 0 and math.floor(flow.actual / flow.max * 100 + 0.5) or 0
  return { "lb.dash-flow-tip", rate_text(flow.actual), rate_text(flow.max), share }
end

-- "now of at most" a second.
local function amount_caption(flow)
  return { "lb.dash-amount", rate_text(flow.actual), rate_text(flow.max) }
end

-- What the design takes in and gives out, a second: of each item the machines use more than they make, and make more than they use (the rest is
-- passed on inside the design). Each as { actual, max }.
local function net_flows(result)
  local into, out = {}, {}
  local all = {}
  for name in pairs(result.made) do all[name] = true end
  for name in pairs(result.used) do all[name] = true end
  for name in pairs(all) do
    local made, used = result.made[name] or { actual = 0, max = 0 }, result.used[name] or { actual = 0, max = 0 }
    if used.actual > made.actual + 1e-6 or used.max > made.max + 1e-6 then
      into[name] = { actual = math.max(0, used.actual - made.actual), max = math.max(0, used.max - made.max) }
    end
    if made.actual > used.actual + 1e-6 or made.max > used.max + 1e-6 then
      out[name] = { actual = math.max(0, made.actual - used.actual), max = math.max(0, made.max - used.max) }
    end
  end
  return into, out
end

local function flow_lines(parent, flows)
  local names = names_sorted(flows)
  if #names == 0 then
    parent.add({ type = "label", caption = { "lb.dash-nothing" } }).style.font_color = shared.TONE.muted
    return
  end
  for _, name in ipairs(names) do
    local flow = flows[name]
    local line = shared.row(parent, 6)
    item_button(line, name, { "", item_label(name), "\n", flow_tip(flow) })
    ratio_bar(line, flow.max > 0 and flow.actual / flow.max or 0, 150, flow_tip(flow))
    line.add({ type = "label", caption = amount_caption(flow), tooltip = flow_tip(flow) })
  end
end

-- The summary: how good the design is in a few numbers, what goes in and out, how each kind of machine does, and the biggest problems. Items and
-- machines are shown by their pictures (the name is in the tooltip), with a bar for how much of the possible they do.
local function summary_tab(column, result)
  local machines = result.machines
  local sum, full = 0, 0
  local by_kind = {}
  for _, entry in ipairs(machines) do
    sum = sum + entry.fraction
    if entry.fraction >= root_cause.HELD then
      full = full + 1
    end
    local kind = by_kind[entry.machine.name] or { name = entry.machine.name, count = 0, sum = 0 }
    kind.count = kind.count + 1
    kind.sum = kind.sum + entry.fraction
    by_kind[entry.machine.name] = kind
  end
  local average = #machines > 0 and sum / #machines or 0
  local percent = math.floor(average * 100 + 0.5)
  local color = shared.percent_tone(percent)
  local top = shared.row(column, 14)
  local big = top.add({ type = "label", caption = percent .. "%", style = "heading_2_label" })
  big.style.font = "heading-1"
  big.style.font_color = color
  local words = top.add({ type = "label", caption = { "lb.dash-score", full, #machines } })
  words.style.single_line = false
  words.style.maximal_width = 420
  local into, out = net_flows(result)
  local columns = column.add({ type = "table", column_count = 2 })
  columns.style.horizontal_spacing = 12
  columns.style.vertical_spacing = 4
  local function head(caption)
    local row = shared.row(columns, 4)
    row.add({ type = "label", caption = caption, style = "caption_label" })
    shared.info_icon(row, { "lb.dash-rates-tip" })
  end
  head({ "lb.dash-in" })
  head({ "lb.dash-out" })
  flow_lines(shared.column(columns, 2), into)
  flow_lines(shared.column(columns, 2), out)
  local kinds_head = shared.row(column, 4)
  kinds_head.style.top_margin = 8
  kinds_head.add({ type = "label", caption = { "lb.dash-kinds" }, style = "caption_label" })
  shared.info_icon(kinds_head, { "lb.dash-kinds-tip" })
  local kinds = {}
  for _, kind in pairs(by_kind) do
    kinds[#kinds + 1] = kind
  end
  table.sort(kinds, function(a, b)
    return a.name < b.name
  end)
  for _, kind in ipairs(kinds) do
    local line = shared.row(column, 6)
    local button = line.add({ type = "sprite-button", sprite = "entity/" .. kind.name, style = "slot_button_in_shallow_frame", tooltip = { "entity-name." .. kind.name } })
    button.style.size = 36
    local average = math.floor(kind.sum / kind.count * 100 + 0.5)
    local tip = { "lb.dash-kind-tip", kind.count, average }
    ratio_bar(line, kind.sum / kind.count, 150, tip)
    line.add({ type = "label", caption = { "lb.dash-kind-line", kind.count, average }, tooltip = tip })
  end
  heading(column, { "lb.dash-problems" })
  if #result.groups == 0 then
    column.add({ type = "label", caption = { "lb.dash-none" } })
  end
  -- The biggest problems: machines held back by the same thing, the one that loses most first. "-n" is how many machines' worth of work is missing.
  for index, group in ipairs(result.groups) do
    if index > 5 then
      break
    end
    local line = shared.row(column, 8)
    local lost = line.add({ type = "label", caption = string.format("-%.1f", group.lost), tooltip = { "lb.dash-lost-tip" } })
    lost.style.width = 44
    lost.style.horizontal_align = "right"
    lost.style.font_color = shared.TONE.error
    local icons = {}
    for _, entry in ipairs(group.machines) do
      icons[entry.machine.recipe] = (icons[entry.machine.recipe] or 0) + 1
    end
    local recipes = {}
    for _, name in ipairs(names_sorted(icons)) do
      recipes[#recipes + 1] = icons[name] .. "x [recipe=" .. name .. "]"
    end
    local texts = line.add({ type = "flow", direction = "vertical" })
    texts.style.vertical_spacing = 0
    local cause = texts.add({ type = "label", caption = { "lb.dash-cause-" .. group.kind, item_icon(group.item) } })
    cause.style.single_line = false
    cause.style.maximal_width = WIDTH - 90
    local affected = texts.add({ type = "label", caption = { "", { "lb.dash-holds-back" }, " ", table.concat(recipes, "  ") } })
    affected.style.single_line = false
    affected.style.maximal_width = WIDTH - 90
    affected.style.font_color = shared.TONE.muted
  end
end

-- Every machine, the one losing most first: how much of its work it does, what it makes and takes a second (now / at the most), and why it is held
-- back. Machines alike in all of that (the same building and recipe, the same share, the same amounts and the same reason) are one row, with how many;
-- the button at its end takes the view to them, the next of them at each press.
local function machines_tab(column, result)
  local rows, by_key = {}, {}
  for _, entry in ipairs(result.machines) do
    local machine = entry.machine
    local key = table.concat({ machine.name, machine.recipe or "", tostring(machine.quality or ""), math.floor(entry.fraction * 100 + 0.5),
      flows_text(entry.made), flows_text(entry.used), words.flat(entry.reason) }, "|")
    local row = by_key[key]
    if not row then
      row = { entry = entry, positions = {} }
      by_key[key] = row
      rows[#rows + 1] = row
    end
    row.positions[#row.positions + 1] = { x = machine.x, y = machine.y }
  end
  local grid = column.add({ type = "table", name = "lb-dash-machines", column_count = 6, style = "table" })
  grid.style.horizontal_spacing = 12
  grid.style.vertical_spacing = 4
  grid.add({ type = "empty-widget" })
  grid.add({ type = "empty-widget" })
  grid.add({ type = "label", caption = { "", { "lb.dash-makes" }, " [img=info]" }, style = "caption_label", tooltip = { "lb.dash-machine-makes-tip" } })
  grid.add({ type = "label", caption = { "", { "lb.dash-uses" }, " [img=info]" }, style = "caption_label", tooltip = { "lb.dash-machine-makes-tip" } })
  grid.add({ type = "empty-widget" })
  grid.add({ type = "empty-widget" })
  for index, row in ipairs(rows) do
    local entry = row.entry
    local machine = entry.machine
    local count = #row.positions
    local picture = grid.add({ type = "sprite-button", sprite = "entity/" .. machine.name, style = "transparent_slot", number = count > 1 and count or nil,
      tooltip = { "", "[recipe=" .. machine.recipe .. "] ", { "lb.dash-machine-count", count } } })
    picture.style.size = 32
    percent_label(grid, entry.fraction).tooltip = { "lb.dash-machine-share-tip" }
    grid.add({ type = "label", caption = flows_text(entry.made, "\n") })
    grid.add({ type = "label", caption = flows_text(entry.used, "\n") })
    local why = grid.add({ type = "label", caption = entry.reason })
    why.style.single_line = false
    why.style.maximal_width = 180
    why.style.font_color = shared.TONE.muted
    local go = grid.add({ type = "sprite-button", name = "lb-dash-go-" .. index, sprite = "utility/center", style = "tool_button",
      tooltip = { "lb.dash-go-tip", count }, tags = { action = "lb-dash-go", positions = row.positions } })
    go.style.size = 24
    go.style.padding = 2
  end
end

-- What the design makes and uses of each item, in all: from what comes in (nothing in the design makes it), through the intermediate products in the
-- order they are made, to what goes out (nothing in the design uses it). Each with a bar for how much of what is possible is done, for making and for using.
local function items_tab(column, result)
  local ingredients_of = {}
  for _, entry in ipairs(result.machines) do
    local recipe = prototypes.recipe[entry.machine.recipe]
    for _, product in ipairs(recipe and recipe.products or {}) do
      local list = ingredients_of[product.name] or {}
      ingredients_of[product.name] = list
      for _, ingredient in ipairs(recipe.ingredients or {}) do
        list[#list + 1] = ingredient.name
      end
    end
  end
  -- (how many steps from the inputs: an item is one step after the latest of what it is made of)
  local depths = {}
  local function depth(name, seen)
    if depths[name] then
      return depths[name]
    end
    if not ingredients_of[name] or seen[name] then
      return 0
    end
    seen[name] = true
    local deepest = 0
    for _, ingredient in ipairs(ingredients_of[name]) do
      deepest = math.max(deepest, depth(ingredient, seen))
    end
    seen[name] = nil
    depths[name] = deepest + 1
    return depths[name]
  end
  local all = {}
  for name in pairs(result.made) do all[name] = true end
  for name in pairs(result.used) do all[name] = true end
  local sections = { inputs = {}, middle = {}, outputs = {} }
  for name in pairs(all) do
    local made, used = result.made[name], result.used[name]
    local section = (not made or made.max <= 0) and "inputs" or (not used or used.max <= 0) and "outputs" or "middle"
    table.insert(sections[section], name)
  end
  for _, list in pairs(sections) do
    table.sort(list, function(a, b)
      local da, db = depth(a, {}), depth(b, {})
      if da ~= db then
        return da < db
      end
      return a < b
    end)
  end
  local function cell(parent, flow)
    local row = shared.row(parent, 6)
    if not flow then
      row.add({ type = "empty-widget" }).style.width = 150
      return
    end
    ratio_bar(row, flow.max > 0 and flow.actual / flow.max or 0, 110, flow_tip(flow))
    local label = row.add({ type = "label", caption = amount_caption(flow), tooltip = flow_tip(flow) })
    label.style.minimal_width = 90
  end
  for _, key in ipairs({ "inputs", "middle", "outputs" }) do
    local list = sections[key]
    if #list > 0 then
      local head = shared.row(column, 4)
      head.add({ type = "label", caption = { "lb.dash-items-" .. key }, style = "caption_label" })
      shared.info_icon(head, { "lb.dash-items-" .. key .. "-tip" })
      -- (what comes in is only used, what goes out only made)
      local makes, uses = key ~= "inputs", key ~= "outputs"
      local grid = column.add({ type = "table", column_count = 1 + (makes and 1 or 0) + (uses and 1 or 0) })
      grid.style.horizontal_spacing = 12
      grid.style.vertical_spacing = 4
      -- (the columns are named only where there are two: under "Coming in" a heading "Uses", under "Going out" one "Makes", said it twice)
      if makes and uses then
        grid.add({ type = "empty-widget" })
        grid.add({ type = "label", caption = { "", { "lb.dash-makes" }, " [img=info]" }, style = "caption_label", tooltip = { "lb.dash-makes-tip" } })
        grid.add({ type = "label", caption = { "", { "lb.dash-uses" }, " [img=info]" }, style = "caption_label", tooltip = { "lb.dash-uses-tip" } })
      end
      for _, name in ipairs(list) do
        item_button(grid, name, item_label(name))
        if makes then
          cell(grid, result.made[name])
        end
        if uses then
          cell(grid, result.used[name])
        end
      end
    end
  end
end

-- The progress bar of the figures in an open dashboard (see lab/flow.lua), or nil.
function gui.dashboard_bar(frame)
  local body = frame and frame.valid and frame["lb-dashboard-body"]
  local deep = body and body["lb-dash-deep"]
  return deep and deep["lb-dash-bar"]
end

local function fill(player, frame)
  local body = frame["lb-dashboard-body"]
  local old_bar = gui.dashboard_bar(frame)
  local progress_value = old_bar and old_bar.value or 1
  if body then
    body.destroy()
  end
  local open = storage.lb.lab and storage.lb.lab.open and storage.lb.lab.open[player.index]
  local report = open and open.flow_report
  body = frame.add({ type = "flow", name = "lb-dashboard-body", direction = "vertical" })
  local height = math.floor(player.display_resolution.height / (player.display_scale or 1) * 0.7)
  -- As the main window's tabs: in an inside deep frame, the lists on the light content of the tabs.
  local deep = body.add({ type = "frame", name = "lb-dash-deep", style = "inside_deep_frame", direction = "vertical" })
  -- (the same thin bar as in the toolbar: full while the figures are current, filling while they are worked out again; at the top of the content,
  -- not between the title bar and it, docs/gui-design.md rule 1)
  local progress = deep.add({ type = "progressbar", name = "lb-dash-bar", value = progress_value })
  progress.style.horizontally_stretchable = true
  progress.style.height = 5
  progress.style.bar_width = 5
  progress.style.color = progress_value >= 1 and { r = 43 / 255, g = 227 / 255, b = 39 / 255 } or { r = 1, g = 0.6, b = 0.1 }
  -- (in a tab its light content holds the list as it is, with no frame of its own; on the window, a light frame drawn for the window's grey)
  local function scroll_in(parent, on_window)
    local shallow = parent.add({ type = "frame", style = on_window and "inside_shallow_frame" or "lb_plain_frame", direction = "vertical" })
    shallow.style.horizontally_stretchable = true
    shallow.style.padding = 0
    local scroll = shallow.add({ type = "scroll-pane", style = "naked_scroll_pane", horizontal_scroll_policy = "never", vertical_scroll_policy = "auto" })
    -- (the same height for every tab, so the window does not change size with the tab)
    scroll.style.maximal_height = math.floor(height * 0.8)
    scroll.style.minimal_height = math.floor(height * 0.8)
    scroll.style.minimal_width = WIDTH
    scroll.style.padding = 0
    -- (as the game's tab contents: an invisible frame of 12 around a flow with the spacing of two modules; the scroll pane adds none, so the
    -- content is 12 in from the frame, as in every other window)
    local invisible = scroll.add({ type = "frame", style = "invisible_frame", direction = "vertical" })
    invisible.style.padding = 12
    return invisible.add({ type = "flow", direction = "vertical", style = "two_module_spacing_vertical_flow" })
  end
  if not report or #(report.machines or {}) == 0 then
    scroll_in(body, true).add({ type = "label", caption = { "lb.dash-empty" } })
    return
  end
  local result = analyse(report)
  local tabs = deep.add({ type = "tabbed-pane", name = "lb-dash-tabs" })
  tabs.style.horizontally_stretchable = true
  local builders = { summary_tab, machines_tab, items_tab }
  local captions = { { "lb.dash-tab-summary" }, { "lb.dash-tab-machines" }, { "lb.dash-tab-items" } }
  for index, build in ipairs(builders) do
    local tab = tabs.add({ type = "tab", caption = captions[index] })
    local content = tabs.add({ type = "flow", direction = "vertical" })
    tabs.add_tab(tab, content)
    build(scroll_in(content), result)
  end
  local chosen = storage.lb.dash_tab and storage.lb.dash_tab[player.index] or 1
  tabs.selected_tab_index = math.min(chosen, #builders)
end

function gui.open_dashboard(player)
  destroy(player, WINDOW)
  if not lab.open_for(player) then
    return
  end
  local frame = player.gui.screen.add({ type = "frame", name = WINDOW, direction = "vertical" })
  -- Put in the middle by the mod, not the game: the place and the size are kept, so a click on the map beside it reaches the buttons around the
  -- parts (the report is no dialog, see map_actions.under_window), and one on it does not. Taken a little larger than it is.
  local scale = player.display_scale or 1
  local resolution = player.display_resolution
  local logical_height = math.floor(resolution.height / scale * 0.7)
  local width, height = (WIDTH + 60) * scale, (math.floor(logical_height * 0.8) + 170) * scale
  local x, y = math.max(0, math.floor((resolution.width - width) / 2)), math.max(0, math.floor((resolution.height - height) / 2))
  frame.location = { x = x, y = y }
  frame.tags = { box = { x = x, y = y, width = width, height = height } }
  title_bar(frame, { "lb.dash-title" })
  open_window(player, frame)
  fill(player, frame)
end

-- The figures changed: an open dashboard follows (only when what it shows is different).
lab.flow_listener = function(player, report)
  local frame = player.gui.screen[WINDOW]
  if not (frame and frame.valid) then
    return
  end
  local parts = {}
  for _, machine in ipairs(report.machines or {}) do
    parts[#parts + 1] = (machine.recipe or "") .. machine.x .. "," .. machine.y .. ":" .. tostring(machine.crafts) .. tostring(machine.limited_by)
  end
  local key = table.concat(parts, ";")
  if storage.lb.dashboard_key and storage.lb.dashboard_key[player.index] == key then
    return
  end
  storage.lb.dashboard_key = storage.lb.dashboard_key or {}
  storage.lb.dashboard_key[player.index] = key
  fill(player, frame)
end

-- How far the figures of the editing area are (see set_progress in lab/flow.lua): the thin bar of the top panel and the one at the top of the
-- overview. (Their colour: orange while the figures are worked out, green once they are there; at 99.9% in orange it looked done when it was not.)
local BAR_WORKING = { r = 1, g = 0.6, b = 0.1 }
local BAR_DONE = { r = 43 / 255, g = 227 / 255, b = 39 / 255 }
lab.progress_listener = function(player, value)
  local color = value >= 1 and BAR_DONE or BAR_WORKING
  local toolbar = player.gui.screen["lb-toolbar"]
  local bar = toolbar and toolbar["lb-flow-bar"]
  if bar and bar.valid then
    bar.value = value
    bar.style.color = color
  end
  local dashboard = player.gui.screen["lb-dashboard"]
  local body = dashboard and dashboard["lb-dashboard-body"]
  local deep = body and body["lb-dash-deep"]
  local dash_bar = deep and deep["lb-dash-bar"]
  if dash_bar and dash_bar.valid then
    dash_bar.value = value
    dash_bar.style.color = color
  end
end
