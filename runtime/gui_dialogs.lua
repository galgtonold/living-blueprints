local shared = require("runtime.gui_shared")
local library, dependencies, exchange, gui, open_window, destroy = shared.library, shared.dependencies, shared.exchange, shared.gui, shared.open_window, shared.destroy
local title_bar, dialog_content, dialog_footer, design_sprite, short, muted = shared.title_bar, shared.dialog_content, shared.dialog_footer, shared.design_sprite, shared.short, shared.muted
local item_label, lab = shared.item_label, shared.lab
local folders = require("runtime.folders")
local sharing = require("runtime.sharing")

local EXCHANGE = "lb-exchange-window"

-- Export and import by blueprint string: the string of one design or of all of them as a book, a button to put the book
-- in the hand (to drop in the blueprint library), and a box to paste a string into.
-- `pending`, after an import found designs that are here already with other content: { text, source, conflicts }; the window then asks what to do
-- with each of them.
function gui.build_exchange(player, single_id, pending)
  destroy(player, EXCHANGE)
  local frame = player.gui.screen.add({ type = "frame", name = EXCHANGE, direction = "vertical" })
  frame.tags = { single = single_id, source = pending and pending.source, conflicts = pending and #pending.conflicts or nil }
  frame.auto_center = true
  title_bar(frame, { "lb.exchange-title" })
  open_window(player, frame)
  local inner = dialog_content(frame)
  inner.style.minimal_width = 520
  local ids = {}
  if single_id then
    ids[1] = single_id
  else
    for id, definition in pairs(library.peek_all()) do
      if sharing.visible(definition, player) then
        ids[#ids + 1] = id
      end
    end
  end
  inner.add({ type = "label", caption = single_id and { "lb.export-of", library.read(single_id).name } or { "lb.export-all" },
    style = "caption_label" })
  local text = exchange.export_string(ids)
  local out = inner.add({ type = "text-box", name = "lb-export-text", text = text or "", word_wrap = true })
  out.read_only = true
  out.style.minimal_width = 500
  out.style.horizontally_stretchable = true
  out.style.height = 90
  local row = inner.add({ type = "flow", direction = "horizontal" })
  row.add({ type = "button", name = "lb-give-book", caption = { "lb.give-book" }, tooltip = { "lb.give-book-tip" },
    tags = { single = single_id } })
  inner.add({ type = "label", caption = { "lb.import-title" }, style = "caption_label" }).style.top_margin = 8
  local box = inner.add({ type = "text-box", name = "lb-import-text", word_wrap = true, text = pending and pending.text or "" })
  box.style.minimal_width = 500
  box.style.horizontally_stretchable = true
  box.style.height = 90
  local hand = inner.add({ type = "flow", direction = "horizontal" })
  hand.add({ type = "button", name = "lb-import-hand", caption = { "lb.import-hand" }, tooltip = { "lb.import-hand-tip" } })
  if pending and pending.conflicts then
    -- Designs that are here already, with other content than what comes in: what to do with each.
    inner.add({ type = "label", caption = { "lb.import-conflicts" }, style = "caption_label" }).style.top_margin = 8
    local note = inner.add({ type = "label", caption = { "lb.import-conflicts-tip" } })
    note.style.single_line = false
    note.style.maximal_width = 500
    note.style.font_color = shared.TONE.muted
    -- (a long list scrolls, so that the buttons below stay in reach)
    local list = inner.add({ type = "scroll-pane", style = "naked_scroll_pane", horizontal_scroll_policy = "never" })
    list.style.maximal_height = 240
    list.style.horizontally_stretchable = true
    for index, conflict in ipairs(pending.conflicts) do
      local row = list.add({ type = "flow", direction = "horizontal" })
      row.style.vertical_align = "center"
      local label = row.add({ type = "label", caption = { "lb.import-conflict-row", conflict.name, conflict.here_version, conflict.version } })
      label.style.horizontally_stretchable = true
      row.add({ type = "drop-down", name = "lb-import-choice-" .. index, selected_index = 2, tags = { uuid = conflict.uuid },
        items = { { "lb.import-choice-replace" }, { "lb.import-choice-both" }, { "lb.import-choice-skip" } } })
    end
  end
  dialog_footer(frame, { name = "lb-exchange-close", caption = { "lb.close" } },
    { name = "lb-import-apply", caption = { "lb.import" } })
end

-- The blueprint string of everything in the editing area, the test parts with it, to copy (the game's own export is reached from the inventory,
-- which the editing area does not open: E is its item picker there).
local AREA_EXPORT = "lb-area-export"
function gui.open_area_export(player)
  destroy(player, AREA_EXPORT)
  local surface, area = lab.editing_area(player)
  if not surface then
    return
  end
  local inventory = game.create_inventory(1)
  local text = ""
  pcall(function()
    local stack = inventory[1]
    stack.set_stack({ name = "blueprint", count = 1 })
    stack.create_blueprint({ surface = surface, force = player.force, area = area, include_trains = true, include_station_names = true,
      always_include_tiles = false })
    local definition_id = lab.open_for(player)
    local definition = definition_id and library.peek(definition_id)
    if stack.is_blueprint_setup() then
      stack.label = definition and definition.name or ""
      text = stack.export_stack()
    end
  end)
  inventory.destroy()
  local frame = player.gui.screen.add({ type = "frame", name = AREA_EXPORT, direction = "vertical" })
  frame.auto_center = true
  title_bar(frame, { "lb.area-export-title" })
  open_window(player, frame)
  local inner = dialog_content(frame)
  local note = inner.add({ type = "label", caption = text ~= "" and { "lb.area-export-tip" } or { "lb.area-export-empty" } })
  note.style.single_line = false
  note.style.maximal_width = 500
  local out = inner.add({ type = "text-box", name = "lb-area-export-text", text = text, word_wrap = true })
  out.read_only = true
  out.style.width = 500
  out.style.height = 120
  out.select_all()
  out.focus()
end

local REPEAT = "lb-repeat"
local TREE = "lb-tree-window"

-- One row of a tree: indented by its depth, with the design's icon and "x count".
local function tree_rows(parent, node, depth)
  local definition = library.read(node.id)
  local row = parent.add({ type = "flow", direction = "horizontal" })
  row.style.left_margin = depth * 18
  row.style.vertical_align = "center"
  row.style.horizontal_spacing = 4
  if depth > 0 then
    row.add({ type = "label", caption = "└" }).style.font_color = shared.TONE.muted
  end
  shared.add_design_icon(row, definition, 28)
  row.add({ type = "label", caption = short(node.name, 30), tooltip = node.name })
  if depth > 0 and node.count > 1 then
    muted(row.add({ type = "label", caption = { "", "×", node.count } }))
  end
  for _, child in ipairs(node.children) do
    tree_rows(parent, child, depth + 1)
  end
end

-- The dependencies of a design: what it contains, what contains it, and which designs supply or take its items.
function gui.build_tree(player, definition_id)
  destroy(player, TREE)
  local definition = library.read(definition_id)
  if not definition then
    return
  end
  local data = dependencies.of(definition_id)
  local frame = player.gui.screen.add({ type = "frame", name = TREE, direction = "vertical" })
  frame.auto_center = true
  title_bar(frame, { "lb.tree-title", short(definition.name, 28) })
  open_window(player, frame)
  local inner = dialog_content(frame)
  local scroll = inner.add({ type = "scroll-pane", horizontal_scroll_policy = "never" })
  scroll.style.maximal_height = 460
  scroll.style.minimal_width = 440

  local function heading(key)
    local label = scroll.add({ type = "label", caption = { key }, style = "caption_label" })
    label.style.top_margin = 8
  end
  heading("lb.tree-contains")
  if #data.contains.children == 0 then
    muted(scroll.add({ type = "label", caption = { "lb.tree-nothing" } }))
  else
    for _, child in ipairs(data.contains.children) do
      tree_rows(scroll, child, 0)
    end
  end
  heading("lb.tree-used-by")
  if #data.used_by.children == 0 then
    muted(scroll.add({ type = "label", caption = { "lb.tree-nothing" } }))
  else
    for _, parent in ipairs(data.used_by.children) do
      tree_rows(scroll, parent, 0)
    end
  end
  for _, group in ipairs({ { data.needs, "lb.tree-needs", "lb.tree-made-by", "lb.tree-nobody-makes" },
      { data.makes, "lb.tree-makes", "lb.tree-used-by-designs", "lb.tree-nobody-needs" } }) do
    heading(group[2])
    if #group[1] == 0 then
      muted(scroll.add({ type = "label", caption = { "lb.tree-nothing" } }))
    end
    for _, entry in ipairs(group[1]) do
      local row = scroll.add({ type = "flow", direction = "horizontal" })
      row.style.vertical_align = "center"
      row.add({ type = "label", caption = item_label(entry.type, entry.name) })
      local names = {}
      for index, design in ipairs(entry.designs) do
        if index <= 4 then
          names[#names + 1] = short(design.name, 18)
        end
      end
      local text = #names > 0 and table.concat(names, ", ") or nil
      local label = row.add({ type = "label", caption = text and { "", { group[3] }, " ", text } or { group[4] } })
      if not text then
        label.style.font_color = shared.TONE.warn
      else
        label.style.font_color = shared.TONE.muted
      end
    end
  end
end

-- Repeating a sub-design: how many, which way, and the room between copies.
function gui.build_repeat(player, ref, direction)
  destroy(player, REPEAT)
  local loop = lab.loop_of(player, ref)
  -- The design the arrow belongs to, read from the link it was drawn for.
  local open_id = lab.open_for(player)
  local design = open_id and library.read(open_id)
  local child_id
  if ref.pending then
    for _, pending in ipairs(lab.pending_links(player)) do
      if pending.id == ref.pending then
        child_id = pending.definition
      end
    end
  else
    child_id = design and design.children[ref.link] and design.children[ref.link].definition
  end
  local child = child_id and library.read(child_id)
  if not child then
    return
  end
  local frame = player.gui.screen.add({ type = "frame", name = REPEAT, direction = "vertical" })
  frame.auto_center = true
  title_bar(frame, { "lb.repeat-title", short(child.name, 24) })
  open_window(player, frame)
  local inner = dialog_content(frame)
  -- Two lines, one for each way: how many, which way (a switch), and the room between. The arrow that was clicked decides which way the copies
  -- go and the other line is the rows across it; both can be turned round.
  local horizontal = direction == "east" or direction == "west"
  local options_of = { horizontal = { "west", "east" }, vertical = { "north", "south" } }
  local primary_options = horizontal and options_of.horizontal or options_of.vertical
  local secondary_options = horizontal and options_of.vertical or options_of.horizontal
  local grid_info = loop and loop.grid
  local grid = inner.add({ type = "table", column_count = 4 })
  grid.style.horizontal_spacing = 12
  grid.style.vertical_spacing = 8
  grid.style.column_alignments[3] = "center"
  local function heading(caption)
    local label = grid.add({ type = "label", caption = caption, style = "caption_label" })
    return label
  end
  grid.add({ type = "empty-widget" })
  heading({ "lb.repeat-number" })
  heading({ "lb.repeat-way" })
  heading({ "lb.repeat-gap" })
  local function line(caption, hint, options, chosen, count_name, count_text, switch_name, gap_name, gap_text)
    local name_cell = grid.add({ type = "flow", direction = "horizontal" })
    name_cell.style.vertical_align = "center"
    name_cell.style.horizontal_spacing = 4
    name_cell.add({ type = "label", caption = caption })
    shared.info_icon(name_cell, hint)
    local count = grid.add({ type = "textfield", name = count_name, text = count_text, numeric = true })
    count.style.width = 70
    local labels = {
      options[1] == "west" and { "lb.dir-west" } or { "lb.dir-north" },
      options[2] == "east" and { "lb.dir-east" } or { "lb.dir-south" },
    }
    grid.add({ type = "switch", name = switch_name, switch_state = chosen == options[2] and "right" or "left",
      left_label_caption = labels[1], right_label_caption = labels[2], tags = { options = options } })
    local gap = grid.add({ type = "textfield", name = gap_name, text = gap_text, numeric = true, allow_negative = true })
    gap.style.width = 70
    return count
  end
  -- What each way starts with: what the design already does (a loop going one way, rows the other), else two copies the way the arrow points and one
  -- row the other way.
  local function axis_of(way)
    return (way == "east" or way == "west") and "horizontal" or "vertical"
  end
  -- A design with a grid is repeated one cell apart: the room between the copies is what the cell leaves beyond the design (below zero when the
  -- cell is smaller than the design, as for designs that share a row of poles).
  local function cell_gap(across_x)
    local snap = child.snap
    local l, t_, r, b = lab.extent(child_id)
    if snap and snap.x and snap.y and snap.x > 0 and snap.y > 0 and l then
      return (across_x and snap.x or snap.y) - math.ceil(across_x and (r - l) or (b - t_))
    end
    return 0
  end
  local primary = { count = 2, dir = direction, gap = cell_gap(horizontal) }
  local secondary = { count = 1, dir = horizontal and "south" or "east", gap = cell_gap(not horizontal) }
  if loop then
    if axis_of(loop.direction) == axis_of(direction) then
      primary = { count = loop.count or 2, dir = direction, gap = loop.gap or 0 }
      if grid_info then
        secondary = { count = grid_info.rows or 1, dir = grid_info.direction, gap = grid_info.gap or 0 }
      end
    else
      -- (the arrow of the other way: what went one way is now the rows, and the rows of a grid are now the copies in a row)
      secondary = { count = loop.count or 1, dir = loop.direction, gap = loop.gap or 0 }
      if grid_info then
        primary = { count = grid_info.rows or 2, dir = direction, gap = grid_info.gap or 0 }
      end
    end
  end
  -- The two lines are always in the same order, left and right first, then up and down, whichever arrow was clicked.
  local function primary_line()
    return line({ horizontal and "lb.repeat-horizontal" or "lb.repeat-vertical" }, { "lb.repeat-hint" }, primary_options, primary.dir,
      "lb-repeat-count", tostring(primary.count), "lb-repeat-dir", "lb-repeat-gap", tostring(primary.gap))
  end
  local function secondary_line()
    return line({ horizontal and "lb.repeat-vertical" or "lb.repeat-horizontal" }, { "lb.repeat-rows-hint" }, secondary_options, secondary.dir,
      "lb-repeat-rows", tostring(secondary.count), "lb-repeat-rows-dir", "lb-repeat-row-gap", tostring(secondary.gap))
  end
  local focused
  if horizontal then
    focused = primary_line()
    secondary_line()
  else
    secondary_line()
    focused = primary_line()
  end
  -- How many, from the start: a fixed number, or a number parameter of this design (a new one can be made here), so that a repeat needs no
  -- fixed number first that is changed to a parameter afterwards.
  local fields = lab.link_fields(player, ref)
  local function param_row(caption, name, current, wanted_new)
    local ids, labels = { false }, { { "lb.repeat-param-fixed" } }
    for _, param in ipairs(lab.params(player)) do
      if param.type == "number" then
        ids[#ids + 1] = param.id
        labels[#labels + 1] = param.name
      end
    end
    ids[#ids + 1] = "new"
    labels[#labels + 1] = { "lb.repeat-param-new" }
    local row = inner.add({ type = "flow", direction = "horizontal" })
    row.style.vertical_align = "center"
    row.style.horizontal_spacing = 8
    row.style.top_margin = 4
    row.add({ type = "label", caption = caption })
    local index = 1
    for position, id in ipairs(ids) do
      if id and id == current then
        index = position
      end
    end
    local dropdown = row.add({ type = "drop-down", name = name, items = labels, selected_index = index, tags = { ids = ids } })
    dropdown.style.width = 180
  end
  local current_count, current_rows
  if fields then
    if fields.ref.pending then
      current_count = fields.loop and fields.loop.count_param
      current_rows = fields.loop and fields.loop.grid and fields.loop.grid.rows_param
    else
      current_count = fields.data.count_param
      current_rows = fields.data.rows_param
    end
  end
  param_row({ "lb.repeat-param-count" }, "lb-repeat-count-param", current_count)
  param_row({ "lb.repeat-param-rows" }, "lb-repeat-rows-param", current_rows)
  focused.focus()
  focused.select_all()
  dialog_footer(frame, { name = "lb-repeat-cancel", caption = { "lb.cancel" } },
    { name = "lb-repeat-apply", caption = { "lb.repeat-apply" },
      tags = { link = ref.link, pending = ref.pending, direction = direction } })
end

local FOLDER = "lb-folder-window"

-- Where a design is put: the folders as in the designs list, with a way to make a new one. `target` is
-- { definition = id } (a design of the list) or { editor = true } (the design being edited); `path` is the folder shown.
function gui.build_folder_picker(player, target, path)
  destroy(player, FOLDER)
  storage.lb.folder_pick = storage.lb.folder_pick or {}
  path = folders.clean(path)
  storage.lb.folder_pick[player.index] = { target = target, path = path }
  local frame = player.gui.screen.add({ type = "frame", name = FOLDER, direction = "vertical" })
  frame.auto_center = true
  title_bar(frame, { "lb.folder-title" })
  open_window(player, frame)
  local inner = dialog_content(frame)
  -- Always the same size, whatever the folder shows.
  frame.style.width = shared.PICKER_WIDTH
  local steps = folders.split(path)
  local trail = inner.add({ type = "flow", direction = "horizontal" })
  trail.style.vertical_align = "center"
  trail.style.horizontal_spacing = 4
  trail.style.minimal_height = 32
  trail.style.bottom_margin = 8
  local up = trail.add({ type = "sprite-button", name = "lb-fp-up", sprite = "utility/left_arrow", style = "tool_button",
    tooltip = { "lb.folder-up" }, tags = { path = folders.join(steps, #steps - 1) } })
  up.enabled = #steps > 0
  for index = 0, #steps do
    if index > 0 then
      muted(trail.add({ type = "label", caption = "›" }))
    end
    local crumb = trail.add({ type = "button", name = "lb-fp-crumb-" .. index, caption = index == 0 and { "lb.folder-root" } or steps[index],
      tags = { path = folders.join(steps, index) }, style = "list_box_item" })
    crumb.style.minimal_width = 0
    crumb.style.height = 28
    crumb.style.horizontally_stretchable = false
    crumb.enabled = index < #steps
  end
  local list = inner.add({ type = "frame", style = "deep_frame_in_shallow_frame", direction = "vertical" })
  list.style.horizontally_stretchable = true
  local scroll = list.add({ type = "scroll-pane", style = "naked_scroll_pane", horizontal_scroll_policy = "never" })
  scroll.style.minimal_height = shared.PICKER_LIST_HEIGHT
  scroll.style.maximal_height = shared.PICKER_LIST_HEIGHT
  scroll.style.horizontally_stretchable = true
  local children = folders.children(path, sharing.visible_definitions(player))
  if #children == 0 then
    muted(scroll.add({ type = "label", caption = { "lb.folder-none-inside" } })).style.margin = 8
  end
  for _, child in ipairs(children) do
    local row = scroll.add({ type = "flow", direction = "horizontal" })
    row.style.vertical_align = "center"
    row.style.horizontal_spacing = 8
    row.style.left_margin = 8
    local book = row.add({ type = "sprite", sprite = "item/blueprint-book" })
    book.style.size = 24
    book.style.stretch_image_to_widget_size = true
    local open = row.add({ type = "button", name = "lb-fp-go-" .. child.name, caption = short(child.name, 34),
      tags = { path = child.path }, style = "list_box_item" })
    open.style.horizontally_stretchable = true
  end
  local create = inner.add({ type = "flow", direction = "horizontal" })
  create.style.vertical_align = "center"
  create.style.top_margin = 8
  create.style.horizontally_stretchable = true
  local name = create.add({ type = "textfield", name = "lb-fp-name", tooltip = { "lb.folder-new-hint" }, icon_selector = true })
  name.style.horizontally_stretchable = true
  name.style.maximal_width = 0
  name.style.height = 28
  create.add({ type = "button", name = "lb-fp-new", caption = { "lb.folder-new" } }).style.height = 28
  dialog_footer(frame, { name = "lb-fp-cancel", caption = { "lb.cancel" } },
    { name = "lb-fp-apply", caption = { "lb.folder-move-here" } })
end

local FOLDER_EDIT = "lb-folder-edit"

-- Making a folder or editing one, laid out as the game's own blueprint book dialog: name, description, and the icon (a preview and four slots).
-- `target` is { parent = path } for a new folder in it, or { path = path } for the folder being edited (its whole path is the name, so changing the
-- part before the last slash moves it).
function gui.build_folder_edit(player, target)
  destroy(player, FOLDER_EDIT)
  local editing = target.path ~= nil
  local meta = editing and folders.meta(target.path) or { description = "", icons = {} }
  local frame = player.gui.screen.add({ type = "frame", name = FOLDER_EDIT, direction = "vertical" })
  frame.auto_center = true
  title_bar(frame, { editing and "lb.folder-edit-title" or "lb.folder-new-title" })
  open_window(player, frame)
  local inner = dialog_content(frame)
  inner.style.minimal_width = 440
  local name = editing and target.path or ""
  inner.add({ type = "label", caption = { "lb.folder-name" }, style = "caption_label" })
  local field = inner.add({ type = "textfield", name = "lb-fe-name", text = name, tooltip = editing and { "lb.folder-rename-hint" } or nil,
    icon_selector = true })
  field.style.horizontally_stretchable = true
  field.style.maximal_width = 0
  field.style.bottom_margin = 8
  inner.add({ type = "label", caption = { "lb.folder-description" }, style = "caption_label" })
  local description = inner.add({ type = "text-box", name = "lb-fe-description", text = meta.description or "", style = "edit_blueprint_description_textbox" })
  description.word_wrap = true
  description.style.bottom_margin = 8
  local icon_title = inner.add({ type = "flow", direction = "horizontal" })
  icon_title.style.vertical_align = "center"
  icon_title.style.horizontal_spacing = 4
  icon_title.add({ type = "label", caption = { "lb.meta-icons" }, style = "caption_label" })
  shared.info_icon(icon_title, { "lb.folder-icons-hint" })
  local icon_row = inner.add({ type = "flow", direction = "horizontal" })
  icon_row.style.vertical_align = "center"
  icon_row.style.horizontal_spacing = 8
  local preview = icon_row.add({ type = "flow", name = "lb-fe-preview", direction = "vertical" })
  preview.style.size = 64
  gui.fill_icon_preview(preview, meta.icons, 64, "item/blueprint-book", 0.7)
  local container = icon_row.add({ type = "frame", style = "slot_button_deep_frame" })
  local slots = container.add({ type = "flow", direction = "horizontal" })
  slots.style.horizontal_spacing = 0
  for slot = 1, 4 do
    local button = slots.add({ type = "choose-elem-button", name = "lb-fe-icon-" .. slot, elem_type = "signal", style = "slot_button" })
    local icon = meta.icons and meta.icons[slot]
    if icon then
      button.elem_value = { type = icon.type, name = icon.name }
    end
  end
  field.focus()
  field.select_all()
  dialog_footer(frame, { name = "lb-fe-cancel", caption = { "lb.cancel" } },
    { name = "lb-fe-apply", caption = { "lb.confirm" }, tags = { path = target.path, parent = target.parent } })
end

-- The first time a plain blueprint a player placed was linked: what that means (its copies follow it, it counts in Production), and a button to
-- stop it. Shown once for each player: a player new to the mod cannot judge a question about it before it happens, so it is told when it does.
local ADOPT_EXPLAIN = "lb-adopt-explain"
function gui.explain_adopted(player, name)
  destroy(player, ADOPT_EXPLAIN)
  local frame = player.gui.screen.add({ type = "frame", name = ADOPT_EXPLAIN, direction = "vertical" })
  frame.auto_center = true
  title_bar(frame, { "lb.adopt-explain-title" })
  open_window(player, frame)
  frame.style.width = 470
  local inner = dialog_content(frame)
  local text = inner.add({ type = "label", caption = { "lb.adopt-explain", name } })
  text.style.single_line = false
  text.style.maximal_width = 420
  dialog_footer(frame, { name = "lb-adopt-off", caption = { "lb.adopt-turn-off" } }, { name = "lb-adopt-ok", caption = { "lb.adopt-got-it" } })
  frame.force_auto_center()
end

function gui.adopt_answered(player, keep)
  destroy(player, ADOPT_EXPLAIN)
  gui.restore_under(player)
  if not keep then
    player.mod_settings["lb-adopt-blueprints"] = { value = false }
    player.print({ "", { "lb.prefix" }, " ", { "lb.msg-adopt-off" } })
  end
end

shared.ADOPT_EXPLAIN = ADOPT_EXPLAIN
shared.FOLDER_EDIT = FOLDER_EDIT
shared.FOLDER = FOLDER
shared.EXCHANGE = EXCHANGE
shared.REPEAT = REPEAT
