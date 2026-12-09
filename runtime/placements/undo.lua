-- Undoing the placing of a design (Ctrl+Z) takes its buildings away without mining them, so no mined event tells the mod.
-- The undo event lists what was undone; a placement with nothing left in the world is forgotten, with its map box.
local instances = require("runtime.placements.instances")
local sync = require("runtime.placements.sync")
local map = require("runtime.placements.map")
local gui = require("runtime.gui")

local undo = {}

-- Whether any building or ghost of a placement is still in the world.
local function placement_remains(instance)
  local surface = game.surfaces[instance.surface_index]
  if not surface then
    return false
  end
  for _, state in pairs(instance.base) do
    if state.name and state.position then
      for _, found in pairs(surface.find_entities_filtered({ position = state.position, radius = 0.6, type = "resource", invert = true })) do
        if found.name == state.name or (found.type == "entity-ghost" and found.ghost_name == state.name) then
          return true
        end
      end
    end
  end
  return false
end

-- The undone spots by surface and by half-tile cell (an undo of a large paste lists hundreds, and a base has hundreds of placements of hundreds of
-- parts each: a part is looked up in its cell and the ones beside it, not compared with every spot).
local function cell_of(x, y)
  return math.floor(x * 2 + 0.5), math.floor(y * 2 + 0.5)
end

local function index_spots(spots)
  local by_surface = {}
  for _, spot in ipairs(spots) do
    local cells = by_surface[spot.surface_index] or {}
    by_surface[spot.surface_index] = cells
    local cx, cy = cell_of(spot.x, spot.y)
    local key = cx .. ":" .. cy
    cells[key] = cells[key] or {}
    table.insert(cells[key], spot)
  end
  return by_surface
end

local function touches(instance, by_surface)
  local cells = by_surface[instance.surface_index]
  if not cells then
    return false
  end
  for _, state in pairs(instance.base) do
    local p = state.position
    if p then
      local cx, cy = cell_of(p.x, p.y)
      for dx = -1, 1 do
        for dy = -1, 1 do
          for _, spot in ipairs(cells[(cx + dx) .. ":" .. (cy + dy)] or {}) do
            if math.abs(p.x - spot.x) < 0.6 and math.abs(p.y - spot.y) < 0.6 then
              return true
            end
          end
        end
      end
    end
  end
  return false
end

-- `actions` are the undo event's: each has a surface_index and a target with a position.
function undo.apply(actions)
  local spots = {}
  for _, action in ipairs(actions or {}) do
    if action.target and action.target.position and action.surface_index then
      spots[#spots + 1] = { surface_index = action.surface_index, x = action.target.position.x, y = action.target.position.y }
    end
  end
  if #spots == 0 then
    return 0
  end
  local forgotten = 0
  local by_surface = index_spots(spots)
  for _, instance in ipairs(instances.sorted()) do
    if touches(instance, by_surface) and not placement_remains(instance) then
      sync.cancel_waiting(instance)
      instances.discard(instance.id)
      forgotten = forgotten + 1
    end
  end
  if forgotten > 0 then
    map.refresh()
    gui.refresh_open()
  end
  return forgotten
end

return undo
