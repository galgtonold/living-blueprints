"""Saving a design that contains a child does not copy the child's parts into it.

A real joined player links a child design into a parent that has one part of its own, then
opens the parent in the editing area and saves it without changing anything. The parent must
keep exactly the same parts: none of the child's parts (ids with "/") may appear in it.

Usage: python tools/resave_test.py
"""
import sys

import integration_test as t
import player_test as pt


def part_count(game, definition_id):
    return len(game.call("definition", definition_id)["elements"])


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")

        game.call("clear_area", 0, 0, 60, 60)
        game.call("place", "transport-belt", 4.5, 4.5, 0)
        child = game.call("create_design", "Resave child", 4, 4, 12, 12)["id"]
        game.call("clear_area", 0, 0, 60, 60)

        game.call("create_definition", "resave_parent")
        game.call("edit_definition", "resave_parent", {"op": "add", "element_id": "own", "name": "inserter",
                                                       "x": 0.5, "y": 0.5, "direction": 0, "settings": {}})
        linked = game.call("link", "resave_parent", child, 20, 0, 0)
        t.check("the child is linked into the parent", "error" not in linked, linked)
        before = part_count(game, "resave_parent")

        opened = game.call("lab_open_player", "resave_parent")
        t.check("the real player opens the parent", opened.get("ok") is True, opened)
        saved = game.call("lab_commit_player")
        t.check("the parent is saved without changes", "error" not in saved, saved)

        after = part_count(game, "resave_parent")
        t.check("saving does not change the parent's own parts", after == before, {"before": before, "after": after})
        ids = [e["id"] for e in game.call("definition", "resave_parent")["elements"]]
        copied = [i for i in ids if "/" in i]
        t.check("no child part was copied into the parent", copied == [], copied)
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)

    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
