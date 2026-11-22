-- What the mod's tips-and-tricks simulations ask of it (data.lua loads the mod's scripts into them): make a blueprint of buildings that stand, place
-- it, and add or take away a part of it, the way the editor's Save changes does. On the mod's remote interface, as "simulation_*": nothing here
-- a player could not do in the game with the window and the editor.
local library = require("runtime.library")
local lab = require("runtime.lab")
local instances = require("runtime.instances")
local sync = require("runtime.sync")
local map = require("runtime.map")
local gui = require("runtime.gui")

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

-- The blueprint opened in the editor for the player, as its pencil does (with the editor's panel). Returns where the editor shows it:
-- { surface_index, x, y (the middle of its parts), corner = { x, y } (its 0, 0) }, or nil when it could not be opened.
function simulation.open(player_index, id)
  local player = game.get_player(player_index)
  local ok, reason = lab.open(player, id)
  gui.opened(player, ok, reason)
  if not ok then
    return nil
  end
  local origin = lab.origin_of(id)
  local left, top, right, bottom = lab.extent(id)
  return { surface_index = game.surfaces[lab.surface_name()].index, x = origin.x + ((left or 0) + (right or 0)) / 2,
    y = origin.y + ((top or 0) + (bottom or 0)) / 2, corner = { x = origin.x, y = origin.y } }
end

-- The open blueprint saved, as Save changes does: the player is back where they were, and every placement follows.
function simulation.save(player_index)
  local player = game.get_player(player_index)
  local summary, reason = lab.commit(player)
  gui.committed(player, summary, reason)
  return summary ~= nil
end

-- Every part of the blueprint named `from` becomes `to` (the scene puts its blueprint back as it was, between two showings), and every placement
-- follows.
function simulation.swap(id, from, to)
  local definition = library.read(id)
  for _, state in pairs(definition.elements) do
    if state.name == from then
      state.name = to
    end
  end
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
    simulation_open = simulation.open,
    simulation_save = simulation.save,
    simulation_swap = simulation.swap,
  }
end

return simulation
