-- The search for copies of a blueprint already built in the world (see runtime/placements/copies.lua): started from the editor, it runs a little
-- each tick with the progress bar, then a window lists what it found. Every copy has a tick box (all ticked to start with, one box ticks or clears
-- them all) and a frame on the map the shape of a placement's box; a click on a copy shows it in the camera. The ticked copies are linked to the
-- blueprint together: they become placements of it.
local shared = require("runtime.gui.shared")
local copies = require("runtime.placements.copies")
local jobs = require("runtime.base.jobs")
local gui, library, map = shared.gui, shared.library, shared.map
local title_bar, open_window, dialog_content, dialog_footer, destroy = shared.title_bar, shared.open_window, shared.dialog_content,
  shared.dialog_footer, shared.destroy

local WINDOW = "lb-copies"
shared.COPIES = WINDOW
local VIEW_WIDTH, VIEW_HEIGHT = 440, 320
local LIST_WIDTH = 320
-- The frames on the map: a ticked copy in blue, the one shown thicker and brighter, one not ticked in grey.
local TICKED = { r = 0.25, g = 0.7, b = 1, a = 0.8 }
local SHOWN = { r = 0.45, g = 0.85, b = 1, a = 1 }
local CLEARED = { r = 0.55, g = 0.55, b = 0.55, a = 0.6 }

local function found_by()
  storage.lb.copies_found = storage.lb.copies_found or {}
  return storage.lb.copies_found
end

local function clear_frames(found)
  for _, id in pairs(found and found.frames or {}) do
    local drawn = rendering.get_object_by_id(id)
    if drawn and drawn.valid then
      drawn.destroy()
    end
  end
  if found then
    found.frames = {}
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
  clear_frames(found_by()[player.index])
  for _, match in ipairs(result.matches) do
    match.ticked = true
  end
  found_by()[player.index] = { definition = result.definition, force = result.force, matches = result.matches, costs = result.costs,
    shown = #result.matches > 0 and 1 or nil, frames = {} }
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

local function zoom_for(frame)
  local width, height = frame.right - frame.left + 6, frame.bottom - frame.top + 6
  return math.max(0.08, math.min(1, VIEW_WIDTH / (32 * width), VIEW_HEIGHT / (32 * height)))
end

-- The frames of all copies listed (for this player only), as the map frames a placement; found.frames[i] is the frame of copy i.
local function draw_frames(player, found)
  clear_frames(found)
  for index, match in ipairs(found.matches) do
    local surface = game.surfaces[match.surface_index]
    if surface then
      local shown = index == found.shown
      local drawn = rendering.draw_rectangle({
        color = shown and SHOWN or (match.ticked and TICKED or CLEARED), width = shown and 4 or 2, filled = false, surface = surface,
        players = { player }, left_top = { x = match.frame.left, y = match.frame.top }, right_bottom = { x = match.frame.right, y = match.frame.bottom },
      })
      found.frames[index] = drawn.id
    end
  end
end

-- One copy's frame drawn again as it stands now (shown, ticked or not).
local function restyle_frame(found, index)
  local match = found.matches[index]
  local drawn = match and found.frames[index] and rendering.get_object_by_id(found.frames[index])
  if drawn and drawn.valid then
    local shown = index == found.shown
    drawn.color = shown and SHOWN or (match.ticked and TICKED or CLEARED)
    drawn.width = shown and 4 or 2
  end
end

local function orientation_caption(match)
  local turned = { "lb.copies-turned", tostring((match.rotation or 0) * 90) }
  if match.mirror then
    return { "", turned, ", ", { "lb.copies-flipped" } }
  end
  return turned
end

local function detail_caption(match)
  local same = match.parts - match.missing - match.different
  return { "", { "lb.copies-detail", tostring(same), tostring(match.parts), tostring(match.different), tostring(match.missing) }, "\n",
    orientation_caption(match) }
end

local function ticked_count(found)
  local count = 0
  for _, match in ipairs(found.matches) do
    if match.ticked then
      count = count + 1
    end
  end
  return count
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
    clear_frames(found)
    local none = inner.add({ type = "label", caption = { "lb.copies-none" } })
    none.style.single_line = false
    none.style.maximal_width = 420
  else
    local columns = inner.add({ type = "flow", direction = "horizontal" })
    columns.style.horizontal_spacing = 12
    local left = columns.add({ type = "flow", direction = "vertical" })
    local ticked = ticked_count(found)
    local head = left.add({ type = "flow", direction = "horizontal" })
    head.style.vertical_align = "center"
    head.style.left_padding = 6
    head.add({ type = "checkbox", name = "lb-copies-all", state = ticked == #matches, caption = { "lb.copies-all", tostring(#matches) },
      tooltip = { "lb.copies-all-tip" } })
    local list_frame = left.add({ type = "frame", style = "deep_frame_in_shallow_frame", direction = "vertical" })
    local list = list_frame.add({ type = "scroll-pane", horizontal_scroll_policy = "never" })
    list.style.width = LIST_WIDTH
    list.style.height = VIEW_HEIGHT + 40
    for index, match in ipairs(matches) do
      local surface = game.surfaces[match.surface_index]
      local row = list.add({ type = "flow", direction = "horizontal" })
      row.style.vertical_align = "center"
      row.style.left_padding = 6
      row.style.horizontal_spacing = 4
      row.add({ type = "checkbox", name = "lb-copies-tick-" .. index, state = match.ticked == true, tags = { index = index } })
      local button = row.add({ type = "button", name = "lb-copies-pick-" .. index, style = "list_box_item",
        caption = { "lb.copies-row", tostring(math.floor(match.score * 100 + 0.5)), surface and surface_caption(surface) or "?",
          tostring(match.anchor.x), tostring(match.anchor.y) },
        tooltip = { "lb.copies-pick-tip" }, tags = { index = index } })
      button.style.horizontally_stretchable = true
      button.toggled = index == found.shown
    end
    local right = columns.add({ type = "flow", direction = "vertical" })
    local match = matches[found.shown or 1]
    local surface = game.surfaces[match.surface_index]
    local holder = right.add({ type = "frame", style = "deep_frame_in_shallow_frame" })
    local camera = holder.add({ type = "camera", name = "lb-copies-view", surface_index = surface and surface.index or 1,
      position = { x = (match.frame.left + match.frame.right) / 2, y = (match.frame.top + match.frame.bottom) / 2 }, zoom = zoom_for(match.frame) })
    camera.style.size = { VIEW_WIDTH, VIEW_HEIGHT }
    local detail = right.add({ type = "label", name = "lb-copies-detail", caption = detail_caption(match) })
    detail.style.single_line = false
    detail.style.maximal_width = VIEW_WIDTH
    draw_frames(player, found)
  end
  local back = { name = "lb-copies-close", caption = { "lb.close" } }
  if #matches > 0 then
    local count = ticked_count(found)
    local row = dialog_footer(frame, back, { name = "lb-copies-link-ticked", caption = { "lb.copies-link-ticked", tostring(count) },
      tooltip = { "lb.copies-link-tip" } })
    row["lb-copies-link-ticked"].enabled = count > 0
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

local function named(player, name)
  local window = player.gui.screen[WINDOW]
  return window and shared.find_named(window, name)[1]
end

-- (a click on a copy or a tick box changes only what it concerns: building the window again for each, with a row and a frame for every copy,
-- held the game up for some milliseconds a click)
function gui.copies_pick(player, index)
  local found = found_by()[player.index]
  local match = found and found.matches[index]
  if not match then
    return
  end
  local before = found.shown
  found.shown = index
  local camera = named(player, "lb-copies-view")
  if not camera then
    return gui.build_copies(player)
  end
  for _, which in ipairs({ before, index }) do
    local button = which and named(player, "lb-copies-pick-" .. which)
    if button then
      button.toggled = which == index
    end
    if which then
      restyle_frame(found, which)
    end
  end
  camera.surface_index = match.surface_index
  camera.position = { x = (match.frame.left + match.frame.right) / 2, y = (match.frame.top + match.frame.bottom) / 2 }
  camera.zoom = zoom_for(match.frame)
  local detail = named(player, "lb-copies-detail")
  if detail then
    detail.caption = detail_caption(match)
  end
end

-- The tick box for all and the link button, after a tick box changed.
local function update_ticks(player, found)
  local count = ticked_count(found)
  local all = named(player, "lb-copies-all")
  if all then
    all.state = count == #found.matches
  end
  local button = named(player, "lb-copies-link-ticked")
  if button then
    button.caption = { "lb.copies-link-ticked", tostring(count) }
    button.enabled = count > 0
  end
end

-- A tick box of the list (one copy, or all of them). Whether the element was one of the window's.
function gui.copies_checked(player, element)
  local name = element.name
  if name ~= "lb-copies-all" and name:sub(1, 15) ~= "lb-copies-tick-" then
    return false
  end
  local found = found_by()[player.index]
  if found then
    if name == "lb-copies-all" then
      for index, match in ipairs(found.matches) do
        match.ticked = element.state
        local box = named(player, "lb-copies-tick-" .. index)
        if box then
          box.state = element.state
        end
        restyle_frame(found, index)
      end
    else
      local index = element.tags.index
      local match = found.matches[index]
      if match then
        match.ticked = element.state
        restyle_frame(found, index)
      end
    end
    update_ticks(player, found)
  end
  return true
end

-- The ticked copies become placements of the blueprint; those not ticked stay listed.
function gui.copies_link_ticked(player)
  local found = found_by()[player.index]
  if not found then
    return
  end
  local ids, left = {}, {}
  for _, match in ipairs(found.matches) do
    if match.ticked then
      local instance = copies.link(match, found.definition, found.force)
      if instance then
        ids[#ids + 1] = instance.id
      end
    else
      left[#left + 1] = match
    end
  end
  if #ids > 0 then
    map.refresh(ids)
    shared.print(player, { "lb.copies-linked-all", tostring(#ids), library.peek(found.definition).name })
  end
  if #left == 0 then
    return gui.copies_close(player)
  end
  found.matches, found.shown = left, 1
  gui.build_copies(player)
end

function gui.copies_close(player)
  local found = found_by()[player.index]
  clear_frames(found)
  found_by()[player.index] = nil
  local frame = player.gui.screen[WINDOW]
  if frame then
    frame.destroy()
  end
end
