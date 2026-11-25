"""An error in one of the mod's handlers does not end the game: it is caught, logged and told to the players, and the game goes on (the guard
in runtime/perf.lua). The tests run strict (an error stops them); here strict is switched off for a moment, one tick handler is made to fail,
and the game is watched.

Usage: python tools/guard_test.py (also in run_all.py)
"""
import sys

import integration_test as t
import player_test as pt

# (supply.tick is called by the mod's on_tick through its module table, so replacing it from the console makes the handler fail)
BREAK = ('/sc __linked-blueprints__ local supply = package.loaded["__linked-blueprints__/runtime/supply.lua"] '
         'supply.real_tick = supply.real_tick or supply.tick '
         'supply.tick = function() error("a test error") end')
MEND = ('/sc __linked-blueprints__ local supply = package.loaded["__linked-blueprints__/runtime/supply.lua"] '
        'if supply.real_tick then supply.tick = supply.real_tick supply.real_tick = nil end')


def main() -> int:
    with pt.joined_game() as game:
        game.call("strict", False)
        start = int(game.run("rcon.print(tostring(game.tick))").strip())
        try:
            game.rcon.command(BREAK)
            game.wait_ticks(120)
        finally:
            game.rcon.command(MEND)
        state = game.call("strict", True)
        now = int(game.run("rcon.print(tostring(game.tick))").strip())
        t.check("with a handler failing every tick, the game goes on", now >= start + 120, (start, now))
        # (each piece of the tick handler is guarded on its own: the error is counted for that piece, and the pieces after it still ran)
        errors = state.get("errors") or {}
        caught = errors.get("supply.tick") or {}
        t.check("the errors are caught and counted for that piece of the handler", caught.get("count", 0) >= 100
                and "a test error" in caught.get("message", ""), errors)
        t.check("the rest of the tick handler went on (no error for the handler as a whole)", "event on_tick" not in errors, errors)
        game.wait_ticks(30)
        t.check("mended, the handler runs again without errors",
                (game.call("strict", True).get("errors") or {}).get("supply.tick", {}).get("count") == caught.get("count"))
    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
