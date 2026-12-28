-- The panel beside a part's own window in the editor: each setting the part has, and the parameter that sets it.
local shared = require("runtime.gui.shared")
local gui, muted, lab = shared.gui, shared.muted, shared.lab
local ui = shared.params_ui
local EDITOR, VALUES, signal_of, signal_sprite = ui.EDITOR, ui.VALUES, ui.signal_of, ui.signal_sprite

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
