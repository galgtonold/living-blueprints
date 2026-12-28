local shared = require("runtime.gui.shared")
local instances, library, commands, map, gui, expand, world = shared.instances, shared.library, shared.commands, shared.map, shared.gui, shared.expand, shared.world
local conflicts = shared.conflicts
local open_window, destroy, find_named, title_bar, entity_caption = shared.open_window, shared.destroy, shared.find_named, shared.title_bar, shared.entity_caption
local dialog_content, dialog_footer, plain = shared.dialog_content, shared.dialog_footer, shared.plain
local preview = require("runtime.gui.merge_preview")

-- The visual merge of one conflicted part (and the parts it touches): three pictures, the design's, the world's and
-- the result of the choices, and a switch for each part that is in dispute. It opens when a ringed part is clicked.
local PART = "lb-merge-part"
local VIEW_WIDTH, VIEW_HEIGHT = 230, 210
local MARGIN = 3.5

local function side_of(item)
  local states = item.states or {}
  return states.design or states.mine or states.base
end

local function box_of(element_state)
  local hx, hy = world.half_extents(element_state)
  return { left = element_state.position.x - hx, top = element_state.position.y - hy,
    right = element_state.position.x + hx, bottom = element_state.position.y + hy }
end

local function boxes_touch(a, b, gap)
  return a.left < b.right + gap and b.left < a.right + gap and a.top < b.bottom + gap and b.top < a.bottom + gap
end

-- The conflict under a position, as the instance and the conflict, or nil.
function gui.conflict_at(player, position)
  for _, instance in ipairs(instances.sorted()) do
    if instance.surface_index == player.surface.index then
      for _, item in ipairs(instance.conflicts) do
        local element_state = item.element_id and side_of(item)
        if element_state then
          local box = box_of(element_state)
          if position.x >= box.left - 0.4 and position.x <= box.right + 0.4 and position.y >= box.top - 0.4
              and position.y <= box.bottom + 0.4 then
            return instance, item
          end
        end
      end
    end
  end
  return nil
end

-- The conflicts that belong together with the clicked one: those whose parts overlap it (the design's part or the world's of one over those of the
-- other), and those that overlap those. Parts that only stand next to each other are separate conflicts: a column of furnaces is not one.
local function group_of(instance, first)
  local function sides(item)
    local states = item.states or {}
    local list = {}
    if states.design then
      list[#list + 1] = box_of(states.design)
    end
    if states.mine then
      list[#list + 1] = box_of(states.mine)
    end
    if #list == 0 and side_of(item) then
      list[1] = box_of(side_of(item))
    end
    return list
  end
  local function overlap(a, b)
    for _, one in ipairs(sides(a)) do
      for _, other in ipairs(sides(b)) do
        if boxes_touch(one, other, -0.05) then
          return true
        end
      end
    end
    return false
  end
  local group, taken = { first }, { [first.element_id] = true }
  local grew = true
  while grew do
    grew = false
    for _, item in ipairs(instance.conflicts) do
      if item.element_id and not taken[item.element_id] and side_of(item) then
        for _, member in ipairs(group) do
          if overlap(item, member) then
            group[#group + 1] = item
            taken[item.element_id] = true
            grew = true
            break
          end
        end
      end
    end
  end
  return group
end

-- Every conflict that can be shown, in the order of the placements, as { instance, item }.
local function all_conflicts()
  local list = {}
  for _, instance in ipairs(instances.sorted()) do
    for _, item in ipairs(instance.conflicts) do
      if item.element_id and side_of(item) then
        list[#list + 1] = { instance = instance.id, item = item }
      end
    end
  end
  return list
end

-- The next conflict (or the previous one, with a negative step) after the ones in `session.group`, wrapping around.
local function neighbour(session, step)
  local list = all_conflicts()
  local here
  for index, entry in ipairs(list) do
    if entry.instance == session.instance and entry.item.element_id == session.first then
      here = index
    end
  end
  if not here then
    return nil
  end
  local taken = {}
  for _, member in ipairs(session.group) do
    taken[member.element_id] = true
  end
  for offset = 1, #list do
    local entry = list[(here - 1 + step * offset) % #list + 1]
    if not (entry.instance == session.instance and taken[entry.item.element_id]) then
      return entry, here, #list
    end
  end
  return nil, here, #list
end

-- The states the world has in an area, and the design's parts there that are not in dispute.
local function surroundings(player, instance, area, group_ids)
  local definitions = library.read_all()
  local surface = game.surfaces[instance.surface_index]
  local present = {}
  -- Ghosts of the world count too: they stand there as plans, and a part of the design can be blocked by one.
  for _, entry in ipairs(world.capture(surface, player.force, area, false)) do
    local standing = entry.state
    if entry.world and entry.world.valid and entry.world.type == "entity-ghost" then
      standing = {}
      for key, value in pairs(entry.state) do
        standing[key] = value
      end
      standing.ghost = true
    end
    present[#present + 1] = standing
  end
  local intended = {}
  local ok, placed = pcall(expand.instance_elements, definitions, instance.definition, instances.transform(instance))
  local window = { left = area[1][1], top = area[1][2], right = area[2][1], bottom = area[2][2] }
  for element_id, element_state in pairs(ok and placed or {}) do
    if not group_ids[element_id] and boxes_touch(box_of(element_state), window, 0) then
      intended[#intended + 1] = element_state
    end
  end
  return present, intended
end

local function same_place(a, b)
  return a.name == b.name and math.abs(a.position.x - b.position.x) < 0.01 and math.abs(a.position.y - b.position.y) < 0.01
end

-- The three pictures: what the design has, what the world has, and the world after the choices are applied.
local function marked(state)
  local copy = {}
  for key, value in pairs(state) do
    copy[key] = value
  end
  copy.highlight = true
  return copy
end

local function draw_views(player, frame, session, only_view)
  local instance = instances.get(session.instance)
  if not instance then
    return
  end
  local group_ids, left, top, right, bottom = {}, math.huge, math.huge, -math.huge, -math.huge
  for _, item in ipairs(session.group) do
    group_ids[item.element_id] = true
    -- (what the design wants and what the world has: the old state of the part is only history and does not stretch the view)
    local shown = {}
    if item.states.design then
      shown[#shown + 1] = item.states.design
    end
    if item.states.mine then
      shown[#shown + 1] = item.states.mine
    end
    if #shown == 0 and side_of(item) then
      shown[1] = side_of(item)
    end
    for _, element_state in ipairs(shown) do
      local box = box_of(element_state)
      left, top = math.min(left, box.left), math.min(top, box.top)
      right, bottom = math.max(right, box.right), math.max(bottom, box.bottom)
    end
  end
  left, top, right, bottom = left - MARGIN, top - MARGIN, right + MARGIN, bottom + MARGIN
  local center = { x = (left + right) / 2, y = (top + bottom) / 2 }
  local zoom = math.max(0.2, math.min(1, VIEW_WIDTH / (32 * (right - left)), VIEW_HEIGHT / (32 * (bottom - top))))
  session.base_zoom = zoom
  -- (the game does not zoom in further than 3: the steps stop there)
  session.max_step = 0
  while session.max_step < 4 and zoom * 1.5 ^ (session.max_step + 1) <= 3 do
    session.max_step = session.max_step + 1
  end
  session.zoom_step = math.min(session.zoom_step or 0, session.max_step)
  -- The pictures show everything the cameras can see, not only the room the parts in dispute need: what is drawn reaches as far as the cameras do.
  local half_wide, half_high = VIEW_WIDTH / (64 * zoom) + 1, VIEW_HEIGHT / (64 * zoom) + 1
  half_wide, half_high = math.max(half_wide, (right - left) / 2), math.max(half_high, (bottom - top) / 2)
  left, right = center.x - half_wide, center.x + half_wide
  top, bottom = center.y - half_high, center.y + half_high
  local reach = math.ceil(math.max(half_wide, half_high)) + 2
  local present, intended = surroundings(player, instance, { { left, top }, { right, bottom } }, group_ids)

  -- The design: its parts around, and its version of each part in dispute.
  local design = {}
  for _, element_state in ipairs(intended) do
    design[#design + 1] = element_state
  end
  for _, item in ipairs(session.group) do
    if item.states.design then
      design[#design + 1] = marked(item.states.design)
    end
  end
  -- What of the world is in dispute: the parts of the conflicts, and what stands where the design wants a part.
  local function in_dispute(element_state)
    for _, item in ipairs(session.group) do
      local mine, wanted = item.states.mine, item.states.design
      if (mine and same_place(element_state, mine)) or (wanted and world.overlaps(element_state, wanted)) then
        return true
      end
    end
    return false
  end
  for index, element_state in ipairs(present) do
    if in_dispute(element_state) then
      present[index] = marked(element_state)
    end
  end
  -- The result: the world, with what the player takes from the design put in the place of what stands there.
  local result = {}
  for _, element_state in ipairs(present) do
    local replaced = false
    for _, item in ipairs(session.group) do
      if session.choices[item.element_id] == "master" then
        local mine, wanted = item.states.mine, item.states.design
        if (mine and same_place(element_state, mine)) or (wanted and world.overlaps(element_state, wanted)) then
          replaced = true
        end
      end
    end
    if not replaced then
      result[#result + 1] = element_state
    end
  end
  for _, item in ipairs(session.group) do
    if session.choices[item.element_id] == "master" and item.states.design then
      result[#result + 1] = marked(item.states.design)
    end
  end

  for view, states in ipairs({ design, present, result }) do
    -- (a choice changes only the picture of the result: the other two stay as they are)
    if not only_view or view == only_view then
      local scratch, at = preview.draw(player, view, states, center, game.surfaces[instance.surface_index], reach)
      local camera = find_named(frame, "lb-merge-view-" .. view)[1]
      if camera then
        camera.position = at
        camera.surface_index = scratch.index
        camera.zoom = zoom * 1.5 ^ (session.zoom_step or 0)
      end
    end
  end
end

-- Opens (or rebuilds) the visual merge for the conflict of a part of an instance.
function gui.build_merge_part(player, instance_id, element_id)
  local instance = instances.get(instance_id)
  if not instance then
    return
  end
  local first
  for _, item in ipairs(instance.conflicts) do
    if item.element_id == element_id then
      first = item
    end
  end
  if not (first and side_of(first)) then
    return
  end
  storage.lb.merge_part = storage.lb.merge_part or {}
  local session = storage.lb.merge_part[player.index]
  local old = player.gui.screen[PART]
  if not (session and session.instance == instance_id and session.first == element_id) then
    local group = group_of(instance, first)
    session = { instance = instance_id, first = element_id, group = group, choices = {} }
    for _, item in ipairs(group) do
      session.choices[item.element_id] = item.code == "blocked" and "local" or "master"
    end
    storage.lb.merge_part[player.index] = session
  end
  -- Where the window stood stays when it opens again for the next conflict.
  storage.lb.merge_part_location = storage.lb.merge_part_location or {}
  local location = old and old.location or storage.lb.merge_part_location[player.index]
  destroy(player, PART)
  -- The pictures show what the buildings do (alt mode), for as long as the window is open.
  storage.lb.merge_part_alt = storage.lb.merge_part_alt or {}
  if storage.lb.merge_part_alt[player.index] == nil then
    storage.lb.merge_part_alt[player.index] = player.game_view_settings.show_entity_info
  end
  player.game_view_settings.show_entity_info = true
  local frame = player.gui.screen.add({ type = "frame", name = PART, direction = "vertical" })
  -- (where it stood for the last conflict, or in the middle of the screen once it is filled, below)
  if location then
    frame.location = location
  end
  title_bar(frame, { "lb.merge-part-title", entity_caption(side_of(first).name) })
  open_window(player, frame)
  local inner = dialog_content(frame)
  -- Through all the conflicts: where this one is among them, and a step back and forward.
  local _, here, total = neighbour(session, 1)
  local nav = inner.add({ type = "flow", direction = "horizontal" })
  nav.style.vertical_align = "center"
  nav.add({ type = "button", name = "lb-merge-part-prev", caption = { "lb.merge-prev" }, tooltip = { "lb.merge-prev-tip" } })
    .enabled = (total or 0) > #session.group
  shared.filler(nav)
  nav.add({ type = "label", caption = { "lb.merge-count", here or 1, total or 1 } })
  -- Closer in, and back out: the pictures reach as far as the cameras do at first, so zooming in only shows less of them.
  local zoom_out = nav.add({ type = "button", name = "lb-merge-zoom-out", caption = "−", tooltip = { "lb.merge-zoom-out" } })
  zoom_out.style.width = 32
  zoom_out.style.minimal_width = 32
  zoom_out.enabled = (session.zoom_step or 0) > 0
  local zoom_in = nav.add({ type = "button", name = "lb-merge-zoom-in", caption = "+", tooltip = { "lb.merge-zoom-in" } })
  zoom_in.style.width = 32
  zoom_in.style.minimal_width = 32
  zoom_in.enabled = (session.zoom_step or 0) < (session.max_step or 4)
  shared.filler(nav)
  nav.add({ type = "button", name = "lb-merge-part-next", caption = { "lb.merge-next" }, tooltip = { "lb.merge-next-tip" } })
    .enabled = (total or 0) > #session.group
  -- As a merge tool shows it: the design on the left, what stands in the world on the right, the result between them.
  -- (The views are numbered design 1, world 2, result 3.)
  local columns = inner.add({ type = "flow", direction = "horizontal" })
  columns.style.horizontal_spacing = 8
  columns.style.top_margin = 8
  -- The design's heading is at the left of its picture, the world's at the right, the result's in the middle.
  for _, entry in ipairs({ { 1, "lb.merge-view-design", "left" }, { 3, "lb.merge-view-result", "center" },
      { 2, "lb.merge-view-mine", "right" } }) do
    local view, caption = entry[1], entry[2]
    local column = columns.add({ type = "flow", direction = "vertical" })
    local head_row = column.add({ type = "flow", direction = "horizontal" })
    head_row.style.horizontally_stretchable = true
    head_row.style.horizontal_align = entry[3]
    head_row.style.bottom_margin = 2
    local head = head_row.add({ type = "label", caption = { caption }, style = "caption_label" })
    if view == 3 then
      head.style.font_color = shared.TONE.ok
    end
    local holder = column.add({ type = "frame", style = "deep_frame_in_shallow_frame" })
    local camera = holder.add({ type = "camera", name = "lb-merge-view-" .. view, position = { 0, 0 }, surface_index = 1, zoom = 1 })
    camera.style.size = { VIEW_WIDTH, VIEW_HEIGHT }
  end
  -- A choice for each part in dispute.
  inner.add({ type = "empty-widget" }).style.height = 12
  for _, item in ipairs(session.group) do
    local blocked = item.code == "blocked"
    local row = inner.add({ type = "flow", direction = "horizontal" })
    row.style.vertical_align = "center"
    local label = row.add({ type = "label", caption = shared.conflict_caption(item) })
    label.style.maximal_width = 240
    shared.filler(row)
    local pick = row.add({ type = "switch", name = "lb-merge-part-pick-" .. item.element_id,
      switch_state = session.choices[item.element_id] == "master" and "left" or "right",
      left_label_caption = { "lb.merge-pick-design" }, right_label_caption = { "lb.merge-pick-mine" },
      allow_none_state = false, tags = { element = item.element_id } })
    if blocked then
      pick.tooltip = { "lb.use-design-blocked-tip" }
    end
    local why = inner.add({ type = "label", caption = plain(item, side_of(item).name) })
    why.style.font_color = shared.TONE.warn
    why.style.single_line = false
    why.style.maximal_width = 3 * VIEW_WIDTH + 16
  end
  local more = (total or 0) > #session.group
  -- All the conflicts of this placement at once, one way or the other, as the placement's card in the main window offers.
  if #instance.conflicts > 1 then
    local bulk = inner.add({ type = "flow", direction = "horizontal" })
    bulk.style.vertical_align = "center"
    bulk.style.top_margin = 8
    bulk.add({ type = "label", caption = { "lb.merge-part-all", #instance.conflicts } })
    shared.filler(bulk)
    bulk.add({ type = "button", name = "lb-resolve-all-master", caption = { "lb.accept-all" }, tooltip = { "lb.accept-all-tip" },
      tags = { instance = instance.id, choice = "master" } })
    bulk.add({ type = "button", name = "lb-resolve-all-local", caption = { "lb.keep-all" }, tooltip = { "lb.keep-all-tip" },
      tags = { instance = instance.id, choice = "local" } })
  end
  dialog_footer(frame, { name = "lb-merge-part-cancel", caption = { "lb.cancel" } },
    { name = more and "lb-merge-part-apply-next" or "lb-merge-part-apply",
      caption = { more and "lb.merge-apply-next" or "lb.merge-apply" } })
  if not location then
    frame.force_auto_center()
  end
  draw_views(player, frame, session)
end

function gui.merge_part_pick(player, element_id, choice)
  local session = storage.lb.merge_part and storage.lb.merge_part[player.index]
  if session then
    session.choices[element_id] = choice
    local frame = player.gui.screen[PART]
    if frame then
      draw_views(player, frame, session, 3)
    else
      gui.build_merge_part(player, session.instance, session.first)
    end
  end
end

-- Zooms the three pictures in (delta 1) or out (-1), up to four steps in from where they started.
function gui.merge_part_zoom(player, delta)
  local session = storage.lb.merge_part and storage.lb.merge_part[player.index]
  local frame = player.gui.screen[PART]
  if not (session and frame and session.base_zoom) then
    return
  end
  session.zoom_step = math.max(0, math.min(session.max_step or 4, (session.zoom_step or 0) + delta))
  for view = 1, 3 do
    local camera = find_named(frame, "lb-merge-view-" .. view)[1]
    if camera then
      camera.zoom = session.base_zoom * 1.5 ^ session.zoom_step
    end
  end
  local out, into = find_named(frame, "lb-merge-zoom-out")[1], find_named(frame, "lb-merge-zoom-in")[1]
  if out then
    out.enabled = session.zoom_step > 0
  end
  if into then
    into.enabled = session.zoom_step < (session.max_step or 4)
  end
end

function gui.merge_part_close(player)
  local frame = player.gui.screen[PART]
  if frame then
    storage.lb.merge_part_location = storage.lb.merge_part_location or {}
    storage.lb.merge_part_location[player.index] = frame.location
  end
  local alt = storage.lb.merge_part_alt
  if alt and alt[player.index] ~= nil then
    player.game_view_settings.show_entity_info = alt[player.index]
    alt[player.index] = nil
  end
  destroy(player, PART)
  if storage.lb.merge_part then
    storage.lb.merge_part[player.index] = nil
  end
  preview.clear(player)
end

-- (made below: named here, so the function that follows calls it and not a global of the same name, which is nil)
local go_to

-- Applies the choices; with `advance`, the next conflict opens afterwards. Returns true when it did.
function gui.merge_part_apply(player, advance)
  local session = storage.lb.merge_part and storage.lb.merge_part[player.index]
  local following
  if session and advance then
    following = neighbour(session, 1)
  end
  if session then
    -- (the map drawn again once, below)
    local _, failed = conflicts.resolve_choices(session.instance, session.choices)
    -- (a choice that could not be carried out says why, instead of nothing happening)
    for _, result in ipairs(failed) do
      shared.print(player, { "lb." .. (result.key or "msg-could-not-build"), result.detail or "" }, "error")
    end
  end
  gui.merge_part_close(player)
  map.refresh()
  gui.refresh_open()
  if following then
    go_to(player, following)
    gui.build_merge_part(player, following.instance, following.item.element_id)
    return player.gui.screen[PART] ~= nil
  end
  return false
end

-- The view on the map goes to a conflict's place, as the window steps to it (not from the editor: the view stays in the editing area). Going there
-- closes what the game has open, so the window is built after.
function go_to(player, entry)
  local instance = instances.get(entry.instance)
  local states = entry.item and entry.item.states
  local where = states and (states.mine or states.design or states.base)
  if instance and where and where.position and not shared.lab.open_for(player) then
    pcall(shared.look_at, player, where.position, game.surfaces[instance.surface_index], true)
  end
end

-- Steps to the next or the previous conflict without applying the choices made here.
function gui.merge_part_step(player, step)
  local session = storage.lb.merge_part and storage.lb.merge_part[player.index]
  local entry = session and neighbour(session, step)
  if entry then
    go_to(player, entry)
    gui.build_merge_part(player, entry.instance, entry.item.element_id)
  end
end

shared.MERGE_PART = PART
