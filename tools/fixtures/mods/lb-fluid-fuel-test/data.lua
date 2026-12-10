-- Parts that burn a fluid (energy_source of type "fluid"), shaped as Diesel Machines' are: one fuel box, "input-output", open on every side of
-- an inserter's tile, on the west and east of an assembling machine. A fuel fluid of its own, with nothing to make it.
local fuel = table.deepcopy(data.raw.fluid["light-oil"])
fuel.name = "lb-test-diesel"
fuel.fuel_value = "1MJ"
fuel.order = "z"

local function fuel_source(connections, volume)
  return { type = "fluid", burns_fluid = true, scale_fluid_usage = true,
    fluid_box = { volume = volume, production_type = "input-output", pipe_connections = connections } }
end

local inserter = table.deepcopy(data.raw.inserter["fast-inserter"])
inserter.name = "lb-diesel-inserter"
inserter.minable.result = "lb-diesel-inserter"
inserter.energy_source = fuel_source({
  { direction = defines.direction.north, position = { 0, 0 } },
  { direction = defines.direction.south, position = { 0, 0 } },
  { direction = defines.direction.west, position = { 0, 0 } },
  { direction = defines.direction.east, position = { 0, 0 } },
}, 100)

local assembler = table.deepcopy(data.raw["assembling-machine"]["assembling-machine-2"])
assembler.name = "lb-diesel-assembler"
assembler.minable.result = "lb-diesel-assembler"
assembler.energy_source = fuel_source({
  { direction = defines.direction.west, position = { -1, 0 } },
  { direction = defines.direction.east, position = { 1, 0 } },
}, 100)

local function item(name, from)
  local copy = table.deepcopy(data.raw.item[from])
  copy.name, copy.place_result, copy.order = name, name, "z"
  return copy
end

data:extend({ fuel, inserter, assembler, item("lb-diesel-inserter", "fast-inserter"), item("lb-diesel-assembler", "assembling-machine-2") })
