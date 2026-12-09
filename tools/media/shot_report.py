"""Pictures of the top bar, the efficiency overlay and the tabs of the performance report on a real design (screenshots/report-*.png).
Usage: LB_INSTANCE=t python tools/media/shot_report.py [fixture]"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import sys
import time
from pathlib import Path

import integration_test as t
import player_test as pt
import screenshots as shots

shots.SHOTS = t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "lb-probe"
FIXTURES = (_paths.TOOLS / "fixtures")


def main() -> int:
    name = sys.argv[1] if len(sys.argv) > 1 else "circuit_belt_loop.txt"
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        time.sleep(3)
        game.call("ensure_character")
        design = game.call("import_text", (FIXTURES / name).read_text().strip())["ids"][-1]
        game.call("lab_open_player", design)
        time.sleep(5)
        game.call("wire_run")
        time.sleep(10)
        game.rcon.command("/lb-probe on")
        o = game.call("lab_origin", design)
        game.run(f"game.players[1].teleport({{x={o['x'] + 26}, y={o['y'] + 6}}}, 'living-blueprints-lab')")
        game.rcon.command("/c game.players[1].zoom = 0.9")
        game.call("gui_click", "lb-efficiency")
        game.call("flow_refresh_now")
        # (until the figures are worked out: done a slice a tick, they take a while on a large design)
        def report():
            r = game.call("flow_last_report")
            return r if isinstance(r, dict) else {}
        t.wait_until(lambda: report().get("machines") and not (report().get("debug") or {}).get("job"), 240)
        game.wait_ticks(60)
        shots.mark(game, "report-01-overlay")
        game.call("gui_click", "lb-dashboard-open")
        for index, tab in enumerate(("summary", "machines", "items"), 1):
            game.run(f"local f=game.players[1].gui.screen['lb-dashboard'] local function find(e) if e.name=='lb-dash-tabs' then return e end "
                     f"for _, c in pairs(e.children) do local r=find(c) if r then return r end end end find(f).selected_tab_index={index}")
            time.sleep(3)
            shots.mark(game, f"report-0{index + 1}-{tab}")
        print(shots.pick_pictures())
    finally:
        rcon.close()
        t.stop_server()
        pt.stop_client()
    return 0


if __name__ == "__main__":
    sys.exit(main())
