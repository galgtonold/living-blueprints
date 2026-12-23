-- The earlier versions of the blueprint being edited (see runtime/library/versions.lua), opened from the editing panel: newest first, each with
-- when it was saved, by whom, how many parts it has and what the save after it changed, and a button that brings it back (after a question).
local shared = require("runtime.gui.shared")
local gui, library, lab = shared.gui, shared.library, shared.lab
local title_bar, open_window, dialog_content, destroy = shared.title_bar, shared.open_window, shared.dialog_content, shared.destroy

local WINDOW = "lb-versions"
shared.VERSIONS = WINDOW

-- How long ago a tick was, in words.
local function ago(tick)
  local minutes = math.floor((game.tick - tick) / 3600)
  if minutes < 1 then
    return { "lb.versions-just-now" }
  elseif minutes < 60 then
    return { "lb.versions-minutes-ago", tostring(minutes) }
  elseif minutes < 48 * 60 then
    return { "lb.versions-hours-ago", tostring(math.floor(minutes / 60)) }
  end
  return { "lb.versions-days-ago", tostring(math.floor(minutes / 1440)) }
end

local function who(index)
  local player = index and game.get_player(index)
  return player and player.name or "-"
end

function gui.open_versions(player)
  local definition_id = lab.open_for(player)
  local design = definition_id and library.peek(definition_id)
  if not design then
    return
  end
  local old = player.gui.screen[WINDOW]
  local location = old and old.location
  destroy(player, WINDOW)
  local frame = player.gui.screen.add({ type = "frame", name = WINDOW, direction = "vertical", tags = { definition = definition_id } })
  title_bar(frame, { "lb.versions-title", design.name or "?" })
  open_window(player, frame)
  local inner = dialog_content(frame)
  local list = library.versions_of(definition_id)
  local intro = inner.add({ type = "label", caption = #list > 0 and { "lb.versions-intro" } or { "lb.versions-none" } })
  intro.style.single_line = false
  intro.style.maximal_width = 400
  if #list > 0 then
    local holder = inner.add({ type = "frame", style = "deep_frame_in_shallow_frame", direction = "vertical" })
    holder.style.top_margin = 8
    local scroll = holder.add({ type = "scroll-pane", name = "lb-versions-list", horizontal_scroll_policy = "never" })
    scroll.style.maximal_height = 400
    scroll.style.width = 400
    for number, entry in ipairs(list) do
      local row = scroll.add({ type = "frame", style = "subheader_frame", direction = "horizontal" })
      row.style.horizontally_stretchable = true
      row.style.height = 36
      local texts = row.add({ type = "flow", direction = "vertical" })
      texts.style.vertical_spacing = 0
      texts.style.left_padding = 6
      local when = texts.add({ type = "label", caption = { number == 1 and "lb.versions-before-last" or "lb.versions-until", ago(entry.tick) },
        style = "caption_label" })
      when.tooltip = { "lb.versions-row-tip", tostring(entry.added or 0), tostring(entry.removed or 0), tostring(entry.changed or 0) }
      local detail = texts.add({ type = "label", caption = { "lb.versions-detail", tostring(entry.parts or 0), who(entry.by) } })
      detail.style.font_color = shared.TONE.muted
      local push = row.add({ type = "empty-widget" })
      push.style.horizontally_stretchable = true
      row.add({ type = "button", name = "lb-versions-restore-" .. entry.index, caption = { "lb.versions-restore" },
        tooltip = { "lb.versions-restore-tip" }, tags = { index = entry.index, definition = definition_id } })
    end
  end
  local footer = frame.add({ type = "flow", style = "dialog_buttons_horizontal_flow", direction = "horizontal" })
  footer.drag_target = frame
  footer.add({ type = "button", name = "lb-versions-close", caption = { "lb.close" }, style = "back_button" })
  local filler = footer.add({ type = "empty-widget", style = "draggable_space" })
  filler.style.horizontally_stretchable = true
  filler.style.height = 32
  filler.drag_target = frame
  if location then
    frame.location = location
  else
    frame.force_auto_center()
  end
end

-- A version's Restore button: asked first, as it replaces the blueprint and throws away what the edit has not saved.
function gui.versions_restore_asked(player, tags)
  if lab.open_for(player) ~= tags.definition then
    return
  end
  local list = library.versions_of(tags.definition)
  local entry
  for _, item in ipairs(list) do
    if item.index == tags.index then
      entry = item
    end
  end
  if not entry then
    return shared.print(player, { "lb.versions-gone" }, "warn")
  end
  shared.ask(player, { "lb.versions-restore-question", ago(entry.tick) }, "restoreversion", { definition = tags.definition, index = tags.index },
    "lb.versions-restore", "lb.cancel", "lb.versions-restore-title")
end

function gui.versions_restore(player, tags)
  if lab.open_for(player) ~= tags.definition then
    return
  end
  local ok, reason = lab.restore_version(player, tags.index)
  destroy(player, WINDOW)
  if not ok then
    return shared.print(player, reason, "warn")
  end
  if lab.open_for(player) then
    gui.build_banner(player)
  end
  shared.notify(player, { "lb.versions-restored" })
end
