-- The windows of design parameters (see core/params.lua):
--   * the parameters editor, opened from the editing panel: the parameters of the design being edited, which parts use
--     them (bound with the binding tool), and what the designs inside it get from them;
--   * the values window of a placement: the values of its design's parameters, changed with the effect at once.
local shared = require("runtime.gui_shared")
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
local function design_choices(options, owner_id)
  local entries = {}
  local definitions = library.read_all()
  for id, definition in pairs(definitions) do
    -- A design cannot be put in the place of one inside itself, nor can one that contains it.
    if id ~= owner_id and not (owner_id and shared.sync.depends_on(definitions, id, owner_id)) then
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

-- A section: a recessed frame with a heading, as the editing panel's.
local function section(parent, title)
  local frame = parent.add({ type = "frame", style = "bordered_frame", direction = "vertical" })
  frame.style.horizontally_stretchable = true
  frame.style.bottom_margin = 6
  if title then
    frame.add({ type = "label", caption = title, style = "caption_label" }).style.bottom_margin = 4
  end
  return frame
end

local function row_in(parent, spacing)
  local row = parent.add({ type = "flow", direction = "horizontal" })
  row.style.vertical_align = "center"
  row.style.horizontal_spacing = spacing or 6
  return row
end

local function number_field(parent, name, value, width, tags, decimals)
  local field = parent.add({ type = "textfield", name = name, text = value ~= nil and tostring(value) or "", numeric = true,
    allow_decimal = decimals ~= false, allow_negative = true, tags = tags })
  field.style.width = width or 64
  return field
end

-- ---------------------------------------------------------------------------------------------------------------------
-- The parameters editor

local function default_row(card, player, param)
  local tags = { param = param.id }
  local row = row_in(card)
  local kind = param.type
  local sets = lab.param_uses(player, param.id)
  row.add({ type = "label", caption = { "lb.pm-default" } })
  if kind == "recipe" or kind == "item" or kind == "fluid" or kind == "quality" then
    local button = row.add({ type = "choose-elem-button", name = "lb-pm-default", elem_type = kind, tags = tags,
      elem_filters = kind == "recipe" and recipe_filters(param) or nil })
    button.elem_value = param.default
    -- The parts that hold the value would not follow it, except for the recipes, which are put on the machines.
    if sets > 0 and kind ~= "recipe" then
      button.enabled = false
      button.tooltip = { "lb.pm-default-locked" }
    end
  elseif kind == "entity" then
    if param.default then
      row.add({ type = "sprite", sprite = "entity/" .. param.default })
      row.add({ type = "label", caption = { "entity-name." .. param.default } })
    else
      muted(row.add({ type = "label", caption = { "lb.pm-bind-first" } }))
    end
  elseif kind == "number" then
    local field = number_field(row, "lb-pm-number-default", param.default, 70, tags)
    -- The parts that hold the value would not follow it.
    if sets > 0 then
      field.enabled = false
      field.tooltip = { "lb.pm-default-locked" }
    end
    row.add({ type = "label", caption = { "lb.pm-min" } })
    number_field(row, "lb-pm-min", param.min, 56, tags)
    row.add({ type = "label", caption = { "lb.pm-max" } })
    number_field(row, "lb-pm-max", param.max, 56, tags)
    row.add({ type = "checkbox", name = "lb-pm-integer", caption = { "lb.pm-integer" }, state = param.integer == true, tags = tags })
  elseif kind == "boolean" then
    row.add({ type = "checkbox", name = "lb-pm-default-bool", caption = { "lb.pm-on" }, state = param.default == true, tags = tags })
  elseif kind == "choice" then
    local field = row.add({ type = "textfield", name = "lb-pm-options", text = table.concat(param.options or {}, ", "), tags = tags,
      tooltip = { "lb.pm-options-tip" } })
    field.style.width = 200
    local dropdown = row.add({ type = "drop-down", name = "lb-pm-default-choice", items = #(param.options or {}) > 0 and param.options or { "" },
      selected_index = index_of(param.options or {}, param.default) or 1, tags = tags })
    dropdown.style.width = 110
  elseif kind == "design" then
    local ids, names = design_choices(param.options, lab.open_for(player))
    local dropdown = row.add({ type = "drop-down", name = "lb-pm-default-design", items = #names > 0 and names or { "" },
      selected_index = index_of(ids, param.default) or 1, tags = { param = param.id, ids = ids } })
    dropdown.style.width = 220
  end
end

-- "Used by 3 parts" (and "2 designs inside").
local function uses_caption(parts, inside)
  if inside > 0 then
    return { "lb.pm-uses-inside", parts, inside }
  end
  return { "lb.pm-uses", parts }
end

local function bind_row(card, player, param)
  local kind = param.type
  if kind == "design" then
    muted(card.add({ type = "label", caption = { "lb.pm-design-hint" } }))
    return
  end
  local tags = { param = param.id }
  local sets, whens = lab.param_uses(player, param.id)
  local row = row_in(card)
  if kind == "boolean" or kind == "choice" then
    row.add({ type = "label", caption = { "lb.pm-shown-when" } })
    local state = ui_state(player)
    local condition = state.cond[param.id]
    if kind == "boolean" then
      local dropdown = row.add({ type = "drop-down", name = "lb-pm-cond", items = { { "lb.pm-on" }, { "lb.pm-off" } },
        selected_index = condition and condition.op == "falsy" and 2 or 1, tags = tags })
      dropdown.style.width = 80
    else
      local dropdown = row.add({ type = "drop-down", name = "lb-pm-cond", items = #(param.options or {}) > 0 and param.options or { "" },
        selected_index = condition and index_of(param.options or {}, condition.value) or 1, tags = tags })
      dropdown.style.width = 120
    end
    row.add({ type = "empty-widget" }).style.horizontally_stretchable = true
    row.add({ type = "label", caption = uses_caption(whens, lab.param_link_uses(player, param.id)) })
  else
    row.add({ type = "label", caption = uses_caption(sets, lab.param_link_uses(player, param.id)) })
    row.add({ type = "empty-widget" }).style.horizontally_stretchable = true
  end
  row.add({ type = "button", name = "lb-pm-bind", caption = { "lb.pm-bind" }, tooltip = { "lb.pm-bind-tip" }, tags = tags })
  if sets + whens > 0 then
    row.add({ type = "button", name = "lb-pm-release", caption = { "lb.pm-release" }, tooltip = { "lb.pm-release-tip" }, tags = tags })
  end
end

local function param_card(scroll, player, param)
  local tags = { param = param.id }
  local card = section(scroll)
  local head = row_in(card)
  local name = head.add({ type = "textfield", name = "lb-pm-name", text = param.name, tags = tags })
  name.style.width = 150
  local dropdown = head.add({ type = "drop-down", name = "lb-pm-type", items = type_items(), selected_index = index_of(TYPES, param.type) or 1,
    tags = tags })
  dropdown.style.width = 120
  head.add({ type = "empty-widget" }).style.horizontally_stretchable = true
  tool_button(head, "lb-pm-remove", "utility/trash", { "lb.pm-remove" }, tags)
  default_row(card, player, param)
  if param.type == "number" then
    local formula = row_in(card)
    formula.add({ type = "label", caption = { "lb.pm-formula" } })
    local field = formula.add({ type = "textfield", name = "lb-pm-formula", text = param.formula or "", tags = tags,
      tooltip = { "lb.pm-formula-tip" } })
    field.style.width = 260
    local state = formula.add({ type = "label", name = "lb-pm-formula-state" })
    state.style.font_color = { r = 1, g = 0.5, b = 0.3 }
  end
  bind_row(card, player, param)
end

-- What each parameter is now, by name, for a formula to be tried against.
local function try_values(list)
  local values = {}
  for _, param in ipairs(list) do
    values[param.name] = param.default
  end
  return values
end

local function show_formula_state(card, list, param)
  local label = find_named(card, "lb-pm-formula-state")[1]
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
  local members = fields.loop and lab.loop_members_of(player, fields.loop.id) or {}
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

local function link_card(scroll, player, fields, count, list)
  local child = library.read(fields.definition)
  local card = section(scroll)
  local ref_tags = { link = fields.ref.link, pending = fields.ref.pending }
  local head = row_in(card)
  head.add({ type = "label", caption = { "", child and child.name or "?", count > 1 and { "", "  ×", count } or "" }, style = "caption_label" })
  -- Present only under a condition.
  local entries = condition_entries(list)
  if #entries > 0 then
    local row = row_in(card)
    row.add({ type = "label", caption = { "lb.pm-link-when" } })
    local items, selected = { { "lb.pm-always" } }, 1
    for index, entry in ipairs(entries) do
      items[#items + 1] = entry.label
      if same_condition(fields.data.when and fields.data.when[1], entry.condition) then
        selected = index + 1
      end
    end
    local dropdown = row.add({ type = "drop-down", name = "lb-pm-link-when", items = items, selected_index = selected, tags = ref_tags })
    dropdown.style.width = 220
  end
  if fields.loop then
    local ids, labels = param_choices(list, "number", { "lb.pm-count-fixed" })
    if #ids > 1 then
      local row = row_in(card)
      row.add({ type = "label", caption = { "lb.pm-link-count" } })
      local dropdown = row.add({ type = "drop-down", name = "lb-pm-link-count", items = labels,
        selected_index = index_of(ids, count_param_of(fields) or false) or 1, tags = { link = ref_tags.link, pending = ref_tags.pending, ids = ids } })
      dropdown.style.width = 160
    end
  end
  do
    local ids, labels = param_choices(list, "design", { "lb.pm-design-fixed" })
    if #ids > 1 then
      local row = row_in(card)
      row.add({ type = "label", caption = { "lb.pm-link-design" } })
      local dropdown = row.add({ type = "drop-down", name = "lb-pm-link-design", items = labels,
        selected_index = index_of(ids, fields.data.design_param or false) or 1, tags = { link = ref_tags.link, pending = ref_tags.pending, ids = ids } })
      dropdown.style.width = 160
    end
  end
  -- What the design inside gets from this design's parameters.
  for _, child_param in ipairs(child and child.params or {}) do
    local ids, labels = { false }, { { "lb.pm-child-default" } }
    for _, param in ipairs(list) do
      if param.type == child_param.type and (param.type ~= "entity" or not child_param.entity_type or not param.entity_type
          or param.entity_type == child_param.entity_type) then
        ids[#ids + 1] = param.id
        labels[#labels + 1] = param.name
      end
    end
    if #ids > 1 or (fields.data.params and fields.data.params[child_param.id]) then
      local row = row_in(card)
      row.add({ type = "label", caption = { "", child_param.name, " ←" } })
      local binding = fields.data.params and fields.data.params[child_param.id]
      local dropdown = row.add({ type = "drop-down", name = "lb-pm-link-param", items = labels,
        selected_index = index_of(ids, binding and binding.param or false) or 1,
        tags = { link = ref_tags.link, pending = ref_tags.pending, ids = ids, child = child_param.id } })
      dropdown.style.width = 160
    end
  end
  return card
end

-- The links of the design being edited, one entry for each (a loop's copies are one), as { fields, count }.
local function link_entries(player)
  local entries, seen = {}, {}
  for _, fields in ipairs(lab.link_fields_all(player)) do
    local loop = fields.loop
    if loop then
      if not seen[loop.id] then
        seen[loop.id] = true
        entries[#entries + 1] = { fields = fields, count = #lab.loop_members_of(player, loop.id) }
      end
    else
      entries[#entries + 1] = { fields = fields, count = 1 }
    end
  end
  return entries
end

function gui.fill_params_editor(player)
  local frame = player.gui.screen[EDITOR]
  local scroll = frame and find_named(frame, "lb-pm-scroll")[1]
  if not (scroll and lab.open_for(player)) then
    return
  end
  scroll.clear()
  local list = lab.params(player)
  local parameters = section(scroll, { "lb.pm-parameters" })
  if #list == 0 then
    muted(parameters.add({ type = "label", caption = { "lb.pm-none" } }))
  end
  for _, param in ipairs(list) do
    param_card(parameters, player, param)
    local card = parameters.children[#parameters.children]
    show_formula_state(card, list, param)
  end
  local entries = link_entries(player)
  if #entries > 0 and #list > 0 then
    local inside = section(scroll, { "lb.pm-inside" })
    for _, entry in ipairs(entries) do
      link_card(inside, player, entry.fields, entry.count, list)
    end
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
  inner.style.minimal_width = 560
  local scroll = inner.add({ type = "scroll-pane", name = "lb-pm-scroll", horizontal_scroll_policy = "never" })
  scroll.style.maximal_height = math.floor(player.display_resolution.height / (player.display_scale or 1) * 0.6)
  scroll.style.minimal_height = 120
  scroll.style.horizontally_stretchable = true
  local add = row_in(inner)
  add.style.top_margin = 6
  add.add({ type = "label", caption = { "lb.pm-new" } })
  add.add({ type = "drop-down", name = "lb-pm-newtype", items = type_items(), selected_index = ui_state(player).add_type or 1 })
  dialog_footer(frame, { name = "lb-pm-close", caption = { "lb.close" } }, { name = "lb-pm-add", caption = { "lb.pm-add" } })
  gui.fill_params_editor(player)
end

function gui.refresh_params_editor(player)
  if player.gui.screen[EDITOR] then
    gui.fill_params_editor(player)
  end
  gui.build_banner_params(player)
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
    local button = row.add({ type = "choose-elem-button", name = name, elem_type = "entity", entity = value, tags = tags,
      elem_filters = param.entity_type and { { filter = "type", type = param.entity_type } } or nil })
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
    local ids, names = design_choices(param.options, owner_id)
    local dropdown = row.add({ type = "drop-down", name = "lb-pp-design", items = #names > 0 and names or { "" },
      selected_index = index_of(ids, value) or 1, tags = { param = param.id, ids = ids } })
    dropdown.style.width = 220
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
    if param.formula and param.formula ~= "" then
      row.add({ type = "label", name = "lb-pp-derived", caption = tostring(values[param.id]), tags = tags })
      muted(row.add({ type = "label", caption = { "lb.pp-derived", param.formula } }))
    else
      value_control(row, param, values[param.id], tags, instance.definition)
    end
  end
  local status = find_named(frame, "lb-pp-status")[1]
  if status then
    local conflicts = #instance.conflicts
    status.caption = conflicts > 0 and { "lb.pp-conflicts", conflicts } or { "lb.pp-in-sync" }
    status.style.font_color = conflicts > 0 and { r = 1, g = 0.7, b = 0.1 } or { r = 0.6, g = 0.9, b = 0.6 }
  end
end

local function show_status(frame, instance)
  local status = find_named(frame, "lb-pp-status")[1]
  if status then
    local conflicts = #instance.conflicts
    status.caption = conflicts > 0 and { "lb.pp-conflicts", conflicts } or { "lb.pp-in-sync" }
    status.style.font_color = conflicts > 0 and { r = 1, g = 0.7, b = 0.1 } or { r = 0.6, g = 0.9, b = 0.6 }
  end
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
  body.style.vertical_spacing = 6
  -- What is chosen here is seen on this placement first; this button then gives every other placement of the design the same.
  local everywhere = inner.add({ type = "button", name = "lb-pp-all", caption = { "lb.pp-all" }, tooltip = { "lb.pp-all-tip" } })
  everywhere.style.top_margin = 8
  local status = inner.add({ type = "label", name = "lb-pp-status" })
  status.style.top_margin = 4
  dialog_footer(frame, { name = "lb-pp-reset", caption = { "lb.pp-reset" } }, { name = "lb-pp-close", caption = { "lb.close" } })
  gui.fill_instance_params(player, instance_id)
end

-- A placement was just made: the window of its values opens, when its design has parameters.
function gui.params_placed(player, instance)
  if player and player.valid and player.mod_settings["lb-ask-params"].value and parametrize.has_params(instance) then
    gui.open_instance_params(player, instance.id)
  end
end

local function instance_of_values_window(player)
  local frame = player.gui.screen[VALUES]
  return frame and frame.tags and frame.tags.instance, frame
end

-- A value was changed in the window of a placement: it is applied to this placement at once. `dragging` keeps the controls
-- as they are (a slider being dragged).
local function apply_value(player, param_id, value, dragging)
  local instance_id = instance_of_values_window(player)
  local instance = instance_id and instances.get(instance_id)
  if not instance then
    return
  end
  parametrize.set(instance_id, { [param_id] = value })
  gui.refresh_open()
  if dragging then
    gui.refresh_instance_values(player, instance_id)
  else
    gui.fill_instance_params(player, instance_id)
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
  local param, list = param_of(player, element)
  if not param then
    return false
  end
  if name == "lb-pm-name" then
    local wanted = params.clean_name(element.text)
    for _, other in ipairs(list) do
      if other ~= param and other.name == wanted then
        return true
      end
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
    local card = element.parent and element.parent.parent
    if card then
      show_formula_state(card, list, param)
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
  if name:sub(1, 6) == "lb-pm-" then
    local param = param_of(player, element)
    if param and name == "lb-pm-name" then
      lab.note_rename(player, param.id, param.name)
      lab.update_param(player, param.id, "name", element.text, true)
      finish_renames(player)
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
  elseif name == "lb-pm-newtype" then
    ui_state(player).add_type = index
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
        -- A parameter of another kind starts again: what was bound to it is let go of.
        lab.release_param(player, param.id)
        lab.clear_param_links(player, param.id)
        param.type, param.default, param.min, param.max, param.integer, param.formula, param.options, param.entity_type =
          kind, nil, nil, nil, nil, nil, nil, nil
        param.categories = nil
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
  -- Choices about a design inside this one.
  local ref = tags.pending and { pending = tags.pending } or { link = tags.link }
  local fields = lab.link_fields(player, ref)
  if not fields then
    return true
  end
  local list = lab.params(player)
  if name == "lb-pm-link-when" then
    local entry = condition_entries(list)[index - 1]
    each_in_loop(player, fields, function(member)
      member.data.when = entry and { entry.condition } or {}
    end)
  elseif name == "lb-pm-link-count" then
    local chosen = tags.ids[index] or nil
    each_in_loop(player, fields, function(member)
      if member.ref.pending then
        member.loop.count_param = chosen
      else
        member.data.count_param = chosen
      end
    end)
  elseif name == "lb-pm-link-design" then
    local chosen = tags.ids[index] or nil
    each_in_loop(player, fields, function(member)
      member.data.design_param = chosen
    end)
  elseif name == "lb-pm-link-param" then
    local chosen = tags.ids[index] or nil
    each_in_loop(player, fields, function(member)
      member.data.params = member.data.params or {}
      member.data.params[tags.child] = chosen and { param = chosen } or nil
    end)
  end
  return true
end

function gui.params_click(player, element)
  local name, tags = element.name, element.tags or {}
  if name == "lb-pm-close" or name == "lb-pp-close" then
    finish_renames(player)
    local frame = player.gui.screen[name == "lb-pm-close" and EDITOR or VALUES]
    if frame then
      frame.destroy()
    end
    storage.lb.top[player.index] = nil
    gui.restore_under(player)
    return
  end
  if name == "lb-pm-add" then
    local state = ui_state(player)
    local kind = TYPES[state.add_type or 1]
    lab.add_param(player, kind, kind)
    gui.refresh_params_editor(player)
  elseif name == "lb-pm-remove" then
    lab.remove_param(player, tags.param)
    gui.refresh_params_editor(player)
  elseif name == "lb-pm-release" then
    lab.release_param(player, tags.param)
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
    player.print({ "", { "lb.prefix" }, " ", { "lb.pm-bind-armed", param.name } })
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
