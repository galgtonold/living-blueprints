local shared = require("runtime.gui_shared")
local library, dependencies, exchange, gui, open_window, destroy = shared.library, shared.dependencies, shared.exchange, shared.gui, shared.open_window, shared.destroy
local title_bar, dialog_content, dialog_footer, design_sprite, short, muted = shared.title_bar, shared.dialog_content, shared.dialog_footer, shared.design_sprite, shared.short, shared.muted
local item_label = shared.item_label

local EXCHANGE = "lb-exchange-window"

-- Export and import by blueprint string: the string of one design or of all of them as a book, a button to put the book
-- in the hand (to drop in the blueprint library), and a box to paste a string into.
function gui.build_exchange(player, single_id)
  destroy(player, EXCHANGE)
  local frame = player.gui.screen.add({ type = "frame", name = EXCHANGE, direction = "vertical" })
  frame.auto_center = true
  title_bar(frame, { "lb.exchange-title" })
  open_window(player, frame)
  local inner = dialog_content(frame)
  inner.style.minimal_width = 520
  local ids = {}
  if single_id then
    ids[1] = single_id
  else
    for id in pairs(library.read_all()) do
      ids[#ids + 1] = id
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
  inner.add({ type = "label", caption = { "lb.import-title" }, style = "caption_label" }).style.top_margin = 10
  local box = inner.add({ type = "text-box", name = "lb-import-text", word_wrap = true })
  box.style.minimal_width = 500
  box.style.horizontally_stretchable = true
  box.style.height = 90
  dialog_footer(frame, { name = "lb-exchange-close", caption = { "lb.close" } },
    { name = "lb-import-apply", caption = { "lb.import" } })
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
    row.add({ type = "label", caption = "└" }).style.font_color = { r = 0.6, g = 0.6, b = 0.6 }
  end
  row.add({ type = "sprite", sprite = design_sprite(definition) })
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
    label.style.top_margin = 6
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
        label.style.font_color = { r = 1, g = 0.7, b = 0.3 }
      else
        label.style.font_color = { r = 0.75, g = 0.75, b = 0.75 }
      end
    end
  end
end

-- Repeating a sub-design: how many, which way, and the room between copies.
function gui.build_repeat(player, definition_id)
  destroy(player, REPEAT)
  local child = library.read(definition_id)
  if not child then
    return
  end
  local frame = player.gui.screen.add({ type = "frame", name = REPEAT, direction = "vertical" })
  frame.auto_center = true
  title_bar(frame, { "lb.repeat-title", short(child.name, 24) })
  open_window(player, frame)
  local inner = dialog_content(frame)
  local grid = inner.add({ type = "table", column_count = 2 })
  grid.style.horizontal_spacing = 12
  grid.style.vertical_spacing = 8
  grid.add({ type = "label", caption = { "lb.repeat-count" } })
  local count = grid.add({ type = "textfield", name = "lb-repeat-count", text = "4", numeric = true })
  count.style.width = 70
  grid.add({ type = "label", caption = { "lb.repeat-direction" } })
  grid.add({ type = "drop-down", name = "lb-repeat-direction", selected_index = 1, items = {
    { "lb.dir-east" }, { "lb.dir-south" }, { "lb.dir-west" }, { "lb.dir-north" } } })
  grid.add({ type = "label", caption = { "lb.repeat-gap" } })
  local gap = grid.add({ type = "textfield", name = "lb-repeat-gap", text = "0", numeric = true })
  gap.style.width = 70
  muted(inner.add({ type = "label", caption = { "lb.repeat-hint" } })).style.single_line = false
  dialog_footer(frame, { name = "lb-repeat-cancel", caption = { "lb.cancel" } },
    { name = "lb-repeat-apply", caption = { "lb.repeat-apply" }, tags = { definition = definition_id } })
end

shared.EXCHANGE = EXCHANGE
shared.REPEAT = REPEAT
