-- Tips and tricks: what a blueprint makes, before it is built. A gear cell's blueprint is opened in the editor; Add inputs and outputs feeds its
-- plate belt and drains its gear belt, and the production numbers appear at the belt ends. Then the editor is left, and it starts again.
-- The mod's own scripts run here, driven through its remote interface (see runtime/simulation.lua).
require("__core__/lualib/story")

local follow_camera = require("__living-blueprints__/simulations/scene_start")({ stand = { 0, 7 }, zoom = 1.6, cursor = { 0, 5 } })

local corners = remote.call("living-blueprints", "simulation_line", -2, -4, 1)
local area = { left_top = { x = corners[1].x + 0.2, y = corners[1].y + 0.2 }, right_bottom = { x = corners[1].x + 3.8, y = corners[1].y + 6.8 } }
blueprint = remote.call("living-blueprints", "simulation_make", area, "Gear cell")

local story_table = {
  {
    { name = "start", condition = story_elapsed_check(1.5) },
    { action = function() remote.call("living-blueprints", "simulation_open", player.index, blueprint) end },
    { condition = story_elapsed_check(1.5) },
    -- Add inputs and outputs: a supply behind the plate belt, a drain after the gear belt; the production numbers follow.
    { action = function() remote.call("living-blueprints", "simulation_click", player.index, "lb-wire") end },
    { condition = story_elapsed_check(9) },
    -- Left without saving, for the next round.
    {
      action = function()
        remote.call("living-blueprints", "simulation_click", player.index, "lb-discard")
        remote.call("living-blueprints", "simulation_click", player.index, "lb-do-discard")
      end,
    },
    { condition = story_elapsed_check(1.5), action = function() story_jump_to(storage.story, "start") end },
  },
}
tip_story_init(story_table)
script.on_nth_tick(15, function()
  follow_camera()
  remote.call("living-blueprints", "simulation_flow")
end)
