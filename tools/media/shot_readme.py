"""The pictures of the README: a blueprint in the editor with its production numbers (taken by the game itself in the test instance's client).
Usage: python tools/media/shot_readme.py   Output: screenshots/readme-*.png (the README's are copies in docs/images)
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
FIXTURES = (_paths.TOOLS / "fixtures")


def main() -> int:
    name = next((a for a in sys.argv[1:] if a.endswith(".txt")), "science_red_green.txt")
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        time.sleep(3)
        game.call("ensure_character")
        design = game.call("import_text", (FIXTURES / name).read_text().strip())["ids"][-1]
        game.call("lab_open_player", design)
        game.wait_ticks(120)
        game.call("wire_run")
        game.wait_ticks(300)
        game.call("flow_refresh_now")
        t.wait_until(lambda: game.last_flow_report().get("machines") and not (game.last_flow_report().get("debug") or {}).get("job"), 240)
        # (the camera on the middle of what is built, a little out)
        origin = game.call("lab_origin", design)
        # (--right: close on the right end of the blueprint, where the numbers at the belt ends are; otherwise all of it)
        right = "--right" in sys.argv
        box = game.rcon.command("/sc __living-blueprints__ local o = storage.lb.lab.open[1] local b = o and o.box "
                                "rcon.print(b and (%s .. ',' .. (b.top + b.bottom) / 2) or '')" % ("b.right - 6" if right else "(b.left + b.right) / 2")).strip()
        if box:
            x, y = box.split(",")
            game.run(f"game.players[1].teleport({{x={float(x)}, y={float(y)}}})")
        game.run("game.players[1].zoom = %s" % ("2.2" if right else "0.9"))
        game.rcon.command("/lb-probe on")
        shots.mark(game, "readme-editor-right" if "--right" in sys.argv else "readme-editor")
        print(shots.pick_pictures(), origin)
    finally:
        rcon.close()
        t.stop_server()
        pt.stop_client()
    return 0


if __name__ == "__main__":
    sys.exit(main())
