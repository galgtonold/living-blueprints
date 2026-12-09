-- What other mods keep about their parts where a blueprint made by script does not see it, as the tags their own blueprint handler would give
-- (see world.capture: a design keeps the tags of other mods with its parts, state.foreign_tags, and puts them back on what it builds).
-- A mod writes them in on_player_setup_blueprint, which only a player's own blueprint raises; for the parts the mod reads out of the world, they
-- are made here from what stands there.
local compat = {}

-- Miniloader Redux: a miniloader is an inserter the player sees, with a hidden loader of the same name and a postfix under it that does the work
-- ("-l", "-turbo-l", "-turbo-lf-l": turbo mode, and its lane filter mode, one filter for each lane). The mode lives in the mod's own storage, and
-- comes back from its tag `ml_config` (scripts/config.lua, readConfigFromTag: keys left out are its defaults). Its direction and the tag that stops
-- it snapping to the belts beside it are left out: a design is turned and mirrored, and the mod finds the direction from the belts as it does
-- for a miniloader without a tag.
local MINILOADER_CONTROL = { "circuit_set_filters", "circuit_enable_disable", "circuit_condition", "connect_to_logistic_network", "logistic_condition" }
local function miniloader_tags(entity)
  if not (script.active_mods["miniloader-redux"] and entity.type == "inserter" and string.find(entity.name, "^hps__ml%-")) then
    return nil
  end
  local loader
  for _, found in pairs(entity.surface.find_entities_filtered({ type = "loader-1x1", position = entity.position, radius = 0.1 })) do
    if string.sub(found.name, 1, #entity.name + 1) == entity.name .. "-" then
      loader = found
    end
  end
  if not loader then
    return nil
  end
  local config = {
    turbo_mode = string.find(loader.name, "-turbo-", 1, true) ~= nil,
    lane_filter = string.find(loader.name, "-lf-", 1, true) ~= nil,
    filter_mode = loader.loader_filter_mode,
    filters = {},
  }
  for slot = 1, loader.filter_slot_count do
    local filter = loader.get_filter(slot)
    if filter then
      config.filters[slot] = filter
    end
  end
  local ok, control = pcall(entity.get_control_behavior)
  if ok and control then
    for _, key in ipairs(MINILOADER_CONTROL) do
      local fine, value = pcall(function() return control[key] end)
      if fine and value ~= nil then
        config[key] = value
      end
    end
    local fine, read = pcall(function() return control.circuit_read_hand_contents end)
    if fine then
      config.read_transfers = read
    end
  end
  if (entity.inserter_stack_size_override or 0) > 0 then
    config.stack_size = entity.inserter_stack_size_override
  end
  return { ml_config = config }
end

-- The tags another mod would give a part standing in the world in a player's blueprint, or nil.
function compat.tags_of(entity)
  if not (entity and entity.valid) or entity.type == "entity-ghost" then
    return nil
  end
  local ok, tags = pcall(miniloader_tags, entity)
  return ok and tags or nil
end

return compat
