"""Pictures of the import with a conflict and of the share button, taken by the game itself in the test instance's windowed client.

No mouse or keyboard is used: the windows are opened and filled through the test interface and the client's probe mod writes the pictures.
Output: screenshots/exchange-*.png

Usage: python tools/shot_exchange.py
"""
import os
import sys
import time

os.environ.setdefault("LB_INSTANCE", "t")  # its own game, never the sample game

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402
import screenshots as shots  # noqa: E402

shots.SHOTS = t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "lb-probe"


def add(game, design, element_id, name, x, y, settings=None):
    game.call("edit_definition", design, {"op": "add", "element_id": element_id, "name": name, "x": x, "y": y, "direction": 0, "settings": settings or {}})


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        time.sleep(3)
        game.call("ensure_character")
        game.call("create_definition", "ex_child")
        add(game, "ex_child", "c1", "inserter", 0.5, 0.5)
        add(game, "ex_child", "c2", "wooden-chest", 1.5, 0.5)
        game.call("rename", "ex_child", "Gear cell")
        game.call("create_definition", "ex_parent")
        add(game, "ex_parent", "p1", "assembling-machine-2", 1.5, 1.5, {"recipe": "iron-gear-wheel"})
        game.call("link", "ex_parent", "ex_child", 8, 0, 0)
        game.call("rename", "ex_parent", "Gear line")
        game.call("keep_export", ["ex_parent"])
        add(game, "ex_child", "c3", "iron-chest", 2.5, 0.5)
        game.rcon.command("/lb-probe on")
        game.call("gui_click", "lb-exchange", {})
        time.sleep(1)
        game.call("exchange_fill_kept")
        shots.mark(game, "exchange-01-window")
        game.call("gui_act", "lb-exchange-window", "lb-import-apply", "click")
        time.sleep(1)
        shots.mark(game, "exchange-02-conflict")
        game.call("gui_click", "lb-exchange-close", {})
        game.call("mp_enforce", True)
        me = game.call("mp_players")[0]["index"]
        game.call("mp_claim", me, "ex_parent")
        game.call("lab_open_player", "ex_parent")
        time.sleep(3)
        shots.mark(game, "exchange-03-share-button-private")
        game.call("mp_click", me, "lb-share", {"definition": "ex_parent"})
        time.sleep(1)
        game.call("gui_act", "lb-banner", "lb-share", "click") if False else None
        shots.mark(game, "exchange-04-share-button-shared")
        print(shots.pick_pictures())
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
