-- Lab surface: definitions are edited here with normal gameplay, then committed.
--
-- Each definition gets a fixed slot on a dedicated surface. Opening a definition
-- builds it there as real entities; committing captures the slot again, keeps
-- element ids where the entity is still the same, bumps the version and syncs
-- every instance that depends on the definition.
local library = require("runtime.library")
local world = require("runtime.world")
local sync = require("runtime.sync")
local model = require("core.model")
local expand = require("core.expand")
local map = require("runtime.map")
local canonical = require("core.canonical")

local shared = {}

local lab = {}

local SURFACE_NAME = "linked-blueprints-lab"
-- Slots are far apart so an editing area can grow with its design (see lab_ground.lua: size_at).
local SLOT_SPACING = 4096
local SLOT_SIZE = 240
local MARGIN = 40

local function state_root()
  storage.lb.lab = storage.lb.lab or { slots = {}, open = {}, next_slot = 0 }
  return storage.lb.lab
end

-- The editing area is not a place to travel to: players do not see it in the remote view's surface list.
local function hide_from_surface_list(lab_surface)
  pcall(function()
    for _, force in pairs(game.forces) do
      force.set_surface_hidden(lab_surface, true)
    end
  end)
end

-- A force of its own for the editing area: everything is researched on it when the player asks for it, so
-- the crafting window and inventory offer every item. The player is moved to it for the length of an edit.
local EDITOR_FORCE = "lb-editor"

local function editor_force()
  return game.forces[EDITOR_FORCE] or game.create_force(EDITOR_FORCE)
end

-- Loaders put on a belt as many items per slot as the force's belt stacking allows, so the editor force gets the
-- most there is: a test setup of a chest and a loader fills a belt with stacks.
local function allow_belt_stacks(editor)
  pcall(function()
    editor.belt_stack_size_bonus = 3
  end)
end

-- The editor force has every technology, so any item can be tried in the editing area.
local function research_everything(editor)
  editor.research_all_technologies()
  allow_belt_stacks(editor)
end

-- Parts that only exist to try a design out: power, items and fluids from nowhere. They stay in the
-- editing area every time it is opened, and are never part of the design the world gets.
local LOADERS = { "loader", "fast-loader", "express-loader", "turbo-loader" }
local TEST_SET = {}
for _, name in ipairs({ "infinity-chest", "infinity-pipe", "electric-energy-interface", "heat-interface", "lb-supply" }) do
  TEST_SET[name] = true
end
for _, name in ipairs(LOADERS) do
  TEST_SET[name] = true
end

function lab.is_test_part(name)
  return TEST_SET[name] == true
end

-- The names of every test part that exists in this game (a loader of Space Age is not there without it), for
-- searching the editing area.
local function test_names()
  local names = {}
  for name in pairs(TEST_SET) do
    if prototypes.entity[name] then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  return names
end

-- The single parts offered in the bar (the input and output setups come as blueprints, see part_entities).
function lab.test_parts()
  return { "lb-supply", "infinity-chest", "infinity-pipe", "electric-energy-interface", "heat-interface" }
end

-- The fastest loader there is.
local function fastest_loader()
  local loader = "loader"
  for _, name in ipairs(LOADERS) do
    if prototypes.entity[name] then
      loader = name
    end
  end
  return loader
end

-- A blueprint for a test setup placed as one: an input (an infinity chest feeding a loader, which puts its items on
-- the belt next to it) or an output (a loader taking everything off the belt into an infinity chest that voids it).
-- Both face east; R turns them like any blueprint. A loader fills both lanes of a belt it faces; for one item per
-- lane, feed the belt from its two sides.
function lab.part_entities(kind)
  local loader = fastest_loader()
  if kind == "input" then
    -- One part: it faces the belt it feeds; the items for the left and the right lane are set in its window.
    return { { entity_number = 1, name = "lb-supply", position = { x = 0.5, y = 0.5 }, direction = defines.direction.east } }
  end
  return {
    { entity_number = 1, name = loader, position = { x = 1, y = 0.5 }, direction = defines.direction.east, type = "input" },
    { entity_number = 2, name = "infinity-chest", position = { x = 2.5, y = 0.5 }, tags = { lb_setup = "void" },
      infinity_settings = { remove_unfiltered_items = true, filters = {} } },
  }
end

-- What a test part is set to, as plain data.
local function read_test_part(entity, origin)
  local data = {}
  if entity.name == "infinity-chest" then
    data.filters = entity.infinity_container_filters
    data.remove_unfiltered = entity.remove_unfiltered_items
  elseif entity.name == "lb-supply" then
    data.supply = shared.supply.read(entity)
  elseif entity.name == "infinity-pipe" then
    data.filter = entity.get_infinity_pipe_filter()
  elseif entity.name == "electric-energy-interface" then
    data.buffer = entity.electric_buffer_size
    data.production = entity.power_production
    data.usage = entity.power_usage
  elseif entity.name == "heat-interface" then
    data.heat = entity.get_heat_setting()
  elseif entity.type == "loader" then
    -- Which way it moves items, and what it lets through.
    data.loader_type = entity.loader_type
    data.filters = {}
    for slot = 1, entity.filter_slot_count do
      data.filters[slot] = entity.get_filter(slot)
    end
  end
  return { name = entity.name, x = entity.position.x - origin.x, y = entity.position.y - origin.y,
    direction = entity.direction, data = data }
end

local function make_test_part(lab_surface, force, origin, part)
  -- A part of a mod or expansion that is not loaded now (a loader, say) is left out, not an error.
  local ok, entity = pcall(lab_surface.create_entity, { name = part.name, position = { x = origin.x + part.x, y = origin.y + part.y },
    direction = part.direction, force = force, raise_built = false,
    type = part.data and part.data.loader_type or nil })
  if not (ok and entity) then
    return
  end
  pcall(function()
    local data = part.data or {}
    if part.name == "infinity-chest" then
      entity.infinity_container_filters = data.filters or {}
      entity.remove_unfiltered_items = data.remove_unfiltered or false
    elseif part.name == "lb-supply" then
      shared.supply.register(entity)
      if data.supply then
        shared.supply.configure(entity, data.supply.left, data.supply.right)
      end
    elseif part.name == "infinity-pipe" and data.filter then
      entity.set_infinity_pipe_filter(data.filter)
    elseif part.name == "electric-energy-interface" then
      entity.electric_buffer_size = data.buffer or entity.electric_buffer_size
      entity.power_production = data.production or 0
      entity.power_usage = data.usage or 0
    elseif part.name == "heat-interface" and data.heat then
      entity.set_heat_setting(data.heat)
    elseif entity.type == "loader" then
      for slot, filter in pairs(data.filters or {}) do
        entity.set_filter(slot, filter)
      end
    end
  end)
end

shared.library = library
shared.world = world
shared.sync = sync
shared.model = model
shared.expand = expand
shared.map = map
shared.canonical = canonical
shared.lab = lab
shared.supply = require("runtime.supply")
shared.SURFACE_NAME = SURFACE_NAME
shared.SLOT_SPACING = SLOT_SPACING
shared.SLOT_SIZE = SLOT_SIZE
shared.MARGIN = MARGIN
shared.state_root = state_root
shared.hide_from_surface_list = hide_from_surface_list
shared.EDITOR_FORCE = EDITOR_FORCE
shared.editor_force = editor_force
shared.research_everything = research_everything
shared.TEST_SET = TEST_SET
shared.test_names = test_names
shared.read_test_part = read_test_part
shared.make_test_part = make_test_part

return shared
