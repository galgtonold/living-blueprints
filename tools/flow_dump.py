"""Builds a blueprint of the validation set as flow_validation.py does (supplies, drains, a minute of warm-up) and writes the model's graph as
Lua source to .itest/dumps/NAME.lua, to be replayed away from the game with lupa (flow.solve(dofile(...), { trace = ... })).

Usage: python tools/flow_dump.py KEY LABEL_PART NAME [--load F]
"""
import os
import sys

os.environ.setdefault("LB_INSTANCE", "t")

import flow_validation as fv  # noqa: E402
import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402


def main() -> int:
    key, want, name = sys.argv[1], sys.argv[2], sys.argv[3]
    load = float(sys.argv[sys.argv.index("--load") + 1]) if "--load" in sys.argv else 0.0
    text = (fv.SOURCE / f"{key}.txt").read_text()
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        listed = game.call("fv_list", text)
        index = [e["index"] for e in listed if want in (e.get("label") or "")][0]
        x, y = 700.0, 1400.0
        game.run("game.surfaces.nauvis.request_to_generate_chunks({x=%s, y=%s}, 6) game.surfaces.nauvis.force_generate_chunk_requests()" % (x + 40, y + 40))
        built = game.call("fv_build", text, index, x, y)
        area = built["area"]
        box = (area[0][0] - 3, area[0][1] - 3, area[1][0] + 3, area[1][1] + 3)
        pool = built["externals"] if built["externals"] else ["iron-plate", "copper-plate"]
        inputs = built["ends"]["inputs"]
        wanted = game.call("fv_needs", *box, inputs) if inputs else []
        for number, spot in enumerate(inputs):
            needs = [i for i in (wanted[number] if number < len(wanted) and isinstance(wanted[number], list) else []) if i in built["externals"]]
            left = [needs[0]] if needs else [pool[(2 * number) % len(pool)]]
            right = [needs[1]] if len(needs) > 1 else ([] if needs else ([pool[(2 * number + 1) % len(pool)]] if len(pool) > 1 else []))
            rate = round(load * spot.get("capacity", 7.5), 3) if load else 0
            game.call("supply_make", spot["x"], spot["y"], fv.DIRECTIONS[spot["direction"]], left, right, rate, rate)
        for spot in game.call("flow_report", *box).get("open_ends", []):
            try:
                game.call("supply_make", spot["x"], spot["y"], fv.DIRECTIONS[spot["direction"]], [], [], 0, 0)
            except Exception:
                pass
        game.run("game.speed = 8")
        for _ in range(fv.WARM // 600):
            game.call("fv_fuel", *box)
            game.wait_ticks(600)
        game.call("fv_dump", *box)
        folder = fv.ROOT / ".itest" / "dumps"
        folder.mkdir(parents=True, exist_ok=True)
        source = (fv.ROOT / ".itest" / "data-t" / "script-output" / "flow_dump.lua").read_text()
        (folder / f"{name}.lua").write_text(source)
        print("written", folder / f"{name}.lua", len(source), "characters")
    finally:
        rcon.close()
        t.stop_server()
        fv.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
