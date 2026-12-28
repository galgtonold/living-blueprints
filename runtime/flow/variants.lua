-- The figures of a placement whose values differ from its design's defaults (red belts and steel furnaces instead of yellow and stone): the design is
-- built with those values on a surface no one sees, its figures are worked out as in the editing area, and the account is kept for those values.
--
-- Nothing of it happens when a design is placed or its values are changed: that only notes the values as wanted. The work is a job in the
-- background, one for the whole game, that does a small and fixed amount each tick (a few parts built, a slice of the reading and the solving), and
-- waits while an editing area works out its own figures. The amounts are counted, not timed, so that every machine of a multiplayer game takes the
-- same steps; what is not in the save (the reading and the solving under way) is made again on a machine that joined in the middle by going
-- through the same number of steps, as the editing area's figures do (see lab/flow.lua).
--
-- The copy stands still while it is there (its supplies are not served, so nothing reaches its machines) and is taken down when the figures are in.
local library = require("runtime.library.library")
local expand = require("core.expand")
local params = require("core.params")
local world = require("runtime.placements.world")
local flow_graph = require("runtime.flow.flow_graph")
local flow_core = require("core.flow")
local supply = require("runtime.parts.supply")
local perf = require("runtime.base.perf")

local variants = {}

local SURFACE = "lb-variants"
-- What is done in one tick, at most.
local BUILD_PER_TICK = 6
local CLEAR_PER_TICK = 80
local TESTS_PER_TICK = 10
local WIRES_PER_TICK = 30
-- (about a node handled once each: a pass over the graph costs as many as it has nodes, so this is a few passes of a large one)
local UNITS_PER_TICK = 300
-- (the reading: about as many belt tiles or machines a tick)
local READ_UNITS = 15
-- (the collection of garbage moved on so much a solving tick, in KB)
local GC_STEP_KB = 64
-- How often the placements are looked through for values whose figures are missing, in ticks.
local SCAN_TICKS = 300
-- How many sets of values are kept (the oldest go first).
local KEEP = 200

-- The editing area's functions (the figures, the test parts, the force), handed over by control.lua: lab.lua cannot be required here (it requires
-- placements/map.lua, which requires this).
local lab, lab_shared

function variants.connect(lab_module, shared_module)
  lab, lab_shared = lab_module, shared_module
end

local function root()
  storage.lb.variants = storage.lb.variants or { results = {}, order = {}, wanted = {}, queue = {} }
  return storage.lb.variants
end

-- (the reading and the solving under way: not saved, made again from the counts in the save)
local running = nil

local function surface()
  local existing = game.surfaces[SURFACE]
  if existing then
    return existing
  end
  -- (the same ground as the editing area's: only its floor, laid by the map generation)
  local created = game.create_surface(SURFACE, {
    default_enable_all_autoplace_controls = false,
    autoplace_settings = {
      entity = { treat_missing_as_default = false, settings = {} },
      tile = { treat_missing_as_default = false, settings = { ["lb-floor-1"] = {}, ["lb-floor-2"] = {} } },
    },
    property_expression_names = { lb_lab_floor = "1" },
    water = "none",
    seed = 1,
  })
  pcall(function()
    created.show_clouds = false
    created.always_day = true
  end)
  if lab_shared and lab_shared.hide_from_surface_list then
    lab_shared.hide_from_surface_list(created)
  end
  return created
end

-- The values that matter, in one text: "" for the defaults.
local function values_text(definition, overrides, definitions)
  local clean = params.sanitize(definition, overrides or {}, definitions) or {}
  local ids = {}
  for id in pairs(clean) do
    ids[#ids + 1] = id
  end
  table.sort(ids)
  local parts = {}
  for _, id in ipairs(ids) do
    local value = clean[id]
    -- (a value that is a table is written out: its address would differ from one machine to the next)
    parts[#parts + 1] = id .. "=" .. (type(value) == "table" and serpent.line(value, { comment = false, sortkeys = true }) or tostring(value))
  end
  return table.concat(parts, ";"), clean
end

-- How often research that changes the figures was done (or taken back) in the game: figures worked out before it are worked out again, in the
-- background (see control.lua, on_research_finished; and lab_flow.flow_summary, which notes it with the figures).
function variants.research_count()
  return storage.lb.research_epoch or 0
end

-- Whether the figures of a design's defaults were worked out with research the game has since gone beyond (steel plate productivity, say).
local function outdated(base)
  return base ~= nil and (base.research or 0) ~= variants.research_count()
end

-- The key of a placement's figures: the design, its version, the figures of its defaults they go with, the research, and the values. nil for a
-- placement that has the defaults, while the design's own figures hold (they are its figures).
local function key_of(definitions, definition_id, overrides)
  local definition = definitions[definition_id]
  if not definition then
    return nil
  end
  local text, clean = values_text(definition, overrides, definitions)
  local base = storage.lb.summaries and storage.lb.summaries[definition_id]
  if text == "" and not outdated(base) then
    return nil
  end
  return definition_id .. "|" .. tostring(definition.version or 0) .. "|" .. tostring(base and base.tick or 0) .. "|r" .. variants.research_count()
    .. "|" .. text, clean
end

-- Notes a placement's values as wanted (at the front, `soon`: it is being looked at). Cheap: no figures are worked out here.
function variants.want(instance, soon)
  if not (instance and instance.definition) then
    return nil
  end
  local definitions = library.peek_all()
  local key, clean = key_of(definitions, instance.definition, instance.params)
  if not key then
    return nil
  end
  local state = root()
  -- (values whose figures could not be worked out are not tried again: the design's are shown for them)
  if state.results[key] or (state.failed and state.failed[key]) or (state.job and state.job.key == key) then
    return key
  end
  if not state.wanted[key] then
    state.wanted[key] = { definition = instance.definition, params = clean }
    if soon then
      table.insert(state.queue, 1, key)
    else
      state.queue[#state.queue + 1] = key
    end
  elseif soon then
    for index, queued in ipairs(state.queue) do
      if queued == key then
        table.remove(state.queue, index)
        break
      end
    end
    table.insert(state.queue, 1, key)
  end
  return key
end

-- The account of a placement: (summary, kind) with kind "own" (the design's figures: it has the defaults), "values" (worked out for its values), or
-- "defaults" (its values' figures are not there yet: the design's are shown, and its own are on the way). The summary is nil when there is none.
function variants.summary_for(instance)
  local base = storage.lb.summaries and storage.lb.summaries[instance.definition]
  local definitions = library.peek_all()
  local key = key_of(definitions, instance.definition, instance.params)
  if not key then
    return base, "own"
  end
  local found = root().results[key]
  if found then
    return found, "values"
  end
  -- (with no figures of the design at all there is nothing to begin from: the design is to be opened once)
  if base then
    variants.want(instance, true)
  end
  -- ("research": the design's own figures, from before research the game has done since; the new ones are on the way)
  return base, (instance.params and next(instance.params)) and "defaults" or (outdated(base) and "research" or "defaults")
end

-- Looks through the placements now and then for values whose figures are missing (placed, or values changed, since).
function variants.scan(tick)
  if tick % SCAN_TICKS ~= 0 then
    return
  end
  -- (once research has gone on, what was queued and worked out under the research before is dropped: those figures are not shown again)
  local state = root()
  local epoch = variants.research_count()
  if state.epoch ~= epoch then
    state.epoch = epoch
    local current = "|r" .. epoch .. "|"
    local kept_queue = {}
    for _, key in ipairs(state.queue) do
      if key:find(current, 1, true) then
        kept_queue[#kept_queue + 1] = key
      else
        state.wanted[key] = nil
      end
    end
    state.queue = kept_queue
    for key in pairs(state.results) do
      if not key:find(current, 1, true) then
        state.results[key] = nil
      end
    end
  end
  local registry = storage.lb.instances
  if not registry then
    return
  end
  local definitions
  local noted = 0
  for _, instance in pairs(registry) do
    local base = storage.lb.summaries and storage.lb.summaries[instance.definition]
    if base and ((instance.params and next(instance.params)) or outdated(base)) then
      definitions = definitions or library.peek_all()
      local key = key_of(definitions, instance.definition, instance.params)
      if key and not root().results[key] and not root().wanted[key] and not (root().job and root().job.key == key) then
        variants.want(instance)
        noted = noted + 1
        -- (a few at a time: the rest the next time)
        if noted >= 8 then
          return
        end
      end
    end
  end
end

-- Whether the editing area is busy with its own figures or with opening a design: the job then waits, so the two never add up in one tick.
local function editor_busy()
  if not lab_shared then
    return false
  end
  for _, open in pairs(lab_shared.state_root().open or {}) do
    if open.flow_job then
      return true
    end
  end
  local opening = storage.lb.lab and storage.lb.lab.opening
  return opening ~= nil and next(opening) ~= nil
end

local function area_box(area)
  return { { area.left_top.x, area.left_top.y }, { area.right_bottom.x, area.right_bottom.y } }
end

local function solve_options()
  local setting = settings.global["lb-flow-max-belts"]
  local belts = (storage.lb and storage.lb.flow_max_belts_override) or (setting and setting.value) or 500
  -- (no cache of the parts' answers, as the editing area has: its key is a copy of each part in text, and making it held the ticks up longer
  -- than the solving it saved)
  return { work = 100000, max_nodes = 6 * belts }
end

-- Begins the job for the first wanted values: the parts to build, in a fixed order, and where.
local function begin(state)
  while #state.queue > 0 do
    local key = table.remove(state.queue, 1)
    local wanted = state.wanted[key]
    state.wanted[key] = nil
    local definitions = library.peek_all()
    local definition = wanted and definitions[wanted.definition]
    -- (a key that is no longer what its placement's values give, the design or the research having moved on since it was queued, is dropped: its
    -- figures would be worked out for nothing)
    local current = definition and key_of(definitions, wanted.definition, wanted.params)
    if current ~= key then
      definition = nil
    end
    if definition and not state.results[key] then
      local ok, elements = pcall(expand.local_elements, definitions, wanted.definition, wanted.params)
      if ok then
        -- (in the order the expansion gives them, which is the same on every machine; the list is in the save once made)
        local list, states = {}, {}
        local left, top, right, bottom = 0, 0, 0, 0
        for id, element in pairs(elements) do
          list[#list + 1] = { id = id, state = element }
          states[id] = element
          left, top = math.min(left, element.position.x), math.min(top, element.position.y)
          right, bottom = math.max(right, element.position.x), math.max(bottom, element.position.y)
        end
        -- (the test parts where they stand for these values: beside the end of a repeat they move with its count, see expand.local_tests)
        local okt, placed_tests = pcall(expand.local_tests, definitions, wanted.definition, wanted.params)
        placed_tests = okt and placed_tests or definition.tests or {}
        for _, part in ipairs(placed_tests) do
          left, top = math.min(left, part.x), math.min(top, part.y)
          right, bottom = math.max(right, part.x), math.max(bottom, part.y)
        end
        local area = { left_top = { x = math.floor(left) - 8, y = math.floor(top) - 8 }, right_bottom = { x = math.ceil(right) + 8, y = math.ceil(bottom) + 8 } }
        local chunks = {}
        for cx = math.floor(area.left_top.x / 32) - 1, math.floor(area.right_bottom.x / 32) + 1 do
          for cy = math.floor(area.left_top.y / 32) - 1, math.floor(area.right_bottom.y / 32) + 1 do
            chunks[#chunks + 1] = { cx, cy }
          end
        end
        local tests = {}
        for index, part in ipairs(placed_tests) do
          tests[index] = part
        end
        state.job = { key = key, tests = tests, version = definition.version or 0, definition = wanted.definition, params = wanted.params, stage = "clear", index = 1, elements = list, states = states,
          area = area, chunks = chunks, reads = 0, yields = 0, started = game.tick }
        return state.job
      end
    end
  end
  return nil
end

-- Takes down what stands on the surface of the copies (a few a tick). Returns whether it is clear.
local function clear_step(target)
  local found = target.find_entities_filtered({ limit = CLEAR_PER_TICK })
  for _, entity in ipairs(found) do
    if entity.valid then
      if supply.is_supply(entity.name) or supply.is_pipe(entity.name) then
        supply.forget(entity)
      end
      entity.destroy({ raise_destroy = false })
    end
  end
  return #found < CLEAR_PER_TICK
end

-- The reading and the solving of the job, made again (after a load, or on a machine that joined) by going through as many steps as were taken.
local function resume(job, target)
  local reader = flow_graph.reader(target, area_box(job.area), solve_options())
  local reads = 0
  while reads < job.reads and not reader.early do
    reads = reads + 1
    if reader.step(READ_UNITS, UNITS_PER_TICK) then
      break
    end
  end
  local entry = { key = job.key, reader = reader }
  if (job.stage == "solve" or job.stage == "finish") and reader.built then
    entry.work = flow_core.job(reader.built.graph, solve_options())
    for _ = 1, job.yields do
      if entry.work:run(UNITS_PER_TICK) then
        break
      end
    end
  end
  return entry
end

-- The keys some placement wants now: their figures are never dropped to make room (a placement whose figures went would want them again at once,
-- and with more placements of other values than are kept the job would work the same figures out again and again without end).
local function live_keys()
  local live = {}
  local registry = storage.lb.instances
  if not registry then
    return live
  end
  local definitions = library.peek_all()
  for _, instance in pairs(registry) do
    if instance.definition then
      local key = key_of(definitions, instance.definition, instance.params)
      if key then
        live[key] = true
      end
    end
  end
  return live
end

local function remember(state, key, summary)
  state.results[key] = summary
  state.order[#state.order + 1] = key
  if #state.order <= KEEP then
    return
  end
  -- (the oldest go first, but only those no placement wants: past the limit when every one kept is wanted)
  local live = live_keys()
  live[key] = true
  local kept = {}
  local extra = #state.order - KEEP
  for _, old in ipairs(state.order) do
    if extra > 0 and not live[old] then
      state.results[old] = nil
      extra = extra - 1
    else
      kept[#kept + 1] = old
    end
  end
  state.order = kept
end

local function finish(state, job, target, result)
  return perf.measure("variants.finish", function()
  local ok_power, power = perf.try("power figures", lab.power_figures, target, job.area, result.machines)
  power = ok_power and power or { groups = {}, generators = {} }
  local ok, summary = perf.try("flow summary", lab.flow_summary, target, job.area, result, power)
  if ok and summary then
    summary.values = true
    remember(state, job.key, summary)
  end
  job.stage, job.done = "clear", true
  running = nil
  end)
end

-- The job could not work the figures out (a part it could not read): the values are noted so they are not tried again, and the copy is taken down.
local function failed(state, job)
  state.failed = state.failed or {}
  state.failed[job.key] = true
  job.stage, job.done, running = "clear", true, nil
end

-- One tick of the job: a small, fixed amount of work.
local function step()
  local state = root()
  local job = state.job
  if not job then
    if #state.queue == 0 then
      return
    end
    if editor_busy() then
      return
    end
    job = begin(state)
    if not job then
      return
    end
  end
  if job.stage ~= "clear" and editor_busy() then
    return
  end
  -- (the job reads the design as it is stored: changed or gone in the meantime, the job is dropped, and the placement asks again later)
  local definition = library.peek(job.definition)
  if not job.done and (not definition or (definition.version or 0) ~= job.version) then
    job.stage, job.done, running = "clear", true, nil
  end
  local target = surface()
  if job.stage == "clear" then
    if clear_step(target) then
      if job.done then
        state.job = nil
      else
        job.stage = "ground"
      end
    end
  elseif job.stage == "ground" then
    -- The ground under the copy is asked for, and the game makes it in the background as it does for the map a player explores (made at once, a
    -- chunk held a tick up for twenty milliseconds); once made it stays, so this is waited for only the first time.
    if not job.requested then
      for _, chunk in ipairs(job.chunks) do
        if not target.is_chunk_generated({ chunk[1], chunk[2] }) then
          target.request_to_generate_chunks({ x = chunk[1] * 32 + 16, y = chunk[2] * 32 + 16 }, 0)
        end
      end
      job.requested = true
    end
    local ready = true
    for _, chunk in ipairs(job.chunks) do
      if not target.is_chunk_generated({ chunk[1], chunk[2] }) then
        ready = false
        break
      end
    end
    if ready then
      job.stage, job.index = "build", 1
    end
  elseif job.stage == "build" then
    local force = lab_shared.editor_force()
    local last = math.min(#job.elements, job.index + BUILD_PER_TICK - 1)
    -- (the copy's machines are not switched off: the figures take a machine switched off for one that does not work; nothing of it runs anyway,
    -- as its supplies are never served)
    for number = job.index, last do
      world.build_quietly(target, force, job.elements[number].state)
    end
    job.index = last + 1
    if job.index > #job.elements then
      job.stage, job.index = "tests", 1
    end
  elseif job.stage == "tests" then
    -- The design's test parts (its supplies, drains and power), a few a tick.
    local force = lab_shared.editor_force()
    local tests = job.tests or {}
    local last = math.min(#tests, job.index + TESTS_PER_TICK - 1)
    for number = job.index, last do
      local entity = lab_shared.make_test_part(target, force, { x = 0, y = 0 }, tests[number])
      if entity and entity.valid and (supply.is_supply(entity.name) or supply.is_pipe(entity.name)) then
        supply.idle(entity)
      end
    end
    job.index = last + 1
    if job.index > #tests then
      local ok, wires = pcall(expand.local_wires, library.peek_all(), job.definition, job.params)
      job.wires = ok and wires or {}
      job.stage, job.index = "wires", 1
    end
  elseif job.stage == "wires" then
    -- Its wires (the poles' too: what is powered is worked out by them), a few a tick.
    local batch = {}
    local last = math.min(#job.wires, job.index + WIRES_PER_TICK - 1)
    local states = {}
    for number = job.index, last do
      local wire = job.wires[number]
      batch[#batch + 1] = wire
      states[wire.a] = states[wire.a] or (job.states and job.states[wire.a])
      states[wire.b] = states[wire.b] or (job.states and job.states[wire.b])
    end
    pcall(world.connect_wires, target, lab_shared.editor_force(), batch, states)
    job.index = last + 1
    if job.index > #job.wires then
      job.wires, job.states = nil, nil
      job.stage, job.reads = "read", 0
    end
  elseif job.stage == "read" or job.stage == "start" or job.stage == "solve" or job.stage == "finish" then
    if not (running and running.key == job.key) then
      running = resume(job, target)
    end
    if job.stage == "read" then
      local reader = running.reader
      local finished = reader.early ~= nil
      if not finished then
        local ok, done = pcall(reader.step, READ_UNITS, UNITS_PER_TICK)
        job.reads = job.reads + 1
        if not ok then
          -- (it could not be read: the figures stay those of the defaults)
          failed(state, job)
          return
        end
        finished = done
      end
      if finished then
        if reader.early then
          finish(state, job, target, reader.early)
        else
          -- (the solving is set up on a tick of its own: setting it up takes as long as a slice of it)
          job.stage, job.yields = "start", 0
        end
      end
    elseif job.stage == "start" then
      local ok, work = pcall(flow_core.job, running.reader.built.graph, solve_options())
      if not ok then
        failed(state, job)
        return
      end
      running.work = work
      job.stage = "solve"
    elseif job.stage == "solve" then
      local ok, done = perf.measure("solving variants", pcall, running.work.run, running.work, UNITS_PER_TICK)
      -- (and the collection of garbage moved on a little, as for the editing area's figures: see lab/flow.lua. A small step: this work is small, and
      -- a step of a megabyte a tick ended a cycle of the collection every few ticks, whose last part cannot be split and took up to 9 ms with a large
      -- library. Each timed on its own, when timing is on)
      perf.measure("gc variants", collectgarbage, "step", GC_STEP_KB)
      if not ok then
        failed(state, job)
        return
      end
      job.yields = job.yields + 1
      if done then
        -- (and the account is made on the next tick: it reads the whole copy)
        job.stage = "finish"
      end
    elseif not running.result then
      -- (the answer put on the belts and machines on one tick, the account made of it on the next: each reads the whole copy)
      local finished_ok, result = pcall(flow_graph.finish, running.reader.built, running.work.result, true)
      if finished_ok and result then
        running.result = result
      else
        failed(state, job)
      end
    else
      finish(state, job, target, running.result)
    end
  end
end

function variants.tick(tick)
  if not storage.lb then
    return
  end
  -- (timed by its stage, when timing is on: which of them holds a tick up)
  local job = storage.lb.variants and storage.lb.variants.job
  local label = job and job.stage or "idle"
  if storage.lb.perf and job and job.stage == "read" and running and running.reader and running.reader.phase then
    label = label .. "_" .. running.reader.phase():gsub(" ", "_")
  elseif storage.lb.perf and job and job.stage == "solve" and job.yields == 0 then
    label = "solve_first"
  end
  perf.measure("variants.step " .. label, step)
  variants.scan(tick)
end

-- (for tests: as if the game had been saved and loaded, or joined late)
function variants.forget_running()
  running = nil
end

-- (for tests) what the job is doing, and what is kept.
function variants.status()
  local state = root()
  local count = 0
  for _ in pairs(state.results) do
    count = count + 1
  end
  return { stage = state.job and state.job.stage or "", queued = #state.queue, results = count,
    standing = game.surfaces[SURFACE] and game.surfaces[SURFACE].count_entities_filtered({}) or 0 }
end

-- (for tests) everything kept is forgotten.
function variants.reset()
  storage.lb.variants = nil
  running = nil
end

return variants
