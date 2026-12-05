-- How fast every inserter of the game swings, as the mods have left it (a mod may change an inserter's speed: Pyanodons gives the basic inserter
-- the rotation of the long-handed one). The flow model reads it at run time (it cannot ask the game for it).
local speeds = {}
for name, prototype in pairs(data.raw["inserter"] or {}) do
  -- (and its own reach, where it picks up and drops as it stands: one whose spots were moved, by Bob's Adjustable Inserters, swings a longer or
  -- shorter way, see flow_graph.reach_factor)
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
