local shared = require("runtime.gui.shared")
local perf = require("runtime.base.perf")
local words = require("runtime.base.words")
local instances, library, commands, lab, map, sync = shared.instances, shared.library, shared.commands, shared.lab, shared.map, shared.sync
local conflicts = shared.conflicts
local gui, MERGE, FRAME, BANNER = shared.gui, shared.MERGE, shared.FRAME, shared.BANNER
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
    -- Nothing to go back to: the main window that was open when the editing began is open again.
    local reopen = storage.lb.reopen_main
    if reopen and reopen[player.index] then
      reopen[player.index] = nil
      if not lab.open_for(player) and not player.gui.screen["lb-frame"] then
        gui.build(player)
      end
    end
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
  local stage = perf.stages("after saving")
  -- (only the placements of the design and of those it is part of: every placement drawn again, at each save, held the game up a moment, more
  -- the more placements there were)
  map.refresh(summary.ids)
  stage("map")
  say(player, "msg-saved")
  -- The main window is not opened by a save: it opens only from its own button. Open windows
  -- for every player are refreshed, since the saved design changes their counts.
  destroy(player, BANNER)
  -- The others who were editing it stay in it (their working copy is the saved design now); their panels show the saved state. Where it could
  -- not be built again for them, they are out of the edit.
  gui.rebuild_banners(summary.stayed)
  gui.edit_ended_for(summary.dropped, player.name)
  stage("banners")
  gui.refresh_open()
  stage("windows")
  return true, summary
end

-- Tells players whose edit another player's save ended, and takes them back to the design that was waiting for it.
function gui.edit_ended_for(indices, saver_name)
  for _, index in ipairs(indices or {}) do
    local other = game.get_player(index)
    if other and other.valid then
      destroy(other, BANNER)
      destroy(other, shared.CONFIRM)
      say(other, "msg-edit-saved-by", saver_name)
      resume_parent(other)
    end
  end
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
  -- (not while others are in the edit: what they build in the meantime would be lost when the area is emptied)
  if surface and not lab.others_present(player) and surface.count_entities_filtered({ area = { { area.left_top.x, area.left_top.y }, { area.right_bottom.x, area.right_bottom.y } },
      type = "resource", invert = true }) >= ASYNC_PARTS then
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

-- Goes straight to a design that waits in the player's trail (the breadcrumb at the top of the panel): the edit here has been saved or thrown
-- away before this. Everything above it in the trail is dropped.
local function go_to_crumb(player, depth)
  local stack = edit_stack(player)
  local target = stack[depth]
  if not (target and library.read(target)) then
    return false
  end
  for number = #stack, depth, -1 do
    table.remove(stack, number)
  end
  destroy(player, BANNER)
  open_for_editing(player, target)
  return true
end

-- Leaves every design of the trail: nothing is opened again.
local function leave_all(player)
  if storage.lb.edit_stack then
    storage.lb.edit_stack[player.index] = nil
  end
  if storage.lb.nav then
    storage.lb.nav[player.index] = nil
  end
  destroy(player, BANNER)
  -- (the main window that was open when the editing began is open again)
  local reopen = storage.lb.reopen_main
  if reopen and reopen[player.index] then
    reopen[player.index] = nil
    if not lab.open_for(player) and not player.gui.screen["lb-frame"] then
      gui.build(player)
    end
  end
end

-- Goes back (-1) or forward (+1) along the designs the player has been in: the edit here has been ended before this. Returns whether it opened.
local function navigate_history(player, delta)
  local nav = storage.lb.nav and storage.lb.nav[player.index]
  local entry = nav and nav.list[nav.pos + delta]
  if not (entry and library.read(entry.id)) then
    return false
  end
  nav.moving = true
  storage.lb.edit_stack = storage.lb.edit_stack or {}
  local previous_trail = storage.lb.edit_stack[player.index]
  local trail = {}
  for _, id in ipairs(entry.trail or {}) do
    trail[#trail + 1] = id
  end
  storage.lb.edit_stack[player.index] = trail
  destroy(player, BANNER)
  nav.pos = nav.pos + delta
  local opened = open_for_editing(player, entry.id)
  if not opened then
    -- (not opened: the position and the trail stay as they were)
    nav.pos = nav.pos - delta
    storage.lb.edit_stack[player.index] = previous_trail
  end
  nav.moving = false
  return opened
end

-- Opens a design that has nothing to do with the one that was open (it is not inside it): no trail leads there.
local function switch_to(player, definition_id)
  storage.lb.edit_stack = storage.lb.edit_stack or {}
  storage.lb.edit_stack[player.index] = nil
  destroy(player, BANNER)
  return open_for_editing(player, definition_id, true)
end

-- ---------------------------------------------------------------------------------------------------------------------
-- Following another player through the designs

local function followers()
  storage.lb.following = storage.lb.following or {}
  return storage.lb.following
end

local function stop_following(index, message_key, ...)
  followers()[index] = nil
  local player = game.get_player(index)
  if player and player.valid then
    if message_key then
      say(player, message_key, ...)
    end
    if player.gui.screen[BANNER] then
      gui.build_banner(player)
    end
  end
end

local function start_following(player, leader_index)
  local leader = game.get_player(leader_index)
  if not (leader and leader.valid and leader.connected) or leader_index == player.index then
    return
  end
  followers()[player.index] = { leader = leader_index, put = lab.open_for(player) or false }
  say(player, "msg-follow-started", leader.name)
  if player.gui.screen[BANNER] then
    gui.build_banner(player)
  end
end

-- The player goes where the leader is (their own edit has ended before this): the leader's trail becomes theirs.
local function complete_follow(player, state, leader)
  state.asked = nil
  local target = lab.open_for(leader)
  if not target then
    -- The leader has closed the editor: so does the one who follows.
    leave_all(player)
    return stop_following(player.index, "msg-follow-left", leader.name)
  end
  storage.lb.edit_stack = storage.lb.edit_stack or {}
  local previous = storage.lb.edit_stack[player.index]
  local trail = {}
  for _, id in ipairs(storage.lb.edit_stack[leader.index] or {}) do
    trail[#trail + 1] = id
  end
  storage.lb.edit_stack[player.index] = trail
  destroy(player, BANNER)
  if open_for_editing(player, target) then
    state.put = target
  else
    -- (not opened: the player's own trail stays theirs)
    storage.lb.edit_stack[player.index] = previous
    stop_following(player.index)
  end
end

local function follow_to(player, state, leader)
  local mine = lab.open_for(player)
  if mine then
    if not lab.others_present(player) and lab.has_changes(player) then
      -- Their own changes that nobody else keeps: asked, as for any way out of the edit.
      if not state.asked then
        state.asked = true
        local _, why = lab.has_changes(player)
        local target_design = lab.open_for(leader) and library.read(lab.open_for(leader))
        ask(player, { "lb.follow-question", leader.name, target_design and target_design.name or { "lb.this-design" }, shared.change_summary(why) },
          "followsave", {}, "lb.save-and-follow", "lb.stay-here", "lb.follow-title",
          { name = "lb-do-follow", caption = "lb.discard-and-follow", style = "red_confirm_button", tags = {} })
      end
      return
    end
    lab.discard(player)
    gui.refresh_editors(mine)
  end
  complete_follow(player, state, leader)
end

-- Called often: whoever follows a player is where that player is.
function gui.follow_step()
  for index, state in pairs(followers()) do
    local player = game.get_player(index)
    local leader = game.get_player(state.leader)
    if not (player and player.valid and player.connected) then
      followers()[index] = nil
    elseif not (leader and leader.valid and leader.connected) then
      stop_following(index, "msg-follow-gone")
    elseif state.asked then
      -- (the question was put away without an answer: they stay where they are. It may have been taken the place of by the question of a save
      -- that follows, which is waited for as well.)
      local question = player.gui.screen[shared.CONFIRM]
      if not (question and (find_named(question, "lb-do-follow")[1] or find_named(question, "lb-do-followsave")[1]
          or find_named(question, "lb-do-commitforce")[1])) then
        stop_following(index, "msg-follow-stopped")
      end
    elseif (lab.open_for(player) or false) ~= state.put then
      -- (the player went somewhere by themselves)
      stop_following(index, "msg-follow-stopped")
    elseif (lab.open_for(leader) or false) ~= state.put and not lab.is_opening(leader) then
      -- (not while the leader is still opening a large design: they are not anywhere yet)
      follow_to(player, state, leader)
    end
  end
end

shared.start_following = start_following
shared.stop_following = stop_following
shared.complete_follow = complete_follow
shared.followers = followers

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
  grid.style.horizontal_spacing = 12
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
      -- (a part the blueprint put another one in place of is one row, named as both: "Inserter -> Fast inserter")
      grid.add({ type = "label", caption = shared.conflict_caption(item) })
      grid.add({ type = "label", caption = describe_side(states.base, "lb.merge-none") })
      local design_label = grid.add({ type = "label", name = "lb-merge-design-" .. element_id, caption = describe_side(states.design, "lb.merge-removed") })
      -- Where the design's part is blocked, what stands there is the blocking building.
      local mine_text = describe_side(states.mine, "lb.merge-gone")
      if not states.mine and blocked and item.blocker then
        mine_text = { "", entity_caption(item.blocker) }
      end
      -- What the player did to it, in words: a part only turned by hand says so.
      if states.mine and words.CHANGE[item.change] then
        mine_text = { "lb.merge-mine-changed", mine_text, { words.CHANGE[item.change] } }
      end
      local mine_label = grid.add({ type = "label", name = "lb-merge-mine-" .. element_id, caption = mine_text })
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

-- Shows the choices of the open merge window as they are now: which side of each part is marked, and where each switch stands. Updating the window
-- in place keeps where it was scrolled to and where the player moved it; building it again at every switch flip put it back at the top and in the
-- middle, and redrew every row of a long list.
function gui.update_merge(player)
  local frame = player.gui.screen[MERGE]
  local session = storage.lb.merge and storage.lb.merge[player.index]
  if not (frame and frame.valid and session) then
    return false
  end
  local found = 0
  local function walk(element)
    for _, child in ipairs(element.children) do
      local name = child.name or ""
      local id = name:match("^lb%-merge%-design%-(.+)$")
      if id then
        child.style.font_color = session.choices[id] == "master" and shared.TONE.ok or { 1, 1, 1 }
        found = found + 1
      end
      id = name:match("^lb%-merge%-mine%-(.+)$")
      if id then
        child.style.font_color = session.choices[id] ~= "master" and shared.TONE.ok or { 1, 1, 1 }
      end
      id = name:match("^lb%-merge%-pick%-(.+)$")
      if id and child.type == "switch" then
        child.switch_state = session.choices[id] == "master" and "left" or "right"
      end
      walk(child)
    end
  end
  walk(frame)
  return found > 0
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
  -- (the design expanded once for all of them; the map is drawn again once, by the caller)
  local batch = {}
  for _, item in ipairs(items) do
    if item.element_id then
      total = total + 1
      local result = conflicts.resolve_element(instance_id, item.element_id, choice, batch)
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
    -- (taken back with the game's own undo, Ctrl+Z: no bar of its own)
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
shared.go_to_crumb = go_to_crumb
shared.leave_all = leave_all
shared.navigate_history = navigate_history
shared.switch_to = switch_to
shared.resolve_all = resolve_all
shared.say_resolved = say_resolved
shared.stop_tracking = stop_tracking
