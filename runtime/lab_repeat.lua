local shared = require("runtime.lab_shared")
local library, sync, expand, lab, state_root = shared.library, shared.sync, shared.expand, shared.lab, shared.state_root
local size_at, grow_area, inside_outline, SURFACE_NAME = shared.size_at, shared.grow_area, shared.inside_outline, shared.SURFACE_NAME

local DIRECTIONS = {
  east = { x = 1, y = 0 }, south = { x = 0, y = 1 }, west = { x = -1, y = 0 }, north = { x = 0, y = -1 },
}
lab.REPEAT_DIRECTIONS = { "east", "south", "west", "north" }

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

-- The links of one loop (the copies of a repeated child), saved and waiting ones, as references in order.
local function loop_members(open, loop_id)
  local members = {}
  local definition = library.read(open.definition)
  for link_id, link in pairs(definition and definition.children or {}) do
    if link.loop and link.loop.id == loop_id and not (open.removed and open.removed[link_id]) then
      members[#members + 1] = { ref = { link = link_id }, link = link }
    end
  end
  for _, link in ipairs(open.links or {}) do
    if link.loop and link.loop.id == loop_id then
      members[#members + 1] = { ref = { pending = link.id }, link = link }
    end
  end
  table.sort(members, function(a, b)
    return a.link.loop.index < b.link.loop.index
  end)
  return members
end
lab.loop_members_of = function(player, loop_id)
  local open = state_root().open[player.index]
  return open and loop_members(open, loop_id) or {}
end

-- The loop a link belongs to, as { id, count, direction, gap }, or nil for a link that stands alone.
function lab.loop_of(player, ref)
  local open = state_root().open[player.index]
  local link = open and find_link(open, ref)
  return link and link.loop or nil
end

-- Makes a child design a loop: `count` copies of it in a row, each one further along `direction`, with `gap`
-- tiles between them. The link the reference names is the first copy; the loop it was already part of is laid
-- again. The editing area grows with the row. Returns the number of copies, or 0 when nothing could be done.
function lab.set_loop(player, ref, direction, count, gap)
  local open = state_root().open[player.index]
  local step_direction = DIRECTIONS[direction]
  local base = open and step_direction and find_link(open, ref)
  if not base then
    return 0
  end
  local child_id, rotation = base.definition, base.rotation or 0
  local left, top, right, bottom = lab.extent(child_id)
  if not left then
    return 0
  end
  local loop_id = base.loop and base.loop.id
  local first = base
  if loop_id then
    -- The first copy of the loop is the one the row starts from, whichever copy was named.
    first = loop_members(open, loop_id)[1].link
  end
  local start = { x = first.position.x, y = first.position.y }
  -- A loop laid again keeps what the parameters say about it: its count, its conditions and what its copies take from them
  -- (for a saved loop, what was chosen in this session).
  local function deep(value)
    if type(value) ~= "table" then
      return value
    end
    local result = {}
    for key, item in pairs(value) do
      result[key] = deep(item)
    end
    return result
  end
  local carry
  local carried = lab.link_fields(player, loop_id and loop_members(open, loop_id)[1].ref or ref)
  if carried then
    carry = { params = deep(carried.data.params), when = deep(carried.data.when), design_param = carried.data.design_param,
      count_param = carried.ref.pending and carried.loop and carried.loop.count_param or carried.data.count_param }
  end
  local loop_count_param = carry and carry.count_param
  -- The existing copies go; the row is laid again from the first one's place.
  local members = loop_id and loop_members(open, loop_id) or { { ref = ref, link = base } }
  for _, member in ipairs(members) do
    if member.ref.pending then
      lab.remove_pending_link(player, member.ref.pending)
    else
      lab.remove_saved_link(player, member.ref.link)
    end
  end
  if not loop_id then
    storage.lb.loop_counter = (storage.lb.loop_counter or 0) + 1
    loop_id = "loop" .. storage.lb.loop_counter
  end
  count = math.max(1, math.min(count, 500))
  -- The copies are spaced by the extent of the design along the direction, turned like the first copy.
  local corners = {
    expand.rotate_position({ x = left, y = top }, rotation), expand.rotate_position({ x = right, y = bottom }, rotation),
  }
  local min_x, max_x = math.min(corners[1].x, corners[2].x), math.max(corners[1].x, corners[2].x)
  local min_y, max_y = math.min(corners[1].y, corners[2].y), math.max(corners[1].y, corners[2].y)
  local pitch = math.ceil(step_direction.x ~= 0 and (max_x - min_x) or (max_y - min_y)) + math.max(0, gap or 0)
  local added = 0
  for copy = 0, count - 1 do
    local position = { x = start.x + step_direction.x * pitch * copy, y = start.y + step_direction.y * pitch * copy }
    -- The editing area grows to the right and down as far as the copies need; to the left and up it reaches as far
    -- as the band around the area (see inside_outline).
    local reach = math.max(position.x + max_x, position.y + max_y)
    local lab_surface = game.surfaces[SURFACE_NAME]
    if reach + 40 > size_at(open.origin) then
      grow_area(lab_surface, open.origin, reach + 40)
    end
    if not inside_outline({ x = position.x + min_x, y = position.y + min_y }, size_at(open.origin))
        or not inside_outline({ x = position.x + max_x, y = position.y + max_y }, size_at(open.origin)) then
      break
    end
    if lab.add_pending_link(player, child_id, position.x, position.y, rotation) then
      local link = open.links[#open.links]
      if carry then
        link.params, link.when, link.design_param = deep(carry.params), deep(carry.when), carry.design_param
      end
      link.loop = { id = loop_id, index = copy, count = count, direction = direction, gap = gap or 0,
        step = { x = step_direction.x * pitch, y = step_direction.y * pitch }, count_param = loop_count_param }
      lab.draw_child_plan(player, child_id, { x = open.origin.x + position.x, y = open.origin.y + position.y }, rotation,
        "p:" .. link.id)
      added = added + 1
    end
  end
  -- A row that stopped short is one the loop's count does not describe: it says what was laid.
  -- A single copy is no loop: it is an ordinary sub-design again, with no "×1" anywhere.
  for _, member in ipairs(loop_members(open, loop_id)) do
    if added <= 1 and not loop_count_param then
      member.link.loop = nil
    else
      member.link.loop.count = added
    end
  end
  open.dirty = true
  return added
end

-- Records a design placed in the lab as a child of the open design. Applied on Save only.
function lab.add_pending_link(player, child_id, x, y, rotation)
  local open = state_root().open[player.index]
  if not open or child_id == open.definition then
    -- A design cannot contain itself, directly or otherwise.
    return false
  end
  open.links = open.links or {}
  -- A fixed id, so a Remove click always names the child it was drawn for, even after others were removed.
  open.link_counter = (open.link_counter or 0) + 1
  open.links[#open.links + 1] = { id = open.link_counter, definition = child_id,
    position = { x = x, y = y }, rotation = rotation % 4 }
  -- (It is drawn with the design's own defaults; see lab.refresh_children.)
  open.child_values = open.child_values or {}
  open.child_values["p:" .. open.link_counter] = ""
  open.dirty = true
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
  return false
end

-- True when another open edit is for a design that contains this one. Changing this design
-- under that edit would copy its parts into the container when it is saved.
function lab.container_open(definition_id)
  local definitions = library.read_all()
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
