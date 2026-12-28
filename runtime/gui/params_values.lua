-- The values window of a placement: one control for each parameter of its design, applied to the placement as it is changed. The events of its
-- controls are handled with those of the parameters editor, in gui/params.lua.
local shared = require("runtime.gui.shared")
local params = require("core.params")
local parametrize = require("runtime.placements.parametrize")
local gui, open_window, destroy, find_named, title_bar = shared.gui, shared.open_window, shared.destroy, shared.find_named, shared.title_bar
local dialog_content, muted, row_in = shared.dialog_content, shared.muted, shared.row
local library, instances = shared.library, shared.instances
local ui = shared.params_ui
local VALUES, recipe_filters, index_of, design_choices, number_field = ui.VALUES, ui.recipe_filters, ui.index_of, ui.design_choices, ui.number_field
local signal_of, signal_text, short_value, field = ui.signal_of, ui.signal_text, ui.short_value, ui.field

local values = {}
shared.params_values = values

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

function values.instance_of_values_window(player)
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

function values.apply_value(player, param_id, value, dragging)
  local instance_id = values.instance_of_values_window(player)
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
