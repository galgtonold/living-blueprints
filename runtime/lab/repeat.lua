local shared = require("runtime.lab.shared")
local library, sync, expand, lab, state_root = shared.library, shared.sync, shared.expand, shared.lab, shared.state_root
local size_at, grow_area, inside_outline, SURFACE_NAME = shared.size_at, shared.grow_area, shared.inside_outline, shared.SURFACE_NAME

local DIRECTIONS = {
  east = { x = 1, y = 0 }, south = { x = 0, y = 1 }, west = { x = -1, y = 0 }, north = { x = 0, y = -1 },
}
lab.REPEAT_DIRECTIONS = { "east", "south", "west", "north" }
local ROW_DIRECTION = { east = "south", south = "west", west = "north", north = "east" }

-- The link a reference names: a saved child of the open design ({ link = id }) or one waiting to be saved
-- ({ pending = id }). Returns it with the part of the design it is in.
local function find_link(open, ref)
  if ref.pending then
    for _, candidate in ipairs(open.links or {}) do
      if candidate.id == ref.pending then
        return candidate
      end
    end
    return nil
  end
  local definition = library.read(open.definition)
  local link = definition and definition.children[ref.link]
  if link and not (open.removed and open.removed[ref.link]) then
    return link
  end
  return nil
end

-- The links, saved and waiting ones, whose loop `belongs(loop)` says are of it, as references (not sorted).
local function members_where(open, belongs)
  local members = {}
  local definition = library.read(open.definition)
  for link_id, link in pairs(definition and definition.children or {}) do
    if link.loop and belongs(link.loop) and not (open.removed and open.removed[link_id]) then
      members[#members + 1] = { ref = { link = link_id }, link = link }
    end
  end
  for _, link in ipairs(open.links or {}) do
    if link.loop and belongs(link.loop) then
      members[#members + 1] = { ref = { pending = link.id }, link = link }
    end
  end
  return members
end

-- The links of one loop (the copies of a repeated child), saved and waiting ones, as references in order.
local function loop_members(open, loop_id)
  local members = members_where(open, function(loop)
    return loop.id == loop_id
  end)
  table.sort(members, function(a, b)
    return a.link.loop.index < b.link.loop.index
  end)
  return members
end

-- The links of a grid of copies (rows of a loop, one under the other): all the rows, in order.
local function grid_members(open, grid_id)
  local members = members_where(open, function(loop)
    return loop.grid and loop.grid.id == grid_id
  end)
  table.sort(members, function(a, b)
    if a.link.loop.grid.row ~= b.link.loop.grid.row then
      return a.link.loop.grid.row < b.link.loop.grid.row
    end
    return a.link.loop.index < b.link.loop.index
  end)
  return members
end

lab.grid_members_of = function(player, grid_id)
  local open = state_root().open[player.index]
  return open and grid_members(open, grid_id) or {}
end
lab.loop_members_of = function(player, loop_id)
  local open = state_root().open[player.index]
  return open and loop_members(open, loop_id) or {}
end

-- The loop a link belongs to, as { id, count, direction, gap }, or nil for a link that stands alone.
function lab.loop_of(player, ref)
  local open = state_root().open[player.index]
  local link = open and find_link(open, ref)
  -- (a saved one cut and pasted turned goes on the turned way, see lab.adopt_pasted_child)
  local moved = link and ref.link and open.link_moves and open.link_moves[ref.link]
  return moved and moved.loop or (link and link.loop) or nil
end

-- Makes a child design a loop: `count` copies of it in a row, each one further along `direction`, with `gap`
-- tiles between them. The link the reference names is the first copy; the loop it was already part of is laid
-- again. The editing area grows with the row. Returns the number of copies, or 0 when nothing could be done.
function lab.set_loop(player, ref, direction, count, gap, rows, row_gap, row_direction, count_param, rows_param)
  local open = state_root().open[player.index]
  local step_direction = DIRECTIONS[direction]
  local base = open and step_direction and find_link(open, ref)
  if not base then
    return 0
  end
  local child_id, rotation, mirror = base.definition, base.rotation or 0, base.mirror or nil
  local left, top, right, bottom = lab.extent(child_id)
  if not left then
    return 0
  end
  local loop_id = base.loop and base.loop.id
  local old_grid = base.loop and base.loop.grid and base.loop.grid.id
  -- (a grid is laid again whole: every row of it goes, and is made again from the first copy of the first row)
  local old_members = old_grid and grid_members(open, old_grid) or (loop_id and loop_members(open, loop_id)) or nil
  if old_grid and old_members[1] then
    loop_id = old_members[1].link.loop.id
  end
  local first, first_ref = base, ref
  if loop_id then
    -- The first copy of the loop is the one the row starts from, whichever copy was named.
    local member = (old_members or loop_members(open, loop_id))[1]
    first, first_ref = member.link, member.ref
  end
  -- (a saved design inside cut and pasted in this edit stands where it was pasted, not where it was saved: the row starts there)
  local moved = first_ref and first_ref.link and open.link_moves and open.link_moves[first_ref.link]
  local start = moved and { x = moved.x, y = moved.y } or { x = first.position.x, y = first.position.y }
  -- (turned as it was pasted, too)
  if moved and moved.rotation then
    rotation = moved.rotation
  end
  if moved and moved.mirror ~= nil then
    mirror = moved.mirror or nil
  end
  -- A loop laid again keeps what the parameters say about it: its count, its conditions and what its copies take from them
  -- (for a saved loop, what was chosen in this session).
  local deep = lab.copy_value
  local carry
  local carried = lab.link_fields(player, old_members and old_members[1].ref or ref)
  if carried then
    carry = { params = deep(carried.data.params), when = deep(carried.data.when), design_param = carried.data.design_param,
      -- (and what the design containing it changed of its parts, the same in every copy)
      part_overrides = deep(carried.data.part_overrides),
      count_param = carried.ref.pending and carried.loop and carried.loop.count_param or carried.data.count_param }
  end
  local loop_count_param = carry and carry.count_param
  -- (what the dialog chose: a number parameter for the count, or false for a fixed number; nil leaves what the loop had)
  if count_param ~= nil then
    loop_count_param = count_param or nil
  end
  -- The existing copies go; the row is laid again from the first one's place. (Not as removals Ctrl+Z gives back, see lab.note_removed_link:
  -- the loop laid again is taken back as a whole, by the step the dialog puts in the undo queue.)
  local members = old_members or { { ref = ref, link = base } }
  for _, member in ipairs(members) do
    if member.ref.pending then
      lab.remove_pending_link(player, member.ref.pending, true)
    else
      lab.remove_saved_link(player, member.ref.link, true)
    end
  end
  if not loop_id then
    storage.lb.loop_counter = (storage.lb.loop_counter or 0) + 1
    loop_id = "loop" .. storage.lb.loop_counter
  end
  count = math.max(1, math.min(count, 500))
  rows = math.max(1, math.min(rows or 1, 100))
  -- The copies are spaced by the extent of the design along the direction, turned like the first copy.
  local corners = {
    expand.transform_position({ x = left, y = top }, { rotation = rotation, mirror = mirror }),
    expand.transform_position({ x = right, y = bottom }, { rotation = rotation, mirror = mirror }),
  }
  local min_x, max_x = math.min(corners[1].x, corners[2].x), math.max(corners[1].x, corners[2].x)
  local min_y, max_y = math.min(corners[1].y, corners[2].y), math.max(corners[1].y, corners[2].y)
  -- (a design with a grid of snapping set is repeated a cell apart, as the game lays it when it is placed snapped: a cell smaller than the design lets
  -- copies fit into one another; turned a quarter, its cell is turned too)
  local snap = library.peek(child_id) and library.peek(child_id).snap
  local cell_x, cell_y
  if snap and (snap.x or 0) > 0 and (snap.y or 0) > 0 then
    cell_x, cell_y = snap.x, snap.y
    if rotation % 2 == 1 then
      cell_x, cell_y = cell_y, cell_x
    end
  end
  local function along(vector)
    if vector.x ~= 0 then
      return cell_x or math.ceil(max_x - min_x)
    end
    return cell_y or math.ceil(max_y - min_y)
  end
  local pitch = math.max(1, along(step_direction) + (gap or 0))
  -- The rows follow one another a quarter turn on from the direction of the copies (east: rows go south).
  -- (the one chosen, when it is across the direction of the copies; else the quarter turn on)
  local across = (direction == "east" or direction == "west") and { south = true, north = true } or { east = true, west = true }
  row_direction = (row_direction and across[row_direction]) and row_direction or ROW_DIRECTION[direction]
  local row_vector = DIRECTIONS[row_direction]
  local row_pitch = math.max(1, along(row_vector) + (row_gap or 0))
  local grid_id
  if rows > 1 then
    grid_id = old_grid
    if not grid_id then
      storage.lb.loop_counter = (storage.lb.loop_counter or 0) + 1
      grid_id = "grid" .. storage.lb.loop_counter
    end
  end
  local added, added_in_row, row_loops = 0, {}, {}
  local lab_surface = game.surfaces[SURFACE_NAME]
  -- The editing area grown once, as far as the last copy of the last row needs, right and down and left and up (grown for each copy, it was looked
  -- at hundreds of times in one tick).
  do
    local far_x, far_y, near_x, near_y = -math.huge, -math.huge, math.huge, math.huge
    for _, row in ipairs({ 0, rows - 1 }) do
      for _, copy in ipairs({ 0, count - 1 }) do
        local x = start.x + row_vector.x * row_pitch * row + step_direction.x * pitch * copy
        local y = start.y + row_vector.y * row_pitch * row + step_direction.y * pitch * copy
        far_x, far_y = math.max(far_x, x + max_x), math.max(far_y, y + max_y)
        near_x, near_y = math.min(near_x, x + min_x), math.min(near_y, y + min_y)
      end
    end
    local reach = math.max(far_x, far_y)
    if reach + 40 > size_at(open.origin) then
      grow_area(lab_surface, open.origin, reach + 40)
    end
    shared.grow_lead(lab_surface, open.origin, -near_x + 4, -near_y + 4)
  end
  local size, lead = size_at(open.origin), shared.lead_at(open.origin)
  for row = 0, rows - 1 do
    local this_loop = loop_id
    if row > 0 then
      storage.lb.loop_counter = (storage.lb.loop_counter or 0) + 1
      this_loop = "loop" .. storage.lb.loop_counter
    end
    row_loops[row] = this_loop
    added_in_row[row] = 0
    local row_start = { x = start.x + row_vector.x * row_pitch * row, y = start.y + row_vector.y * row_pitch * row }
    for copy = 0, count - 1 do
      local position = { x = row_start.x + step_direction.x * pitch * copy, y = row_start.y + step_direction.y * pitch * copy }
      -- (a copy past what the area could grow to, up to its limit, is not laid: the row stops there)
      if not inside_outline({ x = position.x + min_x, y = position.y + min_y }, size, lead)
          or not inside_outline({ x = position.x + max_x, y = position.y + max_y }, size, lead) then
        break
      end
      if lab.add_pending_link(player, child_id, position.x, position.y, rotation, mirror) then
        local link = open.links[#open.links]
        if carry then
          link.params, link.when, link.design_param = deep(carry.params), deep(carry.when), carry.design_param
          link.part_overrides = deep(carry.part_overrides)
        end
        link.loop = { id = this_loop, index = copy, count = count, direction = direction, gap = gap or 0,
          step = { x = step_direction.x * pitch, y = step_direction.y * pitch }, count_param = loop_count_param }
        if grid_id then
          link.loop.grid = { id = grid_id, rows = rows, row = row, gap = row_gap or 0, direction = row_direction,
            step = { x = row_vector.x * row_pitch, y = row_vector.y * row_pitch }, rows_param = rows_param or nil }
        end
        lab.draw_child_plan(player, child_id, { x = open.origin.x + position.x, y = open.origin.y + position.y }, rotation,
          "p:" .. link.id, nil, link.part_overrides, mirror)
        added = added + 1
        added_in_row[row] = added_in_row[row] + 1
      end
    end
  end
  -- A row that stopped short is one the loop's count does not describe: it says what was laid.
  -- A single copy is no loop: it is an ordinary sub-design again, with no "×1" anywhere.
  for row = 0, rows - 1 do
    for _, member in ipairs(loop_members(open, row_loops[row])) do
      if added <= 1 and rows == 1 and not loop_count_param then
        member.link.loop = nil
      else
        member.link.loop.count = added_in_row[row]
      end
    end
  end
  open.dirty = true
  -- The box around what is built is worked out again, now and when the copies are there.
  open.outline_tick, open.outline_recheck = 0, game.tick + 60
  return added
end

-- The repeats whose count (or rows) is a number parameter's are laid again when what it comes to changes: its value changed, or a formula it is
-- worked out by gives another (`values`: what the parameters are now, see lab.current_values). Returns how many were laid again.
local following = false
function lab.follow_loop_counts(player, values)
  local open = state_root().open[player.index]
  if following or not open then
    return 0
  end
  following = true
  local laid = 0
  local ok, failure = pcall(function()
    local seen = {}
    open.loop_followed = open.loop_followed or {}
    for _, member in ipairs(members_where(open, function() return true end)) do
      local loop = member.link.loop
      local key = loop.grid and ("grid:" .. tostring(loop.grid.id)) or ("loop:" .. tostring(loop.id))
      if not seen[key] and loop.index == 0 and (not loop.grid or loop.grid.row == 0) then
        seen[key] = true
        local fields = lab.link_fields(player, member.ref)
        local data = fields and fields.data or {}
        local count_param = member.ref.pending and loop.count_param or data.count_param
        local rows_param = loop.grid and (member.ref.pending and loop.grid.rows_param or data.rows_param)
        local count = count_param and tonumber(values[count_param])
        local rows = rows_param and tonumber(values[rows_param])
        local have_rows = loop.grid and loop.grid.rows or 1
        count = count and math.max(1, math.floor(count + 0.5))
        rows = rows and math.max(1, math.floor(rows + 0.5))
        local wanted = (count or loop.count) .. "x" .. (rows or have_rows)
        -- (a row the area could not hold all of has fewer: it is not laid again and again for the same value)
        if ((count and count ~= loop.count) or (rows and rows ~= have_rows)) and open.loop_followed[key] ~= wanted then
          open.loop_followed[key] = wanted
          lab.set_loop(player, member.ref, loop.direction, count or loop.count, loop.gap, rows or have_rows, loop.grid and loop.grid.gap or 0,
            loop.grid and loop.grid.direction, nil, nil)
          laid = laid + 1
        end
      end
    end
  end)
  following = false
  if not ok then
    error(failure)
  end
  return laid
end

-- Records a design placed in the lab as a child of the open design. Applied on Save only. `values`: what it is given for its parameters, where
-- that is not its default ({ [id] = value }).
function lab.add_pending_link(player, child_id, x, y, rotation, mirror, values)
  local open = state_root().open[player.index]
  if not open or child_id == open.definition then
    -- A design cannot contain itself, directly or otherwise.
    return false
  end
  open.links = open.links or {}
  -- A fixed id, so a Remove click always names the child it was drawn for, even after others were removed.
  open.link_counter = (open.link_counter or 0) + 1
  open.links[#open.links + 1] = { id = open.link_counter, definition = child_id,
    position = { x = x, y = y }, rotation = rotation % 4, mirror = mirror or nil }
  -- (It is drawn with the design's own defaults; see lab.refresh_children.)
  open.child_values = open.child_values or {}
  open.child_values["p:" .. open.link_counter] = ""
  if values and next(values) then
    local given = {}
    for id, value in pairs(values) do
      given[id] = { value = value }
    end
    open.links[#open.links].params = given
    open.child_values["p:" .. open.link_counter] = lab.child_values_key(values)
  end
  open.dirty = true
  -- A design taken into the hand from a design parameter (its "Place it"): the one placed is the one that parameter picks.
  local armed = open.arm_design
  if armed and armed.definition == child_id then
    open.links[#open.links].design_param = armed.param
    open.arm_design = nil
  end
  return true
end

-- True when some open edit is about to add this design as a child. Deleting it then would
-- make that edit impossible to save.
function lab.waiting_on(definition_id)
  for _, open in pairs(state_root().open) do
    for _, link in ipairs(open.links or {}) do
      if link.definition == definition_id then
        return true
      end
    end
  end
  return false
end

-- True while some player is editing the design. Such a design cannot be deleted or unlinked.
function lab.is_open(definition_id)
  for _, open in pairs(state_root().open) do
    if open.definition == definition_id then
      return true
    end
  end
  -- (and one being opened step by step: deleting it then left the opening without its design)
  for _, ctx in pairs(state_root().opening or {}) do
    if ctx.definition_id == definition_id then
      return true
    end
  end
  return false
end

-- True when another open edit is for a design that contains this one. Changing this design
-- under that edit would copy its parts into the container when it is saved.
function lab.container_open(definition_id)
  local definitions = library.peek_all()
  for _, open in pairs(state_root().open) do
    if open.definition ~= definition_id then
      if sync.depends_on(definitions, open.definition, definition_id) then
        return true
      end
      -- A child placed in that edit but not saved yet still holds this design's parts.
      for _, link in ipairs(open.links or {}) do
        if link.definition == definition_id or sync.depends_on(definitions, link.definition, definition_id) then
          return true
        end
      end
    end
  end
  return false
end

-- Unlimited items while editing: the item a build used is given back to the player.
function lab.refill(player_index, entity)
  if not (entity and entity.valid and state_root().open[player_index]) then
    return
  end
  local player = game.get_player(player_index)
  local items = entity.prototype.items_to_place_this
  if not (player and player.valid and items and items[1]) then
    return
  end
  local name = items[1].name
  local cursor = player.cursor_stack
  -- Only ever the hand: nothing made here may end up in an inventory.
  if cursor.valid_for_read and cursor.name == name then
    cursor.count = cursor.count + 1
  elseif not cursor.valid_for_read then
    cursor.set_stack({ name = name, count = 1 })
  end
end
