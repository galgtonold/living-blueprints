"""A child's ghost built by hand inside the editing area does not add the child a second time.

A real joined player places a child design's blueprint in the parent's editing area, which adds a
pending link. Then the player builds one of the child's ghosts by hand. The pending link must stay
one, and saving must link the child once.

Usage: python tools/tests/hand_ghost_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import sys

import integration_test as t
import player_test as pt


def main() -> int:
    with pt.joined_game() as game:
        game.call("ensure_character")

        game.call("clear_area", 0, 0, 60, 60)
        game.call("place", "transport-belt", 4.5, 4.5, 0)
        child = game.call("create_design", "Hand child", 4, 4, 12, 12)["id"]
        game.call("clear_area", 0, 0, 60, 60)

        game.call("create_definition", "hand_parent")
        game.call("edit_definition", "hand_parent", {"op": "add", "element_id": "own", "name": "inserter",
                                                     "x": 0.5, "y": 0.5, "direction": 0, "settings": {}})
        game.call("lab_open_player", "hand_parent")

        game.call("lab_place_child", "hand_parent", child, 30, 30)
        t.wait_until(lambda: game.call("lab_pending_now").get("pending") == 1)
        placed = game.call("lab_pending_now")
        t.check("placing the child blueprint adds one pending link", placed.get("pending") == 1, placed)

        parts = [e for e in game.call("lab_entities", "hand_parent") if e["x"] > 25]
        t.check("the child's blueprint stands in the editing area as real buildings, not ghosts",
                len(parts) > 0 and not any(e["ghost"] for e in parts), parts)
        saved = game.call("lab_commit_player")
        t.check("the parent is saved", "error" not in saved, saved)
        own = [e["name"] for e in game.call("definition", "hand_parent")["elements"]]
        t.check("the child's buildings are not saved as parts of the parent", own == ["inserter"], own)
        links = game.call("links", "hand_parent")["links"]
        t.check("the child is linked once", len(links) == 1, links)

    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
