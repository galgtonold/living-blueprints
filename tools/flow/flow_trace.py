"""Holds the model's flow on every belt tile of a blueprint against the game's: the blueprint is built and run as in flow_validation.py, the
items on each lane of each belt tile are counted over a minute of game time, and (belt speed x items on the tile) is the flow where the belt
is not backed up. Prints a map of where the model and the game differ and the worst tiles.

Usage: python tools/flow/flow_trace.py KEY LABEL_PART [--load F]
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import os
import sys

os.environ.setdefault("LB_INSTANCE", "t")

import flow_validation as fv  # noqa: E402
import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402


def main() -> int:
    key, want = sys.argv[1], sys.argv[2]
    fv.LOAD = float(sys.argv[sys.argv.index("--load") + 1]) if "--load" in sys.argv else 0.0
    text = (fv.SOURCE / f"{key}.txt").read_text()
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        if os.environ.get("LB_INSTANCE") != "p":  # (the Pyanodon instance has no client)
            pt.start_client()
            pt.wait_for_player(game)
        listed = game.call("fv_list", text)
        index = [e["index"] for e in listed if want in (e.get("label") or "")][0]
        # (built, fed and drained as the validation does it, see flow_validation.set_up)
        ready = fv.set_up(game, text, index, 700.0, 1400.0)
        if "skipped" in ready:
            print("skipped:", ready["skipped"])
            return 1
        box = ready["box"]
        for _ in range(int(os.environ.get("FLOW_WARM", fv.WARM)) // 600):
            game.call("fv_fuel", *box)
            game.wait_ticks(600)
        model = game.call("flow_report", *box)
        game.call("fv_sample_start", *box)
        for _ in range(fv.MEASURE // 600):
            game.call("fv_fuel", *box)
            game.wait_ticks(600)
        measured = game.call("fv_sample_read")
        tiles = model["tiles"]
        xs = [int(k.split(",")[0]) for k in measured]
        ys = [int(k.split(",")[1]) for k in measured]
        worst, count, good = [], 0, 0
        grid = {}
        for key_, m in measured.items():
            tile = tiles.get(key_)
            if not tile:
                continue
            marks = ""
            for name in ("left", "right"):
                density = m[name]
                packed = m["full_" + name] > 0.5
                flow = density * m["speed"]
                expected = fv.total(tile[name]["flow"])
                if packed:
                    marks += "F"
                    continue
                count += 1
                diff = flow - expected
                if abs(diff) <= max(0.75, 0.1 * m["speed"] * 4):
                    good += 1
                    marks += "."
                else:
                    marks += "+" if diff > 0 else "-"
                    worst.append((abs(diff), key_, name, round(flow, 2), round(expected, 2)))
            grid[key_] = marks
        print(f"{good} of {count} unpacked lanes agree (within 0.75/s or 10% of the belt's lane capacity); '.' agrees, '+' the game has more, '-' less, 'F' packed (not judged)")
        for row in range(min(ys), max(ys) + 1):
            line = ""
            for column in range(min(xs), max(xs) + 1):
                line += (grid.get(f"{column},{row}") or "  ") + " "
            print(f"{row} {line}")
        if "--tiles" in sys.argv:
            for spec in sys.argv[sys.argv.index("--tiles") + 1:]:
                if spec.startswith("--"):
                    break
                m, tile = measured.get(spec), tiles.get(spec)
                if m and tile:
                    print(f"tile {spec}: game left {m['left'] * m['speed']:.2f} right {m['right'] * m['speed']:.2f} (items per tile {m['left']:.2f} / {m['right']:.2f}, "
                          f"packed {m['full_left']:.2f} / {m['full_right']:.2f}); model left {tile['left']['flow']} right {tile['right']['flow']}")
        worst.sort(reverse=True)
        for entry in worst[:12]:
            print("worst:", entry)
    finally:
        rcon.close()
        t.stop_server()
        if os.environ.get("LB_INSTANCE") != "p":
            pt.stop_client()
    return 0


if __name__ == "__main__":
    sys.exit(main())
