-- The selection tool: select an area to inspect the placements inside it, or the buildings in it to make
-- a design from them. It stays in the cursor and is not stackable. It highlights what the game's blueprint would take ("blueprint" mode): no
-- character, no tree, nor the mod's own pads under its map buttons (not-blueprintable). What is captured is worked out from the area anyway.
data:extend({
  {
    type = "selection-tool",
    name = "lb-selection-tool",
    icon = "__base__/graphics/icons/blueprint.png",
    icon_size = 64,
    flags = { "only-in-cursor", "not-stackable", "spawnable" },
    subgroup = "tool",
    order = "c[automated-construction]-lb[selection]",
    stack_size = 1,
    select = {
      border_color = { r = 0.3, g = 0.9, b = 0.4 },
      mode = { "blueprint", "any-entity", "any-tile" },
      cursor_box_type = "copy",
    },
    alt_select = {
      border_color = { r = 1, g = 0.7, b = 0.1 },
      mode = { "blueprint", "any-entity", "any-tile" },
      cursor_box_type = "copy",
    },
    reverse_select = {
      border_color = { r = 1, g = 0.7, b = 0.1 },
      mode = { "blueprint", "any-entity", "any-tile" },
      cursor_box_type = "copy",
    },
  },
  -- (a key for it too: Ctrl+Alt+B takes the tool into the cursor, as the shortcut bar does; Alt+B is the game's own "Make new blueprint")
  {
    type = "custom-input",
    name = "lb-selection-hotkey",
    key_sequence = "CONTROL + ALT + B",
    action = "spawn-item",
    item_to_spawn = "lb-selection-tool",
  },
  -- (the game's redo key, Ctrl+Y as the player has it: the mod's own steps taken back with Ctrl+Z are done again, see shared.redo_latest)
  {
    type = "custom-input",
    name = "lb-redo",
    key_sequence = "",
    linked_game_control = "redo",
  },
  {
    type = "shortcut",
    name = "lb-selection-tool",
    action = "spawn-item",
    associated_control_input = "lb-selection-hotkey",
    item_to_spawn = "lb-selection-tool",
    icon = "__base__/graphics/icons/blueprint.png",
    icon_size = 64,
    small_icon = "__base__/graphics/icons/blueprint.png",
    small_icon_size = 64,
    order = "c[automated-construction]-lb[selection]",
  },
})

-- The binding tool: in the editing area, a box drawn with it binds the parts in it to a parameter of the design (a recipe,
-- an item, a belt tier, a condition...); a box drawn with Shift unbinds them.
data:extend({
  {
    type = "selection-tool",
    name = "lb-bind-tool",
    icon = "__base__/graphics/icons/blueprint.png",
    icon_size = 64,
    flags = { "only-in-cursor", "not-stackable", "spawnable" },
    subgroup = "tool",
    order = "c[automated-construction]-lb[bind]",
    stack_size = 1,
    select = {
      border_color = { r = 0.4, g = 0.8, b = 1 },
      mode = { "blueprint", "any-entity" },
      ignore_cannot_select_tiles = true,
      cursor_box_type = "copy",
    },
    alt_select = {
      border_color = { r = 1, g = 0.7, b = 0.1 },
      mode = { "blueprint", "any-entity" },
      ignore_cannot_select_tiles = true,
      cursor_box_type = "not-allowed",
    },
    reverse_select = {
      border_color = { r = 1, g = 0.7, b = 0.1 },
      mode = { "blueprint", "any-entity" },
      ignore_cannot_select_tiles = true,
      cursor_box_type = "not-allowed",
    },
  },
})

-- The editing area's floor. These two tiles copy the lab tiles and are placed by map generation on
-- the editing surface only: the noise expression is 0 everywhere else, and the surface turns it on.
-- A checkerboard comes from the parity of the tile coordinates.
data:extend({
  {
    type = "noise-expression",
    name = "lb_lab_floor",
    expression = "0",
  },
})
for index, source in ipairs({ "lab-dark-1", "lab-dark-2" }) do
  local floor_tile = table.deepcopy(data.raw.tile[source])
  floor_tile.name = "lb-floor-" .. index
  -- A low layer, so concrete, landfill and the like can be placed over the floor: a tile goes over tiles of a
  -- lower layer only, and the lab's own tiles rank above all of them.
  floor_tile.layer = 10
  floor_tile.localised_name = { "tile-name." .. source }
  floor_tile.autoplace = {
    probability_expression = index == 1
      and "lb_lab_floor * (((floor(x) + floor(y)) % 2) == 0)"
      or "lb_lab_floor * (((floor(x) + floor(y)) % 2) == 1)",
  }
  data:extend({ floor_tile })
end

-- The window opens from the shortcut bar, where Factorio keeps its own tools, and from a hotkey.
data:extend({
  {
    type = "custom-input",
    name = "lb-toggle-window",
    key_sequence = "CONTROL + SHIFT + B",
    action = "lua",
  },
  {
    type = "shortcut",
    name = "lb-window",
    action = "lua",
    toggleable = true,
    associated_control_input = "lb-toggle-window",
    -- (the mod's own icon: one sheet of its logo, drawn by tools/media/make_thumbnail.py)
    icon = "__living-blueprints__/graphics/icons/living-blueprints.png",
    icon_size = 64,
    small_icon = "__living-blueprints__/graphics/icons/living-blueprints.png",
    small_icon_size = 64,
    order = "c[automated-construction]-lb[window]",
  },
})


-- Ctrl+F (the game's own search key) opens the search field of the window that has one.
data:extend({
  {
    type = "custom-input",
    name = "lb-undo",
    key_sequence = "",
    linked_game_control = "undo",
    action = "lua",
  },
  {
    type = "custom-input",
    name = "lb-nav-back",
    key_sequence = "mouse-button-4",
    consuming = "none",
    action = "lua",
  },
  {
    type = "custom-input",
    name = "lb-nav-forward",
    key_sequence = "mouse-button-5",
    consuming = "none",
    action = "lua",
  },
  {
    type = "custom-input",
    name = "lb-focus-search",
    key_sequence = "",
    linked_game_control = "focus-search",
    consuming = "none",
    action = "lua",
  },
})

-- A click on the map or in the game view: the buttons next to a placement are drawn in the world, and this tells where it was clicked.
data:extend({
  {
    type = "custom-input",
    name = "lb-map-click",
    key_sequence = "mouse-button-1",
    consuming = "none",
    action = "lua",
  },
})

-- The arrows of a column a table is sorted by, the game's own (those of its tables' headings).
data:extend({
  { type = "sprite", name = "lb-sort-up", filename = "__core__/graphics/arrows/table-header-sort-arrow-up-active.png", size = 16, scale = 0.5,
    flags = { "gui-icon" } },
  { type = "sprite", name = "lb-sort-down", filename = "__core__/graphics/arrows/table-header-sort-arrow-down-active.png", size = 16, scale = 0.5,
    flags = { "gui-icon" } },
})

-- The face of a Factorio button, cut from the interface atlas at the place the standard button style uses,
-- so the buttons drawn on the map are made of the same artwork as the real ones.
data:extend({
  {
    type = "sprite",
    name = "lb-button-face",
    filename = "__core__/graphics/gui-new.png",
    x = 0,
    y = 17,
    width = 17,
    height = 17,
    flags = { "gui" },
  },
  {
    type = "sprite",
    name = "lb-pencil-white",
    filename = "__core__/graphics/rename-icon.png",
    priority = "high",
    size = 32,
    flags = { "gui-icon" },
    invert_colors = true,
  },
  {
    -- (the game's production statistics icon, drawn black as the shortcut bar's icons are)
    type = "sprite",
    name = "lb-production-black",
    filename = "__core__/graphics/side-menu-buttons.png",
    priority = "high",
    size = 64,
    y = 64,
    mipmap_count = 2,
    flags = { "gui-icon" },
    invert_colors = true,
  },
  {
    -- (the game's technology icon, drawn black as the shortcut bar's icons are)
    type = "sprite",
    name = "lb-technology-black",
    filename = "__core__/graphics/icons/mip/technology-white.png",
    priority = "high",
    size = 64,
    mipmap_count = 2,
    flags = { "gui-icon" },
    invert_colors = true,
  },
  {
    type = "sprite",
    name = "lb-button-face-dark",
    filename = "__core__/graphics/gui-new.png",
    x = 0,
    y = 0,
    width = 17,
    height = 17,
    flags = { "gui" },
  },
  -- The dark plate under a placement's name and buttons on the map (see placements/map.lua): a sprite, so it lies under the buttons drawn after it (a
  -- rectangle is drawn over every sprite).
  {
    type = "sprite",
    name = "lb-plate",
    filename = "__core__/graphics/white-square.png",
    width = 10,
    height = 10,
    flags = { "gui" },
  },
})

-- The quick bar's buttons: in the editing area an item in a slot is in the hand whether or not there is one to take.
for number = 1, 10 do
  for _, suffix in ipairs({ "", "-secondary" }) do
    data:extend({
      { type = "custom-input", name = "lb-bar-" .. number .. suffix, key_sequence = "",
        linked_game_control = "quick-bar-button-" .. number .. suffix, consuming = "none", action = "lua" },
    })
  end
end

-- Listening to two game controls, to tell opening the blueprint library or the inventory from Escape.
data:extend({
  { type = "custom-input", name = "lb-key-library", key_sequence = "", linked_game_control = "toggle-blueprint-library",
    consuming = "none", action = "lua" },
  { type = "custom-input", name = "lb-key-inventory", key_sequence = "", linked_game_control = "open-character-gui",
    consuming = "none", action = "lua" },
  { type = "custom-input", name = "lb-key-escape", key_sequence = "", linked_game_control = "toggle-menu",
    consuming = "none", action = "lua" },
  -- The item picker's own key (E, as the character's window): in the editing area the game may not open that window (see lab.sync_key_permissions),
  -- and a control linked to it is not raised then either.
  { type = "custom-input", name = "lb-picker-key", key_sequence = "E", consuming = "none", action = "lua" },
})

-- The light blue of the supplies (the belt tile and the underground one below), over every picture of a prototype but its shadows and lights.
local SUPPLY_BLUE = { r = 0.55, g = 0.8, b = 1 }
local function tint_supply(node)
  if type(node) ~= "table" then
    return
  end
  if node.filename and not (node.draw_as_shadow or node.draw_as_light) then
    node.tint = SUPPLY_BLUE
  end
  for _, child in pairs(node) do
    tint_supply(child)
  end
end

-- The supply for trying designs out (see runtime/parts/supply.lua): a belt tile that puts the item chosen for each lane on
-- the belt and, in a lane with no item chosen, takes away whatever comes in. It is as fast as the fastest belt, so
-- it never holds a belt back, and tinted blue like an infinity pipe.
do
  local base = data.raw["transport-belt"]["turbo-transport-belt"] or data.raw["transport-belt"]["express-transport-belt"]
    or data.raw["transport-belt"]["transport-belt"]
  local supply = table.deepcopy(base)
  supply.name = "lb-supply"
  supply.minable = { mining_time = 0.1, result = "lb-supply" }
  supply.placeable_by = { item = "lb-supply", count = 1 }
  supply.localised_name = { "entity-name.lb-supply" }
  supply.localised_description = { "entity-description.lb-supply" }
  supply.fast_replaceable_group = nil
  supply.next_upgrade = nil
  supply.related_underground_belt = nil

  tint_supply(supply.belt_animation_set)
  tint_supply(supply.animations)

  local item = table.deepcopy(data.raw.item["transport-belt"])
  item.name = "lb-supply"
  item.place_result = "lb-supply"
  item.hidden = true
  item.hidden_in_factoriopedia = true
  item.localised_name = { "entity-name.lb-supply" }
  item.localised_description = { "entity-description.lb-supply" }
  item.icons = { { icon = item.icon, icon_size = item.icon_size, tint = SUPPLY_BLUE } }
  item.icon = nil
  data:extend({ supply, item })
end

-- The underground supply: the same, for where the other half of an underground belt would be in the next copy of a tiled design. Built as
-- an entrance it feeds the design's underground exit that has no entrance, as if the items came up from below; built as an exit it takes away
-- what goes down the design's entrance that has no exit (see runtime/parts/supply.lua). It looks like the underground it stands in for, tinted as
-- the supply, and never pairs with the design's own undergrounds (it is of a kind of its own).
do
  local base = data.raw["underground-belt"]["turbo-underground-belt"] or data.raw["underground-belt"]["express-underground-belt"]
    or data.raw["underground-belt"]["underground-belt"]
  local tunnel = table.deepcopy(base)
  tunnel.name = "lb-supply-underground"
  tunnel.minable = { mining_time = 0.1, result = "lb-supply-underground" }
  tunnel.placeable_by = { item = "lb-supply-underground", count = 1 }
  tunnel.localised_name = { "entity-name.lb-supply-underground" }
  tunnel.localised_description = { "entity-description.lb-supply-underground" }
  tunnel.fast_replaceable_group = nil
  tunnel.next_upgrade = nil
  tunnel.max_distance = 1

  tint_supply(tunnel.belt_animation_set)
  tint_supply(tunnel.structure)

  local item = table.deepcopy(data.raw.item["underground-belt"])
  item.name = "lb-supply-underground"
  item.place_result = "lb-supply-underground"
  item.hidden = true
  item.hidden_in_factoriopedia = true
  item.localised_name = { "entity-name.lb-supply-underground" }
  item.localised_description = { "entity-description.lb-supply-underground" }
  item.icons = { { icon = item.icon, icon_size = item.icon_size, tint = SUPPLY_BLUE } }
  item.icon = nil
  data:extend({ tunnel, item })
end

-- The power pole of the editor's power source (see lab.ensure_power): where every pole of a design is walled in by beacons and machines, so the
-- source finds no free spot in a pole's reach, it stands where there is room with this pole beside it, which reaches far to a pole of the design.
-- A test part like the source, tinted as the supply.
do
  local pole = table.deepcopy(data.raw["electric-pole"]["small-electric-pole"])
  pole.name = "lb-power-pole"
  pole.minable = { mining_time = 0.1, result = "lb-power-pole" }
  pole.placeable_by = { item = "lb-power-pole", count = 1 }
  pole.localised_name = { "entity-name.lb-power-pole" }
  pole.localised_description = { "entity-description.lb-power-pole" }
  pole.maximum_wire_distance = 64
  pole.fast_replaceable_group = nil
  pole.next_upgrade = nil
  tint_supply(pole.pictures)
  local item = table.deepcopy(data.raw.item["small-electric-pole"])
  item.name = "lb-power-pole"
  item.place_result = "lb-power-pole"
  item.hidden = true
  item.hidden_in_factoriopedia = true
  item.localised_name = { "entity-name.lb-power-pole" }
  item.icons = { { icon = item.icon, icon_size = item.icon_size, tint = SUPPLY_BLUE } }
  item.icon = nil
  data:extend({ pole, item })
end

-- A test part like the source, tinted as the supply: the robots of the rest of the world. A roboport whose logistic area covers the whole
-- editing area, with no robots of its own and no use of power, so the logistic chests of a design are in a network (no alert that they are
-- not); the chests in its network are served as the figures take robots to work, instantly (see runtime/parts/supply.lua: serve_robots).
do
  local base = data.raw.roboport and data.raw.roboport["roboport"]
  if base then
    local port = table.deepcopy(base)
    port.name = "lb-robot-network"
    port.minable = { mining_time = 0.1, result = "lb-robot-network" }
    port.placeable_by = { item = "lb-robot-network", count = 1 }
    port.localised_name = { "entity-name.lb-robot-network" }
    port.localised_description = { "entity-description.lb-robot-network" }
    port.energy_source = { type = "void" }
    port.robot_slots_count = 0
    port.material_slots_count = 0
    port.logistics_radius = 1000
    port.logistics_connection_distance = 1000
    port.construction_radius = 0
    port.draw_logistic_radius_visualization = false
    port.draw_construction_radius_visualization = false
    port.fast_replaceable_group = nil
    port.next_upgrade = nil
    port.autoplace = nil
    tint_supply(port.base)
    tint_supply(port.base_patch)
    tint_supply(port.base_animation)
    local item = table.deepcopy(data.raw.item["roboport"])
    item.name = "lb-robot-network"
    item.place_result = "lb-robot-network"
    item.hidden = true
    item.hidden_in_factoriopedia = true
    item.localised_name = { "entity-name.lb-robot-network" }
    item.localised_description = { "entity-description.lb-robot-network" }
    item.icons = { { icon = item.icon, icon_size = item.icon_size, tint = SUPPLY_BLUE } }
    item.icon = nil
    data:extend({ port, item })
  end
end

-- The key that opens the window of an object (F, or what the player set): in the editing area it opens the window of
-- a supply or an infinity pipe, which have none of their own.
data:extend({
  {
    type = "custom-input",
    name = "lb-open-object",
    key_sequence = "",
    linked_game_control = "open-gui",
    consuming = "none",
    action = "lua",
  },
  {
    type = "custom-input",
    name = "lb-rotate-pipe",
    key_sequence = "",
    linked_game_control = "rotate",
    consuming = "none",
    action = "lua",
  },
  -- Building a drill or a pump in the editing area, where the ground has no ore or water (see control.lua).
  {
    type = "custom-input",
    name = "lb-quick-build",
    key_sequence = "",
    linked_game_control = "build",
    consuming = "none",
    action = "lua",
  },
  -- Moving the grid of a held blueprint (Shift and a direction): a blueprint of a design keeps the new position (see control.lua).
  { type = "custom-input", name = "lb-grid-up", key_sequence = "", linked_game_control = "move-blueprint-absolute-grid-up", consuming = "none",
    action = "lua" },
  { type = "custom-input", name = "lb-grid-down", key_sequence = "", linked_game_control = "move-blueprint-absolute-grid-down", consuming = "none",
    action = "lua" },
  { type = "custom-input", name = "lb-grid-left", key_sequence = "", linked_game_control = "move-blueprint-absolute-grid-left", consuming = "none",
    action = "lua" },
  { type = "custom-input", name = "lb-grid-right", key_sequence = "", linked_game_control = "move-blueprint-absolute-grid-right", consuming = "none",
    action = "lua" },
  -- Mining in the editing area is instant (see the handler in control.lua).
  {
    type = "custom-input",
    name = "lb-quick-mine",
    key_sequence = "",
    linked_game_control = "mine",
    consuming = "none",
    action = "lua",
  },
})

-- The infinity pipe of the editing area joins only front and back, and has an orientation: this one runs north to south,
-- a copy of it east to west. R turns the pipe under the cursor from one to the other (see control.lua). A pipe that
-- also joined sideways would connect to neighbours a design does not mean it to. They are copies of the game's infinity pipe, which is left as it
-- is (the map editor and other mods' test setups use it); one built in the editing area from the item is made the mod's (see supply.own_pipe).
do
  local original = data.raw["infinity-pipe"] and data.raw["infinity-pipe"]["infinity-pipe"]
  if original and original.fluid_box then
    local function connections(first, second)
      return { { direction = first, position = { 0, 0 }, hide_connection_info = true },
        { direction = second, position = { 0, 0 }, hide_connection_info = true } }
    end
    local pipe = table.deepcopy(original)
    pipe.name = "lb-infinity-pipe"
    pipe.placeable_by = { item = "infinity-pipe", count = 1 }
    pipe.localised_name = { "entity-name.infinity-pipe" }
    pipe.localised_description = original.localised_description
    local sideways = table.deepcopy(pipe)
    pipe.fluid_box.pipe_connections = connections(defines.direction.north, defines.direction.south)
    pipe.fast_replaceable_group = "lb-infinity-pipe"
    data:extend({ pipe })
    sideways.name = "lb-infinity-pipe-h"
    sideways.fluid_box.pipe_connections = connections(defines.direction.east, defines.direction.west)
    sideways.fast_replaceable_group = "lb-infinity-pipe"
    -- Each is drawn as a straight pipe its own way, whatever it is joined to: the game picks a pipe's picture by its neighbours, and one with
    -- none (or one) looked the same either way, so a turn with R showed nothing. (Only its own two sides ever join, so the other pictures are
    -- not needed: no corner, T or cross.)
    local function straight(entity, along, ends)
      local pictures = entity.pictures
      if pictures and pictures[along] then
        for _, key in ipairs(ends) do
          if pictures[key] then
            pictures[key] = table.deepcopy(pictures[along])
          end
        end
      end
    end
    straight(pipe, "straight_vertical", { "straight_vertical_single", "ending_up", "ending_down" })
    straight(sideways, "straight_horizontal", { "straight_vertical_single", "ending_left", "ending_right" })
    data:extend({ sideways })
    -- The underground infinity pipe, for trying out a tiled blueprint whose pipes end in an underground pipe (the other half is in the next copy):
    -- it stands where that half would be, joined to the blueprint's pipe below ground, and feeds or drains it as the infinity pipe does. One for
    -- each way its underground side faces (see runtime/parts/wire.lua); placed by Add inputs and outputs, mined and pipetted as the infinity pipe.
    local reach = 10
    local ground = data.raw["pipe-to-ground"] and data.raw["pipe-to-ground"]["pipe-to-ground"]
    for _, connection in ipairs(ground and ground.fluid_box and ground.fluid_box.pipe_connections or {}) do
      if connection.connection_type == "underground" and connection.max_underground_distance then
        reach = connection.max_underground_distance
      end
    end
    for name, direction in pairs({ north = defines.direction.north, east = defines.direction.east, south = defines.direction.south,
        west = defines.direction.west }) do
      local under = table.deepcopy(pipe)
      under.name = "lb-infinity-pipe-under-" .. name
      under.fluid_box.pipe_connections = { { direction = direction, position = { 0, 0 }, connection_type = "underground",
        max_underground_distance = reach } }
      under.fast_replaceable_group = nil
      under.placeable_by = { item = "infinity-pipe", count = 1 }
      under.localised_name = { "entity-name.lb-infinity-pipe-under" }
      under.localised_description = { "entity-description.lb-infinity-pipe-under" }
      -- (it looks like the pipe-to-ground it stands in for, its underground side the same way, in the blue of the infinity pipe: as a plain
      -- pipe it was not seen to be an underground one. The game's picture of a pipe-to-ground facing the other way has its underground side
      -- this way.)
      local opposite = { north = "south", east = "west", south = "north", west = "east" }
      local picture = ground and ground.pictures and ground.pictures[opposite[name]]
      if picture and under.pictures then
        local function tinted(sprite)
          local copy = table.deepcopy(sprite)
          for _, layer in ipairs(copy.layers or { copy }) do
            if not layer.draw_as_shadow then
              layer.tint = { 0.5, 0.5, 1 }
            end
          end
          return copy
        end
        for key in pairs(under.pictures) do
          if not (key:find("flow", 1, true) or key:find("visualization", 1, true) or key:find("frozen", 1, true)
              or key:find("window", 1, true) or key:find("fluid_background", 1, true)) then
            under.pictures[key] = tinted(picture)
          end
        end
      end
      data:extend({ under })
    end
  end
end

-- A first-use path in the game's own place for explanations: tips and tricks. One entry that makes a design from the start, shown after
-- the player has placed a blueprint a few times (the moment the idea is useful).
data:extend({
  { type = "tips-and-tricks-item-category", name = "living-blueprints", order = "z-[living-blueprints]" },
  -- The title of the group, with the scene of a blueprint and its copies (simulations/linked-copies.lua, the mod's own scripts running in it).
  -- (in the list from the start: a tip is hidden until its trigger fires otherwise, and a game that builds better machines never fires this one;
  -- the trigger still makes it a suggestion)
  {
    type = "tips-and-tricks-item",
    name = "lb-living-blueprints",
    category = "living-blueprints",
    order = "a",
    is_title = true,
    starting_status = "unlocked",
    trigger = { type = "build-entity", entity = "assembling-machine-1", count = 3 },
    tag = "[item=blueprint]",
    simulation = {
      init_file = "__living-blueprints__/simulations/linked-copies.lua",
      mods = { "living-blueprints" },
      checkboard = false,
    },
  },
  -- The entries under it: making the first one, the production before you build, and what happens to your own changes.
  {
    type = "tips-and-tricks-item",
    name = "lb-first-design",
    category = "living-blueprints",
    order = "b",
    indent = 1,
    starting_status = "unlocked",
    simulation = {
      init_file = "__living-blueprints__/simulations/first-blueprint.lua",
      mods = { "living-blueprints" },
      checkboard = false,
    },
  },
  {
    type = "tips-and-tricks-item",
    name = "lb-production",
    category = "living-blueprints",
    order = "c",
    indent = 1,
    starting_status = "unlocked",
    simulation = {
      init_file = "__living-blueprints__/simulations/production.lua",
      mods = { "living-blueprints" },
      checkboard = false,
    },
  },
  {
    type = "tips-and-tricks-item",
    name = "lb-conflicts",
    category = "living-blueprints",
    order = "d",
    indent = 1,
    starting_status = "unlocked",
    simulation = {
      init_file = "__living-blueprints__/simulations/conflicts.lua",
      mods = { "living-blueprints" },
      checkboard = false,
    },
  },
  {
    type = "tips-and-tricks-item",
    name = "lb-parameters",
    category = "living-blueprints",
    order = "e",
    indent = 1,
    starting_status = "unlocked",
    simulation = {
      init_file = "__living-blueprints__/simulations/parameters.lua",
      mods = { "living-blueprints" },
      checkboard = false,
    },
  },
})

-- Styles for the item picker, as the game's own chooser has them: the group tabs at 71 x 72 (a table with the empty-slot background behind them, as in
-- `filter_tabbed_pane`, so a row that is not full shows the same background as the game's) and the tab buttons themselves.
local styles = data.raw["gui-style"] and data.raw["gui-style"].default
if styles then
  if deep_slot_background_tiling then
    styles["lb_group_table"] = {
      type = "table_style", horizontal_spacing = 0, vertical_spacing = 0, background_graphical_set = deep_slot_background_tiling(71, 72),
    }
  else
    styles["lb_group_table"] = { type = "table_style", horizontal_spacing = 0, vertical_spacing = 0 }
  end
  styles["lb_group_button"] = {
    type = "button_style", parent = "filter_group_button_tab_slightly_larger", size = { 71, 72 },
    left_padding = 3, right_padding = 4, top_padding = 4, bottom_padding = 4,
  }
  -- With one row of group buttons they are drawn as the game's tabs are (the chosen one dark, merging with what is under it).
  local tab = styles.filter_group_tab or {}
  styles["lb_group_tab_button"] = {
    type = "button_style", parent = "lb_group_button",
    default_graphical_set = tab.default_graphical_set, hovered_graphical_set = tab.hovered_graphical_set,
    clicked_graphical_set = tab.clicked_graphical_set, disabled_graphical_set = tab.disabled_graphical_set,
    selected_graphical_set = tab.selected_graphical_set, selected_hovered_graphical_set = tab.selected_graphical_set,
    selected_clicked_graphical_set = tab.selected_graphical_set,
  }
  -- The heading of a column that sorts the table when clicked, as the game's own table headings (its sort arrows are the game's, see the
  -- sprites lb-sort-*): no face of its own, the caption lights up under the pointer.
  local none = { base = { type = "none" } }
  local caption = { 255, 230, 192 }
  styles["lb_sort_header"] = {
    type = "button_style", parent = "button", font = "default-semibold",
    default_font_color = { 1, 1, 1 }, hovered_font_color = caption, clicked_font_color = caption,
    selected_font_color = caption, selected_hovered_font_color = caption, selected_clicked_font_color = caption,
    default_graphical_set = none, hovered_graphical_set = none, clicked_graphical_set = none, disabled_graphical_set = none,
    selected_graphical_set = none, selected_hovered_graphical_set = none, selected_clicked_graphical_set = none,
    padding = 0, minimal_width = 0, height = 20, horizontal_align = "left",
  }
  -- A frame with no border and no background of its own (the list lies straight on the window's content).
  styles["lb_plain_frame"] = { type = "frame_style", padding = 0, graphical_set = {} }
  -- The backing of a design icon: dark like a slot, and the slot's yellow hover look while it is "toggled" (set while the pointer is on the icon).
  local yellow = { base = { border = 4, position = { 80, 424 }, size = 80 } }
  styles["lb_icon_backing"] = {
    type = "button_style", parent = "blueprint_record_slot_button",
    selected_graphical_set = yellow, selected_hovered_graphical_set = yellow, selected_clicked_graphical_set = yellow,
  }
  -- An empty slot of the icon view, and the slot the blueprint in the hand came from: the game's blueprint-library slot, with no picture.
  styles["lb_grid_slot"] = { type = "button_style", parent = "blueprint_record_slot_button" }
end

-- Hotkeys of the editing area's top bar, one for each button (the player can set their own in the controls menu). Ctrl+Shift with a letter: none of
-- the game's own keys.
for _, key in ipairs({
  { "wire", "CONTROL + SHIFT + W" }, { "research", "CONTROL + SHIFT + R" }, { "status", "CONTROL + SHIFT + S" },
  { "report", "CONTROL + SHIFT + P" }, { "clear", "CONTROL + SHIFT + X" },
}) do
  data:extend({ { type = "custom-input", name = "lb-hotkey-" .. key[1], key_sequence = key[2], consuming = "none", action = "lua" } })
end

-- The marker that puts what was done in the window (a placement unlinked, a design deleted) in the game's undo queue: the game offers no way to add
-- to the queue, but it does take back what a player mined. A marker is made where the player stands and mined at once; it carries what it takes back
-- as a tag, and when Ctrl+Z builds it again it is taken away (see runtime/gui/shared.lua).
data:extend({
  {
    type = "item",
    name = "lb-undo-marker",
    icon = "__base__/graphics/icons/blueprint.png",
    icon_size = 64,
    hidden = true,
    stack_size = 1,
    place_result = "lb-undo-marker",
  },
  {
    type = "simple-entity-with-owner",
    name = "lb-undo-marker",
    icon = "__base__/graphics/icons/blueprint.png",
    icon_size = 64,
    flags = { "placeable-neutral", "player-creation", "not-on-map", "placeable-off-grid", "hide-alt-info" },
    hidden = true,
    collision_box = { { -0.1, -0.1 }, { 0.1, 0.1 } },
    collision_mask = { layers = {} },
    selectable_in_game = false,
    minable = { mining_time = 0.01, result = "lb-undo-marker" },
    picture = { filename = "__core__/graphics/empty.png", size = 1 },
  },
})

-- What stands under each button drawn in the editing area: an entity nobody sees, which the game selects (highest selection priority) instead of the
-- building behind the button, so that hovering and clicking the button never selects or opens that building. Two sizes; a bigger button is covered
-- by several (see runtime/lab/outline.lua, add_hit). Not part of any blueprint, not mined or deconstructed.
-- And one a tile high for each width of a name's plate (lb-hit-w3 to lb-hit-w24: 1.5 to 12 tiles, in half tiles), so pointing at a name outlines all
-- of it, not the one tile under the mouse (see runtime/gui/hits.lua, WIDE).
local hit_sizes = { { "half", 0.25 }, { "one", 0.5 } }
for halves = 3, 24 do
  hit_sizes[#hit_sizes + 1] = { "w" .. halves, 0.5, halves / 4 }
end
for _, size in ipairs(hit_sizes) do
  data:extend({
    {
      type = "simple-entity-with-owner",
      name = "lb-hit-" .. size[1],
      -- (all of them "Button", as the first two are named in the locale: the wide ones under a name had an unknown key)
      localised_name = { "entity-name.lb-hit-one" },
      icon = "__base__/graphics/icons/blueprint.png",
      icon_size = 64,
      flags = { "placeable-neutral", "player-creation", "not-on-map", "placeable-off-grid", "hide-alt-info", "not-blueprintable",
        "not-deconstructable", "not-repairable", "not-flammable", "not-rotatable", "not-in-kill-statistics" },
      hidden = true,
      hidden_in_factoriopedia = true,
      collision_box = { { 0, 0 }, { 0, 0 } },
      collision_mask = { layers = {} },
      selection_box = { { -(size[3] or size[2]), -size[2] }, { size[3] or size[2], size[2] } },
      selection_priority = 255,
      selectable_in_game = true,
      max_health = 1,
      picture = { filename = "__core__/graphics/empty.png", size = 1 },
    },
  })
end

-- The mod's own tool-button icons, drawn as the game's are (tools/media/draw_icons.py): the earlier versions of a blueprint.
data:extend({ { type = "sprite", name = "lb-history", filename = "__living-blueprints__/graphics/icons/history.png", size = 64, scale = 0.5,
  flags = { "gui-icon" } } })

-- The "?" of the title bars, as the game's own frame buttons have their icons: white, black when hovered.
for _, name in ipairs({ "help-white", "help-black" }) do
  data:extend({ { type = "sprite", name = "lb-" .. name, filename = "__living-blueprints__/graphics/icons/" .. name .. ".png", size = 64, scale = 0.5,
    flags = { "gui-icon" } } })
end

-- The pictures of the help pages (see runtime/gui/docs.lua: a key "image_<name>" on a page shows the sprite "lb-help-<name>"), cut from
-- screenshots of the mod (tools/media/shot_readme.py, tools/media/shot_adopt.py, tools/media/screenshots.py, tools/media/shot_production.py).
-- (width, height, and the scale it is shown at: the close picture of the numbers is rendered large, so they can be read)
-- (and those of conflicts and parameters, tools/media/shot_help_pictures.py; "tip-" ones are the same smaller, for the tips-and-tricks texts)
for name, size in pairs({ editor = { 620, 318 }, adopt = { 472, 260 }, placements = { 390, 240 }, production = { 470, 497 },
  numbers = { 1400, 760, 0.6 }, ["conflict-map"] = { 700, 300, 0.9 }, ["conflict-merge"] = { 940, 554, 0.75 },
  ["params-list"] = { 1108, 616, 0.7 }, ["params-values"] = { 580, 384, 0.8 }, ["params-map"] = { 700, 300, 0.9 } }) do
  data:extend({ {
    type = "sprite",
    name = "lb-help-" .. name,
    filename = "__living-blueprints__/graphics/help/" .. name .. ".png",
    width = size[1],
    height = size[2],
    scale = size[3] or 1,
    flags = { "gui" },
  } })
end
for name, size in pairs({ ["conflict-merge"] = { 940, 554, 0.45 }, ["params-map"] = { 700, 300, 0.6 } }) do
  data:extend({ { type = "sprite", name = "lb-tip-" .. name, filename = "__living-blueprints__/graphics/help/" .. name .. ".png",
    width = size[1], height = size[2], scale = size[3], flags = { "gui" } } })
end
