"""How long changing a parameter value of a placement takes, with a real example (tools/data/formula_example.txt).

Usage: python tools/perf_params.py
"""
import os
import pathlib
import sys
import time

os.environ.setdefault("LB_INSTANCE", "t")  # its own game, never the sample game

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

TEXT = pathlib.Path(__file__).with_name("data") / "formula_example.txt"


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        print(game.call("import_text", TEXT.read_text().strip()))
        designs = {d["name"]: d for d in game.call("designs_overview")}
        parent = designs["Design 1"]
        by_name = {p["name"]: p["id"] for p in parent["params"]}
        placed = game.call("track", parent["id"], 540.0, 4.0, 0)["instance"]
        game.wait_ticks(120)
        for name, values in (("count", [2, 4, 8, 16, 4, 1]), ("copper_number", [2, 3, 1]), ("circuit_count", [3, 6, 1])):
            for value in values:
                started = time.perf_counter()
                result = game.call("params_set", placed, {by_name[name]: value})
                took = time.perf_counter() - started
                print(f"{name} = {value}: {took * 1000:.0f} ms  {result}")
                if name == "count" and value == 4:
                    for item in game.call("instance_conflicts", placed):
                        print("   ", item)
        import collections
        def census():
            return dict(collections.Counter(e["name"] for e in game.call("entities", 500, -20, 700, 120)))
        print("before", census())
        for pole in ("small-electric-pole", "big-electric-pole", "medium-electric-pole"):
            print(pole, game.call("params_set", placed, {by_name["pole"]: pole}))
            print(census())
        print(game.call("instance_conflicts", placed))
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
