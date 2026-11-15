-- Map overlay: a box per placement, with its name and conflict count.
-- Green boxes are up to date; orange boxes have conflicts or a removal waiting; each
-- conflicting entity gets a ring. The overlay is switched per player, and each player
-- only sees their own drawings. Every drawing is made for the game view and for the map.
local hits = require("runtime.hits")
local expand = require("core.expand")
local library = require("runtime.library")
local instances = require("runtime.instances")
local world = require("runtime.world")
local richname = require("runtime.richname")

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

-- On the map (zoomed out past the rendered world) the names, their plates and the buttons have one size in the world, as the map's own things:
-- they are as large as they read well at the closest zoom of the map, and shrink with everything else as the map is zoomed out. (Drawn at one size
-- on the screen they grew against the boxes of the designs.) Sizes in pixels at that zoom:
local CHART_ZOOM = 0.25
local CHART_TEXT_SCALE = 1.2 -- (as a text of this scale is on the screen; in the world it is that over the zoom)
local CHART_CHAR_PX = 9      -- (about the width of a letter of the name at that scale)
local CHART_LINE_PX = 22
local CHART_PAD_PX = 5
local CHART_BUTTON_PX = 22
-- (a name is drawn no smaller than this share of its size; shorter, beyond that)
local MIN_TEXT_SCALE = 0.55

-- Tiles per pixel of the map's drawings.
local function chart_tiles_per_pixel()
  return 1 / (32 * CHART_ZOOM)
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
        local shown_name = richname.shorten(definition.name, 28)
        local label_text = conflicts and (#instance.conflicts == 1
            and { "lb-map.map-conflicts-one", shown_name }
            or { "lb-map.map-conflicts-many", shown_name, #instance.conflicts })
          or { "lb-map.map-name", shown_name }
        local label_length = richname.width(shown_name) + (conflicts and 12 or 0)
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
        -- The name's own place: a click there shows the full name (on the map, where a long name is drawn small or shortened, that is the way to read
        -- it); in the game view an invisible entity under it lets pointing at it show the name as well (see map.hover).
        local function name_area(l, t, r, b, view)
          local list = storage.lb.map_buttons[player.index] or {}
          storage.lb.map_buttons[player.index] = list
          list[#list + 1] = { surface_index = surface.index, left = l, top = t, right = r, bottom = b, action = "lb-map-name",
            tags = { instance = instance.id, view = view }, view = view }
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
          -- (the plate is a place to click, and to point at: the full name is shown, see map.show_name)
          name_area(left, label_y - 0.5, left + width, label_y + 0.5, "game")
          draw_for(player, rendering.draw_text, {
            text = label_text, surface = surface, target = { x = left + 0.35, y = label_y },
            color = conflicts and LABEL_AMBER or LABEL_TEXT, scale = 1.15, alignment = "left", vertical_alignment = "middle", use_rich_text = true,
          }, nil, true, false)
          local x = left + width + 0.3
          for _, button in ipairs(buttons) do
            add_button(button, x + 0.45, label_y, 0.9, true, false, "game")
            x = x + 1.2
          end
        end

        -- The map: the name inside the box at its top left corner, and the buttons after it; down the left side, turned, for a box much taller
        -- than wide. The way is the box's shape alone. A box too small for the name shows the buttons alone, and one too small for those nothing but
        -- itself: never anything outside it, where it would lie over other placements.
        do
          local px = chart_tiles_per_pixel()
          local pad, button_size = CHART_PAD_PX * px, CHART_BUTTON_PX * px
          local text_length = label_length * CHART_CHAR_PX * px
          local buttons_length = #buttons * (button_size + pad)
          local thickness = CHART_LINE_PX * px + 2 * pad
          local box_width, box_height = right - left, bottom - top
          local turned = box_height > box_width * 1.5
          local along, across = turned and box_height or box_width, turned and box_width or box_height
          -- A name longer than the room left beside the buttons is drawn smaller, down to a little over half its size, and beyond that shortened.
          local room = along - pad - pad - buttons_length
          local text_scale, chart_text = 1, label_text
          if text_length > room and room > 0 then
            text_scale = math.max(MIN_TEXT_SCALE, room / text_length)
            if text_length * text_scale > room then
              local letters = math.floor(room / (CHART_CHAR_PX * px * text_scale))
              local short = richname.shorten(shown_name, letters - (conflicts and 12 or 0))
              chart_text = letters - (conflicts and 12 or 0) >= 4 and (conflicts and (#instance.conflicts == 1
                  and { "lb-map.map-conflicts-one", short } or { "lb-map.map-conflicts-many", short, #instance.conflicts })
                or { "lb-map.map-name", short }) or nil
            end
            text_length = math.min(text_length * text_scale, room)
          end
          local with_name = chart_text ~= nil and room > 0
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
              local x2, y2 = at(offset + text_length, thickness / 2)
              if turned then
                name_area(left, y, left + thickness, y2, "chart")
              else
                name_area(x, top, x2, top + thickness, "chart")
              end
              draw_for(player, rendering.draw_text, {
                text = chart_text, surface = surface, target = { x = x, y = y }, color = conflicts and LABEL_AMBER or LABEL_TEXT,
                scale = CHART_TEXT_SCALE / CHART_ZOOM * text_scale, alignment = "left", vertical_alignment = "middle", use_rich_text = true,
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
            for _, view in ipairs({ { mode = "game", f = 1 }, { mode = "chart", f = CHART_BUTTON_PX * chart_tiles_per_pixel() / 0.9 } }) do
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

-- The full name of a placement's design in a small panel just above its box, for one player: in the view it was asked from (the game view, or the
-- map). With `seconds` it goes by itself; without, it stays until map.hide_name (the one shown while the mouse points at the name).
local TIP_KEYS = { click = true, hover = true }

function map.hide_name(player, kind)
  storage.lb.name_tips = storage.lb.name_tips or {}
  local key = player.index .. ":" .. kind
  for _, object in ipairs(storage.lb.name_tips[key] or {}) do
    if object.valid then
      object.destroy()
    end
  end
  storage.lb.name_tips[key] = nil
end

function map.show_name(player, instance_id, view, kind, seconds)
  kind = TIP_KEYS[kind] and kind or "click"
  map.hide_name(player, kind)
  local instance = instances.get(instance_id)
  local definitions = library.read_all()
  local definition = instance and definitions[instance.definition]
  local surface = instance and game.surfaces[instance.surface_index]
  if not (definition and surface) then
    return false
  end
  local left, top = map.tile_box_for(definitions, instance)
  if not left then
    return false
  end
  local chart = view == "chart"
  -- (on the map at the map's size, see CHART_ZOOM; in the game view as its labels, a little higher than the name)
  local unit = 1 / (32 * CHART_ZOOM)
  local scale = chart and (CHART_TEXT_SCALE / CHART_ZOOM) or 1.15
  local pad = chart and CHART_PAD_PX * unit or 0.35
  local width = chart and (richname.width(definition.name) * CHART_CHAR_PX * unit + 2 * pad) or (richname.width(definition.name) * 0.19 + 2 * pad)
  local height = chart and (CHART_LINE_PX * unit + 2 * pad) or 1
  local bottom = chart and top or top - 1.4
  local objects = {}
  local mode = chart and "chart" or "game"
  objects[#objects + 1] = rendering.draw_rectangle({ color = { r = 0.12, g = 0.12, b = 0.12, a = 0.95 }, filled = true,
    left_top = { x = left, y = bottom - height }, right_bottom = { x = left + width, y = bottom }, surface = surface, players = { player },
    render_mode = mode, time_to_live = seconds and seconds * 60 or nil })
  objects[#objects + 1] = rendering.draw_text({ text = definition.name, surface = surface, players = { player }, render_mode = mode,
    target = { x = left + pad, y = bottom - height / 2 }, color = LABEL_TEXT, scale = scale, alignment = "left",
    vertical_alignment = "middle", use_rich_text = true, time_to_live = seconds and seconds * 60 or nil })
  storage.lb.name_tips = storage.lb.name_tips or {}
  storage.lb.name_tips[player.index .. ":" .. kind] = objects
  return true
end

-- The mouse points at something else in the game view: when it is the name of a placement (the invisible entity under it), its full name is shown
-- while it does; otherwise the one shown so is taken away.
function map.hover(player, pointed)
  local selected = pointed or player.selected
  if selected and selected.valid and selected.name:sub(1, 7) == "lb-hit-" then
    local button = map.button_at(player, selected.position)
    if button and button.action == "lb-map-name" then
      map.show_name(player, button.tags.instance, "game", "hover")
      return
    end
  end
  map.hide_name(player, "hover")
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


return map
