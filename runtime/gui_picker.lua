local shared = require("runtime.gui_shared")
local lab, gui, TOOLBAR_WIDTH, PICKER, tool_button, destroy = shared.lab, shared.gui, shared.TOOLBAR_WIDTH, shared.PICKER, shared.tool_button, shared.destroy
local find_named, title_bar = shared.find_named, shared.title_bar

-- The bar at the top centre of the editing area: the item picker (the parts for trying a design out are a group in it),
-- wiring up, and clearing.
function gui.build_toolbar(player)
  local old = player.gui.screen["lb-toolbar"]
  if old then
    old.destroy()
  end
  if not lab.open_for(player) then
    return
  end
  -- As the game's shortcut bar: its window frame, the inner panel with the slot background, a row of shortcut buttons; at the top edge of the screen,
  -- with the thin bar of the flow figures' progress hanging under it.
  local frame = player.gui.screen.add({ type = "frame", name = "lb-toolbar", direction = "vertical", style = "shortcut_bar_window_frame" })
  frame.style.top_padding = 0
  frame.style.right_padding = 4
  local panel = frame.add({ type = "frame", style = "shortcut_bar_inner_panel", direction = "horizontal" })
  local bar = panel.add({ type = "flow", direction = "horizontal" })
  bar.style.horizontal_spacing = 0
  local function icon_button(name, sprite, tooltip, toggled)
    local button = bar.add({ type = "sprite-button", name = name, sprite = sprite, tooltip = tooltip, style = "shortcut_bar_button", toggled = toggled })
    button.style.size = 36
    button.style.padding = 5
    return button
  end
  icon_button("lb-wire", "utility/logistic_network_panel_black", { "lb.wire-tip" })
  icon_button("lb-research-open", "lb-technology-black", { "lb.research-tip" })
  local efficiency_on = storage.lb.efficiency_view and storage.lb.efficiency_view[player.index] or false
  icon_button("lb-efficiency", "lb-production-black", { "lb.efficiency-tip" }, efficiency_on).style.padding = 0
  icon_button("lb-dashboard-open", "utility/sort_by_name", { "lb.dash-tip" }).style.padding = 8
  icon_button("lb-clear-items", "utility/trash", { "lb.clear-items-tip" }).style.padding = 8
  -- (the flow figures' progress, thin: full while they are current, see lab_flow.lua)
  local progress = frame.add({ type = "progressbar", name = "lb-flow-bar", value = 1 })
  progress.style.horizontally_stretchable = true
  progress.style.height = 4
  progress.style.bar_width = 4
  progress.style.top_margin = 2
  progress.tooltip = { "lb.flow-bar-tip" }
  local resolution = player.display_resolution
  local scale = player.display_scale or 1
  frame.auto_center = false
  frame.location = { x = math.max(0, (resolution.width - TOOLBAR_WIDTH * scale) / 2), y = 0 }
end

-- Puts an item in the hand as a ghost: it is placed without having it, and the editing area builds it at once.
local function ghost_in_hand(player, name)
  player.clear_cursor()
  local ok = pcall(function()
    player.cursor_ghost = name
  end)
  if not ok and player.cursor_stack and not player.cursor_stack.valid_for_read then
    pcall(function()
      player.cursor_stack.set_stack({ name = name, count = 1 })
    end)
  end
end

-- The item picker (E in the editing area): the look and the order of the game's own chooser. Item group tabs on
-- top, then the subgroups as rows of slots; a click puts the item in the hand as a ghost. The search at the
-- top looks through every group. (A script cannot open the game's own chooser, so this one is built to match.)
local picker_groups

-- The groups with their subgroups and the items of each, in the game's order. Built once per game session.
-- Things that are in the hand but are not items to build or craft with: tools, remotes, blueprints.
local NOT_ITEMS = {
  ["spidertron-remote"] = true, ["artillery-targeting-remote"] = true, ["copy-paste-tool"] = true,
  ["selection-tool"] = true, ["upgrade-item"] = true, ["deconstruction-item"] = true, blueprint = true,
  ["blueprint-book"] = true,
}

local function is_pickable(item)
  if NOT_ITEMS[item.type] then
    return false
  end
  local ok, flags = pcall(function()
    return item.flags
  end)
  if ok and flags and (flags["only-in-cursor"] or flags["spawnable"]) then
    return false
  end
  return true
end

local function picker_catalogue()
  if picker_groups then
    return picker_groups
  end
  local by_group = {}
  for name, item in pairs(prototypes.item) do
    local ok, hidden = pcall(function()
      return item.hidden or item.parameter
    end)
    if not (ok and hidden) and is_pickable(item) then
      local group, subgroup = item.group, item.subgroup
      local entry = by_group[group.name]
      if not entry then
        entry = { name = group.name, order = group.order or "", subgroups = {}, by_name = {} }
        by_group[group.name] = entry
      end
      local sub = entry.by_name[subgroup.name]
      if not sub then
        sub = { name = subgroup.name, order = subgroup.order or "", items = {} }
        entry.by_name[subgroup.name] = sub
        entry.subgroups[#entry.subgroups + 1] = sub
      end
      sub.items[#sub.items + 1] = { name = name, order = item.order or "" }
    end
  end
  picker_groups = {}
  for _, entry in pairs(by_group) do
    table.sort(entry.subgroups, function(x, y)
      return x.order < y.order or (x.order == y.order and x.name < y.name)
    end)
    for _, sub in ipairs(entry.subgroups) do
      table.sort(sub.items, function(x, y)
        return x.order < y.order or (x.order == y.order and x.name < y.name)
      end)
    end
    picker_groups[#picker_groups + 1] = entry
  end
  table.sort(picker_groups, function(x, y)
    return x.order < y.order or (x.order == y.order and x.name < y.name)
  end)
  return picker_groups
end

local PICKER_COLUMNS = 10
local PICKER_GROUPS_PER_ROW = 6
-- Ten slots of 40 with the same room on both sides; the scroll bar takes 12 more only when there are more rows than fit. The tabs above are six to a
-- row and share exactly the width of what is below them.
local PICKER_SCROLL_BAR = 12
local PICKER_BODY_WIDTH = 408 -- (ten slots of 40 and 4 around them: the width of the flow the slots lie in, fixed, as in the game's own chooser)
local PICKER_TABS_EXTRA = 16 -- (what the pane around the flow adds)
local SETUPS_GROUP = "lb-setups"

local function picker_slot(parent, name)
  -- The game's own tooltip for the item (its name, description and recipe), not a plain name.
  parent.add({ type = "sprite-button", name = "lb-picker-item-" .. name, style = "slot_button", sprite = "item/" .. name,
    tags = { item = name }, elem_tooltip = { type = "item", name = name } })
end

-- Fills the picker's body: the chosen group, or what matches the search in every group.
-- The items of a group that match the search, by subgroup; the test parts are one subgroup of their own.
local function matching_subgroups(group, needle)
  local subgroups = {}
  for _, sub in ipairs(group.subgroups) do
    local items = {}
    for _, item in ipairs(sub.items) do
      if needle == "" or item.name:find(needle, 1, true) then
        items[#items + 1] = item.name
      end
    end
    if #items > 0 then
      subgroups[#subgroups + 1] = items
    end
  end
  return subgroups
end

-- Fills the picker's body: the chosen group, narrowed by the search; the groups with nothing that matches are greyed.
local function fill_picker(player, frame)
  local state = storage.lb.picker and storage.lb.picker[player.index] or {}
  local groups = picker_catalogue()
  -- The test parts of the editing area come as a group of their own, last.
  local parts = { name = SETUPS_GROUP, subgroups = { { items = {} } } }
  for _, name in ipairs(lab.test_parts()) do
    if prototypes.item[name] then
      parts.subgroups[1].items[#parts.subgroups[1].items + 1] = { name = name }
    end
  end
  local all = {}
  for _, group in ipairs(groups) do
    all[#all + 1] = group
  end
  all[#all + 1] = parts
  local pane = find_named(frame, "lb-picker-groups")[1]
  local needle = (state.text or ""):lower()
  local counts = {}
  for _, group in ipairs(all) do
    counts[group.name] = #matching_subgroups(group, needle)
  end
  -- The chosen group stays chosen while it has something to show; otherwise the first group that does is.
  local chosen = state.group
  if not (chosen and counts[chosen] and counts[chosen] > 0) then
    for _, group in ipairs(all) do
      if counts[group.name] > 0 then
        chosen = group.name
        break
      end
    end
  end
  -- The group buttons, as many to a row as the chooser has (more make a second row). With one row only they are tabs: the chosen one is dark and merges
  -- with the items below it.
  local bar = find_named(frame, "lb-picker-groups")[1]
  local body = find_named(frame, "lb-picker-body")[1]
  bar.clear()
  body.clear()
  local style = #all <= PICKER_GROUPS_PER_ROW and "lb_group_tab_button" or "lb_group_button"
  for _, group in ipairs(all) do
    local is_parts = group.name == SETUPS_GROUP
    local button = bar.add({ type = "sprite-button", name = "lb-picker-group-" .. group.name, style = style,
      sprite = is_parts and "item/infinity-chest" or ("item-group/" .. group.name),
      tags = { group = group.name }, toggled = group.name == chosen })
    -- (the buttons of a row share its whole width, as the game's tabs do)
    button.style.horizontally_stretchable = true
    if is_parts then
      button.tooltip = { "lb.picker-setups" }
    else
      button.elem_tooltip = { type = "item-group", name = group.name }
    end
    button.enabled = counts[group.name] > 0
  end
  local rows = 0
  -- (the slot tables lie one under the other with no gap, so the height of what is shown is its rows of 40, exactly)
  local content = body
  for _, group in ipairs(all) do
    if group.name == chosen then
      for _, items in ipairs(matching_subgroups(group, needle)) do
        local table_element = content.add({ type = "table", column_count = PICKER_COLUMNS, style = "filter_slot_table" })
        for _, name in ipairs(items) do
          picker_slot(table_element, name)
        end
        rows = rows + math.ceil(#items / PICKER_COLUMNS)
      end
    end
  end
  -- The scroll bar takes room only when the rows do not fit: ten slots wide, no gap.
  -- What the window shows now: with no search and the first group it is as a fresh window shows it.
  state.pristine = (state.text or "") == "" and state.group == nil
  state.parts = #parts.subgroups[1].items
end

-- The picker is built once and then only hidden and shown, as building it takes a moment: when it opens again it is
-- put back as a fresh one (no search, the first group), and filled again only where that differs from what it shows.
function gui.close_picker(player)
  local frame = player.gui.screen[PICKER]
  if frame and frame.valid then
    if player.opened == frame then
      player.opened = nil
    end
    frame.visible = false
  end
end

function gui.open_picker(player)
  if not lab.player_in_area(player) then
    return
  end
  storage.lb.picker = storage.lb.picker or {}
  local state = storage.lb.picker[player.index]
  local frame = player.gui.screen[PICKER]
  if frame and frame.valid and state then
    state.group = nil
    shared.cancel_search(player, frame, "lb-picker-search")
    state.text = ""
    local parts = 0
    for _, name in ipairs(lab.test_parts()) do
      if prototypes.item[name] then
        parts = parts + 1
      end
    end
    if not state.pristine or state.parts ~= parts then
      fill_picker(player, frame)
    end
    frame.visible = true
    frame.force_auto_center()
    player.opened = frame
    return
  end
  destroy(player, PICKER)
  frame = player.gui.screen.add({ type = "frame", name = PICKER, direction = "vertical" })
  frame.auto_center = true
  title_bar(frame, { "lb.picker-title" }, "lb-picker-search")
  -- As the game's own chooser: the groups in rows of five large buttons (more make a second row), the items under
  -- them in exactly ten columns.
  -- The group buttons and, under them, the content frame of a tabbed pane (the game's filter frame) with the scroll pane of slots in it.
  local inner = frame.add({ type = "frame", style = "inside_deep_frame", direction = "vertical" })
  local bar = inner.add({ type = "table", name = "lb-picker-groups", column_count = PICKER_GROUPS_PER_ROW, style = "lb_group_table" })
  bar.style.horizontally_stretchable = true
  local pane = inner.add({ type = "frame", style = "filter_frame", direction = "vertical" })
  local scroll = pane.add({ type = "scroll-pane", name = "lb-picker-body", horizontal_scroll_policy = "never", style = "deep_slots_scroll_pane" })
  -- A whole number of rows of slots, so the backdrop ends where a row does; a bar when there are more rows than that.
  local rows = math.max(8, math.floor((player.display_resolution.height / (player.display_scale or 1) * 0.5) / 40))
  scroll.style.minimal_height = rows * 40
  scroll.style.maximal_height = rows * 40
  scroll.vertical_scroll_policy = "auto"
  storage.lb.picker = storage.lb.picker or {}
  storage.lb.picker[player.index] = storage.lb.picker[player.index] or {}
  storage.lb.picker[player.index].text = ""
  storage.lb.picker[player.index].visible_rows = rows
  fill_picker(player, frame)
  player.opened = frame
end

function gui.picker_changed(player, element)
  local frame = player.gui.screen[PICKER]
  if frame then
    storage.lb.picker[player.index].text = element.text
    fill_picker(player, frame)
  end
end

function gui.picker_group(player, group)
  local frame = player.gui.screen[PICKER]
  if frame and group then
    -- The search stays: an item looked for may be in several groups, and each shows its matches.
    storage.lb.picker[player.index].group = group
    fill_picker(player, frame)
  end
end

-- A quick bar button in the editing area. If the game found nothing to take (the hand is still empty), the item of
-- the slot is put in the hand as a ghost.
function gui.hotbar_pressed(player, slot)
  if not lab.player_in_area(player) then
    return
  end
  if player.cursor_stack and player.cursor_stack.valid_for_read or player.cursor_ghost or player.cursor_record then
    return
  end
  local page = player.get_active_quick_bar_page(1)
  local ok, entry = pcall(function()
    return player.get_quick_bar_slot(page, slot)
  end)
  local filter = ok and entry and entry.filter
  local name = filter and (type(filter) == "table" and filter.name or filter)
  local item = name and prototypes.item[name]
  if item and (item.place_result or item.place_as_tile_result) then
    ghost_in_hand(player, name)
  end
end

shared.ghost_in_hand = ghost_in_hand

-- Away from the editing area (looking at the map, say) while a design is open: the design's windows are hidden, and a button at the top of the screen
-- brings the player back to it. Nothing of the editing area works there (the item picker and the quick bar would put things in the real world).
function gui.sync_away(player)
  local away_frame = player.gui.screen["lb-away"]
  if not lab.open_for(player) then
    if away_frame then
      away_frame.destroy()
    end
    return
  end
  local away = player.surface.name ~= lab.surface_name()
  for _, name in ipairs({ "lb-banner", "lb-toolbar", PICKER }) do
    local frame = player.gui.screen[name]
    if frame and frame.valid and frame.visible == away then
      frame.visible = not away
    end
  end
  if away then
    player.clear_cursor()
    if not away_frame then
      away_frame = player.gui.screen.add({ type = "frame", name = "lb-away", style = "shortcut_bar_window_frame", direction = "vertical" })
      away_frame.style.top_padding = 0
      local button = away_frame.add({ type = "button", name = "lb-away-return", caption = { "lb.away-return" }, tooltip = { "lb.away-return-tip" },
        style = "confirm_button" })
      button.style.minimal_width = 220
      button.style.height = 40
      away_frame.auto_center = false
      away_frame.location = { x = math.max(0, (player.display_resolution.width - 232 * (player.display_scale or 1)) / 2), y = 0 }
    end
  else
    if away_frame then
      away_frame.destroy()
    end
    local banner = player.gui.screen["lb-banner"]
    if banner and banner.valid and player.opened == nil then
      player.opened = banner
    end
  end
end
