"""The tips-and-tricks simulations of the mod (simulations/*.lua), each run in an ordinary test game of its own: what only a simulation has (its camera,
its cursor, its test player) is stood in for, the rest (the mod's remote interface, the buildings, the story's steps) is the real thing.

The stand-in behaves as the game does where a scene can go wrong: the cursor belongs to the camera's player (moving it with none is the game's
error "Input source doesn't have a player"), a press of build builds from the hand at the cursor, and a drag with the selection tool is a selection
of the mod's tool (through the test interface, which the game raises as an event).

Usage: python tools/tests/simulation_test.py [scene ...]
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import os
import pathlib
import sys

os.environ.setdefault("LB_INSTANCE", "t")

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

ROOT = _paths.ROOT
STORY = t.FACTORIO.parent.parent.parent / "data" / "core" / "lualib" / "story.lua"
SCENES = ROOT / "simulations"

STAND_IN = (
    "local cursor = { 0, 0 } local has_player = false local drag storage.sim_view = {} "
    "local function at() return { x = cursor[1] or cursor.x, y = cursor[2] or cursor.y } end "
    "local simulation = setmetatable({ create_test_player = function() return game.players[1] end, "
    "  move_cursor = function(args) if not has_player then error('Input source doesn' .. string.char(39) .. 't have a player.') end "
    "    cursor = args.position storage.sim_view.cursor = at() return true end, "
    "  control_press = function(args) if args.control == 'build' then game.players[1].build_from_cursor({ position = at() }) end end, "
    "  control_down = function(args) if args.control == 'select-for-blueprint' then drag = at() end end, "
    "  control_up = function(args) local p = game.players[1] if args.control == 'select-for-blueprint' and drag and p.cursor_stack.valid_for_read "
    "    and p.cursor_stack.name == 'lb-selection-tool' then local e = at() remote.call('living-blueprints', 'tool', 'select', drag.x, drag.y, e.x, e.y) end "
    "    drag = nil end }, "
    "  { __newindex = function(_, key, value) if key == 'camera_player' then has_player = value ~= nil end storage.sim_view[key] = value end }) "
    "local fake_game = setmetatable({ simulation = simulation }, { __index = function(_, key) return game[key] end }) "
    # (a scene's own require of the opening all scenes share, simulations/scene_start.lua, gives that file run in the same stand-in; any other
    # require - the story's library - is loaded below as its own chunk)
    "local started "
    "local env = setmetatable({ game = fake_game, require = function(path) if path:find('scene_start', 1, true) then return started end end }, "
    "  { __index = _G }) "
)


def lua_string(text: str) -> str:
    return "[==[" + text + "]==]"


def run(game, scene: str) -> None:
    # (the chunks are sent in pieces: a console command has a length limit)
    game.run("storage.sim_chunks = {}")
    for name, text in (("story", STORY.read_text(encoding="utf-8")), ("scene_start", (SCENES / "scene_start.lua").read_text(encoding="utf-8")),
                       ("scene", (SCENES / (scene + ".lua")).read_text(encoding="utf-8"))):
        for start in range(0, len(text), 3000):
            game.run("storage.sim_chunks[#storage.sim_chunks + 1] = { %s, %s }" % (lua_string(name), lua_string(text[start:start + 3000])))
    loaded = game.run(
        "local texts, order = {}, {} for _, c in ipairs(storage.sim_chunks) do if not texts[c[1]] then texts[c[1]] = {} order[#order + 1] = c[1] end "
        "table.insert(texts[c[1]], c[2]) end " + STAND_IN +
        "for _, name in ipairs(order) do local chunk, err = load(table.concat(texts[name]), name, 't', env) "
        "  if not chunk then rcon.print('LOAD ' .. err) return end local ok, run_err = pcall(chunk) if not ok then rcon.print('RUN ' .. tostring(run_err)) return end "
        "  if name == 'scene_start' then started = run_err end end "
        "rcon.print('ok')").strip()
    t.check(f"{scene}: the scene's script loads and runs", loaded == "ok", loaded)


def count(game, what: str) -> int:
    return int(game.run("rcon.print(tostring(%s))" % what).strip() or -1)


def machines(name):
    return "#game.surfaces[1].find_entities_filtered{name = '%s'}" % name


def check_copies(game):
    t.check("copies: four cells of the blueprint stand", count(game, machines("assembling-machine-1")) == 4)
    t.check("copies: and four placements of it are tracked", len(game.call("instances")) == 4, game.call("instances"))
    gears = ("local n = 0 local s = game.surfaces[1] for _, b in pairs(s.find_entities_filtered{name = 'transport-belt', area = {{-30, 2.2}, {26, 2.8}}}) do "
             "n = n + b.get_transport_line(1).get_item_count('iron-gear-wheel') + b.get_transport_line(2).get_item_count('iron-gear-wheel') end "
             "for _, m in pairs(s.find_entities_filtered{type = 'assembling-machine'}) do n = n + m.get_item_count('iron-gear-wheel') end "
             "rcon.print(tostring(n))")
    # (the plates come in from the far left, out of view: a dozen seconds on the belt before the first machine)
    t.check("copies: the machines make gears from the plates", t.wait_until(lambda: int(game.run(gears).strip() or 0) >= 4, 45, 0.5))
    upgraded = t.wait_until(lambda: count(game, machines("assembling-machine-2")) == 4, 40, 0.3)
    t.check("copies: the blueprint is changed in the editor and saved, and every copy is upgraded", upgraded,
            (count(game, machines("assembling-machine-1")), count(game, machines("assembling-machine-2"))))
    t.check("copies: and the scene starts again with the blueprint as it was",
            t.wait_until(lambda: count(game, machines("assembling-machine-1")) == 4, 30, 0.3))


def check_first(game):
    made = t.wait_until(lambda: len(game.call("instances")) == 1, 20, 0.3)
    t.check("first blueprint: the cell dragged over with the selection tool is a blueprint, with its placement", made, game.call("instances"))
    t.check("first blueprint: and it is forgotten again for the next round", t.wait_until(lambda: len(game.call("instances")) == 0, 20, 0.3))
    t.check("first blueprint: and made again", t.wait_until(lambda: len(game.call("instances")) == 1, 25, 0.3))


def check_production(game):
    def report():
        r = game.call("flow_last_report")
        return isinstance(r, dict) and r.get("machines") and r
    t.check("production: the editor shows production numbers after Add inputs and outputs", t.wait_until(report, 30, 0.5))
    t.check("production: and the editor is left again", t.wait_until(lambda: game.call("lab_opening")["open"] is False, 20, 0.3),
            game.call("lab_opening"))


def check_conflicts(game):
    def conflicted():
        return any(i["conflicts"] > 0 for i in game.call("instances"))
    t.check("conflicts: the copy changed by hand and in the blueprint is a conflict", t.wait_until(conflicted, 30, 0.3), game.call("instances"))
    resolved = t.wait_until(lambda: count(game, machines("assembling-machine-2")) == 4 and not conflicted(), 30, 0.3)
    t.check("conflicts: taking the blueprint's version resolves it, and every copy is upgraded", resolved,
            (count(game, machines("assembling-machine-2")), game.call("instances")))
    t.check("conflicts: and the scene starts again", t.wait_until(lambda: count(game, machines("assembling-machine-1")) == 4, 30, 0.3))


def check_parameters(game):
    cable = ("local n = 0 for _, m in pairs(game.surfaces[1].find_entities_filtered{type = 'assembling-machine'}) do local r = m.get_recipe() "
             "if r and r.name == 'copper-cable' then n = n + 1 end end rcon.print(tostring(n))")
    t.check("parameters: two copies given copper cable as their value make it",
            t.wait_until(lambda: game.run(cable).strip() == "2", 20, 0.3), game.run(cable))
    t.check("parameters: and the one given an assembling machine 2 as its machine has it",
            t.wait_until(lambda: count(game, machines("assembling-machine-2")) == 1, 20, 0.3), count(game, machines("assembling-machine-2")))
    t.check("parameters: and go back to gears, in assembling machines 1", t.wait_until(lambda: game.run(cable).strip() == "0"
            and count(game, machines("assembling-machine-2")) == 0, 25, 0.3))


CHECKS = {"linked-copies": check_copies, "first-blueprint": check_first, "production": check_production, "conflicts": check_conflicts,
          "parameters": check_parameters}


def main() -> int:
    scenes = [a for a in sys.argv[1:] if a in CHECKS] or list(CHECKS)
    for scene in scenes:
        rcon = t.start_server()
        game = t.Game(rcon)
        try:
            # (a joined player keeps the game running: a server with nobody in it is paused)
            pt.start_client()
            pt.wait_for_player(game)
            run(game, scene)
            game.wait_ticks(60)
            unpowered = game.run("local n = 0 for _, m in pairs(game.surfaces[1].find_entities_filtered{type = 'assembling-machine'}) do "
                                 "if m.status == defines.entity_status.no_power then n = n + 1 end end rcon.print(tostring(n))").strip()
            t.check(f"{scene}: every machine of the scene has power", unpowered == "0", unpowered)
            CHECKS[scene](game)
        except ConnectionError as error:
            # (a script error in the scene stops the game, as it stops the simulation in the Tips and tricks window)
            t.check(f"{scene}: the scene runs without an error (the game stopped)", False, str(error))
        finally:
            try:
                rcon.close()
            except Exception:
                pass
            t.stop_server()
            pt.stop_old_clients()
    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
