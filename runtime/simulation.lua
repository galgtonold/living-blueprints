-- What the mod's tips-and-tricks simulations ask of it (data.lua loads the mod's scripts into them): make a blueprint of buildings that stand, place
-- it, and add or take away a part of it, the way the editor's Save changes does. On the mod's remote interface, as "simulation_*": nothing here
-- a player could not do in the game with the window and the editor.
local library = require("runtime.library.library")
local lab = require("runtime.lab")
local instances = require("runtime.placements.instances")
local sync = require("runtime.placements.sync")
local map = require("runtime.placements.map")
local gui = require("runtime.gui")
local parametrize = require("runtime.placements.parametrize")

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

-- A gear line as it is built in a factory, on the first surface: a belt of iron plates from the left, `count` gear cells along it (an inserter, an
-- assembling machine making gears, an inserter, a pole; the first at `x`, `y`, the others 4 tiles on each), and a belt of gears to the right.
-- The belts and the power come from beyond the cells, as from the rest of a factory; simulation.flow keeps the belts moving. With `only_first`,
-- only the first cell is built (the others are to be placed from its blueprint). Returns the corners of the cells.
function simulation.line(x, y, count, only_first)
  local surface = game.surfaces[1]
  local corners = {}
  for index = 1, count do
    corners[index] = { x = x + (index - 1) * 4, y = y }
  end
  local right = x + count * 4
  for belt_x = x - 24, right + 24 do
    local in_cells = belt_x >= x and belt_x < right
    if not in_cells or (only_first and belt_x >= x + 4) then
      for _, belt_y in ipairs({ y + 0.5, y + 6.5 }) do
        surface.create_entity({ name = "transport-belt", position = { belt_x + 0.5, belt_y }, direction = defines.direction.east, force = "player" })
      end
    end
  end
  surface.create_entity({ name = "electric-energy-interface", position = { x - 11, y + 3 }, force = "player" })
  surface.create_entity({ name = "medium-electric-pole", position = { x - 8.5, y + 2.5 }, force = "player" })
  -- (and one more on the way to the first cell's pole: a medium pole reaches 9 tiles)
  surface.create_entity({ name = "medium-electric-pole", position = { x - 2.5, y + 2.5 }, force = "player" })
  for index = 1, only_first and 1 or count do
    local corner = corners[index]
    for belt_x = 0, 3 do
      for _, belt_y in ipairs({ 0.5, 6.5 }) do
        surface.create_entity({ name = "transport-belt", position = { corner.x + belt_x + 0.5, corner.y + belt_y }, direction = defines.direction.east,
          force = "player" })
      end
    end
    surface.create_entity({ name = "inserter", position = { corner.x + 1.5, corner.y + 1.5 }, direction = defines.direction.north, force = "player" })
    surface.create_entity({ name = "assembling-machine-1", position = { corner.x + 1.5, corner.y + 3.5 }, force = "player", recipe = "iron-gear-wheel" })
    surface.create_entity({ name = "inserter", position = { corner.x + 1.5, corner.y + 5.5 }, direction = defines.direction.north, force = "player" })
    surface.create_entity({ name = "medium-electric-pole", position = { corner.x + 3.5, corner.y + 2.5 }, force = "player" })
  end
  storage.lb.sim_lines = storage.lb.sim_lines or {}
  table.insert(storage.lb.sim_lines, { x = x, y = y, right = right })
  return corners
end

-- The belts of the gear lines move: plates come in at the left end, out of view; what reaches the right end, out of view too, is taken away.
function simulation.flow()
  local surface = game.surfaces[1]
  for _, line in ipairs(storage.lb.sim_lines or {}) do
    local first = surface.find_entities_filtered({ name = "transport-belt", position = { line.x - 23.5, line.y + 0.5 } })[1]
    if first then
      for lane = 1, 2 do
        local transport = first.get_transport_line(lane)
        if transport.can_insert_at_back() then
          transport.insert_at_back({ name = "iron-plate", count = 1 })
        end
      end
    end
    for _, belt_y in ipairs({ line.y + 0.5, line.y + 6.5 }) do
      local last = surface.find_entities_filtered({ name = "transport-belt", position = { line.right + 24.5, belt_y } })[1]
      if last then
        last.get_transport_line(1).clear()
        last.get_transport_line(2).clear()
      end
    end
  end
end

-- A button of the mod pressed by the player, through its own click handler (Add inputs and outputs is "lb-wire", the blueprint's version for
-- every conflict of a placement "lb-resolve-all-master" with { instance = id, choice = "master" }, and so on).
function simulation.click(player_index, name, tags)
  gui.click(game.get_player(player_index), { name = name, tags = tags or {}, valid = true })
end

-- The placements of a blueprint, by their place from left to right.
function simulation.placements(id)
  local list = {}
  for _, instance in ipairs(instances.of_definition(id)) do
    list[#list + 1] = instance
  end
  table.sort(list, function(a, b) return a.anchor.x < b.anchor.x end)
  local ids = {}
  for index, instance in ipairs(list) do
    ids[index] = instance.id
  end
  return ids
end

-- A placement looked at at once (what the sweep would find a little later): what was changed by hand there is seen.
function simulation.check(instance_id)
  sync.instance(instance_id, library.read_all())
  map.refresh()
end

-- Every placement of the blueprint looked at at once, when the robots of a scene are done (the scene builds and upgrades by script, which raises no
-- event the mod would see): a placement whose upgrades are all done is up to date again, its box green.
function simulation.settle(id)
  local definitions = library.read_all()
  for _, instance in ipairs(instances.of_definition(id)) do
    sync.instance(instance.id, definitions)
  end
  map.refresh()
end

-- The blueprint gets parameters ({ params, bindings }, as the parameters window makes them); every placement follows.
function simulation.parameters(id, spec)
  local definition = library.read(id)
  definition.params = spec.params or definition.params
  definition.bindings = spec.bindings or definition.bindings
  definition.version = definition.version + 1
  library.write(definition)
  sync.definition_changed(id)
  map.refresh()
end

-- The id of the blueprint's part named `name` (the first one), for binding it to a parameter.
function simulation.part(id, name)
  for element_id, state in pairs(library.peek(id).elements) do
    if state.name == name then
      return element_id
    end
  end
end

-- A placement given values for its parameters ({ [param id] = value }), as its values window does.
function simulation.values(instance_id, values)
  parametrize.set(instance_id, values)
end

-- Every placement and every blueprint forgotten (the buildings stay): a scene that makes a blueprint starts its next round without it.
function simulation.forget()
  for _, instance in ipairs(instances.sorted()) do
    instances.remove(instance.id)
  end
  for id in pairs(library.peek_all()) do
    library.remove(id)
  end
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
    simulation_line = simulation.line,
    simulation_flow = simulation.flow,
    simulation_click = simulation.click,
    simulation_placements = simulation.placements,
    simulation_check = simulation.check,
    simulation_settle = simulation.settle,
    simulation_parameters = simulation.parameters,
    simulation_part = simulation.part,
    simulation_values = simulation.values,
    simulation_forget = simulation.forget,
  }
end

return simulation
