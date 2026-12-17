-- Finds buildings in the world that look like copies of a design but are not placements of it: built from a plain blueprint, by hand, or before
-- the design existed. The player starts a search from the editor (gui/copies.lua) and then decides for each copy found whether it becomes a
-- placement of the design.
--
-- How (a search a little each tick, see copies.tick):
-- - The design is worked out once in each of its 8 orientations (4 turns, each also flipped), at position 0,0: a copy anywhere is the same
--   shape moved.
-- - Anchors: up to three kinds of part the design has, those of which the world has the fewest. Every building of such a kind is a place the
--   design may stand, once per orientation: the design's anchor part put on it says where the rest would be.
-- - Each such place is checked part by part, the weightiest first (machines count more than belts, poles hardly at all). A part is found when a
--   building (or a ghost) of the same kind, or of its upgrade group, stands exactly there; its direction and recipe count too. The check stops as
--   soon as the place can no longer reach the score asked for, or when less than half of what was looked at so far is there: most places are
--   dropped after one or two looks.
-- - At the end: copies on buildings that already belong to a placement are dropped, and of copies that overlap (a design that looks the same
--   turned) only the best is kept.
local expand = require("core.expand")
local library = require("runtime.library.library")
local instances = require("runtime.placements.instances")

local copies = {}

-- How alike a copy must be (by weight of its parts) to be shown.
copies.THRESHOLD = 0.8
-- Places looked at in a tick (each is one search of the map at a point, about 17 microseconds: some 5 ms a tick).
local LOOKS_PER_TICK = 300
local MAX_ANCHOR_KINDS = 3

-- What a found part earns of its weight: that it is there, that it faces the same way, that it makes the same.
local FOUND, FACING, MAKING = 0.7, 0.15, 0.15

-- What a part weighs, by its kind: the machines make a build what it is, belts and poles are what is moved most often.
local WEIGHT = {
  ["assembling-machine"] = 10, ["furnace"] = 10, ["rocket-silo"] = 10, ["lab"] = 8, ["mining-drill"] = 8, ["beacon"] = 6,
  ["reactor"] = 8, ["boiler"] = 6, ["generator"] = 6, ["fusion-reactor"] = 8, ["fusion-generator"] = 6, ["agricultural-tower"] = 8,
  ["inserter"] = 4, ["splitter"] = 3, ["underground-belt"] = 3, ["loader"] = 3, ["loader-1x1"] = 3, ["lane-splitter"] = 3,
  ["pump"] = 3, ["storage-tank"] = 3, ["container"] = 3, ["logistic-container"] = 3, ["roboport"] = 3,
  ["arithmetic-combinator"] = 2, ["decider-combinator"] = 2, ["constant-combinator"] = 2, ["selector-combinator"] = 2,
  ["transport-belt"] = 1, ["pipe"] = 1, ["pipe-to-ground"] = 1, ["heat-pipe"] = 1, ["lamp"] = 0.5,
  ["electric-pole"] = 0.5, ["wall"] = 0.5, ["gate"] = 0.5,
}

local ORIENTATIONS = {
  { rotation = 0 }, { rotation = 1 }, { rotation = 2 }, { rotation = 3 },
  { rotation = 0, mirror = true }, { rotation = 1, mirror = true }, { rotation = 2, mirror = true }, { rotation = 3, mirror = true },
}
copies.ORIENTATIONS = ORIENTATIONS

local function kind_of(name)
  local prototype = prototypes.entity[name]
  return prototype and prototype.type
end

local function weight_of(name)
  return WEIGHT[kind_of(name) or ""] or 2
end

-- The upgrade group of a kind of building (a fast inserter stands where an inserter was): the same part, upgraded.
local groups = {}
local function group_of(name)
  local group = groups[name]
  if group == nil then
    local prototype = prototypes.entity[name]
    group = prototype and prototype.fast_replaceable_group or false
    groups[name] = group
  end
  return group
end

-- Whether the way a part faces tells copies apart: not for a machine whose recipe has no fluids (its pipes are not used), nor for one without
-- a recipe of its own (a furnace).
local CRAFTERS = { ["assembling-machine"] = true, ["furnace"] = true, ["rocket-silo"] = true }
local function facing_counts(name, recipe)
  if not CRAFTERS[kind_of(name) or ""] then
    return true
  end
  local prototype = recipe and prototypes.recipe[recipe]
  if not prototype then
    return false
  end
  for _, list in ipairs({ prototype.ingredients or {}, prototype.products or {} }) do
    for _, item in ipairs(list) do
      if item.type == "fluid" then
        return true
      end
    end
  end
  return false
end

local function same_part(wanted, found)
  if wanted == found then
    return true
  end
  local group = group_of(wanted)
  return group ~= false and group ~= "" and group == group_of(found)
end

-- The design's parts in each orientation, at position 0,0, the weightiest first: {id, name, x, y, direction, recipe, weight} each, with the
-- total weight and the box of their positions.
function copies.shapes(definition_id)
  local definitions = library.peek_all()
  local shapes = {}
  for index, orientation in ipairs(ORIENTATIONS) do
    local placed = expand.instance_elements(definitions, definition_id,
      { position = { x = 0, y = 0 }, rotation = orientation.rotation, mirror = orientation.mirror })
    local ids = {}
    for element_id, element_state in pairs(placed) do
      if prototypes.entity[element_state.name] then
        ids[#ids + 1] = element_id
      end
    end
    table.sort(ids)
    local parts, by_id, total = {}, {}, 0
    local box = { left = math.huge, top = math.huge, right = -math.huge, bottom = -math.huge }
    for _, element_id in ipairs(ids) do
      local element_state = placed[element_id]
      local part = { id = element_id, name = element_state.name, x = element_state.position.x, y = element_state.position.y,
        direction = element_state.direction or 0, recipe = element_state.settings and element_state.settings.recipe or nil,
        weight = weight_of(element_state.name) }
      part.facing = facing_counts(part.name, part.recipe)
      parts[#parts + 1] = part
      by_id[element_id] = part
      total = total + part.weight
      box.left, box.top = math.min(box.left, part.x), math.min(box.top, part.y)
      box.right, box.bottom = math.max(box.right, part.x), math.max(box.bottom, part.y)
    end
    -- (the weightiest first; among equals the one nearest the middle, which a copy cut short at its edge still has)
    local middle_x, middle_y = (box.left + box.right) / 2, (box.top + box.bottom) / 2
    table.sort(parts, function(a, b)
      if a.weight ~= b.weight then
        return a.weight > b.weight
      end
      local da = math.abs(a.x - middle_x) + math.abs(a.y - middle_y)
      local db = math.abs(b.x - middle_x) + math.abs(b.y - middle_y)
      if da ~= db then
        return da < db
      end
      return a.id < b.id
    end)
    shapes[index] = { parts = parts, by_id = by_id, total = total, box = box }
  end
  return shapes
end

-- The surfaces a search looks at: the force's own, not the mod's (the editing area, help pictures, figures).
local function searched_surfaces(lab_surface)
  local list = {}
  for _, surface in pairs(game.surfaces) do
    if surface.name ~= lab_surface and surface.name:sub(1, 3) ~= "lb-" then
      list[#list + 1] = surface.index
    end
  end
  table.sort(list)
  return list
end

-- The anchor kinds: of the design's kinds of part, those the world has fewest of (and of those, the weightiest), up to three.
local function pick_anchors(shape, surface_indices, force)
  local counted = {}
  for _, part in ipairs(shape.parts) do
    if not counted[part.name] then
      local count = 0
      for _, surface_index in ipairs(surface_indices) do
        local surface = game.surfaces[surface_index]
        count = count + surface.count_entities_filtered({ name = part.name, force = force })
          + surface.count_entities_filtered({ ghost_name = part.name, force = force })
      end
      counted[part.name] = { name = part.name, id = part.id, count = count, weight = part.weight }
    end
  end
  local kinds = {}
  for _, entry in pairs(counted) do
    if entry.count > 0 then
      kinds[#kinds + 1] = entry
    end
  end
  table.sort(kinds, function(a, b)
    if a.count ~= b.count then
      return a.count < b.count
    end
    if a.weight ~= b.weight then
      return a.weight > b.weight
    end
    return a.name < b.name
  end)
  local anchors = {}
  for index = 1, math.min(MAX_ANCHOR_KINDS, #kinds) do
    anchors[index] = kinds[index]
  end
  return anchors
end

local function records()
  storage.lb.copy_search = storage.lb.copy_search or {}
  return storage.lb.copy_search
end

-- Starts a search for copies of a design among the buildings of a force, for a player (its progress shows in the bar, its result in
-- gui.copies_found).
function copies.start(player, definition_id, lab_surface, force)
  local shapes = copies.shapes(definition_id)
  if #shapes[1].parts < 2 then
    return false
  end
  local surface_indices = searched_surfaces(lab_surface)
  local anchors = pick_anchors(shapes[1], surface_indices, force)
  local tasks = {}
  for _, anchor in ipairs(anchors) do
    for _, surface_index in ipairs(surface_indices) do
      -- (built ones, then planned ones: a copy may be ghosts still)
      tasks[#tasks + 1] = { surface_index = surface_index, name = anchor.name, id = anchor.id }
      tasks[#tasks + 1] = { surface_index = surface_index, name = anchor.name, id = anchor.id, ghost = true }
    end
  end
  records()[player.index] = {
    async = true, definition = definition_id, force = force.name, shapes = shapes, tasks = tasks, task = 1,
    -- (the buildings of the anchor kind on the task's surface, and the one looked at)
    found = nil, next_entity = 1, orientation = 1, looked = {}, matches = {}, looks = 0, places = 0,
  }
  return true
end

local function aligned(value)
  return math.abs(value - math.floor(value + 0.5)) < 0.01
end

-- How alike the world at `anchor` (the design's position 0,0 there) is to the design in an orientation. Returns the score and how many
-- parts were missing or different, or nil when the place was dropped early. `looks` counts the map searches.
local function score_at(surface, force, shape, anchor, counter)
  local total = shape.total
  local allowed = (1 - copies.THRESHOLD) * total
  local lost, checked, missing, different, named = 0, 0, 0, 0, 0
  for _, part in ipairs(shape.parts) do
    local x, y = anchor.x + part.x, anchor.y + part.y
    counter.looks = counter.looks + 1
    local gained = 0
    local here = surface.find_entities_filtered({ area = { { x - 0.05, y - 0.05 }, { x + 0.05, y + 0.05 } }, force = force })
    for _, entity in ipairs(here) do
      local position = entity.position
      if math.abs(position.x - x) < 0.01 and math.abs(position.y - y) < 0.01 then
        local ghost = entity.type == "entity-ghost"
        local name = ghost and entity.ghost_name or entity.name
        if same_part(part.name, name) then
          gained = FOUND
          if not part.facing or (entity.direction or 0) == part.direction then
            gained = gained + FACING
          end
          if part.recipe == nil then
            gained = gained + MAKING
          else
            local ok, recipe = pcall(entity.get_recipe)
            if ok and recipe and recipe.name == part.recipe then
              gained = gained + MAKING
            end
          end
          break
        end
      end
    end
    if gained == 0 then
      missing = missing + 1
    else
      named = named + 1
      if gained < 1 then
        different = different + 1
      end
    end
    lost = lost + part.weight * (1 - gained)
    checked = checked + part.weight
    -- (out of reach of the score, or under half of what was looked at so far there: not a copy)
    if lost > allowed or (checked > part.weight and lost > checked / 2) then
      return nil
    end
  end
  if named < 2 then
    return nil
  end
  return (total - lost) / total, missing, different
end

-- Positions of parts that belong to a placement already (by surface), for the copies that overlap one.
local function tracked_positions(surface_indices)
  local wanted = {}
  for _, surface_index in pairs(surface_indices) do
    wanted[surface_index] = true
  end
  local taken = {}
  for _, instance in pairs(instances.all()) do
    if wanted[instance.surface_index] then
      local on = taken[instance.surface_index] or {}
      taken[instance.surface_index] = on
      for _, element_state in pairs(instance.base or {}) do
        on[element_state.position.x .. "," .. element_state.position.y] = true
      end
    end
  end
  return taken
end

local function overlaps(a, b)
  return a.surface_index == b.surface_index and a.box.left <= b.box.right and b.box.left <= a.box.right
    and a.box.top <= b.box.bottom and b.box.top <= a.box.bottom
end

-- The copies worth showing: not on parts of a placement, and of those that overlap the best (then the plainest orientation).
local function settle(ctx)
  local surface_indices = {}
  for _, match in ipairs(ctx.matches) do
    surface_indices[#surface_indices + 1] = match.surface_index
  end
  local taken = tracked_positions(surface_indices)
  local candidates = {}
  for _, match in ipairs(ctx.matches) do
    local on = taken[match.surface_index]
    local free = true
    if on then
      for _, part in ipairs(ctx.shapes[match.orientation].parts) do
        if on[(match.anchor.x + part.x) .. "," .. (match.anchor.y + part.y)] then
          free = false
          break
        end
      end
    end
    if free then
      candidates[#candidates + 1] = match
    end
  end
  table.sort(candidates, function(a, b)
    if a.score ~= b.score then
      return a.score > b.score
    end
    if a.surface_index ~= b.surface_index then
      return a.surface_index < b.surface_index
    end
    if a.orientation ~= b.orientation then
      return a.orientation < b.orientation
    end
    if a.anchor.y ~= b.anchor.y then
      return a.anchor.y < b.anchor.y
    end
    return a.anchor.x < b.anchor.x
  end)
  local kept = {}
  for _, match in ipairs(candidates) do
    local clear = true
    for _, other in ipairs(kept) do
      if overlaps(match, other) then
        clear = false
        break
      end
    end
    if clear then
      kept[#kept + 1] = match
    end
  end
  return kept
end

-- One tick's share of a search. Returns the result table when it is done, else nil.
function copies.step(player, ctx)
  local force = game.forces[ctx.force]
  local counter = { looks = 0 }
  while counter.looks < LOOKS_PER_TICK do
    local task = ctx.tasks[ctx.task]
    if not task or not force then
      ctx.looks = ctx.looks + counter.looks
      return { definition = ctx.definition, force = ctx.force, matches = settle(ctx), places = ctx.places, looks = ctx.looks }
    end
    local surface = game.surfaces[task.surface_index]
    if not surface then
      ctx.task, ctx.found = ctx.task + 1, nil
    else
      if not ctx.found then
        ctx.found = task.ghost and surface.find_entities_filtered({ ghost_name = task.name, force = force })
          or surface.find_entities_filtered({ name = task.name, force = force })
        ctx.next_entity, ctx.orientation = 1, 1
      end
      local entity = ctx.found[ctx.next_entity]
      if not entity then
        ctx.task, ctx.found = ctx.task + 1, nil
      else
        if entity.valid then
          local shape = ctx.shapes[ctx.orientation]
          local part = shape.by_id[task.id]
          local anchor = { x = entity.position.x - part.x, y = entity.position.y - part.y }
          -- (a design stands on whole tiles; a place that puts it between them is the anchor part matched to the wrong part's spot)
          if aligned(anchor.x) and aligned(anchor.y) then
            anchor.x, anchor.y = math.floor(anchor.x + 0.5), math.floor(anchor.y + 0.5)
            local key = task.surface_index .. "|" .. anchor.x .. "|" .. anchor.y .. "|" .. ctx.orientation
            if not ctx.looked[key] then
              ctx.looked[key] = true
              ctx.places = ctx.places + 1
              local score, missing, different = score_at(surface, force, shape, anchor, counter)
              if score then
                local box = shape.box
                ctx.matches[#ctx.matches + 1] = {
                  surface_index = task.surface_index, anchor = anchor, orientation = ctx.orientation,
                  rotation = ORIENTATIONS[ctx.orientation].rotation, mirror = ORIENTATIONS[ctx.orientation].mirror,
                  score = score, missing = missing, different = different, parts = #shape.parts,
                  box = { left = anchor.x + box.left, top = anchor.y + box.top, right = anchor.x + box.right, bottom = anchor.y + box.bottom },
                }
              end
            end
          end
        end
        counter.looks = counter.looks + 1
        ctx.orientation = ctx.orientation + 1
        if ctx.orientation > #ORIENTATIONS then
          ctx.orientation = 1
          ctx.next_entity = ctx.next_entity + 1
        end
      end
    end
  end
  ctx.looks = ctx.looks + counter.looks
  return nil
end

function copies.progress(ctx)
  local tasks = math.max(1, #ctx.tasks)
  local within = ctx.found and #ctx.found > 0 and (ctx.next_entity - 1) / #ctx.found or 0
  return math.min(1, ((ctx.task - 1) + within) / tasks)
end

function copies.records()
  return records()
end

-- The whole search at once (tests, and the offline comparison).
function copies.run_now(player, definition_id, lab_surface, force)
  if not copies.start(player, definition_id, lab_surface, force) then
    return nil
  end
  local ctx = records()[player.index]
  local result
  repeat
    result = copies.step(player, ctx)
  until result
  records()[player.index] = nil
  return result
end

-- For finding out why a copy is missed: every place in an area that a part of the design standing there suggests, in every orientation, scored
-- whole (without dropping it early), the best first, with what was found for each part of the best.
function copies.explain(definition_id, surface, force, area)
  local shapes = copies.shapes(definition_id)
  local results, seen = {}, {}
  for _, entity in ipairs(surface.find_entities_filtered({ area = area, force = force })) do
    local name = entity.type == "entity-ghost" and entity.ghost_name or entity.name
    for index, shape in ipairs(shapes) do
      for _, part in ipairs(shape.parts) do
        if part.name == name then
          local anchor = { x = entity.position.x - part.x, y = entity.position.y - part.y }
          local key = index .. "|" .. anchor.x .. "|" .. anchor.y
          if not seen[key] then
            seen[key] = true
            local lost, notes = 0, {}
            for _, wanted in ipairs(shape.parts) do
              local x, y = anchor.x + wanted.x, anchor.y + wanted.y
              local got = "nothing"
              local gained = 0
              for _, here in ipairs(surface.find_entities_filtered({ area = { { x - 0.05, y - 0.05 }, { x + 0.05, y + 0.05 } }, force = force })) do
                local here_name = here.type == "entity-ghost" and here.ghost_name or here.name
                got = here_name .. "@" .. here.position.x .. "," .. here.position.y .. " d" .. tostring(here.direction)
                if same_part(wanted.name, here_name) and math.abs(here.position.x - x) < 0.01 and math.abs(here.position.y - y) < 0.01 then
                  gained = FOUND + ((not wanted.facing or (here.direction or 0) == wanted.direction) and FACING or 0)
                  local ok, recipe = pcall(here.get_recipe)
                  if wanted.recipe == nil or (ok and recipe and recipe.name == wanted.recipe) then
                    gained = gained + MAKING
                  end
                  break
                end
              end
              lost = lost + wanted.weight * (1 - gained)
              notes[#notes + 1] = wanted.name .. "@" .. x .. "," .. y .. " d" .. wanted.direction .. " -> " .. got .. " (" .. gained .. ")"
            end
            results[#results + 1] = { orientation = index, anchor = anchor, score = (shape.total - lost) / shape.total, notes = notes }
          end
        end
      end
    end
  end
  table.sort(results, function(a, b)
    return a.score > b.score
  end)
  for index = 2, #results do
    results[index].notes = nil
  end
  local top = {}
  for index = 1, math.min(6, #results) do
    top[index] = results[index]
  end
  return top
end

-- Makes a copy found a placement of the design. What differs there stays as it is: the placement starts out as the design, so a part that is
-- missing counts as removed there and a part that differs as changed there (see core/diff.lua), and nothing is built or taken away.
function copies.link(match, definition_id, force_name)
  local surface = game.surfaces[match.surface_index]
  if not (surface and library.peek(definition_id)) then
    return nil
  end
  local instance = instances.register(library.read_all(), definition_id, surface, force_name, match.anchor, match.rotation, match.mirror)
  instance.seen = true
  return instance
end

return copies
