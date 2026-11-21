-- The windows of design parameters (see core/params.lua):
--   * the parameters editor, opened from the editing panel: the parameters of the design being edited, which parts use
--     them (bound with the binding tool), and what the designs inside it get from them;
--   * the values window of a placement: the values of its design's parameters, changed with the effect at once.
local shared = require("runtime.gui_shared")
local folders = require("runtime.folders")
local params = require("core.params")
local parametrize = require("runtime.parametrize")
local gui, open_window, destroy, find_named, title_bar = shared.gui, shared.open_window, shared.destroy, shared.find_named, shared.title_bar
local dialog_content, dialog_footer, tool_button, muted = shared.dialog_content, shared.dialog_footer, shared.tool_button, shared.muted
local lab, library, instances = shared.lab, shared.library, shared.instances


local EDITOR = "lb-params"
local VALUES = "lb-pp"
local TYPES = params.TYPES

-- The recipes a recipe parameter offers: those of the kinds the machines bound to it make (all when nothing is known).
local function recipe_filters(param)
  if not (param.categories and #param.categories > 0) then
    return nil
  end
  local filters = {}
  for _, category in ipairs(param.categories) do
    filters[#filters + 1] = { filter = "category", category = category }
  end
  return filters
end

local function ui_state(player)
  storage.lb.params_ui = storage.lb.params_ui or {}
  storage.lb.params_ui[player.index] = storage.lb.params_ui[player.index] or { cond = {} }
  return storage.lb.params_ui[player.index]
end

local function index_of(list, value)
  for index, item in ipairs(list) do
    if item == value then
      return index
    end
  end
  return nil
end

local function type_items()
  local items = {}
  for index, kind in ipairs(TYPES) do
    items[index] = { "lb.ptype-" .. kind }
  end
  return items
end

-- The designs a "design" parameter can name, as { ids, names } in the order of their names.
local function design_choices(options, owner_id, player)
  local entries = {}
  local definitions = library.read_all()
  for id, definition in pairs(definitions) do
    -- A design cannot be put in the place of one inside itself, nor can one that contains it.
    if id ~= owner_id and not (owner_id and shared.sync.depends_on(definitions, id, owner_id)) and shared.sharing.visible(definition, player) then
      entries[#entries + 1] = { id = id, name = definition.name }
    end
  end
  table.sort(entries, function(a, b)
    if a.name ~= b.name then return a.name < b.name end
    return a.id < b.id
  end)
  local ids, names = {}, {}
  for _, entry in ipairs(entries) do
    local allowed = not options or #options == 0
    for _, option in ipairs(options or {}) do
      allowed = allowed or option == entry.id
    end
    if allowed then
      ids[#ids + 1] = entry.id
      names[#names + 1] = entry.name
    end
  end
  return ids, names
end

-- The picker of a design: the folders of the designs as a tree to go into, and the designs in each to choose from (more than a list holds).
-- `target` is { param = id } for what a design parameter starts as, or { param = id, rule = number } for what one of its rules gives.
local DESIGN_PICK = "lb-dpick"

local function build_design_picker(player, target, path)
  destroy(player, DESIGN_PICK)
  storage.lb.design_pick = storage.lb.design_pick or {}
  path = folders.clean(path)
  storage.lb.design_pick[player.index] = { target = target, path = path }
  local frame = player.gui.screen.add({ type = "frame", name = DESIGN_PICK, direction = "vertical" })
  frame.auto_center = true
  title_bar(frame, { "lb.dpick-title" })
  open_window(player, frame)
  local inner = dialog_content(frame)
  frame.style.width = shared.PICKER_WIDTH
  local steps = folders.split(path)
  local trail = inner.add({ type = "flow", direction = "horizontal" })
  trail.style.vertical_align = "center"
  trail.style.horizontal_spacing = 4
  trail.style.minimal_height = 32
  trail.style.bottom_margin = 8
  local up = trail.add({ type = "sprite-button", name = "lb-pm-dp-go", sprite = "utility/left_arrow", style = "tool_button",
    tooltip = { "lb.folder-up" }, tags = { path = folders.join(steps, #steps - 1) } })
  up.enabled = #steps > 0
  for index = 0, #steps do
    if index > 0 then
      muted(trail.add({ type = "label", caption = "›" }))
    end
    local crumb = trail.add({ type = "button", name = "lb-pm-dp-crumb-" .. index, caption = index == 0 and { "lb.folder-root" } or steps[index],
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
  -- (what may be chosen: the designs this parameter allows, that are not this one or one that holds it)
  local param
  for _, candidate in ipairs(lab.open_for(player) and lab.params(player) or {}) do
    if candidate.id == target.param then
      param = candidate
    end
  end
  local ids = design_choices(param and param.options, lab.open_for(player), player)
  local allowed = {}
  for _, id in ipairs(ids) do
    allowed[id] = true
  end
  local definitions = library.read_all()
  local shown = 0
  for _, child in ipairs(folders.children(path, shared.sharing.visible_definitions(player))) do
    local row = scroll.add({ type = "flow", direction = "horizontal" })
    row.style.vertical_align = "center"
    row.style.horizontal_spacing = 8
    row.style.left_margin = 8
    local book = row.add({ type = "sprite", sprite = "item/blueprint-book" })
    book.style.size = 24
    book.style.stretch_image_to_widget_size = true
    local open = row.add({ type = "button", name = "lb-pm-dp-go", caption = child.name, tags = { path = child.path }, style = "list_box_item" })
    open.style.horizontally_stretchable = true
    shown = shown + 1
  end
  local entries = {}
  for id, definition in pairs(definitions) do
    if allowed[id] and folders.of(definition) == path then
      entries[#entries + 1] = { id = id, name = definition.name }
    end
  end
  table.sort(entries, function(a, b)
    if a.name:lower() ~= b.name:lower() then return a.name:lower() < b.name:lower() end
    return a.id < b.id
  end)
  local current = param and (target.rule and param.rules and param.rules[target.rule] and param.rules[target.rule].value or param.default)
  for _, entry in ipairs(entries) do
    local row = scroll.add({ type = "flow", direction = "horizontal" })
    row.style.vertical_align = "center"
    row.style.horizontal_spacing = 8
    row.style.left_margin = 8
    local icon = row.add({ type = "sprite", sprite = "item/blueprint" })
    icon.style.size = 24
    icon.style.stretch_image_to_widget_size = true
    local button = row.add({ type = "button", name = "lb-pm-dp-pick", caption = entry.name, tags = { id = entry.id }, style = "list_box_item" })
    button.style.horizontally_stretchable = true
    button.enabled = entry.id ~= current
    shown = shown + 1
  end
  if shown == 0 then
    muted(scroll.add({ type = "label", caption = { "lb.dpick-none" } })).style.margin = 8
  end
end

gui.build_design_picker = build_design_picker

-- A button that shows the design chosen and opens the picker.
local function design_button(row, name, tags, id, width)
  local definition = id and library.read(id)
  local button = row.add({ type = "button", name = name, caption = definition and definition.name or { "lb.pm-nothing" }, tooltip = { "lb.dpick-tip" }, tags = tags })
  button.style.width = width
  return button
end

local function row_in(parent, spacing)
  return shared.row(parent, spacing)
end

local function number_field(parent, name, value, width, tags, decimals)
  local field = parent.add({ type = "textfield", name = name, text = value ~= nil and tostring(value) or "", numeric = true,
    allow_decimal = decimals ~= false, allow_negative = true, tags = tags })
  field.style.width = width or 64
  return field
end

-- ---------------------------------------------------------------------------------------------------------------------
-- The parameters editor: a list with one line for each parameter and each design inside; the Edit button of a line shows
-- that one in detail (state.detail = { kind = "param", id } or { kind = "link", loop / link / pending }).

local NAME_KINDS = { recipe = true, item = true, fluid = true, entity = true, quality = true }

-- "[item=iron-plate] Iron plate": the icon and the name of a prototype.
local function elem_caption(kind, name)
  if not name then
    return { "lb.pm-nothing" }
  end
  local prototype = prototypes[kind] and prototypes[kind][name]
  return { "", "[" .. kind .. "=" .. name .. "] ", prototype and prototype.localised_name or name }
end

-- What a parameter starts as, in a few words, for its line in the list.
local function default_summary(param)
  local kind, default = param.type, param.default
  if param.rules and #param.rules > 0 and not (param.formula and param.formula ~= "") then
    return { "lb.pm-by-rules", #param.rules }
  end
  if NAME_KINDS[kind] then
    return elem_caption(kind, default)
  elseif kind == "number" then
    if param.formula and param.formula ~= "" then
      return "= " .. param.formula
    end
    local text = tostring(default)
    if param.min or param.max then
      text = text .. "   (" .. tostring(param.min or "…") .. " – " .. tostring(param.max or "…") .. ")"
    end
    return text
  elseif kind == "boolean" then
    return default and { "lb.pm-on" } or { "lb.pm-off" }
  elseif kind == "choice" then
    return tostring(default or "") .. "   (" .. table.concat(param.options or {}, " / ") .. ")"
  elseif kind == "design" then
    local definition = default and library.read(default)
    return definition and definition.name or { "lb.pm-nothing" }
  end
  return ""
end

-- "Used by 3 parts" (and "2 designs inside").
local function uses_caption(parts, inside)
  if inside > 0 then
    return { "lb.pm-uses-inside", parts, inside }
  end
  return { "lb.pm-uses", parts }
end

-- The control that sets what a parameter starts as.
local function default_controls(row, player, param, compact)
  local tags = { param = param.id }
  local kind = param.type
  local sets = lab.param_uses(player, param.id)
  if kind == "recipe" or kind == "item" or kind == "fluid" or kind == "quality" then
    local button = row.add({ type = "choose-elem-button", name = "lb-pm-default", elem_type = kind, tags = tags,
      elem_filters = kind == "recipe" and recipe_filters(param) or nil })
    button.elem_value = param.default
    -- The parts that hold the value would not follow it, except for the recipes, which are put on the machines, and the qualities, which are
    -- put on the parts (see lab.update_param).
    if sets > 0 and kind ~= "recipe" and kind ~= "quality" then
      button.enabled = false
      button.tooltip = { "lb.pm-default-locked" }
    end
  elseif kind == "entity" then
    -- With parts bound it picks among the buildings that can stand in for them (they are swapped); with none it can be
    -- any building, and the kind and size of that one is what the parameter then takes.
    local filters = { { filter = "buildable" }, { filter = "hidden", invert = true, mode = "and" } }
    if sets > 0 and param.default then
      local candidates = library.entity_candidates(param, true)
      filters = #candidates > 0 and { { filter = "name", name = candidates } } or filters
    end
    local button = row.add({ type = "choose-elem-button", name = "lb-pm-default", elem_type = "entity", tags = tags, elem_filters = filters })
    button.elem_value = param.default
    local prototype = param.default and prototypes.entity[param.default]
    -- (a belt parameter takes the undergrounds, splitters and loaders of the same tier along, see lab_params.lua)
    local kind_text = prototype and (prototype.type == "transport-belt" and { "lb.pm-entity-belts" }
      or { "lb.pm-entity-kind", prototype.type, prototype.tile_width, prototype.tile_height })
    if compact then
      button.tooltip = kind_text or { "lb.pm-bind-first" }
    elseif prototype then
      muted(row.add({ type = "label", caption = kind_text }))
    else
      muted(row.add({ type = "label", caption = { "lb.pm-bind-first" } }))
    end
  elseif kind == "number" then
    local field = number_field(row, "lb-pm-number-default", param.default, 80, tags)
    -- The parts that hold the value would not follow it.
    if sets > 0 then
      field.enabled = false
      field.tooltip = { "lb.pm-default-locked" }
    end
  elseif kind == "boolean" then
    row.add({ type = "checkbox", name = "lb-pm-default-bool", caption = { "lb.pm-on" }, state = param.default == true, tags = tags })
  elseif kind == "choice" then
    local dropdown = row.add({ type = "drop-down", name = "lb-pm-default-choice", items = #(param.options or {}) > 0 and param.options or { "" },
      selected_index = index_of(param.options or {}, param.default) or 1, tags = tags })
    dropdown.style.width = compact and 110 or 140
  elseif kind == "design" then
    design_button(row, "lb-pm-pick-design", { param = param.id }, param.default, compact and 170 or 240)
    -- The design inside that this parameter picks needs no other design put in first: it is placed here, the way the parameter says.
    if param.default then
      row.add({ type = "button", name = "lb-pm-design-place", caption = { "lb.pm-design-place" }, tooltip = { "lb.pm-design-place-tip" },
        tags = { param = param.id } })
    end
  end
end

-- What each parameter is now, by name, for a formula to be tried against.
local function try_values(list)
  local values = {}
  for _, param in ipairs(list) do
    values[param.name] = param.default
  end
  return values
end

local function show_formula_state(root, list, param)
  local label = find_named(root, "lb-pm-formula-state")[1]
  if not label then
    return
  end
  if param.formula and param.formula ~= "" then
    local _, reason = params.evaluate(param.formula, try_values(list))
    label.caption = reason and { "lb.pm-formula-bad", reason } or ""
  else
    label.caption = ""
  end
end

-- The conditions a link can be made to depend on, as { label, condition } in the order of the parameters.
-- The comparisons each kind of parameter allows, and how each is written.
local COMPARISONS = { boolean = { "truthy", "falsy" }, choice = { "==", "~=" }, number = { "==", "~=", "<", ">", "<=", ">=" } }
local COMPARISON_KEYS = { truthy = "on", falsy = "off", ["=="] = "eq", ["~="] = "ne", ["<"] = "lt", [">"] = "gt", ["<="] = "le", [">="] = "ge" }

-- The parameters a condition can be put on (a switch, a choice, a number).
local function condition_params(list)
  local found = {}
  for _, param in ipairs(list) do
    if COMPARISONS[param.type] then
      found[#found + 1] = param
    end
  end
  return found
end

-- A condition to start from for a parameter.
local function default_condition(param)
  if param.type == "boolean" then
    return { param = param.id, op = "truthy" }
  elseif param.type == "choice" then
    return { param = param.id, op = "==", value = (param.options or {})[1] }
  end
  return { param = param.id, op = ">=", value = tonumber(param.default) or 0 }
end

-- One condition as a row: parameter, comparison, value (none for a switch), and a button that takes the row away.
local function condition_row(cell, list, candidates, where, condition)
  local row = row_in(cell, 8)
  local names, ids = {}, {}
  for position, param in ipairs(candidates) do
    names[position], ids[position] = param.name, param.id
  end
  local tags = { link = where.link, pending = where.pending, index = where.index, ids = ids, rule = where.rule, param = where.param }
  local chosen = params.find({ params = list }, condition.param)
  local picker = row.add({ type = "drop-down", name = "lb-pm-cond-param", items = names, tags = tags,
    selected_index = index_of(ids, condition.param) or 1 })
  picker.style.width = 140
  local kind = chosen and chosen.type or "boolean"
  local ops, labels = COMPARISONS[kind], {}
  for position, op in ipairs(ops) do
    labels[position] = { "lb.pm-op-" .. COMPARISON_KEYS[op] }
  end
  local comparison = row.add({ type = "drop-down", name = "lb-pm-cond-op", items = labels, tags = tags,
    selected_index = index_of(ops, condition.op or "==") or 1 })
  comparison.style.width = 100
  if kind == "choice" then
    local options = chosen.options or {}
    local value = row.add({ type = "drop-down", name = "lb-pm-cond-value", items = #options > 0 and options or { "" }, tags = tags,
      selected_index = index_of(options, condition.value) or 1 })
    value.style.width = 120
  elseif kind == "number" then
    number_field(row, "lb-pm-cond-number", condition.value, 72, tags)
  end
  shared.filler(row)
  tool_button(row, "lb-pm-cond-del", "utility/trash", { "lb.pm-cond-del" }, tags)
end

local function condition_entries(list)
  local entries = {}
  for _, param in ipairs(list) do
    if param.type == "boolean" then
      entries[#entries + 1] = { label = { "lb.pm-when-on", param.name }, condition = { param = param.id, op = "truthy" } }
      entries[#entries + 1] = { label = { "lb.pm-when-off", param.name }, condition = { param = param.id, op = "falsy" } }
    elseif param.type == "choice" then
      for _, option in ipairs(param.options or {}) do
        entries[#entries + 1] = { label = { "", param.name, " = ", option }, condition = { param = param.id, op = "==", value = option } }
      end
    end
  end
  return entries
end

local function same_condition(a, b)
  return a and b and a.param == b.param and (a.op or "==") == (b.op or "==") and a.value == b.value
end

-- The parameters of one type, for a dropdown: { ids, labels } after a first entry that means "none".
local function param_choices(list, kind, first, entity_type)
  local ids, labels = { false }, { first }
  for _, param in ipairs(list) do
    if param.type == kind and (kind ~= "entity" or not entity_type or not param.entity_type or param.entity_type == entity_type) then
      ids[#ids + 1] = param.id
      labels[#labels + 1] = param.name
    end
  end
  return ids, labels
end

local function count_param_of(fields)
  if fields.ref.pending then
    return fields.loop and fields.loop.count_param
  end
  return fields.data.count_param
end

-- Applies a change to a link, and to every copy of its loop.
local function each_in_loop(player, fields, change)
  -- (all the rows of a grid of copies change together)
  local members = fields.loop and (fields.loop.grid and lab.grid_members_of(player, fields.loop.grid.id)
    or lab.loop_members_of(player, fields.loop.id)) or {}
  if #members == 0 then
    change(fields)
    return
  end
  for _, member in ipairs(members) do
    local member_fields = lab.link_fields(player, member.ref)
    if member_fields then
      change(member_fields)
    end
  end
end

-- The names on the boxes of the designs inside follow what the parameters pick: they are drawn again soon.
local function redraw_boxes(player)
  local open = storage.lb.lab and storage.lb.lab.open[player.index]
  if open then
    open.child_stamp = nil
  end
end

-- The condition lists a row of conditions belongs to: that of a rule of a parameter, or those of a design inside (every copy of a loop).
local function each_conditions(player, tags, change)
  if tags.rule then
    local param
    for _, candidate in ipairs(lab.open_for(player) and lab.params(player) or {}) do
      if candidate.id == tags.param then
        param = candidate
      end
    end
    local rule = param and param.rules and param.rules[tags.rule]
    if rule then
      rule.when = rule.when or {}
      change(rule.when)
    end
    return
  end
  local fields = lab.link_fields(player, { link = tags.link, pending = tags.pending })
  if fields then
    each_in_loop(player, fields, function(member)
      member.data.when = member.data.when or {}
      change(member.data.when)
    end)
  end
end

-- The links of the design being edited, one entry for each (a loop's copies are one), as { fields, count }.
local function link_entries(player)
  local entries, seen = {}, {}
  for _, fields in ipairs(lab.link_fields_all(player)) do
    local loop = fields.loop
    if loop then
      -- (the rows of a grid of copies are one entry)
      local key = loop.grid and ("g" .. loop.grid.id) or loop.id
      if not seen[key] then
        seen[key] = true
        entries[#entries + 1] = { fields = fields, count = #(loop.grid and lab.grid_members_of(player, loop.grid.id) or lab.loop_members_of(player, loop.id)) }
      end
    else
      entries[#entries + 1] = { fields = fields, count = 1 }
    end
  end
  return entries
end

-- The tags that name a link (or a loop) again after the window is drawn anew.
local function link_tags(fields)
  return { link = fields.ref.link, pending = fields.ref.pending,
    loop = fields.loop and (fields.loop.grid and ("g" .. fields.loop.grid.id) or fields.loop.id) }
end

local function entry_matches(entry, detail)
  local fields = entry.fields
  if detail.loop then
    return fields.loop ~= nil and (fields.loop.grid and ("g" .. fields.loop.grid.id) or fields.loop.id) == detail.loop
  end
  return not fields.loop and ((detail.link and fields.ref.link == detail.link) or (detail.pending and fields.ref.pending == detail.pending))
end

-- A line under another: the list is one run of lines, not a frame in a frame.
local function separator(parent)
  local line = parent.add({ type = "line", direction = "horizontal" })
  line.style.top_margin = 2
  line.style.bottom_margin = 2
end

local function overview_param(scroll, player, param)
  -- One line, as the game lists the parameters of a blueprint: its name and its starting value are fields in the row (the game's
  -- "Name:" and "Value:"), the kind and where it is used are read-only, and "Edit" opens what does not fit on a line.
  local row = row_in(scroll, 8)
  local name = row.add({ type = "textfield", name = "lb-pm-name", text = param.name, tags = { param = param.id } })
  name.style.width = 120
  local kind = muted(row.add({ type = "label", caption = { "lb.ptype-" .. param.type } }))
  kind.style.width = 64
  if params.derived(param) then
    local summary = row.add({ type = "label", caption = default_summary(param) })
    summary.style.width = 170
  else
    local value = row_in(row, 4)
    value.style.width = 170
    default_controls(value, player, param, true)
  end
  local sets, whens = lab.param_uses(player, param.id)
  local uses = muted(row.add({ type = "label", caption = param.type == "design" and "" or uses_caption(sets + whens, lab.param_link_uses(player, param.id)) }))
  uses.style.width = 110
  uses.style.single_line = true
  shared.filler(row)
  row.add({ type = "button", name = "lb-pm-edit", caption = { "lb.pm-edit-one" }, tooltip = { "lb.pm-edit-one-tip" }, tags = { param = param.id } })
  tool_button(row, "lb-pm-remove", "utility/trash", { "lb.pm-remove" }, { param = param.id })
end

local function link_summary(entry)
  local fields = entry.fields
  local child = library.read(fields.definition)
  local passed = 0
  for _ in pairs(fields.data.params or {}) do
    passed = passed + 1
  end
  local repeated = fields.loop and { "lb.pm-sum-repeated", entry.count, { "lb.dir-" .. fields.loop.direction } } or { "lb.pm-sum-single" }
  local total = #(child and child.params or {})
  if total > 0 then
    return { "", repeated, "  ·  ", { "lb.pm-sum-passed", passed, total } }
  end
  return repeated
end

local function overview_link(scroll, player, entry)
  local fields = entry.fields
  local child = library.read(fields.definition)
  local row = row_in(scroll, 8)
  local name = row.add({ type = "label", caption = child and child.name or "?", style = "caption_label" })
  name.style.width = 192
  name.style.single_line = true
  local summary = muted(row.add({ type = "label", caption = link_summary(entry) }))
  summary.style.single_line = true
  shared.filler(row)
  row.add({ type = "button", name = "lb-pm-link-edit", caption = { "lb.pm-edit-one" }, tooltip = { "lb.pm-link-edit-tip" }, tags = link_tags(fields) })
end

local function overview(scroll, player, list)
  scroll.add({ type = "label", caption = { "lb.pm-parameters" }, style = "caption_label" })
  if #list == 0 then
    muted(scroll.add({ type = "label", caption = { "lb.pm-none" } }))
  end
  for index, param in ipairs(list) do
    if index > 1 then
      separator(scroll)
    end
    overview_param(scroll, player, param)
  end
  local entries = link_entries(player)
  if #entries > 0 then
    local heading = scroll.add({ type = "label", caption = { "lb.pm-inside" }, style = "caption_label" })
    heading.style.top_margin = 8
    for index, entry in ipairs(entries) do
      if index > 1 then
        separator(scroll)
      end
      overview_link(scroll, player, entry)
    end
  end
  -- Whether placing a design asks for these values at once (what the author decides; see library.asks_values).
  local meta = lab.meta(player) or {}
  local asks = meta.ask_params
  if asks == nil then
    asks = #list > 1
  end
  local ask = scroll.add({ type = "checkbox", name = "lb-pm-ask", caption = { "lb.pm-ask" }, tooltip = { "lb.pm-ask-tip" }, state = asks })
  ask.style.top_margin = 8
  -- Adding a parameter, as the game adds a row ("Add section", "+ Add condition"): one flat button the width of the list. It makes a number
  -- parameter and shows it, where its kind is chosen with the rest (a row of kinds under the button chose it once already, and then the dialog
  -- offered the same choice again).
  local add = scroll.add({ type = "button", name = "lb-pm-add-open", caption = { "lb.pm-add-open" }, tooltip = { "lb.pm-add-open-tip" } })
  add.style.horizontally_stretchable = true
  add.style.top_margin = 12
end

-- The title of a detail view, with the way back to the list.
local function back_row(scroll, title)
  local head = row_in(scroll, 10)
  head.add({ type = "button", name = "lb-pm-back", caption = { "lb.pm-back" }, tooltip = { "lb.pm-back-tip" } })
  head.add({ type = "label", caption = title, style = "caption_label" })
  separator(scroll)
end

local function field_grid(parent)
  local grid = parent.add({ type = "table", column_count = 2 })
  grid.style.horizontal_spacing = 12
  grid.style.vertical_spacing = 8
  return grid
end

-- A labelled line of a detail view: returns the vertical flow beside the label that its controls go in.
local function field(grid, caption, tooltip)
  local label = grid.add({ type = "label", caption = caption, tooltip = tooltip, style = "caption_label" })
  label.style.width = 120
  label.style.top_margin = 4
  local cell = grid.add({ type = "flow", direction = "vertical" })
  cell.style.vertical_spacing = 4
  return cell
end

-- Which buildings a building parameter may take: those picked here, or else every one of the same kind and size.
local function allowed_cell(cell, param)
  if not param.default then
    muted(cell.add({ type = "label", caption = { "lb.pm-allowed-first" } }))
    return
  end
  local candidates = library.entity_candidates(param, true)
  local filters = #candidates > 0 and { { filter = "name", name = candidates } } or nil
  local row = row_in(cell, 4)
  local options = param.options or {}
  for index, name in ipairs(options) do
    -- (Each in a flow of its own: the buttons share a name, which is unique only within a parent.)
    local button = row_in(row, 0).add({ type = "choose-elem-button", name = "lb-pm-allowed", elem_type = "entity",
      tags = { param = param.id, index = index }, elem_filters = filters })
    button.elem_value = name
  end
  local add = row_in(row, 0).add({ type = "choose-elem-button", name = "lb-pm-allowed", elem_type = "entity", tags = { param = param.id, index = #options + 1 },
    elem_filters = filters, tooltip = { "lb.pm-allowed-add" } })
  add.elem_value = nil
  if #options > 0 then
    row.add({ type = "button", name = "lb-pm-allowed-clear", caption = { "lb.pm-allowed-clear" }, tags = { param = param.id } })
  end
  shared.info_icon(row, #options > 0 and { "lb.pm-allowed-some" } or { "lb.pm-allowed-all", #candidates })
end

-- Which parts follow a parameter, and how to change that.
local function bound_cell(cell, player, param)
  local tags = { param = param.id }
  local kind = param.type
  if kind == "design" then
    local picks = 0
    local seen = {}
    for _, link in ipairs(lab.link_fields_all(player)) do
      if link.data.design_param == param.id then
        local key = link.loop and ("loop" .. tostring(link.loop.id)) or tostring(link.ref.link or ("p" .. tostring(link.ref.pending)))
        if not seen[key] then
          seen[key] = true
          picks = picks + 1
        end
      end
    end
    local row = row_in(cell, 8)
    row.add({ type = "label", caption = { "lb.pm-design-picks", picks } })
    if picks > 0 then
      row.add({ type = "button", name = "lb-pm-design-release", caption = { "lb.pm-release" }, tooltip = { "lb.pm-design-release-tip" }, tags = tags })
    end
    shared.info_icon(row, { "lb.pm-design-hint" })
    return
  end
  local sets, whens = lab.param_uses(player, param.id)
  if kind == "boolean" or kind == "choice" then
    local row = row_in(cell)
    row.add({ type = "label", caption = { "lb.pm-shown-when" } })
    local condition = ui_state(player).cond[param.id]
    if kind == "boolean" then
      local dropdown = row.add({ type = "drop-down", name = "lb-pm-cond", items = { { "lb.pm-on" }, { "lb.pm-off" } },
        selected_index = condition and condition.op == "falsy" and 2 or 1, tags = tags })
      dropdown.style.width = 80
    else
      local dropdown = row.add({ type = "drop-down", name = "lb-pm-cond", items = #(param.options or {}) > 0 and param.options or { "" },
        selected_index = condition and index_of(param.options or {}, condition.value) or 1, tags = tags })
      dropdown.style.width = 120
    end
  end
  local row = row_in(cell, 8)
  row.add({ type = "label", caption = uses_caption(sets + whens, lab.param_link_uses(player, param.id)) })
  row.add({ type = "button", name = "lb-pm-bind", caption = { "lb.pm-bind" }, tooltip = { "lb.pm-bind-tip" }, tags = tags })
  if sets + whens > 0 then
    row.add({ type = "button", name = "lb-pm-release", caption = { "lb.pm-release" }, tooltip = { "lb.pm-release-tip" }, tags = tags })
  end
  -- (What the frames mean sits behind the info mark, as the game puts the why of a term.)
  shared.info_icon(row, { "lb.pm-bind-hint" })
end

-- The value a rule gives, as the kind of control the parameter's kind needs.
local function rule_value_control(row, player, param, rule, number)
  local tags = { param = param.id, rule = number }
  local kind = param.type
  if kind == "recipe" or kind == "item" or kind == "fluid" or kind == "quality" then
    local button = row.add({ type = "choose-elem-button", name = "lb-pm-rule-value", elem_type = kind, tags = tags,
      elem_filters = kind == "recipe" and recipe_filters(param) or nil })
    button.elem_value = rule.value
  elseif kind == "entity" then
    local filters = { { filter = "buildable" }, { filter = "hidden", invert = true, mode = "and" } }
    if param.default then
      local candidates = library.entity_candidates(param, true)
      filters = #candidates > 0 and { { filter = "name", name = candidates } } or filters
    end
    local button = row.add({ type = "choose-elem-button", name = "lb-pm-rule-value", elem_type = "entity", tags = tags, elem_filters = filters })
    button.elem_value = rule.value
  elseif kind == "number" then
    number_field(row, "lb-pm-rule-number", rule.value, 80, tags)
  elseif kind == "boolean" then
    row.add({ type = "checkbox", name = "lb-pm-rule-bool", caption = { "lb.pm-on" }, state = rule.value == true, tags = tags })
  elseif kind == "choice" then
    local dropdown = row.add({ type = "drop-down", name = "lb-pm-rule-choice", items = #(param.options or {}) > 0 and param.options or { "" },
      selected_index = index_of(param.options or {}, rule.value) or 1, tags = tags })
    dropdown.style.width = 140
  elseif kind == "design" then
    design_button(row, "lb-pm-pick-design", { param = param.id, rule = number }, rule.value, 220)
  end
end

-- What a parameter is worked out from: rules, each with conditions on the other parameters and the value it gives; the first that holds wins,
-- and the parameter's own value is the one for when none does. A parameter with rules is not chosen by the one who places the design.
local function rules_cell(cell, player, param, list)
  local candidates = {}
  for _, other in ipairs(condition_params(list)) do
    if other.id ~= param.id then
      candidates[#candidates + 1] = other
    end
  end
  if #candidates == 0 then
    muted(cell.add({ type = "label", caption = { "lb.pm-rules-none" } }))
    return
  end
  for number, rule in ipairs(param.rules or {}) do
    local box = cell.add({ type = "frame", style = "bordered_frame", direction = "vertical" })
    box.style.horizontally_stretchable = true
    local head = row_in(box, 8)
    head.add({ type = "label", caption = { "lb.pm-rule-n", number }, style = "caption_label" })
    shared.filler(head)
    tool_button(head, "lb-pm-rule-del", "utility/trash", { "lb.pm-rule-del" }, { param = param.id, rule = number })
    for position, condition in ipairs(rule.when or {}) do
      if position > 1 then
        muted(box.add({ type = "label", caption = { "lb.pm-cond-and" } }))
      end
      condition_row(box, list, candidates, { rule = number, param = param.id, index = position }, condition)
    end
    local foot = row_in(box, 8)
    foot.add({ type = "button", name = "lb-pm-cond-add", caption = { "lb.pm-cond-add" }, tooltip = { "lb.pm-cond-add-tip" },
      tags = { param = param.id, rule = number } })
    foot.add({ type = "label", caption = { "lb.pm-rule-gives" } })
    rule_value_control(foot, player, param, rule, number)
  end
  local row = row_in(cell, 8)
  row.add({ type = "button", name = "lb-pm-rule-add", caption = { "lb.pm-rule-add" }, tooltip = { "lb.pm-rule-add-tip" }, tags = { param = param.id } })
  if param.rules and #param.rules > 0 then
    muted(row.add({ type = "label", caption = { "lb.pm-rule-otherwise" } }))
  end
end

local QUALITY_TARGETS = { "all", "building", "recipe", "filter" }
local function param_detail(scroll, player, param, list)
  local tags = { param = param.id }
  back_row(scroll, param.name)
  local grid = field_grid(scroll)
  local name_cell = field(grid, { "lb.pm-f-name" })
  local row = row_in(name_cell)
  local name = row.add({ type = "textfield", name = "lb-pm-name", text = param.name, tags = tags })
  name.style.width = 180
  tool_button(row, "lb-pm-remove", "utility/trash", { "lb.pm-remove" }, tags)
  -- Said when the name wanted was taken (while typing, and after Enter when it was changed to a free one).
  local note = lab.session_ui(player).name_notes
  local taken = name_cell.add({ type = "label", name = "lb-pm-name-state",
    caption = note and note[param.id] and { "lb.pm-name-changed", note[param.id], param.name } or "" })
  taken.style.font_color = shared.TONE.error
  taken.style.single_line = false
  taken.style.maximal_width = 330
  local dropdown = row_in(field(grid, { "lb.pm-f-type" })).add({ type = "drop-down", name = "lb-pm-type", items = type_items(),
    selected_index = index_of(TYPES, param.type) or 1, tags = tags })
  dropdown.style.width = 140
  default_controls(row_in(field(grid, { "lb.pm-default" })), player, param)
  if param.type == "number" then
    local range = row_in(field(grid, { "lb.pm-f-range" }), 6)
    range.add({ type = "label", caption = { "lb.pm-min" } })
    number_field(range, "lb-pm-min", param.min, 64, tags)
    range.add({ type = "label", caption = { "lb.pm-max" } })
    number_field(range, "lb-pm-max", param.max, 64, tags)
    range.add({ type = "checkbox", name = "lb-pm-integer", caption = { "lb.pm-integer" }, state = param.integer == true, tags = tags })
    local cell = field(grid, { "lb.pm-formula" }, { "lb.pm-formula-tip" })
    local formula = cell.add({ type = "textfield", name = "lb-pm-formula", text = param.formula or "", tags = tags, tooltip = { "lb.pm-formula-tip" } })
    formula.style.width = 300
    cell.add({ type = "label", name = "lb-pm-formula-state" }).style.font_color = shared.TONE.error
  elseif param.type == "choice" then
    local options_row = row_in(field(grid, { "lb.pm-f-options" }), 4)
    local options = options_row.add({ type = "textfield", name = "lb-pm-options",
      text = table.concat(param.options or {}, ", "), tags = tags, tooltip = { "lb.pm-options-tip" } })
    options.style.width = 300
    -- (typing sets the options, the check mark (or Enter) takes them over where they are used: the default and the conditions)
    tool_button(options_row, "lb-pm-options-ok", "utility/check_mark", { "lb.pm-options-ok" }, tags)
  elseif param.type == "entity" then
    allowed_cell(field(grid, { "lb.pm-f-allowed" }, { "lb.pm-allowed-tip" }), param)
  elseif param.type == "quality" then
    -- (what the quality is of: the building, its recipe, or what its filters let through; it decides what binding picks up)
    local targets = row_in(field(grid, { "lb.pm-f-quality-of" }, { "lb.pm-quality-of-tip" })).add({ type = "drop-down", name = "lb-pm-quality-of",
      items = { { "lb.pm-quality-of-all" }, { "lb.pm-quality-of-building" }, { "lb.pm-quality-of-recipe" }, { "lb.pm-quality-of-filter" } },
      selected_index = index_of(QUALITY_TARGETS, param.target or "all") or 1, tags = tags })
    targets.style.width = 180
  end
  bound_cell(field(grid, { "lb.pm-f-parts" }), player, param)
  rules_cell(field(grid, { "lb.pm-f-rules" }, { "lb.pm-f-rules-tip" }), player, param, list)
  show_formula_state(scroll, list, param)
end

-- What a design inside takes from this design's parameters (all of them, one line each).
local function values_passed(scroll, player, fields, child, list)
  local tags = link_tags(fields)
  local grid = field_grid(scroll)
  local any = false
  local definitions = library.read_all()
  local values = params.values({ params = list }, nil, definitions)
  for _, child_param in ipairs(child and child.params or {}) do
    any = true
    local ids, labels = { false }, { { "lb.pm-child-default" } }
    for _, param in ipairs(list) do
      if param.type == child_param.type and (param.type ~= "entity" or not child_param.entity_type or not param.entity_type
          or param.entity_type == child_param.entity_type) then
        ids[#ids + 1] = param.id
        labels[#labels + 1] = param.name
      end
    end
    local binding = fields.data.params and fields.data.params[child_param.id]
    local cell = field(grid, { "", child_param.name, " ←" })
    local row = row_in(cell, 6)
    local dropdown = row.add({ type = "drop-down", name = "lb-pm-link-param", items = labels,
      selected_index = index_of(ids, binding and binding.param or false) or 1,
      tags = { link = tags.link, pending = tags.pending, ids = ids, child = child_param.id } })
    dropdown.style.width = 180
    -- A value this design hands down that the design inside cannot take is said so (it keeps its own).
    local value = binding and binding.param and values[binding.param]
    if value ~= nil and not params.derived(child_param) then
      local taken = params.coerce(child_param, value, definitions)
      if taken ~= value then
        local problem = cell.add({ type = "label", name = "lb-pm-mismatch", caption = { "lb.pm-mismatch", shared.value_text(value), shared.value_text(taken) } })
        problem.style.font_color = shared.TONE.error
        problem.style.single_line = false
        problem.style.maximal_width = 380
      end
    end
    if not binding and not params.derived(child_param) then
      row.add({ type = "button", name = "lb-pm-forward", caption = { "lb.pm-forward" }, tooltip = { "lb.pm-forward-tip" },
        tags = { link = tags.link, pending = tags.pending, child = child_param.id } })
    end
  end
  if not any then
    muted(scroll.add({ type = "label", caption = { "lb.pm-child-none" } }))
  end
  return any
end

local function link_detail(scroll, player, entry, list)
  local fields = entry.fields
  local child = library.read(fields.definition)
  local tags = link_tags(fields)
  back_row(scroll, { "", child and child.name or "?", entry.count > 1 and { "", "  ×", entry.count } or "" })
  local grid = field_grid(scroll)
  -- Repeating: always on offer.
  local cell = field(grid, { "lb.pm-repeat" })
  local row = row_in(cell, 8)
  local loop = fields.loop
  if loop then
    if loop.grid then
      row.add({ type = "label", caption = { "lb.pm-repeat-now-grid", loop.count or 1, loop.grid.rows, { "lb.dir-" .. loop.direction }, loop.gap or 0,
        { "lb.dir-" .. loop.grid.direction }, loop.grid.gap or 0 } })
    else
      row.add({ type = "label", caption = { "lb.pm-repeat-now", entry.count, { "lb.dir-" .. loop.direction }, loop.gap or 0 } })
    end
    row.add({ type = "button", name = "lb-pm-repeat", caption = { "lb.pm-repeat-change" },
      tags = { link = tags.link, pending = tags.pending, direction = loop.direction } })
    row.add({ type = "button", name = "lb-pm-unrepeat", caption = { "lb.pm-repeat-stop" }, tooltip = { "lb.pm-repeat-stop-tip" },
      tags = { link = tags.link, pending = tags.pending, direction = loop.direction, gap = loop.gap } })
    -- How many times: as laid out, or from a number parameter (made here when there is none yet).
    local ids, labels = param_choices(list, "number", { "lb.pm-count-fixed" })
    local count_row = row_in(cell, 8)
    count_row.add({ type = "label", caption = { "lb.pm-link-count" } })
    local dropdown = count_row.add({ type = "drop-down", name = "lb-pm-link-count", items = labels,
      selected_index = index_of(ids, count_param_of(fields) or false) or 1, tags = { link = tags.link, pending = tags.pending, ids = ids } })
    dropdown.style.width = 160
    count_row.add({ type = "button", name = "lb-pm-count-new", caption = { "lb.pm-count-new" }, tooltip = { "lb.pm-count-new-tip" },
      tags = { link = tags.link, pending = tags.pending, count = loop.count or entry.count } })
    -- The number of rows of a grid of copies: as laid out, or from a number parameter.
    if loop.grid then
      local rows_param = loop.grid.rows_param
      if not fields.ref.pending then
        rows_param = fields.data.rows_param
      end
      local rows_row = row_in(cell, 8)
      rows_row.add({ type = "label", caption = { "lb.pm-link-rows" } })
      local rows_dropdown = rows_row.add({ type = "drop-down", name = "lb-pm-link-rows", items = labels,
        selected_index = index_of(ids, rows_param or false) or 1, tags = { link = tags.link, pending = tags.pending, ids = ids } })
      rows_dropdown.style.width = 160
      rows_row.add({ type = "button", name = "lb-pm-rows-new", caption = { "lb.pm-count-new" }, tooltip = { "lb.pm-count-new-tip" },
        tags = { link = tags.link, pending = tags.pending, count = loop.grid.rows } })
    end
  else
    local state = ui_state(player)
    local labels = {}
    for index, direction in ipairs(lab.REPEAT_DIRECTIONS) do
      labels[index] = { "lb.dir-" .. direction }
    end
    local dropdown = row.add({ type = "drop-down", name = "lb-pm-repeat-dir", items = labels,
      selected_index = state.repeat_dir or 1 })
    dropdown.style.width = 90
    row.add({ type = "button", name = "lb-pm-repeat", caption = { "lb.pm-repeat-make" }, tooltip = { "lb.pm-repeat-tip" },
      tags = { link = tags.link, pending = tags.pending } })
    shared.info_icon(row, { "lb.pm-count-after" })
  end
  -- Present only under conditions: one row for each (parameter, comparison, value), all of which must hold, as the game lists the
  -- conditions of a combinator, and one flat button to add another.
  local candidates = condition_params(list)
  if #candidates > 0 then
    local cell = field(grid, { "lb.pm-link-when" })
    local conditions = fields.data.when or {}
    if #conditions == 0 then
      muted(cell.add({ type = "label", caption = { "lb.pm-always" } }))
    end
    for position, condition in ipairs(conditions) do
      if position > 1 then
        muted(cell.add({ type = "label", caption = { "lb.pm-cond-and" } }))
      end
      condition_row(cell, list, candidates, { link = tags.link, pending = tags.pending, index = position }, condition)
    end
    local add = cell.add({ type = "button", name = "lb-pm-cond-add", caption = { "lb.pm-cond-add" }, tooltip = { "lb.pm-cond-add-tip" },
      tags = { link = tags.link, pending = tags.pending } })
    add.style.horizontally_stretchable = true
  end
  -- Which design it is.
  local ids, labels = param_choices(list, "design", { "lb.pm-design-fixed" })
  if #ids > 1 then
    local design = row_in(field(grid, { "lb.pm-link-design" }))
    local dropdown = design.add({ type = "drop-down", name = "lb-pm-link-design", items = labels,
      selected_index = index_of(ids, fields.data.design_param or false) or 1, tags = { link = tags.link, pending = tags.pending, ids = ids } })
    dropdown.style.width = 180
  end
  -- Its own parameters, which take their values from this design's.
  local heading = row_in(scroll, 10)
  heading.style.top_margin = 8
  heading.add({ type = "label", caption = { "lb.pm-passed" }, style = "caption_label" })
  local params_of_child = child and child.params or {}
  local waiting = false
  for _, child_param in ipairs(params_of_child) do
    local binding = fields.data.params and fields.data.params[child_param.id]
    waiting = waiting or (not binding and not params.derived(child_param))
  end
  if waiting then
    heading.add({ type = "button", name = "lb-pm-forward-all", caption = { "lb.pm-forward-all" }, tooltip = { "lb.pm-forward-all-tip" },
      tags = { link = tags.link, pending = tags.pending } })
  end
  values_passed(scroll, player, fields, child, list)
end

function gui.fill_params_editor(player)
  local frame = player.gui.screen[EDITOR]
  local scroll = frame and find_named(frame, "lb-pm-scroll")[1]
  if not (scroll and lab.open_for(player)) then
    return
  end
  scroll.clear()
  local list = lab.params(player)
  local state = lab.session_ui(player)
  local detail = state.detail
  local shown = false
  if detail and detail.kind == "param" then
    for _, param in ipairs(list) do
      if param.id == detail.id then
        param_detail(scroll, player, param, list)
        lab.highlight_param(player, param.id)
        shown = true
      end
    end
  elseif detail and detail.kind == "link" then
    for _, entry in ipairs(link_entries(player)) do
      if not shown and entry_matches(entry, detail) then
        link_detail(scroll, player, entry, list)
        shown = true
      end
    end
  end
  if not shown then
    state.detail = nil
    lab.clear_highlights(player)
    overview(scroll, player, list)
  end
end

-- The parameters window of a player whose edit has ended closes (it would change another design's parameters).
function gui.close_stale_params_windows()
  for _, player in pairs(game.connected_players) do
    local frame = player.gui.screen[EDITOR]
    if frame and not lab.open_for(player) then
      frame.destroy()
      if storage.lb.top and storage.lb.top[player.index] == EDITOR then
        storage.lb.top[player.index] = nil
      end
    end
    if storage.lb.binding and storage.lb.binding[player.index] and not lab.open_for(player) then
      storage.lb.binding[player.index] = nil
    end
  end
end

function gui.open_params_editor(player)
  if not lab.open_for(player) then
    return
  end
  destroy(player, EDITOR)
  local frame = player.gui.screen.add({ type = "frame", name = EDITOR, direction = "vertical" })
  frame.auto_center = true
  title_bar(frame, { "lb.pm-title" })
  open_window(player, frame)
  local inner = dialog_content(frame)
  inner.style.minimal_width = 760
  local scroll = inner.add({ type = "scroll-pane", name = "lb-pm-scroll", horizontal_scroll_policy = "never" })
  scroll.style.maximal_height = math.floor(player.display_resolution.height / (player.display_scale or 1) * 0.6)
  scroll.style.minimal_height = 120
  scroll.style.horizontally_stretchable = true
  -- (no button row: the window's work is done as it goes, so its only way out is the close button of its title bar, docs/gui-design.md rule 5)
  gui.fill_params_editor(player)
end

function gui.refresh_params_editor(player)
  lab.refresh_children(player)
  if player.gui.screen[EDITOR] then
    gui.fill_params_editor(player)
  end
  gui.build_banner_params(player)
end

-- The parameters window was closed (its Close button, the X of its title bar, Escape): what it showed ends with it, so the parts of a parameter
-- it was at are no longer framed, and it opens again at the list.
function gui.params_window_closed(player)
  gui.finish_params_renames(player)
  lab.clear_highlights(player)
  if lab.open_for(player) then
    lab.session_ui(player).detail = nil
  end
end

-- The window is shown at a parameter, or at a design inside (when `detail` is nil, at the list).
function gui.show_params_detail(player, detail)
  lab.session_ui(player).detail = detail
  if not detail then
    lab.clear_highlights(player)
  end
  gui.refresh_params_editor(player)
end

-- While the binding tool is in the hand the parameters window is out of the way, and this small strip says what is being bound, how many
-- parts follow it so far, and how to finish: the way back is written on the screen, not a trigger to guess.
local STRIP = "lb-bind-strip"

function gui.show_bind_strip(player, param)
  destroy(player, STRIP)
  local frame = player.gui.screen.add({ type = "frame", name = STRIP, direction = "vertical" })
  frame.auto_center = false
  local width = math.floor(player.display_resolution.width / (player.display_scale or 1))
  frame.location = { x = math.max(0, math.floor(width / 2) - 300), y = 56 }
  local row = frame.add({ type = "flow", direction = "horizontal", style = "player_input_horizontal_flow" })
  row.style.vertical_align = "center"
  row.add({ type = "label", caption = { "lb.pm-bind-strip", param.name }, style = "caption_label" })
  muted(row.add({ type = "label", name = "lb-pm-bind-count" }))
  local filler = row.add({ type = "empty-widget" })
  filler.style.horizontally_stretchable = true
  row.add({ type = "button", name = "lb-pm-bind-done", caption = { "lb.pm-bind-done" }, tooltip = { "lb.pm-bind-done-tip" },
    style = "confirm_button" })
  gui.update_bind_strip(player)
end

function gui.update_bind_strip(player)
  local frame = player.gui.screen[STRIP]
  local armed = lab.armed_binding(player)
  local label = frame and find_named(frame, "lb-pm-bind-count")[1]
  if label and armed then
    local sets, whens = lab.param_uses(player, armed.param)
    label.caption = { "lb.pm-bind-count", sets + whens }
  end
end

-- The player put the binding tool away: the window comes back at the parameter they were binding.
function gui.check_binding_ended(player)
  local armed = lab.armed_binding(player)
  if not armed or armed.tick == game.tick then
    return
  end
  local stack = player.cursor_stack
  if stack and stack.valid_for_read and stack.name == lab.BIND_TOOL then
    return
  end
  storage.lb.binding[player.index] = nil
  destroy(player, STRIP)
  if lab.open_for(player) then
    lab.session_ui(player).detail = { kind = "param", id = armed.param }
    gui.open_params_editor(player)
  end
end

-- A repeat was set from the window: the list shows the new loop.
function gui.params_after_repeat(player)
  local state = lab.session_ui(player)
  if state.detail and state.detail.kind == "link" then
    state.detail = nil
  end
  if player.gui.screen[EDITOR] then
    gui.fill_params_editor(player)
  end
end

-- ---------------------------------------------------------------------------------------------------------------------
-- The values window of a placement

local function value_control(row, param, value, tags, owner_id)
  local kind = param.type
  local name = "lb-pp-value"
  if kind == "recipe" or kind == "item" or kind == "fluid" or kind == "quality" then
    local button = row.add({ type = "choose-elem-button", name = name, elem_type = kind, tags = tags,
      elem_filters = kind == "recipe" and recipe_filters(param) or nil })
    button.elem_value = value
  elseif kind == "entity" then
    local candidates = library.entity_candidates(param)
    local button = row.add({ type = "choose-elem-button", name = name, elem_type = "entity", entity = value, tags = tags,
      elem_filters = #candidates > 0 and { { filter = "name", name = candidates } } or nil })
    button.elem_value = value
  elseif kind == "number" then
    local low, high = param.min, param.max
    if low and high and high > low and (high - low) <= 100000 then
      local slider = row.add({ type = "slider", name = "lb-pp-slider", minimum_value = low, maximum_value = high,
        value = value, value_step = param.integer and 1 or (high - low) / 100, discrete_slider = param.integer == true,
        tags = tags })
      slider.style.width = 160
    end
    local field = number_field(row, "lb-pp-number", value, 70, tags, not param.integer)
    field.text = tostring(value)
  elseif kind == "boolean" then
    row.add({ type = "checkbox", name = "lb-pp-bool", state = value == true, tags = tags })
  elseif kind == "choice" then
    local dropdown = row.add({ type = "drop-down", name = "lb-pp-choice", items = #(param.options or {}) > 0 and param.options or { "" },
      selected_index = index_of(param.options or {}, value) or 1, tags = tags })
    dropdown.style.width = 140
  elseif kind == "design" then
    local ids, names = design_choices(param.options, owner_id, game.get_player(row.player_index))
    local dropdown = row.add({ type = "drop-down", name = "lb-pp-design", items = #names > 0 and names or { "" },
      selected_index = index_of(ids, value) or 1, tags = { param = param.id, ids = ids } })
    dropdown.style.width = 220
  end
end

-- What the window says about the placement: whether it follows the values, and any value a design inside cannot take
-- (it keeps its own, so nothing would show otherwise).
local function show_status(frame, instance)
  local status = find_named(frame, "lb-pp-status")[1]
  if status then
    local conflicts = #instance.conflicts
    status.caption = conflicts > 0 and { "lb.pp-conflicts", conflicts } or { "lb.pp-in-sync" }
    status.style.font_color = conflicts > 0 and shared.TONE.warn or shared.TONE.ok
  end
  local problems = find_named(frame, "lb-pp-problems")[1]
  if problems then
    problems.clear()
    local definitions = library.peek_all()
    local list = parametrize.mismatches(instance)
    for index, item in ipairs(list) do
      if index > 3 then
        muted(problems.add({ type = "label", caption = { "lb.pp-problem-more", #list - 3 } }))
        break
      end
      local parent_param = params.find(definitions[item.design], item.parent_param)
      local child = definitions[item.child]
      local line = problems.add({ type = "label", name = "lb-pp-problem-" .. index, caption = { "lb.pp-problem", parent_param and parent_param.name or "?",
        shared.value_text(item.value), child and child.name or "?", item.child_param, shared.value_text(item.taken) } })
      line.style.single_line = false
      line.style.maximal_width = 400
      line.style.font_color = shared.TONE.error
    end
  end
end

function gui.fill_instance_params(player, instance_id)
  local frame = player.gui.screen[VALUES]
  local body = frame and find_named(frame, "lb-pp-body")[1]
  local instance = instances.get(instance_id)
  if not (body and instance) then
    return
  end
  body.clear()
  local definition, values = parametrize.values(instance)
  if not definition then
    return
  end
  for _, param in ipairs(definition.params or {}) do
    local row = row_in(body, 10)
    local label = row.add({ type = "label", caption = param.name, style = "caption_label" })
    label.style.width = 140
    local tags = { param = param.id }
    if params.derived(param) then
      row.add({ type = "label", name = "lb-pp-derived", caption = shared.value_text(values[param.id]), tags = tags })
      muted(row.add({ type = "label", caption = (param.formula and param.formula ~= "") and { "lb.pp-derived", param.formula } or { "lb.pp-by-rules" } }))
    else
      value_control(row, param, values[param.id], tags, instance.definition)
    end
  end
  show_status(frame, instance)
end

-- While a slider is being dragged the controls are not built again (that would take the slider out of the player's hand and
-- it would jump back): only the number beside it, the worked-out values and the status are brought up to date.
function gui.refresh_instance_values(player, instance_id)
  local frame = player.gui.screen[VALUES]
  local instance = instances.get(instance_id)
  if not (frame and instance) then
    return
  end
  local _, values = parametrize.values(instance)
  for _, field in ipairs(find_named(frame, "lb-pp-number")) do
    local value = values[field.tags.param]
    if value ~= nil and tonumber(field.text) ~= value then
      field.text = tostring(value)
    end
  end
  for _, label in ipairs(find_named(frame, "lb-pp-derived")) do
    local value = values[label.tags.param]
    if value ~= nil then
      label.caption = tostring(value)
    end
  end
  show_status(frame, instance)
end

function gui.open_instance_params(player, instance_id)
  local instance = instances.get(instance_id)
  local definition = instance and library.read(instance.definition)
  if not (definition and params.has(definition)) then
    return
  end
  destroy(player, VALUES)
  local frame = player.gui.screen.add({ type = "frame", name = VALUES, direction = "vertical", tags = { instance = instance_id } })
  frame.auto_center = true
  title_bar(frame, { "lb.pp-title", definition.name })
  open_window(player, frame)
  local inner = dialog_content(frame)
  inner.style.minimal_width = 440
  local body = inner.add({ type = "flow", name = "lb-pp-body", direction = "vertical" })
  body.style.vertical_spacing = 8
  -- What is chosen here is seen on this placement first; this button then gives every other placement of the design the same. Taking the
  -- design's own values back is an action beside it, not the window's way out (that is the close button of its title bar, docs/gui-design.md rule 5).
  local actions = inner.add({ type = "flow", direction = "horizontal" })
  actions.style.top_margin = 8
  actions.style.horizontal_spacing = 8
  actions.add({ type = "button", name = "lb-pp-all", caption = { "lb.pp-all" }, tooltip = { "lb.pp-all-tip" } })
  shared.filler(actions)
  actions.add({ type = "button", name = "lb-pp-reset", caption = { "lb.pp-reset" } })
  local status = inner.add({ type = "label", name = "lb-pp-status" })
  status.style.top_margin = 4
  inner.add({ type = "flow", name = "lb-pp-problems", direction = "vertical" })
  gui.fill_instance_params(player, instance_id)
end

-- A placement was just made: the window of its values opens, when its design has parameters.
function gui.params_placed(player, instance)
  if player and player.valid and player.mod_settings["lb-ask-params"].value and parametrize.has_params(instance)
      and library.asks_values(instance.definition) then
    gui.open_instance_params(player, instance.id)
  end
end

local function instance_of_values_window(player)
  local frame = player.gui.screen[VALUES]
  return frame and frame.tags and frame.tags.instance, frame
end

-- A value was changed in the window of a placement: it is applied to this placement at once. A slider being dragged
-- changes its value many times a second, and each change puts the placement in sync again: such a change is made at most
-- every DRAG_GAP ticks, and the last one when the dragging pauses (see gui.flush_param_drags).
local DRAG_GAP = 15
local DRAG_PAUSE = 5

local function apply_now(player, instance_id, param_id, value, dragging)
  parametrize.set(instance_id, { [param_id] = value })
  -- (a placement belongs to everyone: a design its parameter names is everyone's too)
  if type(value) == "string" and library.exists(value) then
    shared.sharing.share(value)
  end
  if dragging then
    gui.refresh_instance_values(player, instance_id)
  else
    gui.refresh_open()
    gui.fill_instance_params(player, instance_id)
  end
end

local function apply_value(player, param_id, value, dragging)
  local instance_id = instance_of_values_window(player)
  local instance = instance_id and instances.get(instance_id)
  if not instance then
    return
  end
  if not dragging then
    local drags = storage.lb.param_drags
    if drags then
      drags[player.index] = nil
    end
    apply_now(player, instance_id, param_id, value, false)
    return
  end
  storage.lb.param_drags = storage.lb.param_drags or {}
  local drag = storage.lb.param_drags[player.index] or { applied = -DRAG_GAP }
  storage.lb.param_drags[player.index] = drag
  drag.instance, drag.param, drag.value, drag.changed = instance_id, param_id, value, game.tick
  if game.tick - drag.applied >= DRAG_GAP then
    drag.applied, drag.waiting = game.tick, false
    apply_now(player, instance_id, param_id, value, true)
  else
    drag.waiting = true
  end
end

-- The last value of a slider that stopped moving is applied, and the windows that show placements are redrawn once.
function gui.flush_param_drags(tick)
  for player_index, drag in pairs(storage.lb.param_drags or {}) do
    if tick - drag.changed >= DRAG_PAUSE then
      storage.lb.param_drags[player_index] = nil
      local player = game.get_player(player_index)
      if player and player.valid and instances.get(drag.instance) then
        if drag.waiting then
          parametrize.set(drag.instance, { [drag.param] = drag.value })
          if player.gui.screen[VALUES] then
            gui.refresh_instance_values(player, drag.instance)
          end
        end
        gui.refresh_open()
      end
    end
  end
end

-- ---------------------------------------------------------------------------------------------------------------------
-- Events

local function param_of(player, element)
  local id = element.tags and element.tags.param
  local list = lab.open_for(player) and lab.params(player) or {}
  for _, param in ipairs(list) do
    if param.id == id then
      return param, list
    end
  end
  return nil, list
end

-- The formulas follow the parameters that were renamed while the window was open.
local function finish_renames(player)
  if lab.open_for(player) then
    lab.apply_renames(player)
  end
end

gui.finish_params_renames = finish_renames

-- A text field of one of the two windows changed.
function gui.params_text(player, element)
  local name = element.name
  if name == "lb-pp-number" then
    local number = tonumber(element.text)
    -- Typing "1" on the way to "12" would build in between: a number is taken when it is confirmed (see params_confirmed).
    return number ~= nil
  end
  if name == "lb-pm-rule-number" then
    local param = param_of(player, element)
    local rule = param and param.rules and param.rules[element.tags.rule]
    local number = tonumber(element.text)
    if rule and number ~= nil then
      rule.value = number
    end
    return true
  end
  if name == "lb-pm-cond-number" then
    -- (the number of a condition is taken as it is typed, not only on Enter: leaving the field by a click must keep it)
    local tags = element.tags
    local number = tonumber(element.text)
    if number ~= nil then
      each_conditions(player, tags, function(when)
        local current = when[tags.index]
        if current then
          current.value = number
        end
      end)
    end
    return true
  end
  local param, list = param_of(player, element)
  if not param then
    return false
  end
  if name == "lb-pm-name" then
    local wanted = params.clean_name(element.text)
    local frame = player.gui.screen[EDITOR]
    local state = frame and find_named(frame, "lb-pm-name-state")[1]
    local notes = lab.session_ui(player).name_notes
    if notes then
      notes[param.id] = nil
    end
    for _, other in ipairs(list) do
      if other ~= param and other.name == wanted then
        if state then
          state.caption = { "lb.pm-name-taken", wanted }
        end
        return true
      end
    end
    if state then
      state.caption = ""
    end
    if element.text ~= "" then
      -- The formulas follow the name when the typing is done (a word half typed must not be written into them).
      lab.note_rename(player, param.id, param.name)
      lab.update_param(player, param.id, "name", wanted, true)
    end
  elseif name == "lb-pm-number-default" then
    lab.update_param(player, param.id, "default", tonumber(element.text))
  elseif name == "lb-pm-min" or name == "lb-pm-max" then
    lab.update_param(player, param.id, name == "lb-pm-min" and "min" or "max", tonumber(element.text))
  elseif name == "lb-pm-formula" then
    lab.update_param(player, param.id, "formula", element.text)
    local frame = player.gui.screen[EDITOR]
    if frame then
      show_formula_state(frame, list, param)
    end
  elseif name == "lb-pm-options" then
    lab.update_param(player, param.id, "options", element.text)
  else
    return false
  end
  return true
end

-- Enter in a text field: the value is taken (a placement's number), or the editor is drawn again with what was typed.
function gui.params_confirmed(player, element)
  local name = element.name
  if name == "lb-pp-number" then
    local number = tonumber(element.text)
    if number ~= nil then
      apply_value(player, element.tags.param, number)
    end
    return true
  end
  if name == "lb-pm-cond-number" then
    local tags = element.tags
    local number = tonumber(element.text)
    if number ~= nil then
      each_conditions(player, tags, function(when)
        local current = when[tags.index]
        if current then
          current.value = number
        end
      end)
    end
    return true
  end
  if name:sub(1, 6) == "lb-pm-" then
    local param = param_of(player, element)
    if param and name == "lb-pm-name" then
      lab.note_rename(player, param.id, param.name)
      lab.update_param(player, param.id, "name", element.text, true)
      finish_renames(player)
      -- A name that was taken (or is a word of the formulas) comes out as another one: the window says so.
      local notes = lab.session_ui(player).name_notes or {}
      lab.session_ui(player).name_notes = notes
      local wanted = params.clean_name(element.text)
      notes[param.id] = wanted ~= "" and wanted ~= param.name and wanted or nil
    elseif param and name == "lb-pm-options" and param.type == "choice" then
      -- The default is one of the options once the typing is done.
      local still = false
      for _, option in ipairs(param.options or {}) do
        still = still or option == param.default
      end
      if not still then
        param.default = (param.options or {})[1]
      end
    end
    gui.refresh_params_editor(player)
    return true
  end
  return false
end

function gui.params_elem(player, element)
  local name = element.name
  if name == "lb-pp-value" then
    apply_value(player, element.tags.param, element.elem_value)
    return true
  end
  if name == "lb-pm-allowed" then
    local param = param_of(player, element)
    if param then
      local options = {}
      for index, option in ipairs(param.options or {}) do
        options[index] = option
      end
      local value = element.elem_value
      if value == nil then
        table.remove(options, element.tags.index)
      else
        options[element.tags.index] = value
      end
      -- Each building once; the building the parameter starts as is always one of them.
      local seen, kept = {}, {}
      for _, option in ipairs(options) do
        if option and not seen[option] then
          seen[option] = true
          kept[#kept + 1] = option
        end
      end
      if #kept > 0 and param.default and not seen[param.default] then
        table.insert(kept, 1, param.default)
      end
      param.options = kept
      gui.refresh_params_editor(player)
    end
    return true
  end
  if name == "lb-pm-rule-value" then
    local param = param_of(player, element)
    local rule = param and param.rules and param.rules[element.tags.rule]
    if rule then
      rule.value = element.elem_value
    end
    return true
  end
  if name == "lb-pm-default" then
    local param = param_of(player, element)
    if param then
      lab.update_param(player, param.id, "default", element.elem_value)
      gui.refresh_params_editor(player)
    end
    return true
  end
  return false
end

function gui.params_checked(player, element)
  local name = element.name
  if name == "lb-pp-bool" then
    apply_value(player, element.tags.param, element.state)
    return true
  elseif name == "lb-pm-ask" then
    local open_meta = lab.meta(player)
    if open_meta then
      open_meta.ask_params = element.state
    end
    return true
  elseif name == "lb-pm-rule-bool" then
    local param = param_of(player, element)
    local rule = param and param.rules and param.rules[element.tags.rule]
    if rule then
      rule.value = element.state
    end
    return true
  elseif name == "lb-pm-integer" or name == "lb-pm-default-bool" then
    local param = param_of(player, element)
    if param then
      lab.update_param(player, param.id, name == "lb-pm-integer" and "integer" or "default", element.state)
    end
    return true
  end
  return false
end

function gui.params_slider(player, element)
  if element.name == "lb-pp-slider" then
    local param = (function()
      local instance_id = instance_of_values_window(player)
      local instance = instance_id and instances.get(instance_id)
      return instance and params.find(library.read(instance.definition), element.tags.param)
    end)()
    local value = element.slider_value
    if param and param.integer then
      value = math.floor(value + 0.5)
    end
    apply_value(player, element.tags.param, value, true)
    return true
  end
  return false
end

-- A choice of a drop-down in one of the two windows.
function gui.params_selected(player, element)
  local name, tags, index = element.name, element.tags or {}, element.selected_index
  if name == "lb-pp-choice" then
    local instance = instances.get(instance_of_values_window(player))
    local param = instance and params.find(library.read(instance.definition), tags.param)
    if param and param.options then
      apply_value(player, tags.param, param.options[index])
    end
    return true
  elseif name == "lb-pp-design" then
    apply_value(player, tags.param, tags.ids[index])
    return true
  elseif name == "lb-pm-repeat-dir" then
    ui_state(player).repeat_dir = index
    return true
  end
  if name:sub(1, 6) ~= "lb-pm-" then
    return false
  end
  if name == "lb-pm-type" then
    local param = param_of(player, element)
    if param then
      local kind = TYPES[index]
      if kind ~= param.type then
        -- (a name still the one it was given for its kind follows the new kind)
        local base = param.name:match("^(.-)%d*$")
        if base == param.type then
          lab.update_param(player, param.id, "name", kind)
        end
        -- A parameter of another kind starts again: what was bound to it is let go of.
        lab.release_param(player, param.id)
        lab.clear_param_links(player, param.id)
        param.type, param.default, param.min, param.max, param.integer, param.formula, param.options, param.entity_type =
          kind, nil, nil, nil, nil, nil, nil, nil
        param.categories = nil
        param.rules = nil
        if kind == "number" then
          param.default, param.min, param.integer = 1, 1, true
        elseif kind == "boolean" then
          param.default = false
        elseif kind == "choice" then
          param.options, param.default = { "a", "b" }, "a"
        end
        gui.refresh_params_editor(player)
      end
    end
    return true
  elseif name == "lb-pm-default-choice" then
    local param = param_of(player, element)
    if param then
      lab.update_param(player, param.id, "default", (param.options or {})[index])
    end
    return true
  elseif name == "lb-pm-quality-of" then
    local param = param_of(player, element)
    local target = QUALITY_TARGETS[index]
    if param and target then
      -- (what is bound stays bound as it was: binding again picks up by the new choice)
      param.target = target ~= "all" and target or nil
      gui.refresh_params_editor(player)
    end
    return true
  elseif name == "lb-pm-default-design" then
    local param = param_of(player, element)
    if param then
      lab.update_param(player, param.id, "default", tags.ids[index])
    end
    return true
  elseif name == "lb-pm-cond" then
    local param = param_of(player, element)
    if param then
      ui_state(player).cond[param.id] = param.type == "boolean" and { op = index == 2 and "falsy" or "truthy" }
        or { op = "==", value = (param.options or {})[index] }
    end
    return true
  end
  if name == "lb-pm-rule-choice" or name == "lb-pm-rule-design" then
    local param = param_of(player, element)
    local rule = param and param.rules and param.rules[tags.rule]
    if rule then
      rule.value = name == "lb-pm-rule-design" and tags.ids[index] or (param.options or {})[index]
    end
    return true
  end
  if name == "lb-pm-cond-param" or name == "lb-pm-cond-op" or name == "lb-pm-cond-value" then
    local list = lab.params(player)
    each_conditions(player, tags, function(when)
      local current = when[tags.index]
      if not current then
        return
      end
      if name == "lb-pm-cond-param" then
        when[tags.index] = default_condition(params.find({ params = list }, tags.ids[index]))
      elseif name == "lb-pm-cond-op" then
        local chosen = params.find({ params = list }, current.param)
        current.op = COMPARISONS[chosen and chosen.type or "boolean"][index]
      else
        local chosen = params.find({ params = list }, current.param)
        current.value = (chosen and chosen.options or {})[index]
      end
    end)
    -- (another parameter has other comparisons and values: the rows are drawn again)
    if name == "lb-pm-cond-param" then
      gui.refresh_params_editor(player)
    end
    return true
  end
  -- Choices about a design inside this one.
  local ref = tags.pending and { pending = tags.pending } or { link = tags.link }
  local fields = lab.link_fields(player, ref)
  if not fields then
    return true
  end
  local list = lab.params(player)
  if false then
  elseif name == "lb-pm-link-count" then
    local chosen = tags.ids[index] or nil
    each_in_loop(player, fields, function(member)
      if member.ref.pending then
        member.loop.count_param = chosen
      else
        member.data.count_param = chosen
      end
    end)
  elseif name == "lb-pm-link-rows" then
    local chosen = tags.ids[index] or nil
    each_in_loop(player, fields, function(member)
      if member.ref.pending then
        if member.loop and member.loop.grid then
          member.loop.grid.rows_param = chosen
        end
      else
        member.data.rows_param = chosen
      end
    end)
  elseif name == "lb-pm-link-design" then
    local chosen = tags.ids[index] or nil
    each_in_loop(player, fields, function(member)
      member.data.design_param = chosen
    end)
    redraw_boxes(player)
  elseif name == "lb-pm-link-param" then
    local chosen = tags.ids[index] or nil
    each_in_loop(player, fields, function(member)
      member.data.params = member.data.params or {}
      member.data.params[tags.child] = chosen and { param = chosen } or nil
    end)
    -- (The button that passes the rest on shows only while some are not passed.)
    gui.refresh_params_editor(player)
  end
  return true
end

-- The placement values window was closed (its title bar): the renames typed in it are kept.
function gui.params_values_closed(player)
  finish_renames(player)
end

function gui.params_click(player, element)
  local name, tags = element.name, element.tags or {}
  if name == "lb-pm-add-open" or name:sub(1, 10) == "lb-pm-add-" then
    local kind = name == "lb-pm-add-open" and "number" or name:sub(11)
    local param = lab.add_param(player, kind, kind)
    -- A new parameter is set up at once.
    lab.session_ui(player).detail = param and { kind = "param", id = param.id } or nil
    gui.refresh_params_editor(player)
  elseif name == "lb-pm-remove" then
    local before = lab.snapshot_params(player)
    lab.remove_param(player, tags.param)
    if before then
      shared.offer_undo(player, { "lb.undo-param-removed" }, "params", before)
    end
    local detail = lab.session_ui(player).detail
    if detail and detail.kind == "param" and detail.id == tags.param then
      lab.session_ui(player).detail = nil
    end
    gui.refresh_params_editor(player)
  elseif name == "lb-pm-edit" then
    gui.show_params_detail(player, { kind = "param", id = tags.param })
  elseif name == "lb-pm-link-edit" then
    gui.show_params_detail(player, { kind = "link", loop = tags.loop, link = tags.link, pending = tags.pending })
  elseif name == "lb-pm-back" then
    finish_renames(player)
    gui.show_params_detail(player, nil)
  elseif name == "lb-pm-allowed-clear" then
    local param = param_of(player, element)
    if param then
      param.options = nil
      gui.refresh_params_editor(player)
    end
  elseif name == "lb-pm-repeat" then
    local direction = tags.direction or lab.REPEAT_DIRECTIONS[ui_state(player).repeat_dir or 1]
    gui.build_repeat(player, { link = tags.link, pending = tags.pending }, direction)
  elseif name == "lb-pm-cond-add" or name == "lb-pm-cond-del" then
    local list = lab.params(player)
    local candidates = {}
    for _, candidate in ipairs(condition_params(list)) do
      if candidate.id ~= tags.param then
        candidates[#candidates + 1] = candidate
      end
    end
    if #candidates > 0 then
      each_conditions(player, tags, function(when)
        if name == "lb-pm-cond-add" then
          when[#when + 1] = default_condition(candidates[1])
        else
          table.remove(when, tags.index)
        end
      end)
    end
    gui.refresh_params_editor(player)
  elseif name == "lb-pm-rule-add" or name == "lb-pm-rule-del" then
    local param = param_of(player, element)
    if param then
      if name == "lb-pm-rule-add" then
        local first
        for _, candidate in ipairs(condition_params(lab.params(player))) do
          first = first or (candidate.id ~= param.id and candidate or nil)
        end
        if first then
          param.rules = param.rules or {}
          param.rules[#param.rules + 1] = { when = { default_condition(first) }, value = param.default }
        end
      else
        table.remove(param.rules or {}, tags.rule)
        if param.rules and #param.rules == 0 then
          param.rules = nil
        end
      end
    end
    gui.refresh_params_editor(player)
  elseif name == "lb-pm-options-ok" then
    local frame = player.gui.screen[EDITOR]
    local field = frame and find_named(frame, "lb-pm-options")[1]
    if field then
      gui.params_confirmed(player, field)
    end
  elseif name == "lb-pm-design-release" then
    -- The designs inside that this parameter picks go back to the design they were placed as.
    local before = lab.snapshot_params(player)
    for _, link in ipairs(lab.link_fields_all(player)) do
      if link.data.design_param == tags.param then
        link.data.design_param = nil
      end
    end
    if before then
      shared.offer_undo(player, { "lb.undo-param-released" }, "params", before)
    end
    redraw_boxes(player)
    gui.refresh_params_editor(player)
  elseif name == "lb-pm-pick-design" then
    build_design_picker(player, { param = tags.param, rule = tags.rule }, "")
  elseif name == "lb-pm-dp-go" or name:sub(1, 15) == "lb-pm-dp-crumb-" then
    local pick = storage.lb.design_pick and storage.lb.design_pick[player.index]
    if pick then
      build_design_picker(player, pick.target, tags.path)
    end
  elseif name == "lb-pm-dp-pick" then
    local pick = storage.lb.design_pick and storage.lb.design_pick[player.index]
    if pick then
      local param
      for _, candidate in ipairs(lab.open_for(player) and lab.params(player) or {}) do
        if candidate.id == pick.target.param then
          param = candidate
        end
      end
      if param then
        if pick.target.rule then
          local rule = param.rules and param.rules[pick.target.rule]
          if rule then
            rule.value = tags.id
          end
        else
          lab.update_param(player, param.id, "default", tags.id)
        end
      end
      destroy(player, DESIGN_PICK)
      -- (the window below it comes back to the front)
      if storage.lb.top and storage.lb.top[player.index] == DESIGN_PICK then
        storage.lb.top[player.index] = nil
        gui.restore_under(player)
      end
      gui.refresh_params_editor(player)
    end
  elseif name == "lb-pm-design-place" then
    -- The design goes into the hand: wherever the player puts it, it is the one this parameter picks (see lab.add_pending_link).
    local param = param_of(player, element)
    local open = param and lab.open_for(player) and storage.lb.lab.open[player.index]
    if param and param.default and open then
      open.arm_design = { definition = param.default, param = param.id }
      player.cursor_stack.set_stack(library.stack(param.default))
      -- (gone when put away, not left in the inventory)
      pcall(function()
        player.cursor_stack_temporary = true
      end)
      player.print({ "", { "lb.prefix" }, " ", { "lb.design-place-armed" } })
    end
  elseif name == "lb-pm-count-new" then
    local fields = lab.link_fields(player, { link = tags.link, pending = tags.pending })
    local param = fields and lab.add_param(player, "number", "count")
    if param then
      param.default = tags.count or 1
      each_in_loop(player, fields, function(member)
        if member.ref.pending then
          member.loop.count_param = param.id
        else
          member.data.count_param = param.id
        end
      end)
    end
    gui.refresh_params_editor(player)
  elseif name == "lb-pm-rows-new" then
    local fields = lab.link_fields(player, { link = tags.link, pending = tags.pending })
    local param = fields and lab.add_param(player, "number", "rows")
    if param then
      param.default = tags.count or 1
      each_in_loop(player, fields, function(member)
        if member.ref.pending then
          if member.loop and member.loop.grid then
            member.loop.grid.rows_param = param.id
          end
        else
          member.data.rows_param = param.id
        end
      end)
    end
    gui.refresh_params_editor(player)
  elseif name == "lb-pm-unrepeat" then
    local fields = lab.link_fields(player, { link = tags.link, pending = tags.pending })
    if fields then
      each_in_loop(player, fields, function(member)
        if member.ref.pending then
          if member.loop then
            member.loop.count_param = nil
            if member.loop.grid then
              member.loop.grid.rows_param = nil
            end
          end
        else
          member.data.count_param = nil
          member.data.rows_param = nil
        end
      end)
      lab.set_loop(player, { link = tags.link, pending = tags.pending }, tags.direction or "east", 1, tags.gap or 0)
    end
    gui.build_banner(player)
    gui.params_after_repeat(player)
  elseif name == "lb-pm-forward" or name == "lb-pm-forward-all" then
    local fields = lab.link_fields(player, { link = tags.link, pending = tags.pending })
    local child = fields and library.read(fields.definition)
    if child then
      for _, child_param in ipairs(child.params or {}) do
        local bound = fields.data.params and fields.data.params[child_param.id]
        if (name == "lb-pm-forward-all" or child_param.id == tags.child) and not bound
            and not params.derived(child_param) then
          local param = lab.forward_param(player, child_param)
          each_in_loop(player, fields, function(member)
            member.data.params = member.data.params or {}
            member.data.params[child_param.id] = { param = param.id }
          end)
        end
      end
    end
    gui.refresh_params_editor(player)
  elseif name == "lb-pm-bind-done" then
    -- Putting the tool away is what ends binding (check_binding_ended brings the window back).
    player.clear_cursor()
    if lab.armed_binding(player) then
      gui.check_binding_ended(player)
    end
  elseif name == "lb-pm-release" then
    local before = lab.snapshot_params(player)
    lab.release_param(player, tags.param)
    if before then
      shared.offer_undo(player, { "lb.undo-param-released" }, "params", before)
    end
    gui.refresh_params_editor(player)
  elseif name == "lb-pm-bind" then
    local param = param_of(player, element)
    if not param then
      return
    end
    local state = ui_state(player)
    local condition = state.cond[param.id]
    if (param.type == "boolean" or param.type == "choice") and not condition then
      condition = param.type == "boolean" and { op = "truthy" } or { op = "==", value = (param.options or {})[1] }
    end
    lab.arm_binding(player, param.id, condition)
    finish_renames(player)
    local frame = player.gui.screen[EDITOR]
    if frame then
      frame.destroy()
    end
    storage.lb.top[player.index] = nil
    gui.restore_under(player)
    gui.show_bind_strip(player, param)
  elseif name == "lb-pp-reset" then
    local instance_id = instance_of_values_window(player)
    if instance_id then
      local instance = instances.get(instance_id)
      if not instance then
        return
      end
      parametrize.reset(instance_id)
      gui.refresh_open()
      gui.fill_instance_params(player, instance_id)
    end
  elseif name == "lb-pp-all" then
    local instance_id = instance_of_values_window(player)
    local count = instance_id and parametrize.copy_to_others(instance_id)
    if count then
      gui.refresh_open()
      gui.fill_instance_params(player, instance_id)
      player.print({ "", { "lb.prefix" }, " ", { "lb.pp-all-done", count } })
    end
  elseif name == "lb-pp-open" then
    gui.open_instance_params(player, tags.instance)
  elseif name == "lb-params-open" then
    gui.open_params_editor(player)
  end
end

shared.PARAMS_EDITOR, shared.PARAMS_VALUES = EDITOR, VALUES
