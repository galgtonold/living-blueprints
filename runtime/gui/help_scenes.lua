-- The live scenes of the help window (see runtime/gui/help.lua): a camera on a surface of their own shows what a page explains, moving, as the
-- game's Tips and tricks do. Only pictures: plain buildings and drawings, no blueprint of the mod, nothing in the player's library or placements.
-- A scene runs while a player has its page open (`help_scenes.watch`), a step every few ticks; what it is at is kept in storage, so every
-- machine of a multiplayer game shows the same.
local help_scenes = {}
local perf = require("runtime.base.perf")

-- (named with the version of the scenes: when they change, the surface of the old ones is removed and they are built again)
local SURFACE = "lb-help-scenes-3"
local STEP = 12 -- ticks between two looks (an interval no other handler uses: Factorio keeps one handler for each)
local GREEN, AMBER = { r = 0.3, g = 0.9, b = 0.3 }, { r = 1, g = 0.66, b = 0.2 }
local CAPTION = { r = 1, g = 0.9, b = 0.6 }

-- Where each scene stands on the surface (the corner of its first cell), how many cells it has, and what the camera shows: its middle, its zoom
-- and the size of the view (in pixels at the interface's scale 1; the cells, their names above and the caption below all inside it).
local SCENES = {
  copies = { x = 0, y = 0, cells = 4, camera = { x = 8, y = 3.6 }, zoom = 0.8, width = 600, height = 330, period = 840 },
  conflict = { x = 100, y = 0, cells = 2, camera = { x = 104, y = 3.6 }, zoom = 0.95, width = 520, height = 330, period = 960 },
  parameters = { x = 200, y = 0, cells = 4, camera = { x = 208, y = 3.6 }, zoom = 0.8, width = 600, height = 330, period = 720 },
}
help_scenes.SCENES = SCENES

local function root()
  local state = storage.lb.help_scenes
  if not (state and state.surface == SURFACE) then
    local old = game.surfaces[state and state.surface or "lb-help-scenes"]
    if old then
      game.delete_surface(old)
    end
    state = { built = {}, viewers = {}, drawn = {}, surface = SURFACE }
    storage.lb.help_scenes = state
  end
  return state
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
  made.request_to_generate_chunks({ 200, 0 }, 6)
  made.force_generate_chunk_requests()
  return made
end

-- The force of the scenes' buildings: one of their own, so what their machines make is not in the players' production statistics.
local function scene_force()
  local force = game.forces["lb-help-scenes"] or game.create_force("lb-help-scenes")
  -- (an overhaul mod may have neither: the scenes then show what they can, see build_cell)
  for _, name in ipairs({ "iron-gear-wheel", "copper-cable" }) do
    if force.recipes[name] then
      force.recipes[name].enabled = true
    end
  end
  return force
end

-- A gear cell of a gear line: an inserter takes plates from the top belt into the machine, which makes gears; an inserter puts them on the bottom belt.
local function build_cell(where, corner, force)
  local function at(x, y)
    return { corner.x + x, corner.y + y }
  end
  -- (each part only when the game has it: an overhaul mod may have removed or renamed the base game's machines and their recipe)
  local function put(spec)
    if prototypes.entity[spec.name] and (not spec.recipe or prototypes.recipe[spec.recipe]) then
      pcall(where.create_entity, spec)
    end
  end
  put({ name = "inserter", position = at(1.5, 1.5), direction = defines.direction.north, force = force })
  put({ name = "assembling-machine-1", position = at(1.5, 3.5), force = force, recipe = "iron-gear-wheel" })
  put({ name = "inserter", position = at(1.5, 5.5), direction = defines.direction.north, force = force })
  put({ name = "medium-electric-pole", position = at(3.5, 2.5), force = force })
end

local function cells(scene)
  local spec = SCENES[scene]
  local list = {}
  for index = 1, spec.cells do
    list[index] = { x = spec.x + (index - 1) * 4, y = spec.y }
  end
  return list
end

local function build(scene)
  local where = surface()
  local force = scene_force()
  local spec = SCENES[scene]
  -- (the belts reach on beyond the view at both ends, as from and to the rest of a factory; the power comes from beyond it too)
  for x = spec.x - 24, spec.x + spec.cells * 4 + 24 do
    where.create_entity({ name = "transport-belt", position = { x + 0.5, spec.y + 0.5 }, direction = defines.direction.east, force = force })
    where.create_entity({ name = "transport-belt", position = { x + 0.5, spec.y + 6.5 }, direction = defines.direction.east, force = force })
  end
  where.create_entity({ name = "electric-energy-interface", position = { spec.x - 12, spec.y + 3 }, force = force })
  for x = spec.x - 10.5, spec.x - 1, 8 do
    where.create_entity({ name = "medium-electric-pole", position = { x, spec.y + 2.5 }, force = force })
  end
  local drawn = {}
  for _, corner in ipairs(cells(scene)) do
    build_cell(where, corner, force)
    -- The box a placement has on the map, with its name above it.
    local box = rendering.draw_rectangle({ color = GREEN, width = 2, filled = false, left_top = { corner.x + 0.1, corner.y - 0.3 },
      right_bottom = { corner.x + 3.9, corner.y + 7.3 }, surface = where })
    local label = rendering.draw_text({ text = { "lb.help-scene-cell" }, color = { r = 1, g = 1, b = 1 }, target = { corner.x + 2, corner.y - 1.3 },
      surface = where, scale = 1.1, alignment = "center" })
    drawn[#drawn + 1] = { box, label }
  end
  root().drawn[scene] = drawn
  root().built[scene] = { tick = game.tick }
end

local function area(scene)
  local spec = SCENES[scene]
  return { { spec.x - 1, spec.y - 1 }, { spec.x + spec.cells * 4 + 1, spec.y + 9 } }
end

local function machines(scene)
  return surface().find_entities_filtered({ type = "assembling-machine", area = area(scene) })
end

local function set_color(scene, index, color)
  local pair = (root().drawn[scene] or {})[index]
  if pair and pair[1].valid then
    pair[1].color = color
  end
end

-- The line under the scene that says what just happened.
local function caption(scene, text)
  local state = root().built[scene]
  if state.caption and state.caption.valid then
    state.caption.destroy()
  end
  state.caption = nil
  if text then
    local spec = SCENES[scene]
    state.caption = rendering.draw_text({ text = text, color = CAPTION, target = { spec.camera.x, spec.y + 8 }, surface = surface(), scale = 1.3,
      alignment = "center" })
  end
end

-- A machine's recipe, shown over it (the game's alt view, which a camera in a window does not have).
local function show_recipe(scene, machine)
  local state = root().built[scene]
  state.icons = state.icons or {}
  local old = state.icons[machine.unit_number]
  if old and old.valid then
    old.destroy()
  end
  local recipe = machine.get_recipe()
  if recipe then
    state.icons[machine.unit_number] = rendering.draw_sprite({ sprite = "recipe/" .. recipe.name, target = machine, surface = surface(),
      x_scale = 0.9, y_scale = 0.9 })
  end
end

local function upgrade_next(scene)
  local marked = surface().find_entities_filtered({ to_be_upgraded = true, area = area(scene) })
  table.sort(marked, function(a, b) return a.position.x < b.position.x end)
  if marked[1] then
    local position = marked[1].position
    marked[1].apply_upgrade()
    local now = surface().find_entities_filtered({ type = "assembling-machine", position = position })[1]
    if now then
      show_recipe(scene, now)
    end
    return true
  end
  return false
end

-- Back as the scene starts: every machine an assembling machine 1 making gears, every box green, no caption.
local function reset(scene)
  for _, machine in ipairs(machines(scene)) do
    local recipe = machine.get_recipe()
    if machine.name ~= "assembling-machine-1" or not recipe or recipe.name ~= "iron-gear-wheel" then
      local position, force = machine.position, machine.force
      machine.destroy()
      surface().create_entity({ name = "assembling-machine-1", position = position, force = force, recipe = "iron-gear-wheel" })
    end
  end
  for _, machine in ipairs(machines(scene)) do
    show_recipe(scene, machine)
  end
  for index = 1, SCENES[scene].cells do
    set_color(scene, index, GREEN)
  end
  caption(scene, nil)
end

-- Plates come in at the left end, out of view; what reaches the right end, out of view too, is taken away.
local function flow(scene)
  local spec = SCENES[scene]
  local where = surface()
  local first = where.find_entities_filtered({ name = "transport-belt", position = { spec.x - 23.5, spec.y + 0.5 } })[1]
  if first then
    for lane = 1, 2 do
      local line = first.get_transport_line(lane)
      if line.can_insert_at_back() then
        line.insert_at_back({ name = "iron-plate", count = 1 })
      end
    end
  end
  local last_x = spec.x + spec.cells * 4 + 24.5
  for _, y in ipairs({ spec.y + 0.5, spec.y + 6.5 }) do
    local last = where.find_entities_filtered({ name = "transport-belt", position = { last_x, y } })[1]
    if last then
      last.get_transport_line(1).clear()
      last.get_transport_line(2).clear()
    end
  end
end

-- Is the round of a scene at `moment` (in ticks) now?
local function at_moment(at, moment)
  return at >= moment and at < moment + STEP
end

-- One look at a scene: its belts move, and what happens at this point of its round.
local function step(scene)
  local state = root().built[scene]
  local spec = SCENES[scene]
  local at = (game.tick - state.tick) % spec.period
  flow(scene)
  if at_moment(at, 0) then
    reset(scene)
  end
  if scene == "copies" then
    -- The blueprint is changed in the editor and saved: every copy is marked for the faster machine, and robots bring it, copy by copy.
    if at_moment(at, 180) then
      caption(scene, { "lb.help-scene-saved" })
      -- (a copy waiting for its change is amber, as on the map, until the change is built)
      for index, machine in ipairs(machines(scene)) do
        machine.order_upgrade({ target = "assembling-machine-2", force = machine.force })
        set_color(scene, index, AMBER)
      end
    elseif at > 240 and at < 600 and (at - 240) % 60 < STEP then
      local marked = surface().find_entities_filtered({ to_be_upgraded = true, area = area(scene) })
      table.sort(marked, function(a, b) return a.position.x < b.position.x end)
      local cell = marked[1] and math.floor((marked[1].position.x - spec.x) / 4) + 1
      if upgrade_next(scene) and cell then
        set_color(scene, cell, GREEN)
      end
    end
  elseif scene == "parameters" then
    -- The recipe and the machine are parameters of the blueprint: one placement is given copper cable as its value, and makes it; the next copper
    -- cable in an assembling machine 2 (a building swapped, which the game's own parameters cannot do); the others keep making gears.
    local list = machines(scene)
    table.sort(list, function(a, b) return a.position.x < b.position.x end)
    if at_moment(at, 150) then
      local machine = list[3]
      if machine then
        machine.set_recipe("copper-cable")
        show_recipe(scene, machine)
        caption(scene, { "lb.help-scene-value" })
      end
    elseif at_moment(at, 240) then
      local machine = list[4]
      if machine then
        local position, force = machine.position, machine.force
        machine.destroy()
        local faster = surface().create_entity({ name = "assembling-machine-2", position = position, force = force, recipe = "copper-cable" })
        show_recipe(scene, faster)
        caption(scene, { "lb.help-scene-values" })
      end
    end
    -- (looked up again: the machine swapped above is a new one)
    for _, machine in ipairs(machines(scene)) do
      local recipe = machine.get_recipe()
      if recipe and recipe.name == "copper-cable" then
        machine.insert({ name = "copper-plate", count = 2 })
      end
    end
  elseif scene == "conflict" then
    local list = machines(scene)
    table.sort(list, function(a, b) return a.position.x < b.position.x end)
    local mine = list[2]
    if not mine then
      return
    end
    if at_moment(at, 120) then
      -- A player sets the right copy's machine to another recipe by hand: that is kept, the box stays green.
      mine.set_recipe("copper-cable")
      show_recipe(scene, mine)
      caption(scene, { "lb.help-scene-kept" })
    elseif at_moment(at, 360) then
      -- The blueprint is saved with a faster machine: the left copy is upgraded; the right one was changed by hand too, and is a conflict.
      caption(scene, { "lb.help-scene-conflict" })
      list[1].order_upgrade({ target = "assembling-machine-2", force = list[1].force })
      set_color(scene, 2, AMBER)
    elseif at_moment(at, 420) then
      upgrade_next(scene)
    elseif at_moment(at, 660) then
      -- The player takes the blueprint's version: the right copy follows it too.
      caption(scene, { "lb.help-scene-resolved" })
      local position, force = mine.position, mine.force
      mine.destroy()
      local machine = surface().create_entity({ name = "assembling-machine-2", position = position, force = force, recipe = "iron-gear-wheel" })
      show_recipe(scene, machine)
      set_color(scene, 2, GREEN)
    end
  end
end

-- A player looks at a scene (from the help window): it is built if it is not, and runs while someone looks. Returns the surface and the scene.
function help_scenes.watch(player, scene)
  if not SCENES[scene] then
    return nil
  end
  local state = root()
  if not state.built[scene] then
    -- (a scene that cannot be built, in a game whose mods changed the base game's machines, is not shown: the help window opens all the same)
    local ok, message = pcall(function()
      build(scene)
      reset(scene)
    end)
    if not ok then
      log("living-blueprints: a help scene could not be built: " .. tostring(message))
      return nil
    end
  end
  state.viewers[player.index] = scene
  return surface(), SCENES[scene]
end

-- Every few ticks (control.lua): the scenes someone looks at take a step. A player whose help window is gone looks no more.
function help_scenes.tick()
  local state = storage.lb and storage.lb.help_scenes
  if not (state and state.surface == SURFACE and next(state.viewers)) then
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
      -- (a step that fails stops that scene, not the others: see watch)
      if not perf.try("help scene", step, scene) then
        state.built[scene] = nil
        for index, watching in pairs(state.viewers) do
          if watching == scene then
            state.viewers[index] = nil
          end
        end
      end
    end
  end
end

help_scenes.STEP = STEP
return help_scenes
