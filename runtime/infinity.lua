-- The contents of an infinity chest, chosen next to its window in the editing area like the filters of a filter
-- inserter. Factorio shows the chest's own filter settings only in the map editor, so a design's test chest would
-- otherwise be a plain chest. A chosen item is always provided as one full stack; the switch turns the chest from
-- a source into a sink that takes in any amount of that item.
local lab = require("runtime.lab")
local supply = require("runtime.supply")

local infinity = {}

local SLOTS = 5
-- One panel per kind of window the chest may open (the game picks the one that matches), so one of them shows.
local ROOTS = { { name = "lb-infinity-a", gui = "infinity_container_gui" }, { name = "lb-infinity-b", gui = "container_gui" } }

function infinity.close(player)
  for _, root in ipairs(ROOTS) do
    local frame = player.gui.relative[root.name]
    if frame then
      frame.destroy()
    end
  end
end

-- Offers the filters next to the window of an infinity chest the player opened while editing.
function infinity.open(player, entity)
  infinity.close(player)
  if not (entity and entity.valid and entity.name == "infinity-chest" and lab.open_for(player)) then
    return
  end
  local filters = {}
  local sink = false
  for _, filter in pairs(entity.infinity_container_filters or {}) do
    filters[filter.index] = filter.name
    sink = filter.mode == "at-most"
  end
  for _, root in ipairs(ROOTS) do
    local gui_type = defines.relative_gui_type[root.gui]
    if gui_type then
      local frame = player.gui.relative.add({
        type = "frame", name = root.name, direction = "vertical", caption = { "lb.infinity-title" },
        anchor = { gui = gui_type, position = defines.relative_gui_position.right, names = { "infinity-chest" } },
      })
      -- The settings sit in a lighter frame set into the window, as in the game's own windows.
      local inner = frame.add({ type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical" })
      local deep = inner.add({ type = "frame", style = "slot_button_deep_frame" })
      local slots = deep.add({ type = "table", name = "lb-inf-slots", column_count = SLOTS })
      slots.style.horizontal_spacing = 0
      slots.style.vertical_spacing = 0
      for slot = 1, SLOTS do
        slots.add({ type = "choose-elem-button", name = "lb-inf-item-" .. slot, elem_type = "item",
          item = filters[slot], style = "slot_button" })
      end
      local mode = inner.add({ type = "switch", name = "lb-inf-mode", switch_state = sink and "right" or "left",
        left_label_caption = { "lb.infinity-provides" }, right_label_caption = { "lb.infinity-takes" },
        tooltip = { "lb.infinity-mode-tip" } })
      mode.style.top_margin = 8
    end
  end
end

local function find(element, name)
  for _, child in pairs(element.children) do
    if child.name == name then
      return child
    end
    local deeper = find(child, name)
    if deeper then
      return deeper
    end
  end
end

-- The panel an element of it belongs to.
local function panel_of(element)
  local frame = element
  while frame and frame.valid and not (frame.name or ""):match("^lb%-infinity%-") do
    frame = frame.parent
  end
  return frame
end

-- A slot or the switch changed: the chest's filters are made again from the slots.
function infinity.changed(player, element)
  if element.name:sub(1, 7) ~= "lb-inf-" then
    return false
  end
  local entity = player.opened
  local frame = panel_of(element)
  if not frame or type(entity) ~= "userdata" or entity.object_name ~= "LuaEntity" or not entity.valid
      or entity.name ~= "infinity-chest" then
    return true
  end
  local sink = find(frame, "lb-inf-mode").switch_state == "right"
  local filters = {}
  for slot = 1, SLOTS do
    local value = find(frame, "lb-inf-item-" .. slot).elem_value
    if value then
      local name = type(value) == "table" and value.name or value
      filters[#filters + 1] = {
        name = name, index = slot,
        -- A source holds one full stack; a sink holds none, so whatever is put in is taken out again.
        count = sink and 0 or prototypes.item[name].stack_size, mode = sink and "at-most" or "exactly",
      }
    end
  end
  entity.infinity_container_filters = filters
  return true
end

-- A requester (or buffer) chest of the editing area: beside its window, whether it is kept filled with what it asks for (as the figures take it to
-- be, since nobody's robots bring anything there), and which of its items the design brings itself (set by wiring up).
local REQUESTER_ROOTS = { { name = "lb-requester-a", gui = "container_gui" }, { name = "lb-requester-b", gui = "logistic_gui" } }

function infinity.close_requester(player)
  for _, root in ipairs(REQUESTER_ROOTS) do
    local frame = player.gui.relative[root.name]
    if frame then
      frame.destroy()
    end
  end
end

function infinity.open_requester(player, entity)
  infinity.close_requester(player)
  if not (entity and entity.valid and lab.open_for(player) and entity.surface.name == "linked-blueprints-lab" and supply.is_requester(entity)) then
    return
  end
  local fill, skip = supply.requester_fill(entity)
  for _, root in ipairs(REQUESTER_ROOTS) do
    local gui_type = defines.relative_gui_type[root.gui]
    if gui_type then
      local frame = player.gui.relative.add({
        type = "frame", name = root.name, direction = "vertical", caption = { "lb.requester-title" },
        anchor = { gui = gui_type, position = defines.relative_gui_position.right, names = { entity.name } },
      })
      local inner = frame.add({ type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical" })
      inner.add({ type = "checkbox", name = "lb-req-fill", state = fill, caption = { "lb.requester-fill" }, tooltip = { "lb.requester-fill-tip" } })
      local names = {}
      for name in pairs(skip) do
        names[#names + 1] = name
      end
      table.sort(names)
      if #names > 0 then
        local icons = {}
        for _, name in ipairs(names) do
          icons[#icons + 1] = "[item=" .. name .. "]"
        end
        local label = inner.add({ type = "label", caption = { "lb.requester-brought", table.concat(icons, " ") }, tooltip = { "lb.requester-brought-tip" } })
        label.style.top_margin = 6
        label.style.single_line = false
        label.style.maximal_width = 240
      end
    end
  end
end

-- The switch: kept filled or not.
function infinity.requester_checked(player, element)
  if element.name ~= "lb-req-fill" then
    return false
  end
  local entity = player.opened
  if type(entity) == "userdata" and entity.object_name == "LuaEntity" and entity.valid then
    local _, skip = supply.requester_fill(entity)
    supply.set_requester_fill(entity, element.state, skip)
  end
  return true
end

return infinity
