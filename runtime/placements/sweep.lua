-- The sweep: placements whose ground changed, those in conflict and, now and then, every one are queued and checked a few at a time (see
-- sync.instance), so a large base never does all its work in one tick. control.lua runs it from its tick handlers.
local instances = require("runtime.placements.instances")
local sync = require("runtime.placements.sync")
local library = require("runtime.library.library")
local map = require("runtime.placements.map")

local sweep = {}

-- The periodic sweep picks up changes made in the world: it queues every placement, then works through a few per step, so a
-- large base never does all its work in one tick.
local SWEEP_STEP = 6
sweep.STEP = SWEEP_STEP
local PER_STEP = 2
-- (and no more parts than these in a step: checking a placement takes about a millisecond for every 40 of its parts, and two large ones in one
-- tick were a stutter of 20 milliseconds once a minute)
local PARTS_PER_STEP = 300

-- Puts a placement in the sweep's queue to be checked whole. A large one goes in as strips of a few hundred parts, each checked in a step of its own:
-- checking five thousand parts at once (reading them from the world, matching and comparing them) held one tick up for a fifth of a second, once a
-- minute. A strip is a check of a region (see sync.instance), which is checked whole after all when the design changed since the last whole check;
-- the first strip looks after the placement's tiles too. (`queued`: the placements in the queue already, to be skipped.)
-- (the parts of a strip: a check of a region looks at every part of the placement once to find those in it, so a strip costs a few milliseconds over
-- what its parts cost; one strip is checked a step)
local STRIP_PARTS = 200
local function strips_of(instance, within)
  local parts = table_size(instance.base or {})
  if parts <= PARTS_PER_STEP then
    return nil
  end
  local left, top, right, bottom = map.box_for(library.peek_all(), instance)
  if not left then
    return nil
  end
  -- (a little beyond the box: what was built from it and stands at its edge is in a strip as well)
  left, top, right, bottom = left - 2, top - 2, right + 2, bottom + 2
  local count = math.ceil(parts / STRIP_PARTS)
  local height = (bottom - top) / count
  local strips = {}
  for index = 1, count do
    local region = { left = left, right = right, top = top + height * (index - 1), bottom = index == count and bottom or top + height * index }
    -- (only where the region looked at reaches, when there is one)
    if within then
      region.left, region.right = math.max(region.left, within.left), math.min(region.right, within.right)
      region.top, region.bottom = math.max(region.top, within.top), math.min(region.bottom, within.bottom)
    end
    if region.left < region.right and region.top < region.bottom then
      strips[#strips + 1] = { id = instance.id, region = region, tiles = (index == 1 and not within) or nil }
    end
  end
  return strips
end

local function queue_whole(queue, queued, instance)
  if queued and queued[instance.id] then
    return
  end
  if queued then
    queued[instance.id] = true
  end
  local strips = strips_of(instance)
  if not strips then
    queue[#queue + 1] = instance.id
    storage.lb.sweep_region = storage.lb.sweep_region or {}
    storage.lb.sweep_region[instance.id] = false
    return
  end
  for _, strip in ipairs(strips) do
    queue[#queue + 1] = strip
  end
end

-- The id of an entry of the sweep's queue: a placement's id, or a strip of one.
local function sweep_id(item)
  return type(item) == "table" and item.id or item
end

-- Every placement checked whole, now and then, for what went unnoticed: a queue of its own (storage.lb.sweep_background), taken a placement at a
-- time, at most one every BACKGROUND_STEP ticks and only when nothing that was seen to change waits (storage.lb.sweep). In a megabase with 715
-- placements, checking them all every minute cost a millisecond and a quarter a tick, and what had changed waited behind them; at one every half
-- second a round takes some six minutes there. An unfinished round is kept; a new one starts only when the last has finished.
local BACKGROUND_STEP = 30

-- Starts the round for what went unnoticed (see BACKGROUND_STEP), unless the last one has not finished. (`stage`: perf.stages of the caller)
function sweep.start_round(stage)
  if storage.lb.sweep_background and #storage.lb.sweep_background > 0 then
    return
  end
  local queue = {}
  storage.lb.sweep_region = storage.lb.sweep_region or {}
  local sorted = instances.sorted()
  stage("placements sorted")
  for _, instance in ipairs(sorted) do
    -- (checked whole: this is for what went unnoticed. Only the id: a large placement is cut into strips when its turn comes, see the sweep;
    -- cutting all of them here held this tick up for 5 ms with the megabase's 715 placements, and 40 more for a new one whose box was not
    -- known yet, and it grew with every placement)
    queue[#queue + 1] = instance.id
    storage.lb.sweep_region[instance.id] = false
  end
  stage("queued " .. #sorted)
  storage.lb.sweep_background = queue
end

-- Placements touched by recent changes (on the tiles of their parts) are queued for the sweep, which checks them a few at a time.
function sweep.queue_changed()
  local changed = storage.lb.changed
  if not (changed and #changed > 0) then
    return
  end
  storage.lb.changed = nil
  -- (only read, so the stored designs as they are, not copies of them all: copying took milliseconds each time)
  local definitions = library.peek_all()
  local queue = storage.lb.sweep or {}
  local queued = {}
  for _, item in ipairs(queue) do
    -- (a strip of the sweep is no check of what changed here: the placement goes in again, for its region)
    if type(item) ~= "table" then
      queued[item] = true
    end
  end
  -- (and each touched placement notes when it was last built on: the sweep waits until that stops, see SWEEP_HOLD)
  storage.lb.sweep_hold = storage.lb.sweep_hold or {}
  storage.lb.sweep_region = storage.lb.sweep_region or {}
  -- (the changes by surface and chunk: each placement then looks only at those in the chunks its box covers, not at every change; with 715
  -- placements and 200 changes that was 143,000 comparisons every half second)
  local by_chunk = {}
  for _, spot in ipairs(changed) do
    local on_surface = by_chunk[spot.surface_index]
    if not on_surface then
      on_surface = {}
      by_chunk[spot.surface_index] = on_surface
    end
    local key = math.floor(spot.x / 32) .. "," .. math.floor(spot.y / 32)
    local list = on_surface[key]
    if not list then
      list = {}
      on_surface[key] = list
    end
    list[#list + 1] = spot
  end
  -- (all of them, in the order they are kept: sorting them for this held the tick up in a base with many)
  for _, instance in pairs(storage.lb.instances or {}) do
    local on_surface = by_chunk[instance.surface_index]
    local near = nil
    local left, top, right, bottom
    if on_surface then
      left, top, right, bottom = map.box_for(definitions, instance)
    end
    if left then
      for cx = math.floor((left - 1) / 32), math.floor((right + 1) / 32) do
        for cy = math.floor((top - 1) / 32), math.floor((bottom + 1) / 32) do
          for _, spot in ipairs(on_surface[cx .. "," .. cy] or {}) do
            near = near or {}
            near[#near + 1] = spot
          end
        end
      end
    end
    do
      local tiles
      for _, spot in ipairs(near or {}) do
        if spot.surface_index == instance.surface_index and spot.x >= left - 1 and spot.x <= right + 1
          and spot.y >= top - 1 and spot.y <= bottom + 1 then
          -- (and on a tile one of its parts covers: what is built beside its parts is no conflict with it)
          tiles = tiles or map.tiles_for(definitions, instance)
          local hit = false
          for tx = spot.left or math.floor(spot.x), spot.right or math.floor(spot.x) do
            for ty = spot.top or math.floor(spot.y), spot.bottom or math.floor(spot.y) do
              hit = hit or tiles[tx .. "," .. ty] == true
            end
          end
          if hit then
            storage.lb.sweep_hold[instance.id] = game.tick
            if not queued[instance.id] then
              queue[#queue + 1] = instance.id
              queued[instance.id] = true
            end
            -- (the area changed in it, which is all its check looks at: see sync.instance; false when it is to be checked whole)
            local regions = storage.lb.sweep_region
            if regions[instance.id] ~= false then
              local box = regions[instance.id]
              local left2, top2 = (spot.left or math.floor(spot.x)) - 1, (spot.top or math.floor(spot.y)) - 1
              local right2, bottom2 = (spot.right or math.floor(spot.x)) + 2, (spot.bottom or math.floor(spot.y)) + 2
              if box then
                box.left, box.top = math.min(box.left, left2), math.min(box.top, top2)
                box.right, box.bottom = math.max(box.right, right2), math.max(box.bottom, bottom2)
              else
                regions[instance.id] = { left = left2, top = top2, right = right2, bottom = bottom2 }
              end
            end
          end
        end
      end
    end
  end
  storage.lb.sweep = queue
end

-- Checks one placement. Protected: one bad placement must not stop a sweep for everyone, so a failure is
-- logged and the plan is nil.
function sweep.check_placement(id, definitions, what, region, with_tiles)
  local ok, plan = pcall(sync.instance, id, definitions, region, with_tiles)
  if not ok then
    log("living-blueprints: " .. what .. " failed for " .. id .. ": " .. tostring(plan))
    return nil
  end
  if plan and plan.emptied then
    instances.let_go_emptied(id)
    map.refresh()
  end
  return plan
end

-- Puts the placements in conflict in the queue, each checked whole (see the 1800-tick handler in control.lua).
function sweep.queue_conflicts()
  local queue = storage.lb.sweep or {}
  local queued = {}
  for _, item in ipairs(queue) do
    queued[sweep_id(item)] = true
  end
  for _, instance in ipairs(instances.sorted()) do
    if #instance.conflicts > 0 then
      queue_whole(queue, queued, instance)
    end
  end
  storage.lb.sweep = queue
end

-- What the map and the windows show about a placement: its conflicts and waiting parts.
local function shown_state(id)
  local instance = instances.get(id)
  if not instance then
    return ""
  end
  local waiting = 0
  for _ in pairs(instance.pending or {}) do
    waiting = waiting + 1
  end
  return #instance.conflicts .. "/" .. waiting
end

-- How long a placement that is being built on waits after the last change on it before it is checked (see the sweep): checking a large one takes
-- tens of milliseconds, and it was checked again every half second while the player ran along it building its belts.
local SWEEP_HOLD = 120
local unchanged_since_checked

-- A cheap print of what stands where a placement is: each building and ghost of its force in its box, by name, place and direction, as a count and a
-- checksum. The round for what went unnoticed takes it first and checks a placement whole only when it changed: a whole check of one of the
-- megabase's rows of 245 parts took 12 ms (reading them all from the world with their settings, matching, planning), the print about a tenth of
-- that. What the print cannot see (a setting changed by a script without an event, a circuit wire) is still found: every tenth round checks whole
-- anyway, and a building's window that was closed counts as a change there (see on_gui_closed).
local PRINT_PARTS = 300
local FULL_EVERY = 10
local name_codes = {}
local function name_code(name)
  local code = name_codes[name]
  if not code then
    code = 0
    for index = 1, #name do
      code = (code * 131 + name:byte(index)) % 1000003
    end
    name_codes[name] = code
  end
  return code
end

local function placement_print(instance)
  local surface = game.surfaces[instance.surface_index]
  if not surface then
    return nil
  end
  local left, top, right, bottom = map.box_for(library.peek_all(), instance)
  if not left then
    return nil
  end
  local found = surface.find_entities_filtered({ area = { { left - 1, top - 1 }, { right + 1, bottom + 1 } }, force = instance.force })
  local sum, count = 0, 0
  for _, entity in ipairs(found) do
    local kind = entity.type
    if kind ~= "character" and kind ~= "car" and kind ~= "spider-vehicle" then
      local position = entity.position
      local name = kind == "entity-ghost" and ("ghost:" .. entity.ghost_name) or entity.name
      sum = (sum * 31 + name_code(name) + math.floor(position.x * 2 + 0.5) * 7 + math.floor(position.y * 2 + 0.5) * 13 + (entity.direction or 0))
        % 2147483647
      count = count + 1
    end
  end
  return count .. ":" .. sum
end

-- Whether the round may pass over a placement: small enough for the print, nothing waiting or in conflict, the print as the last whole check
-- left the world (see remember_print), and not yet ten rounds passed over. Otherwise it is checked whole.
function unchanged_since_checked(instance)
  if table_size(instance.base or {}) > PRINT_PARTS or next(instance.pending or {}) or #(instance.conflicts or {}) > 0 or not instance.print then
    return false
  end
  local ok, print = pcall(placement_print, instance)
  if ok and print and print == instance.print and (instance.print_skips or 0) < FULL_EVERY then
    instance.print_skips = (instance.print_skips or 0) + 1
    return true
  end
  return false
end

-- The print of a placement as its whole check left the world (what it built or ordered taken away is in it), for the next rounds to compare with.
-- (taken before the check, it was of the world as the check found it, and a placement the check changed was passed over from then on)
local function remember_print(instance)
  if not (instance and table_size(instance.base or {}) <= PRINT_PARTS) then
    return
  end
  local ok, print = pcall(placement_print, instance)
  instance.print, instance.print_skips = ok and print or nil, 0
end

-- One step of the sweep (every SWEEP_STEP ticks). Returns the ids of the placements it changed once its queue is done, for the map and the
-- windows to be drawn again; nil otherwise.
function sweep.step()
  local queue = storage.lb.sweep
  if not queue or #queue == 0 then
    -- (nothing that was seen to change waits: the next placement of the round for what went unnoticed, when its turn has come)
    local background = storage.lb.sweep_background
    if not (background and #background > 0 and game.tick >= (storage.lb.sweep_background_next or 0)) then
      return
    end
    storage.lb.sweep_background_next = game.tick + BACKGROUND_STEP
    local id = table.remove(background, 1)
    local instance = instances.get(id)
    if instance and unchanged_since_checked(instance) then
      return
    end
    queue = { id }
    storage.lb.sweep_background_id = id
    storage.lb.sweep = queue
  end
  -- (the placements still being built on are passed over and stay in the queue; when every one waits, nothing is read)
  local hold = storage.lb.sweep_hold or {}
  local ready = false
  for _, item in ipairs(queue) do
    local id = sweep_id(item)
    if not (hold[id] and game.tick - hold[id] < SWEEP_HOLD) then
      ready = true
      break
    end
  end
  if not ready then
    return
  end
  -- (each design copied when it is first looked at: copying a whole large library held the tick up for a hundredth of a second, every few ticks
  -- while a sweep went on)
  local definitions = library.read_lazily()
  local waiting = {}
  local done, parts = 0, 0
  while done < PER_STEP and parts < PARTS_PER_STEP do
    local item = table.remove(queue, 1)
    if not item then
      break
    end
    local id = sweep_id(item)
    if hold[id] and game.tick - hold[id] < SWEEP_HOLD then
      waiting[#waiting + 1] = item
      goto next_id
    end
    hold[id] = nil
    done = done + 1
    local before = shown_state(id)
    local checked = instances.get(id)
    if checked then
      checked.checked_tick = game.tick
    end
    local result
    local regions = storage.lb.sweep_region or {}
    -- (a large placement to be checked whole, or in a large region, is checked a strip a step: the strips go first in the queue)
    local strips = type(item) ~= "table" and checked and strips_of(checked, regions[id] or nil)
    if strips then
      regions[id] = nil
      done = done - 1
      for index = #strips, 1, -1 do
        table.insert(queue, 1, strips[index])
      end
      goto next_id
    end
    if type(item) == "table" then
      -- (a strip of a large placement, see queue_whole)
      result = sweep.check_placement(id, definitions, "sweep", item.region, item.tiles)
      parts = parts + PARTS_PER_STEP
    else
      -- (only the area built on since its last check, when that is all that changed: see queue_changed)
      local region = regions[id] or nil
      regions[id] = nil
      result = sweep.check_placement(id, definitions, "sweep", region)
      if id == storage.lb.sweep_background_id and not region then
        storage.lb.sweep_background_id = nil
        remember_print(instances.get(id))
      end
      parts = parts + (checked and table_size(checked.base or {}) or 0)
    end
    if (result and #result.actions > 0) or shown_state(id) ~= before then
      storage.lb.sweep_changed = true
      storage.lb.sweep_changed_ids = storage.lb.sweep_changed_ids or {}
      storage.lb.sweep_changed_ids[#storage.lb.sweep_changed_ids + 1] = id
    end
    ::next_id::
  end
  for _, item in ipairs(waiting) do
    queue[#queue + 1] = item
  end
  if #queue == 0 then
    -- The map is redrawn only when the sweep changed something it shows; an unchanged base
    -- costs nothing here.
    if storage.lb.sweep_changed then
      storage.lb.sweep_changed = false
      -- (only the placements the sweep changed are drawn again)
      local ids = storage.lb.sweep_changed_ids
      storage.lb.sweep_changed_ids = nil
      return ids or {}
    end
  end
  return nil
end


-- How many waiting parts are looked at a second (see the 60-tick handler), and whether one still waits: something at its place is still marked
-- for an upgrade or for removal.
local WAITING_LOOKS = 2000
local function still_waiting(surface, spot)
  local hx, hy = math.max((spot.hx or 0.5) - 0.05, 0.1), math.max((spot.hy or 0.5) - 0.05, 0.1)
  for _, found in pairs(surface.find_entities_filtered({ area = { { spot.x - hx, spot.y - hy }, { spot.x + hx, spot.y + hy } } })) do
    if found.valid and found.type ~= "entity-ghost" and (found.to_be_upgraded() or found.to_be_deconstructed()) then
      return true
    end
  end
  return false
end

-- Placements with parts waiting (an upgrade or a removal the robots have not done yet): each waiting part is looked at where it stands, and
-- only when its wait is over (nothing marked there any more) is the area around it checked, by the sweep, a few at a time. Checking every such
-- placement whole here, all in one tick, cost about a second each second after a change that 100 placements waited for.
-- (`sorted`: instances.sorted(), which the caller has at hand)
function sweep.queue_waits(sorted)
  local queue = storage.lb.sweep or {}
  local queued = nil
  -- (a budget of looks a second, taken up from where the last second stopped: one placement with thousands of waiting parts took all of it, and
  -- the placements after it were never looked at)
  local looks, count = 0, #sorted
  local start = math.min(storage.lb.waiting_cursor or 1, math.max(count, 1))
  for step = 0, count - 1 do
    if looks >= WAITING_LOOKS then
      storage.lb.waiting_cursor = (start + step - 1) % count + 1
      break
    end
    local instance = sorted[(start + step - 1) % count + 1]
    -- (what is kept of waits that are over is forgotten, also when none is left: a part that waits again later starts afresh)
    for _, kept in ipairs({ instance.pending_at or {}, instance.pending_resumed or {} }) do
      for element_id in pairs(kept) do
        if not (instance.pending and instance.pending[element_id]) then
          kept[element_id] = nil
        end
      end
    end
    if instance.pending and next(instance.pending) ~= nil then
      local surface = game.surfaces[instance.surface_index]
      local region = nil
      local resumed = instance.pending_resumed or {}
      -- (a placement with more waiting parts than the budget goes on from where it stopped: next(pending, last))
      local element_id = instance.pending_next
      if element_id ~= nil and instance.pending[element_id] == nil then
        element_id = nil
      end
      element_id = element_id or next(instance.pending)
      local seen = 0
      local total = table_size(instance.pending)
      while element_id ~= nil and seen < total do
        if looks >= WAITING_LOOKS then
          break
        end
        looks, seen = looks + 1, seen + 1
        -- (a wait that ended is checked once, and again only after ten seconds if it still shows as waiting: a wait the check cannot end - a
        -- removal the player called off - was queued every second, and kept the sweep from ever getting to anything else. The cheap test first.)
        if game.tick - (resumed[element_id] or -math.huge) >= 600 then
          -- (where it waits: the place kept when it began to wait, else the part the placement has there)
          local at = instance.pending_at and instance.pending_at[element_id]
          local part = instance.base and instance.base[element_id]
          local spot = at or (part and part.position and { x = part.position.x, y = part.position.y, hx = 0.5, hy = 0.5 })
          if surface and spot and not still_waiting(surface, spot) then
            resumed[element_id] = game.tick
            instance.pending_resumed = resumed
            local reach_x, reach_y = (spot.hx or 0.5) + 3, (spot.hy or 0.5) + 3
            local l, t, r, b = spot.x - reach_x, spot.y - reach_y, spot.x + reach_x, spot.y + reach_y
            -- (and where the placement had the old part, when that was elsewhere)
            if part and part.position then
              l, t = math.min(l, part.position.x - 3), math.min(t, part.position.y - 3)
              r, b = math.max(r, part.position.x + 3), math.max(b, part.position.y + 3)
            end
            if region then
              region.left, region.top = math.min(region.left, l), math.min(region.top, t)
              region.right, region.bottom = math.max(region.right, r), math.max(region.bottom, b)
            else
              region = { left = l, top = t, right = r, bottom = b }
            end
          end
        end
        element_id = next(instance.pending, element_id) or next(instance.pending)
      end
      instance.pending_next = element_id
      if region then
        if not queued then
          queued = {}
          for _, item in ipairs(queue) do
            if type(item) == "table" and item.waiting then
              queued[item.id] = true
            end
          end
        end
        -- (the area of the waits that ended, as an item of its own: kept apart from the whole check a background round asks for, which would
        -- have swallowed it, and checked as one region - it is a few tiles around each part)
        if not queued[instance.id] then
          queued[instance.id] = true
          queue[#queue + 1] = { id = instance.id, region = region, waiting = true }
        end
      end
    end
  end
  if looks < WAITING_LOOKS then
    storage.lb.waiting_cursor = 1
  end
  storage.lb.sweep = queue
end

return sweep
