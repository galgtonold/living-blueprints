-- Tips and tricks: making a Living Blueprint. A gear cell works in a gear line; the Living Blueprints selection tool is dragged over it, the new
-- blueprint opens in the editor, and is saved: back in the world the cell has its box, the placement of the blueprint. Then it starts again.
-- The mod's own scripts run here, driven through its remote interface (see runtime/simulation.lua).
require("__core__/lualib/story")

local surface = game.surfaces[1]
surface.build_checkerboard({ { -40, -20 }, { 40, 20 } })
player = game.simulation.create_test_player({ name = "Engineer" })
player.teleport({ 0, 7 })
game.simulation.camera_player = player
game.simulation.camera_zoom = 1.3
game.simulation.camera_alt_info = true
game.simulation.camera_player_cursor_position = { 0, 5 }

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

local corners = remote.call("linked-blueprints", "simulation_line", -2, -4, 1)
local corner = corners[1]

local story_table = {
  {
    { name = "start", condition = story_elapsed_check(2) },
    -- The selection tool in the hand, dragged over the cell.
    { action = function() player.cursor_stack.set_stack({ name = "lb-selection-tool", count = 1 }) end },
    { condition = function() return game.simulation.move_cursor({ position = { corner.x + 0.2, corner.y + 0.2 } }) end },
    { condition = story_elapsed_check(0.3), action = function() game.simulation.control_down({ control = "select-for-blueprint", notify = false }) end },
    { condition = function() return game.simulation.move_cursor({ position = { corner.x + 3.8, corner.y + 6.8 }, speed = 0.15 }) end },
    { condition = story_elapsed_check(0.3), action = function() game.simulation.control_up({ control = "select-for-blueprint" }) end },
    -- It opens in the editor as a new blueprint; saved, the cell is its first placement.
    { condition = story_elapsed_check(3), action = function() player.clear_cursor() end },
    { condition = story_elapsed_check(0.5), action = function() remote.call("linked-blueprints", "simulation_save", player.index) end },
    { condition = story_elapsed_check(4) },
    -- (forgotten again, for the next round)
    { action = function() remote.call("linked-blueprints", "simulation_forget") story_jump_to(storage.story, "start") end },
  },
}
tip_story_init(story_table)
script.on_nth_tick(15, function()
  follow_camera()
  remote.call("linked-blueprints", "simulation_flow")
end)
