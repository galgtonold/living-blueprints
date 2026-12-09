"""Starts a shared game for playing by hand: the test server (instance t), the Steam client and a second, standalone client (the same two
windows tools/tests/mp_share_test.py uses), with a few designs to try co-editing on. Nothing is stopped when this script ends; stop with --stop.

Usage: python tools/mp_play.py          start (replaces a running test game of instance t, never the sample game)
       python tools/mp_play.py --stop   stop the server and both clients
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import os
import sys

os.environ.setdefault("LB_INSTANCE", "t")  # its own game, never the sample game

import integration_test as t  # noqa: E402
import mp_share_test as mp  # noqa: E402
import player_test as pt  # noqa: E402


def stop() -> None:
    mp.stop_second_client()
    pt.stop_old_clients()
    t.stop_server()


def main() -> int:
    if "--stop" in sys.argv:
        stop()
        print("stopped")
        return 0
    if not mp.SECOND_FACTORIO or not mp.SECOND_FACTORIO.exists():
        print("The second client needs the standalone Factorio (see tools/TESTING.md).")
        return 2
    rcon = t.start_server()
    game = t.Game(rcon)
    pt.start_client()
    pt.wait_for_player(game)
    mp.start_second_client()
    mp.wait_for_players(game, 2)
    found = mp.players(game)
    first = next(p["index"] for p in found.values() if p["name"] != mp.SECOND_NAME)
    second = found[mp.SECOND_NAME]["index"]
    game.call("mp_ensure_character", first)
    game.call("mp_ensure_character", second)
    # A few things to edit: a design with a design inside it, both shared, and one private design each.
    mp.build_world(game, 400.0, 400.0)
    alpha = game.call("mp_create_design", first, "Alpha (shared, has Gamma inside)", 400, 400, 404, 402)["id"]
    gamma = game.call("mp_create_design", first, "Gamma (inside Alpha)", 420, 400, 424, 402)["id"]
    game.call("mp_create_design", first, "Private of player 1", 410, 400, 414, 402)
    game.call("mp_create_design", second, "Private of player 2", 410, 400, 414, 402)
    game.call("link", alpha, gamma, 10, 0, 0)
    game.call("mp_click", first, "lb-share", {"definition": alpha})
    print("Two players are in one game:")
    for name, player in mp.players(game).items():
        print(f"  {name} (index {player['index']})")
    rcon.close()
    print("Open the mod's window (the toolbar button), then open 'Alpha' in both clients to edit it together.")
    print("Stop everything with: python tools/mp_play.py --stop")
    return 0


if __name__ == "__main__":
    sys.exit(main())
