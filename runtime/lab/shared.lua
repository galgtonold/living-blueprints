-- Lab surface: definitions are edited here with normal gameplay, then committed.
--
-- Each definition gets a fixed slot on a dedicated surface. Opening a definition
-- builds it there as real entities; committing captures the slot again, keeps
-- element ids where the entity is still the same, bumps the version and syncs
-- every instance that depends on the definition.
local library = require("runtime.library.library")
local world = require("runtime.placements.world")
local sync = require("runtime.placements.sync")
local model = require("core.model")
local expand = require("core.expand")
local map = require("runtime.placements.map")
local canonical = require("core.canonical")

local shared = {}

local lab = {}

local SURFACE_NAME = "living-blueprints-lab"
-- Slots are far apart so an editing area can grow with its design (see lab/ground.lua: size_at).
local SLOT_SPACING = 4096
local SLOT_SIZE = 240
local MARGIN = 40

local function state_root()
  storage.lb.lab = storage.lb.lab or { slots = {}, open = {}, next_slot = 0 }
  return storage.lb.lab
end

-- The editing area's own floor (see data.lua), and the lab floor it is made from: tiles nothing places.
local FLOOR_NAMES = { "lb-floor-1", "lb-floor-2", "lab-dark-1", "lab-dark-2" }

-- A deep copy of a value (tables copied all the way down).
local function copy_value(value)
  if type(value) ~= "table" then
    return value
  end
  local result = {}
  for key, item in pairs(value) do
    result[key] = copy_value(item)
  end
  return result
end
lab.copy_value = copy_value

-- Destroys what is still valid of a list of entities or drawings (the ghosts of a build that is done again, the drawings of an edit).
function lab.destroy_all(objects)
  for _, object in pairs(objects or {}) do
    if object.valid then
      object.destroy()
    end
  end
end

-- Destroys the frame and the name drawn for where another player of an edit is looking (see lab.update_views).
local function destroy_view(view)
  for _, object in ipairs({ view.rect, view.label }) do
    if object and object.valid then
      object.destroy()
    end
  end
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
  local editor = game.forces[EDITOR_FORCE] or game.create_force(EDITOR_FORCE)
  -- Friends with every other player force: what another force built (a supply placed before the edit, a part the design brought along) shows
  -- as one's own, not as an enemy's (red when selected), and can be copied, opened and picked up.
  for _, other in pairs(game.forces) do
    -- (the force of the ghost copies the snapping grid shows too: a player sees only the ghosts of friends)
    -- (only forces players play in, and the mod's own: a force another mod made for its enemies or its own machinery is left as it is)
    local played = other.name == "player" or #other.players > 0 or other.name:sub(1, 3) == "lb-"
    if other ~= editor and other.name ~= "enemy" and other.name ~= "neutral" and played then
      pcall(function()
        editor.set_friend(other, true)
        other.set_friend(editor, true)
        editor.set_cease_fire(other, true)
        other.set_cease_fire(editor, true)
      end)
    end
  end
  return editor
end

-- Loaders put on a belt as many items per slot as the force's belt stacking allows, so the editor force gets the
-- most there is: a test setup of a chest and a loader fills a belt with stacks.
local function allow_belt_stacks(editor)
  pcall(function()
    editor.belt_stack_size_bonus = 3
  end)
end

-- The editor force has every technology, so any item can be tried in the editing area.
-- (Technologies that end the game when they are researched, which would put up a victory screen: Pyanodons' "pyrrhic". Researching
-- everything leaves them out.)
local ENDS_THE_GAME = { pyrrhic = true }

-- (technologies not researched yet, not counting those that must stay so)
local function technologies_left(editor)
  local left = {}
  for name, technology in pairs(editor.technologies) do
    if not technology.researched and not ENDS_THE_GAME[name] then
      left[#left + 1] = name
    end
  end
  table.sort(left)
  return left
end

-- Every technology of a force researched but those that must not be (see ENDS_THE_GAME): for a force of the mod's own other than the editor's (the
-- preview's, whose ghosts keep their recipes), with none of the editor's bookkeeping.
function shared.research_safely(force)
  for _, name in ipairs(technologies_left(force)) do
    force.technologies[name].researched = true
  end
end

-- The editor force gets what every technology gives without any being researched: the game gives the players of a force achievements for its
-- research (Tech maniac for all of it, "Research with" a science pack for each technology), and a player is moved to the editor force for an edit,
-- so researching there gave them to players who had not earned them. What a technology unlocks is set on the force directly instead.
-- (what a technology switches on, as the force property that holds it)
local SWITCHES = {
  ["unlock-circuit-network"] = "circuit_network_enabled", ["mining-with-fluid"] = "mining_with_fluid",
  ["rail-planner-allow-elevated-rails"] = "rail_planner_allow_elevated_rails", ["rail-support-on-deep-oil-ocean"] = "rail_support_on_deep_oil_ocean",
  ["cliff-deconstruction-enabled"] = "cliff_deconstruction_enabled", ["vehicle-logistics"] = "vehicle_logistics",
  ["create-ghost-on-entity-death"] = "create_ghost_on_entity_death", ["character-logistic-requests"] = "character_logistic_requests",
}
-- (bonuses that technologies add up, as the force property that holds them; those the figures use are set again from the game's force or the
-- research window afterwards, see lab.apply_research_settings)
local BONUSES = {
  ["character-inventory-slots-bonus"] = "character_inventory_slots_bonus", ["character-mining-speed"] = "manual_mining_speed_modifier",
  ["character-crafting-speed"] = "manual_crafting_speed_modifier", ["character-reach-distance"] = "character_reach_distance_bonus",
  ["character-build-distance"] = "character_build_distance_bonus", ["character-item-drop-distance"] = "character_item_drop_distance_bonus",
  ["character-resource-reach-distance"] = "character_resource_reach_distance_bonus",
  ["character-item-pickup-distance"] = "character_item_pickup_distance_bonus", ["character-loot-pickup-distance"] = "character_loot_pickup_distance_bonus",
  ["character-health-bonus"] = "character_health_bonus", ["worker-robot-speed"] = "worker_robots_speed_modifier",
  ["worker-robot-storage"] = "worker_robots_storage_bonus", ["worker-robot-battery"] = "worker_robots_battery_modifier",
  ["laboratory-speed"] = "laboratory_speed_modifier", ["laboratory-productivity"] = "laboratory_productivity_bonus",
  ["maximum-following-robots-count"] = "maximum_following_robot_count", ["inserter-stack-size-bonus"] = "inserter_stack_size_bonus",
  ["bulk-inserter-capacity-bonus"] = "bulk_inserter_capacity_bonus", ["mining-drill-productivity-bonus"] = "mining_drill_productivity_bonus",
  ["belt-stack-size-bonus"] = "belt_stack_size_bonus", ["train-braking-force-bonus"] = "train_braking_force_bonus",
}

-- What one technology unlocks, on the force (its bonuses are added up in `totals`, set once all are counted).
local function unlock_technology(force, technology, totals)
  for _, effect in pairs(technology.effects or {}) do
    local kind = effect.type
    pcall(function()
      if kind == "unlock-recipe" then
        local recipe = force.recipes[effect.recipe]
        if recipe then
          recipe.enabled = true
        end
      elseif kind == "unlock-quality" then
        force.unlock_quality(effect.quality)
      elseif kind == "unlock-space-location" then
        force.unlock_space_location(effect.space_location)
      elseif kind == "unlock-space-platforms" then
        force.unlock_space_platforms()
      elseif SWITCHES[kind] then
        force[SWITCHES[kind]] = true
      elseif BONUSES[kind] and type(effect.modifier) == "number" then
        totals[kind] = (totals[kind] or 0) + effect.modifier
      end
    end)
  end
end

-- The technologies whose effects the editor force gets, in a fixed order (every machine of a multiplayer game does the same steps).
local function technology_names()
  local names = {}
  for name in pairs(prototypes.technology) do
    if not ENDS_THE_GAME[name] then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  return names
end

-- A game from before this was done has its editor force researched: reset once, its research undone (with what it gave, given again after).
local function undo_old_research(editor)
  if storage.lb.editor_unresearched then
    return
  end
  storage.lb.editor_unresearched = true
  for _, technology in pairs(editor.technologies) do
    if technology.researched then
      editor.reset()
      -- (friends with the players' forces again: the reset undid that too)
      editor_force()
      return
    end
  end
end

local function finish_unlocking(editor, totals)
  for kind, total in pairs(totals) do
    pcall(function()
      editor[BONUSES[kind]] = total
    end)
  end
end

local function research_everything(editor)
  -- Going through all of a big modpack's technologies takes a while, so it is done once: the work is spread over the first ticks of the game
  -- (lab.background_research) and, when an edit is opened before that is done, finished here.
  local root = storage.lb
  if root.research_done ~= true then
    undo_old_research(editor)
    local names = root.research_queue or technology_names()
    local totals = root.research_totals or {}
    for index = root.research_queue and root.research_next or 1, #names do
      local technology = prototypes.technology[names[index]]
      if technology then
        unlock_technology(editor, technology, totals)
      end
    end
    finish_unlocking(editor, totals)
    root.research_done, root.research_queue, root.research_totals = true, nil, nil
  end
  allow_belt_stacks(editor)
  -- (what the player set by hand in the research window, if anything, replaces what that gave)
  if lab.apply_research_settings then
    lab.apply_research_settings(editor)
  end
end

-- The same work a few technologies at a time (a tick each of the first ticks after a game starts, or a mod changes), so that opening an edit
-- never has to do it all at once. Only plain data goes in storage, so every machine of a multiplayer game does the same steps.
local RESEARCH_PER_TICK = 20
function lab.background_research()
  local root = storage.lb
  if not root or root.research_done == true or game.tick < 120 then
    return
  end
  if not root.research_queue then
    undo_old_research(editor_force())
    root.research_queue = technology_names()
    root.research_next = 1
    root.research_totals = {}
  end
  local editor = game.forces[EDITOR_FORCE]
  -- (the editor's force merged away or deleted since the queue was made, by /lb-before-removal or another mod: made anew with the next edit)
  if not (editor and editor.valid) then
    root.research_queue, root.research_totals = nil, nil
    return
  end
  local queue = root.research_queue
  local last = math.min(#queue, root.research_next + RESEARCH_PER_TICK - 1)
  for index = root.research_next, last do
    local technology = prototypes.technology[queue[index]]
    if technology then
      unlock_technology(editor, technology, root.research_totals)
    end
  end
  root.research_next = last + 1
  if last >= #queue then
    finish_unlocking(editor, root.research_totals)
    allow_belt_stacks(editor)
    root.research_done, root.research_queue, root.research_totals = true, nil, nil
  end
end

-- Parts that only exist to try a design out: power, items and fluids from nowhere. They stay in the
-- editing area every time it is opened, and are never part of the design the world gets.
local LOADERS = { "loader", "fast-loader", "express-loader", "turbo-loader" }
local TEST_SET = {}
for _, name in ipairs({ "infinity-chest", "lb-platform-hub", "infinity-pipe", "lb-infinity-pipe", "lb-infinity-pipe-h", "electric-energy-interface", "heat-interface", "lb-supply",
  "lb-supply-underground", "lb-power-pole", "lb-robot-network", "lb-infinity-pipe-under-north", "lb-infinity-pipe-under-east", "lb-infinity-pipe-under-south",
  "lb-infinity-pipe-under-west" }) do
  TEST_SET[name] = true
end
-- The game's loaders are test parts only while they are hidden, as the game has them: a mod that makes them buildable (and craftable) makes them
-- real buildings of a design, which must not be taken out of it when it is saved, or out of its placements. Asked on first use (prototypes are
-- not there yet when this file is loaded).
local loaders_checked = false
local function check_loaders()
  loaders_checked = true
  for _, name in ipairs(LOADERS) do
    local prototype = prototypes.entity[name]
    TEST_SET[name] = (prototype ~= nil and prototype.hidden) or nil
  end
end

-- (the set is read directly in many places: a name not in it asks for the loaders once)
setmetatable(TEST_SET, { __index = function(set, name)
  if not loaders_checked then
    check_loaders()
    return rawget(set, name)
  end
  return nil
end })

function lab.is_test_part(name)
  return TEST_SET[name] == true
end

-- The names of every test part that exists in this game (a loader of Space Age is not there without it), for
-- searching the editing area.
local function test_names()
  if not loaders_checked then
    check_loaders()
  end
  local names = {}
  for name in pairs(TEST_SET) do
    if prototypes.entity[name] then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  return names
end

-- The single parts offered in the bar (the input and output setups come as blueprints).
-- In rows by what they are for, as the picker shows them: items and fluids, power and heat, the loaders from slow to fast, and the platform's hub.
function lab.test_part_rows()
  local rows = { { "lb-supply", "infinity-chest", "infinity-pipe" }, { "electric-energy-interface", "lb-power-pole", "heat-interface" }, {} }
  -- (the game's loaders while they are hidden, as test parts: between a belt and a machine they are what a loader of a mod would be)
  for _, name in ipairs(LOADERS) do
    if TEST_SET[name] and prototypes.item[name] then
      table.insert(rows[3], name)
    end
  end
  -- (and, with Space Age, the stand-in for a platform's hub: see data-final-fixes.lua)
  if prototypes.entity["lb-platform-hub"] then
    rows[#rows + 1] = { "lb-platform-hub" }
  end
  -- (and the robots of the rest of the world, for logistic chests: see data.lua)
  if prototypes.entity["lb-robot-network"] then
    table.insert(rows[2], "lb-robot-network")
  end
  return rows
end

function lab.test_parts()
  local parts = {}
  for _, row in ipairs(lab.test_part_rows()) do
    for _, name in ipairs(row) do
      parts[#parts + 1] = name
    end
  end
  return parts
end

-- What a test part is set to, as plain data.
local function read_test_part(entity, origin)
  local data = {}
  if entity.name == "lb-platform-hub" then
    -- (what the stand-in for a platform's hub asks for, and so holds)
    data.requests = {}
    pcall(function()
      for _, filter in pairs(entity.get_requester_point().filters or {}) do
        data.requests[#data.requests + 1] = { name = filter.name, quality = filter.quality, count = filter.count }
      end
    end)
  elseif entity.name == "infinity-chest" then
    data.filters = entity.infinity_container_filters
    data.remove_unfiltered = entity.remove_unfiltered_items
  elseif shared.supply.is_supply(entity.name) then
    data.supply = shared.supply.read(entity)
    if entity.type == "underground-belt" then
      -- (built again as the same half: see make_test_part)
      data.loader_type = entity.belt_to_ground_type
    end
  elseif shared.supply.is_pipe(entity.name) then
    data.filter = entity.get_infinity_pipe_filter()
    data.rate = shared.supply.pipe_rate(entity)
    data.fluid = shared.supply.pipe_fluid(entity)
  elseif entity.name == "electric-energy-interface" then
    -- (the interface of a group of poles gives and takes, kept half full: see lab/power.lua. What it holds changes all the time and is no setting;
    -- only where it stands counts)
    data.grid = true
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
  -- (settings that are not a table, from an imported string, are none)
  local data = type(part.data) == "table" and part.data or {}
  -- A part of a mod or expansion that is not loaded now (a loader, say) is left out, not an error.
  -- (a save from before the mod had its own infinity pipe kept the game's name for it)
  local name = part.name == "infinity-pipe" and "lb-infinity-pipe" or part.name
  local ok, entity = pcall(lab_surface.create_entity, { create_build_effect_smoke = false, name = name, position = { x = origin.x + part.x, y = origin.y + part.y },
    direction = part.direction, force = force, raise_built = false,
    type = data.loader_type })
  if not (ok and entity) then
    return
  end
  pcall(function()
    if part.name == "lb-platform-hub" then
      shared.supply.register(entity)
      local section = entity.get_logistic_sections().get_section(1) or entity.get_logistic_sections().add_section()
      for index, request in ipairs(type(data.requests) == "table" and data.requests or {}) do
        section.set_slot(index, { value = { name = request.name, quality = request.quality or "normal" }, min = request.count or 1 })
      end
    elseif part.name == "infinity-chest" then
      entity.infinity_container_filters = data.filters or {}
      entity.remove_unfiltered_items = data.remove_unfiltered or false
    elseif shared.supply.is_supply(part.name) then
      shared.supply.register(entity)
      if data.supply then
        shared.supply.configure(entity, data.supply.left, data.supply.right, data.supply.stack, data.supply.rate, data.supply.fresh)
      end
    elseif shared.supply.is_pipe(name) then
      shared.supply.register(entity)
      if data.rate and data.rate > 0 and data.fluid then
        shared.supply.set_pipe_fluid(entity, data.fluid, data.rate)
      elseif data.filter then
        entity.set_infinity_pipe_filter(data.filter)
      end
    elseif part.name == "electric-energy-interface" then
      -- (one saved by an earlier version, as a source of power, is set up as the interface it is now)
      shared.lab.grid_setup(entity)
    elseif part.name == "lb-robot-network" then
      shared.supply.register(entity)
    elseif part.name == "heat-interface" and data.heat then
      entity.set_heat_setting(data.heat)
    elseif entity.type == "loader" then
      for slot, filter in pairs(data.filters or {}) do
        entity.set_filter(slot, filter)
      end
    end
  end)
  return entity
end

-- The hand protocol. A tool of the mod (the selection tool, the binding tool) goes into the hand through hold_tool, which remembers what
-- was held; when the tool is put away, release_tool gives the held item back. Every tool does the same, and nothing is lost on the way.
local OUR_TOOLS = { ["lb-selection-tool"] = true, ["lb-bind-tool"] = true }

-- Puts the tool in the player's hand. Returns false (and leaves the hand as it was) when the hand cannot be emptied.
function lab.hold_tool(player, name)
  local stack = player.cursor_stack
  if not stack then
    return false
  end
  storage.lb.hand_before = storage.lb.hand_before or {}
  local before
  if stack.valid_for_read and not OUR_TOOLS[stack.name] then
    local ok, exported = pcall(stack.export_stack)
    before = ok and { string = exported } or { name = stack.name, count = stack.count, quality = stack.quality and stack.quality.name }
  elseif stack.valid_for_read then
    before = storage.lb.hand_before[player.index] and storage.lb.hand_before[player.index].held
  end
  player.clear_cursor()
  if stack.valid_for_read then
    return false
  end
  stack.set_stack({ name = name, count = 1 })
  storage.lb.hand_before[player.index] = { held = before, tick = game.tick }
  return true
end

-- The tool was put away: what was held before comes back, when the hand is empty.
function lab.release_tool(player)
  local record = storage.lb.hand_before and storage.lb.hand_before[player.index]
  if not record or record.tick == game.tick then
    return
  end
  local stack = player.cursor_stack
  if stack and stack.valid_for_read and OUR_TOOLS[stack.name] then
    return
  end
  storage.lb.hand_before[player.index] = nil
  if record.held and stack and not stack.valid_for_read then
    if record.held.string then
      pcall(stack.import_stack, record.held.string)
    else
      pcall(stack.set_stack, record.held)
    end
  end
end

shared.library = library
shared.world = world
shared.sync = sync
shared.model = model
shared.expand = expand
shared.map = map
shared.canonical = canonical
shared.lab = lab
shared.supply = require("runtime.parts.supply")
shared.SURFACE_NAME = SURFACE_NAME
shared.FLOOR_NAMES = FLOOR_NAMES
shared.destroy_view = destroy_view
shared.SLOT_SPACING = SLOT_SPACING
shared.SLOT_SIZE = SLOT_SIZE
shared.MARGIN = MARGIN
shared.state_root = state_root
-- (the edit a player is in, or nil)
shared.open_of = function(player)
  return state_root().open[player.index]
end
shared.hide_from_surface_list = hide_from_surface_list
-- How long a step of opening or saving took, in the game's log: only while profiling is on (/lb-profile, tools/tests/perf_large.py), not in play, where
-- every opening and saving wrote lines nobody reads (found in a playtest).
function shared.timing(message)
  if storage.lb and storage.lb.perf == true then
    log(message)
  end
end
shared.EDITOR_FORCE = EDITOR_FORCE
-- (the force of the ghost copies around a design, see lab/outline.lua and world.strip_preview)
shared.PREVIEW_FORCE = "lb-preview"
shared.editor_force = editor_force
shared.research_everything = research_everything
shared.TEST_SET = TEST_SET
shared.test_names = test_names
shared.read_test_part = read_test_part
shared.make_test_part = make_test_part

-- A pole's copper connector (a ghost's too), or nil; and how far its wires reach (7.5 when that cannot be read).
function shared.pole_connector(pole)
  local ok, connector = pcall(function()
    return pole.get_wire_connector(defines.wire_connector_id.pole_copper, true)
  end)
  return ok and connector or nil
end

function shared.pole_reach(pole)
  local ok, reach = pcall(function()
    local prototype = pole.type == "entity-ghost" and pole.ghost_prototype or pole.prototype
    return prototype.get_max_wire_distance(pole.quality)
  end)
  return ok and reach or 7.5
end

return shared
