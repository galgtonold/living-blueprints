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
  local frame = player.gui.screen.add({ type = "frame", name = "lb-toolbar", direction = "horizontal" })
  frame.style.width = TOOLBAR_WIDTH
  local bar = frame.add({ type = "flow", direction = "horizontal" })
  bar.style.vertical_align = "center"
  bar.style.horizontal_spacing = 8
  -- Any item as a ghost in the hand: nothing to craft first. A ghost placed here is built at once.
  local picker = bar.add({ type = "button", name = "lb-open-picker", caption = { "lb.items" }, tooltip = { "lb.items-pick" },
    style = "tool_button" })
  picker.style.minimal_width = 60
  picker.style.horizontal_align = "center"
  shared.filler(bar)
  -- Inputs and outputs where the design is open to the outside, found and placed for the player.
  local wire_button = bar.add({ type = "button", name = "lb-wire", caption = { "lb.wire" }, tooltip = { "lb.wire-tip" },
    style = "tool_button" })
  wire_button.style.minimal_width = 72
  wire_button.style.horizontal_align = "center"
  -- The research the editing area has: hand sizes of inserters, mining productivity.
  local research_button = bar.add({ type = "button", name = "lb-research-open", caption = { "lb.research" }, tooltip = { "lb.research-tip" },
    style = "tool_button" })
  research_button.style.minimal_width = 72
  research_button.style.horizontal_align = "center"
  -- Everything loose out of the area: items on belts and in machines, fluids, things on the ground.
  local clear_button = bar.add({ type = "button", name = "lb-clear-items", caption = { "lb.clear-items" },
    tooltip = { "lb.clear-items-tip" }, style = "tool_button" })
  clear_button.style.minimal_width = 56
  clear_button.style.horizontal_align = "center"
  local resolution = player.display_resolution
  local scale = player.display_scale or 1
  frame.auto_center = false
  frame.location = { x = math.max(0, (resolution.width - TOOLBAR_WIDTH * scale) / 2), y = 4 * scale }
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
local PICKER_BODY_WIDTH = 400 -- (ten slots of 40: the width of the flow the slots lie in, fixed, as in the game's own chooser)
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
  local bar = find_named(frame, "lb-picker-groups")[1]
  local body = find_named(frame, "lb-picker-body")[1]
  bar.clear()
  body.clear()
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
  -- (whether the rows of the chosen group fit decides whether the scroll bar, and with it the width of everything, has its 12 more)
  local total_rows = 0
  for _, group in ipairs(all) do
    if group.name == chosen then
      for _, items in ipairs(matching_subgroups(group, needle)) do
        total_rows = total_rows + math.ceil(#items / PICKER_COLUMNS)
      end
    end
  end
  local needs_bar = total_rows > (state.visible_rows or 8)
  local total_width = PICKER_BODY_WIDTH + PICKER_TABS_EXTRA + (needs_bar and PICKER_SCROLL_BAR or 0)
  local tab_width = total_width / PICKER_GROUPS_PER_ROW
  bar.style.width = total_width
  for _, group in ipairs(all) do
    local is_parts = group.name == SETUPS_GROUP
    local button = bar.add({ type = "sprite-button", name = "lb-picker-group-" .. group.name,
      style = "filter_group_button_tab_slightly_larger",
      sprite = is_parts and "item/infinity-chest" or ("item-group/" .. group.name),
      tags = { group = group.name }, toggled = group.name == chosen })
    button.style.width = tab_width
    button.style.padding = 4
    if is_parts then
      button.tooltip = { "lb.picker-setups" }
    else
      button.elem_tooltip = { type = "item-group", name = group.name }
    end
    button.enabled = counts[group.name] > 0
  end
  -- The rest of the last row of tabs is filled with empty tabs, so that it has the background the game's own chooser gives it.
  local missing = (PICKER_GROUPS_PER_ROW - #all % PICKER_GROUPS_PER_ROW) % PICKER_GROUPS_PER_ROW
  for index = 1, missing do
    local empty = bar.add({ type = "sprite-button", name = "lb-picker-empty-" .. index, style = "filter_group_button_tab_slightly_larger" })
    empty.style.width = tab_width
    empty.style.padding = 4
    empty.enabled = false
    empty.ignored_by_interaction = true
  end
  local rows = 0
  -- (the slot tables lie one under the other with no gap, so the height of what is shown is its rows of 40, exactly)
  local content = body.add({ type = "flow", direction = "vertical" })
  content.style.vertical_spacing = 0
  content.style.width = PICKER_BODY_WIDTH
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
  local visible = state.visible_rows or 8
  body.vertical_scroll_policy = needs_bar and "always" or "never"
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
  local inner = frame.add({ type = "frame", style = "inside_shallow_frame", direction = "vertical" })
  inner.style.padding = 0
  local bar = inner.add({ type = "table", name = "lb-picker-groups", column_count = PICKER_GROUPS_PER_ROW })
  bar.style.horizontal_spacing = 0
  bar.style.vertical_spacing = 0
  local pane = inner.add({ type = "frame", style = "filter_frame", direction = "vertical" })
  -- The items lie on the game's dark repeated slot backdrop, in a deep frame.
  local scroll = pane.add({ type = "scroll-pane", name = "lb-picker-body", horizontal_scroll_policy = "never",
    style = "deep_slots_scroll_pane" })
  -- A whole number of rows of slots, so the backdrop ends where a row does; the scroll bar always has its room, so
  -- the width is exactly ten slots and the bar.
  local rows = math.max(8, math.floor((player.display_resolution.height / (player.display_scale or 1) * 0.5) / 40))
  scroll.style.height = rows * 40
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
  if frame then
    -- The search stays: an item looked for may be in several groups, and each shows its matches.
    storage.lb.picker[player.index].group = group
    fill_picker(player, frame)
  end
end

-- A quick bar button in the editing area. If the game found nothing to take (the hand is still empty), the item of
-- the slot is put in the hand as a ghost.
function gui.hotbar_pressed(player, slot)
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
