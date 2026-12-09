"""A picture of the window that explains the first plain blueprint a player placed being linked (taken by the game itself in the test client).
Usage: python tools/media/shot_adopt.py   Output: screenshots/adopt-*.png
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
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
        rcon.command('/c local p = game.players[1] p.clear_cursor() p.cursor_stack.set_stack{name="blueprint"} '
                     'p.cursor_stack.set_blueprint_entities{{entity_number=1,name="transport-belt",position={x=0.5,y=0.5}},'
                     '{entity_number=2,name="transport-belt",position={x=1.5,y=0.5}},'
                     '{entity_number=3,name="inserter",position={x=3.5,y=0.5}}}')
        game.call("place_from_cursor", 8.5, 4.5, 0)
        t.wait_until(lambda: game.run("rcon.print(tostring(game.players[1].gui.screen['lb-adopt-explain'] ~= nil))").strip() == "true", 10)
        game.run("game.players[1].clear_cursor()")
        shots.mark(game, "adopt-01-explained")
        print(shots.pick_pictures())
    finally:
        rcon.close()
        t.stop_server()
        pt.stop_client()
    return 0


if __name__ == "__main__":
    sys.exit(main())
