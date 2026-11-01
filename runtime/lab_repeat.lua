local shared = require("runtime.lab_shared")
local library, sync, expand, lab, state_root = shared.library, shared.sync, shared.expand, shared.lab, shared.state_root
local size_at, grow_area, inside_outline, SURFACE_NAME = shared.size_at, shared.grow_area, shared.inside_outline, shared.SURFACE_NAME

local DIRECTIONS = {
  east = { x = 1, y = 0 }, south = { x = 0, y = 1 }, west = { x = -1, y = 0 }, north = { x = 0, y = -1 },
}
lab.REPEAT_DIRECTIONS = { "east", "south", "west", "north" }

-- Repeats a child design: copies of the one lying farthest along the direction, each one further, as many as
-- fit in the editing area. `gap` is the room left between copies, in tiles. Returns how many were added.
function lab.repeat_child(player, child_id, count, direction, gap)
  local open = state_root().open[player.index]
  local step_direction = DIRECTIONS[direction]
  if not (open and step_direction) then
    return 0
  end
  local left, top, right, bottom = lab.extent(child_id)
  if not left then
    return 0
  end
  local definition = library.read(open.definition)
  local base
  local function consider(link)
    if link.definition == child_id then
      local reach = link.position.x * step_direction.x + link.position.y * step_direction.y
      if not base or reach > base.reach then
        base = { position = link.position, rotation = link.rotation or 0, reach = reach }
      end
    end
  end
  for link_id, link in pairs(definition.children or {}) do
    if not (open.removed and open.removed[link_id]) then
      consider(link)
    end
  end
  for _, link in ipairs(open.links or {}) do
    consider(link)
  end
  if not base then
    return 0
  end
  -- The copies are spaced by the extent of the design along the direction, turned like the copy they follow.
  local corners = {
    expand.rotate_position({ x = left, y = top }, base.rotation), expand.rotate_position({ x = right, y = bottom }, base.rotation),
  }
  local min_x, max_x = math.min(corners[1].x, corners[2].x), math.max(corners[1].x, corners[2].x)
  local min_y, max_y = math.min(corners[1].y, corners[2].y), math.max(corners[1].y, corners[2].y)
  local pitch = math.ceil(step_direction.x ~= 0 and (max_x - min_x) or (max_y - min_y)) + math.max(0, gap or 0)
  local added = 0
  for copy = 1, math.max(0, count - 1) do
    local position = { x = base.position.x + step_direction.x * pitch * copy, y = base.position.y + step_direction.y * pitch * copy }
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
    if lab.add_pending_link(player, child_id, position.x, position.y, base.rotation) then
      lab.draw_child_plan(player, child_id, { x = open.origin.x + position.x, y = open.origin.y + position.y }, base.rotation)
      added = added + 1
    end
  end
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
