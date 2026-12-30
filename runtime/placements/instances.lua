-- Instance registry and placement tracking.
--
-- An instance is one placed copy of a definition: anchor position, rotation,
-- the base states it was last synchronised to, and its current conflicts.
-- Placements are detected from tagged entities (ghosts or built entities) and
-- grouped into clusters by finding the anchor and rotation that explain them.
local expand = require("core.expand")
local library = require("runtime.library.library")
local sharing = require("runtime.library.sharing")

local instances = {}

local function registry()
  storage.lb.instances = storage.lb.instances or {}
  storage.lb.next_instance = storage.lb.next_instance or 1
  return storage.lb.instances
end

function instances.all()
  return registry()
end

function instances.get(instance_id)
  return registry()[instance_id]
end

function instances.sorted()
  local list = {}
  for _, instance in pairs(registry()) do
    list[#list + 1] = instance
  end
  table.sort(list, function(a, b)
    return a.id < b.id
  end)
  return list
end

-- Where and how a placement stands, as the expansion of its design wants it: position, rotation, whether it was flipped (see core/expand.lua) and
-- the values of its parameters that differ from the defaults.
function instances.transform(instance)
  return { position = instance.anchor, rotation = instance.rotation, mirror = instance.mirror, params = instance.params }
end

function instances.of_definition(definition_id)
  local list = {}
  for _, instance in pairs(registry()) do
    if instance.definition == definition_id then
      list[#list + 1] = instance
    end
  end
  table.sort(list, function(a, b)
    return a.id < b.id
  end)
  return list
end

-- Creates an instance whose base is the definition's current expansion.
-- (`values`: what its parameters are, where they differ from the defaults)
function instances.register(definitions, definition_id, surface, force_name, anchor, rotation, mirror, values)
  local id = storage.lb.next_instance
  storage.lb.next_instance = id + 1
  local base = expand.instance_elements(definitions, definition_id, { position = anchor, rotation = rotation, mirror = mirror or nil,
    params = values })
  local instance = {
    id = id,
    definition = definition_id,
    surface_index = surface.index,
    force = force_name,
    anchor = { x = anchor.x, y = anchor.y },
    rotation = rotation,
    -- (placed from a flipped blueprint: see core/expand.lua)
    mirror = mirror or nil,
    params = values,
    base = base,
    conflicts = {},
  }
  registry()[id] = instance
  -- (a placement belongs to the force: the design it is made of, and the designs inside, are everyone's from now on)
  sharing.share(definition_id)
  return instance
end

-- A placement the player stopped tracking is remembered, so tagged ghosts built later
-- (by robots, say) are not tracked again.
local function placement_key(definition_id, surface_index, anchor, rotation, mirror)
  return string.format("%s|%d|%g|%g|%d", definition_id, surface_index, anchor.x, anchor.y, rotation) .. (mirror and "|m" or "")
end
instances.placement_key = placement_key

-- Takes a placement back that was removed (a copy of it as it was).
function instances.restore(copy)
  registry()[copy.id] = copy
  if storage.lb.detached then
    storage.lb.detached[placement_key(copy.definition, copy.surface_index, copy.anchor, copy.rotation, copy.mirror)] = nil
  end
end

function instances.remove(instance_id)
  local instance = registry()[instance_id]
  if instance then
    storage.lb.detached = storage.lb.detached or {}
    storage.lb.detached[placement_key(instance.definition, instance.surface_index, instance.anchor,
      instance.rotation, instance.mirror)] = true
  end
  registry()[instance_id] = nil
end

-- Everything built from a placement was removed: it is forgotten (placing the design there again is a new placement), and kept aside, the last few,
-- for the game's undo that brings its parts back (see instances.restore_emptied).
local EMPTIED_KEPT = 20

local function copy_of(value)
  if type(value) ~= "table" then
    return value
  end
  local result = {}
  for key, item in pairs(value) do
    result[key] = copy_of(item)
  end
  return result
end

function instances.let_go_emptied(instance_id)
  local instance = registry()[instance_id]
  if not instance then
    return
  end
  storage.lb.emptied = storage.lb.emptied or {}
  table.insert(storage.lb.emptied, copy_of(instance))
  if #storage.lb.emptied > EMPTIED_KEPT then
    table.remove(storage.lb.emptied, 1)
  end
  registry()[instance_id] = nil
end

-- A part the game's undo built again (`target`: its name and position): the emptied placement it was part of is tracked again. Returns it, or nil.
function instances.restore_emptied(surface_index, target)
  local list = storage.lb.emptied
  if not (list and target and target.name and target.position) then
    return nil
  end
  for index = #list, 1, -1 do
    local copy = list[index]
    if copy.surface_index == surface_index and not registry()[copy.id] then
      for _, element_state in pairs(copy.base or {}) do
        if element_state.name == target.name and math.abs(element_state.position.x - target.position.x) < 0.01
            and math.abs(element_state.position.y - target.position.y) < 0.01 then
          table.remove(list, index)
          registry()[copy.id] = copy
          return copy
        end
      end
    end
  end
  return nil
end

-- Forgets a placement without remembering it as detached: its buildings are gone (undone), so the same design can be
-- placed in the same spot again and tracked as new.
function instances.discard(instance_id)
  registry()[instance_id] = nil
end

function instances.is_detached(definition_id, surface_index, anchor, rotation, mirror)
  local detached = storage.lb.detached or {}
  return detached[placement_key(definition_id, surface_index, anchor, rotation, mirror)] == true
end

function instances.find(definition_id, anchor, rotation, surface_index, mirror)
  for _, instance in pairs(registry()) do
    if instance.definition == definition_id and instance.rotation == rotation and (instance.mirror or false) == (mirror or false)
      and (surface_index == nil or instance.surface_index == surface_index)
      and math.abs(instance.anchor.x - anchor.x) < 0.01 and math.abs(instance.anchor.y - anchor.y) < 0.01 then
      return instance
    end
  end
  return nil
end

-- The tiles a part stands on (by its size, turned as it stands), as "x,y" keys, given to `each`.
local function each_tile(part, each)
  local prototype = part.name and prototypes.entity[part.name]
  if not (prototype and part.position) then
    return
  end
  local width, height = prototype.tile_width or 1, prototype.tile_height or 1
  if (part.direction or 0) % 8 == 4 then
    width, height = height, width
  end
  local left, top = math.floor(part.position.x - width / 2 + 0.5), math.floor(part.position.y - height / 2 + 0.5)
  for x = left, left + width - 1 do
    for y = top, top + height - 1 do
      if each(x .. "," .. y) then
        return true
      end
    end
  end
end

-- The placements a player's new placement was pasted over: its own design put down again where it stood, turned or moved (any of its parts on a
-- part of the new one), or another design more than half of whose parts stand where the new one has parts. They are let go, as the X on their
-- name does (the buildings stay); else their names stayed on as they were before, over the new placement, and they waited for parts that the new
-- one had taken the place of.
local function pasted_over(placement)
  local tiles = {}
  local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
  for _, part in pairs(placement.base or {}) do
    each_tile(part, function(key)
      tiles[key] = true
    end)
    if part.position then
      left, top = math.min(left, part.position.x), math.min(top, part.position.y)
      right, bottom = math.max(right, part.position.x), math.max(bottom, part.position.y)
    end
  end
  local function on_tiles(key)
    return tiles[key]
  end
  -- (the boxes the map keeps of the placements, see map.lua: one far from the new placement is not looked at part by part; one of them can be from
  -- before its design grew a little, so a margin)
  local boxes = storage.lb.map_boxes and storage.lb.map_boxes.by or {}
  local function far(other)
    local box = boxes[other.id]
    return box and box.left and (box.left > right + 8 or box.right < left - 8 or box.top > bottom + 8 or box.bottom < top - 8)
  end
  local found = {}
  for id, other in pairs(registry()) do
    if id ~= placement.id and other.surface_index == placement.surface_index and other.base and not far(other) then
      local parts, under = 0, 0
      for _, part in pairs(other.base) do
        parts = parts + 1
        if each_tile(part, on_tiles) then
          under = under + 1
        end
      end
      if under > 0 and (other.definition == placement.definition or under * 2 > parts) then
        found[#found + 1] = other
      end
    end
  end
  return found
end

-- Pending placements, collected in events and resolved on a later tick.
function instances.note_placement(definition_id, element_id, entity, tick, player_index)
  storage.lb.pending = storage.lb.pending or {}
  local pending = storage.lb.pending
  pending[#pending + 1] = {
    definition = definition_id,
    element_id = element_id,
    position = { x = entity.position.x, y = entity.position.y },
    direction = entity.direction,
    ghost = entity.type == "entity-ghost" or nil,
    surface_index = entity.surface.index,
    force = entity.force.name,
    tick = tick,
    player_index = player_index,
    -- (the building itself, to take it away again when it turns out to belong to an out-of-date blueprint, see resolve_pending)
    entity = entity,
  }
end

local function same_point(a, b)
  return math.abs(a.x - b.x) < 0.01 and math.abs(a.y - b.y) < 0.01
end
instances.same_point = same_point

-- The upgrade group of a kind of building (a fast inserter stands where an inserter was), false for none. (Kept by name, not saved: the
-- prototypes are the same on every machine.)
local groups = {}
function instances.replace_group(name)
  local group = groups[name]
  if group == nil then
    local prototype = prototypes.entity[name]
    group = prototype and prototype.fast_replaceable_group or false
    if group == "" then
      group = false
    end
    groups[name] = group
  end
  return group
end

-- Two entity names are the same part when they are equal, or when they are in one upgrade group (an upgraded belt or pole is still the same
-- placement).
function instances.same_part(name_a, name_b)
  if name_a == name_b then
    return true
  end
  local group = instances.replace_group(name_a)
  return group ~= false and group == instances.replace_group(name_b)
end

-- Expanded element states for a definition, cached per call.
-- A placement of a design that no longer exists (or a copy from another save) has no
-- expansion; it is skipped rather than raising an error in the periodic handler.
local function expansion_cache(definitions)
  local cache = {}
  return function(definition_id, element_id)
    if cache[definition_id] == nil then
      local ok, elements = pcall(expand.local_elements, definitions, definition_id)
      cache[definition_id] = ok and elements or false
    end
    return cache[definition_id] and cache[definition_id][element_id] or nil
  end
end

-- Groups placement entries into clusters. Entries that agree on one anchor and
-- rotation (position and direction both match the definition) form one cluster.
-- `skip(entry)` lets a caller drop entries it already knows about.
-- Returns a list of {definition, anchor, rotation, surface_index, force, player_index, members}.
function instances.cluster(definitions, pending, skip)
  local element_state = expansion_cache(definitions)
  local clusters = {}
  local assigned = {}

  for index, entry in ipairs(pending) do
    local local_state = element_state(entry.definition, entry.element_id)
    if local_state and skip and skip(entry) then
      assigned[index] = true
    end
    if local_state and not assigned[index] then
      -- (turned four ways, and flipped as well: a flipped blueprint is a flip left to right and a turn, see core/expand.lua. Unflipped first, so a
      -- design that looks the same flipped is taken as it is.)
      local best_rotation, best_members, best_anchor, best_mirror, best_exact = nil, nil, nil, nil, 0
      for _, mirror in ipairs({ false, true }) do
        for rotation = 0, 3 do
          local transform = { rotation = rotation, mirror = mirror }
          local rotated = expand.transform_position(local_state.position, transform)
          local anchor = { x = entry.position.x - rotated.x, y = entry.position.y - rotated.y }
          local members, exact = {}, 0
          for other_index, other in ipairs(pending) do
            local other_state = element_state(other.definition, other.element_id)
            if other_state and not assigned[other_index] and other.definition == entry.definition then
              local other_rotated = expand.transform_position(other_state.position, transform)
              local other_anchor = { x = other.position.x - other_rotated.x, y = other.position.y - other_rotated.y }
              local expected_direction = expand.placed_direction(other_state, rotation, mirror)
              -- (a machine whose recipe needs none of its pipes has no direction: the game turns its ghost with a turned blueprint but not
              -- with a flipped one, see core/expand.lua)
              if same_point(other_anchor, anchor) and expand.direction_fits(other_state, expected_direction, other.direction, other.ghost) then
                members[#members + 1] = other_index
                if expected_direction == other.direction then
                  exact = exact + 1
                end
              end
            end
          end
          -- (as many either way: the way more of them face as it says wins. A machine without pipes built facing north fits any way, and
          -- a flipped one, as an editing area builds it, would otherwise be taken as turned half round)
          if not best_members or #members > #best_members or (#members == #best_members and exact > best_exact) then
            best_rotation, best_members, best_anchor, best_mirror, best_exact = rotation, members, anchor, mirror, exact
          end
        end
      end

      if best_members and #best_members > 0 then
        for _, member in ipairs(best_members) do
          assigned[member] = true
        end
        clusters[#clusters + 1] = {
          definition = entry.definition,
          anchor = best_anchor,
          rotation = best_rotation,
          mirror = best_mirror or nil,
          surface_index = entry.surface_index,
          force = entry.force,
          player_index = entry.player_index,
          members = best_members,
        }
      end
    end
  end
  return clusters
end

-- Turns pending placements into instances, skipping placements a tracked instance already explains.
function instances.resolve_pending()
  local pending = storage.lb.pending or {}
  storage.lb.pending = {}
  if #pending == 0 then
    return {}, {}, {}
  end

  -- (the stored designs as they are, for looking at: copying them, every 30 ticks while robots built a large placement, was tens of
  -- milliseconds each time. A placement made here gets copies: its parts are kept in it and must not share tables with the design.)
  local definitions = library.peek_all()
  local copies = nil
  local created, owners, replaced = {}, {}, {}

  -- An entry already explained by a tracked instance (e.g. a ghost built later) is skipped. A fix spreading to a hundred placements has robots build
  -- many of their parts in the same moments: each part is checked against what its placement had built there (in the world's positions, nothing to
  -- work out), and a placement's parts are worked out at most once in a pass when that does not tell.
  local of_definition, expanded = {}, {}
  local function placements_of(definition_id)
    local list = of_definition[definition_id]
    if not list then
      list = instances.of_definition(definition_id)
      of_definition[definition_id] = list
    end
    return list
  end
  local function parts_of(instance)
    local parts = expanded[instance.id]
    if parts == nil then
      parts = expand.instance_elements(definitions, instance.definition, instances.transform(instance)) or false
      expanded[instance.id] = parts
    end
    return parts or nil
  end
  local function covered(entry)
    for _, instance in ipairs(placements_of(entry.definition)) do
      if instance.surface_index == entry.surface_index then
        local known = instance.base and instance.base[entry.element_id]
        if known and known.position and same_point(known.position, entry.position) and known.direction == entry.direction then
          return true
        end
        local parts = parts_of(instance)
        local placed = parts and parts[entry.element_id]
        -- (a machine without pipes stands facing north once robots built it, see expand.direction_fits)
        if placed and same_point(placed.position, entry.position) and expand.direction_fits(placed, placed.direction, entry.direction, entry.ghost) then
          return true
        end
      end
    end
    return false
  end

  -- One placing of a blueprint is one placement. A blueprint made before its design changed (a repeated design laid out again, say) holds parts where
  -- the design no longer has them, and they fall into clusters of their own: the largest cluster of a placing is the placement, and what is left over is
  -- of the old blueprint: taken away (a plan is destroyed, a building ordered removed), and the placement builds what the design has now.
  local clusters = instances.cluster(definitions, pending, covered)
  -- A cluster with every part of the design is a whole copy (two copies of a blueprint pasted at once, from a copy of two placed ones): it is a
  -- placement of its own, not what is left of an old blueprint.
  local sizes = {}
  local function whole(cluster)
    local size = sizes[cluster.definition]
    if size == nil then
      size = 0
      local parts = expand.instance_elements(definitions, cluster.definition,
        instances.transform({ anchor = cluster.anchor, rotation = cluster.rotation, mirror = cluster.mirror })) or {}
      for _ in pairs(parts) do
        size = size + 1
      end
      sizes[cluster.definition] = size
    end
    return size > 0 and #cluster.members >= size
  end
  local largest = {}
  for _, cluster in ipairs(clusters) do
    local first = pending[cluster.members[1]]
    cluster.batch = tostring(cluster.definition) .. "|" .. tostring(cluster.surface_index) .. "|" .. tostring(first and first.player_index) .. "|"
      .. tostring(first and first.tick)
    if not largest[cluster.batch] or #cluster.members > #largest[cluster.batch].members then
      largest[cluster.batch] = cluster
    end
  end
  for _, cluster in ipairs(clusters) do
    if cluster.player_index and largest[cluster.batch] ~= cluster and not whole(cluster) then
      for _, index in ipairs(cluster.members) do
        local entity = pending[index].entity
        if entity and entity.valid then
          if entity.type == "entity-ghost" then
            entity.destroy()
          else
            pcall(function()
              entity.order_deconstruction(entity.force)
            end)
          end
        end
      end
    end
  end

  for _, cluster in ipairs(clusters) do
    if cluster.player_index and largest[cluster.batch] ~= cluster and not whole(cluster) then
      goto skip_cluster
    end
    -- The player placing the design again on purpose is a new decision: it is tracked.
    -- Robots rebuilding a stopped placement are not.
    if cluster.player_index and instances.is_detached(cluster.definition, cluster.surface_index,
      cluster.anchor, cluster.rotation, cluster.mirror) then
      storage.lb.detached[placement_key(cluster.definition, cluster.surface_index, cluster.anchor, cluster.rotation, cluster.mirror)] = nil
    end
    if not instances.find(cluster.definition, cluster.anchor, cluster.rotation, cluster.surface_index, cluster.mirror)
      and not instances.is_detached(cluster.definition, cluster.surface_index, cluster.anchor, cluster.rotation, cluster.mirror) then
      local surface = game.surfaces[cluster.surface_index]
      if surface then
        copies = copies or library.read_lazily()
        created[#created + 1] = instances.register(copies, cluster.definition, surface, cluster.force,
          cluster.anchor, cluster.rotation, cluster.mirror)
        -- (made from what was just put down: it stands in the world, so taking all of it away again lets go of it, see sync.instance)
        created[#created].seen = true
        owners[#created] = cluster.player_index
        if cluster.player_index then
          -- (the paste made a placement of its own: it was no paste over buildings standing already, which adopt.relink links)
          local first = pending[cluster.members[1]]
          storage.lb.paste_made = storage.lb.paste_made or {}
          storage.lb.paste_made[cluster.player_index] = math.max(storage.lb.paste_made[cluster.player_index] or 0, first and first.tick or game.tick)
          for _, other in ipairs(pasted_over(created[#created])) do
            replaced[#replaced + 1] = other
            instances.remove(other.id)
          end
        end
      end
    end
    ::skip_cluster::
  end
  return created, owners, replaced
end

return instances
