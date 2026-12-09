"""Pictures of the parameters windows, taken by the game itself in the test instance's windowed client.

No mouse or keyboard is used: the windows are opened through the test interface and the client's probe mod writes the
pictures (take_screenshot with the interface shown). Output: screenshots/params-*.png

Usage: python tools/media/shot_params.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import os
import pathlib
import sys
import time

os.environ.setdefault("LB_INSTANCE", "t")  # its own game, never the sample game

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402
import screenshots as shots  # noqa: E402

# (The tour looks in the sample game's folder; this instance has its own.)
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
        designs = {d["name"]: d for d in game.call("designs_overview")}
        parent = (designs.get("Design 1") or designs.get("Blueprint 1") or next(d for d in designs.values() if d["name"].endswith(" 1")))["id"]
        game.rcon.command("/lb-probe on")
        game.call("lab_open_player", parent)
        time.sleep(3)
        shots.mark(game, "params-01-editing-panel")
        game.call("params_editor_open")
        shots.mark(game, "params-02-list")
        game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, 4)
        shots.mark(game, "params-03-building-detail")
        game.call("gui_act", "lb-params", "lb-pm-link-edit", "click")
        shots.mark(game, "params-04-design-inside")
        game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, 1)
        shots.mark(game, "params-05-number-detail")
        print(shots.pick_pictures())
    finally:
        rcon.close()
        t.stop_server()
        pt.stop_client()
    return 0


if __name__ == "__main__":
    sys.exit(main())
