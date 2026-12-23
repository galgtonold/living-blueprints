-- Console commands. The window is the main way to use the mod; these are for power users.
local library = require("runtime.library.library")
local instances = require("runtime.placements.instances")
local sync = require("runtime.placements.sync")
local lab = require("runtime.lab")
local map = require("runtime.placements.map")
local expand = require("core.expand")
local world = require("runtime.placements.world")
local nesting = require("runtime.placements.nesting")
local sharing = require("runtime.library.sharing")
local words = require("runtime.base.words")

local commands = {}

local function split(text)
  local parts = {}
  for word in string.gmatch(text or "", "%S+") do
    parts[#parts + 1] = word
  end
  return parts
end

local function same_point(a, b)
  return math.abs(a.x - b.x) < 0.01 and math.abs(a.y - b.y) < 0.01
end

local same_part = sync.same_part

-- Accepts plain text or a localised string.
local function say(player, text)
  (player or game).print({ "", { "lb.prefix" }, " ", text })
end

-- Plain text for a count: "1 conflict" or "3 conflicts", using the one and many keys.
local function counted_text(count, one, many)
  if count == 1 then
    return { one }
  end
  return { many, count }
end

local function summary_text(summary)
  if summary.queued then
    return { "lb.msg-checking" }
  end
  return { "lb.msg-synced", counted_text(summary.instances, "lb.placements-one", "lb.placements-many"),
    counted_text(summary.conflicts, "lb.conflict-one", "lb.conflict-many") }
end

local function capture(player, parts)
  local definition_id = parts[1]
  local x1, y1, x2, y2 = tonumber(parts[2]), tonumber(parts[3]), tonumber(parts[4]), tonumber(parts[5])
  if not (definition_id and x1 and y1 and x2 and y2) then
    return say(player, { "lb.cmd-usage", "/lb-capture <id> <x1> <y1> <x2> <y2>" })
  end
  if library.exists(definition_id) then
    return say(player, { "lb.cmd-exists", definition_id })
  end
  local area = { left_top = { x = math.min(x1, x2), y = math.min(y1, y2) }, right_bottom = { x = math.max(x1, x2), y = math.max(y1, y2) } }
  local definition = lab.capture(player.surface, player.force, definition_id, definition_id, area)
  sharing.claim(definition_id, player)
  local count = 0
  for _ in pairs(definition.elements) do
    count = count + 1
  end
  say(player, { "lb.cmd-captured", definition_id, count })
end

local function list(player)
  local definitions = library.read_all()
  local ids = {}
  for id, definition in pairs(definitions) do
    -- (another player's private blueprint is not theirs to see)
    if sharing.visible(definition, player) then
      ids[#ids + 1] = id
    end
  end
  table.sort(ids)
  if #ids == 0 then
    return say(player, { "lb.cmd-none-yet" })
  end
  for _, id in ipairs(ids) do
    local definition = definitions[id]
    local tracked = instances.of_definition(id)
    local conflicts = 0
    for _, instance in ipairs(tracked) do
      conflicts = conflicts + #instance.conflicts
    end
    say(player, { "lb.cmd-list-line", id, definition.version, #tracked, conflicts })
  end
end

local function link(player, parts)
  local parent, child = parts[1], parts[2]
  local x, y, rotation = tonumber(parts[3]), tonumber(parts[4]), tonumber(parts[5] or 0)
  if not (parent and child and x and y) then
    return say(player, { "lb.cmd-usage", "/lb-link <parent> <child> <x> <y> [quarter turns]" })
  end
  local summary, info = nesting.link(parent, child, x, y, rotation)
  if not summary then
    return say(player, { "lb.cmd-cannot-link", info })
  end
  say(player, { "lb.cmd-linked", child, parent, info, summary_text(summary) })
end

local function unlink(player, parts)
  local parent, link_id = parts[1], parts[2]
  if not (parent and link_id) then
    return say(player, { "lb.cmd-usage", "/lb-unlink <parent> <link>" })
  end
  local summary, err = nesting.unlink(parent, link_id)
  if not summary then
    return say(player, { "lb.cmd-cannot-unlink", err })
  end
  say(player, { "lb.cmd-unlinked", link_id, parent, summary_text(summary) })
end

local function track(player, parts)
  local definition_id, x, y, rotation = parts[1], tonumber(parts[2]), tonumber(parts[3]), tonumber(parts[4] or 0)
  if not (definition_id and x and y and library.exists(definition_id)) then
    return say(player, { "lb.cmd-usage", "/lb-track <id> <x> <y> [quarter turns]" })
  end
  local definitions = library.read_all()
  local instance = instances.register(definitions, definition_id, player.surface, player.force.name,
    { x = x, y = y }, rotation % 4)
  map.refresh()
  say(player, { "lb.cmd-tracking", instance.id, definition_id })
end

local function describe(player, instance)
  say(player, { "lb.cmd-status-line", instance.id, instance.definition, #instance.conflicts })
  for _, item in ipairs(instance.conflicts) do
    say(player, { "lb.cmd-conflict-line", item.element_id, words.conflict(item) })
  end
  for _, element_id in ipairs(instance.local_changes or {}) do
    say(player, { "lb.cmd-kept-line", element_id })
  end
end

-- Without an instance number, describe every instance; with one, describe that instance.
local function status(player, parts)
  local instance_id = tonumber(parts[1])
  if instance_id then
    local instance = instances.get(instance_id)
    if not instance then
      return say(player, { "lb.cmd-no-placement", instance_id })
    end
    return describe(player, instance)
  end
  local all = instances.sorted()
  if #all == 0 then
    return say(player, { "lb.cmd-no-placements" })
  end
  for _, instance in ipairs(all) do
    describe(player, instance)
  end
end

-- The conflict of a part: by its id, or, for a new part that takes the place of an old one (see core/diff.lua, "replaced"), by the old one's id too.
local function conflict_of(instance, element_id)
  for _, item in ipairs(instance.conflicts or {}) do
    if item.element_id == element_id or (item.replaces ~= nil and item.replaces == element_id) then
      return item
    end
  end
  return nil
end

-- Whether something the player keeps stands where a part goes: a building or a plan of theirs on its ground that is not ordered removed.
local function kept_on(surface, force, element_state)
  local hx, hy = world.half_extents(element_state)
  local p = element_state.position
  local area = { left_top = { x = p.x - hx - 0.5, y = p.y - hy - 0.5 }, right_bottom = { x = p.x + hx + 0.5, y = p.y + hy + 0.5 } }
  local entries = {}
  for _, entry in ipairs(world.capture(surface, force, area, true)) do
    entries[#entries + 1] = entry
  end
  for _, entry in ipairs(world.scan_ghosts(surface, force, area)) do
    entries[#entries + 1] = entry
  end
  for _, entry in ipairs(entries) do
    local standing = entry.world
    local going = standing and standing.valid and standing.type ~= "entity-ghost" and standing.to_be_deconstructed()
    if not going and world.overlaps(element_state, entry.state) then
      return true
    end
  end
  return false
end

-- Resolves a conflict for one element: "master" builds the master version,
-- "local" keeps what is in the world and stops flagging it.
-- Resolves one conflict on an instance. Returns {ok, key, detail, pending}.
-- `batch` (for many in a row, see gui_edit.resolve_all): the design's parts where they stand, worked out once for all of them, and the map not drawn
-- again for each (the caller does it once): resolving a hundred conflicts expanded the design and drew the map a hundred times.
-- `item`: the part's conflict, when it has one.
local function resolve_part(instance, element_id, choice, batch, item)
  local placed = batch and batch.placed
  if not placed then
    -- (each design copied when it is first looked at, not the whole library)
    placed = expand.instance_elements(library.read_lazily(), instance.definition, instances.transform(instance))
    if batch then
      batch.placed = placed
    end
  end
  local master = placed[element_id]
  if not master then
    -- The design removed this part. "Use design" removes the player's version of it;
    -- "Keep mine" stops tracking it and leaves it where it is.
    local base = instance.base[element_id]
    if not base then
      return { ok = false, key = "msg-element-missing" }
    end
    if choice == "master" then
      local surface = game.surfaces[instance.surface_index]
      local force = game.forces[instance.force]
      local area = {
        left_top = { x = base.position.x - 1, y = base.position.y - 1 },
        right_bottom = { x = base.position.x + 1, y = base.position.y + 1 },
      }
      for _, entry in ipairs(world.capture(surface, force, area, true)) do
        if entry.state.name == base.name and same_point(entry.state.position, base.position) then
          world.mark_for_removal(entry.world, force)
        end
      end
    end
    instance.base[element_id] = nil
    local remaining = {}
    for _, item in ipairs(instance.conflicts) do
      if item.element_id ~= element_id then
        remaining[#remaining + 1] = item
      end
    end
    instance.conflicts = remaining
    if not batch then
      map.refresh()
    end
    return { ok = true }
  end
  local surface = game.surfaces[instance.surface_index]
  local force = game.forces[instance.force]

  -- "Mine" for a part kept out by what stands on its spot keeps what stands there; the design's part then counts as taken (as if the player had
  -- removed it). Where nothing stands there any more, or what does is ordered removed (by the other choice of a merge, say), that would leave the
  -- spot empty and the part forgotten for good, with no conflict left to show it: the design's part is built instead.
  if choice == "local" and item and (item.code == "blocked" or item.code == "replaced") and not kept_on(surface, force, master) then
    choice = "master"
  end

  if choice == "master" then
    local area = {
      left_top = { x = master.position.x - 2, y = master.position.y - 2 },
      right_bottom = { x = master.position.x + 2, y = master.position.y + 2 },
    }
    -- Anything else on the footprint is in the way: it is ordered removed (a plan of it just goes), and the design's
    -- version is built once the way is clear. The player's own version of this part is removed the same way (so its items
    -- come back).
    local old = {}
    local entries = {}
    for _, entry in ipairs(world.capture(surface, force, area, true)) do
      entries[#entries + 1] = entry
    end
    for _, entry in ipairs(world.scan_ghosts(surface, force, area)) do
      entries[#entries + 1] = entry
    end
    local own_building
    for _, entry in ipairs(entries) do
      local is_own_version = same_point(entry.state.position, master.position)
        and same_part(entry.state.name, master.name)
      if is_own_version or world.overlaps(master, entry.state) then
        old[#old + 1] = entry.world
        if is_own_version and entry.state.name == master.name and entry.state.quality == master.quality and not entry.state.ghost
            and entry.world and entry.world.valid and entry.world.type ~= "entity-ghost" then
          own_building = entry.world
        end
      end
    end
    -- The player's version is the very building the design has there, differing only in its settings or the way it faces: changed in place,
    -- as a placement does with such a change (see sync), not taken down and built again.
    if own_building and #old == 1 and not own_building.to_be_deconstructed()
        and (own_building.direction == (master.direction or defines.direction.north) or pcall(function()
          own_building.direction = master.direction or defines.direction.north
          assert(own_building.direction == (master.direction or defines.direction.north))
        end))
        and world.apply_settings(surface, force, instance.definition, element_id, master) then
      old = {}
      if instance.pending then
        instance.pending[element_id] = nil
      end
      instance.base[element_id] = master
      local remaining = {}
      for _, item in ipairs(instance.conflicts) do
        if item.element_id ~= element_id then
          remaining[#remaining + 1] = item
        end
      end
      instance.conflicts = remaining
      if not batch then
        map.refresh()
      end
      return { ok = true }
    end
    -- (what is ordered removed already is not in a capture: the part waits for it all the same, rather than being refused for it)
    if #old > 0 or world.removal_pending(surface, force, master) then
      for _, world_entity in ipairs(old) do
        world.mark_for_removal(world_entity, force)
      end
      instance.pending = instance.pending or {}
      instance.pending[element_id] = true
      -- The decision is made; the placement now waits for the removal, and shows that.
      local remaining = {}
      for _, item in ipairs(instance.conflicts) do
        if item.element_id ~= element_id then
          remaining[#remaining + 1] = item
        end
      end
      instance.conflicts = remaining
      if not batch then
        map.refresh()
      end
      return { ok = true, pending = true }
    end
    sync.lay_foundation_for(instance, master)
    local built, reason = world.build_element(surface, force, instance.definition, element_id, master)
    if not built then
      -- Something the blueprint capture does not see is in the way (a rock, a tree): the way a blueprint is placed over it with Ctrl+Shift, it is
      -- marked for deconstruction and the part is placed as a plan.
      built, reason = world.build_element(surface, force, instance.definition, element_id, master, defines.build_mode.superforced)
    end
    if not built then
      return { ok = false, key = "msg-could-not-build", detail = tostring(reason) }
    end
  end

  -- "Keep mine" after a "Use design" that is still waiting: cancel the removal that was
  -- ordered, so the design's version is not built against the player's choice.
  if choice == "local" and instance.pending and instance.pending[element_id] then
    local surface = game.surfaces[instance.surface_index]
    local force = game.forces[instance.force]
    local area = {
      left_top = { x = master.position.x - 1, y = master.position.y - 1 },
      right_bottom = { x = master.position.x + 1, y = master.position.y + 1 },
    }
    -- Looked up directly: a blueprint capture does not reliably include entities marked for removal.
    for _, marked in pairs(surface.find_entities_filtered({ area = area, to_be_deconstructed = true,
      force = force })) do
      if marked.valid and same_part(marked.name, master.name) and same_point(marked.position, master.position) then
        marked.cancel_deconstruction(force)
      end
    end
    instance.pending[element_id] = nil
  end

  instance.base[element_id] = master
  local remaining = {}
  for _, item in ipairs(instance.conflicts) do
    if item.element_id ~= element_id then
      remaining[#remaining + 1] = item
    end
  end
  instance.conflicts = remaining
  if not batch then
    map.refresh()
  end
  return { ok = true }
end

local function resolve_core(instance, element_id, choice, batch)
  local item = conflict_of(instance, element_id)
  -- A new part that takes the place of an old one is one decision for both, made under the new part's id.
  if item and item.replaces then
    element_id = item.element_id
  end
  local result = resolve_part(instance, element_id, choice, batch, item)
  if result.ok and item and item.replaces then
    -- The old part's id is done with either way: the design's choice takes it down for the new part, and with the player's it stands as their
    -- version of the new part (matched to it by its place, see sync's match_locals).
    instance.base[item.replaces] = nil
    if instance.pending then
      instance.pending[item.replaces] = nil
    end
  end
  return result
end

-- Resolves one conflict. Returns {ok, key, detail, pending}. The interface uses this and
-- shows localised messages; the chat command below prints English.
-- `batch`: a table kept over many in a row (see resolve_core).
function commands.resolve_element(instance_id, element_id, choice, batch)
  local instance = instances.get(instance_id)
  if not (instance and element_id and (choice == "master" or choice == "local")) then
    return { ok = false, key = "msg-resolve-usage" }
  end
  return resolve_core(instance, element_id, choice, batch)
end

-- Resolves the conflicts of a placement with a choice for each (element id -> "master" | "local"), as the merge windows apply them. Returns how many
-- were resolved, and the results that failed. The design's choices go first: what they take away is then gone (ordered removed) when a "Mine" next
-- to it is looked at, so that one cannot keep an empty spot (see resolve_part). In the order of the ids within each, so it is the same every time.
function commands.resolve_choices(instance_id, choices)
  local order = {}
  for element_id, choice in pairs(choices) do
    order[#order + 1] = { element_id = element_id, choice = choice }
  end
  table.sort(order, function(a, b)
    if a.choice ~= b.choice then
      return a.choice == "master"
    end
    return tostring(a.element_id) < tostring(b.element_id)
  end)
  -- (the design expanded once for all of them; the map is drawn again once, by the caller)
  local batch, done, failed = {}, 0, {}
  for _, entry in ipairs(order) do
    local result = commands.resolve_element(instance_id, entry.element_id, entry.choice, batch)
    if result.ok then
      done = done + 1
    else
      failed[#failed + 1] = result
    end
  end
  return done, failed
end

local function resolve(player, parts)
  local instance = tonumber(parts[1]) and instances.get(tonumber(parts[1]))
  -- (the words of the help, "blueprint" and "mine", and the older ones)
  local element_id, choice = parts[2], ({ blueprint = "master", mine = "local" })[parts[3]] or parts[3]
  if not (instance and element_id and (choice == "master" or choice == "local")) then
    return say(player, { "lb.cmd-usage", "/lb-resolve <placement> <part> blueprint|mine" })
  end
  local result = resolve_core(instance, element_id, choice)
  if result.ok then
    return say(player, { result.pending and "lb.cmd-resolved-rebuilding" or "lb.cmd-resolved", element_id, { choice == "master" and "lb.cmd-word-blueprint" or "lb.cmd-word-mine" } })
  end
  say(player, { "lb.cmd-not-resolved", element_id, result.key and { "lb." .. result.key } or "" })
end

-- Puts a copy of the definition's blueprint on the cursor. Its entities carry the
-- definition and element tags, which is what placement tracking reads.
local function give(player, parts)
  -- (another player's private blueprint cannot be taken by its id: placing it would share it)
  local wanted = library.peek(parts[1] or "")
  if wanted and not sharing.visible(wanted, player) then
    return say(player, { "lb.cmd-usage", "/lb-give <id>" })
  end
  local stack = library.stack(parts[1] or "")
  if not (stack and stack.valid_for_read) then
    return say(player, { "lb.cmd-usage", "/lb-give <id>" })
  end
  local entities = stack.get_blueprint_entities()
  -- A design of floor tiles only has no parts, but it is a blueprint all the same.
  local tiles = stack.get_blueprint_tiles()
  if (not entities or #entities == 0) and (not tiles or #tiles == 0) then
    local empty = library.read(parts[1])
    return say(player, { "lb.msg-no-parts", empty and empty.name or { "lb.a-design" } })
  end
  local hand = player.cursor_stack
  if not hand then
    return say(player, { "lb.msg-no-room" })
  end
  player.clear_cursor()
  if hand.valid_for_read then
    return say(player, { "lb.msg-give-hand-full" })
  end
  hand.set_stack({ name = "blueprint", count = 1 })
  -- The whole blueprint of the design: its grid snapping, tiles, icons and description come along with its parts.
  local copied = pcall(function()
    player.cursor_stack.import_stack(stack.export_stack())
  end)
  if not copied then
    if entities and #entities > 0 then
      player.cursor_stack.set_blueprint_entities(entities)
    end
    if tiles and #tiles > 0 then
      player.cursor_stack.set_blueprint_tiles(tiles)
    end
  end
  local design = library.read(parts[1])
  player.cursor_stack.label = design and design.name or parts[1]
  -- (in the hand only, as a blueprint taken from the library is: put away with Q it is gone, not one more blueprint in the inventory. The design is
  -- in the mod's list and the library.)
  pcall(function()
    player.cursor_stack_temporary = true
  end)
end

local handlers = {
  ["lb-capture"] = capture,
  ["lb-give"] = give,
  ["lb-list"] = list,
  -- /lb-profile on|off: every handler of the mod then writes how long it took to the game's log (factorio-current.log), to find what makes
  -- the game stutter; off by default and not saved across a game restart in any case that matters (it is a switch in the save).
  ["lb-profile"] = function(player, parts)
    local on = parts[1] ~= "off"
    storage.lb.perf = on and true or nil
    say(player, { on and "lb.cmd-profiling-on" or "lb.cmd-profiling-off" })
  end,
  -- /lb-flow-limit [belts]: the largest design (in belts) that the flow figures are worked out for. Anyone may set it (it is kept in the save, so
  -- every player sees the same figures); with no number it says what it is; "default" goes back to the mod setting.
  ["lb-flow-limit"] = function(player, parts)
    local given = parts[1]
    if given == "default" then
      storage.lb.flow_max_belts_override = nil
    elseif given then
      local belts = tonumber(given)
      if not belts or belts < 0 then
        return say(player, { "lb.cmd-usage", "/lb-flow-limit <belts>|default" })
      end
      storage.lb.flow_max_belts_override = math.floor(belts)
    end
    local setting = settings.global["lb-flow-max-belts"]
    say(player, { storage.lb.flow_max_belts_override and "lb.cmd-flow-limit-set" or "lb.cmd-flow-limit-setting",
      storage.lb.flow_max_belts_override or (setting and setting.value) or 500 })
  end,
  ["lb-open"] = function(player, parts)
    local ok, err = lab.open(player, parts[1] or "")
    if ok then
      say(player, { "lb.cmd-opened", parts[1] })
    else
      say(player, err)
    end
  end,
  ["lb-commit"] = function(player)
    local summary, err = lab.commit(player)
    if not summary then
      return say(player, err)
    end
    if summary.problems then
      return say(player, { "lb.cmd-invalid", table.concat(summary.problems, "; ") })
    end
    map.refresh()
    say(player, { "lb.cmd-saved", summary_text(summary) })
    if (summary.ignored_child_entities or 0) > 0 then
      say(player, { "lb.cmd-left-alone", summary.ignored_child_entities })
    end
  end,
  ["lb-track"] = track,
  ["lb-link"] = link,
  ["lb-unlink"] = unlink,
  ["lb-sync"] = function(player, parts)
    local summary
    if parts[1] then
      summary = sync.definition_changed(parts[1])
    else
      -- Queued and spread over the next ticks, like the periodic sweep.
      local queue = {}
      for _, instance in ipairs(instances.sorted()) do
        queue[#queue + 1] = instance.id
      end
      storage.lb.sweep = queue
      summary = { instances = #queue, conflicts = 0, queued = true }
    end
    map.refresh()
    say(player, summary_text(summary))
  end,
  -- /lb-before-removal: what the mod made for itself is taken out of the save, for removing the mod (a mod that is gone cannot do it): the
  -- surfaces of the editing area, the help pages and the background work are deleted and the forces it made merged into the player's. Not while
  -- anyone edits a design.
  ["lb-before-removal"] = function(player)
    -- (nor while a design is being opened or saved, a few steps a tick)
    local root = storage.lb.lab or {}
    if next(root.open or {}) or next(root.opening or {}) or next(root.committing or {}) then
      return say(player, { "lb.cmd-someone-editing" })
    end
    -- Only the mod's own surfaces (another mod's may begin with "lb-" too): the editing area, the help pages' scenes, the figures of placements
    -- with values of their own, the pictures of the merge window.
    local function own_surface(name)
      return name == lab.surface_name() or name == "lb-variants" or name:find("^lb%-help%-scenes") ~= nil or name:find("^lb%-merge%-view%-") ~= nil
    end
    local surfaces, forces = {}, {}
    for _, surface in pairs(game.surfaces) do
      local name = surface.name
      if own_surface(name) then
        game.delete_surface(name)
        surfaces[#surfaces + 1] = name
      end
    end
    -- (into the players' force; a game without one named so takes the force of the administrator who removes the mod)
    local into = game.forces.player and "player" or player.force.name
    for _, name in ipairs({ "lb-editor", "lb-preview", "lb-help-scenes" }) do
      if game.forces[name] and name ~= into then
        game.merge_forces(name, into)
        forces[#forces + 1] = name
      end
    end
    storage.lb.lab = nil
    -- (and the mod rests, so that its regular work does not make them anew, until a player uses its window, shortcut or keys: see runtime/base/perf.lua)
    storage.lb.dormant = true
    say(player, { "lb.cmd-removed", #surfaces > 0 and table.concat(surfaces, ", ") or { "lb.cmd-word-none" },
      #forces > 0 and table.concat(forces, ", ") or { "lb.cmd-word-none" } })
  end,
  ["lb-status"] = status,
  ["lb-resolve"] = resolve,
  ["lb-overlay"] = function(player)
    say(player, { map.toggle(player) and "lb.cmd-overlay-on" or "lb.cmd-overlay-off" })
  end,
}

function commands.names()
  local names = {}
  for name in pairs(handlers) do
    names[#names + 1] = name
  end
  table.sort(names)
  return names
end

-- Commands that skip the interface's rules (confirmations, the save-only rule for nesting,
-- the already-tracked check) are for administrators only. Everyone else uses the interface.
-- (and those that change how the mod runs for everyone: profiling makes every machine of the game write to its log every tick, the flow limit turns
-- the figures off for all, and a forced sync of everything is work for the whole game)
local ADMIN_ONLY = { ["lb-track"] = true, ["lb-link"] = true, ["lb-unlink"] = true, ["lb-capture"] = true,
  ["lb-commit"] = true, ["lb-open"] = true, ["lb-before-removal"] = true, ["lb-profile"] = true, ["lb-flow-limit"] = true, ["lb-sync"] = true }

function commands.dispatch(name, player, text)
  local handler = handlers[name]
  if not handler then
    return
  end
  if ADMIN_ONLY[name] and player and player.admin == false then
    return say(player, { "lb.cmd-admin-only" })
  end
  handler(player, split(text))
end

return commands
