-- The pictures of the visual merge: a scratch surface where a few buildings are set up as the design has them, as the
-- world has them and as the merge would leave them, each in a spot of its own for a camera to look at.
local preview = {}

local NAME = "lb-merge-view"
-- Each player has a column of their own, a view is this far from the next.
local COLUMN, VIEW_GAP, REACH = 64, 24, 12

local function surface()
  local existing = game.surfaces[NAME]
  if existing then
    return existing
  end
  -- The ground of the ordinary map (sand and grass) without trees, rocks or water, so the buildings are seen as they are
  -- in the game and not on the editing floor.
  local created = game.create_surface(NAME, {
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

local function spot(player_index, view)
  return { x = COLUMN * player_index + VIEW_GAP * (view - 1) + 0.5, y = 0.5 }
end

local function empty_spot(scratch, at)
  for _, entity in pairs(scratch.find_entities_filtered({ area = { { at.x - REACH, at.y - REACH }, { at.x + REACH, at.y + REACH } } })) do
    if entity.valid and entity.type ~= "character" then
      entity.destroy()
    end
  end
end

-- Sets up the states (absolute positions) around `center` in the player's view number `view`. Returns the surface and
-- the place the camera looks at.
function preview.draw(player, view, states, center)
  local scratch = surface()
  local at = spot(player.index, view)
  storage.lb.preview_ready = storage.lb.preview_ready or {}
  local key = player.index .. ":" .. view
  if not storage.lb.preview_ready[key] then
    scratch.request_to_generate_chunks(at, 1)
    scratch.force_generate_chunk_requests()
    storage.lb.preview_ready[key] = true
  end
  empty_spot(scratch, at)
  for _, element_state in ipairs(states) do
    pcall(function()
      local entity = scratch.create_entity({ name = element_state.name,
        position = { x = element_state.position.x - center.x + at.x, y = element_state.position.y - center.y + at.y },
        direction = element_state.direction or 0, force = player.force, raise_built = false })
      if entity then
        entity.active = false
        entity.destructible = false
        entity.operable = false
        local recipe = element_state.settings and element_state.settings.recipe
        if recipe and entity.set_recipe then
          pcall(function() entity.set_recipe(recipe) end)
        end
      end
    end)
  end
  return scratch, at
end

-- Removes the buildings of a player's pictures.
function preview.clear(player)
  local scratch = game.surfaces[NAME]
  if not scratch then
    return
  end
  for view = 1, 3 do
    empty_spot(scratch, spot(player.index, view))
  end
end

return preview
