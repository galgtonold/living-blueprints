-- Tips and tricks: parameters. A gear line of four copies of one blueprint whose recipe is a parameter; the third and the fourth copy are given
-- copper cable as their value, and make it, the others keep making gears. Then the values go back, and it starts again.
-- The mod's own scripts run here, driven through its remote interface (see runtime/simulation.lua).
require("__core__/lualib/story")

local surface = game.surfaces[1]
surface.build_checkerboard({ { -40, -20 }, { 40, 20 } })
player = game.simulation.create_test_player({ name = "Engineer" })
player.teleport({ 0, 9 })
game.simulation.camera_player = player
game.simulation.camera_zoom = 1.1
game.simulation.camera_alt_info = true
game.simulation.camera_player_cursor_position = { 0, 6 }

local corners = remote.call("linked-blueprints", "simulation_line", -8, -4, 4, true)
local area = { left_top = { x = corners[1].x, y = corners[1].y }, right_bottom = { x = corners[1].x + 4, y = corners[1].y + 7 } }
blueprint = remote.call("linked-blueprints", "simulation_make", area, "Gear cell")
-- The machine's recipe becomes the parameter "recipe", gears by default.
local machine = remote.call("linked-blueprints", "simulation_part", blueprint, "assembling-machine-1")
remote.call("linked-blueprints", "simulation_parameters", blueprint, {
  params = { { id = "recipe", name = "recipe", type = "recipe", default = "iron-gear-wheel" } },
  bindings = { [machine] = { sets = { { path = "settings.recipe", param = "recipe" } } } },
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

local function set(index, value)
  local ids = remote.call("linked-blueprints", "simulation_placements", blueprint)
  remote.call("linked-blueprints", "simulation_values", ids[index], { recipe = value })
end

local story_table = {
  {
    { name = "start", condition = story_elapsed_check(2) },
    { condition = function() return game.simulation.move_cursor({ position = { corners[3].x + 1.5, corners[3].y + 3.5 } }) end },
    { condition = story_elapsed_check(0.5), action = function() set(3, "copper-cable") end },
    { condition = function() return game.simulation.move_cursor({ position = { corners[4].x + 1.5, corners[4].y + 3.5 } }) end },
    { condition = story_elapsed_check(0.5), action = function() set(4, "copper-cable") end },
    { condition = story_elapsed_check(5) },
    {
      action = function()
        set(3, "iron-gear-wheel")
        set(4, "iron-gear-wheel")
      end,
    },
    { condition = story_elapsed_check(2), action = function() story_jump_to(storage.story, "start") end },
  },
}
tip_story_init(story_table)
script.on_nth_tick(15, function()
  remote.call("linked-blueprints", "simulation_flow")
  copper()
end)
