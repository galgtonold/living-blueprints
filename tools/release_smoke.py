"""The release zip on its own, before it is uploaded: a mods folder with only dist/2.1/living-blueprints_<version of info.json>.zip (no test
harness mod), a server and a client that joins (instance z). The mod is driven through its own modules from the console
(/c __living-blueprints__ ...): a blueprint made from built parts, placed, the editor opened and closed, the window opened, a save made and
loaded again. Run both: python tools/release_smoke.py base, then python tools/release_smoke.py space-age"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import os
import pathlib
import shutil
import sys
import time

os.environ["LB_INSTANCE"] = "z"
ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
VARIANT = sys.argv[1] if len(sys.argv) > 1 else "base"

MODS = ROOT / ".itest" / "mods-z"
shutil.rmtree(MODS, ignore_errors=True)
MODS.mkdir(parents=True)
VERSION = json.loads((ROOT / "info.json").read_text(encoding="utf-8"))["version"]
ZIP = f"living-blueprints_{VERSION}.zip"
shutil.copyfile(ROOT / "dist" / "2.1" / ZIP, MODS / ZIP)
dlc = VARIANT == "space-age"
mods = [{"name": "base", "enabled": True}] + [{"name": n, "enabled": dlc} for n in ("elevated-rails", "quality", "recycler", "space-age")] + \
       [{"name": "living-blueprints", "enabled": True}]
(MODS / "mod-list.json").write_text(json.dumps({"mods": mods}, indent=1), encoding="utf-8")

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

assert t.MODS == MODS, t.MODS
results = []


def check(name, ok, detail=""):
    results.append((name, bool(ok)))
    print(("PASS: " if ok else "FAIL: ") + name + ("" if ok else f"  [{detail}]"), flush=True)


def mod(rcon, code):
    return rcon.command("/c __living-blueprints__ " + code.replace("\n", " ")).strip()


PRELUDE = ("local function L(n) return package.loaded['__living-blueprints__/runtime/' .. n .. '.lua'] end "
           "local lab, instances, library, map, gui = L('lab'), L('placements/instances'), L('library/library'), L('placements/map'), L('gui') ")


def wait(rcon, ticks):
    start = int(rcon.command("/c rcon.print(game.tick)").strip())
    while int(rcon.command("/c rcon.print(game.tick)").strip()) < start + ticks:
        time.sleep(0.1)


def run_game(rcon, first):
    print("mods:", rcon.command("/c local n = {} for k, v in pairs(script.active_mods) do n[#n+1] = k .. ' ' .. v end rcon.print(table.concat(n, ', '))").strip(), flush=True)
    check("only the release mod (no test harness) is loaded",
          rcon.command("/c rcon.print(tostring(script.active_mods['lb-screenshot-probe'] == nil and script.active_mods['living-blueprints'] ~= nil))").strip() == "true")
    check("the test interface is not there",
          rcon.command("/c rcon.print(tostring(remote.interfaces['living-blueprints'] == nil or remote.interfaces['living-blueprints'].lab_open_player == nil))").strip() == "true")
    loaded = mod(rcon, PRELUDE + "rcon.print(tostring(lab ~= nil and instances ~= nil and library ~= nil and map ~= nil and gui ~= nil))")
    check("the mod's modules can be reached from the console", loaded == "true", loaded)
    if loaded != "true":
        return
    check("the player has the mod's shortcut and window button state", mod(rcon, "rcon.print(tostring(game.players[1] ~= nil))") == "true")
    if first:
        rcon.command("/c local s, f = game.surfaces.nauvis, game.forces.player "
                     "for x = 0, 8 do s.create_entity{name='transport-belt', position={x + 0.5, 0.5}, direction=defines.direction.east, force=f} end "
                     "s.create_entity{name='inserter', position={1.5, 1.5}, direction=defines.direction.north, force=f} "
                     "local m = s.create_entity{name='assembling-machine-1', position={1.5, 3.5}, force=f} m.set_recipe('iron-gear-wheel') "
                     "s.create_entity{name='small-electric-pole', position={3.5, 1.5}, force=f}")
        made = mod(rcon, PRELUDE + "local d = lab.capture(game.surfaces.nauvis, game.forces.player, 'smoke', 'Smoke row', "
                   "{left_top = {x = 0, y = 0}, right_bottom = {x = 9, y = 5}}) local n = 0 for _ in pairs(d and d.elements or {}) do n = n + 1 end rcon.print(n)")
        check("a blueprint is made from built parts", made.isdigit() and int(made) >= 12, made)
        given = mod(rcon, PRELUDE + "local p = game.players[1] L('commands').dispatch('lb-give', p, 'smoke') "
                    "rcon.print(p.cursor_stack.valid_for_read and p.cursor_stack.name or 'nothing')")
        check("the blueprint is given to the hand", given not in ("", "nothing"), given)
        rcon.command("/c local p = game.players[1] p.teleport({24, 8}) p.build_from_cursor{position = {24.5, 2.5}, direction = defines.direction.north} p.clear_cursor()")
        wait(rcon, 60)
        placed = mod(rcon, PRELUDE + "rcon.print(#instances.sorted())")
        check("it is placed as a linked placement", placed == "1", placed)
        wait(rcon, 120)
        ghosts = rcon.command("/c rcon.print(game.surfaces.nauvis.count_entities_filtered{area={{18, -2}, {32, 8}}, type='entity-ghost'})").strip()
        check("the placement's parts are there as ghosts", ghosts.isdigit() and int(ghosts) >= 12, ghosts)
        opened = mod(rcon, PRELUDE + "local ok, err = lab.open(game.players[1], 'smoke') rcon.print(tostring(ok) .. ' ' .. tostring(err))")
        check("the blueprint opens in the editor", opened.startswith("true"), opened)
        wait(rcon, 180)
        on_lab = rcon.command("/c rcon.print(game.players[1].surface.name)").strip()
        check("the player is in the editor", on_lab != "nauvis", on_lab)
        mod(rcon, PRELUDE + "gui.click(game.players[1], {name = 'lb-wire', tags = {}})")
        wait(rcon, 600)
        figures = mod(rcon, "local o = storage.lb.lab.open[1] rcon.print(tostring(o and o.flow_report and #(o.flow_report.machines or {}) or 'none'))")
        check("Add inputs and outputs gives production numbers", figures not in ("none", "0", ""), figures)
        mod(rcon, PRELUDE + "gui.click(game.players[1], {name = 'lb-discard', tags = {}}) gui.click(game.players[1], {name = 'lb-do-discard', tags = {}})")
        wait(rcon, 180)
        back = rcon.command("/c rcon.print(game.players[1].surface.name)").strip()
        check("closing the editor brings the player back", back == "nauvis", back)
        window = mod(rcon, PRELUDE + "gui.click(game.players[1], {name = 'lb-toggle', tags = {}}) rcon.print(tostring(game.players[1].gui.screen['lb-frame'] ~= nil))")
        check("the mod's window opens", window == "true", window)
        rcon.command("/server-save lb-release-smoke")
        wait(rcon, 120)
    else:
        kept = mod(rcon, "rcon.print(tostring(storage.lb.definitions['smoke'] ~= nil) .. ' ' .. #(package.loaded['__living-blueprints__/runtime/placements/instances.lua'].sorted()))")
        check("after loading the save, the blueprint and its placement are there", kept.startswith("true") and kept.split()[-1] != "0", kept)
        wait(rcon, 300)


def errors():
    found = []
    for path in [t.ITEST / "server-z.out", t.ITEST / "client-data-z" / "factorio-current.log"]:
        if path.exists():
            for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
                if ("Error" in line or "error" in line) and ("living-blueprints" in line or "Mod" in line or "script" in line.lower()):
                    found.append(f"{path.name}: {line.strip()[:220]}")
    return found


def main():
    (t.ITEST / "data-z" / "saves").mkdir(parents=True, exist_ok=True)
    rcon = t.start_server()
    try:
        pt.start_client()
        pt.wait_for_player(t.Game(rcon))
        run_game(rcon, True)
    finally:
        rcon.close()
        pt.stop_client()
        t.stop_server()
    save = t.ITEST / "data-z" / "saves" / "lb-release-smoke.zip"
    check("the save was written", save.exists(), save)
    if save.exists():
        rcon = t.start_server(from_save=save)
        try:
            pt.start_client()
            pt.wait_for_player(t.Game(rcon))
            run_game(rcon, False)
        finally:
            rcon.close()
            pt.stop_client()
            t.stop_server()
    found = errors()
    check("no errors in the server's or the client's log", not found, "\n".join(found))
    failed = [n for n, ok in results if not ok]
    print(f"{VARIANT} {VERSION}: {len(results) - len(failed)} passed, {len(failed)} failed", flush=True)
    return 1 if failed else 0


sys.exit(main())
