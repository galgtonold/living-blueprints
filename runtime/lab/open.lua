local shared = require("runtime.lab.shared")
local library, expand, lab, SLOT_SIZE, state_root = shared.library, shared.expand, shared.lab, shared.SLOT_SIZE, shared.state_root
local editor_force, research_everything, make_test_part, surface, beyond_outline = shared.editor_force, shared.research_everything, shared.make_test_part, shared.surface, shared.beyond_outline
local slot_origin, clear_area, OUTLINE_ZOOM, FRAME_PAD, MAX_FRAME_ZOOM, content_box = shared.slot_origin, shared.clear_area, shared.OUTLINE_ZOOM, shared.FRAME_PAD, shared.MAX_FRAME_ZOOM, shared.content_box
local draw_outline = shared.draw_outline
local grow_area, needed_size = shared.grow_area, shared.needed_size
local progress = require("runtime.gui.progress")
local jobs = require("runtime.base.jobs")
local sharing = require("runtime.library.sharing")
local perf = require("runtime.base.perf")

-- Opening an editing area is done in steps, so that a very large design does not stop the game for seconds: `lab.open` does all of them at once
-- (what every caller that needs the area at once, and every test, uses); `lab.open_begin` and `lab.open_step` do a few at a time, with a bar
-- showing how far it is (see runtime/base/jobs.lua). What is kept between the steps is in `ctx`, which is in the save: plain values and entities,
-- so that every machine of a multiplayer game takes the same steps, and a player who joins in the middle finds the job where it is.
--   1 size     how large the area is, and what ground it needs
--   2 ground   the ground, some of its chunks a step
--   3 prepare  the area cleared, the research, the player's force
--   4 build    the design's blueprint is built (as ghosts)
--   5 real     the ghosts are made real buildings, a few hundred a step
--   6 session  drills and pumps, the outline, the session, the player's view
local REAL_PER_STEP = 800
local GROUND_PER_STEP = 25 -- chunks (a step of sixty took a tenth of a second)
-- (tests make the steps small, so that an opening lasts long enough to be saved in the middle)
local function per_step()
  return storage.lb.parts_per_step or REAL_PER_STEP
end

-- A switch to another design (lab.switch_in_place) has already closed the old edit: when the new one cannot be opened, the player goes back to
-- the world the old edit's way (character, place, held stack), or they would stay in the editing area with no edit at all.
local function return_from_switch(player, ctx)
  if ctx.switch and ctx.reopen and not ctx.returned and player and player.valid then
    ctx.returned = true
    if ctx.origin then
      clear_area(surface(), ctx.origin)
    end
    shared.return_player(player, ctx.reopen)
  end
end

local function fail(player, ctx, reason)
  if player.valid and ctx.original_force and player.index > 0 then
    player.force = ctx.original_force
  end
  state_root().opening = state_root().opening or {}
  state_root().opening[player.index] = nil
  -- (a switch opened step by step: nobody else is waiting to send the player back; one opened at once is sent back by switch_in_place)
  if ctx.async then
    return_from_switch(player, ctx)
  end
  return false, reason
end

-- Checks that the design can be opened and takes the player's place for it: nil and the reason, or the job to go on with.
function lab.open_begin(player, definition_id)
  if not library.exists(definition_id) then
    return nil, { "lb.reason-gone" }
  end
  -- Inside a vehicle the player cannot be moved to the editing area and back again; without a character only as god or in the game's map editor
  -- (sandbox games, scenarios), who are brought back to where they were and to that controller. (The test interface's stand-in player is not a
  -- game object, so it is not checked.)
  local without_character = player.valid and not player.character
    and (player.controller_type == defines.controllers.god or player.controller_type == defines.controllers.editor)
  if player.valid and (player.driving or (not player.character and not without_character)) then
    return nil, { "lb.reason-cannot-edit-here" }
  end
  local root = state_root()
  root.opening = root.opening or {}
  if root.open[player.index] or root.opening[player.index] then
    return nil, { "lb.reason-save-first" }
  end
  -- Players who are editing a design share the one editing area: whoever opens it while another is in it joins that edit.
  local host
  for _, index in ipairs(lab.participants(definition_id)) do
    local editor = game.get_player(index)
    if index ~= player.index and editor and editor.connected then
      host = host or index
    elseif index ~= player.index then
      -- The editor has left the game: their buildings and character are put back first.
      lab.abandon(index)
    end
  end
  for _, other in pairs(root.opening) do
    if other.definition_id == definition_id then
      return nil, { "lb.reason-someone-else" }
    end
  end
  -- (not while it is being saved: the area is being emptied)
  for _, saving in pairs(root.committing or {}) do
    if saving.definition_id == definition_id then
      return nil, { "lb.reason-saving-elsewhere" }
    end
  end
  if host then
    -- (a design that is private to its maker is not for another player to join, see runtime/library/sharing.lua)
    if not sharing.visible(definition_id, player) then
      return nil, { "lb.reason-someone-else" }
    end
    local ctx = { definition_id = definition_id, stage = 1, index = 1, started = game.tick, join = host }
    root.opening[player.index] = ctx
    return ctx
  end
  if beyond_outline(definition_id) then
    return nil, { "lb.reason-too-big" }
  end
  local ctx = { definition_id = definition_id, stage = 1, index = 1, started = game.tick }
  root.opening[player.index] = ctx
  return ctx
end

-- Stage 1: how large the area is, and what ground it needs.
local function stage_size(player, ctx)
  local definition_id = ctx.definition_id
  local lab_surface = surface()
  local origin = slot_origin(definition_id)
  -- The area is as large as the design needs, and never smaller than before. The whole outlined area gets ground,
  -- not only the design's part of it: the band around the design is built on too.
  local size = grow_area(lab_surface, origin, math.max(SLOT_SIZE, needed_size(definition_id)), true)
  -- (and the room above and to the left that a part of it reaches into)
  local _, lead_x, lead_y = needed_size(definition_id)
  shared.grow_lead(lab_surface, origin, lead_x, lead_y, true)
  -- (a design for a space platform has its hub at its corner, as the game has it on a platform: room around it on every side)
  local definition = library.read(definition_id)
  if definition and definition.surface == "space-platform" then
    shared.grow_lead(lab_surface, origin, lab.PLATFORM_LEAD, lab.PLATFORM_LEAD, true)
  end
  ctx.origin, ctx.size = origin, size
  ctx.ground = shared.ground_plan(shared.ground_for(origin))
  return true
end

-- Stage 2: the ground, some of its chunks a step (generating the map under a large area takes seconds).
local function stage_ground(player, ctx, budget)
  if not ctx.ground then
    return true
  end
  local timer = helpers.create_profiler()
  local done
  if budget == math.huge then
    done = shared.ground_step(surface(), ctx.ground, math.huge)
  else
    -- (an opening in steps asks for the chunks and lets the game generate them beside the game, then lays what remains at once: generating
    -- them in the step, at 7 to 8 ms a chunk, held each step up for some 200 ms)
    local lab_surface = surface()
    if not ctx.ground.asked then
      ctx.ground.asked = true
      for _, chunk in ipairs(ctx.ground.chunks) do
        lab_surface.request_to_generate_chunks({ x = chunk[1] * 32 + 16, y = chunk[2] * 32 + 16 }, 0)
      end
    end
    local waiting = 0
    for _, chunk in ipairs(ctx.ground.chunks) do
      if not lab_surface.is_chunk_generated(chunk) then
        waiting = waiting + 1
      end
    end
    ctx.ground.index = #ctx.ground.chunks - waiting
    done = waiting == 0 and shared.ground_step(lab_surface, ctx.ground, math.huge)
  end
  timer.stop()
  shared.timing({ "", "living-blueprints: opening, the ground: ", timer })
  if done then
    ctx.ground = nil
  end
  return done
end

-- Stage 3: the area is cleared, the research, the force.
local function stage_prepare(player, ctx)
  local timer = helpers.create_profiler()
  local lab_surface = surface()
  clear_area(lab_surface, ctx.origin)
  timer.stop()
  shared.timing({ "", "living-blueprints: opening, clearing: ", timer })
  timer.reset()
  -- The player is on the editor force from here until the edit ends, so what they build belongs to it. (Building the session again for
  -- players who are in it already, see lab.rebuild_session: they are on it, and their way back is kept.)
  ctx.original_force = ctx.reopen and ctx.reopen.original_force or player.force.name
  local editor = editor_force()
  if ctx.reopen then
    timer.stop()
    return true
  end
  -- (The test stand-in, which is no real player, stays on its own force.)
  if player.index > 0 then
    research_everything(editor)
    -- (the hands, belt stacks and mining productivity as the game has them, unless set in the research window)
    if lab.apply_research_settings then
      lab.apply_research_settings(editor, game.forces[ctx.original_force])
    end
    timer.stop()
    shared.timing({ "", "living-blueprints: opening, researching: ", timer })
    timer.reset()
    pcall(function() player.clear_recipe_notifications() end)
    -- Remembered outside the session too, so a player never stays on the editor force.
    storage.lb.editor_origin = storage.lb.editor_origin or {}
    storage.lb.editor_origin[player.index] = ctx.original_force
    -- (the player takes the editor's force only when the opening is done and they are in it, see stage_session: until then they walk their
    -- own world, where a force with every technology would let them craft what their own has not researched)
  end
  return true
end

-- Stage 4: the design's blueprint is built, as ghosts.
local function stage_build(player, ctx)
  local timer = helpers.create_profiler()
  local definition_id, origin, size = ctx.definition_id, ctx.origin, ctx.size
  local lab_surface = surface()
  local editor = player.index > 0 and editor_force() or player.force
  local stack = library.editing_stack(definition_id)
  local definition = library.read(definition_id)
  -- (the editing area takes the conditions of where the design is built before it is built: what only stands without air, the crushers and
  -- thrusters of a platform, was refused on Nauvis's, and the design did not open)
  lab.apply_location(definition.surface)
  local expected = 0
  for _ in pairs(definition.elements) do
    expected = expected + 1
  end

  -- Factorio centres a blueprint on its bounding box when it is built. Building at the
  -- slot origin plus that centre puts every element exactly where the design defines it.
  local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
  local ok_contents, contents = pcall(expand.local_elements, library.read_all(), definition_id, nil, true)
  -- (the drills and pumps among them, which the game builds only with ore or water under them, are put back by hand in the last step)
  local drills = {}
  for _, element_state in pairs(ok_contents and contents or {}) do
    left, top = math.min(left, element_state.position.x), math.min(top, element_state.position.y)
    right, bottom = math.max(right, element_state.position.x), math.max(bottom, element_state.position.y)
    local prototype = prototypes.entity[element_state.name]
    if lab.is_direct_part(prototype) then
      drills[#drills + 1] = { name = element_state.name, position = { x = element_state.position.x, y = element_state.position.y },
        direction = element_state.direction }
      -- (not counted among what the blueprint must build: a design of drills alone builds nothing here, and opened all the same)
      expected = expected - 1
    end
  end
  -- Tiles count for the blueprint's size as well.
  for _, tile in ipairs(definition.tiles or {}) do
    left, top = math.min(left, tile.x + 0.5), math.min(top, tile.y + 0.5)
    right, bottom = math.max(right, tile.x + 0.5), math.max(bottom, tile.y + 0.5)
  end
  local centre = left < math.huge and { x = (left + right) / 2, y = (top + bottom) / 2 }
    or { x = size / 2, y = size / 2 }
  local build_at = { x = origin.x + centre.x, y = origin.y + centre.y }

  -- The design's own tiles are laid first, as real tiles: a part that stands only on such a floor (a space building of Space Exploration, on its
  -- platform scaffold) cannot be built as a ghost over a tile that is itself only a ghost yet, and the design did not open.
  local floor = {}
  for _, tile in ipairs(definition.tiles or {}) do
    if prototypes.tile[tile.name] then
      floor[#floor + 1] = { name = tile.name, position = { x = origin.x + tile.x, y = origin.y + tile.y } }
    end
  end
  if #floor > 0 then
    pcall(lab_surface.set_tiles, floor, true, false, true, false)
  end

  -- The design's grid snapping would move its parts when it is built; it is switched off for this build.
  local grid, absolute = stack.blueprint_snap_to_grid, stack.blueprint_absolute_snapping
  stack.blueprint_snap_to_grid = nil
  storage.lb.suppress_tracking = game.tick
  -- (built where the game centres it, which may not be where the parts are meant to stand: if so, it is built again shifted back)
  local ok, built = lab.build_aligned(stack, { surface = lab_surface, force = editor, position = build_at, build_mode = defines.build_mode.forced,
    raise_built = false }, ok_contents and contents or nil, function(element)
    return { x = origin.x + element.position.x, y = origin.y + element.position.y }
  end)
  storage.lb.suppress_tracking = nil
  if grid then
    stack.blueprint_snap_to_grid = grid
    stack.blueprint_absolute_snapping = absolute
  end
  if not ok then
    log("living-blueprints: could not build the design in the editing area: " .. tostring(built))
    return fail(player, ctx, { "lb.reason-slot" })
  end
  if expected > 0 and (not built or #built == 0) then
    return fail(player, ctx, { "lb.reason-slot" })
  end
  timer.stop()
  shared.timing({ "", "living-blueprints: opening, building the design: ", timer })
  timer.reset()
  -- The test parts from the last time stand there again.
  for _, part in ipairs(definition.tests or {}) do
    make_test_part(lab_surface, editor, origin, part)
  end
  -- (and its requester chests are filled as they were set to be)
  for _, fill in ipairs(type(definition.requester_fills) == "table" and definition.requester_fills or {}) do
    if type(fill) == "table" and type(fill.x) == "number" and type(fill.y) == "number" then
      for _, chest in ipairs(lab_surface.find_entities_filtered({ position = { origin.x + fill.x, origin.y + fill.y }, type = "logistic-container" })) do
        shared.supply.set_requester_fill(chest, fill.fill ~= false, type(fill.skip) == "table" and fill.skip or {})
      end
    end
  end
  -- So do the design's trains, on the rails the design has (a train that cannot stand there is left out).
  if definition.trains and #definition.trains > 0 then
    local holder = game.create_inventory(1)
    local train_stack = holder[1]
    train_stack.set_stack({ name = "blueprint", count = 1 })
    pcall(function()
      train_stack.set_blueprint_entities(definition.trains)
      for _, ghost in pairs(train_stack.build_blueprint({ surface = lab_surface, force = editor,
          position = { x = origin.x, y = origin.y }, build_mode = defines.build_mode.forced, raise_built = false }) or {}) do
        if ghost.valid and ghost.type == "entity-ghost" then
          pcall(function() ghost.silent_revive({ raise_revive = false }) end)
        end
      end
    end)
    holder.destroy()
  end
  local ghosts = {}
  for _, ghost in pairs(built or {}) do
    ghosts[#ghosts + 1] = ghost
  end
  ctx.ghosts, ctx.drills = ghosts, drills
  ctx.empty = left == math.huge
  if not ctx.empty then
    ctx.left, ctx.top, ctx.right, ctx.bottom = left, top, right, bottom
  end
  ctx.centre = centre
  -- The parts that stand for the design's own elements (to bind them to their parameters again) and those of linked children.
  ctx.restored, ctx.child_parts = {}, {}
  timer.stop()
  shared.timing({ "", "living-blueprints: opening, the plan of the design: ", timer })
  return true
end

-- Stage 5: the design's own parts stand there as real buildings, as they will be in the world. A linked child's parts stay plans: they belong to
-- the child design and are only shown here. Returns whether it is done.
local function stage_real(player, ctx, budget)
  local timer = helpers.create_profiler()
  local definition_id = ctx.definition_id
  local ghosts, restored, child_parts = ctx.ghosts, ctx.restored, ctx.child_parts
  local last = math.min(#ghosts, ctx.index + budget - 1)
  for number = ctx.index, last do
    local ghost = ghosts[number]
    if ghost.valid and ghost.type == "tile-ghost" then
      -- The design's own tiles stand as real tiles, like its buildings.
      pcall(function() ghost.silent_revive() end)
    elseif ghost.valid and ghost.type == "entity-ghost" then
      local tags = ghost.tags
      local own = tags == nil or (tags.lb_el ~= nil and not string.find(tags.lb_el, "/", 1, true)
        and (tags.lb_def == nil or tags.lb_def == definition_id))
      if own then
        local real = lab.make_real(ghost)
        if real and real.valid and real.type ~= "entity-ghost" and tags and tags.lb_el then
          restored[#restored + 1] = { entity = real, element = tags.lb_el }
        end
      elseif tags and tags.lb_el and tags.lb_def == definition_id then
        -- A part of a linked child: it stands as a real building too, remembered by the link it belongs to.
        local link_id = string.match(tags.lb_el, "^(.-)/")
        local real = link_id and lab.make_real(ghost)
        if real and real.valid and real.type ~= "entity-ghost" then
          child_parts[#child_parts + 1] = { entity = real, key = "s:" .. link_id }
        end
      end
    end
  end
  ctx.index = last + 1
  timer.stop()
  shared.timing({ "", "living-blueprints: opening, making parts real: ", timer })
  if ctx.index > #ghosts then
    ctx.ghosts = nil
    return true
  end
  return false
end

-- Where the player was looking from when the edit began, when it was the remote view (the map, or another surface): the edit ends there again,
-- not at the character. nil for the character's own view.
local function remote_view(player)
  if player.valid and player.controller_type == defines.controllers.remote then
    return { surface_index = player.surface.index, position = { x = player.position.x, y = player.position.y } }
  end
end

-- The player switches to the god controller (builds without a character, not limited by reach). The hand is emptied by the switch, so what was
-- held is put back in it afterwards; gives what was held ({ string } of a blueprint and the like, or { count } of any other item by name and count).
local function to_god_controller(player)
  local held = player.cursor_stack
  local held_string, held_count, parked
  if held and held.valid_for_read then
    -- The stack itself is put away in an inventory of the mod's, as it is (quality, health, spoilage), and comes back when the edit ends; the
    -- hand in the editing area holds a copy (a blueprint written out and read in again; any other item by name, count and quality).
    local ok, exported = pcall(held.export_stack)
    if ok then
      held_string = exported
    else
      held_count = { name = held.name, count = held.count, quality = held.quality and held.quality.name or nil }
    end
    parked = game.create_inventory(1)
    parked[1].swap_stack(held)
  end
  -- The character left standing cannot be killed while its player edits (biters, a train, a volcano): the player would come back without one.
  local character = player.character
  local destructible
  if character and character.valid then
    destructible = character.destructible
    character.destructible = false
  end
  player.set_controller({ type = defines.controllers.god })
  lab.stock_undergrounds(player)
  if player.cursor_stack and not player.cursor_stack.valid_for_read then
    if held_string then
      player.cursor_stack.import_stack(held_string)
    elseif held_count then
      player.cursor_stack.set_stack(held_count)
    end
  end
  return { parked = parked, destructible = destructible }
end

-- The zoom that shows a box of tiles_x by tiles_y tiles whole on the player's screen, within the limits the outline sets.
local function frame_zoom(player, tiles_x, tiles_y)
  local resolution = player.display_resolution
  local scale = player.display_scale or 1
  local fit = math.min(resolution.width / (tiles_x * 32 * scale), resolution.height / (tiles_y * 32 * scale))
  return math.max(OUTLINE_ZOOM, math.min(fit, MAX_FRAME_ZOOM))
end

-- Stage 6: drills and pumps, the outline, the session, the player's view.
local function stage_session(player, ctx)
  local timer = helpers.create_profiler()
  local root = state_root()
  local definition_id, origin, original_force = ctx.definition_id, ctx.origin, ctx.original_force
  local lab_surface = surface()
  local definition = library.read(definition_id)
  local restored, child_parts, centre = ctx.restored, ctx.child_parts, ctx.centre
  -- Drills and pumps of the design that the game did not build (it builds none without ore or water under it) stand
  -- there as well, started like those placed by hand.
  for _, drill in ipairs(ctx.drills) do
    local position = { x = origin.x + drill.position.x, y = origin.y + drill.position.y }
    if #lab_surface.find_entities_filtered({ name = drill.name, position = position, radius = 0.6 }) == 0 then
      local made = lab_surface.create_entity({ create_build_effect_smoke = false, name = drill.name, position = position,
        direction = drill.direction or 0, force = player.index > 0 and editor_force() or player.force, raise_built = false })
      shared.supply.register(made)
    end
  end

  -- The editing area is shown with the lab tiles only; the orange box marks the design.
  local outline_edge, outline_key = draw_outline(lab_surface, player, content_box(lab_surface, origin))
  -- Editing gives the player unlimited items and real buildings; the old setting comes back at the end.
  local cheat = false
  if player.valid then
    cheat = player.cheat_mode
  end
  if player.valid and not ctx.reopen then
    player.cheat_mode = true
  end
  local reopen = ctx.reopen
  -- (what is the player's own: from their record when the session is built again for players who are in it, else read now; "or" would take
  -- a false or a missing value of the record for "not there")
  local function own(key, fresh)
    if reopen then
      return reopen[key]
    end
    return fresh
  end
  local session = {
    -- What the metadata panel edits; it is applied to the design when the edit is saved.
    meta = { name = definition.name, description = definition.description or "", group = definition.group,
      icons = library.read(definition_id).icons or {}, snap = library.read(definition_id).snap,
      params = library.read(definition_id).params or {}, param_counter = library.read(definition_id).param_counter,
      ask_params = library.read(definition_id).ask_params, surface = definition.surface,
      -- (a name made from what it makes, which goes on following that until a player types one: see lab.set_meta)
      auto_name = definition.auto_name or nil,
      -- (and icons made so, until a player chooses some; a design saved before this was kept, with a name made so, counts as following too)
      auto_icons = library.icons_follow(library.read(definition_id)) },
    -- Saved child links the player removed in this edit; they are removed from the design on Save.
    removed = {},
    original_force = original_force,
    cheat = own("cheat", cheat),
    character = own("character", player.valid and player.character or nil),
    definition = definition_id,
    origin = origin,
    -- The character's place, not the camera's: the camera may be looking elsewhere.
    return_to = own("return_to", player.character and {
      surface_index = player.character.surface.index,
      position = { x = player.character.position.x, y = player.character.position.y },
    } or (player.valid and { surface_index = player.surface.index, position = { x = player.position.x, y = player.position.y } }) or nil),
    -- (the controller of a player with no character, god or the map editor, given back when the edit ends)
    controller = own("controller", player.valid and not player.character and player.controller_type or nil),
    -- (and the remote view the player looked through, if any: see remote_view)
    view = own("view", remote_view(player)),
    edge = outline_edge,
    outline_key = outline_key,
    -- The whole outline must be on screen; the player's own zoom comes back when the edit ends.
    zoom = own("zoom", player.zoom),
    -- (whose way back and view are the session's own fields; the others', in members)
    host_index = player.index,
    held = own("held", nil),
  }
  session.opened_tick = game.tick
  -- (what the panels last showed of the metadata, to tell when another player changed it; see control.lua)
  session.meta_key = helpers.table_to_json(session.meta)
  root.open[player.index] = session
  root.opening[player.index] = nil
  timer.stop()
  shared.timing({ "", "living-blueprints: opening, drills and outline: ", timer })
  timer.reset()
  for _, part in ipairs(child_parts) do
    lab.track_child(session, part.entity, part.key)
  end
  session.tests_key = lab.tests_key(session)
  lab.restore_bindings(session, restored, definition)
  if player.valid then
    lab.refresh_markers(player)
    -- (parts set by a formula show what it works out to now: a blueprint saved before they followed it opens as it builds)
    lab.show_values(player, true)
  end
  session.params_key = lab.params_key(session)
  lab.remember_child_values(player)
  -- The player builds from the god controller: the character stays where it is, and the editing
  -- area has no visible character on it. Building is not limited by reach there.
  if player.valid and not ctx.reopen and player.controller_type ~= defines.controllers.god then
    session.held = to_god_controller(player)
  end
  -- Then the editor's force, which has every technology (see stage_prepare): set with no character under the player, so the character left
  -- standing keeps its own.
  if player.valid and player.index > 0 then
    player.force = editor_force()
  end
  timer.stop()
  shared.timing({ "", "living-blueprints: opening, bindings and markers: ", timer })
  timer.reset()
  if ctx.reopen and not ctx.switch then
    -- (a session built again: the players stand where they were, with the view they had)
    return true
  end
  -- Stand over the design's own contents, not the empty middle of the tiled area.
  player.teleport({ x = origin.x + centre.x, y = origin.y + centre.y }, lab_surface)
  -- Set after the teleport, which can reset the view. The camera frames the design with room to build
  -- around it, so a small design is not lost in the middle of a far-out view.
  if player.valid then
    -- An empty design starts with a view about as wide as a small build.
    local tiles_x, tiles_y = 30, 30
    if not ctx.empty then
      tiles_x, tiles_y = (ctx.right - ctx.left) + 1 + 2 * FRAME_PAD, (ctx.bottom - ctx.top) + 1 + 2 * FRAME_PAD
    end
    player.zoom = frame_zoom(player, tiles_x, tiles_y)
  end
  return true
end

-- Joining an edit that is open: no building, the area stands there already. The player is on the editor force and in the editing area like the first
-- editor, with what is theirs alone (where they came from, their hand and view) kept in session.members. Returns true, or false and the reason.
local function stage_join(player, ctx)
  local root = state_root()
  -- (the edit is found among the players who are in it now: the one who was in it when the joining began may have left)
  local session, host
  for _, index in ipairs(lab.participants(ctx.definition_id)) do
    if index ~= player.index then
      session, host = root.open[index], index
      break
    end
  end
  if not session then
    return fail(player, ctx, { "lb.reason-gone" })
  end
  storage.lb.lab_buttons = storage.lb.lab_buttons or {}
  storage.lb.lab_buttons[player.index] = storage.lb.lab_buttons[host]
  local lab_surface = surface()
  local origin = session.origin
  local member = {
    original_force = player.force.name,
    character = player.valid and player.character or nil,
    controller = player.valid and not player.character and player.controller_type or nil,
    return_to = player.character and {
      surface_index = player.character.surface.index,
      position = { x = player.character.position.x, y = player.character.position.y },
    } or (player.valid and { surface_index = player.surface.index, position = { x = player.position.x, y = player.position.y } }) or nil,
    view = remote_view(player),
    zoom = player.zoom,
    cheat = player.valid and player.cheat_mode or false,
  }
  if player.index > 0 then
    pcall(function() player.clear_recipe_notifications() end)
    storage.lb.editor_origin = storage.lb.editor_origin or {}
    storage.lb.editor_origin[player.index] = member.original_force
  end
  if player.valid then
    player.cheat_mode = true
  end
  session.members = session.members or {}
  session.members[player.index] = member
  root.open[player.index] = session
  root.opening[player.index] = nil
  if player.valid and player.controller_type ~= defines.controllers.god then
    member.held = to_god_controller(player)
  end
  -- (the editor's force after the controller, as for the one who opened it: the character left standing keeps its own)
  if player.valid and player.index > 0 then
    player.force = editor_force()
  end
  -- Stand over what is built, and see all of it.
  local box = content_box(lab_surface, origin)
  player.teleport({ x = (box.left + box.right) / 2, y = (box.top + box.bottom) / 2 }, lab_surface)
  if player.valid then
    player.zoom = frame_zoom(player, (box.right - box.left) + 1 + 2 * FRAME_PAD, (box.bottom - box.top) + 1 + 2 * FRAME_PAD)
    lab.refresh_markers(player)
  end
  return true
end

local STAGES = { stage_size, stage_ground, stage_prepare, stage_build, stage_real, stage_session }
-- (what the bar says of each stage: the locale's stage-* texts)
local STAGE_NAMES = { { "lb.stage-measuring" }, { "lb.stage-ground" }, { "lb.stage-preparing" }, { "lb.stage-building" }, { "lb.stage-making-real" },
  { "lb.stage-session" } }

-- Does the next piece of the opening. Returns (finished, ok, reason): not finished yet; or finished and opened (true) or refused (false and why).
-- `budget` is how many parts to make real in a step.
function lab.open_step(player, ctx, budget)
  if ctx.join then
    local ok, why = stage_join(player, ctx)
    return true, ok, why
  end
  local stage = ctx.stage
  local timer = perf.stages("opening")
  local ran, done, why = pcall(STAGES[stage], player, ctx, budget or REAL_PER_STEP)
  timer("stage " .. stage .. " " .. tostring(STAGE_NAMES[stage] and (STAGE_NAMES[stage][1] or STAGE_NAMES[stage]) or ""))
  if not ran then
    -- (a stage that fails ends the opening: its record and its part-built area go, the player's force comes back)
    log("living-blueprints: opening failed in stage " .. stage .. ": " .. tostring(done))
    lab.open_abort(player.index)
    return true, false, { "lb.msg-click-failed" }
  end
  if done == false and why ~= nil then
    return true, false, why -- (stage_build refused: fail() gave the reason as its second value)
  end
  if (stage == 2 or stage == 5) and not done then
    return false
  end
  if not done then
    return true, false, why
  end
  if stage == #STAGES then
    return true, true
  end
  ctx.stage, ctx.index = stage + 1, 1
  return false
end

-- How far an opening is, 0 to 1, and what it is doing.
function lab.open_progress(ctx)
  if ctx.join then
    return 0, STAGE_NAMES[6]
  end
  local fraction = (ctx.stage - 1) / #STAGES
  if ctx.stage == 5 and ctx.ghosts then
    fraction = fraction + (ctx.index / math.max(#ctx.ghosts, 1)) / #STAGES
  elseif ctx.stage == 2 and ctx.ground then
    fraction = fraction + (ctx.ground.index / math.max(#ctx.ground.chunks, 1)) / #STAGES
  end
  return fraction, STAGE_NAMES[ctx.stage]
end

-- Opens a definition in the lab for the player, all at once.
function lab.open(player, definition_id)
  local ctx, why = lab.open_begin(player, definition_id)
  if not ctx then
    return false, why
  end
  while true do
    local finished, ok, reason = lab.open_step(player, ctx, math.huge)
    if finished then
      return ok, reason
    end
  end
end

function lab.is_opening(player)
  local opening = state_root().opening
  return opening ~= nil and opening[player.index] ~= nil
end

-- The edit of a design is built again from the design as it is stored, for the players who stay in it (one of them left after saving): their
-- working copy is then the stored design, with nothing of the saved edit left over (links added in it, parts of designs inside, what was bound
-- to parameters). They stand where they were. `old` is the session as it was; `indices` the players who stay. Returns whether it worked; if
-- not, they are all out of the edit.
function lab.rebuild_session(old, indices)
  local root = state_root()
  local records = {}
  for _, index in ipairs(indices) do
    records[index] = (old.members and old.members[index]) or shared.way_back(old)
    root.open[index] = nil
  end
  shared.release_drawings(old, indices[1])
  local host = game.get_player(indices[1])
  local ok, why = false, nil
  if host and host.valid then
    local ctx = { definition_id = old.definition, stage = 1, index = 1, started = game.tick, reopen = records[indices[1]] }
    root.opening = root.opening or {}
    root.opening[host.index] = ctx
    while true do
      local finished, opened, reason = lab.open_step(host, ctx, math.huge)
      if finished then
        ok, why = opened, reason
        break
      end
    end
    root.opening[host.index] = nil
  end
  local session = ok and root.open[indices[1]] or nil
  if not session then
    log("living-blueprints: could not build the edit again after a save: " .. tostring(why and why[1] or why))
    for _, index in ipairs(indices) do
      local player = game.get_player(index)
      root.open[index] = nil
      if player and player.valid then
        shared.return_player(player, shared.way_back(records[index]))
      end
    end
    clear_area(surface(), slot_origin(old.definition))
    return false
  end
  session.members = session.members or {}
  for number = 2, #indices do
    local index = indices[number]
    session.members[index] = records[index]
    root.open[index] = session
    storage.lb.lab_buttons = storage.lb.lab_buttons or {}
    storage.lb.lab_buttons[index] = storage.lb.lab_buttons[indices[1]]
  end
  return true
end

-- Drops an opening that is under way (the player left, or the game was asked to): what was built is cleared and the player is as before.
function lab.open_abort(player_index)
  local root = state_root()
  local ctx = root.opening and root.opening[player_index]
  if not ctx then
    return
  end
  root.opening[player_index] = nil
  if ctx.origin then
    clear_area(surface(), ctx.origin)
  end
  local player = game.get_player(player_index)
  if player and player.valid and ctx.original_force and player.index > 0 then
    player.force = game.forces[ctx.original_force] or game.forces.player
  end
  return_from_switch(player, ctx)
  progress.hide(player)
end

-- Starts opening a design a few steps at a time (see lab.open_tick); returns false and the reason when it cannot be opened.
function lab.open_async(player, definition_id)
  local ctx, why = lab.open_begin(player, definition_id)
  if not ctx then
    return false, why
  end
  ctx.async = true
  return true
end

-- Another design opened while one is edited, by a player alone in its edit: the edit is thrown away and the other one opened without the player
-- leaving the editing area. Going out to the world and back closed the windows the player had open (the game closes them when the view changes)
-- and showed the world for a moment. The way back (character, place, view, force) is the old edit's, kept by the new one. Returns started and why
-- not, as lab.open_async; nil when it cannot be done this way (others in the edit, or it is being saved): the caller goes the long way.
function lab.switch_in_place(player, definition_id, async)
  local root = state_root()
  local old = root.open[player.index]
  if not old or shared.others_in(root, player.index, old) then
    return nil
  end
  for _, saving in pairs(root.committing or {}) do
    if saving.definition_id == old.definition then
      return nil
    end
  end
  -- (the way back of this player: the edit's own one when they opened it, or theirs among its members when they joined it - the one who opened
  -- it may have left it to them; sent back the opener's way, they took that player's character, place and force, and their own hand was lost)
  local mine = (old.members and old.members[player.index]) or old
  local record = shared.way_back(mine)
  clear_area(surface(), old.origin)
  shared.close_session(root, player.index)
  lab.drop_unsaved_new(old.definition)
  local ctx, why = lab.open_begin(player, definition_id)
  if not ctx then
    -- (it could not be opened: the player goes back as from any edit)
    shared.return_player(player, record)
    return false, why
  end
  ctx.reopen, ctx.switch = record, true
  if async then
    ctx.async = true
    return true
  end
  while true do
    local finished, ok, reason = lab.open_step(player, ctx, math.huge)
    if finished then
      if not ok then
        shared.return_player(player, record)
      end
      return ok, reason
    end
  end
end

-- Every tick: a step of each opening under way. Returns the ones that ended, { player =, ok =, reason = }, for whoever asked to open them.
function lab.open_tick()
  return jobs.run(state_root().opening, {
    label = "lab.open_step", title = "lb.working-on", first = STAGE_NAMES[1], abort = lab.open_abort,
    step = function(player, ctx)
      local finished, ok, reason = lab.open_step(player, ctx, per_step())
      return finished and { ok = ok, reason = reason } or nil
    end,
    progress = lab.open_progress,
  })
end
