"""How the flow progress bar goes after a change in a real design: prints (tick, value) of every step. Usage: LB_INSTANCE=t python tools/progress_probe.py [fixture]"""
import json
import sys
import time
from pathlib import Path

import integration_test as t
import player_test as pt

FIXTURES = Path(__file__).with_name("fixtures")


def main() -> int:
    name = sys.argv[1] if len(sys.argv) > 1 else "circuit_belt_loop.txt"
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        game.call("import_text", (FIXTURES / name).read_text().strip())
        design = game.call("designs_overview")[-1]["id"]
        game.call("lab_open_player", design)
        time.sleep(5)
        game.call("wire_run")
        time.sleep(12)
        game.call("progress_log", True)
        game.run("local s=game.surfaces['linked-blueprints-lab'] local e=s.find_entities_filtered{name='inserter'}[1] "
                 "e.inserter_stack_size_override = 2 + (e.inserter_stack_size_override or 0) % 3")
        time.sleep(14)
        log = game.call("progress_log")
        print("steps", len(log))
        last = None
        for tick, value in log:
            if last is None or value != last[1] or tick - last[0] > 20:
                print(tick - log[0][0], value)
            last = (tick, value)
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
