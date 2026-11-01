local shared = require("runtime.gui_shared")
local lab, gui, TOOLBAR_WIDTH, PICKER, tool_button, destroy = shared.lab, shared.gui, shared.TOOLBAR_WIDTH, shared.PICKER, shared.tool_button, shared.destroy
local find_named, title_bar = shared.find_named, shared.title_bar

-- The bar at the top centre of the editing area: the item picker and the parts for trying a design out.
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
  bar.add({ type = "empty-widget" }).style.horizontally_stretchable = true
  -- The parts for trying a design out; they stay with the design and are left out when it is placed.
  local tests = bar.add({ type = "frame", style = "slot_button_deep_frame" })
  local test_flow = tests.add({ type = "flow", direction = "horizontal" })
  test_flow.style.horizontal_spacing = 0
  for _, name in ipairs(lab.test_parts()) do
    test_flow.add({ type = "sprite-button", name = "lb-test-part-" .. name, style = "slot_button", sprite = "item/" .. name,
      tooltip = { "", { "entity-name." .. name }, "\n", { "lb.test-part-tip" } }, tags = { part = name } })
  end
  -- An input and an output for a belt, each placed as one blueprint (a chest and a loader).
  for _, kind in ipairs({ "input", "output" }) do
    local button = bar.add({ type = "button", name = "lb-test-setup-" .. kind, caption = { "lb.part-" .. kind },
      tooltip = { "lb.part-" .. kind .. "-tip" }, style = "tool_button", tags = { kind = kind } })
    button.style.minimal_width = 56
    button.style.horizontal_align = "center"
  end
  -- Inputs and outputs where the design is open to the outside, found and placed for the player.
  local wire_button = bar.add({ type = "button", name = "lb-wire", caption = { "lb.wire" }, tooltip = { "lb.wire-tip" },
    style = "tool_button" })
  wire_button.style.minimal_width = 72
  wire_button.style.horizontal_align = "center"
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
local PICKER_GROUPS_PER_ROW = 5
local SETUPS_GROUP = "lb-setups"

local function picker_slot(parent, name)
  -- The game's own tooltip for the item (its name, description and recipe), not a plain name.
  parent.add({ type = "sprite-button", name = "lb-picker-item-" .. name, style = "slot_button", sprite = "item/" .. name,
    tags = { item = name }, elem_tooltip = { type = "item", name = name } })
end

-- Fills the picker's body: the chosen group, or what matches the search in every group.
local function fill_picker(player, frame)
  local state = storage.lb.picker and storage.lb.picker[player.index] or {}
  local groups = picker_catalogue()
  local bar = find_named(frame, "lb-picker-groups")[1]
  local body = find_named(frame, "lb-picker-body")[1]
  bar.clear()
  body.clear()
  local chosen = state.group
  local found = false
  for _, group in ipairs(groups) do
    found = found or group.name == chosen
  end
  chosen = (found or chosen == SETUPS_GROUP) and chosen or (groups[1] and groups[1].name)
  local needle = (state.text or ""):lower()
  -- A group with nothing that matches the search is greyed out.
  local function matches_in(group)
    local matched = 0
    for _, sub in ipairs(group.subgroups) do
      for _, item in ipairs(sub.items) do
        if item.name:find(needle, 1, true) then
          matched = matched + 1
        end
      end
    end
    return matched
  end
  for _, group in ipairs(groups) do
    local button = bar.add({ type = "sprite-button", name = "lb-picker-group-" .. group.name,
      style = "filter_group_button_tab_slightly_larger", sprite = "item-group/" .. group.name,
      elem_tooltip = { type = "item-group", name = group.name }, tags = { group = group.name },
      toggled = needle == "" and group.name == chosen })
    button.enabled = needle == "" or matches_in(group) > 0
  end
  local setups_button = bar.add({ type = "sprite-button", name = "lb-picker-group-" .. SETUPS_GROUP,
    style = "filter_group_button_tab_slightly_larger", sprite = "item/infinity-chest", tooltip = { "lb.picker-setups" },
    tags = { group = SETUPS_GROUP }, toggled = needle == "" and chosen == SETUPS_GROUP })
  setups_button.enabled = needle == ""
  if needle == "" and chosen == SETUPS_GROUP then
    -- The test setups of the editing area, with the parts: chests that provide items and take them away.
    local row = body.add({ type = "flow", direction = "horizontal" })
    for _, kind in ipairs({ "input", "output" }) do
      row.add({ type = "button", name = "lb-test-setup-" .. kind, caption = { "lb.part-" .. kind },
        tooltip = { "lb.part-" .. kind .. "-tip" }, tags = { kind = kind } })
    end
  end
  for _, group in ipairs(groups) do
    if needle ~= "" or group.name == chosen then
      for _, sub in ipairs(group.subgroups) do
        local table_element
        for _, item in ipairs(sub.items) do
          if needle == "" or item.name:find(needle, 1, true) then
            if not table_element then
              table_element = body.add({ type = "table", column_count = PICKER_COLUMNS, style = "filter_slot_table" })
            end
            picker_slot(table_element, item.name)
          end
        end
      end
    end
  end
end

function gui.open_picker(player)
  destroy(player, PICKER)
  local frame = player.gui.screen.add({ type = "frame", name = PICKER, direction = "vertical" })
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
  scroll.style.width = PICKER_COLUMNS * 40 + 12
  scroll.vertical_scroll_policy = "always"
  storage.lb.picker = storage.lb.picker or {}
  storage.lb.picker[player.index] = storage.lb.picker[player.index] or {}
  storage.lb.picker[player.index].text = ""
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
    storage.lb.picker[player.index].group = group
    storage.lb.picker[player.index].text = ""
    local search = find_named(frame, "lb-picker-search")[1]
    if search then
      search.text = ""
    end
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
