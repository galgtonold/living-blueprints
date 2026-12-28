-- Definition storage.
--
-- The authoritative definition (own elements, version, child links) lives in mod
-- storage as plain tables. Each definition also has a blueprint item that mirrors
-- its expanded elements, child elements included: every entity carries the
-- definition id and its element id (child elements as "link/element") in its tags.
-- The mirror is what a player gets from /lb-give, and what the lab builds.
--
-- Why not keep everything in the blueprint: in Factorio 2.1 a blueprint item has
-- no item tags and cannot take a description while it is empty, and a parent that
-- only links children is empty as a blueprint. Storage avoids both limits.
local state = require("runtime.base.state")
local words = require("runtime.base.words")
local model = require("core.model")
local expand = require("core.expand")
local params = require("core.params")
local blueprint_book = require("runtime.library.blueprint_book")
local sharing = require("runtime.library.sharing")
local world = require("runtime.placements.world")
local save_token = require("runtime.library.save_token")
local folders = require("runtime.library.folders")
local versions = require("runtime.library.versions")

local library = {}

-- What a formula knows of recipes and items (see params.facts): read from the game's prototypes.
local function amount_of(entry)
  local amount = entry.amount or ((entry.amount_min or 0) + (entry.amount_max or 0)) / 2
  return amount * (entry.probability or 1)
end
params.facts = {
  recipe = function(name)
    local recipe = prototypes.recipe[name]
    if not recipe then
      return nil
    end
    local function list(entries)
      local result = {}
      for _, entry in ipairs(entries or {}) do
        result[#result + 1] = { type = entry.type, name = entry.name, amount = amount_of(entry) }
      end
      return result
    end
    return { ingredients = list(recipe.ingredients), products = list(recipe.products), time = recipe.energy }
  end,
  item = function(name)
    local item = prototypes.item[name]
    if not item then
      return nil
    end
    -- (as the game's tooltip counts it: how many of the item a rocket lifts, by its weight)
    local lift = prototypes.utility_constants and prototypes.utility_constants.rocket_lift_weight
    local capacity = (lift and item.weight and item.weight > 0) and math.floor(lift / item.weight + 1e-9) or 0
    return { stack_size = item.stack_size, rocket_capacity = capacity }
  end,
  -- (an item or fluid named where a recipe is wanted: the recipe of the same name, as the game's own parameters take the item's recipe)
  recipe_of = function(name)
    return prototypes.recipe[name] and name or nil
  end,
}

-- What the game knows: a parameter of a kind of prototype takes only values that exist (and, for a part swapped for
-- another, are of the same kind of part).
params.known = function(kind, name, param)
  if kind == "recipe" then
    local recipe = prototypes.recipe[name]
    if not recipe then
      return false
    end
    -- Only a recipe the machines bound to the parameter can make.
    if param.categories then
      -- (A recipe lists the kinds of machine it can be made in.)
      for _, category in ipairs(param.categories) do
        for _, made_in in ipairs(recipe.categories or {}) do
          if made_in == category then
            return true
          end
        end
      end
      return false
    end
    return true
  elseif kind == "item" then
    return prototypes.item[name] ~= nil
  elseif kind == "fluid" then
    return prototypes.fluid[name] ~= nil
  elseif kind == "signal" then
    -- (a signal: its kind and name, "virtual/signal-A")
    local signal_kind, signal_name = params.signal_parts(name)
    local by_kind = { item = "item", fluid = "fluid", virtual = "virtual_signal", recipe = "recipe", entity = "entity", quality = "quality",
      ["space-location"] = "space_location", ["asteroid-chunk"] = "asteroid_chunk" }
    local list = signal_kind and by_kind[signal_kind] and prototypes[by_kind[signal_kind]]
    return list ~= nil and list[signal_name] ~= nil
  elseif kind == "quality" then
    return prototypes.quality[name] ~= nil
  elseif kind == "entity" then
    local prototype = prototypes.entity[name]
    if not prototype or name:sub(1, 3) == "lb-" then
      return false
    end
    -- When the buildings are listed, only those.
    if param.options and #param.options > 0 then
      local listed = false
      for _, option in ipairs(param.options) do
        listed = listed or option == name
      end
      if not listed then
        return false
      end
    end
    -- Another building of the same kind and size as the one the parameter stands for.
    local reference = param.default and prototypes.entity[param.default]
    local wanted = param.entity_type or (reference and reference.type)
    if wanted and prototype.type ~= wanted then
      return false
    end
    if reference and (prototype.tile_width ~= reference.tile_width or prototype.tile_height ~= reference.tile_height) then
      return false
    end
    return true
  end
  return true
end

-- The buildings a building parameter may take, by name: those listed in it, or else every building of the same kind and size
-- as the one it stands for that can be built (not this mod's own test parts). `ignore_list` gives the second even when
-- some are listed.
function library.entity_candidates(param, ignore_list)
  if not ignore_list and param.options and #param.options > 0 then
    return param.options
  end
  local reference = param.default and prototypes.entity[param.default]
  local wanted = param.entity_type or (reference and reference.type)
  local names = {}
  if not wanted then
    return names
  end
  for name, prototype in pairs(prototypes.get_entity_filtered({ { filter = "type", type = wanted } })) do
    if name:sub(1, 3) ~= "lb-" and not prototype.hidden and #(prototype.items_to_place_this or {}) > 0
        and (not reference or (prototype.tile_width == reference.tile_width and prototype.tile_height == reference.tile_height)) then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  return names
end

local function definitions()
  storage.lb.definitions = storage.lb.definitions or {}
  return storage.lb.definitions
end

-- The blueprints players hold of a design are to be brought up to date (see library.update_blueprints): of this design only, unless all of them
-- already are to be (`blueprints_dirty` is true for all, or a set of design ids).
function library.mark_changed(definition_id)
  local dirty = storage.lb.blueprints_dirty
  if dirty == true then
    return
  end
  dirty = type(dirty) == "table" and dirty or {}
  dirty[definition_id] = true
  storage.lb.blueprints_dirty = dirty
end

-- Whether a design's icons follow what it makes: made so and not chosen since (a design saved before that was kept, with a name made so and
-- one icon, counts as following: the chemical science design of the playtest still showed the gear wheel it made first).
function library.icons_follow(stored)
  if stored.auto_icons ~= nil then
    return stored.auto_icons and true or false
  end
  return (stored.auto_name and #(stored.icons or {}) <= 1) and true or false
end

local function mirrors()
  storage.lb.mirrors = storage.lb.mirrors or {}
  return storage.lb.mirrors
end

local function edit_mirrors()
  storage.lb.edit_mirrors = storage.lb.edit_mirrors or {}
  return storage.lb.edit_mirrors
end

-- (A design drawn with values for its parameters is kept apart: it is made when it is wanted.)
local function value_mirrors()
  storage.lb.value_mirrors = storage.lb.value_mirrors or {}
  return storage.lb.value_mirrors
end

local function copy(value)
  if type(value) ~= "table" then
    return value
  end
  local result = {}
  for key, item in pairs(value) do
    result[key] = copy(item)
  end
  return result
end

-- Whether placing a design asks for its values at once: what its author chose, else only a design with more than one parameter does
-- (one parameter is a change the window of the placement offers when wanted, not a question to put to everyone).
function library.asks_values(definition_id)
  local stored = definitions()[definition_id]
  if not stored then
    return false
  end
  if stored.ask_params ~= nil then
    return stored.ask_params
  end
  return #(stored.params or {}) > 1
end

-- Whether a design has parameters (without copying it).
function library.has_params(definition_id)
  local stored = definitions()[definition_id]
  return stored ~= nil and stored.params ~= nil and #stored.params > 0
end

function library.exists(definition_id)
  return definitions()[definition_id] ~= nil
end

-- A name that no design has: the base itself, or with a number.
function library.unused_name(base)
  local taken = {}
  for _, definition in pairs(definitions()) do
    taken[definition.name] = true
  end
  local name, number = base, 1
  while taken[name] do
    number = number + 1
    name = base .. " " .. number
  end
  return name
end

-- A copy of a design under a new name; returns its id, or nil.
function library.duplicate(definition_id)
  local source = definitions()[definition_id]
  if not source then
    return nil
  end
  local id = library.next_id()
  local definition = model.new_definition(id, library.unused_name(words.name("copy", source.name)))
  for _, field in ipairs({ "elements", "children", "tiles", "tests", "trains", "wires", "description", "icons", "snap", "group", "params", "bindings", "param_counter" }) do
    definition[field] = copy(source[field])
  end
  library.write(definition)
  return id
end

-- The one-slot inventory that holds the blueprint of a design (kept up to date with it): a window can show it in a native inventory slot, whose
-- tooltip is the game's own blueprint tooltip with the picture. Not to be changed by the window.
function library.mirror_inventory(definition_id)
  local inventory = mirrors()[definition_id]
  return inventory and inventory.valid and inventory or nil
end

function library.stack(definition_id)
  local inventory = mirrors()[definition_id]
  if not inventory then
    return nil
  end
  return inventory[1]
end

-- Where a design with a grid starts in its blueprint: the top left corner of its parts (in whole tiles, as the orange box of the editing area) is the
-- blueprint's 0, 0, so the game's grid cell lies around the parts as the editing area shows it (the game draws the cell from the blueprint's 0, 0),
-- and the blueprint's position on the grid is 0, 0 when the cell starts at the design's corner. Even, when the design has rails (they lie on a grid of
-- two tiles).
-- (the types that lie on the grid of two tiles, as a set and as a list for find_entities_filtered: see also lab/outline.lua)
library.RAIL_TYPE_LIST = { "straight-rail", "curved-rail-a", "curved-rail-b", "half-diagonal-rail", "legacy-straight-rail", "legacy-curved-rail",
  "train-stop", "rail-signal", "rail-chain-signal", "elevated-straight-rail", "elevated-curved-rail-a", "elevated-curved-rail-b",
  "elevated-half-diagonal-rail", "rail-ramp", "rail-support" }
local RAIL_TYPES = {}
for _, name in ipairs(library.RAIL_TYPE_LIST) do
  RAIL_TYPES[name] = true
end

local function grid_corner(elements)
  local left, top, rails = math.huge, math.huge, false
  for _, element_state in pairs(elements) do
    local half_x, half_y = world.half_extents(element_state)
    left = math.min(left, math.floor(element_state.position.x - half_x + 1e-6))
    top = math.min(top, math.floor(element_state.position.y - half_y + 1e-6))
    local prototype = prototypes.entity[element_state.name]
    rails = rails or (prototype ~= nil and RAIL_TYPES[prototype.type] == true)
  end
  if left == math.huge then
    return { x = 0, y = 0 }
  end
  if rails then
    left, top = left - left % 2, top - top % 2
  end
  return { x = left, y = top }
end
library.grid_corner = grid_corner

-- Rebuilds one mirror from the expanded elements. Skips definitions whose
-- expansion fails (for example a link to a missing definition).
local function refresh_mirror(definition_id, editing, overrides, flipped)
  local stored = definitions()[definition_id]
  if not stored then
    return
  end
  -- The mirror a player gets holds the design as its defaults make it; the one the editing area is built from holds
  -- everything the design has, whatever its conditions say. One with values (`overrides`) can also be of the design flipped left to right, as a
  -- design inside that is flipped is drawn in the editing area (see lab.draw_child_plan).
  local ok, elements
  if flipped then
    ok, elements = pcall(expand.instance_elements, definitions(), definition_id,
      { position = { x = 0, y = 0 }, rotation = 0, mirror = true, params = overrides })
  else
    ok, elements = pcall(expand.local_elements, definitions(), definition_id, overrides, editing)
  end
  if not ok then
    return
  end

  local holder = overrides and value_mirrors() or (editing and edit_mirrors() or mirrors())
  local inventory = holder[definition_id]
  if not inventory then
    inventory = game.create_inventory(1)
    inventory[1].set_stack({ name = "blueprint", count = 1 })
    holder[definition_id] = inventory
  end
  local stack = inventory[1]
  -- (a window shows this stack in a slot: if it was ever taken out, a blank blueprint is put back)
  if not stack.valid_for_read or stack.name ~= "blueprint" then
    stack.set_stack({ name = "blueprint", count = 1 })
  end
  stack.clear_blueprint()
  -- (what the design makes, for the name and icons of a design that has none of its own: only for the mirror players get)
  local outputs = nil
  if holder == mirrors() and library.outputs_hook and (library.default_name(stored) or #(stored.icons or {}) == 0 or library.icons_follow(stored)) then
    local ok, list = pcall(library.outputs_hook, definition_id, overrides == nil and not editing and elements or nil)
    outputs = ok and list or nil
  end
  if outputs and library.default_name(stored) then
    local name = library.name_from(outputs, definition_id)
    if name and name ~= stored.name then
      stored.name, stored.auto_name = name, true
    end
  end
  -- (icons made from what it makes follow it as the name does: a chemical science design kept the gear wheel it was shown with when it made
  -- only gears, see lab/commit.lua)
  if outputs and library.icons_follow(stored) then
    for _, output in ipairs(outputs) do
      if output.type == "fluid" and prototypes.fluid[output.name] or prototypes.item[output.name] then
        stored.icons = { { type = output.type, name = output.name } }
        break
      end
    end
  end
  stack.label = stored.name

  local ids = {}
  for element_id in pairs(elements) do
    ids[#ids + 1] = element_id
  end
  table.sort(ids)
  if #ids == 0 and #(stored.tiles or {}) == 0 then
    return
  end

  -- (a design with a grid starts at its corner in the blueprint players get, see grid_corner; the one the editing area is built from is as it is)
  local snapped = stored.snap and stored.snap.x and stored.snap.y and stored.snap.x > 0 and stored.snap.y > 0
  local corner = (snapped and not editing) and grid_corner(elements) or { x = 0, y = 0 }
  -- (a design with the stand-in for a platform's hub is measured from the hub in the blueprint players get: the game puts a platform's hub at
  -- 0, 0 of its blueprint, and the parts stood off from it by where the hub stood in the design)
  local hub_part = nil
  if not editing and prototypes.entity["space-platform-hub"] then
    for _, part in ipairs(stored.tests or {}) do
      if part.name == "lb-platform-hub" and type(part.x) == "number" and type(part.y) == "number" then
        hub_part = part
      end
    end
  end
  if hub_part then
    corner = { x = hub_part.x, y = hub_part.y }
  end
  local entities, number_of = {}, {}
  for index, element_id in ipairs(ids) do
    number_of[element_id] = index
    entities[index] = state.to_blueprint_entity(elements[element_id], index, {
      lb_def = definition_id,
      lb_el = element_id,
      lb_save = library.save_token(),
      lb_uuid = stored.uuid,
      -- How many parts the whole design had, so a copy of one part is told from an older copy of the whole.
      lb_total = #ids + #(stored.trains or {}),
    }, world.element_tags(definition_id, element_id))
    entities[index].position = { x = entities[index].position.x - corner.x, y = entities[index].position.y - corner.y }
  end
  -- The design's trains come along in its blueprint (the placement itself never builds or compares them). Flipped, each is flipped with the
  -- rails: x to -x, and its orientation (0 north, a quarter east, turning clockwise) to the other side.
  for _, train in ipairs(stored.trains or {}) do
    local train_entity = {}
    for key, value in pairs(train) do
      train_entity[key] = value
    end
    train_entity.tags = { lb_def = definition_id, lb_el = "train" .. train.entity_number, lb_total = #ids + #(stored.trains or {}),
      lb_save = library.save_token() }
    train_entity.entity_number = #ids + train.entity_number
    if train.stock_connections then
      train_entity.stock_connections = {}
      for key, number in pairs(train.stock_connections) do
        train_entity.stock_connections[key] = #ids + number
      end
    end
    if train_entity.position then
      local x = flipped and -train_entity.position.x or train_entity.position.x
      train_entity.position = { x = x - corner.x, y = train_entity.position.y - corner.y }
    end
    if flipped and type(train_entity.orientation) == "number" then
      train_entity.orientation = (1 - train_entity.orientation) % 1
    end
    entities[#entities + 1] = train_entity
  end
  -- The stand-in for a space platform's hub is the platform's hub in the blueprint players get (a test part, it is no part of the design): the
  -- design lines up with the hub where it is placed on a platform, and shows it.
  if hub_part then
    entities[#entities + 1] = { entity_number = #entities + 1, name = "space-platform-hub", position = { x = 0, y = 0 } }
  end
  -- The circuit wires, on both of the parts they join, as a blueprint keeps them.
  local ok_wires, wires = pcall(expand.local_wires, definitions(), definition_id, overrides, editing)
  if ok_wires then
    wires = world.with_child_pole_wires(elements, wires)
  end
  for _, wire in ipairs(ok_wires and wires or {}) do
    local one, two = number_of[wire.a], number_of[wire.b]
    if one and two then
      entities[one].wires = entities[one].wires or {}
      entities[two].wires = entities[two].wires or {}
      table.insert(entities[one].wires, { one, wire.ca, two, wire.cb })
      table.insert(entities[two].wires, { two, wire.cb, one, wire.ca })
    end
  end
  -- A part from a mod that is no longer installed cannot be written into a blueprint; that
  -- must not stop saving, renaming or deleting other designs.
  local ok = pcall(function()
    if #entities > 0 then
      stack.set_blueprint_entities(entities)
    end
    if #(stored.tiles or {}) > 0 then
      local tiles = {}
      for _, tile in ipairs(stored.tiles) do
        -- (a tile is named by its top left corner: flipped, the tile from x to x + 1 lies from -x - 1 to -x)
        local x = flipped and (-tile.x - 1) or tile.x
        tiles[#tiles + 1] = { name = tile.name, position = { x = x - corner.x, y = tile.y - corner.y } }
      end
      stack.set_blueprint_tiles(tiles)
    end
  end)
  if not ok then
    stack.clear_blueprint()
    return
  end
  -- The description and icons can only be set once the blueprint has parts.
  pcall(function()
    stack.blueprint_description = stored.description or ""
    local icons = {}
    for index, icon in ipairs(stored.icons or {}) do
      icons[#icons + 1] = { index = index, signal = { type = icon.type, name = icon.name } }
    end
    -- A design with no icons chosen gets the ones the game gives a new blueprint (its most common parts), as a blueprint of the game's own has; they
    -- are kept apart from the design's own (which stay none), so they follow the design as it changes.
    if #icons == 0 and holder == mirrors() then
      local auto = {}
      -- (what it makes, the most first: what a design is for, where the buildings it is made of are much the same in every design; the game's own
      -- choice, its most common parts, for a design that makes nothing)
      for _, output in ipairs(outputs or {}) do
        if #auto < 2 and (output.type == "fluid" and prototypes.fluid[output.name] or prototypes.item[output.name]) then
          auto[#auto + 1] = { type = output.type, name = output.name }
          icons[#icons + 1] = { index = #icons + 1, signal = { type = output.type, name = output.name } }
        end
      end
      if #auto == 0 then
        for _, icon in ipairs(stack.default_icons or {}) do
          icons[#icons + 1] = icon
          auto[#auto + 1] = { type = icon.signal.type or "item", name = icon.signal.name }
        end
      end
      storage.lb.auto_icons = storage.lb.auto_icons or {}
      storage.lb.auto_icons[definition_id] = #auto > 0 and auto or nil
    end
    stack.preview_icons = icons
  end)
  -- (apart from the icons: a design without any must still carry its grid)
  pcall(function()
    local snap = stored.snap
    if snap and snap.x and snap.y and snap.x > 0 and snap.y > 0 then
      stack.blueprint_snap_to_grid = { x = snap.x, y = snap.y }
      stack.blueprint_absolute_snapping = snap.absolute and true or false
      -- (the design's origin lies rx, ry into a cell; the blueprint's 0, 0 is the corner, that much further on)
      if snap.absolute then
        stack.blueprint_position_relative_to_grid = { x = ((snap.rx or 0) + corner.x) % snap.x, y = ((snap.ry or 0) + corner.y) % snap.y }
      end
    else
      stack.blueprint_snap_to_grid = nil
    end
  end)
end

-- Whether the mirror of a design holds the other one (it links it, directly or through others), or may hold it by a choice made by a value.
local function mirror_holds(definition_id, target, seen)
  if definition_id == target then
    return true
  end
  if seen[definition_id] then
    return false
  end
  seen[definition_id] = true
  local stored = definitions()[definition_id]
  if not stored then
    return false
  end
  for _, link in pairs(stored.children or {}) do
    if link.design_param or mirror_holds(link.definition, target, seen) then
      return true
    end
  end
  for _, param in ipairs(stored.params or {}) do
    if param.type == "design" then
      return true
    end
  end
  return false
end

-- Only the mirrors a change can reach are made again (all of them, for every save, was a cost that grew with the whole library).
local function refresh_mirrors_holding(definition_id)
  for other in pairs(definitions()) do
    if mirror_holds(other, definition_id, {}) then
      refresh_mirror(other)
      library.mark_changed(other)
    end
  end
end

-- Whether what a design is made of depends on the values of its parameters beyond what a bound value says: a part or a
-- design that is only there under a condition, or a loop whose count is a parameter.
local function has_conditions(definition, seen)
  seen = seen or {}
  if seen[definition.id] then
    return false
  end
  seen[definition.id] = true
  for _, binding in pairs(definition.bindings or {}) do
    if binding.when and #binding.when > 0 then
      return true
    end
  end
  for _, link in pairs(definition.children or {}) do
    if (link.when and #link.when > 0) or link.design_param or (link.loop and link.loop.count_param) then
      return true
    end
    -- A design inside may hold parts that depend on its own parameters.
    local child = definitions()[link.definition]
    if child and ((child.params and #child.params > 0) or has_conditions(child, seen)) then
      return true
    end
  end
  return false
end

-- The blueprint the editing area is built from: the design with everything in it. For a design with no conditions it is
-- the mirror itself.
function library.editing_stack(definition_id)
  local stored = definitions()[definition_id]
  -- (Values bound to parameters would otherwise be shown as the defaults make them, derived values included.)
  -- (a design with the stand-in for a platform's hub too: the blueprint players get is measured from the hub and holds the real one, see
  -- refresh_mirror; built in the editing area, its parts stood off by where the hub is)
  local hub = false
  for _, part in ipairs(stored and stored.tests or {}) do
    hub = hub or part.name == "lb-platform-hub"
  end
  if stored and (hub or has_conditions(stored) or (stored.params and #stored.params > 0) or next(stored.bindings or {}) ~= nil) then
    refresh_mirror(definition_id, true)
    local inventory = edit_mirrors()[definition_id]
    return inventory and inventory[1]
  end
  return library.stack(definition_id)
end

-- Puts the blueprint of a design back in its mirror (after a window's slot let the game move it out).
function library.restore_mirror(definition_id)
  refresh_mirror(definition_id, false)
end

-- The blueprint of a design as it is with these values for its parameters ({ [parameter id] = value }), made now.
function library.stack_with_values(definition_id, overrides, flipped)
  refresh_mirror(definition_id, false, overrides or {}, flipped)
  local inventory = value_mirrors()[definition_id]
  return inventory and inventory[1]
end

-- Stores a definition and refreshes every mirror, since any of them may include it.
-- ---------------------------------------------------------------------------------------------------------------------
-- Repeated designs follow the design that is repeated

local DIRECTION_VECTORS = {
  east = { x = 1, y = 0 }, south = { x = 0, y = 1 }, west = { x = -1, y = 0 }, north = { x = 0, y = -1 },
}

-- How far a design reaches: left, top, right, bottom of its parts (child designs included), or nil.
local function extent_of(all, definition_id)
  local ok, contents = pcall(expand.local_elements, all, definition_id, nil, true)
  if not ok then
    return nil
  end
  local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
  for _, element_state in pairs(contents) do
    local half_x, half_y = world.half_extents(element_state)
    left, top = math.min(left, element_state.position.x - half_x), math.min(top, element_state.position.y - half_y)
    right, bottom = math.max(right, element_state.position.x + half_x), math.max(bottom, element_state.position.y + half_y)
  end
  if left == math.huge then
    return nil
  end
  return left, top, right, bottom
end

-- A design that is repeated (a loop, or a grid of rows) in other designs is laid out again when it changes: the copies lie one extent of it apart
-- (and the spacing they were given), as when the repeat was made, so what is new replaces what was laid out before. Only the places of the copies
-- change; the first copy stays, and so does everything else the design says about them.
local function relayout_loops(changed_id)
  local all = definitions()
  local parents = {}
  for parent_id, parent in pairs(all) do
    for _, link in pairs(parent.children or {}) do
      if link.definition == changed_id and link.loop and parent_id ~= changed_id then
        parents[#parents + 1] = parent_id
        break
      end
    end
  end
  if #parents == 0 then
    return
  end
  local left, top, right, bottom = extent_of(all, changed_id)
  if not left then
    return
  end
  for _, parent_id in ipairs(parents) do
    local parent = library.read(parent_id)
    local groups = {}
    for link_id, link in pairs(parent.children) do
      if link.definition == changed_id and link.loop then
        local key = link.loop.grid and ("g" .. tostring(link.loop.grid.id)) or tostring(link.loop.id)
        groups[key] = groups[key] or {}
        table.insert(groups[key], link)
      end
    end
    local touched = false
    for _, members in pairs(groups) do
      table.sort(members, function(a, b)
        local ra, rb = a.loop.grid and a.loop.grid.row or 0, b.loop.grid and b.loop.grid.row or 0
        if ra ~= rb then
          return ra < rb
        end
        return a.loop.index < b.loop.index
      end)
      local first = members[1]
      local rotation = first.rotation or 0
      local turn = { rotation = rotation, mirror = first.mirror or nil }
      local corners = { expand.transform_position({ x = left, y = top }, turn), expand.transform_position({ x = right, y = bottom }, turn) }
      local min_x, max_x = math.min(corners[1].x, corners[2].x), math.max(corners[1].x, corners[2].x)
      local min_y, max_y = math.min(corners[1].y, corners[2].y), math.max(corners[1].y, corners[2].y)
      local direction = DIRECTION_VECTORS[first.loop.direction]
      if direction then
        local pitch = math.max(1, math.ceil(direction.x ~= 0 and (max_x - min_x) or (max_y - min_y)) + (first.loop.gap or 0))
        local step = { x = direction.x * pitch, y = direction.y * pitch }
        local row_step
        local grid = first.loop.grid
        local row_vector = grid and DIRECTION_VECTORS[grid.direction]
        if row_vector then
          local row_pitch = math.max(1, math.ceil(row_vector.x ~= 0 and (max_x - min_x) or (max_y - min_y)) + (grid.gap or 0))
          row_step = { x = row_vector.x * row_pitch, y = row_vector.y * row_pitch }
        end
        local first_row = grid and grid.row or 0
        for _, member in ipairs(members) do
          local row = (member.loop.grid and member.loop.grid.row or 0) - first_row
          local copy = member.loop.index - first.loop.index
          local x = first.position.x + copy * step.x + (row_step and row * row_step.x or 0)
          local y = first.position.y + copy * step.y + (row_step and row * row_step.y or 0)
          if math.abs(x - member.position.x) > 1e-6 or math.abs(y - member.position.y) > 1e-6 then
            member.position = { x = x, y = y }
            touched = true
          end
          if not member.loop.step or member.loop.step.x ~= step.x or member.loop.step.y ~= step.y then
            member.loop.step = { x = step.x, y = step.y }
            touched = true
          end
          if member.loop.grid and row_step then
            member.loop.grid.step = { x = row_step.x, y = row_step.y }
          end
        end
      end
    end
    if touched then
      parent.version = parent.version + 1
      library.write(parent)
    end
  end
end

-- `keep`: what was stored is kept as a version of the design, if what it is changed (a save, an import that replaced it, a version brought back:
-- see runtime/library/versions.lua); true, or the index of the player who did it.
function library.write(definition, keep)
  -- (every design has its uuid from its first write on: its blueprints carry it, see library.foreign)
  -- (a copy read before the design had its uuid - a save in steps, an undo, the undoing of a nesting - keeps the one stored since: given a second
  -- one, the design's own blueprints counted as another save's)
  local previous = definitions()[definition.id]
  if not definition.uuid then
    definition.uuid = previous and previous.uuid or save_token.new_uuid()
  end
  local stored = copy(definition)
  definitions()[definition.id] = stored
  if keep and previous then
    versions.record(previous, stored, type(keep) == "number" and keep or nil, definitions())
  elseif previous then
    -- (not a version, but its versions are put together from the parts it has: see versions.carry)
    versions.carry(previous, stored)
  end
  storage.lb.library_epoch = (storage.lb.library_epoch or 0) + 1
  -- (and when this design was written last: see library.reach_stamp)
  storage.lb.write_epochs = storage.lb.write_epochs or {}
  storage.lb.write_epochs[definition.id] = storage.lb.library_epoch
  refresh_mirrors_holding(definition.id)
  -- Blueprints players already hold are brought up to date soon after (see library.update_blueprints).
  library.mark_changed(definition.id)
  relayout_loops(definition.id)
end

-- A number that changes whenever a stored design does (to know that what was worked out from the designs still holds).
function library.epoch()
  return storage.lb.library_epoch or 0
end

-- A text that changes whenever the design, or a design it reaches (inside it, or named by a parameter, by its own or by the given values), is
-- written: what is worked out from a design for a placement (its parts, its box) holds while this stays the same. Unlike the library's epoch it does
-- not change with a design the placement has nothing to do with: saving one design made every placement of the base be worked out again.
-- (worked out once a tick for a design placed without values: the map and the change check ask it for every placement of a base, 715 on a
-- megabase, every half second. It only reads storage, so keeping it within a tick is the same answer on every machine.)
local stamp_memo = { tick = -1, by = {} }
function library.reach_stamp(definition_id, values)
  if values == nil or next(values) == nil then
    if stamp_memo.tick ~= game.tick or stamp_memo.epoch ~= storage.lb.library_epoch then
      stamp_memo = { tick = game.tick, epoch = storage.lb.library_epoch, by = {} }
    end
    local known = stamp_memo.by[definition_id]
    if known == nil then
      known = library.reach_stamp_of(definition_id, nil)
      stamp_memo.by[definition_id] = known
    end
    return known
  end
  return library.reach_stamp_of(definition_id, values)
end

function library.reach_stamp_of(definition_id, values)
  local all = definitions()
  local stamps = storage.lb.write_epochs or {}
  local seen, parts = {}, {}
  local function visit(id)
    if (type(id) ~= "string" and type(id) ~= "number") or seen[id] then
      return
    end
    seen[id] = true
    local definition = all[id]
    if not definition then
      -- (only a design that exists counts: a value that names no design is no part of it)
      return
    end
    parts[#parts + 1] = tostring(id) .. "=" .. tostring(stamps[id] or 0)
    for _, link in pairs(definition.children or {}) do
      visit(link.definition)
    end
    for _, param in ipairs(definition.params or {}) do
      if param.type == "design" then
        visit(param.default)
        for _, option in ipairs(param.options or {}) do
          visit(option)
        end
        for _, rule in ipairs(param.rules or {}) do
          visit(rule.value)
        end
      end
    end
  end
  visit(definition_id)
  for _, value in pairs(values or {}) do
    visit(value)
  end
  table.sort(parts)
  -- (the epoch at which the library was last cleared too: ids are given out again then)
  return tostring(storage.lb.library_reset or 0) .. ":" .. table.concat(parts, ",")
end

-- The stored definition itself, not a copy: for looking at (read() copies every element, which takes tens of milliseconds for a design of
-- thousands of parts). It must not be changed or kept.
function library.peek(definition_id)
  return definitions()[definition_id]
end

-- All the stored definitions as they are, not copies (see peek): for looking at, not for changing.
function library.peek_all()
  return definitions()
end

-- Returns a copy of the stored definition, or nil.
function library.read(definition_id)
  local stored = definitions()[definition_id]
  if not stored then
    return nil
  end
  return copy(stored)
end

-- Every design as a copy. Each is copied when it is first looked up (see read_lazily): most callers look at one design and the ones inside it, and
-- copying the whole of a large library held the tick up for a tenth of a second at every link, placement and change of a value. Going through
-- them all (pairs) copies every one, as before. (Not to be kept in storage: it has a metatable.)
function library.read_all()
  return library.read_lazily()
end

-- All the designs as copies, as read_all gives them, but each copied only when it is first looked up: work on one placement looks at its own design
-- and the ones inside it, not at the whole library (copying all of a large one took a tenth of a second). Going through them all (pairs) copies
-- every one, as read_all did. It behaves as a plain table otherwise: a design taken out of it (set to nil) stays out, one put in is there.
function library.read_lazily()
  local copies, gone = {}, {}
  local everything = false
  -- (the table handed out stays empty, so that every look-up and every change goes through here)
  return setmetatable({}, {
    __index = function(_, definition_id)
      if gone[definition_id] then
        return nil
      end
      local definition = copies[definition_id]
      if definition == nil then
        definition = library.read(definition_id)
        copies[definition_id] = definition
      end
      return definition
    end,
    __newindex = function(_, definition_id, value)
      gone[definition_id] = value == nil or nil
      copies[definition_id] = value
    end,
    __pairs = function()
      if not everything then
        everything = true
        for definition_id in pairs(definitions()) do
          if copies[definition_id] == nil and not gone[definition_id] then
            copies[definition_id] = library.read(definition_id)
          end
        end
      end
      return next, copies, nil
    end,
  })
end

-- Brings one blueprint (an item or a library record) of a whole design up to date with the design.
-- Only a blueprint made up entirely of one design's own parts, and with all of them, is replaced: a copy
-- of a few parts, or a blueprint mixed with other buildings, is left as the player made it.
-- (the designs whose blueprints are brought up to date this time, or nil for all of them: see library.update_blueprints)
local updating_only = nil
local function update_blueprint(holder)
  -- (first the tag of its first part alone: a player's library can hold thousands of blueprints, and reading all the parts of each, at every save of
  -- a design, was a cost that grew with it; one that is no design's is left at once)
  local tagged, design_tag = pcall(holder.get_blueprint_entity_tag, 1, "lb_def")
  if tagged and design_tag == nil then
    return
  end
  -- (and one of a design that did not change: every blueprint of every design in every player's library was written again at each save, and in a
  -- game of two a player's library is that player's own, sent to their game: the other player's game stood still a moment at each save)
  if tagged and updating_only and not updating_only[design_tag] then
    return
  end
  local entities = holder.get_blueprint_entities()
  if not entities or #entities == 0 then
    return
  end
  local first = entities[1].tags
  local design = first and first.lb_def
  local total = first and first.lb_total
  if not design or total ~= #entities or library.foreign(first) then
    return
  end
  for _, entity in ipairs(entities) do
    if not (entity.tags and entity.tags.lb_def == design) then
      return
    end
  end
  local mirror = library.stack(design)
  if not (mirror and mirror.valid_for_read and mirror.is_blueprint_setup()) then
    return
  end
  -- (a blueprint that was exported, or given in the book of every design, carries the design's data for importing it elsewhere: links, parameters,
  -- its uuid. Overwritten with the plain parts it lost them, and an import in another save made flat blueprints, new ones each time.)
  local exported = false
  for _, entity in ipairs(entities) do
    if entity.tags and entity.tags.lb_meta then
      exported = true
      break
    end
  end
  -- (all of it from one blueprint: an export is made from the design's editing blueprint, which lies otherwise than the plain one - no shift to
  -- the grid's corner, no hub of a platform -, so its tiles and its snapping come from there too, or the floor lay beside the buildings)
  local new_entities = nil
  if exported and library.export_entities_hook then
    local ok, list, source = pcall(library.export_entities_hook, design)
    if ok and list and source and source.valid_for_read then
      new_entities, mirror = list, source
    end
  end
  holder.set_blueprint_entities(new_entities or mirror.get_blueprint_entities())
  pcall(function() holder.set_blueprint_tiles(mirror.get_blueprint_tiles() or {}) end)
  holder.label = mirror.label
  pcall(function()
    holder.blueprint_description = mirror.blueprint_description
    holder.preview_icons = mirror.preview_icons
    holder.blueprint_snap_to_grid = mirror.blueprint_snap_to_grid
    holder.blueprint_absolute_snapping = mirror.blueprint_absolute_snapping
    if mirror.blueprint_absolute_snapping then
      holder.blueprint_position_relative_to_grid = mirror.blueprint_position_relative_to_grid
    end
  end)
end

local function update_item(stack)
  if not (stack and stack.valid_for_read) then
    return
  end
  if stack.is_blueprint_book then
    local inventory = stack.get_inventory(defines.inventory.item_main)
    for index = 1, inventory and #inventory or 0 do
      update_item(inventory[index])
    end
  elseif stack.is_blueprint and stack.is_blueprint_setup() then
    update_blueprint(stack)
  end
end

local function update_record(record)
  if not (record and record.valid) then
    return
  end
  -- (a record that cannot be written, such as one of the game's read-only libraries, is not read either)
  local readable, writable = pcall(function()
    return record.valid_for_write
  end)
  if readable and writable == false then
    return
  end
  if record.type == "blueprint-book" then
    for _, inner in ipairs(record.contents or {}) do
      update_record(inner)
    end
  elseif record.type == "blueprint" and record.is_blueprint_setup() then
    update_blueprint(record)
  end
end

-- After a design changed, the blueprints players hold of it change with it: those in their inventories and
-- cursors, in blueprint books, and in the blueprint library. Runs on a timer, not at each write.
function library.update_blueprints()
  local dirty = storage.lb.blueprints_dirty
  if not dirty then
    return
  end
  storage.lb.blueprints_dirty = nil
  -- (true: all of them, as after a mod update; a set of design ids: those that were saved, see library.mark_changed)
  updating_only = type(dirty) == "table" and dirty or nil
  for _, player in pairs(game.players) do
    if player.valid then
      local inventory = player.get_main_inventory()
      for index = 1, inventory and #inventory or 0 do
        pcall(update_item, inventory[index])
      end
      pcall(update_item, player.cursor_stack)
      for _, record in ipairs(player.blueprints) do
        pcall(update_record, record)
      end
    end
  end
  for _, record in ipairs(game.blueprints) do
    pcall(update_record, record)
  end
  updating_only = nil
  -- Designs made since a book of every design was put in the library go in its empty blueprints.
  local function stack_of(id)
    return library.stack(id)
  end
  -- (a player's library gets what that player sees; the library everyone shares, only what is shared)
  for _, player in pairs(game.players) do
    if player.valid then
      pcall(blueprint_book.sync, player.blueprints, sharing.visible_definitions(player), stack_of, library.export_entities_hook)
    end
  end
  pcall(blueprint_book.sync, game.blueprints, sharing.shared_definitions(), stack_of, library.export_entities_hook)
end

-- A player changed a blueprint with Factorio's own dialog (name, description, icons, grid): when it is the
-- whole blueprint of one design, the design takes the new settings, so both stay the same.
-- The design a held blueprint is the whole of (each of its parts tagged with it, all of them there), with its entities; nil for any other.
local function whole_design(stack)
  if not (stack and stack.valid_for_read and stack.is_blueprint and stack.is_blueprint_setup()) then
    return nil
  end
  local entities = stack.get_blueprint_entities()
  local first = entities and entities[1] and entities[1].tags
  local design = first and first.lb_def
  if not design or first.lb_total ~= #entities or not definitions()[design] or library.foreign(first) then
    return nil
  end
  for _, entity in ipairs(entities) do
    if not (entity.tags and entity.tags.lb_def == design) then
      return nil
    end
  end
  return design, entities
end

-- The grid a blueprint of a design snaps to, as the design keeps it (false for none): in absolute snapping, where the design's origin lies in a
-- cell of the world's grid.
local function snap_of(stack, design, entities)
  local grid = stack.blueprint_snap_to_grid
  local snap = grid and { x = grid.x, y = grid.y, absolute = stack.blueprint_absolute_snapping or false } or nil
  if snap and snap.absolute then
    local rel = stack.blueprint_position_relative_to_grid
    snap.rx, snap.ry = rel and rel.x or 0, rel and rel.y or 0
    -- (the blueprint starts at the design's corner, see grid_corner: its position on the grid is turned back into the design's origin's)
    local ok, elements = pcall(expand.local_elements, definitions(), design)
    local entity = entities[1]
    local element = ok and elements and elements[entity.tags.lb_el]
    if element then
      local corner_x, corner_y = element.position.x - entity.position.x, element.position.y - entity.position.y
      snap.rx, snap.ry = (snap.rx - corner_x) % snap.x, (snap.ry - corner_y) % snap.y
    end
  end
  return snap or false
end

function library.take_native_settings(player)
  local stack = player.cursor_stack
  local design, entities = whole_design(stack)
  if not design then
    return false
  end
  local meta = {}
  local label = stack.label
  if label and label ~= "" then
    local taken = false
    for id, other in pairs(definitions()) do
      if id ~= design and other.name == label then
        taken = true
      end
    end
    if not taken then
      meta.name = label
    end
  end
  meta.description = stack.blueprint_description or ""
  local icons = {}
  for _, icon in ipairs(stack.preview_icons or {}) do
    icons[#icons + 1] = { type = icon.signal.type or "item", name = icon.signal.name }
  end
  -- (the game's own icons, given while none were chosen, are not taken as chosen: they keep following the design)
  local auto = storage.lb.auto_icons and storage.lb.auto_icons[design]
  if auto and #auto == #icons then
    local same = true
    for index, icon in ipairs(icons) do
      same = same and icon.type == auto[index].type and icon.name == auto[index].name
    end
    if same then
      icons = {}
    end
  end
  meta.icons = icons
  meta.snap = snap_of(stack, design, entities)
  library.set_meta(design, meta)
  return true
end

-- A player moved the grid of the blueprint they hold (the game's "move blueprint absolute grid", Shift and a direction): the design keeps the
-- new position, as a blueprint of the game's own library does. Whether it changed.
function library.take_grid_position(player)
  local stack = player.cursor_stack
  local design, entities = whole_design(stack)
  if not design or not stack.blueprint_absolute_snapping then
    return false
  end
  local snap = snap_of(stack, design, entities)
  local before = definitions()[design].snap
  if not snap or (before and before.x == snap.x and before.y == snap.y and before.absolute == snap.absolute
      and (before.rx or 0) == snap.rx and (before.ry or 0) == snap.ry) then
    return false
  end
  library.set_meta(design, { snap = snap })
  return true
end

-- Whether a design has the name it was given without one being asked for ("Design 3", "Blueprint", "Imported design 2"), or one made from
-- what it makes: such a name follows what the design makes. A name a player gave it is kept.
-- (and the names given before the mod called its blueprints blueprints: "Design 3", "Imported design")
local DEFAULT_NAMES = { "^Design %d+$", "^Blueprint$", "^Blueprint %d+$", "^Imported blueprint$", "^Imported blueprint %d+$", "^Imported design$",
  "^Imported design %d+$" }
function library.default_name(definition)
  if definition.auto_name then
    return true
  end
  for _, pattern in ipairs(DEFAULT_NAMES) do
    if (definition.name or ""):match(pattern) then
      return true
    end
  end
  return false
end

-- The words for an item or fluid: as the game says them in the language of the first player who saw them (see library.translated), else made
-- from its internal name ("steel-plate" -> "Steel plate").
local function words_for(output)
  local known = storage.lb.translations and storage.lb.translations[output.type .. "/" .. output.name]
  if known then
    return known
  end
  local text = output.name:gsub("[-_]", " ")
  return text:sub(1, 1):upper() .. text:sub(2)
end

-- Asks the players' game for the words of the items a design makes (the answer comes as on_string_translated).
local function ask_words(outputs)
  local player = game and game.connected_players[1]
  if not player then
    return
  end
  storage.lb.translations = storage.lb.translations or {}
  storage.lb.translating = storage.lb.translating or {}
  -- (asked once: not again while the answer is on its way - every answer names the designs again, which asked for every item still unanswered -,
  -- and not again after the game had no words for it: storage.lb.untranslatable)
  storage.lb.asked_words = storage.lb.asked_words or {}
  local untranslatable = storage.lb.untranslatable or {}
  for _, output in ipairs(outputs) do
    local key = output.type .. "/" .. output.name
    local prototype = output.type == "fluid" and prototypes.fluid[output.name] or prototypes.item[output.name]
    if prototype and not storage.lb.translations[key] and not storage.lb.asked_words[key] and not untranslatable[key] then
      local id = player.request_translation(prototype.localised_name)
      if id then
        storage.lb.translating[id] = key
        storage.lb.asked_words[key] = true
      end
    end
  end
end

-- An answer to ask_words: the words are kept, and the designs named after that item take them. Whether anything was renamed.
function library.translated(event)
  local key = storage.lb.translating and storage.lb.translating[event.id]
  if not key then
    return false
  end
  storage.lb.translating[event.id] = nil
  if storage.lb.asked_words then
    storage.lb.asked_words[key] = nil
  end
  if not event.translated or (event.result or "") == "" then
    storage.lb.untranslatable = storage.lb.untranslatable or {}
    storage.lb.untranslatable[key] = true
    return false
  end
  -- (an answer asked for before the mods changed comes after the words kept were let go, see flow/production.lua: they are kept again from it)
  storage.lb.translations = storage.lb.translations or {}
  storage.lb.translations[key] = event.result
  local renamed = false
  for definition_id, stored in pairs(definitions()) do
    if stored.auto_name and library.outputs_hook then
      local ok, outputs = pcall(library.outputs_hook, definition_id)
      if not ok then
        log("living-blueprints: what blueprint " .. tostring(definition_id) .. " makes could not be worked out for its name: " .. tostring(outputs))
      end
      local name = ok and library.name_from(outputs, definition_id)
      if name and name ~= stored.name then
        stored.name = name
        local stack = library.stack(definition_id)
        if stack and stack.valid_for_read then
          stack.label = name
        end
        renamed = true
      end
    end
  end
  if renamed then
    storage.lb.library_epoch = (storage.lb.library_epoch or 0) + 1
    storage.lb.blueprints_dirty = true
  end
  return renamed
end

-- A name from what a design makes: the most it makes, and the second when it makes two ("Steel plate", "Iron gear wheel and pipe", "Electronic
-- circuit and 3 more"), not taken by another design (a number after it when it is). Nil for a design that makes nothing.
function library.name_from(outputs, definition_id)
  if not outputs or #outputs == 0 then
    return nil
  end
  -- (only what is furthest along the design's chain names it, when that is known: what is given off on the way is no part of the name)
  if outputs[1].depth then
    local named = {}
    for _, output in ipairs(outputs) do
      if output.depth == outputs[1].depth then
        named[#named + 1] = output
      end
    end
    outputs = named
  end
  ask_words(outputs)
  local base = words_for(outputs[1])
  if #outputs == 2 then
    base = words.name("two", base, words_for(outputs[2]):lower())
  elseif #outputs > 2 then
    base = words.name("more", base, #outputs - 1)
  end
  local taken = {}
  for id, definition in pairs(definitions()) do
    if id ~= definition_id then
      taken[definition.name] = true
    end
  end
  local name, number = base, 1
  while taken[name] do
    number = number + 1
    name = base .. " " .. number
  end
  return name
end

-- The icons a design is shown with: the ones chosen for it, else the ones the game would give its blueprint (see refresh_mirror).
function library.icons_of(definition_id, definition)
  definition = definition or definitions()[definition_id]
  if definition and definition.icons and #definition.icons > 0 then
    return definition.icons
  end
  return storage.lb.auto_icons and storage.lb.auto_icons[definition_id] or {}
end

-- Names and icons from what each design makes, for designs that have none of their own (for designs saved before that was done; see
-- refresh_mirror). On a mod update.
function library.fill_auto_icons()
    for definition_id in pairs(definitions()) do
    pcall(refresh_mirror, definition_id)
  end
  storage.lb.blueprints_dirty = true
end

-- The name and icons of a design made again from what it makes (after the editor's figures of it were kept: see lab_commit).
function library.refresh_auto(definition_id)
  local stored = definitions()[definition_id]
  if stored and (library.default_name(stored) or #(stored.icons or {}) == 0 or library.icons_follow(stored)) then
    local before = stored.name
    pcall(refresh_mirror, definition_id)
    if stored.name ~= before then
      storage.lb.library_epoch = (storage.lb.library_epoch or 0) + 1
    end
    library.mark_changed(definition_id)
  end
end

-- A design just made of an area is named and shown after what its machines make, by their recipes, at once: it opened in the editor as
-- "Blueprint 1" with no icon until it was changed or its figures came. One that makes nothing keeps its "Blueprint N". Returns the name.
function library.name_new(definition_id)
  local stored = definitions()[definition_id]
  if not (stored and library.outputs_hook and library.default_name(stored)) then
    return stored and stored.name
  end
  -- (by its recipes alone, under an id with no figures kept, as lab.name_from_parts asks: figures kept under this id are of no design of now)
  local ok, outputs = pcall(library.outputs_hook, "lb-naming", stored.elements or {})
  if not (ok and outputs and outputs[1]) then
    return stored.name
  end
  local name = library.name_from(outputs, definition_id)
  if name then
    stored.name, stored.auto_name = name, true
  end
  if #(stored.icons or {}) == 0 or stored.auto_icons then
    for _, output in ipairs(outputs) do
      if output.type == "fluid" and prototypes.fluid[output.name] or prototypes.item[output.name] then
        stored.icons, stored.auto_icons = { { type = output.type, name = output.name } }, true
        break
      end
    end
  end
  -- (changed where it is stored, as library.write would leave it, without copying every part of a large area a second time)
  storage.lb.library_epoch = (storage.lb.library_epoch or 0) + 1
  storage.lb.write_epochs = storage.lb.write_epochs or {}
  storage.lb.write_epochs[definition_id] = storage.lb.library_epoch
  refresh_mirrors_holding(definition_id)
  library.mark_changed(definition_id)
  return stored.name
end

-- (the token of this save in blueprint tags: see library/save_token.lua)
library.save_token = save_token.get
-- Whether a blueprint's tags are not this save's design: another save's token, or the uuid of another design under the same id (an older copy of
-- this save, loaded again, gave the id to a new design).
function library.foreign(tags)
  if save_token.foreign(tags) then
    return true
  end
  if tags and tags.lb_uuid and tags.lb_def then
    local here = definitions()[tags.lb_def]
    if here and here.uuid and here.uuid ~= tags.lb_uuid then
      return true
    end
  end
  return false
end

-- Gives every stored design that has none its uuid (designs made before every design had one).
function library.give_uuids()
  for _, stored in pairs(definitions()) do
    if not stored.uuid then
      stored.uuid = save_token.new_uuid()
    end
  end
end

-- A fresh internal id. Players see names, never ids.
function library.next_id()
  storage.lb.id_counter = (storage.lb.id_counter or 0) + 1
  return "d" .. storage.lb.id_counter
end

-- Gives a definition a new display name.
function library.rename(definition_id, name)
  local definition = library.read(definition_id)
  if not definition then
    return false
  end
  definition.name = name
  definition.auto_name = nil
  library.write(definition)
  return true
end

-- Changes a design's name, description and icons together; fields that are not given stay as they are.
function library.set_meta(definition_id, meta)
  local definition = library.read(definition_id)
  if not definition then
    return false
  end
  if meta.name ~= nil and meta.name ~= "" and meta.name ~= definition.name then
    -- (a name given by a player is kept from then on; a default one does not replace the name made from what the design makes)
    if not (definition.auto_name and library.default_name({ name = meta.name })) then
      definition.name = meta.name
      definition.auto_name = library.default_name({ name = meta.name }) or nil
    end
  end
  if meta.description ~= nil then
    definition.description = meta.description
  end
  if meta.icons ~= nil then
    definition.icons = meta.icons
  end
  -- Group "" and snap false clear the setting; nil leaves it as it is.
  if meta.group ~= nil then
    -- (a part of another design put at the top on purpose stays there, not in the folder of parts: see folders.of)
    definition.group = meta.group ~= "" and meta.group or (folders.is_part(definition_id) and "/" or nil)
  end
  if meta.snap ~= nil then
    definition.snap = meta.snap or nil
  end
  library.write(definition)
  return true
end

-- Creates an empty definition.
function library.create(definition_id, name)
  if library.exists(definition_id) then
    error("definition already exists: " .. definition_id)
  end
  -- (figures kept under this id are of no design of now: one removed before, whose id came round again - the tests start the library anew -
  -- named a new gear design "Electronic circuit")
  if storage.lb.summaries then
    storage.lb.summaries[definition_id] = nil
  end
  versions.forget(definition_id)
  library.write(model.new_definition(definition_id, name))
end

function library.remove(definition_id)
  local inventory = mirrors()[definition_id]
  if inventory then
    inventory.destroy()
  end
  mirrors()[definition_id] = nil
  local editing = edit_mirrors()[definition_id]
  if editing then
    editing.destroy()
  end
  edit_mirrors()[definition_id] = nil
  -- (and the blueprint with values of its own, and the figures kept of it: a design made later under the same id must not take them)
  local valued = value_mirrors()[definition_id]
  if valued and valued.valid then
    valued.destroy()
  end
  value_mirrors()[definition_id] = nil
  if storage.lb.summaries then
    storage.lb.summaries[definition_id] = nil
  end
  definitions()[definition_id] = nil
  sharing.forget(definition_id)
  storage.lb.library_epoch = (storage.lb.library_epoch or 0) + 1
  if storage.lb.write_epochs then
    storage.lb.write_epochs[definition_id] = storage.lb.library_epoch
  end
  -- (only the mirrors that held it change: refreshing all of them, for every blueprint removed, grew with the library)
  refresh_mirrors_holding(definition_id)
end

library.extent = extent_of

-- Earlier versions of a design (see runtime/library/versions.lua), newest first, and one of them as it was stored (not to be changed).
function library.versions_of(definition_id)
  return versions.of(definition_id, definitions()[definition_id])
end
function library.version(definition_id, index)
  return versions.get(definition_id, index, definitions()[definition_id])
end
library.versions = versions

-- Other mods' tags kept with a part (see state.foreign_tags), for what is built of it: by the design and the part's id, "link/part" (and deeper)
-- for a part of a design inside, followed along the links to the design it belongs to. Nil when it has none.
world.element_tags = function(definition_id, element_id)
  local definition = definitions()[definition_id]
  if not (definition and type(element_id) == "string") then
    return nil
  end
  local rest = element_id
  while true do
    local link_id, deeper = string.match(rest, "^([^/]+)/(.+)$")
    if not link_id then
      break
    end
    local link = definition.children and definition.children[link_id]
    definition = link and definitions()[link.definition]
    if not definition then
      return nil
    end
    rest = deeper
  end
  return definition.element_tags and definition.element_tags[rest] or nil
end

return library
