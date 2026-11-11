-- The pictures of the visual merge: a scratch surface where a few buildings are set up as the design has them, as the
-- world has them and as the merge would leave them, each in a spot of its own for a camera to look at.
local preview = {}

local NAME = "lb-merge-view"
-- Each player has a column of their own. The ground and the buildings of a view reach REACH tiles around its middle,
-- which is more than any camera of the window shows. Each of the three views has a surface of its own, with the same
-- place on it: what is drawn from the position of things (the look of shrubs, the edges of the ground) is then the
-- same in all three pictures.
local COLUMN, REACH = 160, 20

local function surface(view)
  local name = NAME .. "-" .. view
  local existing = game.surfaces[name]
  if existing then
    return existing
  end
  -- Nothing grows or lies about here: the ground is copied from the world the conflict is in (see copy_ground).
  local created = game.create_surface(name, {
    default_enable_all_autoplace_controls = false,
    autoplace_settings = {
      entity = { treat_missing_as_default = false, settings = {} },
      decorative = { treat_missing_as_default = false, settings = {} },
    },
    water = "none",
    seed = 1,
  })
  pcall(function()
    created.show_clouds = false
    created.always_day = true
  end)
  return created
end

local function spot(player_index)
  return { x = COLUMN * player_index + 0.5, y = 0.5 }
end

local function empty_spot(scratch, at)
  for _, entity in pairs(scratch.find_entities_filtered({ area = { { at.x - REACH, at.y - REACH }, { at.x + REACH, at.y + REACH } } })) do
    if entity.valid and entity.type ~= "character" then
      entity.destroy()
    end
  end
end

-- Lays the ground of the world around `center` on the scratch surface around `at`, tile for tile, so the picture
-- shows sand where there is sand, water where there is water. `shift` moves whole tiles, so they stay on the grid.
local function copy_ground(scratch, source, center, shift)
  local tiles = {}
  local left, top = math.floor(center.x - REACH), math.floor(center.y - REACH)
  for _, tile in pairs(source.find_tiles_filtered({ area = { { left, top }, { left + 2 * REACH, top + 2 * REACH } } })) do
    tiles[#tiles + 1] = { name = tile.name, position = { x = tile.position.x + shift.x, y = tile.position.y + shift.y } }
  end
  if #tiles > 0 then
    pcall(scratch.set_tiles, tiles, true)
  end
  -- What grows on a chunk when it is made is not part of the picture; what the world has there is.
  local area = { { left, top }, { left + 2 * REACH, top + 2 * REACH } }
  pcall(function()
    scratch.destroy_decoratives({ area = { { left + shift.x, top + shift.y }, { left + shift.x + 2 * REACH, top + shift.y + 2 * REACH } } })
    local decoratives = {}
    for _, found in pairs(source.find_decoratives_filtered({ area = area })) do
      decoratives[#decoratives + 1] = { name = found.decorative.name, amount = found.amount,
        position = { x = found.position.x + shift.x, y = found.position.y + shift.y } }
    end
    if #decoratives > 0 then
      scratch.create_decoratives({ check_collision = false, decoratives = decoratives })
    end
  end)
end

-- Trees, rocks, cliffs and ore of the world, which help to tell where one is. Laid after the buildings, so that where a
-- building stands there is no room for them.
local function copy_objects(scratch, source, center, shift)
  local left, top = math.floor(center.x - REACH), math.floor(center.y - REACH)
  local area = { { left, top }, { left + 2 * REACH, top + 2 * REACH } }
  for _, found in pairs(source.find_entities_filtered({ area = area, type = { "tree", "simple-entity", "cliff", "resource", "fish" } })) do
    pcall(function()
      local made = scratch.create_entity({ name = found.name, position = { x = found.position.x + shift.x, y = found.position.y + shift.y },
        direction = found.direction, amount = found.type == "resource" and found.amount or nil,
        cliff_orientation = found.type == "cliff" and found.cliff_orientation or nil, raise_built = false })
      if made then
        made.destructible = false
      end
    end)
  end
end

-- Sets up the states (absolute positions) around `center` in the player's view number `view`, on the ground the
-- `source` surface has there. A state with `ghost` set is drawn as a ghost. Returns the surface and the place the camera
-- looks at.
function preview.draw(player, view, states, center, source)
  local scratch = surface(view)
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
  local at = spot(player.index)
  storage.lb.preview_ready = storage.lb.preview_ready or {}
  local key = player.index .. ":" .. view
  if not storage.lb.preview_ready[key] then
    scratch.request_to_generate_chunks(at, 2)
    scratch.force_generate_chunk_requests()
    storage.lb.preview_ready[key] = true
  end
  empty_spot(scratch, at)
  -- A whole number of tiles from the world's place to the picture's, so the grid lines up.
  local shift = { x = math.floor(at.x) - math.floor(center.x), y = math.floor(at.y) - math.floor(center.y) }
  if source then
    copy_ground(scratch, source, center, shift)
  end
  for _, element_state in ipairs(states) do
    pcall(function()
      local params = { position = { x = element_state.position.x + shift.x, y = element_state.position.y + shift.y },
        direction = element_state.direction or 0, force = player.force, raise_built = false }
      if element_state.ghost then
        params.name = "entity-ghost"
        params.inner_name = element_state.name
      else
        params.name = element_state.name
      end
      local entity = scratch.create_entity(params)
      if entity then
        -- A building in dispute has a frame round it, in each of the pictures it is in.
        if element_state.highlight then
          local box = entity.selection_box
          marks[#marks + 1] = rendering.draw_rectangle({ color = { r = 1, g = 0.6, b = 0.1, a = 0.95 }, width = 3, filled = false,
            left_top = box.left_top, right_bottom = box.right_bottom, surface = scratch, players = { player } })
        end
        entity.destructible = false
        if not element_state.ghost then
          -- Standing still, but with its power full: the pictures show no warning about missing electricity.
          pcall(function() entity.disabled_by_script = true end)
          pcall(function() entity.operable = false end)
          pcall(function() entity.energy = 1e12 end)
        end
        local recipe = element_state.settings and element_state.settings.recipe
        if recipe and entity.set_recipe then
          pcall(function() entity.set_recipe(recipe) end)
        end
      end
    end)
  end
  if source then
    copy_objects(scratch, source, center, shift)
  end
  return scratch, { x = center.x + shift.x, y = center.y + shift.y }
end

-- Removes the buildings of a player's pictures.
function preview.clear(player)
  for view = 1, 3 do
    for _, object in ipairs(storage.lb.preview_marks and storage.lb.preview_marks[player.index .. ":" .. view] or {}) do
      if object.valid then
        object.destroy()
      end
    end
    local scratch = game.surfaces[NAME .. "-" .. view]
    if scratch then
      empty_spot(scratch, spot(player.index))
    end
  end
end

return preview
