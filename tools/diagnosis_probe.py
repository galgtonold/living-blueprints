"""Prints what the editor's production numbers say about a fixture: every machine with its share, what holds it back and the diagnosis, and the
report's biggest problems (the root causes). For finding out why a blueprint is diagnosed the way it is.
Usage: python tools/diagnosis_probe.py [fixture]"""
import json
import os
import sys
from pathlib import Path

os.environ.setdefault("LB_INSTANCE", "t")

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

FIXTURES = Path(__file__).with_name("fixtures")


def main() -> int:
    name = sys.argv[1] if len(sys.argv) > 1 else "rails_one_inserter.txt"
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        design = game.call("import_text", (FIXTURES / name).read_text().strip())["ids"][-1]
        game.call("lab_open_player", design)
        game.wait_ticks(120)
        game.call("wire_run")
        game.wait_ticks(120)
        game.call("flow_refresh_now")

        def report():
            r = game.call("flow_last_report")
            return r if isinstance(r, dict) else {}
        t.wait_until(lambda: report().get("machines") and not (report().get("debug") or {}).get("job"), 240)
        r = report()
        for m in r.get("machines", []):
            print(json.dumps({k: m.get(k) for k in ("name", "recipe", "x", "y", "crafts", "max", "limited_by", "diagnosis")}))
        print("CAUSES", json.dumps(game.call("root_causes", r.get("machines", [])), indent=1))
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
