"""A blueprint that has parameters, made from a blueprint string, shown in the game's blueprint window (host test client, no input).

Usage: python tools/ui/bp_params_probe.py
"""
import base64
import json
import os
import pathlib
import sys
import time
import zlib

os.environ.setdefault("LB_INSTANCE", "t")  # its own game, never the sample game
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent))
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402
import probe_debug as dbg  # noqa: E402

BLUEPRINT = {
    "blueprint": {
        "item": "blueprint",
        "label": "Smelting column",
        "description": "Recipe, count and belt tier are parameters.",
        "icons": [{"signal": {"name": "parameter-0"}, "index": 1}],
        "entities": [
            {"entity_number": 1, "name": "assembling-machine-2", "position": {"x": 1.5, "y": 1.5}, "recipe": "parameter-0"},
            {"entity_number": 2, "name": "inserter", "position": {"x": 3.5, "y": 1.5}, "direction": 4},
            {"entity_number": 3, "name": "parameter-1", "position": {"x": 4.5, "y": 1.5}},
        ],
        "parameters": [
            {"type": "id", "id": "parameter-0", "name": "Product", "quality-condition": {"quality": "normal", "comparator": "="}},
            {"type": "id", "id": "parameter-1", "name": "Belt"},
            {"type": "number", "number": "2", "variable": "count"},
        ],
        "version": 562949957353472,
    }
}


def encode(blueprint):
    return "0" + base64.b64encode(zlib.compress(json.dumps(blueprint).encode(), 9)).decode()


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        time.sleep(3)
        game.call("ensure_character")
        text = encode(BLUEPRINT)
        answer = game.run("local p = game.players[1] p.cursor_stack.set_stack{name='blueprint'} local code = p.cursor_stack.import_stack('%s') "
                          "rcon.print(tostring(code)) p.opened = p.cursor_stack" % text).strip()
        print("import code:", answer)
        game.wait_ticks(60)
        game.run('game.take_screenshot{player=1, path="ui/bpp-plain.png", show_gui=true, force_render=true}')
        game.wait_ticks(20)
        print("exported:", game.run("rcon.print(game.players[1].cursor_stack.export_stack():sub(1, 40))").strip())
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
