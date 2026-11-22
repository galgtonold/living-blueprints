-- Tips and tricks: a Living Blueprint and its copies. A row of four gear cells (a belt of iron plates, an inserter, an assembling machine, an inserter,
-- a belt of gears) are copies of one blueprint. The blueprint is opened in the editor, its machine is replaced with a faster one there and the
-- blueprint is saved: back in the world every copy is marked for the upgrade and upgraded, one after another. Then it starts again.
-- The mod's own scripts run here (data.lua names the mod in the simulation), driven through its remote interface (see runtime/simulation.lua).
require("__core__/lualib/story")

local surface = game.surfaces[1]
player = game.simulation.create_test_player({ name = "Engineer" })
player.teleport({ -1.5, 7 })
game.simulation.camera_position = { -1.5, 0 }
game.simulation.camera_zoom = 1.2
game.simulation.camera_alt_info = true
surface.build_checkerboard({ { -30, -16 }, { 26, 16 } })

-- Power for the row, from one interface with its own pole.
surface.create_entity({ name = "electric-energy-interface", position = { -13, -1 }, force = "player" })
surface.create_entity({ name = "medium-electric-pole", position = { -11.5, -2.5 }, force = "player" })

-- A cell: plates come on the belt at the top, the machine makes gears, they leave on the belt at the bottom.
local CELLS = { { x = -9, y = -4 }, { x = -5, y = -4 }, { x = -1, y = -4 }, { x = 3, y = -4 } }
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
local area = { left_top = { x = CELLS[1].x, y = CELLS[1].y }, right_bottom = { x = CELLS[1].x + 4, y = CELLS[1].y + 7 } }
blueprint = remote.call("linked-blueprints", "simulation_make", area, "Gear cell")
for index = 2, #CELLS do
  remote.call("linked-blueprints", "simulation_place", blueprint, CELLS[index].x, CELLS[index].y)
end
for _, ghost in pairs(surface.find_entities_filtered({ type = "entity-ghost" })) do
  ghost.revive()
end

-- Plates come in on the top belt of every cell, so the machines work.
local function feed()
  for _, belt in pairs(surface.find_entities_filtered({ name = "transport-belt", area = { { -30, -4.2 }, { 26, -3.8 } } })) do
    local line = belt.get_transport_line(1)
    if line.get_item_count() < 2 then
      line.insert_at_back({ name = "iron-plate", count = 1 })
    end
  end
end

-- What robots would do: one machine marked for an upgrade upgraded at a time, from left to right.
local function upgrade_next()
  local marked = surface.find_entities_filtered({ to_be_upgraded = true })
  table.sort(marked, function(a, b) return a.position.x < b.position.x end)
  if marked[1] then
    marked[1].apply_upgrade()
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
    { name = "start", condition = story_elapsed_check(2.5) },
    -- The pencil of the first cell's box opens its blueprint in the editor.
    { condition = function() return game.simulation.move_cursor({ position = { CELLS[1].x + 3, CELLS[1].y - 0.6 } }) end },
    {
      condition = story_elapsed_check(0.4),
      action = function()
        local shown = remote.call("linked-blueprints", "simulation_open", player.index, blueprint)
        if shown then
          game.simulation.camera_surface_index = shown.surface_index
          game.simulation.camera_position = { shown.x, shown.y }
          -- (the machine stands where it stands in the cell: 1.5, 3.5 from the blueprint's corner)
          machine_in_editor = { shown.corner.x + 1.5, shown.corner.y + 3.5 }
          game.simulation.camera_player_cursor_position = { shown.x + 6, shown.y + 4 }
        end
      end,
    },
    { condition = story_elapsed_check(1) },
    -- A faster machine is built over the old one, as a player builds from the hand.
    {
      action = function()
        player.cursor_stack.set_stack({ name = "assembling-machine-2", count = 1 })
      end,
    },
    { condition = function() return machine_in_editor and game.simulation.move_cursor({ position = machine_in_editor }) end },
    { condition = story_elapsed_check(0.4), action = function() game.simulation.control_press({ control = "build", notify = true }) end },
    { condition = story_elapsed_check(1.2), action = function() player.clear_cursor() end },
    -- Saved: back in the world, every copy is marked for the upgrade, and robots bring it.
    {
      condition = story_elapsed_check(0.6),
      action = function()
        remote.call("linked-blueprints", "simulation_save", player.index)
        game.simulation.camera_surface_index = surface.index
        game.simulation.camera_position = { -1.5, 0 }
      end,
    },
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
-- (the plates, every half second, beside the story)
script.on_nth_tick(30, feed)
