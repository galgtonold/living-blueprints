"""A blueprint inside another one that has nothing left in it: emptied in its own editor, or every part of it taken away in the one around
it. It must not stay behind as an empty box with a name in the editor.

A windowed client joins the headless server, so the editing area is a real player's.
Usage: python tools/tests/empty_child_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import sys

import integration_test as t
import player_test as pt


def destroy_in_slot(game, definition_id, names):
    """Destroys the entities of the given names in a design's editing area (as if the player removed them)."""
    return game.rcon.command(
        "/c __living-blueprints__ local s = game.surfaces['living-blueprints-lab'] local o = storage.lb.lab.slots['%s'] local n = 0 "
        "for _, e in pairs(s.find_entities_filtered{area={{o.x-1,o.y-1},{o.x+60,o.y+60}}, name=%s}) do e.destroy() n = n + 1 end "
        "rcon.print(n)" % (definition_id, "{" + ",".join("'%s'" % n for n in names) + "}")).strip()


def overrides(game, parent):
    """The parts each link of `parent` takes away: link id -> number of parts marked removed."""
    out = game.rcon.command(
        "/c __living-blueprints__ local d = storage.lb.definitions['%s'] local t = {} "
        "for id, l in pairs(d.children or {}) do local n = 0 for _, c in pairs(l.part_overrides or {}) do "
        "if type(c) == 'table' and c.removed then n = n + 1 end end t[id] = n end rcon.print(helpers.table_to_json(t))" % parent).strip()
    return json.loads(out) if out.startswith("{") else out


def main() -> int:
    with pt.joined_game() as game:
        game.call("ensure_character")
        game.run("game.players[1].teleport({x=20, y=20})")

        def make(name, own):
            game.call("clear_area", 620, 40, 660, 70)
            for entity, x, y in own:
                game.call("place", entity, x, y, 0)
            made = game.call("create_design", name, 620, 40, 630, 50)["id"]
            game.call("clear_area", 620, 40, 660, 70)
            return made

        # ---- every part of the blueprint inside taken away in the editor of the one around it, and saved at once (before the editor's
        # timer looked at it)
        child = make("Two belts", [("transport-belt", 625.5, 44.5), ("transport-belt", 626.5, 44.5)])
        parent = make("Holder", [("small-electric-pole", 621.5, 41.5)])
        game.call("link", parent, child, 10, 10, 0)
        game.call("lab_open_player", parent)
        t.check("the parent opens with its blueprint inside", len(game.call("lab_child_boxes")) == 1, game.call("lab_child_boxes"))
        removed = destroy_in_slot(game, parent, ["transport-belt"])
        game.call("lab_commit_player")
        t.check("saved with every part of the blueprint inside taken away, the link is gone",
                len(game.call("links", parent)["links"]) == 0, (removed, game.call("links", parent), overrides(game, parent)))

        # ---- the same, taken away over two saves
        game.call("link", parent, child, 10, 10, 0)
        game.call("lab_open_player", parent)
        game.call("lab_prune")
        game.rcon.command("/c __living-blueprints__ local s = game.surfaces['living-blueprints-lab'] local o = storage.lb.lab.slots['%s'] "
                          "local b = s.find_entities_filtered{area={{o.x-1,o.y-1},{o.x+60,o.y+60}}, name='transport-belt'} b[1].destroy()" % parent)
        game.call("lab_commit_player")
        t.check("one part taken away: the link stays, with that part taken away",
                len(game.call("links", parent)["links"]) == 1 and list(overrides(game, parent).values()) == [1], overrides(game, parent))
        game.call("lab_open_player", parent)
        boxes = game.call("lab_child_boxes")
        game.call("lab_prune")
        destroy_in_slot(game, parent, ["transport-belt"])
        game.call("lab_prune")
        game.call("lab_commit_player")
        t.check("the last part taken away in a later edit: the link is gone",
                len(game.call("links", parent)["links"]) == 0, (game.call("links", parent), overrides(game, parent)))

        # ---- a link that a save made before this fix kept with every part taken away: no empty box in the editor, and it goes on Save
        game.call("link", parent, child, 10, 10, 0)
        ids = [e["id"] for e in game.call("definition", child)["elements"]]
        game.call("edit_definition", parent, {"op": "link_overrides", "overrides": {i: {"removed": True} for i in ids}})
        game.call("lab_open_player", parent)
        boxes = game.call("lab_child_boxes")
        t.check("a blueprint inside with every part taken away has no box in the editor", boxes == [], boxes)
        saved = game.call("lab_commit_player")
        t.check("and saving drops its link", len(game.call("links", parent)["links"]) == 0, (saved, game.call("links", parent), overrides(game, parent)))

        # ---- the blueprint inside emptied in its own editor
        game.call("link", parent, child, 10, 10, 0)
        game.call("lab_open_player", child)
        destroy_in_slot(game, child, ["transport-belt"])
        committed = game.call("lab_commit_player")
        emptied = game.call("definition", child)
        t.check("the blueprint inside is saved empty", len(emptied.get("elements", [])) == 0, (committed, emptied))
        game.call("lab_open_player", parent)
        boxes = game.call("lab_child_boxes")
        t.check("the parent's editor shows no box for an empty blueprint inside", boxes == [], boxes)
        game.call("lab_commit_player")
        t.check("saving the parent keeps the link to the empty blueprint (it may be filled again)",
                len(game.call("links", parent)["links"]) == 1, game.call("links", parent))
        game.call("clear_area", 620, 40, 660, 70)

    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
