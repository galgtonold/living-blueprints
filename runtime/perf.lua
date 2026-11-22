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

-- `script`, with every handler registered through it timed.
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
    return bootstrap.on_event(event, perf.wrap(label, handler), ...)
  end
  function proxy.on_nth_tick(tick, handler)
    if type(handler) ~= "function" then
      return bootstrap.on_nth_tick(tick, handler)
    end
    return bootstrap.on_nth_tick(tick, perf.wrap("every " .. tostring(tick) .. " ticks", handler))
  end
  return setmetatable(proxy, { __index = bootstrap })
end

return perf
