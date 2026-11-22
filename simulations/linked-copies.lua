-- Tips and tricks: a Living Blueprint and its copies. A gear line, as it is built in a factory: a belt of iron plates comes in from the left, four
-- gear cells (an inserter, an assembling machine, an inserter) stand along it, and their gears leave on a belt to the right. The four cells are
-- copies of one blueprint. It is opened in the editor, its machine is replaced with a faster one there, and it is saved: back in the world every
-- copy is marked for the upgrade and upgraded, one after another. Then it starts again.
-- The mod's own scripts run here (data.lua names the mod in the simulation), driven through its remote interface (see runtime/simulation.lua).
require("__core__/lualib/story")

local surface = game.surfaces[1]
surface.build_checkerboard({ { -40, -20 }, { 40, 20 } })

-- The player the camera follows (into the editor and back), and whose cursor moves: a simulation's cursor belongs to its camera's player.
player = game.simulation.create_test_player({ name = "Engineer" })
player.teleport({ 0, 9 })
game.simulation.camera_player = player
game.simulation.camera_zoom = 1.1
game.simulation.camera_alt_info = true
game.simulation.camera_player_cursor_position = { 0, 6 }

-- The camera: on the line in the world, and on the player in the editor (where the blueprint opens), as the player goes there and back. (A camera
-- that only follows the player shows what is around the player, who stands below the line.)
local WORLD = { 0, -0.5 }
game.simulation.camera_position = WORLD
local function follow_camera()
  if player.surface.index == 1 then
    game.simulation.camera_surface_index = 1
    game.simulation.camera_position = WORLD
  else
    game.simulation.camera_surface_index = player.surface.index
    game.simulation.camera_position = player.position
  end
end

-- The line: the cells at x = -8, -4, 0, 4; the belts reach on beyond them, out of view, as they would from the rest of the factory.
local CELLS = { { x = -8, y = -4 }, { x = -4, y = -4 }, { x = 0, y = -4 }, { x = 4, y = -4 } }
local TOP, BOTTOM = -3.5, 2.5
for x = -30, 30 do
  local cell = x >= -8 and x < 8
  if not cell then
    surface.create_entity({ name = "transport-belt", position = { x + 0.5, TOP }, direction = defines.direction.east, force = "player" })
    surface.create_entity({ name = "transport-belt", position = { x + 0.5, BOTTOM }, direction = defines.direction.east, force = "player" })
  end
end
-- (power from out of view, as from the rest of the factory)
surface.create_entity({ name = "electric-energy-interface", position = { -15, -1 }, force = "player" })
surface.create_entity({ name = "medium-electric-pole", position = { -12.5, -1.5 }, force = "player" })

-- A cell: an inserter takes plates from the top belt into the machine, which makes gears; an inserter puts them on the bottom belt.
local function build_cell(corner)
  local function at(x, y)
    return { corner.x + x, corner.y + y }
  end
  for x = 0, 3 do
    surface.create_entity({ name = "transport-belt", position = at(x + 0.5, 0.5), direction = defines.direction.east, force = "player" })
    surface.create_entity({ name = "transport-belt", position = at(x + 0.5, 6.5), direction = defines.direction.east, force = "player" })
  end
  surface.create_entity({ name = "inserter", position = at(1.5, 1.5), direction = defines.direction.north, force = "player" })
  surface.create_entity({ name = "assembling-machine-1", position = at(1.5, 3.5), force = "player", recipe = "iron-gear-wheel" })
  surface.create_entity({ name = "inserter", position = at(1.5, 5.5), direction = defines.direction.north, force = "player" })
  surface.create_entity({ name = "medium-electric-pole", position = at(3.5, 2.5), force = "player" })
end
build_cell(CELLS[1])

-- The first cell becomes a Living Blueprint where it stands; the other three are placed from it (as plans, built at once here).
local area = { left_top = { x = CELLS[1].x + 0.2, y = CELLS[1].y + 0.2 }, right_bottom = { x = CELLS[1].x + 3.8, y = CELLS[1].y + 6.8 } }
blueprint = remote.call("linked-blueprints", "simulation_make", area, "Gear cell")
for index = 2, #CELLS do
  remote.call("linked-blueprints", "simulation_place", blueprint, CELLS[index].x, CELLS[index].y)
end
for _, ghost in pairs(surface.find_entities_filtered({ type = "entity-ghost" })) do
  ghost.revive()
end

-- Plates come in on the left, out of view; the gears that reach the right end, out of view too, are taken away.
local function feed()
  local first = surface.find_entities_filtered({ name = "transport-belt", position = { -29.5, TOP } })[1]
  if first then
    for lane = 1, 2 do
      local line = first.get_transport_line(lane)
      if line.can_insert_at_back() then
        line.insert_at_back({ name = "iron-plate", count = 1 })
      end
    end
  end
  local last = surface.find_entities_filtered({ name = "transport-belt", position = { 29.5, BOTTOM } })[1]
  if last then
    last.get_transport_line(1).clear()
    last.get_transport_line(2).clear()
  end
end

-- What robots would do: one machine marked for an upgrade upgraded at a time, from left to right.
local function upgrade_next()
  local marked = surface.find_entities_filtered({ to_be_upgraded = true })
  table.sort(marked, function(a, b) return a.position.x < b.position.x end)
  if marked[1] then
    marked[1].apply_upgrade()
  else
    -- (done: the copies are up to date again)
    remote.call("linked-blueprints", "simulation_settle", blueprint)
  end
  return marked[1] == nil
end

-- (one of them every `seconds`: true once there is nothing left to do)
local last = 0
local function every(seconds, work)
  return function()
    if game.tick - last < seconds * 60 then
      return false
    end
    last = game.tick
    return work()
  end
end

local machine_in_editor
local story_table = {
  {
    { name = "start", condition = story_elapsed_check(3) },
    -- The first cell's blueprint is opened in the editor (its pencil on the map, or in the window).
    { condition = function() return game.simulation.move_cursor({ position = { CELLS[1].x + 1.5, CELLS[1].y + 3.5 } }) end },
    {
      condition = story_elapsed_check(0.5),
      action = function()
        local shown = remote.call("linked-blueprints", "simulation_open", player.index, blueprint)
        -- (the machine stands where it stands in the cell: 1.5, 3.5 from the blueprint's corner)
        machine_in_editor = shown and { shown.corner.x + 1.5, shown.corner.y + 3.5 }
      end,
    },
    { condition = story_elapsed_check(1) },
    -- A faster machine is built over the old one, as a player builds from the hand.
    { action = function() player.cursor_stack.set_stack({ name = "assembling-machine-2", count = 1 }) end },
    { condition = function() return machine_in_editor and game.simulation.move_cursor({ position = machine_in_editor }) end },
    { condition = story_elapsed_check(0.4), action = function() game.simulation.control_press({ control = "build", notify = true }) end },
    { condition = story_elapsed_check(1.2), action = function() player.clear_cursor() end },
    -- Saved: back in the world, every copy is marked for the upgrade, and robots bring it.
    { condition = story_elapsed_check(0.6), action = function() remote.call("linked-blueprints", "simulation_save", player.index) end },
    { condition = story_elapsed_check(1.5) },
    { condition = every(0.7, upgrade_next) },
    -- Shown long enough: the blueprint is put back as it was, and it starts again.
    {
      condition = story_elapsed_check(3),
      action = function()
        remote.call("linked-blueprints", "simulation_swap", blueprint, "assembling-machine-2", "assembling-machine-1")
        while not upgrade_next() do
        end
        story_jump_to(storage.story, "start")
      end,
    },
  },
}
tip_story_init(story_table)
-- (the plates, beside the story)
script.on_nth_tick(15, function()
  feed()
  follow_camera()
end)
