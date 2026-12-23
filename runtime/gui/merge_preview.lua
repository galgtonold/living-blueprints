-- The pictures of the visual merge: a scratch surface where a few buildings are set up as the design has them, as the
-- world has them and as the merge would leave them, each in a spot of its own for a camera to look at.
local world = require("runtime.placements.world")

local preview = {}

local NAME = "lb-merge-view"
-- The pictures are drawn at the very place of the world (not moved to a column of their own) on surfaces made from the world's own map settings and
-- seed, so the ground, the shrubs and the rocks come out the same as in the world, and the same in the three pictures and every time they are drawn.
-- Each picture of each player has a surface of its own.

-- The surface of a picture, made like the source surface (its seed and settings, without enemies), or the one made before.
local function surface(player_index, view, source)
  local name = NAME .. "-" .. player_index .. "-" .. view .. "-" .. source.name
  local existing = game.surfaces[name]
  if existing then
    return existing
  end
  local settings = source.map_gen_settings
  pcall(function()
    settings.peaceful_mode = true
    settings.autoplace_controls = settings.autoplace_controls or {}
    settings.autoplace_controls["enemy-base"] = { frequency = 0, size = 0, richness = 0 }
  end)
  local created = game.create_surface(name, settings)
  pcall(function()
    created.show_clouds = false
    -- Always bright day, whatever the time of the world is: things are hard to see in the dark.
    created.always_day = true
    created.freeze_daytime = true
    created.daytime = 0
  end)
  storage.lb.preview_surfaces = storage.lb.preview_surfaces or {}
  storage.lb.preview_surfaces[player_index] = storage.lb.preview_surfaces[player_index] or {}
  storage.lb.preview_surfaces[player_index][name] = true
  return created
end

-- Makes sure the ground of the area is generated (as the world generated it, from the same seed and settings).
local function regenerate(scratch, area)
  local first_x, first_y = math.floor(area.left / 32), math.floor(area.top / 32)
  local last_x, last_y = math.floor(area.right / 32), math.floor(area.bottom / 32)
  for chunk_x = first_x, last_x do
    for chunk_y = first_y, last_y do
      if not scratch.is_chunk_generated({ x = chunk_x, y = chunk_y }) then
        scratch.request_to_generate_chunks({ x = chunk_x * 32 + 16, y = chunk_y * 32 + 16 }, 0)
      end
    end
  end
  scratch.force_generate_chunk_requests()
end

-- What the world's ground has that generation does not: tiles laid by hand (concrete, landfill), as they are.
local function copy_tiles(scratch, source, area)
  local tiles = {}
  for _, tile in pairs(source.find_tiles_filtered({ area = { { area.left, area.top }, { area.right, area.bottom } } })) do
    if scratch.get_tile(tile.position.x, tile.position.y).name ~= tile.name then
      tiles[#tiles + 1] = { name = tile.name, position = tile.position }
    end
  end
  if #tiles > 0 then
    pcall(scratch.set_tiles, tiles, true)
  end
end

-- Trees, rocks and cliffs of the world, the way the world has them (the ones generation made are taken away first: a tree cut down in the world is
-- gone in the picture, and where a building stands there is no room for one). Laid after the buildings.
local OBJECT_TYPES = { "tree", "simple-entity", "cliff", "fish" }

local function clear_objects(scratch, area)
  -- (everything the last picture put there goes too, and the objects generation made; the ore stays, it is as generated)
  for _, found in pairs(scratch.find_entities_filtered({ area = { { area.left, area.top }, { area.right, area.bottom } } })) do
    if found.valid and found.type ~= "resource" and found.type ~= "character" then
      found.destroy()
    end
  end
end

local function copy_objects(scratch, source, area)
  for _, found in pairs(source.find_entities_filtered({ area = { { area.left, area.top }, { area.right, area.bottom } }, type = OBJECT_TYPES })) do
    pcall(function()
      local made = scratch.create_entity({ name = found.name, position = found.position, direction = found.direction,
        graphics_variation = found.graphics_variation, cliff_orientation = found.type == "cliff" and found.cliff_orientation or nil,
        raise_built = false, create_build_effect_smoke = false })
      if made then
        made.destructible = false
      end
    end)
  end
end

-- Sets up the states (absolute positions) around `center` in the player's view number `view`, on the ground the
-- `source` surface has there. A state with `ghost` set is drawn as a ghost. Returns the surface and the place the camera
-- looks at.
function preview.draw(player, view, states, center, source, reach)
  local scratch = surface(player.index, view, source)
  -- Always bright day, whatever the time of the world is (set at every drawing: a surface made earlier has it too).
  pcall(function()
    scratch.always_day = true
    scratch.freeze_daytime = true
    scratch.daytime = 0
  end)
  -- (the frames round the buildings in dispute from the last time are taken away)
  storage.lb.preview_marks = storage.lb.preview_marks or {}
  local mark_key = player.index .. ":" .. view
  for _, object in ipairs(storage.lb.preview_marks[mark_key] or {}) do
    if object.valid then
      object.destroy()
    end
  end
  local marks = {}
  storage.lb.preview_marks[mark_key] = marks
  reach = math.max(8, math.min(reach or 20, 90))
  local area = { left = math.floor(center.x - reach), top = math.floor(center.y - reach),
    right = math.ceil(center.x + reach), bottom = math.ceil(center.y + reach) }
  regenerate(scratch, area)
  clear_objects(scratch, area)
  copy_tiles(scratch, source, area)
  for _, element_state in ipairs(states) do
    pcall(function()
      local params = { position = { x = element_state.position.x, y = element_state.position.y },
        direction = element_state.direction or 0, force = player.force, raise_built = false, create_build_effect_smoke = false }
      if element_state.ghost then
        params.name = "entity-ghost"
        params.inner_name = element_state.name
      else
        params.name = element_state.name
      end
      -- (an underground belt's or a loader's half, entrance or exit, as the blueprint keeps it: without it each was built as an entrance, and an
      -- exit was shown going into the ground)
      local half = element_state.settings and element_state.settings.type
      if half == "input" or half == "output" then
        params.type = half
      end
      local entity = scratch.create_entity(params)
      if entity then
        -- A building in dispute has a frame round it, in each of the pictures it is in.
        if element_state.highlight then
          local box = entity.selection_box
          marks[#marks + 1] = rendering.draw_rectangle({ color = { r = 1, g = 0.6, b = 0.1, a = 0.95 }, width = 3, filled = false,
            left_top = box.left_top, right_bottom = box.right_bottom, surface = scratch, players = { player } })
        end
        -- Its settings, all that the blueprint keeps (a splitter's priorities and filter, an inserter's filters, a recipe), so that the pictures
        -- show them as the game's alt mode does: two splitters that differ only in their priority looked the same in all three. (Before it is
        -- made inoperable: a blueprint pasted over a building that cannot be opened changes nothing.)
        if element_state.settings and next(element_state.settings) then
          local ok = world.paste_settings(scratch, player.force, element_state)
          local recipe = element_state.settings.recipe
          if not ok and recipe and entity.valid and entity.set_recipe then
            pcall(function() entity.set_recipe(recipe) end)
          end
        end
        entity.destructible = false
        if not element_state.ghost then
          -- Standing still, but with its power full: the pictures show no warning about missing electricity.
          pcall(function() entity.disabled_by_script = true end)
          pcall(function() entity.operable = false end)
          pcall(function() entity.energy = 1e12 end)
        end
      end
    end)
  end
  copy_objects(scratch, source, area)
  return scratch, { x = center.x, y = center.y }
end

-- Removes the buildings of a player's pictures.
function preview.clear(player)
  for view = 1, 3 do
    for _, object in ipairs(storage.lb.preview_marks and storage.lb.preview_marks[player.index .. ":" .. view] or {}) do
      if object.valid then
        object.destroy()
      end
    end
  end
  -- The buildings of the pictures go; the ground stays for the next time (it is made again when a picture is drawn).
  for name in pairs(storage.lb.preview_surfaces and storage.lb.preview_surfaces[player.index] or {}) do
    local scratch = game.surfaces[name]
    if scratch then
      for _, entity in pairs(scratch.find_entities_filtered({ force = player.force })) do
        if entity.valid then
          entity.destroy()
        end
      end
    end
  end
end

return preview
