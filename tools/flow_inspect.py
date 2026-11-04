"""Builds one blueprint of the validation set and prints the model's flow per belt tile as a grid, to see where a figure goes wrong.

Usage: python tools/flow_inspect.py KEY INDEX
"""
import os
import sys

os.environ.setdefault("LB_INSTANCE", "t")

import flow_validation as fv  # noqa: E402
import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402


def main() -> int:
    key, index = sys.argv[1], int(sys.argv[2])
    text = (fv.SOURCE / f"{key}.txt").read_text()
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        x, y = 700.0, 1400.0
        game.run("game.surfaces.nauvis.request_to_generate_chunks({x=%s, y=%s}, 6) game.surfaces.nauvis.force_generate_chunk_requests()" % (x + 40, y + 40))
        built = game.call("fv_build", text, index, x, y)
        ends = built["ends"]
        pool = built["externals"] if isinstance(built["externals"], list) and built["externals"] else ["iron-plate", "copper-plate"]
        for number, spot in enumerate(ends["inputs"]):
            left = [pool[(2 * number) % len(pool)]]
            right = [pool[(2 * number + 1) % len(pool)]] if len(pool) > 1 else []
            game.call("supply_make", spot["x"], spot["y"], fv.DIRECTIONS[spot["direction"]], left, right, 0, 0)
        for spot in ends["outputs"]:
            game.call("supply_make", spot["x"], spot["y"], fv.DIRECTIONS[spot["direction"]], [], [], 0, 0)
        area = built["area"]
        print("inputs", [(int(i["x"] // 1), int(i["y"] // 1), i["direction"]) for i in ends["inputs"]])
        print("outputs", [(int(i["x"] // 1), int(i["y"] // 1), i["direction"]) for i in ends["outputs"]])
        model = game.call("flow_report", area[0][0] - 3, area[0][1] - 3, area[1][0] + 3, area[1][1] + 3)
        tiles = model["tiles"]
        xs = [int(k.split(",")[0]) for k in tiles]
        ys = [int(k.split(",")[1]) for k in tiles]
        print("each cell: total items a second on the tile (left lane + right lane), '.' nothing")
        for row in range(min(ys), max(ys) + 1):
            line = ""
            for column in range(min(xs), max(xs) + 1):
                tile = tiles.get(f"{column},{row}")
                if not tile:
                    line += "    ."
                else:
                    value = fv.total(tile["left"]["flow"]) + fv.total(tile["right"]["flow"])
                    line += f"{value:5.1f}"
            print(line)
        print("lost:", model.get("lost"))
        print("notes:", model["notes"], "error:", model.get("error"))
    finally:
        rcon.close()
        t.stop_server()
        fv.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
