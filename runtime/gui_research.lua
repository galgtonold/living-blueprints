-- The research of the editing area: what the editing force gets from technology that changes how much a design makes (how many items an
-- inserter's hand holds, mining productivity, how high items stack on a belt), set by hand so a design is tried at the stage of the game it is
-- meant for. Kept in the game, applied to the editing force whenever an edit opens or a value changes.
local shared = require("runtime.gui_shared")
local gui, open_window, destroy, title_bar = shared.gui, shared.open_window, shared.destroy, shared.title_bar
local lab = shared.lab

local WINDOW = "lb-research"

-- The rows: the key kept in the game, the property of the force, and how the number is shown (a fraction of 1 as a percent).
local ROWS = {
  { key = "inserter", property = "inserter_stack_size_bonus", caption = "lb.research-inserter", tip = "lb.research-inserter-tip" },
  { key = "stack_inserter", property = "bulk_inserter_capacity_bonus", caption = "lb.research-stack-inserter", tip = "lb.research-stack-inserter-tip" },
  { key = "mining", property = "mining_drill_productivity_bonus", caption = "lb.research-mining", tip = "lb.research-mining-tip", percent = true },
  { key = "belt_stack", property = "belt_stack_size_bonus", caption = "lb.research-belt-stack", tip = "lb.research-belt-stack-tip" },
}

local function current(force, row)
  local ok, value = pcall(function() return force[row.property] end)
  return ok and value or 0
end

-- The values the player set (the others stay as the force has them), put on the force.
function lab.apply_research_settings(force)
  local set = storage.lb and storage.lb.research
  if not set then
    return
  end
  for _, row in ipairs(ROWS) do
    if set[row.key] ~= nil then
      pcall(function() force[row.property] = set[row.key] end)
    end
  end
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
  body.add({ type = "label", caption = { "lb.research-intro" } }).style.single_line = false
  local grid = body.add({ type = "table", column_count = 2 })
  grid.style.horizontal_spacing = 12
  grid.style.vertical_spacing = 8
  for _, row in ipairs(ROWS) do
    local value = current(force, row)
    grid.add({ type = "label", caption = { row.caption }, tooltip = { row.tip } })
    local text = row.percent and tostring(math.floor(value * 1000 + 0.5) / 10) or tostring(value)
    local field = grid.add({ type = "textfield", name = "lb-research-" .. row.key, numeric = true, allow_decimal = row.percent or false,
      text = text, tooltip = { row.tip } })
    field.style.width = 72
  end
end

-- A field was changed: the force follows, and the value is kept for the next edit.
function gui.research_changed(player, element)
  local key = element.name:sub(13)
  for _, row in ipairs(ROWS) do
    if row.key == key then
      local number = tonumber(element.text)
      if number == nil then
        return
      end
      local value = row.percent and number / 100 or number
      storage.lb.research = storage.lb.research or {}
      storage.lb.research[key] = value
      lab.apply_research_settings(player.force)
      -- (the editing area's figures follow)
      local open = lab.open_for(player) and storage.lb.lab and storage.lb.lab.open[player.index]
      if open then
        open.flow_signature = nil
      end
      return
    end
  end
end
