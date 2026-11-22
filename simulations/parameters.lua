-- Tips and tricks: parameters. A gear line of four copies of one blueprint whose recipe and machine are parameters; the third copy is given copper
-- cable as its value, and makes it, the fourth copper cable in an assembling machine 2 (a building swapped for another, which the game's own
-- parameters cannot do); the others keep making gears. Then the values go back, and it starts again.
-- The mod's own scripts run here, driven through its remote interface (see runtime/simulation.lua).
require("__core__/lualib/story")

local surface = game.surfaces[1]
surface.build_checkerboard({ { -40, -20 }, { 40, 20 } })
-- (the copper cable the scene sets is made at once, whatever the research)
game.forces.player.recipes["copper-cable"].enabled = true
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

local corners = remote.call("linked-blueprints", "simulation_line", -8, -4, 4, true)
local area = { left_top = { x = corners[1].x + 0.2, y = corners[1].y + 0.2 }, right_bottom = { x = corners[1].x + 3.8, y = corners[1].y + 6.8 } }
blueprint = remote.call("linked-blueprints", "simulation_make", area, "Gear cell")
-- The machine's recipe becomes the parameter "recipe", gears by default, and the machine itself the parameter "machine".
local machine = remote.call("linked-blueprints", "simulation_part", blueprint, "assembling-machine-1")
remote.call("linked-blueprints", "simulation_parameters", blueprint, {
  params = { { id = "recipe", name = "Recipe", type = "recipe", default = "iron-gear-wheel" },
    { id = "machine", name = "Machine", type = "entity", default = "assembling-machine-1" } },
  bindings = { [machine] = { sets = { { path = "settings.recipe", param = "recipe" }, { path = "name", param = "machine" } } } },
})
for index = 2, #corners do
  remote.call("linked-blueprints", "simulation_place", blueprint, corners[index].x, corners[index].y)
end
for _, ghost in pairs(surface.find_entities_filtered({ type = "entity-ghost" })) do
  ghost.revive()
end

-- (copper plates for the machines that make cable)
local function copper()
  for _, assembler in pairs(surface.find_entities_filtered({ type = "assembling-machine" })) do
    local recipe = assembler.get_recipe()
    if recipe and recipe.name == "copper-cable" then
      assembler.insert({ name = "copper-plate", count = 2 })
    end
  end
end

local function set(index, values)
  local ids = remote.call("linked-blueprints", "simulation_placements", blueprint)
  remote.call("linked-blueprints", "simulation_values", ids[index], values)
end

-- What robots would do, one thing at a time: a machine swapped for the one the values ask for (an upgrade), or a planned part built; then the
-- placements are up to date again.
local function robots()
  local marked = surface.find_entities_filtered({ to_be_upgraded = true })[1]
  if marked then
    marked.apply_upgrade()
    return
  end
  local ghost = surface.find_entities_filtered({ type = "entity-ghost" })[1]
  if ghost then
    ghost.revive({ raise_revive = true })
    return
  end
  local doomed = surface.find_entities_filtered({ to_be_deconstructed = true })[1]
  if doomed then
    doomed.destroy({ raise_destroy = true })
    return
  end
  remote.call("linked-blueprints", "simulation_settle", blueprint)
end

local story_table = {
  {
    { name = "start", condition = story_elapsed_check(2) },
    { condition = function() return game.simulation.move_cursor({ position = { corners[3].x + 1.5, corners[3].y + 3.5 } }) end },
    { condition = story_elapsed_check(0.5), action = function() set(3, { recipe = "copper-cable" }) end },
    { condition = function() return game.simulation.move_cursor({ position = { corners[4].x + 1.5, corners[4].y + 3.5 } }) end },
    { condition = story_elapsed_check(0.5), action = function() set(4, { recipe = "copper-cable", machine = "assembling-machine-2" }) end },
    { condition = story_elapsed_check(6) },
    {
      action = function()
        set(3, { recipe = "iron-gear-wheel" })
        set(4, { recipe = "iron-gear-wheel", machine = "assembling-machine-1" })
      end,
    },
    { condition = story_elapsed_check(2), action = function() story_jump_to(storage.story, "start") end },
  },
}
tip_story_init(story_table)
script.on_nth_tick(15, function()
  follow_camera()
  remote.call("linked-blueprints", "simulation_flow")
  copper()
end)
script.on_nth_tick(40, robots)
