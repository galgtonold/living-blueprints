-- Timing of what the mod does in a tick, for finding what makes the game stutter. Off in play (storage.lb.perf is not set): a handler then runs
-- as it is. When it is on (tools/perf_large.py switches it on), every handler logs how long it took ("linked-blueprints: perf NAME ... Duration:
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
    -- (and the tick, so that tools/perf_scale.py can add up what the mod did in each tick)
    log({ "", "linked-blueprints: perf ", name, " ", profiler, " mem ", string.format("%.1f", collectgarbage("count") - memory), " tick ",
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

-- Times the stages of a long operation one after the other: `local stage = perf.stages("committing")`, then `stage("capturing")` after each. Always
-- logged (the stages are few), which is how the slow ones are found.
function perf.stages(prefix)
  local profiler = helpers.create_profiler()
  return function(name)
    profiler.stop()
    log({ "", "linked-blueprints: ", prefix, ", ", name, ": ", profiler })
    profiler.reset()
  end
end

-- An error in a handler of the mod does not end the game (in multiplayer, for everyone): it is caught, written to the log with where it happened, and
-- told to the players once an hour for each handler; the game goes on, and so does the handler the next time it is called. The tests set
-- storage.lb.strict (see api.strict) so that an error stops them, as it would without this.
local REPORT_EVERY = 60 * 60 * 60
local function report_error(label, message)
  log({ "", "linked-blueprints: error in ", label, ": ", tostring(message) })
  storage.lb.errors = storage.lb.errors or {}
  local last = storage.lb.errors[label]
  storage.lb.errors[label] = { tick = game.tick, count = (last and last.count or 0) + 1, message = tostring(message):sub(1, 500) }
  if not last or game.tick - (last.tick or 0) >= REPORT_EVERY then
    game.print({ "lb.msg-internal-error", label }, { color = { r = 1, g = 0.5, b = 0.3 } })
  end
end

-- `timed` (on_tick, on_nth_tick): it does nothing while the mod rests after /lb-before-removal (storage.lb.dormant), which would otherwise make
-- the editing area's surface anew; `wakes` (the mod's window, shortcut and keys): it ends the rest.
local function guarded(label, fn, timed, wakes)
  return function(...)
    if storage.lb and storage.lb.dormant then
      if timed then
        return
      end
      if wakes then
        storage.lb.dormant = nil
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
