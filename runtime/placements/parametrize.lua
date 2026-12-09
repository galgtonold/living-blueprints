-- Parameters on placements: a placement keeps the values it differs from its design's defaults in, and changing one
-- puts the placement in sync with what the design now makes of them (see core/params.lua and core/expand.lua). The
-- change is a design change like any other for the sync: parts are replaced, added or ordered removed, and what the
-- player changed by hand meanwhile comes out as a conflict.
local params = require("core.params")
local library = require("runtime.library.library")
local instances = require("runtime.placements.instances")
local sync = require("runtime.placements.sync")
local map = require("runtime.placements.map")
local expand = require("core.expand")

local parametrize = {}

-- The definition of a placement and the values its parameters have now: { [id] = value }. The definition is the stored one, not a copy: for
-- looking at, not for changing (copying a large library at each change of a value took a tenth of a second).
function parametrize.values(instance)
  local definitions = library.peek_all()
  local definition = definitions[instance.definition]
  if not definition then
    return nil, {}
  end
  return definition, (params.values(definition, instance.params, definitions))
end

-- Whether a placement's design has parameters to choose.
function parametrize.has_params(instance)
  return library.has_params(instance.definition)
end

-- Sets values for the parameters of a placement ({ [id] = value }; a value of nil takes the parameter back to its
-- default) and puts the placement in sync. Returns the number of conflicts the change left, or nil and a reason.
function parametrize.set(instance_id, changes, replace, batch)
  local instance = instances.get(instance_id)
  if not instance then
    return nil, "no instance"
  end
  local definitions = library.read_lazily()
  local definition = definitions[instance.definition]
  if not definition then
    return nil, "no design"
  end
  local overrides = {}
  for id, value in pairs(replace and {} or instance.params or {}) do
    overrides[id] = value
  end
  for id, value in pairs(changes or {}) do
    overrides[id] = value
  end
  -- A value that does not suit its parameter is not taken (a number out of range is brought into it).
  local kept = params.sanitize(definition, overrides, definitions)
  local before = instance.params
  instance.params = next(kept) ~= nil and kept or nil
  local ok, failure = pcall(sync.instance, instance_id, definitions)
  if not ok then
    -- The values did not make a design that can be built: the placement stays as it was. What the failed attempt had begun (parts ordered
    -- removed) is put in line again by a sync with the values it had.
    instance.params = before
    log("living-blueprints: parameter change failed: " .. tostring(failure))
    local restored, again = pcall(sync.instance, instance_id, library.read_lazily())
    if not restored then
      log("living-blueprints: and the placement could not be brought back in line: " .. tostring(again))
    end
    return nil, tostring(failure)
  end
  -- (`batch`: one of many in a row, and the map is drawn again once after them, not after each: that drew every placement of the game each time)
  if not batch then
    map.refresh()
  end
  return #instances.get(instance_id).conflicts
end

-- The values a placement hands down that a design inside does not take as they are (see expand.mismatches).
function parametrize.mismatches(instance)
  local definitions = library.peek_all()
  if not definitions[instance.definition] then
    return {}
  end
  return expand.mismatches(definitions, instance.definition, instance.params)
end

-- Takes every parameter of a placement back to its default.
function parametrize.reset(instance_id)
  local instance = instances.get(instance_id)
  if not instance then
    return nil, "no instance"
  end
  return parametrize.set(instance_id, {}, true)
end

-- Gives every other placement of the design the values this one has (what was chosen here is the example, the rest follow).
-- Returns how many placements were changed, or nil when the placement is gone.
function parametrize.copy_to_others(instance_id)
  local instance = instances.get(instance_id)
  if not instance then
    return nil
  end
  local changed = 0
  for _, other in ipairs(instances.of_definition(instance.definition)) do
    if other.id ~= instance_id then
      local overrides = {}
      for id, value in pairs(instance.params or {}) do
        overrides[id] = value
      end
      if parametrize.set(other.id, overrides, true, true) then
        changed = changed + 1
      end
    end
  end
  map.refresh()
  return changed
end

return parametrize
