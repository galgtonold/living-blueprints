local shared = require("runtime.gui.shared")
local lab, gui, TOOLBAR_WIDTH, PICKER, destroy = shared.lab, shared.gui, shared.TOOLBAR_WIDTH, shared.PICKER, shared.destroy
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
  -- (pollution that built up in the editing area, cleared without stopping anything: it is slow to go by itself; only where there is pollution)
  if game.map_settings.pollution.enabled then
    icon_button("lb-clear-pollution", "lb-pollution-black", { "lb.clear-pollution-tip" }).style.padding = 4
  end
  -- (no export here: the panel's export of the blueprint is the one; two export buttons, one of them for the editing area with its test parts,
  -- read as the same thing twice)
  -- (the flow figures' progress, thin: full while they are current, see lab/flow.lua)
  local progress = frame.add({ type = "progressbar", name = "lb-flow-bar", value = 1 })
  progress.style.horizontally_stretchable = true
  progress.style.height = 4
  progress.style.bar_width = 4
  progress.style.top_margin = 2
  progress.tooltip = { "lb.flow-bar-tip" }
  progress.style.color = { r = 43 / 255, g = 227 / 255, b = 39 / 255 }
  local resolution = player.display_resolution
  local scale = player.display_scale or 1
  frame.auto_center = false
  -- (in the middle of the screen, but never over the editor panel at the left: on a narrow screen, or with a large interface scale, the middle of the
  -- screen is over the panel, and the toolbar covered its buttons)
  local panel_right = (shared.PANEL_WIDTH + 8) * scale
  frame.location = { x = math.max(panel_right, (resolution.width - TOOLBAR_WIDTH * scale) / 2), y = 0 }
end

-- Puts an item in the hand as a ghost: it is placed without having it, and the editing area builds it at once. `quality`: its quality's name
-- (none: normal).
local function ghost_in_hand(player, name, quality)
  player.clear_cursor()
  local ok = pcall(function()
    player.cursor_ghost = (quality and quality ~= "normal") and { name = name, quality = quality } or name
  end)
  if not ok and player.cursor_stack and not player.cursor_stack.valid_for_read then
    pcall(function()
      player.cursor_stack.set_stack({ name = name, count = 1, quality = quality })
    end)
  end
end

-- The qualities the player's force has, worst first (the hidden "unknown" one left out).
local function unlocked_qualities(force)
  local list = {}
  for name, prototype in pairs(prototypes.quality) do
    local ok, open = pcall(function() return force.is_quality_unlocked(prototype) end)
    -- (normal is always there: the game does not count it as unlocked)
    if not prototype.hidden and name ~= "quality-unknown" and (name == "normal" or not ok or open) then
      list[#list + 1] = prototype
    end
  end
  table.sort(list, function(a, b) return a.level < b.level end)
  return list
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
  -- (the test parts come in their own group, see fill_picker: one that is not hidden, the platform hub's stand-in, was in its item group as well)
  local tests = {}
  for _, name in ipairs(lab.test_parts()) do
    tests[name] = true
  end
  for name, item in pairs(prototypes.item) do
    local ok, hidden = pcall(function()
      return item.hidden or item.parameter
    end)
    if not (ok and hidden) and not tests[name] and is_pickable(item) then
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
local SETUPS_GROUP = "lb-setups"

local function picker_slot(parent, name, quality)
  -- The game's own tooltip for the item (its name, description and recipe), not a plain name; the chosen quality's mark in the corner.
  local button = parent.add({ type = "sprite-button", name = "lb-picker-item-" .. name, style = "slot_button", sprite = "item/" .. name,
    tags = { item = name }, elem_tooltip = { type = "item-with-quality", name = name, quality = quality or "normal" } })
  if quality and quality ~= "normal" then
    pcall(function() button.quality = quality end)
  end
end

-- The row of qualities under the slots, as the game's own chooser has it when a quality can be chosen: one button a quality the force has,
-- the chosen one pressed. Not shown while there is only normal.
local function fill_qualities(player, frame, state)
  local row = find_named(frame, "lb-picker-qualities")[1]
  if not row then
    return
  end
  row.clear()
  local list = unlocked_qualities(player.force)
  row.visible = #list > 1
  local chosen = state.quality or "normal"
  local found = false
  for _, prototype in ipairs(list) do
    found = found or prototype.name == chosen
  end
  if not found then
    chosen, state.quality = "normal", nil
  end
  local label = row.add({ type = "label", caption = { "lb.picker-quality" }, style = "semibold_label" })
  label.style.right_margin = 8
  for _, prototype in ipairs(list) do
    -- (as small as the game's own quality buttons: 28, before the interface scale)
    local button = row.add({ type = "sprite-button", name = "lb-picker-quality-" .. prototype.name, style = "slot_sized_button",
      sprite = "quality/" .. prototype.name, tags = { quality = prototype.name }, toggled = prototype.name == chosen, tooltip = prototype.localised_name })
    button.style.size = 28
    button.style.padding = 2
  end
end

-- Fills the picker's body: the chosen group, or what matches the search in every group.
-- The items of a group that match the search, by subgroup; the test parts are a group of their own, a row for each kind.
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
  -- (a row for each kind: see lab.test_part_rows)
  local parts = { name = SETUPS_GROUP, subgroups = {} }
  for _, row in ipairs(lab.test_part_rows()) do
    local items = {}
    for _, name in ipairs(row) do
      if prototypes.item[name] then
        items[#items + 1] = { name = name }
      end
    end
    if #items > 0 then
      parts.subgroups[#parts.subgroups + 1] = { items = items }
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
    -- (the buttons keep their size and start at the left, as the game's chooser has them; stretched across the row they spread apart)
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
          picker_slot(table_element, name, state.quality)
        end
        rows = rows + math.ceil(#items / PICKER_COLUMNS)
      end
    end
  end
  fill_qualities(player, frame, state)
  -- The scroll bar takes room only when the rows do not fit: ten slots wide, no gap.
  -- What the window shows now: with no search and the first group it is as a fresh window shows it.
  state.pristine = (state.text or "") == "" and state.group == nil
  state.parts = 0
  for _, sub in ipairs(parts.subgroups) do
    state.parts = state.parts + #sub.items
  end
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

-- What the picker shows changed under it (the place the design is built for, which decides what can be built): filled again now if it is shown,
-- and when it opens next otherwise.
function gui.refresh_picker(player)
  local state = storage.lb.picker and storage.lb.picker[player.index]
  if state then
    state.pristine = false
  end
  local frame = player.gui.screen[PICKER]
  if frame and frame.valid and frame.visible and state then
    fill_picker(player, frame)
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
    -- (each time it opens it starts at normal quality again)
    if state.quality then
      state.quality = nil
      state.pristine = false
    end
    local parts = 0
    for _, name in ipairs(lab.test_parts()) do
      if prototypes.item[name] then
        parts = parts + 1
      end
    end
    if not state.pristine or state.parts ~= parts then
      fill_picker(player, frame)
    else
      fill_qualities(player, frame, state)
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
  -- (ten slots wide even when a search finds nothing: the window kept its height, but its width shrank to the group buttons)
  scroll.style.minimal_width = PICKER_COLUMNS * 40
  scroll.vertical_scroll_policy = "auto"
  local qualities = inner.add({ type = "flow", name = "lb-picker-qualities", direction = "horizontal" })
  qualities.style.vertical_align = "center"
  qualities.style.padding = { 4, 8 }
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

-- A quality chosen under the slots: what is picked from now on comes in that quality.
function gui.picker_quality(player, quality)
  local frame = player.gui.screen[PICKER]
  if frame and quality then
    storage.lb.picker[player.index].quality = quality ~= "normal" and quality or nil
    fill_picker(player, frame)
  end
end

-- The quality chosen in the picker (nil: normal).
function gui.picker_quality_of(player)
  local state = storage.lb.picker and storage.lb.picker[player.index]
  return state and state.quality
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

-- Which game control was pressed this tick. Opening the blueprint library (B) or the inventory (E) closes
-- the editing panel as far as the game is concerned, exactly as Escape does; the key tells them apart.
function gui.key_pressed(key, event, at_once)
  if key == "escape" then
    storage.lb.escape_key = storage.lb.escape_key or {}
    storage.lb.escape_key[event.player_index] = event.tick
    return
  end
  storage.lb.last_key = storage.lb.last_key or {}
  -- (the picker's own key and the game's inventory key are both E: one press is handled once)
  local before = storage.lb.last_key[event.player_index]
  if key == "inventory" and before and before.key == "inventory" and before.tick == event.tick and before.pressed then
    return
  end
  storage.lb.last_key[event.player_index] = { key = key, tick = event.tick, pressed = true }
  -- E in the editing area is for the item picker; what the game itself does with the key is sorted out next tick.
  if key == "inventory" then
    local player = game.get_player(event.player_index)
    -- E in the repeat dialog confirms it (like Enter) instead of cancelling.
    local repeat_dialog = player and player.gui.screen["lb-repeat"]
    local apply = repeat_dialog and gui.find_in(repeat_dialog, "lb-repeat-apply")
    if apply then
      gui.click(player, apply)
      -- (that is all the key was for: the picker does not open over the design just repeated)
      return
    end
    -- Only when nothing else is open: E closing a machine's window or a chest must not open the picker as well.
    local opened = player and player.opened
    -- (some windows of the game, the blueprint library for one, are no `opened` object but still have a type: E closes those too)
    local window_type = player and player.opened_gui_type
    -- (no window at all is gui_type none, not nil)
    local free = (opened == nil and (window_type == nil or window_type == defines.gui_type.none or window_type == defines.gui_type.custom))
      or (opened ~= nil and opened.object_name == "LuaGuiElement" and (opened.name == "lb-banner" or opened.name == "lb-picker"))
    local picker = player and player.gui.screen["lb-picker"]
    if player and free and lab.player_in_area(player) and at_once then
      -- (the picker's own key: the game does nothing with it here, so the picker opens, or closes, in this very tick)
      if picker and picker.valid and picker.visible and opened == picker then
        player.opened = player.gui.screen["lb-banner"]
        picker.visible = false
      else
        gui.open_picker(player)
      end
    elseif player and free and lab.player_in_area(player) then
      storage.lb.pick_request = storage.lb.pick_request or {}
      storage.lb.pick_request[event.player_index] = event.tick
      -- (the picker was up: the key is to close it, whether or not the game closes it itself)
      storage.lb.pick_toggle = storage.lb.pick_toggle or {}
      storage.lb.pick_toggle[event.player_index] = (picker and picker.valid and picker.visible and opened == picker) and event.tick or nil
    end
  end
end

-- E in the editing area, pressed last tick (see gui.key_pressed): the item picker opens, or closes if the key closed it; the character's window,
-- which the game may have opened for the same key, never stays.
function gui.serve_pick_requests(tick_now)
  local requests = storage.lb and storage.lb.pick_request
  if requests and next(requests) then
    for player_index, tick in pairs(requests) do
      if tick_now > tick then
        requests[player_index] = nil
        local player = game.get_player(player_index)
        if player and player.valid and lab.open_for(player) then
          local closed = storage.lb.picker_closed and storage.lb.picker_closed[player_index]
          local toggle = storage.lb.pick_toggle and storage.lb.pick_toggle[player_index]
          if storage.lb.pick_toggle then
            storage.lb.pick_toggle[player_index] = nil
          end
          local picker = player.gui.screen["lb-picker"]
          if toggle == tick and not (closed and closed >= tick - 1) and picker and picker.valid and picker.visible then
            -- (the game left it open, as it does where it may not open the character's window: closed here, as the game would have)
            player.opened = player.gui.screen["lb-banner"]
            picker.visible = false
          elseif closed and closed >= tick - 1 then
            -- The key closed an open picker: that is all it was for.
            if player.gui.screen["lb-banner"] then
              player.opened = player.gui.screen["lb-banner"]
            end
          else
            gui.open_picker(player)
          end
        end
      end
    end
  end
end

-- The character's window opened in the editing area (E): the picker takes its place in the same tick, so that window is never seen.
function gui.picker_over_character(player, event)
  storage.lb.last_key = storage.lb.last_key or {}
  storage.lb.last_key[event.player_index] = { key = "inventory", tick = event.tick }
  -- E in the editing area: the picker takes the place of the character's window in the same tick, so that one is
  -- never seen. (Where the key closed an open picker, nothing opens here and the next tick sorts it out.)
  -- (also when the request is a tick older, or there is none, as in a quick double press: the character's window is never left standing here)
  local requests = storage.lb.pick_request
  local asked = requests and requests[event.player_index]
  if requests then
    requests[event.player_index] = nil
  end
  local picker = player.gui.screen["lb-picker"]
  if not (picker and picker.valid and picker.visible and not (asked and event.tick - asked <= 1)) then
    storage.lb.switching = event.player_index
    gui.open_picker(player)
    storage.lb.switching = nil
  else
    -- (the picker is up already, from a press a moment ago: it takes the character's window's place again, toolbar or not, so that a quick run of
    -- presses never leaves the character's window standing)
    storage.lb.switching = event.player_index
    player.opened = picker
    storage.lb.switching = nil
  end
end
