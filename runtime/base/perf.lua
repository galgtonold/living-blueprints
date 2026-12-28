-- Timing of what the mod does in a tick, for finding what makes the game stutter. Off in play (storage.lb.perf is not set): a handler then runs
-- as it is. When it is on (tools/tests/perf_large.py switches it on), every handler logs how long it took ("living-blueprints: perf NAME ... Duration:
-- X ms") and the tool reads the log.
local perf = {}

local function enabled()
  return storage.lb ~= nil and storage.lb.perf == true
end

-- A function that does what `fn` does and logs its time under `name` when profiling is on.
function perf.wrap(name, fn)
  return function(...)
    if not enabled() then
      return fn(...)
    end
    -- (with how much the Lua memory grew in it, in KB: what it made, less what the collection of garbage freed while it ran, which then is a large
    -- fall; the collection runs in whichever handler makes enough, and its time counts there)
    local memory = collectgarbage("count")
    local profiler = helpers.create_profiler()
    -- (every value it returns, as without timing: a timed run behaves as the game does)
    local results = table.pack(fn(...))
    profiler.stop()
    -- (and the tick, so that tools/tests/perf_scale.py can add up what the mod did in each tick)
    log({ "", "living-blueprints: perf ", name, " ", profiler, " mem ", string.format("%.1f", collectgarbage("count") - memory), " tick ",
      game and game.tick or -1 })
    return table.unpack(results, 1, results.n)
  end
end

-- Times one piece of work inside a handler.
function perf.measure(name, fn, ...)
  -- (with timing off, as in play, the work is called as it is: no function made for it each time, every value it returns returned)
  if not enabled() then
    return fn(...)
  end
  return perf.wrap(name, fn)(...)
end

-- Times the stages of a long operation one after the other: `local stage = perf.stages("committing")`, then `stage("capturing")` after each.
-- Logged only while profiling is on (/lb-profile): some run for every placement checked, and the log would grow by lines a second.
local function quiet() end
function perf.stages(prefix)
  if not enabled() then
    return quiet
  end
  local profiler = helpers.create_profiler()
  return function(name)
    profiler.stop()
    log({ "", "living-blueprints: ", prefix, ", ", name, ": ", profiler })
    profiler.reset()
  end
end

-- An error in a handler of the mod does not end the game (in multiplayer, for everyone): it is caught, written to the log with where it happened, and
-- told to the players once an hour for each handler; the game goes on, and so does the handler the next time it is called. The tests set
-- storage.lb.strict (see api.strict) so that an error stops them, as it would without this.
local REPORT_EVERY = 60 * 60 * 60
local function report_error(label, message)
  log({ "", "living-blueprints: error in ", label, ": ", tostring(message) })
  storage.lb.errors = storage.lb.errors or {}
  local last = storage.lb.errors[label]
  storage.lb.errors[label] = { tick = game.tick, count = (last and last.count or 0) + 1, message = tostring(message):sub(1, 500) }
  if not last or game.tick - (last.tick or 0) >= REPORT_EVERY then
    game.print({ "lb.msg-internal-error", label }, { color = { r = 1, g = 0.5, b = 0.3 } })
  end
end

-- One stage of a handler that does several things, guarded on its own (see guarded): when it fails, the stages after it still run. Its
-- results, or nothing when it failed.
function perf.step(label, fn, ...)
  if not storage.lb or storage.lb.strict then
    return perf.measure(label, fn, ...)
  end
  local results = table.pack(xpcall(perf.measure, debug.traceback, label, fn, ...))
  if results[1] then
    return table.unpack(results, 2, results.n)
  end
  report_error(label, results[2])
end

-- As pcall, for the mod's own code where a failure leaves out one piece and the rest goes on (a figure, a guess, a name): the error is written to
-- the log and recorded as perf.step's are (the tests' strict mode raises it), but not told to the players. Gives true and the results, or false
-- and the message.
function perf.try(label, fn, ...)
  if not storage.lb or storage.lb.strict then
    return true, fn(...)
  end
  local results = table.pack(xpcall(fn, debug.traceback, ...))
  if results[1] then
    return table.unpack(results, 1, results.n)
  end
  log({ "", "living-blueprints: error in ", label, ": ", tostring(results[2]) })
  storage.lb.errors = storage.lb.errors or {}
  local last = storage.lb.errors[label]
  storage.lb.errors[label] = { tick = game.tick, count = (last and last.count or 0) + 1, message = tostring(results[2]):sub(1, 500) }
  return false, results[2]
end

-- What wakes the mod from its rest after /lb-before-removal (see guarded): its own window and shortcut, and a click or change on one of its own
-- elements. Not any click in the world or any key (Escape, the map click, which every press of the mouse button raises): those came while the
-- admin saved the game to remove the mod, and woke it again.
local WAKING = { ["lb-toggle-window"] = true }
local function wakes_up(event)
  if type(event) ~= "table" then
    return false
  end
  if event.input_name then
    return WAKING[event.input_name] == true
  end
  if event.prototype_name then
    return event.prototype_name == "lb-window"
  end
  local element = event.element
  return element ~= nil and element.valid and element.name:sub(1, 3) == "lb-"
end

-- `timed` (on_tick, on_nth_tick): it does nothing while the mod rests after /lb-before-removal (storage.lb.dormant), which would otherwise make
-- the editing area's surface anew; `wakes` (the mod's window, shortcut and keys): those that use the mod end the rest (see wakes_up); while it
-- rests, the others do nothing either.
local function guarded(label, fn, timed, wakes)
  return function(...)
    if storage.lb and storage.lb.dormant then
      if timed then
        return
      end
      if wakes and wakes_up(...) then
        storage.lb.dormant = nil
      else
        return
      end
    end
    if not storage.lb or storage.lb.strict then
      return fn(...)
    end
    local results = table.pack(xpcall(fn, debug.traceback, ...))
    if results[1] then
      return table.unpack(results, 2, results.n)
    end
    report_error(label, results[2])
  end
end

-- `script`, with every handler registered through it timed, and guarded (see guarded).
function perf.timed(bootstrap)
  local proxy = {}
  function proxy.on_event(event, handler, ...)
    if type(handler) ~= "function" then
      return bootstrap.on_event(event, handler, ...)
    end
    local label = type(event) == "table" and "events" or ("event " .. tostring(event))
    if type(event) == "number" then
      for name, id in pairs(defines.events) do
        if id == event then
          label = "event " .. name
        end
      end
    end
    -- (what a player does with the mod: its GUI, its shortcut, its keys, which are events named by a string)
    local wakes = type(event) == "string" or label:find("on_gui_", 1, true) ~= nil or label:find("on_lua_shortcut", 1, true) ~= nil
    return bootstrap.on_event(event, guarded(label, perf.wrap(label, handler), event == defines.events.on_tick, wakes), ...)
  end
  function proxy.on_nth_tick(tick, handler)
    if type(handler) ~= "function" then
      return bootstrap.on_nth_tick(tick, handler)
    end
    local label = "every " .. tostring(tick) .. " ticks"
    return bootstrap.on_nth_tick(tick, guarded(label, perf.wrap(label, handler), true))
  end
  return setmetatable(proxy, { __index = bootstrap })
end

return perf
