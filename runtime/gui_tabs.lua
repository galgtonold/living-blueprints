local shared = require("runtime.gui_shared")
local instances, library, lab, map, sync, production = shared.instances, shared.library, shared.lab, shared.map, shared.sync, shared.production
local exchange, gui, counted, delete_blocker, FRAME, PANEL = shared.exchange, shared.gui, shared.counted, shared.delete_blocker, shared.FRAME, shared.PANEL
local ICON, entity_caption, tool_button, decision_row, sorted_definitions, placed_count = shared.ICON, shared.entity_caption, shared.tool_button, shared.decision_row, shared.sorted_definitions, shared.placed_count
local placed_inside, conflict_count = shared.placed_inside, shared.conflict_count
local folders = require("runtime.folders")
local sharing = require("runtime.sharing")
local richname = require("runtime.richname")

-- Tab: designs. Each design is a card with its name, its status, and what it contains.

-- The sprite that stands for a design: its first chosen icon, else the plain blueprint.
local function design_sprite(definition)
  local icon = definition and definition.icons and definition.icons[1]
  if icon then
    return (icon.type == "virtual" and "virtual-signal" or icon.type) .. "/" .. icon.name
  end
  return ICON
end

-- A list inside a shallow frame under a toolbar strip, as the native lists of a window are built.
local function list_frame(content, toolbar_builder)
  -- The list sits in a dark frame inside the tab's padding, as in the game's production statistics; its rows are lighter panels (see list_row).
  local shallow = content.add({ type = "frame", style = "deep_frame_in_shallow_frame", direction = "vertical" })
  shallow.style.horizontally_stretchable = true
  shallow.style.padding = 0
  if toolbar_builder then
    local bar = shallow.add({ type = "frame", style = "subheader_frame" })
    bar.style.horizontally_stretchable = true
    toolbar_builder(bar)
  end
  local scroll = shallow.add({ type = "scroll-pane", style = "naked_scroll_pane", horizontal_scroll_policy = "never",
    vertical_scroll_policy = "auto" })
  -- The window takes most of the height of the screen: a large library needs little scrolling. All tabs have a list of the same height, so
  -- the window does not change size when the tab does.
  local player = game.get_player(content.player_index)
  local height = player and math.floor(player.display_resolution.height / (player.display_scale or 1)) or 1080
  local room = math.max(360, math.floor(height * 0.78) - 170)
  scroll.style.minimal_height = room
  scroll.style.maximal_height = room
  scroll.style.minimal_width = 0
  shallow.style.minimal_width = 0
  scroll.style.padding = 8
  return scroll
end

-- One row of a list: a bordered frame holding what the item is and what can be done with it.
local function list_row(scroll)
  local card = scroll.add({ type = "frame", style = "inside_shallow_frame", direction = "vertical", tags = { lb_row = true } })
  card.style.horizontally_stretchable = true
  card.style.padding = 8
  return card
end

-- A name shortened to fit a row, so long names never push the row's buttons out of the window.
local function short(name, limit)
  limit = limit or 26
  if type(name) ~= "string" then
    return name
  end
  -- (an icon in the name, [item=...], is kept whole: cut in two it showed as its text)
  return richname.shorten(name, limit)
end

-- A small status icon at the size of a line of text (Factorio's own icons are drawn large by default).
local function small_icon(parent, sprite, tooltip)
  local icon = parent.add({ type = "sprite", sprite = sprite, tooltip = tooltip })
  icon.style.size = 18
  icon.style.stretch_image_to_widget_size = true
  return icon
end

local function muted(label)
  label.style.font_color = shared.TONE.muted
  return label
end

-- The tooltip of a design: its name, what it says about itself, how big it is, what it is made of (as the game's own icons), what is inside it
-- and where it is used. (A tooltip cannot hold a picture of the design: the text is what there is room for.)
local function plain_text(text)
  return (tostring(text or ""):gsub("%[", "("))
end

-- A localised string holds at most 20 parts: a long one is packed into groups.
local function packed(parts)
  local result, group = { "" }, { "" }
  for index = 2, #parts do
    group[#group + 1] = parts[index]
    if #group >= 18 then
      result[#result + 1] = group
      group = { "" }
    end
  end
  result[#result + 1] = group
  return result
end

local function design_tooltip(id, definition)
  if not definition then
    return nil
  end
  local lines = { "", "[font=default-bold]", plain_text(definition.name), "[/font]" }
  local function add(...)
    lines[#lines + 1] = "\n"
    for _, part in ipairs({ ... }) do
      lines[#lines + 1] = part
    end
  end
  if definition.description and definition.description ~= "" then
    add("[color=0.78,0.78,0.78]", plain_text(definition.description:sub(1, 400)), "[/color]")
  end
  local folder = folders.of(definition)
  if folder ~= "" then
    add("[color=0.62,0.62,0.62]", { "lb.tt-folder" }, "[/color] ", plain_text(folder))
  end
  -- With several players: whose the design is, and whether the others see it.
  if sharing.enforced() and sharing.owner(id) ~= nil then
    if sharing.is_shared(id) then
      add("[color=0.62,0.62,0.62]", { "lb.tt-shared-by" }, "[/color] ", plain_text(sharing.owner_name(id)))
    else
      add("[color=0.62,0.62,0.62]", { "lb.tt-private" }, "[/color]")
    end
  end
  -- Size, and the parts by kind.
  local counts, total, left, top, right, bottom = {}, 0, math.huge, math.huge, -math.huge, -math.huge
  for _, element in pairs(definition.elements or {}) do
    total = total + 1
    counts[element.name] = (counts[element.name] or 0) + 1
    local position = element.position
    if position then
      left, top = math.min(left, position.x), math.min(top, position.y)
      right, bottom = math.max(right, position.x), math.max(bottom, position.y)
    end
  end
  if total > 0 and left ~= math.huge then
    add("[color=0.62,0.62,0.62]", { "lb.tt-size" }, "[/color] ", math.floor(right - left + 1.5), " × ", math.floor(bottom - top + 1.5), " ", { "lb.tt-tiles" },
      "   [color=0.62,0.62,0.62]", { "lb.tt-parts" }, "[/color] ", total)
  end
  local kinds = {}
  for name, count in pairs(counts) do
    if prototypes.entity[name] then
      kinds[#kinds + 1] = { name = name, count = count }
    end
  end
  table.sort(kinds, function(a, b)
    if a.count ~= b.count then
      return a.count > b.count
    end
    return a.name < b.name
  end)
  if #kinds > 0 then
    local row = { "" }
    for index = 1, math.min(#kinds, 8) do
      row[#row + 1] = "[entity=" .. kinds[index].name .. "]" .. kinds[index].count .. "  "
    end
    if #kinds > 8 then
      row[#row + 1] = "…"
    end
    add(table.unpack(row))
  end
  -- The designs inside it, each once with how many times.
  local inside, order = {}, {}
  for _, link in pairs(definition.children or {}) do
    if not inside[link.definition] then
      inside[link.definition] = 0
      order[#order + 1] = link.definition
    end
    inside[link.definition] = inside[link.definition] + 1
  end
  table.sort(order)
  if #order > 0 then
    local row = { "", "[color=0.62,0.62,0.62]", { "lb.tt-contains" }, "[/color] " }
    for index = 1, math.min(#order, 5) do
      local child = library.peek_all()[order[index]]
      row[#row + 1] = plain_text(child and child.name or "?") .. " ×" .. inside[order[index]] .. (index < math.min(#order, 5) and ", " or "")
    end
    if #order > 5 then
      row[#row + 1] = " …"
    end
    add(table.unpack(row))
  end
  local times = placed_count(id)
  if times > 0 then
    add("[color=0.62,0.62,0.62]", { "lb.tt-placed" }, "[/color] ", times)
  else
    local container = placed_inside(id)
    if container then
      add("[color=0.62,0.62,0.62]", { "lb.tt-used-in" }, "[/color] ", plain_text(container.name))
    end
  end
  add("[color=0.5,0.5,0.5]", { "lb.tt-hint" }, "[/color]")
  return packed(lines)
end

-- The tooltip of a folder: how many designs, and the first few of them.
local function folder_tooltip(path, count)
  local lines = { "", "[font=default-bold]", plain_text(path), "[/font]", "\n", counted(count, "lb.designs-one", "lb.designs-many") }
  local meta = folders.meta(path)
  if #meta.icons > 0 then
    local rich = {}
    for _, icon in ipairs(meta.icons) do
      rich[#rich + 1] = "[" .. (icon.type == "virtual" and "virtual-signal" or icon.type or "item") .. "=" .. icon.name .. "]"
    end
    lines[#lines + 1] = "\n" .. table.concat(rich)
  end
  if (meta.description or "") ~= "" then
    lines[#lines + 1] = "\n" .. plain_text(meta.description)
  end
  local names = {}
  -- (only what everyone sees: the tooltip does not know whose it is shown to)
  for _, definition in pairs(sharing.shared_definitions()) do
    if folders.of(definition) == path then
      names[#names + 1] = plain_text(definition.name)
    end
  end
  table.sort(names)
  for index = 1, math.min(#names, 8) do
    lines[#lines + 1] = "\n  • " .. names[index]
  end
  if #names > 8 then
    lines[#lines + 1] = "\n  …"
  end
  lines[#lines + 1] = "\n[color=0.5,0.5,0.5]"
  lines[#lines + 1] = { "lb.tt-folder-hint" }
  lines[#lines + 1] = "[/color]"
  return packed(lines)
end

-- The blueprint of a design in a native slot: hovering it shows the game's own blueprint tooltip, with the picture; a click gets the blueprint and a
-- right click edits the design (see control.lua). Without a blueprint to show, the design's icon is a button that does the same.
local function design_slot(parent, id, definition, size)
  local inventory = library.mirror_inventory(id)
  local slot
  if inventory then
    slot = parent.add({ type = "inventory", name = "lb-peek-" .. id, slots_per_row = 1, tags = { definition = id },
      handle_cursor_transfer = true, handle_cursor_split = true, handle_open_item = true, handle_open_mod_item = true,
      handle_send_stack_to_trash = true, handle_send_stacks_to_trash = true })
    slot.inventory = inventory
    slot.style.horizontally_stretchable = false
  else
    slot = parent.add({ type = "sprite-button", name = "lb-peek-" .. id, sprite = design_sprite(definition), style = "slot_button",
      tags = { definition = id }, tooltip = design_tooltip(id, definition) })
  end
  slot.style.width = size
  slot.style.height = size
  return slot
end

-- The big icon of a design, the size of a slot of the game's blueprint library: the picture the editor shows (the blueprint with its chosen icons on
-- it) on a button. A click gets the blueprint, a right click edits the design.
local function design_icon_button(parent, id, definition)
  local inventory = library.mirror_inventory(id)
  local holder = parent.add({ type = "flow", direction = "vertical" })
  holder.style.vertical_spacing = 0
  holder.style.width, holder.style.height = 80, 80
  if inventory then
    -- Four native slots of the blueprint side by side, with the big picture lying over them (and letting every hover and click through): wherever
    -- the pointer is on the icon it is on a native slot, with the game's own blueprint tooltip, and a click or a right click reaches it.
    local cells = holder.add({ type = "table", column_count = 2 })
    cells.style.horizontal_spacing, cells.style.vertical_spacing = 0, 0
    for index = 1, 4 do
      local slot = cells.add({ type = "inventory", name = (index == 1 and "lb-slot-" or "lb-peek-") .. id .. (index == 1 and "" or ("-" .. index)),
        slots_per_row = 1, tags = { definition = id }, raise_hover_events = true,
        handle_cursor_transfer = true, handle_cursor_split = true, handle_open_item = true, handle_open_mod_item = true,
        handle_send_stack_to_trash = true, handle_send_stacks_to_trash = true })
      slot.inventory = inventory
      slot.style.width, slot.style.height = 40, 40
      slot.style.horizontally_stretchable = false
    end
  else
    local button = holder.add({ type = "sprite-button", name = "lb-slot-" .. id, sprite = design_sprite(definition), style = "slot_button",
      tags = { definition = id }, tooltip = design_tooltip(id, definition) })
    button.style.width, button.style.height = 80, 80
  end
  -- (an opaque backing over the slots, a little larger than they are so that nothing of them shows at its edges; it is pressed in while the pointer is on
  -- the icon, which shows the whole icon as hovered: see control.lua)
  local backing = holder.add({ type = "button", name = "lb-hl-" .. id, style = "lb_icon_backing", ignored_by_interaction = true })
  backing.style.width, backing.style.height = 84, 84
  backing.style.left_margin = -2
  backing.style.top_margin = -82
  local picture = shared.add_design_icon(holder, definition, 58)
  picture.style.top_margin = -71
  picture.style.left_margin = 11
  picture.ignored_by_interaction = true
  for _, child in pairs(picture.children) do
    child.ignored_by_interaction = true
  end
  return holder
end

shared.design_slot = design_slot

-- A folder as a book: a click gets its designs as a blueprint book, a right click opens it.
local function folder_slot(parent, child, size)
  local big = size == nil or size >= 80
  -- (with icons, the button and the icons over it are held together, as a design's icon is, so the same in the grid and in the list)
  local icons = folders.meta(child.path).icons
  local holder = parent
  if big and #icons > 0 then
    holder = parent.add({ type = "flow", direction = "vertical" })
    holder.style.vertical_spacing = 0
    holder.style.width = size
  end
  local button = holder.add({ type = "sprite-button", name = "lb-folder-go-" .. child.name, sprite = "item/blueprint-book",
    style = big and "blueprint_record_slot_button" or "slot_button", tooltip = folder_tooltip(child.path, child.count), tags = { path = child.path } })
  button.style.width, button.style.height = size, size
  -- The icons chosen for the folder lie over its book, small, and let every hover and click through to the button.
  if big and #icons > 0 then
    local overlay = holder.add({ type = "flow", direction = "vertical" })
    overlay.style.width, overlay.style.height = size, size
    overlay.style.horizontal_align = "center"
    overlay.style.vertical_align = "center"
    overlay.style.top_margin = -size
    overlay.style.bottom_padding = 14 -- (a few pixels up, to where the book's front is)
    gui.fill_icon_preview(overlay, icons, 50, "none", 1)
    local function ignore(element)
      element.ignored_by_interaction = true
      for _, sub in pairs(element.children) do
        ignore(sub)
      end
    end
    ignore(overlay)
  end
  return button
end

-- A design (or folder) in the icon view: the slot with its title under it, as in the game's own blueprint library.
local function icon_cell(grid, make_slot, title)
  local cell = grid.add({ type = "flow", direction = "vertical" })
  cell.style.vertical_spacing = 0
  cell.style.width = 90
  cell.style.horizontal_align = "center"
  make_slot(cell)
  local label = cell.add({ type = "label", caption = title, style = "label_under_widget" })
  label.style.width = 90
  label.style.horizontal_align = "center"
  label.style.single_line = false
  return cell
end

-- What the strip over the list says: how many designs (and folders) are in view, not in the whole library.
local function view_caption(player)
  local view = storage.lb.design_view and storage.lb.design_view[player.index] or {}
  local list = sorted_definitions(player)
  if (view.text or "") ~= "" then
    return counted(#list, "lb.designs-one", "lb.designs-many")
  end
  local folder = folders.clean(view.folder)
  local here, definitions = 0, sharing.visible_definitions(player)
  for _, entry in ipairs(list) do
    if folders.of(entry.definition) == folder then
      here = here + 1
    end
  end
  local subfolders = #folders.children(folder, definitions)
  if subfolders == 0 then
    return counted(here, "lb.designs-one", "lb.designs-many")
  end
  return { "", counted(subfolders, "lb.folders-one", "lb.folders-many"), "  ·  ", counted(here, "lb.designs-one", "lb.designs-many") }
end

-- The rows of the list: the folder being looked at, its sub folders and its designs. Filled again in place while a
-- search is typed, so the search field itself is never rebuilt and no key typed in it is lost.
local function fill_designs(scroll, player)
  scroll.clear()
  local list = sorted_definitions(player)
  local definitions = sharing.visible_definitions(player)
  local view = storage.lb.design_view and storage.lb.design_view[player.index] or {}
  if #list == 0 then
    -- (in a light frame: no text on the dark of the list)
    local box = scroll.add({ type = "frame", style = "inside_shallow_frame" })
    box.style.padding = 8
    box.style.horizontally_stretchable = true
    local empty = muted(box.add({ type = "label", caption = { "lb.no-designs" } }))
    empty.style.single_line = false
    empty.style.maximal_width = 560
  end
  -- The list is explored like a file browser: the folder being looked at, its sub folders first, then its designs. A
  -- search looks through every folder at once.
  local searching = (view.text or "") ~= ""
  local folder = searching and "" or folders.clean(view.folder)
  local steps = folders.split(folder)
  if not searching then
    -- (the way back is shown inside a folder; at the top there is nothing to go back to)
    if #steps > 0 then
      -- (the way back in a light frame of its own, as the rows are)
      local trail_box = scroll.add({ type = "frame", style = "inside_shallow_frame", direction = "horizontal" })
      trail_box.style.horizontally_stretchable = true
      trail_box.style.padding = 4
      trail_box.style.bottom_margin = 4
      local trail = trail_box.add({ type = "flow", name = "lb-folder-trail", direction = "horizontal" })
      trail.style.horizontally_stretchable = true
      trail.style.vertical_align = "center"
      trail.style.horizontal_spacing = 4
      trail.style.minimal_height = 28
      tool_button(trail, "lb-folder-go", "utility/left_arrow", { "lb.folder-up" }, { path = folders.join(steps, #steps - 1) })
      for index = 0, #steps do
        if index > 0 then
          muted(trail.add({ type = "label", caption = "›" }))
        end
        local crumb = trail.add({ type = "button", name = "lb-folder-crumb-" .. index, caption = index == 0 and { "lb.folder-root" } or steps[index],
          tags = { path = folders.join(steps, index) }, style = "list_box_item" })
        crumb.style.minimal_width = 0
        crumb.style.height = 28
        crumb.style.horizontally_stretchable = false
        crumb.enabled = index < #steps
      end
      shared.filler(trail)
      -- What can be done with this folder, in it: its designs as a book in the hand, renaming or moving it, deleting it.
      tool_button(trail, "lb-folder-book", "item/blueprint-book", { "lb.folder-book" }, { path = folder })
      tool_button(trail, "lb-folder-rename", "utility/rename_icon", { "lb.folder-rename" }, { path = folder })
      tool_button(trail, "lb-folder-delete", "utility/trash", { "lb.folder-delete" }, { path = folder })
    end
    for _, child in ipairs(folders.children(folder, definitions)) do
      do
        if view.mode ~= "grid" then
          local card = list_row(scroll)
          local line = card.add({ type = "flow", direction = "horizontal" })
          line.style.vertical_align = "center"
          line.style.horizontal_spacing = 8
          folder_slot(line, child, 80)
          local text = line.add({ type = "flow", direction = "vertical" })
          text.style.vertical_spacing = 5
          text.add({ type = "label", caption = short(child.name, 60), style = "bold_label", tooltip = child.path })
          muted(text.add({ type = "label", caption = counted(child.count, "lb.designs-one", "lb.designs-many") }))
        end
      end
    end
  end
  if view.mode == "grid" then
    -- The icons only, as in the game's blueprint library: folders first, then the designs, in rows that fill the width.
    local grid = scroll.add({ type = "table", column_count = 8 })
    grid.style.horizontal_spacing = 5
    grid.style.vertical_spacing = 5
    if not searching then
      for _, child in ipairs(folders.children(folder, definitions)) do
        icon_cell(grid, function(cell) folder_slot(cell, child, 80) end, short(child.name, 40))
      end
    end
    for _, entry in ipairs(list) do
      if searching or folders.of(entry.definition) == folder then
        icon_cell(grid, function(cell) design_icon_button(cell, entry.id, entry.definition) end, short(entry.definition.name, 40))
      end
    end
    return
  end
  for _, entry in ipairs(list) do
    local id, definition = entry.id, entry.definition
    if not searching and folders.of(definition) ~= folder then
      goto next_design
    end
    local card = list_row(scroll)

    local top = card.add({ type = "flow", direction = "horizontal" })
    -- Icon, name and counts on one line, the actions at its right end.
    top.style.vertical_align = "center"
    top.style.horizontal_spacing = 8
    design_icon_button(top, id, definition)
    local text = top.add({ type = "flow", direction = "vertical" })
    text.style.vertical_spacing = 5
    text.style.horizontally_stretchable = true
    local times = placed_count(id)
    local parts = 0
    for _ in pairs(definition.elements or {}) do
      parts = parts + 1
    end
    local container = not (times > 0) and placed_inside(id) or nil
    local facts = { "", "   [color=0.62,0.62,0.62]", counted(parts, "lb.parts-one", "lb.parts-many") }
    if searching and folders.of(definition) ~= "" then
      facts[#facts + 1] = "   (" .. folders.of(definition) .. ")"
    end
    if container then
      facts[#facts + 1] = "   ↳ " .. short(container.name, 18)
    end
    facts[#facts + 1] = "[/color]"
    local name_label = text.add({ type = "label", caption = { "", short(definition.name, 60), facts }, style = "bold_label",
      tooltip = design_tooltip(id, definition) })
    name_label.style.horizontally_stretchable = true
    if times > 0 then
      -- (the Placements tab, filtered to this design)
      local placed = top.add({ type = "button", name = "lb-show-placements", caption = { "", "×", times },
        tooltip = counted(times, "lb.show-placement-one", "lb.show-placement-many"), tags = { definition = id } })
      placed.style.minimal_width = 40
    end
    local conflicts = conflict_count(id)
    if conflicts > 0 then
      small_icon(top, "utility/warning_icon", counted(conflicts, "lb.conflict-one", "lb.conflict-many"))
      local amount = top.add({ type = "label", caption = tostring(conflicts) })
      amount.style.font_color = shared.TONE.warn
    end
    if definition.description and definition.description ~= "" then
      local note = text.add({ type = "label", caption = short(definition.description, 220), tooltip = definition.description })
      note.style.single_line = false
      note.style.maximal_width = 560
    end

    local links = {}
    for link_id, link in pairs(definition.children or {}) do
      links[#links + 1] = { id = link_id, link = link }
    end
    table.sort(links, function(a, b)
      return a.id < b.id
    end)
    -- The copies of a loop are one row: the design once, with how many times it is repeated.
    local rows, loops = {}, {}
    for _, item in ipairs(links) do
      local loop = item.link.loop
      -- (the rows of a grid of copies are one entry: the design once, with how many copies in all)
      local loop_key = loop and (loop.grid and ("g" .. loop.grid.id) or loop.id)
      if loop and loops[loop_key] then
        local row = loops[loop_key]
        row.members[#row.members + 1] = item.id
        if loop.index < row.first_index then
          row.id, row.link, row.first_index = item.id, item.link, loop.index
        end
      else
        local row = { id = item.id, link = item.link, members = { item.id }, first_index = loop and loop.index or 0, looped = loop ~= nil }
        rows[#rows + 1] = row
        if loop then
          loops[loop_key] = row
        end
      end
    end
    for _, item in ipairs(rows) do
      local child = library.read(item.link.definition)
      local row = card.add({ type = "flow", direction = "horizontal" })
      row.style.vertical_align = "center"
      row.style.horizontal_spacing = 8
      row.style.left_margin = 16
      design_slot(row, item.link.definition, child, 40)
      local caption = short(child and child.name or item.link.definition)
      if item.looped and #item.members > 1 then
        local grid = item.link.loop and item.link.loop.grid
        local times = grid and grid.rows > 1 and ((item.link.loop.count or 1) .. "×" .. grid.rows) or ("×" .. #item.members)
        caption = { "", caption, "   [color=0.62,0.62,0.62]" .. times .. "[/color]" }
      end
      row.add({ type = "label", caption = caption, tooltip = design_tooltip(item.link.definition, child) })
    end
    ::next_design::
  end
end

local function designs_tab(content, player)
  local list = sorted_definitions(player)
  local view = storage.lb.design_view and storage.lb.design_view[player.index] or {}
  local scroll = list_frame(content, function(bar)
    bar.style.vertical_align = "center"
    -- The hint for the tool is on its button; the strip only says how many designs there are.
    local count = bar.add({ type = "label", name = "lb-design-count", style = "subheader_caption_label",
      caption = view_caption(player) })
    muted(count)
    shared.filler(bar)
    -- Find a design by name or group, and the order of the list.
    bar.add({ type = "drop-down", name = "lb-design-sort", selected_index = view.sort == "placed" and 2 or view.sort == "size" and 3 or 1,
      items = { { "lb.sort-name" }, { "lb.sort-placed" }, { "lb.sort-size" } }, style = "dropdown" }).style.width = 120
    -- The two looks of the list, as in the game's blueprint library: the icons alone, or a list with names and details.
    for _, mode in ipairs({ "grid", "list" }) do
      local chosen = (view.mode or "list") == mode
      -- (the game's own icons for the two views, as its blueprint library has them)
      bar.add({ type = "sprite-button", name = "lb-view-" .. mode, sprite = mode == "grid" and "utility/grid_view" or "utility/list_view",
        style = "tool_button", tags = { mode = mode }, toggled = chosen, tooltip = { "lb.view-" .. mode .. "-tip" } })
    end
    tool_button(bar, "lb-new-folder", "item/blueprint-book", { "lb.new-folder" })
    tool_button(bar, "lb-new-design", "utility/add", { "lb.new-design" })
    tool_button(bar, "lb-exchange", "utility/import", { "lb.exchange-tip" })
    tool_button(bar, "lb-get-tool", "item/lb-selection-tool", { "", { "lb.get-tool" }, "\n", { "lb.tool-hint" } })
  end)
  scroll.name = "lb-design-list"
  fill_designs(scroll, player)
end

-- A search was typed: the list is filled again, the rest of the window stays as it is.
function gui.refresh_design_list(player)
  local frame = player.gui.screen[FRAME]
  local scroll = frame and shared.find_named(frame, "lb-design-list")[1]
  if not scroll then
    return
  end
  fill_designs(scroll, player)
  local count = shared.find_named(frame, "lb-design-count")[1]
  if count then
    count.caption = view_caption(player)
  end
end

-- The search of the main window, as typed (lower case), or nil: it filters the open tab (designs by name, placements by the name of their design,
-- the production by item and design).
local function search_of(player)
  local view = storage.lb.design_view and storage.lb.design_view[player.index]
  local text = view and view.text or ""
  if text == "" then
    return nil
  end
  return text:lower()
end

-- Whether a name answers the search (an item's name as the game keeps it, "iron-gear-wheel", answers "gear wheel" too).
local function answers(search, name)
  if not search then
    return true
  end
  name = tostring(name or ""):lower()
  return name:find(search, 1, true) ~= nil or name:gsub("%-", " "):find(search, 1, true) ~= nil
end

-- Tab: placements. Tracked placements with their conflicts and map options.

-- The part of a placement card that is the same in the tab and in the "Placements here" window:
-- its status, the parts waiting to be removed, and the decisions still open.
local function placement_body(card, instance)
  -- A removal ordered by "Use design" can still be cancelled while it waits. Each waiting part
  -- is named, whether or not the placement has other conflicts.
  for element_id in pairs(instance.pending or {}) do
    local base = instance.base[element_id]
    local row = card.add({ type = "flow", direction = "horizontal" })
    row.style.vertical_align = "center"
    row.add({ type = "label", caption = { "lb.waiting-part",
      base and entity_caption(base.name) or { "lb.a-part" } } })
    row.add({
      type = "button",
      name = "lb-keep-local",
      caption = { "lb.keep-mine" },
      tooltip = { "lb.keep-mine-tip" },
      tags = { instance = instance.id, element = element_id, choice = "local" },
    })
  end
  -- Quick ways through a pile of conflicts: take the design's version everywhere, keep what stands in the
  -- world everywhere (the conflict is then resolved), or go through them side by side.
  if #instance.conflicts > 0 then
    local bulk = card.add({ type = "flow", direction = "horizontal" })
    bulk.style.vertical_align = "center"
    local summary = bulk.add({ type = "label", caption = counted(#instance.conflicts, "lb.conflict-one", "lb.conflict-many") })
    summary.style.font_color = shared.TONE.warn
    shared.filler(bulk)
    bulk.add({ type = "button", name = "lb-resolve-all-master", caption = { "lb.accept-all" }, tooltip = { "lb.accept-all-tip" },
      tags = { instance = instance.id, choice = "master" } })
    bulk.add({ type = "button", name = "lb-resolve-all-local", caption = { "lb.keep-all" }, tooltip = { "lb.keep-all-tip" },
      tags = { instance = instance.id, choice = "local" } })
    bulk.add({ type = "button", name = "lb-merge-open", caption = { "lb.merge-open" }, tooltip = { "lb.merge-open-tip" },
      tags = { instance = instance.id } })
  end
  -- A few decisions are shown in place; a pile of them is left to the merge dialog.
  if #instance.conflicts <= 2 then
    for _, item in ipairs(instance.conflicts) do
      decision_row(card, instance, item)
    end
  else
    muted(card.add({ type = "label", caption = { "lb.use-merge" } }))
  end
end

-- The icon that says how a placement stands: a green check, or a warning with the number of conflicts.
local function placement_state(row, instance)
  if #instance.conflicts == 0 and not next(instance.pending or {}) then
    small_icon(row, "utility/check_mark_green", { "lb.up-to-date" })
  else
    small_icon(row, "utility/warning_icon")
    if #instance.conflicts > 0 then
      local amount = row.add({ type = "label", caption = tostring(#instance.conflicts) })
      amount.style.font_color = shared.TONE.warn
    end
  end
end

-- The actions of every placement row, always in the same order, as icons with their meaning on hover.
local function placement_actions(row, instance)
  -- A design with parameters has its values changed here: the first button, so that the others keep their place with or without it, and the
  -- parameters icon the design's own window has.
  if library.has_params(instance.definition) then
    tool_button(row, "lb-pp-open", "item/parameter-0", { "lb.pp-open" }, { instance = instance.id })
  end
  tool_button(row, "lb-show", "utility/center", { "lb.show" }, { instance = instance.id })
  row.add({ type = "button", name = "lb-open-def", caption = { "lb.edit-design" },
    tags = { definition = instance.definition } })
  tool_button(row, "lb-detach", "utility/close", { "lb.stop-tracking" }, { instance = instance.id })
end

local function placements_tab(content, player)
  local filter = storage.lb.filter and storage.lb.filter[player.index]
  local filter_name = filter and library.read(filter) and library.read(filter).name
  local scroll = list_frame(content, function(bar)
    bar.style.vertical_align = "center"
    if filter_name then
      bar.add({ type = "label", caption = { "lb.showing-only", filter_name }, style = "subheader_caption_label" })
      bar.add({ type = "button", name = "lb-clear-filter", caption = { "lb.show-all" } })
    end
    bar.add({
      type = "checkbox",
      name = "lb-overlay",
      caption = { "lb.show-boxes" },
      state = map.enabled(player),
    })
    shared.filler(bar)
  end)

  local all = {}
  for _, instance in ipairs(instances.sorted()) do
    local definition = library.peek(instance.definition)
    if (not filter_name or instance.definition == filter) and answers(search_of(player), definition and definition.name) then
      all[#all + 1] = instance
    end
  end
  if #all == 0 then
    -- (in a light frame: no text on the dark of the list)
    local box = scroll.add({ type = "frame", style = "inside_shallow_frame" })
    box.style.padding = 8
    box.style.horizontally_stretchable = true
    local empty = muted(box.add({ type = "label", caption = { "lb.no-placements" } }))
    empty.style.single_line = false
    empty.style.maximal_width = 560
  end
  local definitions = library.read_all()
  for _, instance in ipairs(all) do
    local definition = definitions[instance.definition]
    local card = list_row(scroll)
    local top_row = card.add({ type = "flow", direction = "horizontal" })
    top_row.style.vertical_align = "center"
    top_row.style.horizontal_spacing = 8
    shared.add_design_icon(top_row, definition, 32)
    top_row.add({ type = "label", caption = short(definition and definition.name or "?"), style = "caption_label",
      tooltip = definition and definition.name })
    muted(top_row.add({ type = "label", caption = { "lb.at-short", instance.anchor.x, instance.anchor.y } }))
    placement_state(top_row, instance)
    shared.filler(top_row)
    placement_actions(top_row, instance)
    placement_body(card, instance)
  end
end

-- Rebuilds the main window for each player who has it open, so periodic changes (a finished
-- sweep, a replacement that was placed) show there without the player reopening it.
-- A window that is being dragged is not built again under the hand (the drag would stop and the window jump back): its refresh waits until it is let go.
local DRAG_QUIET = 30

local function being_dragged(player)
  local at = storage.lb.dragged and storage.lb.dragged[player.index]
  return at ~= nil and game.tick - at < DRAG_QUIET
end

function gui.refresh_open()
  for _, player in pairs(game.players) do
    -- A window on top (a confirmation, say) is not covered by a refresh of the main window.
    local top = storage.lb.top and storage.lb.top[player.index]
    if player.connected then
      if top == PANEL then
        gui.refresh_panel(player)
      elseif (top == nil or top == FRAME) and player.gui.screen[FRAME] then
        if being_dragged(player) then
          storage.lb.refresh_deferred = true
        else
          gui.refresh_main(player)
        end
      end
    end
  end
end

-- The refresh that waited for a drag to end, now that it has.
function gui.flush_deferred_refresh()
  if not storage.lb.refresh_deferred then
    return
  end
  for _, player in pairs(game.connected_players) do
    if being_dragged(player) then
      return
    end
  end
  storage.lb.refresh_deferred = nil
  gui.refresh_open()
end

-- An item or fluid as its icon and its name.
local function item_label(type_name, name)
  local prototype = prototypes[type_name] and prototypes[type_name][name]
  return { "", "[" .. type_name .. "=" .. name .. "] ", prototype and prototype.localised_name or name }
end

-- Seconds each rate unit button stands for, shared by the production tab and the rates panel.
local RATE_UNITS = { second = 1, minute = 60, hour = 3600 }

-- Tab: production. What all the placements make and use together, from the designs they are made of.

local function production_number(amount)
  if amount >= 1000 then
    return string.format("%.1fk", amount / 1000)
  elseif amount >= 100 then
    return string.format("%d", math.floor(amount + 0.5))
  elseif amount >= 10 then
    return string.format("%.1f", amount)
  elseif amount > 0 then
    return string.format("%.2f", amount)
  end
  return "0"
end

local function power_text(watts)
  if watts >= 1e9 then
    return string.format("%.2f GW", watts / 1e9)
  elseif watts >= 1e6 then
    return string.format("%.2f MW", watts / 1e6)
  end
  return string.format("%.0f kW", watts / 1e3)
end

local UNIT_SUFFIX = { second = "/s", minute = "/min", hour = "/h" }
local EPSILON = 1e-6

-- An item or fluid as rich text, and its name.
local function item_text(type_name, name)
  return "[" .. type_name .. "=" .. name .. "]"
end
local function item_name(type_name, name)
  local prototype = prototypes[type_name] and prototypes[type_name][name]
  return prototype and prototype.localised_name or name
end

-- What a placed design makes ("produced") or uses ("consumed") of an item, or of electric power (key "power"), all its placements together, a second.
local function design_rate(entry, key, side)
  if key == "power" then
    return ((side == "produced" and entry.power_made or entry.power_used) or 0) * entry.count
  end
  return (entry.flows[side][key] or 0) * entry.count
end

-- The fastest belt the force can make, and how many items a second it carries on both lanes (for "how many belts of it").
local function best_belt(force)
  local best, speed = nil, 0
  for name, prototype in pairs(prototypes.get_entity_filtered({ { filter = "type", type = "transport-belt" } })) do
    local recipe = force and force.recipes[name]
    if recipe and recipe.enabled and (prototype.belt_speed or 0) > speed then
      best, speed = name, prototype.belt_speed
    end
  end
  if not best then
    best, speed = "transport-belt", prototypes.entity["transport-belt"] and prototypes.entity["transport-belt"].belt_speed or 0.03125
  end
  -- (a belt moves belt_speed tiles a tick, with four items a tile on each of its two lanes)
  return best, speed * 60 * 8
end

-- A rate as the tab shows it: in the chosen unit (a second, a minute, an hour), or as full belts of the best belt for an item when belts are
-- chosen (a fluid stays a second then); electric power always in watts.
local function amount_text(view, row, rate)
  if row.type == "power" then
    return power_text(rate)
  elseif view.belts and row.type == "item" then
    local count = rate / view.belt.rate
    return string.format(count >= 10 and "%.0f" or (count >= 1 and "%.1f" or "%.2f"), count)
  elseif view.belts then
    return production_number(rate) .. "/s"
  end
  return production_number(rate * view.factor)
end

local function row_name(row)
  if row.type == "power" then
    return { "lb.production-power" }
  end
  return item_name(row.type, row.name)
end

local function row_sprite(row)
  return row.type == "power" and "tooltip-category-electricity" or (row.type .. "/" .. row.name)
end

-- The number a slot of the production tab shows: the balance in the chosen unit (full belts of an item when belts are chosen, watts for power).
local function slot_number(view, row, rate)
  if row.type == "power" then
    return rate
  elseif view.belts and row.type == "item" then
    return rate / view.belt.rate
  elseif view.belts then
    return rate
  end
  return rate * view.factor
end

-- One group of items (what has to be brought in, what is left over, what is made and used inside), in a light frame with its heading: each item
-- a slot coloured by its balance, with the balance on it, its name over a bar of how much of it is missing (or left over), and what is made and
-- used of it. A click on an item shows where it is made and used.
local function item_group(parent, title, hint, rows, view, selected, number)
  if #rows == 0 then
    return
  end
  local card = parent.add({ type = "frame", style = "inside_shallow_frame", direction = "vertical" })
  card.style.horizontally_stretchable = true
  card.style.padding = 8
  card.style.bottom_margin = 8
  local head = card.add({ type = "flow", direction = "horizontal" })
  head.style.vertical_align = "center"
  head.add({ type = "label", caption = { title }, style = "caption_label" })
  muted(head.add({ type = "label", caption = "(" .. #rows .. ")" }))
  shared.filler(head)
  muted(head.add({ type = "label", caption = { hint } }))
  local list = card.add({ type = "table", column_count = 4, draw_horizontal_lines = true })
  list.style.horizontally_stretchable = true
  list.style.horizontal_spacing = 8
  list.style.vertical_spacing = 2
  list.style.top_margin = 4
  list.style.column_alignments[3] = "right"
  list.style.column_alignments[4] = "right"
  for index, heading in ipairs({ "", "lb.col-item", "lb.col-made", "lb.col-used" }) do
    local label = muted(list.add({ type = "label", caption = heading ~= "" and { heading } or "" }))
    label.style.font = "default-small-semibold"
    if index >= 3 then
      label.style.horizontal_align = "right"
      label.style.minimal_width = 72
    end
  end
  for position, row in ipairs(rows) do
    local is_selected = selected == row.key
    local tags = { key = row.key }
    local short_of = row.balance < -EPSILON
    local over = row.balance > EPSILON
    local sign = over and "+" or (short_of and "−" or "")
    local balance_text = (row.unknown and math.abs(row.balance) <= EPSILON) and "?" or (sign .. amount_text(view, row, math.abs(row.balance)))
    local slot = list.add({ type = "sprite-button", name = "lb-prod-item-" .. number .. "-" .. position, sprite = row_sprite(row),
      style = short_of and "red_slot" or (over and "green_slot" or "slot_button"), tags = tags, toggled = is_selected,
      number = math.abs(row.balance) > EPSILON and slot_number(view, row, math.abs(row.balance)) or nil,
      tooltip = { "", "[font=default-semibold]", row_name(row), "[/font]  ", balance_text, "\n", { "lb.production-item-click" } } })
    slot.style.size = 40
    local middle = list.add({ type = "flow", name = "lb-prod-itemname-" .. number .. "-" .. position, direction = "vertical", tags = tags })
    middle.style.vertical_spacing = 2
    middle.style.horizontally_stretchable = true
    local name_row = middle.add({ type = "flow", direction = "horizontal" })
    name_row.ignored_by_interaction = true
    local name = name_row.add({ type = "label", caption = row_name(row) })
    name.style.minimal_width = 120
    if is_selected then
      name.style.font = "default-bold"
      name.style.font_color = { r = 1, g = 0.9, b = 0.75 }
    end
    shared.filler(name_row)
    local net = name_row.add({ type = "label", caption = balance_text, style = "caption_label" })
    net.style.font_color = short_of and shared.TONE.error or (over and { r = 0.55, g = 0.9, b = 0.45 } or shared.TONE.muted)
    -- (how much of what is used is missing, or how much of what is made is left over)
    local base = short_of and row.consumed or row.produced
    local share = base > EPSILON and math.min(1, math.abs(row.balance) / base) or (short_of and 1 or 0)
    local bar = middle.add({ type = "progressbar", value = share })
    bar.ignored_by_interaction = true
    bar.style.horizontally_stretchable = true
    bar.style.height = 6
    bar.style.bar_width = 6
    bar.style.color = short_of and { r = 0.89, g = 0.37, b = 0.31 } or (over and { r = 0.45, g = 0.8, b = 0.4 } or { r = 0.5, g = 0.5, b = 0.5 })
    local made = muted(list.add({ type = "label", caption = row.produced > EPSILON and amount_text(view, row, row.produced) or "–" }))
    local used = muted(list.add({ type = "label", caption = row.unknown and row.consumed <= EPSILON and "?"
      or (row.consumed > EPSILON and amount_text(view, row, row.consumed) or "–") }))
    for _, cell in ipairs({ made, used }) do
      cell.style.minimal_width = 72
      cell.style.horizontal_align = "right"
    end
  end
end

-- What a design gives out (see production.totals), the most first.
local function outputs_of(flows)
  local list = {}
  for key, rate in pairs(flows.produced) do
    if rate > EPSILON then
      local type_name, name = key:match("^(%w+)/(.+)$")
      list[#list + 1] = { type = type_name, name = name, rate = rate }
    end
  end
  table.sort(list, function(x, y)
    return x.rate > y.rate
  end)
  return list
end

-- One placed design on the right, as a button clicked anywhere on it (it then shows only what that design makes and uses): its picture, its name
-- and how often it is placed, its machines and power, and what it gives out.
local function design_card(parent, entry, chosen, view)
  local card = parent.add({ type = "button", name = "lb-prod-design-" .. entry.key, style = "list_box_item", tags = { key = entry.key },
    toggled = chosen, tooltip = { chosen and "lb.production-show-all" or "lb.production-show-one" } })
  card.style.horizontally_stretchable = true
  -- (as high as what is on it: a button does not grow with what it holds, so the lines it shows are counted)
  local outputs_shown = #outputs_of(entry.flows) > 0 or (entry.power_made or 0) > 0
  card.style.height = 12 + 22 + 20 + (entry.source == "full" and 18 or 0) + (outputs_shown and 24 or 0)
  card.style.padding = 6
  card.style.bottom_margin = 2
  local inside = card.add({ type = "flow", direction = "horizontal" })
  inside.ignored_by_interaction = true
  inside.style.vertical_align = "center"
  local picture = inside.add({ type = "sprite", sprite = design_sprite(library.peek(entry.id)) })
  picture.style.size = 36
  picture.style.stretch_image_to_widget_size = true
  local text = inside.add({ type = "flow", direction = "vertical" })
  text.style.vertical_spacing = 0
  text.style.left_margin = 6
  local top = text.add({ type = "flow", direction = "horizontal" })
  top.add({ type = "label", caption = short(entry.name, 24), style = "caption_label" })
  muted(top.add({ type = "label", caption = "×" .. entry.count }))
  if entry.label then
    -- (these placements work on something else than the design was worked out with: their figures are read for that, see production.translation)
    top.add({ type = "label", caption = { "lb.production-on", entry.label } }).style.left_margin = 4
  end
  muted(text.add({ type = "label", caption = { "lb.production-design-line", tostring(entry.figures.machines * entry.count),
    power_text((entry.power_used or entry.figures.power) * entry.count) } }))
  if entry.source == "full" then
    -- (no figures of the editor yet: its machines at full speed, which says nothing of furnaces, whose recipe comes from what they are given)
    local note = text.add({ type = "label", caption = { "lb.production-full-speed" } })
    note.style.maximal_width = 220
    note.style.font = "default-small"
    note.style.font_color = shared.TONE.warn
  end
  local outputs = outputs_of(entry.flows)
  if #outputs > 0 or (entry.power_made or 0) > 0 then
    local icons = text.add({ type = "flow", direction = "horizontal" })
    icons.style.horizontal_spacing = 2
    icons.style.top_margin = 2
    if (entry.power_made or 0) > 0 then
      local sprite = icons.add({ type = "sprite", sprite = "tooltip-category-electricity" })
      sprite.style.size = 20
      sprite.style.stretch_image_to_widget_size = true
    end
    for index, output in ipairs(outputs) do
      if index > 7 then
        muted(icons.add({ type = "label", caption = "+" .. (#outputs - 7) }))
        break
      end
      local sprite = icons.add({ type = "sprite", sprite = output.type .. "/" .. output.name })
      sprite.style.size = 20
      sprite.style.stretch_image_to_widget_size = true
    end
  end
end

-- The right side when an item is chosen: where it is made and where it is used, design by design, with each one's share.
local function item_detail(parent, row, designs, view)
  parent = parent.add({ type = "frame", style = "inside_shallow_frame", direction = "vertical" })
  parent.style.horizontally_stretchable = true
  parent.style.padding = 8
  local head = parent.add({ type = "flow", direction = "horizontal" })
  head.style.vertical_align = "center"
  head.style.top_margin = 4
  local icon = head.add({ type = "sprite", sprite = row_sprite(row) })
  icon.style.size = 24
  icon.style.stretch_image_to_widget_size = true
  head.add({ type = "label", caption = row_name(row), style = "caption_label" })
  shared.filler(head)
  head.add({ type = "sprite-button", name = "lb-prod-item-close", sprite = "utility/close", style = "mini_button_aligned_to_text_vertically_when_centered",
    tooltip = { "lb.production-item-close" } })
  for _, side in ipairs({ { "produced", "lb.production-made-by", row.produced }, { "consumed", "lb.production-used-by", row.consumed } }) do
    local entries = {}
    for _, entry in ipairs(designs) do
      local rate = design_rate(entry, row.key, side[1])
      local unknown = side[1] == "consumed" and entry.flows.unknown and entry.flows.unknown[row.key]
      if rate > EPSILON or unknown then
        entries[#entries + 1] = { entry = entry, rate = rate, unknown = unknown }
      end
    end
    table.sort(entries, function(x, y)
      return x.rate > y.rate
    end)
    local title = parent.add({ type = "flow", direction = "horizontal" })
    title.style.top_margin = 6
    title.add({ type = "label", caption = { side[2] }, style = "caption_label" })
    shared.filler(title)
    muted(title.add({ type = "label", caption = side[3] > EPSILON and amount_text(view, row, side[3]) or "–" }))
    local card = parent.add({ type = "flow", direction = "vertical" })
    card.style.horizontally_stretchable = true
    card.style.vertical_spacing = 4
    if #entries == 0 then
      muted(card.add({ type = "label", caption = { "lb.production-item-none" } }))
    end
    for _, item in ipairs(entries) do
      local line = card.add({ type = "flow", direction = "horizontal" })
      line.style.vertical_align = "center"
      local button = line.add({ type = "sprite-button", name = "lb-prod-design-" .. item.entry.key, sprite = design_sprite(library.peek(item.entry.id)),
        style = "slot_button", tags = { key = item.entry.key }, tooltip = { "lb.production-show-one" } })
      button.style.size = 28
      local text = line.add({ type = "flow", direction = "vertical" })
      text.style.vertical_spacing = 0
      local top = text.add({ type = "flow", direction = "horizontal" })
      top.add({ type = "label", caption = short(item.entry.name, 18), tooltip = item.entry.name })
      muted(top.add({ type = "label", caption = "×" .. item.entry.count }))
      local share = side[3] > EPSILON and item.rate / side[3] or 0
      local bar = text.add({ type = "progressbar", value = math.min(1, share) })
      bar.style.width = 150
      bar.style.height = 6
      bar.style.bar_width = 6
      bar.style.color = side[1] == "produced" and { r = 0.45, g = 0.8, b = 0.4 } or { r = 0.93, g = 0.6, b = 0.3 }
      shared.filler(line)
      line.add({ type = "label", caption = item.unknown and item.rate <= EPSILON and "?" or amount_text(view, row, item.rate), style = "caption_label" })
    end
  end
end

local function production_tab(content, player)
  local totals = production.totals()
  -- (the tab's own unit: a second, a minute, an hour, or full belts)
  local unit = (storage.lb.prod_unit and storage.lb.prod_unit[player.index]) or (storage.lb.rate_unit and storage.lb.rate_unit[player.index]) or "minute"
  local belt_name, belt_rate = best_belt(player.force)
  local view = { belts = unit == "belts", factor = RATE_UNITS[unit] or 1, suffix = UNIT_SUFFIX[unit] or "/s", belt = { name = belt_name, rate = belt_rate } }

  if totals.placements == 0 then
    -- (in the same frame as the lists of the other tabs, so the window keeps its size)
    local scroll = list_frame(content)
    local box = scroll.add({ type = "frame", style = "inside_shallow_frame" })
    box.style.padding = 8
    box.style.horizontally_stretchable = true
    local empty = muted(box.add({ type = "label", caption = { "lb.production-empty" } }))
    empty.style.single_line = false
    empty.style.maximal_width = 560
    return
  end

  -- A design chosen on the right: only what its placements make and use. (One no longer placed is forgotten.)
  local filters = storage.lb.prod_filter or {}
  local chosen
  for _, entry in ipairs(totals.designs) do
    if entry.key == filters[player.index] then
      chosen = entry
    end
  end
  local rows
  local power_used, power_made = totals.power, totals.power_made
  if chosen then
    local scaled = { produced = {}, consumed = {} }
    for side, list in pairs({ produced = chosen.flows.produced, consumed = chosen.flows.consumed }) do
      for key, rate in pairs(list) do
        scaled[side][key] = rate * chosen.count
      end
    end
    scaled.unknown = chosen.flows.unknown
    rows = production.rows(scaled)
    power_used = (chosen.power_used or chosen.figures.power) * chosen.count
    power_made = (chosen.power_made or 0) * chosen.count
  else
    rows = production.rows(totals)
  end
  -- Electric power is one of the rows: made by the placements that have generators, used by all.
  if power_used > EPSILON or power_made > EPSILON then
    rows[#rows + 1] = { key = "power", type = "power", name = "electricity", produced = power_made, consumed = power_used, balance = power_made - power_used }
  end
  local brought, delivered, inside = {}, {}, {}
  local search = search_of(player)
  local selected = storage.lb.prod_item and storage.lb.prod_item[player.index]
  local selected_row
  for _, row in ipairs(rows) do
    if row.key == selected then
      selected_row = row
    end
    local searched = row.type == "power" and (answers(search, "power") or answers(search, "electricity")) or answers(search, row.name)
    if not searched then
      -- (left out by the search)
    elseif row.balance < -EPSILON or row.unknown then
      brought[#brought + 1] = row
    elseif row.balance > EPSILON then
      delivered[#delivered + 1] = row
    else
      inside[#inside + 1] = row
    end
  end
  table.sort(brought, function(x, y)
    return x.balance < y.balance
  end)
  -- (left over: the most first)
  table.sort(delivered, function(x, y)
    return x.balance > y.balance
  end)

  local scroll = list_frame(content, function(bar)
    bar.style.vertical_align = "center"
    local summary = bar.add({ type = "label", style = "subheader_caption_label", caption = { "lb.production-summary", tostring(totals.placements),
      tostring(#totals.designs), tostring(totals.machines), power_text(totals.power) } })
    summary.style.left_margin = 4
    -- (it gives way to the buttons when the window is narrow: they were pushed out of it)
    summary.style.horizontally_squashable = true
    if totals.conflicts > 0 then
      local warn = bar.add({ type = "label", caption = { "lb.production-conflicts", tostring(totals.conflicts) } })
      warn.style.font_color = shared.TONE.warn
      warn.style.left_margin = 12
    end
    shared.filler(bar)
    local info = bar.add({ type = "label", caption = "[img=info]", tooltip = { "lb.production-source-tooltip" } })
    info.style.right_margin = 6
    for _, choice in ipairs({ { "second", { "lb.unit-second" } }, { "minute", { "lb.unit-minute" } }, { "hour", { "lb.unit-hour" } },
        { "belts", "[entity=" .. belt_name .. "]", { "lb.unit-belts-tooltip", "[entity=" .. belt_name .. "]", { "entity-name." .. belt_name } } } }) do
      local button = bar.add({ type = "button", name = "lb-prod-unit-" .. choice[1], caption = choice[2], tooltip = choice[3],
        style = "tool_button", tags = { unit = choice[1] }, toggled = unit == choice[1] })
      button.style.minimal_width = 36
      button.style.horizontal_align = "center"
    end
  end)

  local columns = scroll.add({ type = "flow", direction = "horizontal" })
  columns.style.horizontal_spacing = 12
  local left = columns.add({ type = "flow", direction = "vertical" })
  left.style.horizontally_stretchable = true
  left.style.vertical_spacing = 2
  if chosen then
    local note = left.add({ type = "frame", style = "inside_shallow_frame", direction = "horizontal" })
    note.style.horizontally_stretchable = true
    note.style.padding = 8
    note.style.vertical_align = "center"
    note.style.bottom_margin = 4
    note.add({ type = "label", caption = { "lb.production-only", chosen.name, tostring(chosen.count) } }).style.font_color = shared.TONE.warn
    local clear = note.add({ type = "sprite-button", name = "lb-prod-show-all", sprite = "utility/close", tooltip = { "lb.production-show-all" },
      style = "mini_button_aligned_to_text_vertically_when_centered" })
    clear.style.left_margin = 6
  end
  item_group(left, "lb.production-brought-in", "lb.production-brought-in-hint", brought, view, selected, 1)
  item_group(left, "lb.production-delivered", "lb.production-delivered-hint", delivered, view, selected, 2)
  item_group(left, "lb.production-inside", "lb.production-inside-hint", inside, view, selected, 3)

  local right = columns.add({ type = "flow", direction = "vertical" })
  right.style.width = 300
  right.style.vertical_spacing = 4
  if selected_row then
    item_detail(right, selected_row, totals.designs, view)
    return
  end
  local panel = right.add({ type = "frame", style = "inside_shallow_frame", direction = "vertical" })
  panel.style.horizontally_stretchable = true
  panel.style.padding = 8
  local head = panel.add({ type = "label", caption = { "lb.production-designs" }, style = "caption_label" })
  head.style.top_margin = 4
  local designs = {}
  for _, entry in ipairs(totals.designs) do
    designs[#designs + 1] = entry
  end
  table.sort(designs, function(x, y)
    if x.count ~= y.count then
      return x.count > y.count
    end
    return x.name < y.name
  end)
  for _, entry in ipairs(designs) do
    if answers(search, entry.name) or chosen == entry then
      design_card(panel, entry, chosen == entry, view)
    end
  end
end

-- The open tab of the main window built again in place (the search changed): the window, and the search field the player types in, stay.
function gui.refresh_open_tab(player)
  local frame = player.gui.screen[FRAME]
  local tabs = frame and shared.find_named(frame, "lb-tabs")[1]
  if not tabs then
    return
  end
  local index = tabs.selected_tab_index or 1
  if index == 1 then
    gui.refresh_design_list(player)
    return
  end
  local content = tabs.tabs[index] and tabs.tabs[index].content
  if not content then
    return
  end
  content.clear()
  if index == 2 then
    placements_tab(content, player)
  else
    production_tab(content, player)
  end
end

shared.design_sprite = design_sprite
shared.list_frame = list_frame
shared.list_row = list_row
shared.short = short
shared.muted = muted
shared.designs_tab = designs_tab
shared.placement_body = placement_body
shared.placement_actions = placement_actions
shared.placements_tab = placements_tab
shared.item_label = item_label
shared.RATE_UNITS = RATE_UNITS
shared.production_tab = production_tab
