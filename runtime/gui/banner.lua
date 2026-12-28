local shared = require("runtime.gui.shared")
local perf = require("runtime.base.perf")
local format = require("runtime.base.format")
local item_key = require("runtime.base.item_key")
local folders = require("runtime.library.folders")
local sharing = require("runtime.library.sharing")
local library, lab, rates, gui, BANNER, ICON = shared.library, shared.lab, shared.rates, shared.gui, shared.BANNER, shared.ICON
local open_window, tool_button, destroy, find_named, plain, dialog_footer = shared.open_window, shared.tool_button, shared.destroy, shared.find_named, shared.plain, shared.dialog_footer
local short, muted, RATE_UNITS = shared.short, shared.muted, shared.RATE_UNITS

-- One block of the panel: a recessed frame holding a heading and its content, as the blueprint dialog groups them.
-- (the heading is the frame's own caption, which the style draws as its title, as the game's bordered frames do)
local function section(parent, title)
  local frame = parent.add({ type = "frame", style = "bordered_frame", direction = "vertical", caption = title })
  frame.style.horizontally_stretchable = true
  frame.style.bottom_margin = 8
  return frame
end

-- The blueprint's icon as the game draws it: the blueprint itself, with the chosen icons small on top of it (one in
-- the middle, two side by side, three or four in a grid).
function gui.fill_icon_preview(frame, icons, size, picture, cell_scale)
  frame.clear()
  local SIZE = size or 56
  local scale = SIZE / 56
  local list = {}
  for _, icon in ipairs(icons or {}) do
    list[#list + 1] = ((icon.type == "virtual" and "virtual-signal") or icon.type or "item") .. "/" .. icon.name
  end
  local stack = frame.add({ type = "flow", name = "lb-meta-icon-stack", direction = "vertical" })
  stack.style.vertical_spacing = 0
  -- (picture "none": only the icons, for lying over a picture that is there already)
  if picture ~= "none" then
    local background = stack.add({ type = "sprite", name = "background", sprite = picture or ICON })
    background.style.size = SIZE
    background.style.stretch_image_to_widget_size = true
  else
    stack.style.height = 0
  end
  -- The icons lie over the picture: a box of the same size pulled up over it.
  local box = stack.add({ type = "flow", name = "lb-meta-icon-box", direction = "vertical" })
  -- Wide gaps between the icons and none at the edge, as the game's own blueprint icon lays them out.
  box.style.vertical_spacing = math.floor(4 * scale)
  box.style.width, box.style.height = SIZE, SIZE
  box.style.top_margin = picture == "none" and 0 or -SIZE
  box.style.vertical_align = "center"
  if picture == "item/blueprint-book" then
    -- (a book's front is its upper part: the icons sit there)
    box.style.bottom_padding = math.floor(12 * scale)
  end
  -- Rows of icons: [1], [1 2], [1 2 / 3], [1 2 / 3 4].
  local rows = #list <= 1 and { { 1 } } or #list == 2 and { { 1, 2 } } or #list == 3 and { { 1, 2 }, { 3 } } or { { 1, 2 }, { 3, 4 } }
  local cell = math.floor((#list <= 1 and 32 or 20) * scale * (cell_scale or 1))
  for row_index, row in ipairs(rows) do
    if list[row[1]] then
      local line = box.add({ type = "flow", name = "row" .. row_index, direction = "horizontal" })
      line.style.horizontal_spacing = math.floor(4 * scale)
      line.style.horizontal_align = "center"
      line.style.width = SIZE
      for _, index in ipairs(row) do
        if list[index] then
          local sprite = line.add({ type = "sprite", name = "icon" .. index, sprite = list[index] })
          sprite.style.size = cell
          sprite.style.stretch_image_to_widget_size = true
        end
      end
    end
  end
end

-- A design's picture wherever a design is listed: the same as the editor shows (the blueprint with its chosen icons on it), smaller.
function shared.add_design_icon(parent, definition, size)
  -- (a design with no icon chosen is the plain blueprint picture: one element, not the stack of them)
  local icons = definition and library.icons_of(definition.id, definition) or {}
  if #icons == 0 then
    local plain = parent.add({ type = "sprite", sprite = ICON })
    plain.style.size = size or 36
    plain.style.stretch_image_to_widget_size = true
    return plain
  end
  local holder = parent.add({ type = "flow", direction = "vertical" })
  holder.style.width, holder.style.height = size or 36, size or 36
  gui.fill_icon_preview(holder, icons, size or 36)
  return holder
end

-- Banner for the design open in the lab, with save and cancel. Anchored at the left, just below
-- the top bar: it must stay clear of the minimap and the top bar's buttons, and a centred
-- position depends on a resolution Factorio reports differently at each UI scale.
-- The panel's choice of where the design is built: the editing area takes that place's conditions.
function gui.meta_surface_selected(player, element)
  local place = lab.locations()[element.selected_index]
  if place then
    lab.set_location(player, place.name)
    -- (what can be built there is marked in the item picker: it shows the new place's at once, as it would opened afresh)
    gui.refresh_picker(player)
  end
end

-- The panel's sections about the blueprint itself: its icons, group, place, description and grid (see gui.build_banner).
local function meta_sections(scroll, player, meta)
  -- Icon: a large preview of the first icon, and the four slots in their recessed container.
  local icon_section = section(scroll, { "lb.meta-icons" })
  local icon_row = shared.row(icon_section)
  local preview = icon_row.add({ type = "frame", name = "lb-meta-icon-preview", style = "deep_frame_in_shallow_frame" })
  gui.fill_icon_preview(preview, meta.icons)
  local container = icon_row.add({ type = "frame", style = "slot_button_deep_frame" })
  local slots = container.add({ type = "flow", direction = "horizontal" })
  slots.style.horizontal_spacing = 0
  for slot = 1, 4 do
    local icon = meta.icons and meta.icons[slot]
    local button = slots.add({
      type = "choose-elem-button",
      name = "lb-meta-icon-" .. slot,
      elem_type = "signal",
      style = "slot_button",
    })
    if icon then
      button.elem_value = { type = icon.type, name = icon.name }
    end
  end

  -- Group: designs of one group are listed together.
  local group_section = section(scroll, { "lb.group-label" })
  local group_row = shared.row(group_section)
  local folder_path = folders.clean(meta.group)
  local folder_label = group_row.add({ type = "label", name = "lb-meta-group-label",
    caption = folder_path ~= "" and folder_path or { "lb.group-none" }, tooltip = { "lb.group-hint" } })
  folder_label.style.horizontally_stretchable = true
  if folder_path == "" then
    folder_label.style.font_color = shared.TONE.muted
  end
  group_row.add({ type = "button", name = "lb-meta-group-pick", caption = { "lb.folder-choose" } })

  -- Where the design is built: the editing area takes that place's conditions (gravity, pressure...), so what can only be made there (space science
  -- on a platform, say) is made there.
  local places = lab.locations()
  if #places > 1 then
    local where_section = section(scroll, { "lb.meta-surface" })
    local items, chosen = {}, 1
    for index, place in ipairs(places) do
      items[#items + 1] = place.caption
      if place.name == (meta.surface or "nauvis") then
        chosen = index
      end
    end
    local dropdown = where_section.add({ type = "drop-down", name = "lb-meta-surface", items = items, selected_index = chosen,
      tooltip = { "lb.meta-surface-tip" } })
    dropdown.style.width = 220
  end

  -- Description
  local description_section = section(scroll, { "lb.meta-description" })
  local description = description_section.add({ type = "text-box", name = "lb-meta-desc", text = meta.description or "",
    style = "edit_blueprint_description_textbox" })
  description.style.horizontally_stretchable = true
  description.style.height = 90

  -- Snap to grid, laid out as in the blueprint dialog.
  local snap = meta.snap or {}
  local snapping = snap.x ~= nil and snap.x > 0
  local snap_section = section(scroll)
  snap_section.add({ type = "checkbox", name = "lb-meta-snap", caption = { "lb.meta-snap" }, state = snapping,
    style = "caption_checkbox" })
  do
    -- As in the blueprint dialog: each option is a line with its label on the left and its fields on the right.
    local function line_in(top)
      local line = snap_section.add({ type = "flow", direction = "horizontal" })
      line.style.vertical_align = "center"
      line.style.top_margin = top or 4
      line.style.horizontal_spacing = 8
      return line
    end
    local function field(parent, name, value, enabled)
      local box = parent.add({ type = "textfield", name = name, text = tostring(value), numeric = true, allow_negative = true })
      box.style.width = 44
      box.style.horizontal_align = "center"
      box.enabled = enabled
      return box
    end
    local function labelled(parent, caption, enabled)
      local label = parent.add({ type = "label", caption = caption })
      -- (the caption of a field that is off is grey, as the game's grey_label; the field itself is disabled)
      if not enabled then
        label.style.font_color = shared.TONE.muted
      end
      return label
    end
    -- The captions in front of the fields have one width, so the fields of every row line up in two columns.
    local function column_label(parent, caption, enabled)
      local label = labelled(parent, caption, enabled)
      label.style.width = 50
      label.style.horizontal_align = "right"
      return label
    end
    local absolute = snap.absolute or false
    local size = line_in(1)
    labelled(size, { "lb.meta-grid-size" }, snapping).tooltip = { "lb.meta-grid-size-tip" }
    shared.filler(size)
    column_label(size, { "lb.meta-width" }, snapping)
    field(size, "lb-meta-snap-x", snap.x or 1, snapping)
    column_label(size, { "lb.meta-height" }, snapping)
    field(size, "lb-meta-snap-y", snap.y or 1, snapping)
    local position = line_in(1)
    labelled(position, { "lb.meta-grid-position" }, snapping and absolute).tooltip = { "lb.meta-grid-position-tip" }
    shared.filler(position)
    column_label(position, "X:", snapping and absolute)
    field(position, "lb-meta-rel-x", snap.rx or 0, snapping and absolute)
    column_label(position, "Y:", snapping and absolute)
    field(position, "lb-meta-rel-y", snap.ry or 0, snapping and absolute)
    local function radio(name, state, label, tooltip)
      local line = line_in(4)
      local button = line.add({ type = "radiobutton", name = name, state = state, caption = label, tooltip = tooltip })
      button.enabled = snapping
      return line
    end
    local absolute_line = radio("lb-meta-mode-absolute", absolute, { "lb.meta-absolute" }, { "lb.meta-absolute-tip" })
    -- As in the blueprint dialog the absolute row has its own X and Y; the game keeps one offset, so they show and
    -- change the same numbers as the Grid position row.
    shared.filler(absolute_line)
    column_label(absolute_line, "X:", snapping and absolute)
    field(absolute_line, "lb-meta-abs-x", snap.rx or 0, snapping and absolute)
    column_label(absolute_line, "Y:", snapping and absolute)
    field(absolute_line, "lb-meta-abs-y", snap.ry or 0, snapping and absolute)
    radio("lb-meta-mode-relative", not absolute, { "lb.meta-relative" }, { "lb.meta-relative-tip" })
  end

end

-- The panel's sections about what the blueprint is made of: its components and the blueprints inside it.
local function contents_sections(scroll, player, definition_id, stage)
  -- Components: what the design is made of, as native item slots with their counts. They follow the editing area.
  local component_section = section(scroll, { "lb.meta-components" })
  local component_frame = component_section.add({ type = "frame", style = "slot_button_deep_frame" })
  local component_table = component_frame.add({ type = "table", name = "lb-components-table", column_count = 8 })
  component_table.style.horizontal_spacing = 0
  component_table.style.vertical_spacing = 0
  storage.lb.components_key = storage.lb.components_key or {}
  storage.lb.components_key[player.index] = nil
  stage("top")
  gui.update_components(player)
  stage("components")

  -- Designs inside this one, as an overview: each design once, with how many times it is placed. Taking one
  -- out is done on its box in the editing area.
  local counts, order = {}, {}
  local function count(definition_id)
    if not counts[definition_id] then
      counts[definition_id] = 0
      order[#order + 1] = definition_id
    end
    counts[definition_id] = counts[definition_id] + 1
  end
  for _, entry in ipairs(lab.live_children(player)) do
    count(entry.link.definition)
  end
  for _, link in ipairs(lab.pending_links(player)) do
    count(link.definition)
  end
  if #order > 0 then
    local contains = section(scroll, { "lb.meta-contains" })
    for _, definition_id in ipairs(order) do
      local child = library.read(definition_id)
      local line = shared.row(contains)
      -- (a design here is what it is in the list: hovering shows its blueprint, a click gets it, a right click edits it)
      shared.design_slot(line, definition_id, child, 40)
      line.add({ type = "label", caption = short(child and child.name or "?", 24), tooltip = child and child.name })
      muted(line.add({ type = "label", caption = { "", "×", counts[definition_id] } }))
    end
  end
end

-- The panel's section of what the blueprint makes and needs, in the unit the player chose.
local function rates_section(scroll, player)
  -- What the design makes and needs, from the machines in it.
  local rate_section = section(scroll)
  local rate_head = rate_section.add({ type = "flow", direction = "horizontal" })
  rate_head.style.vertical_align = "center"
  rate_head.add({ type = "label", caption = { "lb.meta-rates" }, style = "caption_label" })
  shared.filler(rate_head)
  -- The unit, one of three; the chosen one is pressed in.
  local unit = storage.lb.rate_unit and storage.lb.rate_unit[player.index] or "second"
  for _, choice in ipairs({ { "second", "lb.unit-second" }, { "minute", "lb.unit-minute" }, { "hour", "lb.unit-hour" } }) do
    local button = rate_head.add({ type = "button", name = "lb-rate-unit-" .. choice[1], caption = { choice[2] },
      style = "tool_button", tags = { unit = choice[1] }, toggled = unit == choice[1] })
    button.style.minimal_width = 40
    button.style.horizontal_align = "center"
  end
  rate_section.add({ type = "flow", name = "lb-rates-body", direction = "vertical" })
  storage.lb.rates_key = storage.lb.rates_key or {}
  storage.lb.rates_key[player.index] = nil
end

-- Where the focus goes once the panel is drawn: to another window of the editing area that is open over it, to a part's own window, or to the
-- panel itself.
local function settle_focus(player, banner)
  local top = storage.lb.top and storage.lb.top[player.index]
  local over = top and top ~= BANNER and player.gui.screen[top]
  if over and over.valid and over.visible then
    local stack = storage.lb.stack and storage.lb.stack[player.index]
    local beneath = false
    for _, name in ipairs(stack or {}) do
      beneath = beneath or name == BANNER
    end
    if stack and not beneath then
      table.insert(stack, 1, BANNER)
    end
    if player.opened == nil then
      storage.lb.switching = player.index
      player.opened = over
      storage.lb.switching = nil
    end
  elseif player.opened_gui_type == defines.gui_type.entity and player.opened then
    -- (a part's own window is open in the editing area, its parameters beside it: it stays open. Taking the focus here closed it a moment after
    -- it opened, whenever a change drew the panel again. The banner takes Escape back when it is closed, see on_gui_closed)
    storage.lb.top = storage.lb.top or {}
    storage.lb.top[player.index] = BANNER
  else
    open_window(player, banner)
  end
end

function gui.build_banner(player)
  local stage = perf.stages("the panel")
  destroy(player, BANNER)
  local definition_id = lab.open_for(player)
  if not definition_id then
    return
  end
  local definition = library.read(definition_id)
  local meta = lab.meta(player) or {}
  local banner = player.gui.screen.add({ type = "frame", name = BANNER, direction = "vertical" })
  banner.auto_center = false
  -- Locked to the top left corner and as tall as the screen: it cannot be dragged.
  banner.location = { x = 0, y = 0 }
  banner.style.width = shared.PANEL_WIDTH
  -- (the title bar of every window, docs/gui-design.md rule 2: the panel cannot be moved, so its drag strip has no drag target)
  local header = shared.row(banner)
  header.add({ type = "label", caption = { "lb.editing-title-plain" }, style = "frame_title" })
  local filler = header.add({ type = "empty-widget", style = "draggable_space_header" })
  filler.style.horizontally_stretchable = true
  filler.style.height = 24
  -- (the help about the editor)
  shared.help_button(header, "editor")
  -- Back and forward along the designs the player has been in; at the right, out of all of them.
  -- (the arrows of the Factoriopedia: the same sprites in the same button style)
  local back = header.add({ type = "sprite-button", name = "lb-nav-back", style = "frame_action_button", sprite = "utility/backward_arrow",
    hovered_sprite = "utility/backward_arrow_black", clicked_sprite = "utility/backward_arrow_black", tooltip = { "lb.nav-back-tip" } })
  back.enabled = shared.nav_target(player, -1) ~= nil
  local forward = header.add({ type = "sprite-button", name = "lb-nav-forward", style = "frame_action_button", sprite = "utility/forward_arrow",
    hovered_sprite = "utility/forward_arrow_black", clicked_sprite = "utility/forward_arrow_black", tooltip = { "lb.nav-forward-tip" } })
  forward.enabled = shared.nav_target(player, 1) ~= nil
  header.add({ type = "sprite-button", name = "lb-exit-all", style = "frame_action_button", sprite = "utility/close", hovered_sprite = "utility/close_black",
    clicked_sprite = "utility/close_black", tooltip = { "lb.exit-all-tip" } })
  -- Others in the same edit (they see and build in the same area; saving ends it for all, leaving only for the one who leaves).
  local others = gui.co_editors(player, definition_id)
  if #others > 0 then
    local together = banner.add({ type = "flow", name = "lb-coeditors", direction = "horizontal" })
    together.style.vertical_align = "center"
    gui.fill_coeditors(together, player, others)
  end

  -- The window's content is a recessed frame, as in the blueprint dialog: a dark strip with the name on top,
  -- the sections below it. The name's pen swaps in a text field.
  local inset = banner.add({ type = "frame", style = "inside_shallow_frame", direction = "vertical" })
  inset.style.horizontally_stretchable = true
  -- Editing a sub-design from its parent: the designs waiting for it, as crumbs above its name.
  local waiting = storage.lb.edit_stack and storage.lb.edit_stack[player.index] or {}
  if #waiting > 0 then
    local crumbs = inset.add({ type = "frame", style = "subheader_frame" })
    crumbs.style.horizontally_stretchable = true
    local trail = crumbs.add({ type = "flow", name = "lb-crumb-trail", direction = "horizontal" })
    trail.style.vertical_align = "center"
    trail.style.horizontal_spacing = 0
    -- Each design waiting for this one is a button that goes straight there (the edit here is saved or thrown away first, as for any way out).
    for depth, id in ipairs(waiting) do
      local waiting_design = library.read(id)
      local full_name = waiting_design and waiting_design.name or "?"
      local crumb = trail.add({ type = "button", name = "lb-crumb-" .. depth, style = "list_box_item", caption = short(full_name, 16),
        tags = { depth = depth }, tooltip = { "lb.crumb-tip", full_name } })
      crumb.style.minimal_width = 0
      crumb.style.horizontally_stretchable = false
      local arrow = trail.add({ type = "label", caption = "›" })
      arrow.style.font_color = shared.TONE.muted
    end
  end
  -- The name has the first row to itself (with the pen); what is done with the design sits in a row below it, so neither crowds the other.
  local open_id = lab.open_for(player)
  local strip = inset.add({ type = "frame", style = "subheader_frame", direction = "vertical" })
  strip.style.horizontally_stretchable = true
  -- (two rows: the same space above, between and below them; one row keeps the game's own subheader)
  if open_id then
    strip.style.height = 68
    strip.style.top_padding = 4
    strip.style.bottom_padding = 4
  end
  local rows = strip.add({ type = "flow", direction = "vertical" })
  rows.style.vertical_spacing = 4
  rows.style.horizontally_stretchable = true
  local renaming = storage.lb.renaming_meta and storage.lb.renaming_meta[player.index]
  local name_row = rows.add({ type = "flow", name = "lb-name-row", direction = "horizontal" })
  name_row.style.vertical_align = "center"
  name_row.style.horizontally_stretchable = true
  name_row.style.height = 24
  if renaming then
    -- (with the game's icon button, as in its own blueprint window: icons go into the name as rich text)
    local name_field = name_row.add({ type = "textfield", name = "lb-meta-name", text = meta.name or "", icon_selector = true })
    name_field.style.horizontally_stretchable = true
    name_field.focus()
    name_field.select_all()
    tool_button(name_row, "lb-meta-name-ok", "utility/check_mark", { "lb.meta-name-ok" })
  else
    -- (a long name is shortened, the whole of it is in the tooltip)
    -- (with the design's icons in front, as the game shows a blueprint's: chosen ones, or the one it gets from what it makes)
    local icons = ""
    for _, icon in ipairs(meta.icons or {}) do
      local kind = (icon.type == "virtual" or icon.type == "virtual-signal") and "virtual-signal" or (icon.type or "item")
      if icon.name and (kind ~= "item" or prototypes.item[icon.name]) and (kind ~= "fluid" or prototypes.fluid[icon.name]) then
        icons = icons .. "[" .. kind .. "=" .. icon.name .. "]"
      end
    end
    -- (about 40 letters fit beside the pen, an icon takes the room of 3; a name of wide letters is cut at the panel's edge)
    local _, icon_count = icons:gsub("%[", "")
    local limit = math.max(12, 40 - 3 * icon_count)
    local name_label = name_row.add({ type = "label", caption = (icons ~= "" and icons .. " " or "") .. short(meta.name or "", limit),
      style = "subheader_caption_label" })
    -- (its left edge in line with the buttons below it)
    name_label.style.left_padding = 2
    name_label.style.maximal_width = shared.PANEL_WIDTH - 70
    if #(meta.name or "") > limit then
      name_label.tooltip = meta.name
    end
    local pen = tool_button(name_row, "lb-meta-name-edit", "utility/rename_icon", { "lb.meta-name-edit" })
    pen.style.size = 22
    pen.style.padding = 1
  end
  if open_id then
    local actions = rows.add({ type = "flow", name = "lb-actions-row", direction = "horizontal" })
    actions.style.vertical_align = "center"
    actions.style.horizontally_stretchable = true
    -- At the left what is in the design and who sees it; at the right what is done with the design as a whole, the trash can last.
    -- Parameters: what a placement of the design can choose; they are made and bound in their own window.
    -- (green, as the game's own confirming tool buttons are)
    actions.add({ type = "sprite-button", name = "lb-params-open", sprite = "item/parameter-0", style = "tool_button_green",
      tooltip = { "", { "lb.pm-edit-tip" }, "\n", gui.params_summary(player) } })
    tool_button(actions, "lb-tree", "item/blueprint-book", { "lb.tree-tip" }, { definition = open_id })
    -- With several players: whether the others see the design (a shared one is the force's, a private one only yours).
    if sharing.enforced() and sharing.owner(open_id) ~= nil then
      local is_shared = sharing.is_shared(open_id)
      local mine = sharing.owner(open_id) == player.index
      local button = actions.add({ type = "sprite-button", name = "lb-share", sprite = "utility/player_force_icon", style = is_shared and "tool_button_green" or "tool_button",
        tooltip = mine and (is_shared and { "lb.share-on-tip" } or { "lb.share-off-tip" }) or { "lb.share-not-owner-tip", sharing.owner_name(open_id) },
        tags = { definition = open_id } })
      button.enabled = mine
    end
    local push = actions.add({ type = "empty-widget", name = "lb-actions-filler" })
    push.style.horizontally_stretchable = true
    -- (copies of it built in the world without being placements of it: found, shown, and linked one by one, see gui/copies.lua)
    tool_button(actions, "lb-find-copies", "utility/search_icon", { "lb.copies-find-tip" }, { definition = open_id })
    -- (the versions it had before its saves, to go back to one: see gui/versions.lua)
    tool_button(actions, "lb-versions-open", "lb-history", { "lb.versions-tip" }, { definition = open_id })
    tool_button(actions, "lb-duplicate", "utility/copy", { "lb.duplicate" }, { definition = open_id })
    tool_button(actions, "lb-export", "utility/export", { "lb.export-one" }, { definition = open_id })
    -- Taking the design out of the library: the red trash can, as the game has it for a blueprint.
    actions.add({ type = "sprite-button", name = "lb-delete-editing", sprite = "utility/trash", style = "tool_button_red",
      tooltip = { "lb.delete-design-tip" } })
  end

  local scroll = inset.add({ type = "scroll-pane", style = "naked_scroll_pane", horizontal_scroll_policy = "never" })
  scroll.style.horizontally_stretchable = true
  -- As tall as its content, up to about two thirds of the screen, so chat and messages stay visible.
  scroll.style.maximal_height = math.floor(player.display_resolution.height / (player.display_scale or 1) * 0.62)
  scroll.style.padding = 8

  meta_sections(scroll, player, meta)
  contents_sections(scroll, player, definition_id, stage)

  rates_section(scroll, player)
  stage("children")
  gui.update_rates(player)

  dialog_footer(banner, { name = "lb-discard", caption = { "lb.close-edit" }, tooltip = { "lb.close-edit-tip" } },
    { name = "lb-commit", caption = { "lb.save-changes" } }, true)
  -- Escape leaves the editing area as the Discard button does (asking first when there is something to lose).
  gui.refresh_name_validity(player)
  -- (drawn again while another window of the editing area is the one open over it, the parameters say: it stays beneath that one, so Escape
  -- still closes that window and not the edit. Taking the focus here closed the parameters window's place: Escape then left the editing area)
  settle_focus(player, banner)
  stage("rates")
  gui.build_toolbar(player)
  stage("toolbar")
end

-- The panels of some players (by index) are built again: what they show changed under them.
function gui.rebuild_banners(indices)
  for _, index in ipairs(indices or {}) do
    local other = game.get_player(index)
    if other and other.valid and other.gui.screen[BANNER] then
      gui.build_banner(other)
    end
  end
end

-- The other players in the edit of a design, { index, name }.
function gui.co_editors(player, definition_id)
  local list = {}
  for _, index in ipairs(lab.participants(definition_id)) do
    local other = index ~= player.index and game.get_player(index)
    if other and other.valid then
      list[#list + 1] = { index = index, name = other.name }
    end
  end
  return list
end

-- Their names, each a button that makes the player follow that one through the designs (and stops following when clicked again).
function gui.fill_coeditors(flow, player, others)
  flow.clear()
  local lead = flow.add({ type = "label", caption = { "lb.coediting" } })
  lead.style.font_color = shared.TONE.ok
  lead.tooltip = { "lb.coediting-tip" }
  local follows = storage.lb.following and storage.lb.following[player.index]
  for _, other in ipairs(others) do
    local on = follows ~= nil and follows.leader == other.index
    local button = flow.add({ type = "button", name = "lb-follow-" .. other.index, caption = other.name, toggled = on, tags = { leader = other.index },
      tooltip = on and { "lb.follow-stop-tip", other.name } or { "lb.follow-tip", other.name } })
    button.style.minimal_width = 0
    button.style.height = 24
    button.style.horizontally_stretchable = false
  end
end

-- The panels of the players in the edit of a design show who else is in it: called when someone joins or leaves. Only the line with the names
-- changes (the panel is built again only when the first other player comes or the last goes), so what a player is typing in it is not lost.
function gui.refresh_editors(definition_id)
  for _, index in ipairs(definition_id and lab.participants(definition_id) or {}) do
    local other = game.get_player(index)
    local panel = other and other.valid and other.gui.screen[BANNER]
    if panel then
      local others = gui.co_editors(other, definition_id)
      local flow = find_named(panel, "lb-coeditors")[1]
      if (#others > 0) ~= (flow ~= nil) then
        gui.build_banner(other)
      elseif flow then
        gui.fill_coeditors(flow, other, others)
      end
    end
  end
end

-- (see format.rate: two significant digits below one)
local format_rate = require("runtime.base.format").rate

local function format_power(watts)
  -- (a number that is no number, or endless, is never shown as one)
  if watts ~= watts or watts >= 1e15 then
    return "?"
  end
  if watts >= 1e6 then
    return string.format("%.2f MW", watts / 1e6)
  end
  return string.format("%.0f kW", watts / 1e3)
end

-- Fills the rates in the panel from what stands in the editing area; only when they changed, so it is cheap to call.
-- The names of the design's parameters, for the panel's overview.
function gui.params_summary(player)
  local names = {}
  for _, param in ipairs(lab.open_for(player) and lab.params(player) or {}) do
    names[#names + 1] = param.name
  end
  if #names == 0 then
    return { "lb.pm-none-short" }
  end
  return table.concat(names, ", ")
end

function gui.build_banner_params(player)
  local banner = player.gui.screen[BANNER]
  local button = banner and find_named(banner, "lb-params-open")[1]
  if button then
    button.tooltip = { "", { "lb.pm-edit-tip" }, "\n", gui.params_summary(player) }
  end
end

function gui.update_components(player)
  local banner = player.gui.screen[BANNER]
  local component_table = banner and find_named(banner, "lb-components-table")[1]
  if not component_table then
    return
  end
  local components = lab.live_components(player)
  local parts = {}
  for _, component in ipairs(components) do
    parts[#parts + 1] = component.name .. ":" .. component.count
  end
  local key = table.concat(parts, ",")
  storage.lb.components_key = storage.lb.components_key or {}
  if storage.lb.components_key[player.index] == key then
    return
  end
  storage.lb.components_key[player.index] = key
  component_table.clear()
  local shown = 0
  for _, component in ipairs(components) do
    if prototypes.item[component.name] or prototypes.entity[component.name] then
      local item_name = prototypes.item[component.name] and component.name or nil
      component_table.add({
        type = "sprite-button", style = "slot_button",
        sprite = (item_name and "item/" or "entity/") .. component.name,
        number = component.count,
        tooltip = { "", item_name and prototypes.item[item_name].localised_name or prototypes.entity[component.name].localised_name,
          " × ", component.count },
      })
      shown = shown + 1
    end
  end
  for _ = shown + 1, math.max(8, math.ceil(shown / 8) * 8) do
    component_table.add({ type = "sprite-button", style = "slot_button" }).enabled = false
  end
end

-- What the rates panel shows of the design being edited: `result` is what the machines would make and need at full speed (rates.of_area).
-- Once the flow of the design is worked out (see lab/flow.lua), what goes in and out is what the supplies put on and what reaches the drains:
-- what the belts can carry, not only what the machines could do at full speed (a stack of furnaces on one yellow belt takes 15 ore a second,
-- not the 30 they could smelt). What the machines could do is kept beside it (`full`) where it is more.
function gui.shown_rates(player, result)
  local open = storage.lb.lab and storage.lb.lab.open and storage.lb.lab.open[player.index]
  local simulated = open and open.flow_summary
  if simulated and (#simulated.takes > 0 or #simulated.makes > 0) then
    -- What the machines could do at full speed, by the solver's machines (they know the recipe of a furnace that has not made anything yet), less
    -- what one makes and another uses: what is taken in (below zero) and given out (above), by "type/name".
    local net = {}
    for _, machine in ipairs(open.flow_report and open.flow_report.machines or {}) do
      for sign, list in pairs({ [-1] = machine.takes, [1] = machine.gives }) do
        for name, amount in pairs(list or {}) do
          local key = (prototypes.fluid[name] and "fluid/" or "item/") .. name
          net[key] = (net[key] or 0) + sign * amount * (machine.max or 0)
        end
      end
    end
    local function merged(flow_list, sign)
      local list = {}
      for _, entry in ipairs(flow_list) do
        local key = entry.type .. "/" .. entry.name
        -- (a fluid of an infinity pipe is named without what is taken of it: what the machines could take stands for it)
        local rate, most = entry.rate, net[key] and sign * net[key] > 0 and sign * net[key] or nil
        if rate <= 0 then
          rate, most = most or 0, nil
        end
        list[#list + 1] = { key = key, type = entry.type, name = entry.name, rate = rate, full = most, spoiled = entry.spoiled }
      end
      table.sort(list, function(a, b)
        return a.rate > b.rate or (a.rate == b.rate and a.key < b.key)
      end)
      return list
    end
    result.inputs, result.outputs = merged(simulated.takes, -1), merged(simulated.makes, 1)
    result.spoils = simulated.spoils
  end
  return result
end

-- How fresh an item is, in whole percent, from how spoiled it is (0 fresh to 1 spoiled): 0 once it has spoiled.
function gui.fresh_percent(spoiled)
  return math.max(0, math.min(100, math.floor((1 - spoiled) * 100 + 0.5)))
end

function gui.update_rates(player)
  local banner = player.gui.screen[BANNER]
  local body = banner and find_named(banner, "lb-rates-body")[1]
  local surface, area = lab.editing_area(player)
  if not (body and surface) then
    return
  end
  -- A panel's figures must never stop the game: when they cannot be worked out, the section stays as it is.
  local ok, result = pcall(rates.of_area, surface, area)
  if not ok then
    log("living-blueprints: rates failed: " .. tostring(result))
    return
  end
  local unit = storage.lb.rate_unit and storage.lb.rate_unit[player.index] or "second"
  result = gui.shown_rates(player, result)
  -- Efficiency: the share of the time the machines are working, smoothed over the last readings.
  local working, machines = rates.activity(surface, area)
  storage.lb.efficiency = storage.lb.efficiency or {}
  local efficiency = nil
  if machines > 0 then
    local previous = storage.lb.efficiency[player.index]
    -- Slow to follow: a process takes a while to settle, and one reading must not swing the figure.
    efficiency = previous and (previous * 0.985 + 0.015 * working / machines) or working / machines
    storage.lb.efficiency[player.index] = efficiency
  else
    storage.lb.efficiency[player.index] = nil
  end
  -- (once the figures are worked out, the panel says what the performance report says: the machines' average share of their full speed in the
  -- figures. Measured from the game it started at 0 % before power came, and followed so slowly that it showed 17 % while the machines ran at
  -- 88 and 100 % and the report said 47 %.)
  local open = storage.lb.lab and storage.lb.lab.open and storage.lb.lab.open[player.index]
  local report = open and not open.flow_stale and open.flow_report
  if report and report.machines then
    local sum, count = 0, 0
    for _, machine in ipairs(report.machines) do
      if machine.recipe and (machine.max or 0) > 0 then
        sum = sum + math.min(1, (machine.crafts or 0) / machine.max)
        count = count + 1
      end
    end
    if count > 0 then
      efficiency = sum / count
    end
  end
  local percent = efficiency and math.floor(efficiency * 100 + 0.5) or nil
  local parts = { unit, tostring(result.machines), string.format("%.0f", result.power), tostring(percent) }
  for _, list in ipairs({ result.inputs, result.outputs }) do
    for _, entry in ipairs(list) do
      parts[#parts + 1] = entry.key .. string.format(":%.4f:%.4f:%.4f", entry.rate, entry.full or -1, entry.spoiled or -1)
    end
    parts[#parts + 1] = "|"
  end
  for _, spoil in ipairs(result.spoils or {}) do
    parts[#parts + 1] = "spoils:" .. spoil.item .. (spoil.hatches and ":hatches" or "")
  end
  local key = table.concat(parts, ",")
  storage.lb.rates_key = storage.lb.rates_key or {}
  if storage.lb.rates_key[player.index] == key then
    return
  end
  storage.lb.rates_key[player.index] = key
  body.clear()
  if result.machines == 0 and result.power == 0 then
    local none = muted(body.add({ type = "label", caption = { "lb.rates-none" } }))
    none.style.single_line = false
    none.style.maximal_width = 340
    return
  end
  -- Inputs on the left, outputs on the right; each line is the item's icon (the game's own tooltip names it) and
  -- its rate.
  local columns = body.add({ type = "flow", direction = "horizontal" })
  columns.style.horizontal_spacing = 12
  for _, group in ipairs({ { result.inputs, "lb.rates-input" }, { result.outputs, "lb.rates-output" } }) do
    local column = columns.add({ type = "flow", direction = "vertical" })
    column.style.minimal_width = 160
    column.add({ type = "label", caption = { group[2] }, style = "caption_label" })
    for _, entry in ipairs(group[1]) do
      local row = shared.row(column, 4)
      local icon = row.add({ type = "sprite-button", style = "slot_button", sprite = item_key.sprite(entry.type, entry.name),
        elem_tooltip = item_key.elem(entry.type, entry.name) })
      -- (an item of a quality: the quality in the corner, as the game shows it)
      local _, quality = item_key.split(entry.name)
      if quality then
        pcall(function() icon.quality = quality end)
      end
      icon.style.size = 32
      row.add({ type = "label", caption = format.in_unit(entry.rate, RATE_UNITS[unit], format_rate) })
      -- (the machines could do more than gets in or out: the most they could, after it)
      if entry.full and entry.full > entry.rate * 1.02 + 1e-6 then
        muted(row.add({ type = "label", caption = { "lb.rates-of", format_rate(entry.full * RATE_UNITS[unit]) },
          tooltip = { "lb.rates-of-tip" } }))
      end
      -- (an item that spoils: how fresh it comes in or goes out)
      if entry.spoiled then
        local fresh = gui.fresh_percent(entry.spoiled)
        local label = row.add({ type = "label", caption = { "lb.rates-fresh", fresh }, tooltip = { "lb.rates-fresh-tip" } })
        label.style.font_color = shared.percent_tone(fresh)
      end
    end
  end
  -- Items that spoil on their way through the design, before they come out or are used.
  for _, spoil in ipairs(result.spoils or {}) do
    local name = item_key.split(spoil.item)
    local caption = spoil.hatches and "lb.rates-hatches" or spoil.machine and "lb.rates-spoils-machine" or "lb.rates-spoils"
    local line = body.add({ type = "label", caption = { caption,
      "[item=" .. name .. "]", prototypes.item[name] and prototypes.item[name].localised_name or name },
      tooltip = { spoil.hatches and "lb.rates-hatches-tip" or "lb.rates-spoils-tip" } })
    line.style.font_color = shared.TONE.error
    line.style.single_line = false
    line.style.maximal_width = 340
  end
  if result.power > 0 then
    local power = body.add({ type = "label", caption = { "lb.rates-power", format_power(result.power) } })
    power.style.top_margin = 8
  end
  if percent then
    local line = body.add({ type = "label", caption = { "lb.rates-efficiency", percent }, tooltip = { "lb.rates-efficiency-tip" } })
    line.style.font_color = shared.percent_tone(percent)
  end
end

-- Only the unit buttons and the figures change: the rest of the panel, and where it is scrolled to, stay as they are.
function gui.set_rate_unit(player, unit)
  storage.lb.rate_unit = storage.lb.rate_unit or {}
  storage.lb.rate_unit[player.index] = unit
  local banner = player.gui.screen[BANNER]
  if not banner then
    gui.build_banner(player)
    return
  end
  for _, choice in ipairs({ "second", "minute", "hour" }) do
    local button = find_named(banner, "lb-rate-unit-" .. choice)[1]
    if button then
      button.toggled = choice == unit
    end
  end
  storage.lb.rates_key = storage.lb.rates_key or {}
  storage.lb.rates_key[player.index] = nil
  gui.update_rates(player)
end

-- The design being edited was named after what it makes (see lab.name_from_figures): the editing panel shows the new name.
lab.renamed_listener = function(player)
  if player.valid and player.gui.screen["lb-banner"] then
    gui.build_banner(player)
  end
end
