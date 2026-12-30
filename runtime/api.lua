-- Remote interface "living-blueprints". Used by the integration tests (tools/)
-- and available to other mods. Functions return JSON strings so they can be
-- printed over RCON.
local library = require("runtime.library.library")
local store = require("runtime.base.store")
local hits = require("runtime.gui.hits")
local folders = require("runtime.library.folders")
local instances = require("runtime.placements.instances")
local sync = require("runtime.placements.sync")
local lab = require("runtime.lab")
local infinity = require("runtime.parts.infinity")
local rates = require("runtime.flow.rates")
local production = require("runtime.flow.production")
local dependencies = require("runtime.library.dependencies")
local wire = require("runtime.parts.wire")
local root_cause = require("runtime.flow.root_cause")
local supply = require("runtime.parts.supply")
local flow_graph = require("runtime.flow.flow_graph")
local flow_validation = require("runtime.flow.flow_validation")
local exchange = require("runtime.library.exchange")
local sharing = require("runtime.library.sharing")
local adopt = require("runtime.placements.adopt")
local words = require("runtime.base.words")
local world = require("runtime.placements.world")
local canonical = require("core.canonical")
local expand_core = require("core.expand")
local map = require("runtime.placements.map")
local richname = require("runtime.library.richname")
local variants = require("runtime.flow.variants")
local map_actions = require("runtime.placements.map_actions")
local copies = require("runtime.placements.copies")
local console = require("runtime.commands")
local gui = require("runtime.gui")
local gui_shared = require("runtime.gui.shared")
local find_named = gui_shared.find_named
local nesting = require("runtime.placements.nesting")
local tool = require("runtime.placements.tool")
local parametrize = require("runtime.placements.parametrize")
local undo = require("runtime.placements.undo")

local api = {}

-- The status lines of a machine as plain strings, a key's name standing for its words (see words.flat).
local function flat_lines(lines)
  local out = {}
  for index, line in ipairs(lines or {}) do
    out[index] = words.flat(line)
  end
  return out
end

local function json(value)
  return helpers.table_to_json(value)
end

local function area_of(x1, y1, x2, y2)
  return {
    left_top = { x = math.min(x1, x2), y = math.min(y1, y2) },
    right_bottom = { x = math.max(x1, x2), y = math.max(y1, y2) },
  }
end

-- An area as the corner pair { { x1, y1 }, { x2, y2 } } (what flow_graph takes).
local function box_of(area)
  return { { area.left_top.x, area.left_top.y }, { area.right_bottom.x, area.right_bottom.y } }
end

-- The supply (the overground one) within `radius` of a spot.
local function supply_at(surface, x, y, radius)
  return surface.find_entities_filtered({ name = "lb-supply", position = { x, y }, radius = radius })[1]
end

-- The parts whose window gui.open_object_window opens (supplies and infinity pipes; pumps and drills are found by type).
local WINDOW_PARTS = { "lb-supply", "lb-supply-underground", "infinity-pipe", "lb-infinity-pipe", "lb-infinity-pipe-h", "lb-infinity-pipe-under-north",
  "lb-infinity-pipe-under-east", "lb-infinity-pipe-under-south", "lb-infinity-pipe-under-west" }

local function element_summary(element_id, element_state)
  return { id = element_id, name = element_state.name, x = element_state.position.x, y = element_state.position.y,
    direction = element_state.direction, settings = element_state.settings }
end

-- Captures an area of the nauvis surface as a new definition.
function api.capture(definition_id, x1, y1, x2, y2)
  local surface = game.surfaces.nauvis
  local definition = lab.capture(surface, game.forces.player, definition_id, definition_id, area_of(x1, y1, x2, y2))
  local count = 0
  for _ in pairs(definition.elements) do
    count = count + 1
  end
  return json({ id = definition_id, version = definition.version, elements = count })
end

function api.definition(definition_id)
  local definition = library.read(definition_id)
  if not definition then
    return json({ error = "unknown definition" })
  end
  local elements = {}
  for element_id, element_state in pairs(definition.elements) do
    elements[#elements + 1] = element_summary(element_id, element_state)
  end
  return json({ id = definition.id, version = definition.version, elements = elements, wires = #(definition.wires or {}),
    group = definition.group or "", trains = #(definition.trains or {}) })
end

-- Registers an instance at an anchor, as if the player had placed it.
function api.track(definition_id, x, y, rotation, surface_name)
  local definitions = library.read_all()
  local instance = instances.register(definitions, definition_id, game.surfaces[surface_name or "nauvis"], "player",
    { x = x, y = y }, rotation or 0)
  map.refresh()
  return json({ instance = instance.id })
end

local function summarise(plan)
  local actions = {}
  for _, action in ipairs(plan.actions) do
    actions[#actions + 1] = { op = action.op, element = action.element_id }
  end
  local conflicts = {}
  for _, item in ipairs(plan.conflicts) do
    conflicts[#conflicts + 1] = { element = item.element_id, reason = item.reason }
  end
  return { actions = actions, conflicts = conflicts }
end

-- Synchronises one instance and reports what was applied.
function api.sync_instance(instance_id)
  local definitions = library.read_all()
  local plan = sync.instance(instance_id, definitions)
  if not plan then
    return json({ error = "no such instance" })
  end
  map.refresh()
  return json(summarise(plan))
end

-- Checks one placement as the sweep does (control.lua, check_placement): one with nothing left of it is let go of. And brings an emptied placement
-- back as the game's undo of one of its parts does (for tests).
function api.check_placement(instance_id)
  local plan = sync.instance(instance_id, library.read_all())
  if plan and plan.emptied then
    instances.let_go_emptied(instance_id)
    map.refresh()
  end
  return json({ emptied = plan and plan.emptied or false, tracked = instances.get(instance_id) ~= nil })
end

function api.undo_part_back(name, x, y)
  local copy = instances.restore_emptied(game.surfaces.nauvis.index, { name = name, position = { x = x, y = y } })
  return json({ restored = copy and copy.id or false })
end

-- (for tests) what a click at a place would meet: Set corner waiting, a dialog open, a button there, and what is opened.
function api.click_state(x, y)
  local player = game.players[1]
  local button = map.button_at(player, { x = x, y = y })
  return json({ armed = storage.lb.snap_corner and storage.lb.snap_corner[player.index] or false, dialog = map_actions.dialog_open(player),
    button = button and button.action or false, opened = player.opened and (player.opened.name or player.opened.object_name) or false,
    surface = player.surface.name, under = map_actions.under_window(player, { x = x, y = y }), at = player.position, zoom = player.zoom,
    resolution = player.display_resolution, scale = player.display_scale })
end

-- (for tests) what pointing the mouse at a spot of the map's drawings does (the entity under it, as the game would select it), or at nothing.
function api.point_at(x, y)
  local player = game.players[1]
  -- (the one whose outline holds the spot, as the game selects it: a name's is as wide as its plate)
  local pointed
  for _, entity in ipairs(x and player.surface.find_entities_filtered({ position = { x, y }, radius = 7, name = hits.NAMES }) or {}) do
    local box = entity.selection_box
    if x >= box.left_top.x and x <= box.right_bottom.x and y >= box.left_top.y and y <= box.right_bottom.y then
      pointed = entity
      break
    end
  end
  map.hover(player, pointed)
  return json({ pointed = pointed ~= nil })
end

-- (for tests) the window about a placement the player sees (see map.show_info): how it was asked for, and its lines as text.
function api.name_tips()
  local frame = game.players[1].gui.screen["lb-map-info"]
  local shown = storage.lb.map_info and storage.lb.map_info[1]
  if not (frame and shown) then
    return json({})
  end
  local lines = {}
  for _, child in ipairs(frame.children) do
    -- (the name is in the title strip, a frame of its own, as in the game's tooltips)
    local shown_child = child.type == "frame" and child.children[1] or child
    lines[#lines + 1] = serpent.line(shown_child and shown_child.caption)
  end
  return json({ [shown.kind] = { lines = lines } })
end

-- (for tests) the window about the placement of a design, as a click on its name opens it: its lines as text.
function api.info_window_of(definition_id)
  local player = game.players[1]
  for _, instance in ipairs(instances.sorted()) do
    if instance.definition == definition_id then
      map.show_info(player, instance.id, "click")
      local frame = player.gui.screen["lb-map-info"]
      local lines = {}
      local function collect(element)
        if element.type == "label" then
          lines[#lines + 1] = serpent.line(element.caption)
        end
        for _, child in ipairs(element.children) do
          collect(child)
        end
      end
      if frame then
        collect(frame)
      end
      return json({ lines = lines })
    end
  end
  return json({})
end

-- (for tests) the account of the open edit's figures as they are now, and what each supply of it does: per lane, what it is set to and what its tile
-- carries.
-- (for tests) where the lines of the machine status go from the machines at these places of the open edit (relative to its corner): a list of places
-- for each, in the same frame.
function api.lab_machine_places(xs, ys)
  local open = storage.lb.lab.open[1]
  local out = {}
  for index = 1, #xs do
    local found
    for _, machine in ipairs(open and open.flow_report and open.flow_report.machines or {}) do
      if math.abs(machine.x - open.origin.x - xs[index]) < 0.01 and math.abs(machine.y - open.origin.y - ys[index]) < 0.01 then
        found = machine
      end
    end
    local places = {}
    for _, place in ipairs(found and lab.machine_trouble_places(found) or {}) do
      places[#places + 1] = { x = place.x - open.origin.x, y = place.y - open.origin.y }
    end
    out[#out + 1] = places
  end
  return json(out)
end

function api.lab_flow_summary()
  local player = game.players[1]
  local open = storage.lb.lab.open[player.index]
  local lab_surface, area = lab.editing_area(player)
  local supplies = {}
  local tiles = open and open.flow_report and open.flow_report.tiles
  for _, entity in pairs(lab_surface and lab_surface.find_entities_filtered({ area = area, name = supply.NAMES }) or {}) do
    local settings = supply.read(entity)
    local names = {}
    for _, side in ipairs({ "left", "right" }) do
      local list = {}
      for _, item in ipairs(settings[side] or {}) do
        list[#list + 1] = item.name
      end
      names[side] = list
    end
    supplies[#supplies + 1] = { x = entity.position.x - open.origin.x, y = entity.position.y - open.origin.y, left = names.left, right = names.right }
  end
  local machines = {}
  for _, machine in ipairs(open and open.flow_report and open.flow_report.machines or {}) do
    machines[#machines + 1] = { name = machine.name, x = machine.x - open.origin.x, y = machine.y - open.origin.y, recipe = machine.recipe,
      crafts = machine.crafts, max = machine.max, limited_by = machine.limited_by, diagnosis = machine.diagnosis or {},
      cause_kind = machine.cause_kind, cause_item = machine.cause_item, cause_at = machine.cause_at or {},
      lines = flat_lines(lab.machine_efficiency_lines(machine)), cargo = machine.cargo, recycles = machine.recycles, quality = machine.quality,
      group = machine.group }
  end
  -- (the labels at the belt ends: what arrives, what could, and whether it ends in a drain)
  local ends = {}
  for _, label in ipairs(open and open.flow_report and open.flow_report.ends or {}) do
    ends[#ends + 1] = { x = label.x - open.origin.x, y = label.y - open.origin.y, arriving = words.flat(label.arriving), up_to = words.flat(label.up_to),
      drain = label.drain or false, emptied = label.emptied or false }
  end
  -- (what is put where nothing takes it away, and machines that lock up: see flow.trap and flow.job)
  local trapped = {}
  for _, entry in ipairs(open and open.flow_report and open.flow_report.trapped or {}) do
    trapped[#trapped + 1] = { kind = entry.kind, item = entry.item, x = entry.x - open.origin.x, y = entry.y - open.origin.y }
  end
  return json({ summary = open and open.flow_summary or false, supplies = supplies, machines = machines, ends = ends, trapped = trapped })
end

-- (for tests) opens, as the open key would, the window of each belt end of the editing area: the last belt, and the supply or drain at it if
-- there is one. Says for each what the window shows (the captions of its labels), or an error.
function api.belt_end_windows()
  local player = game.players[1]
  local open = storage.lb.lab.open[player.index]
  local surface = player.surface
  local out = {}
  for _, entry in ipairs(open and open.flow_ends or {}) do
    local function shown(entity)
      if not entity then
        return false
      end
      local ok, problem = pcall(gui.open_object_window, player, entity)
      if not ok then
        return { error = tostring(problem) }
      end
      local frame = player.gui.screen["lb-supply-window"] or player.gui.screen["lb-belt-end-window"]
      local captions = {}
      local function walk(element)
        if element.type == "label" and type(element.caption) == "string" then
          captions[#captions + 1] = element.caption
        end
        for _, child in ipairs(element.children) do
          walk(child)
        end
      end
      if frame then
        walk(frame)
        frame.destroy()
      end
      return { window = frame ~= nil, captions = captions }
    end
    local belt = surface.find_entities_filtered({ type = { "transport-belt", "underground-belt" }, position = { entry.x, entry.y }, radius = 0.3 })[1]
    local part = surface.find_entities_filtered({ name = supply.NAMES, position = { entry.x, entry.y }, radius = 1.7 })[1]
    out[#out + 1] = { x = entry.x - open.origin.x, y = entry.y - open.origin.y, belt = shown(belt), part = shown(part) }
  end
  return json(out)
end

-- (for tests) sets the account kept of a design's figures.
function api.set_design_summary(definition_id, summary)
  storage.lb.summaries = storage.lb.summaries or {}
  storage.lb.summaries[definition_id] = summary
  return json({ ok = true })
end

-- (for tests) a placement is given values of its own ({ [param id] = value }), as its values window does.
function api.set_instance_values(instance_id, values)
  local instance = instances.get(instance_id)
  instance.params = values
  return json({ ok = true })
end

-- (for tests) the figures of a placement with values of its own (see flow/variants.lua): asks for them, says what the job does.
function api.variant_of(instance_id, ask)
  local instance = instances.get(instance_id)
  if ask then
    variants.want(instance, true)
  end
  local summary, kind = variants.summary_for(instance)
  local status = variants.status()
  status.kind, status.summary = kind, summary or {}
  return json(status)
end

function api.variants_reset()
  variants.reset()
  return json({ ok = true })
end

function api.variants_forget_running()
  variants.forget_running()
  return json({ ok = true })
end

-- (for tests) the account kept of a design's figures (see lab/flow.lua), or nothing.
function api.design_summary(definition_id)
  return json(storage.lb.summaries and storage.lb.summaries[definition_id] or {})
end

-- (for tests) the parts' names of a design expanded with values for its parameters ({ [param id] = value }).
function api.expanded_names(definition_id, values)
  local list = {}
  for _, element_state in pairs(expand_core.local_elements(library.read_all(), definition_id, values)) do
    list[#list + 1] = element_state.name
  end
  table.sort(list)
  return json(list)
end

-- (for tests) the outlines drawn on the map for placements (rectangles of width 2), and the tile box of one placement.
function api.map_outlines(instance_id)
  local boxes = {}
  for _, object in pairs(map.all_drawings()) do
    if object.valid and object.type == "rectangle" and object.width == 2 then
      local lt, rb = object.left_top.position, object.right_bottom.position
      local c = object.color
      boxes[#boxes + 1] = { left = lt.x, top = lt.y, right = rb.x, bottom = rb.y, green = c and c.g > c.r or nil }
    end
  end
  local instance = instances.get(instance_id)
  local left, top, right, bottom
  if instance then
    left, top, right, bottom = map.tile_box_for(library.read_all(), instance)
  end
  return json({ boxes = boxes, tile = left and { left = left, top = top, right = right, bottom = bottom } or false })
end

-- (for tests) the grid of a design's blueprint: its size, its position on the grid, and where its parts start (the top left of their boxes).
function api.blueprint_grid(definition_id)
  local stack = library.stack(definition_id)
  if not (stack and stack.valid_for_read and stack.is_blueprint_setup()) then
    return json({ error = "no blueprint" })
  end
  local left, top = math.huge, math.huge
  for _, entity in ipairs(stack.get_blueprint_entities() or {}) do
    local half_x, half_y = world.half_extents(entity)
    left, top = math.min(left, math.floor(entity.position.x - half_x + 1e-6)), math.min(top, math.floor(entity.position.y - half_y + 1e-6))
  end
  local rel = stack.blueprint_position_relative_to_grid
  return json({ grid = stack.blueprint_snap_to_grid or false, absolute = stack.blueprint_absolute_snapping, relative = rel or false,
    start = { x = left, y = top } })
end

function api.instance(instance_id)
  local instance = instances.get(instance_id)
  if not instance then
    return json({ error = "no such instance" })
  end
  local conflicts = {}
  for _, item in ipairs(instance.conflicts) do
    conflicts[#conflicts + 1] = { element = item.element_id, reason = item.reason }
  end
  local pending = 0
  for _ in pairs(instance.pending or {}) do
    pending = pending + 1
  end
  return json({ id = instance.id, definition = instance.definition, anchor = instance.anchor,
    rotation = instance.rotation, mirror = instance.mirror or false, conflicts = conflicts, local_changes = instance.local_changes or {}, pending = pending })
end

-- (for tests) marks every part of a placement as waiting for its old part to be removed, as a removal that was called off leaves them.
function api.mark_all_pending(instance_id)
  local instance = instances.get(instance_id)
  instance.pending = instance.pending or {}
  for element_id in pairs(instance.base) do
    instance.pending[element_id] = true
  end
  return json({ ok = true })
end

-- Edits a definition the way a lab commit would: add, remove or replace an element.
-- `change` is {op = "add"|"remove"|"replace", element_id, name, x, y, direction, settings}.
function api.edit_definition(definition_id, change)
  local definition = library.read(definition_id)
  if not definition then
    return json({ error = "unknown definition" })
  end
  if change.op == "remove" then
    definition.elements[change.element_id] = nil
  elseif change.op == "link_overrides" then
    -- (what each design inside has changed or taken away of its parts, as a save writes it)
    for _, link in pairs(definition.children or {}) do
      link.part_overrides = change.overrides
    end
  else
    local element_id = change.element_id or ("e" .. (storage.lb.element_counter or 0) + 1)
    storage.lb.element_counter = math.max(storage.lb.element_counter or 0, tonumber(string.match(element_id, "%d+")) or 0)
    definition.elements[element_id] = {
      name = change.name,
      quality = "normal",
      direction = change.direction or 0,
      position = { x = change.x, y = change.y },
      settings = change.settings or {},
    }
  end
  definition.version = definition.version + 1
  library.write(definition)
  local summary = sync.definition_changed(definition_id)
  map.refresh()
  return json({ version = definition.version, summary = summary })
end

-- Lists world entities in an area of nauvis (for assertions).
function api.entities(x1, y1, x2, y2)
  local list = {}
  for _, entity in pairs(game.surfaces.nauvis.find_entities(area_of(x1, y1, x2, y2))) do
    if entity.type ~= "character" then
      local ok, recipe = pcall(entity.get_recipe)
      local is_ghost = entity.type == "entity-ghost"
      list[#list + 1] = {
        name = is_ghost and entity.ghost_name or entity.name,
        ghost = is_ghost,
        x = entity.position.x,
        y = entity.position.y,
        direction = entity.direction,
        unit = entity.unit_number,
        recipe = ok and recipe and recipe.name or nil,
        to_be_deconstructed = (not is_ghost) and entity.to_be_deconstructed(game.forces.player) or false,
      }
    end
  end
  return json(list)
end

-- Creates an entity directly, as a test stand-in for a player placing it.
function api.place(name, x, y, direction, recipe)
  local entity = game.surfaces.nauvis.create_entity({
    name = name,
    position = { x = x, y = y },
    direction = direction or defines.direction.north,
    force = game.forces.player,
    -- As a player's build would: other parts of the mod hear about it.
    raise_built = true,
  })
  if recipe and entity and entity.set_recipe then
    entity.set_recipe(recipe)
  end
  return json({ placed = entity ~= nil })
end

-- Sets a recipe on an existing machine, as a player edit would.
function api.set_recipe(x, y, recipe)
  for _, entity in pairs(game.surfaces.nauvis.find_entities_filtered({ position = { x = x, y = y }, radius = 0.5 })) do
    if entity.set_recipe then
      entity.set_recipe(recipe)
      return json({ ok = true })
    end
  end
  return json({ ok = false })
end

-- Headless servers have no player, so lab tests use a stand-in with the fields the lab reads.
local function stand_in_player()
  return {
    index = 0,
    force = game.forces.player,
    teleport = function() end,
  }
end

function api.lab_open(definition_id)
  local ok, err = lab.open(stand_in_player(), definition_id)
  return json({ ok = ok, error = err })
end

-- Places an entity inside a definition's lab slot, as the editing player would.
function api.lab_place(definition_id, name, x, y, direction, recipe)
  local slot = storage.lb.lab.slots[definition_id]
  -- A real player in the editing area is on the editor force; the stand-in is on the ordinary one.
  local editing = game.players[1] and storage.lb.lab.open[1] and game.players[1].force or game.forces.player
  local entity = game.surfaces["living-blueprints-lab"].create_entity({
    name = name,
    position = { x = slot.x + x, y = slot.y + y },
    direction = direction or defines.direction.north,
    force = editing,
  })
  if recipe and entity and entity.set_recipe then
    entity.set_recipe(recipe)
  end
  return json({ placed = entity ~= nil })
end

-- Lab with the joined player: open, build from the cursor inside the slot, commit.
function api.lab_open_player(definition_id)
  local player = game.players[1]
  local ok, err = lab.open(player, definition_id)
  return json({ ok = ok, error = err })
end

function api.lab_build_from_cursor(definition_id, name, x, y, direction)
  local player = game.players[1]
  local slot = storage.lb.lab.slots[definition_id]
  player.clear_cursor()
  player.cursor_stack.set_stack({ name = name, count = 1 })
  player.build_from_cursor({
    position = { x = slot.x + x, y = slot.y + y },
    direction = direction or defines.direction.north,
  })
  player.clear_cursor()
  local found = game.surfaces["living-blueprints-lab"].find_entities_filtered({
    name = name, position = { x = slot.x + x, y = slot.y + y }, radius = 0.5,
  })
  return json({ placed = #found > 0 })
end

-- The joined player builds `name` from the hand at a point of a design's editing area (local to its slot), standing next to it so that it is in
-- reach. Gives the player and the point.
local function build_by_hand(definition_id, name, x, y)
  local player = game.players[1]
  local slot = storage.lb.lab.slots[definition_id]
  local position = { x = slot.x + x, y = slot.y + y }
  player.teleport({ x = position.x - 2, y = position.y }, game.surfaces["living-blueprints-lab"])
  player.clear_cursor()
  player.cursor_stack.set_stack({ name = name, count = 1 })
  player.build_from_cursor({ position = position, direction = defines.direction.north })
  player.clear_cursor()
  return player, position
end

-- Places a building at a local point past the outline, standing next to it so the player can reach.
function api.lab_build_beyond(definition_id, name, x, y)
  local _, position = build_by_hand(definition_id, name, x, y)
  local found = game.surfaces["living-blueprints-lab"].find_entities_filtered({
    name = name, position = position, radius = 0.5,
  })
  return json({ placed = #found > 0 })
end

-- (for tests) the boxes drawn around the designs inside the first player's edit, relative to the edit's corner.
function api.lab_child_boxes()
  local open = storage.lb.lab and storage.lb.lab.open and storage.lb.lab.open[1]
  local origin = open and open.origin or { x = 0, y = 0 }
  local out = {}
  for _, box in ipairs(lab.child_boxes_now(1)) do
    out[#out + 1] = { name = box.name, left = box.left - origin.x, top = box.top - origin.y, link = box.link, pending = box.pending }
  end
  return json(out)
end

-- (for tests) the newest step of the player's undo queue as if it were undone (the game's undo cannot be pressed from a script): what the mod
-- does then (see nesting.undone). Returns how many blueprints inside went, and the tags the step had.
function api.undo_top_as_undone()
  local player = game.players[1]
  local stack = player.undo_redo_stack
  if stack.get_undo_item_count() == 0 then
    return json({ gone = 0, tagged = false })
  end
  local actions = stack.get_undo_item(1)
  local tagged = false
  for index, action in ipairs(actions) do
    action.tags = { ["lb-links"] = stack.get_undo_tag(1, index, "lb-links") }
    tagged = tagged or action.tags["lb-links"] ~= nil
  end
  return json({ gone = nesting.undone(player, actions), tagged = tagged })
end

function api.lab_place_child(parent_id, child_id, x, y, flip_horizontal)
  local player = game.players[1]
  local slot = storage.lb.lab.slots[parent_id]
  local position = { x = slot.x + x, y = slot.y + y }
  player.teleport({ x = position.x - 2, y = position.y }, game.surfaces["living-blueprints-lab"])
  console.dispatch("lb-give", player, child_id)
  -- (flipped, as a player flips the blueprint in the hand: the pre-build event that tells the editing area so only comes from real input)
  if flip_horizontal then
    lab.pre_build({ player_index = player.index, position = position, direction = 0, tick = game.tick, flip_horizontal = true }, true)
  end
  player.build_from_cursor({ position = position, direction = defines.direction.north, flip_horizontal = flip_horizontal or nil })
  player.clear_cursor()
  return json({ pending = lab.pending_link_count(player) })
end

-- Pending child links of the real player's open edit.
function api.lab_pending_now()
  local positions = {}
  for _, link in ipairs(lab.pending_links(game.players[1])) do
    positions[#positions + 1] = { x = link.position.x, y = link.position.y, rotation = link.rotation, mirror = link.mirror or false }
  end
  return json({ pending = lab.pending_link_count(game.players[1]), positions = positions })
end

-- Builds a ghost from the hand (an item chosen in the picker), as a player does; the editing area makes it real.
function api.lab_build_ghost(definition_id, name, x, y)
  local player = game.players[1]
  local slot = storage.lb.lab.slots[definition_id]
  player.clear_cursor()
  player.cursor_ghost = name
  player.build_from_cursor({ position = { x = slot.x + x, y = slot.y + y }, direction = defines.direction.north })
  player.clear_cursor()
  return json({})
end

function api.lab_build_by_hand(parent_id, name, x, y)
  local player = build_by_hand(parent_id, name, x, y)
  return json({ pending = lab.pending_link_count(player) })
end

-- Clears the mod's saved designs, placements, editing slots and windows, and the editing ground's
-- contents, so one test session can run each suite from the same clean state.
function api.reset_all()
  -- Any edit still open is ended first, so its items and character go back to the player.
  for index in pairs((storage.lb.lab or {}).open or {}) do
    lab.abandon(index)
  end
  for _, player in pairs(game.players) do
    for _, child in pairs(player.gui.screen.children) do
      if string.sub(child.name, 1, 3) == "lb-" then
        child.destroy()
      end
    end
  end
  for _, object in pairs(map.all_drawings()) do
    if object.valid then
      object.destroy()
    end
  end
  storage.lb.definitions = {}
  storage.lb.mirrors = {}
  storage.lb.id_counter = 0
  storage.lb.versions, storage.lb.versions_cost, storage.lb.versions_budget = nil, nil, nil
  -- (the ids are given out again: what was worked out from the old designs must not be taken for the new ones)
  storage.lb.library_epoch = (storage.lb.library_epoch or 0) + 1
  storage.lb.library_reset = storage.lb.library_epoch
  storage.lb.map_boxes = nil
  storage.lb.element_counter = 0
  storage.lb.next_instance = nil
  storage.lb.instances = nil
  storage.lb.detached = {}
  storage.lb.pending = nil
  storage.lb.render = nil
  storage.lb.render_by = {}
  storage.lb.drawn_amber = nil
  storage.lb.drawn_box = nil
  storage.lb.sweep_changed_ids = nil
  storage.lb.lab = nil
  storage.lb.lab_pending = {}
  storage.lb.overlay = {}
  storage.lb.panel, storage.lb.top, storage.lb.stack, storage.lb.tabs, storage.lb.filter = nil, nil, nil, nil, nil
  -- (the windows' own state: a test game reused from an earlier run kept its folder and search in the list, and the visual merge's, and the
  -- next run's checks then met that run's leftovers)
  for _, key in ipairs({ "design_view", "nav", "merge", "merge_part", "merge_part_alt", "merge_part_location", "next_conflict", "folder_pick",
    "design_pick", "info_closed", "reopen_main", "folders", "folder_meta" }) do
    storage.lb[key] = nil
  end
  storage.lb.placed = {}
  storage.lb.sweep = nil
  storage.lb.sweep_background = nil
  storage.lb.sweep_changed = nil
  storage.lb.suppress_tracking = false
  -- (and what was cleared made again as a new game has it, see runtime/base/store.lua)
  store.ensure()
  local lab_surface = game.surfaces["living-blueprints-lab"]
  if lab_surface then
    for _, entity in pairs(lab_surface.find_entities_filtered({ name = "lb-floor-ore", invert = true })) do
      if entity.valid and entity.type ~= "character" then
        supply.destroy_part(entity)
      end
    end
  end
  return json({ reset = true })
end

-- Fills the real player's main inventory with plates, so nothing more can be picked up.
function api.fill_inventory()
  local inventory = game.players[1].get_main_inventory()
  for index = 1, #inventory do
    inventory[index].set_stack({ name = "iron-plate", count = 100 })
  end
  return json({ filled = #inventory })
end

-- Cancels the real player's open edit, as the Cancel button does.
function api.discard_player()
  local ok, err = lab.discard(game.players[1])
  return json({ ok = ok, error = err })
end

-- How many loose item stacks lie within a radius of a point, on the named surface (default: the main one).
function api.ground_items(x, y, radius, surface_name)
  local found = game.surfaces[surface_name or "nauvis"].find_entities_filtered({
    type = "item-entity",
    position = { x = x, y = y },
    radius = radius,
  })
  return json({ count = #found })
end

-- How many outline objects the real player's open editing session holds (0 when closed).
function api.lab_edge_count()
  local session = storage.lb.lab and storage.lb.lab.open[game.players[1].index]
  local count = session and #session.edge or 0
  return json({ edges = count })
end

-- Looks around from a point with the real player's camera, as "Go to placement" does.
function api.remote_view_player(x, y)
  local player = game.players[1]
  player.set_controller({ type = defines.controllers.remote, position = { x = x, y = y }, surface = player.surface })
  return json({ controller = player.controller_type })
end

-- The real player's controller type (1 = character, 2 = remote view with camera).
function api.controller_player()
  local characters = 0
  for _, surface in pairs(game.surfaces) do
    characters = characters + #surface.find_entities_filtered({ type = "character" })
  end
  return json({ controller = game.players[1].controller_type, characters = characters,
    has_character = game.players[1].character ~= nil })
end

-- The real player's zoom (smaller is further out).
function api.zoom_player()
  return json({ zoom = game.players[1].zoom })
end

-- Sets what the metadata panel holds for the joined player's open design, as typing in it would.
function api.lab_meta(name, description, icons)
  local player = game.players[1]
  if name ~= nil then lab.set_meta(player, "name", name) end
  if description ~= nil then lab.set_meta(player, "description", description) end
  if icons ~= nil then
    -- Given as "type:name,type:name", since the test channel passes only plain values.
    local list = {}
    for kind, icon_name in string.gmatch(icons, "([%w%-]+):([%w%-]+)") do
      list[#list + 1] = { type = kind, name = icon_name }
    end
    lab.set_meta(player, "icons", list)
  end
  return json({ changes = lab.has_changes(player) })
end

-- (for tests) the first asteroid collector of the editing area stocked `turns` times, taken empty after each: the kinds of chunks it was given.
function api.collector_turns(turns)
  local collector = game.surfaces["living-blueprints-lab"].find_entities_filtered({ name = "asteroid-collector", limit = 1 })[1]
  local seen, list = {}, {}
  local output = collector.get_inventory(defines.inventory.asteroid_collector_output)
  for _ = 1, turns do
    output.clear()
    supply.stock_collector(collector)
    for _, item in ipairs(output.get_contents()) do
      if not seen[item.name] then
        seen[item.name] = true
        list[#list + 1] = item.name
      end
    end
  end
  table.sort(list)
  return json(list)
end

-- (for tests) puts a blueprint in the first player's hand and clicks with it at an offset from the edit's corner, as the build key does in the
-- editing area of a design for a platform: whether the game would have built it, and whether it was built forced. `kind`: "collector" (an
-- asteroid collector and a chest), "hub" (a platform's hub and a chest).
function api.click_blueprint(kind, dx, dy)
  local player = game.players[1]
  local open = lab.open_for(player) and storage.lb.lab.open[1]
  player.clear_cursor()
  local stack = player.cursor_stack
  stack.set_stack({ name = "blueprint", count = 1 })
  if kind == "hub" then
    stack.set_blueprint_entities({ { entity_number = 1, name = "space-platform-hub", position = { x = 0, y = 0 } },
      { entity_number = 2, name = "wooden-chest", position = { x = 6.5, y = 0.5 } } })
  else
    stack.set_blueprint_entities({ { entity_number = 1, name = "asteroid-collector", position = { x = 0.5, y = 0.5 } },
      { entity_number = 2, name = "wooden-chest", position = { x = 0.5, y = 4.5 } } })
  end
  local position = { x = open.origin.x + dx, y = open.origin.y + dy }
  local native = player.can_build_from_cursor({ position = position })
  -- (and what building it at the hub says, when that fails)
  local ok_hub, hub_error = true, nil
  if kind == "hub" then
    ok_hub, hub_error = pcall(lab.paste_on_hub, player, 0)
    player.clear_cursor()
    return json({ native = native, forced = ok_hub and hub_error or false, error = not ok_hub and tostring(hub_error) or nil })
  end
  local forced = lab.force_paste(player, position, 0)
  player.clear_cursor()
  return json({ native = native, forced = forced })
end

-- (for tests) what a copy in the editing area makes of the stand-in for a platform's hub: the names in the blueprint.
function api.copy_hub_blueprint()
  local inventory = game.create_inventory(1)
  local stack = inventory[1]
  stack.set_stack({ name = "blueprint", count = 1 })
  stack.set_blueprint_entities({ { entity_number = 1, name = "lb-platform-hub", position = { x = 0, y = 0 } },
    { entity_number = 2, name = "wooden-chest", position = { x = 6.5, y = 0.5 } } })
  lab.real_hub_in(stack)
  local names = {}
  for _, entity in pairs(stack.get_blueprint_entities() or {}) do
    names[#names + 1] = entity.name
  end
  inventory.destroy()
  table.sort(names)
  return json(names)
end

-- (for tests) pastes a blueprint with a platform's hub into the first player's edit, as the hand would: what the editing area makes of the hub.
function api.paste_hub()
  local player = game.players[1]
  local inventory = game.create_inventory(1)
  local stack = inventory[1]
  stack.set_stack({ name = "blueprint", count = 1 })
  stack.set_blueprint_entities({ { entity_number = 1, name = "space-platform-hub", position = { x = 0, y = 0 } },
    { entity_number = 2, name = "wooden-chest", position = { x = 6.5, y = 0.5 } } })
  local made = lab.paste_hub(player, stack)
  inventory.destroy()
  return json({ made = made and made.valid and made.name or false })
end

-- (for tests) the name and icons the open design has in the editing panel now, and whether the name was made from what it makes.
function api.lab_meta_now()
  local meta = lab.meta(game.players[1]) or {}
  return json({ name = meta.name, icons = meta.icons or {}, auto = meta.auto_name or false })
end

-- The side of the open design's editing area, in tiles.
function api.lab_area_size()
  local _, area = lab.editing_area(game.players[1])
  return json({ size = area and (area.right_bottom.x - area.left_top.x) or 0 })
end

-- How many child links the open design has: saved ones still in it, and ones waiting to be saved; and the detach button
-- the editing area draws for the first box (its tags), as a click on it would carry them.
function api.lab_contains()
  local player = game.players[1]
  local detach
  for _, button in ipairs(storage.lb.lab_buttons and storage.lb.lab_buttons[1] or {}) do
    if button.action == "lb-child-detach" and button.tags.members then
      detach = button.tags
    end
  end
  return json({ saved = #lab.live_children(player), pending = #lab.pending_links(player), detach = detach })
end

-- (for tests) the middle of the first button of an action drawn in the editor, or nothing.
function api.lab_button(action)
  for _, button in ipairs(storage.lb.lab_buttons and storage.lb.lab_buttons[1] or {}) do
    if button.action == action then
      return json({ x = (button.left + button.right) / 2, y = (button.top + button.bottom) / 2 })
    end
  end
  return json({})
end

-- (for tests) moves a window of the mod on the screen, as dragging it does.
function api.move_window(name, x, y)
  local frame = game.players[1].gui.screen[name]
  if frame then
    frame.location = { x = x == "right" and game.players[1].display_resolution.width - 50 or x, y = y }
  end
  return json({ moved = frame ~= nil })
end

-- Types a group into the open design's panel, as the player does.
function api.lab_set_group(text)
  lab.set_meta(game.players[1], "group", text)
  return json({ changes = lab.has_changes(game.players[1]) })
end

-- Whether the open design differs from the stored one.
function api.lab_changes()
  local changes, why, detail = lab.has_changes(game.players[1])
  -- (`for_placements`: whether the changes touch what is placed, which a change of name, description, folder or icon does not)
  return json({ changes = changes, why = why, detail = detail, for_placements = lab.has_changes(game.players[1], true) })
end

-- Test stand-in for typing in the grid fields and ticking the box.
function api.lab_snap(x, y, absolute)
  lab.set_meta(game.players[1], "snap", { x = x, y = y, absolute = absolute })
  return json({ changes = lab.has_changes(game.players[1]) })
end

-- What the editing area shows of snapping: the box around the parts, the snap settings, how many objects the grid is drawn with and the actions of its
-- buttons. `refresh` works the drawing out now (it is otherwise redrawn on the timer).
function api.lab_snap_state(refresh)
  local player = game.players[1]
  if refresh then
    lab.update_outlines()
  end
  local open = storage.lb.lab.open[player.index]
  local box = open and lab.footprint(open)
  local actions, places = {}, {}
  for _, button in ipairs(storage.lb.snap_buttons and storage.lb.snap_buttons[player.index] or {}) do
    actions[#actions + 1] = button.action
    places[#places + 1] = { action = button.action, axis = button.tags and button.tags.axis, delta = button.tags and button.tags.delta,
      left = button.left - open.origin.x, top = button.top - open.origin.y }
  end
  -- (the ghost copies are the ghosts among what the grid made)
  local ghosts = 0
  for _, object in ipairs(open and open.snap_draw or {}) do
    if object.valid and object.object_name == "LuaEntity" and object.type == "entity-ghost" then
      ghosts = ghosts + 1
    end
  end
  return json({ box = box and { left = box.left - open.origin.x, top = box.top - open.origin.y, right = box.right - open.origin.x,
    bottom = box.bottom - open.origin.y } or nil, snap = open and open.meta and open.meta.snap, objects = open and open.snap_draw and #open.snap_draw or 0,
    actions = actions, buttons = places, ghosts = ghosts })
end

-- A blueprint of the whole editing area, as the player's blueprint tool makes it there (with what on_player_setup_blueprint does to it): how many
-- parts it had, how many ghost copies of the snapping grid were taken out, and how many are left (for tests).
function api.lab_copy_area()
  local player = game.players[1]
  local lab_surface, area = lab.editing_area(player)
  local inventory = game.create_inventory(1)
  inventory[1].set_stack({ name = "blueprint", count = 1 })
  local mapping = inventory[1].create_blueprint({ surface = lab_surface, force = player.force, area = area })
  local before = inventory[1].is_blueprint_setup() and #inventory[1].get_blueprint_entities() or 0
  local removed = world.strip_preview(inventory[1], mapping)
  local after = inventory[1].is_blueprint_setup() and #inventory[1].get_blueprint_entities() or 0
  inventory.destroy()
  return json({ before = before, removed = removed, after = after, friend = game.forces["lb-preview"] ~= nil and player.force.get_friend("lb-preview") })
end

-- A ghost copy of the snapping grid at a spot is built as the game builds one a player puts a building on: revived in place (the number of entities
-- stays the same), made the player's, and what on_built_entity does in the editing area (for tests).
function api.lab_build_on_ghost(x, y)
  local player = game.players[1]
  local ghost = game.surfaces["living-blueprints-lab"].find_entities_filtered({ position = { x, y }, radius = 0.2, type = "entity-ghost", force = "lb-preview" })[1]
  if not ghost then
    return json({ built = false })
  end
  local _, entity = ghost.revive({ raise_revive = false })
  if entity then
    entity.force = player.force
    lab.note_built(player)
  end
  return json({ built = entity ~= nil })
end

-- Presses a button of the grid (the way a click on it in the editing area does).
function api.lab_snap_press(action, axis, delta, x, y)
  gui.click(game.players[1], { name = action, tags = { axis = axis, delta = delta, x = x, y = y }, valid = true })
  return json({ ok = true })
end

-- Sets the snapping of a stored design (what the editing panel saves) and builds the blueprint the mod keeps of it at a position of the surface the way
-- the game does, to see where the parts really land. Returns the positions of what was built (and takes it away again).
function api.snap_set(definition_id, snap)
  library.set_meta(definition_id, { snap = snap or false })
  return json({ ok = true, mirror = (function() local stack = library.stack(definition_id) local grid = stack and stack.blueprint_snap_to_grid
    return grid and { x = grid.x, y = grid.y } end)() })
end

function api.mirror_snap(definition_id)
  local stack = library.stack(definition_id)
  local grid = stack and stack.valid_for_read and stack.blueprint_snap_to_grid
  return json({ x = grid and grid.x, y = grid and grid.y, absolute = stack and stack.blueprint_absolute_snapping })
end

-- Test stand-in for Shift and a direction on a held blueprint with absolute snapping: the game moves its grid by a tile, then the mod's handler
-- runs (the custom input marks the player, the next tick takes the position).
function api.move_held_grid(dx, dy)
  local stack = game.players[1].cursor_stack
  local grid, rel = stack.blueprint_snap_to_grid, stack.blueprint_position_relative_to_grid
  stack.blueprint_position_relative_to_grid = { x = (rel.x + dx) % grid.x, y = (rel.y + dy) % grid.y }
  storage.lb.grid_moved = storage.lb.grid_moved or {}
  storage.lb.grid_moved[1] = true
  local after = stack.blueprint_position_relative_to_grid
  return json({ x = after.x, y = after.y })
end

-- Test stand-in for the blueprint dialog: the cursor blueprint gets a new label, description and icon.
function api.native_edit(label, description, icon_name)
  local stack = game.players[1].cursor_stack
  stack.label = label
  stack.blueprint_description = description
  stack.preview_icons = { { index = 1, signal = { type = "item", name = icon_name } } }
  return json({ taken = library.take_native_settings(game.players[1]) })
end

-- How many tiles a design holds, and how many its blueprint carries.
function api.tile_counts(definition_id)
  local definition = library.read(definition_id)
  local stack = library.stack(definition_id)
  local carried = stack and stack.valid_for_read and #(stack.get_blueprint_tiles() or {}) or 0
  return json({ stored = #(definition and definition.tiles or {}), carried = carried })
end

-- What a design's blueprint carries: label, description and icons.
function api.mirror_meta(definition_id)
  local stack = library.stack(definition_id)
  if not (stack and stack.valid_for_read) then
    return json({})
  end
  local icons = {}
  for _, icon in ipairs(stack.preview_icons or {}) do
    icons[#icons + 1] = icon.signal.name
  end
  return json({ label = stack.label, description = stack.blueprint_description, icons = icons })
end

-- Draws the metadata panel again for the joined player, as after any change that rebuilds it.
function api.rebuild_banner()
  gui.build_banner(game.players[1])
  return json({ ok = true })
end

-- The check that drops a child whose parts are all gone, as the timer makes it.
function api.lab_prune()
  return json({ dropped = lab.prune_links(game.players[1]) })
end

function api.lab_commit_player()
  local summary, err = lab.commit(game.players[1])
  if not summary then
    return json({ error = err })
  end
  return json(summary)
end

function api.lab_commit()
  local summary, err = lab.commit(stand_in_player())
  if not summary then
    return json({ error = err })
  end
  return json(summary)
end

-- A player with a character to build with (a test starts from one). (A design is open: the player is the editor, and the character is put away
-- until it is closed. Making another one here left a stray character in the world for each suite that started with a design still open.)
local function ensure_character(player)
  if not player.character and lab.open_for(player) then
    return json({ character = true, stored = true })
  end
  -- (looking through the remote view, as a test that opened an edit from the map is left after it: back to the character, to build with)
  if player.character and player.controller_type == defines.controllers.remote and not lab.open_for(player) then
    player.set_controller({ type = defines.controllers.character, character = player.character })
  end
  if not player.character then
    if player.controller_type ~= defines.controllers.god then
      player.set_controller({ type = defines.controllers.god })
    end
    player.create_character()
  end
  return json({ character = player.character ~= nil })
end

-- Player-path tests: give the joined player the blueprint, then place it from the cursor.
function api.ensure_character()
  return ensure_character(game.players[1])
end

function api.give(definition_id)
  local player = game.players[1]
  console.dispatch("lb-give", player, definition_id)
  return json({ cursor = player.cursor_stack.valid_for_read and player.cursor_stack.name or nil })
end

-- The pre-build event only comes from real input, so tests feed the same event to the handler.
function api.pre_build(x, y, direction)
  lab.pre_build({ player_index = 1, position = { x = x, y = y }, direction = direction or 0 })
  return json({ ok = true })
end

-- (`build_mode`: "forced" as with Shift, ghosts where something is in the way; "superforced" as with Ctrl+Shift)
function api.place_from_cursor(x, y, direction, flip_horizontal, flip_vertical, build_mode)
  local player = game.players[1]
  -- The pre-build event only comes from real input, so it is fed to the handlers here.
  local event = { player_index = 1, position = { x = x, y = y }, direction = direction or 0, tick = game.tick,
    flip_horizontal = flip_horizontal or false, flip_vertical = flip_vertical or false }
  adopt.begin(event)
  -- What a pasted part carries is noted as in the real event; the direct builds stay out (the test builds them itself).
  lab.pre_build(event, true)
  local built = player.build_from_cursor({
    position = { x = x, y = y },
    direction = direction or defines.direction.north,
    flip_horizontal = flip_horizontal or nil,
    flip_vertical = flip_vertical or nil,
    build_mode = build_mode and defines.build_mode[build_mode] or nil,
  })
  return json({ built = built })
end

-- (for tests) the problems at the bottom of the given machines' shortfalls: { { kind, item, lost, count } }, the biggest first.
function api.root_causes(machines)
  local causes = root_cause.resolve(machines)
  local list = {}
  for _, cause in ipairs(causes) do
    list[#list + 1] = { kind = cause.kind, item = cause.item, lost = cause.lost, count = cause.count }
  end
  return json(list)
end

function api.flow_last_report()
  local lab_state = storage.lb.lab
  local state = lab_state and lab_state.open and lab_state.open[1]
  local report = state and state.flow_report or {}
  if state and state.flow_failed then
    report.failed = state.flow_failed
  end
  if state then
    report.debug = { job = state.flow_job ~= nil, last = state.flow_last, count = state.flow_count, wait = state.flow_wait, tick = game.tick, stale = state.flow_stale, cache_hits = state.flow_cache_hits, cached = #(state.flow_cache or {}),
      parts = state.flow_last_parts, units = state.flow_last_units, provisional = state.flow_provisional_tick, done = state.flow_done and state.flow_done.tick }
  end
  return json(report)
end

-- (for measuring the flow progress bar) starts the log of its steps, or returns it.
function api.progress_log(start)
  if start then
    storage.lb.progress_log = {}
    return json({ started = true })
  end
  return json(storage.lb.progress_log or {})
end

function api.flow_refresh_now()
  local ok, err = pcall(lab.refresh_flow, game.players[1])
  return json({ ok = ok, error = not ok and tostring(err) or nil })
end

function api.pending_link_ids()
  local ids = {}
  for _, link in ipairs(lab.pending_links(game.players[1])) do
    ids[#ids + 1] = link.id
  end
  return json(ids)
end

-- Places the plain blueprint `text` with the game's own parameters filled in: the hand holds it with its stand-ins when the build begins, and what
-- is built is `chosen`, as the game does once its window of choices is confirmed.
function api.place_chosen(text, chosen, x, y, direction)
  local player = game.players[1]
  player.clear_cursor()
  player.cursor_stack.set_stack({ name = "blueprint" })
  player.cursor_stack.import_stack(text)
  local event = { player_index = 1, position = { x = x, y = y }, direction = direction or 0, tick = game.tick,
    flip_horizontal = false, flip_vertical = false }
  adopt.begin(event)
  local in_lab = player.surface.name == lab.surface_name()
  local direct = lab.pre_build(event, not in_lab)
  -- (built from the item, not from the hand: that raises the pre-build event once more, with the choices already in the hand)
  player.cursor_stack.import_stack(chosen)
  for _, entity in ipairs(in_lab and direct or {}) do
    adopt.note({ player_index = 1, entity = entity, tick = game.tick })
  end
  for _, ghost in ipairs(player.cursor_stack.build_blueprint({ surface = player.surface, force = player.force, position = { x = x, y = y },
    direction = direction or 0, build_mode = defines.build_mode.normal, player_index = 1 }) or {}) do
    if ghost.valid then
      adopt.note({ player_index = 1, entity = ghost, tick = game.tick })
      if in_lab then
        lab.note_paste_ghost(ghost, game.tick, 1)
        lab.realise(1, ghost)
      end
    end
  end
  player.clear_cursor()
  return json({ ok = true })
end

function api.paste_held(x, y)
  local player = game.players[1]
  local event = { player_index = 1, position = { x = x, y = y }, direction = 0, tick = game.tick }
  adopt.begin(event)
  for _, entity in ipairs(lab.pre_build(event)) do
    adopt.note({ player_index = 1, entity = entity, tick = game.tick })
  end
  local built = player.cursor_stack.build_blueprint({ surface = player.surface, force = player.force, position = { x = x, y = y },
    direction = defines.direction.north, build_mode = defines.build_mode.normal, player_index = 1 })
  -- (a script's build raises another event than the player's: what the player's does for each ghost is done here)
  for _, ghost in ipairs(built or {}) do
    if ghost.valid then
      adopt.note({ player_index = 1, entity = ghost, tick = game.tick })
      local ghost_tags = ghost.tags
      if ghost_tags and ghost_tags.lb_def then
        nesting.note_lab_placement(1, ghost_tags, ghost, game.tick)
      end
      lab.note_paste_ghost(ghost, game.tick, game.players[1].index)
      lab.realise(1, ghost)
    end
  end
  return json({ ghosts = built and #built or 0 })
end

-- UX tests: links, lab state, naming, creating from an area, and the selection tool.
function api.links(definition_id)
  local definition = library.read(definition_id)
  if not definition then
    return json({ error = "unknown definition" })
  end
  local list = {}
  for link_id, link in pairs(definition.children or {}) do
    list[#list + 1] = { id = link_id, definition = link.definition, position = link.position, loop = link.loop,
      params = link.params, when = link.when, design_param = link.design_param }
  end
  return json({ name = definition.name, links = list })
end

-- Entities in a design's lab slot, positioned relative to the slot origin.
function api.lab_entities(definition_id, whole)
  local origin = lab.origin_of(definition_id)
  local list = {}
  -- (with `whole`, the whole editing area: the parts of a platform's design lie around its hub, at the corner)
  local lead = whole and 130 or 0.5
  for _, entity in pairs(game.surfaces["living-blueprints-lab"].find_entities_filtered({
    area = { left_top = { x = origin.x - lead, y = origin.y - lead },
             right_bottom = { x = origin.x + 140, y = origin.y + 140 } },
    type = "resource", invert = true, -- (nor the hidden ore under the floor, see supply.FLOOR_ORE)
  })) do
    -- (the entities under the buttons are no part of what is built, nor the ghost copies around the design that show its grid)
    if entity.type ~= "character" and entity.name:sub(1, 7) ~= "lb-hit-" and entity.force.name ~= "lb-preview" then
      local is_ghost = entity.type == "entity-ghost"
      local recipe = not is_ghost and entity.type == "assembling-machine" and entity.get_recipe()
      list[#list + 1] = { name = is_ghost and entity.ghost_name or entity.name, x = entity.position.x - origin.x,
        y = entity.position.y - origin.y, ghost = is_ghost, recipe = recipe and recipe.name or nil }
    end
  end
  return json(list)
end

function api.lab_origin(definition_id)
  return json(lab.origin_of(definition_id))
end

-- For tests: the edits that have a design inside draw its parts again, as after the design was saved.
function api.refresh_containers(definition_id)
  lab.refresh_containers(definition_id)
  return json({ ok = true })
end

function api.lab_state()
  return json({ open = lab.open_for(game.players[1]) or false })
end

-- (for tests) how a name with icons is measured and shortened (see library/richname.lua), and whether the editing panel's name field has the icon button.
function api.richname_probe(name, limit)
  local field
  for _, child in pairs(game.players[1].gui.screen.children) do
    local function find(element)
      if element.name == "lb-meta-name" then
        return element
      end
      for _, inner in pairs(element.children) do
        local found = find(inner)
        if found then
          return found
        end
      end
    end
    field = field or find(child)
  end
  return json({ width = richname.width(name), short = richname.shorten(name, limit), field_icons = field and field.icon_selector or false })
end

function api.design_meta(definition_id, group, description)
  library.set_meta(definition_id, { group = group, description = description })
  return json({ ok = true })
end

function api.rename(definition_id, name)
  return json({ renamed = library.rename(definition_id, name) })
end

-- Creates a design from an area, the way the capture dialog does.
function api.create_design(name, x1, y1, x2, y2)
  local id = library.next_id()
  local area = {
    left_top = { x = math.min(x1, x2), y = math.min(y1, y2) },
    right_bottom = { x = math.max(x1, x2), y = math.max(y1, y2) },
  }
  lab.capture(game.surfaces.nauvis, game.forces.player, id, name, area)
  return json({ id = id })
end

-- Whether the ground of the editing area a new design takes is ready (see lab.prepare_next_slot).
function api.lab_next_slot_ready()
  return json({ ready = lab.next_slot_ready() })
end

-- Drives the selection tool's handlers as the player's selection would.
function api.tool(kind, x1, y1, x2, y2)
  local area = {
    left_top = { x = math.min(x1, x2), y = math.min(y1, y2) },
    right_bottom = { x = math.max(x1, x2), y = math.max(y1, y2) },
  }
  if kind == "select" then
    tool.select(game.players[1], area)
  else
    tool.alt_select(game.players[1], area)
  end
  local player = game.players[1]
  return json({ panel = player.gui.screen["lb-panel"] ~= nil, capture = false, editing = lab.open_for(player) and true or false })
end

-- Nested definitions.
function api.create_definition(definition_id)
  library.create(definition_id, definition_id)
  return json({ id = definition_id })
end

function api.link(parent_id, child_id, x, y, rotation)
  local summary, info = nesting.link(parent_id, child_id, x, y, rotation)
  if not summary then
    return json({ error = info })
  end
  return json({ link = info, summary = summary })
end

function api.unlink(parent_id, link_id)
  local summary, err = nesting.unlink(parent_id, link_id)
  if not summary then
    return json({ error = err })
  end
  return json({ summary = summary })
end

-- Parameters (see runtime/placements/parametrize.lua). `spec` holds params (a list), bindings (by element id) and links (a patch of
-- fields for each link of the design); what it names replaces what the design had.
function api.params_define(definition_id, spec)
  local definition = library.read(definition_id)
  if not definition then
    return json({ error = "unknown definition" })
  end
  if spec.params then
    definition.params = spec.params
  end
  if spec.bindings then
    definition.bindings = spec.bindings
  end
  for link_id, patch in pairs(spec.links or {}) do
    for key, value in pairs(patch) do
      definition.children[link_id][key] = value
    end
  end
  definition.version = definition.version + 1
  library.write(definition)
  local summary = sync.definition_changed(definition_id)
  map.refresh()
  return json({ instances = summary.instances, conflicts = summary.conflicts })
end

function api.params_set(instance_id, changes)
  local conflicts, reason = parametrize.set(instance_id, changes)
  return json({ conflicts = conflicts, error = reason })
end

-- Copies (or, with `cut`, cuts) the parts in an area of the editing area into a blueprint in the hand, the way a player does it (the setup of
-- the blueprint is what the game raises as an event); the test pastes it. (`dx`, `dy` are not used: kept for the callers' argument order.)
function api.lab_cut_paste(definition_id, x1, y1, x2, y2, dx, dy, cut)
  local player = game.players[1]
  local origin = lab.origin_of(definition_id)
  local lab_surface = game.surfaces["living-blueprints-lab"]
  local area = { { origin.x + x1, origin.y + y1 }, { origin.x + x2, origin.y + y2 } }
  player.clear_cursor()
  player.cursor_stack.set_stack({ name = "blueprint" })
  local mapping = player.cursor_stack.create_blueprint({ surface = lab_surface, force = player.force, area = area })
  local tagged = lab.tag_copied_children(player, player.cursor_stack, mapping)
  if cut then
    for _, entity in pairs(mapping) do
      if entity.valid then
        entity.destroy()
      end
    end
  end
  player.cursor_stack_temporary = true
  return json({ tagged = tagged, parts = table_size(mapping) })
end

-- The open edit is named `name`: what the editing panel shows for it.
function api.banner_name(name)
  local player = game.players[1]
  local meta = lab.meta(player)
  meta.name = name
  if storage.lb.renaming_meta then
    storage.lb.renaming_meta[player.index] = nil
  end
  gui.build_banner(player)
  local shown = {}
  local function walk(element)
    if element.type == "label" and type(element.caption) == "string" then
      shown[#shown + 1] = element.caption
    end
    for _, child in pairs(element.children) do
      walk(child)
    end
  end
  walk(player.gui.screen["lb-banner"])
  return json({ labels = shown })
end

-- The parameter markers of the open edit: { texts = names drawn, tinted = parts tinted }.
function api.param_markers()
  return json(lab.marker_summary(game.players[1]))
end

-- The parameters window goes to a parameter (as a click on its name in the list does).
function api.params_detail(id)
  gui.show_params_detail(game.players[1], { kind = "param", id = id })
  return json({ ok = true })
end

-- The parameters window: open, and whether it is at a parameter (its id) and how many parts are framed.
function api.params_window_state()
  local player = game.players[1]
  local open = storage.lb.lab.open[player.index]
  local detail = lab.open_for(player) and lab.session_ui(player).detail
  local framed = 0
  for _, object in ipairs(open and open.highlights or {}) do
    if object.valid then
      framed = framed + 1
    end
  end
  return json({ open = player.gui.screen["lb-params"] ~= nil, detail = detail and detail.id or "", framed = framed })
end

function api.lab_power(machines)
  local player = game.players[1]
  local lab_surface, area = lab.editing_area(player)
  local open = storage.lb.lab.open[player.index]
  -- (`machines`: the flow figures' machines to go by instead of the edit's, { name, x, y, crafts, max } each)
  local figures = lab.power_figures(lab_surface, area, machines or (open and open.flow_report and open.flow_report.machines))
  local generated = 0
  for _, generator in pairs(lab_surface.find_entities_filtered({ area = area, type = "generator" })) do
    generated = generated + (generator.energy_generated_last_tick or 0) * 60
  end
  figures.generated = generated
  return json(figures)
end

function api.lab_machine_powered(definition_id)
  local origin = lab.origin_of(definition_id)
  for _, entity in pairs(game.surfaces["living-blueprints-lab"].find_entities_filtered({ type = "assembling-machine",
      area = { { origin.x, origin.y }, { origin.x + 140, origin.y + 140 } } })) do
    if entity.status ~= defines.entity_status.no_power and entity.status ~= defines.entity_status.low_power then
      return json({ powered = true })
    end
  end
  return json({ powered = false })
end

-- Puts a power source by each group of poles that has none (what the editing area does when it opens and when poles are built).
function api.lab_ensure_power()
  return json({ placed = lab.ensure_power(game.players[1]) })
end

-- Empties the hand for good: what a tool put away would give back is forgotten too.
function api.clear_hand()
  storage.lb.hand_before = nil
  game.players[1].clear_cursor()
  return json({ empty = not game.players[1].cursor_stack.valid_for_read })
end

-- A runtime setting of the player, set by the mod (the owner of the setting), for tests.
function api.set_player_setting(name, value)
  settings.get_player_settings(game.players[1])[name] = { value = value }
  return json({ value = game.players[1].mod_settings[name].value })
end

function api.asks_values(definition_id)
  return json({ asks = library.asks_values(definition_id) })
end

-- What Ctrl+Z does for a removed design inside, and Alt+D over a part of one (the planner's order, handled as the game raises it).
function api.lab_undo_links()
  local player = game.players[1]
  local back = lab.undo_removed_links(player)
  if back > 0 then
    gui.build_banner(player)
  end
  return json({ back = back })
end

function api.lab_deconstruct_at(definition_id, x, y)
  local player = game.players[1]
  local origin = lab.origin_of(definition_id)
  local entity = game.surfaces["living-blueprints-lab"].find_entities_filtered({ position = { origin.x + x, origin.y + y }, radius = 0.5,
    type = "assembling-machine" })[1]
  if entity then
    entity.order_deconstruction(player.force, player)
  end
  return json({ ordered = entity ~= nil })
end

-- Opens the game's blueprint window on a design's blueprint and says whether the design's panel stands beside it.
function api.design_panel_open(definition_id)
  local player = game.players[1]
  console.dispatch("lb-give", player, definition_id)
  player.opened = player.cursor_stack
  local frame = player.gui.relative["lb-design-panel"]
  return json({ panel = frame ~= nil })
end

function api.design_panel_state()
  return json({ panel = game.players[1].gui.relative["lb-design-panel"] ~= nil })
end

-- The values a placement hands down that a design inside does not take.
function api.params_mismatches(instance_id)
  local instance = instances.get(instance_id)
  return json(instance and parametrize.mismatches(instance) or {})
end

-- What stands in the way of a placement: the codes, parts and blockers of its conflicts.
function api.instance_conflicts(instance_id)
  local instance = instances.get(instance_id)
  local list = {}
  for _, item in ipairs(instance and instance.conflicts or {}) do
    list[#list + 1] = { id = item.element_id, code = item.code, part = item.part, blocker = item.blocker, blocker_id = item.blocker_id,
      replaces = item.replaces, change = item.change,
      x = item.position and item.position.x, y = item.position and item.position.y }
  end
  return json(list)
end

-- The refresh that follows a change, and the index of what the tab shown holds before and after it (the same index: it was not built again).
function api.refresh_main_window()
  local function shown()
    local frame = game.players[1].gui.screen["lb-frame"]
    local tabs = frame and gui_shared.find_named(frame, "lb-tabs")[1]
    local content = tabs and tabs.tabs[tabs.selected_tab_index or 1].content
    local first = content and content.children[1]
    return first and first.index or nil
  end
  local before = shown()
  gui.refresh_open()
  return json({ before = before, after = shown() })
end

-- How many wires the blueprint of a design has, and how many of its poles have none (for tests).
function api.blueprint_wire_count(definition_id)
  local stack = library.stack(definition_id)
  local ends, bare = 0, 0
  for _, entity in ipairs(stack and stack.valid_for_read and stack.is_blueprint_setup() and stack.get_blueprint_entities() or {}) do
    ends = ends + #(entity.wires or {})
    if entity.name:find("pole") and #(entity.wires or {}) == 0 then
      bare = bare + 1
    end
  end
  return json({ wires = ends / 2, bare_poles = bare })
end

-- Every design with its name, parts, designs inside and parameters (for finding what an import made).
function api.designs_overview()
  local list = {}
  for id, definition in pairs(library.read_all()) do
    local parts = 0
    for _ in pairs(definition.elements) do
      parts = parts + 1
    end
    local links = 0
    for _ in pairs(definition.children or {}) do
      links = links + 1
    end
    local names = {}
    for _, param in ipairs(definition.params or {}) do
      names[#names + 1] = { id = param.id, name = param.name, type = param.type, default = param.default }
    end
    list[#list + 1] = { id = id, name = definition.name, parts = parts, links = links, params = names }
  end
  table.sort(list, function(a, b) return a.name < b.name end)
  return json(list)
end

function api.params_reset(instance_id)
  local conflicts, reason = parametrize.reset(instance_id)
  return json({ conflicts = conflicts, error = reason })
end

function api.params_state(instance_id)
  local instance = instances.get(instance_id)
  if not instance then
    return json({ error = "no such instance" })
  end
  local _, values = parametrize.values(instance)
  return json({ values = values, overrides = instance.params or {}, pending = next(instance.pending or {}) ~= nil })
end

-- Sets a recipe on a machine in a design's slot (the coordinates are the slot's own).
function api.set_lab_recipe(definition_id, x, y, recipe)
  local slot = storage.lb.lab.slots[definition_id]
  for _, entity in pairs(game.surfaces["living-blueprints-lab"].find_entities_filtered({
      position = { x = slot.x + x, y = slot.y + y }, radius = 0.5 })) do
    if entity.set_recipe then
      entity.set_recipe(recipe)
      return json({ ok = true })
    end
  end
  return json({ ok = false })
end

-- The parameters of the design the joined player is editing (see runtime/lab/params.lua), for tests.
function api.lab_param_add(kind, name)
  local param = lab.add_param(game.players[1], kind, name)
  return json({ id = param and param.id, name = param and param.name })
end

function api.lab_param_update(id, key, value)
  return json({ ok = lab.update_param(game.players[1], id, key, value) })
end

function api.lab_param_remove(id)
  return json({ ok = lab.remove_param(game.players[1], id) })
end

-- (for tests) opens the window of the part of a design at a place (in the coordinates of the design's own slot), as a click on it does: the
-- panel of its parameters comes beside it.
function api.lab_open_part(definition_id, x, y)
  local player = game.players[1]
  local slot = storage.lb.lab.slots[definition_id]
  local entity = player.surface.find_entities_filtered({ position = { slot.x + x, slot.y + y }, radius = 0.4 })[1]
  if not entity then
    return json({ ok = false })
  end
  player.opened = entity
  return json({ ok = player.opened == entity, panel = player.gui.relative["lb-part-params1"] ~= nil })
end

-- Binds the parts in a box (in the coordinates of the design's own slot) to a parameter, as the binding tool does.
function api.lab_bind(definition_id, id, x1, y1, x2, y2, condition, release)
  local player = game.players[1]
  local slot = storage.lb.lab.slots[definition_id]
  lab.arm_binding(player, id, condition)
  local done, skipped, chests = lab.bind_area(player, { left_top = { x = slot.x + x1, y = slot.y + y1 },
    right_bottom = { x = slot.x + x2, y = slot.y + y2 } }, release)
  player.clear_cursor()
  return json({ done = done, skipped = skipped, chests = chests and #chests or 0 })
end

-- (for tests) a part that is bound to parameters: its name and place.
function api.lab_bound_first()
  local open = storage.lb.lab.open[1]
  for _, entry in pairs(open and open.bound or {}) do
    if entry.entity.valid then
      local recipe = entry.entity.get_recipe and entry.entity.get_recipe()
      return json({ name = entry.entity.name, x = entry.entity.position.x, y = entry.entity.position.y, recipe = recipe and recipe.name })
    end
  end
  return json({})
end

-- (for tests) what the game does when Ctrl+Z takes back a removal: the part is built again (a new building), and the mod is told by the undo event.
function api.undo_rebuild(name, x, y, recipe)
  local player = game.players[1]
  local surface = game.surfaces["living-blueprints-lab"]
  local entity = surface.create_entity({ name = name, position = { x, y }, force = player.force })
  if entity and recipe then
    entity.set_recipe(recipe)
  end
  return json({ built = entity ~= nil, bound = lab.rebind_after_undo(player, { name = name, position = { x = x, y = y } }) })
end

function api.lab_params_state()
  local player = game.players[1]
  local open = storage.lb.lab.open[1]
  local bound = 0
  for _, entry in pairs(open and open.bound or {}) do
    if entry.entity.valid then
      bound = bound + 1
    end
  end
  local changed, why = lab.has_changes(player)
  return json({ params = lab.params(player), bound = bound, changes = changed, why = why })
end

-- Diagnostic: pending placements and the tags on entities in an area.
function api.debug_placement(x1, y1, x2, y2)
  local entities = {}
  for _, entity in pairs(game.surfaces.nauvis.find_entities(area_of(x1, y1, x2, y2))) do
    if entity.type ~= "character" then
      local ok, tags = pcall(function() return entity.tags end)
      entities[#entities + 1] = { name = entity.name, type = entity.type,
        x = entity.position.x, y = entity.position.y, direction = entity.direction,
        tags = ok and tags or nil }
    end
  end
  return json({ pending = storage.lb.pending or {}, entities = entities,
    suppress = storage.lb.suppress_tracking or false })
end

function api.instances()
  local list = {}
  for _, instance in ipairs(instances.sorted()) do
    list[#list + 1] = { id = instance.id, definition = instance.definition, anchor = instance.anchor,
      conflicts = #instance.conflicts }
  end
  return json(list)
end

-- GUI tests: inspect and click the joined player's interface.
-- Acts on an element of one of the mod's windows as the player would: `action` is click, text, confirm, elem, select, check
-- or slide; `nth` picks among elements of the same name (the cards of a list). Returns how many there are.
function api.gui_act(frame_name, element_name, action, value, nth)
  local player = game.players[1]
  -- (a panel beside one of the game's windows, too)
  local frame = player.gui.screen[frame_name] or player.gui.relative[frame_name]
  if not frame then
    return json({ error = "no window " .. frame_name })
  end
  local found = find_named(frame, element_name)
  local element = found[nth or 1]
  if not element then
    return json({ error = "no element " .. element_name, count = #found })
  end
  if action == "click" then
    gui.click(player, element)
  elseif action == "text" then
    element.text = value
    gui.params_text(player, element)
  elseif action == "confirm" then
    gui.confirmed(player, element)
  elseif action == "elem" then
    element.elem_value = value
    gui.params_elem(player, element)
  elseif action == "select" then
    element.selected_index = value
    if element.name == "lb-meta-surface" then
      gui.meta_surface_selected(player, element)
    else
      gui.params_selected(player, element)
    end
  elseif action == "check" then
    element.state = value
    if not gui.copies_checked(player, element) then
      gui.params_checked(player, element)
    end
  elseif action == "slide" or action == "drag" then
    element.slider_value = value
    gui.params_slider(player, element)
  end
  local shown, enabled
  pcall(function()
    enabled = element.enabled
    if element.type == "choose-elem-button" then
      shown = element.elem_value
    elseif element.type == "checkbox" then
      shown = element.state
    elseif element.type == "drop-down" then
      shown = element.selected_index
    elseif element.type == "slider" then
      shown = element.slider_value
    elseif element.type == "label" then
      shown = type(element.caption) == "table" and element.caption[1] or element.caption
    else
      shown = element.text
    end
  end)
  return json({ count = #found, value = shown, enabled = enabled })
end

-- How many placements of a design have the given value of a parameter now.
function api.params_count_with(definition_id, param_id, value)
  local n = 0
  for _, instance in ipairs(instances.of_definition(definition_id)) do
    local _, values = parametrize.values(instance)
    if values[param_id] == value then
      n = n + 1
    end
  end
  return json({ count = n, total = #instances.of_definition(definition_id) })
end

-- A window as a tree of what it is made of: type, name, style name, text and the style properties that set its size and
-- spacing (for tools/ui, which compares the mod's windows with the game's own).
local DUMP_PROPS = { "width", "height", "minimal_width", "maximal_width", "minimal_height", "maximal_height", "natural_width",
  "natural_height", "top_padding", "bottom_padding", "left_padding", "right_padding", "top_margin", "bottom_margin", "left_margin",
  "right_margin", "horizontal_spacing", "vertical_spacing", "horizontally_stretchable", "vertically_stretchable",
  "horizontal_align", "vertical_align", "font", "font_color", "single_line" }

local function dump_element(element)
  local node = { type = element.type, name = element.name ~= "" and element.name or nil }
  pcall(function() node.style = element.style.name end)
  pcall(function() node.visible = element.visible == false and false or nil end)
  pcall(function() node.enabled = element.enabled == false and false or nil end)
  pcall(function() node.direction = element.direction end)
  pcall(function() node.column_count = element.column_count end)
  pcall(function() node.size = { width = element.size.width, height = element.size.height } end)
  pcall(function()
    local caption = element.caption
    if caption ~= nil and caption ~= "" then
      node.caption = caption
    end
  end)
  pcall(function()
    if element.tooltip ~= nil and element.tooltip ~= "" then
      node.tooltip = element.tooltip
    end
  end)
  pcall(function() node.sprite = element.sprite ~= "" and element.sprite or nil end)
  pcall(function() node.elem_type = element.elem_type end)
  local props = {}
  for _, key in ipairs(DUMP_PROPS) do
    local ok, value = pcall(function() return element.style[key] end)
    if ok and value ~= nil and value ~= 0 and value ~= false then
      props[key] = value
    end
  end
  if next(props) then
    node.props = props
  end
  pcall(function()
    if element.tags and next(element.tags) then
      local keys = {}
      for key in pairs(element.tags) do
        keys[#keys + 1] = key
      end
      table.sort(keys)
      node.tags = keys
    end
  end)
  local children = {}
  for _, child in ipairs(element.children or {}) do
    children[#children + 1] = dump_element(child)
  end
  if #children > 0 then
    node.children = children
  end
  return node
end

function api.gui_dump(window, where)
  local gui_root = game.players[1].gui[where or "screen"]
  local frame = gui_root[window]
  if not frame then
    return json({ found = false })
  end
  local tree = dump_element(frame)
  pcall(function() tree.location = frame.location end)
  return json({ found = true, tree = tree })
end

-- How many elements of a name a window has.
function api.gui_count(frame_name, element_name)
  local frame = game.players[1].gui.screen[frame_name] or game.players[1].gui.top[frame_name] or game.players[1].gui.relative[frame_name]
  return json({ window = frame ~= nil, count = frame and #find_named(frame, element_name) or 0 })
end

-- The buildings a building parameter offers, and how many frames mark the parts bound to what the window shows.
function api.entity_choices(default, options)
  local names = library.entity_candidates({ type = "entity", default = default, options = options })
  return json({ names = names })
end

function api.lab_highlights()
  local open = storage.lb.lab and storage.lb.lab.open and storage.lb.lab.open[1]
  local count = 0
  for _, object in ipairs(open and open.highlights or {}) do
    if object.valid then
      count = count + 1
    end
  end
  return json({ count = count })
end

function api.clear_cursor()
  game.players[1].clear_cursor()
  return json({ ok = true })
end

function api.params_editor_open()
  gui.open_params_editor(game.players[1])
  return json({ window = game.players[1].gui.screen["lb-params"] ~= nil })
end

function api.params_values_open(instance_id)
  gui.open_instance_params(game.players[1], instance_id)
  return json({ window = game.players[1].gui.screen["lb-pp"] ~= nil })
end

function api.armed_binding()
  local armed = lab.armed_binding(game.players[1])
  local cursor = game.players[1].cursor_stack
  return json({ armed = armed ~= nil, param = armed and armed.param, tool = cursor and cursor.valid_for_read and cursor.name or false })
end

-- The design slots in a window (one for each design shown, in either look of the list).
local function slot_count(element)
  local count = 0
  for _, child in pairs(element.children) do
    if child.name and child.name:sub(1, 8) == "lb-slot-" then
      count = count + 1
    end
    count = count + slot_count(child)
  end
  return count
end

function api.gui_state()
  local player = game.players[1]
  local frame = player.gui.screen["lb-frame"]
  local resolve = frame and (#find_named(frame, "lb-keep-local") + #find_named(frame, "lb-use-master")) or 0
  return json({
    button = player.gui.top["lb-toggle"] ~= nil,
    frame = frame ~= nil,
    resolve_buttons = resolve,
    open_buttons = frame and slot_count(frame) or 0,
    unlink_buttons = frame and #find_named(frame, "lb-unlink") or 0,
    overlay = map.enabled(game.players[1]),
  })
end

-- What the design being edited makes and needs, per second.
function api.lab_rates()
  local surface, area = lab.editing_area(game.players[1])
  return json(rates.of_area(surface, area))
end

-- What the rates panel shows: once the flow is worked out, what gets in and out, with what the machines could do (`full`) beside it.
function api.lab_rates_shown()
  local player = game.players[1]
  local surface, area = lab.editing_area(player)
  local shown = gui.shown_rates(player, rates.of_area(surface, area))
  return json({ inputs = shown.inputs, outputs = shown.outputs })
end

-- Puts an item in a quick bar slot (page 1) and presses the slot's button, as the hotkey event does.
function api.hotbar_press(slot, item)
  local player = game.players[1]
  player.clear_cursor()
  player.set_quick_bar_slot(1, slot, item)
  player.set_active_quick_bar_page(1, 1)
  gui.hotbar_pressed(player, slot)
  local ghost = player.cursor_ghost
  local stack = player.cursor_stack
  return json({ ghost = ghost and (ghost.name.name or ghost.name) or nil, stack = stack and stack.valid_for_read and stack.name or nil })
end

-- The components list of the editing panel as the editing area has it now: { name, count } for each kind of part.
function api.lab_components()
  return json(lab.live_components(game.players[1]))
end

-- What a folder carries: its description and icons.
function api.folder_meta(path)
  return json(folders.meta(path))
end

function api.folder_set_meta(path, description, icons)
  folders.set_meta(path, description, icons)
  return json({ ok = true })
end

function api.picker_open(keep, group, height)
  local player = game.players[1]
  gui.open_picker(player)
  if group then
    gui.picker_group(player, group)
  end
  if height then
    find_named(player.gui.screen["lb-picker"], "lb-picker-body")[1].style.height = height
  end
  local frame = player.gui.screen["lb-picker"]
  local function has_chooser(element)
    if element.name == "lb-picker-body" then
      return #element.children > 0
    end
    for _, child in pairs(element.children) do
      if has_chooser(child) then
        return true
      end
    end
    return false
  end
  local found = frame ~= nil and has_chooser(frame)
  if frame and not keep then
    frame.destroy()
  end
  return json({ chooser = found })
end

-- The picker used, closed and opened again: it is the same window, shown fresh (first group, no search).
function api.picker_reuse()
  local player = game.players[1]
  gui.open_picker(player)
  local frame = player.gui.screen["lb-picker"]
  local index = frame.index
  local bar = find_named(frame, "lb-picker-groups")[1]
  local second
  for _, button in pairs(bar.children) do
    if button.enabled and button.tags.group and not button.toggled then
      second = button.tags.group
      break
    end
  end
  gui.picker_group(player, second)
  gui.picker_changed(player, { text = "a" })
  gui.close_picker(player)
  local hidden = not frame.visible
  local in_the_way = map_actions.dialog_open(player)
  gui.open_picker(player)
  local again = player.gui.screen["lb-picker"]
  local first = find_named(again, "lb-picker-groups")[1].children[1]
  local result = json({ same = again.index == index, hidden = hidden, visible = again.visible, first = first.toggled,
    text = storage.lb.picker[player.index].text, in_the_way = in_the_way })
  again.destroy()
  return result
end

-- The picker's quality row used as a player would: the quality's button, then an item's slot. Says which qualities the row offers, which is
-- pressed, and what is in the hand afterwards.
function api.picker_quality_pick(item, quality)
  local player = game.players[1]
  gui.open_picker(player)
  local frame = player.gui.screen["lb-picker"]
  local row = find_named(frame, "lb-picker-qualities")[1]
  local offered = {}
  for _, child in ipairs(row.children) do
    if child.tags and child.tags.quality then
      offered[#offered + 1] = child.tags.quality
    end
  end
  local button = find_named(frame, "lb-picker-quality-" .. quality)[1]
  if button then
    gui.click(player, button)
  end
  local pressed
  for _, child in ipairs(find_named(frame, "lb-picker-qualities")[1].children) do
    if child.type == "sprite-button" and child.toggled then
      pressed = child.tags.quality
    end
  end
  gui.picker_changed(player, { text = item })
  local slot = find_named(frame, "lb-picker-item-" .. item)[1]
  if slot then
    gui.click(player, slot)
  end
  local ghost = player.cursor_ghost
  local hand = ghost and (type(ghost.name) == "string" and ghost.name or ghost.name.name) or false
  local hand_quality = ghost and ghost.quality and ghost.quality.name or false
  player.clear_cursor()
  -- (opened again, it is at normal quality: the choice is not kept)
  gui.open_picker(player)
  local again
  for _, child in ipairs(find_named(player.gui.screen["lb-picker"], "lb-picker-qualities")[1].children) do
    if child.type == "sprite-button" and child.toggled then
      again = child.tags.quality
    end
  end
  gui.close_picker(player)
  local result = json({ offered = offered, row_visible = row.visible, pressed = pressed or false, hand = hand, hand_quality = hand_quality,
    reopened = again or false })
  return result
end

-- The totals of the production tab, as numbers per second.
function api.production(surface_name)
  local surface = surface_name and game.surfaces[surface_name]
  local totals = production.totals(surface and surface.index or nil)
  local surfaces = {}
  for _, entry in ipairs(production.surfaces()) do
    surfaces[#surfaces + 1] = { name = entry.name, count = entry.count }
  end
  return json({ produced = totals.produced, consumed = totals.consumed, machines = totals.machines, power = totals.power, power_made = totals.power_made,
    placements = totals.placements, designs = #totals.designs, surfaces = surfaces })
end

-- The dependencies of a design, as the tree window shows them (names only).
function api.dependencies(definition_id)
  local data = dependencies.of(definition_id)
  local function names(node, list)
    for _, child in ipairs(node.children) do
      list[#list + 1] = child.name .. "x" .. child.count
      names(child, list)
    end
    return list
  end
  local function supplies(list)
    local out = {}
    for _, entry in ipairs(list) do
      local made_by = {}
      for _, design in ipairs(entry.designs) do
        made_by[#made_by + 1] = design.name
      end
      out[#out + 1] = { key = entry.key, designs = made_by }
    end
    return out
  end
  return json({ contains = names(data.contains, {}), used_by = names(data.used_by, {}), needs = supplies(data.needs),
    makes = supplies(data.makes) })
end

-- Puts items on a belt and in a chest, clears the editing area, and reports what is left on the belt.
function api.lab_clear_items()
  local player = game.players[1]
  local surface, area = lab.editing_area(player)
  local belt = surface.create_entity({ name = "transport-belt", position = { x = area.left_top.x + 2.5, y = area.left_top.y + 2.5 },
    force = player.force })
  belt.get_transport_line(1).insert_at_back({ name = "iron-plate", count = 3 })
  local before = belt.get_transport_line(1).get_item_count()
  lab.clear_items(player)
  local left = belt.valid and belt.get_transport_line(1).get_item_count() or 0
  if belt.valid then
    belt.destroy()
  end
  return json({ belt_items = left, before = before })
end

-- Gives a design these test parts (as the lab keeps them), draws the placements again and says what is drawn in Alt mode in the game view: each
-- sprite and where it is (the connection markers, see placements/map.lua).
function api.map_connection_marks(definition_id, tests)
  -- (no test parts given: the design keeps its own)
  if tests ~= nil then
    local definition = library.read(definition_id)
    definition.tests = tests
    library.write(definition)
  end
  map.refresh()
  local marks = {}
  for _, object in pairs(map.all_drawings()) do
    if object.valid and object.type == "sprite" and object.only_in_alt_mode and object.render_mode == "game"
      and object.sprite ~= "utility/entity_info_dark_background" then
      local at = object.target.position
      marks[#marks + 1] = { sprite = object.sprite, x = at.x, y = at.y }
    end
  end
  table.sort(marks, function(a, b)
    return a.x < b.x or (a.x == b.x and (a.y < b.y or (a.y == b.y and a.sprite < b.sprite)))
  end)
  return json(marks)
end

function api.supply_place(surface_name, x, y, direction, left, right)
  local surface = game.surfaces[surface_name]
  local entity = surface.create_entity({ name = "lb-supply", position = { x = x, y = y }, direction = direction,
    force = game.forces.player })
  supply.register(entity)
  local ok = supply.configure(entity, left, right)
  return json({ placed = entity ~= nil, configured = ok, read = supply.read(entity) })
end

-- Opens the window of the supply or the infinity pipe at a spot, chooses things in it as a player would, and says what the
-- part is set to afterwards.
function api.object_window_set(surface_name, x, y, first, second)
  local player = game.players[1]
  local surface = game.surfaces[surface_name]
  local entity = surface.find_entities_filtered({ name = WINDOW_PARTS, position = { x, y }, radius = 0.6 })[1]
    or surface.find_entities_filtered({ type = { "offshore-pump", "mining-drill" }, position = { x, y }, radius = 0.6 })[1]
  gui.open_object_window(player, entity)
  local function window()
    return player.gui.screen["lb-supply-window"] or player.gui.screen["lb-pipe-window"] or player.gui.relative["lb-drill-panel"]
  end
  -- (the window is drawn again after a change in the supply's slots: each one is found again)
  local function set(name, value)
    local button = find_named(window(), name)[1]
    button.elem_value = value
    gui.object_changed(player, button)
  end
  if supply.is_supply(entity.name) then
    -- `first` and `second` are an item or several joined with "+": "both:" in front puts them on both lanes, otherwise `second` is the other lane.
    local function items(text)
      local out = {}
      for name in (text or ""):gsub("^both:", ""):gmatch("[^+]+") do
        out[#out + 1] = name
      end
      return out
    end
    local both = second == nil or (type(first) == "string" and first:sub(1, 5) == "both:")
    local lefts, rights = items(first), items(second)
    local box = find_named(window(), "lb-supply-both")[1]
    if box and (box.switch_state == "left") == both then
      -- (already as asked)
    elseif box then
      box.switch_state = both and "left" or "right"
      gui.object_changed(player, box)
    end
    -- (a lane's slots are cleared from the last one, so that none is left over from before)
    for number = 3, 1, -1 do
      local slot = find_named(window(), "lb-supply-L" .. number)[1]
      if slot and slot.elem_value and not lefts[number] then
        set("lb-supply-L" .. number, nil)
      end
    end
    for number, name in ipairs(lefts) do
      set("lb-supply-L" .. number, name)
    end
    if not both then
      for number = 3, 1, -1 do
        local slot = find_named(window(), "lb-supply-R" .. number)[1]
        if slot and slot.elem_value and not rights[number] then
          set("lb-supply-R" .. number, nil)
        end
      end
      for number, name in ipairs(rights) do
        set("lb-supply-R" .. number, name)
      end
    end
    local read = supply.read(entity)
    local function joined(list)
      local out = {}
      for _, item in ipairs(list) do
        out[#out + 1] = item.name
      end
      return #out > 0 and table.concat(out, "+") or nil
    end
    return json({ window = true, left = joined(read.left), right = joined(read.right) })
  end
  if entity.type == "offshore-pump" then
    set("lb-pump-fluid", first)
    return json({ window = true, fluid = supply.pump_fluid(entity) or false })
  elseif entity.type == "mining-drill" then
    set("lb-drill-resource", first)
    return json({ window = true, resource = supply.drill_resource(entity) or false })
  end
  set("lb-pipe-fluid", first)
  local filter = entity.get_infinity_pipe_filter()
  return json({ window = true, fluid = filter and filter.name or false })
end

-- What a part of the editing area starts with when it is placed there (a pump's fluid, a drill's resource) and whether the
-- hand holding it is answered by the click handler.
function api.ground_part_place(surface_name, name, x, y, hold)
  local player = game.players[1]
  local surface = game.surfaces[surface_name]
  local held = false
  if hold then
    player.cursor_stack.set_stack({ name = hold, count = 1 })
    held = lab.holds_ground_part(player)
    player.cursor_stack.clear()
  end
  local entity = surface.create_entity({ name = name, position = { x = x, y = y }, force = player.force })
  supply.register(entity)
  return json({ held = held, fluid = supply.pump_fluid(entity) or false, resource = entity.type == "mining-drill" and supply.drill_resource(entity) or false,
    target = entity.type == "mining-drill" and entity.mining_target and entity.mining_target.name or false })
end

-- Copies the settings of the part at (x1, y1) to the one at (x2, y2) as Shift+right click and Shift+left click do.
function api.settings_paste(surface_name, x1, y1, x2, y2)
  local surface = game.surfaces[surface_name]
  local function at(x, y)
    return surface.find_entities_filtered({ type = { "offshore-pump", "mining-drill" }, position = { x, y }, radius = 0.6 })[1]
  end
  local source, destination = at(x1, y1), at(x2, y2)
  supply.paste(source, destination)
  return json({ resource = supply.drill_resource(destination) or false, fluid = supply.pump_fluid(destination) or false })
end

-- Removes the drill at (x, y) as the removal events do, and says how much ore lay around it before and after.
function api.drill_remove(surface_name, x, y)
  local surface = game.surfaces[surface_name]
  local function ore()
    return surface.count_entities_filtered({ type = "resource", area = { { x - 5, y - 5 }, { x + 5, y + 5 } } })
      - surface.count_entities_filtered({ name = "lb-floor-ore", area = { { x - 5, y - 5 }, { x + 5, y + 5 } } })
  end
  local drill = surface.find_entities_filtered({ type = "mining-drill", position = { x, y }, radius = 0.6 })[1]
  local before = ore()
  supply.drill_removed(drill)
  drill.destroy()
  return json({ before = before, after = ore() })
end

-- Lays the foundation for a part standing in water (a 3x3 lake is made) and counts the landfill ghosts under it.
function api.foundation_probe(x, y)
  local surface = game.surfaces.nauvis
  local tiles = {}
  for dx = -3, 3 do
    for dy = -3, 3 do
      tiles[#tiles + 1] = { name = "water", position = { x = x + dx, y = y + dy } }
    end
  end
  surface.set_tiles(tiles)
  local instance = { surface_index = surface.index, force = "player", definition = "none", anchor = { x = x, y = y }, rotation = 0 }
  sync.lay_foundation_for(instance, { name = "assembling-machine-1", position = { x = x, y = y } })
  local ghosts = #surface.find_entities_filtered({ type = "tile-ghost", area = { { x - 3, y - 3 }, { x + 4, y + 4 } } })
  sync.lay_foundation_for(instance, { name = "offshore-pump", position = { x = x + 3, y = y + 3 } })
  local after = #surface.find_entities_filtered({ type = "tile-ghost", area = { { x - 3, y - 3 }, { x + 4, y + 4 } } })
  return json({ ghosts = ghosts, pump_added = after - ghosts })
end

-- Builds a part as the sync does, on bare ground: a drill without ore or a pump away from water must not be refused.
function api.build_bare(name, x, y)
  local surface = game.surfaces.nauvis
  local ok, reason = world.build_element(surface, game.forces.player, "probe", "probe", { name = name, position = { x = x, y = y }, direction = 0 })
  local found = surface.find_entities_filtered({ name = name, position = { x, y }, radius = 1 })[1]
  local ghost = surface.find_entities_filtered({ ghost_name = name, position = { x, y }, radius = 1 })[1]
  return json({ ok = ok, reason = reason or false, found = found ~= nil, ghost = ghost ~= nil })
end

-- A supply, 20 belts of the fastest kind and a drain, on plain grass; the supply puts `item` in stacks of `stack`.
function api.supply_flow_setup(x, y, item, stack, rate, drain)
  local surface = game.surfaces.nauvis
  local tiles = {}
  for dx = -2, 26 do
    for dy = -2, 2 do
      tiles[#tiles + 1] = { name = "grass-1", position = { x = x + dx, y = y + dy } }
    end
  end
  surface.set_tiles(tiles)
  for _, entity in pairs(surface.find_entities_filtered({ area = { { x - 2, y - 2 }, { x + 27, y + 3 } }, type = "resource", invert = true })) do
    entity.destroy()
  end
  local belt = prototypes.entity["turbo-transport-belt"] and "turbo-transport-belt" or "express-transport-belt"
  local source = surface.create_entity({ name = "lb-supply", position = { x = x + 0.5, y = y + 0.5 },
    direction = defines.direction.east, force = game.forces.player })
  supply.configure(source, { item }, { item }, { left = stack, right = stack }, { left = rate or 0, right = rate or 0 })
  for index = 1, 20 do
    surface.create_entity({ name = belt, position = { x = x + index + 0.5, y = y + 0.5 },
      direction = defines.direction.east, force = game.forces.player })
  end
  if drain ~= false then
    local end_tile = surface.create_entity({ name = "lb-supply", position = { x = x + 21.5, y = y + 0.5 },
      direction = defines.direction.east, force = game.forces.player })
    supply.configure(end_tile, {}, {})
  end
  return json({ belt = belt })
end

-- Opens the window of a supply, an infinity pipe or a pump at a spot and types a rate in it (the left lane's for a supply), as a player does.
function api.object_rate_set(surface_name, x, y, rate)
  local player = game.players[1]
  local surface = game.surfaces[surface_name]
  local entity = surface.find_entities_filtered({ name = WINDOW_PARTS, position = { x, y }, radius = 0.6 })[1]
    or surface.find_entities_filtered({ type = "offshore-pump", position = { x, y }, radius = 0.6 })[1]
  gui.open_object_window(player, entity)
  local frame = player.gui.screen["lb-supply-window"] or player.gui.screen["lb-pipe-window"]
  local name = supply.is_supply(entity.name) and "lb-supply-LR" or (entity.type == "offshore-pump" and "lb-pump-rate" or "lb-pipe-rate")
  local field = find_named(frame, name)[1]
  field.text = tostring(rate)
  gui.meta_text_changed(player, field)
  local now
  if supply.is_supply(entity.name) then
    now = supply.read(entity).rate.left
  elseif entity.type == "offshore-pump" then
    now = supply.pump_rate(entity)
  else
    now = supply.pipe_rate(entity)
  end
  return json({ rate = now })
end

-- The open window of a supply: moves a slider in it as a player does (`slider`: "lb-supply-LRs" or "lb-supply-LSs"; nil leaves them be) and says what
-- the window shows and the supply is set to.
function api.supply_window_probe(slider, value)
  local player = game.players[1]
  local frame = player.gui.screen["lb-supply-window"]
  local entity = storage.lb.object_open and storage.lb.object_open[player.index]
  if slider then
    local element = find_named(frame, slider)[1]
    element.slider_value = value
    gui.supply_slider(player, element)
    frame = player.gui.screen["lb-supply-window"]
  end
  local right = find_named(frame, "lb-supply-R1")[1]
  local rate_slider, rate_text = find_named(frame, "lb-supply-LRs")[1], find_named(frame, "lb-supply-LR")[1]
  local fresh_slider, fresh_text = find_named(frame, "lb-supply-LFs")[1], find_named(frame, "lb-supply-LF")[1]
  local read = supply.read(entity)
  return json({ right_slot = right ~= nil, right_enabled = right and right.enabled or false, rate = read.rate.left, stack = read.stack.left,
    rate_slider = rate_slider and rate_slider.slider_value, rate_text = rate_text and rate_text.text, fresh = read.fresh.left,
    fresh_slider = fresh_slider and fresh_slider.slider_value or false, fresh_text = fresh_text and fresh_text.text or false })
end

-- Sets what the supply at a spot puts on its lanes (registering it first, for one made by a script).
function api.supply_configure_at(surface_name, x, y, left, right)
  local entity = supply_at(game.surfaces[surface_name], x, y, 0.6)
  if not entity then
    return json({ configured = false })
  end
  supply.register(entity)
  return json({ configured = supply.configure(entity, left, right) })
end

-- A supply at a spot with items on its lanes at rates, for the flow checks (tools/flow/flow_calibration.py).
function api.supply_make(x, y, direction, left, right, rate_left, rate_right, surface_name, stack)
  local entity = game.surfaces[surface_name or "nauvis"].create_entity({ name = "lb-supply", position = { x = x, y = y }, direction = defines.direction[direction],
    force = game.forces.player })
  supply.configure(entity, left, right, { left = stack or 1, right = stack or 1 }, { left = rate_left or 0, right = rate_right or 0 })
  return json({ placed = entity ~= nil })
end

-- (for tests) records, for some ticks, how many items stand on each lane of the supply at a spot after it was served; read with read = true.
function api.supply_trace(x, y, ticks, surface_name, read)
  if read then
    local trace = storage.lb.supply_trace
    storage.lb.supply_trace = nil
    return json(trace and trace.counts or {})
  end
  local entity = supply_at(game.surfaces[surface_name or "nauvis"], x, y, 0.6)
  storage.lb.supply_trace = entity and { unit = entity.unit_number, ticks = ticks, counts = {} } or nil
  return json({ found = entity ~= nil })
end

-- What the supply at a spot has put on its belt (see supply.emitted).
function api.supply_emitted(x, y, reset)
  local entity = supply_at(game.surfaces.nauvis, x, y, 0.5)
  return json(entity and supply.emitted(entity, reset) or { left = {}, right = {} })
end

-- What the supply that takes away at a spot has taken (see supply.removed).
function api.supply_removed(x, y, reset, surface_name)
  local entity = supply_at(game.surfaces[surface_name or "nauvis"], x, y, 0.5)
  return json(entity and supply.removed(entity, reset) or { left = {}, right = {} })
end

-- The item flow of the nauvis area between two corners (see runtime/flow/flow_graph.lua).
function api.flow_report(x1, y1, x2, y2)
  return json(flow_graph.solve(game.surfaces.nauvis, { { x1, y1 }, { x2, y2 } }))
end

-- (for tests) Where the reading of a nauvis area has items spoil (see flow/flow_graph.lua, st.spoil_here): { spoilers = { item, result, x, y, at_end,
-- speed } }, with the furnaces' recipes it settled on.
function api.flow_spoilers(x1, y1, x2, y2)
  local prepared = flow_graph.prepare(game.surfaces.nauvis, { { x1, y1 }, { x2, y2 } })
  local built = prepared.built
  local list = {}
  for _, spoiler in ipairs(built and built.spoilers or {}) do
    local machine = built.graph.machines[spoiler.id]
    list[#list + 1] = { item = spoiler.item, result = spoiler.result, x = spoiler.x, y = spoiler.y, at_end = spoiler.at_end, speed = machine and machine.max,
      locks = spoiler.locks, lane = spoiler.lane, parts = spoiler.parts, along = spoiler.along and #spoiler.along }
  end
  local recipes = {}
  for _, machine in pairs(built and built.machines or {}) do
    recipes[#recipes + 1] = tostring(machine.recipe)
  end
  return json({ spoilers = list, recipes = recipes, pending = built and #built.pending or 0 })
end

-- (for tests) Sets how fresh the supply at a spot puts its items on (both lanes; 1 fresh): { fresh } as it is now kept.
function api.supply_fresh_set(x, y, fresh, surface_name)
  local entity = game.surfaces[surface_name or "nauvis"].find_entities_filtered({ name = supply.NAMES, position = { x = x, y = y }, radius = 0.6 })[1]
  local settings = supply.settings_of(entity)
  supply.configure(entity, settings.left, settings.right, settings.stack, settings.rate, { left = fresh, right = fresh })
  return json({ fresh = supply.read(entity).fresh.left })
end

-- (for tests) Opens the window of the supply that stands furthest west on a surface (the editing area's, say), as a player does: { x, y }.
function api.supply_window_open_west(surface_name)
  local player = game.players[1]
  local west = nil
  for _, entity in pairs(game.surfaces[surface_name].find_entities_filtered({ name = supply.NAMES })) do
    if not west or entity.position.x < west.position.x then
      west = entity
    end
  end
  gui.open_object_window(player, west)
  return json({ x = west.position.x, y = west.position.y })
end

-- (for tests) How spoiled the items on a belt tile's lane are as the game has them now: { count, spoiled } (the average spoil percent of the
-- items of `item` there, each stack counted by its items; spoiled = -1 when none is there).
function api.lane_spoiled(x, y, lane, item, surface_name)
  local belt = game.surfaces[surface_name or "nauvis"].find_entities_filtered({ type = { "transport-belt", "underground-belt", "splitter" },
    position = { x = x, y = y }, radius = 0.4 })[1]
  local count, sum = 0, 0
  if belt then
    for _, entry in pairs(belt.get_transport_line(lane).get_detailed_contents()) do
      local stack = entry.stack
      if stack and stack.valid_for_read and stack.name == item then
        count = count + stack.count
        sum = sum + stack.spoil_percent * stack.count
      end
    end
  end
  return json({ count = count, spoiled = count > 0 and sum / count or -1 })
end

-- (for tests) the same on another surface, the editing area's for one: { machines, ... }.
function api.flow_report_on(surface_name, x1, y1, x2, y2)
  return json(flow_graph.solve(game.surfaces[surface_name], { { x1, y1 }, { x2, y2 } }))
end

-- (for tests) What the first player is shown for the machine the mouse is over, as when it moves onto it (see lab.flow_hover).
function api.flow_hover()
  lab.flow_hover(game.players[1])
  return true
end

-- The figures drawn at belt ends in the editing area of the first player: { texts }.
function api.flow_marks()
  local open = storage.lb.lab.open[1]
  local texts = {}
  -- (a localised text is its parts joined by "|", nested ones too: { "lb.flow-fresh", 56 } is "lb.flow-fresh|56")
  local function flat(text)
    if type(text) ~= "table" then
      return tostring(text)
    end
    local parts = {}
    for index, part in ipairs(text) do
      parts[index] = flat(part)
    end
    return table.concat(parts, "|")
  end
  for _, object in ipairs(open and open.flow_marks or {}) do
    if object.valid and object.type == "text" then
      texts[#texts + 1] = flat(object.text)
    end
  end
  return json({ texts = texts })
end

-- Test helpers for the sliced solving: whether a job is under way and how many slices it has had; the work a tick; losing what is only in memory.
function api.flow_job()
  local open = storage.lb.lab.open[1]
  local job = open and open.flow_job
  local done = open and open.flow_done
  return json({ active = job ~= nil, yields = job and job.yields or 0, done_tick = done and done.tick, done_yields = done and done.yields })
end

function api.flow_debug()
  local open = storage.lb.lab.open[1]
  local keys = {}
  for key in pairs(open or {}) do
    keys[#keys + 1] = key
  end
  table.sort(keys)
  return json({ open = open ~= nil, keys = keys, tick = game.tick, players = #game.connected_players,
    job = open and open.flow_job and { yields = open.flow_job.yields, slice = open.flow_job.slice } or nil,
    override = storage.lb.flow_units_override })
end

function api.set_parts_per_step(n)
  storage.lb.parts_per_step = n and n > 0 and n or nil
  return json({ ok = true })
end

function api.flow_keep_sessions(on)
  storage.lb.keep_editor_sessions = on and true or nil
  return json({ ok = true })
end

function api.flow_max_belts_now()
  return json({ belts = storage.lb.flow_max_belts_override })
end

function api.flow_set_max_belts(belts)
  storage.lb.flow_max_belts_override = belts > 0 and belts or nil
  return json({ ok = true })
end

function api.flow_set_units(units)
  storage.lb.flow_units_override = units > 0 and units or nil
  return json({ ok = true })
end

function api.flow_forget()
  lab.flow_forget_running()
  return json({ ok = true })
end

-- Helpers of tools/flow/flow_validation.py (see runtime/flow/flow_validation.lua).
function api.fv_list(text)
  return json(flow_validation.list(text))
end

-- Where items come in and go out of what fv_build built (asked a moment after it, once the belts and inserters have found their neighbours).
function api.fv_ends(x1, y1, x2, y2)
  return json(flow_validation.ends({ { x1, y1 }, { x2, y2 } }))
end

function api.fv_build(text, index, x, y)
  local built = flow_validation.build(text, index, x, y)
  built.ends = flow_validation.ends(built.area)
  built.externals = flow_validation.externals(built.area)
  built.powered = flow_validation.power(built.area)
  return json(built)
end

-- (for tests) where the last save of a platform design found a part wanting open space where something is (see lab.platform_floor).
function api.platform_clashes()
  local list = {}
  for _, clash in ipairs(storage.lb.platform_clashes or {}) do
    list[#list + 1] = { needs = clash.needs[1], x = clash.x, y = clash.y }
  end
  return json(list)
end

-- (for tests) a real space platform of the player's force, made with its starter pack (its hub stands at 0, 0): the name of its surface.
function api.test_platform()
  local force = game.forces.player
  for _, platform in pairs(force.platforms) do
    if platform.name == "lb-test-platform" and platform.valid then
      return json({ surface = platform.surface.name })
    end
  end
  local platform = force.create_space_platform({ name = "lb-test-platform", planet = "nauvis", starter_pack = "space-platform-starter-pack" })
  platform.apply_starter_pack()
  return json({ surface = platform.surface.name })
end

-- (for tests) builds the blueprint players get of a design on a surface, as plans, so that its hub lands at `x`, `y` (the blueprint's 0, 0 is
-- the hub's place, see library.refresh_mirror): the plans made, by name, and the tile plans; and the parts that could not be planned.
function api.build_design_on(definition_id, surface_name, x, y)
  local stack = library.stack(definition_id)
  local surface = game.surfaces[surface_name]
  if not (stack and stack.valid_for_read and surface) then
    return json({ error = "no blueprint or surface" })
  end
  local wanted = {}
  for _, entity in pairs(stack.get_blueprint_entities() or {}) do
    wanted[#wanted + 1] = { name = entity.name, x = entity.position.x + x, y = entity.position.y + y }
  end
  -- (where the game puts a blueprint is its middle: built once, the shift to where its parts belong is measured on a part, and it is built again)
  local function build(at)
    return stack.build_blueprint({ surface = surface, force = game.forces.player, position = at, build_mode = defines.build_mode.forced,
      skip_fog_of_war = false })
  end
  -- (with a hub, the blueprint goes down only where its hub meets the platform's: the middle of what it covers is looked for near where it
  -- should be)
  -- (plans left there by an earlier build are taken away first: they would stand in the way)
  for _, old in pairs(surface.find_entities_filtered({ type = { "entity-ghost", "tile-ghost" } })) do
    old.destroy()
  end
  local made = {}
  local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
  for _, entity in pairs(stack.get_blueprint_entities() or {}) do
    local box = prototypes.entity[entity.name].collision_box
    left, top = math.min(left, entity.position.x + box.left_top.x), math.min(top, entity.position.y + box.left_top.y)
    right, bottom = math.max(right, entity.position.x + box.right_bottom.x), math.max(bottom, entity.position.y + box.right_bottom.y)
  end
  for _, tile in pairs(stack.get_blueprint_tiles() or {}) do
    left, top = math.min(left, tile.position.x), math.min(top, tile.position.y)
    right, bottom = math.max(right, tile.position.x + 1), math.max(bottom, tile.position.y + 1)
  end
  local middle = { x = x + (left + right) / 2, y = y + (top + bottom) / 2 }
  local used = middle
  for _, dx in ipairs({ 0, 0.5, -0.5, 1, -1 }) do
    for _, dy in ipairs({ 0, 0.5, -0.5, 1, -1 }) do
      if not next(made) then
        used = { x = middle.x + dx, y = middle.y + dy }
        made = build(used)
      end
    end
  end
  local shift
  for _, ghost in pairs(made) do
    if ghost.valid and ghost.type == "entity-ghost" and not shift then
      for _, want in ipairs(wanted) do
        if want.name == ghost.ghost_name then
          shift = { x = want.x - ghost.position.x, y = want.y - ghost.position.y }
          break
        end
      end
    end
  end
  if shift and (math.abs(shift.x) > 0.01 or math.abs(shift.y) > 0.01) then
    for _, ghost in pairs(made) do
      if ghost.valid then ghost.destroy() end
    end
    made = build({ x = used.x + shift.x, y = used.y + shift.y })
  end
  local names, tiles, placed = {}, 0, {}
  for _, ghost in pairs(made) do
    if ghost.valid and ghost.type == "entity-ghost" then
      names[ghost.ghost_name] = (names[ghost.ghost_name] or 0) + 1
      placed[ghost.ghost_name .. "@" .. ghost.position.x .. "," .. ghost.position.y] = true
    elseif ghost.valid and ghost.type == "tile-ghost" then
      tiles = tiles + 1
    end
  end
  local missing = {}
  for _, want in ipairs(wanted) do
    if want.name ~= "space-platform-hub" and not placed[want.name .. "@" .. want.x .. "," .. want.y] then
      missing[#missing + 1] = want.name .. "@" .. want.x .. "," .. want.y
    end
  end
  local hubs = {}
  for _, hub in pairs(surface.find_entities_filtered({ name = "space-platform-hub" })) do
    hubs[#hubs + 1] = hub.position.x .. "," .. hub.position.y
  end
  return json({ ghosts = names, tiles = tiles, missing = missing, wanted = #wanted, hubs = hubs, at = used,
    entities = #surface.find_entities_filtered({ area = { { -30, -30 }, { 30, 30 } } }) })
end

-- (for tests) what the blueprint of a design that players get holds: the names of its entities and of its tiles, how many of each.
function api.design_blueprint(definition_id)
  local stack = library.stack(definition_id)
  local entities, tiles, positions, tile_list = {}, {}, {}, {}
  if stack and stack.valid_for_read and stack.is_blueprint_setup() then
    for _, entity in pairs(stack.get_blueprint_entities() or {}) do
      entities[entity.name] = (entities[entity.name] or 0) + 1
      positions[entity.name] = { x = entity.position.x, y = entity.position.y }
    end
    for _, tile in pairs(stack.get_blueprint_tiles() or {}) do
      tiles[tile.name] = (tiles[tile.name] or 0) + 1
      tile_list[#tile_list + 1] = { tile.position.x, tile.position.y }
    end
  end
  return json({ entities = entities, tiles = tiles, positions = positions, tile_list = tile_list })
end

-- (for tests) where the design being edited is built, as the panel's choice sets it; says the editing area's gravity and pressure after.
function api.lab_set_surface(name)
  local player = game.players[1]
  lab.set_location(player, name)
  local surface = game.surfaces["living-blueprints-lab"]
  return json({ gravity = surface.get_property("gravity"), pressure = surface.get_property("pressure"),
    places = #lab.locations() })
end

-- (for tests) where a building would set the design being edited to be built when put down there (nil: where it is set now), and whether the
-- editing area could have it built by the game itself there.
function api.lab_location_for(name, x, y)
  local place = lab.location_for(prototypes.entity[name])
  local surface = game.surfaces["living-blueprints-lab"]
  return json({ place = place and place.name or nil, location = storage.lb.lab_location or "nauvis",
    planet = surface and surface.planet and surface.planet.name or nil,
    can_place = surface and x and surface.can_place_entity({ name = name, position = { x, y }, force = "player" }) or nil })
end

function api.lab_flow_dump(name)
  local surface, area = lab.editing_area(game.players[1])
  helpers.write_file(name or "lab_flow_dump.lua", flow_graph.dump(surface, box_of(area)), false)
  return json({ ok = true })
end

function api.fv_dump(x1, y1, x2, y2)
  helpers.write_file("flow_dump.lua", flow_graph.dump(game.surfaces.nauvis, { { x1, y1 }, { x2, y2 } }), false)
  return json({ written = true })
end

-- (for tools/flow/flow_validation.py) what the editor would say of each machine: its diagnosis and the cause at the bottom of it (root_cause), next to
-- the graph the oracle labels (tools/flow/cause_oracle.py, tools/flow/cause_compare.py).
function api.fv_causes(x1, y1, x2, y2)
  local solved = flow_graph.solve(game.surfaces.nauvis, { { x1, y1 }, { x2, y2 } })
  local causes = root_cause.resolve(solved.machines or {})
  local machines = {}
  for _, m in ipairs(solved.machines or {}) do
    machines[#machines + 1] = { id = m.id, x = m.x, y = m.y, recipe = m.recipe, crafts = m.crafts, max = m.max, limited_by = m.limited_by,
      diagnosis = m.diagnosis, cause_kind = m.cause_kind, cause_item = m.cause_item, cause_at = m.cause_at, cause_sources = m.cause_sources }
  end
  local list = {}
  for _, cause in ipairs(causes) do
    list[#list + 1] = { kind = cause.kind, item = cause.item, lost = cause.lost, count = cause.count }
  end
  return json({ machines = machines, causes = list, approximate = solved.approximate })
end

-- (for tools/tests/diagnosis_oracle_test.py) the same for the editing area of the first player, with its graph written to script-output (`name`).
function api.lab_causes(name)
  local surface, area = lab.editing_area(game.players[1])
  local box = box_of(area)
  helpers.write_file(name or "lab_causes.lua", flow_graph.dump(surface, box), false)
  local solved = flow_graph.solve(surface, box)
  root_cause.resolve(solved.machines or {})
  local machines = {}
  for _, m in ipairs(solved.machines or {}) do
    machines[#machines + 1] = { id = m.id, x = m.x, y = m.y, recipe = m.recipe, crafts = m.crafts, max = m.max, limited_by = m.limited_by,
      diagnosis = m.diagnosis, cause_kind = m.cause_kind, cause_item = m.cause_item, cause_at = m.cause_at, cause_sources = m.cause_sources }
  end
  return json({ machines = machines, approximate = solved.approximate })
end

-- (for tools/flow/cause_spotcheck.py) every crafting machine of the editing area with how many crafts it has finished, by position.
function api.lab_crafts()
  local surface, area = lab.editing_area(game.players[1])
  local list = {}
  for _, e in pairs(surface.find_entities_filtered({ area = area, type = { "assembling-machine", "furnace" } })) do
    list[#list + 1] = { x = e.position.x, y = e.position.y, done = e.products_finished, recipe = e.get_recipe() and e.get_recipe().name }
  end
  return json(list)
end

-- (for tools/flow/cause_spotcheck.py) the building at a position of the editing area replaced by another of its kind, as a player builds over it
-- (fast replace: its recipe, direction and contents kept). Returns the name it had, or nothing.
function api.lab_replace(x, y, name)
  local surface = lab.editing_area(game.players[1])
  local old = surface.find_entities_filtered({ position = { x, y }, radius = 0.3, type = "resource", invert = true })[1]
  for _, e in pairs(surface.find_entities_filtered({ position = { x, y }, radius = 0.3, type = "resource", invert = true })) do
    if e.type ~= "character" and e.name ~= "entity-ghost" then old = e break end
  end
  if not old then
    return json({})
  end
  local before = old.name
  local made = surface.create_entity({ name = name, position = old.position, direction = old.direction, force = old.force, fast_replace = true,
    spill = false, create_build_effect_smoke = false })
  return json({ was = before, now = made and made.name })
end

function api.fv_power_gaps(x1, y1, x2, y2)
  return json({ added = flow_validation.power_gaps({ { x1, y1 }, { x2, y2 } }) })
end

function api.fv_fluids(x1, y1, x2, y2)
  return json(flow_validation.fluids({ { x1, y1 }, { x2, y2 } }))
end

function api.fv_needs(x1, y1, x2, y2, spots)
  return json(flow_graph.needs(game.surfaces.nauvis, { { x1, y1 }, { x2, y2 } }, spots))
end

function api.fv_prefill(spots)
  return json({ filled = flow_validation.prefill(spots) })
end

function api.fv_sample_start(x1, y1, x2, y2)
  return json({ tiles = flow_validation.sample_start({ { x1, y1 }, { x2, y2 } }) })
end

function api.fv_sample_read()
  return json(flow_validation.sample_read())
end

function api.fv_fuel(x1, y1, x2, y2)
  flow_validation.fuel({ { x1, y1 }, { x2, y2 } })
  return json({ ok = true })
end

-- (for tools/flow/spoil_validation.py) The supplies a design brings with it: { x, y, direction, items } each, items empty for a drain.
function api.fv_supplies(x1, y1, x2, y2)
  local list = {}
  for _, entity in pairs(game.surfaces.nauvis.find_entities_filtered({ name = "lb-supply", area = { { x1, y1 }, { x2, y2 } } })) do
    local settings = supply.read(entity)
    local items = {}
    for _, side in ipairs({ settings.left, settings.right }) do
      for _, item in ipairs(side) do
        items[#items + 1] = item.name
      end
    end
    list[#list + 1] = { x = entity.position.x, y = entity.position.y, direction = entity.direction, items = items }
  end
  return json(list)
end

function api.fv_machines(x1, y1, x2, y2)
  return json(flow_validation.machines({ { x1, y1 }, { x2, y2 } }))
end

-- A fluid supply: an infinity pipe at a spot set to a fluid at a rate, and the units of fluid it holds or has put out so far.
function api.pipe_rate_setup(x, y, fluid, rate, keep)
  local surface = game.surfaces.nauvis
  surface.set_tiles({ { name = "grass-1", position = { x = x, y = y } } })
  -- (the ground around it is cleared, unless `keep`: a pipe put in a layout that is already built)
  for _, entity in pairs(keep and {} or surface.find_entities_filtered({ area = { { x - 2, y - 2 }, { x + 3, y + 3 } }, type = "resource", invert = true })) do
    entity.destroy()
  end
  local pipe = surface.create_entity({ name = "lb-infinity-pipe", position = { x = x + 0.5, y = y + 0.5 }, force = game.forces.player })
  supply.set_pipe_fluid(pipe, fluid, rate)
  return json({ rate = supply.pipe_rate(pipe), fluid = supply.pipe_fluid(pipe) })
end

-- The infinity pipe of the editing area at a spot set to a fluid at a rate (0: as much as is taken).
function api.lab_pipe_rate(x, y, fluid, rate)
  local surface = game.surfaces["living-blueprints-lab"]
  local pipe = surface and surface.find_entities_filtered({ name = supply.PIPES, position = { x, y }, radius = 0.5 })[1]
  if not pipe then
    return json({ found = false })
  end
  supply.set_pipe_fluid(pipe, fluid, rate)
  return json({ found = true, rate = supply.pipe_rate(pipe), fluid = supply.pipe_fluid(pipe) })
end

function api.pipe_rate_amount(x, y)
  local pipe = game.surfaces.nauvis.find_entities_filtered({ name = "lb-infinity-pipe", position = { x + 0.5, y + 0.5 }, radius = 0.5 })[1]
  return json({ amount = pipe and pipe.get_fluid_count() or -1, rate = pipe and supply.pipe_rate(pipe) or -1 })
end

function api.supply_flow_count(x, y)
  local surface = game.surfaces.nauvis
  local counts = { 0, 0 }
  for _, belt in pairs(surface.find_entities_filtered({ type = "transport-belt", area = { { x + 1, y }, { x + 21, y + 1 } } })) do
    if belt.name ~= "lb-supply" then
      for lane = 1, 2 do
        counts[lane] = counts[lane] + belt.get_transport_line(lane).get_item_count()
      end
    end
  end
  return json({ left = counts[1], right = counts[2] })
end

function api.supply_slots(surface_name, x1, y1, x2, y2)
  local list = {}
  for _, entity in pairs(game.surfaces[surface_name].find_entities_filtered({ name = "lb-supply",
      area = { { x1, y1 }, { x2, y2 } } })) do
    local settings = supply.read(entity)
    local function names(items)
      local out = {}
      for _, item in ipairs(items) do
        out[#out + 1] = item.name
      end
      return table.concat(out, "+")
    end
    list[#list + 1] = "L:" .. names(settings.left) .. " R:" .. names(settings.right)
  end
  table.sort(list)
  return json({ supplies = list })
end

function api.wire_run()
  return json(wire.run(game.players[1]))
end

-- Round-trip tests: what stands in an area as comparable states (positions from the area's own top-left part), the
-- number of circuit wires, and the two ways a design is built (its blueprint, and part by part as a sync does).
function api.states(x1, y1, x2, y2)
  local surface = game.surfaces.nauvis
  local entries = world.capture(surface, game.forces.player, area_of(x1, y1, x2, y2))
  local left, top = math.huge, math.huge
  for _, entry in ipairs(entries) do
    left, top = math.min(left, entry.state.position.x), math.min(top, entry.state.position.y)
  end
  local list = {}
  for _, entry in ipairs(entries) do
    local settings = entry.state.settings
    list[#list + 1] = {
      name = entry.state.name,
      x = entry.state.position.x - left,
      y = entry.state.position.y - top,
      direction = entry.state.direction,
      quality = entry.state.quality,
      settings = canonical.of(settings or {}),
    }
  end
  table.sort(list, function(a, b)
    if a.name ~= b.name then
      return a.name < b.name
    end
    if a.x ~= b.x then
      return a.x < b.x
    end
    return a.y < b.y
  end)
  return json(list)
end

function api.wire_count(x1, y1, x2, y2)
  local count = 0
  for _, entity in pairs(game.surfaces.nauvis.find_entities(area_of(x1, y1, x2, y2))) do
    if entity.type ~= "character" and entity.type ~= "entity-ghost" then
      local ok, connectors = pcall(entity.get_wire_connectors, true)
      for _, connector in pairs(ok and connectors or {}) do
        for _, connection in pairs(connector.connections) do
          if connection.origin == defines.wire_origin.player then
            count = count + 1
          end
        end
      end
    end
  end
  return json({ count = count })
end

function api.build_mirror(definition_id, x, y)
  local stack = library.stack(definition_id)
  local built = stack.build_blueprint({ surface = game.surfaces.nauvis, force = game.forces.player,
    position = { x = x, y = y }, build_mode = defines.build_mode.forced, raise_built = false })
  return json({ built = #(built or {}) })
end

function api.build_by_sync(definition_id, x, y)
  local definitions = library.read_all()
  local placed = expand_core.instance_elements(definitions, definition_id, { position = { x = x, y = y }, rotation = 0 })
  local count, failed = 0, {}
  for element_id, element_state in pairs(placed) do
    local ok, reason = world.build_element(game.surfaces.nauvis, game.forces.player, definition_id, element_id, element_state)
    if ok then
      count = count + 1
    else
      failed[#failed + 1] = element_state.name .. ": " .. tostring(reason)
    end
  end
  -- As a sync does after building: the design's circuit wires between what stands there.
  world.connect_wires(game.surfaces.nauvis, game.forces.player, expand_core.local_wires(definitions, definition_id), placed)
  return json({ built = count, failed = failed })
end

function api.revive_ghosts(x1, y1, x2, y2)
  local count = 0
  for _ = 1, 3 do
    for _, ghost in pairs(game.surfaces.nauvis.find_entities_filtered({ area = area_of(x1, y1, x2, y2), type = "entity-ghost" })) do
      local _, revived = ghost.revive({ raise_revive = false })
      if revived then
        count = count + 1
      end
    end
  end
  return json({ revived = count })
end

-- Exports designs as a string and imports it again; returns what came out.
function api.exchange(ids)
  local text = exchange.export_string(ids)
  local created, reason = exchange.import(text, { copies = true })
  local out = { length = text and #text or 0, text = text, reason = reason, designs = {} }
  for _, id in ipairs(created or {}) do
    local definition = library.read(id)
    local names = {}
    for _, element_state in pairs(definition.elements) do
      names[#names + 1] = element_state.name
    end
    table.sort(names)
    out.designs[#out.designs + 1] = { name = definition.name, parts = names, trains = #(definition.trains or {}), wires = #(definition.wires or {}), tiles = #(definition.tiles or {}) }
  end
  return json(out)
end

-- Corpus test: blueprint strings too long for one rcon command are sent in pieces, then imported, opened in the
-- editing area, wired up and closed again, one design at a time. Returns what happened to each design.
function api.corpus_append(piece, restart)
  storage.lb.corpus_text = (restart and "" or storage.lb.corpus_text or "") .. piece
  return json({ length = #storage.lb.corpus_text })
end

-- The place an error came from, on one line.
local function corpus_trace()
  local trace = debug.traceback("", 3):gsub(string.char(10) .. "%s*", " | ")
  return trace:sub(1, 400)
end

-- Stage 1: imports the pieces sent and lists the designs made.
function api.corpus_begin()
  local text = storage.lb.corpus_text or ""
  storage.lb.corpus_text = nil
  local player = game.players[1]
  -- The long run must not be cut short by something killing the player's character.
  if player and player.character then
    player.character.destructible = false
  end
  local created, reason = exchange.import(text, { copies = true })
  if not created then
    return json({ error = reason, designs = {} })
  end
  local designs = {}
  for _, id in ipairs(created) do
    local definition = library.read(id)
    local parts = 0
    for _ in pairs(definition.elements) do
      parts = parts + 1
    end
    designs[#designs + 1] = { id = id, name = definition.name, parts = parts, trains = #(definition.trains or {}) }
  end
  return json({ designs = designs })
end

-- Stage 2: opens one design in the editing area. (Inserters find their targets on the next ticks, so the wiring waits.)
function api.corpus_open(id, parts)
  if parts > 3000 then
    -- Opening tens of thousands of parts stops the server for so long that the client is dropped.
    return json({ too_big = true })
  end
  local player = game.players[1]
  local entry = {}
  local ok, err = xpcall(function()
    local opened, why = lab.open(player, id)
    if not opened then
      entry.open_failed = type(why) == "table" and tostring(why[1]) or tostring(why)
      entry.player = { connected = player.connected, character = player.character ~= nil, driving = player.driving }
    end
  end, function(message)
    return tostring(message) .. " @ " .. corpus_trace()
  end)
  if not ok then
    entry.error = tostring(err)
    pcall(lab.discard, player)
  end
  return json(entry)
end

-- Performance tool (tools/tests/perf_large.py): open, wire up and close a design of any size. The player is the joined one, or on a server with
-- nobody a stand-in that is on the editor force the way a real editor is (so the research of everything is done too).
local function perf_player()
  local real = game.players[1]
  if real then
    return real
  end
  return { index = 1000, force = game.forces.player, teleport = function() end }
end

function api.perf_enable(on)
  storage.lb.perf = on and true or nil
  return json({ perf = storage.lb.perf == true })
end

-- (for the tools) writes out the graph of each spoil round of a reading, script-output/spoil_round_N.lua, to solve it away from the game.
function api.dump_spoil_rounds(on)
  storage.lb.dump_spoil_rounds = on and true or nil
  return json({ dump = storage.lb.dump_spoil_rounds == true })
end

-- Test helpers for the opening of an editing area a few steps at a time.
function api.lab_open_player_async(definition_id)
  local ok, err = lab.open_async(game.players[1], definition_id)
  return json({ ok = ok, error = err })
end

function api.lab_commit_player_async()
  local ok, err = lab.commit_async(game.players[1], false)
  return json({ ok = ok, error = err })
end

-- The elements the design has now, and whether a save is under way.
function api.lab_committing(definition_id)
  local root = storage.lb.lab
  local stored = library.peek(definition_id)
  local count = 0
  for _ in pairs(stored and stored.elements or {}) do
    count = count + 1
  end
  return json({ committing = root.committing ~= nil and root.committing[1] ~= nil, open = root.open[1] ~= nil, elements = count,
    stage = root.committing and root.committing[1] and root.committing[1].stage or nil, done_tick = root.last_commit_tick,
    tick = game.tick,
    bar = game.players[1] and game.players[1].gui.screen["lb-progress"] ~= nil })
end

-- The supplies of the editing area in a box: how many, and whether any item is on two of them (tools/tests/editor_test.py).
function api.supply_items_near(x1, y1, x2, y2)
  local surface = game.surfaces["living-blueprints-lab"]
  local seen, overlap, count, list = {}, false, 0, {}
  for _, entity in pairs(surface.find_entities_filtered({ name = "lb-supply", area = { { x1, y1 }, { x2, y2 } } })) do
    count = count + 1
    local settings = supply.read(entity)
    local names, own = {}, {}
    for _, side in ipairs({ settings.left or {}, settings.right or {} }) do
      for _, item in ipairs(side) do
        local name = item.name or item
        if not own[name] then
          own[name] = true
          names[#names + 1] = name
          if seen[name] then
            overlap = true
          end
        end
      end
    end
    for name in pairs(own) do
      seen[name] = true
    end
    list[#list + 1] = table.concat(names, ",")
  end
  return json({ count = count, overlap = overlap, items = list })
end

function api.wire_async_start()
  return json({ ok = wire.start_async(game.players[1]) })
end

function api.wire_async_state()
  local root = storage.lb.lab
  return json({ wiring = root.wiring ~= nil and root.wiring[1] ~= nil,
    bar = game.players[1] and game.players[1].gui.screen["lb-progress"] ~= nil })
end

-- What the blueprint library offers a script (a probe for tools/tests/library_probe.py).
function api.library_probe()
  local player = game.players[1]
  local out = {}
  local ok, count = pcall(function() return #player.blueprints end)
  out.player_records = ok and count or tostring(count)
  local ok2, count2 = pcall(function() return #game.blueprints end)
  out.game_records = ok2 and count2 or tostring(count2)
  local info = {}
  for _, record in ipairs(player.blueprints) do
    local ok3, text = pcall(function() return record.type .. ":" .. tostring(record.label) .. ":write=" .. tostring(record.valid_for_write) end)
    info[#info + 1] = ok3 and text or tostring(text)
  end
  out.player = info
  local ginfo = {}
  for _, record in ipairs(game.blueprints) do
    local ok4, text = pcall(function() return record.type .. ":" .. tostring(record.label) .. ":write=" .. tostring(record.valid_for_write) end)
    ginfo[#ginfo + 1] = ok4 and text or tostring(text)
  end
  out.game = ginfo
  return json(out)
end

function api.lab_opening()
  local root = storage.lb.lab
  return json({ opening = root.opening ~= nil and root.opening[1] ~= nil, open = root.open[1] ~= nil,
    stage = root.opening and root.opening[1] and root.opening[1].stage or nil,
    index = root.opening and root.opening[1] and root.opening[1].index or nil,
    opened_tick = root.open[1] and root.open[1].opened_tick or nil,
    belts = game.surfaces["living-blueprints-lab"] and game.surfaces["living-blueprints-lab"].count_entities_filtered({ name = "transport-belt" }) or 0,
    bar = game.players[1] and game.players[1].gui.screen["lb-progress"] ~= nil })
end

-- The book of every design for the blueprint library: what is in it (tools/tests/gui_test.py).
function api.book_check(spares)
  local player = game.players[1]
  local ids = {}
  for id in pairs(library.read_all()) do
    ids[#ids + 1] = id
  end
  local given = exchange.give_book(player, ids, spares)
  local book = player.cursor_stack
  local filled, empty = 0, 0
  local inside = book.valid_for_read and book.is_blueprint_book and book.get_inventory(defines.inventory.item_main)
  local function count(inventory)
    for slot = 1, #inventory do
      local item = inventory[slot]
      if item.valid_for_read then
        if item.is_blueprint_book then
          count(item.get_inventory(defines.inventory.item_main))
        elseif item.is_blueprint_setup() then
          filled = filled + 1
        else
          empty = empty + 1
        end
      end
    end
  end
  if inside then
    count(inside)
  end
  local label = book.valid_for_read and book.label or nil
  player.clear_cursor()
  return json({ given = given, filled = filled, empty = empty, label = label, designs = #ids })
end

function api.perf_open(id)
  local opened, why = lab.open(perf_player(), id)
  return json({ ok = opened, why = type(why) == "table" and tostring(why[1]) or why })
end

function api.perf_wire()
  local ok, report = pcall(wire.run, perf_player())
  if not ok then
    return json({ error = tostring(report) })
  end
  return json({ inputs = report.inputs, outputs = report.outputs, lines = report.lines })
end

-- Copies the whole editing area as Ctrl+C does and times what the mod does for it (tools/tests/perf_large.py).
function api.perf_copy()
  local player = perf_player()
  local surface, area = lab.editing_area(player)
  local holder = game.create_inventory(1)
  local stack = holder[1]
  stack.set_stack({ name = "blueprint" })
  local mapping = stack.create_blueprint({ surface = surface, force = player.force,
    area = box_of(area) })
  local timer = helpers.create_profiler()
  lab.tag_copied_children(player, stack, mapping)
  timer.stop()
  log({ "", "living-blueprints: copying, children tagged: ", timer })
  timer.reset()
  supply.tag_blueprint(stack, mapping)
  timer.stop()
  log({ "", "living-blueprints: copying, supplies tagged: ", timer })
  holder.destroy()
  return json({ ok = true })
end

-- What the main window's parts cost, written to the log: building it whole, refreshing it, each tab, the production totals.
function api.perf_gui()
  local player = game.players[1]
  local shared = gui_shared
  local timer = helpers.create_profiler()
  local function mark(name)
    timer.stop()
    log({ "", "living-blueprints: gui, ", name, ": ", timer })
    timer.reset()
  end
  timer.reset()
  production.totals()
  mark("production totals")
  gui.build(player)
  mark("build the main window")
  gui.refresh_main(player)
  mark("refresh with nothing changed")
  for index = 1, 3 do
    gui.rebuild_tab(player, index)
    timer.reset()
    gui.rebuild_tab(player, index)
    mark("show tab " .. index)
    gui.refresh_main(player)
    mark("refresh tab " .. index .. " with nothing changed")
  end
  local frame = player.gui.screen["lb-frame"]
  for index, builder in ipairs({ shared.designs_tab, shared.placements_tab, shared.production_tab }) do
    local holder = player.gui.screen.add({ type = "frame", name = "lb-perf-holder", direction = "vertical" })
    timer.reset()
    builder(holder, player)
    mark("tab " .. index)
    holder.destroy()
  end
  return json({ ok = frame ~= nil })
end

function api.perf_commit()
  local summary, err = lab.commit(perf_player())
  return json({ ok = summary ~= nil, error = err })
end

-- Places the design in the world at (x, y) and synchronises it once (what the placing of a design costs), then again (nothing to do).
function api.perf_place(id, x, y)
  local timer = helpers.create_profiler()
  local function mark(name)
    timer.stop()
    log({ "", "living-blueprints: placing, ", name, ": ", timer })
    timer.reset()
  end
  local definitions = library.read_all()
  mark("reading the library")
  local instance = instances.register(definitions, id, game.surfaces.nauvis, "player", { x = x, y = y }, 0)
  mark("registering the placement")
  local plan = sync.instance(instance.id, definitions)
  mark("the first sync")
  local again = sync.instance(instance.id, definitions)
  mark("the second sync")
  return json({ instance = instance.id, actions = plan and #plan.actions or 0, again = again and #again.actions or 0 })
end

function api.perf_close()
  pcall(lab.discard, perf_player())
  return json({ ok = true })
end

-- Wire-up state test: "wire" wires the open design up and reports; "clear" removes everything except the machines with a
-- recipe, their inserters and the belts (what is left of a design after the noise is cleaned up); "close" discards.
function api.wire_state_run(what)
  local player = game.players[1]
  if what == "close" then
    lab.discard(player)
    return json({ ok = true })
  end
  local surface, area = lab.editing_area(player)
  if what == "clear" then
    local kept = 0
    for _, entity in pairs(surface.find_entities_filtered({ area = area, type = "resource", invert = true })) do
      local ok, recipe = pcall(function() return entity.get_recipe() end)
      local keep = entity.type == "transport-belt" or entity.type == "inserter" or (ok and recipe)
      if supply.is_supply(entity.name) then
        -- Left standing, set to something no machine here needs (what an earlier wire-up for other machines left).
        if next(supply.read(entity).left) then
          supply.configure(entity, { "copper-plate" }, { "copper-plate" })
        end
      elseif entity.type ~= "character" and not keep then
        supply.destroy_part(entity)
      elseif entity.type == "assembling-machine" and not (ok and recipe) then
        entity.destroy()
      else
        kept = kept + 1
      end
    end
    return json({ kept = kept })
  end
  local report = wire.run(player)
  return json({ inputs = report.inputs, outputs = report.outputs, skipped = report.skipped, lines = report.lines,
    wanting = report.wanting, startable = report.startable, feeds = report.feeds, existing = report.existing,
    reconfigured = report.reconfigured, items = report.items })
end

-- Stage 3: wires the open design up twice, reports what stands in it, and closes it.
function api.corpus_wire(id)
  local player = game.players[1]
  local entry = {}
  local ok, err = xpcall(function()
    local surface, area = lab.editing_area(player)
    local function count(filter)
      filter.area = area
      return surface.count_entities_filtered(filter)
    end
    entry.belts = count({ type = { "transport-belt", "underground-belt", "splitter" } })
    entry.inserters = count({ type = "inserter" })
    entry.crafters = count({ type = { "assembling-machine", "furnace" } })
    entry.fluid_machines = count({ type = { "chemical-plant", "oil-refinery" } })
    entry.pipes = count({ type = { "pipe", "pipe-to-ground" } })
    entry.chests_before = count({ name = "infinity-chest" })
    local changed, why, detail = lab.has_changes(player)
    entry.changed = changed and why or nil
    entry.changed_detail = detail
    entry.pick_nil, entry.pick_belt, entry.pick_other = 0, 0, 0
    for _, inserter in pairs(surface.find_entities_filtered({ area = area, type = "inserter" })) do
      local target = inserter.pickup_target
      if not target then
        entry.pick_nil = entry.pick_nil + 1
      elseif target.type == "transport-belt" or target.type == "underground-belt" or target.type == "splitter" then
        entry.pick_belt = entry.pick_belt + 1
      else
        entry.pick_other = entry.pick_other + 1
      end
    end
    local report = wire.run(player)
    entry.inputs, entry.outputs = report.inputs, report.outputs
    entry.fluid_inputs, entry.fluid_outputs = report.fluid_inputs, report.fluid_outputs
    entry.items, entry.skipped = report.items, report.skipped
    entry.lines, entry.wanting, entry.startable, entry.producing, entry.feeds = report.lines, report.wanting,
      report.startable, report.producing, report.feeds
    entry.chests_after = count({ name = "infinity-chest" })
    -- A second run must not add a second supply.
    local again = wire.run(player)
    entry.rerun_added = again.inputs + again.outputs + again.fluid_inputs + again.fluid_outputs
    lab.discard(player)
  end, function(message)
    return tostring(message) .. " @ " .. corpus_trace()
  end)
  if not ok then
    entry.error = tostring(err)
    pcall(lab.discard, player)
  end
  library.remove(id)
  return json(entry)
end

-- Exports a design with what it contains, imports the string again (as copies), and describes what came back:
-- the designs with their group, the designs inside each, and how many test parts each has.
-- Why a design cannot be deleted (a message key), or false.
function api.delete_blocker(definition_id)
  local key = gui_shared.delete_blocker(definition_id)
  return json({ key = key or false })
end

-- What a design makes with the given parameter values, as a sorted list of "name:recipe@x,y".
function api.params_expand(definition_id, overrides, whole)
  local list = {}
  if whole then
    for _, element_state in pairs(expand_core.local_elements(library.read_all(), definition_id, overrides)) do
      list[#list + 1] = element_state
    end
    return json(list)
  end
  for _, element_state in pairs(expand_core.local_elements(library.read_all(), definition_id, overrides)) do
    list[#list + 1] = string.format("%s:%s@%g,%g", element_state.name, tostring(element_state.settings and element_state.settings.recipe or ""),
      element_state.position.x, element_state.position.y)
  end
  table.sort(list)
  return json(list)
end

-- Lays the first copy of the child design waiting in the open edit again as a row.
function api.lab_loop(direction, count, gap)
  local player = game.players[1]
  local waiting = lab.pending_links(player)
  local added = lab.set_loop(player, { pending = waiting[1].id }, direction, count, gap or 0)
  return json({ added = added })
end

-- A design exported and imported again: what its copy makes with the given parameter values compared with what it makes.
function api.params_roundtrip(definition_id, overrides)
  local function signature(id)
    local list = {}
    for _, element_state in pairs(expand_core.local_elements(library.read_all(), id, overrides)) do
      list[#list + 1] = element_state.name .. ":" .. tostring(element_state.settings and element_state.settings.recipe or "")
    end
    table.sort(list)
    return table.concat(list, ",")
  end
  local text = exchange.export_string({ definition_id })
  local created = exchange.import(text, { copies = true }) or {}
  local copy
  for _, id in ipairs(created) do
    if library.read(id).name:find(library.read(definition_id).name, 1, true) and id ~= definition_id then
      copy = id
    end
  end
  local original = library.read(definition_id)
  local imported = copy and library.read(copy)
  return json({ same = copy ~= nil and signature(copy) == signature(definition_id), signature = signature(definition_id),
    params = imported and #(imported.params or {}) or 0, expected = #(original.params or {}),
    bound = imported and imported.bindings and 1 or 0, copy = copy })
end

function api.exchange_roundtrip(definition_id)
  local definitions = library.read_all()
  local set = {}
  local function add(id)
    if not set[id] then
      set[id] = true
      for _, link in pairs(definitions[id].children or {}) do
        add(link.definition)
      end
    end
  end
  add(definition_id)
  local text = exchange.export_string({ definition_id })
  local before = {}
  for id in pairs(set) do
    before[#before + 1] = definitions[id].name
  end
  local created = exchange.import(text, { copies = true }) or {}
  local result = {}
  for _, id in ipairs(created) do
    local definition = library.read(id)
    local inside = {}
    for _, link in pairs(definition.children or {}) do
      local child = library.read(link.definition)
      inside[#inside + 1] = (child and child.name or "?") .. (link.loop and ("#" .. link.loop.count) or "")
    end
    table.sort(inside)
    result[#result + 1] = { name = definition.name, group = definition.group, inside = inside,
      tests = #(definition.tests or {}), parts = table_size(definition.elements) }
  end
  table.sort(result, function(a, b)
    return a.name < b.name
  end)
  table.sort(before)
  -- The copies are taken away again, so the game is as it was.
  for _, id in ipairs(created) do
    library.remove(id)
  end
  return json({ before = before, after = result })
end

-- Imports a string the way the window does (matching by uuid and content); `options` as in exchange.import. Returns what was done.
function api.import_text(text, options)
  local created, reason, report = exchange.import(text, options)
  local out = { created = created and #created or 0, reason = reason, ids = created }
  if report then
    out.new, out.same, out.replaced, out.skipped, out.blocked = report.new, report.same, report.replaced, report.skipped, report.blocked
    out.conflicts = report.conflicts
    out.debug = report.debug
  end
  return json(out)
end

-- A string that is a blueprint with the data of an export in a shape no export gives: the import must refuse it quietly.
function api.crafted_import(kind)
  local inventory = game.create_inventory(1)
  inventory[1].set_stack({ name = "blueprint", count = 1 })
  local meta = ({ empty = {}, number = 5, text = "x", nolink = { uuid = "u", links = { { id = "a", child = "b" } } },
    group_number = { uuid = "g1", group = 5 }, group_table = { uuid = "g2", group = {} }, snap_text = { uuid = "g3", snap = "x" },
    params_number = { uuid = "g4", params = 5 }, params_bad = { uuid = "g5", params = { 5 } }, tests_name = { uuid = "g6", tests = { { x = 0, y = 0, name = {} } } },
    bindings_number = { uuid = "h1", params = { { id = "p", name = "p", type = "number" } }, bindings = { e1 = 5 } },
    bindings_when = { uuid = "h2", params = { { id = "p", name = "p", type = "number" } }, bindings = { e1 = { when = 5, sets = 5 } } },
    loop_noindex = { uuid = "h3", params = { { id = "p", name = "p", type = "number" } },
      links = { { id = "a", child = "b", x = 0, y = 0, loop = { id = "L", count_param = "p" } }, { id = "b", child = "b", x = 4, y = 0, loop = { id = "L", count_param = "p" } } } },
    loop_grid = { uuid = "h4", links = { { id = "a", child = "b", x = 0, y = 0, loop = { id = "L", index = 1, grid = 5 } } } },
    when_number = { uuid = "h5", links = { { id = "a", child = "b", x = 0, y = 0, when = { 5 } } } },
    link_params_scalar = { uuid = "i1", params = { { id = "p", name = "p", type = "boolean" } },
      links = { { id = "a", child = "b", x = 0, y = 0, when = { { param = "p", op = "truthy" } }, params = { x = 5 } } } },
    options_true = { uuid = "i2", params = { { id = "p", name = "p", type = "choice", options = { true } } } },
    options_table = { uuid = "i3", params = { { id = "p", name = "p", type = "choice", options = { {} }, default = {} } } },
    entity_unknown = { uuid = "i4", params = { { id = "p", name = "p", type = "entity", default = "no-such-entity" } } },
    kind_unknown = { uuid = "i5", params = { { id = "p", name = "p", type = "weird" } } },
    binding_name_choice = { uuid = "j2", params = { { id = "p", name = "p", type = "choice", options = { "no-such-entity" } } }, bindings = { e1 = { sets = { { param = "p", path = "name" } } } } },
    binding_path = { uuid = "j1", params = { { id = "p", name = "p", type = "number" } }, bindings = { e1 = { sets = { { param = "p", path = "position.x" } } } } },
    options_number = { uuid = "h6", params = { { id = "p", name = "p", type = "choice", options = 5, default = {} } } },
    link_rotation = { uuid = "g7", links = { { id = "a", child = "b", x = 0, y = 0, rotation = "r", loop = 5, params = 5, when = 5, design_param = 5 } } } })[kind]
  inventory[1].set_blueprint_entities({ { entity_number = 1, name = "wooden-chest", position = { x = 0.5, y = 0.5 }, tags = { lb_meta = meta, lb_el = "e1" } } })
  local text = inventory[1].export_stack()
  inventory.destroy()
  local created, reason = exchange.import(text, {})
  return json({ created = created and #created or 0, reason = reason })
end

-- Drops one placement (for tests that leave no placement behind them for the next to wait on).
function api.drop_instance(instance_id)
  instances.remove(instance_id)
  return json({ ok = true })
end

-- Drops every placement (for tests that then remove the designs they placed).
function api.drop_instances()
  for _, instance in ipairs(instances.sorted()) do
    instances.remove(instance.id)
  end
  return json({ ok = true })
end

-- The text of an export, as data (short ones go through the console).
function api.export_text_json(ids)
  return json({ text = exchange.export_string(ids) or "" })
end

-- Takes the designs out of a design (the link, not the parts), as if the design had never held them.
function api.drop_links(definition_id)
  local definition = library.read(definition_id)
  definition.children = {}
  library.write(definition)
  return json({ ok = true })
end

-- An export kept in the game (a long text does not go through the console), to be imported again with import_kept.
function api.keep_export(ids)
  storage.lb.kept_export = exchange.export_string(ids)
  return json({ length = storage.lb.kept_export and #storage.lb.kept_export or 0 })
end

function api.import_kept(options)
  return api.import_text(storage.lb.kept_export, options)
end

-- What a design is, in short (for tests of the exchange).
function api.design_info(definition_id)
  local definition = library.read(definition_id)
  if not definition then
    return json({ exists = false })
  end
  local parts, children = 0, {}
  for _ in pairs(definition.elements) do
    parts = parts + 1
  end
  for _, link in pairs(definition.children or {}) do
    children[#children + 1] = link.definition
  end
  table.sort(children)
  local links = {}
  for link_id, link in pairs(definition.children or {}) do
    links[#links + 1] = link_id .. "@" .. link.position.x .. "," .. link.position.y
  end
  table.sort(links)
  return json({ exists = true, id = definition.id, name = definition.name, uuid = definition.uuid, version = definition.version, parts = parts,
    children = children, params = #(definition.params or {}), links = links })
end

-- The designs with a name (a name may be there more than once after "keep both"), as { id, name, uuid, version }.
function api.designs_named(name)
  local list = {}
  for id, definition in pairs(library.peek_all()) do
    if definition.name == name or definition.name:sub(1, #name + 1) == name .. " " then
      list[#list + 1] = { id = id, name = definition.name, uuid = definition.uuid, version = definition.version }
    end
  end
  table.sort(list, function(a, b)
    return a.name < b.name
  end)
  return json(list)
end

function api.remove_design(definition_id)
  library.remove(definition_id)
  return json({ ok = true })
end

-- Sets the designs tab's search text and sort order, as the player does, and shows the window.
function api.design_view(text, sort)
  storage.lb.design_view = storage.lb.design_view or {}
  storage.lb.design_view[1] = { text = text, sort = sort }
  gui.build(game.players[1])
  return api.gui_state()
end

local function shared_find(element, name)
  for _, child in pairs(element.children) do
    if child.name == name then
      return child
    end
    local deeper = shared_find(child, name)
    if deeper then
      return deeper
    end
  end
end

-- The names of the elements of a window that start with a prefix.
function api.gui_names(window, prefix)
  local found = {}
  local function walk(element)
    for _, child in pairs(element.children) do
      if child.name and child.name:sub(1, #prefix) == prefix then
        found[#found + 1] = child.name
      end
      walk(child)
    end
  end
  local frame = game.players[1].gui.screen[window]
  if frame then
    walk(frame)
  end
  table.sort(found)
  return json({ names = found })
end

-- Enter in a text field of a window.
function api.gui_confirm(window, field)
  local frame = game.players[1].gui.screen[window]
  local box = frame and shared_find(frame, field)
  if box then
    gui.confirmed(game.players[1], box)
  end
  return json({ confirmed = box ~= nil })
end

function api.gui_type(window, field, text)
  local frame = game.players[1].gui.screen[window]
  local box = frame and shared_find(frame, field)
  if box then
    box.text = text
  end
  return json({ typed = box ~= nil })
end

-- What the undo of a placement does: its buildings go, and the game says so with the undo event.
function api.undo_instance(instance_id)
  local instance = instances.get(instance_id)
  local surface = instance and game.surfaces[instance.surface_index]
  if not surface then
    return json({ error = "unknown instance" })
  end
  local actions = {}
  for _, state in pairs(instance.base) do
    if state.name and state.position then
      for _, found in pairs(surface.find_entities_filtered({ position = state.position, radius = 0.6, type = "resource", invert = true })) do
        if found.name == state.name or (found.type == "entity-ghost" and found.ghost_name == state.name) then
          actions[#actions + 1] = { type = "built-entity", surface_index = surface.index,
            target = { name = state.name, position = { x = state.position.x, y = state.position.y } } }
          found.destroy()
        end
      end
    end
  end
  undo.apply(actions)
  return json({ undone = #actions, tracked = instances.get(instance_id) ~= nil })
end

function api.duplicate(definition_id)
  local id = library.duplicate(definition_id)
  return json({ id = id, name = id and library.read(id).name })
end

-- Fills the infinity chest panel as a player would (the item of one slot, and the sink switch) and lets the
-- mod react to it; a script cannot raise the interface's own events.
function api.infinity_set(slot, item, sink)
  local player = game.players[1]
  local frame = player.gui.relative["lb-infinity-a"] or player.gui.relative["lb-infinity-b"]
  if not frame then
    return json({ error = "no panel" })
  end
  local button = shared_find(frame, "lb-inf-item-" .. slot)
  button.elem_value = item
  shared_find(frame, "lb-inf-mode").switch_state = sink and "right" or "left"
  infinity.changed(player, button)
  return json({ filters = player.opened.infinity_container_filters })
end

-- (for tests) the earlier versions of a design (see runtime/library/versions.lua), newest first, and what is kept in all.
function api.versions_of(definition_id)
  return json({ list = library.versions_of(definition_id), stats = library.versions.stats() })
end

-- (for tests) a smaller budget of parts for all versions together, or nil for the usual one.
function api.versions_budget(value)
  library.versions.set_budget(value)
  return json({ stats = library.versions.stats() })
end

-- (for tests) whether two versions of a design (indexes, or "now" for the design itself) hold the same table for a part: what keeps many versions
-- small. Gives how many parts they share and how many each has.
function api.versions_shared(definition_id, a, b)
  local function pick(which)
    return which == "now" and library.peek(definition_id) or library.version(definition_id, which)
  end
  local first, second = pick(a), pick(b)
  if not (first and second) then
    return json({ error = "missing" })
  end
  local shared_count, first_count, second_count = 0, 0, 0
  for id, element in pairs(first.elements or {}) do
    first_count = first_count + 1
    if rawequal(second.elements and second.elements[id], element) then
      shared_count = shared_count + 1
    end
  end
  for _ in pairs(second.elements or {}) do
    second_count = second_count + 1
  end
  return json({ shared = shared_count, first = first_count, second = second_count })
end

-- (for tests) a version's Restore button and the question's answer, as the player gives them.
function api.versions_restore(definition_id, index)
  local player = game.players[1]
  gui.versions_restore_asked(player, { definition = definition_id, index = index })
  local asked = player.gui.screen["lb-confirm"] ~= nil
  gui.versions_restore(player, { definition = definition_id, index = index })
  return json({ asked = asked, open = lab.open_for(player), sprite = helpers.is_valid_sprite_path("lb-history") })
end

-- (for tests) the newest item of the player's undo queue: how many items, and the tag of the window's marker on it.
function api.undo_queue_state()
  local stack = game.players[1].undo_redo_stack
  local count = stack.get_undo_item_count()
  return json({ count = count, tag = count > 0 and stack.get_undo_tag(1, 1, "lb-undo") or nil })
end

-- (for tests) what Ctrl+Z does with that item once the game has built the marker again: what the tag stands for is taken back.
function api.undo_queue_apply()
  local player = game.players[1]
  local stack = player.undo_redo_stack
  local id = stack.get_undo_item_count() > 0 and stack.get_undo_tag(1, 1, "lb-undo") or nil
  if id then
    gui.undo_from_queue(player, id)
  end
  return json({ id = id })
end

-- (for tests) what Ctrl+Y does after that: the mod's newest step taken back is done again (see gui.redo_latest), and is in the undo queue anew.
function api.redo_latest()
  local player = game.players[1]
  local done = gui.redo_latest(player)
  local stack = player.undo_redo_stack
  return json({ done = done, tag = stack.get_undo_item_count() > 0 and stack.get_undo_tag(1, 1, "lb-undo") or nil })
end

-- (for tests) the research of the editing area as it is: what the player set (kept in the game, applied whenever an edit opens) and what the editing
-- force has. A test that sets it hands it back with research_restore, so what it sets does not stay for the suites after it.
local RESEARCH_PROPERTIES = { "inserter_stack_size_bonus", "bulk_inserter_capacity_bonus", "belt_stack_size_bonus", "mining_drill_productivity_bonus" }
function api.research_snapshot()
  local force = game.forces["lb-editor"]
  local values = {}
  for _, property in ipairs(RESEARCH_PROPERTIES) do
    values[property] = force and force[property] or 0
  end
  return json({ settings = storage.lb.research, values = values })
end

-- Sets the values (a table of research keys -> number, as the research window keeps them) the way the player does: kept, and put on the force.
function api.research_set(settings)
  storage.lb.research = settings
  lab.apply_research_settings(game.forces["lb-editor"])
  return json({ ok = true })
end

function api.research_restore(snapshot)
  storage.lb.research = snapshot.settings
  local force = game.forces["lb-editor"]
  for property, value in pairs(snapshot.values) do
    force[property] = value
  end
  return json({ ok = true })
end

-- Moves a slider of the research window to a value, as the player does (tools/tests/editor_test.py).
function api.research_slider(key, value)
  local player = game.players[1]
  local frame = player.gui.screen["lb-research"]
  local slider = frame and find_named(frame, "lb-research-" .. key)[1]
  if not slider then
    return json({ window = frame ~= nil, found = false })
  end
  slider.slider_value = value
  gui.research_changed(player, slider)
  local bonus = key == "inserter" and player.force.inserter_stack_size_bonus or nil
  return json({ window = true, found = true, bonus = bonus, shown = find_named(frame, "lb-research-value-" .. key)[1].caption })
end

-- (for tests) types into the search of the main window as a player does (the game raises no event for a text set by a script), and lists the item
-- pictures and the placement cards the open tab shows then.
function api.gui_search(text)
  local player = game.players[1]
  local frame = player.gui.screen["lb-frame"]
  local box = frame and find_named(frame, "lb-design-search")[1]
  if box then
    box.text = text
    gui.meta_text_changed(player, box)
  end
  frame = player.gui.screen["lb-frame"]
  local tabs = frame and find_named(frame, "lb-tabs")[1]
  local content = tabs and tabs.tabs[tabs.selected_tab_index or 1] and tabs.tabs[tabs.selected_tab_index or 1].content
  local items, cards = {}, 0
  local function walk(element)
    -- (an item of the production tab)
    if element.type == "sprite-button" and element.name:find("^lb%-prod%-item%-%d") then
      items[#items + 1] = element.sprite
    end
    -- (a row of a list: see list_row)
    if element.type == "frame" and element.tags and element.tags.lb_row then
      cards = cards + 1
    end
    for _, child in pairs(element.children) do
      walk(child)
    end
  end
  if content then
    walk(content)
  end
  table.sort(items)
  return json({ items = items, cards = cards })
end

function api.gui_select_tab(index)
  local player = game.players[1]
  local frame = player.gui.screen["lb-frame"]
  local tabs = frame and find_named(frame, "lb-tabs")[1]
  if tabs then
    tabs.selected_tab_index = index
    storage.lb.tabs = storage.lb.tabs or {}
    storage.lb.tabs[player.index] = index
    gui.fill_selected_tab(player)
  end
  return api.gui_state()
end

-- What the players set for an item of the production (see production.setting).
function api.production_setting(key)
  return json(production.setting(key))
end

-- Test stand-in for a check box ticked or cleared (the production tab's): its name, its new state, and the item it is for.
function api.gui_checked(name, state, key)
  gui.production_checked(game.players[1], { name = name, state = state, tags = { key = key } })
  return api.gui_state()
end

function api.gui_click(name, tags, right)
  gui.click_button = right and defines.mouse_button_type.right or nil
  gui.click(game.players[1], { name = name, tags = tags or {} })
  gui.click_button = nil
  return api.gui_state()
end

-- (for tests) a click on the map as the click input brings it: it first closes the window a click on a name opened (see map.close_clicked_info).
function api.map_click_input(x, y)
  local player = game.players[1]
  map.close_clicked_info(player, game.tick)
  local pressed = map_actions.click(player, { x = x, y = y }, gui.click)
  return json({ pressed = pressed })
end

function api.map_click(x, y)
  local player = game.players[1]
  local button = map.button_at(player, { x = x, y = y })
  local pressed = map_actions.click(player, { x = x, y = y }, gui.click)
  return json({ hit = button ~= nil, action = button and button.action, pressed = pressed,
    count = #(storage.lb.map_buttons and storage.lb.map_buttons[1] or {}) })
end

-- Clicks on the first conflicted part of a placement, as a player does in the world, and says what the visual merge
-- window then shows: its pictures, the buildings set up in each, and its switches.
-- The visual merge as it stands: whether it is open, the part it shows, and how many small conflict buttons are drawn.
function api.merge_part_state()
  local session = storage.lb.merge_part and storage.lb.merge_part[1]
  local buttons = 0
  for _, button in ipairs(storage.lb.map_buttons and storage.lb.map_buttons[1] or {}) do
    -- (those of the game view: the map has its own of each, see placements/map.lua)
    if button.action == "lb-merge-part-open" and button.view ~= "chart" then
      buttons = buttons + 1
    end
  end
  return json({ window = game.players[1].gui.screen["lb-merge-part"] ~= nil, first = session and session.first,
    group = session and #session.group, buttons = buttons })
end

function api.merge_part_click(instance_id, pick)
  local player = game.players[1]
  local instance = instances.get(instance_id)
  local item = instance and instance.conflicts[1]
  local side = item and (item.states.design or item.states.mine or item.states.base)
  if not side then
    return json({ error = "no conflict" })
  end
  player.clear_cursor()
  local opened = map_actions.conflict_click(player, side.position)
  local frame = player.gui.screen["lb-merge-part"]
  if frame and pick then
    gui.click(player, { name = "lb-merge-part-pick-" .. item.element_id, tags = { element = item.element_id }, valid = true })
    frame = player.gui.screen["lb-merge-part"]
  end
  local views = {}
  for view = 1, 3 do
    local camera = frame and shared_find(frame, "lb-merge-view-" .. view)
    local count = 0
    if camera then
      local scratch = game.surfaces[camera.surface_index]
      count = #scratch.find_entities_filtered({ position = camera.position, radius = 6 })
    end
    views[view] = count
  end
  return json({ opened = opened, window = frame ~= nil, views = views,
    switches = frame and #find_named(frame, "lb-merge-part-pick-" .. item.element_id) or 0, element = item.element_id })
end

-- Chooses an icon in a slot of the editing panel, as the player does; says how many icons the preview draws and
-- whether the editor's action buttons sit in their own row, apart from the name and its pen.
function api.icon_pick(slot, name)
  local player = game.players[1]
  local frame = player.gui.screen["lb-banner"]
  local button = frame and shared_find(frame, "lb-meta-icon-" .. slot)
  if not button then
    return json({ error = "no panel" })
  end
  button.elem_value = name and { type = "item", name = name } or nil
  gui.meta_icon_changed(player, button)
  local preview = shared_find(frame, "lb-meta-icon-preview")
  local count = 0
  for _, child in pairs(shared_find(preview, "lb-meta-icon-box").children) do
    count = count + #child.children
  end
  local filler = shared_find(frame, "lb-actions-filler")
  local pen = shared_find(frame, "lb-meta-name-edit")
  return json({ icons = count, pushed = filler ~= nil and pen ~= nil and filler.parent ~= pen.parent })
end

-- Turns the infinity pipe at a place, as R over it does; says its new name and what it joins.
function api.pipe_turn(surface_name, x, y)
  local surface = game.surfaces[surface_name]
  local pipe = surface.find_entities_filtered({ name = { "infinity-pipe", "lb-infinity-pipe", "lb-infinity-pipe-h" }, position = { x, y }, radius = 0.4 })[1]
  if not pipe then
    return json({ error = "no pipe" })
  end
  local turned = supply.turn_pipe(pipe)
  local joins = {}
  for _, connection in ipairs(turned.get_fluid_box_pipe_connections(1)) do
    joins[#joins + 1] = (connection.target_position.x > x + 0.5 and "E") or (connection.target_position.x < x - 0.5 and "W")
      or (connection.target_position.y > y + 0.5 and "S") or "N"
  end
  table.sort(joins)
  return json({ name = turned.name, joins = table.concat(joins) })
end

-- A click on the map queued as the input event does, with or without a click on a window in the same tick; counts the
-- clicks that reached the buttons (the stand-in press counts them).
function api.map_click_race(with_window_click)
  local player = game.players[1]
  storage.lb.map_clicks = nil
  storage.lb.gui_click_tick = nil
  if with_window_click then
    map_actions.note_gui_click(player.index, game.tick)
  end
  map_actions.queue(player, { x = 0, y = 0 }, game.tick)
  local pressed = 0
  local original = map_actions.click
  map_actions.click = function()
    pressed = pressed + 1
  end
  map_actions.flush(game.tick + 1, nil)
  map_actions.click = original
  return json({ pressed = pressed })
end

-- The first button drawn on the map for the joined player, as its centre.
function api.map_button(action)
  map.refresh()
  -- (the one of the view the player looks at: the map has its own, larger when zoomed out, see placements/map.lua)
  local view = game.players[1].render_mode == defines.render_mode.chart and "chart" or "game"
  for _, button in ipairs(storage.lb.map_buttons and storage.lb.map_buttons[1] or {}) do
    if button.action == action and (button.view == nil or button.view == view) then
      return json({ x = (button.left + button.right) / 2, y = (button.top + button.bottom) / 2,
        surface_index = button.surface_index, width = button.right - button.left, view = button.view })
    end
  end
  return json({})
end

-- (for tests) the "open the design" button of the placement of a design, in the view the player looks at.
function api.map_button_of(definition_id, action)
  map.refresh()
  local view = game.players[1].render_mode == defines.render_mode.chart and "chart" or "game"
  for _, button in ipairs(storage.lb.map_buttons and storage.lb.map_buttons[1] or {}) do
    local instance = button.tags and button.tags.instance and instances.get(button.tags.instance)
    local of = button.tags and (button.tags.definition or (instance and instance.definition))
    if button.action == (action or "lb-open-def") and of == definition_id and (button.view == nil or button.view == view) then
      return json({ x = (button.left + button.right) / 2, y = (button.top + button.bottom) / 2, view = button.view, left = button.left,
        right = button.right })
    end
  end
  return json({})
end

-- Runs a chat command as the joined player, so its output appears in their chat.
function api.command(name, text)
  console.dispatch(name, game.players[1], text or "")
  return json({ ran = name })
end

-- Chooses a tab of the main window (1 = Designs, 2 = Placements) and rebuilds it.
function api.gui_tab(index)
  local player = game.players[1]
  storage.lb.tabs = storage.lb.tabs or {}
  storage.lb.tabs[player.index] = index
  gui.build(player)
  return api.gui_state()
end

function api.gui_overlay(state)
  gui.set_overlay(game.players[1], state)
  local player = game.players[1]
  if player.gui.screen["lb-frame"] then
    gui.build(player)
  end
  return api.gui_state()
end

-- Stand-in for a finished deconstruction: destroys the entity with this name at this point.
function api.destroy_at(name, x, y)
  for _, entity in pairs(game.surfaces.nauvis.find_entities_filtered({ position = { x = x, y = y }, radius = 0.5 })) do
    if entity.name == name then
      entity.destroy()
      return json({ destroyed = true })
    end
  end
  return json({ destroyed = false })
end

function api.clear_area(x1, y1, x2, y2)
  -- Generate the chunks first, then clear natural obstacles (trees, cliffs) as well,
  -- so test areas are predictable.
  local area = area_of(x1, y1, x2, y2)
  local surface = game.surfaces.nauvis
  -- The radius is in chunks (32 tiles), not tiles: a tile radius generated thousands of chunks and stalled the server.
  surface.request_to_generate_chunks({ x = (x1 + x2) / 2, y = (y1 + y2) / 2 },
    math.ceil(math.max(x2 - x1, y2 - y1) / 2 / 32) + 1)
  surface.force_generate_chunk_requests()
  for _, entity in pairs(surface.find_entities(area)) do
    if entity.type ~= "character" then
      entity.destroy()
    end
  end
  return json({ ok = true })
end

-- ---------------------------------------------------------------------------------------------------------------------
-- Several players (tests/mp_share_test.py): the same as above for the player with a given index, with players that joined as clients.

local function mp_player(index)
  local player = game.get_player(index)
  assert(player and player.valid, "no player " .. tostring(index))
  return player
end

function api.mp_players()
  local list = {}
  for _, player in pairs(game.players) do
    list[#list + 1] = { index = player.index, name = player.name, connected = player.connected, force = player.force.name,
      character = player.character ~= nil, editing = lab.open_for(player) }
  end
  table.sort(list, function(a, b)
    return a.index < b.index
  end)
  return json(list)
end

function api.mp_ensure_character(index)
  return ensure_character(mp_player(index))
end

-- A design made from an area of the world by a player: it is theirs, and private.
function api.mp_create_design(index, name, x1, y1, x2, y2)
  local player = mp_player(index)
  local id = library.next_id()
  local area = {
    left_top = { x = math.min(x1, x2), y = math.min(y1, y2) },
    right_bottom = { x = math.max(x1, x2), y = math.max(y1, y2) },
  }
  lab.capture(game.surfaces.nauvis, game.forces.player, id, name, area)
  sharing.claim(id, player)
  return json({ id = id })
end

-- Treats the game as one with several players although only one is in it (tests of what is private and shared).
function api.mp_enforce(on)
  storage.lb.test_enforce = on or nil
  return json({ enforced = sharing.enforced() })
end

function api.mp_claim_index(index, definition_id)
  sharing.claim_index(definition_id, index)
  return json({ ok = true })
end

function api.mp_release_owner(index)
  sharing.release_owner(index)
  return json({ ok = true })
end

-- The names of the designs in the book in the player's hand (a book the window gave).
function api.mp_cursor_designs(index)
  local player = mp_player(index)
  local names = {}
  local stack = player.cursor_stack
  if stack and stack.valid_for_read and stack.is_blueprint_book then
    local function walk(book)
      local inside = book.get_inventory(defines.inventory.item_main)
      for slot = 1, #inside do
        local item = inside[slot]
        if item.valid_for_read then
          if item.is_blueprint_book then
            walk(item)
          elseif item.is_blueprint and item.is_blueprint_setup() then
            names[#names + 1] = item.label or "?"
          end
        end
      end
    end
    walk(stack)
  end
  table.sort(names)
  return json(names)
end

function api.mp_shared_names()
  local names = {}
  for _, definition in pairs(sharing.shared_definitions()) do
    names[#names + 1] = definition.name
  end
  table.sort(names)
  return json(names)
end

-- Puts the export kept by keep_export into the import box of the exchange window (a text too long for the console).
function api.exchange_fill_kept()
  local frame = game.players[1].gui.screen["lb-exchange-window"]
  local found = frame and find_named(frame, "lb-import-text")[1]
  if found then
    found.text = storage.lb.kept_export or ""
  end
  return json({ filled = found ~= nil })
end

function api.mp_claim(index, definition_id)
  sharing.claim(definition_id, mp_player(index))
  return json({ ok = true })
end

function api.mp_open(index, definition_id)
  local ok, err = lab.open(mp_player(index), definition_id)
  return json({ ok = ok, error = err })
end

-- Builds something in a player's editing area (the way the player's hands would: on their force), at an offset from the slot's corner.
function api.mp_lab_build(index, name, dx, dy)
  local player = mp_player(index)
  local open = storage.lb.lab.open[player.index]
  if not open then
    return json({ error = "not editing" })
  end
  local made = game.surfaces[lab.surface_name()].create_entity({ name = name, position = { x = open.origin.x + dx, y = open.origin.y + dy },
    force = player.force, raise_built = true })
  return json({ ok = made ~= nil })
end

-- What stands in a player's editing area, and who is in the edit.
function api.mp_lab_state(index)
  local player = mp_player(index)
  local open = storage.lb.lab.open[player.index]
  if not open then
    return json({ editing = false })
  end
  local count = 0
  local surface, area = lab.editing_area(player)
  for _, entity in pairs(surface.find_entities_filtered({ area = area, type = "resource", invert = true })) do
    if entity.type ~= "character" and entity.type ~= "entity-ghost" and entity.type ~= "tile-ghost" then
      count = count + 1
    end
  end
  return json({ editing = true, definition = open.definition, count = count, participants = lab.participants(open.definition) })
end

-- The player's cheat mode (the edit turns it on and gives the old setting back).
function api.mp_cheat(index)
  return json({ cheat = mp_player(index).cheat_mode })
end

-- How many frames of other players' views an edit shows to this player's edit.
function api.mp_views(index)
  local open = storage.lb.lab.open[index]
  local count = 0
  for _, view in pairs(open and open.views or {}) do
    if view.rect and view.rect.valid and view.label and view.label.valid then
      count = count + 1
    end
  end
  return json({ views = count })
end

-- The windows of the mod on a player's screen.
function api.mp_screen(index)
  local names = {}
  for _, child in pairs(mp_player(index).gui.screen.children) do
    names[#names + 1] = child.name
  end
  table.sort(names)
  return json({ screen = names, top = storage.lb.top and storage.lb.top[index] or false })
end

-- Whether the player follows someone, and whether a question of the mod is on their screen.
function api.mp_follow_state(index)
  local state = storage.lb.following and storage.lb.following[index]
  return json({ confirm = mp_player(index).gui.screen["lb-confirm"] ~= nil, leader = state and state.leader or false,
    put = state and state.put or false, asked = state and state.asked or false })
end

-- The name the panel of a player shows for the design in their edit (the caption of the name label).
function api.mp_meta_name(index)
  local panel = mp_player(index).gui.screen["lb-banner"]
  local found = ""
  local labels = {}
  local function look(element)
    if element.type == "label" then
      labels[#labels + 1] = tostring(element.caption) .. "|" .. tostring(element.style and element.style.name)
    end
    if element.type == "label" and element.style and element.style.name == "subheader_caption_label" then
      found = element.caption
    end
    for _, child in pairs(element.children) do
      look(child)
    end
  end
  if panel then
    look(panel)
  end
  return json({ name = found, banner = panel ~= nil, editing = lab.open_for(mp_player(index)), labels = labels })
end

function api.mp_set_meta_name(index, name)
  local meta = lab.meta(mp_player(index))
  meta.name = name
  storage.lb.gui_active = storage.lb.gui_active or {}
  storage.lb.gui_active[index] = game.tick
  return json({ ok = true })
end

-- Ends the edit the way the player's Escape does.
function api.mp_discard(index)
  lab.discard(mp_player(index))
  return json({ editing = lab.open_for(mp_player(index)) })
end

function api.mp_click(index, name, tags)
  gui.click(mp_player(index), { name = name, tags = tags or {}, valid = true })
  return json({ ok = true })
end

-- The names of the designs a player sees in the list of designs.
function api.mp_visible(index)
  local player = mp_player(index)
  local names = {}
  for _, definition in pairs(sharing.visible_definitions(player)) do
    names[#names + 1] = definition.name
  end
  table.sort(names)
  return json(names)
end

function api.mp_sharing(definition_id)
  return json({ owner = sharing.owner(definition_id), shared = sharing.is_shared(definition_id), enforced = sharing.enforced() })
end

-- What a player has in the list that the window shows (rows of the designs tab).
function api.mp_list(index)
  local player = mp_player(index)
  gui.build(player)
  local frame = player.gui.screen["lb-frame"]
  local names = {}
  if frame then
    local function walk(element)
      for _, child in pairs(element.children) do
        if child.valid and child.type == "label" and child.style.name == "bold_label" and type(child.caption) == "table" then
          local inner = child.caption[2]
          names[#names + 1] = type(inner) == "string" and inner or tostring(inner)
        end
        walk(child)
      end
    end
    walk(frame)
  end
  return json(names)
end

function api.mp_track(index, definition_id, x, y)
  local definitions = library.read_all()
  local player = mp_player(index)
  local instance = instances.register(definitions, definition_id, game.surfaces.nauvis, player.force.name, { x = x, y = y }, 0)
  return json({ instance = instance.id })
end

function api.mp_instances_of(definition_id)
  return json({ count = #instances.of_definition(definition_id) })
end

-- The blueprint the mod keeps of a design (the one a click on the design gives) put in the hand and imported from there.
function api.mp_hand_mirror(index, definition_id)
  local player = mp_player(index)
  player.clear_cursor()
  player.cursor_stack.set_stack(library.stack(definition_id))
  local created, reason, report = exchange.import_item(player.cursor_stack, {})
  player.clear_cursor()
  return json({ reason = reason, new = report and report.new or 0, same = report and report.same or 0, created = created and #created or 0 })
end

-- A book of the designs put in the player's hand and imported from there (the way the window does it for a book taken from the library).
function api.mp_hand_roundtrip(index, ids, options)
  local player = mp_player(index)
  local given = exchange.give_book(player, ids, false)
  local created, reason, report = exchange.import_item(player.cursor_stack, options)
  player.clear_cursor()
  return json({ given = given, reason = reason, new = report and report.new, same = report and report.same, created = created and #created or 0 })
end

-- The export kept by keep_export, imported by a player the way the window does it (what comes in is theirs).
function api.mp_import_kept(index, options)
  local player = mp_player(index)
  options = options or {}
  options.player = player
  local created, reason, report = exchange.import(storage.lb.kept_export, options)
  for _, id in ipairs(created or {}) do
    sharing.claim(id, player)
  end
  return json({ reason = reason, new = report and report.new or 0, same = report and report.same or 0,
    replaced = report and report.replaced or 0, blocked = report and report.blocked or 0 })
end


-- (for the tests) an error in a handler stops the game again, as it does without the guard of runtime/base/perf.lua; and the errors the guard caught
function api.strict(on)
  storage.lb.strict = on ~= false
  return json({ strict = storage.lb.strict, errors = storage.lb.errors or {} })
end

-- (for the tests: the removal of the building at a spot, as the right mouse button does it)
function api.quick_mine_at(x, y)
  local player = game.players[1]
  -- (the building there, not the invisible click targets of the boxes of designs inside, which stand over their parts)
  local target
  for _, entity in pairs(player.surface.find_entities_filtered({ position = { x, y }, radius = 0.4, type = "resource", invert = true })) do
    if not entity.name:find("^lb%-hit%-") then
      target = entity
      break
    end
  end
  local name = target and target.name or "wooden-chest"
  local before = player.undo_redo_stack.get_undo_item_count()
  lab.quick_mine(player, target)
  return json({ gone = not (target and target.valid), undo_items = player.undo_redo_stack.get_undo_item_count() - before,
    kept = player.get_main_inventory().get_item_count(name) })
end

-- (for tests and tools/peek.py) A value of the mod's storage as data: `path` is the keys below storage.lb joined by dots ("dragged.1",
-- "top", "" for all of it), a number key taken as a number where the table has one. Game objects are given as their kind and whether they are
-- valid, and tables below `depth` levels (default 4) as how many keys they have. A console command (/c) cannot see the mod's storage at all.
function api.storage_peek(path, depth)
  local value = storage.lb
  for key in string.gmatch(path or "", "[^%.]+") do
    if type(value) ~= "table" then
      return json({ path = path, missing = key })
    end
    local number = tonumber(key)
    local next_value = value[key]
    if next_value == nil and number then
      next_value = value[number]
    end
    value = next_value
  end
  local function plain(v, left)
    local kind = type(v)
    if kind == "userdata" or (kind == "table" and v.object_name) then
      local ok, valid = pcall(function() return v.valid end)
      return "<" .. (v.object_name or "userdata") .. (ok and (valid and "" or " invalid") or "") .. ">"
    elseif kind == "table" then
      local count = 0
      for _ in pairs(v) do
        count = count + 1
      end
      if left <= 0 then
        return "<table of " .. count .. ">"
      end
      local out = {}
      for k, item in pairs(v) do
        out[tostring(k)] = plain(item, left - 1)
      end
      return out
    elseif kind == "function" then
      return "<function>"
    end
    return v
  end
  return json({ path = path, value = plain(value, depth or 4) })
end

-- (for tests) What decides how the player sees and clicks the world and the mod's windows: where the checks of the game view and the map often
-- fail. run_all.py adds it to every failed check.
function api.view_state()
  local player = game.players[1]
  if not player then
    return json({})
  end
  local windows = {}
  for _, child in pairs(player.gui.screen.children) do
    if child.visible then
      windows[#windows + 1] = child.name
    end
  end
  local character = player.character
  return json({
    tick = game.tick,
    render_mode = ({ [defines.render_mode.game] = "game", [defines.render_mode.chart] = "map", [defines.render_mode.chart_zoomed_in] = "map close" })[player.render_mode],
    controller = player.controller_type,
    surface = player.surface.name,
    position = { x = player.position.x, y = player.position.y },
    character = character and character.valid and { x = character.position.x, y = character.position.y } or nil,
    cursor = player.cursor_stack and player.cursor_stack.valid_for_read and player.cursor_stack.name or nil,
    opened = player.opened and (player.opened.name or player.opened.object_name) or nil,
    windows = windows,
    top = storage.lb.top and storage.lb.top[player.index],
    editing = storage.lb.lab and storage.lb.lab.open and storage.lb.lab.open[player.index] and true or false,
    refresh_held = storage.lb.refresh_deferred or false,
    dragged_ticks_ago = storage.lb.dragged and storage.lb.dragged[player.index] and game.tick - storage.lb.dragged[player.index] or nil,
  })
end

-- (for tests) the items a second the figures give the inserter at a spot, and the share of it a curve of belt it takes from leaves (1: none).
function api.inserter_rate_at(surface_name, x, y)
  local inserter = game.surfaces[surface_name].find_entities_filtered({ type = "inserter", position = { x, y }, radius = 0.6 })[1]
  if not inserter then
    return json({ found = false })
  end
  local record = { pickup = inserter.pickup_target, drop = inserter.drop_target }
  record.pickup_belt = record.pickup and (record.pickup.type == "transport-belt" or record.pickup.type == "underground-belt" or record.pickup.type == "splitter") or false
  record.drop_belt = record.drop and (record.drop.type == "transport-belt" or record.drop.type == "underground-belt" or record.drop.type == "splitter") or false
  local rate = flow_graph.inserter_rate(inserter, record)
  local hand = math.max(1, 1 + inserter.force.inserter_stack_size_bonus)
  local share = record.pickup_belt and flow_graph.curve_share(inserter.name, inserter, record.pickup, hand) or 1
  return json({ found = true, rate = rate, curve = record.curve or false, share = share })
end

-- (for tests) the items a second the figures give an inserter of a kind with a hand of one, chest to chest, for pickup and drop spots relative to
-- it, each a list {x, y}: to set against what was measured (tools/flow/inserter_geometry.json).
function api.swing_rates(kind, spots)
  local data = prototypes.mod_data["lb-inserter-speeds"].data[kind]
  local rates = {}
  for index, spot in ipairs(spots) do
    rates[index] = 30 / flow_graph.swing_ticks(spot[1], spot[2], data.rotation, data.extension)
  end
  return json(rates)
end

-- Copies of a design in the world (runtime/placements/copies.lua): the whole search at once, for the first player, without the window.
function api.copies_search(definition_id)
  local result = copies.run_now(game.players[1], definition_id, lab.surface_name(), lab.home_force(game.players[1]))
  local list = {}
  for _, match in ipairs(result and result.matches or {}) do
    list[#list + 1] = { score = match.score, x = match.anchor.x, y = match.anchor.y, rotation = match.rotation, mirror = match.mirror or false,
      missing = match.missing, different = match.different, parts = match.parts, frame = match.frame }
  end
  return json({ matches = list, places = result and result.places or 0, looks = result and result.looks or 0, ticks = result and result.ticks or 0,
    anchors = result and result.anchors, kinds = result and result.kinds, rings = result and result.rings })
end

function api.copies_explain(definition_id, x1, y1, x2, y2)
  return json(copies.explain(definition_id, game.surfaces.nauvis, game.forces.player, { { x1, y1 }, { x2, y2 } }))
end

-- Does one kind of map query n times over an area (the caller times the call): what the search for copies is made of.
function api.copies_bench(kind, n, x1, y1, x2, y2)
  local surface, force = game.surfaces.nauvis, game.forces.player
  local hits = 0
  local width, height = x2 - x1, y2 - y1
  for i = 1, n do
    local x = x1 + (i * 7919) % width + 0.5
    local y = y1 + (i * 104729) % height + 0.5
    if kind == "point_area" then
      hits = hits + #surface.find_entities_filtered({ area = { { x - 0.05, y - 0.05 }, { x + 0.05, y + 0.05 } }, force = force })
    elseif kind == "point_position" then
      hits = hits + #surface.find_entities_filtered({ position = { x, y }, force = force })
    elseif kind == "find_entity" then
      hits = hits + (surface.find_entity("assembling-machine-2", { x, y }) and 1 or 0)
    elseif kind == "find_entity_miss" then
      hits = hits + (surface.find_entity("assembling-machine-3", { x, y }) and 1 or 0)
    elseif kind == "area_count" then
      local ax, ay = x1 + (i * 64) % width, y1 + (i * 128) % height
      hits = hits + surface.count_entities_filtered({ area = { { ax, ay }, { ax + 128, ay + 128 } }, name = "assembling-machine-2", force = force })
    elseif kind == "area_find" then
      local ax, ay = x1 + (i * 64) % width, y1 + (i * 128) % height
      hits = hits + #surface.find_entities_filtered({ area = { { ax, ay }, { ax + 128, ay + 128 } }, name = { "assembling-machine-2", "inserter" },
        force = force })
    elseif kind == "surface_find" then
      hits = hits + #surface.find_entities_filtered({ name = "assembling-machine-2", force = force })
    elseif kind == "surface_count" then
      hits = hits + surface.count_entities_filtered({ name = "assembling-machine-2", force = force })
    elseif kind == "chunks" then
      for _ in surface.get_chunks() do
        hits = hits + 1
      end
    elseif kind == "belt_miss" then
      hits = hits + (surface.find_entity("transport-belt", { x, y }) and 1 or 0)
    elseif kind == "ghost_miss" then
      hits = hits + (surface.find_entity("entity-ghost", { x, y }) and 1 or 0)
    elseif kind == "fast_belt_miss" then
      hits = hits + (surface.find_entity("fast-transport-belt", { x, y }) and 1 or 0)
    elseif kind == "point_position_miss" then
      hits = hits + #surface.find_entities_filtered({ position = { x, y }, force = force })
    elseif kind == "recipe" then
      local machine = surface.find_entity("assembling-machine-2", { x1 + 320.5 + (i % 50) * 6, y1 + 0.5 + (i % 20) * 8 })
      if machine then
        local ok, recipe = pcall(machine.get_recipe)
        hits = hits + ((ok and recipe) and 1 or 0)
      end
    elseif kind == "none" then
      hits = hits + 1
    end
  end
  return json({ hits = hits })
end

-- Starts the search for copies as the editor's button does, for the first player.
function api.copies_start(definition_id)
  gui.find_copies(game.players[1], definition_id)
  return json({ searching = storage.lb.copy_search ~= nil and storage.lb.copy_search[1] ~= nil })
end

-- What the copies window lists now, for the first player.
function api.copies_listed()
  local found = storage.lb.copies_found and storage.lb.copies_found[1]
  local searching = storage.lb.copy_search and storage.lb.copy_search[1] ~= nil
  if not found then
    return json({ open = false, searching = searching })
  end
  local list = {}
  for _, match in ipairs(found.matches) do
    list[#list + 1] = { score = match.score, x = match.anchor.x, y = match.anchor.y, rotation = match.rotation, mirror = match.mirror or false,
      missing = match.missing, different = match.different, parts = match.parts, ticked = match.ticked == true, frame = match.frame }
  end
  local frames = 0
  for _, id in pairs(found.frames or {}) do
    local drawn = rendering.get_object_by_id(id)
    if drawn and drawn.valid then
      frames = frames + 1
    end
  end
  return json({ open = game.players[1].gui.screen["lb-copies"] ~= nil, searching = searching, matches = list, shown = found.shown,
    frames = frames, costs = found.costs })
end

return api
