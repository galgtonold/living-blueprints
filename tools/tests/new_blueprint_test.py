"""A new blueprint starts out right: one made by selecting an area is named and shown after what it makes at once, and a plain blueprint placed
in the world keeps its grid snapping when it becomes a blueprint.

Usage: python tools/tests/new_blueprint_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import sys

import integration_test as t
import player_test as pt


def stored(game, definition_id, key):
    text = game.run("__living-blueprints__ local d = storage.lb.definitions[%s] "
                    "rcon.print(helpers.table_to_json({ value = d and d.%s or false }))" % (json.dumps(definition_id), key)).strip()
    return json.loads(text)["value"]


def main() -> int:
    with pt.joined_game() as game:
        game.call("ensure_character")
        game.run("game.players[1].clear_cursor()")

        # ---- selecting an area: named after what it makes, with its icon, as it opens
        game.call("clear_area", 900, 0, 930, 20)
        game.call("place", "assembling-machine-1", 905.5, 5.5, 0, "iron-gear-wheel")
        game.call("place", "inserter", 908.5, 5.5, 4)
        game.call("tool", "alt", 900, 0, 930, 20)
        opened = t.wait_until(lambda: game.call("lab_state")["open"], 30)
        t.check("selecting an area opens the new blueprint in the editor", bool(opened))
        design = game.call("lab_state")["open"]
        name = game.call("links", design)["name"] if design else ""
        t.check("it is named after what it makes from the start, not Blueprint N",
                "gear" in name.lower() and not name.startswith("Blueprint"), name)
        icons = stored(game, design, "icons") if design else []
        t.check("and shown with the item it makes", isinstance(icons, list) and len(icons) == 1 and icons[0].get("name") == "iron-gear-wheel", icons)
        meta = game.call("lab_meta_now")
        t.check("the editing panel shows the same name and icon", meta.get("name") == name and meta.get("auto") is True
                and [i.get("name") for i in meta.get("icons") or []] == ["iron-gear-wheel"], meta)
        game.call("discard_player")
        t.wait_until(lambda: not game.call("lab_state")["open"], 10)

        # ---- a plain blueprint with absolute snapping placed in the world
        game.call("clear_area", 960, 0, 1000, 40)
        game.rcon.command('/c local p = game.players[1] p.teleport({x=970, y=-5}) p.clear_cursor() p.cursor_stack.set_stack{name="blueprint"} '
                          'local s = p.cursor_stack '
                          's.set_blueprint_entities{{entity_number=1,name="transport-belt",position={x=0.5,y=0.5}},'
                          '{entity_number=2,name="transport-belt",position={x=1.5,y=0.5}},'
                          '{entity_number=3,name="inserter",position={x=3.5,y=0.5}}} '
                          's.blueprint_snap_to_grid = {x=8, y=6} s.blueprint_absolute_snapping = true '
                          's.blueprint_position_relative_to_grid = {x=3, y=2}')
        before = len(game.call("instances"))
        game.call("place_from_cursor", 980.5, 10.5, 0)
        t.wait_until(lambda: len(game.call("instances")) == before + 1, 6)
        made = game.call("instances")
        t.check("the plain blueprint becomes a tracked blueprint", len(made) == before + 1, made)
        adopted = made[-1]["definition"] if len(made) == before + 1 else None
        snap = stored(game, adopted, "snap") if adopted else False
        t.check("it keeps the blueprint's grid size and absolute snapping",
                isinstance(snap, dict) and snap.get("x") == 8 and snap.get("y") == 6 and snap.get("absolute") is True, snap)
        anchor = made[-1]["anchor"] if adopted else {}
        t.check("its grid lies where the game put the placement", isinstance(snap, dict) and anchor
                and snap.get("rx") == int(anchor["x"]) % 8 and snap.get("ry") == int(anchor["y"]) % 6, (snap, anchor))
        mirror = game.call("mirror_snap", adopted) if adopted else {}
        t.check("its blueprint snaps the same way", mirror.get("x") == 8 and mirror.get("y") == 6 and mirror.get("absolute") is True, mirror)
        game.run("game.players[1].clear_cursor()")

    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
