-- Tips and tricks: what a blueprint makes, before it is built. A gear cell's blueprint is opened in the editor; Add inputs and outputs feeds its
-- plate belt and drains its gear belt, and the production numbers appear at the belt ends. Then the editor is left, and it starts again.
-- The mod's own scripts run here, driven through its remote interface (see runtime/simulation.lua).
require("__core__/lualib/story")

local surface = game.surfaces[1]
surface.build_checkerboard({ { -40, -20 }, { 40, 20 } })
player = game.simulation.create_test_player({ name = "Engineer" })
player.teleport({ 0, 7 })
game.simulation.camera_player = player
game.simulation.camera_zoom = 1.6
game.simulation.camera_alt_info = true
game.simulation.camera_player_cursor_position = { 0, 5 }

local corners = remote.call("linked-blueprints", "simulation_line", -2, -4, 1)
local area = { left_top = { x = corners[1].x, y = corners[1].y }, right_bottom = { x = corners[1].x + 4, y = corners[1].y + 7 } }
blueprint = remote.call("linked-blueprints", "simulation_make", area, "Gear cell")

local story_table = {
  {
    { name = "start", condition = story_elapsed_check(1.5) },
    { action = function() remote.call("linked-blueprints", "simulation_open", player.index, blueprint) end },
    { condition = story_elapsed_check(1.5) },
    -- Add inputs and outputs: a supply behind the plate belt, a drain after the gear belt; the production numbers follow.
    { action = function() remote.call("linked-blueprints", "simulation_click", player.index, "lb-wire") end },
    { condition = story_elapsed_check(9) },
    -- Left without saving, for the next round.
    {
      action = function()
        remote.call("linked-blueprints", "simulation_click", player.index, "lb-discard")
        remote.call("linked-blueprints", "simulation_click", player.index, "lb-do-discard")
      end,
    },
    { condition = story_elapsed_check(1.5), action = function() story_jump_to(storage.story, "start") end },
  },
}
tip_story_init(story_table)
script.on_nth_tick(15, function() remote.call("linked-blueprints", "simulation_flow") end)
