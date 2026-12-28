-- How fast every inserter of the game swings, as the mods have left it (a mod may change an inserter's speed: Pyanodons gives the basic inserter
-- the rotation of the long-handed one). The flow model reads it at run time (it cannot ask the game for it).
local speeds = {}
for name, prototype in pairs(data.raw["inserter"] or {}) do
  -- (and its own reach, where it picks up and drops as it stands: one whose spots were moved, by Bob's Adjustable Inserters, swings a longer or
  -- shorter way, see inserter_rate in runtime/flow/flow_graph.lua)
  speeds[name] = { rotation = prototype.rotation_speed, extension = prototype.extension_speed, pickup = prototype.pickup_position,
    insert = prototype.insert_position }
end
data:extend({ { type = "mod-data", name = "lb-inserter-speeds", data = speeds } })

-- The supply is as fast as the fastest belt of the game, whatever mods add it: Space Age's turbo belt (60 a second) comes after this mod's data.lua,
-- so the speed is taken here, when every mod has made its belts.
do
  local fastest = 0
  for name, belt in pairs(data.raw["transport-belt"]) do
    if name ~= "lb-supply" and (belt.speed or 0) > fastest then
      fastest = belt.speed
    end
  end
  local supply = data.raw["transport-belt"]["lb-supply"]
  if supply and fastest > (supply.speed or 0) then
    supply.speed = fastest
  end
  local tunnel = data.raw["underground-belt"] and data.raw["underground-belt"]["lb-supply-underground"]
  if tunnel and fastest > (tunnel.speed or 0) then
    tunnel.speed = fastest
  end
end

-- A stand-in for a space platform's hub, for trying a platform's design out in the editing area (the game builds the real one only on a platform):
-- a cargo landing pad, the hub's counterpart on a planet, so cargo bays join it as they join the hub, with the hub's look (both draw the same way,
-- see their graphics_set). What it holds is what it asks for (kept there in the editing area); whatever else is put in is taken away.
do
  local hub = data.raw["space-platform-hub"] and data.raw["space-platform-hub"]["space-platform-hub"]
  local pad = data.raw["cargo-landing-pad"] and data.raw["cargo-landing-pad"]["cargo-landing-pad"]
  if hub and pad then
    local stand = table.deepcopy(pad)
    stand.name = "lb-platform-hub"
    -- (a mod may give the hub layered icons instead of one)
    stand.icon, stand.icons, stand.icon_size = hub.icon, table.deepcopy(hub.icons), hub.icon_size or 64
    stand.collision_box = table.deepcopy(hub.collision_box)
    stand.selection_box = table.deepcopy(hub.selection_box)
    stand.inventory_size = hub.inventory_size or stand.inventory_size
    stand.graphics_set = table.deepcopy(hub.graphics_set)
    stand.minable = { mining_time = 0.1, result = "lb-platform-hub" }
    stand.placeable_by = nil
    stand.surface_conditions = nil
    stand.radar_range = 0
    local item = table.deepcopy(data.raw["item"]["cargo-landing-pad"] or data.raw["item"]["infinity-chest"])
    item.name = "lb-platform-hub"
    item.icon, item.icons, item.icon_size = hub.icon, table.deepcopy(hub.icons), hub.icon_size or 64
    item.place_result = "lb-platform-hub"
    item.order = "z[lb-platform-hub]"
    item.subgroup = data.raw["item"]["infinity-chest"].subgroup
    -- (a landing pad takes nothing from inserters, a hub does: an unseen proxy over it, which hands what inserters put in to its inventory)
    local proxy = {
      type = "proxy-container",
      name = "lb-platform-hub-proxy",
      localised_name = { "entity-name.lb-platform-hub" },
      icon = hub.icon,
      icon_size = hub.icon_size or 64,
      flags = { "not-on-map", "placeable-off-grid", "not-blueprintable", "not-deconstructable", "hide-alt-info", "not-selectable-in-game" },
      selectable_in_game = false,
      collision_box = table.deepcopy(hub.collision_box),
      selection_box = table.deepcopy(hub.selection_box),
      collision_mask = { layers = {} },
      max_health = 1000,
      hidden = true,
      draw_inventory_content = false,
      picture = { filename = "__core__/graphics/empty.png", size = 1 },
    }
    data:extend({ stand, item, proxy })
  end
end

-- Lightning attractors are built only on a surface with lightning, which only a planet's own surface has: the editing area, a surface of its own,
-- has none, and a lightning rod could not be planned there even for Fulgora. So it is tied to a hidden planet of its own (see lab/ground.lua) that
-- has a planet's lightning, but never strikes: nothing in the editing area is hit, and its lightning attractors are only there to be planned.
-- (Only when some planet has lightning: Space Age's Fulgora, or a mod's.)
do
  local names = {}
  for name, planet in pairs(data.raw["planet"] or {}) do
    if planet.lightning_properties then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  local source = names[1] and data.raw["planet"][names[1]]
  if source then
    local lightning = table.deepcopy(source.lightning_properties)
    lightning.lightnings_per_chunk_per_tick = 0
    -- (and marks nothing as endangered by lightning: the game draws that warning on every unprotected building of a surface with lightning, and
    -- the editing area would show it on every building of every blueprint, also one for Nauvis)
    lightning.lightning_warning_icon = { filename = "__core__/graphics/empty.png", size = 1 }
    data:extend({ {
      type = "planet",
      name = "lb-editing-area",
      icon = source.icon,
      icons = table.deepcopy(source.icons),
      icon_size = source.icon_size,
      hidden = true,
      hidden_in_factoriopedia = true,
      distance = 0,
      orientation = 0,
      draw_orbit = false,
      lightning_properties = lightning,
      -- (and Nauvis's pollution: a surface's pollutant is its planet's, and with none the editing area took no pollution at all)
      pollutant_type = data.raw["planet"]["nauvis"] and data.raw["planet"]["nauvis"].pollutant_type or nil,
    } })
  end
  -- (the planets with lightning, for the editor: a lightning attractor built in the editing area sets it to one of them, see lab.location_for)
  data:extend({ { type = "mod-data", name = "lb-lightning-planets", data = { names = names } } })
end

-- What needs water, ground or empty space to be built (an offshore pump, an asteroid collector, a thruster, a rail ramp) can be built on the editing
-- area's floor: the floor's tiles have a layer of their own, and every rule of what tiles a part needs takes that layer too. The cursor and a
-- blueprint then show the part green there, as it is built (the editing area made it directly, past the rules, and the hand showed it red).
-- Nowhere else has that layer, so the rules are unchanged out in the world.
data:extend({ { type = "collision-layer", name = "lb_floor" } })
for _, name in ipairs({ "lb-floor-1", "lb-floor-2" }) do
  local tile = data.raw.tile[name]
  if tile then
    tile.collision_mask = tile.collision_mask or { layers = {} }
    tile.collision_mask.layers = tile.collision_mask.layers or {}
    tile.collision_mask.layers.lb_floor = true
  end
end
for _, kind in pairs(data.raw) do
  for _, prototype in pairs(kind) do
    for _, rule in pairs(type(prototype) == "table" and prototype.tile_buildability_rules or {}) do
      local required = rule.required_tiles
      if required then
        required.layers = required.layers or {}
        required.layers.lb_floor = true
      end
    end
  end
end

-- A mining drill can be built anywhere on the editing area's floor: the game builds one only where it finds something to dig, so the floor has a
-- hidden ground of its own, which every drill could dig (a category of its own, added to all of them). It is laid over an editing area by its
-- map generation rule only while a player there holds a drill (see runtime/lab/ground.lua); a drill built there is given its ore at once and the
-- hidden ground where it digs is taken away (see supply.set_drill_resource), and laid again where a drill goes (supply.drill_removed). Not
-- seen, not on the map, not selectable, never mined.
data:extend({
  { type = "resource-category", name = "lb-floor", hidden = true },
  {
    type = "resource",
    name = "lb-floor-ore",
    hidden = true,
    icon = "__core__/graphics/empty.png",
    icon_size = 1,
    flags = { "placeable-neutral", "not-on-map" },
    category = "lb-floor",
    infinite = true,
    minimum = 1,
    normal = 1,
    minable = { mining_time = 1000, results = {} },
    collision_box = { { -0.1, -0.1 }, { 0.1, 0.1 } },
    selection_box = { { -0.5, -0.5 }, { 0.5, 0.5 } },
    selectable_in_game = false,
    map_color = { 0, 0, 0, 0 },
    stage_counts = { 0 },
    stages = { sheet = { filename = "__core__/graphics/empty.png", size = 1, frame_count = 1, variation_count = 1 } },
  },
})
-- Laid by map generation's rule, except with Space Exploration: its universe gives every resource with such a rule to its planets and stops the
-- game at its start for one without a control of its own (one would put the hidden ground on its planets). There the editing area lays it by
-- script (see runtime/lab/ground.lua).
if not mods["space-exploration"] then
  data.raw.resource["lb-floor-ore"].autoplace = { probability_expression = "lb_lab_floor", richness_expression = "1" }
end
for _, drill in pairs(data.raw["mining-drill"] or {}) do
  drill.resource_categories = drill.resource_categories or {}
  table.insert(drill.resource_categories, "lb-floor")
end

-- A copy of each shoreline pump without the marks of where it can go (placeable_position_visualization): held in the editing area, where it can go
-- anywhere, the pump drew them on every tile. The hand holds a ghost of the copy there (see lab.pump_hand), and what is built of it is made the
-- real pump at once (see lab.realise); nothing of the copy stays.
for name, pump in pairs(data.raw["offshore-pump"] or {}) do
  if pump.placeable_position_visualization and not name:find("^lb%-") then
    local item
    for _, candidate in pairs(data.raw["item"] or {}) do
      if candidate.place_result == name then
        item = candidate
        break
      end
    end
    if item then
      local copy = table.deepcopy(pump)
      copy.name = "lb-nogrid-" .. name
      copy.placeable_position_visualization = nil
      copy.hidden = true
      copy.localised_name = pump.localised_name or { "entity-name." .. name }
      copy.localised_description = pump.localised_description or { "entity-description." .. name }
      copy.placeable_by = { item = copy.name, count = 1 }
      copy.minable = { mining_time = 0.1, result = item.name }
      copy.next_upgrade = nil
      copy.fast_replaceable_group = nil
      local copy_item = table.deepcopy(item)
      copy_item.name = copy.name
      copy_item.place_result = copy.name
      copy_item.hidden = true
      copy_item.localised_name = item.localised_name or { "entity-name." .. name }
      copy_item.localised_description = item.localised_description or { "item-description." .. item.name }
      data:extend({ copy, copy_item })
    end
  end
end
