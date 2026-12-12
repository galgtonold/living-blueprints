-- The windows of design parameters (see core/params.lua):
--   * the parameters editor, opened from the editing panel: the parameters of the design being edited, which parts use
--     them (bound with the binding tool), and what the designs inside it get from them;
--   * the values window of a placement: the values of its design's parameters, changed with the effect at once.
local shared = require("runtime.gui.shared")
local folders = require("runtime.library.folders")
local params = require("core.params")
local parametrize = require("runtime.placements.parametrize")
local gui, open_window, destroy, find_named, title_bar = shared.gui, shared.open_window, shared.destroy, shared.find_named, shared.title_bar
local dialog_content, tool_button, muted = shared.dialog_content, shared.tool_button, shared.muted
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
  local frame, inner, scroll = shared.folder_window(player, { window = DESIGN_PICK, up = "lb-pm-dp-go", crumb = "lb-pm-dp-crumb-" },
    { "lb.dpick-title" }, path)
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
    shared.folder_row(scroll, "lb-pm-dp-go", child.name, child.path)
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
    local row = shared.row(scroll)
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

local row_in = shared.row

local function number_field(parent, name, value, width, tags, decimals)
  local field = parent.add({ type = "textfield", name = name, text = value ~= nil and tostring(value) or "", numeric = true,
    allow_decimal = decimals ~= false, allow_negative = true, tags = tags })
  field.style.width = width or 64
  return field
end

-- ---------------------------------------------------------------------------------------------------------------------
-- The parameters editor: a list with one line for each parameter and each design inside; the Edit button of a line shows
-- that one in detail (state.detail = { kind = "param", id } or { kind = "link", loop / link / pending }).

-- A signal parameter's value ("virtual/signal-A") as the game's signal { type, name }, and back; and its picture.
local function signal_of(value)
  local kind, name = params.signal_parts(value)
  return name and { type = kind, name = name } or nil
end
local function signal_value(signal)
  return signal and signal.name and ((signal.type or "item") .. "/" .. signal.name) or nil
end
local SIGNAL_SPRITE_KIND = { virtual = "virtual-signal" }
local function signal_sprite(value)
  local kind, name = params.signal_parts(value)
  local sprite = name and ((SIGNAL_SPRITE_KIND[kind] or kind) .. "/" .. name)
  return sprite and helpers.is_valid_sprite_path(sprite) and sprite or nil
end
gui.signal_sprite = signal_sprite
-- (a signal in a few words: its picture and its name)
local function signal_text(value)
  local sprite = signal_sprite(value)
  local _, name = params.signal_parts(value)
  return sprite and { "", "[img=" .. sprite .. "] ", name } or { "lb.pm-nothing" }
end

local NAME_KINDS = { recipe = true, item = true, fluid = true, entity = true, quality = true }

-- The control that sets what a parameter starts as.
local function default_controls(row, player, param, compact)
  local tags = { param = param.id }
  local kind = param.type
  local sets = lab.param_uses(player, param.id)
  if kind == "signal" then
    -- (any signal: an item, a fluid, a virtual one, ...; the parts follow it, see params.apply_sets)
    local button = row.add({ type = "choose-elem-button", name = "lb-pm-default", elem_type = "signal", tags = tags })
    button.elem_value = signal_of(param.default)
    if not compact then
      row.add({ type = "label", caption = signal_text(param.default) })
    end
  elseif kind == "recipe" or kind == "item" or kind == "fluid" or kind == "quality" then
    local button = row.add({ type = "choose-elem-button", name = "lb-pm-default", elem_type = kind, tags = tags,
      elem_filters = kind == "recipe" and recipe_filters(param) or nil })
    button.elem_value = param.default
    if not compact then
      row.add({ type = "label", caption = param.default and prototypes[kind][param.default] and prototypes[kind][param.default].localised_name or { "lb.pm-nothing" } })
    end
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
    -- (a belt parameter takes the undergrounds, splitters and loaders of the same tier along, see lab/params.lua)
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
  -- (what each parameter comes to now: one worked out by a formula has no default, and was taken for no parameter at all)
  local _, by_name = params.values({ params = list }, {})
  local values = {}
  for _, param in ipairs(list) do
    local value = by_name[param.name or param.id]
    if value == nil then
      value = (param.type == "number" and 0) or (param.type == "boolean" and false) or ""
    end
    values[param.name] = value
  end
  return values
end

-- Why a formula has no value, in words (see params.reason_parts; a reason without a code of its own, an error of the calculation, as it is).
local FORMULA_CODES = { ["open-text"] = true, unexpected = true, ["not-number"] = true, empty = true, ["end"] = true, paren = true,
  ["unknown-function"] = true, unknown = true, zero = true, ["not-text"] = true, ["no-facts"] = true, ["no-recipe"] = true, ["no-item"] = true }
-- The kinds of parameter a formula can work out: a number, or a name (an item, fluid or recipe: "ingredient of", "product of", ...).
local FORMULA_TYPES = { number = true, item = true, fluid = true, recipe = true }
local function formula_reason(reason)
  local code, detail = params.reason_parts(reason)
  if FORMULA_CODES[code] then
    return { "lb.formula-" .. code, detail }
  end
  return { "lb.pm-formula-bad", tostring(reason) }
end

-- (defined with the list below: the lines saying what worked-out parameters come to)
local show_results

local function show_formula_state(root, list, param)
  show_results(root, list)
  local label = find_named(root, "lb-pm-formula-state")[1]
  if not label then
    return
  end
  if param.formula and param.formula ~= "" then
    local _, reason = params.evaluate(param.formula, try_values(list))
    label.caption = reason and formula_reason(reason) or ""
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
  picker.style.width = 190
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

-- How a condition joins the one before it: "and" (both), or "or" (starts another set of conditions; one set met is enough), as the game's decider
-- combinators join theirs. In a flow of its own: the drop-downs share a name, which is unique only within a parent.
local function join_control(parent, where, condition)
  local row = row_in(parent, 0)
  local dropdown = row.add({ type = "drop-down", name = "lb-pm-cond-join", items = { { "lb.pm-cond-and" }, { "lb.pm-cond-or" } },
    selected_index = condition.join == "or" and 2 or 1, tooltip = { "lb.pm-cond-join-tip" },
    tags = { link = where.link, pending = where.pending, index = where.index, rule = where.rule, param = where.param } })
  dropdown.style.width = 80
  return dropdown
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

-- Whether a line of the designs inside is the one the window was at: by its loop, or by the link it was selected by, wherever that link is now (a
-- design inside repeated since is a loop whose first copy is that link; one no longer repeated is that link alone).
local function entry_matches(player, entry, detail)
  local fields = entry.fields
  if detail.loop and fields.loop and (fields.loop.grid and ("g" .. fields.loop.grid.id) or fields.loop.id) == detail.loop then
    return true
  end
  -- (by its link, or by where it stands: a repeat laid again makes its copies anew, under new ids, the first where the old first stood)
  local function same(ref, position)
    return (detail.link ~= nil and ref.link == detail.link) or (detail.pending ~= nil and ref.pending == detail.pending)
      or (detail.at ~= nil and position ~= nil and detail.at.x == position.x and detail.at.y == position.y and detail.definition == fields.definition)
  end
  if same(fields.ref, fields.position) then
    return true
  end
  for _, member in ipairs(fields.loop and (fields.loop.grid and lab.grid_members_of(player, fields.loop.grid.id)
      or lab.loop_members_of(player, fields.loop.id)) or {}) do
    if same(member.ref, member.link and member.link.position) then
      return true
    end
  end
  return false
end

-- ---------------------------------------------------------------------------------------------------------------------
-- The window is in two panes, as the game's own windows of lists are (the permissions, the train stops): on the left a dark list with a line for
-- each parameter and each design inside, on the right what the selected one is, in sections under a header bar. With nothing selected the right
-- pane sums up the design's parameters and how they work.

local LIST_WIDTH, DETAIL_WIDTH = 290, 560
-- (the inner margins of the list's lines and of its header bar, the same on both, and the room a scroll bar takes on the right)
local LIST_LEFT, LIST_RIGHT, LIST_SCROLLBAR = 8, 12, 12
-- (how much further in the lines' right edge is than the header bar's own: the count in the bar is moved in by as much, to stay above the values)
local LIST_RIGHT_EXTRA = 4

-- The height of the window's two panes: one for both, so the window does not jump from one selection to the next.
local function editor_height(player)
  local screen = math.floor(player.display_resolution.height / (player.display_scale or 1))
  return math.max(360, math.min(600, screen - 200))
end

-- The picture of a parameter in the list and the header: the value it starts as, when that is a prototype, else a sign of its kind.
local KIND_SPRITES = {
  recipe = "virtual-signal/signal-item-parameter", item = "virtual-signal/signal-item-parameter", entity = "virtual-signal/signal-item-parameter",
  fluid = "virtual-signal/signal-fluid-parameter", quality = "virtual-signal/signal-any-quality", number = "virtual-signal/signal-number-sign",
  boolean = "virtual-signal/signal-check", choice = "virtual-signal/signal-shuffle", design = "item/blueprint",
}
-- (the kinds whose value has a picture of the same size as the others: a quality's is a badge for the corner of a slot, drawn small and low)

local PICTURED = { recipe = true, item = true, fluid = true, entity = true }
-- (`now`: what the parameter is now, for one worked out by a formula or rules; else its default)
local function param_sprite(param, now)
  local kind = param.type
  local value = now
  if value == nil then
    value = param.default
  end
  if PICTURED[kind] and type(value) == "string" and helpers.is_valid_sprite_path(kind .. "/" .. value) then
    return kind .. "/" .. value
  end
  if kind == "signal" then
    return signal_sprite(value) or "virtual-signal/signal-anything"
  end
  if kind == "boolean" and not value then
    return "virtual-signal/signal-deny"
  end
  local sprite = KIND_SPRITES[kind]
  return sprite and helpers.is_valid_sprite_path(sprite) and sprite or "virtual-signal/signal-dot"
end


-- A value of a kind of parameter, in a word or two (a name with its picture).
local function value_text(kind, default)
  if kind == "signal" then
    return signal_text(default)
  end
  if NAME_KINDS[kind] and kind ~= "entity" and kind ~= "quality" and type(default) == "string" and prototypes[kind] and prototypes[kind][default] then
    return { "", "[" .. kind .. "=" .. default .. "] ", prototypes[kind][default].localised_name }
  end
  if kind == "number" and type(default) == "number" then
    return string.format("%.6g", default)
  end
  if NAME_KINDS[kind] then
    local prototype = default and prototypes[kind] and prototypes[kind][default]
    return prototype and prototype.localised_name or { "lb.pm-nothing" }
  elseif kind == "boolean" then
    return default and { "lb.pm-on" } or { "lb.pm-off" }
  elseif kind == "design" then
    local definition = default and library.read(default)
    return definition and definition.name or { "lb.pm-nothing" }
  end
  return tostring(default or "")
end

-- What a parameter is now, in a word or two, for its line in the list: a worked-out one with how and what it comes to (`now`).
local function short_value(param, now)
  local value = now
  if value == nil then
    value = param.default
  end
  local text = value_text(param.type, value)
  if param.formula and param.formula ~= "" then
    return { "", "= ", param.formula, "  →  ", text }
  end
  if param.rules and #param.rules > 0 then
    return { "", { "lb.pm-by-rules", #param.rules }, "  →  ", text }
  end
  return text
end

-- What each parameter of the list is now (the worked-out ones' results): { [id] = value }.
local function values_now(list)
  return params.values({ params = list }, {})
end

-- The line under a formula or the rules that says what the parameter comes to now, written again whenever it may have changed.
show_results = function(root, list)
  local now
  for _, label in ipairs(find_named(root, "lb-pm-result")) do
    local param = params.find({ params = list }, label.tags and label.tags.param)
    if param then
      now = now or values_now(list)
      label.caption = { "lb.pm-result", value_text(param.type, now[param.id]) }
    end
  end
end

-- Whether a formula names a parameter.
local function formula_mentions(formula, name)
  if not (formula and formula ~= "" and name and name ~= "") then
    return false
  end
  return formula:find("%f[%w_]" .. name:gsub("%p", "%%%0") .. "%f[^%w_]") ~= nil
end

-- What uses a parameter: parts (set by it or there only under it), designs inside, and the other parameters worked out from it.
local function uses_of(player, param, list)
  local sets, whens = lab.param_uses(player, param.id)
  local others = 0
  for _, other in ipairs(list) do
    if other ~= param then
      local used = formula_mentions(other.formula, param.name)
      for _, rule in ipairs(other.rules or {}) do
        for _, condition in ipairs(rule.when or {}) do
          used = used or condition.param == param.id
        end
      end
      others = others + (used and 1 or 0)
    end
  end
  return sets + whens, lab.param_link_uses(player, param.id), others
end

-- "1 part, 1 blueprint inside, 2 other parameters" (only what there is).
local function uses_text(parts, inside, others)
  local said = { "" }
  for _, entry in ipairs({ { parts, "lb.pm-used-parts" }, { inside, "lb.pm-used-inside" }, { others, "lb.pm-used-others" } }) do
    if entry[1] > 0 then
      if #said > 1 then
        said[#said + 1] = ", "
      end
      said[#said + 1] = { entry[2], entry[1] }
    end
  end
  return said
end

-- One line of the list: a button the width of the list, holding a picture, the name, and on the right what it is now (and a warning sign when
-- nothing uses it). The one shown on the right is lit, as the game lights the chosen line of a list.
-- (the height of a line of the game's list boxes: the stripes of the list's background are drawn every ITEM_HEIGHT, so lines of another height
-- drift off them)
local ITEM_HEIGHT, ITEM_LIFT = 28, 4
-- (how many designs inside their list shows before it scrolls, and what a list box takes besides its lines: the room above the first and the gap
-- under the last, so that its striped background ends with a whole stripe)
local LINKS_SHOWN, LIST_INSET = 3, 8
local function list_item(scroll, name, tags, selected, sprite, caption, value, warning, tooltip, inner_width)
  -- (each in a flow of its own: the lines share a name, which is unique only within a parent)
  local holder = scroll.add({ type = "flow", direction = "vertical" })
  holder.style.horizontally_stretchable = true
  local button = holder.add({ type = "button", name = name, style = "list_box_item", tags = tags, tooltip = tooltip })
  button.style.horizontally_stretchable = true
  button.style.height = ITEM_HEIGHT
  button.style.padding = 0
  -- (the picture lines up under the caption of the list's header bar, the value's right edge under the count at its right)
  button.style.left_padding = LIST_LEFT
  -- (the header bar's count stands a scroll bar's width in from the frame: a line with no scroll bar beside it keeps that width on its right too)
  button.style.right_padding = LIST_RIGHT + ((inner_width + LIST_LEFT + LIST_RIGHT >= LIST_WIDTH) and LIST_SCROLLBAR or 0)
  button.toggled = selected == true
  local row = button.add({ type = "flow", direction = "horizontal", ignored_by_interaction = true })
  row.style.vertical_align = "center"
  row.style.horizontal_spacing = 6
  -- (a flow in a button does not stretch to it: it is given the width of the line, less a scroll bar's when there is one; and it starts below the
  -- button's top edge, so it is lower than the line by as much: centred in a lower height, its middle is the line's)
  row.style.width = inner_width
  row.style.height = ITEM_HEIGHT - 2 * ITEM_LIFT
  local icon = row.add({ type = "sprite", sprite = sprite })
  icon.style.size = 20
  icon.style.stretch_image_to_widget_size = true
  local title = row.add({ type = "label", caption = caption })
  title.style.maximal_width = 150
  title.style.font = "default-semibold"
  shared.filler(row)
  local shown = row.add({ type = "label", caption = value })
  -- (the line's width shared between the two: a short name leaves the value more; text can't be measured here, so the name's letters are counted)
  shown.style.maximal_width = math.max(60, math.min(170, LIST_WIDTH - 90 - math.min(150, math.floor(#tostring(caption) * 7.5))))
  shown.style.font_color = selected and { r = 0.25, g = 0.25, b = 0.25 } or shared.TONE.muted
  if selected then
    title.style.font_color = { r = 0, g = 0, b = 0 }
  end
  if warning then
    local sign = row.add({ type = "sprite", sprite = "utility/warning_icon" })
    sign.style.size = 16
    sign.style.stretch_image_to_widget_size = true
  end
  return button
end

-- The names of the designs inside for the list and the header bar, by link key: the same design inside twice or more is numbered, in the order of
-- the list ("Gear machine #2").
local function link_captions(entries)
  local total, seen, captions = {}, {}, {}
  for _, entry in ipairs(entries) do
    total[entry.fields.definition] = (total[entry.fields.definition] or 0) + 1
  end
  for _, entry in ipairs(entries) do
    local definition = entry.fields.definition
    local child = library.read(definition)
    seen[definition] = (seen[definition] or 0) + 1
    captions[entry.fields.key] = (child and child.name or "?") .. (total[definition] > 1 and (" #" .. seen[definition]) or "")
  end
  return captions
end

local function link_short(entry, list)
  local fields = entry.fields
  local count_param = fields.loop and params.find({ params = list }, count_param_of(fields))
  if count_param then
    return "× " .. count_param.name
  end
  return fields.loop and ("× " .. entry.count) or { "lb.pm-sum-single" }
end

-- A list under a header bar, as the game heads a list box (the bar holds its name and how many lines it has); returns the list.
-- A list under a header bar, as the game heads a list box (the bar holds its name and how many lines it has); returns the list. `scrolls`: whether it
-- will have a scroll bar (worked out by the caller from its lines and its height): then the bar's room is kept on the right of the lines and of the
-- header, so the values end under the count either way; without one the lines take the whole width.
local function headed_list(deep, name, caption, count, stretch, scrolls)
  local bar = deep.add({ type = "frame", style = "subheader_frame", direction = "horizontal" })
  bar.style.horizontally_stretchable = true
  local row = row_in(bar, 8)
  row.style.horizontally_stretchable = true
  row.style.right_padding = LIST_RIGHT_EXTRA + (scrolls and LIST_SCROLLBAR or 0)
  row.add({ type = "label", caption = caption, style = "subheader_caption_label" })
  shared.filler(row)
  if count > 0 then
    muted(row.add({ type = "label", caption = tostring(count) }))
  end
  local scroll = deep.add({ type = "scroll-pane", name = name, style = "list_box_under_subheader_scroll_pane", horizontal_scroll_policy = "never",
    vertical_scroll_policy = scrolls and "auto-and-reserve-space" or "auto" })
  scroll.style.horizontally_stretchable = true
  scroll.style.vertically_stretchable = stretch
  return scroll
end

-- The heights of what the left column holds besides the lists (header bar, the button and the switch under the list, gaps), to work out
-- whether the parameters' list will scroll.
local HEADER_HEIGHT, LIST_FOOT = 36, 28 + 8 + 24 + 8 + 8

local function list_pane(parent, player, list, detail)
  local column = parent.add({ type = "flow", direction = "vertical" })
  column.style.vertical_spacing = 8
  column.style.width = LIST_WIDTH
  column.style.vertically_stretchable = true
  local deep = column.add({ type = "frame", style = "inside_deep_frame", direction = "vertical" })
  deep.style.horizontally_stretchable = true
  local entries = link_entries(player)
  local shown_links = math.min(#entries, LINKS_SHOWN)
  local links_height = #entries > 0 and (HEADER_HEIGHT + ITEM_HEIGHT * shown_links) or 0
  -- (the list is as high as a whole number of lines, as many as fit, so its striped background ends with a whole stripe; what is left of the
  -- column's height stays under the switch at its foot)
  -- (the height the panes were given: the window's own, or a lower one set from outside, as the help's pictures do)
  local given = parent.style.minimal_height
  local room = ((given and given > 0) and given or editor_height(player)) - HEADER_HEIGHT - LIST_INSET - links_height - LIST_FOOT
  local fits = math.max(3, math.floor(room / ITEM_HEIGHT))
  local scrolls = #list > fits
  local scroll = headed_list(deep, "lb-pm-list", { "lb.pm-parameters" }, #list, false, scrolls)
  scroll.style.height = fits * ITEM_HEIGHT + LIST_INSET
  local inner = LIST_WIDTH - LIST_LEFT - LIST_RIGHT - (scrolls and LIST_SCROLLBAR or 0)
  local now = values_now(list)
  for _, param in ipairs(list) do
    local parts, inside, others = uses_of(player, param, list)
    local unused = parts + inside + others == 0
    local worked_out = params.derived(param) and now[param.id] or nil
    list_item(scroll, "lb-pm-edit", { param = param.id }, detail ~= nil and detail.kind == "param" and detail.id == param.id,
      param_sprite(param, worked_out), param.name, short_value(param, worked_out), unused, { "", { "lb.ptype-" .. param.type }, "\n", unused and { "lb.pm-unused-short" } or uses_text(parts, inside, others) },
      inner)
  end
  if #entries > 0 then
    -- (a list of its own, as high as its lines up to LINKS_SHOWN, so the parameters keep the room)
    local links = headed_list(deep, "lb-pm-links", { "lb.pm-inside" }, #entries, false, #entries > LINKS_SHOWN)
    -- (its lines fill it: no stripes show, so it needs no room under them; with more lines than shown, a part of the next would show)
    links.style.height = ITEM_HEIGHT * shown_links
    -- (the same design inside twice or more is numbered; the one selected is framed in the editing area)
    local captions = link_captions(entries)
    for _, entry in ipairs(entries) do
      local caption = captions[entry.fields.key]
      local selected = detail ~= nil and detail.kind == "link" and entry_matches(player, entry, detail)
      list_item(links, "lb-pm-link-edit", link_tags(entry.fields), selected, "item/blueprint", caption,
        link_short(entry, list), false, { "lb.pm-link-edit-tip" }, LIST_WIDTH - LIST_LEFT - LIST_RIGHT - (#entries > LINKS_SHOWN and LIST_SCROLLBAR or 0))
    end
  end
  -- Adding a parameter, as the game adds a row ("+ Add section"): one flat button the width of the list. It makes a number parameter and shows it,
  -- where its kind is chosen with the rest.
  local add = column.add({ type = "button", name = "lb-pm-add-open", caption = { "lb.pm-add-open" }, tooltip = { "lb.pm-add-open-tip" } })
  add.style.horizontally_stretchable = true
  -- Whether placing a design asks for these values at once (what the author decides; see library.asks_values).
  local meta = lab.meta(player) or {}
  local asks = meta.ask_params
  if asks == nil then
    asks = #list > 1
  end
  local ask = column.add({ type = "checkbox", name = "lb-pm-ask", caption = { "lb.pm-ask-short" }, tooltip = { "lb.pm-ask-tip" }, state = asks })
  ask.style.left_margin = 4
end

-- The right pane: a bar at the top (the game's subheader) and a body under it that scrolls; returns both.
local function detail_pane(parent)
  local pane = parent.add({ type = "frame", style = "inside_shallow_frame", direction = "vertical" })
  pane.style.width = DETAIL_WIDTH
  pane.style.vertically_stretchable = true
  local header = pane.add({ type = "frame", style = "subheader_frame", direction = "horizontal" })
  header.style.horizontally_stretchable = true
  local bar = row_in(header, 8)
  bar.style.horizontally_stretchable = true
  bar.style.left_padding = 4
  local scroll = pane.add({ type = "scroll-pane", name = "lb-pm-scroll", style = "scroll_pane_under_subheader", horizontal_scroll_policy = "never" })
  scroll.style.vertically_stretchable = true
  scroll.style.horizontally_stretchable = true
  local body = scroll.add({ type = "flow", direction = "vertical" })
  body.style.padding = { 8, 12, 12, 12 }
  body.style.vertical_spacing = 8
  body.style.horizontally_stretchable = true
  return bar, body
end

-- The heading of a section of the right pane.
local function section(body, caption, first)
  local heading = body.add({ type = "label", caption = caption, style = "caption_label" })
  heading.style.top_margin = first and 0 or 8
  return heading
end

-- Nothing selected: the design's parameters in a few numbers, and how parameters work.
local function overview_pane(parent, player, list)
  local bar, body = detail_pane(parent)
  bar.add({ type = "label", caption = { "lb.pm-overview-title" }, style = "subheader_caption_label" })
  if #list > 0 then
    local chosen, worked, unused = 0, 0, 0
    for _, param in ipairs(list) do
      if params.derived(param) then
        worked = worked + 1
      else
        chosen = chosen + 1
      end
      local parts, inside, others = uses_of(player, param, list)
      unused = unused + ((parts + inside + others == 0) and 1 or 0)
    end
    local count = body.add({ type = "label", caption = { "lb.pm-overview-count", #list, chosen, worked } })
    count.style.single_line = false
    count.style.maximal_width = DETAIL_WIDTH - 40
    if unused > 0 then
      local warning = body.add({ type = "label", caption = { "", "[img=utility/warning_icon] ", { "lb.pm-overview-unused", unused } } })
      warning.style.font_color = shared.TONE.warn
      warning.style.single_line = false
      warning.style.maximal_width = DETAIL_WIDTH - 40
    end
    muted(body.add({ type = "label", caption = { "lb.pm-overview-pick" } }))
  end
  section(body, { "lb.pm-how" }, #list == 0)
  for step = 1, 3 do
    local line = body.add({ type = "label", caption = { "lb.pm-how-" .. step } })
    line.style.single_line = false
    line.style.maximal_width = DETAIL_WIDTH - 40
  end
end

local function field_grid(parent)
  local grid = parent.add({ type = "table", column_count = 2 })
  grid.style.horizontal_spacing = 12
  grid.style.vertical_spacing = 8
  -- (a label beside controls on several lines stands at the first of them)
  grid.style.column_alignments[1] = "top-left"
  return grid
end

-- A labelled line of a detail view: returns the vertical flow beside the label that its controls go in.
local function field(grid, caption, tooltip)
  local label = grid.add({ type = "label", caption = caption, tooltip = tooltip })
  label.style.font = "default-semibold"
  label.style.width = 110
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
  -- (said beside the slots, not behind a mark: an empty slot alone reads as "none allowed")
  local said = muted(row.add({ type = "label", caption = #options > 0 and { "lb.pm-allowed-some" } or { "lb.pm-allowed-all", #candidates } }))
  said.style.single_line = false
  said.style.maximal_width = #options > 0 and 200 or 330
end

-- What the designs inside and the other parameters take from a parameter, one line for each with what it is used for, and a button with its name
-- that goes to it (a value passed down to a design inside is chosen there, so this is where to look for it).
local function uses_lines(body, player, param, list)
  local lines = {}
  local entries = link_entries(player)
  local captions = link_captions(entries)
  for _, entry in ipairs(entries) do
    local fields = entry.fields
    local data = fields.data
    local pending, loop = fields.ref.pending, fields.loop
    local how = {}
    if (pending and loop and loop.count_param or (not pending and data.count_param)) == param.id then
      how[#how + 1] = { "lb.pm-use-count" }
    end
    if (pending and loop and loop.grid and loop.grid.rows_param or (not pending and data.rows_param)) == param.id then
      how[#how + 1] = { "lb.pm-use-rows" }
    end
    if data.design_param == param.id then
      how[#how + 1] = { "lb.pm-use-design" }
    end
    local conditioned = false
    for _, condition in ipairs(data.when or {}) do
      conditioned = conditioned or condition.param == param.id
    end
    if conditioned then
      how[#how + 1] = { "lb.pm-use-when" }
    end
    local child = library.read(fields.definition)
    for _, child_param in ipairs(child and child.params or {}) do
      local passed = data.params and data.params[child_param.id]
      if passed and passed.param == param.id then
        how[#how + 1] = { "lb.pm-use-passed", child_param.name }
      end
    end
    if #how > 0 then
      lines[#lines + 1] = { name = "lb-pm-goto-link", caption = captions[fields.key] or "?", tags = link_tags(fields), sprite = "item/blueprint", how = how }
    end
  end
  for _, other in ipairs(list) do
    if other ~= param then
      local how = {}
      if formula_mentions(other.formula, param.name) then
        how[#how + 1] = { "lb.pm-use-formula" }
      end
      local ruled = false
      for _, rule in ipairs(other.rules or {}) do
        for _, condition in ipairs(rule.when or {}) do
          ruled = ruled or condition.param == param.id
        end
      end
      if ruled then
        how[#how + 1] = { "lb.pm-use-rules" }
      end
      if #how > 0 then
        lines[#lines + 1] = { name = "lb-pm-goto-param", caption = other.name, tags = { param = other.id }, sprite = param_sprite(other), how = how }
      end
    end
  end
  for _, line in ipairs(lines) do
    local row = row_in(body, 8)
    local icon = row.add({ type = "sprite", sprite = line.sprite })
    icon.style.size = 24
    icon.style.stretch_image_to_widget_size = true
    local go = row.add({ type = "button", name = line.name, caption = line.caption, tags = line.tags, tooltip = { "lb.pm-goto-tip" } })
    go.style.minimal_width = 0
    go.style.height = 28
    go.style.padding = { 0, 8 }
    local said = { "" }
    for index, part in ipairs(line.how) do
      if index > 1 then
        said[#said + 1] = ", "
      end
      said[#said + 1] = part
    end
    local how = row.add({ type = "label", caption = said })
    how.style.single_line = false
    how.style.maximal_width = DETAIL_WIDTH - 260
  end
end

-- The section of what follows a parameter: the parts bound to it as the game shows items (a slot each, with how many), what else uses it, and
-- the buttons that bind and unbind. A parameter nothing uses changes nothing: that is said in the colour of a warning.
local function used_section(body, player, param, list)
  local tags = { param = param.id }
  section(body, { "lb.pm-sec-used" })
  if param.type == "design" then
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
    local row = row_in(body, 8)
    row.add({ type = "label", caption = { "lb.pm-design-picks", picks } })
    if picks > 0 then
      row.add({ type = "button", name = "lb-pm-design-release", caption = { "lb.pm-release" }, tooltip = { "lb.pm-design-release-tip" }, tags = tags })
    end
    uses_lines(body, player, param, list)
    local hint = muted(body.add({ type = "label", caption = { "lb.pm-design-hint" } }))
    hint.style.single_line = false
    hint.style.maximal_width = DETAIL_WIDTH - 40
    return
  end
  local parts, inside, others = uses_of(player, param, list)
  local bound = lab.param_parts(player, param.id)
  local summary = row_in(body, 12)
  if #bound > 0 then
    local deep = summary.add({ type = "frame", style = "slot_button_deep_frame" })
    local slots = deep.add({ type = "table", column_count = 8 })
    slots.style.horizontal_spacing = 0
    slots.style.vertical_spacing = 0
    for _, part in ipairs(bound) do
      local prototype = prototypes.entity[part.name]
      local sprite = helpers.is_valid_sprite_path("entity/" .. part.name) and ("entity/" .. part.name) or "virtual-signal/signal-dot"
      slots.add({ type = "sprite-button", style = "slot_button", sprite = sprite, number = part.count,
        tooltip = { "", prototype and prototype.localised_name or part.name, " × ", part.count } })
    end
  end
  -- (the parts by count; what designs inside and other parameters take is said line by line below)
  if parts > 0 then
    summary.add({ type = "label", caption = { "lb.pm-used-parts", parts } })
  elseif inside + others == 0 then
    local warning = body.add({ type = "label", name = "lb-pm-unused", caption = { "", "[img=utility/warning_icon] ", { "lb.pm-unused" } } })
    warning.style.font_color = shared.TONE.warn
    warning.style.single_line = false
    warning.style.maximal_width = DETAIL_WIDTH - 40
  end
  -- (which setting of which part: "Requester chest × 2: request slot 2, item"; a part's own window says it the other way round)
  for _, use in ipairs(param.type ~= "boolean" and param.type ~= "choice" and lab.param_settings(player, param.id) or {}) do
    local prototype = prototypes.entity[use.name]
    local line = body.add({ type = "label", caption = { "lb.pm-used-setting", "[entity=" .. use.name .. "] ",
      prototype and prototype.localised_name or use.name, use.count, use.label } })
    line.style.single_line = false
    line.style.maximal_width = DETAIL_WIDTH - 40
  end
  uses_lines(body, player, param, list)
  -- A switch or a choice binds parts by being there: they exist only while it has the value picked here.
  if param.type == "boolean" or param.type == "choice" then
    local row = row_in(body)
    row.add({ type = "label", caption = { "lb.pm-shown-when" } })
    local condition = ui_state(player).cond[param.id]
    if param.type == "boolean" then
      local dropdown = row.add({ type = "drop-down", name = "lb-pm-cond", items = { { "lb.pm-on" }, { "lb.pm-off" } },
        selected_index = condition and condition.op == "falsy" and 2 or 1, tags = tags })
      dropdown.style.width = 80
    else
      local dropdown = row.add({ type = "drop-down", name = "lb-pm-cond", items = #(param.options or {}) > 0 and param.options or { "" },
        selected_index = condition and index_of(param.options or {}, condition.value) or 1, tags = tags })
      dropdown.style.width = 120
    end
  end
  local row = row_in(body, 8)
  row.add({ type = "button", name = "lb-pm-bind", caption = { "lb.pm-bind" }, tooltip = { "lb.pm-bind-tip" }, tags = tags })
  if parts > 0 then
    row.add({ type = "button", name = "lb-pm-release", caption = { "lb.pm-release" }, tooltip = { "lb.pm-release-tip" }, tags = tags })
  end
  -- (What the frames mean sits behind the info mark, as the game puts the why of a term.)
  shared.info_icon(row, { "lb.pm-bind-hint" })
end

-- The value a rule gives, as the kind of control the parameter's kind needs.
local function rule_value_control(row, player, param, rule, number)
  local tags = { param = param.id, rule = number }
  local kind = param.type
  if kind == "signal" then
    local button = row.add({ type = "choose-elem-button", name = "lb-pm-rule-value", elem_type = "signal", tags = tags })
    button.elem_value = signal_of(rule.value)
  elseif kind == "recipe" or kind == "item" or kind == "fluid" or kind == "quality" then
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

-- The parameters a rule of `param` can look at: the switches, choices and numbers other than itself.
local function rule_candidates(param, list)
  local candidates = {}
  for _, other in ipairs(condition_params(list)) do
    if other.id ~= param.id then
      candidates[#candidates + 1] = other
    end
  end
  return candidates
end

-- What a parameter is worked out from: rules, each with conditions on the other parameters and the value it gives; the first that holds wins,
-- and the parameter's own value is the one for when none does. A parameter with rules is not chosen by the one who places the design.
local function rules_cell(cell, player, param, list)
  local candidates = rule_candidates(param, list)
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
        join_control(box, { rule = number, param = param.id, index = position }, condition)
      end
      condition_row(box, list, candidates, { rule = number, param = param.id, index = position }, condition)
    end
    local foot = row_in(box, 8)
    foot.add({ type = "button", name = "lb-pm-cond-add", caption = { "lb.pm-cond-add" }, tooltip = { "lb.pm-cond-add-tip" },
      tags = { param = param.id, rule = number } })
    shared.filler(foot)
    foot.add({ type = "label", caption = { "lb.pm-rule-gives" } })
    rule_value_control(foot, player, param, rule, number)
  end
  local add = cell.add({ type = "button", name = "lb-pm-rule-add", caption = { "lb.pm-rule-add" }, tooltip = { "lb.pm-rule-add-tip" }, tags = { param = param.id } })
  add.style.horizontally_stretchable = true
end

-- How a parameter gets its value: chosen by each placement (from the value it starts as), worked out by a formula (numbers), or by rules on the
-- other parameters. What the data holds decides it; a way picked with nothing in it yet is remembered in the window's state until it has some.
local function value_mode(player, param)
  if param.formula and param.formula ~= "" then
    return "formula"
  end
  if param.rules and #param.rules > 0 then
    return "rules"
  end
  -- (kept with this edit: ids of parameters repeat from one design to another)
  local modes = lab.session_ui(player).mode
  local mode = modes and modes[param.id] or "chosen"
  -- (a formula is for numbers, items, fluids and recipes: a parameter that changed kind since is chosen again)
  return (mode == "formula" and not FORMULA_TYPES[param.type]) and "chosen" or mode
end

-- "Ingredient of" and "Product of" another parameter, as the game's own blueprint parameters offer them: a formula of one function, which the
-- window shows as two drop-downs and a number. { kind of the parameter = { the functions offered, in order } }.
local DEPENDENCY_FUNCTIONS = { item = { "item_ingredient", "item_product" }, fluid = { "fluid_ingredient", "fluid_product" } }

-- The function, parameter and number of a formula that is one such call; nil for any other formula.
local function dependency_of(param)
  local formula = param.formula or ""
  local fn, source, index = formula:match("^%s*([%a_]+)%s*%(%s*([%w_]+)%s*,%s*(%d+)%s*%)%s*$")
  for _, offered in ipairs(DEPENDENCY_FUNCTIONS[param.type] or {}) do
    if fn == offered then
      return fn, source, tonumber(index)
    end
  end
  return nil
end

-- The parameters a dependency can be on: the recipes, items and fluids other than this one.
local function dependency_sources(param, list)
  local sources = {}
  for _, other in ipairs(list) do
    if other ~= param and (other.type == "recipe" or other.type == "item" or other.type == "fluid") then
      sources[#sources + 1] = other
    end
  end
  return sources
end

local function dependency_row(grid, param, list)
  local functions = DEPENDENCY_FUNCTIONS[param.type]
  if not functions then
    return
  end
  local tags = { param = param.id }
  local fn, source, index = dependency_of(param)
  local row = row_in(field(grid, { "lb.pm-f-dependency" }, { "lb.pm-dependency-tip" }), 6)
  local kinds = { { "lb.pm-dependency-custom" } }
  for _, offered in ipairs(functions) do
    kinds[#kinds + 1] = { "lb.pm-dependency-" .. offered }
  end
  local chosen_kind = 1
  for number, offered in ipairs(functions) do
    if offered == fn then
      chosen_kind = number + 1
    end
  end
  local kind = row.add({ type = "drop-down", name = "lb-pm-dep-kind", items = kinds, selected_index = chosen_kind, tags = tags })
  kind.style.width = 170
  local sources = dependency_sources(param, list)
  if chosen_kind > 1 then
    local names, chosen_source = {}, 0
    for number, other in ipairs(sources) do
      names[number] = other.name
      if other.name == source then
        chosen_source = number
      end
    end
    local pick = row.add({ type = "drop-down", name = "lb-pm-dep-source", items = names, selected_index = chosen_source, tags = tags })
    pick.style.width = 130
    row.add({ type = "label", caption = "#" })
    number_field(row, "lb-pm-dep-index", index or 1, 40, tags)
  end
end

-- Writes the formula a dependency row stands for (the function and number kept from the formula there was, where there is one).
function gui.set_param_dependency(player, param, fn, source, index)
  local list = lab.params(player)
  local old_fn, old_source, old_index = dependency_of(param)
  fn, index = fn or old_fn, index or old_index or 1
  source = source or old_source
  if not source then
    local first = dependency_sources(param, list)[1]
    source = first and first.name
  end
  if not (fn and source) then
    return
  end
  lab.update_param(player, param.id, "formula", fn .. "(" .. source .. ", " .. math.max(1, math.floor(index)) .. ")")
  gui.refresh_params_editor(player)
end

local QUALITY_TARGETS = { "all", "building", "recipe", "filter" }
local function param_detail(parent, player, param, list)
  local tags = { param = param.id }
  local bar, body = detail_pane(parent)
  -- The bar: what it is (a picture of its value or kind), its name and kind to change, and the way to remove it.
  local worked_out = params.derived(param) and values_now(list)[param.id] or nil
  local icon = bar.add({ type = "sprite", sprite = param_sprite(param, worked_out) })
  icon.style.size = 28
  icon.style.stretch_image_to_widget_size = true
  local name = bar.add({ type = "textfield", name = "lb-pm-name", text = param.name, tags = tags, tooltip = { "lb.pm-f-name" } })
  name.style.width = 220
  local dropdown = bar.add({ type = "drop-down", name = "lb-pm-type", items = type_items(), selected_index = index_of(TYPES, param.type) or 1,
    tags = tags, tooltip = { "lb.pm-f-type" } })
  dropdown.style.width = 140
  shared.filler(bar)
  bar.add({ type = "sprite-button", name = "lb-pm-remove", sprite = "utility/trash", style = "tool_button_red", tooltip = { "lb.pm-remove" }, tags = tags })
  -- Said when the name wanted was taken (while typing, and after Enter when it was changed to a free one).
  local note = lab.session_ui(player).name_notes
  local taken = body.add({ type = "label", name = "lb-pm-name-state",
    caption = note and note[param.id] and { "lb.pm-name-changed", note[param.id], param.name } or "" })
  taken.style.font_color = shared.TONE.error
  taken.style.single_line = false
  taken.style.maximal_width = DETAIL_WIDTH - 40
  taken.visible = note ~= nil and note[param.id] ~= nil

  section(body, { "lb.pm-sec-value" }, true)
  local mode = value_mode(player, param)
  local modes = { "chosen" }
  if FORMULA_TYPES[param.type] then
    modes[#modes + 1] = "formula"
  end
  if #rule_candidates(param, list) > 0 or mode == "rules" then
    modes[#modes + 1] = "rules"
  end
  if #modes > 1 then
    local radios = row_in(body, 16)
    for _, option in ipairs(modes) do
      -- (each in a flow of its own: they share a name, which is unique only within a parent)
      row_in(radios, 0).add({ type = "radiobutton", name = "lb-pm-mode", caption = { "lb.pm-mode-" .. option }, tooltip = { "lb.pm-mode-" .. option .. "-tip" },
        state = option == mode, tags = { param = param.id, mode = option } })
    end
  end
  local grid = field_grid(body)
  if mode == "formula" then
    dependency_row(grid, param, list)
    local cell = field(grid, { "lb.pm-formula" }, { "lb.pm-formula-tip" })
    -- (with a "?" beside it: the help's page on formulas, every function there is)
    local formula_row = row_in(cell, 4)
    local formula = formula_row.add({ type = "textfield", name = "lb-pm-formula", text = param.formula or "", tags = tags, tooltip = { "lb.pm-formula-tip" } })
    formula.style.width = 330
    formula_row.add({ type = "sprite-button", name = "lb-help-open", sprite = "lb-help-black", style = "tool_button", tooltip = { "lb.pm-formula-help" },
      tags = { page = "formulas" } })
    -- (what it comes to now, with the values the other parameters have: the editing area shows the same)
    cell.add({ type = "label", name = "lb-pm-result", caption = "", tags = tags })
    local state = cell.add({ type = "label", name = "lb-pm-formula-state" })
    state.style.font_color = shared.TONE.error
    state.style.single_line = false
    state.style.maximal_width = 330
    local hint = muted(cell.add({ type = "label", caption = param.type == "number" and { "lb.pm-formula-hint" } or { "lb.pm-formula-hint-name" } }))
    hint.style.single_line = false
    hint.style.maximal_width = 330
  elseif mode == "chosen" then
    default_controls(row_in(field(grid, { "lb.pm-default" }, { "lb.pm-mode-chosen-tip" })), player, param)
    if param.type == "number" then
      local range = row_in(field(grid, { "lb.pm-f-range" }), 6)
      range.add({ type = "label", caption = { "lb.pm-min" } })
      number_field(range, "lb-pm-min", param.min, 64, tags)
      range.add({ type = "label", caption = { "lb.pm-max" } })
      number_field(range, "lb-pm-max", param.max, 64, tags)
      range.add({ type = "checkbox", name = "lb-pm-integer", caption = { "lb.pm-integer" }, state = param.integer == true, tags = tags })
    end
  end
  -- What the kind is made of holds whichever way the value comes: the choices, the buildings, what the quality is of.
  if param.type == "choice" then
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
    targets.style.width = 220
  end
  if mode == "rules" then
    local rules = body.add({ type = "flow", direction = "vertical" })
    rules.style.vertical_spacing = 8
    rules.style.horizontally_stretchable = true
    rules_cell(rules, player, param, list)
    rules.add({ type = "label", name = "lb-pm-result", caption = "", tags = tags })
    -- (the value for when no rule holds)
    default_controls(row_in(field(field_grid(body), { "lb.pm-otherwise" }, { "lb.pm-rule-otherwise" })), player, param)
  end
  used_section(body, player, param, list)
  show_formula_state(body, list, param)
end

-- What a design inside takes from this design's parameters (all of them, one line each).
local function values_passed(body, player, fields, child, list)
  local tags = link_tags(fields)
  local grid = field_grid(body)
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
    local cell = field(grid, child_param.name, { "lb.ptype-" .. child_param.type })
    local row = row_in(cell, 6)
    local dropdown = row.add({ type = "drop-down", name = "lb-pm-link-param", items = labels,
      selected_index = index_of(ids, binding and binding.param or false) or 1,
      tags = { link = tags.link, pending = tags.pending, ids = ids, child = child_param.id } })
    dropdown.style.width = 200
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
    muted(body.add({ type = "label", caption = { "lb.pm-child-none" } }))
  end
  return any
end

local function link_detail(parent, player, entry, list)
  local fields = entry.fields
  local child = library.read(fields.definition)
  local tags = link_tags(fields)
  local bar, body = detail_pane(parent)
  local icon = bar.add({ type = "sprite", sprite = "item/blueprint" })
  icon.style.size = 28
  icon.style.stretch_image_to_widget_size = true
  bar.add({ type = "label", caption = link_captions(link_entries(player))[fields.key] or (child and child.name) or "?", style = "subheader_caption_label" })
  section(body, { "lb.pm-repeat" }, true)
  local grid = field_grid(body)
  -- Repeating: always on offer.
  local loop = fields.loop
  if loop then
    local cell = field(grid, { "lb.pm-repeat-copies" })
    local row = row_in(cell, 8)
    if loop.grid then
      row.add({ type = "label", caption = { "lb.pm-repeat-now-grid", loop.count or 1, loop.grid.rows, { "lb.dir-" .. loop.direction }, loop.gap or 0,
        { "lb.dir-" .. loop.grid.direction }, loop.grid.gap or 0 } })
    else
      row.add({ type = "label", caption = { "lb.pm-repeat-now", entry.count, { "lb.dir-" .. loop.direction }, loop.gap or 0 } })
    end
    local buttons = row_in(cell, 8)
    buttons.add({ type = "button", name = "lb-pm-repeat", caption = { "lb.pm-repeat-change" },
      tags = { link = tags.link, pending = tags.pending, direction = loop.direction } })
    buttons.add({ type = "button", name = "lb-pm-unrepeat", caption = { "lb.pm-repeat-stop" }, tooltip = { "lb.pm-repeat-stop-tip" },
      tags = { link = tags.link, pending = tags.pending, direction = loop.direction, gap = loop.gap } })
    -- How many times: as laid out, or from a number parameter (made here when there is none yet).
    local ids, labels = param_choices(list, "number", { "lb.pm-count-fixed" })
    local count_row = row_in(field(grid, { "lb.pm-link-count" }), 8)
    local dropdown = count_row.add({ type = "drop-down", name = "lb-pm-link-count", items = labels,
      selected_index = index_of(ids, count_param_of(fields) or false) or 1, tags = { link = tags.link, pending = tags.pending, ids = ids } })
    dropdown.style.width = 180
    count_row.add({ type = "button", name = "lb-pm-count-new", caption = { "lb.pm-count-new" }, tooltip = { "lb.pm-count-new-tip" },
      tags = { link = tags.link, pending = tags.pending, count = loop.count or entry.count } })
    -- The number of rows of a grid of copies: as laid out, or from a number parameter.
    if loop.grid then
      local rows_param = loop.grid.rows_param
      if not fields.ref.pending then
        rows_param = fields.data.rows_param
      end
      local rows_row = row_in(field(grid, { "lb.pm-link-rows" }), 8)
      local rows_dropdown = rows_row.add({ type = "drop-down", name = "lb-pm-link-rows", items = labels,
        selected_index = index_of(ids, rows_param or false) or 1, tags = { link = tags.link, pending = tags.pending, ids = ids } })
      rows_dropdown.style.width = 180
      rows_row.add({ type = "button", name = "lb-pm-rows-new", caption = { "lb.pm-count-new" }, tooltip = { "lb.pm-count-new-tip" },
        tags = { link = tags.link, pending = tags.pending, count = loop.grid.rows } })
    end
  else
    local row = row_in(field(grid, { "lb.pm-repeat-copies" }), 8)
    local state = ui_state(player)
    local labels = {}
    for index, direction in ipairs(lab.REPEAT_DIRECTIONS) do
      labels[index] = { "lb.dir-" .. direction }
    end
    local dropdown = row.add({ type = "drop-down", name = "lb-pm-repeat-dir", items = labels,
      selected_index = state.repeat_dir or 1 })
    dropdown.style.width = 110
    row.add({ type = "button", name = "lb-pm-repeat", caption = { "lb.pm-repeat-make" }, tooltip = { "lb.pm-repeat-tip" },
      tags = { link = tags.link, pending = tags.pending } })
    shared.info_icon(row, { "lb.pm-count-after" })
  end
  -- Which design it is.
  local ids, labels = param_choices(list, "design", { "lb.pm-design-fixed" })
  if #ids > 1 then
    local design = row_in(field(grid, { "lb.pm-link-design" }))
    local dropdown = design.add({ type = "drop-down", name = "lb-pm-link-design", items = labels,
      selected_index = index_of(ids, fields.data.design_param or false) or 1, tags = { link = tags.link, pending = tags.pending, ids = ids } })
    dropdown.style.width = 200
  end
  -- Present only under conditions: one row for each (parameter, comparison, value), all of which must hold, as the game lists the
  -- conditions of a combinator, and one flat button to add another.
  local candidates = condition_params(list)
  if #candidates > 0 then
    section(body, { "lb.pm-link-when" })
    local conditions = fields.data.when or {}
    if #conditions == 0 then
      muted(body.add({ type = "label", caption = { "lb.pm-always" } }))
    end
    for position, condition in ipairs(conditions) do
      if position > 1 then
        join_control(body, { link = tags.link, pending = tags.pending, index = position }, condition)
      end
      condition_row(body, list, candidates, { link = tags.link, pending = tags.pending, index = position }, condition)
    end
    local add = body.add({ type = "button", name = "lb-pm-cond-add", caption = { "lb.pm-cond-add" }, tooltip = { "lb.pm-cond-add-tip" },
      tags = { link = tags.link, pending = tags.pending } })
    add.style.horizontally_stretchable = true
  end
  -- Its own parameters, which take their values from this design's.
  local heading = row_in(body, 10)
  heading.style.top_margin = 8
  heading.add({ type = "label", caption = { "lb.pm-passed" }, style = "caption_label" })
  local waiting = false
  for _, child_param in ipairs(child and child.params or {}) do
    local binding = fields.data.params and fields.data.params[child_param.id]
    waiting = waiting or (not binding and not params.derived(child_param))
  end
  shared.filler(heading)
  if waiting then
    heading.add({ type = "button", name = "lb-pm-forward-all", caption = { "lb.pm-forward-all" }, tooltip = { "lb.pm-forward-all-tip" },
      tags = { link = tags.link, pending = tags.pending } })
  end
  values_passed(body, player, fields, child, list)
end

function gui.fill_params_editor(player)
  local frame = player.gui.screen[EDITOR]
  local body = frame and find_named(frame, "lb-pm-body")[1]
  if not (body and lab.open_for(player)) then
    return
  end
  body.clear()
  local list = lab.params(player)
  local state = lab.session_ui(player)
  local detail = state.detail
  local shown_param, shown_entry
  if detail and detail.kind == "param" then
    for _, param in ipairs(list) do
      if param.id == detail.id then
        shown_param = param
      end
    end
  elseif detail and detail.kind == "link" then
    for _, entry in ipairs(link_entries(player)) do
      if not shown_entry and entry_matches(player, entry, detail) then
        shown_entry = entry
      end
    end
  end
  if not (shown_param or shown_entry) then
    state.detail, detail = nil, nil
    lab.clear_highlights(player)
  end
  list_pane(body, player, list, detail)
  if shown_param then
    param_detail(body, player, shown_param, list)
    lab.highlight_param(player, shown_param.id)
  elseif shown_entry then
    link_detail(body, player, shown_entry, list)
    lab.highlight_link(player, shown_entry.fields.ref)
  else
    overview_pane(body, player, list)
  end
  -- (the list keeps the selected line in view: it is drawn again after every change)
  for _, list_name in ipairs({ "lb-pm-list", "lb-pm-links" }) do
    local scroll = find_named(body, list_name)[1]
    for _, holder in ipairs(scroll and scroll.children or {}) do
      local item = holder.type == "flow" and holder.children[1]
      if item and item.type == "button" and item.toggled then
        scroll.scroll_to_element(item, "in-view")
      end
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
  local definition = library.read(lab.open_for(player))
  title_bar(frame, definition and { "lb.pp-title", definition.name } or { "lb.pm-title" })
  open_window(player, frame)
  -- The two panes side by side, as the game sets frames in a window; one height for both, so the window does not jump from one selection to the next.
  local body = frame.add({ type = "flow", name = "lb-pm-body", direction = "horizontal" })
  body.style.horizontal_spacing = 12
  body.style.height = editor_height(player)
  -- (no button row: the window's work is done as it goes, so its only way out is the close button of its title bar, docs/gui-design.md rule 5)
  gui.fill_params_editor(player)
end

function gui.refresh_params_editor(player)
  lab.refresh_children(player)
  lab.show_values(player)
  if player.gui.screen[EDITOR] then
    gui.fill_params_editor(player)
  end
  gui.build_banner_params(player)
end

-- The parts of the edit were given the parameters' values (one was changed, by hand or in the window): the lines saying what a worked-out
-- parameter comes to are written again (not the whole window: a formula may be being typed).
lab.values_listener = function(player)
  local frame = player.gui.screen[EDITOR]
  if frame then
    show_results(frame, lab.params(player))
  end
  -- (and the panel of the part whose window is open: what its settings hold now)
  if player.gui.relative["lb-part-params1"] and player.opened_gui_type == defines.gui_type.entity and player.opened then
    gui.open_part_params(player, player.opened)
  end
end

-- The designs inside the edit changed (one placed, taken away, repeated): an open parameters window lists them anew.
lab.children_listener = function(player)
  if player.gui.screen[EDITOR] then
    gui.fill_params_editor(player)
  end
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
local STRIP_WIDTH = 760

function gui.show_bind_strip(player, param)
  destroy(player, STRIP)
  local frame = player.gui.screen.add({ type = "frame", name = STRIP, direction = "vertical" })
  frame.auto_center = false
  -- (one width, so it can be centred: a location is in pixels of the screen, the width in pixels before the interface scale; it stands under the
  -- editor's toolbar, which takes the top of the middle of the screen)
  local scale = player.display_scale or 1
  frame.style.width = STRIP_WIDTH
  frame.location = { x = math.max(0, math.floor((player.display_resolution.width - STRIP_WIDTH * scale) / 2)), y = math.floor(64 * scale) }
  local row = frame.add({ type = "flow", direction = "horizontal", style = "player_input_horizontal_flow" })
  row.style.vertical_align = "center"
  row.add({ type = "label", caption = { "lb.pm-bind-strip", param.name }, style = "caption_label" })
  muted(row.add({ type = "label", name = "lb-pm-bind-count" }))
  shared.filler(row)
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
-- `ref` and `at`: the link the repeat was set on and where it stood before (see entry_matches).
function gui.params_after_repeat(player, ref, at)
  local state = lab.session_ui(player)
  -- (the window stays at the design inside it was at: found again by its link, or where that stood)
  if state.detail and state.detail.kind == "link" and ref then
    state.detail = { kind = "link", link = ref.link, pending = ref.pending, at = at and at.position, definition = at and at.definition }
  elseif state.detail and state.detail.kind == "link" and not (state.detail.link or state.detail.pending) then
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
  if kind == "signal" then
    local button = row.add({ type = "choose-elem-button", name = name, elem_type = "signal", tags = tags })
    button.elem_value = signal_of(value)
    row.add({ type = "label", caption = signal_text(value) })
  elseif kind == "recipe" or kind == "item" or kind == "fluid" or kind == "quality" then
    local button = row.add({ type = "choose-elem-button", name = name, elem_type = kind, tags = tags,
      elem_filters = kind == "recipe" and recipe_filters(param) or nil })
    button.elem_value = value
    -- (the name beside the button: a picture alone is read only by hovering it)
    row.add({ type = "label", caption = value and prototypes[kind] and prototypes[kind][value] and prototypes[kind][value].localised_name or { "lb.pm-nothing" } })
  elseif kind == "entity" then
    local candidates = library.entity_candidates(param)
    local button = row.add({ type = "choose-elem-button", name = name, elem_type = "entity", entity = value, tags = tags,
      elem_filters = #candidates > 0 and { { filter = "name", name = candidates } } or nil })
    button.elem_value = value
    row.add({ type = "label", caption = value and prototypes.entity[value] and prototypes.entity[value].localised_name or { "lb.pm-nothing" } })
  elseif kind == "number" then
    local low, high = param.min, param.max
    if low and high and high > low and (high - low) <= 100000 then
      muted(row.add({ type = "label", caption = tostring(low) }))
      local slider = row.add({ type = "slider", name = "lb-pp-slider", minimum_value = low, maximum_value = high,
        value = value, value_step = param.integer and 1 or (high - low) / 100, discrete_slider = param.integer == true,
        tags = tags })
      slider.style.width = 160
      muted(row.add({ type = "label", caption = tostring(high) }))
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
  -- One line for each parameter, in columns: its name, what it is now, and a button that takes it back to the default when it differs from it.
  for _, param in ipairs(definition.params or {}) do
    local label = body.add({ type = "label", caption = param.name, tooltip = { "lb.ptype-" .. param.type } })
    label.style.font = "default-semibold"
    label.style.minimal_width = 120
    label.style.maximal_width = 200
    label.style.top_margin = 2
    local row = row_in(body, 8)
    row.style.minimal_height = 40
    local tags = { param = param.id }
    local changed = instance.params and instance.params[param.id] ~= nil and instance.params[param.id] ~= param.default
    if params.derived(param) then
      -- (a design worked out by rules or a formula is shown by its name, not its id)
      local shown = values[param.id]
      local picked = param.type == "design" and type(shown) == "string" and library.peek(shown)
      row.add({ type = "label", name = "lb-pp-derived", caption = picked and picked.name or shared.value_text(shown), tags = tags })
      muted(row.add({ type = "label", caption = (param.formula and param.formula ~= "") and { "lb.pp-derived", param.formula } or { "lb.pp-by-rules" } }))
      changed = false
    else
      value_control(row, param, values[param.id], tags, instance.definition)
    end
    if changed then
      -- (in a flow of its own: the buttons share a name, which is unique only within a parent)
      row_in(body, 0).add({ type = "sprite-button", name = "lb-pp-reset-one", style = "mini_button_aligned_to_text_vertically_when_centered", sprite = "utility/reset",
        tooltip = { "lb.pp-reset-one", short_value(param) }, tags = tags })
    else
      body.add({ type = "empty-widget" }).style.width = 16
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
  local body = inner.add({ type = "table", name = "lb-pp-body", column_count = 3 })
  body.style.horizontal_spacing = 16
  body.style.vertical_spacing = 4
  body.style.column_alignments[3] = "center"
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

-- The number of a condition, as typed (see lb-pm-cond-number): it is the value of that condition of each part it is set on.
local function set_condition_number(player, element)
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
end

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
    set_condition_number(player, element)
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
          state.visible = true
        end
        return true
      end
    end
    if state then
      state.caption = ""
      state.visible = false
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
  elseif name == "lb-pm-dep-index" then
    local number = tonumber(element.text)
    local fn, source = dependency_of(param)
    if number and number >= 1 and fn then
      -- (not drawn again while typing: the field keeps the focus)
      lab.update_param(player, param.id, "formula", fn .. "(" .. source .. ", " .. math.floor(number) .. ")")
      local frame = player.gui.screen[EDITOR]
      local field_element = frame and find_named(frame, "lb-pm-formula")[1]
      if field_element then
        field_element.text = param.formula
        show_formula_state(frame, list, param)
      end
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
    set_condition_number(player, element)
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
  -- (a signal is kept as its kind and name in one: "virtual/signal-A")
  local chosen = element.elem_value
  if element.elem_type == "signal" then
    chosen = signal_value(chosen)
  end
  if name == "lb-pp-value" then
    apply_value(player, element.tags.param, chosen)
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
      rule.value = chosen
    end
    return true
  end
  if name == "lb-pm-default" then
    local param = param_of(player, element)
    if param then
      lab.update_param(player, param.id, "default", chosen)
      gui.refresh_params_editor(player)
    end
    return true
  end
  return false
end

-- The way a parameter gets its value was chosen (see value_mode): what the other ways held is taken away (it can be undone), and a rule is
-- made at once for "rules", as the rules are what make it so.
function gui.set_param_mode(player, element)
  local param = param_of(player, element)
  if not param then
    return
  end
  local mode = element.tags.mode
  local state = lab.session_ui(player)
  state.mode = state.mode or {}
  local before = lab.snapshot_params(player)
  local lost = (mode ~= "formula" and param.formula and param.formula ~= "") or (mode ~= "rules" and param.rules and #param.rules > 0)
  if mode ~= "formula" and param.formula then
    lab.update_param(player, param.id, "formula", "")
  end
  if mode ~= "rules" then
    param.rules = nil
  elseif not (param.rules and #param.rules > 0) then
    local first
    for _, candidate in ipairs(condition_params(lab.params(player))) do
      first = first or (candidate.id ~= param.id and candidate or nil)
    end
    if first then
      param.rules = { { when = { default_condition(first) }, value = param.default } }
    end
  end
  state.mode[param.id] = mode ~= "chosen" and mode or nil
  if lost and before then
    shared.offer_undo(player, { "lb.undo-param-mode" }, "params", before)
  end
  gui.refresh_params_editor(player)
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
  elseif name == "lb-pm-mode" then
    gui.set_param_mode(player, element)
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
  if name == "lb-ps-param" then
    gui.part_param_selected(player, element)
    return true
  elseif name == "lb-ps-fill-recipe" then
    return true
  elseif name == "lb-pp-choice" then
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
        lab.param_starts(param, kind)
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
  elseif name == "lb-pm-dep-kind" then
    local param = param_of(player, element)
    local fn = param and (DEPENDENCY_FUNCTIONS[param.type] or {})[index - 1]
    if param and fn then
      gui.set_param_dependency(player, param, fn, nil, nil)
    elseif param then
      -- ("Formula": what was there is kept, to be typed further)
      gui.refresh_params_editor(player)
    end
    return true
  elseif name == "lb-pm-dep-source" then
    local param, list = param_of(player, element)
    local source = param and dependency_sources(param, list)[index]
    if source then
      gui.set_param_dependency(player, param, nil, source.name, nil)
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
  elseif name == "lb-pm-cond" then
    local param = param_of(player, element)
    if param then
      ui_state(player).cond[param.id] = param.type == "boolean" and { op = index == 2 and "falsy" or "truthy" }
        or { op = "==", value = (param.options or {})[index] }
    end
    return true
  end
  if name == "lb-pm-rule-choice" then
    local param = param_of(player, element)
    local rule = param and param.rules and param.rules[tags.rule]
    if rule then
      rule.value = (param.options or {})[index]
    end
    return true
  end
  if name == "lb-pm-cond-join" then
    each_conditions(player, tags, function(when)
      local current = when[tags.index]
      if current then
        current.join = index == 2 and "or" or nil
      end
    end)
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
  elseif name == "lb-pm-edit" or name == "lb-pm-goto-param" then
    gui.show_params_detail(player, { kind = "param", id = tags.param })
  elseif name == "lb-pm-link-edit" or name == "lb-pm-goto-link" then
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
      shared.notify(player, { "lb.design-place-armed" })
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
    gui.params_after_repeat(player, { link = tags.link, pending = tags.pending }, fields and { position = fields.position, definition = fields.definition })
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
  elseif name == "lb-pp-reset-one" then
    -- One value back to its default: the placement keeps the others it chose.
    local instance_id = instance_of_values_window(player)
    local instance = instance_id and instances.get(instance_id)
    if instance then
      local kept = {}
      for id, value in pairs(instance.params or {}) do
        if id ~= tags.param then
          kept[id] = value
        end
      end
      parametrize.set(instance_id, kept, true)
      gui.refresh_open()
      gui.fill_instance_params(player, instance_id)
    end
  elseif name == "lb-pp-all" then
    local instance_id = instance_of_values_window(player)
    local count = instance_id and parametrize.copy_to_others(instance_id)
    if count then
      gui.refresh_open()
      gui.fill_instance_params(player, instance_id)
      shared.notify(player, { "lb.pp-all-done", count })
    end
  elseif name == "lb-pp-open" then
    gui.open_instance_params(player, tags.instance)
  elseif name == "lb-params-open" then
    gui.open_params_editor(player)
  end
end

-- Request slots of requester chests asking for what a recipe parameter needs, through parameters of their own (see lab.add_ingredient_params).
function gui.add_ingredient_params(player, id, units)
  local before = lab.snapshot_params(player)
  local slots = lab.add_ingredient_params(player, id, units)
  if slots > 0 then
    shared.offer_undo(player, { "lb.undo-param-bound" }, "params", before)
    gui.notify(player, { "lb.ingredient-params-added", #units, slots })
  end
  gui.refresh_params_editor(player)
  gui.update_bind_strip(player)
end

-- ---------------------------------------------------------------------------------------------------------------------
-- The panel beside a part's own window in the editor: each setting the part has, what it holds, and the parameter that sets it

local PART_PANEL = "lb-part-params"
-- (the game's windows a part can have: the panel is anchored to each that the part's kind may use, and shows beside the one that opens)
local function part_guis(entity)
  local names = { (entity.type:gsub("%-", "_")) .. "_gui" }
  if entity.type == "logistic-container" then
    names[#names + 1] = "container_gui"
    names[#names + 1] = "logistic_gui"
  end
  local found = {}
  for _, name in ipairs(names) do
    if defines.relative_gui_type[name] then
      found[#found + 1] = defines.relative_gui_type[name]
    end
  end
  return found
end

local function close_part_panels(player)
  local old = {}
  for _, child in pairs(player.gui.relative.children) do
    if child.name:sub(1, #PART_PANEL) == PART_PANEL then
      old[#old + 1] = child
    end
  end
  for _, child in ipairs(old) do
    child.destroy()
  end
end

local function part_panel(frame, player, entity)
  local list = lab.params(player) or {}
  local inner = frame.add({ type = "frame", style = "inside_shallow_frame", direction = "vertical" })
  local header = inner.add({ type = "frame", style = "subheader_frame" })
  header.style.horizontally_stretchable = true
  header.add({ type = "label", style = "subheader_caption_label", caption = { "lb.ps-heading" } })
  local body = inner.add({ type = "flow", direction = "vertical" })
  body.style.padding = 8
  body.style.vertical_spacing = 6
  local grid = body.add({ type = "table", name = "lb-ps-grid", column_count = 3 })
  grid.style.horizontal_spacing = 8
  grid.style.vertical_spacing = 2
  grid.style.column_alignments[1] = "left"
  for _, row in ipairs(lab.part_settings(player, entity)) do
    grid.add({ type = "label", caption = row.label })
    -- (what the part holds now, not what its parameter says: a setting that does not take it shows so. An item, fluid or recipe as the game
    -- shows one, in a slot, named when hovered; a number as it is)
    local value = row.value
    local cell = grid.add({ type = "flow", direction = "horizontal" })
    cell.style.width = 56
    cell.style.horizontal_align = "center"
    if row.kind == "number" then
      local shown = cell.add({ type = "label", caption = value == nil and "–" or tostring(value) })
      if value == nil then
        muted(shown)
      end
    elseif row.read_kind == "signal" then
      local sprite = signal_sprite(value)
      local signal = signal_of(value)
      cell.add({ type = "sprite-button", style = "slot_button", sprite = sprite,
        elem_tooltip = sprite and signal and { type = "signal", signal_type = signal.type, name = signal.name } or nil,
        tooltip = (not sprite) and { "lb.pm-nothing" } or nil }).style.size = 32
    else
      local sprite = (value ~= nil and value ~= "") and (row.kind .. "/" .. tostring(value)) or nil
      local valid = sprite and helpers.is_valid_sprite_path(sprite)
      cell.add({ type = "sprite-button", style = "slot_button", sprite = valid and sprite or nil,
        elem_tooltip = valid and { type = row.kind, name = value } or nil,
        tooltip = (not valid) and { "lb.pm-nothing" } or nil }).style.size = 32
    end
    local items, ids, selected = { { "lb.ps-none" } }, {}, 1
    for _, param in ipairs(list) do
      -- (a circuit signal: a parameter of its kind, or a signal parameter)
      if param.type == row.kind or (row.signal and param.type == "signal") then
        items[#items + 1] = param.name
        ids[#ids + 1] = param.id
        if param.id == row.param then
          selected = #items
        end
      end
    end
    -- (each in a flow of its own: names are unique within a parent)
    local dropdown = grid.add({ type = "flow" }).add({ type = "drop-down", name = "lb-ps-param", items = items, selected_index = selected,
      tags = { unit = entity.unit_number, path = row.path, ids = ids }, tooltip = { "lb.ps-param-tip" } })
    dropdown.style.width = 150
  end
  -- A requester chest of a mall: its slots ask for what a recipe parameter's recipe needs, through parameters of their own.
  if lab.is_requester(entity) then
    local recipes, names = {}, {}
    for _, param in ipairs(list) do
      if param.type == "recipe" then
        recipes[#recipes + 1] = param.id
        names[#names + 1] = param.name
      end
    end
    if #recipes > 0 then
      body.add({ type = "line" }).style.top_margin = 4
      local row = body.add({ type = "flow", direction = "horizontal" })
      row.style.vertical_align = "center"
      row.style.horizontal_spacing = 8
      row.add({ type = "label", caption = { "lb.ps-fill-of" } })
      local which = row.add({ type = "drop-down", name = "lb-ps-fill-recipe", items = names, selected_index = 1, tags = { ids = recipes } })
      which.style.width = 150
      row.add({ type = "button", name = "lb-ps-fill", caption = { "lb.ps-fill" }, tooltip = { "lb.ps-fill-tip" },
        tags = { unit = entity.unit_number } })
    end
  end
  local hint = muted(body.add({ type = "label", caption = { "lb.ps-hint" } }))
  hint.style.single_line = false
  hint.style.maximal_width = 340
end

-- Opens the panel beside a part's window, in the editing area of a blueprint (anywhere else it is closed).
function gui.open_part_params(player, entity)
  close_part_panels(player)
  if not (entity and entity.valid and entity.unit_number and lab.open_for(player) and entity.surface.name == lab.surface_name()) then
    return
  end
  -- (only once the blueprint has parameters: before, there is nothing to pick)
  if #(lab.params(player) or {}) == 0 then
    return
  end
  for index, gui_type in ipairs(part_guis(entity)) do
    local frame = player.gui.relative.add({ type = "frame", name = PART_PANEL .. index, direction = "vertical", caption = { "lb.ps-title" },
      anchor = { gui = gui_type, position = defines.relative_gui_position.right, names = { entity.name } } })
    part_panel(frame, player, entity)
  end
end

-- The part whose window is open, if it is the one a panel's element is about.
local function part_of(player, tags)
  local entity = player.opened
  if player.opened_gui_type == defines.gui_type.entity and entity and entity.valid and entity.unit_number == tags.unit then
    return entity
  end
  return nil
end

-- A part's window is open in the editing area (looked at a few times a second): what is changed in it while it is open (a combinator's constant,
-- a request, a recipe) is taken at once, as when the window is closed (see lab.part_changed): a bound setting sets its parameter, a worked-out
-- one is put back. The panel beside it shows it.
function gui.watch_part(player)
  local entity = player.opened_gui_type == defines.gui_type.entity and player.opened or nil
  storage.lb.watched_part = storage.lb.watched_part or {}
  local watched = storage.lb.watched_part
  if not (entity and entity.valid and entity.unit_number and lab.open_for(player) and entity.surface.name == lab.surface_name()) then
    watched[player.index] = nil
    return
  end
  local text = lab.part_state_text(entity)
  local last = watched[player.index]
  if last and last.unit == entity.unit_number and last.text ~= text then
    lab.part_changed(entity)
    if entity.valid then
      gui.open_part_params(player, entity)
      text = lab.part_state_text(entity)
    end
  end
  watched[player.index] = { unit = entity.unit_number, text = text }
end

function gui.part_param_selected(player, element)
  local tags = element.tags or {}
  local entity = part_of(player, tags)
  if not entity then
    return
  end
  local before = lab.snapshot_params(player)
  local id = (tags.ids or {})[element.selected_index - 1]
  if lab.set_part_binding(player, entity, tags.path, id) then
    shared.offer_undo(player, { id and "lb.undo-param-bound" or "lb.undo-param-released" }, "params", before)
  end
  gui.open_part_params(player, entity)
  gui.refresh_params_editor(player)
end

function gui.part_fill_clicked(player, element)
  local tags = element.tags or {}
  local entity = part_of(player, tags)
  local which = element.parent and element.parent["lb-ps-fill-recipe"]
  local id = which and (which.tags.ids or {})[which.selected_index]
  if entity and id then
    gui.add_ingredient_params(player, id, { entity.unit_number })
    gui.open_part_params(player, entity)
  end
end

shared.PARAMS_EDITOR, shared.PARAMS_VALUES = EDITOR, VALUES
