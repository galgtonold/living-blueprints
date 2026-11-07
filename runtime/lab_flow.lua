local shared = require("runtime.lab_shared")
local lab = shared.lab
local flow_graph = require("runtime.flow_graph")
local flow_core = require("core.flow")
local perf = require("runtime.perf")

local ARRIVING = { r = 1, g = 1, b = 1 }
local UP_TO = { r = 0.62, g = 0.62, b = 0.62 }
local DEAD_END = { r = 1, g = 0.6, b = 0.4 }

local function open_of(player)
  return shared.state_root().open[player.index]
end

local function number(rate)
  local text = string.format("%.1f", rate)
  return (text:gsub("%.0$", ""))
end

-- "[item=iron-plate] 2.5/s  [item=copper-plate] 3/s", the most plentiful item first, all lanes together.
local function line_of(left, right)
  local sum = {}
  for _, lane in ipairs({ left, right }) do
    for item, rate in pairs(lane) do
      sum[item] = (sum[item] or 0) + rate
    end
  end
  local names = {}
  for item in pairs(sum) do
    names[#names + 1] = item
  end
  table.sort(names, function(a, b)
    if sum[a] ~= sum[b] then
      return sum[a] > sum[b]
    end
    return a < b
  end)
  local parts = {}
  for _, item in ipairs(names) do
    parts[#parts + 1] = "[item=" .. item .. "] " .. number(sum[item]) .. "/s"
  end
  return table.concat(parts, "  ")
end

-- A short text that changes when something that matters to the figures changes without anything being built or removed: a belt turned, a
-- splitter's priority or filter, a recipe, a supply's items. Read a few times a second, so it stays cheap; past a few thousand parts only the
-- count of them is used.
local SIGNATURE_TYPES = {
  "transport-belt", "underground-belt", "splitter", "loader", "loader-1x1", "linked-belt", "inserter", "assembling-machine", "furnace",
}
local function signature(surface, area)
  local box = { { area.left_top.x, area.left_top.y }, { area.right_bottom.x, area.right_bottom.y } }
  local found = surface.find_entities_filtered({ area = box, type = SIGNATURE_TYPES })
  local supplies = surface.find_entities_filtered({ area = box, name = "lb-supply" })
  if #found + #supplies > 4000 then
    return tostring(#found + #supplies)
  end
  local parts = {}
  for _, entity in ipairs(found) do
    local type = entity.type
    local text = entity.direction
    if type == "splitter" then
      local ok, priority = pcall(function() return entity.splitter_output_priority .. entity.splitter_input_priority end)
      local filter = entity.splitter_filter
      text = text .. (ok and priority or "") .. (filter and filter.name or "")
    elseif type == "assembling-machine" or type == "furnace" then
      local recipe = entity.get_recipe and entity.get_recipe()
      text = text .. (recipe and recipe.name or "")
    elseif type == "inserter" then
      text = text .. tostring(entity.inserter_filter_mode)
    end
    parts[#parts + 1] = text
  end
  for _, entity in ipairs(supplies) do
    local settings = shared.supply.read(entity)
    local text = entity.direction
    for _, side in ipairs({ "left", "right" }) do
      for _, item in ipairs(settings[side]) do
        text = text .. item.name
      end
      text = text .. "/" .. tostring(settings.rate[side])
    end
    parts[#parts + 1] = text
  end
  return table.concat(parts, ",")
end

-- What each separate part of a design gave the last time, kept by what it is made of (not saved: it only saves work, the answer and the number
-- of slices are the same with or without it), one per player as a job spans many ticks.
local solve_caches = {}
-- The solving in progress for each player: the coroutine and the graph it was made from. Not saved either: after a load, or on a machine that
-- joined later, it is made again from the graph kept in the save (open.flow_job.graph) and brought to the same point by going through the same
-- number of slices, so that every machine finishes on the same tick.
local running = {}

local function units_per_tick()
  -- (tests set their own, as a script cannot change a setting)
  if storage.lb and storage.lb.flow_units_override then
    return storage.lb.flow_units_override
  end
  local setting = settings.global["lb-flow-units-per-tick"]
  return setting and setting.value or 0
end

local function solve_options(player)
  solve_caches[player.index] = solve_caches[player.index] or {}
  -- (a budget, so that a large or awkward design cannot hold the game up: it is then shown as roughly right)
  local setting = settings.global["lb-flow-max-belts"]
  -- (a belt tile is about six parts of the graph; reading a design of many belts takes tenths of a second, once, when building has paused)
  local belts = (storage.lb and storage.lb.flow_max_belts_override) or (setting and setting.value) or 500
  return { work = 500000, max_nodes = 6 * belts, cache = solve_caches[player.index] }
end

-- The figures drawn are shown dimmed while they are out of date (the design was changed and the new ones are not worked out yet), and in their own
-- colours again when they are current.
local DIM_ALPHA = 0.3
local function set_stale(open, stale)
  if (open.flow_stale or false) == stale then
    return
  end
  open.flow_stale = stale
  for index, object in ipairs(open.flow_marks or {}) do
    local color = open.flow_mark_colors and open.flow_mark_colors[index]
    if object.valid and color then
      object.color = stale and { r = color.r, g = color.g, b = color.b, a = DIM_ALPHA } or color
    end
  end
end

-- What a machine does of what it could, as a short text and its colour: "62%  waits for [item=iron-plate]", "0%  [item=gear] cannot leave". The
-- reasons come from the solver (`limited_by`: the speed, an ingredient that does not arrive, a product that has nowhere to go).
function lab.machine_efficiency_text(machine)
  if not machine.recipe or (machine.max or 0) <= 0 then
    return nil
  end
  local percent = math.floor((machine.crafts or 0) / machine.max * 100 + 0.5)
  local kind, name = tostring(machine.limited_by or "speed"):match("^(%a+):(.+)$")
  local icon = name and ((prototypes.fluid[name] and "[fluid=" or "[item=") .. name .. "]") or ""
  local reason = ""
  if percent < 100 and kind == "input" then
    reason = "waits for " .. icon
  elseif percent < 100 and kind == "output" then
    reason = icon .. " cannot leave"
  end
  local color = percent >= 95 and { r = 0.55, g = 1, b = 0.55 } or percent >= 50 and { r = 1, g = 0.9, b = 0.4 } or { r = 1, g = 0.55, b = 0.45 }
  return { "", percent .. "%  ", reason }, color
end

-- Draws the answer at the belt ends.
local function show(player, open, surface, result)
  -- (kept for the tests, which read the figures instead of the drawn text)
  open.flow_report = { fluid_ends = result.fluid_ends or {}, machines = result.machines or {} }
  local labels = {}
  for _, tip in ipairs(result.ends) do
    local tile = result.tiles[tip.key]
    if tile then
      local arriving, up_to = line_of(tile.left.flow, tile.right.flow), line_of(tile.left.up_to, tile.right.up_to)
      -- (a figure the solver could not make consistent is marked as roughly right)
      if result.approximate and arriving ~= "" then
        arriving = "~ " .. arriving
      end
      if arriving ~= "" or up_to ~= "" then
        local forward = ({ [0] = { 0, -1 }, [4] = { 1, 0 }, [8] = { 0, 1 }, [12] = { -1, 0 } })[tip.direction % 16] or { 0, 0 }
        labels[#labels + 1] = { x = tip.x + forward[1] * 1.6, y = tip.y + forward[2] * 1.6, arriving = arriving, up_to = up_to }
      end
    end
  end
  -- At the drains of fluids (an infinity pipe with no fluid chosen): what arrives, as at the end of a belt.
  for _, drain in ipairs(result.fluid_ends or {}) do
    local function amount(rate)
      return rate > 0 and ("[fluid=" .. drain.fluid .. "] " .. number(rate) .. "/s") or ""
    end
    labels[#labels + 1] = { x = drain.x, y = drain.y - 1.0, arriving = amount(drain.flow), up_to = amount(drain.up_to) }
  end
  -- What each machine does of what it could, and what holds it back (shown when the player asks for it).
  local machine_labels = {}
  if storage.lb.efficiency_view and storage.lb.efficiency_view[player.index] then
    for _, machine in ipairs(result.machines or {}) do
      local text, color = lab.machine_efficiency_text(machine)
      if text then
        machine_labels[#machine_labels + 1] = { x = machine.x, y = machine.y - (machine.height or 3) / 2 - 0.4, text = text, color = color }
      end
    end
  end
  local parts = {}
  for _, label in ipairs(labels) do
    parts[#parts + 1] = label.x .. "," .. label.y .. "," .. label.arriving .. "," .. label.up_to
  end
  for _, label in ipairs(machine_labels) do
    parts[#parts + 1] = "m:" .. label.x .. "," .. label.y .. "," .. label.text[2] .. label.text[3]
  end
  local too_large = result.too_large
  if too_large then
    parts[#parts + 1] = "large:" .. too_large.belts .. "/" .. too_large.limit
  end
  local key = table.concat(parts, ";")
  if open.flow_key == key then
    set_stale(open, false)
    return
  end
  open.flow_key = key
  open.flow_stale = false
  open.flow_mark_colors = {}
  for _, object in ipairs(open.flow_marks or {}) do
    if object.valid then
      object.destroy()
    end
  end
  open.flow_marks = {}
  if too_large then
    -- (the figures are off for a design over the limit: said on the area itself, with the way to change it)
    local _, area = lab.editing_area(player)
    if area then
      open.flow_marks[1] = rendering.draw_text({
        text = { "lb.flow-too-large", too_large.belts, too_large.limit }, surface = surface,
        target = { x = (area.left_top.x + area.right_bottom.x) / 2, y = area.left_top.y - 1.2 }, color = DEAD_END, scale = 1.2,
        alignment = "center", players = { player }, use_rich_text = true,
      })
      open.flow_mark_colors[1] = DEAD_END
    end
  end
  for _, label in ipairs(machine_labels) do
    open.flow_marks[#open.flow_marks + 1] = rendering.draw_text({
      text = label.text, surface = surface, target = { x = label.x, y = label.y }, color = label.color, scale = 0.85, alignment = "center",
      players = { player }, use_rich_text = true,
    })
    open.flow_mark_colors[#open.flow_marks] = label.color
  end
  for _, label in ipairs(labels) do
    local dead = label.arriving == ""
    local same = label.up_to == label.arriving
    open.flow_marks[#open.flow_marks + 1] = rendering.draw_text({
      text = dead and { "lb.flow-dead-end" } or label.arriving, surface = surface, target = { x = label.x, y = label.y - 0.35 },
      color = dead and DEAD_END or ARRIVING, scale = 0.9, alignment = "center", players = { player }, use_rich_text = true,
    })
    open.flow_mark_colors[#open.flow_marks] = dead and DEAD_END or ARRIVING
    if not same and label.up_to ~= "" then
      open.flow_marks[#open.flow_marks + 1] = rendering.draw_text({
        text = { "lb.flow-up-to", label.up_to }, surface = surface, target = { x = label.x, y = label.y + 0.2 },
        color = UP_TO, scale = 0.75, alignment = "center", players = { player }, use_rich_text = true,
      })
      open.flow_mark_colors[#open.flow_marks] = UP_TO
    end
  end
end

-- A small bar at the top of the screen while the figures of a large design take a while after a change: it says how far along they are by how much
-- work the last figures took (it stays just short of full until they are done).
local PROGRESS = "lb-flow-progress"
local BAR_FROM = 400 -- parts: a smaller design is worked out in a moment, and its figures are only dimmed meanwhile

local function hide_progress(player)
  local frame = player and player.valid and player.gui.screen[PROGRESS]
  if frame then
    frame.destroy()
  end
end

local function show_progress(player, job, units, expected)
  -- (only for figures that follow a change in a large design, not for the regular check that they are still right)
  if not job.changed or (job.count or 0) < BAR_FROM then
    return
  end
  local frame = player.gui.screen[PROGRESS]
  if not frame then
    frame = player.gui.screen.add({ type = "frame", name = PROGRESS, direction = "vertical", caption = { "lb.flow-working" } })
    local width = player.display_resolution.width / (player.display_scale or 1)
    frame.location = { x = math.max(0, width / 2 - 150), y = 70 }
    local bar = frame.add({ type = "progressbar", name = "bar", value = 0 })
    bar.style.horizontally_stretchable = true
    bar.style.minimal_width = 280
  end
  frame.bar.value = expected and expected > 0 and math.min(0.97, units / expected) or math.min(0.97, job.yields / 600)
end

-- What is done with an answer (or a failure to find one).
local function conclude(player, open, surface, ok, result)
  if not ok or result.error then
    local reason = tostring(ok and result.error or result)
    if reason ~= open.flow_failed then
      log("linked-blueprints: flow failed: " .. reason)
    end
    open.flow_failed = reason
    result = { tiles = {}, ends = {} }
  end
  -- A figure that took many rounds to settle is not worth working out every second.
  open.flow_wait = game.tick + ((result.iterations or 0) > 60 and 3600 or 0)
  show(player, open, surface, result)
end

local function area_box(area)
  return { { area.left_top.x, area.left_top.y }, { area.right_bottom.x, area.right_bottom.y } }
end

local function stop_job(player_index, open)
  running[player_index] = nil
  if open then
    open.flow_job = nil
  end
  hide_progress(game.get_player(player_index))
end

-- At the end of each belt in the editing area: what arrives (white), what could arrive at most if nothing else took any (grey), and when
-- the belt is a dead end, that nothing does. Redrawn only when the figures change.
function lab.refresh_flow(player)
  local open = open_of(player)
  local surface, area = lab.editing_area(player)
  if not (open and surface) then
    return
  end
  -- Worked out again at once when something was built, removed or set differently, and otherwise only now and then; after a figure that took
  -- many rounds to settle, only after a while, unless something changed (then after half a second at the earliest).
  local count = surface.count_entities_filtered({ area = area_box(area) })
  -- The signature (what is turned, set or chosen) takes tens of milliseconds to read in a large design, and it was read four times a second: in a
  -- large design it is read every 1.5 seconds (a change of the number of parts is seen at once).
  local sign
  if (open.flow_count or 0) >= 400 and open.flow_signature and count == open.flow_count and game.tick < (open.flow_sign_at or 0) + 90 then
    sign = open.flow_signature
  else
    sign = signature(surface, area)
    open.flow_sign_at = game.tick
  end
  local changed = count ~= open.flow_count or sign ~= open.flow_signature
  if changed then
    -- (at once: the figures drawn are out of date from now until the new ones are worked out)
    set_stale(open, true)
  end
  -- In a large design the figures are worked out once the building has paused (reading it takes tenths of a second): they follow a change after
  -- a wait that grows with the number of parts, and not at all while the player keeps building.
  if changed and count >= 400 and not open.flow_job then
    local state = count .. ":" .. sign
    if open.flow_seen ~= state then
      open.flow_seen, open.flow_seen_at = state, game.tick
      return
    end
    if game.tick < open.flow_seen_at + math.floor(count / 8) then
      return
    end
  end
  if open.flow_job then
    -- (a job under way is dropped when the design changed, and goes on when it did not)
    if not changed then
      return
    end
    stop_job(player.index, open)
  end
  if changed then
    if game.tick < (open.flow_last or 0) + 30 then
      return
    end
  elseif game.tick < (open.flow_wait or 0) or game.tick < (open.flow_last or 0) + 1800 then
    return
  end
  open.flow_count, open.flow_signature, open.flow_last = count, sign, game.tick
  local slice = units_per_tick()
  if slice <= 0 then
    local ok, result = pcall(flow_graph.solve, surface, area_box(area), solve_options(player))
    conclude(player, open, surface, ok, result)
    return
  end
  -- The reading of the world and then the solving are done a slice a tick (lab.flow_step), from here on.
  open.flow_job = { slice = slice, yields = 0, reads = 0, count = count, signature = sign, changed = changed }
  running[player.index] = { job = open.flow_job }
end

-- Makes the reading of a job again (after a load): the same steps as were done, so that it gets to the same graph on every machine.
local function resume_reader(player, job, surface, area)
  local reader = flow_graph.reader(surface, area_box(area), solve_options(player))
  for _ = 1, job.reads do
    if reader.early or reader.step(job.slice) then
      break
    end
  end
  return reader
end

-- Makes the solving of a job (again, after a load): the same job, brought to where it was by as many slices as were done.
local function resume_job(player, job)
  local stage = perf.stages("starting the solving")
  local work = flow_core.job(job.graph, solve_options(player))
  stage("job")
  for _ = 1, job.yields do
    if work:run(job.slice) then
      break
    end
  end
  return { job = job, work = work }
end

-- The figures are worked out again at once (what is drawn over them changed, not the design).
function lab.flow_reset(player)
  local open = open_of(player)
  if open then
    open.flow_count, open.flow_key, open.flow_last = nil, nil, 0
  end
end

-- (for tests: as if the game had been saved and loaded, or joined late)
function lab.flow_forget_running()
  running = {}
end

-- One slice of every solving under way; the one that finishes shows its answer.
function lab.flow_step()
  -- (a bar left behind by an editing area that was closed, or a job that was dropped)
  if game.tick % 30 == 0 then
    for _, player in pairs(game.connected_players) do
      local open = shared.state_root().open[player.index]
      if player.gui.screen[PROGRESS] and not (open and open.flow_job) then
        hide_progress(player)
      end
    end
  end
  for index, open in pairs(shared.state_root().open or {}) do
    local job = open.flow_job
    local player = job and game.get_player(index)
    if job and player and player.valid and not job.graph then
      -- Reading the world into the graph, a piece a tick.
      local surface, area = lab.editing_area(player)
      local entry = running[index]
      if not (surface and area) then
        stop_job(index, open)
      else
        if not (entry and entry.job == job and entry.reader) then
          local made, reader = pcall(resume_reader, player, job, surface, area)
          entry = made and { job = job, reader = reader } or nil
          running[index] = entry
        end
        local reader = entry and entry.reader
        if not reader then
          stop_job(index, open) -- (the world changed under the replay)
        else
        local stepped, finished = true, reader.early ~= nil
        if not finished then
          stepped, finished = pcall(reader.step, job.slice)
          job.reads = job.reads + 1
        end
        if not stepped then
          -- (a part removed while the world was being read: the design changed, so the job is dropped and the next look starts again; anything
          -- else is a failure to report)
          local changed = surface.count_entities_filtered({ area = area_box(area) }) ~= job.count or signature(surface, area) ~= job.signature
          stop_job(index, open)
          if not changed then
            conclude(player, open, surface, false, finished)
          end
        elseif finished then
          -- (a design changed while it was read has a graph that does not fit: it is left, and the next look starts a new job)
          local unchanged = surface.count_entities_filtered({ area = area_box(area) }) == job.count and signature(surface, area) == job.signature
          stop_job(index, open)
          if unchanged then
            if reader.early then
              conclude(player, open, surface, true, reader.early)
            else
              open.flow_job = { graph = reader.built.graph, slice = job.slice, yields = 0, reads = job.reads, count = job.count, signature = job.signature }
              running[index] = { job = open.flow_job, built = reader.built }
            end
          end
        elseif job.reads % 10 == 0 then
          show_progress(player, { yields = job.reads, changed = job.changed, count = job.count }, job.reads, nil)
        end
        end
      end
    elseif job and player and player.valid then
      local entry = running[index]
      if not (entry and entry.job == job and entry.work) then
        local built = entry and entry.job == job and entry.built or nil
        entry = resume_job(player, job)
        entry.built = built
        running[index] = entry
      end
      local first = job.yields == 0 and perf.stages("first solving slice")
      local done_now = entry.work:run(job.slice)
      if first then
        first("slice")
      end
      if not done_now then
        job.yields = job.yields + 1
        if job.yields % 10 == 0 then
          show_progress(player, job, entry.work:units(), open.flow_last_units)
        end
      else
        open.flow_last_units = entry.work:units()
        open.flow_done = { tick = game.tick, yields = job.yields }
        local surface, area = lab.editing_area(player)
        stop_job(index, open)
        -- (a design changed since the job began has an answer that no longer fits: it is left, and the next look starts a new job)
        local unchanged = surface and area and surface.count_entities_filtered({ area = area_box(area) }) == job.count and signature(surface, area) == job.signature
        if unchanged then
          local built = entry.built
          if not built then
            built = flow_graph.prepare(surface, area_box(area), solve_options(player)).built
          end
          if built then
            conclude(player, open, surface, true, flow_graph.finish(built, entry.work.result))
          end
        end
      end
    end
  end
end

-- Takes the figures down (when the editing area closes).
function lab.clear_flow(open)
  for _, object in ipairs(open and open.flow_marks or {}) do
    if object.valid then
      object.destroy()
    end
  end
  if open then
    open.flow_marks, open.flow_key, open.flow_job = nil, nil, nil
  end
end
