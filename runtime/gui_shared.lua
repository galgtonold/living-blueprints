-- Player interface. Players work with names and buttons only; ids stay internal.
-- All text comes from locale/en/locale.cfg (section [lb]).
--
--   Main window (top-bar button): Designs, Placements and Production tabs.
--   Banner: shown while a design is open for editing; save or cancel.
--   Capture window: names a new design from an area the player selected.
--   Rename window: changes a design's name.
--   Panel: the placements inside a selected area, with decisions and actions.
--   Confirm window: asks before anything that changes the world or throws work away.
--   Camera return window: shown while the player is looking at a placement.
--
-- Every button calls the same code the chat commands use.
local instances = require("runtime.instances")
local words = require("runtime.words")
local library = require("runtime.library")
local commands = require("runtime.commands")
local lab = require("runtime.lab")
local map = require("runtime.map")
local nesting = require("runtime.nesting")
local sync = require("runtime.sync")
local expand = require("core.expand")
local world = require("runtime.world")
local rates = require("runtime.rates")
local folders = require("runtime.folders")
local production = require("runtime.production")
local dependencies = require("runtime.dependencies")
local wire = require("runtime.wire")
local exchange = require("runtime.exchange")
local sharing = require("runtime.sharing")
local model = require("core.model")

local shared = {}
local richname = require("runtime.richname")
local perf = require("runtime.perf")

-- The colours of what a label says, as the game's own label styles have them (orange_label, red_label, green_label, grey_label, caption_label,
-- info_label): one meaning, one colour. Use these instead of writing numbers (see docs/gui-design.md, rule 15).
shared.TONE = {
  warn = { r = 0.98, g = 0.66, b = 0.22 },
  error = { r = 1, g = 0.557, b = 0.557 },
  ok = { r = 0, g = 1, b = 0 },
  muted = { r = 0.5, g = 0.5, b = 0.5 },
  caption = { r = 1, g = 0.902, b = 0.753 },
  info = { r = 0.502, g = 0.808, b = 0.941 },
}

-- The same as rich text, for a part of a caption or a tooltip: "[color=0.5,0.5,0.5]".
function shared.tone_text(name)
  local color = shared.TONE[name]
  return string.format("[color=%g,%g,%g]", color.r, color.g, color.b)
end

-- The colours of progress bars, as the game's own bars have them: production_progressbar's green, heat_progressbar's red, the palette's orange,
-- and grey for one that only shows an amount.
shared.BAR = {
  ok = { r = 43 / 255, g = 227 / 255, b = 39 / 255 },
  warn = shared.TONE.warn,
  error = { r = 218 / 255, g = 69 / 255, b = 53 / 255 },
  neutral = shared.TONE.muted,
}

-- The bar colour of a share (0 to 1), on the same scale as percent_tone.
function shared.share_bar(fraction)
  return fraction >= 0.9 and shared.BAR.ok or fraction >= 0.5 and shared.BAR.warn or shared.BAR.error
end

-- The colour of how well something does, a share in percent: fine (green) from 90, a warning (orange) from 50, else an error (red). One scale for
-- every such figure (machines, a design, a placement).
function shared.percent_tone(percent)
  return percent >= 90 and shared.TONE.ok or percent >= 50 and shared.TONE.warn or shared.TONE.error
end

local gui = {}

-- Localised count text: picks the singular or plural key.
local function counted(count, one_key, many_key)
  if count == 1 then
    return { one_key }
  end
  return { many_key, count }
end

-- A short message over the player's character, so a save or discard is seen without reading chat.
local function flash(player, key)
  pcall(function()
    player.create_local_flying_text({ text = { "lb." .. key }, position = player.position, time_to_live = 120 })
  end)
end

-- Which surface (planet) a placement is on, so the same coordinates on two planets read apart.
local function planet_of(instance)
  local surface = game.surfaces[instance.surface_index]
  if not surface then
    return "?"
  end
  -- The planet's own name when it has one ("Nauvis"), not the internal surface name.
  if surface.planet then
    return surface.planet.prototype.localised_name
  end
  return surface.name
end

-- Why a design cannot be deleted right now, as a message key and its argument; nil when it can.
local function delete_blocker(id, definitions)
  if lab.is_open(id) or lab.waiting_on(id) then
    return "msg-delete-open"
  end
  local placed = #instances.of_definition(id)
  if placed > 0 then
    -- The count goes in as a number, so the message can pick the singular or plural form.
    return "msg-delete-placed", placed
  end
  for _, other in pairs(definitions or library.peek_all()) do
    for _, link in pairs(other.children or {}) do
      if link.definition == id and other.id ~= id then
        return "msg-delete-used"
      end
    end
    -- A design that a parameter of another one names (as its default, among its options, or as a placement's choice).
    if other.id ~= id then
      for _, param in ipairs(other.params or {}) do
        if param.type == "design" then
          if param.default == id then
            return "msg-delete-named"
          end
          for _, option in ipairs(param.options or {}) do
            if option == id then
              return "msg-delete-named"
            end
          end
          for _, rule in ipairs(param.rules or {}) do
            if rule.value == id then
              return "msg-delete-named"
            end
          end
        end
      end
    end
  end
  for _, instance in pairs(instances.all()) do
    for _, value in pairs(instance.params or {}) do
      if value == id then
        return "msg-delete-named"
      end
    end
  end
  return nil
end

-- Designs are told apart by name, so two designs cannot share one. except_id is the design being renamed.
local function name_taken(text, except_id)
  for id, definition in pairs(library.peek_all()) do
    if id ~= except_id and definition.name == text then
      return true
    end
  end
  return false
end

local TOOLBAR_WIDTH = 192 -- (five buttons of 36 and the frame round them)
local PICKER = "lb-picker"
local MERGE = "lb-merge"
local TOGGLE = "lb-toggle"
local FRAME = "lb-frame"
local BANNER = "lb-banner"
local PANEL = "lb-panel"
local CONFIRM = "lb-confirm"
local RETURN = "lb-return"
local ICON = "item/blueprint"

-- The name a part is shown with: the prototype's own localised name when it has one.
local function entity_caption(name)
  local ok, prototype = pcall(function()
    return prototypes.entity[name]
  end)
  if ok and prototype and prototype.localised_name then
    return prototype.localised_name
  end
  return { "entity-name." .. name }
end

-- What failed is said where the player is looking, as the game says "Cannot build here": a short red text over the character and the
-- game's error sound. Messages that need more than a line also go to the chat.
local FAILS = {
  ["msg-hand-full"] = false, ["msg-give-hand-full"] = false, ["msg-could-not-build"] = false, ["msg-no-room"] = false,
  ["msg-import-invalid"] = false, ["msg-import-empty"] = false, ["msg-import-nothing"] = false, ["msg-not-in-editor"] = false,
  ["msg-element-missing"] = false, ["msg-resolve-usage"] = false, ["msg-extract-empty"] = false, ["msg-extract-failed"] = false,
  ["msg-need-name"] = false, ["msg-name-taken"] = false, ["msg-no-parts"] = false, ["msg-blocked"] = true,
  ["msg-save-refused"] = true, ["msg-delete-placed"] = true, ["msg-delete-open"] = true, ["msg-delete-used"] = true,
  ["msg-delete-named"] = true, ["reason-someone-else"] = false, ["reason-not-owner"] = false, ["away-no-look"] = false, ["msg-folder-into-itself"] = false,
  ["msg-folder-empty"] = false,
}

-- What was done that the player sees happen: a few words at the cursor, not a line in the chat (a chat full of "Saved" pushes out what matters;
-- see docs/ui/writing.md).
local NOTES = {
  ["msg-saved"] = true, ["msg-unlinked"] = true, ["msg-shared"] = true, ["msg-unshared"] = true, ["msg-duplicated"] = true,
  ["msg-cleared-items"] = true, ["msg-repeat-done"] = true, ["msg-follow-started"] = true, ["msg-left-edit"] = true,
}

-- Whether the player is in the editing area: there is no character there to put words over, and the toolbar is where the cursor is when a
-- button was pressed. What would be said there goes to the chat.
local function in_editor(player)
  return shared.lab and shared.lab.open_for and shared.lab.open_for(player) ~= nil
end
shared.in_editor = in_editor

local function fail(player, key, ...)
  local text = { "lb." .. key, ... }
  if in_editor(player) then
    shared.print(player, text, "error")
    pcall(function() player.play_sound({ path = "utility/cannot_build" }) end)
    return
  end
  pcall(function()
    player.create_local_flying_text({ text = text, position = player.position, color = shared.TONE.error, time_to_live = 180 })
    player.play_sound({ path = "utility/cannot_build" })
  end)
end

-- Undo, as the game offers it: what the mod does that the world's undo cannot see is put in the game's undo queue (Ctrl+Z) too,
-- with no question first. (A question is only for what cannot be taken back.)

local function deep_copy(value)
  if type(value) ~= "table" then
    return value
  end
  local result = {}
  for key, item in pairs(value) do
    result[key] = deep_copy(item)
  end
  return result
end
shared.deep_copy = deep_copy

-- What is in the game's undo queue (by the tag of its marker): { player, kind, data, text, guard }. Kept until used, the newest few.
local QUEUED = 30

-- The state a taking back is checked against: a design as it is now (its text), or that it is not there (a placement).
local function guard_of(kind, data)
  if kind == "definition" then
    local now = library.read(data.id)
    return now and helpers.table_to_json(now) or false
  elseif kind == "definitions" then
    -- (each design as the import wrote it: a design edited since is not put back over those edits)
    local list = {}
    for index, saved in ipairs(data) do
      local now = library.read(saved.id)
      list[index] = now and helpers.table_to_json(now) or false
    end
    return list
  end
  return false
end

-- Puts the offer in the game's undo queue too, so that Ctrl+Z takes it back in its turn with what the player did in the world.
local function queue_undo(player, offer, text)
  local stack = player.undo_redo_stack
  local surface = player.surface
  if not (stack and surface and surface.valid) then
    return
  end
  storage.lb.undo_seq = (storage.lb.undo_seq or 0) + 1
  local id = storage.lb.undo_seq
  local marker = surface.create_entity({ name = "lb-undo-marker", position = player.position, force = player.force, raise_built = false })
  if not marker then
    return
  end
  local inventory = player.get_main_inventory()
  local before_items = inventory and inventory.get_item_count("lb-undo-marker") or 0
  local before = stack.get_undo_item_count()
  local ok = pcall(function()
    return player.mine_entity(marker, true)
  end)
  if not ok and marker.valid then
    marker.destroy()
  end
  -- (what came into the inventory goes again)
  if inventory then
    local extra = inventory.get_item_count("lb-undo-marker") - before_items
    if extra > 0 then
      inventory.remove({ name = "lb-undo-marker", count = extra })
    end
  end
  if stack.get_undo_item_count() > before then
    stack.set_undo_tag(1, 1, "lb-undo", id)
    -- (the next Ctrl+Z takes this step back: a design inside removed before it is not given back with it, see lab.forget_removed_links)
    lab.forget_removed_links(player)
    storage.lb.undo_queue = storage.lb.undo_queue or {}
    storage.lb.undo_queue[id] = { player = player.index, kind = offer.kind, data = offer.data, text = text, guard = guard_of(offer.kind, offer.data) }
    offer.id = id
    -- (only the last QUEUED of them are kept, in both queues: an entry put back by a redo keeps its old number, and a delete taken back keeps a
    -- whole copy of the blueprint for Ctrl+Y; neither may stay in the save for ever)
    for _, queue in ipairs({ storage.lb.undo_queue, storage.lb.redo_queue or {} }) do
      for old in pairs(queue) do
        if old <= id - QUEUED then
          queue[old] = nil
        end
      end
    end
  end
end

-- What the player did put in the game's undo queue (Ctrl+Z takes it back in its turn).
function shared.offer_undo(player, text, kind, data)
  queue_undo(player, { kind = kind, data = data, tick = game.tick }, text)
end

gui.offer_undo = shared.offer_undo
-- (a message of the mod in the chat, in the colour of a warning or an error: see shared.print)
gui.print_message = function(...)
  return shared.print(...)
end

-- Returns false when there was nothing to bring back.
function shared.restore(player, kind, data)
  if kind == "instance" then
    instances.restore(deep_copy(data))
  elseif kind == "definition" then
    local back = deep_copy(data)
    -- (a design that is brought back is its maker's again, and as shared as it was)
    local owner, was_shared = back.lb_owner, back.lb_shared
    back.lb_owner, back.lb_shared = nil, nil
    library.write(back)
    if owner then
      sharing.claim_index(back.id, owner)
      if was_shared then
        sharing.share(back.id)
      end
    end
    sync.definition_changed(data.id)
  elseif kind == "definitions" then
    -- (designs an import replaced: as they were, those that are not being edited now)
    local back = 0
    for _, saved in ipairs(data) do
      if library.exists(saved.id) and not lab.is_open(saved.id) and not lab.container_open(saved.id) then
        -- (not into a design that holds a design that is gone since, or one that would hold itself)
        local candidate = {}
        for other_id, other in pairs(library.peek_all()) do
          candidate[other_id] = other
        end
        candidate[saved.id] = saved
        if #model.validate(candidate, saved.id) == 0 then
          library.write(deep_copy(saved))
          local ok, err = pcall(sync.definition_changed, saved.id)
          if not ok then
            log("living-blueprints: bringing placements up to date after taking an import back failed: " .. tostring(err))
          end
          back = back + 1
        end
      end
    end
    if back == 0 then
      return false
    end
  elseif kind == "children" then
    -- (designs taken out of the one being edited, while that edit is still open)
    if lab.open_for(player) ~= data.definition or lab.restore_links(player, data.keys) == 0 then
      return false
    end
    gui.build_banner(player)
  elseif kind == "created" then
    -- (what a wiring up added to the editing area, while that edit is still open)
    if lab.open_for(player) ~= data.definition then
      return false
    end
    local gone = 0
    for _, entity in ipairs(data.entities) do
      if entity.valid then
        entity.destroy()
        gone = gone + 1
      end
    end
    if gone == 0 then
      return false
    end
  elseif kind == "loop" then
    -- (a repeat of a design inside, while that edit is still open: laid again as it was, or one copy where there was none)
    if lab.open_for(player) ~= data.definition then
      return false
    end
    local old = data.old
    local made
    if old then
      made = lab.set_loop(player, data.ref, old.direction, old.count, old.gap, old.rows, old.row_gap, old.row_direction, old.count_param,
        old.rows_param)
    else
      made = lab.set_loop(player, data.ref, data.direction or "east", 1, 0)
    end
    if made == 0 then
      return false
    end
    gui.build_banner(player)
  elseif kind == "params" then
    -- (what the parameters held, while that edit is still open)
    if lab.open_for(player) ~= data.definition or not lab.restore_params(player, data) then
      return false
    end
    gui.refresh_params_editor(player)
  end
  return true
end

-- Ctrl+Z took the marker back: what it stands for is taken back, if nothing has changed it since (a design edited after it was unlinked would lose
-- those edits). Says what happened.
function shared.undo_from_queue(player, id)
  local entry = storage.lb.undo_queue and storage.lb.undo_queue[id]
  if not entry then
    return
  end
  storage.lb.undo_queue[id] = nil
  local changed
  if entry.kind == "definition" then
    local now = library.read(entry.data.id)
    changed = (now and helpers.table_to_json(now) or false) ~= entry.guard
  elseif entry.kind == "instance" then
    changed = instances.get(entry.data.id) ~= nil
  elseif entry.kind == "definitions" then
    for index, saved in ipairs(entry.data) do
      local now = library.read(saved.id)
      if (now and helpers.table_to_json(now) or false) ~= (entry.guard and entry.guard[index]) then
        changed = true
      end
    end
  end
  if changed or not shared.restore(player, entry.kind, entry.data) then
    shared.warn(player, { "lb.undo-stale" })
    return
  end
  map.refresh()
  gui.refresh_open()
  shared.notify(player, { "lb.undone", entry.text })
  -- (kept for Ctrl+Y: see redo_from_queue and shared.redo_latest; with the state of the player's queues now, so that Ctrl+Y does it again only
  -- while nothing else was done or undone since)
  local stack = player.undo_redo_stack
  entry.mark = stack and { undo = stack.get_undo_item_count(), redo = stack.get_redo_item_count(), tick = game.tick } or nil
  storage.lb.redo_queue = storage.lb.redo_queue or {}
  storage.lb.redo_queue[id] = entry
end
gui.undo_from_queue = shared.undo_from_queue

-- Ctrl+Y after Ctrl+Z took one of the mod's actions back: a placement unlinked again, a blueprint deleted again, if nothing has changed it since.
-- The game puts its item back into the undo queue with the same tag, so the entry goes back to the undo queue for another Ctrl+Z. What only holds
-- in an edit (parts taken out, a wiring up, repeats, parameters) is not done again: the edit has the game's own undo for its parts.
-- (does what the entry stands for again: true when it could)
local function redo_entry(player, entry)
  local done = false
  if entry.kind == "instance" then
    local instance = instances.get(entry.data.id)
    if instance then
      sync.cancel_waiting(instance)
      entry.data = shared.deep_copy(instance)
      instances.remove(instance.id)
      done = true
    end
  elseif entry.kind == "definition" then
    local id_of = entry.data.id
    if library.exists(id_of) and not delete_blocker(id_of) then
      local design = library.read(id_of)
      design.lb_owner, design.lb_shared = sharing.owner(id_of), sharing.is_shared(id_of)
      library.remove(id_of)
      entry.data = design
      done = true
    end
  end
  return done
end

-- Ctrl+Y, as the game's redo key (see the custom input lb-redo in data.lua). The game itself cannot redo the mod's steps: Ctrl+Z gives the marker
-- back as a ghost, which the mod has to take away (in the world robots would come for it), and with it the game drops the step from its redo
-- queue, so Ctrl+Y did nothing (found in a playtest). So the mod does its newest step taken back again itself, while the player's queues are as
-- that Ctrl+Z left them: nothing done since (the undo queue as it was), nothing of the game's own to redo first (the redo queue as it was, or less
-- by the dropped step, as the game may have counted it already). Done again, it goes into the undo queue anew, for another Ctrl+Z.
function shared.redo_latest(player)
  local stack = player.undo_redo_stack
  local queue = storage.lb.redo_queue
  if not (stack and queue) then
    return false
  end
  local newest, newest_id
  for id, entry in pairs(queue) do
    if entry.player == player.index and entry.mark and (not newest_id or id > newest_id) then
      newest, newest_id = entry, id
    end
  end
  if not newest then
    return false
  end
  local undo_count, redo_count = stack.get_undo_item_count(), stack.get_redo_item_count()
  if undo_count ~= newest.mark.undo or (redo_count ~= newest.mark.redo and redo_count ~= newest.mark.redo - 1) then
    return false
  end
  queue[newest_id] = nil
  if not redo_entry(player, newest) then
    shared.warn(player, { "lb.redo-stale" })
    return false
  end
  map.refresh()
  gui.refresh_open()
  shared.notify(player, { "lb.redone", newest.text })
  shared.offer_undo(player, newest.text, newest.kind, newest.data)
  return true
end
gui.redo_latest = shared.redo_latest

function shared.redo_from_queue(player, id)
  local entry = storage.lb.redo_queue and storage.lb.redo_queue[id]
  if not entry then
    return
  end
  storage.lb.redo_queue[id] = nil
  local done = false
  if entry.kind == "instance" then
    local instance = instances.get(entry.data.id)
    if instance then
      sync.cancel_waiting(instance)
      entry.data = shared.deep_copy(instance)
      instances.remove(instance.id)
      done = true
    end
  elseif entry.kind == "definition" then
    local id_of = entry.data.id
    if library.exists(id_of) and not delete_blocker(id_of) then
      local design = library.read(id_of)
      design.lb_owner, design.lb_shared = sharing.owner(id_of), sharing.is_shared(id_of)
      library.remove(id_of)
      entry.data = design
      done = true
    end
  end
  if not done then
    shared.warn(player, { "lb.redo-stale" })
    return
  end
  entry.guard = guard_of(entry.kind, entry.data)
  storage.lb.undo_queue = storage.lb.undo_queue or {}
  storage.lb.undo_queue[id] = entry
  map.refresh()
  gui.refresh_open()
  shared.notify(player, { "lb.redone", entry.text })
end
gui.redo_from_queue = shared.redo_from_queue

-- Small builders for what every window repeats, so a window is written as what it holds, not as spacing and alignment.
-- A horizontal row of controls, vertically centred, with the game's spacing (8).
function shared.row(parent, spacing)
  local row = parent.add({ type = "flow", direction = "horizontal" })
  row.style.vertical_align = "center"
  row.style.horizontal_spacing = spacing or 8
  return row
end

-- A vertical column with the game's spacing (4, or 8 for sections).
function shared.column(parent, spacing)
  local column = parent.add({ type = "flow", direction = "vertical" })
  column.style.vertical_spacing = spacing or 4
  return column
end

-- Empty space that takes what is left in a row, pushing what follows to the right edge.
function shared.filler(parent)
  local filler = parent.add({ type = "empty-widget" })
  filler.style.horizontally_stretchable = true
  return filler
end

-- Messages that say something was done only in part, or not at all for a reason the player should look at: in the colour of a warning. (Failures,
-- see FAILS, are in the colour of an error.) Both are light enough to read on the chat's dark background.
local WARNS = {
  ["msg-resolved-some"] = true, ["msg-repeat-some"] = true, ["msg-import-blocked"] = true, ["capture-too-big"] = true,
  ["reason-someone-else"] = true, ["reason-not-owner"] = true, ["undo-stale"] = true, ["bind-nothing"] = true,
}

-- Prints a message of the mod in the chat: { "lb.prefix", text }, in the colour of `tone` ("warn", "error") when given.
function shared.print(player, text, tone)
  local message = { "", { "lb.prefix" }, " ", text }
  if tone and shared.TONE[tone] then
    player.print(message, { color = shared.TONE[tone] })
  else
    player.print(message)
  end
end

-- A few words at the cursor for what was just done (see NOTES); in the chat when they cannot be shown there (no cursor: the player is away).
function shared.notify(player, text)
  if in_editor(player) then
    shared.print(player, text)
    return
  end
  local ok = pcall(function()
    player.create_local_flying_text({ text = text, create_at_cursor = true, time_to_live = 120 })
  end)
  if not ok then
    shared.print(player, text)
  end
end

-- A warning in the chat, a plain text or a localised one.
function shared.warn(player, text)
  shared.print(player, text, "warn")
end

local function say(player, key, ...)
  if FAILS[key] ~= nil then
    fail(player, key, ...)
    -- (in the editor fail said it in the chat already)
    if not FAILS[key] or in_editor(player) then
      return
    end
    shared.print(player, { "lb." .. key, ... }, "error")
    return
  end
  if NOTES[key] then
    shared.notify(player, { "lb." .. key, ... })
    return
  end
  shared.print(player, { "lb." .. key, ... }, WARNS[key] and "warn" or nil)
end

-- Makes a window the one Escape closes. Only the top window is closed by Escape, so
-- opening a dialog over a panel does not close the panel. The window it opened over is
-- remembered, so closing it hands Escape back there.
local function open_window(player, frame)
  storage.lb.top = storage.lb.top or {}
  storage.lb.stack = storage.lb.stack or {}
  local stack = storage.lb.stack[player.index] or {}
  local previous = storage.lb.top[player.index]
  if previous and previous ~= frame.name then
    stack[#stack + 1] = previous
  end
  -- A window is never beneath itself (a rebuild of the same window).
  for index = #stack, 1, -1 do
    if stack[index] == frame.name then
      table.remove(stack, index)
    end
  end
  storage.lb.stack[player.index] = stack
  storage.lb.top[player.index] = frame.name
  -- Switching windows closes the previous one as far as the game is concerned; that is not an Escape.
  storage.lb.switching = player.index
  player.opened = frame
  storage.lb.switching = nil
end

local shortcut_state

-- Icon-only button in Factorio's tool button style, with its meaning in the tooltip, as native lists do.
local function tool_button(parent, name, sprite, tooltip, tags)
  return parent.add({ type = "sprite-button", name = name, sprite = sprite, style = "tool_button",
    tooltip = tooltip, tags = tags })
end

local function destroy(player, name)
  local element = player.gui.screen[name]
  if element then
    element.destroy()
  end
  if name == FRAME then
    shortcut_state(player, false)
  end
  if name == BANNER then
    local toolbar = player.gui.screen["lb-toolbar"]
    if toolbar then
      toolbar.destroy()
    end
    -- The windows of editing (the pickers of designs and items, the parameters, the repeat, the research and the dashboard) do not outlive it:
    -- the research window's sliders set the force the player is on, which after the edit is their real one.
    if not lab.open_for(player) then
      for _, window in ipairs({ "lb-picker", "lb-dpick", "lb-params", "lb-repeat", "lb-research", "lb-dashboard" }) do
        local found = player.gui.screen[window]
        if found then
          found.destroy()
        end
      end
    end
  end
end

-- Depth-first search for elements with a given name inside an element.
local function find_named(element, name, found)
  found = found or {}
  if element.name == name then
    found[#found + 1] = element
  end
  for _, child in pairs(element.children) do
    find_named(child, name, found)
  end
  return found
end

-- Plain-language version of a conflict reason, for players.
-- Players see wording chosen by the conflict's code (see words.conflict); the blocker is shown by its localised name.
local function plain(item, name)
  if item.code == "blocked" and item.blocker then
    return { "lb.reason-blocked-by", entity_caption(item.blocker) }
  end
  -- Why a part could not be placed: what it needs that the ground does not give.
  local prototype = item.code == "could_not_build" and name and prototypes.entity[name]
  if prototype and prototype.type == "mining-drill" then
    return { "lb.reason-no-resource" }
  elseif prototype and prototype.type == "offshore-pump" then
    return { "lb.reason-no-water" }
  elseif prototype and item.code == "could_not_build" then
    return { "lb.reason-ground" }
  end
  return words.conflict(item)
end

-- The part a conflict is about, as the merge windows name it: a part the blueprint put another one in place of is both, "Inserter -> Fast inserter".
local function conflict_caption(item)
  local states = item.states or {}
  local old = item.replaces and (states.base or states.mine)
  if old and states.design then
    return { "lb.merge-part-replaced", entity_caption(old.name), entity_caption(states.design.name) }
  end
  local anchor = states.design or states.mine or states.base
  return anchor and entity_caption(anchor.name) or item.element_id
end

-- Every button in a conflict entry and its placement actions has this width, so they form a grid.
local CONFLICT_BUTTON_WIDTH = 130

-- One conflict: the affected part by name, why, and the two decisions. Where something blocks the part, "Use design"
-- orders it removed and places the part once it is gone.
local function decision_row(card, instance, item)
  local base = instance.base[item.element_id]
  local blocked = item.code == "blocked"
  local part = base and base.name or item.part
  local position = item.position or (base and base.position)
  -- The reason has a line of its own, so it is not squeezed beside the buttons; the buttons follow.
  -- (a part the blueprint put another one in place of is named as both: the reason speaks of the old one)
  local text = card.add({ type = "label", caption = { "lb.needs-decision",
    item.replaces and conflict_caption(item) or part and entity_caption(part) or { "lb.a-part" }, plain(item) } })
  text.style.single_line = false
  text.style.maximal_width = 620
  -- A conflict is a warning, so it is drawn in the warning colour.
  text.style.font_color = shared.TONE.warn
  local row = card.add({ type = "flow", direction = "horizontal" })
  -- Pushed to the right edge, as the placement's own buttons below it are, so the two rows line up.
  shared.filler(row)
  -- Show part first, then the two decisions, so the choices sit together. Equal widths make a grid.
  row.add({
    type = "button",
    name = "lb-show",
    caption = { "lb.show-part" },
    style = "button",
    tags = { instance = instance.id, x = position and position.x, y = position and position.y },
  }).style.minimal_width = CONFLICT_BUTTON_WIDTH
  row.add({
    type = "button",
    name = "lb-keep-local",
    -- Where the part is blocked, the player changed nothing: "Skip" says so better than "Keep mine".
    caption = { blocked and "lb.skip-change" or "lb.keep-mine" },
    tooltip = { blocked and "lb.skip-change-tip" or "lb.keep-mine-tip" },
    tags = { instance = instance.id, element = item.element_id, choice = "local" },
  }).style.minimal_width = CONFLICT_BUTTON_WIDTH
  -- "Use design" and its muted reason share one column, so the reason sits directly under the button.
  local use_column = row.add({ type = "flow", direction = "vertical" })
  use_column.style.vertical_spacing = 0
  local use = use_column.add({
    type = "button",
    name = "lb-use-master",
    caption = { "lb.use-design" },
    tooltip = { blocked and "lb.use-design-blocked-tip" or "lb.use-design-tip" },
    tags = { instance = instance.id, element = item.element_id, choice = "master" },
  })
  use.style.minimal_width = CONFLICT_BUTTON_WIDTH
end

-- The window opens from the shortcut bar. An older version put a button in the top left; it is removed.
function gui.add_button(player)
  local old = player.gui.top[TOGGLE]
  if old and old.valid then
    old.destroy()
  end
  pcall(function()
    player.set_shortcut_toggled("lb-window", player.gui.screen[FRAME] ~= nil)
  end)
end

-- Keeps the shortcut pressed while the window is open.
shortcut_state = function(player, open)
  pcall(function()
    player.set_shortcut_toggled("lb-window", open)
  end)
end

-- What players call things: a search for one of these finds the designs that make (or use) the item, as one for the item's own name does.
local NICKNAMES = {
  { "red science", "automation-science-pack" }, { "green science", "logistic-science-pack" }, { "black science", "military-science-pack" },
  { "grey science", "military-science-pack" }, { "gray science", "military-science-pack" }, { "military science", "military-science-pack" },
  { "blue science", "chemical-science-pack" }, { "purple science", "production-science-pack" }, { "yellow science", "utility-science-pack" },
  { "white science", "space-science-pack" }, { "space science", "space-science-pack" }, { "orange science", "metallurgic-science-pack" },
  { "metallurgic science", "metallurgic-science-pack" }, { "pink science", "electromagnetic-science-pack" },
  { "magenta science", "electromagnetic-science-pack" }, { "electromagnetic science", "electromagnetic-science-pack" },
  { "agricultural science", "agricultural-science-pack" }, { "gleba science", "agricultural-science-pack" },
  { "cryogenic science", "cryogenic-science-pack" }, { "dark blue science", "cryogenic-science-pack" }, { "promethium science", "promethium-science-pack" },
  { "green circuit", "electronic-circuit" }, { "red circuit", "advanced-circuit" }, { "blue circuit", "processing-unit" },
  { "gear", "iron-gear-wheel" }, { "cable", "copper-cable" }, { "copper wire", "copper-cable" }, { "stick", "iron-stick" },
  { "lds", "low-density-structure" }, { "low density", "low-density-structure" }, { "rcu", "processing-unit" }, { "bot frame", "flying-robot-frame" },
  { "robot frame", "flying-robot-frame" }, { "frames", "flying-robot-frame" }, { "engine", "engine-unit" }, { "electric engine", "electric-engine-unit" },
  { "plastic", "plastic-bar" }, { "acid", "sulfuric-acid" }, { "rocket fuel", "rocket-fuel" }, { "solid fuel", "solid-fuel" },
  { "smelting", "iron-plate" }, { "smelting", "copper-plate" }, { "smelter", "iron-plate" }, { "smelter", "copper-plate" }, { "steel", "steel-plate" },
  { "oil", "petroleum-gas" }, { "refinery", "petroleum-gas" }, { "cracking", "petroleum-gas" }, { "modules", "speed-module" },
  { "modules", "productivity-module" }, { "modules", "efficiency-module" }, { "ammo", "firearm-magazine" }, { "ammo", "piercing-rounds-magazine" },
  { "belts", "transport-belt" }, { "inserters", "inserter" }, { "rails", "rail" }, { "walls", "stone-wall" }, { "bricks", "stone-brick" },
  { "power", "steam" }, { "steam", "steam" },
}

-- The recipes a design's machines are set to, and what they make, as names to search ("production-science-pack", also with spaces): a design called
-- "Design 5" that makes purple science is found by "production science" and by "purple science". Kept by design until the library changes.
local function design_terms(id, definition)
  storage.lb.search_terms = storage.lb.search_terms or {}
  local cache = storage.lb.search_terms
  local epoch = library.epoch and library.epoch() or 0
  if cache.epoch ~= epoch then
    storage.lb.search_terms = { epoch = epoch }
    cache = storage.lb.search_terms
  end
  if cache[id] then
    return cache[id]
  end
  local names, seen = {}, {}
  local function add(name)
    if type(name) == "string" and not seen[name] then
      seen[name] = true
      names[#names + 1] = name
    end
  end
  local function walk(def, depth)
    for _, element_state in pairs(def and def.elements or {}) do
      local recipe = element_state.settings and element_state.settings.recipe
      recipe = type(recipe) == "table" and recipe.name or recipe
      if type(recipe) == "string" then
        add(recipe)
        local prototype = prototypes.recipe[recipe]
        for _, product in ipairs(prototype and prototype.products or {}) do
          add(product.name)
        end
      end
    end
    -- (and those of the designs inside it, a few levels deep)
    if depth < 3 then
      for _, link in pairs(def and def.children or {}) do
        walk(library.peek and library.peek(link.definition) or nil, depth + 1)
      end
    end
  end
  walk(definition, 0)
  local text = table.concat(names, " ")
  cache[id] = text .. " " .. text:gsub("%-", " ")
  return cache[id]
end

-- Whether a design answers a search: its name, its folder, the recipes of its machines and what they make, or what players call those.
local function design_answers(id, definition, needle)
  if needle == "" or definition.name:lower():find(needle, 1, true) or (definition.group or ""):lower():find(needle, 1, true) then
    return true
  end
  local terms = design_terms(id, definition)
  if terms:find(needle, 1, true) then
    return true
  end
  -- (three letters at least: "e" is in every nickname)
  for _, nickname in ipairs(#needle >= 3 and NICKNAMES or {}) do
    -- ("purple" finds it too, and "purple science pack")
    if nickname[1]:find(needle, 1, true) or needle:find(nickname[1], 1, true) then
      if (" " .. terms .. " "):find(" " .. nickname[2] .. " ", 1, true) then
        return true
      end
    end
  end
  return false
end

-- (the stored designs as they are, not copies: only looked at; a copy of every design took most of the time the list took to build)
local function sorted_definitions(player)
  local all = library.peek_all()
  local view = storage.lb.design_view and player and storage.lb.design_view[player.index] or {}
  local needle = (view.text or ""):lower()
  local list = {}
  for id, definition in pairs(all) do
    if sharing.visible(definition, player) and design_answers(id, definition, needle) then
      list[#list + 1] = { id = id, definition = definition }
    end
  end
  local placed = {}
  if view.sort == "placed" then
    for _, instance in ipairs(instances.sorted()) do
      placed[instance.definition] = (placed[instance.definition] or 0) + 1
    end
  end
  table.sort(list, function(a, b)
    -- Designs in a group stay together, ungrouped ones last.
    local ga, gb = a.definition.group or "", b.definition.group or ""
    if ga ~= gb then
      if ga == "" or gb == "" then
        return gb == ""
      end
      return ga < gb
    end
    if view.sort == "placed" and (placed[a.id] or 0) ~= (placed[b.id] or 0) then
      return (placed[a.id] or 0) > (placed[b.id] or 0)
    elseif view.sort == "size" then
      local na, nb = 0, 0
      for _ in pairs(a.definition.elements) do na = na + 1 end
      for _ in pairs(b.definition.elements) do nb = nb + 1 end
      if na ~= nb then
        return na > nb
      end
    end
    return a.definition.name < b.definition.name
  end)
  return list
end

local function placed_count(definition_id)
  return #instances.of_definition(definition_id)
end

-- The design whose placement contains this one, so its parts are built there; nil when none does.
local function placed_inside(definition_id)
  local definitions = library.peek_all()
  for _, instance in ipairs(instances.sorted()) do
    if instance.definition ~= definition_id and sync.depends_on(definitions, instance.definition, definition_id) then
      return definitions[instance.definition]
    end
  end
  return nil
end

local function conflict_count(definition_id)
  local total = 0
  for _, instance in ipairs(instances.of_definition(definition_id)) do
    total = total + #instance.conflicts
  end
  return total
end

-- A search box as Factorio's own lists have it: a magnifier that opens the text field, which Ctrl+F opens too.
-- The field is shown from the start only when it holds text, so a filter that is on is never hidden.
local function search_box(parent, name, text, button_style)
  local field = parent.add({ type = "textfield", name = name, text = text or "", style = "search_popup_textfield",
    tooltip = { "lb.search-tip" } })
  field.visible = (text or "") ~= ""
  field.style.height = 24
  -- White on the dark title bar; the black icon shows on the orange of a pressed button, and while hovered.
  -- White on a dark title bar, black on the light buttons of a list.
  local light = button_style == nil or button_style == "tool_button"
  local button = parent.add({ type = "sprite-button", name = "lb-search-toggle", tooltip = { "lb.search-tip" },
    sprite = (field.visible or light) and "utility/search_icon" or "utility/search", hovered_sprite = "utility/search_icon",
    clicked_sprite = "utility/search_icon", style = button_style or "tool_button", tags = { field = name },
    toggled = field.visible })
  return field
end

-- Shows or hides the search field of a window, and the pressed look of its magnifier.
local function show_search(frame, name, visible)
  local field = shared.find_named(frame, name)[1]
  if field then
    field.visible = visible
    if visible then
      field.focus()
      field.select_all()
    end
  end
  for _, button in ipairs(shared.find_named(frame, "lb-search-toggle")) do
    if button.tags.field == name then
      button.toggled = visible
      -- A button of a list keeps its black icon; one in the title bar is white until pressed.
      local light = button.style.name == "tool_button"
      button.sprite = (visible or light) and "utility/search_icon" or "utility/search"
    end
  end
end

-- Opens the search field of a window and puts the cursor in it (Ctrl+F).
local function open_search(frame, name)
  show_search(frame, name, true)
end

-- Ends a search: the field is emptied and hidden, and what it filtered shows everything again.
local function cancel_search(player, frame, name)
  local field = shared.find_named(frame, name)[1]
  if not field then
    return
  end
  local had_text = field.text ~= ""
  field.text = ""
  show_search(frame, name, false)
  if had_text then
    shared.gui.meta_text_changed(player, field)
  end
end

-- The magnifier: opens the field, or ends the search while it is open.
local function toggle_search(player, frame, name)
  local field = shared.find_named(frame, name)[1]
  if field and field.visible then
    cancel_search(player, frame, name)
  else
    show_search(frame, name, true)
  end
end

-- Escape in a window whose search field is open ends the search instead of closing the window. True when it did.
local SEARCH_FIELDS = { ["lb-frame"] = "lb-design-search", ["lb-picker"] = "lb-picker-search" }
local function escape_search(player, frame)
  local name = SEARCH_FIELDS[frame.name]
  local field = name and shared.find_named(frame, name)[1]
  if not (field and field.visible) then
    return false
  end
  cancel_search(player, frame, name)
  storage.lb.switching = player.index
  player.opened = frame
  storage.lb.switching = nil
  return true
end

-- Title bar: the window's name, a drag handle, and the standard close button.
-- The page of the help (see runtime/docs.lua) about each window: its title bar has a "?" that opens it (see runtime/gui_help.lua).
local HELP_PAGES = {
  ["lb-frame"] = "living-blueprints", ["lb-panel"] = "placements", ["lb-merge"] = "placements", ["lb-merge-part"] = "placements",
  ["lb-params"] = "parameters", ["lb-pp"] = "parameters", ["lb-exchange-window"] = "library", ["lb-tree-window"] = "production",
  ["lb-folder-edit"] = "library", ["lb-repeat"] = "editor", ["lb-dashboard"] = "rates", ["lb-research"] = "editor",
  ["lb-supply-window"] = "testparts", ["lb-pipe-window"] = "testparts", ["lb-belt-end-window"] = "rates",
}
shared.HELP_PAGES = HELP_PAGES

-- The "?" that opens the help at a page.
function shared.help_button(parent, page)
  return parent.add({ type = "sprite-button", name = "lb-help-open", sprite = "lb-help-white", hovered_sprite = "lb-help-black",
    clicked_sprite = "lb-help-black", style = "frame_action_button", tooltip = { "lb.help-tip" }, tags = { page = page } })
end

local function title_bar(frame, caption, search_name, search_text)
  local header = frame.add({ type = "flow", direction = "horizontal" })
  header.style.vertical_align = "center"
  header.style.horizontal_spacing = 8
  local title = header.add({ type = "label", caption = caption, style = "frame_title" })
  title.drag_target = frame
  local filler = header.add({ type = "empty-widget", style = "draggable_space_header" })
  filler.style.horizontally_stretchable = true
  filler.style.height = 24
  filler.drag_target = frame
  if search_name then
    shared.search_box(header, search_name, search_text, "frame_action_button")
  end
  if HELP_PAGES[frame.name] then
    shared.help_button(header, HELP_PAGES[frame.name])
  end
  header.add({
    type = "sprite-button",
    name = "lb-close-window",
    sprite = "utility/close",
    -- (black on the light hovered button, as the game's own close buttons)
    hovered_sprite = "utility/close_black",
    clicked_sprite = "utility/close_black",
    style = "frame_action_button",
    tags = { window = frame.name },
  })
  return header
end

-- The padded inner frame a dialog's content sits in, as Factorio's own dialogs are built.
local function dialog_content(frame)
  local inner = frame.add({ type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical" })
  inner.style.horizontally_stretchable = true
  return inner
end

-- The button row at the foot of a dialog: back on the left, a draggable gap, the action on the right.
local function dialog_footer(frame, back, action, fixed)
  local row = frame.add({ type = "flow", style = "dialog_buttons_horizontal_flow", direction = "horizontal" })
  if not fixed then
    row.drag_target = frame
  end
  row.add({ type = "button", name = back.name, caption = back.caption, style = "back_button", tooltip = back.tooltip })
  local filler = row.add(fixed and { type = "empty-widget" } or { type = "empty-widget", style = "draggable_space" })
  filler.style.horizontally_stretchable = true
  filler.style.height = 32
  if not fixed then
    filler.drag_target = frame
  end
  action.type = "button"
  action.style = action.style or "confirm_button"
  row.add(action)
  return row
end

-- Rough size of a confirm dialog with its question wrapped at 440 pixels.
local CONFIRM_WIDTH = 470

-- Asks before an action that changes the world or throws work away.
-- The confirm button is named "lb-do-<action>" and carries the action's tags.
-- The questions a player can turn off, by their action: the setting of each (Settings > Mod settings > Per player), which "Don't ask again" in
-- the question sets too. Turned off, the action is done at once, as if confirmed (see shared.answer, set by gui_click.lua).
local OPTIONAL_QUESTIONS = { commit = "lb-ask-before-saving", discard = "lb-ask-before-discarding" }
shared.OPTIONAL_QUESTIONS = OPTIONAL_QUESTIONS

local function asks(player, action)
  local setting = OPTIONAL_QUESTIONS[action]
  local value = setting and player.mod_settings[setting]
  return not (value and value.value == false)
end

local function ask(player, text, action, tags, confirm_key, cancel_key, title_key, extra)
  if not asks(player, action) and shared.answer then
    return shared.answer(player, action, tags)
  end
  destroy(player, CONFIRM)
  local frame = player.gui.screen.add({ type = "frame", name = CONFIRM, direction = "vertical" })
  frame.auto_center = true
  -- The title names the action (Discard changes, Delete), so the dialog says what it is about.
  title_bar(frame, { title_key or confirm_key or "lb.confirm-title" })
  open_window(player, frame)
  -- A fixed size, so the position below is computed for the frame that is actually shown.
  frame.style.width = CONFIRM_WIDTH
  local inner = dialog_content(frame)
  local question = inner.add({ type = "label", caption = text })
  question.style.single_line = false
  question.style.maximal_width = 420
  if OPTIONAL_QUESTIONS[action] then
    inner.add({ type = "checkbox", name = "lb-confirm-dont-ask", caption = { "lb.dont-ask-again" }, state = false,
      tooltip = { "lb.dont-ask-again-tip" } })
  end
  -- Destructive actions get the red style, so the choice reads as a warning.
  local destructive = action == "discard" or action == "detach" or action == "delfolder" or action == "deleditor"
  dialog_footer(frame, { name = "lb-confirm-no", caption = { cancel_key or "lb.cancel" } }, {
    name = "lb-do-" .. action,
    caption = { confirm_key or "lb.confirm" },
    style = destructive and "red_confirm_button" or "confirm_button",
    tags = tags,
  })
  if extra then
    -- A third choice between the other two, e.g. "Discard and edit".
    local row = frame.children[#frame.children]
    row.add({ type = "button", name = extra.name, caption = { extra.caption }, style = extra.style or "red_confirm_button",
      tags = extra.tags, index = 3 })
  end
  -- In the middle of the screen at the size it has with all its content (auto_center alone centres it at the size it had when it was made,
  -- empty; the game's own dialogs centre again once filled, docs/gui-design.md rule 6).
  frame.force_auto_center()
end

-- The size of the two windows that pick a place in the folders (the folder picker, the design picker): the same window, so the same size.
shared.PICKER_WIDTH, shared.PICKER_LIST_HEIGHT = 440, 300

shared.instances = instances
shared.library = library
shared.commands = commands
shared.lab = lab
shared.map = map
shared.nesting = nesting
shared.sync = sync
shared.expand = expand
-- A parameter's value as text (a name stays a name, a number a number).
function shared.value_text(value)
  if value == nil then
    return "-"
  end
  return tostring(value)
end
shared.world = world
shared.rates = rates
shared.production = production
shared.dependencies = dependencies
shared.wire = wire
shared.exchange = exchange
shared.gui = gui
shared.counted = counted
shared.flash = flash
shared.planet_of = planet_of
shared.delete_blocker = delete_blocker
shared.name_taken = name_taken
shared.TOOLBAR_WIDTH = TOOLBAR_WIDTH
-- (the width of the editor panel at the left, see gui.build_banner)
shared.PANEL_WIDTH = 400
shared.PICKER = PICKER
shared.MERGE = MERGE
shared.TOGGLE = TOGGLE
shared.FRAME = FRAME
shared.BANNER = BANNER
shared.PANEL = PANEL
shared.CONFIRM = CONFIRM
shared.RETURN = RETURN
shared.ICON = ICON
shared.entity_caption = entity_caption
shared.say = say
-- (for the modules outside the windows: a message by its key, on the channel docs/ui/writing.md gives it; and a few words at the cursor)
gui.say = say
gui.notify = shared.notify
shared.open_window = open_window
shared.sharing = sharing
shared.shortcut_state = shortcut_state
shared.tool_button = tool_button
shared.destroy = destroy
shared.find_named = find_named
shared.plain = plain
shared.conflict_caption = conflict_caption
shared.decision_row = decision_row
shared.sorted_definitions = sorted_definitions
shared.placed_count = placed_count
shared.placed_inside = placed_inside
shared.conflict_count = conflict_count
-- The information mark of the game's windows: the longer explanation sits behind it, as a tooltip.
local function info_icon(parent, tooltip)
  -- A small blue "i", as the rich text image of the game's own information mark.
  return parent.add({ type = "label", caption = "[img=info]", tooltip = tooltip })
end
shared.info_icon = info_icon
shared.search_box = search_box
shared.open_search = open_search
shared.toggle_search = toggle_search
shared.escape_search = escape_search
shared.cancel_search = cancel_search
shared.title_bar = title_bar
shared.dialog_content = dialog_content
shared.dialog_footer = dialog_footer
shared.ask = ask

-- The name for a design made without one: "Design" and the first number nobody has used.
local function next_design_name()
  local number = 1
  while name_taken(words.name("blueprint", number)) do
    number = number + 1
  end
  return words.name("blueprint", number)
end

-- What unsaved changes are about, for a question: the reason lab.has_changes gives ("meta", "parts:iron-chest", ...) as words.
local function change_summary(why)
  local kind = type(why) == "string" and why:match("^(%a+)") or "parts"
  local known = { meta = true, links = true, params = true, snap = true, tests = true, tiles = true, trains = true, parts = true }
  return { "lb.changed-" .. (known[kind] and kind or "parts") }
end

-- The designs a player has been in since they came into the editor, like the history of a browser: each with the trail that led there. Back and
-- forward go along it; opening a design while somewhere in the middle drops what was ahead.
local MAX_HISTORY = 50
local function record_history(player, id)
  storage.lb.nav = storage.lb.nav or {}
  local nav = storage.lb.nav[player.index]
  if not nav then
    nav = { list = {}, pos = 0 }
    storage.lb.nav[player.index] = nav
  end
  if nav.moving then
    return
  end
  local trail = {}
  for _, waiting in ipairs(storage.lb.edit_stack and storage.lb.edit_stack[player.index] or {}) do
    trail[#trail + 1] = waiting
  end
  local here = nav.list[nav.pos]
  if here and here.id == id then
    here.trail = trail
    return
  end
  for number = #nav.list, nav.pos + 1, -1 do
    table.remove(nav.list, number)
  end
  nav.list[#nav.list + 1] = { id = id, trail = trail }
  if #nav.list > MAX_HISTORY then
    table.remove(nav.list, 1)
  end
  nav.pos = #nav.list
end

shared.change_summary = change_summary

-- How far back (-1) or forward (+1) in the history the nearest design that still exists is, or nil.
function shared.nav_target(player, direction)
  local nav = storage.lb.nav and storage.lb.nav[player.index]
  if not nav then
    return nil
  end
  local step = direction
  while nav.list[nav.pos + step] do
    if library.read(nav.list[nav.pos + step].id) then
      return step
    end
    step = step + direction
  end
  return nil
end

-- What follows an editing area that has been opened: its panel replaces the windows, or the reason it could not open is said.
local function opened(player, ok, err)
  if ok then
    -- (the main window that was open goes away while editing and comes back when the editing is over, where it was)
    if player.gui.screen[FRAME] then
      storage.lb.reopen_main = storage.lb.reopen_main or {}
      storage.lb.reopen_main[player.index] = true
    end
    local stage = perf.stages("after opening")
    destroy(player, FRAME)
    destroy(player, PANEL)
    record_history(player, lab.open_for(player))
    stage("history")
    gui.build_banner(player)
    stage("banner")
    -- (the others in the edit now see one more name)
    gui.refresh_editors(lab.open_for(player))
    stage("editors")
  else
    say(player, "msg-text", err)
  end
  return ok
end

-- A design of this many parts or more is opened a few steps at a time, with a bar (see lab.open_step), not all in one tick.
local ASYNC_PARTS = 1500
shared.ASYNC_PARTS = ASYNC_PARTS

-- Opens a design in the editing area and shows its panel. With `may_wait`, a very large design opens over a few seconds, the panel following
-- when it is open (gui.opened); the answer is then whether the opening was started.
local function open_for_editing(player, id, may_wait)
  -- (a renaming left open in an earlier edit does not go on in this one: the name field opens with its pencil only)
  if storage.lb.renaming_meta then
    storage.lb.renaming_meta[player.index] = nil
  end
  if may_wait then
    local definition = library.read(id)
    local parts = 0
    for _ in pairs(definition and definition.elements or {}) do
      parts = parts + 1
    end
    if parts >= ASYNC_PARTS then
      local started, err = lab.open_async(player, id)
      if not started then
        say(player, "msg-text", err)
      end
      return started
    end
  end
  local ok, err = lab.open(player, id)
  return opened(player, ok, err)
end

shared.opened = opened
shared.open_for_editing = open_for_editing
shared.next_design_name = next_design_name

-- What the lists of the main window and its tabs share (the designs, placements and production tabs, the rates panel): a list in its frame, its rows,
-- names cut to fit, muted text, the search of the window.
-- The sprite that stands for a design: its first chosen icon, else the plain blueprint.
local function design_sprite(definition)
  local icon = definition and library.icons_of(definition.id, definition)[1]
  if icon then
    return (icon.type == "virtual" and "virtual-signal" or icon.type) .. "/" .. icon.name
  end
  return ICON
end

-- A list under a toolbar strip, as the game's own lists are built (Wube's wave defense: a deep frame, a subheader_frame, a scroll_pane_under_subheader,
-- and rows that are raised light boxes on the dark): no text stands on the dark itself, only on the subheader and on the rows. `on_window`: the list
-- stands right in a window (its frame drawn for the window's grey), else in the light content of a tab or a frame.
-- The height of the lists of the main window: most of the height of the screen, so a large library needs little scrolling. All tabs have a list of
-- the same height, so the window does not change size when the tab does.
local function list_height(content)
  local player = game.get_player(content.player_index)
  local height = player and math.floor(player.display_resolution.height / (player.display_scale or 1)) or 1080
  return math.max(360, math.floor(height * 0.78) - 170)
end

local function list_frame(content, toolbar_builder, on_window)
  local deep = content.add({ type = "frame", style = on_window and "inside_deep_frame" or "deep_frame_in_shallow_frame", direction = "vertical" })
  deep.style.horizontally_stretchable = true
  if toolbar_builder then
    local bar = deep.add({ type = "frame", style = "subheader_frame" })
    bar.style.horizontally_stretchable = true
    toolbar_builder(bar)
  end
  local scroll = deep.add({ type = "scroll-pane", style = "scroll_pane_under_subheader", horizontal_scroll_policy = "never",
    vertical_scroll_policy = "auto" })
  local room = list_height(content)
  scroll.style.minimal_height = room
  scroll.style.maximal_height = room
  scroll.style.minimal_width = 0
  scroll.style.horizontally_stretchable = true
  deep.style.minimal_width = 0
  return scroll
end

-- The same on light: a table, or text, under its toolbar strip (as the game's own windows have a subheader over light content, Wube's team
-- production one: an inside_shallow_frame, a subheader_frame, and the content under it). In the light content of a tab: its frame is drawn for light.
local function light_frame(content, toolbar_builder)
  local frame = content.add({ type = "frame", style = "shallow_frame_in_shallow_frame", direction = "vertical" })
  frame.style.horizontally_stretchable = true
  if toolbar_builder then
    local bar = frame.add({ type = "frame", style = "subheader_frame" })
    bar.style.horizontally_stretchable = true
    toolbar_builder(bar)
  end
  local scroll = frame.add({ type = "scroll-pane", style = "scroll_pane_under_subheader", horizontal_scroll_policy = "never",
    vertical_scroll_policy = "auto" })
  local room = list_height(content)
  scroll.style.minimal_height = room
  scroll.style.maximal_height = room
  scroll.style.horizontally_stretchable = true
  scroll.style.padding = 8
  return scroll
end

-- One row of a list: a raised light box (the game's shallow_frame, as the rows of its own lists) holding what the item is and what can be done with it.
local function list_row(scroll)
  local card = scroll.add({ type = "frame", style = "shallow_frame", direction = "vertical", tags = { lb_row = true } })
  card.style.horizontally_stretchable = true
  card.style.padding = 4
  card.style.left_padding = 8
  card.style.right_padding = 8
  card.style.bottom_margin = 2
  return card
end

-- A note in a list (that it is empty, say): a raised light box as the rows, with the text on it.
local function list_note(scroll, caption)
  local box = scroll.add({ type = "frame", style = "shallow_frame", direction = "vertical" })
  box.style.horizontally_stretchable = true
  box.style.padding = 8
  local label = box.add({ type = "label", caption = caption })
  label.style.font_color = shared.TONE.muted
  label.style.single_line = false
  label.style.maximal_width = 560
  return box, label
end

-- A name shortened to fit a row, so long names never push the row's buttons out of the window.
local function short(name, limit)
  limit = limit or 26
  if type(name) ~= "string" then
    return name
  end
  -- (an icon in the name, [item=...], is kept whole: cut in two it showed as its text)
  return richname.shorten(name, limit)
end

local function muted(label)
  label.style.font_color = shared.TONE.muted
  return label
end

-- The search of the main window, as typed (lower case), or nil: it filters the open tab (designs by name, placements by the name of their design,
-- the production by item and design).
local function search_of(player)
  local view = storage.lb.design_view and storage.lb.design_view[player.index]
  local text = view and view.text or ""
  if text == "" then
    return nil
  end
  return text:lower()
end

-- Whether a name answers the search (an item's name as the game keeps it, "iron-gear-wheel", answers "gear wheel" too).
local function answers(search, name)
  if not search then
    return true
  end
  name = tostring(name or ""):lower()
  return name:find(search, 1, true) ~= nil or name:gsub("%-", " "):find(search, 1, true) ~= nil
end

-- Seconds each rate unit button stands for, shared by the production tab and the rates panel.
local RATE_UNITS = { second = 1, minute = 60, hour = 3600 }

shared.design_sprite = design_sprite
shared.list_frame = list_frame
shared.list_row = list_row
shared.list_note = list_note
shared.light_frame = light_frame
shared.short = short
shared.muted = muted
shared.search_of = search_of
shared.answers = answers
shared.RATE_UNITS = RATE_UNITS


-- A window that browses the folders of designs (the folder window, the design picker of a parameter): the frame, a trail of the folders down to
-- `path` (an up button, then one button a step, the last one where it is), and an empty list of a fixed height. `names`: { window, up, crumb (a
-- prefix: the step's index follows) }. Gives the frame, its content and the list to fill.
function shared.folder_window(player, names, title, path)
  local frame = player.gui.screen.add({ type = "frame", name = names.window, direction = "vertical" })
  frame.auto_center = true
  title_bar(frame, title)
  open_window(player, frame)
  local inner = dialog_content(frame)
  -- Always the same size, whatever the folder shows.
  frame.style.width = shared.PICKER_WIDTH
  local steps = folders.split(path)
  local trail = inner.add({ type = "flow", direction = "horizontal" })
  trail.style.vertical_align = "center"
  trail.style.horizontal_spacing = 4
  trail.style.minimal_height = 32
  trail.style.bottom_margin = 8
  local up = trail.add({ type = "sprite-button", name = names.up, sprite = "utility/left_arrow", style = "tool_button",
    tooltip = { "lb.folder-up" }, tags = { path = folders.join(steps, #steps - 1) } })
  up.enabled = #steps > 0
  for index = 0, #steps do
    if index > 0 then
      muted(trail.add({ type = "label", caption = "›" }))
    end
    local crumb = trail.add({ type = "button", name = names.crumb .. index, caption = index == 0 and { "lb.folder-root" } or steps[index],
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
  return frame, inner, scroll
end

-- A row of such a list for a folder inside: a book icon and a button that goes into it (named `name`, its caption `caption`).
function shared.folder_row(scroll, name, caption, path)
  local row = scroll.add({ type = "flow", direction = "horizontal" })
  row.style.vertical_align = "center"
  row.style.horizontal_spacing = 8
  row.style.left_margin = 8
  local book = row.add({ type = "sprite", sprite = "item/blueprint-book" })
  book.style.size = 24
  book.style.stretch_image_to_widget_size = true
  local open = row.add({ type = "button", name = name, caption = caption, tags = { path = path }, style = "list_box_item" })
  open.style.horizontally_stretchable = true
  return row
end


-- The folder dialog's icons, as { type, name } in slot order.
function shared.folder_icons(frame)
  local icons = {}
  for slot = 1, 4 do
    local button = find_named(frame, "lb-fe-icon-" .. slot)[1]
    local value = button and button.elem_value
    if value then
      icons[#icons + 1] = { type = value.type or "item", name = value.name }
    end
  end
  return icons
end

return shared
