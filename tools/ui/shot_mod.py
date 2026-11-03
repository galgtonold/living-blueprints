"""A picture and a dump (what it is made of) for each window of the mod, taken in the test instance's windowed client.

Output: docs/ui/mod/<name>.json   the window as a tree: type, name, style, text, size and spacing properties
        docs/ui/shots/mod/<name>.jpg   half-size picture (full size in .itest/ui/raw-mod)
Usage: python tools/ui/shot_mod.py
"""
import json
import os
import pathlib
import sys
import time

os.environ.setdefault("LB_INSTANCE", "t")  # its own game, never the sample game
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent))

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402
from PIL import Image  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
RAW = ROOT / ".itest" / "ui" / "raw-mod"
SHOTS = ROOT / "docs" / "ui" / "shots" / "mod"
DUMPS = ROOT / "docs" / "ui" / "mod"
OUT = t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "ui"
FORMULA = ROOT / "tools" / "data" / "formula_example.txt"
ANCHOR = (24.0, 24.0)

TAKEN = []

WINDOWS = ["lb-frame", "lb-picker", "lb-confirm", "lb-capture", "lb-panel", "lb-merge", "lb-merge-part", "lb-params", "lb-pp", "lb-tree-window",
           "lb-exchange-window", "lb-repeat", "lb-folder-window", "lb-supply-window"]


def snap(game, name, windows, wait=40):
    """windows: [(window name, "screen" | "relative" | "top")]; their dumps are joined into one file."""
    game.wait_ticks(wait)
    game.run('game.take_screenshot{player=1, path="ui/m-%s.png", show_gui=true, force_render=true}' % name)
    trees = {}
    for window, where in windows:
        found = game.call("gui_dump", window, where)
        if found.get("found"):
            trees[window] = found["tree"]
    DUMPS.mkdir(parents=True, exist_ok=True)
    (DUMPS / f"{name}.json").write_text(json.dumps(trees, indent=1), encoding="utf-8")
    TAKEN.append(name)
    if not trees:
        print(f"  {name}: none of {[w for w, _ in windows]} was found")


def collect():
    RAW.mkdir(parents=True, exist_ok=True)
    SHOTS.mkdir(parents=True, exist_ok=True)
    for name in TAKEN:
        source = OUT / f"m-{name}.png"
        for _ in range(40):
            if source.exists():
                break
            time.sleep(0.25)
        if source.exists():
            (RAW / f"{name}.png").write_bytes(source.read_bytes())
            image = Image.open(source).convert("RGB")
            image.resize((image.width // 2, image.height // 2), Image.LANCZOS).save(SHOTS / f"{name}.jpg", quality=88)


def close_all(game):
    names = ",".join(f"'{n}'" for n in WINDOWS)
    game.run("local p = game.players[1] p.opened = nil p.clear_cursor() for _, n in ipairs{%s} do "
             "if p.gui.screen[n] then p.gui.screen[n].destroy() end end" % names)
    game.wait_ticks(10)


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        time.sleep(3)
        game.call("ensure_character")
        game.run("game.players[1].teleport({x=20, y=14})")
        game.call("clear_area", 0, 0, 100, 100)
        game.call("place", "transport-belt", 4.5, 4.5, 0)
        game.call("place", "inserter", 6.5, 6.5, 4)
        game.call("place", "assembling-machine-1", 9.5, 6.5, 0, "iron-gear-wheel")
        design = game.call("create_design", "Gear cell", 4, 4, 12, 12)["id"]
        game.call("clear_area", 0, 0, 100, 100)
        game.call("give", design)
        game.call("place_from_cursor", ANCHOR[0], ANCHOR[1], 0)
        time.sleep(4)

        # Main window: its three tabs.
        game.call("gui_click", "lb-toggle")
        for index, tab in ((1, "main-designs"), (2, "main-placements"), (3, "main-production")):
            game.call("gui_tab", index)
            snap(game, tab, [("lb-frame", "screen")])
        game.call("gui_tab", 1)
        game.call("gui_click", "lb-move-def", {"definition": design})
        snap(game, "folder", [("lb-folder-window", "screen"), ("lb-frame", "screen")])
        game.call("gui_click", "lb-fp-cancel")
        game.call("gui_click", "lb-tree", {"definition": design})
        snap(game, "tree", [("lb-tree-window", "screen")])
        game.call("gui_click", "lb-export", {"definition": design})
        snap(game, "export", [("lb-exchange-window", "screen")])
        close_all(game)

        # Capture of an area, and the question before discarding.
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")
        close_all(game)
        game.call("place", "transport-belt", 65.5, 65.5, 0)
        game.call("tool", "alt", 60, 60, 70, 70)
        snap(game, "capture-in-editing-area", [("lb-banner", "screen"), ("lb-capture", "screen")])
        game.call("gui_click", "lb-discard")
        close_all(game)

        # The game's blueprint window on a design's blueprint, with the design's panel beside it.
        game.call("design_panel_open", design)
        snap(game, "design-panel", [("lb-design-panel", "relative")])
        game.run("game.players[1].opened = nil game.players[1].clear_cursor()")
        # Select with the tool: the panel of a placement.
        game.call("tool", "select", 18, 16, 36, 30)
        snap(game, "panel", [("lb-panel", "screen")])
        game.call("gui_click", "lb-close-panel")

        # A conflict, and the window that settles it.
        game.call("place", "small-electric-pole", 31.5, 22.5, 0)
        game.call("edit_definition", design, {"op": "add", "element_id": "e_shot", "name": "inserter", "x": 10.5, "y": 0.5, "direction": 4,
                                              "settings": {}})
        time.sleep(2)
        game.call("gui_click", "lb-toggle")
        game.call("gui_tab", 2)
        snap(game, "main-placements-conflict", [("lb-frame", "screen")])
        game.call("gui_click", "lb-merge-open", {"instance": 1})
        snap(game, "merge", [("lb-merge", "screen")])
        close_all(game)
        game.call("merge_part_click", 1, False)
        snap(game, "merge-part", [("lb-merge-part", "screen")])
        close_all(game)

        # The editing area: the panel at the left, the picker, the loop dialog.
        game.call("gui_click", "lb-open-def", {"definition": design})
        time.sleep(2)
        snap(game, "editing-panel", [("lb-banner", "screen"), ("lb-toolbar", "screen")])
        game.call("picker_open", True)
        snap(game, "picker", [("lb-picker", "screen")])
        game.run("game.players[1].gui.screen['lb-picker'].destroy()")
        game.call("create_definition", "chestcell")
        game.call("edit_definition", "chestcell", {"op": "add", "element_id": "chest", "name": "iron-chest", "x": 0.5, "y": 0.5, "direction": 0,
                                                   "settings": {}})
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")
        game.call("link", design, "chestcell", 14, 0, 0)
        game.call("gui_click", "lb-open-def", {"definition": design})
        link = [l for l in game.call("links", design)["links"] if l["definition"] == "chestcell"][0]
        game.call("gui_click", "lb-loop-set", {"link": link["id"], "direction": "east"})
        snap(game, "repeat", [("lb-repeat", "screen")])
        game.call("gui_click", "lb-repeat-cancel")
        # Test parts: a supply and its window, an infinity chest and its panel.
        origin = game.call("lab_origin", design)
        sx, sy = origin["x"] + 20.5, origin["y"] + 6.5
        game.run("local s = game.surfaces['linked-blueprints-lab'] for i = 1, 6 do s.create_entity{name='transport-belt', "
                 "position={x=%s + i, y=%s}, direction=defines.direction.east, force=game.players[1].force} end" % (sx, sy))
        game.call("supply_place", "linked-blueprints-lab", sx, sy, 4, [{"name": "iron-plate"}], [{"name": "copper-plate"}])
        game.call("object_window_set", "linked-blueprints-lab", sx, sy, "iron-plate", "copper-plate")
        snap(game, "supply-window", [("lb-supply-window", "screen")])
        game.run("game.players[1].gui.screen['lb-supply-window'].destroy()")
        game.run("local s = game.surfaces['linked-blueprints-lab'] local c = s.create_entity{name='infinity-chest', position={x=%s, y=%s}, "
                 "force=game.players[1].force} game.players[1].opened = c" % (sx + 3.5, sy + 4.5))
        snap(game, "infinity-chest", [("lb-infinity-a", "relative"), ("lb-infinity-b", "relative")])
        game.run("game.players[1].opened = nil")
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")
        close_all(game)

        # Parameters: the example with formulas.
        game.call("import_text", FORMULA.read_text().strip())
        designs = {d["name"]: d for d in game.call("designs_overview")}
        parent = [d["id"] for d in game.call("designs_overview") if len(d["params"]) == 4][0]
        game.call("gui_click", "lb-open-def", {"definition": parent})
        time.sleep(2)
        snap(game, "editing-panel-params", [("lb-banner", "screen")])
        game.call("params_editor_open")
        snap(game, "params-list", [("lb-params", "screen")])
        game.call("gui_act", "lb-params", "lb-pm-add-open", "click")
        snap(game, "params-list-adding", [("lb-params", "screen")])
        game.call("gui_act", "lb-params", "lb-pm-add-open", "click")
        game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, 4)
        snap(game, "params-building", [("lb-params", "screen")])
        game.call("gui_act", "lb-params", "lb-pm-back", "click")
        game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, 1)
        snap(game, "params-number", [("lb-params", "screen")])
        game.call("gui_act", "lb-params", "lb-pm-back", "click")
        game.call("gui_act", "lb-params", "lb-pm-link-edit", "click")
        snap(game, "params-design-inside", [("lb-params", "screen")])
        game.call("gui_act", "lb-params", "lb-pm-back", "click")
        game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, 1)
        game.call("gui_act", "lb-params", "lb-pm-bind", "click")
        snap(game, "bind-strip", [("lb-bind-strip", "screen")])
        game.run("game.players[1].clear_cursor()")
        game.wait_ticks(20)
        game.call("gui_click", "lb-discard")
        close_all(game)
        placed = game.call("track", parent, 540.0, 4.0, 0)["instance"]
        game.run("game.players[1].teleport({x=545, y=10})")
        time.sleep(2)
        game.call("params_values_open", placed)
        snap(game, "params-values", [("lb-pp", "screen")])
        close_all(game)
        collect()
        print("taken:", TAKEN)
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
