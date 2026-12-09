"""Pictures of the item picker and the main window (taken by the game itself in the test instance's client).
Usage: python tools/media/shot_main.py   Output: screenshots/main-*.png
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import os
import pathlib
import sys
import time

os.environ.setdefault("LB_INSTANCE", "t")

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402
import screenshots as shots  # noqa: E402

shots.SHOTS = t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "lb-probe"
TEXT = (_paths.TOOLS / "data") / "formula_example.txt"


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        time.sleep(3)
        game.call("ensure_character")
        game.call("import_text", TEXT.read_text().strip())
        for name, group, note in [
            ("Iron plates smelting column", "Smelting/Iron", "Four columns of furnaces fed from one belt, with a long note that is quite a bit too long for the row to show in full."),
            ("Copper plates", "Smelting/Copper", ""),
            ("Green circuits", "Mall", "Needs iron and copper plates"),
            ("Loose design", "", ""),
        ]:
            game.call("create_definition", name.lower().replace(" ", "_"))
            game.call("rename", name.lower().replace(" ", "_"), name)
            game.call("design_meta", name.lower().replace(" ", "_"), group, note)
        game.rcon.command("/lb-probe on")
        game.call("picker_open", True)
        shots.mark(game, "main-01-picker")
        game.call("picker_open", True, "intermediate-products", 320)
        shots.mark(game, "main-01b-picker-scroll")
        game.call("gui_click", "lb-toggle")
        shots.mark(game, "main-10-root")
        game.call("gui_click", "lb-folder-go", {"path": "Smelting/Iron"})
        shots.mark(game, "main-11-folder")
        game.call("gui_click", "lb-folder-go", {"path": ""})
        game.call("gui_click", "lb-view-grid", {"mode": "grid"})
        shots.mark(game, "main-12-grid")
        game.call("folder_set_meta", "Mall", "Shops", [{"type": "item", "name": "iron-plate"}, {"type": "item", "name": "copper-plate"}, {"type": "item", "name": "iron-gear-wheel"}])
        game.call("gui_click", "lb-view-grid", {"mode": "grid"})
        shots.mark(game, "main-12a-folder-icons")
        game.call("gui_click", "lb-new-folder")
        game.call("gui_type", "lb-folder-edit", "lb-fe-name", "Mall")
        game.call("gui_type", "lb-folder-edit", "lb-fe-description", "Shops and such")
        shots.mark(game, "main-12b-folder-dialog")
        game.call("gui_click", "lb-fe-cancel")
        game.call("gui_click", "lb-view-list", {"mode": "list"})
        game.call("gui_click", "lb-folder-go", {"path": ""})
        game.call("gui_click", "lb-search-toggle", {"field": "lb-design-search"})
        game.call("gui_type", "lb-frame", "lb-design-search", "plat")
        shots.mark(game, "main-13-search")
        game.call("gui_select_tab", 2)
        shots.mark(game, "main-14-placements")
        game.call("gui_select_tab", 3)
        shots.mark(game, "main-15-production")
        game.call("gui_click", "lb-toggle")
        designs = {d["name"]: d for d in game.call("designs_overview")}
        parent = designs["Design 1"]["id"]
        game.call("lab_open_player", parent)
        time.sleep(3)
        link = game.call("links", parent)["links"][0]
        game.call("gui_click", "lb-loop-set", {"link": link["id"], "direction": "east"})
        shots.mark(game, "main-20-repeat")
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-toggle")
        game.call("lab_open_player", parent)
        game.call("gui_click", "lb-meta-group-pick")
        shots.mark(game, "main-21-folder-picker")
        print(shots.pick_pictures())
    finally:
        rcon.close()
        t.stop_server()
        pt.stop_client()
    return 0


if __name__ == "__main__":
    sys.exit(main())
