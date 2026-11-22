-- Tips and tricks: your changes are kept. A gear line of four copies of one blueprint; the machine of the third copy is set to copper cable by hand,
-- and stays so. Then the blueprint gets a faster machine in the editor: the other copies are upgraded, the third, changed on both sides, is a
-- conflict (its box turns amber); the blueprint's version is taken for it, and it follows too. Then it starts again.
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
for index = 2, #corners do
  remote.call("linked-blueprints", "simulation_place", blueprint, corners[index].x, corners[index].y)
end
for _, ghost in pairs(surface.find_entities_filtered({ type = "entity-ghost" })) do
  ghost.revive()
end
local third = corners[3]

local function machine_at(corner)
  return surface.find_entities_filtered({ type = "assembling-machine", position = { corner.x + 1.5, corner.y + 3.5 } })[1]
end

-- What robots would do, one thing at a time from the left: an upgrade, a removal, then a planned building built.
local function by_x(list)
  table.sort(list, function(a, b) return a.position.x < b.position.x end)
  return list[1]
end
local function upgrade_next()
  local marked = by_x(surface.find_entities_filtered({ to_be_upgraded = true }))
  if marked then
    marked.apply_upgrade()
    return false
  end
  local doomed = by_x(surface.find_entities_filtered({ to_be_deconstructed = true }))
  if doomed then
    doomed.destroy({ raise_destroy = true })
    return false
  end
  local ghost = by_x(surface.find_entities_filtered({ type = "entity-ghost" }))
  if ghost then
    ghost.revive({ raise_revive = true })
    return false
  end
  -- (done: the copies are up to date again)
  remote.call("linked-blueprints", "simulation_settle", blueprint)
  return true
end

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
    { name = "start", condition = story_elapsed_check(2) },
    -- By hand: the third copy's machine makes copper cable. That is kept.
    { condition = function() return game.simulation.move_cursor({ position = { third.x + 1.5, third.y + 3.5 } }) end },
    {
      condition = story_elapsed_check(0.4),
      action = function()
        machine_at(third).set_recipe("copper-cable")
        local ids = remote.call("linked-blueprints", "simulation_placements", blueprint)
        remote.call("linked-blueprints", "simulation_check", ids[3])
      end,
    },
    { condition = story_elapsed_check(2.5) },
    -- The blueprint gets a faster machine in the editor, and is saved.
    {
      action = function()
        local shown = remote.call("linked-blueprints", "simulation_open", player.index, blueprint)
        machine_in_editor = shown and { shown.corner.x + 1.5, shown.corner.y + 3.5 }
      end,
    },
    { condition = story_elapsed_check(1), action = function() player.cursor_stack.set_stack({ name = "assembling-machine-2", count = 1 }) end },
    { condition = function() return machine_in_editor and game.simulation.move_cursor({ position = machine_in_editor }) end },
    { condition = story_elapsed_check(0.3), action = function() game.simulation.control_press({ control = "build", notify = true }) end },
    { condition = story_elapsed_check(0.8), action = function() player.clear_cursor() end },
    { condition = story_elapsed_check(0.4), action = function() remote.call("linked-blueprints", "simulation_save", player.index) end },
    -- The other copies are upgraded; the third is a conflict, its box amber.
    { condition = story_elapsed_check(1) },
    { condition = every(0.6, upgrade_next) },
    { condition = story_elapsed_check(2.5) },
    -- The blueprint's version is taken for it: it follows too.
    {
      action = function()
        local ids = remote.call("linked-blueprints", "simulation_placements", blueprint)
        remote.call("linked-blueprints", "simulation_click", player.index, "lb-resolve-all-master", { instance = ids[3], choice = "master" })
      end,
    },
    { condition = every(0.6, upgrade_next) },
    {
      action = function()
        local ids = remote.call("linked-blueprints", "simulation_placements", blueprint)
        remote.call("linked-blueprints", "simulation_check", ids[3])
      end,
    },
    {
      condition = story_elapsed_check(3),
      action = function()
        -- (back as it was, for the next round)
        remote.call("linked-blueprints", "simulation_swap", blueprint, "assembling-machine-2", "assembling-machine-1")
        while not upgrade_next() do
        end
        for _, ghost in pairs(surface.find_entities_filtered({ type = "entity-ghost" })) do
          ghost.revive()
        end
        local machine = machine_at(third)
        if machine then
          machine.set_recipe("iron-gear-wheel")
        end
        for _, id in ipairs(remote.call("linked-blueprints", "simulation_placements", blueprint)) do
          remote.call("linked-blueprints", "simulation_check", id)
        end
        story_jump_to(storage.story, "start")
      end,
    },
  },
}
tip_story_init(story_table)
-- (copper plates for the machine set to copper cable by hand)
local function copper()
  for _, assembler in pairs(surface.find_entities_filtered({ type = "assembling-machine" })) do
    local recipe = assembler.get_recipe()
    if recipe and recipe.name == "copper-cable" then
      assembler.insert({ name = "copper-plate", count = 2 })
    end
  end
end
script.on_nth_tick(15, function()
  follow_camera()
  remote.call("linked-blueprints", "simulation_flow")
  copper()
end)
