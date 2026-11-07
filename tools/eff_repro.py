"""A blueprint opened in the editing area, wired up, and what the flow figures say of its machines.
Usage: python tools/eff_repro.py <file with the blueprint string>"""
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
        game.call("create_definition", "host")
        game.call("lab_open_player", "host")
        time.sleep(3)
        o = game.call("lab_origin", "host")
        x, y = o["x"] + 30, o["y"] + 30
        game.run(f"game.players[1].teleport({{x={x}, y={y}}}, 'linked-blueprints-lab')")
        game.run(f"local s=game.players[1].cursor_stack s.set_stack('blueprint') s.import_stack([[{text}]])")
        print("paste", game.call("paste_held", x, y))
        design = "host"
        time.sleep(4)
        def report():
            r = game.call("flow_last_report")
            return r if isinstance(r, dict) else {}
        def show(label):
            rep = report()
            print(label, [(m["recipe"], m["crafts"], m["max"], m["limited_by"]) for m in rep.get("machines", [])])
        t.wait_until(lambda: report().get("machines"), 20)
        show("before wiring")
        print("wire", game.call("wire_run"))
        time.sleep(3)
        game.call("gui_click", "lb-efficiency")
        time.sleep(6)
        show("after wiring")
        print(collections.Counter(e["name"] for e in game.call("lab_entities", design)))
        print([(e["name"], e.get("recipe"), e["ghost"]) for e in game.call("lab_entities", design) if "assembling" in e["name"]])
        for d in game.call("designs_overview"):
            full = game.call("definition", d["id"])
            print(d["name"], [(e["name"], (e.get("settings") or {}).get("recipe")) for e in full["elements"] if "assembling" in e["name"]])
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
