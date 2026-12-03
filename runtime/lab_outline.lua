local shared = require("runtime.lab_shared")
local perf = require("runtime.perf")
local hits = require("runtime.hits")
local richname = require("runtime.richname")
local expand = require("core.expand")
local library, map, lab, state_root = shared.library, shared.map, shared.lab, shared.state_root
local TEST_SET, surface = shared.TEST_SET, shared.surface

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

-- An empty design has an outline of this size, so it still shows where to build. One with parts is exactly as large as they are.
local OUTLINE_MIN = 4

-- The box that spans everything placed in the editing area, as tight as the game's own bounding box of a blueprint: the collision boxes of the
-- parts rounded out to whole tiles, no space around them. It only ever covers the editing area itself, which is the ground that can be built on.
local function content_box(lab_surface, origin)
  local whole = shared.area_at(origin)
  local area_left, area_top = whole.left_top.x, whole.left_top.y
  local area_right, area_bottom = whole.right_bottom.x, whole.right_bottom.y
  local left, top, right, bottom
  for _, entity in pairs(lab_surface.find_entities({ left_top = { x = area_left, y = area_top },
    right_bottom = { x = area_right, y = area_bottom } })) do
    -- Ambient creatures and loose items are not part of the design, so they do not stretch the box.
    if entity.valid and entity.type ~= "character" and entity.type ~= "item-entity" and entity.type ~= "fish"
        and not TEST_SET[entity.name] and entity.name:sub(1, 7) ~= "lb-hit-" and not (entity.type == "entity-ghost" and TEST_SET[entity.ghost_name])
        and entity.force.name ~= "lb-preview" then
      -- The entity's own footprint (its collision box, in map coordinates), so a belt does not get the room a three-tile machine needs.
      local ok, box = pcall(function()
        return entity.bounding_box
      end)
      box = ok and box or entity.selection_box
      local l, t = math.floor(box.left_top.x + 1e-6), math.floor(box.left_top.y + 1e-6)
      local r, b = math.ceil(box.right_bottom.x - 1e-6), math.ceil(box.right_bottom.y - 1e-6)
      left, top = math.min(left or l, l), math.min(top or t, t)
      right = math.max(right or r, r)
      bottom = math.max(bottom or b, b)
    end
  end
  if not left then
    -- Nothing placed yet: a small box where the player starts building.
    left, top = origin.x, origin.y
    right, bottom = origin.x + OUTLINE_MIN, origin.y + OUTLINE_MIN
  end
  return {
    left = math.max(area_left, left),
    top = math.max(area_top, top),
    right = math.min(area_right, right),
    bottom = math.min(area_bottom, bottom),
  }
end

-- What a design covers now: the box around its parts (left, top, right, bottom in map tiles), worked out afresh.
function lab.footprint(session)
  return session and session.origin and content_box(surface(), session.origin) or nil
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

-- The box of a design inside is the box of its parts as the game counts it (whole tiles, as the orange box is), drawn a little way inside that, so that a
-- design inside that fills the whole design does not lie on the orange line, and the copies of a repeated design stay apart. (Negative: inside.)
local OUT = -0.2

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
    -- (around the parts it has here: not those this design took away of it. One with none left has no box: it stood as an empty box with
    -- its name, over nothing)
    local ok, placed = pcall(expand.instance_elements, definitions, link.definition, { position = anchor, rotation = link.rotation or 0 })
    if ok and link.part_overrides then
      for element_id in pairs(placed) do
        local changed = link.part_overrides[element_id]
        if type(changed) == "table" and changed.removed then
          placed[element_id] = nil
        end
      end
    end
    local left, top, right, bottom = map.tile_box_for(definitions, { definition = link.definition, anchor = anchor,
      rotation = link.rotation or 0 }, ok and placed or nil)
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
      local box = { name = driver_name and (child.name .. "  ← " .. driver_name) or child.name, definition = link.definition, left = left - OUT, top = top - OUT, right = right + OUT, bottom = bottom + OUT,
        link = saved_id, pending = pending_id, members = { { link = saved_id, pending = pending_id } }, driven = driver_name ~= nil,
        -- (where each copy stands: its markers are drawn there, see draw_children)
        places = { { definition = link.definition, anchor = anchor, rotation = link.rotation or 0 } } }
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
        group.places[#group.places + 1] = box.places[1]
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
      -- (a saved design inside that was cut and pasted in this edit stands where it was pasted, turned as it was pasted: its box goes with it)
      add(lab.moved_link(session, link_id, link), link_id, nil)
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

-- (for tests) the boxes of the designs inside of a player's edit, as they would be drawn now.
function lab.child_boxes_now(player_index)
  local session = state_root().open[player_index]
  return session and session.origin and child_boxes(session) or {}
end

-- The design inside the parameters window shows is framed in the editing area, as the parts of a parameter are (see lab.highlight_param): with the
-- same design inside placed twice, the frame says which one the window is at. `ref` is { link } or { pending }; returns how many were framed.
function lab.highlight_link(player, ref)
  lab.clear_highlights(player)
  local session = state_root().open[player.index]
  if not (session and session.origin) then
    return 0
  end
  for _, box in ipairs(child_boxes(session)) do
    local found = false
    for _, member in ipairs(box.members or {}) do
      found = found or (ref.link ~= nil and member.link == ref.link) or (ref.pending ~= nil and member.pending == ref.pending)
    end
    if found then
      session.highlights = session.highlights or {}
      session.highlights[#session.highlights + 1] = rendering.draw_rectangle({
        color = { r = 1, g = 0.85, b = 0.1 }, width = 4, filled = false, surface = player.surface, forces = { shared.EDITOR_FORCE },
        left_top = { x = box.left - 0.15, y = box.top - 0.15 }, right_bottom = { x = box.right + 0.15, y = box.bottom + 0.15 },
      })
      return 1
    end
  end
  return 0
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
          for _, value in ipairs({ part[from] + OUT, part[to] - OUT }) do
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
      for _, x in ipairs(between("left", "right", box.left + OUT, box.right - OUT)) do
        line({ x = x, y = box.top + OUT }, { x = x, y = box.bottom - OUT })
      end
      for _, y in ipairs(between("top", "bottom", box.top + OUT, box.bottom - OUT)) do
        line({ x = box.left + OUT, y = y }, { x = box.right - OUT, y = y })
      end
    end
    -- In Alt mode, what each copy wants at its supplies and gives at its drains, as the map shows it for a placement.
    for _, place in ipairs(box.places or {}) do
      map.draw_child_connections(objects, player, lab_surface, place)
    end
    local title = box.label or box.name
    local shown = richname.shorten(title, 28)
    local width = math.max(3, richname.width(shown) * 0.19 + 1)
    -- (the name, pointed at or clicked, shows what the design takes in and gives out, times its copies)
    storage.lb.lab_buttons = storage.lb.lab_buttons or {}
    local names = storage.lb.lab_buttons[player.index] or {}
    storage.lb.lab_buttons[player.index] = names
    names[#names + 1] = { surface_index = lab_surface.index, left = box.left, top = box.top - 1.6, right = box.left + width, bottom = box.top - 0.4,
      action = "lb-child-name", tags = { definition = box.definition, count = #(box.members or {}), x = box.left, y = box.top } }
    shared.add_hit(lab_surface, objects, box.left, box.top - 1.6, box.left + width, box.top - 0.4)
    objects[#objects + 1] = rendering.draw_rectangle({
      -- (blue when a design parameter decides which design stands here)
      color = box.driven and { r = 0.1, g = 0.3, b = 0.7, a = 0.9 } or { r = 0.05, g = 0.05, b = 0.05, a = 0.7 }, filled = true,
      left_top = { x = box.left, y = box.top - 1.6 }, right_bottom = { x = box.left + width, y = box.top - 0.4 },
      surface = lab_surface, forces = { shared.EDITOR_FORCE },
    })
    objects[#objects + 1] = rendering.draw_text({
      -- In world units, as on the map: the text grows and shrinks with the zoom like the buildings do.
      text = shown, color = { r = 1, g = 1, b = 1 }, scale = 1.15, use_rich_text = true,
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
    shared.add_hit(lab_surface, objects, bx, box.top - 1 - size / 2, bx + size, box.top - 1 + size / 2)
    -- Beside it a pencil opens the design for editing, so it is at hand on the box and not only in the list at the left.
    local edit_x = bx + size + 0.2
    objects[#objects + 1] = rendering.draw_sprite({
      sprite = "lb-button-face-dark", target = { x = edit_x + size / 2, y = box.top - 1 },
      x_scale = 32 / 17 * size, y_scale = 32 / 17 * size, surface = lab_surface, forces = { shared.EDITOR_FORCE },
    })
    objects[#objects + 1] = rendering.draw_sprite({
      sprite = "lb-pencil-white", target = { x = edit_x + size / 2, y = box.top - 1 },
      x_scale = 0.5, y_scale = 0.5, surface = lab_surface, forces = { shared.EDITOR_FORCE },
    })
    list[#list + 1] = { surface_index = lab_surface.index, left = edit_x, top = box.top - 1 - size / 2, right = edit_x + size,
      bottom = box.top - 1 + size / 2, action = "lb-child-edit", tags = { definition = box.definition } }
    shared.add_hit(lab_surface, objects, edit_x, box.top - 1 - size / 2, edit_x + size, box.top - 1 + size / 2)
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
        shared.add_hit(lab_surface, objects, arrow.x - radius, arrow.y - radius, arrow.x + radius, arrow.y + radius)
      end
    end
  end
  return objects
end

-- An invisible entity under a button, so that the building behind it is not selected (or opened) by the mouse that is over the button (see hits.lua).
-- They are kept with the drawing of the button (`objects`: what is destroyed when it is drawn again).
local function add_hit(lab_surface, objects, left, top, right, bottom)
  for _, made in ipairs(hits.make(lab_surface, shared.EDITOR_FORCE, left, top, right, bottom)) do
    objects[#objects + 1] = made
  end
end
shared.add_hit = add_hit

-- ---------------------------------------------------------------------------------------------------------------------
-- The grid of snapping, drawn in the editing area: the cell the design is laid out in, its neighbours (dashed), where the next copies of the
-- design would stand, and what the copies do to one another (a red strip where they overlap, a blue one where there is a gap). Also a line under
-- the orange box with its size, and the buttons that set the grid up (see runtime/gui_click.lua, "lb-snap-*").
local GRID_COLOR = { r = 1, g = 0.85, b = 0.5, a = 0.7 }
local GRID_FAINT = { r = 1, g = 0.85, b = 0.5, a = 0.35 }
local BUTTON_BACK = { r = 0.05, g = 0.05, b = 0.05, a = 0.85 }

local function snap_of(session)
  local snap = session.meta and session.meta.snap
  if snap and snap.x and snap.x > 0 and snap.y and snap.y > 0 then
    return snap
  end
  return nil
end

local RAIL_TYPES = { "straight-rail", "curved-rail-a", "curved-rail-b", "half-diagonal-rail", "legacy-straight-rail", "legacy-curved-rail",
  "train-stop", "rail-signal", "rail-chain-signal", "elevated-straight-rail", "elevated-curved-rail-a", "elevated-curved-rail-b", "elevated-half-diagonal-rail", "rail-ramp", "rail-support" }

-- The copies around are real ghosts of the design, built from a blueprint of its parts (recipes, directions, wires and all), on a force of their own
-- (lb-preview, a friend of the editor's force so that it sees them): saving and the blueprints made there leave them out,
-- the box and the wiring look past them, and building over them is allowed (a ghost of another force is no obstacle). At most this many parts in all.
-- The words on the buttons of the snapping grid, in English: how wide each button is drawn (the text itself is the locale's, lb.<key>).
local SNAP_WORDS = { ["snap-on"] = "Snap to grid", ["snap-fit"] = "Fit", ["snap-click-corner"] = "click the corner…", ["snap-set-corner"] = "Set corner",
  ["snap-make-relative"] = "Make relative", ["snap-make-absolute"] = "Make absolute", ["snap-off"] = "Snap off" }

local GHOST_LIMIT = 2400
local PREVIEW_FORCE = "lb-preview"
shared.PREVIEW_FORCE = PREVIEW_FORCE

local function preview_force()
  local force = game.forces[PREVIEW_FORCE]
  if not force then
    force = game.create_force(PREVIEW_FORCE)
    -- (every recipe known, so the ghosts of machines keep theirs; not what must stay unresearched, see shared.research_safely)
    pcall(shared.research_safely, force)
  end
  -- A friend of the editor's force: a player sees only the ghosts of their own force and its friends. (A friend's ghosts are also taken into a
  -- blueprint made there: world.capture and the blueprints a player makes in the editing area leave them out again, see world.strip_preview.)
  local editor = shared.editor_force()
  pcall(function()
    force.set_friend(editor, true)
    editor.set_friend(force, true)
    force.set_cease_fire(editor, true)
    editor.set_cease_fire(force, true)
  end)
  return force
end

local function is_preview(entity)
  return entity.force.name == PREVIEW_FORCE
end
shared.is_preview = is_preview

-- How many parts the design has (what the ghost copies would show).
local function snap_parts(lab_surface, origin)
  local whole = shared.area_at(origin)
  local count = 0
  for _, entity in pairs(lab_surface.find_entities({ whole.left_top, whole.right_bottom })) do
    local name = entity.type == "entity-ghost" and entity.ghost_name or entity.name
    local kind = entity.type == "entity-ghost" and entity.ghost_type or entity.type
    if entity.valid and kind ~= "character" and kind ~= "item-entity" and kind ~= "fish" and not TEST_SET[name] and name:sub(1, 7) ~= "lb-hit-"
        and not is_preview(entity) then
      count = count + 1
    end
  end
  return count
end

-- Builds the copies of the parts in the box at the given steps (cells away) as ghosts of the preview force; they are added to `objects`.
local function ghost_copies(lab_surface, box, steps, w, h, objects, conflicts)
  local inventory = storage.lb.preview_inventory
  if not (inventory and inventory.valid) then
    inventory = game.create_inventory(1)
    storage.lb.preview_inventory = inventory
  end
  local stack = inventory[1]
  if not (stack.valid_for_read and stack.name == "blueprint") then
    stack.set_stack({ name = "blueprint", count = 1 })
  end
  stack.clear_blueprint()
  local mapping = stack.create_blueprint({ surface = lab_surface, force = shared.EDITOR_FORCE, area = { { box.left, box.top }, { box.right, box.bottom } },
    include_entities = true, include_modules = false, include_station_names = true, include_trains = false, include_fuel = false })
  if not stack.is_blueprint_setup() then
    return
  end
  -- (where the game puts a blueprint is worked out from its parts' boxes: the first copy shows how far that is from where it should be)
  local source_x, source_y = math.huge, math.huge
  for _, entity in pairs(mapping) do
    if entity.valid then
      source_x, source_y = math.min(source_x, entity.position.x), math.min(source_y, entity.position.y)
    end
  end
  local force = preview_force()
  local centre = { x = (box.left + box.right) / 2, y = (box.top + box.bottom) / 2 }
  local shift
  -- A copy is built whole (forced: the game puts every ghost down, even where something stands, and would have that taken away), then the ghosts
  -- that stand on something (a supply, an infinity pipe, a power source of the editing area) are taken away and what they stood on is left as it was.
  -- (Built normally, one part in the way kept the whole copy from being built.)
  local function build(dx, dy)
    local at = { x = centre.x + dx - (shift and shift.x or 0), y = centre.y + dy - (shift and shift.y or 0) }
    local ok, built = pcall(stack.build_blueprint, { surface = lab_surface, force = force, position = at, build_mode = defines.build_mode.forced,
      raise_built = false })
    return ok and built or {}
  end
  -- (a ghost on the very same part, the same building turned the same way at the same place, is a copy that overlaps its neighbour where both
  -- have that part: no conflict, it is only not drawn twice; on anything else it is a conflict, and the place is kept to be marked red)
  local function same_part(ghost, found)
    local name = found.type == "entity-ghost" and found.ghost_name or found.name
    return name == ghost.ghost_name and found.direction == ghost.direction and math.abs(found.position.x - ghost.position.x) < 0.01
      and math.abs(found.position.y - ghost.position.y) < 0.01
  end
  local function drop_blocked(built)
    for _, ghost in pairs(built) do
      if ghost.valid then
        local box = ghost.bounding_box
        local area = { { box.left_top.x + 0.05, box.left_top.y + 0.05 }, { box.right_bottom.x - 0.05, box.right_bottom.y - 0.05 } }
        local blocked, clash = false, false
        for _, found in pairs(lab_surface.find_entities_filtered({ area = area })) do
          if found.valid and found.force.name ~= PREVIEW_FORCE and found.name:sub(1, 7) ~= "lb-hit-" and found.type ~= "character" then
            blocked = true
            local name = found.type == "entity-ghost" and found.ghost_name or found.name
            if not TEST_SET[name] and not same_part(ghost, found) then
              clash = true
            end
            if found.to_be_deconstructed() then
              pcall(function() found.cancel_deconstruction(force) end)
            end
          end
        end
        if blocked then
          if clash and conflicts then
            conflicts[#conflicts + 1] = { left = box.left_top.x, top = box.left_top.y, right = box.right_bottom.x, bottom = box.right_bottom.y }
          end
          ghost.destroy()
        end
      end
    end
  end
  for _, step in ipairs(steps) do
    local dx, dy = step[1] * w, step[2] * h
    local built = build(dx, dy)
    if not shift then
      local ghost_x, ghost_y = math.huge, math.huge
      for _, ghost in pairs(built) do
        ghost_x, ghost_y = math.min(ghost_x, ghost.position.x), math.min(ghost_y, ghost.position.y)
      end
      shift = { x = 0, y = 0 }
      if ghost_x < math.huge then
        shift = { x = ghost_x - (source_x + dx), y = ghost_y - (source_y + dy) }
        if math.abs(shift.x) > 0.01 or math.abs(shift.y) > 0.01 then
          lab.destroy_all(built)
          built = build(dx, dy)
        end
      end
    end
    drop_blocked(built)
    for _, ghost in pairs(built) do
      if ghost.valid then
        if ghost.type == "entity-ghost" and TEST_SET[ghost.ghost_name] then
          ghost.destroy()
        else
          pcall(function()
            ghost.destructible = false
            ghost.minable = false
          end)
          -- (a ghost pole is joined by the game to the ghost poles near it, but not to the design's own, so the wires among the copies go round it and
          -- show what real copies would not do: the copper wires of the copies are taken away)
          if ghost.type == "entity-ghost" and ghost.ghost_type == "electric-pole" then
            pcall(function()
              ghost.get_wire_connector(defines.wire_connector_id.pole_copper, false).disconnect_all()
            end)
          end
          objects[#objects + 1] = ghost
        end
      end
    end
  end
  stack.clear_blueprint()
end

-- Puts the corner of the cells at the corner of the box (Fit, Set corner): in absolute snapping the design's origin lies `rx`, `ry` into a cell, and
-- the cell lines are at origin - rx + k * w (see draw_snap), so a line runs along the box's left and top side when rx = origin - box.left (mod w).
-- (Kept in relative snapping too, ready for when absolute snapping is chosen.)
function lab.align_snap(open, snap, box)
  if open and open.origin and box and snap.x and snap.y then
    snap.rx = (open.origin.x - box.left) % snap.x
    snap.ry = (open.origin.y - box.top) % snap.y
  end
end

-- The design grew past its cell, which it fitted before: the cell grows with it (and starts at its corner again), since a cell smaller than the design
-- is seldom wanted. One made smaller on purpose stays as it is. The fields of the editing panel show the new size.
local function grow_cell(session, snap, before, box)
  local width, height = box.right - box.left, box.bottom - box.top
  local grown = false
  if width > snap.x and before.right - before.left <= snap.x then
    snap.x, grown = width, true
  end
  if height > snap.y and before.bottom - before.top <= snap.y then
    snap.y, grown = height, true
  end
  if not grown then
    return
  end
  lab.align_snap(session, snap, box)
  local function find(element, name)
    if element.name == name then
      return element
    end
    for _, child in pairs(element.children) do
      local found = find(child, name)
      if found then
        return found
      end
    end
  end
  for _, index in ipairs(lab.participants(session.definition)) do
    local player = game.get_player(index)
    local banner = player and player.valid and player.gui.screen["lb-banner"]
    if banner then
      for name, key in pairs({ ["lb-meta-snap-x"] = "x", ["lb-meta-snap-y"] = "y", ["lb-meta-rel-x"] = "rx", ["lb-meta-rel-y"] = "ry" }) do
        local field = find(banner, name)
        if field then
          field.text = tostring(snap[key] or 0)
        end
      end
    end
  end
end

local function snap_key(box, snap, rails, count)
  if not box then
    return ""
  end
  local text = box.left .. ":" .. box.top .. ":" .. box.right .. ":" .. box.bottom .. (rails and "r" or "") .. "#" .. tostring(count)
  if snap then
    text = text .. "|" .. snap.x .. ":" .. snap.y .. ":" .. tostring(snap.absolute) .. ":" .. tostring(snap.rx) .. ":" .. tostring(snap.ry)
  end
  return text
end

local function draw_snap(lab_surface, box, snap, origin, rails, armed, parts)
  local objects, buttons = {}, {}
  local forces = { shared.EDITOR_FORCE }
  local function line(from, to, color, dashed)
    objects[#objects + 1] = rendering.draw_line({ color = color, width = 1, from = from, to = to, surface = lab_surface, forces = forces,
      dash_length = dashed and 0.3 or nil, gap_length = dashed and 0.25 or nil })
  end
  local function rectangle(left, top, right, bottom, color, filled, width)
    objects[#objects + 1] = rendering.draw_rectangle({ color = color, width = width or 1, filled = filled or false,
      left_top = { x = left, y = top }, right_bottom = { x = right, y = bottom }, surface = lab_surface, forces = forces })
  end
  local function text(x, y, caption, alignment, scale)
    objects[#objects + 1] = rendering.draw_text({ text = caption, color = { r = 1, g = 1, b = 1 }, scale = scale or 0.9,
      target = { x = x, y = y }, alignment = alignment or "left", vertical_alignment = "middle", surface = lab_surface, forces = forces })
  end
  -- A button with a caption, its left edge at x and its middle at y. Returns where it ends.
  -- (the caption is a key of the locale's snap texts: drawn in the player's language, sized by the English one, which SNAP_WORDS keeps)
  local function button(x, y, caption, action, tags)
    local english = SNAP_WORDS[caption] or caption
    local width = math.max(0.9, #english * 0.2 + 0.5)
    caption = SNAP_WORDS[caption] and { "lb." .. caption } or caption
    rectangle(x, y - 0.4, x + width, y + 0.4, BUTTON_BACK, true)
    rectangle(x, y - 0.4, x + width, y + 0.4, GRID_COLOR, false)
    text(x + width / 2, y, caption, "center")
    buttons[#buttons + 1] = { surface_index = lab_surface.index, left = x, top = y - 0.4, right = x + width, bottom = y + 0.4, action = action, tags = tags }
    shared.add_hit(lab_surface, objects, x, y - 0.4, x + width, y + 0.4)
    return x + width
  end
  local width, height = box.right - box.left, box.bottom - box.top
  local label_y = box.bottom + 0.9
  if not snap then
    text(box.left, label_y, width .. "×" .. height)
    button(box.left + #(width .. "×" .. height) * 0.19 + 0.6, label_y, "snap-on", "lb-snap-on", {})
    return objects, buttons
  end
  local w, h = snap.x, snap.y
  -- The grid is anchored at the design's own origin (the corner of the editing area, which is where the game takes the blueprint's own zero):
  -- in relative snapping the copies lie a cell apart from there; in absolute snapping the origin lies `rx`, `ry` into a cell of the world's grid, so
  -- the lines are at -rx + k * w from it. (Measured with the game: see tools/params_test.py run_snap_oracle.)
  local rx, ry = (snap.absolute and (snap.rx or 0) or 0) % w, (snap.absolute and (snap.ry or 0) or 0) % h
  local ax, ay = origin.x - rx, origin.y - ry
  -- In relative snapping only the size of the cell counts (the copies are a cell apart from wherever the first one went): the cells are drawn from
  -- the box's corner, so they are where the copies are.
  if not snap.absolute then
    ax, ay = box.left, box.top
  end
  -- The cells the parts reach, solid; one ring around them, dashed (only its outer edge when the cells are small: a fine grid is only noise).
  local kmin, kmax = math.floor((box.left - ax) / w), math.ceil((box.right - ax) / w) - 1
  local lmin, lmax = math.floor((box.top - ay) / h), math.ceil((box.bottom - ay) / h) - 1
  kmax, lmax = math.min(kmax, kmin + 39), math.min(lmax, lmin + 39)
  local left, top = ax + kmin * w, ay + lmin * h
  local right, bottom = ax + (kmax + 1) * w, ay + (lmax + 1) * h
  local fine = w < 3 or h < 3
  for k = kmin - 1, kmax + 2 do
    local edge = k == kmin - 1 or k == kmax + 2
    if edge or not fine then
      line({ x = ax + k * w, y = top - h }, { x = ax + k * w, y = bottom + h }, edge and GRID_FAINT or GRID_COLOR, edge)
    end
  end
  for l = lmin - 1, lmax + 2 do
    local edge = l == lmin - 1 or l == lmax + 2
    if edge or not fine then
      line({ x = left - w, y = ay + l * h }, { x = right + w, y = ay + l * h }, edge and GRID_FAINT or GRID_COLOR, edge)
    end
  end
  -- Where the next copies stand. When they do not overlap, the copies all round are drawn as ghosts, so it
  -- can be seen how the copies fit together; when they overlap, the footprints of the next ones (east, south, south-east) and the overlap in red.
  -- (copies that overlap are drawn too: where both have the same part there is no conflict, and only what would collide is marked red)
  local drawn_ghosts = false
  local conflicts = {}
  if parts and parts > 0 then
    local steps = { { -1, -1 }, { 0, -1 }, { 1, -1 }, { -1, 0 }, { 1, 0 }, { -1, 1 }, { 0, 1 }, { 1, 1 } }
    -- (a large design gets its copies east, south and south-east only, or none: the ghosts are many)
    if parts * 8 > GHOST_LIMIT then
      steps = { { 1, 0 }, { 0, 1 }, { 1, 1 } }
    end
    if parts * #steps <= GHOST_LIMIT then
      drawn_ghosts = true
      for _, step in ipairs(steps) do
        rectangle(box.left + step[1] * w, box.top + step[2] * h, box.right + step[1] * w, box.bottom + step[2] * h, GRID_FAINT, false, 1)
      end
      ghost_copies(lab_surface, box, steps, w, h, objects, conflicts)
    end
  end
  if not drawn_ghosts then
    for _, step in ipairs({ { 1, 0 }, { 0, 1 }, { 1, 1 } }) do
      rectangle(box.left + step[1] * w, box.top + step[2] * h, box.right + step[1] * w, box.bottom + step[2] * h, GRID_FAINT, false, 1)
    end
  end
  -- Where copies would collide: those places red. (With no ghosts drawn, a large design, the strip the copies share is, as it may.)
  for _, place in ipairs(conflicts) do
    rectangle(place.left, place.top, place.right, place.bottom, { r = 0.5, g = 0.08, b = 0.06, a = 0.5 }, true)
    rectangle(place.left, place.top, place.right, place.bottom, { r = 1, g = 0.25, b = 0.2, a = 1 }, false, 2)
  end
  if w < width and not drawn_ghosts then
    rectangle(box.left + w, box.top, box.right, box.bottom, { r = 0.25, g = 0.05, b = 0.04, a = 0.25 }, true)
  elseif w > width then
    rectangle(box.right, box.top, box.left + w, box.bottom, { r = 0.06, g = 0.12, b = 0.2, a = 0.2 }, true)
  end
  if h < height and not drawn_ghosts then
    rectangle(box.left, box.top + h, box.right, box.bottom, { r = 0.25, g = 0.05, b = 0.04, a = 0.25 }, true)
  elseif h > height then
    rectangle(box.left, box.bottom, box.right, box.top + h, { r = 0.06, g = 0.12, b = 0.2, a = 0.2 }, true)
  end
  -- The cell (its size, where its corner is) is set with a row of buttons above the box's top left corner: they stay where they are whatever the
  -- size of the cell, so one of them can be clicked again and again. (Above the headings of designs inside that start at the top of the box.)
  local row_y = box.top - 2.1
  local x = box.left
  x = button(x, row_y, "W-", "lb-snap-size", { axis = "x", delta = -1 }) + 0.15
  x = button(x, row_y, "W+", "lb-snap-size", { axis = "x", delta = 1 }) + 0.45
  x = button(x, row_y, "H-", "lb-snap-size", { axis = "y", delta = -1 }) + 0.15
  x = button(x, row_y, "H+", "lb-snap-size", { axis = "y", delta = 1 }) + 0.45
  x = button(x, row_y, "snap-fit", "lb-snap-fit", {}) + 0.15
  button(x, row_y, armed and "snap-click-corner" or "snap-set-corner", "lb-snap-corner", {})
  -- Above them, the way of snapping and switching it off.
  local mode_y = row_y - 1.0
  x = button(box.left, mode_y, snap.absolute and "snap-make-relative" or "snap-make-absolute", "lb-snap-mode", {}) + 0.45
  button(x, mode_y, "snap-off", "lb-snap-off", {})
  -- The line under the box: its size and the grid's.
  local caption = { "lb.snap-caption-relative", width, height, w, h }
  if snap.absolute then
    -- Absolute snapping: where the map's grid has its cell, marked at its corner (the cell the design's top left corner lies in), and the
    -- blueprint's position on that grid, as the game's blueprint window shows it (0, 0 when the cell starts at the design's corner: see Fit).
    local corner_x, corner_y = left, top
    local marker = { r = 0.3, g = 0.9, b = 1, a = 1 }
    objects[#objects + 1] = rendering.draw_line({ color = marker, width = 4, from = { x = corner_x, y = corner_y }, to = { x = corner_x + math.min(1.5, w), y = corner_y },
      surface = lab_surface, forces = forces })
    objects[#objects + 1] = rendering.draw_line({ color = marker, width = 4, from = { x = corner_x, y = corner_y }, to = { x = corner_x, y = corner_y + math.min(1.5, h) },
      surface = lab_surface, forces = forces })
    objects[#objects + 1] = rendering.draw_circle({ color = marker, radius = 0.18, filled = true, target = { x = corner_x, y = corner_y },
      surface = lab_surface, forces = forces })
    caption = { "lb.snap-caption-absolute", width, height, w, h, (box.left - corner_x) % w, (box.top - corner_y) % h }
  end
  -- Rails, signals and train stops sit on a grid of two tiles: odd sizes or offsets shift the copies by one.
  if rails and (w % 2 == 1 or h % 2 == 1 or rx % 2 == 1 or ry % 2 == 1) then
    caption = { "", caption, { "lb.snap-rails-warning" } }
  end
  text(box.left, label_y, caption)
  return objects, buttons
end

local function clear_snap(session)
  for _, object in ipairs(session.snap_draw or {}) do
    -- (a ghost copy that a building was put on has become the design's part, of the editor's force: it stays)
    if object.valid and not (object.object_name == "LuaEntity" and object.name:sub(1, 7) ~= "lb-hit-" and object.force.name ~= PREVIEW_FORCE) then
      object.destroy()
    end
  end
  session.snap_draw, session.snap_key = nil, nil
end
shared.clear_snap = clear_snap

-- Poles of the designs inside are joined to the poles near them, as the game joins a pole that is built: a design inside has its poles where it has them,
-- and the copies of a repeated one, or the poles of the design itself, are reached from them. (Without this the connections made before a pole of a
-- design inside was moved would be gone, and none made again.) Only poles of designs inside are looked at: the design's own are as its maker left them.
-- A pole is joined to the nearest pole it can reach that it is not joined to already, one wire for each pair of networks.
local POLE_TYPES = { "electric-pole" }

local function connect_child_poles(session, lab_surface)
  local area = shared.area_at(session.origin)
  local box = { area.left_top, area.right_bottom }
  local poles = {}
  for _, pole in pairs(lab_surface.find_entities_filtered({ area = box, type = POLE_TYPES })) do
    poles[#poles + 1] = pole
  end
  for _, ghost in pairs(lab_surface.find_entities_filtered({ area = box, type = "entity-ghost", ghost_type = "electric-pole" })) do
    -- (not the ghost copies the grid shows)
    if not shared.is_preview(ghost) then
      poles[#poles + 1] = ghost
    end
  end
  if #poles == 0 then
    return
  end
  local connector_of, reach_of = shared.pole_connector, shared.pole_reach
  -- The networks the poles are in now (by the wires between them), to join no two that are one already.
  local component, next_component = {}, 0
  local function key_of(pole)
    return pole.unit_number or (pole.position.x .. ":" .. pole.position.y)
  end
  local function flood(pole)
    local stack = { pole }
    next_component = next_component + 1
    while #stack > 0 do
      local current = table.remove(stack)
      local key = key_of(current)
      if not component[key] then
        component[key] = next_component
        local connector = connector_of(current)
        for _, connection in ipairs(connector and connector.connections or {}) do
          local owner = connection.target and connection.target.owner
          if owner and owner.valid then
            stack[#stack + 1] = owner
          end
        end
      end
    end
  end
  for _, pole in ipairs(poles) do
    flood(pole)
  end
  local open = session
  -- (networks joined by a wire made here are one from then on: each points on to the one it joined, see root)
  local parent = {}
  local function root(id)
    while parent[id] do
      id = parent[id]
    end
    return id
  end
  -- (the poles by cells as wide as the longest wire: a pole looks only at the poles of its cell and the cells around it, not at every pole, which
  -- in a large design of many copies was a held tick)
  local reaches, order, cell = {}, {}, 8
  for index, pole in ipairs(poles) do
    reaches[pole], order[pole] = reach_of(pole), index
    cell = math.max(cell, math.ceil(reaches[pole]))
  end
  local cells = {}
  for _, pole in ipairs(poles) do
    local key = math.floor(pole.position.x / cell) .. ":" .. math.floor(pole.position.y / cell)
    cells[key] = cells[key] or {}
    table.insert(cells[key], pole)
  end
  for _, pole in ipairs(poles) do
    if lab.is_child_part(open, pole) then
      local own = connector_of(pole)
      local reach = reaches[pole]
      local mine = root(component[key_of(pole)])
      local best, best_distance
      local cx, cy = math.floor(pole.position.x / cell), math.floor(pole.position.y / cell)
      for dx = -1, 1 do
        for dy = -1, 1 do
          for _, other in ipairs(cells[(cx + dx) .. ":" .. (cy + dy)] or {}) do
            if other ~= pole and root(component[key_of(other)]) ~= mine then
              local ox, oy = other.position.x - pole.position.x, other.position.y - pole.position.y
              local distance = math.sqrt(ox * ox + oy * oy)
              -- (ties go to the pole first in the list of poles, as before: the order the cells are looked at must not decide)
              if distance <= math.min(reach, reaches[other]) and (not best_distance or distance < best_distance
                  or (distance == best_distance and order[other] < order[best])) then
                best, best_distance = other, distance
              end
            end
          end
        end
      end
      local target = best and connector_of(best)
      if own and target then
        local ok = pcall(function()
          own.connect_to(target, false, defines.wire_origin.script)
        end)
        if ok then
          -- (the two networks are one now)
          local from, to = root(component[key_of(best)]), mine
          if from ~= to then
            parent[from] = to
          end
        end
      end
    end
  end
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

-- Something was built in the editing area: the box (and the grid's ghost copies) is looked at again at the next round. Their number alone does not
-- tell: a building put on a ghost takes the ghost's place.
function lab.note_built(player)
  local session = player and state_root().open[player.index]
  if session then
    session.outline_recheck = game.tick
  end
end

-- Something in the editing area was moved by a mod (see control.lua, moved): every open edit's box is looked at again at the next round (a move
-- changes no count, which is what the round watches).
function lab.note_moved()
  for _, session in pairs(state_root().open) do
    session.outline_recheck = game.tick
  end
end

-- Keeps every open editing outline around what is placed in it. Called on a timer.
function lab.update_outlines()
  local stage = perf.stages("outlines")
  -- (ghost copies of the snapping grid drawn before their force was the editor's friend are made seen, once)
  if not storage.lb.preview_friend and game.forces[PREVIEW_FORCE] then
    storage.lb.preview_friend = true
    preview_force()
  end
  -- (players editing the same design share one session, which is looked after once)
  local seen = {}
  -- (designs inside were drawn again since the last time: see lab.draw_child_plan)
  local poles_dirty = storage.lb.child_poles_dirty
  storage.lb.child_poles_dirty = nil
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
      if box then
        local snap_now = snap_of(session)
        if snap_now and session.box then
          grow_cell(session, snap_now, session.box, box)
        end
        session.box = box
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
      -- The grid of snapping and the line under the box follow the box and the snap settings.
      if session.box then
        local snap = snap_of(session)
        local whole_area = shared.area_at(session.origin)
        local rails = snap ~= nil and lab_surface.count_entities_filtered({ area = { whole_area.left_top, whole_area.right_bottom }, type = RAIL_TYPES }) > 0
        local armed = storage.lb.snap_corner and storage.lb.snap_corner[index] or false
        -- (the ghost copies show the parts: drawn again when their number changed)
        local wanted = snap_key(session.box, snap, rails, snap and session.outline_count) .. (armed and "a" or "")
        if wanted ~= session.snap_key then
          clear_snap(session)
          local parts = snap and snap_parts(lab_surface, session.origin) or nil
          local objects, buttons = draw_snap(lab_surface, session.box, snap, session.origin, rails, armed, parts)
          session.snap_draw, session.snap_key = objects, wanted
          storage.lb.snap_buttons = storage.lb.snap_buttons or {}
          for _, other in ipairs(lab.participants(session.definition)) do
            storage.lb.snap_buttons[other] = buttons
          end
        end
      end
      -- The child designs keep a box and a name of their own, redrawn when they change.
      -- The boxes of the designs inside depend on the designs and on the links of this edit: they are worked out again when those changed, and
      -- now and then (working them out expands every design inside, which took over a hundred milliseconds, twice a second).
      local removed = 0
      for _ in pairs(session.removed or {}) do
        removed = removed + 1
      end
      local stamp = tostring(library.epoch()) .. "|" .. removed
      local moves = {}
      for link_id, moved in pairs(session.link_moves or {}) do
        moves[#moves + 1] = tostring(link_id) .. "," .. moved.x .. "," .. moved.y .. "," .. tostring(moved.rotation)
      end
      table.sort(moves)
      stamp = stamp .. "|m" .. table.concat(moves, ";")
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
        -- (the parameters window lists the designs inside: one added, taken away, repeated or pasted again is listed at once)
        local members = {}
        for _, box in ipairs(boxes) do
          for _, member in ipairs(box.members or {}) do
            members[#members + 1] = tostring(member.link) .. "/" .. tostring(member.pending)
          end
        end
        table.sort(members)
        local listed = table.concat(members, ",")
        if session.children_listed ~= nil and session.children_listed ~= listed and lab.children_listener then
          lab.children_listener(player)
        end
        session.children_listed = listed
        clear_children(session, index)
        session.child_draw, session.child_key = draw_children(lab_surface, player, boxes), child_key
        pcall(connect_child_poles, session, lab_surface)
        -- (the buttons on the boxes are the edit's: every player in it clicks the same ones)
        storage.lb.lab_buttons = storage.lb.lab_buttons or {}
        local buttons = storage.lb.lab_buttons[index]
        for _, other in ipairs(lab.participants(session.definition)) do
          storage.lb.lab_buttons[other] = buttons
        end
      elseif poles_dirty then
        -- (designs inside drawn again where they were, after one of them was changed: their poles are joined again)
        pcall(connect_child_poles, session, lab_surface)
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
