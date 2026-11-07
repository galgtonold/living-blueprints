"""Pasting the blueprint of a design (it carries the design's tags) into the editing area of another design.
Usage: python tools/tag_repro.py <blueprint string of a design's blueprint>"""
import base64
import collections
import json
import sys
import time
import zlib

import integration_test as t
import player_test as pt


def retag(text, design_id, elements):
    """The blueprint with its tags naming `design_id` and its parts' ids (matched by name and place)."""
    data = json.loads(zlib.decompress(base64.b64decode(text[1:])))
    entities = data["blueprint"]["entities"]
    cand = collections.Counter()
    for e in entities:
        for el in elements:
            if el["name"] == e["name"]:
                cand[(round(el["x"] - e["position"]["x"], 2), round(el["y"] - e["position"]["y"], 2))] += 1
    shift = cand.most_common(1)[0][0]
    index = {(el["name"], round(el["x"], 2), round(el["y"], 2)): el["id"] for el in elements}
    for e in entities:
        key = (e["name"], round(e["position"]["x"] + shift[0], 2), round(e["position"]["y"] + shift[1], 2))
        e["tags"] = dict(e.get("tags") or {}, lb_def=design_id, lb_el=index.get(key, "none"), lb_total=len(entities))
    return "0" + base64.b64encode(zlib.compress(json.dumps(data).encode())).decode()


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
        elements = game.call("definition", design)["elements"]
        tagged = text if len(sys.argv) > 2 else retag(text, design, elements)
        game.call("create_definition", "host")
        game.call("lab_open_player", "host")
        time.sleep(3)
        o = game.call("lab_origin", "host")
        x, y = o["x"] + 30, o["y"] + 30
        game.run(f"game.players[1].teleport({{x={x}, y={y}}}, 'linked-blueprints-lab')")
        game.run(f"local s=game.players[1].cursor_stack s.set_stack('blueprint') s.import_stack([[{tagged}]])")
        print("paste", game.call("paste_held", x, y))
        time.sleep(5)
        print(collections.Counter((e["name"], e["ghost"]) for e in game.call("lab_entities", "host")))
        print("pending", game.call("pending_link_ids"))
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
