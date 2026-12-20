local shared = require("runtime.gui.shared")
local sharing = require("runtime.library.sharing")
local perf = require("runtime.base.perf")
local instances, library, lab, map, expand = shared.instances, shared.library, shared.lab, shared.map, shared.expand
local gui, planet_of, FRAME, BANNER = shared.gui, shared.planet_of, shared.FRAME, shared.BANNER
local PANEL, say, open_window = shared.PANEL, shared.say, shared.open_window
local destroy, find_named, title_bar, list_frame = shared.destroy, shared.find_named, shared.title_bar, shared.list_frame
local list_row, muted, placement_body, placement_actions = shared.list_row, shared.muted, shared.placement_body, shared.placement_actions
local open_for_editing, next_design_name = shared.open_for_editing, shared.next_design_name

-- The game's blueprint window, opened on a design's blueprint, gets a panel beside it (as a chest gets one for its filters): the design's name,
-- folder and use, and the way into editing it, so players find the editing entry where they already are.
local DESIGN_PANEL = "lb-design-panel"

function gui.close_design_panel(player)
  local frame = player.gui.relative[DESIGN_PANEL]
  if frame then
    frame.destroy()
  end
end

function gui.open_design_panel(player, stack)
  gui.close_design_panel(player)
  if not (stack and stack.valid_for_read and stack.is_blueprint and stack.is_blueprint_setup()) then
    return
  end
  local ok, tags = pcall(stack.get_blueprint_entity_tags, 1)
  local definition_id = ok and tags and tags.lb_def
  local definition = definition_id and library.read(definition_id)
  if not definition then
    return
  end
  local frame = player.gui.relative.add({ type = "frame", name = DESIGN_PANEL, direction = "vertical", caption = { "lb.design-panel-title" },
    anchor = { gui = defines.relative_gui_type.blueprint_setup_gui, position = defines.relative_gui_position.right } })
  local frame_inner = frame.add({ type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical" })
  local inner = frame_inner.add({ type = "flow", direction = "vertical", style = "two_module_spacing_vertical_flow" })
  inner.add({ type = "label", caption = definition.name, style = "caption_label" })
  local placed = #instances.of_definition(definition_id)
  muted(inner.add({ type = "label", caption = { "lb.design-panel-placed", placed } }))
  local count = #(definition.params or {})
  if count > 0 then
    muted(inner.add({ type = "label", caption = { "lb.design-panel-params", count } }))
  end
  local edit = inner.add({ type = "button", name = "lb-open-def", caption = { "lb.edit-design" }, tags = { definition = definition_id },
    tooltip = { "lb.design-panel-edit-tip" } })
  edit.style.horizontally_stretchable = true
end

-- The design's name is checked while it is typed, as the game checks a field: a wrong entry turns the field red and the Save button is greyed
-- out, with the reason in its tooltip, instead of Save answering in the chat afterwards.
function gui.refresh_name_validity(player)
  local banner = player.gui.screen[BANNER]
  local meta = banner and lab.meta(player)
  if not meta then
    return
  end
  local typed = (meta.name or ""):match("^%s*(.-)%s*$")
  local reason
  if typed == "" then
    reason = { "lb.msg-need-name" }
  elseif shared.name_taken(typed, lab.open_for(player)) then
    reason = { "lb.msg-name-taken", typed }
  end
  local field = find_named(banner, "lb-meta-name")[1]
  if field then
    field.style = reason and "invalid_value_textfield" or "textbox"
    field.style.horizontally_stretchable = true
    field.tooltip = reason or ""
  end
  local commit = find_named(banner, "lb-commit")[1]
  if commit then
    commit.enabled = reason == nil
    commit.tooltip = reason or ""
  end
end

-- A field of the metadata panel changed: it is held in the editing session until Save.
function gui.meta_text_changed(player, element)
  if element.name == "lb-design-search" then
    storage.lb.design_view = storage.lb.design_view or {}
    storage.lb.design_view[player.index] = storage.lb.design_view[player.index] or {}
    storage.lb.design_view[player.index].text = element.text
    gui.refresh_open_tab(player)
  elseif element.name == "lb-picker-search" then
    gui.picker_changed(player, element)
  elseif element.name == "lb-meta-name" then
    lab.set_meta(player, "name", element.text)
    gui.refresh_name_validity(player)
  elseif element.name:sub(1, 12) == "lb-research-" then
    gui.research_changed(player, element)
  elseif element.name == "lb-supply-LR" or element.name == "lb-supply-LS" or element.name == "lb-supply-LF" or element.name == "lb-pipe-rate" or element.name == "lb-pump-rate" then
    gui.object_changed(player, element)
  elseif element.name == "lb-meta-desc" then
    lab.set_meta(player, "description", element.text)
  elseif element.name == "lb-meta-snap-x" or element.name == "lb-meta-snap-y"
      or element.name == "lb-meta-rel-x" or element.name == "lb-meta-rel-y"
      or element.name == "lb-meta-abs-x" or element.name == "lb-meta-abs-y" then
    local meta = lab.meta(player)
    local snap = meta and meta.snap or {}
    local keys = { ["lb-meta-snap-x"] = "x", ["lb-meta-snap-y"] = "y", ["lb-meta-rel-x"] = "rx", ["lb-meta-rel-y"] = "ry",
      ["lb-meta-abs-x"] = "rx", ["lb-meta-abs-y"] = "ry" }
    local number = tonumber(element.text)
    -- (a grid has at least one tile each way)
    if (keys[element.name] == "x" or keys[element.name] == "y") and number then
      number = math.max(1, math.floor(number))
    end
    snap[keys[element.name]] = number
    lab.set_meta(player, "snap", snap)
  end
end

-- The snapping checkboxes.
function gui.meta_state_changed(player, element)
  local meta = lab.meta(player)
  if not meta then
    return
  end
  local snap = meta.snap or {}
  if element.name == "lb-meta-snap" then
    if element.state then
      -- (the cell starts as large as the design, as in the game's own dialog)
      local open = storage.lb.lab.open[player.index]
      local box = open and lab.footprint(open)
      snap.x = snap.x or (box and math.max(1, box.right - box.left) or 1)
      snap.y = snap.y or (box and math.max(1, box.bottom - box.top) or 1)
    else
      snap.x, snap.y = nil, nil
    end
    lab.set_meta(player, "snap", snap)
    gui.build_banner(player)
  elseif element.name == "lb-meta-mode-absolute" or element.name == "lb-meta-mode-relative" then
    snap.absolute = element.name == "lb-meta-mode-absolute"
    lab.set_meta(player, "snap", snap)
    gui.build_banner(player)
  end
end

function gui.meta_icon_changed(player, element)
  if element.name:sub(1, 11) == "lb-fe-icon-" then
    -- (an icon of the folder dialog: its preview follows)
    local frame = player.gui.screen["lb-folder-edit"]
    local preview = frame and find_named(frame, "lb-fe-preview")[1]
    if preview then
      gui.fill_icon_preview(preview, shared.folder_icons(frame), 64, "item/blueprint-book", 0.7)
    end
    return
  end
  local meta = lab.meta(player)
  if not (meta and element.name:sub(1, 13) == "lb-meta-icon-") then
    return
  end
  local icons = {}
  local frame = player.gui.screen[BANNER]
  for slot = 1, 4 do
    local button = frame and find_named(frame, "lb-meta-icon-" .. slot)[1]
    local value = button and button.elem_value
    if value then
      icons[#icons + 1] = { type = value.type or "item", name = value.name }
    end
  end
  lab.set_meta(player, "icons", icons)
  local preview = frame and find_named(frame, "lb-meta-icon-preview")[1]
  if preview then
    gui.fill_icon_preview(preview, icons)
  end
end

-- The tool's area becomes a new design and opens in the editor.
-- Whether a part of a placement on `surface` stands in `area`.
-- (only placements whose box on the map reaches into the area are worked out part by part: working out every placement of a base, as this
-- did, took some 400 ms with a hundred of them)
function gui.capture_tracked(surface, area)
  local definitions = library.peek_all()
  for _, instance in ipairs(instances.sorted()) do
    local left, top, right, bottom
    if definitions[instance.definition] and instance.surface_index == surface.index then
      left, top, right, bottom = map.box_for(definitions, instance)
    end
    if left and right >= area.left_top.x and left <= area.right_bottom.x and bottom >= area.left_top.y and top <= area.right_bottom.y then
      local placed = expand.instance_elements(definitions, instance.definition, instances.transform(instance))
      for _, state_value in pairs(placed) do
        if state_value.position.x >= area.left_top.x and state_value.position.x <= area.right_bottom.x
          and state_value.position.y >= area.left_top.y and state_value.position.y <= area.right_bottom.y then
          return true
        end
      end
    end
  end
  return false
end

function gui.build_capture(player, area)
  -- A design must fit its editing area, which grows with it to thousands of tiles; only a larger area is refused (a large one takes longer to
  -- work out, which is the player's to choose). The size is checked first, so nothing is captured for it.
  local limit = lab.MAX_SIZE - 100
  if area.right_bottom.x - area.left_top.x > limit or area.right_bottom.y - area.left_top.y > limit then
    return say(player, "capture-too-big", limit)
  end
  -- (only whether there is anything: counting it by a capture of its own read a city block of the megabase twice, a tenth of a second)
  local stage = perf.stages("capture")
  local box = { area.left_top, area.right_bottom }
  -- (a character standing there is no part)
  local count = player.surface.count_entities_filtered({ area = box, force = player.force })
    - player.surface.count_entities_filtered({ area = box, force = player.force, type = "character" })
  if count == 0 then
    count = lab.tile_count(player.surface, area)
  end
  if count == 0 then
    -- Nothing there: an empty design to start with.
    return gui.new_design(player)
  end
  -- An area that is already a placement is still made a design (of its parts), but is not made a second placement of it: the same entities
  -- would be tracked twice.
  local tracked = gui.capture_tracked(player.surface, area)
  stage("count and tracked")

  -- The area becomes a design named "Design N" and opens in the editor, where it is renamed like any other. (When the ground of its editing
  -- area is not laid ahead yet, it opens in steps with the bar, the game generating the ground meanwhile: at once that took about a second.)
  local ground_ready = lab.next_slot_ready()
  local id = library.next_id()
  lab.capture(player.surface, player.force, id, next_design_name(), area)
  stage("lab.capture")
  -- (named and shown after what it makes from the start, not "Blueprint N" until it is changed)
  library.name_new(id)
  stage("name")
  sharing.claim(id, player)
  -- The area the design was made from is its first placement, so later changes reach it.
  local origin = { x = math.floor(area.left_top.x), y = math.floor(area.left_top.y) }
  -- (only the new placement is drawn on the map: drawing every placement again took up to half a second in a base with a hundred)
  if not tracked then
    local placed = instances.register(library.read_all(), id, player.surface, player.force.name, origin, 0)
    placed.seen = true
    stage("register")
    map.refresh({ placed.id })
  end
  stage("map refresh")
  if ground_ready then
    open_for_editing(player, id, true)
  else
    local started, err = lab.open_async(player, id)
    if not started then
      say(player, "msg-text", err)
    end
  end
  stage("open")
end

-- Panel for placements inside a selected area: status, decisions, and actions.
function gui.build_panel(player, list)
  destroy(player, PANEL)
  local frame = player.gui.screen.add({ type = "frame", name = PANEL, direction = "vertical" })
  frame.auto_center = true
  title_bar(frame, { "lb.placements-here" })
  open_window(player, frame)
  local scroll = list_frame(frame, nil, true)
  scroll.style.minimal_width = 480
  for _, instance in ipairs(list) do
    local definition = library.read(instance.definition)
    local card = list_row(scroll)
    -- The same row as the tab's: icon, name, where it is, and the actions on the right.
    local top_row = shared.row(card)
    -- (the same row as the placements tab's: the design's icon and its name, in the style of the names of every list)
    shared.add_design_icon(top_row, definition, 32)
    top_row.add({ type = "label", caption = definition and definition.name or "?", style = "bold_label" })
    muted(top_row.add({ type = "label", caption = { "lb.at", instance.anchor.x, instance.anchor.y, planet_of(instance) } }))
    shared.filler(top_row)
    placement_actions(top_row, instance)
    placement_body(card, instance)
  end
end

-- Moves the camera to a placement without moving the character. The windows stay open; the map key or Escape
-- in the remote view brings the camera back to the character. `close`: a part is to be seen (a conflict), so the view comes in to the game
-- view's zoom (the remote view keeps the zoom it last had: stepping to a conflict once showed it on the map, where the part
-- is not there to click).
local function look_at(player, position, surface, close)
  -- (a design is open: the map would leave the editing area half way, with its windows still open)
  if lab.open_for(player) then
    shared.say(player, "away-no-look")
    return
  end
  local had_frame, had_panel = player.gui.screen[FRAME] ~= nil, player.gui.screen[PANEL] ~= nil
  -- The editor's force has not charted the world: without that the remote view of it shows nothing and falls back. (Its
  -- surface may be hidden for it as well.)
  pcall(function()
    player.force.set_surface_hidden(surface, false)
    player.force.chart(surface, { { position.x - 64, position.y - 64 }, { position.x + 64, position.y + 64 } })
  end)
  player.set_controller({ type = defines.controllers.remote, position = position, surface = surface })
  -- (whatever the render mode says: it is the client's, and tells the view before this one)
  if close then
    player.zoom = 1
  end
  -- The game closes the window that is "opened" when the view changes; it is opened again where it was.
  if had_frame and not player.gui.screen[FRAME] then
    gui.build(player)
  end
  if had_panel and not player.gui.screen[PANEL] then
    local list = {}
    for _, id in ipairs(storage.lb.panel and storage.lb.panel[player.index] or {}) do
      list[#list + 1] = instances.get(id)
    end
    if #list > 0 then
      gui.build_panel(player, list)
    end
  end
end

-- Rebuilds the placement panel from current state, if it is open.
function gui.refresh_panel(player)
  local ids = storage.lb.panel and storage.lb.panel[player.index]
  if not (ids and player.gui.screen[PANEL]) then
    return
  end
  local list = {}
  for _, id in ipairs(ids) do
    local instance = instances.get(id)
    if instance then
      list[#list + 1] = instance
    end
  end
  if #list == 0 then
    destroy(player, PANEL)
  else
    gui.build_panel(player, list)
  end
end

shared.look_at = look_at
