"""Opens a design made from a blueprint string in the editing area and compares what stands there with the design's parts."""
import collections
import sys
import time

import integration_test as t
import player_test as pt


def main() -> int:
    text = open(sys.argv[1]).read().strip()
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        print(game.call("import_text", text))
        design = [d for d in game.call("designs_overview")][0]["id"]
        els = game.call("definition", design)["elements"]
        print("opened", game.call("lab_open_player", design))
        time.sleep(4)
        origin = game.call("lab_origin", design)
        ents = [e for e in game.call("lab_entities", design) if e["name"] != "iron-ore"]
        have = collections.Counter((e["name"], round(e["x"], 1), round(e["y"], 1)) for e in ents)
        want = collections.Counter((e["name"], round(e["x"], 1), round(e["y"], 1)) for e in els)
        # (the design's parts are at their own positions from the origin of the editing area)
        shifts = collections.Counter()
        for (n, x, y) in want:
            for (hn, hx, hy) in have:
                if hn == n:
                    shifts[(round(hx - x, 1), round(hy - y, 1))] += 1
        shift = shifts.most_common(1)[0][0]
        missing = [k for k in want if (k[0], round(k[1] + shift[0], 1), round(k[2] + shift[1], 1)) not in have]
        print("shift", shift, "parts", len(want), "standing", len(have), "not where the design has them:", collections.Counter(k[0] for k in missing))
        print(sorted(missing)[:6])
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
