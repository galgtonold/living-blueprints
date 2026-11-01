local shared = require("runtime.lab_shared")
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
        entry.entity.destroy()
      end
      open.child_units[unit] = nil
    end
  end
end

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
  })
  return ok and elements or nil
end

-- Drops one waiting child before Save, so a child placed by mistake can be undone.
function lab.remove_pending_link(player, link_id)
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
  remove_child_parts(open, "p:" .. link.id)
  -- The child's ghosts placed when it was added are removed with it. Only ghosts are removed:
  -- a real building the player placed there stays.
  local lab_surface = surface()
  local elements = link_elements(open, link, library.read_all())
  local kept = 0
  for _, element_state in pairs(elements or {}) do
    for _, found in ipairs(lab_surface.find_entities_filtered({ position = element_state.position, radius = 0.5 })) do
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
-- editing area is removed at once. A building the player already placed from it stays.
function lab.remove_saved_link(player, link_id)
  local open = state_root().open[player.index]
  local definition = open and library.read(open.definition)
  local link = definition and definition.children[link_id]
  if not link or open.removed[link_id] then
    return false
  end
  open.removed[link_id] = true
  remove_child_parts(open, "s:" .. link_id)
  local elements = link_elements(open, link, library.read_all())
  local lab_surface = surface()
  for _, element_state in pairs(elements or {}) do
    for _, found in ipairs(lab_surface.find_entities_filtered({ position = element_state.position, radius = 0.5 })) do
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
  local open = state_root().open[player.index]
  if not (open and open.origin) then
    return false
  end
  local lab_surface = surface()
  local definitions = library.read_all()
  local function any_left(link, key)
    for _ in pairs(lab.child_parts_of(open, key)) do
      return true
    end
    local elements = link_elements(open, link, definitions)
    if not elements or next(elements) == nil then
      return true -- nothing to compare with: left alone
    end
    for _, element_state in pairs(elements) do
      for _, found in ipairs(lab_surface.find_entities_filtered({ position = element_state.position, radius = 0.5 })) do
        local name = found.type == "entity-ghost" and found.ghost_name or found.name
        if name == element_state.name then
          return true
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
          break
        end
      end
      dropped = true
    end
  end
  local definition = library.read(open.definition)
  for link_id, link in pairs(definition and definition.children or {}) do
    if not open.removed[link_id] then
      if any_left(link, "s:" .. link_id) then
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
        break
      end
    end
  else
    local definition = library.read(open.definition)
    link = definition and definition.children[link_id]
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
  for _, element_state in pairs(elements or {}) do
    for _, found in ipairs(lab_surface.find_entities_filtered({ position = element_state.position, radius = 0.5,
        type = "entity-ghost" })) do
      if found.ghost_name == element_state.name then
        lab.make_real(found)
      end
    end
  end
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

-- A player found on the editor force with no edit open (an edit that ended while they were away) goes
-- back to their own force.
