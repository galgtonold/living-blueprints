local shared = require("runtime.gui_shared")
local instances, library, lab, map, sync, production = shared.instances, shared.library, shared.lab, shared.map, shared.sync, shared.production
local exchange, gui, counted, delete_blocker, FRAME, PANEL = shared.exchange, shared.gui, shared.counted, shared.delete_blocker, shared.FRAME, shared.PANEL
local ICON, entity_caption, tool_button, decision_row, sorted_definitions, placed_count = shared.ICON, shared.entity_caption, shared.tool_button, shared.decision_row, shared.sorted_definitions, shared.placed_count
local placed_inside, conflict_count = shared.placed_inside, shared.conflict_count
local folders = require("runtime.folders")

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
  -- The list sits in its own deep frame inside the tab, as the game's tabbed windows have it.
  local shallow = content.add({ type = "frame", style = "deep_frame_in_tabbed_pane", direction = "vertical" })
  shallow.style.horizontally_stretchable = true
  if toolbar_builder then
    local bar = shallow.add({ type = "frame", style = "subheader_frame" })
    bar.style.horizontally_stretchable = true
    toolbar_builder(bar)
  end
  local scroll = shallow.add({ type = "scroll-pane", style = "naked_scroll_pane", horizontal_scroll_policy = "never",
    vertical_scroll_policy = "auto" })
  scroll.style.maximal_height = 460
  scroll.style.minimal_width = 640
  -- Both tabs show a list of the same height, so the window does not change size when the tab does.
  scroll.style.minimal_height = 360
  scroll.style.padding = 8
  return scroll
end

-- One row of a list: a bordered frame holding what the item is and what can be done with it.
local function list_row(scroll)
  local card = scroll.add({ type = "frame", style = "bordered_frame", direction = "vertical" })
  card.style.horizontally_stretchable = true
  return card
end

-- A name shortened to fit a row, so long names never push the row's buttons out of the window.
local function short(name, limit)
  limit = limit or 26
  if type(name) ~= "string" then
    return name
  end
  if #name <= limit then
    return name
  end
  return name:sub(1, limit - 1) .. "…"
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

-- What the strip over the list says: how many designs (and folders) are in view, not in the whole library.
local function view_caption(player)
  local view = storage.lb.design_view and storage.lb.design_view[player.index] or {}
  local list = sorted_definitions(player)
  if (view.text or "") ~= "" then
    return counted(#list, "lb.designs-one", "lb.designs-many")
  end
  local folder = folders.clean(view.folder)
  local here, definitions = 0, library.peek_all()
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

-- A row to type a folder name in (a new folder, or the new name of one): Enter or the button applies it.
local function folder_name_row(scroll, field_name, text, apply_name, cancel_name, apply_caption, tags)
  local card = list_row(scroll)
  local line = card.add({ type = "flow", direction = "horizontal" })
  line.style.vertical_align = "center"
  line.style.horizontal_spacing = 8
  local book = line.add({ type = "sprite", sprite = "item/blueprint-book" })
  book.style.size = 24
  book.style.stretch_image_to_widget_size = true
  local field = line.add({ type = "textfield", name = field_name, text = text or "", tags = tags })
  field.style.horizontally_stretchable = true
  field.style.maximal_width = 380
  line.add({ type = "button", name = apply_name, caption = apply_caption, style = "confirm_button", tags = tags })
  tool_button(line, cancel_name, "utility/close", { "lb.folder-cancel" }, tags)
  field.focus()
  field.select_all()
end

-- The rows of the list: the folder being looked at, its sub folders and its designs. Filled again in place while a
-- search is typed, so the search field itself is never rebuilt and no key typed in it is lost.
local function fill_designs(scroll, player)
  scroll.clear()
  local list = sorted_definitions(player)
  local definitions = library.peek_all()
  local view = storage.lb.design_view and storage.lb.design_view[player.index] or {}
  if #list == 0 then
    local empty = muted(scroll.add({ type = "label", caption = { "lb.no-designs" } }))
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
      local trail = scroll.add({ type = "flow", name = "lb-folder-trail", direction = "horizontal" })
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
    end
    if view.new_folder then
      folder_name_row(scroll, "lb-folder-new-name", "", "lb-folder-new-apply", "lb-folder-new-cancel", { "lb.folder-create" }, { parent = folder })
    end
    for _, child in ipairs(folders.children(folder, definitions)) do
      if view.renaming == child.path then
        -- (the whole path is shown: changing the part before the last slash moves the folder)
        folder_name_row(scroll, "lb-folder-rename-name", child.path, "lb-folder-rename-apply", "lb-folder-rename-cancel", { "lb.folder-rename-apply" },
          { path = child.path })
      else
        local card = list_row(scroll)
        local line = card.add({ type = "flow", direction = "horizontal" })
        line.style.vertical_align = "center"
        line.style.horizontal_spacing = 8
        local book = line.add({ type = "sprite", sprite = "item/blueprint-book" })
        book.style.size = 28
        book.style.stretch_image_to_widget_size = true
        line.add({ type = "label", caption = short(child.name, 40), style = "caption_label", tooltip = child.path })
        muted(line.add({ type = "label", caption = counted(child.count, "lb.designs-one", "lb.designs-many") }))
        shared.filler(line)
        line.add({ type = "button", name = "lb-folder-go-" .. child.name, caption = { "lb.folder-open" }, tooltip = child.path,
          tags = { path = child.path } }).style.minimal_width = 52
        tool_button(line, "lb-folder-rename", "utility/rename_icon", { "lb.folder-rename" }, { path = child.path })
        if child.empty then
          tool_button(line, "lb-folder-remove", "utility/trash", { "lb.folder-remove" }, { path = child.path })
        end
      end
    end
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
    shared.add_design_icon(top, definition, 32)
    local name_label = top.add({ type = "label", caption = short(definition.name, 44), style = "caption_label",
      tooltip = definition.name })
    local times = placed_count(id)
    if searching and folders.of(definition) ~= "" then
      muted(top.add({ type = "label", caption = { "", "(", folders.of(definition), ")" } }))
    end
    local container = not (times > 0) and placed_inside(id) or nil
    if times > 0 then
      muted(top.add({ type = "label", caption = { "", "×", times }, tooltip = counted(times, "lb.placements-one", "lb.placements-many") }))
    elseif container then
      muted(top.add({ type = "label", caption = { "", "↳ ", short(container.name, 18) }, tooltip = { "lb.placed-inside", container.name } }))
    end
    local parts = 0
    for _ in pairs(definition.elements or {}) do
      parts = parts + 1
    end
    muted(top.add({ type = "label", caption = counted(parts, "lb.parts-one", "lb.parts-many") }))
    local conflicts = conflict_count(id)
    if conflicts > 0 then
      small_icon(top, "utility/warning_icon", counted(conflicts, "lb.conflict-one", "lb.conflict-many"))
      local amount = top.add({ type = "label", caption = tostring(conflicts) })
      amount.style.font_color = shared.TONE.warn
    end
    shared.filler(top)
    top.add({ type = "button", name = "lb-open-def", caption = { "lb.edit-short" },
      tooltip = { "lb.edit-design-tip" }, tags = { definition = id } }).style.minimal_width = 52
    tool_button(top, "lb-give", "item/blueprint", { "lb.get-blueprint" }, { definition = id })
    local move = tool_button(top, "lb-move-def", "utility/enter", { "lb.move-to-folder" }, { definition = id })
    move.enabled = not lab.is_open(id)
    -- Opens the Placements tab filtered to this design; a design with no placements has nothing to show.
    if times > 0 then
      tool_button(top, "lb-show-placements", "utility/map",
        counted(times, "lb.show-placement-one", "lb.show-placement-many"), { definition = id })
    end
    -- Disabled while it is in use, with the reason on hover, rather than clickable and then refused.
    local blocked_key, blocked_arg = delete_blocker(id, definitions)
    local delete = tool_button(top, "lb-delete", "utility/trash",
      blocked_key and { "lb." .. blocked_key, blocked_arg } or { "lb.delete" }, { definition = id })
    delete.enabled = blocked_key == nil
    if definition.description and definition.description ~= "" then
      local note = muted(card.add({ type = "label", caption = short(definition.description, 160), tooltip = definition.description }))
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
      if loop and loops[loop.id] then
        local row = loops[loop.id]
        row.members[#row.members + 1] = item.id
        if loop.index < row.first_index then
          row.id, row.link, row.first_index = item.id, item.link, loop.index
        end
      else
        local row = { id = item.id, link = item.link, members = { item.id }, first_index = loop and loop.index or 0, looped = loop ~= nil }
        rows[#rows + 1] = row
        if loop then
          loops[loop.id] = row
        end
      end
    end
    for _, item in ipairs(rows) do
      local child = library.read(item.link.definition)
      local row = card.add({ type = "flow", direction = "horizontal" })
      row.style.vertical_align = "center"
      row.style.horizontal_spacing = 8
      row.style.left_margin = 16
      shared.add_design_icon(row, child, 28)
      row.add({ type = "label", caption = short(child and child.name or item.link.definition), tooltip = child and child.name })
      if item.looped and #item.members > 1 then
        muted(row.add({ type = "label", caption = { "", "×", #item.members } }))
      end
      shared.filler(row)
      -- A parent that is being edited cannot lose a child until the edit is saved or cancelled.
      local remove = tool_button(row, "lb-unlink", "utility/close",
        (lab.is_open(id) and { "lb.reason-being-edited" })
          or (lab.container_open(id) and { "lb.reason-container-open" }) or { "lb.unlink" },
        { parent = id, link = item.id, members = item.looped and item.members or nil })
      remove.enabled = not (lab.is_open(id) or lab.container_open(id))
      -- The question opens in place under this link, so the window stays readable and nothing covers it.
      local pending = storage.lb.unlinking and storage.lb.unlinking[scroll.player_index]
      if pending and pending.parent == id and pending.link == item.id then
        -- While the question is open, its own Unlink button is off, so a second click cannot ask again.
        remove.enabled = false
        local question = card.add({ type = "flow", direction = "horizontal" })
        question.style.vertical_align = "center"
        question.style.top_margin = 8
        local text = question.add({ type = "label", caption = { "lb.remove-question",
          short(child and child.name or "", 24), short(definition.name, 24) } })
        text.style.single_line = false
        text.style.maximal_width = 560
        local buttons = card.add({ type = "flow", direction = "horizontal" })
        buttons.add({ type = "button", name = "lb-cancel-unlink", caption = { "lb.keep-link" }, style = "back_button" })
        shared.filler(buttons)
        buttons.add({ type = "button", name = "lb-do-unlink", caption = { "lb.unlink" }, style = "red_confirm_button",
          tags = { parent = id, link = item.id, members = item.looped and item.members or nil } })
      end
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
    shared.search_box(bar, "lb-design-search", view.text)
    bar.add({ type = "drop-down", name = "lb-design-sort", selected_index = view.sort == "placed" and 2 or view.sort == "size" and 3 or 1,
      items = { { "lb.sort-name" }, { "lb.sort-placed" }, { "lb.sort-size" } }, style = "dropdown" }).style.width = 120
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
  tool_button(row, "lb-show", "utility/center", { "lb.show" }, { instance = instance.id })
  row.add({ type = "button", name = "lb-open-def", caption = { "lb.edit-design" },
    tags = { definition = instance.definition } })
  -- A design with parameters has its values changed here.
  if library.has_params(instance.definition) then
    tool_button(row, "lb-pp-open", "item/selector-combinator", { "lb.pp-open" }, { instance = instance.id })
  end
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
    if not filter_name or instance.definition == filter then
      all[#all + 1] = instance
    end
  end
  if #all == 0 then
    scroll.add({ type = "label", caption = { "lb.no-placements" } })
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
function gui.refresh_open()
  for _, player in pairs(game.players) do
    -- A window on top (a confirmation, say) is not covered by a refresh of the main window.
    local top = storage.lb.top and storage.lb.top[player.index]
    if player.connected then
      if top == PANEL then
        gui.refresh_panel(player)
      elseif (top == nil or top == FRAME) and player.gui.screen[FRAME] then
        gui.build(player)
      end
    end
  end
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
  if watts >= 1e6 then
    return string.format("%.2f MW", watts / 1e6)
  end
  return string.format("%.0f kW", watts / 1e3)
end

local function production_tab(content, player)
  local totals = production.totals()
  local rows = production.rows(totals)
  local unit = storage.lb.rate_unit and storage.lb.rate_unit[player.index] or "minute"
  local factor = RATE_UNITS[unit]
  local short_items = 0
  for _, row in ipairs(rows) do
    if row.balance < -1e-6 then
      short_items = short_items + 1
    end
  end

  if totals.placements == 0 then
    -- (in the same frame as the lists of the other tabs, so the window keeps its size)
    local scroll = list_frame(content)
    local empty = muted(scroll.add({ type = "label", caption = { "lb.production-empty" } }))
    empty.style.single_line = false
    empty.style.maximal_width = 560
    return
  end

  -- The figures that say how the factory stands, side by side.
  local kpis = content.add({ type = "table", column_count = 6 })
  kpis.style.horizontal_spacing = 4
  kpis.style.top_margin = 4
  local function kpi(value, caption, warn)
    local box = kpis.add({ type = "frame", style = "bordered_frame", direction = "vertical" })
    box.style.minimal_width = 100
    box.style.padding = 8
    local number = box.add({ type = "label", caption = value, style = "caption_label" })
    if warn then
      number.style.font_color = shared.TONE.warn
    end
    muted(box.add({ type = "label", caption = caption }))
  end
  kpi(tostring(totals.placements), { "lb.kpi-placements" })
  kpi(tostring(#totals.designs), { "lb.kpi-designs" })
  kpi(tostring(totals.machines), { "lb.kpi-machines" })
  kpi(power_text(totals.power), { "lb.kpi-power" })
  kpi(tostring(short_items), { "lb.kpi-short" }, short_items > 0)
  kpi(tostring(totals.conflicts), { "lb.kpi-conflicts" }, totals.conflicts > 0)

  -- The unit of the table.
  local head = content.add({ type = "flow", direction = "horizontal" })
  head.style.vertical_align = "center"
  head.style.top_margin = 8
  head.add({ type = "label", caption = { "lb.production-items" }, style = "caption_label" })
  shared.filler(head)
  for _, choice in ipairs({ { "second", "lb.unit-second" }, { "minute", "lb.unit-minute" }, { "hour", "lb.unit-hour" } }) do
    local button = head.add({ type = "button", name = "lb-prod-unit-" .. choice[1], caption = { choice[2] },
      style = "tool_button", tags = { unit = choice[1] }, toggled = unit == choice[1] })
    button.style.minimal_width = 40
    button.style.horizontal_align = "center"
  end

  local scroll = content.add({ type = "scroll-pane", horizontal_scroll_policy = "never", style = "naked_scroll_pane" })
  scroll.style.maximal_height = 250
  local list = scroll.add({ type = "table", column_count = 4 })
  list.style.horizontal_spacing = 16
  list.style.vertical_spacing = 4
  for _, heading in ipairs({ "lb.col-item", "lb.col-made", "lb.col-used", "lb.col-balance" }) do
    local label = list.add({ type = "label", caption = { heading }, style = "caption_label" })
    label.style.minimal_width = 110
  end
  for _, row in ipairs(rows) do
    list.add({ type = "label", caption = item_label(row.type, row.name) })
    list.add({ type = "label", caption = production_number(row.produced * factor) })
    list.add({ type = "label", caption = production_number(row.consumed * factor) })
    local sign = row.balance > 1e-6 and "+" or (row.balance < -1e-6 and "-" or "")
    local balance = list.add({ type = "label", caption = sign .. production_number(math.abs(row.balance) * factor) })
    if row.balance < -1e-6 then
      balance.style.font_color = shared.TONE.error
    elseif row.balance > 1e-6 then
      balance.style.font_color = shared.TONE.ok
    end
  end

  content.add({ type = "label", caption = { "lb.production-designs" }, style = "caption_label" }).style.top_margin = 8
  local designs = content.add({ type = "table", column_count = 4 })
  designs.style.horizontal_spacing = 16
  for _, heading in ipairs({ "lb.col-design", "lb.col-placed", "lb.col-machines", "lb.col-power" }) do
    local label = designs.add({ type = "label", caption = { heading }, style = "caption_label" })
    label.style.minimal_width = 110
  end
  for _, entry in ipairs(totals.designs) do
    designs.add({ type = "label", caption = short(entry.name, 22), tooltip = entry.name })
    designs.add({ type = "label", caption = "×" .. entry.count })
    designs.add({ type = "label", caption = tostring(entry.figures.machines * entry.count) })
    designs.add({ type = "label", caption = power_text(entry.figures.power * entry.count) })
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
