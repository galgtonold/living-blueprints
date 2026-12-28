-- Map overlay: a box per placement, with its name and conflict count.
-- Green boxes are up to date; orange boxes have conflicts or a removal waiting; each
-- conflicting entity gets a ring. The overlay is switched per player, and each player
-- only sees their own drawings. Every drawing is made for the game view and for the map.
local hits = require("runtime.gui.hits")
local expand = require("core.expand")
local library = require("runtime.library.library")
local instances = require("runtime.placements.instances")
local world = require("runtime.placements.world")
local richname = require("runtime.library.richname")
local variants = require("runtime.flow.variants")
local supply = require("runtime.parts.supply")
local production = require("runtime.flow.production")
local item_key = require("runtime.base.item_key")
local canonical = require("core.canonical")

local map = {}

-- Changes whenever what is drawn changes, so a loaded save is redrawn by the code that is running now.
map.VERSION = 22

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
  for _, list in pairs(storage.lb.render_by or {}) do
    for _, object in pairs(list) do
      if object.valid then
        object.destroy()
      end
    end
  end
  storage.lb.render_by = {}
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
-- (set while the editing area draws the markers of a design inside: they are its drawings, taken away with its boxes, not the map's)
local redirect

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
    if redirect then
      redirect[#redirect + 1] = draw_function(copy)
    else
      storage.lb.render[#storage.lb.render + 1] = draw_function(copy)
    end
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

-- Where a placement wants to be connected, shown in Alt mode: the supplies of its design (what goes on each lane of the belt there: one item, or
-- two side by side for a belt with an item on each lane), its drains (an arrow out) and the fluids its infinity pipes bring (not power: the game marks what has none),
-- each at its spot in the world, turned and flipped as the placement is. Wiring a placement up is then a matter of bringing to each what it shows.
local CONNECTION_VECTOR = supply.DIRECTION_VECTOR
local CONNECTION_SCALE = 0.5

local function connection_icon(player, surface, at, sprite)
  if not helpers.is_valid_sprite_path(sprite) then
    return
  end
  draw_for(player, rendering.draw_sprite, { sprite = "utility/entity_info_dark_background", target = at, surface = surface, x_scale = CONNECTION_SCALE,
    y_scale = CONNECTION_SCALE, only_in_alt_mode = true }, nil, true)
  draw_for(player, rendering.draw_sprite, { sprite = sprite, target = at, surface = surface, x_scale = CONNECTION_SCALE * 0.8,
    y_scale = CONNECTION_SCALE * 0.8, only_in_alt_mode = true }, nil, true)
end

-- What reaches a drain of the design, as the editor worked it out (see lab_flow.flow_summary), read for this placement (copper ore where the
-- drills stand on copper, see production.translation): a list of sprite paths, nil when it is not known. Worked out once a placement.
local function drain_items_of(instance)
  local summary = variants.summary_for(instance)
  if not (summary and summary.drains and #summary.drains > 0) then
    return nil
  end
  local flows = { produced = {}, consumed = {} }
  for _, entry in ipairs(summary.makes or {}) do
    flows.produced[entry.type .. "/" .. entry.name] = entry.rate
  end
  for _, entry in ipairs(summary.takes or {}) do
    flows.consumed[entry.type .. "/" .. entry.name] = entry.rate
  end
  local translation = production.translation(instance, flows)
  return function(x, y)
    for _, drain in ipairs(summary.drains) do
      if math.abs(drain.x - x) < 0.01 and math.abs(drain.y - y) < 0.01 then
        -- (what the placement makes in the world: coal from a miner on coal; at most three a lane, each once)
        local function sprites_of(list)
          local sprites, seen = {}, {}
          for _, entry in ipairs(list or {}) do
            local key = entry.type .. "/" .. entry.name
            local to = translation and translation.map[key]
            key = to and to.key or key
            if not seen[key] then
              seen[key] = true
              sprites[#sprites + 1] = item_key.sprite(key)
              if #sprites >= 3 then
                break
              end
            end
          end
          return sprites
        end
        local all = sprites_of(drain.items)
        if #all == 0 then
          return nil
        end
        -- (a summary from before the lanes were noted has the items only)
        local left, right = sprites_of(drain.left), sprites_of(drain.right)
        if not drain.left then
          left, right = all, all
        end
        return { all = all, left = left, right = right }
      end
    end
    return nil
  end
end

-- The test parts of a placement's design where they stand for its values: one beside the end of a repeat whose count is a parameter moves with it
-- (see expand.local_tests). Which copy each belongs to is kept while the designs it is made of stay as they are.
local function placed_tests(instance, definition)
  if not (definition.tests and #definition.tests > 0) then
    return {}
  end
  local definitions = library.peek_all()
  local cache = storage.lb.test_anchors
  if not cache then
    cache = {}
    storage.lb.test_anchors = cache
  end
  local key = library.reach_stamp(instance.definition, nil)
  local kept = cache[instance.definition]
  if not (kept and kept.key == key) then
    local ok, anchors = pcall(expand.test_anchors, definitions, instance.definition)
    kept = { key = key, anchors = ok and anchors or {} }
    cache[instance.definition] = kept
  end
  local ok, tests = pcall(expand.local_tests, definitions, instance.definition, instance.params, kept.anchors)
  return ok and tests or definition.tests
end

local function draw_connections(player, instance, definition, surface)
  local transform = instances.transform(instance)
  local drained
  for _, part in ipairs(placed_tests(instance, definition)) do
    local placed = expand.transform_position({ x = part.x, y = part.y }, transform)
    local at = { x = placed.x + transform.position.x, y = placed.y + transform.position.y }
    local data = type(part.data) == "table" and part.data or {}
    -- (a belt already stands where the supply or drain would: the belt goes on from the copy beside it, a design repeated in a row, so nothing is to
    -- be brought or taken there; shown only where the row begins and ends)
    local continued = supply.is_supply(part.name) and #surface.find_entities_filtered({ position = at, radius = 0.3,
      type = { "transport-belt", "underground-belt", "splitter", "linked-belt", "loader", "loader-1x1" } }) > 0
    if continued then
      -- (nothing drawn)
    elseif supply.is_supply(part.name) then
      local lanes = type(data.supply) == "table" and data.supply or {}
      -- (each lane carries up to three items; a lane with none takes away what comes in)
      local function items(list)
        local names = {}
        for _, entry in ipairs(type(list) == "table" and list or {}) do
          local name = type(entry) == "table" and entry.name or entry
          if type(name) == "string" then
            names[#names + 1] = name
          end
        end
        return names
      end
      local left, right = items(lanes.left), items(lanes.right)
      -- (a flipped placement has its belts' lanes the other way round)
      if transform.mirror then
        left, right = right, left
      end
      local direction = expand.placed_direction({ name = "transport-belt", direction = part.direction or 0 }, transform.rotation or 0, transform.mirror)
      local forward = CONNECTION_VECTOR[(direction or 0) % 16] or { 0, -1 }
      -- (the left lane is on the left of the way the belt goes; the items of a lane one after the other along it)
      local side = { forward[2], -forward[1] }
      local function row(sprites, offset)
        for number, sprite in ipairs(sprites) do
          local along = (number - (#sprites + 1) / 2) * 0.45
          connection_icon(player, surface, { x = at.x + side[1] * offset + forward[1] * along, y = at.y + side[2] * offset + forward[2] * along },
            sprite)
        end
      end
      -- (the same on both lanes: one row in the middle; else each lane's on its side of the belt)
      local function lanes_of(left_sprites, right_sprites)
        if table.concat(left_sprites, ",") == table.concat(right_sprites, ",") then
          row(left_sprites, 0)
        else
          row(left_sprites, 0.25)
          row(right_sprites, -0.25)
        end
      end
      if #left == 0 and #right == 0 then
        -- A drain: what the design gives out there on each lane, when the editor worked it out (laid out as the supplies are); else an arrow out.
        drained = drained == nil and (drain_items_of(instance) or false) or drained
        local found = drained and (drained(part.x, part.y) or (part.stored_x and drained(part.stored_x, part.stored_y)))
        if found then
          local out_left, out_right = found.left, found.right
          if transform.mirror then
            out_left, out_right = out_right, out_left
          end
          lanes_of(out_left, out_right)
        else
          connection_icon(player, surface, at, "utility/export")
        end
      else
        local function sprites(names)
          local list = {}
          for _, name in ipairs(names) do
            list[#list + 1] = item_key.sprite("item", name)
          end
          return list
        end
        lanes_of(sprites(left), sprites(right))
      end
    -- (a test part kept by a save from before the mod had its own infinity pipe has the game's name)
    elseif supply.is_pipe(part.name) or part.name == "infinity-pipe" then
      local fluid = data.fluid or (type(data.filter) == "table" and data.filter.name) or nil
      local sprite = fluid and ("fluid/" .. fluid)
      if not sprite then
        drained = drained == nil and (drain_items_of(instance) or false) or drained
        local found = drained and (drained(part.x, part.y) or (part.stored_x and drained(part.stored_x, part.stored_y)))
        sprite = found and found.all[1] or "utility/export"
      end
      connection_icon(player, surface, at, sprite)
    end
  end
end

-- The connection markers of a design inside the one being edited (what its supplies want, what its drains give), drawn in Alt mode in the editing
-- area as they are on the map for a placement; into `objects`, which the editing area takes away with the box of that design. `place` is
-- { definition, anchor, rotation }.
function map.draw_child_connections(objects, player, surface, place)
  local definition = library.peek(place.definition)
  if not (definition and definition.tests and #definition.tests > 0) then
    return
  end
  redirect = objects
  local ok, err = pcall(draw_connections, player, { definition = place.definition, anchor = place.anchor, rotation = place.rotation or 0,
    mirror = place.mirror, surface_index = surface.index, conflicts = {} }, definition, surface)
  redirect = nil
  if not ok then
    log("living-blueprints: markers of a design inside: " .. tostring(err))
  end
end

-- The box of a placement in whole tiles, kept while the designs and the placement's place, turn and values stay as they are: working it out
-- expands the whole design, and the map is drawn again on every change of any placement (with many large ones that took tens of milliseconds).
local function cached_box(definitions, instance)
  local cache = storage.lb.map_boxes
  if not (cache and cache.by) then
    cache = { by = {} }
    storage.lb.map_boxes = cache
  end
  -- (kept while the designs it is made of stay as they are: see library.reach_stamp)
  local key = canonical.of({ instance.definition, instances.transform(instance), library.reach_stamp(instance.definition, instance.params) })
  local kept = cache.by[instance.id]
  if not (kept and kept.key == key) then
    local left, top, right, bottom = map.tile_box_for(definitions, instance)
    kept = { key = key, left = left, top = top, right = right, bottom = bottom }
    cache.by[instance.id] = kept
  end
  return kept.left, kept.top, kept.right, kept.bottom
end

-- Whether each placement's box was drawn amber (waiting for a part to go, or in conflict), as it was drawn last: see map.stale. Kept in storage
-- (storage.lb.drawn_amber): it decides whether the map is redrawn, which changes the game, so a joining machine must see the same as the others.

-- Whether a placement is to be shown amber: it waits for a part to be removed, or has conflicts.
local function is_amber(instance)
  return #instance.conflicts > 0 or (instance.pending ~= nil and next(instance.pending) ~= nil)
end

-- Whether the box of a placement would now be drawn in another colour than it was: a placement that began or stopped waiting, or whose
-- conflicts came or went, without a redraw. (The wait for a part's removal begins in the check after a design is saved, and ends when the robots
-- are done, both without a part placed: the box stayed green while it waited, or amber after.)
function map.stale(instance)
  local drawn = storage.lb.drawn_amber
  return ((drawn and drawn[instance.id]) or false) ~= is_amber(instance)
end

-- Draws one placement for one player: its box, label, buttons, connections and conflict rings. Every drawing goes into the placement's own list
-- (storage.lb.render_by[id]) and every button is marked with it, so a placement that changed is drawn again alone (see map.refresh).
-- The other placements' boxes by surface, gathered when a narrow box first asks during one refresh and dropped at its end (from what is stored
-- alone, so the same for every player).
local others_index
-- (set while a placement is drawn when its label wanted more room than its box: see map.refresh, which draws such neighbours of a change again)
local narrow_now = false
local function others_on(definitions, surface_index)
  if not others_index then
    others_index = {}
    for _, other in ipairs(instances.sorted()) do
      local l, t, r, b = cached_box(definitions, other)
      if l then
        local list = others_index[other.surface_index] or {}
        others_index[other.surface_index] = list
        list[#list + 1] = { id = other.id, left = l, top = t, right = r, bottom = b }
      end
    end
  end
  return others_index[surface_index] or {}
end

-- How far a label starting at x = `left`, between `top` and `bottom`, may run to the right (at most `limit`) before it meets another
-- placement's box, or in the game view (`with_rows`) the name row above that box. A box with another right beside it gets no more than itself.
local function free_run(definitions, instance, left, top, bottom, limit, with_rows)
  local run = limit
  for _, other in ipairs(others_on(definitions, instance.surface_index)) do
    if other.id ~= instance.id and other.right > left and other.left < left + run
      and other.top - (with_rows and 1.4 or 0) < bottom and other.bottom > top then
      run = math.min(run, other.left - left - 0.1)
    end
  end
  return run
end

local function draw_one(player, definitions, instance)
    local surface = game.surfaces[instance.surface_index]
    local definition = definitions[instance.definition]
    -- Each drawing belongs to its own surface, so it is drawn whatever surface the player is on.
    if surface and definition then
      -- The box is the placement's parts in whole tiles, as tight as the orange box of the editing area (two placements side by side touch, not
      -- overlap).
      local left, top, right, bottom = cached_box(definitions, instance)
      if left then
        -- A placement waiting for a part to be removed is not up to date either.
        local conflicts = #instance.conflicts > 0
        local color = is_amber(instance) and AMBER or GREEN
        draw_for(player, rendering.draw_rectangle, {
          color = color,
          width = 2,
          filled = false,
          left_top = { x = left, y = top },
          right_bottom = { x = right, y = bottom },
          surface = surface,
        })
        draw_connections(player, instance, definition, surface)
        -- The buttons of a placement: open the design, its values (a design with parameters), stop tracking it.
        local shown_name = richname.shorten(definition.name, 28)
        local label_text = conflicts and (#instance.conflicts == 1
            and { "lb-map.map-conflicts-one", shown_name }
            or { "lb-map.map-conflicts-many", shown_name, #instance.conflicts })
          or { "lb-map.map-name", shown_name }
        local label_length = richname.width(shown_name) + (conflicts and 4 or 0)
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
        -- (a sprite of 10 pixels, a third of a tile, stretched over the place; drawn before the buttons, so under them: see lb-plate in data.lua)
        local function plate(l, t, r, b, game_only, chart_only)
          draw_for(player, rendering.draw_sprite, {
            sprite = "lb-plate", tint = { r = 0.035, g = 0.035, b = 0.035, a = 0.7 },
            target = { x = (l + r) / 2, y = (t + b) / 2 }, x_scale = (r - l) * 3.2, y_scale = (b - t) * 3.2, surface = surface,
          }, nil, game_only, chart_only)
        end

        -- The game view: the name on a plate above the box, in world units (it grows and shrinks with the zoom like the buildings), the buttons
        -- after it on the same row.
        do
          local width = math.max(3, label_length * 0.19 + 1)
          local label_y = top - 0.8
          -- A narrow box (a cell of a row of copies) keeps its row within itself: the next box's row starts where it ends. The buttons that do not
          -- fit are left out, stop tracking first (it is in the placement's list in the window too), and the name is shortened to what is left.
          local row_buttons, text = buttons, label_text
          local room = right - left
          local wanted = width + 0.3 + #buttons * 1.2
          if wanted > room + 0.05 then
            -- (past the box where nothing else is: a placement standing alone shows its whole row, however narrow)
            narrow_now = true
            room =math.max(room, free_run(definitions, instance, left, label_y - 0.5, label_y + 0.5, wanted + 0.1, true))
          end
          if wanted > room + 0.05 then
            -- What is given up, in turn, until the name fits shortened to a few letters: stop tracking, then the other buttons (all of them
            -- are in the placement's list in the window too). A box of 7 tiles lost its X as soon as a
            -- conflict's sign or the values button came, and a playtester found no way to unlink it on the map; a box of 3 tiles showed no name
            -- at all, the pencil taking the room.
            local without_x = {}
            for _, button in ipairs(buttons) do
              if button.action ~= "lb-detach" then
                without_x[#without_x + 1] = button
              end
            end
            local function room_for(row)
              local left_for_name = room - (#row > 0 and 0.3 + #row * 1.2 or 0)
              return math.floor((left_for_name - 1) / 0.19) - (conflicts and 4 or 0), left_for_name
            end
            local chosen
            for _, option in ipairs({ { buttons, 6 }, { without_x, 6 }, { without_x, 3 }, { {}, 3 } }) do
              if room_for(option[1]) >= option[2] then
                chosen = option[1]
                break
              end
            end
            if chosen then
              row_buttons = chosen
              local chars, left_for_name = room_for(chosen)
              local short = richname.shorten(definition.name, chars)
              text = conflicts and (#instance.conflicts == 1 and { "lb-map.map-conflicts-one", short }
                or { "lb-map.map-conflicts-many", short, #instance.conflicts }) or { "lb-map.map-name", short }
              width = math.min(width, math.max(1.5, left_for_name))
            else
              -- (too small for even a few letters: the buttons but the X, as before)
              row_buttons, text, width = without_x, nil, 0
            end
          end
          if text then
            plate(left, label_y - 0.5, left + width, label_y + 0.5, true, false)
            -- (the plate is a place to click, and to point at: the full name is shown, see the lb-map-name action)
            name_area(left, label_y - 0.5, left + width, label_y + 0.5, "game")
            draw_for(player, rendering.draw_text, {
              text = text, surface = surface, target = { x = left + 0.35, y = label_y },
              color = conflicts and LABEL_AMBER or LABEL_TEXT, scale = 1.15, alignment = "left", vertical_alignment = "middle", use_rich_text = true,
            }, nil, true, false)
          end
          local x = left + width + (text and 0.3 or 0)
          for _, button in ipairs(row_buttons) do
            add_button(button, x + 0.45, label_y, 0.9, true, false, "game")
            x = x + 1.2
          end
        end

        -- The map: the name inside the box at its top left corner, and the buttons after it; down the left side, turned, for a box much taller
        -- than wide. The way is the box's shape alone. A box too small for the name runs the label on out of it, to the right, as far as no other
        -- placement is there (it would lie over that one); where one is, the box shows the buttons alone, or nothing but itself.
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
          if not (shown and with_name) then
            -- A box too small for its name runs the whole label on, out of it to the right, where no other placement is: a placement standing
            -- alone showed nothing at all on the map.
            -- (shortened, as far as it must, to the room there is; or the buttons alone)
            narrow_now = true
            local char = CHART_CHAR_PX * px
            local full = label_length * char
            local wanted = pad + full + pad + buttons_length
            local run = free_run(definitions, instance, left, top, top + thickness, wanted + 0.1, false)
            local letters = math.min(label_length, math.floor((run - pad - pad - buttons_length) / char)) - (conflicts and 4 or 0)
            if letters >= 4 then
              turned, shown, with_name, text_scale = false, true, true, 1
              if run >= wanted then
                chart_text, text_length = label_text, full
              else
                local short = richname.shorten(shown_name, letters)
                chart_text = conflicts and (#instance.conflicts == 1 and { "lb-map.map-conflicts-one", short }
                  or { "lb-map.map-conflicts-many", short, #instance.conflicts }) or { "lb-map.map-name", short }
                text_length = (richname.width(short) + (conflicts and 4 or 0)) * char
              end
            elseif not shown and run >= pad + buttons_length then
              turned, shown, with_name = false, true, false
            end
          end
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
        -- (the parts where they stand, for the rings of the conflicts)
        local placed = #instance.conflicts > 0 and expand.instance_elements(definitions, instance.definition, instances.transform(instance)) or {}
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

-- The boxes of the placements, kept until the placement or its design changes (by the design's version, which a change of a design inside it raises
-- too): working each out again expanded the whole design, for every placement of the map, every half second while the player built anywhere, and
-- held the game up. Not saved; it only saves work.
local box_cache = {}

local function box_key(definitions, instance)
  local definition = definitions[instance.definition]
  -- (the design itself too: placement numbers start again when the placements are cleared, and a new one must not get an old one's box)
  local parts = { tostring(instance.definition), tostring(definition and definition.version), library.reach_stamp(instance.definition, instance.params), tostring(instance.surface_index), instance.anchor.x,
    instance.anchor.y, tostring(instance.rotation), tostring(instance.mirror) }
  if instance.params and next(instance.params) then
    local ids = {}
    for id in pairs(instance.params) do
      ids[#ids + 1] = id
    end
    table.sort(ids)
    for _, id in ipairs(ids) do
      local value = instance.params[id]
      parts[#parts + 1] = id .. "=" .. (type(value) == "table" and serpent.line(value, { comment = false, sortkeys = true }) or tostring(value))
    end
  end
  return table.concat(parts, "|")
end

-- Whether a kept box still fits the placement, by its fields (making the key's text for every placement each time cost more than the box saved, in a
-- base with many): the design, its version, where and how the placement stands, and its values (the same table as when the box was made, else by text).
local function still_fits(cached, definitions, instance)
  local definition = definitions[instance.definition]
  -- (the designs it reaches too: they change with every write of one of them, where a design's version does not, a capture over it say)
  if not (cached and cached.definition == instance.definition and cached.version == (definition and definition.version)
      and cached.epoch == library.reach_stamp(instance.definition, instance.params)
      and cached.surface == instance.surface_index and cached.x == instance.anchor.x and cached.y == instance.anchor.y
      and cached.rotation == instance.rotation and cached.mirror == instance.mirror) then
    return false
  end
  -- (a placement with no values of its own, most: nothing more to compare; values may be changed in their table, so those are compared as text)
  if cached.params == nil and instance.params == nil then
    return true
  end
  return cached.key == box_key(definitions, instance)
end

local function remember_fields(entry, definitions, instance)
  local definition = definitions[instance.definition]
  entry.definition, entry.version, entry.surface = instance.definition, definition and definition.version, instance.surface_index
  entry.epoch = library.reach_stamp(instance.definition, instance.params)
  entry.x, entry.y, entry.rotation, entry.mirror, entry.params = instance.anchor.x, instance.anchor.y, instance.rotation, instance.mirror, instance.params
  return entry
end

-- The box that a placement covers on the map, as left, top, right, bottom; nil when it has no parts.
function map.box_for(definitions, instance)
  local cached = box_cache[instance.id]
  if still_fits(cached, definitions, instance) then
    if not cached.left then
      return nil
    end
    return cached.left, cached.top, cached.right, cached.bottom
  end
  local key = box_key(definitions, instance)
  if cached and cached.key == key then
    if not cached.left then
      return nil
    end
    return cached.left, cached.top, cached.right, cached.bottom
  end
  local left, top, right, bottom = map.box_worked_out(definitions, instance)
  box_cache[instance.id] = remember_fields({ key = key, left = left, top = top, right = right, bottom = bottom }, definitions, instance)
  return left, top, right, bottom
end

-- The tiles a placement's parts cover ("x,y" -> true), kept as its box is: a change elsewhere (a belt built beside it) cannot be a conflict with it,
-- and checking the whole placement again for each belt built along a large one held the game up for tens of milliseconds every few ticks.
local tiles_cache = {}

function map.tiles_for(definitions, instance)
  local cached = tiles_cache[instance.id]
  if still_fits(cached, definitions, instance) then
    return cached.tiles
  end
  local key = box_key(definitions, instance)
  local tiles = {}
  local ok, placed = pcall(expand.instance_elements, definitions, instance.definition, instances.transform(instance))
  for _, element_state in pairs(ok and placed or {}) do
    local half_x, half_y = world.half_extents(element_state)
    local x, y = element_state.position.x, element_state.position.y
    for tx = math.floor(x - half_x + 1e-6), math.ceil(x + half_x - 1e-6) - 1 do
      for ty = math.floor(y - half_y + 1e-6), math.ceil(y + half_y - 1e-6) - 1 do
        tiles[tx .. "," .. ty] = true
      end
    end
  end
  tiles_cache[instance.id] = remember_fields({ key = key, tiles = tiles }, definitions, instance)
  return tiles
end

-- The box of a design as placed at the origin, for each design, version, turn and values: a placement's box is that moved to its anchor. Worked out
-- once for all the copies of a design (after a load every placement's box is asked for again: with 715 placements of 26 designs in a megabase,
-- working each out held one tick up for 0.6 seconds).
local shape_cache = {}

-- The entries of placements that are gone, dropped from the caches above (they are not saved, but a long game places and removes many).
function map.prune_caches()
  local live = storage.lb and storage.lb.instances or {}
  for _, cache in ipairs({ box_cache, tiles_cache, shape_cache }) do
    for id in pairs(cache) do
      if live[id] == nil then
        cache[id] = nil
      end
    end
  end
end
local function shape_of(definitions, instance)
  local definition = definitions[instance.definition]
  local key = table.concat({ tostring(instance.definition), tostring(definition and definition.version),
    tostring(library.reach_stamp(instance.definition, instance.params)), tostring(instance.rotation), tostring(instance.mirror),
    instance.params and next(instance.params) and serpent.line(instance.params, { comment = false, sortkeys = true }) or "" }, "|")
  local shape = shape_cache[key]
  if shape == nil then
    local placed = expand.instance_elements(definitions, instance.definition,
      { position = { x = 0, y = 0 }, rotation = instance.rotation, mirror = instance.mirror, params = instance.params })
    local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
    for _, element_state in pairs(placed) do
      local box = element_box(element_state)
      left, top = math.min(left, box.left), math.min(top, box.top)
      right, bottom = math.max(right, box.right), math.max(bottom, box.bottom)
    end
    shape = left ~= math.huge and { left = left, top = top, right = right, bottom = bottom } or false
    shape_cache[key] = shape
  end
  return shape
end

function map.box_worked_out(definitions, instance)
  local shape = shape_of(definitions, instance)
  if not shape then
    return nil
  end
  local x, y = instance.anchor.x, instance.anchor.y
  return shape.left + x, shape.top + y, shape.right + x, shape.bottom + y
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

-- What a placement is, in a small window beside its name: the full name, what the design takes in and gives out each second and its power (as its
-- figures had it the last time they were worked out in the editing area, see lab/flow.lua), and its machines. Shown while the mouse points at the
-- name in the game view, and for a few seconds after a click on the name (there and on the map). Pointing at one of the buttons beside the name says
-- what it does.
local INFO = "lb-map-info"
local INFO_SECONDS = 5
local HINTS = { ["lb-open-def"] = "map-hint-edit", ["lb-pp-open"] = "map-hint-values", ["lb-detach"] = "map-hint-stop",
  ["lb-merge-part-open"] = "map-hint-merge" }
-- What counts as a machine for the account (what works, not what carries).
local MACHINE_TYPES = { ["assembling-machine"] = true, furnace = true, ["mining-drill"] = true, ["rocket-silo"] = true, lab = true, boiler = true,
  generator = true, reactor = true, ["solar-panel"] = true, beacon = true }

function map.hide_info(player, kind)
  storage.lb.map_info = storage.lb.map_info or {}
  local shown = storage.lb.map_info[player.index]
  -- (with no kind, a window left without its record goes too: one is added under the same name next)
  if (shown and (kind == nil or shown.kind == kind)) or (kind == nil and player.gui.screen[INFO]) then
    local frame = player.gui.screen[INFO]
    if frame then
      frame.destroy()
    end
    storage.lb.map_info[player.index] = nil
  end
end

-- Where a position of the world is on the player's screen, in pixels (the view is centred on the player, or on the place looked at from afar).
local function screen_at(player, position)
  local resolution, zoom = player.display_resolution, player.zoom or 1
  local centre = player.position
  return { x = resolution.width / 2 + (position.x - centre.x) * 32 * zoom, y = resolution.height / 2 + (position.y - centre.y) * 32 * zoom }
end

-- (see format.rate: two significant digits below one)
local rate_text = require("runtime.base.format").rate

local watts = require("runtime.base.format").watts

-- The account of a design, in sections: { key = locale key of its name, cells = { text, ... } }, and notes above them (localised).
local function info_sections(definitions, instance, factor)
  -- (`factor`: how many copies there are of it, a design repeated inside another; all figures are times that)
  factor = factor or 1
  local sections, notes = {}, {}
  if #instance.conflicts > 0 then
    notes[#notes + 1] = { "lb-map.info-conflicts", #instance.conflicts }
  end
  -- (a placement with values of its own has the figures of those values, worked out out of sight; until they are in, the design's are shown, said so)
  local summary, kind = variants.summary_for(instance)
  if summary and kind == "defaults" then
    notes[#notes + 1] = { "lb-map.info-default-figures" }
  elseif summary and kind == "research" then
    notes[#notes + 1] = { "lb-map.info-research-figures" }
  end
  if summary then
    local function cells(list)
      local out = {}
      for index, entry in ipairs(list) do
        if index > 8 then
          out[#out + 1] = "…"
          break
        end
        local icon = item_key.rich(entry.type, entry.name)
        out[#out + 1] = entry.rate > 0 and (icon .. " " .. rate_text(entry.rate) .. "/s") or icon
      end
      return out
    end
    -- What is taken in and given out again (coal on the belt the plates leave by, say) passes through: what is taken of it is what is used, and what
    -- goes out of it unused has a row of its own.
    -- (as it is in the world: what the miners mine where they stand, what the furnaces smelt there, as in the production tab)
    local flows = { produced = {}, consumed = {} }
    for _, entry in ipairs(summary.makes or {}) do
      flows.produced[entry.type .. "/" .. entry.name] = entry.rate
    end
    for _, entry in ipairs(summary.takes or {}) do
      flows.consumed[entry.type .. "/" .. entry.name] = entry.rate
    end
    local translated, translation = pcall(production.translation, instance, flows)
    -- (held to what the belts carry: see production.cap_scale)
    local scale = translated and production.cap_scale(flows.consumed, translation, summary.caps) or 1
    local function in_world(list)
      local map_of = translated and translation and translation.map or {}
      local out, at = {}, {}
      for _, entry in ipairs(list or {}) do
        local to = map_of[entry.type .. "/" .. entry.name]
        local kind, name, rate = entry.type, entry.name, entry.rate * factor * scale
        if to then
          kind, name = to.key:match("^([^/]+)/(.+)$")
          rate = rate * (to.factor or 1)
        end
        local key = kind .. ":" .. name
        if at[key] then
          at[key].rate = at[key].rate + rate
        else
          at[key] = { type = kind, name = name, rate = rate }
          out[#out + 1] = at[key]
        end
      end
      table.sort(out, function(a, b)
        return a.rate > b.rate or (a.rate == b.rate and a.name < b.name)
      end)
      return out
    end
    local summary_makes, summary_takes = in_world(summary.makes), in_world(summary.takes)
    local made_of = {}
    for _, entry in ipairs(summary_makes) do
      made_of[entry.type .. ":" .. entry.name] = entry.rate
    end
    local takes, makes, passes, through_of = {}, {}, {}, {}
    for _, entry in ipairs(summary_takes) do
      local key = entry.type .. ":" .. entry.name
      local through = math.min(entry.rate, made_of[key] or 0)
      if through > 0.05 then
        through_of[key] = through
        passes[#passes + 1] = { type = entry.type, name = entry.name, rate = through }
      end
      if entry.rate - through > 0.05 or entry.rate == 0 then
        takes[#takes + 1] = { type = entry.type, name = entry.name, rate = entry.rate - through }
      end
    end
    for _, entry in ipairs(summary_makes) do
      local rest = entry.rate - (through_of[entry.type .. ":" .. entry.name] or 0)
      if rest > 0.05 then
        makes[#makes + 1] = { type = entry.type, name = entry.name, rate = rest }
      end
    end
    if #makes > 0 then
      sections[#sections + 1] = { key = "info-makes", cells = cells(makes) }
    end
    if #takes > 0 then
      sections[#sections + 1] = { key = "info-takes", cells = cells(takes) }
    end
    if #passes > 0 then
      sections[#sections + 1] = { key = "info-passes", cells = cells(passes) }
    end
    if (summary.uses or 0) > 0 or (summary.power_made or 0) > 0 then
      local power = { { "lb-map.info-uses", watts((summary.uses or 0) * factor) } }
      if (summary.power_made or 0) > 0 then
        power[#power + 1] = { "lb-map.info-power-made", watts(summary.power_made * factor) }
      end
      sections[#sections + 1] = { key = "info-power", cells = power }
    end
  else
    notes[#notes + 1] = { "lb-map.info-no-figures" }
  end
  -- The machines, by kind and recipe, the most first.
  local ok, elements = pcall(expand.local_elements, definitions, instance.definition, instance.params)
  local counts, order = {}, {}
  for _, element_state in pairs(ok and elements or {}) do
    local prototype = prototypes.entity[element_state.name]
    if prototype and MACHINE_TYPES[prototype.type] then
      local recipe = element_state.settings and element_state.settings.recipe
      local key = element_state.name .. "|" .. tostring(recipe)
      if not counts[key] then
        counts[key] = { name = element_state.name, recipe = recipe, count = 0 }
        order[#order + 1] = key
      end
      counts[key].count = counts[key].count + 1
    end
  end
  table.sort(order, function(x, y)
    if counts[x].count ~= counts[y].count then
      return counts[x].count > counts[y].count
    end
    return x < y
  end)
  local machines = {}
  for index, key in ipairs(order) do
    if index > 6 then
      machines[#machines + 1] = "…"
      break
    end
    local entry = counts[key]
    machines[#machines + 1] = (entry.count * factor) .. " × [entity=" .. entry.name .. "]"
      .. (entry.recipe and prototypes.recipe[entry.recipe] and (" → [recipe=" .. entry.recipe .. "]") or "")
  end
  if #machines > 0 then
    sections[#sections + 1] = { key = "info-machines", cells = machines }
  end
  return sections, notes
end

-- The body of a placement's window (see map.show_info, map.show_child_info): its notes, then a row a section - its name on the left, its items
-- in cells of one width on the right, so the icons and figures of the rows line up.
local function fill_info(frame, sections, notes)
  for _, note in ipairs(notes) do
    local label = frame.add({ type = "label", caption = note, style = "tooltip_label" })
    label.style.single_line = false
  end
  local grid = frame.add({ type = "table", column_count = 2 })
  grid.style.horizontal_spacing = 12
  grid.style.vertical_spacing = 4
  grid.style.top_margin = 4
  for _, section in ipairs(sections) do
    grid.add({ type = "label", caption = { "lb-map." .. section.key }, style = "tooltip_heading_label_category" })
    local cells = grid.add({ type = "table", column_count = 4 })
    cells.style.horizontal_spacing = 8
    cells.style.vertical_spacing = 4
    for _, text in ipairs(section.cells) do
      local cell = cells.add({ type = "label", caption = text })
      cell.style.minimal_width = section.key == "info-machines" and 96 or 72
    end
  end
end

-- The window at a point of the screen, kept on it, and remembered (`about`: { kind, instance or child }; a clicked one goes after a while).
local function place_info(player, frame, at, about)
  local resolution = player.display_resolution
  frame.location = { x = math.max(0, math.min(at.x, resolution.width - 400)), y = math.max(0, math.min(at.y, resolution.height - 200)) }
  storage.lb.map_info = storage.lb.map_info or {}
  storage.lb.map_info[player.index] = { kind = about.kind, until_tick = about.kind == "click" and game.tick + INFO_SECONDS * 60 or nil,
    instance = about.instance, child = about.child }
end

-- Shows the window for a placement (`kind`: "hover" while pointed at, "click" for a few seconds), or a hint for one of its buttons (`hint`).
function map.show_info(player, instance_id, kind, hint, near)
  local instance = instances.get(instance_id)
  -- (the stored designs, not copies: only read, on every hover)
  local definitions = library.peek_all()
  local definition = instance and definitions[instance.definition]
  if not definition then
    return false
  end
  local left, top, _, _ = map.tile_box_for(definitions, instance)
  if not left then
    return false
  end
  map.hide_info(player)
  local frame = player.gui.screen.add({ type = "frame", name = INFO, direction = "vertical", style = "tooltip_frame" })
  frame.ignored_by_interaction = true
  if hint then
    frame.add({ type = "label", caption = { "lb-map." .. hint } })
  else
    -- (built as the game's own tooltips are: the name in black on the light title strip, notes in tooltip text, section names in the tooltip's
    -- category colour)
    local head = frame.add({ type = "frame", style = "tooltip_title_frame_light" })
    head.add({ type = "label", caption = definition.name, style = "tooltip_heading_label" })
    fill_info(frame, info_sections(definitions, instance))
  end
  -- (just below the name, in the game view a little below its plate; a hint just below the button it is about, `near`; kept on the screen)
  local at = near and screen_at(player, { x = near.x, y = near.y + 0.6 })
    or screen_at(player, { x = left, y = top + (player.render_mode == defines.render_mode.chart and 4 or 0.4) })
  place_info(player, frame, at, { kind = kind, instance = instance_id })
  return true
end

-- The window about a design inside the one being edited, as a placement's (see map.show_info): what it takes in and gives out, times its copies
-- (a design repeated four times takes four times as much), and its machines. `tags` is { definition, count, x, y } (where its name is).
function map.show_child_info(player, tags, kind)
  local definitions = library.peek_all()
  local definition = definitions[tags.definition]
  if not definition then
    return false
  end
  map.hide_info(player)
  local count = math.max(1, tonumber(tags.count) or 1)
  local frame = player.gui.screen.add({ type = "frame", name = INFO, direction = "vertical", style = "tooltip_frame" })
  frame.ignored_by_interaction = true
  local head = frame.add({ type = "frame", style = "tooltip_title_frame_light" })
  head.add({ type = "label", caption = count > 1 and { "", definition.name, " ×", count } or definition.name, style = "tooltip_heading_label" })
  fill_info(frame, info_sections(definitions, { definition = tags.definition, conflicts = {}, anchor = { x = tags.x or 0, y = tags.y or 0 },
    rotation = 0, surface_index = player.surface.index }, count))
  place_info(player, frame, screen_at(player, { x = tags.x or 0, y = (tags.y or 0) + 0.6 }), { kind = kind, child = tags.definition })
  return true
end

-- A click anywhere closes the window that a click on a name opened. Which placement it was for is kept for the tick, so that a click on that same
-- name closes it rather than opening it again (the click on the name comes to map.show_info after this).
function map.close_clicked_info(player, tick)
  local shown = storage.lb.map_info and storage.lb.map_info[player.index]
  if shown and shown.kind == "click" then
    map.hide_info(player, "click")
    storage.lb.info_closed = storage.lb.info_closed or {}
    storage.lb.info_closed[player.index] = { instance = shown.instance, tick = tick }
  end
end

-- Windows shown by a click go after a few seconds.
function map.expire_info(tick)
  for index, shown in pairs(storage.lb.map_info or {}) do
    if shown.until_tick and tick >= shown.until_tick then
      local player = game.get_player(index)
      if player and player.valid then
        map.hide_info(player, "click")
      else
        storage.lb.map_info[index] = nil
      end
    end
  end
end

-- The mouse points at something else in the game view: when it is the name of a placement or one of its buttons (the invisible entity under it), the
-- window or the hint is shown while it does; otherwise the one shown so is taken away.
function map.hover(player, pointed)
  local selected = pointed or player.selected
  if selected and selected.valid and selected.name:sub(1, 7) == "lb-hit-" then
    local button = map.button_at(player, selected.position)
    if button and button.action == "lb-map-name" then
      map.show_info(player, button.tags.instance, "hover")
      return
    elseif button and button.action == "lb-child-name" then
      -- (the name of a design inside, in the editing area)
      map.show_child_info(player, button.tags, "hover")
      return
    elseif button and HINTS[button.action] and button.tags and button.tags.instance then
      map.show_info(player, button.tags.instance, "hover", HINTS[button.action], { x = button.left, y = button.bottom })
      return
    elseif button and button.action == "lb-open-def" then
      -- (the button that opens the design carries the design, not the placement: the hint alone, in place of any window shown, as
      -- map.show_info does: a window a click on a name opened was left, and the hint was added beside it under the same name, an error)
      map.hide_info(player)
      local frame = player.gui.screen.add({ type = "frame", name = INFO, direction = "vertical", style = "tooltip_frame" })
      frame.ignored_by_interaction = true
      frame.add({ type = "label", caption = { "lb-map.map-hint-edit" } })
      local at = screen_at(player, { x = button.left, y = button.bottom + 0.3 })
      frame.location = { x = math.max(0, at.x), y = math.max(0, at.y) }
      storage.lb.map_info = storage.lb.map_info or {}
      storage.lb.map_info[player.index] = { kind = "hover" }
      return
    end
  end
  map.hide_info(player, "hover")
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

-- Every drawing of the map, as one list (for tests, and what looks at them all).
function map.all_drawings()
  local all = {}
  for _, object in pairs(storage.lb.render or {}) do
    all[#all + 1] = object
  end
  for _, list in pairs(storage.lb.render_by or {}) do
    for _, object in pairs(list) do
      all[#all + 1] = object
    end
  end
  return all
end

-- Takes away one placement's drawings and buttons.
local function forget(id)
  for _, object in pairs(storage.lb.render_by[id] or {}) do
    if object.valid then
      object.destroy()
    end
  end
  storage.lb.render_by[id] = nil
  for index, list in pairs(storage.lb.map_buttons or {}) do
    local kept = {}
    for _, button in ipairs(list) do
      if button.owner ~= id then
        kept[#kept + 1] = button
      end
    end
    storage.lb.map_buttons[index] = kept
  end
end

-- Draws one placement for every player who has the overlay on, into its own list of drawings, its buttons marked as its own.
local function draw_instance(definitions, instance)
  local list = {}
  storage.lb.render_by[instance.id] = list
  local before = redirect
  redirect = list
  narrow_now = false
  for _, player in pairs(game.players) do
    if player.connected and map.enabled(player) then
      storage.lb.map_buttons[player.index] = storage.lb.map_buttons[player.index] or {}
      local buttons = storage.lb.map_buttons[player.index]
      local mark = #buttons
      draw_one(player, definitions, instance)
      for index = mark + 1, #buttons do
        buttons[index].owner = instance.id
      end
    end
  end
  redirect = before
  -- (where it stands, and whether its label looked for room beside it, for the neighbours' sake when something changes: see map.refresh)
  local left, top, right, bottom = cached_box(definitions, instance)
  storage.lb.drawn_box[instance.id] = left and { surface_index = instance.surface_index, left = left, top = top, right = right,
    bottom = bottom, narrow = narrow_now } or nil
end

-- The placements whose label may run out of their box into where one of `boxes` stands or stood: to the left of it, about level with it.
local function narrow_neighbours(boxes, skip)
  local found = {}
  for id, box in pairs(storage.lb.drawn_box) do
    if box.narrow and not skip[id] then
      for _, near in ipairs(boxes) do
        if near.surface_index == box.surface_index and box.left < near.left and near.left - box.left < 60
          and box.top - 1.5 < near.bottom and box.top + 4.5 > near.top - 1.5 then
          found[#found + 1] = id
          break
        end
      end
    end
  end
  table.sort(found)
  return found
end

-- Draws the placements again: all of them, or only those of `ids` (a list of placement ids: those that changed, or were added or removed).
-- Destroying and drawing every box, label and button of a megabase's 715 placements was some 13,000 drawings a player, each time any one changed.
function map.refresh(ids)
  storage.lb.render_by = storage.lb.render_by or {}
  storage.lb.map_buttons = storage.lb.map_buttons or {}
  storage.lb.drawn_amber = storage.lb.drawn_amber or {}
  -- (the stored designs as they are, not copies: the drawing only reads them)
  local definitions = library.peek_all()
  local drawn = storage.lb.drawn_amber
  others_index = nil
  if ids == nil then
    clear()
    remove_old_tags()
    drawn = {}
    storage.lb.drawn_amber = drawn
    storage.lb.drawn_box = {}
    for _, instance in ipairs(instances.sorted()) do
      draw_instance(definitions, instance)
      -- (the colour each placement is drawn in now, whether or not anyone has the boxes shown: see map.stale)
      drawn[instance.id] = is_amber(instance)
    end
  else
    storage.lb.drawn_box = storage.lb.drawn_box or {}
    local seen, boxes = {}, {}
    local function again(id)
      seen[id] = true
      forget(id)
      local old = storage.lb.drawn_box[id]
      storage.lb.drawn_box[id] = nil
      local instance = instances.get(id)
      if instance then
        draw_instance(definitions, instance)
        drawn[id] = is_amber(instance)
      else
        drawn[id] = nil
      end
      -- (only a box that came, went or moved concerns the neighbours: most redraws are a change of colour)
      local new = storage.lb.drawn_box[id]
      if not (old and new and old.surface_index == new.surface_index and old.left == new.left and old.top == new.top
          and old.right == new.right and old.bottom == new.bottom) then
        boxes[#boxes + 1] = old
        boxes[#boxes + 1] = new
      end
    end
    for _, id in ipairs(ids) do
      if not seen[id] then
        again(id)
      end
    end
    -- A label that ran out of its box beside one that changed may now lie over it, or one kept short may now find room where that one was.
    if #boxes > 0 then
      for _, id in ipairs(narrow_neighbours(boxes, seen)) do
        again(id)
      end
    end
  end
  others_index = nil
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
