"""A foreign blueprint pasted into the editing area: which of its parts end up in the design made of it.
Usage: python tools/paste_repro.py <file with the blueprint string>"""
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
        origin = game.call("lab_origin", "host")
        print("origin", origin)
        game.run(f"local s=game.players[1].cursor_stack s.set_stack('blueprint') print(s.import_stack([[{text}]]))")
        x, y = origin["x"] + 30, origin["y"] + 30
        print("player", game.run("rcon.print(serpent.line(game.players[1].position)..game.players[1].surface.name)"))
        game.run(f"game.players[1].teleport({{x={x}, y={y}}}, 'linked-blueprints-lab')")
        print("player", game.run("rcon.print(serpent.line(game.players[1].position)..game.players[1].surface.name)"))
        print(game.call("paste_held", x, y))
        print("right after", collections.Counter(e["name"] for e in game.call("lab_entities", "host")))
        time.sleep(3)
        state = game.call("lab_entities", "host")
        print("in the lab", collections.Counter((e["name"], e["ghost"]) for e in state)); print("drills", sorted((e["x"], e["y"]) for e in state if e["name"]=="electric-mining-drill")[:6], "belts", sorted((e["x"], e["y"]) for e in state if e["name"]=="fast-transport-belt")[:3], "poles", sorted((e["x"], e["y"]) for e in state if e["name"]=="medium-electric-pole")[:3])
        links = game.call("lab_state")
        print(str(links)[:600])
        links = game.call("lab_pending_links") if False else None
        print("finish debug", game.call("finish_debug"))
        ids = game.call("pending_link_ids")
        print("pending links", ids)
        for link in ids:
            game.call("gui_click", "lb-drop-link", {"link": link})
        time.sleep(2)
        state = game.call("lab_entities", "host")
        print("after dropping the link", collections.Counter((e["name"], e["ghost"]) for e in state))
        for d in game.call("designs_overview"):
            full = game.call("definition", d["id"])
            print(d["name"], collections.Counter(e["name"] for e in full["elements"]))
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
