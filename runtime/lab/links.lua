local perf = require("runtime.base.perf")
local hits = require("runtime.gui.hits")
local shared = require("runtime.lab.shared")
local library, expand, lab, state_root = shared.library, shared.expand, shared.lab, shared.state_root
local surface = shared.surface

function lab.pending_link_count(player)
  local open = state_root().open[player.index]
  return open and open.links and #open.links or 0
end

-- The child designs waiting to be added on Save, in the order they were placed.
function lab.pending_links(player)
  local open = state_root().open[player.index]
  return open and open.links or {}
end

-- Takes the real parts of a link out of the editing area (they were built from the child, nobody made them).
local function remove_child_parts(open, key)
  for unit, entry in pairs(open.child_units or {}) do
    if entry.key == key then
      if entry.entity.valid then
        -- (a drill takes the ore that was laid for it with it)
        shared.supply.drill_removed(entry.entity)
        entry.entity.destroy()
      end
      open.child_units[unit] = nil
    end
  end
end

lab.remove_child_parts = remove_child_parts

-- Lets go of a link's parts without removing them: they are the design's own from now on.
local function forget_child_parts(open, key)
  for unit, entry in pairs(open.child_units or {}) do
    if entry.key == key then
      open.child_units[unit] = nil
    end
  end
end

-- The parts a child design's link would stand for in the editing area, or nil when it cannot be expanded.
local function link_elements(open, link, definitions)
  local ok, elements = pcall(expand.instance_elements, definitions, link.definition, {
    position = { x = open.origin.x + link.position.x, y = open.origin.y + link.position.y },
    rotation = link.rotation or 0,
    mirror = link.mirror or nil,
  })
  return ok and elements or nil
end

-- A saved link as it stands in this edit: one cut and pasted (see lab.adopt_pasted_child) stands where it was pasted, turned as it was pasted.
local function moved_link(open, link_id, link)
  local moved = open.link_moves and open.link_moves[link_id]
  if not (moved and link) then
    return link
  end
  local copy = {}
  for key, value in pairs(link) do
    copy[key] = value
  end
  copy.position = { x = moved.x, y = moved.y }
  copy.rotation = moved.rotation or link.rotation
  if moved.mirror ~= nil then
    copy.mirror = moved.mirror or nil
  end
  copy.loop = moved.loop or link.loop
  return copy
end

lab.moved_link = moved_link

-- A link's key ("p:<waiting link>" or "s:<saved link>", see lab.track_child): its kind ("p" or "s"), its id, and the reference that names it.
local function ref_of(key)
  local kind, id = string.match(key, "^(%a):(.+)$")
  return kind, id, kind == "p" and { pending = tonumber(id) } or { link = id }
end

-- The newest step of the player's undo queue, when it built in the editor (the paste a blueprint inside came from), is tagged with the
-- link: undoing it removes the link with its parts.
function lab.tag_undo(player, link_id)
  local ok = pcall(function()
    local stack = player.undo_redo_stack
    if stack.get_undo_item_count() == 0 then
      return
    end
    -- (the step names no surface: the paste is the newest step, and it built only, with the player in the editor)
    if not (player.surface and player.surface.valid and player.surface.name == surface().name) then
      return
    end
    local actions = stack.get_undo_item(1)
    if #actions == 0 then
      return
    end
    for _, action in ipairs(actions) do
      if action.type ~= "built-entity" then
        return
      end
    end
    for index = 1, #actions do
      local before = stack.get_undo_tag(1, index, "lb-links") or {}
      if type(before) ~= "table" then
        before = {}
      end
      before[#before + 1] = link_id
      stack.set_undo_tag(1, index, "lb-links", before)
    end
  end)
  return ok
end

-- Drops one waiting child before Save, so a child placed by mistake can be undone. `quiet` when the removal is not the player's to take back
-- with Ctrl+Z (see lab.note_removed_link): the undo of its paste itself, or a loop laid again.
function lab.remove_pending_link(player, link_id, quiet)
  local open = state_root().open[player.index]
  if not (open and open.links) then
    return false
  end
  local index
  for position, candidate in ipairs(open.links) do
    if candidate.id == link_id then
      index = position
      break
    end
  end
  if not index then
    return false
  end
  local link = open.links[index]
  table.remove(open.links, index)
  open.dropped_links = open.dropped_links or {}
  open.dropped_links["p:" .. link.id] = link
  if not quiet then
    lab.note_removed_link(player, "p:" .. link.id)
  end
  remove_child_parts(open, "p:" .. link.id)
  -- The child's ghosts placed when it was added are removed with it. Only ghosts are removed:
  -- a real building the player placed there stays.
  local lab_surface = surface()
  local elements = link_elements(open, link, library.read_all())
  local kept = 0
  for _, element_state in pairs(elements or {}) do
    for _, found in ipairs(lab_surface.find_entities_filtered({ position = element_state.position, radius = 0.5, type = "resource", invert = true })) do
      if found.type == "entity-ghost" then
        found.destroy()
      elseif found.type ~= "character" then
        -- A building the player already placed from that design is kept: it stays a part of this design.
        kept = kept + 1
      end
    end
  end
  if kept > 0 and player and player.print then
    player.print({ "", { "lb.prefix" }, " ", { "lb.msg-kept-built" } })
  end
  return true
end

-- Takes a saved child out of the design being edited. The change is made on Save; its plan in the
-- editing area is removed at once. A building the player already placed from it stays. `quiet` as for lab.remove_pending_link.
function lab.remove_saved_link(player, link_id, quiet)
  local open = state_root().open[player.index]
  local definition = open and library.read(open.definition)
  local link = definition and definition.children[link_id]
  if not link or open.removed[link_id] then
    return false
  end
  open.removed[link_id] = true
  if not quiet then
    lab.note_removed_link(player, "s:" .. link_id)
  end
  remove_child_parts(open, "s:" .. link_id)
  local elements = link_elements(open, moved_link(open, link_id, link), library.read_all())
  local lab_surface = surface()
  for _, element_state in pairs(elements or {}) do
    for _, found in ipairs(lab_surface.find_entities_filtered({ position = element_state.position, radius = 0.5, type = "resource", invert = true })) do
      if found.type == "entity-ghost" then
        found.destroy()
      end
    end
  end
  return true
end

-- A child design whose parts are all gone from the editing area is not inside this design any more: its
-- link is dropped. Returns true when a link was dropped.
function lab.prune_links(player)
  local stage = perf.stages("pruning links")
  local open = state_root().open[player.index]
  if not (open and open.origin) then
    return false
  end
  -- Nothing to look at when the design has no designs inside it and none were added in this edit (this ran twice a second and, with every
  -- definition copied by read_all, took tens of milliseconds on a large design).
  local first = library.peek(open.definition)
  if #(open.links or {}) == 0 and next(first and first.children or {}) == nil then
    return false
  end
  stage("first look")
  local lab_surface = surface()
  -- Looked at again when the number of parts changed (a part of a design inside was removed, say) and now and then; not twice a second (with
  -- designs inside it took tens of milliseconds each time).
  local _, area = lab.editing_area(player)
  if area then
    -- (not the invisible entities under the buttons of the boxes, which come and go as the boxes are drawn again: a part removed and a button drawn in
    -- the same moment left the count as it was, and the link of a design inside whose parts were all gone stayed)
    -- (nor the hidden ore under the floor, see supply.FLOOR_ORE)
    local box = { { area.left_top.x, area.left_top.y }, { area.right_bottom.x, area.right_bottom.y } }
    local count = lab_surface.count_entities_filtered({ area = box, type = "resource", invert = true })
      - lab_surface.count_entities_filtered({ area = box, name = hits.NAMES })
    if count == open.prune_count and game.tick < (open.prune_tick or 0) + 3000 then
      return false
    end
    open.prune_count, open.prune_tick = count, game.tick
  end
  local definitions = library.peek_all()
  stage("read_all")
  local function any_left(link, key)
    for _ in pairs(lab.child_parts_of(open, key)) do
      return true
    end
    local elements = link_elements(open, link, definitions)
    if not elements or next(elements) == nil then
      return true -- nothing to compare with: left alone
    end
    -- (one search over the area the parts take, and each part looked up in what it found by name and place: a search for each part, in a large
    -- design inside, held the tick up)
    local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
    for _, element_state in pairs(elements) do
      local p = element_state.position
      left, top, right, bottom = math.min(left, p.x), math.min(top, p.y), math.max(right, p.x), math.max(bottom, p.y)
    end
    -- (by name and half tile: parts stand on the half-tile grid, and one within half a tile of its place counts, as the search by radius did)
    local function key(name, x, y)
      return name .. "@" .. math.floor(x * 2 + 0.5) .. "," .. math.floor(y * 2 + 0.5)
    end
    local standing = {}
    for _, found in ipairs(lab_surface.find_entities_filtered({ area = { { left - 1, top - 1 }, { right + 1, bottom + 1 } }, type = "resource", invert = true })) do
      local name = found.type == "entity-ghost" and found.ghost_name or found.name
      standing[key(name, found.position.x, found.position.y)] = true
    end
    for _, element_state in pairs(elements) do
      local p = element_state.position
      for dx = -0.5, 0.5, 0.5 do
        for dy = -0.5, 0.5, 0.5 do
          if standing[key(element_state.name, p.x + dx, p.y + dy)] then
            return true
          end
        end
      end
    end
    return false
  end
  local dropped = false
  open.seen_links = open.seen_links or {}
  for _, link in ipairs({ table.unpack(open.links or {}) }) do
    local key = "pending" .. link.id
    if any_left(link, "p:" .. link.id) then
      open.seen_links[key] = true
    elseif open.seen_links[key] then
      -- It had parts in the editing area and they are all gone now. (A child that never got any, because
      -- the ground would not take them, is left alone.)
      for position, candidate in ipairs(open.links) do
        if candidate.id == link.id then
          table.remove(open.links, position)
          -- (Kept, in case the parts come back: a cut design inside is pasted again.)
          open.dropped_links = open.dropped_links or {}
          open.dropped_links["p:" .. link.id] = candidate
          break
        end
      end
      dropped = true
    end
  end
  stage("pending links")
  local definition = library.peek(open.definition)
  for link_id, link in pairs(definition and definition.children or {}) do
    if not open.removed[link_id] then
      if any_left(moved_link(open, link_id, link), "s:" .. link_id) then
        open.seen_links["saved" .. link_id] = true
      elseif open.seen_links["saved" .. link_id] then
        open.removed[link_id] = true
        dropped = true
      end
    end
  end
  if dropped then
    open.dirty = true
  end
  return dropped
end

-- ---------------------------------------------------------------------------------------------------------------------
-- Taking back the removal of a design inside (Ctrl+Z)

-- A design inside lost parts or its link (Alt+D over it, the planner, its Remove button): remembered by the link's key, in one group for
-- everything removed in the same moment, so Ctrl+Z gives the design back as it was, with its place and what it was given.
-- The groups are each player's own (open.removals[player index]): players in one edit share the session, but each Ctrl+Z is one player's, and
-- takes back what that player removed, not what another did meanwhile.
local function removal_groups(open, player, make)
  -- (the one list of the whole session that saves from before had: it could not tell whose a removal was, so it is let go)
  open.removal_groups = nil
  if make then
    open.removals = open.removals or {}
    open.removals[player.index] = open.removals[player.index] or {}
  end
  return open.removals and open.removals[player.index]
end

function lab.note_removed_link(player, key)
  local open = state_root().open[player.index]
  if not (open and key) then
    return
  end
  local groups = removal_groups(open, player, true)
  local last = groups[#groups]
  if not last or game.tick - last.tick > 2 then
    last = { tick = game.tick, keys = {}, seen = {} }
    groups[#groups + 1] = last
  end
  if not last.seen[key] then
    last.seen[key] = true
    last.keys[#last.keys + 1] = key
  end
end

-- What the player builds or mines in the editing area is what the game's own undo takes back next, so earlier removals are forgotten. So too
-- when the mod puts a step of its own in the player's undo queue (see gui_shared's queue_undo): the next Ctrl+Z takes that step back, and must
-- not also bring back a design inside removed before it.
function lab.forget_removed_links(player)
  local open = state_root().open[player.index]
  if open and open.removals then
    open.removals[player.index] = nil
  end
end

-- Takes back the last removal of designs inside: the links come back (a waiting one from where it was dropped, a saved one by not removing it) and
-- their parts are drawn again with the values they are given. Returns how many designs inside came back.
function lab.undo_removed_links(player)
  local open = state_root().open[player.index]
  local groups = open and removal_groups(open, player)
  local group = groups and table.remove(groups)
  if not group then
    return 0
  end
  return lab.restore_links(player, group.keys, group.moved_from)
end

-- Brings the designs inside with these keys back (see above); what was taken out of the design with its buildings kept (the button on the box) has
-- its own parts taken away first. `moved_from` (by key) is where a design inside cut and then pasted elsewhere stood before the paste (see
-- lab.adopt_pasted_child): it goes back there, not where it was pasted.
function lab.restore_links(player, keys, moved_from)
  local open = state_root().open[player.index]
  if not open then
    return 0
  end
  local back = 0
  for _, key in ipairs(keys) do
    for _, part in ipairs(open.detached_parts and open.detached_parts[key] or {}) do
      for _, found in ipairs(surface().find_entities_filtered({ position = { part.x, part.y }, radius = 0.5, name = part.name })) do
        shared.supply.drill_removed(found)
        found.destroy()
      end
    end
    if open.detached_parts then
      open.detached_parts[key] = nil
    end
    local kind, id, ref = ref_of(key)
    local restored = false
    if kind == "p" then
      local present = false
      for _, link in ipairs(open.links or {}) do
        present = present or link.id == tonumber(id)
      end
      if not present and open.dropped_links and open.dropped_links[key] then
        open.links = open.links or {}
        open.links[#open.links + 1] = open.dropped_links[key]
        open.dropped_links[key] = nil
        present = true
      end
      restored = present
    elseif open.removed and open.removed[id] then
      open.removed[id] = nil
      restored = true
    else
      restored = open.removed ~= nil
    end
    local before = restored and moved_from and moved_from[key]
    if before and kind == "p" then
      for _, link in ipairs(open.links or {}) do
        if link.id == tonumber(id) then
          link.position, link.rotation, link.mirror, link.loop = before.position, before.rotation, before.mirror, before.loop
        end
      end
    elseif before then
      -- (a saved one: its move of this paste is taken back, to the one before it if it had been moved already)
      open.link_moves = open.link_moves or {}
      open.link_moves[id] = before.link_move
    end
    local fields = restored and lab.link_fields(player, ref)
    if fields and fields.position then
      -- Whatever of it still stands goes, and the whole design is drawn again where it was, with what it is given now.
      remove_child_parts(open, key)
      local overrides = lab.link_overrides(player, fields.data)
      lab.draw_child_plan(player, fields.definition, { x = open.origin.x + fields.position.x, y = open.origin.y + fields.position.y },
        fields.rotation or 0, key, overrides, fields.data and fields.data.part_overrides, fields.mirror)
      open.child_values = open.child_values or {}
      open.child_values[key] = lab.child_values_key(overrides)
      open.seen_links = open.seen_links or {}
      open.seen_links[(kind == "p" and "pending" or "saved") .. id] = true
      back = back + 1
    end
  end
  if back > 0 then
    open.dirty = true
  end
  return back
end

-- ---------------------------------------------------------------------------------------------------------------------
-- Cutting and pasting a design inside

-- Copying or cutting parts of a design inside: the blueprint remembers which link each part belongs to and where it stood,
-- and whether the whole link was taken. `mapping` is the blueprint's entity numbers to the entities they came from.
function lab.tag_copied_children(player, stack, mapping)
  local open = state_root().open[player.index]
  if not (open and open.origin and stack and mapping) then
    return 0
  end
  if mapping.get then
    mapping = mapping.get()
  end
  local taken = {}
  for _, entity in pairs(mapping) do
    local entry = entity.valid and entity.unit_number and open.child_units and open.child_units[entity.unit_number]
    if entry then
      taken[entry.key] = (taken[entry.key] or 0) + 1
    end
  end
  -- (how many parts each design inside has, counted once: looking through all of them for every copied part took seconds for a large copy)
  local totals = {}
  for _, other in pairs(open.child_units or {}) do
    if other.entity.valid then
      totals[other.key] = (totals[other.key] or 0) + 1
    end
  end
  -- A design inside that is one of a loop (or grid) of copies: the copy is the loop again when every copy of it was taken whole.
  local loop_of, loops = {}, {}
  for key in pairs(taken) do
    local _, _, ref = ref_of(key)
    local fields = lab.link_fields(player, ref)
    local loop = fields and fields.loop
    if loop then
      local group = loop.grid and ("g" .. loop.grid.id) or loop.id
      loop_of[key] = { id = loop.id, group = group }
      if not loops[group] then
        local members = loop.grid and lab.grid_members_of(player, loop.grid.id) or lab.loop_members_of(player, loop.id)
        loops[group] = { total = #members, whole = 0 }
      end
      if taken[key] == (totals[key] or 0) then
        loops[group].whole = loops[group].whole + 1
      end
    end
  end
  local tagged = 0
  for index, entity in pairs(mapping) do
    local entry = entity.valid and entity.unit_number and open.child_units and open.child_units[entity.unit_number]
    if entry then
      local total = totals[entry.key] or 0
      local tags = { lb_link = entry.key, lb_unit = entity.unit_number, lb_full = taken[entry.key] == total,
        lb_x = entity.position.x - open.origin.x, lb_y = entity.position.y - open.origin.y }
      local looped = loop_of[entry.key]
      if looped then
        tags.lb_loop = looped.id
        tags.lb_loop_full = loops[looped.group].whole == loops[looped.group].total
      end
      stack.set_blueprint_entity_tags(index, tags)
      tagged = tagged + 1
    end
  end
  return tagged
end

-- The way a blueprint pasted just now was turned, in quarter turns, and whether it was flipped (see lab.pre_build). Flipped both ways is a half
-- turn, not a flip.
local function paste_turn(player, tick)
  local paste = storage.lb.pastes and storage.lb.pastes[player.index]
  if not (paste and tick - paste.tick <= 2) then
    return 0, false
  end
  local turns = math.floor((paste.direction or 0) / 4)
  local flipped = false
  if paste.flip_horizontal and paste.flip_vertical then
    turns = turns + 2
  elseif paste.flip_horizontal then
    flipped = true
  elseif paste.flip_vertical then
    -- (top to bottom is left to right and a half turn, see expand.transform_position)
    flipped, turns = true, turns + 2
  end
  return turns % 4, flipped
end

-- A loop (or grid) of copies of a design inside turned with the paste: its copies go on along the turned way (the turn is clockwise, as east to
-- south). Gives a copy; the loop itself is left as it is.
local LOOP_WAYS = { "east", "south", "west", "north" }
local LOOP_WAY_INDEX = { east = 1, south = 2, west = 3, north = 4 }
local MIRRORED_WAY = { east = "west", west = "east" }
local function turned_loop(loop, turns, flipped)
  if not loop or (turns == 0 and not flipped) then
    return loop
  end
  local copy = lab.copy_value(loop)
  local function turn(way)
    -- (flipped left to right first, then turned, as the paste was)
    if flipped then
      way = MIRRORED_WAY[way] or way
    end
    local index = LOOP_WAY_INDEX[way]
    return index and LOOP_WAYS[(index - 1 + turns) % 4 + 1] or way
  end
  copy.direction = turn(copy.direction)
  if copy.grid then
    copy.grid.direction = turn(copy.grid.direction)
  end
  return copy
end

-- A part pasted in the editing area that was copied from a design inside: when the whole design was cut, it is that
-- design again, moved (its place, values and conditions stay); when it was copied whole, a copy of the link is made.
-- The design inside is turned as the blueprint was when it was pasted. Returns what was done: "moved", "copied", "refused" (no longer given: a flipped paste flips the design inside; see
-- below), or nil.
function lab.adopt_pasted_child(player, entity, tags, tick)
  local open = state_root().open[player.index]
  if not (open and open.origin and tags and tags.lb_link and tags.lb_full and entity and entity.valid and entity.type ~= "entity-ghost") then
    return nil
  end
  local key = tags.lb_link
  open.paste_links = open.paste_links or {}
  local record = open.paste_links[key]
  if not record or tick - record.tick > 2 then
    record = nil
    local original = open.child_units and open.child_units[tags.lb_unit]
    local copy = original ~= nil and original.entity.valid
    local kind, id, ref = ref_of(key)
    if not copy and #lab.child_parts_of(open, key) > 0 then
      return nil -- some of the original is still there: not a whole cut
    end
    local turns, flipped = paste_turn(player, tick)
    do
      -- A link dropped between the cut and the paste (its parts were gone) comes back.
      if not lab.link_fields(player, ref) then
        if kind == "p" and open.dropped_links and open.dropped_links[key] then
          open.links = open.links or {}
          open.links[#open.links + 1] = open.dropped_links[key]
          open.dropped_links[key] = nil
        elseif kind == "s" and open.removed[id] then
          open.removed[id] = nil
        end
      end
      local fields = lab.link_fields(player, ref)
      if not fields then
        return nil
      end
      -- Where the link stands now, how it is turned and whether it is flipped. The blueprint was flipped (left to right) or not, then turned `turns`
      -- quarter turns about some point, then moved: a part that stood at `was` is now at `now`, so every point p of the old place is now at
      -- now + turn(flip(p - was)), the link's place too, and the link is turned and flipped with it as a design inside is in a placement turned and
      -- flipped so (see expand.child_transform).
      local was = { x = tags.lb_x, y = tags.lb_y }
      local now = { x = entity.position.x - open.origin.x, y = entity.position.y - open.origin.y }
      local offset = expand.transform_position({ x = fields.position.x - was.x, y = fields.position.y - was.y },
        { rotation = turns, mirror = flipped })
      local position = { x = now.x + offset.x, y = now.y + offset.y }
      local placed = expand.child_transform({ position = { x = 0, y = 0 }, rotation = fields.rotation or 0, mirror = fields.mirror },
        { position = { x = 0, y = 0 }, rotation = turns, mirror = flipped })
      local rotation, mirror = placed.rotation, placed.mirror or nil
      if copy then
        -- A copy of the link: another design inside with the same values, laid where the parts were pasted.
        if not lab.add_pending_link(player, fields.definition, position.x, position.y, rotation, mirror) then
          return nil
        end
        local added = open.links[#open.links]
        added.params, added.when, added.design_param = lab.copy_value(fields.data.params), lab.copy_value(fields.data.when),
          fields.data.design_param
        -- (a loop copied whole is a loop again: its copies are one new loop, laid as the first was, with the same count and step)
        if tags.lb_loop and tags.lb_loop_full and fields.loop then
          open.paste_loops = open.paste_loops or {}
          local function fresh(key, prefix)
            local made = open.paste_loops[key]
            if not made or tick - made.tick > 2 then
              storage.lb.loop_counter = (storage.lb.loop_counter or 0) + 1
              made = { id = prefix .. storage.lb.loop_counter }
              open.paste_loops[key] = made
            end
            made.tick = tick
            return made.id
          end
          local loop = lab.copy_value(fields.loop)
          loop.id = fresh("l" .. fields.loop.id, "loop")
          if loop.grid then
            loop.grid.id = fresh("g" .. fields.loop.grid.id, "grid")
          end
          added.loop = turned_loop(loop, turns, flipped)
        end
        record = { tick = tick, key = "p:" .. added.id, kind = "copied" }
      else
        -- (where it stood before this paste is kept with the removal of the cut, so Ctrl+Z puts it back there: see lab.restore_links)
        local before
        if kind == "p" then
          before = { position = fields.data.position, rotation = fields.data.rotation, mirror = fields.data.mirror, loop = fields.data.loop }
          fields.data.position, fields.data.rotation, fields.data.mirror = position, rotation, mirror
          fields.data.loop = turned_loop(fields.data.loop, turns, flipped)
        else
          open.link_moves = open.link_moves or {}
          before = { link_move = open.link_moves[id] }
          open.link_moves[id] = { x = position.x, y = position.y, rotation = rotation, mirror = mirror or false,
            loop = turned_loop(fields.loop, turns, flipped) }
        end
        local groups = removal_groups(open, player)
        for index = #(groups or {}), 1, -1 do
          local group = groups[index]
          if group.seen[key] then
            group.moved_from = group.moved_from or {}
            group.moved_from[key] = group.moved_from[key] or before
            break
          end
        end
        open.dirty = true
        record = { tick = tick, key = key, kind = "moved" }
      end
      open.paste_links[key] = record
    end
  end
  if record.kind == "refused" then
    -- (each of its pasted parts is taken away again as it is built; a design inside that was cut comes back with Ctrl+Z, see
    -- lab.undo_removed_links)
    shared.supply.drill_removed(entity)
    entity.destroy()
    return record.kind
  end
  lab.track_child(open, entity, record.key)
  return record.kind
end

-- Takes a child out of the design but keeps its buildings: they become this design's own parts. The change
-- is made on Save. `pending` is true for a child added in this session.
function lab.detach_link(player, link_id, pending_id)
  local open = state_root().open[player.index]
  if not open then
    return false
  end
  local link
  if pending_id then
    for position, candidate in ipairs(open.links or {}) do
      if candidate.id == pending_id then
        link = candidate
        table.remove(open.links, position)
        -- (kept, so that taking it back can bring the link back)
        open.dropped_links = open.dropped_links or {}
        open.dropped_links["p:" .. pending_id] = candidate
        break
      end
    end
  else
    local definition = library.read(open.definition)
    link = definition and moved_link(open, link_id, definition.children[link_id])
    if link and not open.removed[link_id] then
      open.removed[link_id] = true
    else
      link = nil
    end
  end
  if not link then
    return false
  end
  -- The child's parts stay, now as this design's own: they are no longer remembered as the child's.
  forget_child_parts(open, pending_id and ("p:" .. pending_id) or ("s:" .. link_id))
  local elements = link_elements(open, link, library.read_all())
  local lab_surface = surface()
  -- (the parts that became this design's own, so that taking it back can take them away again before the design inside is drawn)
  local own = {}
  for _, element_state in pairs(elements or {}) do
    for _, found in ipairs(lab_surface.find_entities_filtered({ position = element_state.position, radius = 0.5,
        type = "entity-ghost" })) do
      if found.ghost_name == element_state.name then
        own[#own + 1] = { name = element_state.name, x = found.position.x, y = found.position.y }
        lab.make_real(found)
      end
    end
  end
  open.detached_parts = open.detached_parts or {}
  open.detached_parts[pending_id and ("p:" .. pending_id) or ("s:" .. link_id)] = own
  open.dirty = true
  return true
end

-- The saved children still in the design after this edit's removals, as {id, link}.
function lab.live_children(player)
  local open = state_root().open[player.index]
  local definition = open and library.read(open.definition)
  local list = {}
  for link_id, link in pairs(definition and definition.children or {}) do
    if not (open.removed and open.removed[link_id]) then
      list[#list + 1] = { id = link_id, link = link }
    end
  end
  table.sort(list, function(a, b) return a.id < b.id end)
  return list
end
