-- What every tips-and-tricks scene starts with: a checkerboard ground, the test player the camera follows (into the editor and back) and whose
-- cursor moves - a simulation's cursor belongs to its camera's player -, and the camera. Called with { stand, zoom, cursor } (where the player
-- stands, the camera's zoom, where the cursor rests); sets the global `player` and gives follow_camera: on the line in the world, and on the
-- player in the editor (where the blueprint opens), as the player goes there and back. (A camera that only follows the player shows what is
-- around the player, who stands below the line.)
return function(options)
  game.surfaces[1].build_checkerboard({ { -40, -20 }, { 40, 20 } })
  player = game.simulation.create_test_player({ name = "Engineer" })
  player.teleport(options.stand)
  game.simulation.camera_player = player
  game.simulation.camera_zoom = options.zoom
  game.simulation.camera_alt_info = true
  game.simulation.camera_player_cursor_position = options.cursor
  local world = { 0, -0.5 }
  game.simulation.camera_position = world
  return function()
    if player.surface.index == 1 then
      game.simulation.camera_surface_index = 1
      game.simulation.camera_position = world
    else
      game.simulation.camera_surface_index = player.surface.index
      game.simulation.camera_position = player.position
    end
  end
end
