-- The test parts that make or take away what a design is tried with, served by script:
--
--  * The supply: a belt tile (see data.lua). The item chosen for a lane is put on that lane as fast as the belt takes
--    it; in a lane with no item chosen everything that comes in is taken away. Put at the start of a belt it feeds the
--    belt, at the end it drains it.
--  * The infinity pipe: with a fluid chosen it holds that fluid (the game's own infinity pipe does that); with none
--    chosen it takes away all the fluid that comes in.
--
-- Neither has a window in the game, so supply.lua keeps what they are set to and gui_supply.lua shows the settings.
local supply = {}

local NAME = "lb-supply"
local PIPE = "infinity-pipe"
-- The infinity pipe joins front and back only (see data.lua): this one runs north to south, the other east to west.
local PIPE_H = "lb-infinity-pipe-h"
supply.NAME = NAME
supply.PIPE = PIPE
supply.PIPE_H = PIPE_H

function supply.is_pipe(name)
  return name == PIPE or name == PIPE_H
end

-- The infinity pipe turned the other way: the same pipe, set to the same fluid, now joined east to west or north to
-- south. Returns the new entity.
function supply.turn_pipe(entity)
  local fluid = entity.get_infinity_pipe_filter()
  local surface, position, force = entity.surface, entity.position, entity.force
  local name = entity.name == PIPE and PIPE_H or PIPE
  entity.destroy()
  local turned = surface.create_entity({ name = name, position = position, force = force, raise_built = false })
  if turned then
    if fluid then
      turned.set_infinity_pipe_filter(fluid)
    end
    supply.register(turned)
  end
  return turned
end

local LANE_ITEMS = 3 -- items a lane can hold, taking turns

local function registry()
  storage.lb.supplies = storage.lb.supplies or {}
  return storage.lb.supplies
end

local function settings()
  storage.lb.supply_settings = storage.lb.supply_settings or {}
  return storage.lb.supply_settings
end

-- Remembers a supply or an infinity pipe so it is served every few ticks.
function supply.register(entity)
  if entity and entity.valid and (entity.name == NAME or supply.is_pipe(entity.name)) then
    registry()[entity.unit_number] = { entity = entity, turn = { 0, 0 } }
  end
end

-- What a supply is set to: { left = { {name}... }, right = { ... } } (each item with a share of 1, for the way
-- a design's test parts are kept).
function supply.read(entity)
  local stored = settings()[entity.unit_number] or {}
  local result = { left = {}, right = {}, stack = { left = 1, right = 1 } }
  for _, side in ipairs({ "left", "right" }) do
    for _, name in ipairs(stored[side] or {}) do
      result[side][#result[side] + 1] = { name = name, share = 1 }
    end
    result.stack[side] = stored.stack and stored.stack[side] or 1
  end
  return result
end

local MAX_STACK = 4

local function stack_of(value)
  return math.max(1, math.min(MAX_STACK, math.floor(tonumber(value) or 1)))
end
supply.MAX_STACK = MAX_STACK

-- Sets what a supply puts on each lane: lists of { name } (or of names), up to three items for a lane.
function supply.configure(entity, left, right, stack)
  local function names(list)
    local out = {}
    for _, item in ipairs(list or {}) do
      local name = type(item) == "table" and item.name or item
      if name and #out < LANE_ITEMS then
        out[#out + 1] = name
      end
    end
    return out
  end
  -- The stack on each lane: how many items lie together on the belt (the belt stack size), 1 unless asked for.
  local previous = settings()[entity.unit_number]
  local kept = stack or (previous and previous.stack) or {}
  settings()[entity.unit_number] = { left = names(left), right = names(right),
    stack = { left = stack_of(kept.left), right = stack_of(kept.right) } }
  supply.register(entity)
  return true
end

-- The fluid an infinity pipe is set to, or nil when it drains.
function supply.pipe_fluid(entity)
  local filter = entity.get_infinity_pipe_filter()
  return filter and filter.name or nil
end

function supply.set_pipe_fluid(entity, fluid)
  if fluid then
    entity.set_infinity_pipe_filter({ name = fluid, percentage = 1, mode = "exactly" })
  else
    entity.set_infinity_pipe_filter(nil)
  end
  supply.register(entity)
end

local function serve_belt(entry)
  local entity = entry.entity
  local stored = settings()[entity.unit_number] or {}
  for lane, side in ipairs({ "left", "right" }) do
    local line = entity.get_transport_line(lane)
    local items = stored[side] or {}
    if #items == 0 then
      -- No item chosen: this lane takes away what comes in.
      if line.get_item_count() > 0 then
        line.clear()
      end
    else
      local count = stack_of(stored.stack and stored.stack[side])
      -- At the very start of the tile, every tick: inserting "at the back" leaves a gap now and then, and the fastest belt
      -- then carries only three quarters of what it can.
      for _ = 1, 2 do
        if line.can_insert_at(0) then
          entry.turn[lane] = entry.turn[lane] % #items + 1
          line.insert_at(0, { name = items[entry.turn[lane]], count = count }, count)
        end
      end
    end
  end
end

-- Serves every supply and every infinity pipe; called every few ticks.
function supply.tick(tick)
  for unit, entry in pairs(registry()) do
    local entity = entry.entity
    if not entity.valid then
      registry()[unit] = nil
      settings()[unit] = nil
    elseif entity.name == NAME then
      serve_belt(entry)
    elseif tick % 6 == 0 and not entity.get_infinity_pipe_filter() then
      entity.clear_fluid_inside()
    end
  end
end

return supply
