local shared = require("runtime.gui_shared")
local instances, library, lab, map, expand, world = shared.instances, shared.library, shared.lab, shared.map, shared.expand, shared.world
local gui, planet_of, MERGE, FRAME, BANNER = shared.gui, shared.planet_of, shared.MERGE, shared.FRAME, shared.BANNER
local PANEL, RETURN, ICON, say, open_window = shared.PANEL, shared.RETURN, shared.ICON, shared.say, shared.open_window
local destroy, find_named, title_bar, dialog_content, dialog_footer, list_frame = shared.destroy, shared.find_named, shared.title_bar, shared.dialog_content, shared.dialog_footer, shared.list_frame
local list_row, muted, placement_body, placement_actions = shared.list_row, shared.muted, shared.placement_body, shared.placement_actions
local open_for_editing, next_design_name = shared.open_for_editing, shared.next_design_name

-- A field of the metadata panel changed: it is held in the editing session until Save.
function gui.meta_text_changed(player, element)
  if element.name == "lb-design-search" then
    storage.lb.design_view = storage.lb.design_view or {}
    storage.lb.design_view[player.index] = storage.lb.design_view[player.index] or {}
    storage.lb.design_view[player.index].text = element.text
    gui.build(player)
    -- The list is built again; the search box keeps the cursor.
    local frame = player.gui.screen[FRAME]
    local box = frame and find_named(frame, "lb-design-search")[1]
    if box then
      box.visible = true
      box.focus()
      box.select(#box.text + 1, #box.text)
    end
  elseif element.name == "lb-picker-search" then
    gui.picker_changed(player, element)
  elseif element.name == "lb-meta-name" then
    lab.set_meta(player, "name", element.text)
  elseif element.name == "lb-meta-group" then
    lab.set_meta(player, "group", element.text)
  elseif element.name == "lb-meta-desc" then
    lab.set_meta(player, "description", element.text)
  elseif element.name == "lb-meta-snap-x" or element.name == "lb-meta-snap-y"
      or element.name == "lb-meta-rel-x" or element.name == "lb-meta-rel-y"
      or element.name == "lb-meta-abs-x" or element.name == "lb-meta-abs-y" then
    local meta = lab.meta(player)
    local snap = meta and meta.snap or {}
    local keys = { ["lb-meta-snap-x"] = "x", ["lb-meta-snap-y"] = "y", ["lb-meta-rel-x"] = "rx", ["lb-meta-rel-y"] = "ry",
      ["lb-meta-abs-x"] = "rx", ["lb-meta-abs-y"] = "ry" }
    snap[keys[element.name]] = tonumber(element.text)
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
      snap.x, snap.y = snap.x or 1, snap.y or 1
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
end

-- The tool's area becomes a new design and opens in the editor.
function gui.build_capture(player, area)
  -- A design must fit its editing area; a larger capture would be cut off. The size is checked
  -- first, so nothing is captured for it. The limit applies to the selection itself.
  local too_big = area.right_bottom.x - area.left_top.x > 120 or area.right_bottom.y - area.left_top.y > 120
  if too_big then
    return say(player, "capture-too-big")
  end
  -- Counted the same way the capture is made (ghosts included), so the number matches what is saved.
  local count = #world.capture(player.surface, player.force, area) + lab.tile_count(player.surface, area)
  if count == 0 then
    return say(player, "capture-empty")
  end
  -- An area that is already a placement cannot also become a design: the same entities
  -- would be tracked twice.
  local tracked = false
  local definitions = library.read_all()
  for _, instance in ipairs(instances.sorted()) do
    if definitions[instance.definition] and instance.surface_index == player.surface.index then
      local placed = expand.instance_elements(definitions, instance.definition,
        { position = instance.anchor, rotation = instance.rotation })
      for _, state_value in pairs(placed) do
        if state_value.position.x >= area.left_top.x and state_value.position.x <= area.right_bottom.x
          and state_value.position.y >= area.left_top.y and state_value.position.y <= area.right_bottom.y then
          tracked = true
        end
      end
    end
  end
  if tracked then
    return say(player, "capture-tracked")
  end

  -- The area becomes a design named "Design N" and opens in the editor, where it is renamed like any other.
  local id = library.next_id()
  lab.capture(player.surface, player.force, id, next_design_name(), area)
  -- The area the design was made from is its first placement, so later changes reach it.
  local origin = { x = math.floor(area.left_top.x), y = math.floor(area.left_top.y) }
  instances.register(library.read_all(), id, player.surface, player.force.name, origin, 0)
  map.refresh()
  open_for_editing(player, id)
end

-- Panel for placements inside a selected area: status, decisions, and actions.
function gui.build_panel(player, list)
  destroy(player, PANEL)
  local frame = player.gui.screen.add({ type = "frame", name = PANEL, direction = "vertical" })
  frame.auto_center = true
  title_bar(frame, { "lb.placements-here" })
  open_window(player, frame)
  local scroll = list_frame(frame)
  scroll.style.minimal_width = 480
  for _, instance in ipairs(list) do
    local definition = library.read(instance.definition)
    local card = list_row(scroll)
    -- The same row as the tab's: icon, name, where it is, and the actions on the right.
    local top_row = card.add({ type = "flow", direction = "horizontal" })
    top_row.style.vertical_align = "center"
    top_row.style.horizontal_spacing = 8
    top_row.add({ type = "sprite", sprite = ICON })
    top_row.add({ type = "label", caption = definition and definition.name or "?", style = "caption_label" })
    muted(top_row.add({ type = "label", caption = { "lb.at", instance.anchor.x, instance.anchor.y, planet_of(instance) } }))
    top_row.add({ type = "empty-widget" }).style.horizontally_stretchable = true
    placement_actions(top_row, instance)
    placement_body(card, instance)
  end
end

-- Moves the camera to a placement without moving the character, and offers a way back.
local function look_at(player, position, surface)
  -- The big window would cover what is being looked at, so it gives way to a small bar; coming back
  -- reopens it where it was (the bar from an earlier look keeps what was open before that one).
  storage.lb.reopen = storage.lb.reopen or {}
  if not player.gui.screen[RETURN] then
    storage.lb.reopen[player.index] = player.gui.screen[FRAME] and "frame" or player.gui.screen[PANEL] and "panel" or nil
  end
  destroy(player, FRAME)
  destroy(player, PANEL)
  destroy(player, MERGE)
  player.set_controller({ type = defines.controllers.remote, position = position, surface = surface })
  destroy(player, RETURN)
  local frame = player.gui.screen.add({ type = "frame", name = RETURN, direction = "horizontal" })
  frame.auto_center = false
  -- Below the editing banner, so the banner's Save and Cancel stay visible while looking around.
  frame.location = { x = 8, y = 130 }
  frame.style.vertical_align = "center"
  frame.add({ type = "label", caption = { "lb.looking" } })
  frame.add({ type = "button", name = "lb-back", caption = { "lb.back" }, style = "back_button" })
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
