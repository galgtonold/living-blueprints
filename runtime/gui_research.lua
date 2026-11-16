-- The research of the editing area: what the editing force gets from technology that changes how much a design makes (how many items an
-- inserter's hand holds, mining productivity, how high items stack on a belt), set by hand so a design is tried at the stage of the game it is
-- meant for. Kept in the game, applied to the editing force whenever an edit opens or a value changes.
local shared = require("runtime.gui_shared")
local gui, open_window, destroy, title_bar = shared.gui, shared.open_window, shared.destroy, shared.title_bar
local lab = shared.lab

local WINDOW = "lb-research"

-- The rows: the key kept in the game, the property of the force, the item that stands for it, and the range of its slider (a fraction of 1 is
-- shown as a percent).
local ROWS = {
  { key = "inserter", property = "inserter_stack_size_bonus", caption = "lb.research-inserter", tip = "lb.research-inserter-tip",
    icon = "item/fast-inserter", group = "lb.research-group-inserters", max = 10, step = 1 },
  { key = "stack_inserter", property = "bulk_inserter_capacity_bonus", caption = "lb.research-stack-inserter", tip = "lb.research-stack-inserter-tip",
    icon = "item/bulk-inserter", group = "lb.research-group-inserters", max = 10, step = 1 },
  { key = "mining", property = "mining_drill_productivity_bonus", caption = "lb.research-mining", tip = "lb.research-mining-tip", percent = true,
    icon = "item/electric-mining-drill", group = "lb.research-group-mining", max = 300, step = 10 },
  { key = "belt_stack", property = "belt_stack_size_bonus", caption = "lb.research-belt-stack", tip = "lb.research-belt-stack-tip",
    icon = "item/transport-belt", group = "lb.research-group-belts", max = 4, step = 1 },
}

local function current(force, row)
  local ok, value = pcall(function() return force[row.property] end)
  return ok and value or 0
end

-- The values the player set, put on the force; the others are those of the game (`game_force`, the player's own force), when it is given. The
-- editing force has every technology researched, so that every building can be placed, and with it the largest hands: a design whose inserters
-- were too slow in the game worked in the editing area. What the game has is what a design is tried with unless the player sets otherwise.
function lab.apply_research_settings(force, game_force)
  local set = storage.lb and storage.lb.research or {}
  for _, row in ipairs(ROWS) do
    if set[row.key] ~= nil then
      pcall(function() force[row.property] = set[row.key] end)
    elseif game_force and game_force.valid then
      pcall(function() force[row.property] = game_force[row.property] end)
    end
  end
end

local function shown(row, value)
  if row.percent then
    return string.format("+%d%%", math.floor(value * 100 + 0.5))
  end
  return "+" .. tostring(value)
end

function gui.open_research(player)
  destroy(player, WINDOW)
  if not lab.open_for(player) then
    return
  end
  local force = player.force
  local frame = player.gui.screen.add({ type = "frame", name = WINDOW, direction = "vertical" })
  frame.auto_center = true
  title_bar(frame, { "lb.research-title" })
  open_window(player, frame)
  local body = frame.add({ type = "frame", style = "inside_shallow_frame", direction = "vertical" })
  body.style.padding = 12
  local column = shared.column(body, 8)
  -- A group of rows under a heading, as the game's technology windows group what belongs together: a picture, the name, a slider and its value.
  local group_frame, last_group, info_done
  for _, row in ipairs(ROWS) do
    if row.group ~= last_group then
      last_group = row.group
      local heading = shared.row(column, 4)
      heading.add({ type = "label", caption = { row.group }, style = "caption_label" })
      if not info_done then
        info_done = true
        shared.info_icon(heading, { "lb.research-intro" })
      end
      group_frame = shared.column(column, 6)
      group_frame.style.bottom_margin = 6
    end
    local value = current(force, row)
    local line = shared.row(group_frame, 8)
    local picture = line.add({ type = "sprite", sprite = row.icon, tooltip = { row.tip } })
    picture.style.size = 28
    picture.style.stretch_image_to_widget_size = true
    local name = line.add({ type = "label", caption = { row.caption }, tooltip = { row.tip } })
    name.style.width = 190
    local slider = line.add({ type = "slider", name = "lb-research-" .. row.key, minimum_value = 0, maximum_value = row.max,
      value_step = row.step, discrete_slider = true, discrete_values = true, value = row.percent and value * 100 or value, tooltip = { row.tip } })
    slider.style.width = 180
    local label = line.add({ type = "label", name = "lb-research-value-" .. row.key, caption = shown(row, value) })
    label.style.width = 52
    label.style.horizontal_align = "right"
  end
end

-- A slider was moved: the force follows, and the value is kept for the next edit.
function gui.research_changed(player, element)
  local key = element.name:sub(13)
  for _, row in ipairs(ROWS) do
    if row.key == key then
      local number = element.slider_value
      if number == nil then
        return
      end
      local value = row.percent and number / 100 or number
      storage.lb.research = storage.lb.research or {}
      storage.lb.research[key] = value
      lab.apply_research_settings(player.force)
      local label = element.parent["lb-research-value-" .. key]
      if label then
        label.caption = shown(row, value)
      end
      -- (the editing area's figures follow)
      local open = lab.open_for(player) and storage.lb.lab and storage.lb.lab.open[player.index]
      if open then
        open.flow_signature = nil
      end
      return
    end
  end
end
