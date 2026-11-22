-- What the mod's tips-and-tricks simulations ask of it (data.lua loads the mod's scripts into them): make a blueprint of buildings that stand, place
-- it, and add or take away a part of it, the way the editor's Save changes does. On the mod's remote interface, as "simulation_*": nothing here
-- a player could not do in the game with the window and the editor.
local library = require("runtime.library")
local lab = require("runtime.lab")
local instances = require("runtime.instances")
local sync = require("runtime.sync")
local map = require("runtime.map")

local simulation = {}

-- The buildings in `area` ({ left_top, right_bottom }) of the first surface become a Living Blueprint named `name`, and where they stand its first
-- placement. Returns its id.
function simulation.make(area, name)
  local id = library.next_id()
  lab.capture(game.surfaces[1], game.forces.player, id, name, area)
  instances.register(library.read_all(), id, game.surfaces[1], "player", { x = math.floor(area.left_top.x), y = math.floor(area.left_top.y) }, 0)
    .seen = true
  map.refresh()
  return id
end

-- A placement of the blueprint with its corner at (x, y): its parts are planned as ghosts. Returns the placement's id.
function simulation.place(id, x, y)
  local instance = instances.register(library.read_all(), id, game.surfaces[1], "player", { x = x, y = y }, 0)
  instance.base = {}
  sync.instance(instance.id, library.read_all())
  map.refresh()
  return instance.id
end

-- A part added to the blueprint (`name` at (x, y) from its corner, facing `direction`) and every placement brought in step: the part is planned as
-- a ghost in each. Returns the part's id, for taking it away again.
function simulation.add(id, name, x, y, direction)
  local definition = library.read(id)
  storage.lb.element_counter = (storage.lb.element_counter or 0) + 1
  local element_id = "sim" .. storage.lb.element_counter
  definition.elements[element_id] = { name = name, quality = "normal", direction = direction or 0, position = { x = x, y = y }, settings = {} }
  definition.version = definition.version + 1
  library.write(definition)
  sync.definition_changed(id)
  map.refresh()
  return element_id
end

-- A part taken out of the blueprint again: every placement orders it removed.
function simulation.remove(id, element_id)
  local definition = library.read(id)
  definition.elements[element_id] = nil
  definition.version = definition.version + 1
  library.write(definition)
  sync.definition_changed(id)
  map.refresh()
end

function simulation.interface()
  return {
    simulation_make = simulation.make,
    simulation_place = simulation.place,
    simulation_add = simulation.add,
    simulation_remove = simulation.remove,
  }
end

return simulation
