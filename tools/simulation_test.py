"""The tips-and-tricks simulation of the mod (simulations/linked-copies.lua), run in an ordinary test game: what only a simulation has (its camera,
its cursor, its test player) is stood in for, the rest (the mod's remote interface, the buildings, the story's steps) is the real thing.

Checks that the scene sets up three copies of the block, that adding the chest to the blueprint plans it in every copy and builds them, and that
taking it out again removes them, and that it loops.

Usage: python tools/simulation_test.py
"""
import os
import pathlib
import sys

os.environ.setdefault("LB_INSTANCE", "t")

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parent.parent
STORY = t.FACTORIO.parent.parent.parent / "data" / "core" / "lualib" / "story.lua"
SCENE = ROOT / "simulations" / "linked-copies.lua"


def lua_string(text: str) -> str:
    return "[==[" + text + "]==]"


def run(game) -> None:
    # (the chunks are sent in pieces: a console command has a length limit)
    game.run("storage.sim_chunks = {}")
    for name, text in (("story", STORY.read_text(encoding="utf-8")), ("scene", SCENE.read_text(encoding="utf-8"))):
        text = text.replace('require("__core__/lualib/story")', "")
        for start in range(0, len(text), 3000):
            game.run("storage.sim_chunks[#storage.sim_chunks + 1] = { %s, %s }" % (lua_string(name), lua_string(text[start:start + 3000])))
    loaded = game.run(
        "local texts, order = {}, {} for _, c in ipairs(storage.sim_chunks) do if not texts[c[1]] then texts[c[1]] = {} order[#order + 1] = c[1] end "
        "table.insert(texts[c[1]], c[2]) end "
        # (what only a simulation has: a camera and a cursor that do nothing here, and the test player is a stand-in that can be moved)
        "local stand_in = { teleport = function() end, position = { x = 0, y = 0 }, clear_cursor = function() end, input_method = 0 } "
        "local simulation = setmetatable({ create_test_player = function() return stand_in end, move_cursor = function() return true end, "
        "  control_press = function() end }, { __newindex = function() end }) "
        "local fake_game = setmetatable({ simulation = simulation }, { __index = function(_, key) return game[key] end }) "
        "local env = setmetatable({ game = fake_game, require = function() end }, { __index = _G }) "
        "for _, name in ipairs(order) do local chunk, err = load(table.concat(texts[name]), name, 't', env) "
        "  if not chunk then rcon.print('LOAD ' .. err) return end local ok, run_err = pcall(chunk) if not ok then rcon.print('RUN ' .. tostring(run_err)) return end end "
        "rcon.print('ok')").strip()
    t.check("the scene's script loads and runs", loaded == "ok", loaded)


def count(game, what: str) -> int:
    return int(game.run("rcon.print(tostring(%s))" % what).strip() or -1)


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        # (a joined player keeps the game running: a server with nobody in it is paused)
        pt.start_client()
        pt.wait_for_player(game)
        run(game)
        chests = "#game.surfaces[1].find_entities_filtered{name = 'iron-chest'}"
        ghosts = "#game.surfaces[1].find_entities_filtered{ghost_name = 'iron-chest'}"
        t.check("three copies of the block stand", count(game, "#game.surfaces[1].find_entities_filtered{name = 'assembling-machine-1'}") == 3)
        t.check("and three placements of it are tracked", len(game.call("instances")) == 3, game.call("instances"))
        planned = t.wait_until(lambda: count(game, ghosts) == 3, 20, 0.2)
        t.check("adding the chest plans it in every copy", planned, count(game, ghosts))
        built = t.wait_until(lambda: count(game, chests) == 3, 20, 0.2)
        t.check("and every copy gets it built", built, count(game, chests))
        removed = t.wait_until(lambda: count(game, chests) == 0, 30, 0.2)
        t.check("taking it out again removes it from every copy", removed, count(game, chests))
        again = t.wait_until(lambda: count(game, ghosts) == 3, 30, 0.2)
        t.check("and the scene starts again", again, count(game, ghosts))
    finally:
        rcon.close()
        t.stop_server()
        pt.stop_old_clients()
    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
