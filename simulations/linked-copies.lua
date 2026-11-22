-- Tips and tricks: a Living Blueprint and its copies. Three copies of a small gear block stand side by side; the blueprint gets a chest, every copy
-- plans it at once and has it built; the chest is taken out again, every copy takes it away; and again. The mod's own scripts run here (data.lua
-- names the mod in the simulation), driven through its remote interface (see runtime/simulation.lua).
require("__core__/lualib/story")

local surface = game.surfaces[1]
player = game.simulation.create_test_player({ name = "Engineer" })
player.teleport({ -4, 8 })
game.simulation.camera_player = player
game.simulation.camera_position = { -4.5, 0.5 }
game.simulation.camera_zoom = 1
game.simulation.camera_alt_info = true
surface.build_checkerboard({ { -30, -14 }, { 22, 14 } })

-- Power for all of it, from one interface with its own pole.
surface.create_entity({ name = "electric-energy-interface", position = { -19, -3 }, force = "player" })
surface.create_entity({ name = "medium-electric-pole", position = { -17.5, -3.5 }, force = "player" })

-- The block: a gear machine, an inserter putting gears on a belt, and a pole. Built once, at the left.
local CORNERS = { { x = -14, y = -3 }, { x = -5, y = -3 }, { x = 4, y = -3 } }
local function build_block(corner)
  local function at(x, y)
    return { corner.x + x, corner.y + y }
  end
  surface.create_entity({ name = "assembling-machine-1", position = at(1.5, 1.5), force = "player", recipe = "iron-gear-wheel" })
  surface.create_entity({ name = "inserter", position = at(1.5, 3.5), direction = defines.direction.south, force = "player" })
  for x = 0, 3 do
    surface.create_entity({ name = "transport-belt", position = at(x + 0.5, 4.5), direction = defines.direction.east, force = "player" })
  end
  surface.create_entity({ name = "medium-electric-pole", position = at(4.5, 0.5), force = "player" })
end
build_block(CORNERS[1])

-- It becomes a Living Blueprint where it stands, and two more copies are placed (as ghosts, built at once here).
local area = { left_top = { x = CORNERS[1].x, y = CORNERS[1].y }, right_bottom = { x = CORNERS[1].x + 5, y = CORNERS[1].y + 5 } }
blueprint = remote.call("linked-blueprints", "simulation_make", area, "Gear block")
for index = 2, 3 do
  remote.call("linked-blueprints", "simulation_place", blueprint, CORNERS[index].x, CORNERS[index].y)
end
for _, ghost in pairs(surface.find_entities_filtered({ type = "entity-ghost" })) do
  ghost.revive()
end

-- What robots would do: one planned part built (or one marked part taken away) at a time, from left to right.
local function next_one(list)
  table.sort(list, function(a, b) return a.position.x < b.position.x end)
  return list[1]
end
local function build_next()
  local ghost = next_one(surface.find_entities_filtered({ type = "entity-ghost" }))
  if ghost then
    ghost.revive()
  end
  return ghost == nil
end
local function remove_next()
  local marked = next_one(surface.find_entities_filtered({ to_be_deconstructed = true }))
  if marked then
    marked.destroy()
  end
  return marked == nil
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

local story_table = {
  {
    { name = "start", condition = story_elapsed_check(2) },
    -- The cursor goes to the first copy, where the blueprint is changed: a chest at the end of the belt.
    { condition = function() return game.simulation.move_cursor({ position = { CORNERS[1].x + 4.5, CORNERS[1].y + 4.5 } }) end },
    {
      condition = story_elapsed_check(0.5),
      action = function()
        chest = remote.call("linked-blueprints", "simulation_add", blueprint, "iron-chest", 4.5, 4.5, 0)
      end,
    },
    -- Every copy plans it at once; then it is built, copy by copy.
    { condition = story_elapsed_check(1.5) },
    { condition = every(0.6, build_next) },
    { condition = story_elapsed_check(2.5) },
    -- Taken out of the blueprint again: every copy takes it away.
    { condition = function() return game.simulation.move_cursor({ position = { CORNERS[2].x + 4.5, CORNERS[2].y + 4.5 } }) end },
    {
      condition = story_elapsed_check(0.5),
      action = function()
        remote.call("linked-blueprints", "simulation_remove", blueprint, chest)
      end,
    },
    { condition = story_elapsed_check(1.5) },
    { condition = every(0.6, remove_next) },
    {
      condition = story_elapsed_check(2),
      action = function() story_jump_to(storage.story, "start") end,
    },
  },
}
tip_story_init(story_table)
