-- The search for copies of a blueprint already built in the world (see runtime/placements/copies.lua): started from the editor, it runs a little
-- each tick with the progress bar, then a window lists what it found. Each copy is shown in a camera with a frame drawn round it on the map;
-- the player links it to the blueprint (it becomes a placement) or puts it aside.
local shared = require("runtime.gui.shared")
local copies = require("runtime.placements.copies")
local jobs = require("runtime.base.jobs")
local gui, library, map = shared.gui, shared.library, shared.map
local title_bar, open_window, dialog_content, dialog_footer, destroy = shared.title_bar, shared.open_window, shared.dialog_content,
  shared.dialog_footer, shared.destroy

local WINDOW = "lb-copies"
shared.COPIES = WINDOW
local VIEW_WIDTH, VIEW_HEIGHT = 440, 320
local LIST_WIDTH = 300

local function found_by()
  storage.lb.copies_found = storage.lb.copies_found or {}
  return storage.lb.copies_found
end

local function clear_highlight(found)
  if found and found.highlight then
    local drawn = rendering.get_object_by_id(found.highlight)
    if drawn and drawn.valid then
      drawn.destroy()
    end
    found.highlight = nil
  end
end

-- Starts looking for copies of a design. (The saved design is looked for: what the open edit changed counts once it is saved.)
function gui.find_copies(player, definition_id)
  if copies.records()[player.index] then
    return
  end
  if not (library.peek(definition_id) and copies.start(player, definition_id, shared.lab.surface_name(), shared.lab.home_force(player))) then
    shared.print(player, { "lb.copies-nothing" }, "warn")
  end
end

-- Moves the searches on (every tick, from control.lua); a search that ended opens its window.
function gui.copies_tick()
  local records = copies.records()
  local ended = jobs.run(records, {
    label = "copies.step",
    title = "lb.copies-progress",
    first = "",
    step = function(player, ctx)
      local result = copies.step(player, ctx)
      if result then
        records[player.index] = nil
      end
      return result
    end,
    progress = function(ctx)
      return copies.progress(ctx), ""
    end,
  })
  for _, result in ipairs(ended or {}) do
    gui.copies_found(result.player, result)
  end
end

function gui.copies_found(player, result)
  clear_highlight(found_by()[player.index])
  found_by()[player.index] = { definition = result.definition, force = result.force, matches = result.matches, selected = #result.matches > 0 and 1 or nil,
    places = result.places }
  gui.build_copies(player)
end

local function surface_caption(surface)
  local caption
  pcall(function()
    if surface.platform then
      caption = surface.platform.name
    elseif surface.planet then
      caption = surface.planet.prototype.localised_name
    end
  end)
  return caption or surface.name
end

local function zoom_for(box)
  local width, height = box.right - box.left + 6, box.bottom - box.top + 6
  return math.max(0.08, math.min(1, VIEW_WIDTH / (32 * width), VIEW_HEIGHT / (32 * height)))
end

-- Frames the copy chosen on the map (for this player only), where the camera shows it.
local function draw_highlight(player, found, match)
  clear_highlight(found)
  local surface = game.surfaces[match.surface_index]
  if not surface then
    return
  end
  local drawn = rendering.draw_rectangle({
    color = { r = 0.3, g = 0.8, b = 1, a = 0.9 }, width = 3, filled = false, surface = surface, players = { player },
    left_top = { x = match.box.left - 1, y = match.box.top - 1 }, right_bottom = { x = match.box.right + 1, y = match.box.bottom + 1 },
  })
  found.highlight = drawn.id
end

local function orientation_caption(match)
  local turned = { "lb.copies-turned", tostring((match.rotation or 0) * 90) }
  if match.mirror then
    return { "", turned, ", ", { "lb.copies-flipped" } }
  end
  return turned
end

function gui.build_copies(player)
  local found = found_by()[player.index]
  if not found then
    return
  end
  local old = player.gui.screen[WINDOW]
  local location = old and old.location
  destroy(player, WINDOW)
  local definition = library.peek(found.definition)
  local frame = player.gui.screen.add({ type = "frame", name = WINDOW, direction = "vertical" })
  title_bar(frame, { "lb.copies-title", definition and definition.name or "?" })
  open_window(player, frame)
  local inner = dialog_content(frame)
  local matches = found.matches
  if #matches == 0 then
    clear_highlight(found)
    local none = inner.add({ type = "label", caption = { "lb.copies-none" } })
    none.style.single_line = false
    none.style.maximal_width = 420
  else
    local columns = inner.add({ type = "flow", direction = "horizontal" })
    columns.style.horizontal_spacing = 12
    local list_frame = columns.add({ type = "frame", style = "deep_frame_in_shallow_frame", direction = "vertical" })
    local list = list_frame.add({ type = "scroll-pane", horizontal_scroll_policy = "never" })
    list.style.width = LIST_WIDTH
    list.style.height = VIEW_HEIGHT + 64
    for index, match in ipairs(matches) do
      local surface = game.surfaces[match.surface_index]
      local button = list.add({ type = "button", name = "lb-copies-pick-" .. index, style = "list_box_item",
        caption = { "lb.copies-row", tostring(math.floor(match.score * 100 + 0.5)), surface and surface_caption(surface) or "?",
          tostring(match.anchor.x), tostring(match.anchor.y) },
        tags = { index = index } })
      button.style.horizontally_stretchable = true
      button.style.maximal_width = LIST_WIDTH
      button.toggled = index == found.selected
    end
    local right = columns.add({ type = "flow", direction = "vertical" })
    local match = matches[found.selected or 1]
    local surface = game.surfaces[match.surface_index]
    local holder = right.add({ type = "frame", style = "deep_frame_in_shallow_frame" })
    local camera = holder.add({ type = "camera", name = "lb-copies-view", surface_index = surface and surface.index or 1,
      position = { x = (match.box.left + match.box.right) / 2, y = (match.box.top + match.box.bottom) / 2 }, zoom = zoom_for(match.box) })
    camera.style.size = { VIEW_WIDTH, VIEW_HEIGHT }
    local same = match.parts - match.missing - match.different
    local detail = right.add({ type = "label", name = "lb-copies-detail",
      caption = { "", { "lb.copies-detail", tostring(same), tostring(match.parts), tostring(match.different), tostring(match.missing) }, "\n",
        orientation_caption(match) } })
    detail.style.single_line = false
    detail.style.maximal_width = VIEW_WIDTH
    local actions = right.add({ type = "flow", direction = "horizontal" })
    actions.style.top_margin = 4
    actions.add({ type = "button", name = "lb-copies-skip", caption = { "lb.copies-skip" }, tooltip = { "lb.copies-skip-tip" } })
    shared.filler(actions)
    actions.add({ type = "button", name = "lb-copies-link", style = "confirm_button", caption = { "lb.copies-link" },
      tooltip = { "lb.copies-link-tip" } })
    if surface then
      draw_highlight(player, found, match)
    end
  end
  local back = { name = "lb-copies-close", caption = { "lb.close" } }
  if #matches > 1 then
    dialog_footer(frame, back, { name = "lb-copies-link-all", caption = { "lb.copies-link-all", tostring(#matches) },
      tooltip = { "lb.copies-link-tip" } })
  else
    local row = frame.add({ type = "flow", style = "dialog_buttons_horizontal_flow", direction = "horizontal" })
    row.add({ type = "button", name = back.name, caption = back.caption, style = "back_button" })
  end
  if location then
    frame.location = location
  else
    frame.force_auto_center()
  end
end

function gui.copies_pick(player, index)
  local found = found_by()[player.index]
  if found and found.matches[index] then
    found.selected = index
    gui.build_copies(player)
  end
end

local function take_out(found, index)
  table.remove(found.matches, index)
  if #found.matches == 0 then
    found.selected = nil
  else
    found.selected = math.min(index, #found.matches)
  end
end

-- The copy shown becomes a placement of the blueprint.
function gui.copies_link(player)
  local found = found_by()[player.index]
  local index = found and found.selected
  local match = index and found.matches[index]
  if not match then
    return
  end
  local instance = copies.link(match, found.definition, found.force)
  take_out(found, index)
  if instance then
    map.refresh({ instance.id })
    shared.print(player, { "lb.copies-linked", library.peek(found.definition).name })
  end
  gui.build_copies(player)
end

function gui.copies_link_all(player)
  local found = found_by()[player.index]
  if not found then
    return
  end
  local ids = {}
  for _, match in ipairs(found.matches) do
    local instance = copies.link(match, found.definition, found.force)
    if instance then
      ids[#ids + 1] = instance.id
    end
  end
  found.matches, found.selected = {}, nil
  map.refresh(ids)
  shared.print(player, { "lb.copies-linked-all", tostring(#ids), library.peek(found.definition).name })
  gui.copies_close(player)
end

-- The copy shown is not one: it leaves the list (a later search finds it again).
function gui.copies_skip(player)
  local found = found_by()[player.index]
  local index = found and found.selected
  if index and found.matches[index] then
    take_out(found, index)
    gui.build_copies(player)
  end
end

function gui.copies_close(player)
  local found = found_by()[player.index]
  clear_highlight(found)
  found_by()[player.index] = nil
  local frame = player.gui.screen[WINDOW]
  if frame then
    frame.destroy()
  end
end
