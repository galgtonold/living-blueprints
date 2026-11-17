"""A picture of the research window of the editing area (taken by the game itself in the test instance's client).
Usage: python tools/shot_research.py   Output: screenshots/research-*.png
"""
import os
import sys

os.environ.setdefault("LB_INSTANCE", "t")

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402
import screenshots as shots  # noqa: E402

shots.SHOTS = t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "lb-probe"


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        game.call("create_definition", "research_look")
        game.call("lab_open_player", "research_look")
        game.wait_ticks(60)
        game.rcon.command("/lb-probe on")
        game.call("gui_click", "lb-research-open")
        game.wait_ticks(30)
        shots.mark(game, "research-01-window")
        print(shots.pick_pictures())
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
