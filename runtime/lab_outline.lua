local shared = require("runtime.lab_shared")
local perf = require("runtime.perf")
local library, map, lab, MARGIN, state_root = shared.library, shared.map, shared.lab, shared.MARGIN, shared.state_root
local TEST_SET, surface = shared.TEST_SET, shared.surface
local size_at = shared.size_at

-- The pending links that still refer to a design that exists.
local function live_links(links)
  local kept = {}
  for _, link in ipairs(links or {}) do
    if library.exists(link.definition) then
      kept[#kept + 1] = link
    end
  end
  return kept
end

-- The furthest the game view zooms out (Factorio clamps to this). The outline is drawn around what
-- is placed, so it is usually well inside the view; the map (M) shows all of it.
local OUTLINE_ZOOM = 0.4
-- Tiles of room framed around a design when it opens, and the closest the camera goes in then.
local FRAME_PAD = 6
local MAX_FRAME_ZOOM = 1.2

-- The outline is never smaller than this, so an empty design still shows where to build.
local OUTLINE_MIN = 4
-- Space left around the parts inside the outline.
local OUTLINE_PAD = 1

-- The box that spans everything placed in the editing area, with a little space around it. It only
-- ever covers the editing area itself, which is the ground that can be built on.
local function content_box(lab_surface, origin)
  local whole = shared.area_at(origin)
  local area_left, area_top = whole.left_top.x, whole.left_top.y
  local area_right, area_bottom = whole.right_bottom.x, whole.right_bottom.y
  local left, top, right, bottom
  for _, entity in pairs(lab_surface.find_entities({ left_top = { x = area_left, y = area_top },
    right_bottom = { x = area_right, y = area_bottom } })) do
    -- Ambient creatures and loose items are not part of the design, so they do not stretch the box.
    if entity.valid and entity.type ~= "character" and entity.type ~= "item-entity" and entity.type ~= "fish"
        and not TEST_SET[entity.name] and not (entity.type == "entity-ghost" and TEST_SET[entity.ghost_name]) then
      -- The entity's own footprint, so a belt does not get the room a three-tile machine needs.
      -- selection_box is already in map coordinates.
      local box = entity.selection_box
      left, top = math.min(left or box.left_top.x, box.left_top.x), math.min(top or box.left_top.y, box.left_top.y)
      right = math.max(right or box.right_bottom.x, box.right_bottom.x)
      bottom = math.max(bottom or box.right_bottom.y, box.right_bottom.y)
    end
  end
  if not left then
    -- Nothing placed yet: a small box where the player starts building.
    left, top = origin.x, origin.y
    right, bottom = origin.x + OUTLINE_MIN, origin.y + OUTLINE_MIN
  else
    left, top = left - OUTLINE_PAD, top - OUTLINE_PAD
    right, bottom = right + OUTLINE_PAD, bottom + OUTLINE_PAD
    -- Never smaller than OUTLINE_MIN, kept around the middle of what is placed.
    local half = OUTLINE_MIN / 2
    local cx, cy = (left + right) / 2, (top + bottom) / 2
    left, right = math.min(left, cx - half), math.max(right, cx + half)
    top, bottom = math.min(top, cy - half), math.max(bottom, cy + half)
  end
  return {
    left = math.max(area_left, math.floor(left)),
    top = math.max(area_top, math.floor(top)),
    right = math.min(area_right, math.ceil(right)),
    bottom = math.min(area_bottom, math.ceil(bottom)),
  }
end

-- Draws the outline for one player around a box. Returns the drawings and a key that says where the
-- outline is, so an unchanged box is not drawn again.
local function draw_outline(lab_surface, player, box)
  local key = box.left .. ":" .. box.top .. ":" .. box.right .. ":" .. box.bottom
  -- The test interface edits as a stand-in table, which no game object can show a drawing to.
  if not (player and player.valid) then
    return {}, key
  end
  local edge = {}
  edge[1] = rendering.draw_rectangle({
    color = { r = 1, g = 0.6, b = 0.1, a = 0.9 },
    width = 2,
    filled = false,
    left_top = { x = box.left, y = box.top },
    right_bottom = { x = box.right, y = box.bottom },
    surface = lab_surface,
    forces = { shared.EDITOR_FORCE },
  })
  return edge, key
end

-- The boxes of the child designs inside the design being edited, saved ones and those waiting for Save,
-- with the name of each, as {name, left, top, right, bottom}.
local function child_boxes(session)
  local definitions = library.peek_all()
  local boxes, loops = {}, {}
  local function add(link, saved_id, pending_id)
    local child = definitions[link.definition]
    if not child then
      return
    end
    local anchor = { x = session.origin.x + link.position.x, y = session.origin.y + link.position.y }
    local left, top, right, bottom = map.box_for(definitions, { definition = link.definition, anchor = anchor,
      rotation = link.rotation or 0 })
    if left then
      -- A design a parameter picks says so: which parameter, after its name.
      local driver = link.design_param
      local edits = saved_id and session.link_edits and session.link_edits[saved_id]
      if edits then
        driver = edits.design_param
      end
      local driver_name
      for _, param in ipairs(driver and session.meta and session.meta.params or {}) do
        if param.id == driver then
          driver_name = param.name
        end
      end
      local box = { name = driver_name and (child.name .. "  ← " .. driver_name) or child.name, definition = link.definition, left = left - 0.3, top = top - 0.3, right = right + 0.3, bottom = bottom + 0.3,
        link = saved_id, pending = pending_id, members = { { link = saved_id, pending = pending_id } }, driven = driver_name ~= nil }
      local loop = link.loop
      -- (the rows of a grid of copies are one object too)
      local key = loop and (loop.grid and ("g" .. loop.grid.id) or loop.id)
      local order = loop and ((loop.grid and loop.grid.row or 0) * 100000 + loop.index)
      if loop and loops[key] then
        -- The copies of one loop are one object: a box around all of them, one header.
        local group = loops[key]
        group.left, group.top = math.min(group.left, box.left), math.min(group.top, box.top)
        group.right, group.bottom = math.max(group.right, box.right), math.max(group.bottom, box.bottom)
        group.members[#group.members + 1] = { link = saved_id, pending = pending_id }
        group.parts[#group.parts + 1] = { left = box.left, top = box.top, right = box.right, bottom = box.bottom }
        group.columns = math.max(group.columns, loop.count or 1)
        if order < group.first_index then
          group.first_index, group.link, group.pending = order, saved_id, pending_id
        end
        return
      end
      if loop then
        box.first_index, box.looped = order, true
        box.parts = { { left = box.left, top = box.top, right = box.right, bottom = box.bottom } }
        box.columns, box.rows = loop.count or 1, loop.grid and loop.grid.rows or 1
        loops[key] = box
      end
      boxes[#boxes + 1] = box
    end
  end
  local own = definitions[session.definition]
  for link_id, link in pairs(own and own.children or {}) do
    if not (session.removed and session.removed[link_id]) then
      add(link, link_id, nil)
    end
  end
  for _, link in ipairs(session.links or {}) do
    add(link, nil, link.id)
  end
  for _, box in ipairs(boxes) do
    if box.looped and #box.members > 1 then
      -- (five copies in a row, three rows: "Name 5×3")
      box.label = box.rows > 1 and (box.name .. " " .. box.columns .. "×" .. box.rows) or (box.name .. " ×" .. #box.members)
    end
  end
  return boxes
end

-- Draws a box and a name around every child design, so what was placed inside this design can be seen.
local function children_key(boxes)
  local key = {}
  for _, box in ipairs(boxes) do
    key[#key + 1] = (box.label or box.name) .. tostring(box.link) .. tostring(box.pending) .. box.left .. ":" .. box.top .. ":" .. box.right .. ":" .. box.bottom .. ":" .. #(box.parts or {}) .. (box.driven and "d" or "")
  end
  return table.concat(key, "|")
end

local function draw_children(lab_surface, player, boxes)
  local objects = {}
  for _, box in ipairs(boxes) do
    objects[#objects + 1] = rendering.draw_rectangle({
      color = { r = 0.35, g = 0.8, b = 1, a = 0.95 }, width = 2, filled = false,
      left_top = { x = box.left, y = box.top }, right_bottom = { x = box.right, y = box.bottom },
      surface = lab_surface, forces = { shared.EDITOR_FORCE },
    })
    -- Thin dashed lines between the copies of a repeated design, where one ends and the next begins (each line once, across the whole box).
    if box.parts and #box.parts > 1 then
      local function between(from, to, low, high)
        local seen, lines = {}, {}
        for _, part in ipairs(box.parts) do
          for _, value in ipairs({ part[from] + 0.3, part[to] - 0.3 }) do
            local key = math.floor(value * 10 + 0.5)
            if value > low + 0.05 and value < high - 0.05 and not seen[key] then
              seen[key] = true
              lines[#lines + 1] = value
            end
          end
        end
        return lines
      end
      local dash = { color = { r = 0.35, g = 0.8, b = 1, a = 0.55 }, width = 1, dash_length = 0.3, gap_length = 0.25,
        surface = lab_surface, forces = { shared.EDITOR_FORCE } }
      local function line(from, to)
        local spec = {}
        for key, value in pairs(dash) do spec[key] = value end
        spec.from, spec.to = from, to
        objects[#objects + 1] = rendering.draw_line(spec)
      end
      for _, x in ipairs(between("left", "right", box.left + 0.3, box.right - 0.3)) do
        line({ x = x, y = box.top + 0.3 }, { x = x, y = box.bottom - 0.3 })
      end
      for _, y in ipairs(between("top", "bottom", box.top + 0.3, box.bottom - 0.3)) do
        line({ x = box.left + 0.3, y = y }, { x = box.right - 0.3, y = y })
      end
    end
    local title = box.label or box.name
    local shown = #title > 28 and (title:sub(1, 27) .. "…") or title
    local width = math.max(3, #shown * 0.19 + 1)
    objects[#objects + 1] = rendering.draw_rectangle({
      -- (blue when a design parameter decides which design stands here)
      color = box.driven and { r = 0.1, g = 0.3, b = 0.7, a = 0.9 } or { r = 0.05, g = 0.05, b = 0.05, a = 0.7 }, filled = true,
      left_top = { x = box.left, y = box.top - 1.6 }, right_bottom = { x = box.left + width, y = box.top - 0.4 },
      surface = lab_surface, forces = { shared.EDITOR_FORCE },
    })
    objects[#objects + 1] = rendering.draw_text({
      -- In world units, as on the map: the text grows and shrinks with the zoom like the buildings do.
      text = shown, color = { r = 1, g = 1, b = 1 }, scale = 1.15,
      target = { x = box.left + 0.35, y = box.top - 1 }, alignment = "left", vertical_alignment = "middle",
      surface = lab_surface, forces = { shared.EDITOR_FORCE },
    })
    -- A button right after the name takes the design out of this one, keeping its buildings as this design's own.
    local size = 0.9
    local bx = box.left + width + 0.3
    objects[#objects + 1] = rendering.draw_sprite({
      sprite = "lb-button-face-dark", target = { x = bx + size / 2, y = box.top - 1 },
      x_scale = 32 / 17 * size, y_scale = 32 / 17 * size, surface = lab_surface, forces = { shared.EDITOR_FORCE },
    })
    objects[#objects + 1] = rendering.draw_sprite({
      sprite = "utility/close", target = { x = bx + size / 2, y = box.top - 1 },
      x_scale = 0.5, y_scale = 0.5, surface = lab_surface, forces = { shared.EDITOR_FORCE },
    })
    storage.lb.lab_buttons = storage.lb.lab_buttons or {}
    local list = storage.lb.lab_buttons[player.index] or {}
    storage.lb.lab_buttons[player.index] = list
    list[#list + 1] = { surface_index = lab_surface.index, left = bx, top = box.top - 1 - size / 2, right = bx + size,
      bottom = box.top - 1 + size / 2, action = "lb-child-detach",
      tags = { link = box.link, pending = box.pending, members = box.looped and box.members or nil } }
    -- Beside it a pencil opens the design for editing, so it is at hand on the box and not only in the list at the left.
    local edit_x = bx + size + 0.2
    objects[#objects + 1] = rendering.draw_sprite({
      sprite = "lb-button-face-dark", target = { x = edit_x + size / 2, y = box.top - 1 },
      x_scale = 32 / 17 * size, y_scale = 32 / 17 * size, surface = lab_surface, forces = { shared.EDITOR_FORCE },
    })
    objects[#objects + 1] = rendering.draw_sprite({
      sprite = "utility/rename_icon", target = { x = edit_x + size / 2, y = box.top - 1 },
      x_scale = 0.5, y_scale = 0.5, surface = lab_surface, forces = { shared.EDITOR_FORCE },
    })
    list[#list + 1] = { surface_index = lab_surface.index, left = edit_x, top = box.top - 1 - size / 2, right = edit_x + size,
      bottom = box.top - 1 + size / 2, action = "lb-child-edit", tags = { definition = box.definition } }
    -- A small arrow on each side repeats the design that way: it asks for the count and the spacing.
    if box.link or box.pending then
      local middle_x, middle_y = (box.left + box.right) / 2, (box.top + box.bottom) / 2
      -- Half a tile across, centred on the blue line of the box.
      local arrows = {
        east = { x = box.right, y = middle_y, dx = 1, dy = 0 }, west = { x = box.left, y = middle_y, dx = -1, dy = 0 },
        south = { x = middle_x, y = box.bottom, dx = 0, dy = 1 }, north = { x = middle_x, y = box.top, dx = 0, dy = -1 },
      }
      for direction, arrow in pairs(arrows) do
        local radius = 0.225
        objects[#objects + 1] = rendering.draw_sprite({
          sprite = "lb-button-face-dark", target = { x = arrow.x, y = arrow.y },
          x_scale = 32 / 17 * radius * 2, y_scale = 32 / 17 * radius * 2, surface = lab_surface, forces = { shared.EDITOR_FORCE },
        })
        -- The triangle points the way the copies will go.
        local tip = { x = arrow.x + arrow.dx * 0.15, y = arrow.y + arrow.dy * 0.15 }
        local base_a = { x = arrow.x - arrow.dx * 0.1 - arrow.dy * 0.125, y = arrow.y - arrow.dy * 0.1 + arrow.dx * 0.125 }
        local base_b = { x = arrow.x - arrow.dx * 0.1 + arrow.dy * 0.125, y = arrow.y - arrow.dy * 0.1 - arrow.dx * 0.125 }
        objects[#objects + 1] = rendering.draw_polygon({
          color = { r = 1, g = 1, b = 1 }, vertices = { tip, base_a, base_b },
          surface = lab_surface, forces = { shared.EDITOR_FORCE },
        })
        list[#list + 1] = { surface_index = lab_surface.index, left = arrow.x - radius, top = arrow.y - radius,
          right = arrow.x + radius, bottom = arrow.y + radius, action = "lb-loop-set",
          tags = { link = box.link, pending = box.pending, direction = direction } }
      end
    end
  end
  return objects
end

local function clear_children(session, player_index)
  if player_index and storage.lb.lab_buttons then
    storage.lb.lab_buttons[player_index] = nil
  end
  for _, object in ipairs(session.child_draw or {}) do
    if object.valid then
      object.destroy()
    end
  end
  session.child_draw, session.child_key = nil, nil
end

-- The rings around inserters that are too slow for what they feed (see wire.lua): shown to the player who wired up, and
-- removed when they stop editing or wire up again.
function lab.clear_slow_marks(player_index)
  local marks = storage.lb.slow_marks and storage.lb.slow_marks[player_index]
  for _, object in ipairs(marks or {}) do
    if object.valid then
      object.destroy()
    end
  end
  if storage.lb.slow_marks then
    storage.lb.slow_marks[player_index] = nil
  end
end

function lab.mark_slow(player, inserters)
  lab.clear_slow_marks(player.index)
  local marks = {}
  for _, inserter in pairs(inserters) do
    if inserter.valid then
      for _, mode in ipairs({ "game", "chart" }) do
        marks[#marks + 1] = rendering.draw_circle({ color = { r = 1, g = 0.2, b = 0.15 }, radius = 0.9, width = 4, filled = false,
          target = inserter.position, surface = inserter.surface, players = { player }, render_mode = mode })
        marks[#marks + 1] = rendering.draw_circle({ color = { r = 1, g = 0.2, b = 0.15, a = 0.25 }, radius = 0.9, filled = true,
          target = inserter.position, surface = inserter.surface, players = { player }, render_mode = mode })
      end
    end
  end
  storage.lb.slow_marks = storage.lb.slow_marks or {}
  storage.lb.slow_marks[player.index] = marks
end

-- Keeps every open editing outline around what is placed in it. Called on a timer.
function lab.update_outlines()
  local stage = perf.stages("outlines")
  for index in pairs(storage.lb.slow_marks or {}) do
    if not state_root().open[index] then
      lab.clear_slow_marks(index)
    end
  end
  -- (players editing the same design share one session, which is looked after once)
  local seen = {}
  for index, session in pairs(state_root().open) do
    -- The test interface edits as a stand-in with index 0, which is no real player.
    local player = index > 0 and game.get_player(index) or nil
    if player and player.valid and session.origin and not seen[session] then
      seen[session] = true
      -- (designs saved while nobody in this edit was in the editing area: their parts are drawn again now that a player is there)
      if session.stale_inside then
        -- (drawn by any player of the edit who stands in the editing area)
        local drawer
        for _, participant in ipairs(lab.participants(session.definition)) do
          local candidate = game.get_player(participant)
          if not drawer and candidate and candidate.valid and candidate.surface.name == lab.surface_name() then
            drawer = candidate
          end
        end
        if drawer then
          local stale = session.stale_inside
          session.stale_inside = nil
          for definition_id in pairs(stale) do
            lab.redraw_inside(session, drawer, definition_id)
          end
        end
      end
      local lab_surface = surface()
      -- The box around what is built only changes when something is built or removed: the entities are counted (cheap) and the box is worked out
      -- again when their number changed, and rarely in any case (finding every entity of a large design takes tens of milliseconds).
      local whole = shared.area_at(session.origin)
      local count = lab_surface.count_entities_filtered({ area = { whole.left_top, whole.right_bottom } })
      stage("count")
      local box
      -- (a repeat that changed the places of the copies, with the same number of parts, is looked at again once they are built)
      local recheck = session.outline_recheck and game.tick >= session.outline_recheck
      if recheck then
        session.outline_recheck = nil
      end
      if recheck or count ~= session.outline_count or game.tick >= (session.outline_tick or 0) + 3000 then
        session.outline_count, session.outline_tick = count, game.tick
        box = content_box(lab_surface, session.origin)
      end
      local key = box and (box.left .. ":" .. box.top .. ":" .. box.right .. ":" .. box.bottom) or session.outline_key
      if box and key ~= session.outline_key then
        for _, object in ipairs(session.edge or {}) do
          if object.valid then
            object.destroy()
          end
        end
        session.edge, session.outline_key = draw_outline(lab_surface, player, box)
      end
      stage("box")
      -- The child designs keep a box and a name of their own, redrawn when they change.
      -- The boxes of the designs inside depend on the designs and on the links of this edit: they are worked out again when those changed, and
      -- now and then (working them out expands every design inside, which took over a hundred milliseconds, twice a second).
      local removed = 0
      for _ in pairs(session.removed or {}) do
        removed = removed + 1
      end
      local stamp = tostring(library.epoch()) .. "|" .. removed
      for _, link in ipairs(session.links or {}) do
        stamp = stamp .. "|" .. tostring(link.id) .. "," .. link.position.x .. "," .. link.position.y .. "," .. tostring(link.rotation)
          .. "," .. shared.canonical.of(link.loop or {}) .. "," .. tostring(link.design_param)
      end
      local boxes, child_key
      if stamp ~= session.child_stamp or game.tick >= (session.child_stamp_tick or 0) + 3000 then
        session.child_stamp, session.child_stamp_tick = stamp, game.tick
        boxes = child_boxes(session)
        child_key = children_key(boxes)
      end
      if child_key and child_key ~= session.child_key then
        clear_children(session, index)
        session.child_draw, session.child_key = draw_children(lab_surface, player, boxes), child_key
        -- (the buttons on the boxes are the edit's: every player in it clicks the same ones)
        storage.lb.lab_buttons = storage.lb.lab_buttons or {}
        local buttons = storage.lb.lab_buttons[index]
        for _, other in ipairs(lab.participants(session.definition)) do
          storage.lb.lab_buttons[other] = buttons
        end
      end
      stage("children")
    end
  end
end

-- Where the other players of an edit are looking: a frame in the colour of each player with their name, seen by the others only (the editing
-- area has no characters to see). Called often.
function lab.update_views()
  local seen = {}
  local lab_surface = surface()
  for _, session in pairs(state_root().open or {}) do
    if not seen[session] and session.definition then
      seen[session] = true
      local indices = lab.participants(session.definition)
      local views = session.views or {}
      -- (a view whose player is gone, or that is alone)
      for index, view in pairs(views) do
        local keep = #indices >= 2
        if keep then
          keep = false
          for _, present in ipairs(indices) do
            keep = keep or present == index
          end
        end
        if not keep then
          for _, object in ipairs({ view.rect, view.label }) do
            if object and object.valid then
              object.destroy()
            end
          end
          views[index] = nil
        end
      end
      if #indices >= 2 then
        for _, index in ipairs(indices) do
          local player = index > 0 and game.get_player(index)
          if player and player.valid and player.connected and player.surface.name == lab.surface_name() then
            local others = {}
            for _, other in ipairs(indices) do
              if other ~= index then
                others[#others + 1] = other
              end
            end
            local key = table.concat(others, ",")
            local view = views[index]
            if view and view.key ~= key then
              for _, object in ipairs({ view.rect, view.label }) do
                if object and object.valid then
                  object.destroy()
                end
              end
              view = nil
            end
            local resolution = player.display_resolution
            local scale = player.display_scale or 1
            local half_width = resolution.width / (2 * 32 * player.zoom * scale)
            local half_height = resolution.height / (2 * 32 * player.zoom * scale)
            local at = player.position
            local left_top = { x = at.x - half_width, y = at.y - half_height }
            local right_bottom = { x = at.x + half_width, y = at.y + half_height }
            local label_at = { x = left_top.x + 0.4, y = left_top.y + 0.2 }
            if not (view and view.rect and view.rect.valid and view.label and view.label.valid) then
              view = { key = key,
                rect = rendering.draw_rectangle({ color = player.color, width = 3, filled = false, left_top = left_top, right_bottom = right_bottom,
                  surface = lab_surface, players = others }),
                label = rendering.draw_text({ text = player.name, color = player.color, scale = 1.4, target = label_at, surface = lab_surface,
                  players = others, vertical_alignment = "top" }) }
              views[index] = view
            else
              view.rect.left_top = left_top
              view.rect.right_bottom = right_bottom
              view.label.target = label_at
            end
          end
        end
      end
      session.views = next(views) ~= nil and views or nil
    end
  end
end

shared.live_links = live_links
shared.OUTLINE_ZOOM = OUTLINE_ZOOM
shared.FRAME_PAD = FRAME_PAD
shared.MAX_FRAME_ZOOM = MAX_FRAME_ZOOM
shared.content_box = content_box
shared.draw_outline = draw_outline
shared.clear_children = clear_children
