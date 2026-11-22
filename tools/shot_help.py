"""Pictures of the help window (taken by the game itself in the test instance's client).
Usage: python tools/shot_help.py   Output: screenshots/help-*.png
"""
import os
import sys
import time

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
        time.sleep(3)
        game.call("ensure_character")
        game.rcon.command("/lb-probe on")
        game.call("gui_click", "lb-toggle")
        game.call("gui_click", "lb-help-open", {"page": "linked-blueprints"})
        shots.mark(game, "help-01-overview")
        for page in ("placements", "production", "parameters"):
            game.call("gui_click", "lb-help-page-" + page, {"page": page})
            shots.mark(game, "help-02-" + page)
        print(shots.pick_pictures())
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
