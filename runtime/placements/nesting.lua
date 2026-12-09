-- Nested definitions: a parent links a child definition at an offset and rotation.
--
-- A link lives in the parent's definition. The child stays its own definition, so a
-- change to the child reaches every parent that uses it, directly or through another
-- parent. A link that would create a cycle is refused and the parent is left as it was.
local library = require("runtime.library.library")
local sync = require("runtime.placements.sync")
local map = require("runtime.placements.map")
local lab = require("runtime.lab")
local instances = require("runtime.placements.instances")
local model = require("core.model")
local expand = require("core.expand")

local nesting = {}

-- Links child_id into parent_id. Returns the sync summary and the link id, or nil and a reason.
function nesting.link(parent_id, child_id, x, y, rotation)
  if parent_id == child_id then
    return nil, { "lb.reason-self" }
  end
  -- (the stored designs only looked at, not copied: copying a large library took a tenth of a second, twice for one link)
  if sync.depends_on(library.peek_all(), child_id, parent_id) then
    return nil, { "lb.reason-loop" }
  end
  local original = library.read(parent_id)
  if not original then
    return nil, { "lb.reason-unknown", tostring(parent_id) }
  end
  if not library.exists(child_id) then
    return nil, { "lb.reason-unknown", tostring(child_id) }
  end

  local updated = library.read(parent_id)
  local link_id = child_id
  local n = 1
  while updated.children[link_id] do
    n = n + 1
    link_id = child_id .. "_" .. n
  end
  updated.children[link_id] = {
    definition = child_id,
    position = { x = x, y = y },
    rotation = (rotation or 0) % 4,
  }
  updated.version = updated.version + 1
  library.write(updated)

  local problems = model.validate(library.peek_all(), parent_id)
  if #problems > 0 then
    library.write(original)
    return nil, table.concat(problems, "; ")
  end

  local summary = sync.definition_changed(parent_id)
  map.refresh()
  return summary, link_id
end

-- Lab auto-link: a design's blueprint placed in the lab while another design is open
-- becomes a child link at that spot. Placements are collected here and resolved on a
-- later tick, when all of a blueprint's entities have been reported.
function nesting.note_lab_placement(player_index, tags, entity, tick)
  storage.lb.lab_pending = storage.lb.lab_pending or {}
  local pending = storage.lb.lab_pending
  pending[#pending + 1] = {
    definition = tags.lb_def,
    element_id = tags.lb_el,
    position = { x = entity.position.x, y = entity.position.y },
    direction = entity.direction,
    surface_index = entity.surface.index,
    force = entity.force.name,
    tick = tick,
    player_index = player_index,
    entity = entity,
  }
end

-- Links each lab placement cluster into the design its player is editing.
-- Returns a list of {player_index, ok, message}.
function nesting.resolve_lab_placements()
  local pending = storage.lb.lab_pending or {}
  storage.lb.lab_pending = {}
  if #pending == 0 then
    return {}
  end

  local definitions = library.read_all()
  local outcomes = {}

  -- A part of a child that is already linked in its editing session (for example a ghost built by
  -- hand after its blueprint was placed) is not a new link.
  local function explained_by_links(entry)
    local player = entry.player_index and game.get_player(entry.player_index)
    local parent = player and lab.open_for(player)
    if not parent then
      return false
    end
    local origin = lab.origin_of(parent)
    for _, link in ipairs(lab.pending_links(player)) do
      if link.definition == entry.definition then
        local anchor = { x = origin.x + link.position.x, y = origin.y + link.position.y }
        local placed = expand.instance_elements(definitions, entry.definition,
          { position = anchor, rotation = link.rotation })[entry.element_id]
        if placed and math.abs(placed.position.x - entry.position.x) < 0.01
          and math.abs(placed.position.y - entry.position.y) < 0.01 then
          return true
        end
      end
    end
    return false
  end

  for _, cluster in ipairs(instances.cluster(definitions, pending, explained_by_links)) do
    local player = cluster.player_index and game.get_player(cluster.player_index)
    local parent = player and lab.open_for(player)
    local ok, message
    if not parent then
      ok, message = false, { "lb.reason-not-in-lab" }
    else
      -- Copies of the open design's own parts (pasted, or placed again) are not a link. They
      -- become plain ghosts of the design, without its tags, so they are kept, not refused.
      if cluster.definition == parent then
        for _, member in ipairs(cluster.members) do
          local placed = pending[member].entity
          if placed and placed.valid and placed.type == "entity-ghost" then
            pcall(function()
              placed.surface.create_entity({ name = "entity-ghost", inner_name = placed.ghost_name,
                position = placed.position, direction = placed.direction, force = placed.force })
            end)
            placed.destroy()
          end
        end
        outcomes[#outcomes + 1] = { player_index = cluster.player_index, ok = true }
        goto next_cluster
      end
      -- A design that already contains the parent, directly or through others, would make a loop.
      if sync.depends_on(definitions, cluster.definition, parent) then
        ok = false
        message = { "lb.reason-loop" }
        -- The refused blueprint's ghosts are removed, so they are not saved as loose parts.
        -- Only ghosts are removed: a real entity is never destroyed here.
        for _, member in ipairs(cluster.members) do
          local placed = pending[member].entity
          if placed and placed.valid and placed.type == "entity-ghost" then
            placed.destroy()
          end
        end
        player.print({ "", { "lb.prefix" }, " ", message })
        outcomes[#outcomes + 1] = { player_index = cluster.player_index, ok = ok, message = message }
        goto next_cluster
      end
      -- A design inside is placed turned, not flipped: a flipped one is refused (its ghosts taken away) rather than put in the wrong way round.
      if cluster.mirror then
        for _, member in ipairs(cluster.members) do
          local placed = pending[member].entity
          if placed and placed.valid and placed.type == "entity-ghost" then
            placed.destroy()
          end
        end
        message = { "lb.reason-flipped" }
        if player then
          player.print({ "", { "lb.prefix" }, " ", message }, { color = { r = 0.98, g = 0.66, b = 0.22 } })
        end
        outcomes[#outcomes + 1] = { player_index = cluster.player_index, ok = false, message = message }
        goto next_cluster
      end
      -- The link is held in the editing session and only applied on Save, so Cancel drops it.
      local origin = lab.origin_of(parent)
      local added = lab.add_pending_link(player, cluster.definition,
        cluster.anchor.x - origin.x, cluster.anchor.y - origin.y, cluster.rotation)
      local child = library.read(cluster.definition)
      if added then
        -- The ghosts the player placed become real parts of the child, remembered under the new link.
        local ghosts = {}
        for _, member in ipairs(cluster.members) do
          ghosts[#ghosts + 1] = pending[member].entity
        end
        local waiting = lab.pending_links(player)
        lab.adopt_ghosts(player, "p:" .. waiting[#waiting].id, ghosts)
        -- (the paste's step in the player's undo queue: undoing it takes the blueprint inside away again, see control.lua's on_undo_applied.
        -- The game's own undo cannot: the parts it pasted are made the blueprint inside's own here, and are no longer what it built.)
        lab.tag_undo(player, waiting[#waiting].id)
        ok, message = true, { "lb.link-added", child and child.name or { "lb.a-design" } }
      else
        ok, message = false, { "lb.reason-could-not-add" }
      end
    end
    if player then
      player.print({ "", { "lb.prefix" }, " ", message })
    end
    outcomes[#outcomes + 1] = { player_index = cluster.player_index, ok = ok, message = message }
    ::next_cluster::
  end
  return outcomes
end

-- Steps of the undo queue undone (`actions`, as on_undo_applied has them): a paste that became a blueprint inside goes, the blueprint inside
-- with its parts. Returns how many went.
function nesting.undone(player, actions)
  if not lab.open_for(player) then
    return 0
  end
  local links, count = {}, 0
  for _, action in ipairs(actions or {}) do
    for _, link_id in ipairs(type(action.tags) == "table" and type(action.tags["lb-links"]) == "table" and action.tags["lb-links"] or {}) do
      links[link_id] = true
    end
  end
  -- (quietly: this is Ctrl+Z itself, and the removal is not one for the next Ctrl+Z to give back, see lab.note_removed_link)
  for link_id in pairs(links) do
    if lab.remove_pending_link(player, link_id, true) then
      count = count + 1
    end
  end
  if count > 0 then
    local gui = package.loaded["__living-blueprints__/runtime/gui.lua"]
    if gui then
      gui.build_banner(player)
    end
  end
  return count
end

-- Removes a link from a parent. Returns the sync summary, or nil and a reason.
function nesting.unlink(parent_id, link_id)
  if lab.is_open(parent_id) then
    return nil, { "lb.reason-being-edited" }
  end
  -- A container being edited still holds this design's parts; removing one now would leave them there.
  if lab.container_open(parent_id) then
    return nil, { "lb.reason-container-open" }
  end
  local parent = library.read(parent_id)
  if not parent then
    return nil, { "lb.reason-unknown", tostring(parent_id) }
  end
  if not parent.children[link_id] then
    return nil, { "lb.reason-no-link" }
  end
  parent.children[link_id] = nil
  parent.version = parent.version + 1
  library.write(parent)

  local summary = sync.definition_changed(parent_id)
  map.refresh()
  return summary
end

return nesting
