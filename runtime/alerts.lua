-- Conflicts are raised as alerts in the game's own alert bar, the way a missing item for construction is:
-- they show at the top right with an icon, and clicking one goes to the placement. They are refreshed
-- while the conflict lasts and disappear when it is resolved.
local library = require("runtime.library")
local instances = require("runtime.instances")
local map = require("runtime.map")

local alerts = {}

local ICON = { type = "item", name = "blueprint" }

-- Something standing in the placement that the alert can point at.
local function target_of(instance, surface, definitions)
  local left, top, right, bottom = map.box_for(definitions, instance)
  if not left then
    return nil
  end
  local found = surface.find_entities_filtered({
    area = { left_top = { x = left, y = top }, right_bottom = { x = right, y = bottom } },
    limit = 5,
  })
  for _, entity in ipairs(found) do
    if entity.valid and entity.type ~= "character" then
      return entity
    end
  end
  return nil
end

-- Raises an alert for every placement with a conflict, for every player. Called on a timer.
function alerts.refresh()
  -- (the designs only read, not copied: copying every design each second held the tick up in a large library; and the placements in the order
  -- they are kept, not sorted)
  local definitions = library.peek_all()
  local before = storage.lb.alert_targets or {}
  local targets = {}
  storage.lb.alert_targets = targets
  for _, instance in pairs(storage.lb.instances or {}) do
    local definition = definitions[instance.definition]
    local surface = game.surfaces[instance.surface_index]
    if definition and surface and #instance.conflicts > 0 then
      -- (the part the alert points at is kept while it stands: finding it again worked out the box of every placement in conflict anew after
      -- each change of a design, a tenth of a second. Kept in storage, so every machine points at the same one.)
      local entity = before[instance.id]
      if not (entity and entity.valid) then
        entity = target_of(instance, surface, definitions)
      end
      targets[instance.id] = entity
      if entity then
        for _, player in pairs(game.connected_players) do
          player.add_custom_alert(entity, ICON, { "lb.alert-conflict", definition.name, #instance.conflicts }, true)
        end
      end
    end
  end
end

return alerts
