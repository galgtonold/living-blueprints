-- The selection tool: select an area to inspect the placements inside it, or the buildings in it to make
-- a design from them. It stays in the cursor and is not stackable.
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
      mode = { "any-entity" },
      cursor_box_type = "copy",
    },
    alt_select = {
      border_color = { r = 1, g = 0.7, b = 0.1 },
      mode = { "any-entity" },
      cursor_box_type = "copy",
    },
    reverse_select = {
      border_color = { r = 1, g = 0.7, b = 0.1 },
      mode = { "any-entity" },
      cursor_box_type = "copy",
    },
  },
  {
    type = "shortcut",
    name = "lb-selection-tool",
    action = "spawn-item",
    item_to_spawn = "lb-selection-tool",
    icon = "__base__/graphics/icons/blueprint.png",
    icon_size = 64,
    small_icon = "__base__/graphics/icons/blueprint.png",
    small_icon_size = 64,
    order = "c[automated-construction]-lb[selection]",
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
    icon = "__base__/graphics/icons/blueprint-book.png",
    icon_size = 64,
    small_icon = "__base__/graphics/icons/blueprint-book.png",
    small_icon_size = 64,
    order = "c[automated-construction]-lb[window]",
  },
})


-- Ctrl+F (the game's own search key) opens the search field of the window that has one.
data:extend({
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
    type = "sprite",
    name = "lb-button-face-dark",
    filename = "__core__/graphics/gui-new.png",
    x = 0,
    y = 0,
    width = 17,
    height = 17,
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
})

-- The supply for trying designs out (see runtime/supply.lua): a constant combinator that puts the items set in its
-- slots on the belt in front of it, one lane each. It has no recipe: it is placed in the editing area.
do
  local base = data.raw["constant-combinator"]["constant-combinator"]
  local supply = table.deepcopy(base)
  supply.name = "lb-supply"
  supply.minable = { mining_time = 0.1, result = "lb-supply" }
  supply.placeable_by = { item = "lb-supply", count = 1 }
  supply.localised_name = { "entity-name.lb-supply" }
  supply.localised_description = { "entity-description.lb-supply" }
  supply.fast_replaceable_group = nil
  supply.next_upgrade = nil
  supply.circuit_wire_max_distance = 9

  -- Orange, so it is told from a combinator at a glance.
  local function tint(node)
    if type(node) ~= "table" then
      return
    end
    if node.filename and not (node.draw_as_shadow or node.draw_as_light) then
      node.tint = { r = 1, g = 0.62, b = 0.25 }
    end
    for _, child in pairs(node) do
      tint(child)
    end
  end
  tint(supply.sprites)

  local item = table.deepcopy(data.raw.item["constant-combinator"])
  item.name = "lb-supply"
  item.place_result = "lb-supply"
  item.hidden = true
  item.hidden_in_factoriopedia = true
  item.localised_name = { "entity-name.lb-supply" }
  item.localised_description = { "entity-description.lb-supply" }
  item.icons = { { icon = item.icon, icon_size = item.icon_size, tint = { r = 1, g = 0.62, b = 0.25 } } }
  item.icon = nil
  item.subgroup = item.subgroup
  data:extend({ supply, item })
end
