"""A blueprint put inside another one flipped stays flipped: it stands mirrored in the editor, is saved flipped, and is built mirrored where the
outer blueprint is placed (and the right way round again where the outer one is placed flipped too).

Usage: python tools/tests/flip_inside_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import sys

import integration_test as t
import player_test as pt

# (a corner no other suite uses)
AREA = (2740, -910, 2860, -800)


def children(game, definition_id):
    text = game.run("__living-blueprints__ local d = storage.lb.definitions[%s] local out = {} "
                    "for id, link in pairs(d and d.children or {}) do out[#out + 1] = {id = id, x = link.position.x, y = link.position.y, "
                    "rotation = link.rotation or 0, mirror = link.mirror or false} end "
                    "rcon.print(helpers.table_to_json({ list = out }))" % json.dumps(definition_id)).strip()
    return json.loads(text)["list"]


def side(entities):
    """Where the inserter stands beside the machine: 'right' or 'left' (None when either is missing)."""
    machine = next((e for e in entities if e["name"] == "assembling-machine-1"), None)
    arm = next((e for e in entities if e["name"] == "inserter"), None)
    if not (machine and arm):
        return None
    return "right" if arm["x"] > machine["x"] else "left"


def main() -> int:
    with pt.joined_game() as game:
        game.call("ensure_character")
        game.run("game.players[1].clear_cursor()")
        if game.call("lab_state")["open"]:
            game.call("discard_player")
            t.wait_until(lambda: not game.call("lab_state")["open"], 10)
        game.call("clear_area", *AREA)
        game.run("local tiles = {} for x = %d, %d do for y = %d, %d do tiles[#tiles + 1] = {name = 'grass-1', position = {x, y}} end end "
                 "game.surfaces.nauvis.set_tiles(tiles)" % (AREA[0], AREA[2] - 1, AREA[1], AREA[3] - 1))

        # The blueprint inside: a machine with an inserter on its right, taking out east.
        game.call("place", "assembling-machine-1", 2751.5, -898.5, 0, "iron-gear-wheel")
        game.call("place", "inserter", 2754.5, -898.5, 4)
        game.call("capture", "flchild", 2748, -902, 2758, -894)
        game.call("clear_area", *AREA)

        game.call("create_definition", "flparent")
        t.check("the outer blueprint opens for editing", game.call("lab_open_player", "flparent").get("ok") is True)
        game.call("lab_place", "flparent", "small-electric-pole", 5.5, 5.5, 0)
        game.call("lab_place_child", "flparent", "flchild", 20, 20, True)
        pending = t.wait_until(lambda: game.call("lab_pending_now")["pending"] >= 1)
        t.check("a blueprint placed flipped inside another is taken in, not refused", bool(pending))
        positions = game.call("lab_pending_now")["positions"]
        t.check("it is held flipped", len(positions) == 1 and positions[0]["mirror"] is True, positions)
        inside = [e for e in game.call("lab_entities", "flparent") if e["name"] in ("assembling-machine-1", "inserter")]
        t.check("it stands mirrored in the editor: the inserter on the machine's left", side(inside) == "left", inside)
        saved = game.call("lab_commit_player")
        t.check("the outer blueprint saves", bool(saved) and saved.get("ok", True) is not False, saved)
        links = children(game, "flparent")
        t.check("it is saved flipped", len(links) == 1 and links[0]["mirror"] is True, links)

        # The outer blueprint placed as it is: the one inside is built mirrored.
        game.run("game.players[1].teleport({x=2780, y=-880})")
        game.call("give", "flparent")
        before = [i["id"] for i in game.call("instances")]
        game.call("place_from_cursor", 2790, -870, 0)
        made = t.wait_until(lambda: [i for i in game.call("instances") if i["definition"] == "flparent" and i["id"] not in before])
        t.check("placing the outer blueprint is one placement", made and len(made) == 1, made)
        built = t.wait_until(lambda: side(game.call("entities", 2760, -900, 2830, -840)))
        t.check("the blueprint inside is built mirrored there", built == "left", game.call("entities", 2760, -900, 2830, -840))
        if made:
            state = game.call("instance", made[0]["id"])
            t.check("with nothing in conflict", state["conflicts"] == [], state)
        game.run("game.players[1].clear_cursor()")

        # Placed flipped too: the two flips undo each other.
        game.call("give", "flparent")
        before = [i["id"] for i in game.call("instances")]
        game.call("place_from_cursor", 2790, -830, 0, True)
        made = t.wait_until(lambda: [i for i in game.call("instances") if i["definition"] == "flparent" and i["id"] not in before])
        t.check("placed flipped, it is one placement as well", made and len(made) == 1, made)
        built = t.wait_until(lambda: side(game.call("entities", 2760, -860, 2830, -805)))
        t.check("and the blueprint inside stands the right way round again", built == "right", game.call("entities", 2760, -860, 2830, -805))
        if made:
            state = game.call("instance", made[0]["id"])
            t.check("with nothing in conflict either", state["conflicts"] == [], state)
        game.run("game.players[1].clear_cursor()")

        # Its string keeps the flip: exported, the link dropped and the string read back, the link is flipped again.
        text = game.call("export_text_json", ["flparent"])["text"]
        uuid = json.loads(game.run("__living-blueprints__ rcon.print(helpers.table_to_json({ u = storage.lb.definitions.flparent.uuid }))").strip())["u"]
        game.call("drop_links", "flparent")
        back = game.call("import_text", text, {"decisions": {uuid: "replace"}})
        links = children(game, "flparent")
        t.check("its string keeps the blueprint inside flipped", back.get("replaced") == 1 and len(links) == 1 and links[0]["mirror"] is True,
                (back, links))

        # Cut in the editor and pasted flipped again: it is the same blueprint inside, now the right way round.
        t.check("opened again", game.call("lab_open_player", "flparent").get("ok") is True)
        origin = game.call("lab_origin", "flparent")
        parts = [e for e in game.call("lab_entities", "flparent") if e["name"] in ("assembling-machine-1", "inserter") and not e["ghost"]]
        t.check("its parts stand there mirrored", side(parts) == "left", parts)
        if parts:
            xs, ys = [e["x"] for e in parts], [e["y"] for e in parts]
            game.call("lab_cut_paste", "flparent", min(xs) - 2, min(ys) - 2, max(xs) + 2, max(ys) + 2, 0, 0, True)
            game.call("place_from_cursor", origin["x"] + min(xs) + 15, origin["y"] + min(ys), 0, True)
            game.wait_ticks(70)
            pending = game.call("lab_pending_now")
            again = [e for e in game.call("lab_entities", "flparent") if e["name"] in ("assembling-machine-1", "inserter") and not e["ghost"]]
            t.check("pasted flipped it is still one blueprint inside, not loose parts", pending["pending"] == 0 and len(again) == 2,
                    (pending, again))
            t.check("and stands the right way round", side(again) == "right", again)
            game.call("lab_commit_player")
            links = children(game, "flparent")
            t.check("saved, the one link is no longer flipped and no part of it is loose",
                    len(links) == 1 and links[0]["mirror"] is False and len(game.call("definition", "flparent")["elements"]) == 1,
                    (links, game.call("definition", "flparent")))
        game.call("clear_area", *AREA)
    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
