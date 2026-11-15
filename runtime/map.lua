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

-- On the map (zoomed out past the rendered world) the names are drawn at one size on the screen, as the game draws the names of players; the
-- plates under them and the buttons can only have a size in the world, which is worked out for the zoom in steps of a quarter (see
-- map.check_zoom): for the smallest zoom of the step, so the name always fits its plate. Sizes on the screen, in pixels:
local CHART_TEXT_SCALE = 1.2
local CHART_CHAR_PX = 9      -- (about the width of a letter of the name at that scale)
local CHART_LINE_PX = 22
local CHART_PAD_PX = 5
local CHART_BUTTON_PX = 22
local ZOOM_STEP = 1.25

-- The smallest zoom of the step a zoom is in (a power of ZOOM_STEP below 0.5), or nil when the map is not that far out.
local function zoom_step_for(zoom)
  if not zoom or zoom >= 0.5 then
    return nil
  end
  local steps = math.floor(math.log(0.5 / zoom) / math.log(ZOOM_STEP) + 1e-9)
  return 0.5 / ZOOM_STEP ^ (steps + 1)
end

-- Tiles per pixel of the map's drawings for a player (for the smallest zoom of the step the map is at).
local function chart_tiles_per_pixel(player)
  local zoom = storage.lb.map_zoom and storage.lb.map_zoom[player.index] or 0.25
  return 1 / (32 * zoom)
end

-- Draws every placement for one player who has the overlay on.
local function draw_placements(player, definitions)
  for _, instance in ipairs(instances.sorted()) do
    local surface = game.surfaces[instance.surface_index]
    local definition = definitions[instance.definition]
    -- Each drawing belongs to its own surface, so it is drawn whatever surface the player is on.
    if surface and definition then
      -- The box is the placement's parts in whole tiles, as tight as the orange box of the editing area (two placements side by side touch, not
      -- overlap).
      local placed = expand.instance_elements(definitions, instance.definition, instances.transform(instance))
      local left, top, right, bottom = map.tile_box_for(definitions, instance, placed)
      if left then
        -- A placement waiting for a part to be removed is not up to date either.
        local waiting = instance.pending and next(instance.pending) ~= nil
        local conflicts = #instance.conflicts > 0
        local color = (conflicts or waiting) and AMBER or GREEN
        draw_for(player, rendering.draw_rectangle, {
          color = color,
          width = 2,
          filled = false,
          left_top = { x = left, y = top },
          right_bottom = { x = right, y = bottom },
          surface = surface,
        })
        -- The buttons of a placement: open the design, its values (a design with parameters), stop tracking it.
        local shown_name = #definition.name > 28 and (definition.name:sub(1, 27) .. "…") or definition.name
        local label_text = conflicts and (#instance.conflicts == 1
            and { "lb-map.map-conflicts-one", shown_name }
            or { "lb-map.map-conflicts-many", shown_name, #instance.conflicts })
          or { "lb-map.map-name", shown_name }
        local label_length = #shown_name + (conflicts and 12 or 0)
        local buttons = {
          { sprite = "lb-pencil-white", action = "lb-open-def", tags = { definition = instance.definition } },
        }
        if definition.params and #definition.params > 0 then
          buttons[#buttons + 1] = { sprite = "item/selector-combinator", action = "lb-pp-open", tags = { instance = instance.id }, scale = 0.4 }
        end
        buttons[#buttons + 1] = { sprite = "utility/close", action = "lb-detach", tags = { instance = instance.id } }
        local function add_button(button, cx, cy, size, game_only, chart_only, view)
          -- The face of a native button, as a sprite (rectangles are always drawn on top of sprites).
          draw_for(player, rendering.draw_sprite, {
            sprite = "lb-button-face-dark", surface = surface, target = { x = cx, y = cy },
            x_scale = 32 / 17 * size, y_scale = 32 / 17 * size,
          }, nil, game_only, chart_only)
          draw_for(player, rendering.draw_sprite, {
            sprite = button.sprite, surface = surface, target = { x = cx, y = cy },
            x_scale = (button.scale or 0.5) * size / 0.9, y_scale = (button.scale or 0.5) * size / 0.9,
          }, nil, game_only, chart_only)
          local list = storage.lb.map_buttons[player.index] or {}
          storage.lb.map_buttons[player.index] = list
          list[#list + 1] = { surface_index = surface.index, left = cx - size / 2, top = cy - size / 2, right = cx + size / 2, bottom = cy + size / 2,
            action = button.action, tags = button.tags, view = view }
        end
        local function plate(l, t, r, b, game_only, chart_only)
          draw_for(player, rendering.draw_rectangle, {
            color = { r = 0.05, g = 0.05, b = 0.05, a = 0.7 }, filled = true,
            left_top = { x = l, y = t }, right_bottom = { x = r, y = b }, surface = surface,
          }, nil, game_only, chart_only)
        end

        -- The game view: the name on a plate above the box, in world units (it grows and shrinks with the zoom like the buildings), the buttons
        -- after it on the same row.
        do
          local width = math.max(3, label_length * 0.19 + 1)
          local label_y = top - 0.8
          plate(left, label_y - 0.5, left + width, label_y + 0.5, true, false)
          draw_for(player, rendering.draw_text, {
            text = label_text, surface = surface, target = { x = left + 0.35, y = label_y },
            color = conflicts and LABEL_AMBER or LABEL_TEXT, scale = 1.15, alignment = "left", vertical_alignment = "middle",
          }, nil, true, false)
          local x = left + width + 0.3
          for _, button in ipairs(buttons) do
            add_button(button, x + 0.45, label_y, 0.9, true, false, "game")
            x = x + 1.2
          end
        end

        -- The map: the name at one size on the screen, inside the box at its top left corner, and the buttons after it; down the left side, turned,
        -- for a box much taller than wide. The way is the box's shape alone. Zoomed out until they no longer fit the box, the buttons are shown
        -- without the name, and then nothing but the box: never outside it, where they would lie over other placements.
        do
          local px = chart_tiles_per_pixel(player)
          local pad, button_size = CHART_PAD_PX * px, CHART_BUTTON_PX * px
          local text_length = label_length * CHART_CHAR_PX * px
          local buttons_length = #buttons * (button_size + pad)
          local thickness = CHART_LINE_PX * px + 2 * pad
          local box_width, box_height = right - left, bottom - top
          local turned = box_height > box_width * 1.5
          local along, across = turned and box_height or box_width, turned and box_width or box_height
          local with_name = pad + text_length + pad + buttons_length <= along
          local shown = across >= thickness and (with_name or pad + buttons_length <= along)
          if shown then
            local length = pad + (with_name and text_length + pad or 0) + buttons_length
            -- (positions along the label: from the corner, across the box or down it)
            local function at(offset, middle)
              if turned then
                return left + middle, top + offset
              end
              return left + offset, top + middle
            end
            if turned then
              plate(left, top, left + thickness, top + length, false, true)
            else
              plate(left, top, left + length, top + thickness, false, true)
            end
            local offset = pad
            if with_name then
              local x, y = at(offset, thickness / 2)
              draw_for(player, rendering.draw_text, {
                text = label_text, surface = surface, target = { x = x, y = y }, color = conflicts and LABEL_AMBER or LABEL_TEXT,
                scale = CHART_TEXT_SCALE, scale_with_zoom = true, alignment = "left", vertical_alignment = "middle",
                -- (turned a quarter clockwise, read from the top down)
                orientation = turned and 0.25 or 0,
              }, nil, false, true)
              offset = offset + text_length + pad
            end
            for _, button in ipairs(buttons) do
              local x, y = at(offset + button_size / 2, thickness / 2)
              add_button(button, x, y, button_size, false, true, "chart")
              offset = offset + button_size + pad
            end
          end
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
            -- stands to be clicked. (Larger on a map zoomed out, as the buttons of the label.)
            local reach = math.max(box.right - box.left, box.bottom - box.top) / 2 + 0.2
            for _, view in ipairs({ { mode = "game", f = 1 }, { mode = "chart", f = CHART_BUTTON_PX * chart_tiles_per_pixel(player) / 0.9 } }) do
              local size = 0.9 * view.f
              local cx, cy = element.position.x + reach * 0.75 + size / 2, element.position.y - reach * 0.75 - size / 2
              draw_for(player, rendering.draw_sprite, {
                sprite = "lb-button-face-dark", surface = surface, target = { x = cx, y = cy },
                x_scale = 32 / 17 * size, y_scale = 32 / 17 * size,
              }, nil, view.mode == "game", view.mode == "chart")
              draw_for(player, rendering.draw_sprite, {
                sprite = "utility/warning_icon", surface = surface, target = { x = cx, y = cy },
                x_scale = 0.3 * view.f, y_scale = 0.3 * view.f,
              }, nil, view.mode == "game", view.mode == "chart")
              local list = storage.lb.map_buttons[player.index] or {}
              storage.lb.map_buttons[player.index] = list
              list[#list + 1] = { surface_index = surface.index, left = cx - size / 2, top = cy - size / 2,
                right = cx + size / 2, bottom = cy + size / 2, action = "lb-merge-part-open",
                tags = { instance = instance.id, element = item.element_id }, view = view.mode }
            end
          end
        end
      end
    end
  end
end

-- The button drawn on the map at a position, or nil. Positions are in map tiles.
function map.button_at(player, position)
  -- (the map's buttons are drawn twice, see draw_placements: those of the view the player looks at; the zoomed-in map shows the game view's)
  local view = player.render_mode == defines.render_mode.chart and "chart" or "game"
  for _, lists in ipairs({ storage.lb.map_buttons or {}, storage.lb.lab_buttons or {}, storage.lb.snap_buttons or {} }) do
    for _, button in ipairs(lists[player.index] or {}) do
      if button.surface_index == player.surface.index and (button.view == nil or button.view == view)
        and position.x >= button.left and position.x <= button.right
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
function map.tile_box_for(definitions, instance, placed)
  placed = placed or expand.instance_elements(definitions, instance.definition, instances.transform(instance))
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
      -- (only the game view's: in the map nothing is selected, and the map's buttons can be large)
      if button.view ~= "chart" then
        flat[#flat + 1] = button
      end
    end
  end
  hits.sync("map", flat, "neutral")
end

-- Called a few times a second: a player looking at the map who zoomed in or out by a step has the plates and buttons drawn again at the size
-- for that zoom (see zoom_step_for).
function map.check_zoom()
  local changed = false
  storage.lb.map_zoom = storage.lb.map_zoom or {}
  for _, player in pairs(game.connected_players) do
    if player.render_mode == defines.render_mode.chart and map.enabled(player) then
      local ok, zoom = pcall(function()
        return player.zoom
      end)
      local step = zoom_step_for(ok and zoom or nil)
      if step and storage.lb.map_zoom[player.index] ~= step then
        storage.lb.map_zoom[player.index] = step
        changed = true
      end
    end
  end
  if changed then
    map.refresh()
  end
end

return map
