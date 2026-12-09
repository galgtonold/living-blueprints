-- What stands under the buttons the mod draws in the game: an entity nobody sees, which the game selects (it has the highest selection priority)
-- instead of the building behind the button. A window of the game takes the mouse from what is behind it; this does the same for a button that is
-- only a drawing, so that hovering or clicking it never selects or opens the building under it.
--
-- Two sizes of entity (lb-hit-half, lb-hit-one, see data.lua); a button of more than half a tile is covered by several whole-tile ones side by side.
local hits = {}

-- A rectangle a tile high and 1.5 to 12 tiles wide (the plate of a placement's name) gets one entity as wide as it, lb-hit-w<halves> (see data.lua):
-- pointing at it outlines the whole plate, not the one tile of it under the mouse.
local WIDE_MIN, WIDE_MAX = 3, 24

-- The names of every size, for finding them.
hits.NAMES = { "lb-hit-one", "lb-hit-half" }
for halves = WIDE_MIN, WIDE_MAX do
  hits.NAMES[#hits.NAMES + 1] = "lb-hit-w" .. halves
end

-- The entities that cover a rectangle (in tiles) on a surface, as a list. They are not destructible.
function hits.make(surface, force, left, top, right, bottom)
  local width, height = right - left, bottom - top
  local spots = {}
  local name = "lb-hit-one"
  local halves = math.floor(width * 2 + 0.5)
  if height >= 0.9 and height <= 1.05 and width > 1.05 and halves >= WIDE_MIN and halves <= WIDE_MAX then
    name = "lb-hit-w" .. halves
    spots[1] = { x = (left + right) / 2, y = (top + bottom) / 2 }
  elseif width <= 0.55 and height <= 0.55 then
    name = "lb-hit-half"
    spots[1] = { x = (left + right) / 2, y = (top + bottom) / 2 }
  else
    local columns, rows = math.max(1, math.ceil(width)), math.max(1, math.ceil(height))
    for column = 0, columns - 1 do
      for row = 0, rows - 1 do
        spots[#spots + 1] = { x = left + (column + 0.5) * width / columns, y = top + (row + 0.5) * height / rows }
      end
    end
  end
  local made = {}
  for _, spot in ipairs(spots) do
    local ok, entity = pcall(surface.create_entity, { name = name, position = spot, force = force, raise_built = false })
    if ok and entity then
      entity.destructible = false
      made[#made + 1] = entity
    end
  end
  return made
end

local function key_of(button)
  return button.surface_index .. ":" .. button.left .. ":" .. button.top .. ":" .. button.right .. ":" .. button.bottom
end

local function destroy_all(entities)
  for _, entity in ipairs(entities) do
    if entity.valid then
      entity.destroy()
    end
  end
end

-- Keeps the entities of a set of buttons (`owner` names the set; `buttons` are { surface_index, left, top, right, bottom }) as the buttons are:
-- those of buttons that are gone are taken away, the buttons that are new get theirs, and the ones that stand as they were are left alone (a
-- redrawing of all the buttons does not make them all again).
function hits.sync(owner, buttons, force)
  storage.lb.hits = storage.lb.hits or {}
  local have = storage.lb.hits[owner] or {}
  local want = {}
  for _, button in ipairs(buttons) do
    want[key_of(button)] = button
  end
  for key, entities in pairs(have) do
    local stale = not want[key]
    for _, entity in ipairs(entities) do
      stale = stale or not entity.valid
    end
    if stale then
      destroy_all(entities)
      have[key] = nil
    end
  end
  for key, button in pairs(want) do
    if not have[key] then
      local surface = game.surfaces[button.surface_index]
      if surface then
        have[key] = hits.make(surface, force, button.left, button.top, button.right, button.bottom)
      end
    end
  end
  storage.lb.hits[owner] = have
end

return hits
