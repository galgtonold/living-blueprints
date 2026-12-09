"""What the blueprint library offers a script in this game version: how many records the player's and the game's libraries hold and whether they can be written."""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import os

os.environ.setdefault("LB_INSTANCE", "t")  # its own game, never the sample game

import integration_test as t
import player_test as pt

rcon = t.start_server()
game = t.Game(rcon)
try:
    pt.start_client()
    pt.wait_for_player(game)
    game.call("ensure_character")
    print(game.call("library_probe"))
finally:
    rcon.close()
    t.stop_server()
    pt.stop_old_clients()
