"""Saves stay safe across versions of the mod and without it.

1. Updating: every save in tools/fixtures/saves (made with an earlier version: one per release, and one of an older commit before the first
   release) is loaded with the mod as it is now. Its designs and placements are there, a change to a design still reaches its placement, and a
   design opens in the editing area.
2. Removing the mod: that game, with /lb-before-removal run, is saved and loaded with the mod switched off. It loads, nothing of the mod's own
   entities, surfaces or forces is left, and the buildings stay.

Each step is a server of the test instance of its own (no client: LB_HEADLESS). A new fixture is made with --make DIR NAME: a save of a
small world built with the mod found in DIR (a mods folder, e.g. one with a junction to a worktree of the release), kept as NAME.zip.

Usage: python tools/tests/save_safety_test.py [--make MODS_DIR NAME]
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import os
import pathlib
import shutil
import sys

os.environ["LB_HEADLESS"] = "1"
os.environ.setdefault("LB_INSTANCE", "t")

import integration_test as t  # noqa: E402

ROOT = _paths.ROOT
FIXTURES = ROOT / "tools" / "fixtures" / "saves"
CURRENT_MODS = t.MODS
BARE_MODS = t.ITEST / "mods-bare"  # (the mod-list of .itest/mods with this mod and the test probe switched off)
SAVES = t.ITEST / f"data{t.SUFFIX}" / "saves"
CELL = (40, 40)  # where the small world is built, and the placement next to it


def server(mods: pathlib.Path, from_save=None) -> t.Game:
    t.MODS = mods
    try:
        return t.Game(t.start_server(from_save=from_save))
    finally:
        t.MODS = CURRENT_MODS


def save(game: t.Game, name: str) -> pathlib.Path:
    """The running game saved (server side) as NAME; the path of the file."""
    target = SAVES / f"{name}.zip"
    target.unlink(missing_ok=True)
    game.run(f'game.server_save("{name}")')
    t.wait_until(lambda: target.exists() and target.stat().st_size > 0, 60, 0.5)
    game.wait_ticks(30)  # (the file is written in the background: wait until it is whole)
    return target


def make_fixture(mods: pathlib.Path, name: str) -> None:
    """A small world built with the mod in MODS: a design of three parts captured (the test interface does not make the area a placement), and
    a second copy of it beside it tracked as its placement."""
    game = server(mods)
    try:
        x, y = CELL
        game.call("clear_area", x - 2, y - 2, x + 40, y + 20)
        game.call("place", "transport-belt", x + 0.5, y + 0.5, 4)
        game.call("place", "inserter", x + 3.5, y + 2.5, 4)
        game.call("place", "assembling-machine-1", x + 6.5, y + 2.5, 0, "iron-gear-wheel")
        design = game.call("create_design", "Safety cell", x, y, x + 10, y + 10)["id"]
        # (a second copy of the cell, made a placement: `track` takes what stands there as the placement's parts)
        game.call("place", "transport-belt", x + 20.5, y + 0.5, 4)
        game.call("place", "inserter", x + 23.5, y + 2.5, 4)
        game.call("place", "assembling-machine-1", x + 26.5, y + 2.5, 0, "iron-gear-wheel")
        game.call("track", design, x + 20, y, 0)
        game.wait_ticks(120)
        FIXTURES.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(save(game, "lb_fixture"), FIXTURES / f"{name}.zip")
        print("fixture written:", FIXTURES / f"{name}.zip")
    finally:
        game.rcon.close()
        t.stop_server()


def check_update(fixture: pathlib.Path) -> pathlib.Path:
    """The fixture loaded with the mod as it is now; gives a save of the game afterwards, for the removal."""
    label = fixture.stem
    game = server(CURRENT_MODS, fixture)
    try:
        game.wait_ticks(60)
        named = game.call("designs_named", "Safety cell")
        t.check(f"{label}: the design is there after the update", len(named) == 1, named)
        design = named[0]["id"] if named and isinstance(named[0], dict) else (named[0] if named else None)
        placed = [i for i in game.call("instances") if i["definition"] == design]
        t.check(f"{label}: its placement is there", len(placed) >= 1, placed)
        # a change to the design reaches the placements: a chest added to it is planned at each
        x, y = CELL
        game.call("edit_definition", design, {"op": "add", "element_id": "safety_chest", "name": "wooden-chest", "x": 8.5, "y": 8.5,
                                              "direction": 0, "settings": {}})
        game.wait_ticks(300)
        planned = game.run(f"local n = 0 for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{{area = {{{{{x - 2}, {y - 2}}}, {{{x + 40}, {y + 20}}}}}}}) do "
                           "if (e.name == 'entity-ghost' and e.ghost_name == 'wooden-chest') or e.name == 'wooden-chest' then n = n + 1 end end "
                           "rcon.print(tostring(n))").strip()
        t.check(f"{label}: a change to the design reaches its placements", planned == str(len(placed)), (planned, len(placed)))
        # (what the mod made for itself is taken out before the save the removal is checked on, as the portal page tells players to do)
        game.call("command", "lb-before-removal", "")
        game.wait_ticks(10)
        saved = save(game, "lb_after_update")
        opened = game.call("lab_open", design)
        t.check(f"{label}: the design opens in the editing area", opened.get("ok") is True, opened)
        return saved
    finally:
        game.rcon.close()
        t.stop_server()


def check_removal(saved: pathlib.Path) -> None:
    game = server(BARE_MODS, saved)
    try:
        game.wait_ticks(30)
        active = game.run("rcon.print(tostring(script.active_mods['living-blueprints'] ~= nil))").strip()
        t.check("without the mod: the save loads (and the mod is off)", active == "false", active)
        left = game.run("local n = 0 for _, s in pairs(game.surfaces) do for _, e in pairs(s.find_entities_filtered{}) do "
                        "if e.name:find('^lb%-') or (e.name == 'entity-ghost' and e.ghost_name:find('^lb%-')) then n = n + 1 end end end "
                        "rcon.print(tostring(n))").strip()
        t.check("without the mod: none of its entities is left in the world", left == "0", left)
        surfaces = game.run("local r = {} for _, s in pairs(game.surfaces) do r[#r + 1] = s.name end rcon.print(table.concat(r, ', '))").strip()
        forces = game.run("local r = {} for _, f in pairs(game.forces) do r[#r + 1] = f.name end rcon.print(table.concat(r, ', '))").strip()
        t.check("without the mod, after /lb-before-removal: no surface or force of the mod is left", surfaces == "nauvis"
                and forces == "player, enemy, neutral", (surfaces, forces))
        # (the captured cell, and the placement's)
        kept = game.run("local n = 0 for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{}) do "
                        "if e.name == 'assembling-machine-1' or (e.name == 'entity-ghost' and e.ghost_name == 'assembling-machine-1') then n = n + 1 end end "
                        "rcon.print(tostring(n))").strip()
        t.check("without the mod: the buildings and plans of the placements stay as they are", kept == "2", kept)
    finally:
        game.rcon.close()
        t.stop_server()


def main() -> int:
    if "--make" in sys.argv:
        index = sys.argv.index("--make")
        make_fixture(pathlib.Path(sys.argv[index + 1]), sys.argv[index + 2])
        return 0
    fixtures = sorted(FIXTURES.glob("*.zip"))
    t.check("there is a save of an earlier version to load", bool(fixtures), str(FIXTURES))
    saved = None
    for fixture in fixtures:
        saved = check_update(fixture)
    if saved:
        check_removal(saved)
    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
