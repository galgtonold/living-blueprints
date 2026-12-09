"""An error in one of the mod's handlers does not end the game: it is caught, logged and told to the players, and the game goes on (the guard
in runtime/base/perf.lua). The tests run strict (an error stops them); here strict is switched off for a moment, one tick handler is made to fail,
and the game is watched.

Usage: python tools/tests/guard_test.py (also in run_all.py)
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import sys

import integration_test as t
import player_test as pt

# (supply.tick is called by the mod's on_tick through its module table, so replacing it from the console makes the handler fail)
BREAK = ('/sc __living-blueprints__ local supply = package.loaded["__living-blueprints__/runtime/parts/supply.lua"] '
         'supply.real_tick = supply.real_tick or supply.tick '
         'supply.tick = function() error("a test error") end')
MEND = ('/sc __living-blueprints__ local supply = package.loaded["__living-blueprints__/runtime/parts/supply.lua"] '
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

        # (a bug report: the words of an item asked for before the mods changed came after the kept words were let go, and the answer failed)
        late = game.rcon.command(
            '/c __living-blueprints__ local library = package.loaded["__living-blueprints__/runtime/library/library.lua"] '
            'storage.lb.translating = storage.lb.translating or {} storage.lb.translating[987654] = "item/iron-plate" storage.lb.translations = nil '
            'local ok, err = pcall(library.translated, { id = 987654, translated = true, result = "Iron plate", player_index = 1 }) '
            'rcon.print(tostring(ok) .. " " .. tostring(storage.lb.translations and storage.lb.translations["item/iron-plate"]) .. " " .. tostring(err))').strip()
        t.check("an item's words that come after the kept words were let go are kept again, no error", late.startswith("true Iron plate"), late)
    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
