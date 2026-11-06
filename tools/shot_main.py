"""Pictures of the item picker and the main window (taken by the game itself in the test instance's client).
Usage: python tools/shot_main.py   Output: screenshots/main-*.png
"""
import os
import pathlib
import sys
import time

os.environ.setdefault("LB_INSTANCE", "t")

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402
import screenshots as shots  # noqa: E402

shots.SHOTS = t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "lb-probe"
TEXT = pathlib.Path(__file__).with_name("data") / "formula_example.txt"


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
        game.call("gui_click", "lb-view-list", {"mode": "list"})
        game.call("gui_click", "lb-folder-go", {"path": ""})
        game.call("gui_click", "lb-search-toggle", {"field": "lb-design-search"})
        game.call("gui_type", "lb-frame", "lb-design-search", "plat")
        shots.mark(game, "main-13-search")
        game.call("gui_select_tab", 2)
        shots.mark(game, "main-14-placements")
        game.call("gui_select_tab", 3)
        shots.mark(game, "main-15-production")
        print(shots.pick_pictures())
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
