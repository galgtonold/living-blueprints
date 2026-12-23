local shared = require("runtime.gui.shared")
local instances, library, commands, lab, map = shared.instances, shared.library, shared.commands, shared.lab, shared.map
local sync, wire, exchange, gui, counted = shared.sync, shared.wire, shared.exchange, shared.gui, shared.counted
local sharing = require("runtime.library.sharing")
local delete_blocker, name_taken, MERGE, TOGGLE, FRAME = shared.delete_blocker, shared.name_taken, shared.MERGE, shared.TOGGLE, shared.FRAME
local BANNER, CONFIRM = shared.BANNER, shared.CONFIRM
local entity_caption, say, destroy, find_named, plain, ask = shared.entity_caption, shared.say, shared.destroy, shared.find_named, shared.plain, shared.ask
local FOLDER_EDIT, production = shared.FOLDER_EDIT, shared.production
local EXCHANGE, REPEAT, ghost_in_hand, look_at, text_in = shared.EXCHANGE, shared.REPEAT, shared.ghost_in_hand, shared.look_at, shared.text_in
local resume_parent, commit_edit, commit_edit_waiting, edit_child, resolve_all, say_resolved, stop_tracking = shared.resume_parent, shared.commit_edit, shared.commit_edit_waiting, shared.edit_child, shared.resolve_all, shared.say_resolved, shared.stop_tracking
local go_to_crumb, leave_all, navigate_history, switch_to = shared.go_to_crumb, shared.leave_all, shared.navigate_history, shared.switch_to
local start_following, stop_following, complete_follow, followers = shared.start_following, shared.stop_following, shared.complete_follow, shared.followers
local open_for_editing, next_design_name = shared.open_for_editing, shared.next_design_name
local folders, FOLDER = require("runtime.library.folders"), shared.FOLDER
local grid_order = require("runtime.library.grid_order")

-- Closes one of the stacked windows. When it was the one Escape would close, Escape goes back to the window
-- beneath it; a merge window also ends its session.
local function close_window(player, window)
  local was_top = storage.lb.top and storage.lb.top[player.index] == window
  if window == shared.MERGE_PART then
    gui.merge_part_close(player)
  end
  if window == shared.COPIES then
    gui.copies_close(player)
  end
  destroy(player, window)
  if window == MERGE and storage.lb.merge then
    storage.lb.merge[player.index] = nil
  end
  if was_top then
    storage.lb.top[player.index] = nil
    gui.restore_under(player)
  end
end

-- What each button does, by its name; buttons that share a name prefix (one per item, setup...) are listed by prefix.
local HANDLERS = {}
local PREFIX_HANDLERS = {}

local function on_toggle(player, element, tags, name)
  if player.gui.screen[FRAME] then
    -- Closes the way the Close button does: the filter ends, and Escape goes back to what was beneath.
    local was_top = storage.lb.top and storage.lb.top[player.index] == FRAME
    destroy(player, FRAME)
    if storage.lb.filter then
      storage.lb.filter[player.index] = nil
    end
    if was_top then
      storage.lb.top[player.index] = nil
      gui.restore_under(player)
    end
  else
    gui.build(player)
  end
end
HANDLERS[TOGGLE] = on_toggle

local function on_close(player, element, tags, name)
  local window = tags.window or FRAME
  if window == shared.PARAMS_EDITOR then
    gui.params_window_closed(player)
  elseif window == shared.PARAMS_VALUES then
    gui.params_values_closed(player)
  end
  close_window(player, window)
  -- Closing the main window ends a filtered view, so it does not carry over to the next opening.
  if window == FRAME and storage.lb.filter then
    storage.lb.filter[player.index] = nil
  end
end
HANDLERS["lb-close-window"] = on_close

local function on_search_toggle(player, element, tags, name)
  local frame = element.parent
  while frame and frame.parent ~= player.gui.screen do
    frame = frame.parent
  end
  if frame then
    shared.toggle_search(player, frame, tags.field)
  end
end
HANDLERS["lb-search-toggle"] = on_search_toggle

local function on_confirm_no(player, element, tags, name)
  destroy(player, CONFIRM)
  gui.restore_under(player)
end
HANDLERS["lb-confirm-no"] = on_confirm_no

-- The panel beside a part's window: its request slots ask for a recipe parameter's ingredients (see gui.open_part_params).
HANDLERS["lb-ps-fill"] = function(player, element)
  gui.part_fill_clicked(player, element)
end

-- The help: the "?" of a window opens the page about it, a page in the list of the help window shows that page (see runtime/gui/help.lua).
HANDLERS["lb-help-open"] = function(player, element, tags)
  gui.open_help(player, tags.page)
end
PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-help-page-", function(player, element, tags)
  gui.open_help(player, tags.page)
end }

-- The window that explains the first linking of a plain blueprint (see gui.explain_adopted).
-- Copies of the open blueprint in the world (gui/copies.lua).
HANDLERS["lb-find-copies"] = function(player, element, tags)
  gui.find_copies(player, tags.definition)
end
PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-copies-pick-", function(player, element, tags)
  gui.copies_pick(player, tags.index)
end }
HANDLERS["lb-copies-link-ticked"] = function(player)
  gui.copies_link_ticked(player)
end
HANDLERS["lb-copies-close"] = function(player)
  close_window(player, shared.COPIES)
end

-- The earlier versions of the open blueprint (gui/versions.lua).
HANDLERS["lb-versions"] = function(player)
  gui.open_versions(player)
end
PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-versions-restore-", function(player, element, tags)
  gui.versions_restore_asked(player, tags)
end }
HANDLERS["lb-do-restoreversion"] = function(player, element, tags)
  gui.versions_restore(player, tags)
end
HANDLERS["lb-versions-close"] = function(player)
  close_window(player, shared.VERSIONS)
end

HANDLERS["lb-adopt-ok"] = function(player)
  gui.adopt_answered(player, true)
end
HANDLERS["lb-adopt-off"] = function(player)
  gui.adopt_answered(player, false)
end

local function on_resolve_all_master(player, element, tags, name)
  -- (from the window of one conflict too: it has nothing left to show)
  if player.gui.screen["lb-merge-part"] then
    gui.merge_part_close(player)
  end
  local done, total, failure = resolve_all(player, tags.instance, tags.choice)
  map.refresh()
  say_resolved(player, done, total, failure)
  if player.gui.screen[FRAME] then
    gui.build(player)
  end
  gui.refresh_panel(player)
end
HANDLERS["lb-resolve-all-master"] = on_resolve_all_master
HANDLERS["lb-resolve-all-local"] = on_resolve_all_master

local function on_merge_open(player, element, tags, name)
  if storage.lb.merge then
    storage.lb.merge[player.index] = nil
  end
  gui.build_merge(player, tags.instance)
end
HANDLERS["lb-merge-open"] = on_merge_open

local function on_merge_all_master(player, element, tags, name)
  local session = storage.lb.merge and storage.lb.merge[player.index]
  if session then
    session.choices = {}
    local instance = instances.get(session.instance)
    for _, item in ipairs(instance and instance.conflicts or {}) do
      if item.element_id then
        session.choices[item.element_id] = tags.choice == "master" and "master" or "local"
      end
    end
    if not gui.update_merge(player) then
      gui.build_merge(player, session.instance)
    end
  end
end
HANDLERS["lb-merge-all-master"] = on_merge_all_master
HANDLERS["lb-merge-all-local"] = on_merge_all_master

-- One switch for each conflicting part, named by the part ("lb-merge-pick-<part>"): names are unique within a table.
PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-merge-pick-", function(player, element, tags, name)
  local session = storage.lb.merge and storage.lb.merge[player.index]
  if session then
    session.choices[tags.element] = element.switch_state == "left" and "master" or "local"
    if not gui.update_merge(player) then
      gui.build_merge(player, session.instance)
    end
  end
end }

PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-merge-part-pick-", function(player, element, tags, name)
  gui.merge_part_pick(player, tags.element, element.switch_state == "left" and "master" or "local")
end }

HANDLERS["lb-merge-part-cancel"] = function(player)
  close_window(player, shared.MERGE_PART)
end

HANDLERS["lb-merge-part-apply"] = function(player)
  local was_top = storage.lb.top and storage.lb.top[player.index] == shared.MERGE_PART
  gui.merge_part_apply(player)
  if was_top then
    storage.lb.top[player.index] = nil
    gui.restore_under(player)
  end
end

HANDLERS["lb-merge-part-apply-next"] = function(player)
  local was_top = storage.lb.top and storage.lb.top[player.index] == shared.MERGE_PART
  if not gui.merge_part_apply(player, true) and was_top then
    storage.lb.top[player.index] = nil
    gui.restore_under(player)
  end
end

HANDLERS["lb-merge-part-next"] = function(player)
  gui.merge_part_step(player, 1)
end

HANDLERS["lb-merge-zoom-in"] = function(player)
  gui.merge_part_zoom(player, 1)
end

HANDLERS["lb-merge-zoom-out"] = function(player)
  gui.merge_part_zoom(player, -1)
end

HANDLERS["lb-merge-part-prev"] = function(player)
  gui.merge_part_step(player, -1)
end

-- The small button drawn next to a conflicted part on the map.
HANDLERS["lb-merge-part-open"] = function(player, element, tags)
  gui.build_merge_part(player, tags.instance, tags.element)
end

local function on_merge_cancel(player, element, tags, name)
  close_window(player, MERGE)
end
HANDLERS["lb-merge-cancel"] = on_merge_cancel

local function on_merge_apply(player, element, tags, name)
  local session = storage.lb.merge and storage.lb.merge[player.index]
  local done = 0
  if session then
    -- (the map drawn again once, below)
    done = commands.resolve_choices(session.instance, session.choices)
  end
  close_window(player, MERGE)
  map.refresh()
  say(player, "msg-resolved-many", done)
  if player.gui.screen[FRAME] then
    gui.build(player)
  end
  gui.refresh_panel(player)
end
HANDLERS["lb-merge-apply"] = on_merge_apply

local function on_keep_local(player, element, tags, name)
  local choice = tags.choice
  local result = commands.resolve_element(tags.instance, tags.element, choice)
  map.refresh()
  if result.ok then
    say(player, result.pending and "msg-rebuilding" or "msg-resolved")
  elseif result.blocker then
    say(player, "msg-blocked", entity_caption(result.blocker))
  else
    say(player, result.key)
  end
  -- Rebuild only the windows that are open; a decision never opens a new one.
  if player.gui.screen[FRAME] then
    gui.build(player)
  end
  gui.refresh_panel(player)
end
HANDLERS["lb-keep-local"] = on_keep_local
HANDLERS["lb-use-master"] = on_keep_local

local function on_show_placements(player, element, tags, name)
  storage.lb.tabs = storage.lb.tabs or {}
  storage.lb.tabs[player.index] = 2
  storage.lb.filter = storage.lb.filter or {}
  storage.lb.filter[player.index] = tags.definition
  gui.build(player)
end
HANDLERS["lb-show-placements"] = on_show_placements

-- The production tab's note of conflicts: the placements tab, every blueprint, those with conflicts first.
HANDLERS["lb-prod-conflicts"] = function(player)
  storage.lb.tabs = storage.lb.tabs or {}
  storage.lb.tabs[player.index] = 2
  if storage.lb.filter then
    storage.lb.filter[player.index] = nil
  end
  gui.build(player)
end

-- The next placement with conflicts on the map (of one blueprint, or of all): one at each click, in the order of the placements.
local function next_conflict(player, definition)
  local list = {}
  for _, instance in ipairs(instances.sorted()) do
    if #(instance.conflicts or {}) > 0 and (not definition or instance.definition == definition) then
      list[#list + 1] = instance
    end
  end
  if #list == 0 then
    return say(player, "msg-no-conflicts")
  end
  storage.lb.next_conflict = storage.lb.next_conflict or {}
  local last = storage.lb.next_conflict[player.index]
  local index = 1
  if last and last.definition == definition then
    for position, instance in ipairs(list) do
      if instance.id == last.id then
        index = position % #list + 1
      end
    end
  end
  local instance = list[index]
  storage.lb.next_conflict[player.index] = { definition = definition, id = instance.id }
  local item = instance.conflicts[1]
  local where = item and item.states and (item.states.mine or item.states.design or item.states.base)
  local position = where and where.position
  if not position then
    local left, top, right, bottom = map.box_for(library.read_all(), instance)
    position = left and { x = (left + right) / 2, y = (top + bottom) / 2 } or instance.anchor
  end
  look_at(player, position, game.surfaces[instance.surface_index], true)
end
HANDLERS["lb-next-conflict"] = function(player)
  next_conflict(player, nil)
end
HANDLERS["lb-next-conflict-of"] = function(player, element, tags)
  next_conflict(player, tags.definition)
end

local function on_clear_filter(player, element, tags, name)
  if storage.lb.filter then
    storage.lb.filter[player.index] = nil
  end
  gui.rebuild_tab(player, 2)
end
HANDLERS["lb-clear-filter"] = on_clear_filter

-- What is said and marked after wiring up (at once, or when a wiring done in steps has ended: gui.wired).
local function after_wire(player, report)
  if report.inputs + report.outputs + report.fluid_inputs + report.fluid_outputs == 0 and #report.skipped == 0
      and not report.reconfigured then
    if (report.power or 0) > 0 then
      say(player, "msg-wired-power", report.power)
    elseif (report.robots or 0) == 0 then
      say(player, (report.existing or 0) > 0 and "msg-wired-already" or "msg-wired-nothing", (report.existing or 0) > 0 and report.existing or (report.lines or 0), report.feeds or 0)
    end
  else
    say(player, "msg-wired", report.inputs, report.outputs, report.fluid_inputs + report.fluid_outputs,
      #report.items > 0 and table.concat(report.items, ", ") or "-")
  end
  if report.reconfigured then
    say(player, "msg-wired-reconfigured", report.reconfigured)
  end
  if (report.robots or 0) > 0 then
    say(player, "msg-wired-robots")
  end
  -- (what could not be done: in the colour of a warning)
  for _, reason in ipairs(report.skipped) do
    shared.warn(player, reason)
  end
  -- (what holds the machines back once it runs is the machine status's to say, from the figures: pointed to, when something was wired up)
  if report.inputs + report.outputs + report.fluid_inputs + report.fluid_outputs > 0 or report.reconfigured then
    say(player, "msg-wired-status")
  end
end
shared.after_wire = after_wire

-- A design of this many parts or more is wired up over a few seconds, with a bar.
local WIRE_ASYNC_PARTS = 2500

local function on_wire(player, element, tags, name)
  local surface, area = lab.editing_area(player)
  if surface and surface.count_entities_filtered({ area = { { area.left_top.x, area.left_top.y }, { area.right_bottom.x, area.right_bottom.y } },
      type = "resource", invert = true }) >= WIRE_ASYNC_PARTS then
    wire.start_async(player)
    return
  end
  -- What the wiring added is taken back by the undo bar and Ctrl+Z (what it set differently on supplies that were there already is not).
  local box = area and { { area.left_top.x, area.left_top.y }, { area.right_bottom.x, area.right_bottom.y } }
  local before = {}
  for _, entity in ipairs(box and surface.find_entities_filtered({ area = box, type = "resource", invert = true }) or {}) do
    if entity.unit_number then
      before[entity.unit_number] = true
    end
  end
  after_wire(player, wire.run(player))
  local added = {}
  for _, entity in ipairs(box and surface.find_entities_filtered({ area = box, type = "resource", invert = true }) or {}) do
    if entity.unit_number and not before[entity.unit_number] then
      added[#added + 1] = entity
    end
  end
  if #added > 0 then
    shared.offer_undo(player, { "lb.undo-wired" }, "created", { definition = lab.open_for(player), entities = added })
  end
end
HANDLERS["lb-wire"] = on_wire

HANDLERS["lb-research-open"] = function(player)
  gui.open_research(player)
end

HANDLERS["lb-dashboard-open"] = function(player)
  gui.open_dashboard(player)
end

-- A row of the report's machines: the view goes to the machines of the row, the next one at each press.
PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-dash-go-", function(player, element, tags)
  local positions = tags.positions or {}
  if #positions == 0 or not lab.open_for(player) then
    return
  end
  storage.lb.dash_go = storage.lb.dash_go or {}
  local last = storage.lb.dash_go[player.index]
  local index = (last and last.name == element.name) and (last.index % #positions) + 1 or 1
  storage.lb.dash_go[player.index] = { name = element.name, index = index }
  local at = positions[index]
  player.teleport({ x = at.x, y = at.y }, lab.surface_name())
  -- (a sign where it is, for a moment)
  rendering.draw_circle({ color = { r = 1, g = 0.75, b = 0.1 }, radius = 2.2, width = 4, filled = false, target = { x = at.x, y = at.y },
    surface = lab.surface_name(), players = { player }, time_to_live = 120 })
end }

-- Back to the editing area from the map or another surface.
HANDLERS["lb-away-return"] = function(player)
  local ok = pcall(function()
    player.exit_remote_view()
  end)
  if not ok and player.character and player.character.valid then
    player.set_controller({ type = defines.controllers.character, character = player.character })
  end
  -- (the character may stand elsewhere than the editing area: it is taken there)
  local surface, area = lab.editing_area(player)
  if surface and area and player.surface.name ~= surface.name then
    pcall(function()
      player.teleport({ x = (area.left_top.x + area.right_bottom.x) / 2, y = (area.left_top.y + area.right_bottom.y) / 2 }, surface)
    end)
  end
  gui.sync_away(player)
end

local function on_clear_items(player, element, tags, name)
  say(player, "msg-cleared-items", lab.clear_items(player))
end
HANDLERS["lb-clear-items"] = on_clear_items
HANDLERS["lb-area-export"] = function(player)
  gui.open_area_export(player)
end

local function on_exchange(player, element, tags, name)
  gui.build_exchange(player, nil)
end
HANDLERS["lb-exchange"] = on_exchange

local function on_export(player, element, tags, name)
  gui.build_exchange(player, tags.definition)
end
HANDLERS["lb-export"] = on_export

local function on_exchange_close(player, element, tags, name)
  close_window(player, EXCHANGE)
end
HANDLERS["lb-exchange-close"] = on_exchange_close

local function on_give_book(player, element, tags, name)
  local ids = {}
  if tags.single then
    ids[1] = tags.single
  else
    for id, definition in pairs(library.peek_all()) do
      if sharing.visible(definition, player) then
        ids[#ids + 1] = id
      end
    end
  end
  local count = exchange.give_book(player, ids, not tags.single)
  if count > 0 then
    say(player, "msg-book-given", count)
  else
    say(player, "msg-hand-full")
  end
end
HANDLERS["lb-give-book"] = on_give_book

-- Imports what was pasted (source "text") or what the player holds (source "hand"). Designs that are here already with other content come back as
-- conflicts: the window then shows a choice for each, and the next press of the button imports with those choices.
local function do_import(player, source)
  local frame = player.gui.screen[EXCHANGE]
  if not frame then
    return
  end
  local text = text_in(frame, "lb-import-text")
  local decisions
  if frame.tags and frame.tags.conflicts and frame.tags.source == source then
    decisions = {}
    local function collect(parent)
      for _, child in pairs(parent.children) do
        if child.valid and child.type == "drop-down" and child.name:sub(1, 17) == "lb-import-choice-" then
          decisions[child.tags.uuid] = exchange.DECISIONS[child.selected_index] or "both"
        end
        if child.valid and #child.children > 0 then
          collect(child)
        end
      end
    end
    collect(frame)
  end
  local created, reason, report
  if source == "hand" then
    created, reason, report = exchange.import_item(player.cursor_stack, { decisions = decisions, player = player })
  else
    created, reason, report = exchange.import(text, { decisions = decisions, player = player })
  end
  if reason == "msg-import-conflicts" then
    gui.build_exchange(player, frame.tags and frame.tags.single, { text = text, source = source, conflicts = report.conflicts })
    say(player, reason, #report.conflicts)
    return
  end
  if created then
    for _, id in ipairs(created) do
      sharing.claim(id, player)
    end
    -- (a design that was replaced and is shared holds what came in with it: that is shared with it)
    for _, id in ipairs(report.replaced_ids or {}) do
      if sharing.is_shared(id) then
        sharing.share(id)
      end
    end
    destroy(player, EXCHANGE)
    if report.before and #report.before > 0 then
      shared.offer_undo(player, { "lb.undo-import-replaced" }, "definitions", report.before)
    end
    say(player, "msg-imported-report", report.new, report.replaced, report.same, report.skipped + report.blocked)
    if report.blocked > 0 then
      say(player, "msg-import-blocked", report.blocked)
    end
    map.refresh()
    gui.build(player)
  else
    say(player, reason)
  end
end

local function on_import_apply(player, element, tags, name)
  local frame = player.gui.screen[EXCHANGE]
  do_import(player, frame and frame.tags and frame.tags.conflicts and frame.tags.source or "text")
end
HANDLERS["lb-import-apply"] = on_import_apply

local function on_import_hand(player, element, tags, name)
  do_import(player, "hand")
end
HANDLERS["lb-import-hand"] = on_import_hand

-- Shares the design being edited with the other players, or makes it private again (not while it is placed, or part of a shared design).
local function on_share(player, element, tags, name)
  local id = tags.definition
  if not (id and library.exists(id)) or sharing.owner(id) == nil then
    return
  end
  -- (the designs of someone else are theirs to share or to take back)
  if sharing.owner(id) ~= player.index then
    return say(player, "reason-not-owner", sharing.owner_name(id))
  end
  if sharing.is_shared(id) then
    -- (not while someone else has it open: they would go on editing a design they can no longer see)
    for index, open in pairs(storage.lb.lab and storage.lb.lab.open or {}) do
      if index ~= player.index and open.definition == id then
        return say(player, "reason-someone-else")
      end
    end
    local ok, reason = sharing.unshare(id, #instances.of_definition(id))
    if not ok then
      return say(player, reason)
    end
    say(player, "msg-unshared")
  else
    local count = sharing.share(id)
    say(player, "msg-shared", count)
  end
  -- (the button is in the editing panel, which shows it as it is now)
  if lab.open_for(player) then
    gui.build_banner(player)
  end
  gui.refresh_open()
end
HANDLERS["lb-share"] = on_share

local function on_duplicate(player, element, tags, name)
  local id = library.duplicate(tags.definition)
  if id then
    sharing.claim(id, player)
    say(player, "msg-duplicated", library.read(id).name)
    -- (shown where the window is open already; the copy opened it, from the editor too)
    gui.refresh_open()
  end
end
HANDLERS["lb-duplicate"] = on_duplicate

local function on_tree(player, element, tags, name)
  gui.build_tree(player, tags.definition)
end
HANDLERS["lb-tree"] = on_tree

-- The designs list as a file browser: going into a folder, up, or back to a folder of the trail.
local function on_folder_go(player, element, tags, name)
  storage.lb.design_view = storage.lb.design_view or {}
  storage.lb.design_view[player.index] = storage.lb.design_view[player.index] or {}
  storage.lb.design_view[player.index].folder = folders.clean(tags.path)
  gui.rebuild_tab(player, 1)
end
HANDLERS["lb-folder-go"] = on_folder_go
-- A folder of the list: a click puts its designs in the hand as a blueprint book, a right click goes into it.
local function on_folder_row(player, element, tags, name)
  if gui.click_button == defines.mouse_button_type.right then
    return on_folder_go(player, element, tags, name)
  end
  -- (the icon view: a folder is taken up, or what is in the hand is put in it, as a book in the game's library)
  if gui.grid_folder_click(player, tags) then
    return
  end
  HANDLERS["lb-folder-book"](player, element, tags, name)
end
PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-folder-go-", on_folder_row }
PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-folder-crumb-", on_folder_go }

-- A new folder in the folder being looked at, and the renaming (or moving) of one: a row to type the name in, in place in the list.
local function design_view(player)
  storage.lb.design_view = storage.lb.design_view or {}
  storage.lb.design_view[player.index] = storage.lb.design_view[player.index] or {}
  return storage.lb.design_view[player.index]
end

local function on_view_mode(player, element, tags, name)
  design_view(player).mode = tags.mode
  gui.rebuild_tab(player, 1)
end
HANDLERS["lb-view-grid"] = on_view_mode
HANDLERS["lb-view-list"] = on_view_mode

local function on_new_folder(player, element, tags, name)
  local view = design_view(player)
  -- (a new folder goes in the folder being looked at; a search shows no folders, so it is made at the top)
  gui.build_folder_edit(player, { parent = (view.text or "") ~= "" and "" or folders.clean(view.folder) })
end
HANDLERS["lb-new-folder"] = on_new_folder

local function on_folder_rename(player, element, tags)
  gui.build_folder_edit(player, { path = folders.clean(tags.path) })
end
HANDLERS["lb-folder-rename"] = on_folder_rename

local folder_icons = shared.folder_icons

-- A folder renamed or moved: the designs in it and below it go with it, and so does what is remembered of it (its description, icons, the
-- slots in the icon view).
function gui.move_folder(player, from, path)
  local view = design_view(player)
  for id, definition in pairs(library.read_all()) do
    local moved = sharing.visible(definition, player) and folders.moved(folders.of(definition), from, path)
    if moved then
      library.set_meta(id, { group = moved })
    end
  end
  folders.rename_remembered(from, path)
  folders.rename_meta(from, path)
  grid_order.folder_moved(from, path)
  -- (a folder moved out of the one being looked at: the view goes with the part of the path that is left)
  if view.folder and folders.moved(view.folder, from, path) then
    view.folder = folders.moved(view.folder, from, path)
  end
end

local function on_fe_apply(player, element, tags)
  local frame = player.gui.screen[FOLDER_EDIT]
  if not frame then
    return
  end
  local typed = folders.clean(text_in(frame, "lb-fe-name"))
  local description = text_in(frame, "lb-fe-description") or ""
  local icons = folder_icons(frame)
  local view = design_view(player)
  local path
  if tags.path == nil then
    if typed == "" then
      return close_window(player, FOLDER_EDIT)
    end
    path = folders.add((tags.parent or "") .. "/" .. typed)
  else
    local from = folders.clean(tags.path)
    path = typed == "" and from or typed
    if (path .. "/"):sub(1, #from + 1) == from .. "/" and path ~= from then
      return say(player, "msg-folder-into-itself")
    elseif path ~= from then
      gui.move_folder(player, from, path)
    end
  end
  folders.set_meta(path, description, icons)
  -- (a search still typed would hide the folder just made or changed: it ends)
  view.text = ""
  destroy(player, FOLDER_EDIT)
  gui.build(player)
end
HANDLERS["lb-fe-apply"] = on_fe_apply

local function on_fe_cancel(player)
  close_window(player, FOLDER_EDIT)
end
HANDLERS["lb-fe-cancel"] = on_fe_cancel

-- The designs in a folder and below it.
local function designs_in(path, player)
  path = folders.clean(path)
  local ids = {}
  for id, definition in pairs(library.peek_all()) do
    if sharing.visible(definition, player) and folders.moved(folders.of(definition), path, path) then
      ids[#ids + 1] = id
    end
  end
  table.sort(ids)
  return ids
end

local function on_folder_book(player, element, tags, name)
  local ids = designs_in(tags.path, player)
  if #ids == 0 then
    return say(player, "msg-folder-empty")
  end
  if exchange.give_book(player, ids, true) > 0 then
    say(player, "msg-book-given", #ids)
  else
    say(player, "msg-hand-full")
  end
end
HANDLERS["lb-folder-book"] = on_folder_book

-- What stops the designs of a folder from being deleted together: one that is placed, being edited, or used by a design outside the folder.
local function folder_blocker(ids)
  local outside = library.read_all()
  for _, id in ipairs(ids) do
    outside[id] = nil
  end
  for _, id in ipairs(ids) do
    local key, arg = delete_blocker(id, outside)
    if key then
      return id, key, arg
    end
  end
end

-- Deleting a folder takes its designs with it (asked first when it has designs), unless one of them is placed or used outside the folder.
local function on_folder_delete(player, element, tags, name)
  local path = folders.clean(tags.path)
  local ids = designs_in(path, player)
  local blocked_id, key, arg = folder_blocker(ids)
  if blocked_id then
    local design = library.read(blocked_id)
    return say(player, "msg-text", { "lb.folder-delete-blocked", design and design.name or "?", { "lb." .. key, arg } })
  end
  local steps = folders.split(path)
  if #ids == 0 then
    folders.remove_empty(path, library.read_all())
    local view = design_view(player)
    if view.folder and folders.moved(view.folder, path, path) then
      view.folder = folders.join(steps, #steps - 1)
    end
    return gui.build(player)
  end
  ask(player, { "lb.folder-delete-question", steps[#steps] or path, #ids }, "delfolder", { path = path },
    "lb.folder-delete-confirm", "lb.cancel", "lb.folder-delete-title")
end
HANDLERS["lb-folder-delete"] = on_folder_delete

local function on_do_delfolder(player, element, tags, name)
  local path = folders.clean(tags.path)
  local ids = designs_in(path, player)
  -- (checked again: something may have been placed since the question was asked)
  if folder_blocker(ids) then
    return
  end
  for _, id in ipairs(ids) do
    library.remove(id)
  end
  folders.remove_empty(path, library.read_all())
  local steps = folders.split(path)
  local view = design_view(player)
  if view.folder and folders.moved(view.folder, path, path) then
    view.folder = folders.join(steps, #steps - 1)
  end
  map.refresh()
  gui.build(player)
end
HANDLERS["lb-do-delfolder"] = on_do_delfolder


-- The folder window, to put the design being edited in a folder (saved with it).
local function on_group_pick(player, element, tags, name)
  local meta = lab.meta(player)
  if meta then
    gui.build_folder_picker(player, { editor = true }, folders.clean(meta.group))
  end
end
HANDLERS["lb-meta-group-pick"] = on_group_pick

local function folder_pick(player)
  return storage.lb.folder_pick and storage.lb.folder_pick[player.index]
end

local function on_fp_go(player, element, tags, name)
  local pick = folder_pick(player)
  if pick then
    gui.build_folder_picker(player, pick.target, tags.path)
  end
end
HANDLERS["lb-fp-up"] = on_fp_go
PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-fp-go-", on_fp_go }
PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-fp-crumb-", on_fp_go }

local function on_fp_new(player, element, tags, name)
  local pick = folder_pick(player)
  local frame = player.gui.screen[FOLDER]
  local typed = frame and text_in(frame, "lb-fp-name") or ""
  local added = folders.clean(typed)
  if pick and added ~= "" then
    -- A name may itself be a path ("Iron/Plates"); it is made inside the folder being shown.
    gui.build_folder_picker(player, pick.target, folders.add(pick.path .. "/" .. added))
  end
end
HANDLERS["lb-fp-new"] = on_fp_new

local function on_fp_cancel(player, element, tags, name)
  close_window(player, FOLDER)
end
HANDLERS["lb-fp-cancel"] = on_fp_cancel

local function on_fp_apply(player, element, tags, name)
  local pick = folder_pick(player)
  if not pick then
    return
  end
  lab.set_meta(player, "group", pick.path)
  gui.build_banner(player)
  close_window(player, FOLDER)
  if player.gui.screen[FRAME] then
    gui.build(player)
  end
end
HANDLERS["lb-fp-apply"] = on_fp_apply

local function on_efficiency(player)
  storage.lb.efficiency_view = storage.lb.efficiency_view or {}
  storage.lb.efficiency_view[player.index] = not storage.lb.efficiency_view[player.index]
  lab.flow_redraw(player)
  gui.build_toolbar(player)
end
HANDLERS["lb-efficiency"] = on_efficiency

local function on_loop_set(player, element, tags, name)
  gui.build_repeat(player, { link = tags.link, pending = tags.pending }, tags.direction)
end
HANDLERS["lb-loop-set"] = on_loop_set

-- The name of a design inside, clicked in the editing area: what it takes in and gives out, times its copies (as pointing at it shows).
HANDLERS["lb-child-name"] = function(player, element, tags)
  map.show_child_info(player, tags or {}, "click")
end

local function on_repeat_cancel(player, element, tags, name)
  close_window(player, REPEAT)
end
HANDLERS["lb-repeat-cancel"] = on_repeat_cancel

local function on_repeat_apply(player, element, tags, name)
  local frame = player.gui.screen[REPEAT]
  local count = tonumber(text_in(frame, "lb-repeat-count")) or 1
  local gap = tonumber(text_in(frame, "lb-repeat-gap")) or 0
  local rows = math.max(1, tonumber(text_in(frame, "lb-repeat-rows")) or 1)
  local row_gap = tonumber(text_in(frame, "lb-repeat-row-gap")) or 0
  local function way(switch_name)
    local switch = find_named(frame, switch_name)[1]
    local options = switch and switch.tags.options
    return options and options[switch.switch_state == "right" and 2 or 1] or nil
  end
  local direction = way("lb-repeat-dir") or tags.direction
  local row_direction = way("lb-repeat-rows-dir")
  -- (the number parameters chosen for the count and the rows: none (false), one of the design, or a new one made now)
  local function chosen_param(dropdown_name, wanted_name, default)
    local dropdown = find_named(frame, dropdown_name)[1]
    local id = dropdown and dropdown.tags.ids[dropdown.selected_index]
    if id == "new" then
      local param = lab.add_param(player, "number", wanted_name)
      if param then
        param.default = default
        return param.id
      end
      return false
    end
    return id
  end
  local count_param = chosen_param("lb-repeat-count-param", "count", count)
  local rows_param = chosen_param("lb-repeat-rows-param", "rows", rows)
  destroy(player, REPEAT)
  -- (the repeat as it was, so that Ctrl+Z lays it again: without it Ctrl+Z took back whatever the player did before)
  local ref = { link = tags.link, pending = tags.pending }
  local before = lab.loop_of(player, ref)
  local old = before and { direction = before.direction, count = before.count, gap = before.gap, count_param = before.count_param,
    rows = before.grid and before.grid.rows or 1, row_gap = before.grid and before.grid.gap or 0, row_direction = before.grid and before.grid.direction,
    rows_param = before.grid and before.grid.rows_param } or nil
  local fields = lab.link_fields(player, ref)
  local at = fields and { position = fields.position, definition = fields.definition }
  local made = lab.set_loop(player, ref, direction, count, gap, rows, row_gap, row_direction,
    count_param, rows_param)
  if made > 0 then
    shared.offer_undo(player, { "lb.undo-repeat" }, "loop", { definition = lab.open_for(player), ref = ref, old = old, direction = direction })
  end
  if made < math.max(1, count) * rows then
    say(player, "msg-repeat-some", made, count * rows)
  else
    say(player, "msg-repeat-done", made)
  end
  gui.build_banner(player)
  gui.params_after_repeat(player, ref, at)
end
HANDLERS["lb-repeat-apply"] = on_repeat_apply

local leave_and -- (defined below, with the other ways out of an edit)
local function on_open_def(player, element, tags, name)
  -- (From the panel beside the game's blueprint window: that window is done with.)
  if player.opened_gui_type == defines.gui_type.item then
    player.opened = nil
  end
  -- While a design is being edited, another one is opened the way a sub-design is: the unsaved changes are asked about,
  -- and the design being edited waits to be returned to.
  local editing = lab.open_for(player)
  if editing then
    if editing ~= tags.definition then
      -- A design inside this one is opened the way a sub-design is (this one waits in the trail); any other starts a line of editing of its own.
      if sync.depends_on(library.read_all(), editing, tags.definition) then
        leave_and(player, { kind = "child", definition = tags.definition })
      else
        leave_and(player, { kind = "switch", definition = tags.definition })
      end
    end
    return
  end
  -- A design opened by itself starts a new line of editing (and a new history); no parent waits for it.
  storage.lb.edit_stack = storage.lb.edit_stack or {}
  storage.lb.edit_stack[player.index] = nil
  if storage.lb.nav then
    storage.lb.nav[player.index] = nil
  end
  open_for_editing(player, tags.definition, true)
end
HANDLERS["lb-open-def"] = on_open_def

-- A row of the designs list: a click gets the blueprint, a right click opens the design for editing.
local function is_right_click()
  return gui.click_button == defines.mouse_button_type.right
end

-- The icon view, as the game's blueprint library: a blueprint or folder taken up leaves a hand in its slot; a click puts it down in an empty
-- slot, on another one (which is taken up in its place), back in its own slot, or in a folder. See runtime/library/grid_order.lua.
local function grid_view_folder(player)
  local view = design_view(player)
  if view.mode == "grid" and (view.text or "") == "" then
    return folders.clean(view.folder)
  end
end

local function refresh_grids()
  for _, other in pairs(game.connected_players) do
    if other.gui.screen[FRAME] then
      gui.refresh_design_list(other)
    end
  end
end

local function last_name(path)
  local steps = folders.split(path)
  return steps[#steps] or ""
end

-- What is in the hand put in another folder: a blueprint gets that folder (also in the editing area where it is open, which saves its folder
-- with its parts); a folder is moved inside it. The folder it leaves is kept, empty or not. False when it cannot go there (a folder into itself).
local function move_held(player, hand, path)
  path = folders.clean(path)
  if hand.folder == path then
    return true
  end
  if hand.path then
    local to = folders.clean(path .. "/" .. last_name(hand.path))
    if (path .. "/"):sub(1, #hand.path + 1) == hand.path .. "/" or path == hand.path then
      say(player, "msg-folder-into-itself")
      return false
    end
    folders.add(hand.path)
    gui.move_folder(player, hand.path, to)
    hand.path, hand.key = to, grid_order.folder_key(last_name(to))
  else
    grid_order.forget(hand.folder, hand.id)
    library.set_meta(hand.id, { group = path })
    for _, open in pairs(storage.lb.lab and storage.lb.lab.open or {}) do
      if open.definition == hand.id and open.meta then
        open.meta.group = path
      end
    end
  end
  if hand.folder ~= "" then
    folders.add(hand.folder)
  end
  hand.folder = path
  return true
end

local function put_down(player)
  grid_order.set_hand(player, nil)
  player.clear_cursor()
end

-- Takes a blueprint or folder of the icon view into the hand.
local function take_up(player, folder, key, id, path)
  if id then
    commands.dispatch("lb-give", player, id)
  else
    local ids = designs_in(path, player)
    if #ids == 0 or exchange.give_book(player, ids, true) == 0 then
      -- (an empty folder: an empty book, named after it, that shows in the hand what is held)
      player.clear_cursor()
      if player.cursor_stack and not player.cursor_stack.valid_for_read then
        player.cursor_stack.set_stack({ name = "blueprint-book", count = 1 })
      end
    end
    if player.cursor_stack and player.cursor_stack.valid_for_read then
      player.cursor_stack.label = last_name(path)
      -- (held only in the hand, as a blueprint of the list is: put away, it is gone, not a book more in the inventory)
      pcall(function() player.cursor_stack_temporary = true end)
    end
  end
  local cursor = player.cursor_stack
  grid_order.set_hand(player, cursor and cursor.valid_for_read and { key = key, folder = folder, id = id, path = path } or nil)
end

-- A click on a slot of the icon view that holds something (`key`: a design's id, or a folder's key with its `path`).
local function grid_slot_click(player, folder, key, id, path)
  local hand = grid_order.hand(player, gui.grid_swapped)
  if hand and hand.key == key and hand.folder == folder then
    -- (its own slot: put back)
    put_down(player)
  elseif hand and path then
    -- (on a folder: put in it)
    if move_held(player, hand, path) then
      put_down(player)
    end
  elseif hand then
    -- (on a blueprint: the one in the hand takes its slot, and it is taken up, its slot the one the other left)
    local slot = grid_order.slot_of(folder, key)
    if not move_held(player, hand, folder) then
      return refresh_grids()
    end
    if slot then
      grid_order.place(folder, hand.key, slot)
    end
    -- (what the hand holds is only a copy of a blueprint of the list, now in its new slot: emptied, not put in the inventory - with a full one
    -- the next blueprint was not given, and the hand kept the old one)
    if player.cursor_stack and player.cursor_stack.valid_for_read then
      player.cursor_stack.clear()
    end
    take_up(player, folder, key, id, path)
  else
    take_up(player, folder, key, id, path)
  end
  refresh_grids()
end

local function on_row(player, element, tags, name)
  if is_right_click() then
    return on_open_def(player, element, tags, name)
  end
  local folder = grid_view_folder(player)
  if folder then
    return grid_slot_click(player, folder, tags.definition, tags.definition, nil)
  end
  grid_order.set_hand(player, nil)
  commands.dispatch("lb-give", player, tags.definition)
end
PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-slot-", on_row }
PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-peek-", on_row }

-- A folder clicked: in the icon view it is taken up, or what is in the hand is put in it. False elsewhere (it then gives its book).
function gui.grid_folder_click(player, tags)
  local folder = grid_view_folder(player)
  if not folder then
    return false
  end
  local path = folders.clean(tags.path)
  grid_slot_click(player, folder, grid_order.folder_key(last_name(path)), nil, path)
  return true
end

-- An empty slot of the icon view: what is in the hand is put there (from another folder too).
PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-grid-empty-", function(player, element, tags)
  local folder = grid_view_folder(player)
  local hand = folder and grid_order.hand(player)
  if not hand then
    return
  end
  if move_held(player, hand, folder) then
    grid_order.place(folder, hand.key, tags.slot)
    put_down(player)
  end
  refresh_grids()
end }

-- The slot with the hand: what is held goes back where it was.
HANDLERS["lb-grid-hand"] = function(player)
  put_down(player)
  refresh_grids()
end

-- The hand changed: a blueprint or folder of the icon view put away (Q, or another item taken) shows in its slot again.
function gui.grid_hand_changed(player)
  if grid_order.hand_put_away(player) and player.gui.screen[FRAME] then
    gui.refresh_design_list(player)
  end
end

local function on_give(player, element, tags, name)
  commands.dispatch("lb-give", player, tags.definition)
end
HANDLERS["lb-give"] = on_give

local function on_get_tool(player, element, tags, name)
  -- No hand (a dead or spectating player) means nothing can be given.
  local hand = player.cursor_stack
  if not hand then
    return say(player, "msg-hand-full")
  end
  -- If the hand cannot be emptied, keep what is in it rather than overwrite it.
  if not lab.hold_tool(player, "lb-selection-tool") then
    say(player, "msg-hand-full")
  end
end
HANDLERS["lb-get-tool"] = on_get_tool



-- A click on the name of a placement, on the map or in the game view: its full name, for a few seconds.
HANDLERS["lb-map-name"] = function(player, element, tags)
  -- (the click that closed this placement's window, a moment ago: it stays closed)
  local closed = storage.lb.info_closed and storage.lb.info_closed[player.index]
  if closed and closed.instance == tags.instance and game.tick - closed.tick <= 10 then
    storage.lb.info_closed[player.index] = nil
    return
  end
  map.show_info(player, tags.instance, "click")
end

local function on_meta_name_edit(player, element, tags, name)
  storage.lb.renaming_meta = storage.lb.renaming_meta or {}
  storage.lb.renaming_meta[player.index] = true
  gui.build_banner(player)
end
HANDLERS["lb-meta-name-edit"] = on_meta_name_edit

local function on_meta_name_ok(player, element, tags, name)
  if storage.lb.renaming_meta then
    storage.lb.renaming_meta[player.index] = nil
  end
  gui.build_banner(player)
end
HANDLERS["lb-meta-name-ok"] = on_meta_name_ok

local function on_child_detach(player, element, tags, name)
  -- A loop is one object: all its copies go together.
  local keys = {}
  for _, member in ipairs(tags.members or { { link = tags.link, pending = tags.pending } }) do
    if lab.detach_link(player, member.link, member.pending) then
      keys[#keys + 1] = member.pending and ("p:" .. member.pending) or ("s:" .. member.link)
    end
  end
  gui.build_banner(player)
  -- (taken back by the undo bar and Ctrl+Z while the edit is open)
  if #keys > 0 then
    shared.offer_undo(player, { "lb.undo-detached" }, "children", { definition = lab.open_for(player), keys = keys })
  end
end
HANDLERS["lb-child-detach"] = on_child_detach

-- The grid of snapping, set up with the buttons in the editing area (and the fields in the panel, which show the same).
local function snap_change(player, change)
  local meta = lab.meta(player)
  if not meta then
    return
  end
  local snap = meta.snap or {}
  change(snap)
  lab.set_meta(player, "snap", snap)
  gui.build_banner(player)
end

-- The cell of a grid is as large as the design: what a tiling design wants, and what the game's own dialog starts with.
local function fit_cell(player, snap)
  local open = storage.lb.lab.open[player.index]
  local box = open and lab.footprint(open)
  snap.x = box and math.max(1, box.right - box.left) or 1
  snap.y = box and math.max(1, box.bottom - box.top) or 1
  lab.align_snap(open, snap, box)
end

HANDLERS["lb-snap-on"] = function(player)
  snap_change(player, function(snap)
    fit_cell(player, snap)
  end)
end
HANDLERS["lb-snap-off"] = function(player)
  snap_change(player, function(snap)
    snap.x, snap.y = nil, nil
  end)
end
HANDLERS["lb-snap-fit"] = function(player)
  snap_change(player, function(snap)
    fit_cell(player, snap)
  end)
end
-- "Set corner": the next click in the editing area sets the cell to reach to that tile, from the corner of the parts (see map_actions.click).
HANDLERS["lb-snap-corner"] = function(player)
  storage.lb.snap_corner = storage.lb.snap_corner or {}
  storage.lb.snap_corner[player.index] = not storage.lb.snap_corner[player.index] or nil
  if storage.lb.snap_corner[player.index] then
    shared.notify(player, { "lb.snap-corner-armed" })
  end
  local open = storage.lb.lab.open[player.index]
  if open then
    open.snap_key = nil
  end
end
HANDLERS["lb-snap-corner-set"] = function(player, element, tags)
  local open = storage.lb.lab.open[player.index]
  local box = open and lab.footprint(open)
  storage.lb.snap_corner[player.index] = nil
  if box then
    snap_change(player, function(snap)
      snap.x = math.max(1, math.floor(tags.x) - box.left + 1)
      snap.y = math.max(1, math.floor(tags.y) - box.top + 1)
      lab.align_snap(open, snap, box)
    end)
  end
  open.snap_key = nil
end
HANDLERS["lb-snap-mode"] = function(player)
  snap_change(player, function(snap)
    snap.absolute = not snap.absolute
  end)
end
HANDLERS["lb-snap-size"] = function(player, element, tags)
  local open = storage.lb.lab.open[player.index]
  local box = open and lab.footprint(open)
  snap_change(player, function(snap)
    -- (a cell that starts at the design's corner still does with its new size: the offset is kept to a cell's width, so it moves when that changes)
    local aligned = box and snap.x and snap.y and (open.origin.x - box.left - (snap.rx or 0)) % snap.x == 0
      and (open.origin.y - box.top - (snap.ry or 0)) % snap.y == 0
    snap[tags.axis] = math.max(1, (snap[tags.axis] or 1) + tags.delta)
    if aligned then
      lab.align_snap(open, snap, box)
    end
  end)
end

function gui.new_design(player)
  local id = library.next_id()
  library.create(id, next_design_name())
  sharing.claim(id, player)
  -- (a design made while looking into a folder is made in it)
  local view = storage.lb.design_view and storage.lb.design_view[player.index]
  if view and (view.text or "") == "" and folders.clean(view.folder) ~= "" then
    library.set_meta(id, { group = folders.clean(view.folder) })
  end
  -- (kept only once it is saved: throwing its first editing away takes it out of the lists again)
  storage.lb.fresh_designs = storage.lb.fresh_designs or {}
  storage.lb.fresh_designs[id] = true
  if not open_for_editing(player, id) then
    storage.lb.fresh_designs[id] = nil
    library.remove(id)
  end
end
HANDLERS["lb-new-design"] = function(player)
  gui.new_design(player)
end

-- Ends the player's own part in the edit they are in so that they can go elsewhere. With others in the design the working copy stays for them;
-- alone, the player only gets here when nothing was changed (or after the changes were answered for).
local function end_my_edit(player)
  local id = lab.open_for(player)
  lab.discard(player)
  gui.refresh_editors(id)
end

-- Ends the player's edit and opens another design without leaving the editing area, when they are alone in the edit (see lab.switch_in_place):
-- their windows stay open. False when it cannot be done this way; the caller ends the edit and opens the other one the usual way.
local function switch_in_editor(player, definition_id)
  local id = lab.open_for(player)
  local definition = library.peek(definition_id)
  local parts = 0
  for _ in pairs(definition and definition.elements or {}) do
    parts = parts + 1
  end
  local async = parts >= shared.ASYNC_PARTS
  storage.lb.edit_stack = storage.lb.edit_stack or {}
  storage.lb.edit_stack[player.index] = nil
  local started, err = lab.switch_in_place(player, definition_id, async)
  if started == nil then
    return false
  end
  destroy(player, BANNER)
  gui.refresh_editors(id)
  if not async then
    shared.opened(player, started, err)
  elseif not started then
    say(player, "msg-text", err)
  end
  return true
end

-- What follows leaving: opening a sub-design, going to a design of the trail, back or forward in the history, out of all of them, or to a design
-- that is not inside this one.
local function perform(player, plan)
  if plan.kind == "child" then
    edit_child(player, plan.parent, plan.definition)
  elseif plan.kind == "crumb" then
    go_to_crumb(player, plan.depth)
  elseif plan.kind == "all" then
    leave_all(player)
  elseif plan.kind == "nav" then
    navigate_history(player, plan.delta)
  elseif plan.kind == "switch" then
    switch_to(player, plan.definition)
  end
end

-- Any way out of the edit the player is in towards somewhere else. Nothing changed: at once. Unsaved changes: asked first, with the design
-- saved as the main choice. With others in the design the changes are in the working copy they keep, so the player may also go without
-- saving and leave them there.
leave_and = function(player, plan)
  plan.parent = lab.open_for(player)
  if not plan.parent then
    return perform(player, plan)
  end
  local changed, why = lab.has_changes(player)
  if changed then
    local others = lab.others_present(player)
    storage.lb.leaving = storage.lb.leaving or {}
    storage.lb.leaving[player.index] = plan
    log("living-blueprints: leaving asked because of: " .. tostring(why))
    ask(player, { others and "lb.leave-question-others" or "lb.leave-question", shared.change_summary(why) }, "leavesave", {},
      "lb.save-and-go", "lb.keep-editing", "lb.leave-title",
      { name = "lb-do-leave", caption = others and "lb.leave-keep-for-others" or "lb.discard-and-go",
        style = others and "confirm_button" or "red_confirm_button", tags = {} })
  else
    if plan.kind == "switch" and switch_in_editor(player, plan.definition) then
      return
    end
    end_my_edit(player)
    perform(player, plan)
  end
end

local function on_do_leavesave(player, element, tags, name)
  local plan = storage.lb.leaving and storage.lb.leaving[player.index]
  if plan and commit_edit(player) then
    storage.lb.leaving[player.index] = nil
    perform(player, plan)
  end
end
HANDLERS["lb-do-leavesave"] = on_do_leavesave

local function on_do_leave(player, element, tags, name)
  local plan = storage.lb.leaving and storage.lb.leaving[player.index]
  if not plan then
    return
  end
  storage.lb.leaving[player.index] = nil
  if plan.kind == "switch" and switch_in_editor(player, plan.definition) then
    return
  end
  end_my_edit(player)
  perform(player, plan)
end
HANDLERS["lb-do-leave"] = on_do_leave

HANDLERS["lb-child-edit"] = function(player, element, tags, name)
  leave_and(player, { kind = "child", definition = tags.definition })
end

-- A design in the trail at the top of the panel: go there at once.
local function on_crumb(player, element, tags, name)
  local stack = storage.lb.edit_stack and storage.lb.edit_stack[player.index] or {}
  if tags.depth and stack[tags.depth] and library.read(stack[tags.depth]) then
    leave_and(player, { kind = "crumb", depth = tags.depth })
  end
end
PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-crumb-", on_crumb }

-- Out of every design of the trail at once.
HANDLERS["lb-exit-all"] = function(player, element, tags, name)
  leave_and(player, { kind = "all" })
end

-- Back and forward along the designs the player has been in (the buttons in the panel, and the mouse buttons of a browser).
local function on_navigate(player, delta)
  local step = shared.nav_target(player, delta)
  if step then
    leave_and(player, { kind = "nav", delta = step })
  end
end
HANDLERS["lb-nav-back"] = function(player) on_navigate(player, -1) end
HANDLERS["lb-nav-forward"] = function(player) on_navigate(player, 1) end

-- A name in the line of the players who are in the edit: follow that player, or stop following.
local function on_follow(player, element, tags, name)
  local state = followers()[player.index]
  if state and state.leader == tags.leader then
    stop_following(player.index, "msg-follow-stopped")
  else
    start_following(player, tags.leader)
  end
end
PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-follow-", on_follow }

local function on_do_followsave(player, element, tags, name)
  local state = followers()[player.index]
  local leader = state and game.get_player(state.leader)
  if leader and commit_edit(player) then
    complete_follow(player, state, leader)
  elseif state and not player.gui.screen[CONFIRM] then
    -- (when the save asked a question of its own, that one is waited for: see gui.follow_step)
    state.asked = nil
  end
end
HANDLERS["lb-do-followsave"] = on_do_followsave

local function on_do_follow(player, element, tags, name)
  local state = followers()[player.index]
  local leader = state and game.get_player(state.leader)
  if not leader then
    return
  end
  lab.discard(player)
  complete_follow(player, state, leader)
end
HANDLERS["lb-do-follow"] = on_do_follow


local function on_commit(player, element, tags, name)
  -- (the Save button is a fresh intent: no way out that was asked about earlier is carried out after it)
  if storage.lb.leaving then
    storage.lb.leaving[player.index] = nil
  end
  -- (a design still called "Design 2" is named after what it makes before it is asked about: see lab.name_from_parts)
  pcall(lab.name_from_parts, player)
  local meta = lab.meta(player)
  local typed = meta and (meta.name or ""):match("^%s*(.-)%s*$")
  if typed and (typed == "" or name_taken(typed, lab.open_for(player))) then
    if typed == "" then
      say(player, "msg-need-name")
    else
      say(player, "msg-name-taken", typed)
    end
  else
    local open_id = lab.open_for(player)
    local design = open_id and library.read(open_id)
    -- Placements of designs that contain this one are affected too.
    local count = 0
    -- (a save that only changes the name, description, folder or icon leaves the placements as they are)
    if open_id and lab.has_changes(player, true) then
      local definitions = library.read_all()
      for _, instance in ipairs(instances.sorted()) do
        if instance.definition == open_id or sync.depends_on(definitions, instance.definition, open_id) then
          count = count + 1
        end
      end
    end
    -- (the name as it is now typed: the design is renamed by this save)
    local name = (typed and typed ~= "") and typed or lab.edit_name(player) or { "lb.this-design" }
    local question = count > 0 and { "lb.save-question", name, counted(count, "lb.placements-one", "lb.placements-many") }
      or { "lb.save-question-none", name }
    ask(player, question, "commit", {},
      "lb.save-changes", "lb.keep-editing")
  end
end
HANDLERS["lb-commit"] = on_commit

local function on_do_commit(player, element, tags, name)
  if commit_edit_waiting(player) == true then
    resume_parent(player)
  end
end
HANDLERS["lb-do-commit"] = on_do_commit

local function on_do_commitforce(player, element, tags, name)
  -- (a save that came from a way out of the design, and asked about overlaps on the way: the way out follows)
  local plan = storage.lb.leaving and storage.lb.leaving[player.index]
  if commit_edit_waiting(player, true) == true then
    if plan and storage.lb.leaving then
      storage.lb.leaving[player.index] = nil
      perform(player, plan)
    else
      resume_parent(player)
    end
  end
end
HANDLERS["lb-do-commitforce"] = on_do_commitforce

-- Deleting the design that is open: asked first (what was changed is lost too); then the editing ends and the design goes, unless it is placed
-- or part of another design.
local function on_delete_editing(player, element, tags, name)
  local id = lab.open_for(player)
  local design = id and library.read(id)
  if not design then
    return
  end
  local outside = library.read_all()
  outside[id] = nil
  local key, arg = nil, nil
  if #instances.of_definition(id) > 0 then
    key, arg = "msg-delete-placed", #instances.of_definition(id)
  else
    for _, other in pairs(outside) do
      for _, link in pairs(other.children or {}) do
        if link.definition == id then
          key = "msg-delete-used"
        end
      end
    end
  end
  if key then
    return say(player, key, arg)
  end
  -- (the others in the edit would be left editing a design that is gone)
  if lab.others_present(player) then
    return say(player, "reason-someone-else")
  end
  ask(player, { "lb.delete-design-question", design.name }, "deleditor", { definition = id }, "lb.delete", "lb.keep-editing", "lb.delete-design-title")
end
HANDLERS["lb-delete-editing"] = on_delete_editing

local function on_do_deleditor(player, element, tags, name)
  if lab.open_for(player) ~= tags.definition then
    return
  end
  local design = library.read(tags.definition)
  if lab.others_present(player) then
    return say(player, "reason-someone-else")
  end
  local ok, err = lab.discard(player)
  if not ok then
    return say(player, "msg-text", err)
  end
  destroy(player, BANNER)
  resume_parent(player)
  if design and library.read(tags.definition) and not delete_blocker(tags.definition, library.read_all()) then
    design.lb_owner, design.lb_shared = sharing.owner(tags.definition), sharing.is_shared(tags.definition)
    library.remove(tags.definition)
    map.refresh()
    if player.gui.screen[FRAME] then
      gui.build(player)
    end
    shared.offer_undo(player, { "lb.undo-deleted", design.name }, "definition", design)
  end
end
HANDLERS["lb-do-deleditor"] = on_do_deleditor

local function on_discard(player, element, tags, name)
  if not lab.has_changes(player) then
    -- Nothing was changed, so there is nothing to lose: the editing ends without asking. (The same when others are in it too: what this
    -- player built stays for them, so leaving loses nothing; only the last one out throws the edit away.)
    local id = lab.open_for(player)
    -- (the figures of a design left unchanged are the design's: what it takes and makes is kept for the map, see map.show_info)
    lab.keep_flow_summary(player)
    lab.keep_auto_name(player)
    local ok, err = lab.discard(player)
    if not ok then
      say(player, "msg-text", err)
    elseif err == "left" then
      say(player, "msg-left-edit")
    end
    destroy(player, BANNER)
    gui.refresh_editors(id)
    resume_parent(player)
  else
    local _, why = lab.has_changes(player)
    log("living-blueprints: discard asked because of: " .. tostring(why))
    -- The child-design sentence is only true when some were added in this edit.
    local key = #lab.pending_links(player) > 0 and "lb.discard-question" or "lb.discard-question-plain"
    if lab.others_present(player) then
      -- (the changes stay in the working copy the others keep)
      ask(player, { "lb.leave-question-others", shared.change_summary(why) }, "discard", {},
        "lb.leave-keep-for-others", "lb.keep-editing", "lb.leave-title")
    else
      -- (by the name the edit has now: one made from what it makes is shown in the panel, not the saved "Blueprint 3")
      ask(player, { key, lab.edit_name(player) or { "lb.this-design" } }, "discard", {},
        "lb.discard-edits", "lb.keep-editing", "lb.discard-title")
    end
  end
end
HANDLERS["lb-discard"] = on_discard

local function on_do_discard(player, element, tags, name)
  local id = lab.open_for(player)
  -- (only test parts were added, Add inputs and outputs: the design is as it was, and the name made from what it makes is kept)
  local _, why = lab.has_changes(player)
  if why == "tests" then
    lab.keep_auto_name(player)
  end
  local ok, err = lab.discard(player)
  if ok then
    say(player, err == "left" and "msg-left-edit" or "msg-discarded")
  else
    say(player, "msg-text", err)
  end
  destroy(player, BANNER)
  gui.refresh_editors(id)
  resume_parent(player)
end
HANDLERS["lb-do-discard"] = on_do_discard

-- A question the player turned off is answered at once, as its confirm button would (see shared.OPTIONAL_QUESTIONS).
function shared.answer(player, action, tags)
  local handler = HANDLERS["lb-do-" .. action]
  if handler then
    return handler(player, nil, tags or {}, "lb-do-" .. action)
  end
end

local function on_show(player, element, tags, name)
  local instance = instances.get(tags.instance)
  if instance then
    -- A conflict's own part when it has a position, otherwise the placement's anchor.
    local position = tags.x and tags.y and { x = tags.x, y = tags.y } or nil
    if not position then
      -- (the middle of the placement's box: the anchor is only where its corner of origin is, which can be far from what is built)
      local left, top, right, bottom = map.box_for(library.read_all(), instance)
      position = left and { x = (left + right) / 2, y = (top + bottom) / 2 } or instance.anchor
    end
    look_at(player, position, game.surfaces[instance.surface_index])
  end
end
HANDLERS["lb-show"] = on_show

local function on_detach(player, element, tags, name)
  -- The placement is untracked at once, with an undo bar; the question stays available as a setting.
  if player.mod_settings["lb-confirm-untrack"].value then
    ask(player, { "lb.stop-question" }, "detach", { instance = tags.instance }, "lb.stop-tracking", "lb.keep-tracking")
  else
    stop_tracking(player, tags.instance)
  end
end
HANDLERS["lb-detach"] = on_detach

local function on_do_detach(player, element, tags, name)
  stop_tracking(player, tags.instance)
end
HANDLERS["lb-do-detach"] = on_do_detach


PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-rate-unit-", function(player, element, tags, name)
    gui.set_rate_unit(player, tags.unit)
end }

PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-prod-unit-", function(player, element, tags, name)
    -- (the tab's own unit: full belts are no unit of the editing area's rates)
    storage.lb.prod_unit = storage.lb.prod_unit or {}
    storage.lb.prod_unit[player.index] = tags.unit
    gui.rebuild_tab(player, 3)
end }

-- A design on the right of the production tab: only what it makes and uses is shown, and a second click (or "Show all") shows all again.
local function production_filter(player, key)
  storage.lb.prod_filter = storage.lb.prod_filter or {}
  local filters = storage.lb.prod_filter
  filters[player.index] = key and filters[player.index] ~= key and key or nil
  gui.rebuild_tab(player, 3)
end
PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-prod-design-", function(player, element, tags, name)
    production_filter(player, tags.key)
end }
-- A blueprint on an item's page: the view goes to one of its placements on the map, the next one at each click.
PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-prod-goto-", function(player, element, tags, name)
    local list = {}
    for _, instance in ipairs(instances.of_definition(tags.definition)) do
      list[#list + 1] = instance
    end
    table.sort(list, function(a, b) return a.id < b.id end)
    if #list == 0 then
      return say(player, "msg-production-no-placements")
    end
    storage.lb.prod_goto = storage.lb.prod_goto or {}
    local last = storage.lb.prod_goto[player.index]
    local index = (last and last.definition == tags.definition) and (last.index % #list) + 1 or 1
    storage.lb.prod_goto[player.index] = { definition = tags.definition, index = index }
    local instance = list[index]
    local left, top, right, bottom = map.box_for(library.read_all(), instance)
    local position = left and { x = (left + right) / 2, y = (top + bottom) / 2 } or instance.anchor
    look_at(player, position, game.surfaces[instance.surface_index])
end }
HANDLERS["lb-prod-show-all"] = function(player)
  production_filter(player, nil)
end

-- An item of the production tab: its page (where it is made and where it is used, and what the players set for it); the back button shows all items again.
local function production_item(player, key)
  storage.lb.prod_item = storage.lb.prod_item or {}
  local items = storage.lb.prod_item
  items[player.index] = key and items[player.index] ~= key and key or nil
  gui.rebuild_tab(player, 3)
end

-- A heading of the production table: sorted by its column, the other way round when it already was.
PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-prod-sort-", function(player, element, tags, name)
    storage.lb.prod_sort = storage.lb.prod_sort or {}
    local now = storage.lb.prod_sort[player.index]
    local descending = tags.column == "made" or tags.column == "used"
    if now and now.column == tags.column then
      descending = not now.descending
    end
    storage.lb.prod_sort[player.index] = { column = tags.column, descending = descending }
    gui.rebuild_tab(player, 3)
end }

-- What is used of an item outside the designs, as typed on its page (in the tab's unit), for everyone: the main windows open are built again.
HANDLERS["lb-prod-extra-ok"] = function(player, element, tags)
  local frame = player.gui.screen[FRAME]
  local field = frame and find_named(frame, "lb-prod-extra")[1]
  if not (field and tags and tags.key) then
    return
  end
  local text = field.text or ""
  local rate = gui.production_typed_rate(player, text)
  if text ~= "" and not rate then
    return
  end
  production.set_extra(tags.key, rate)
  gui.rebuild_tab(player, 3)
  gui.refresh_open()
end

-- The check boxes of the production tab: an item left out of the production (for everyone), and whether the items left out are shown (for this player).
function gui.production_checked(player, element)
  if element.name == "lb-prod-exclude" then
    production.set_excluded(element.tags.key, element.state)
  elseif element.name == "lb-prod-show-excluded" then
    storage.lb.prod_show_excluded = storage.lb.prod_show_excluded or {}
    storage.lb.prod_show_excluded[player.index] = element.state or nil
  else
    return false
  end
  gui.rebuild_tab(player, 3)
  gui.refresh_open()
  return true
end
HANDLERS["lb-prod-item-close"] = function(player)
  production_item(player, nil)
end
for _, prefix in ipairs({ "lb-prod-item-", "lb-prod-itemname-" }) do
  PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { prefix, function(player, element, tags, name)
      production_item(player, tags.key)
  end }
end

PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-picker-item-", function(player, element, tags, name)
    -- (Alt+click: its page in the Factoriopedia, as the game's own slots do; the picker stays)
    if gui.click_alt then
      local prototype = prototypes.item[tags.item]
      if prototype then
        pcall(player.open_factoriopedia_gui, prototype)
      end
      return
    end
    ghost_in_hand(player, tags.item, gui.picker_quality_of(player))
    gui.close_picker(player)
    if lab.open_for(player) and player.gui.screen[BANNER] then
      player.opened = player.gui.screen[BANNER]
    end
end }

PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-picker-quality-", function(player, element, tags, name)
    gui.picker_quality(player, tags.quality)
end }

PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-picker-group-", function(player, element, tags, name)
    gui.picker_group(player, tags.group)
end }

PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-pm-", function(player, element)
    gui.params_click(player, element)
end }
PREFIX_HANDLERS[#PREFIX_HANDLERS + 1] = { "lb-pp-", function(player, element)
    gui.params_click(player, element)
end }
HANDLERS["lb-params-open"] = function(player, element)
  gui.params_click(player, element)
end

-- Handles a click. `element` is the clicked element (its name and tags).
function gui.click(player, element)
  local name = element.name
  local tags = element.tags or {}
  -- Any confirmed action closes its confirmation and hands Escape back to the window beneath.
  if name:sub(1, 6) == "lb-do-" and player.gui.screen[CONFIRM] then
    -- ("Don't ask again" ticked: the player's setting for this question is turned off)
    local box = shared.find_named(player.gui.screen[CONFIRM], "lb-confirm-dont-ask")[1]
    local setting = shared.OPTIONAL_QUESTIONS[name:sub(7)]
    if box and box.state and setting then
      player.mod_settings[setting] = { value = false }
    end
    destroy(player, CONFIRM)
    gui.restore_under(player)
  end
  local handler = HANDLERS[name]
  if not handler then
    for _, entry in ipairs(PREFIX_HANDLERS) do
      if name:sub(1, #entry[1]) == entry[1] then
        handler = entry[2]
        break
      end
    end
  end
  if handler then
    handler(player, element, tags, name)
  end
end

-- Enter in a name field presses that window's button, so the name is saved without a click.
function gui.confirmed(player, element)
  if gui.params_confirmed(player, element) then
    return
  end
  local button
  if element.name == "lb-meta-name" then
    -- Enter in the name of the design being edited takes it, as the check mark does.
    button = player.gui.screen[BANNER] and find_named(player.gui.screen[BANNER], "lb-meta-name-ok")[1]
  elseif element.name == "lb-fp-name" then
    button = player.gui.screen[FOLDER] and find_named(player.gui.screen[FOLDER], "lb-fp-new")[1]
  elseif element.name == "lb-fe-name" then
    button = player.gui.screen[FOLDER_EDIT] and find_named(player.gui.screen[FOLDER_EDIT], "lb-fe-apply")[1]
  elseif element.name == "lb-design-search" then
    -- Enter in the search of the designs list opens the first design shown for editing.
    local frame = player.gui.screen[FRAME]
    local list = frame and find_named(frame, "lb-design-list")[1]
    -- (the first design shown: the first slot of the list)
    local function first_slot(element)
      for _, child in ipairs(element.children) do
        if child.name and child.name:sub(1, 8) == "lb-slot-" then
          return child
        end
        local found = first_slot(child)
        if found then
          return found
        end
      end
    end
    button = list and first_slot(list)
  elseif element.name == "lb-prod-extra" then
    button = player.gui.screen[FRAME] and find_named(player.gui.screen[FRAME], "lb-prod-extra-ok")[1]
  elseif element.name == "lb-repeat-count" or element.name == "lb-repeat-gap" or element.name == "lb-repeat-rows" or element.name == "lb-repeat-row-gap" then
    button = player.gui.screen["lb-repeat"] and find_named(player.gui.screen["lb-repeat"], "lb-repeat-apply")[1]
  end
  if button then
    -- (Enter in the search of the designs edits the design, as a right click on its row does)
    gui.click_button = element.name == "lb-design-search" and defines.mouse_button_type.right or nil
    gui.click(player, button)
    gui.click_button = nil
  end
end

-- The first element with a name inside a window, for the keys that press a button.
function gui.find_in(window, name)
  return find_named(window, name)[1]
end
