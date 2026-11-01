-- Undoing the placing of a design (Ctrl+Z) takes its buildings away without mining them, so no mined event tells the mod.
-- The undo event lists what was undone; a placement with nothing left in the world is forgotten, with its map box.
local instances = require("runtime.instances")
local sync = require("runtime.sync")
local map = require("runtime.map")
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
      for _, found in pairs(surface.find_entities_filtered({ position = state.position, radius = 0.6 })) do
        if found.name == state.name or (found.type == "entity-ghost" and found.ghost_name == state.name) then
          return true
        end
      end
    end
  end
  return false
end

local function touches(instance, spots)
  for _, spot in ipairs(spots) do
    if spot.surface_index == instance.surface_index then
      for _, state in pairs(instance.base) do
        if state.position and math.abs(state.position.x - spot.x) < 0.6 and math.abs(state.position.y - spot.y) < 0.6 then
          return true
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
  for _, instance in ipairs(instances.sorted()) do
    if touches(instance, spots) and not placement_remains(instance) then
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
