-- How fast every inserter of the game swings, as the mods have left it (a mod may change an inserter's speed: Pyanodons gives the basic inserter
-- the rotation of the long-handed one). The flow model reads it at run time (it cannot ask the game for it).
local speeds = {}
for name, prototype in pairs(data.raw["inserter"] or {}) do
  speeds[name] = { rotation = prototype.rotation_speed, extension = prototype.extension_speed }
end
data:extend({ { type = "mod-data", name = "lb-inserter-speeds", data = speeds } })

-- The supply is as fast as the fastest belt of the game, whatever mods add it: Space Age's turbo belt (60 a second) comes after this mod's data.lua,
-- so the speed is taken here, when every mod has made its belts.
do
  local fastest = 0
  for name, belt in pairs(data.raw["transport-belt"]) do
    if name ~= "lb-supply" and (belt.speed or 0) > fastest then
      fastest = belt.speed
    end
  end
  local supply = data.raw["transport-belt"]["lb-supply"]
  if supply and fastest > (supply.speed or 0) then
    supply.speed = fastest
  end
  local tunnel = data.raw["underground-belt"] and data.raw["underground-belt"]["lb-supply-underground"]
  if tunnel and fastest > (tunnel.speed or 0) then
    tunnel.speed = fastest
  end
end

-- A stand-in for a space platform's hub, for trying a platform's design out in the editing area (the game builds the real one only on a platform):
-- its size and look, and what it holds chosen beside its window like an infinity chest's (the cargo the hub would hold, or what it takes in).
do
  local hub = data.raw["space-platform-hub"] and data.raw["space-platform-hub"]["space-platform-hub"]
  local chest = data.raw["infinity-container"] and data.raw["infinity-container"]["infinity-chest"]
  if hub and chest then
    local stand = table.deepcopy(chest)
    stand.name = "lb-platform-hub"
    stand.icon, stand.icons, stand.icon_size = hub.icon, nil, hub.icon_size or 64
    stand.collision_box = table.deepcopy(hub.collision_box)
    stand.selection_box = table.deepcopy(hub.selection_box)
    stand.inventory_size = hub.inventory_size or 59
    stand.minable = { mining_time = 0.1, result = "lb-platform-hub" }
    stand.placeable_by = nil
    stand.surface_conditions = nil
    local picture = hub.graphics_set and hub.graphics_set.picture
    if picture and picture[1] and picture[1].layers then
      stand.picture = { layers = table.deepcopy(picture[1].layers) }
    end
    local item = table.deepcopy(data.raw["item"]["infinity-chest"])
    item.name = "lb-platform-hub"
    item.icon, item.icons, item.icon_size = hub.icon, nil, hub.icon_size or 64
    item.place_result = "lb-platform-hub"
    item.order = "z[lb-platform-hub]"
    data:extend({ stand, item })
  end
end
