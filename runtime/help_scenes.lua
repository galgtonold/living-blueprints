-- The live scenes of the help window (see runtime/gui_help.lua): a camera on a surface of their own shows what a page explains, moving, as the
-- game's Tips and tricks do. Only pictures: plain buildings and drawings, no blueprint of the mod, nothing in the player's library or placements.
-- A scene runs while a player has its page open (`help_scenes.watch`), a step every few ticks; what it is at is kept in storage, so every
-- machine of a multiplayer game shows the same.
local help_scenes = {}

local SURFACE = "lb-help-scenes"
local STEP = 12 -- ticks between two looks (an interval no other handler uses: Factorio keeps one handler for each)
local GREEN, AMBER = { r = 0.3, g = 0.9, b = 0.3 }, { r = 1, g = 0.66, b = 0.2 }

-- Where each scene stands on the surface, and what the camera shows of it.
local SCENES = {
  copies = { x = 0, y = 0, camera = { x = 7.5, y = 3.5 }, zoom = 0.9, period = 720 },
  conflict = { x = 100, y = 0, camera = { x = 101.5, y = 3.5 }, zoom = 0.95, period = 600 },
}
help_scenes.SCENES = SCENES

local function root()
  storage.lb.help_scenes = storage.lb.help_scenes or { built = {}, viewers = {}, drawn = {} }
  return storage.lb.help_scenes
end

local function surface()
  local existing = game.surfaces[SURFACE]
  if existing then
    return existing
  end
  local made = game.create_surface(SURFACE)
  made.generate_with_lab_tiles = true
  made.always_day = true
  made.request_to_generate_chunks({ 0, 0 }, 6)
  made.request_to_generate_chunks({ 100, 0 }, 6)
  made.force_generate_chunk_requests()
  return made
end

-- A gear cell, as in the tip's scene: plates on a belt at the top, a machine making gears, gears on a belt at the bottom.
local function build_cell(where, corner, force)
  local function at(x, y)
    return { corner.x + x, corner.y + y }
  end
  for x = 0, 3 do
    where.create_entity({ name = "transport-belt", position = at(x + 0.5, 0.5), direction = defines.direction.east, force = force })
    where.create_entity({ name = "transport-belt", position = at(x + 0.5, 6.5), direction = defines.direction.east, force = force })
  end
  where.create_entity({ name = "inserter", position = at(1.5, 1.5), direction = defines.direction.north, force = force })
  where.create_entity({ name = "assembling-machine-1", position = at(1.5, 3.5), force = force, recipe = "iron-gear-wheel" })
  where.create_entity({ name = "inserter", position = at(1.5, 5.5), direction = defines.direction.north, force = force })
  where.create_entity({ name = "medium-electric-pole", position = at(3.5, 2.5), force = force })
end

-- The box a placement has on the map, with its name: drawn on the scene's surface, in the colour given.
local function draw_box(where, corner, color, name)
  local box = rendering.draw_rectangle({ color = color, width = 2, filled = false, left_top = { corner.x - 0.2, corner.y - 0.2 },
    right_bottom = { corner.x + 4.2, corner.y + 7.2 }, surface = where })
  local label = rendering.draw_text({ text = name, color = { r = 1, g = 1, b = 1 }, target = { corner.x, corner.y - 1.1 }, surface = where,
    scale = 1.2 })
  return { box, label }
end

local function cells(scene)
  local spec = SCENES[scene]
  local count = scene == "copies" and 4 or 1
  local list = {}
  for index = 1, count do
    list[index] = { x = spec.x + (index - 1) * 4, y = spec.y }
  end
  return list
end

-- The force of the scenes' buildings: one of their own, so what their machines make is not in the players' production statistics.
local function scene_force()
  local force = game.forces["lb-help-scenes"] or game.create_force("lb-help-scenes")
  force.recipes["iron-gear-wheel"].enabled = true
  return force
end

local function build(scene)
  local where = surface()
  local force = scene_force()
  local spec = SCENES[scene]
  where.create_entity({ name = "electric-energy-interface", position = { spec.x - 3, spec.y + 3 }, force = force })
  where.create_entity({ name = "medium-electric-pole", position = { spec.x - 1.5, spec.y + 2.5 }, force = force })
  local drawn = {}
  for _, corner in ipairs(cells(scene)) do
    build_cell(where, corner, force)
    drawn[#drawn + 1] = draw_box(where, corner, GREEN, { "lb.help-scene-cell" })
  end
  root().drawn[scene] = drawn
  root().built[scene] = { tick = game.tick }
end

local function machines(scene, name)
  local spec = SCENES[scene]
  return surface().find_entities_filtered({ name = name, area = { { spec.x - 1, spec.y - 1 }, { spec.x + 20, spec.y + 9 } } })
end

local function set_color(scene, color)
  for _, pair in ipairs(root().drawn[scene] or {}) do
    if pair[1].valid then
      pair[1].color = color
    end
  end
end

local function caption(scene, text)
  local state = root().built[scene]
  if state.caption and state.caption.valid then
    state.caption.destroy()
  end
  state.caption = nil
  if text then
    local spec = SCENES[scene]
    state.caption = rendering.draw_text({ text = text, color = { r = 1, g = 0.9, b = 0.6 }, target = { spec.camera.x, spec.y + 8.4 },
      surface = surface(), scale = 1.4, alignment = "center" })
  end
end

-- One look at a scene: plates for its machines, and what happens at this point of its round.
local function step(scene)
  local state = root().built[scene]
  local spec = SCENES[scene]
  local at = (game.tick - state.tick) % spec.period
  for _, machine in ipairs(machines(scene, "assembling-machine-1")) do
    machine.insert({ name = "iron-plate", count = 2 })
  end
  for _, machine in ipairs(machines(scene, "assembling-machine-2")) do
    machine.insert({ name = "iron-plate", count = 2 })
  end
  if scene == "copies" then
    if at < STEP then
      caption(scene, nil)
    elseif at >= 120 and at < 120 + STEP then
      caption(scene, { "lb.help-scene-saved" })
      for _, machine in ipairs(machines(scene, "assembling-machine-1")) do
        machine.order_upgrade({ target = "assembling-machine-2", force = machine.force })
      end
    elseif at >= 200 and at < 560 and (at - 200) % 60 < STEP then
      -- (robots: one copy after another, from the left)
      local marked = surface().find_entities_filtered({ to_be_upgraded = true, area = { { spec.x - 1, spec.y - 1 }, { spec.x + 20, spec.y + 9 } } })
      table.sort(marked, function(a, b) return a.position.x < b.position.x end)
      if marked[1] then
        marked[1].apply_upgrade()
      end
    elseif at >= spec.period - 60 and at < spec.period - 60 + STEP then
      -- (back as it was, for the next round)
      caption(scene, nil)
      for _, machine in ipairs(machines(scene, "assembling-machine-2")) do
        local position, force = machine.position, machine.force
        machine.destroy()
        surface().create_entity({ name = "assembling-machine-1", position = position, force = force, recipe = "iron-gear-wheel" })
      end
    end
  elseif scene == "conflict" then
    local corner = cells(scene)[1]
    local inserter = surface().find_entities_filtered({ name = "inserter", position = { corner.x + 1.5, corner.y + 5.5 } })[1]
    if at >= 120 and at < 120 + STEP and inserter then
      inserter.rotate()
      set_color(scene, AMBER)
      caption(scene, { "lb.help-scene-conflict" })
    elseif at >= 420 and at < 420 + STEP and inserter then
      inserter.rotate({ reverse = true })
      set_color(scene, GREEN)
      caption(scene, nil)
    end
  end
end

-- A player looks at a scene (from the help window): it is built if it is not, and runs while someone looks.
function help_scenes.watch(player, scene)
  if not SCENES[scene] then
    return nil
  end
  local state = root()
  if not state.built[scene] then
    build(scene)
  end
  state.viewers[player.index] = scene
  return surface(), SCENES[scene]
end

-- Every few ticks (control.lua): the scenes someone looks at take a step. A player whose help window is gone looks no more.
function help_scenes.tick()
  local state = storage.lb and storage.lb.help_scenes
  if not (state and next(state.viewers)) then
    return
  end
  local watched = {}
  for player_index, scene in pairs(state.viewers) do
    local player = game.get_player(player_index)
    if player and player.valid and player.connected and player.gui.screen["lb-help"] then
      watched[scene] = true
    else
      state.viewers[player_index] = nil
    end
  end
  for scene in pairs(watched) do
    if state.built[scene] then
      step(scene)
    end
  end
end

help_scenes.STEP = STEP
return help_scenes
