-- The supply: a test part that puts items on the belt in front of it, one item (or a few, taking turns) for each lane.
-- It is a constant combinator in the game's eyes, so it is set with the game's own window and is copied and kept
-- in blueprints like one: the first group of slots holds what goes on the left lane, the second group what goes on
-- the right lane (seen looking along the belt), and the number in a slot is the share that item gets. It is for trying a design out
-- and belongs to the editing area, not to the design (see lab.is_test_part).
local supply = {}

local NAME = "lb-supply"
supply.NAME = NAME

local VECTOR = {
  [defines.direction.north] = { x = 0, y = -1 }, [defines.direction.east] = { x = 1, y = 0 },
  [defines.direction.south] = { x = 0, y = 1 }, [defines.direction.west] = { x = -1, y = 0 },
}
local BELTS = { "transport-belt" }
local SLOTS = 10 -- items a lane can have
local REREAD = 30 -- ticks between looking at a supply's settings again

local function registry()
  storage.lb.supplies = storage.lb.supplies or {}
  return storage.lb.supplies
end

-- Remembers a supply so it is served every few ticks.
function supply.register(entity)
  if entity and entity.valid and entity.name == NAME then
    registry()[entity.unit_number] = { entity = entity, left = {}, right = {}, read_at = -REREAD }
  end
end

-- The two groups of slots of the combinator: the first is the left lane, the second the right lane.
local function behaviour_sections(entity, create)
  local behaviour = entity.get_control_behavior()
  if not behaviour then
    return nil
  end
  local sections = {}
  for index = 1, 2 do
    local section = behaviour.get_section(index)
    if not section and create then
      section = behaviour.add_section()
    end
    sections[index] = section
  end
  return sections
end

-- What the supply is set to: { left = { {name, share}... }, right = { ... } }.
function supply.read(entity)
  local settings = { left = {}, right = {} }
  local ok, sections = pcall(behaviour_sections, entity, false)
  if not (ok and sections) then
    return settings
  end
  for index, side in ipairs({ "left", "right" }) do
    local section = sections[index]
    for slot = 1, SLOTS do
      local ok_slot, filter = pcall(function()
        return section and section.get_slot(slot)
      end)
      local value = ok_slot and filter and filter.value
      if value and (value.type == nil or value.type == "item") and value.name then
        local list = settings[side]
        list[#list + 1] = { name = value.name, share = math.max(1, filter.min or 1), quality = value.quality }
      end
    end
  end
  return settings
end

-- Sets what a supply puts on each lane: lists of { name, share }.
function supply.configure(entity, left, right)
  local sections = behaviour_sections(entity, true)
  if not (sections and sections[1] and sections[2]) then
    return false
  end
  for index, list in ipairs({ left or {}, right or {} }) do
    local section = sections[index]
    for slot = 1, SLOTS do
      pcall(section.clear_slot, slot)
    end
    for position, item in ipairs(list) do
      if position <= SLOTS then
        section.set_slot(position, {
          value = { type = "item", name = item.name, quality = "normal", comparator = "=" },
          min = math.max(1, math.floor(item.share or 1)),
        })
      end
    end
  end
  local entry = registry()[entity.unit_number]
  if entry then
    entry.read_at = -REREAD
  end
  return true
end

-- The next item for a lane, by share: the one furthest behind its turn.
local function pick(list, owed)
  local best, best_debt
  for _, item in ipairs(list) do
    owed[item.name] = (owed[item.name] or 0) + item.share
  end
  for _, item in ipairs(list) do
    if not best_debt or owed[item.name] > best_debt then
      best, best_debt = item, owed[item.name]
    end
  end
  if best then
    local total = 0
    for _, item in ipairs(list) do
      total = total + item.share
    end
    owed[best.name] = owed[best.name] - total
  end
  return best
end

local function serve(entry, tick)
  local entity = entry.entity
  local vector = VECTOR[entity.direction] or VECTOR[defines.direction.east]
  if tick - entry.read_at >= REREAD then
    local settings = supply.read(entity)
    entry.left, entry.right, entry.read_at = settings.left, settings.right, tick
    entry.owed_left, entry.owed_right = {}, {}
  end
  if #entry.left == 0 and #entry.right == 0 then
    return
  end
  local belt = entity.surface.find_entities_filtered({
    position = { x = entity.position.x + vector.x, y = entity.position.y + vector.y }, type = BELTS, limit = 1 })[1]
  if not belt then
    return
  end
  local lanes = { { 1, entry.left, entry.owed_left }, { 2, entry.right, entry.owed_right } }
  for _, lane in ipairs(lanes) do
    local line = belt.get_transport_line(lane[1])
    -- Two tries a time, so a fast belt's lane stays full.
    for _ = 1, 2 do
      if #lane[2] > 0 and line.can_insert_at_back() then
        local item = pick(lane[2], lane[3])
        line.insert_at_back({ name = item.name, quality = item.quality or "normal", count = 1 })
      end
    end
  end
end

-- Serves every supply; called every few ticks.
function supply.tick(tick)
  for unit, entry in pairs(registry()) do
    if entry.entity.valid then
      serve(entry, tick)
    else
      registry()[unit] = nil
    end
  end
end

return supply
