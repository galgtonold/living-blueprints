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
