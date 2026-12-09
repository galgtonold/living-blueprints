"""A blueprint string (file) imported, opened, wired up: the flow report as the efficiency view sees it (machines, reasons, ends).
Usage: LB_INSTANCE=t python tools/tests/design_probe.py tools/fixtures/<file>"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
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
        game.call("import_text", text)
        design = game.call("designs_overview")[0]["id"]
        print("open", game.call("lab_open_player", design))
        time.sleep(5)
        print("wire", game.call("wire_run"))
        time.sleep(12)
        game.call("flow_refresh_now")
        time.sleep(6)
        report = game.call("flow_last_report")
        for m in sorted(report.get("machines", []), key=lambda m: (m["y"], m["x"])):
            print(m["recipe"], m["x"], m["y"], m["crafts"], m["max"], m.get("limited_by"), json.dumps(m.get("diagnosis")), json.dumps(m.get("debug")) if len(sys.argv) > 2 else "")
        for e in report.get("ends", []):
            print("end", e)
        print("failed", report.get("failed"))
    finally:
        rcon.close()
        t.stop_server()
        pt.stop_client()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
