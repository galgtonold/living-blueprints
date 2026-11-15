-- Map overlay: a box per placement, with its name and conflict count.
-- Green boxes are up to date; orange boxes have conflicts or a removal waiting; each
-- conflicting entity gets a ring. The overlay is switched per player, and each player
-- only sees their own drawings. Every drawing is made for the game view and for the map.
local hits = require("runtime.hits")
local expand = require("core.expand")
local library = require("runtime.library")
local instances = require("runtime.instances")
local world = require("runtime.world")

local map = {}

-- Changes whenever what is drawn changes, so a loaded save is redrawn by the code that is running now.
map.VERSION = 21

local GREEN = { r = 0.3, g = 0.9, b = 0.4 }
local AMBER = { r = 1, g = 0.7, b = 0.1 }
-- Brighter than the box colour, so the label stays readable on sand and grass.
local LABEL_AMBER = { r = 1, g = 0.85, b = 0.35 }
-- White text on a dark plate, so the label reads on sand, grass and water alike.
local LABEL_TEXT = { r = 1, g = 1, b = 1 }

-- On by default; each player can turn it off for themselves.
function map.enabled(player)
  local settings = storage.lb.overlay or {}
  return settings[player.index] ~= false
end

function map.set(player, on)
  storage.lb.overlay = storage.lb.overlay or {}
  storage.lb.overlay[player.index] = on and true or false
  map.refresh()
  return storage.lb.overlay[player.index]
end

function map.toggle(player)
  return map.set(player, not map.enabled(player))
end

local function clear()
  storage.lb.map_buttons = {}
  for _, object in pairs(storage.lb.render or {}) do
    if object.valid then
      object.destroy()
    end
  end
  storage.lb.render = {}
end

-- The area an element covers, from its prototype's selection box, turned for east and west.
local function element_box(element_state)
  local ok, prototype = pcall(function()
    return prototypes.entity[element_state.name]
  end)
  local box = ok and prototype and prototype.selection_box or { left_top = { x = -0.5, y = -0.5 },
    right_bottom = { x = 0.5, y = 0.5 } }
  local l, t = box.left_top.x, box.left_top.y
  local r, b = box.right_bottom.x, box.right_bottom.y
  if (element_state.direction or 0) % 8 == 4 then
    l, t, r, b = -b, l, -t, r
  end
  local x, y = element_state.position.x, element_state.position.y
  return { left = x + l, top = y + t, right = x + r, bottom = y + b }
end

-- Draws one thing for the game view and for the map, visible only to one player.
local function draw_for(player, draw_function, params, chart_overrides, game_only, chart_only)
  for _, mode in ipairs(chart_only and { "chart" } or game_only and { "game" } or { "game", "chart" }) do
    local copy = {}
    for key, value in pairs(params) do
      copy[key] = value
    end
    if mode == "chart" then
      for key, value in pairs(chart_overrides or {}) do
        copy[key] = value
      end
    end
    copy.render_mode = mode
    copy.players = { player }
    storage.lb.render[#storage.lb.render + 1] = draw_function(copy)
  end
end

-- True while the player looks at the map (or remote view), where the buttons are offered.
function map.in_map(player)
  local mode = player.render_mode
  return mode == defines.render_mode.chart or mode == defines.render_mode.chart_zoomed_in
end

-- Draws every placement for one player who has the overlay on.
local function draw_placements(player, definitions)
  for _, instance in ipairs(instances.sorted()) do
    local surface = game.surfaces[instance.surface_index]
    local definition = definitions[instance.definition]
    -- Each drawing belongs to its own surface, so it is drawn whatever surface the player is on.
    if surface and definition then
      local placed = expand.instance_elements(definitions, instance.definition, instances.transform(instance))
      local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
      for _, element_state in pairs(placed) do
        local box = element_box(element_state)
        left, top = math.min(left, box.left), math.min(top, box.top)
        right, bottom = math.max(right, box.right), math.max(bottom, box.bottom)
      end
      if left < math.huge then
        -- A placement waiting for a part to be removed is not up to date either.
        local waiting = instance.pending and next(instance.pending) ~= nil
        local conflicts = #instance.conflicts > 0
        local color = (conflicts or waiting) and AMBER or GREEN
        draw_for(player, rendering.draw_rectangle, {
          color = color,
          width = 2,
          filled = false,
          left_top = { x = left - 0.3, y = top - 0.3 },
          right_bottom = { x = right + 0.3, y = bottom + 0.3 },
          surface = surface,
        })
        -- The label is drawn in the game view and on the map, in world units, so it grows and shrinks with
        -- the zoom like the buildings do (no map tags: they keep one size and are huge on small designs).
        -- The name starts at the box's left edge, with the buttons on the same row right after it.
        local shown_name = #definition.name > 28 and (definition.name:sub(1, 27) .. "…") or definition.name
        local width = math.max(3, #shown_name * 0.19 + 1 + (conflicts and 5 or 0))
        local label_x, label_y = left - 0.3 + width / 2, top - 1.1
        draw_for(player, rendering.draw_rectangle, {
          color = { r = 0.05, g = 0.05, b = 0.05, a = 0.7 },
          filled = true,
          left_top = { x = label_x - width / 2, y = label_y - 0.5 },
          right_bottom = { x = label_x + width / 2, y = label_y + 0.5 },
          surface = surface,
        })
        draw_for(player, rendering.draw_text, {
          text = conflicts and (#instance.conflicts == 1
              and { "lb-map.map-conflicts-one", shown_name }
              or { "lb-map.map-conflicts-many", shown_name, #instance.conflicts })
            or { "lb-map.map-name", shown_name },
          surface = surface,
          -- Left aligned, starting at the plate's left edge, just above the placement's own left edge.
          target = { x = label_x - width / 2 + 0.35, y = label_y },
          color = conflicts and LABEL_AMBER or LABEL_TEXT,
          -- In world units, so the text grows and shrinks with the zoom like the boxes (scale_with_zoom would
          -- keep it one size on the screen).
          scale = 1.15,
          alignment = "left",
          -- Centred on the plate's middle, so the plate and the text line up.
          vertical_alignment = "middle",
        })
        -- The buttons sit on the name's row, just after it, drawn in the map so they follow it as the map
        -- is moved and zoomed; a click on one is found by its place (see map.button_at).
        local buttons = {
          { sprite = "lb-pencil-white", width = 0.9, action = "lb-open-def", tags = { definition = instance.definition } },
        }
        -- A design with parameters has its values changed from here.
        if definition.params and #definition.params > 0 then
          buttons[#buttons + 1] = { sprite = "item/selector-combinator", width = 0.9, action = "lb-pp-open", tags = { instance = instance.id }, scale = 0.4 }
        end
        buttons[#buttons + 1] = { sprite = "utility/close", width = 0.9, action = "lb-detach", tags = { instance = instance.id } }
        local button_left, button_y = label_x + width / 2 + 0.3, label_y
        for _, button in ipairs(buttons) do
          local l, t, r, b = button_left, button_y - button.width / 2, button_left + button.width, button_y + button.width / 2
          -- The face of a native button, as a sprite (rectangles are always drawn on top of sprites).
          draw_for(player, rendering.draw_sprite, {
            sprite = "lb-button-face-dark", surface = surface, target = { x = (l + r) / 2, y = button_y },
            x_scale = 32 / 17 * button.width, y_scale = 32 / 17 * button.width,
          })
          draw_for(player, rendering.draw_sprite, {
            sprite = button.sprite, surface = surface, target = { x = (l + r) / 2, y = button_y },
            x_scale = button.scale or 0.5, y_scale = button.scale or 0.5,
          })
          local list = storage.lb.map_buttons[player.index] or {}
          storage.lb.map_buttons[player.index] = list
          list[#list + 1] = { surface_index = surface.index, left = l, top = t, right = r, bottom = b,
            action = button.action, tags = button.tags }
          button_left = r + 0.3
        end
        for _, item in ipairs(instance.conflicts) do
          -- A part the design removed is not in the expansion any more; ring where it stood.
          local element = placed[item.element_id] or instance.base[item.element_id]
          if element then
            local box = element_box(element)
            draw_for(player, rendering.draw_circle, {
              color = AMBER,
              radius = math.max(box.right - box.left, box.bottom - box.top) / 2 + 0.2,
              width = 3,
              filled = false,
              target = element.position,
              surface = surface,
            })
            -- A small button at the ring's corner opens the merge of this conflict; it is there also where nothing
            -- stands to be clicked.
            local reach = math.max(box.right - box.left, box.bottom - box.top) / 2 + 0.2
            local size = 0.9
            local cx, cy = element.position.x + reach * 0.75 + size / 2, element.position.y - reach * 0.75 - size / 2
            draw_for(player, rendering.draw_sprite, {
              sprite = "lb-button-face-dark", surface = surface, target = { x = cx, y = cy },
              x_scale = 32 / 17 * size, y_scale = 32 / 17 * size,
            })
            draw_for(player, rendering.draw_sprite, {
              sprite = "utility/warning_icon", surface = surface, target = { x = cx, y = cy },
              x_scale = 0.3, y_scale = 0.3,
            })
            local list = storage.lb.map_buttons[player.index] or {}
            storage.lb.map_buttons[player.index] = list
            list[#list + 1] = { surface_index = surface.index, left = cx - size / 2, top = cy - size / 2,
              right = cx + size / 2, bottom = cy + size / 2, action = "lb-merge-part-open",
              tags = { instance = instance.id, element = item.element_id } }
          end
        end
      end
    end
  end
end

-- The button drawn on the map at a position, or nil. Positions are in map tiles.
function map.button_at(player, position)
  for _, lists in ipairs({ storage.lb.map_buttons or {}, storage.lb.lab_buttons or {}, storage.lb.snap_buttons or {} }) do
    for _, button in ipairs(lists[player.index] or {}) do
      if button.surface_index == player.surface.index and position.x >= button.left and position.x <= button.right
        and position.y >= button.top and position.y <= button.bottom then
        return button
      end
    end
  end
  return nil
end

-- The box that a placement covers on the map, as left, top, right, bottom; nil when it has no parts.
function map.box_for(definitions, instance)
  local placed = expand.instance_elements(definitions, instance.definition, instances.transform(instance))
  local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
  for _, element_state in pairs(placed) do
    local box = element_box(element_state)
    left, top = math.min(left, box.left), math.min(top, box.top)
    right, bottom = math.max(right, box.right), math.max(bottom, box.bottom)
  end
  if left == math.huge then
    return nil
  end
  return left, top, right, bottom
end

-- The box a design covers as the game counts it for a blueprint: the collision boxes of its parts rounded out to whole tiles (the same measure as the orange
-- box of the editing area), as left, top, right, bottom; nil when it has no parts.
function map.tile_box_for(definitions, instance)
  local placed = expand.instance_elements(definitions, instance.definition, instances.transform(instance))
  local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
  for _, element_state in pairs(placed) do
    local half_x, half_y = world.half_extents(element_state)
    local x, y = element_state.position.x, element_state.position.y
    left, top = math.min(left, math.floor(x - half_x + 1e-6)), math.min(top, math.floor(y - half_y + 1e-6))
    right, bottom = math.max(right, math.ceil(x + half_x - 1e-6)), math.max(bottom, math.ceil(y + half_y - 1e-6))
  end
  if left == math.huge then
    return nil
  end
  return left, top, right, bottom
end

-- Map tags the mod made in an earlier version are removed; the names are drawn as part of each placement now.
local function remove_old_tags()
  for _, tag in pairs(storage.lb.chart_tags or {}) do
    if tag.valid then
      tag.destroy()
    end
  end
  storage.lb.chart_tags = nil
end

-- Rebuilds every player's drawings. Only players who have the overlay on get any.
function map.refresh()
  clear()
  local definitions = library.read_all()
  remove_old_tags()
  for _, player in pairs(game.players) do
    if player.connected and map.enabled(player) then
      draw_placements(player, definitions)
    end
  end
  -- Under each button an invisible entity, so the building behind it is not selected by the mouse over the button (only what changed is touched).
  local flat = {}
  for _, list in pairs(storage.lb.map_buttons or {}) do
    for _, button in ipairs(list) do
      flat[#flat + 1] = button
    end
  end
  hits.sync("map", flat, "neutral")
end

return map
