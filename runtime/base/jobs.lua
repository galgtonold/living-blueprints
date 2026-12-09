-- The work that is done a little each tick for a player, with a bar that says how far along it is: opening a blueprint to edit (lab/open.lua),
-- saving it (lab/commit.lua) and wiring it up (parts/wire.lua). Each keeps its records in storage, one per player (`ctx`, started with `async`); this
-- is the loop they share.
local progress = require("runtime.gui.progress")
local perf = require("runtime.base.perf")

local jobs = {}

-- Moves every job of `records` (player index -> ctx) on by a step. `spec`:
--   label     the name its errors are recorded under (see perf.step)
--   title     the locale key of the bar's text, with the stage's words as its parameter
--   first     the words of the first stage, shown for a tick before the first, long step (so the bar is on the screen while the game works)
--   step      function(player, ctx) -> nil while it goes on, else the result (a table) for the caller
--   progress  function(ctx) -> fraction, stage words
--   abort     function(index): drops the job of a player who left (or whose step failed); by default its record is dropped
-- Returns the results of the jobs that ended, each with its player, or nil.
function jobs.run(records, spec)
  if not records or next(records) == nil then
    return nil
  end
  local function abort(index)
    if spec.abort then
      spec.abort(index)
    else
      records[index] = nil
    end
  end
  local ended
  for index, ctx in pairs(records) do
    local player = ctx.async and game.get_player(index)
    if player and player.valid then
      if not player.connected and not storage.lb.keep_editor_sessions then
        abort(index)
      elseif not ctx.shown then
        ctx.shown = true
        progress.show(player, { spec.title, spec.first }, 0)
      else
        -- (a step that fails ends its own job, not the others': it would fail again every tick)
        local done = perf.step(spec.label, function()
          return { result = spec.step(player, ctx) }
        end)
        if not done then
          progress.hide(player)
          abort(index)
        elseif done.result then
          progress.hide(player)
          done.result.player = player
          ended = ended or {}
          ended[#ended + 1] = done.result
        else
          local fraction, what = spec.progress(ctx)
          progress.show(player, { spec.title, what }, fraction)
        end
      end
    end
  end
  return ended
end

return jobs
