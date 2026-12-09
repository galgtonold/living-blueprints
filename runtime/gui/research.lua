-- The research of the editing area: what the editing force gets from technology that changes how much a design makes, set by hand so a design is
-- tried at the stage of the game it is meant for. Kept in the game, applied to the editing force whenever an edit opens or a value changes.
--
-- What is offered is found in the technologies themselves, so that it holds for any mod: the bonuses of the whole force that the figures use (how
-- many items an inserter's hand holds, mining productivity, how high items stack on a belt), each where some technology gives it, and every
-- technology that makes recipes more productive (processing unit productivity, say), as a slider of its levels.
local shared = require("runtime.gui.shared")
local gui, open_window, destroy, title_bar = shared.gui, shared.open_window, shared.destroy, shared.title_bar
local lab = shared.lab

local WINDOW = "lb-research"

-- The bonuses of the whole force: the effect a technology gives, the property of the force, the item that stands for it and the range of its
-- slider (a fraction of 1 is shown as a percent).
local FORCE_ROWS = {
  { key = "inserter", effect = "inserter-stack-size-bonus", property = "inserter_stack_size_bonus", caption = "lb.research-inserter",
    tip = "lb.research-inserter-tip", icon = "item/fast-inserter", group = "lb.research-group-inserters", max = 10, step = 1 },
  { key = "stack_inserter", effect = "bulk-inserter-capacity-bonus", property = "bulk_inserter_capacity_bonus", caption = "lb.research-stack-inserter",
    tip = "lb.research-stack-inserter-tip", icon = "item/bulk-inserter", group = "lb.research-group-inserters", max = 10, step = 1 },
  { key = "mining", effect = "mining-drill-productivity-bonus", property = "mining_drill_productivity_bonus", caption = "lb.research-mining",
    tip = "lb.research-mining-tip", percent = true, icon = "item/electric-mining-drill", group = "lb.research-group-mining", max = 300, step = 10 },
  { key = "belt_stack", effect = "belt-stack-size-bonus", property = "belt_stack_size_bonus", caption = "lb.research-belt-stack",
    tip = "lb.research-belt-stack-tip", icon = "item/transport-belt", group = "lb.research-group-belts", max = 4, step = 1 },
}

-- (a technology of many levels is one prototype for each finite level and one for the endless rest: "steel-plate-productivity-2"; they are one row)
local function family(name)
  return (name:gsub("%-%d+$", ""))
end

-- The rows found in the technologies: the force bonuses some technology gives, and one row for each family of technologies that makes recipes
-- more productive: { key, technology (the first of the family, for its picture and name), recipes, steps = { the bonus each level adds, in order },
-- endless (the last step repeats), max_level }. Worked out once: the prototypes do not change while the game runs.
local found
local function rows()
  if found then
    return found
  end
  found = { force = {}, recipes = {} }
  local effects_seen = {}
  local families = {}
  for name, technology in pairs(prototypes.technology) do
    for _, effect in pairs(technology.effects or {}) do
      effects_seen[effect.type] = true
      if effect.type == "change-recipe-productivity" and effect.recipe and prototypes.recipe[effect.recipe] then
        local key = family(name)
        local entry = families[key]
        if not entry then
          entry = { key = "recipe:" .. key, levels = {}, recipes = {}, recipe_set = {} }
          families[key] = entry
        end
        entry.levels[name] = entry.levels[name] or { technology = technology, change = 0 }
        -- (one level of the family adds this much to each of its recipes; a level that names several recipes counts once)
        if not entry.levels[name].counted then
          entry.levels[name].change = effect.change or 0
          entry.levels[name].counted = true
        end
        if not entry.recipe_set[effect.recipe] then
          entry.recipe_set[effect.recipe] = true
          entry.recipes[#entry.recipes + 1] = effect.recipe
        end
      end
    end
  end
  for _, row in ipairs(FORCE_ROWS) do
    if effects_seen[row.effect] then
      found.force[#found.force + 1] = row
    end
  end
  local keys = {}
  for key in pairs(families) do
    keys[#keys + 1] = key
  end
  table.sort(keys)
  for _, key in ipairs(keys) do
    local entry = families[key]
    local levels = {}
    for _, level in pairs(entry.levels) do
      levels[#levels + 1] = level
    end
    table.sort(levels, function(a, b)
      return (a.technology.level or 1) < (b.technology.level or 1) or ((a.technology.level or 1) == (b.technology.level or 1) and a.technology.name < b.technology.name)
    end)
    local steps = {}
    for _, level in ipairs(levels) do
      steps[#steps + 1] = level.change
    end
    local last = levels[#levels].technology
    local endless = last.max_level and last.max_level > 1000
    table.sort(entry.recipes)
    -- (the game stops a recipe's productivity at +300% unless the recipe says otherwise: an endless technology is offered up to that)
    local cap = 3
    for _, recipe in ipairs(entry.recipes) do
      local ok, value = pcall(function() return prototypes.recipe[recipe].maximum_productivity end)
      if ok and value then
        cap = math.max(cap, value)
      end
    end
    local max_level = #steps
    if endless and steps[#steps] > 0 then
      local sum = 0
      for _, step in ipairs(steps) do
        sum = sum + step
      end
      max_level = #steps + math.max(0, math.ceil((cap - sum) / steps[#steps]))
    end
    found.recipes[#found.recipes + 1] = { key = entry.key, technology = levels[1].technology, recipes = entry.recipes, steps = steps, endless = endless,
      max_level = math.max(1, math.min(max_level, 100)) }
  end
  return found
end

-- The productivity a family of technologies gives at a level (the sum of its first levels; past the last listed one, the last repeats).
local function bonus_at(row, level)
  local sum = 0
  for number = 1, level do
    sum = sum + (row.steps[number] or row.steps[#row.steps] or 0)
  end
  return sum
end

-- The level of a family that a productivity comes to (what the game's force has, when nothing is set by hand).
local function level_of(row, bonus)
  local level = 0
  while level < row.max_level and bonus_at(row, level + 1) <= bonus + 1e-6 do
    level = level + 1
  end
  return level
end

local function force_value(force, row)
  local ok, value = pcall(function() return force[row.property] end)
  return ok and value or 0
end

local function recipe_value(force, row)
  local ok, value = pcall(function() return force.recipes[row.recipes[1]].productivity_bonus end)
  return ok and value or 0
end

-- The values the player set, put on the force; the others are those of the game (`game_force`, the player's own force), when it is given. The
-- editing force has every technology researched, so that every building can be placed, and with it the largest hands and every level of
-- productivity: a design whose inserters were too slow in the game worked in the editing area. What the game has is what a design is tried with
-- unless the player sets otherwise.
function lab.apply_research_settings(force, game_force)
  local set = storage.lb and storage.lb.research or {}
  local found_rows = rows()
  for _, row in ipairs(found_rows.force) do
    if set[row.key] ~= nil then
      pcall(function() force[row.property] = set[row.key] end)
    elseif game_force and game_force.valid then
      pcall(function() force[row.property] = game_force[row.property] end)
    end
  end
  for _, row in ipairs(found_rows.recipes) do
    for _, recipe in ipairs(row.recipes) do
      if set[row.key] ~= nil then
        pcall(function() force.recipes[recipe].productivity_bonus = bonus_at(row, set[row.key]) end)
      elseif game_force and game_force.valid then
        pcall(function() force.recipes[recipe].productivity_bonus = game_force.recipes[recipe].productivity_bonus end)
      end
    end
  end
end

local function shown(row, value)
  if row.percent then
    return string.format("+%d%%", math.floor(value * 100 + 0.5))
  end
  return "+" .. tostring(value)
end

local function shown_level(row, level)
  return string.format("+%d%%", math.floor(bonus_at(row, level) * 100 + 0.5))
end

function gui.open_research(player)
  destroy(player, WINDOW)
  if not lab.open_for(player) then
    return
  end
  local force = player.force
  local found_rows = rows()
  local frame = player.gui.screen.add({ type = "frame", name = WINDOW, direction = "vertical" })
  frame.auto_center = true
  title_bar(frame, { "lb.research-title" })
  open_window(player, frame)
  local body = frame.add({ type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical" })
  local scroll = body.add({ type = "scroll-pane", horizontal_scroll_policy = "never", style = "naked_scroll_pane" })
  local resolution = player.display_resolution
  scroll.style.maximal_height = math.max(300, math.floor(resolution.height / (player.display_scale or 1) * 0.7))
  local column = shared.column(scroll, 8)
  local info_done = false
  local function heading(caption)
    local line = shared.row(column, 4)
    line.add({ type = "label", caption = caption, style = "caption_label" })
    if not info_done then
      info_done = true
      shared.info_icon(line, { "lb.research-intro" })
    end
    local group = shared.column(column, 6)
    group.style.bottom_margin = 6
    return group
  end
  local function line_of(group, sprite, caption, tooltip, name, maximum, step, value, text, extra)
    local line = shared.row(group, 8)
    local picture = line.add({ type = "sprite", sprite = sprite, tooltip = tooltip })
    picture.style.size = 28
    picture.style.stretch_image_to_widget_size = true
    local label = line.add({ type = "label", caption = caption, tooltip = tooltip })
    label.style.width = 210
    local slider = line.add({ type = "slider", name = name, minimum_value = 0, maximum_value = maximum, value_step = step, discrete_slider = true,
      discrete_values = true, value = value, tooltip = tooltip })
    slider.style.width = 180
    local shown_label = line.add({ type = "label", name = name:gsub("^lb%-research%-", "lb-research-value-"), caption = text })
    shown_label.style.width = 52
    shown_label.style.horizontal_align = "right"
    if extra then
      extra(line)
    end
  end
  -- The bonuses of the whole force, under the headings of what they are for.
  local last_group, group_frame
  for _, row in ipairs(found_rows.force) do
    if row.group ~= last_group then
      last_group = row.group
      group_frame = heading({ row.group })
    end
    local value = force_value(force, row)
    line_of(group_frame, row.icon, { row.caption }, { row.tip }, "lb-research-" .. row.key, row.max, row.step,
      row.percent and value * 100 or value, shown(row, value))
  end
  -- The productivity of recipes, a row for each technology that gives it: its picture and name, its level and what it makes the recipes give,
  -- and the recipes it is for.
  if #found_rows.recipes > 0 then
    local group = heading({ "lb.research-group-productivity" })
    for index, row in ipairs(found_rows.recipes) do
      local level = level_of(row, recipe_value(force, row))
      local names = {}
      for number, recipe in ipairs(row.recipes) do
        if number <= 6 then
          names[#names + 1] = "[recipe=" .. recipe .. "]"
        end
      end
      local tooltip = { "", { "lb.research-productivity-tip", row.technology.localised_name }, "\n", table.concat(names, " "),
        #row.recipes > 6 and (" +" .. (#row.recipes - 6)) or "" }
      line_of(group, "technology/" .. row.technology.name, row.technology.localised_name, tooltip, "lb-research-recipe-" .. index, row.max_level, 1,
        level, shown_level(row, level), function(line)
          local icons = line.add({ type = "label", caption = table.concat(names, ""), tooltip = tooltip })
          icons.style.maximal_width = 140
        end)
    end
  end
end

-- A slider was moved: the force follows, and the value is kept for the next edit.
function gui.research_changed(player, element)
  -- (only while editing: the sliders set the editing area's force, never the player's real one)
  if not lab.open_for(player) then
    destroy(player, WINDOW)
    return
  end
  local found_rows = rows()
  local number = element.slider_value
  if number == nil then
    return
  end
  local key, label_name, caption
  local index = tonumber(element.name:match("^lb%-research%-recipe%-(%d+)$") or "")
  if index then
    local row = found_rows.recipes[index]
    if not row then
      return
    end
    key, caption = row.key, shown_level(row, number)
    label_name = "lb-research-value-recipe-" .. index
    storage.lb.research = storage.lb.research or {}
    storage.lb.research[key] = math.floor(number + 0.5)
  else
    local name = element.name:sub(13)
    for _, row in ipairs(found_rows.force) do
      if row.key == name then
        local value = row.percent and number / 100 or number
        storage.lb.research = storage.lb.research or {}
        storage.lb.research[row.key] = value
        key, caption, label_name = row.key, shown(row, value), "lb-research-value-" .. row.key
      end
    end
    if not key then
      return
    end
  end
  lab.apply_research_settings(player.force)
  local label = element.parent[label_name]
  if label then
    label.caption = caption
  end
  -- (the editing area's figures follow)
  local open = lab.open_for(player) and storage.lb.lab and storage.lb.lab.open[player.index]
  if open then
    open.flow_signature = nil
    -- (and every band read again at the next look: the hand sizes are in each)
    open.flow_bands = nil
  end
end
