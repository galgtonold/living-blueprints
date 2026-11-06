local shared = require("runtime.lab_shared")
local library, expand, lab, SLOT_SIZE, MARGIN, state_root = shared.library, shared.expand, shared.lab, shared.SLOT_SIZE, shared.MARGIN, shared.state_root
local editor_force, research_everything, make_test_part, surface, ensure_ground, beyond_outline = shared.editor_force, shared.research_everything, shared.make_test_part, shared.surface, shared.ensure_ground, shared.beyond_outline
local slot_origin, clear_area, OUTLINE_ZOOM, FRAME_PAD, MAX_FRAME_ZOOM, content_box = shared.slot_origin, shared.clear_area, shared.OUTLINE_ZOOM, shared.FRAME_PAD, shared.MAX_FRAME_ZOOM, shared.content_box
local draw_outline = shared.draw_outline
local grow_area, needed_size = shared.grow_area, shared.needed_size

-- Opens a definition in the lab for the player.
function lab.open(player, definition_id)
  if not library.exists(definition_id) then
    return false, { "lb.reason-gone" }
  end
  -- Without a character, or inside a vehicle, the player cannot be moved to the editing area and
  -- back again. (The test interface's stand-in player is not a game object, so it is not checked.)
  if player.valid and (not player.character or player.driving) then
    return false, { "lb.reason-cannot-edit-here" }
  end
  local root = state_root()
  if root.open[player.index] then
    return false, { "lb.reason-save-first" }
  end
  -- One editor per design: two players in the same slot would overwrite each other.
  for index, open in pairs(root.open) do
    if index ~= player.index and open.definition == definition_id then
      local editor = game.get_player(index)
      if editor and editor.connected then
        return false, { "lb.reason-someone-else" }
      end
      -- The editor has left the game: their buildings and character are put back first.
      lab.abandon(index)
    end
  end
  -- (how long each part of opening takes goes in the game's log, for when it feels slow)
  local timer = helpers.create_profiler()
  local lab_surface = surface()
  local origin = slot_origin(definition_id)
  if beyond_outline(definition_id) then
    return false, { "lb.reason-too-big" }
  end
  -- The area is as large as the design needs, and never smaller than before. The whole outlined area gets ground,
  -- not only the design's part of it: the band around the design is built on too.
  local size = grow_area(lab_surface, origin, math.max(SLOT_SIZE, needed_size(definition_id)))
  ensure_ground(lab_surface, { x = origin.x - MARGIN, y = origin.y - MARGIN }, size + 2 * MARGIN)
  clear_area(lab_surface, origin)
  timer.stop()
  log({ "", "linked-blueprints: opening, the ground: ", timer })
  timer.reset()
  -- The player is on the editor force from here until the edit ends, so what they build belongs to it.
  local original_force = player.force.name
  local editor = editor_force()
  -- (The test stand-in, which is no real player, stays on its own force.)
  if player.index > 0 then
    research_everything(editor)
    timer.stop()
    log({ "", "linked-blueprints: opening, researching: ", timer })
    timer.reset()
    pcall(function() player.clear_recipe_notifications() end)
    -- Remembered outside the session too, so a player never stays on the editor force.
    storage.lb.editor_origin = storage.lb.editor_origin or {}
    storage.lb.editor_origin[player.index] = original_force
    player.force = editor
    timer.stop()
    log({ "", "linked-blueprints: opening, changing the force: ", timer })
    timer.reset()
  else
    editor = player.force
  end

  local stack = library.editing_stack(definition_id)
  local definition = library.read(definition_id)
  local expected = 0
  for _ in pairs(definition.elements) do
    expected = expected + 1
  end

  -- Factorio centres a blueprint on its bounding box when it is built. Building at the
  -- slot origin plus that centre puts every element exactly where the design defines it.
  local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
  local ok_contents, contents = pcall(expand.local_elements, library.read_all(), definition_id, nil, true)
  for _, element_state in pairs(ok_contents and contents or {}) do
    left, top = math.min(left, element_state.position.x), math.min(top, element_state.position.y)
    right, bottom = math.max(right, element_state.position.x), math.max(bottom, element_state.position.y)
  end
  -- Tiles count for the blueprint's size as well.
  for _, tile in ipairs(definition.tiles or {}) do
    left, top = math.min(left, tile.x + 0.5), math.min(top, tile.y + 0.5)
    right, bottom = math.max(right, tile.x + 0.5), math.max(bottom, tile.y + 0.5)
  end
  local centre = left < math.huge and { x = (left + right) / 2, y = (top + bottom) / 2 }
    or { x = size / 2, y = size / 2 }
  local build_at = { x = origin.x + centre.x, y = origin.y + centre.y }

  -- The design's grid snapping would move its parts when it is built; it is switched off for this build.
  local grid, absolute = stack.blueprint_snap_to_grid, stack.blueprint_absolute_snapping
  stack.blueprint_snap_to_grid = nil
  storage.lb.suppress_tracking = true
  local ok, built = pcall(function()
    return stack.build_blueprint({
      surface = lab_surface,
      force = player.force,
      position = build_at,
      build_mode = defines.build_mode.forced,
      raise_built = false,
    })
  end)
  storage.lb.suppress_tracking = false
  if grid then
    stack.blueprint_snap_to_grid = grid
    stack.blueprint_absolute_snapping = absolute
  end
  if not ok then
    log("linked-blueprints: could not build the design in the editing area: " .. tostring(built))
    player.force = original_force
    return false, { "lb.reason-slot" }
  end
  if expected > 0 and (not built or #built == 0) then
    player.force = original_force
    return false, { "lb.reason-slot" }
  end
  timer.stop()
  log({ "", "linked-blueprints: opening, building the design: ", timer })
  timer.reset()
  -- The test parts from the last time stand there again.
  for _, part in ipairs(definition.tests or {}) do
    make_test_part(lab_surface, editor, origin, part)
  end
  -- So do the design's trains, on the rails the design has (a train that cannot stand there is left out).
  if definition.trains and #definition.trains > 0 then
    local holder = game.create_inventory(1)
    local stack = holder[1]
    stack.set_stack({ name = "blueprint", count = 1 })
    pcall(function()
      stack.set_blueprint_entities(definition.trains)
      for _, ghost in pairs(stack.build_blueprint({ surface = lab_surface, force = editor,
          position = { x = origin.x, y = origin.y }, build_mode = defines.build_mode.forced, raise_built = false }) or {}) do
        if ghost.valid and ghost.type == "entity-ghost" then
          pcall(function() ghost.revive({ raise_revive = false }) end)
        end
      end
    end)
    holder.destroy()
  end
  -- The design's own parts stand there as real buildings, as they will be in the world. A linked
  -- child's parts stay plans: they belong to the child design and are only shown here.
  local child_parts = {}
  -- The parts that stand for the design's own elements, to bind them to their parameters again.
  local restored = {}
  for _, ghost in pairs(built or {}) do
    if ghost.valid and ghost.type == "tile-ghost" then
      -- The design's own tiles stand as real tiles, like its buildings.
      pcall(function() ghost.revive() end)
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

  timer.stop()
  log({ "", "linked-blueprints: opening, making the parts real: ", timer })
  timer.reset()
  -- Drills and pumps of the design that the game did not build (it builds none without ore or water under it) stand
  -- there as well, started like those placed by hand.
  for _, element_state in pairs(ok_contents and contents or {}) do
    local prototype = prototypes.entity[element_state.name]
    if prototype and (prototype.type == "mining-drill" or prototype.type == "offshore-pump") then
      local position = { x = origin.x + element_state.position.x, y = origin.y + element_state.position.y }
      if #lab_surface.find_entities_filtered({ name = element_state.name, position = position, radius = 0.6 }) == 0 then
        local made = lab_surface.create_entity({ name = element_state.name, position = position,
          direction = element_state.direction or 0, force = player.force, raise_built = false })
        shared.supply.register(made)
      end
    end
  end

  -- The editing area is shown with the lab tiles only; the orange box marks the design.
  local fill
  local outline_edge, outline_key = draw_outline(lab_surface, player, content_box(lab_surface, origin))
  -- Editing gives the player unlimited items and real buildings; the old setting comes back at the end.
  local cheat = false
  if player.valid then
    cheat = player.cheat_mode
  end
  if player.valid then
    player.cheat_mode = true
  end
  local session = {
    -- What the metadata panel edits; it is applied to the design when the edit is saved.
    meta = { name = definition.name, description = definition.description or "", group = definition.group,
      icons = library.read(definition_id).icons or {}, snap = library.read(definition_id).snap,
      params = library.read(definition_id).params or {}, param_counter = library.read(definition_id).param_counter,
      ask_params = library.read(definition_id).ask_params },
    -- Saved child links the player removed in this edit; they are removed from the design on Save.
    removed = {},
    original_force = original_force,
    fill = fill,
    cheat = cheat,
    character = player.valid and player.character or nil,
    definition = definition_id,
    origin = origin,
    -- The character's place, not the camera's: the camera may be looking elsewhere.
    return_to = player.character and {
      surface_index = player.character.surface.index,
      position = { x = player.character.position.x, y = player.character.position.y },
    } or nil,
    edge = outline_edge,
    outline_key = outline_key,
    -- The whole outline must be on screen; the player's own zoom comes back when the edit ends.
    zoom = player.zoom,
  }
  timer.stop()
  log({ "", "linked-blueprints: opening, drills and outline: ", timer })
  timer.reset()
  root.open[player.index] = session
  for _, part in ipairs(child_parts) do
    lab.track_child(session, part.entity, part.key)
  end
  session.tests_key = lab.tests_key(session)
  lab.restore_bindings(session, restored, definition)
  if player.valid then
    lab.refresh_markers(player)
  end
  session.params_key = lab.params_key(session)
  lab.remember_child_values(player)
  -- The player builds from the god controller: the character stays where it is, and the editing
  -- area has no visible character on it. Building is not limited by reach there.
  if player.valid and player.controller_type ~= defines.controllers.god then
    -- The hand is emptied by the switch, so the held item is put back in it afterwards.
    local held = player.cursor_stack
    local held_string, held_count
    if held and held.valid_for_read then
      -- Only blueprints and the like can be written out; any other item is kept by name and count.
      local ok, exported = pcall(held.export_stack)
      if ok then
        held_string = exported
      else
        held_count = { name = held.name, count = held.count }
      end
    end
    session.held = { string = held_string, count = held_count }
    player.set_controller({ type = defines.controllers.god })
    if player.cursor_stack and not player.cursor_stack.valid_for_read then
      if held_string then
        player.cursor_stack.import_stack(held_string)
      elseif held_count then
        player.cursor_stack.set_stack(held_count)
      end
    end
  end
  timer.stop()
  log({ "", "linked-blueprints: opening, bindings and markers: ", timer })
  timer.reset()
  -- Stand over the design's own contents, not the empty middle of the tiled area.
  player.teleport({ x = origin.x + centre.x, y = origin.y + centre.y }, lab_surface)
  -- Set after the teleport, which can reset the view. The camera frames the design with room to build
  -- around it, so a small design is not lost in the middle of a far-out view.
  if player.valid then
    -- An empty design starts with a view about as wide as a small build.
    local tiles_x, tiles_y = 30, 30
    if left < math.huge then
      tiles_x, tiles_y = (right - left) + 1 + 2 * FRAME_PAD, (bottom - top) + 1 + 2 * FRAME_PAD
    end
    local resolution = player.display_resolution
    local scale = player.display_scale or 1
    local fit = math.min(resolution.width / (tiles_x * 32 * scale), resolution.height / (tiles_y * 32 * scale))
    player.zoom = math.max(OUTLINE_ZOOM, math.min(fit, MAX_FRAME_ZOOM))
  end
  return true
end
