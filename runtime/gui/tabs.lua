local shared = require("runtime.gui.shared")
-- The name of a fact in a design's tooltip ("Folder", "Size"), as the game writes the names of an entity's properties in its tooltips: semibold, in
-- the text's own colour (closed with [/font]).
local FACT = "[font=default-semibold]"
local instances, library, map, exchange, gui, counted = shared.instances, shared.library, shared.map, shared.exchange, shared.gui, shared.counted
local FRAME, PANEL, entity_caption, tool_button, decision_row = shared.FRAME, shared.PANEL, shared.entity_caption, shared.tool_button, shared.decision_row
local sorted_definitions, placed_count, placed_inside, conflict_count = shared.sorted_definitions, shared.placed_count, shared.placed_inside, shared.conflict_count
local folders = require("runtime.library.folders")
local sharing = require("runtime.library.sharing")
local grid_order = require("runtime.library.grid_order")
local design_sprite, list_frame, list_row, short, muted = shared.design_sprite, shared.list_frame, shared.list_row, shared.short, shared.muted
local search_of, answers = shared.search_of, shared.answers

-- Tab: designs. Each design is a card with its name, its status, and what it contains.





-- A small status icon at the size of a line of text (Factorio's own icons are drawn large by default).
local function small_icon(parent, sprite, tooltip)
  local icon = parent.add({ type = "sprite", sprite = sprite, tooltip = tooltip })
  icon.style.size = 18
  icon.style.stretch_image_to_widget_size = true
  return icon
end


-- The tooltip of a design: its name, what it says about itself, how big it is, what it is made of (as the game's own icons), what is inside it
-- and where it is used. (A tooltip cannot hold a picture of the design: the text is what there is room for.)
-- How many parts a blueprint places, those of the blueprints inside it included, with their default values: a block of 800 parts made only of
-- blueprints inside showed as "0 parts". (`seen`: counts already made during one redraw, by id; `active`: the ids being counted, against loops)
local expand = require("core.expand")
local params = require("core.params")
local function total_parts(definitions, id, seen, active)
  if seen[id] then
    return seen[id]
  end
  local definition = definitions[id]
  if not definition or active[id] then
    return 0
  end
  active[id] = true
  local total = 0
  for _ in pairs(definition.elements or {}) do
    total = total + 1
  end
  if next(definition.children or {}) then
    local ok, links = pcall(function()
      return expand.child_links(definitions, definition, params.values(definition, nil, definitions), nil, active)
    end)
    for _, entry in ipairs(ok and links or {}) do
      total = total + total_parts(definitions, entry.child_id, seen, active)
    end
  end
  active[id] = nil
  seen[id] = total
  return total
end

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
    add(plain_text(definition.description:sub(1, 400)))
  end
  local folder = folders.of(definition)
  if folder ~= "" then
    add(FACT, { "lb.tt-folder" }, "[/font] ", plain_text(folder))
  end
  -- With several players: whose the design is, and whether the others see it.
  if sharing.enforced() and sharing.owner(id) ~= nil then
    if sharing.is_shared(id) then
      add(FACT, { "lb.tt-shared-by" }, "[/font] ", plain_text(sharing.owner_name(id)))
    else
      add(FACT, { "lb.tt-private" }, "[/font]")
    end
  end
  -- Size, and the parts by kind.
  local counts, total, left, top, right, bottom = {}, 0, math.huge, math.huge, -math.huge, -math.huge
  for _, element in pairs(definition.elements or {}) do
    total = total + 1
    counts[element.name] = (counts[element.name] or 0) + 1
    local position = element.position
    if position then
      -- (the tiles each part covers, turned with it, as the editor's box measures them: from the centres alone a blueprint of 7 × 6 was 7 × 4)
      local prototype = prototypes.entity[element.name]
      local box = prototype and prototype.collision_box
      local half_x, half_y = 0.5, 0.5
      if box then
        half_x, half_y = math.max(0.5, (box.right_bottom.x - box.left_top.x) / 2), math.max(0.5, (box.right_bottom.y - box.left_top.y) / 2)
        if (element.direction or 0) % 8 == 4 then
          half_x, half_y = half_y, half_x
        end
      end
      left, top = math.min(left, math.floor(position.x - half_x + 0.05)), math.min(top, math.floor(position.y - half_y + 0.05))
      right, bottom = math.max(right, math.ceil(position.x + half_x - 0.05)), math.max(bottom, math.ceil(position.y + half_y - 0.05))
    end
  end
  if total > 0 and left ~= math.huge then
    add(FACT, { "lb.tt-size" }, "[/font] ", right - left, " × ", bottom - top, " ", { "lb.tt-tiles" },
      "   " .. FACT, { "lb.tt-parts" }, "[/font] ", total_parts(storage.lb.definitions, id, {}, {}))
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
    local row = { "", FACT, { "lb.tt-contains" }, "[/font] " }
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
    add(FACT, { "lb.tt-placed" }, "[/font] ", times)
  else
    local container = placed_inside(id)
    if container then
      add(FACT, { "lb.tt-used-in" }, "[/font] ", plain_text(container.name))
    end
  end
  add(shared.tone_text("muted"), { "lb.tt-hint" }, "[/color]")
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
-- it) on the game's blueprint-library slot. A click gets the blueprint, a right click edits the design. (Not smaller:
-- the game's slots under it, which give its tooltip and take its clicks, are 40 at the least, four of them 80.)
local function design_icon_button(parent, id, definition, size)
  size = size or 80
  local half = size / 2
  local inventory = library.mirror_inventory(id)
  local holder = parent.add({ type = "flow", direction = "vertical" })
  holder.style.vertical_spacing = 0
  holder.style.width, holder.style.height = size, size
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
      slot.style.width, slot.style.height = half, half
      slot.style.horizontally_stretchable = false
    end
  else
    local button = holder.add({ type = "sprite-button", name = "lb-slot-" .. id, sprite = design_sprite(definition), style = "blueprint_record_slot_button",
      tags = { definition = id }, tooltip = design_tooltip(id, definition) })
    button.style.width, button.style.height = size, size
  end
  -- (an opaque backing over the slots, a little larger than they are so that nothing of them shows at its edges; it is pressed in while the pointer is on
  -- the icon, which shows the whole icon as hovered: see control.lua)
  local backing = holder.add({ type = "button", name = "lb-hl-" .. id, style = "lb_icon_backing", ignored_by_interaction = true })
  backing.style.width, backing.style.height = size + 4, size + 4
  backing.style.left_margin = -2
  backing.style.top_margin = -(size + 2)
  local picture_size = math.floor(size * 0.725 + 0.5)
  local inset = math.floor((size - picture_size) / 2)
  local picture = shared.add_design_icon(holder, definition, picture_size)
  picture.style.top_margin = -(size + 2) + inset
  picture.style.left_margin = inset
  picture.ignored_by_interaction = true
  for _, child in pairs(picture.children) do
    child.ignored_by_interaction = true
  end
  return holder
end

shared.design_slot = design_slot

-- A folder as a book: a click gets its designs as a blueprint book, a right click opens it.
local function folder_slot(parent, child, size)
  local big = size == nil or size >= 64
  -- (with icons, the button and the icons over it are held together, as a design's icon is, so the same in the grid and in the list)
  local icons = folders.meta(child.path).icons
  local holder = parent
  if big and #icons > 0 then
    holder = parent.add({ type = "flow", direction = "vertical" })
    holder.style.vertical_spacing = 0
    holder.style.width = size
  end
  local button = holder.add({ type = "sprite-button", name = "lb-folder-go-" .. child.name, sprite = "item/blueprint-book",
    style = big and "blueprint_record_slot_button" or "slot_button_in_shallow_frame", tooltip = folder_tooltip(child.path, child.count), tags = { path = child.path } })
  button.style.width, button.style.height = size, size
  -- The icons chosen for the folder lie over its book, small, and let every hover and click through to the button.
  if big and #icons > 0 then
    local overlay = holder.add({ type = "flow", direction = "vertical" })
    overlay.style.width, overlay.style.height = size, size
    overlay.style.horizontal_align = "center"
    overlay.style.vertical_align = "center"
    overlay.style.top_margin = -size
    overlay.style.bottom_padding = math.floor(size * 0.175) -- (a few pixels up, to where the book's front is)
    gui.fill_icon_preview(overlay, icons, math.floor(size * 0.625), "none", 1)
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
  -- (a gap under the icon: the style's own margin drew the name against it)
  label.style.top_margin = 4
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
    -- (on a raised box as the rows: no text on the dark of the list)
    shared.list_note(scroll, { "lb.no-designs" })
  end
  -- The list is explored like a file browser: the folder being looked at, its sub folders first, then its designs. A
  -- search looks through every folder at once.
  local searching = (view.text or "") ~= ""
  local folder = searching and "" or folders.clean(view.folder)
  local steps = folders.split(folder)
  if not searching then
    -- (the way back is shown inside a folder; at the top there is nothing to go back to)
    if #steps > 0 then
      -- (the way back on a raised box of its own, as the rows are)
      local trail_box = scroll.add({ type = "frame", style = "shallow_frame", direction = "horizontal" })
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
          local line = shared.row(card)
          folder_slot(line, child, 80)
          local text = line.add({ type = "flow", direction = "vertical" })
          text.style.vertical_spacing = 4
          text.add({ type = "label", caption = short(child.name, 60), style = "bold_label", tooltip = child.path })
          muted(text.add({ type = "label", caption = counted(child.count, "lb.designs-one", "lb.designs-many") }))
        end
      end
    end
  end
  if view.mode == "grid" then
    -- The icons only, as in the game's blueprint library: folders first, then the designs, in rows that fill the width.
    local function new_grid()
      local grid = scroll.add({ type = "table", column_count = grid_order.COLUMNS })
      grid.style.horizontal_spacing = 4
      grid.style.vertical_spacing = 4
      return grid
    end
    if searching then
      local grid = new_grid()
      for _, entry in ipairs(list) do
        icon_cell(grid, function(cell) design_icon_button(cell, entry.id, entry.definition) end, short(entry.definition.name, 40))
      end
      return
    end
    -- Folders and designs each in a slot of their own, where a player put them, with the empty slots between; whole rows, and always the slot
    -- after the last one taken (somewhere to put one more). What is in the player's hand leaves a hand in its slot, as the game's library does.
    -- (Taking the slots the first time: the folders first, then the designs, each by name.)
    local entries, here = {}, {}
    for _, child in ipairs(folders.children(folder, definitions)) do
      local key = grid_order.folder_key(child.name)
      entries[#entries + 1] = { id = key, folder = child }
    end
    local designs = {}
    for _, entry in ipairs(list) do
      if folders.of(entry.definition) == folder then
        designs[#designs + 1] = { id = entry.id, definition = entry.definition }
      end
    end
    table.sort(designs, function(a, b)
      local an, bn = tostring(a.definition.name):lower(), tostring(b.definition.name):lower()
      return an ~= bn and an < bn or (an == bn and a.id < b.id)
    end)
    for _, entry in ipairs(designs) do
      entries[#entries + 1] = entry
    end
    for _, entry in ipairs(entries) do
      here[entry.id] = entry
    end
    local all = library.read_all()
    local by_slot, last, taken = grid_order.layout(folder, entries, function(id)
      return all[id] ~= nil and folders.of(all[id]) == folder
    end)
    local hand = grid_order.hand(player)
    local grid = new_grid()
    for slot = 1, grid_order.slot_count(last) do
      local key = by_slot[slot]
      local entry = key and here[key]
      local title = entry and short(entry.folder and entry.folder.name or entry.definition.name, 40) or ""
      if entry and hand and hand.key == key and hand.folder == folder then
        icon_cell(grid, function(cell)
          local button = cell.add({ type = "sprite-button", name = "lb-grid-hand", sprite = "utility/hand", style = "lb_grid_slot",
            tooltip = { "lb.grid-hand-tip" }, tags = { slot = slot } })
          button.style.width, button.style.height = 80, 80
        end, title)
      elseif entry and entry.folder then
        icon_cell(grid, function(cell) folder_slot(cell, entry.folder, 80) end, title)
      elseif entry then
        icon_cell(grid, function(cell) design_icon_button(cell, entry.id, entry.definition) end, title)
      else
        -- (an empty slot, or the slot of another player's blueprint that this player does not see: nothing to show, and nothing put there)
        icon_cell(grid, function(cell)
          local button = cell.add({ type = "sprite-button", name = "lb-grid-empty-" .. slot, style = "lb_grid_slot", tags = { slot = slot } })
          button.style.width, button.style.height = 80, 80
          button.enabled = taken[slot] == nil
        end, "")
      end
    end
    return
  end
  local part_counts = {}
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
    text.style.vertical_spacing = 4
    text.style.horizontally_stretchable = true
    local times = placed_count(id)
    local parts = total_parts(storage.lb.definitions, id, part_counts, {})
    local container = not (times > 0) and placed_inside(id) or nil
    local facts = { "", "   " .. shared.tone_text("muted"), counted(parts, "lb.parts-one", "lb.parts-many") }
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
      local child = library.peek(item.link.definition)
      local row = shared.row(card)
      row.style.left_margin = 16
      design_slot(row, item.link.definition, child, 40)
      local caption = short(child and child.name or item.link.definition)
      if item.looped and #item.members > 1 then
        local grid = item.link.loop and item.link.loop.grid
        local times = grid and grid.rows > 1 and ((item.link.loop.count or 1) .. "×" .. grid.rows) or ("×" .. #item.members)
        caption = { "", caption, "   " .. shared.tone_text("muted") .. times .. "[/color]" }
      end
      row.add({ type = "label", caption = caption, tooltip = design_tooltip(item.link.definition, child) })
    end
    ::next_design::
  end
end

local function designs_tab(content, player)
  local list = sorted_definitions(player)
  local view = storage.lb.design_view and storage.lb.design_view[player.index] or {}
  -- (the icon view on light, as the game's slots with their names under them: no text on the dark; the list is rows raised on the dark, as every list)
  local scroll = (view.mode == "grid" and shared.light_frame or list_frame)(content, function(bar)
    bar.style.vertical_align = "center"
    -- The hint for the tool is on its button; the strip only says how many designs there are.
    local count = bar.add({ type = "label", name = "lb-design-count", style = "subheader_caption_label",
      caption = view_caption(player) })
    muted(count)
    shared.filler(bar)
    -- Find a design by name or group, and the order of the list.
    -- (not in the icon view: there the designs lie where the players put them, as in the game's library)
    if view.mode ~= "grid" then
      bar.add({ type = "drop-down", name = "lb-design-sort", selected_index = view.sort == "placed" and 2 or view.sort == "size" and 3 or 1,
        items = { { "lb.sort-name" }, { "lb.sort-placed" }, { "lb.sort-size" } }, style = "dropdown" }).style.width = 120
    end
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
  tool_button(row, "lb-detach", "utility/close_black", { "lb.stop-tracking" }, { instance = instance.id })
end

-- One placement's row: its state, its design, where it is, its actions, and what is waiting or in conflict below.
local function placement_card(scroll, instance)
  local definition = library.peek(instance.definition)
  local card = list_row(scroll)
  local top_row = shared.row(card)
  -- (in columns: the state first, where it is in the same place on every row, then the design; where it is stands right, before the actions)
  local state = top_row.add({ type = "flow", direction = "horizontal" })
  state.style.width = 36
  state.style.vertical_align = "center"
  state.style.horizontal_spacing = 2
  placement_state(state, instance)
  shared.add_design_icon(top_row, definition, 32)
  top_row.add({ type = "label", caption = short(definition and definition.name or "?"), style = "bold_label",
    tooltip = definition and definition.name })
  shared.filler(top_row)
  local at = muted(top_row.add({ type = "label", caption = { "lb.at-short", instance.anchor.x, instance.anchor.y } }))
  at.style.width = 110
  at.style.horizontal_align = "right"
  placement_actions(top_row, instance)
  placement_body(card, instance)
end

local function placements_tab(content, player)
  local filter = storage.lb.filter and storage.lb.filter[player.index]
  local filter_name = filter and library.peek(filter) and library.peek(filter).name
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
    -- (through every placement with conflicts, one at each click)
    local conflicted = 0
    for _, instance in ipairs(instances.sorted()) do
      if #(instance.conflicts or {}) > 0 then conflicted = conflicted + 1 end
    end
    if conflicted > 0 then
      bar.add({ type = "button", name = "lb-next-conflict", caption = { "lb.next-conflict", conflicted }, tooltip = { "lb.next-conflict-tip" } })
    end
  end)
  -- Without a blueprint chosen: one row for each blueprint, with how many placements it has and how many of them are in conflict, those first.
  -- (a row for every placement was hundreds of rows of the same blueprint in a large base)
  if not filter_name then
    local groups, order = {}, {}
    for _, instance in ipairs(instances.sorted()) do
      local definition = library.peek(instance.definition)
      if answers(search_of(player), definition and definition.name) then
        local group = groups[instance.definition]
        if not group then
          group = { id = instance.definition, definition = definition, count = 0, conflicted = 0, conflicts = 0, waiting = 0, only = instance }
          groups[instance.definition] = group
          order[#order + 1] = group
        end
        group.count = group.count + 1
        if #(instance.conflicts or {}) > 0 then
          group.conflicted = group.conflicted + 1
          group.conflicts = group.conflicts + #instance.conflicts
          group.first_conflicted = group.first_conflicted or instance.id
        end
        if next(instance.pending or {}) then
          group.waiting = group.waiting + 1
        end
      end
    end
    table.sort(order, function(a, b)
      if (a.conflicted > 0) ~= (b.conflicted > 0) then
        return a.conflicted > 0
      end
      local na, nb = a.definition and a.definition.name or a.id, b.definition and b.definition.name or b.id
      if na ~= nb then
        return na < nb
      end
      return a.id < b.id
    end)
    if #order == 0 then
      shared.list_note(scroll, { "lb.no-placements" })
    end
    for _, group in ipairs(order) do
      -- (a blueprint placed once is that placement's row, with its buttons: a group of one would only hide them)
      if group.count == 1 then
        placement_card(scroll, group.only)
        goto next_group
      end
      local card = list_row(scroll)
      local row = shared.row(card)
      local state = row.add({ type = "flow", direction = "horizontal" })
      state.style.width = 36
      state.style.vertical_align = "center"
      state.style.horizontal_spacing = 2
      if group.conflicted == 0 and group.waiting == 0 then
        small_icon(state, "utility/check_mark_green", { "lb.up-to-date" })
      else
        small_icon(state, "utility/warning_icon")
        if group.conflicts > 0 then
          state.add({ type = "label", caption = tostring(group.conflicts) }).style.font_color = shared.TONE.warn
        end
      end
      shared.add_design_icon(row, group.definition, 32)
      local names = row.add({ type = "flow", direction = "vertical" })
      names.style.vertical_spacing = 0
      names.add({ type = "label", caption = short(group.definition and group.definition.name or "?"), style = "bold_label",
        tooltip = group.definition and group.definition.name })
      local line = names.add({ type = "label", caption = group.conflicted > 0
        and { "lb.group-placements-conflicts", group.count, group.conflicted } or { "lb.group-placements", group.count } })
      line.style.font_color = group.conflicted > 0 and shared.TONE.warn or nil
      if group.conflicted == 0 then
        muted(line)
      end
      shared.filler(row)
      if group.conflicted > 0 then
        tool_button(row, "lb-next-conflict-of", "utility/center", { "lb.next-conflict-of" }, { definition = group.id })
        row.add({ type = "button", name = "lb-merge-open", caption = { "lb.merge-open" }, tooltip = { "lb.merge-open-tip" },
          tags = { instance = group.first_conflicted } })
      end
      row.add({ type = "button", name = "lb-show-placements", caption = { "lb.group-list" }, tooltip = { "lb.group-list-tip" },
        tags = { definition = group.id } })
      row.add({ type = "button", name = "lb-open-def", caption = { "lb.edit-design" }, tags = { definition = group.id } })
      ::next_group::
    end
    return
  end

  local all = {}
  for _, instance in ipairs(instances.sorted()) do
    local definition = library.peek(instance.definition)
    if (not filter_name or instance.definition == filter) and answers(search_of(player), definition and definition.name) then
      all[#all + 1] = instance
    end
  end
  if #all == 0 then
    -- (on a raised box as the rows: no text on the dark of the list)
    shared.list_note(scroll, { "lb.no-placements" })
  end
  for _, instance in ipairs(all) do
    placement_card(scroll, instance)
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
    -- (looked up when called: gui/production.lua, which makes it, is loaded after this module)
    shared.production_tab(content, player)
  end
end

shared.designs_tab = designs_tab
shared.placement_body = placement_body
shared.placement_actions = placement_actions
shared.placements_tab = placements_tab
shared.item_label = item_label
