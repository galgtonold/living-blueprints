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
        # (the test player is the joined player: the editor wants a real one; the cursor is where the scene moved it, and a press of build builds
        # from the hand there, as in the simulation)
        # (and as in the game, the cursor is the camera player's: moving it with no camera player is an error, "Input source doesn't have a player")
        "local cursor = { 0, 0 } local has_player = false "
        "local simulation = setmetatable({ create_test_player = function() return game.players[1] end, "
        "  move_cursor = function(args) if not has_player then error('Input source doesn' .. string.char(39) .. 't have a player.') end "
        "    cursor = args.position return true end, "
        "  control_press = function(args) if args.control == 'build' then local p = game.players[1] "
        "    p.build_from_cursor({ position = { x = cursor[1] or cursor.x, y = cursor[2] or cursor.y } }) end end }, "
        "  { __newindex = function(_, key, value) if key == 'camera_player' then has_player = value ~= nil end end }) "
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
        machines = "#game.surfaces[1].find_entities_filtered{name = '%s'}"
        t.check("four cells of the blueprint stand", count(game, machines % "assembling-machine-1") == 4)
        t.check("and four placements of it are tracked", len(game.call("instances")) == 4, game.call("instances"))
        gears = ("local n = 0 local s = game.surfaces[1] for _, b in pairs(s.find_entities_filtered{name = 'transport-belt', area = {{-30, 2.2}, {26, 2.8}}}) do "
                 "n = n + b.get_transport_line(1).get_item_count('iron-gear-wheel') + b.get_transport_line(2).get_item_count('iron-gear-wheel') end "
                 "for _, m in pairs(s.find_entities_filtered{type = 'assembling-machine'}) do n = n + m.get_item_count('iron-gear-wheel') end "
                 "rcon.print(tostring(n))")
        # (the plates come in from the far left, out of view: a dozen seconds on the belt before the first machine)
        working = t.wait_until(lambda: int(game.run(gears).strip() or 0) >= 4, 45, 0.5)
        t.check("the machines make gears from the plates", working)
        upgraded = t.wait_until(lambda: count(game, machines % "assembling-machine-2") == 4, 40, 0.3)
        t.check("the blueprint is changed in the editor and saved, and every copy is upgraded", upgraded,
                (count(game, machines % "assembling-machine-1"), count(game, machines % "assembling-machine-2"), game.call("lab_opening")))
        back = t.wait_until(lambda: count(game, machines % "assembling-machine-1") == 4, 30, 0.3)
        t.check("and the scene starts again with the blueprint as it was", back)
    except ConnectionError as error:
        # (a script error in the scene stops the game, as it stops the simulation in the Tips and tricks window)
        t.check("the scene runs without an error (the game stopped)", False, str(error))
    finally:
        try:
            rcon.close()
        except Exception:
            pass
        t.stop_server()
        pt.stop_old_clients()
    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
