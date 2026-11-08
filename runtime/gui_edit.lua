local shared = require("runtime.gui_shared")
local instances, library, commands, lab, map, sync = shared.instances, shared.library, shared.commands, shared.lab, shared.map, shared.sync
local gui, flash, MERGE, FRAME, BANNER = shared.gui, shared.flash, shared.MERGE, shared.FRAME, shared.BANNER
local entity_caption, say, open_window, destroy, find_named, title_bar = shared.entity_caption, shared.say, shared.open_window, shared.destroy, shared.find_named, shared.title_bar
local dialog_content, dialog_footer, ask = shared.dialog_content, shared.dialog_footer, shared.ask
local open_for_editing = shared.open_for_editing

local function text_in(frame, name)
  local found = frame and find_named(frame, name)[1]
  return found and found.text or ""
end

-- The designs whose editing waits while a sub-design is edited; the last one is the one to return to.
local function edit_stack(player)
  storage.lb.edit_stack = storage.lb.edit_stack or {}
  storage.lb.edit_stack[player.index] = storage.lb.edit_stack[player.index] or {}
  return storage.lb.edit_stack[player.index]
end

-- After an edit ended, saved or not: back to the design that was waiting for it, if there is one.
local function resume_parent(player)
  local stack = edit_stack(player)
  local parent_id = table.remove(stack)
  if not parent_id then
    return
  end
  if library.read(parent_id) then
    open_for_editing(player, parent_id)
  else
    resume_parent(player)
  end
end

-- Saves the design being edited the way the Save button does. Returns true when it was saved.
local function after_commit(player, summary, err)
  if not summary then
    say(player, "msg-text", err)
    return false
  end
  if summary.overlaps then
    -- Designs that contain this one would get parts on top of each other: asked before it is done.
    local names = {}
    for _, hit in ipairs(summary.overlaps) do
      names[#names + 1] = hit.name .. " (" .. hit.count .. ")"
    end
    ask(player, { "lb.overlap-question", table.concat(names, ", ") }, "commitforce", {},
      "lb.save-anyway", "lb.keep-editing", "lb.overlap-title")
    return false
  end
  if summary.problems then
    -- The engine's own text (paths, internal ids) is not shown to players.
    say(player, "msg-save-refused")
    return false
  end
  map.refresh()
  say(player, "msg-saved")
  -- The main window is not opened by a save: it opens only from its own button. Open windows
  -- for every player are refreshed, since the saved design changes their counts.
  destroy(player, BANNER)
  -- Players who were editing it together with this one are out of it too (what they had built is in the saved design).
  for _, index in ipairs(summary.also_closed or {}) do
    local other = game.get_player(index)
    if other and other.valid then
      destroy(other, BANNER)
      destroy(other, shared.CONFIRM)
      say(other, "msg-edit-saved-by", player.name)
      resume_parent(other)
    end
  end
  gui.refresh_open()
  return true
end

local function commit_edit(player, force_overlaps)
  local summary, err = lab.commit(player, force_overlaps)
  return after_commit(player, summary, err)
end

-- A very large design is saved over a few seconds, with a bar (see lab.commit_step); the rest follows in gui.committed. Returns true when the design
-- was saved at once, false when it was not, and "waiting" when the save has been started.
local ASYNC_PARTS = 2500
local function commit_edit_waiting(player, force_overlaps)
  local surface, area = lab.editing_area(player)
  if surface and surface.count_entities_filtered({ area = { { area.left_top.x, area.left_top.y }, { area.right_bottom.x, area.right_bottom.y } } }) >= ASYNC_PARTS then
    local started, err = lab.commit_async(player, force_overlaps)
    if not started then
      say(player, "msg-text", err)
      return false
    end
    return "waiting"
  end
  return commit_edit(player, force_overlaps)
end

-- Edits a sub-design from inside its parent: the parent's edit ends (saved or discarded before this) and is
-- picked up again when the sub-design's edit ends.
local function edit_child(player, parent_id, child_id)
  local stack = edit_stack(player)
  stack[#stack + 1] = parent_id
  destroy(player, BANNER)
  if not open_for_editing(player, child_id) then
    table.remove(stack)
    open_for_editing(player, parent_id)
  end
end

-- One side of a conflict as a short text: the part, its recipe, and where it stands.
local function describe_side(state, missing_key)
  if not state then
    return { missing_key }
  end
  local detail = state.settings and state.settings.recipe
  local text = { "", entity_caption(state.name) }
  if detail then
    text[#text + 1] = " (" .. tostring(detail) .. ")"
  end
  return text
end

-- A dialog to go through a placement's conflicts side by side, as a version control tool would: what was
-- built before, what the design says now, what is in the world, and the result chosen for each part.
function gui.build_merge(player, instance_id)
  local instance = instances.get(instance_id)
  local definition = instance and library.read(instance.definition)
  if not (instance and definition) then
    return
  end
  destroy(player, MERGE)
  storage.lb.merge = storage.lb.merge or {}
  local session = storage.lb.merge[player.index]
  if not (session and session.instance == instance_id) then
    session = { instance = instance_id, choices = {} }
    storage.lb.merge[player.index] = session
  end
  local frame = player.gui.screen.add({ type = "frame", name = MERGE, direction = "vertical" })
  frame.auto_center = true
  title_bar(frame, { "lb.merge-title", definition.name, instance.anchor.x, instance.anchor.y })
  open_window(player, frame)
  local inner = dialog_content(frame)
  local bulk = inner.add({ type = "flow", direction = "horizontal" })
  bulk.style.vertical_align = "center"
  bulk.style.bottom_margin = 8
  bulk.add({ type = "label", caption = { "lb.merge-take-all" } })
  shared.filler(bulk)
  bulk.add({ type = "button", name = "lb-merge-all-master", caption = { "lb.merge-all-design" }, tags = { choice = "master" } })
  bulk.add({ type = "button", name = "lb-merge-all-local", caption = { "lb.merge-all-mine" }, tags = { choice = "local" } })
  local scroll = inner.add({ type = "scroll-pane", horizontal_scroll_policy = "never" })
  scroll.style.maximal_height = 380
  local grid = scroll.add({ type = "table", column_count = 5 })
  grid.style.horizontal_spacing = 16
  grid.style.vertical_spacing = 8
  for _, heading in ipairs({ "lb.merge-col-part", "lb.merge-col-base", "lb.merge-col-design", "lb.merge-col-mine",
      "lb.merge-col-result" }) do
    grid.add({ type = "label", caption = { heading }, style = "caption_label" })
  end
  for _, item in ipairs(instance.conflicts) do
    local element_id = item.element_id
    local states = item.states or {}
    if element_id then
      local blocked = item.code == "blocked"
      local choice = session.choices[element_id] or (blocked and "local" or "master")
      session.choices[element_id] = choice
      local anchor_state = states.design or states.mine or states.base
      grid.add({ type = "label", caption = anchor_state and entity_caption(anchor_state.name) or element_id })
      grid.add({ type = "label", caption = describe_side(states.base, "lb.merge-none") })
      local design_label = grid.add({ type = "label", caption = describe_side(states.design, "lb.merge-removed") })
      -- Where the design's part is blocked, what stands there is the blocking building.
      local mine_text = describe_side(states.mine, "lb.merge-gone")
      if not states.mine and blocked and item.blocker then
        mine_text = { "", entity_caption(item.blocker) }
      end
      local mine_label = grid.add({ type = "label", caption = mine_text })
      if choice == "master" then
        design_label.style.font_color = shared.TONE.ok
      else
        mine_label.style.font_color = shared.TONE.ok
      end
      -- The merged result: a switch between the design's version and the one standing in the world.
      local result = grid.add({ type = "switch", name = "lb-merge-pick-" .. element_id, switch_state = choice == "master" and "left" or "right",
        left_label_caption = { "lb.merge-pick-design" }, right_label_caption = { "lb.merge-pick-mine" },
        allow_none_state = false, tags = { element = element_id } })
      if blocked then
        result.tooltip = { "lb.use-design-blocked-tip" }
      end
    end
  end
  dialog_footer(frame, { name = "lb-merge-cancel", caption = { "lb.cancel" } },
    { name = "lb-merge-apply", caption = { "lb.merge-apply" }, tags = { instance = instance_id } })
end

-- Applies one choice to every conflict of a placement. Returns how many were resolved.
local function resolve_all(player, instance_id, choice)
  local instance = instances.get(instance_id)
  local done, total, failure = 0, 0, nil
  if not instance then
    return 0, 0
  end
  local items = {}
  for _, item in ipairs(instance.conflicts) do
    items[#items + 1] = item
  end
  for _, item in ipairs(items) do
    if item.element_id then
      total = total + 1
      local result = commands.resolve_element(instance_id, item.element_id, choice)
      if result.ok then
        done = done + 1
      else
        failure = failure or { "lb." .. (result.key or "msg-could-not-build"), result.blocker or result.detail or "" }
      end
    end
  end
  return done, total, failure
end

-- What a bulk resolve tells the player: how many were resolved, and why the rest were not.
local function say_resolved(player, done, total, failure)
  if total > done then
    say(player, "msg-resolved-some", done, total, failure or "")
  else
    say(player, "msg-resolved-many", done)
  end
end

-- Stops tracking a placement; the buildings stay where they are.
local function stop_tracking(player, instance_id)
  local instance = instances.get(instance_id)
  if instance then
    sync.cancel_waiting(instance)
    local copy = shared.deep_copy(instance)
    instances.remove(instance_id)
    map.refresh()
    shared.offer_undo(player, { "lb.undo-stopped" }, "instance", copy)
  end
  gui.refresh_panel(player)
  -- A decision never opens a window: the main window is rebuilt only if it is already open.
  if player.gui.screen[FRAME] then
    gui.build(player)
  end
end

shared.text_in = text_in
shared.resume_parent = resume_parent
shared.commit_edit = commit_edit
shared.commit_edit_waiting = commit_edit_waiting
shared.after_commit = after_commit
shared.edit_child = edit_child
shared.resolve_all = resolve_all
shared.say_resolved = say_resolved
shared.stop_tracking = stop_tracking
