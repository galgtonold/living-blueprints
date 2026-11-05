-- How fast every inserter of the game swings, as the mods have left it (a mod may change an inserter's speed: Pyanodons gives the basic inserter
-- the rotation of the long-handed one). The flow model reads it at run time (it cannot ask the game for it).
local speeds = {}
for name, prototype in pairs(data.raw["inserter"] or {}) do
  speeds[name] = { rotation = prototype.rotation_speed, extension = prototype.extension_speed }
end
data:extend({ { type = "mod-data", name = "lb-inserter-speeds", data = speeds } })
