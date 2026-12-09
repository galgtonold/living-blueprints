"""A close picture of the production numbers at the belt ends in the editor, rendered by the game itself (take_screenshot: a place, a zoom and a
size of our choosing), for the help page "Production in the editor".
Usage: python tools/media/shot_numbers.py   Output: graphics/help/numbers.png
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import os
import pathlib
import shutil
import sys
import time

os.environ.setdefault("LB_INSTANCE", "t")

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

FIXTURES = (_paths.TOOLS / "fixtures")
OUT = _paths.ROOT / "graphics" / "help" / "numbers.png"


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        time.sleep(3)
        game.call("ensure_character")
        design = game.call("import_text", (FIXTURES / "science_red_green.txt").read_text().strip())["ids"][-1]
        game.call("lab_open_player", design)
        game.wait_ticks(120)
        game.call("wire_run")
        game.wait_ticks(300)
        game.call("flow_refresh_now")
        t.wait_until(lambda: game.last_flow_report().get("machines") and not (game.last_flow_report().get("debug") or {}).get("job"), 240)
        game.wait_ticks(120)
        # (the right end of the blueprint: where its belts leave, with the numbers of what arrives there)
        where = game.rcon.command(
            "/sc __living-blueprints__ local lab = package.loaded['__living-blueprints__/runtime/lab.lua'] "
            "local o = lab.origin_of('%s') local l, t, r, b = lab.extent('%s') "
            "rcon.print((o.x + r - 5) .. ',' .. (o.y + (t + b) / 2))" % (design, design)).strip()
        x, y = (float(v) for v in where.split(","))
        target = t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "lb-numbers.png"
        if target.exists():
            target.unlink()
        game.run("game.take_screenshot({ player = 1, by_player = 1, surface = 'living-blueprints-lab', position = { %f, %f }, "
                 "resolution = { 1400, 760 }, zoom = 1.6, path = 'lb-numbers.png', show_entity_info = true, show_gui = false })" % (x, y))
        t.wait_until(lambda: target.exists() and target.stat().st_size > 0, 30, 0.5)
        time.sleep(1)
        shutil.copyfile(target, OUT)
        print(OUT)
    finally:
        rcon.close()
        t.stop_server()
        pt.stop_client()
    return 0


if __name__ == "__main__":
    sys.exit(main())
