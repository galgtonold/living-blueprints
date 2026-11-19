"""Screenshot tour of the mod's user interface, taken in a windowed client that joins a headless server.

Every step drives the game through the test hooks, checks what it should show, and
records the game tick. The client's probe mod writes a picture once per second of game
time, and each step gets the picture taken just after it.

Output: screenshots are copied to <project>\\screenshots\\<step>.png
Usage: python tools/screenshots.py
"""
import pathlib
import shutil
import subprocess
import sys
import time

import os

# (the tests' own instance, so the sample game is never touched: see run_all.py)
os.environ.setdefault("LB_INSTANCE", "t")

import integration_test as t
import player_test as pt

PROJECT = pathlib.Path(__file__).resolve().parent.parent
SHOTS = t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "lb-probe"
OUT = PROJECT / "screenshots"
ANCHOR = (24.0, 24.0)
CONFLICT_POS = (31.5, 22.5)

MARKERS = []


def mark(game: t.Game, name: str) -> None:
    # The probe takes a picture every 15 ticks. The picture taken after this tick is the step's.
    time.sleep(1.5)
    MARKERS.append((name, int(game.run("rcon.print(game.tick)").strip())))
    time.sleep(3)


def pick_pictures():
    taken = {int(path.stem[2:]): path for path in SHOTS.glob("t-*.png")}
    OUT.mkdir(exist_ok=True)
    picked = []
    for name, tick in MARKERS:
        later = sorted(value for value in taken if 30 <= value - tick <= 240)
        if later:
            target = OUT / f"{name}.png"
            shutil.copyfile(taken[later[0]], target)
            picked.append(target.name)
    return picked


def move(game: t.Game, x: float, y: float) -> None:
    game.run(f"game.players[1].teleport({{x={x}, y={y}}})")
    time.sleep(1)


def stop_kept_game() -> None:
    """The test runner leaves its game running; this tour needs the probe's files free, so it stops it."""
    for pid_file in (t.PID_FILE, pt.CLIENT_PID):
        if pid_file.exists():
            subprocess.run(["taskkill", "/PID", pid_file.read_text().strip(), "/F"], capture_output=True)
            pid_file.unlink()
    time.sleep(2)
    (t.ITEST / "keep.json").unlink(missing_ok=True)


def main() -> int:
    stop_kept_game()
    if SHOTS.exists():
        for old in SHOTS.glob("*.png"):
            old.unlink()
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        time.sleep(3)
        game.call("ensure_character")

        # A design made from a built area: a belt and a machine.
        move(game, 20, 20)
        game.call("clear_area", 0, 0, 40, 40)
        game.call("place", "transport-belt", 4.5, 4.5, 0)
        game.call("place", "inserter", 6.5, 6.5, 4)
        game.call("place", "assembling-machine-1", 9.5, 6.5, 0, "iron-gear-wheel")
        design = game.call("create_design", "Gear cell", 4, 4, 12, 12)["id"]
        game.call("clear_area", 0, 0, 40, 40)

        # 1. The top-bar button, with nothing open.
        game.rcon.command("/lb-probe on")
        mark(game, "01-top-bar")

        # 2. The main window's Designs tab.
        game.call("gui_click", "lb-toggle")
        mark(game, "02-designs-tab")

        # 3. Give the design, place it, and turn the map boxes on.
        game.call("give", design)
        game.call("place_from_cursor", ANCHOR[0], ANCHOR[1], 0)
        time.sleep(6)
        game.call("gui_overlay", True)
        game.call("gui_click", "lb-close")
        move(game, 20, 14)
        mark(game, "03-placed-with-map-boxes")

        # 4. The main window's Placements tab.
        game.call("gui_click", "lb-toggle")
        game.call("gui_tab", 2)
        mark(game, "04-placements-tab")
        game.call("gui_click", "lb-close")

        # 5. A conflict: the design adds an inserter where a player's pole stands.
        game.call("place", "small-electric-pole", CONFLICT_POS[0], CONFLICT_POS[1], 0)
        game.call("edit_definition", design, {"op": "add", "element_id": "e_shot", "name": "inserter",
                                            "x": 10.5, "y": 0.5, "direction": 4, "settings": {}})
        time.sleep(2)
        game.call("gui_click", "lb-toggle")
        mark(game, "05-conflict-in-placements")
        game.call("gui_click", "lb-close")
        mark(game, "06-conflict-on-map")

        # 6b. A click on the ringed part: the visual merge with its three pictures.
        merge = game.call("merge_part_click", 1, False)
        t.check("the visual merge opens on the conflicted part", merge.get("window") is True, merge)
        time.sleep(2)
        mark(game, "06b-visual-merge")
        game.call("gui_click", "lb-merge-part-cancel")

        # 6c. The folder window of a design.
        game.call("gui_click", "lb-toggle")
        game.call("gui_click", "lb-move-def", {"definition": design})
        time.sleep(1)
        mark(game, "06c-folder-window")
        game.call("gui_click", "lb-fp-cancel")
        game.call("gui_click", "lb-close")

        # 7. Select the placement with the tool: its panel lists the decision.
        game.call("tool", "select", 18, 16, 36, 30)
        mark(game, "07-tool-select-panel")
        game.call("gui_click", "lb-close-panel")

        # 8. Alt-select an area with buildings in it: the capture dialog. (An empty area gets
        # its reason in chat and no dialog, so the area is given a building first.)
        game.call("place", "transport-belt", 65.5, 65.5, 0)
        game.call("tool", "alt", 60, 60, 70, 70)
        mark(game, "08-tool-alt-capture")
        game.call("gui_click", "lb-discard")

        # 9. Open the design in the lab from the GUI: the banner with Commit and Discard.
        game.call("gui_click", "lb-open-def", {"definition": design})
        time.sleep(2)
        mark(game, "09-lab-banner")
        game.call("picker_open", True)
        time.sleep(1)
        mark(game, "09b-picker")
        game.run("game.players[1].gui.screen['lb-picker'].destroy()")
        # The supply is a blue belt tile; Wire up puts one behind the belt of the design, and a drain at its end.
        game.call("gui_click", "lb-wire")
        time.sleep(3)
        origin_now = game.call("lab_origin", design)
        sx, sy = origin_now["x"] + 20.5, origin_now["y"] + 6.5
        game.run("local s = game.surfaces['linked-blueprints-lab'] for i = 1, 6 do s.create_entity{name='transport-belt', "
                 "position={x=%s + i, y=%s}, direction=defines.direction.east, force=game.players[1].force} end" % (sx, sy))
        game.call("supply_place", "linked-blueprints-lab", sx, sy, 4, [{"name": "iron-plate"}], [{"name": "copper-plate"}])
        time.sleep(3)
        mark(game, "09c-wired-up")
        # The window of a supply, the blueprint icon with chosen icons, and the panel of an infinity chest.
        game.call("object_window_set", "linked-blueprints-lab", sx, sy, "iron-plate+copper-plate", "coal")
        time.sleep(1)
        mark(game, "09d-supply-window")
        game.run("game.players[1].gui.screen['lb-supply-window'].destroy()")
        game.call("icon_pick", 1, "iron-plate")
        game.call("icon_pick", 2, "copper-plate")
        game.call("icon_pick", 3, "iron-gear-wheel")
        time.sleep(1)
        mark(game, "09e-icon-preview")
        game.run("local s = game.surfaces['linked-blueprints-lab'] local c = s.create_entity{name='infinity-chest', "
                 "position={x=%s, y=%s}, force=game.players[1].force} game.players[1].opened = c" % (sx + 3.5, sy + 4.5))
        time.sleep(2)
        mark(game, "09f-infinity-chest")
        game.run("game.players[1].opened = nil")

        # 10. Discard, and show the stored design is unchanged. Something is changed first, since an
        # unchanged design is discarded without the question.
        origin = game.call("lab_origin", design)
        game.run("local p = game.players[1] p.clear_cursor() p.cursor_stack.set_stack{name='transport-belt', count=1} "
                 "p.build_from_cursor{position={x=%f,y=%f}}" % (origin["x"] + 70.5, origin["y"] + 70.5))
        time.sleep(1)
        game.call("gui_click", "lb-discard")
        mark(game, "10a-discard-asked")
        game.call("gui_click", "lb-do-discard")
        time.sleep(1)
        mark(game, "10-discarded")

        # 11. Nesting: a child design is linked into the parent, which then lists it under
        # "Contains" with its own Remove button.
        game.call("create_definition", "chestcell")
        game.call("edit_definition", "chestcell", {"op": "add", "element_id": "chest", "name": "iron-chest",
                                                   "x": 0.5, "y": 0.5, "direction": 0, "settings": {}})
        game.call("link", design, "chestcell", 14, 0, 0)
        game.call("gui_click", "lb-toggle")
        game.call("gui_tab", 1)
        mark(game, "11-nested-contains")

        # 11b. A sub-design repeated as a loop in the editing area: one header, an arrow on each side.
        game.call("gui_click", "lb-toggle")
        game.call("gui_click", "lb-open-def", {"definition": design})
        link = [l for l in game.call("links", design)["links"] if l["definition"] == "chestcell"][0]
        game.call("gui_click", "lb-loop-set", {"link": link["id"], "direction": "east"})
        game.run("local function find(e) if e.name == 'lb-repeat-count' then return e end for _, c in pairs(e.children) do "
                 "local f = find(c) if f then return f end end end "
                 "find(game.players[1].gui.screen['lb-repeat']).text = '3'")
        mark(game, "11b-loop-dialog")
        game.call("gui_click", "lb-repeat-apply", {"link": link["id"], "direction": "east"})
        time.sleep(2)
        mark(game, "11c-loop-in-editor")
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")
        game.call("gui_click", "lb-toggle")

        # 12. Unlinking: Remove asks first, and the child is taken out only after the player confirms.
        link_id = game.call("links", design)["links"][0]["id"]
        game.call("gui_click", "lb-unlink", {"parent": design, "link": link_id})
        mark(game, "12-unlink-asked")
        game.call("gui_click", "lb-cancel-unlink")
        game.call("gui_click", "lb-close")
        time.sleep(30)
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)

    names = pick_pictures()
    print("\nscreenshots:", sorted(names))
    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"{len(t.RESULTS) - len(failed)} checks passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
