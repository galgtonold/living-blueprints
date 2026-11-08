"""Importing designs again: the ones that are here already (same uuid) with the same content are left alone, the ones with other content are
a conflict decided by the player (replace, keep both, leave out), new ones are made. Nothing is changed while a conflict is undecided.

Usage: python tools/exchange_test.py
"""
import sys

import integration_test as t


def info(game, design):
    return game.call("design_info", design)


def add(game, design, element_id, name, x, y, settings=None):
    game.call("edit_definition", design, {"op": "add", "element_id": element_id, "name": name, "x": x, "y": y, "direction": 0, "settings": settings or {}})


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        game.call("create_definition", "ex_child")
        add(game, "ex_child", "c1", "inserter", 0.5, 0.5)
        add(game, "ex_child", "c2", "wooden-chest", 1.5, 0.5)
        game.call("create_definition", "ex_parent")
        add(game, "ex_parent", "p1", "assembling-machine-2", 1.5, 1.5, {"recipe": "iron-gear-wheel"})
        linked = game.call("link", "ex_parent", "ex_child", 8, 0, 0)
        t.check("the child is linked into the parent", "error" not in linked, linked)
        game.call("rename", "ex_child", "Ex child")
        game.call("rename", "ex_parent", "Ex parent")
        kept = game.call("keep_export", ["ex_parent"])
        t.check("an export of the parent holds the child too", kept["length"] > 0, kept)

        # The same designs again: nothing new.
        again = game.call("import_kept", {})
        t.check("importing the designs again makes nothing new", again["new"] == 0 and again["same"] == 2, again)
        t.check("... and says nothing was left out or replaced", again["replaced"] == 0 and again["skipped"] == 0, again)
        t.check("... so there are still one parent and one child", len(game.call("designs_named", "Ex parent")) == 1
                and len(game.call("designs_named", "Ex child")) == 1)

        # The child is changed here: the import is a conflict, and nothing happens until it is decided.
        before = info(game, "ex_child")
        add(game, "ex_child", "c3", "iron-chest", 2.5, 0.5)
        changed = info(game, "ex_child")
        asked = game.call("import_kept", {})
        t.check("a design with other content is a conflict", asked["reason"] == "msg-import-conflicts" and len(asked["conflicts"]) == 1, asked)
        t.check("... naming the design and both versions", asked["conflicts"][0]["name"] == "Ex child"
                and asked["conflicts"][0]["here_version"] == changed["version"] and asked["conflicts"][0]["version"] == before["version"], asked)
        t.check("... and nothing changed while it is undecided", info(game, "ex_child")["parts"] == 3 and len(game.call("designs_named", "Ex child")) == 1)
        uuid = changed["uuid"]

        skipped = game.call("import_kept", {"decisions": {uuid: "skip"}})
        t.check("leaving it out changes nothing", skipped["skipped"] == 1 and skipped["new"] == 0 and info(game, "ex_child")["parts"] == 3, skipped)

        both = game.call("import_kept", {"decisions": {uuid: "both"}})
        t.check("keeping both makes the incoming one a design of its own", both["new"] == 1 and len(game.call("designs_named", "Ex child")) == 2, both)
        copies = game.call("designs_named", "Ex child")
        copy = [c for c in copies if c["id"] != "ex_child"][0]
        t.check("... which is not the uuid of the one here", copy.get("uuid") != uuid, copies)
        t.check("... and the one here is as it was", info(game, "ex_child")["parts"] == 3 and info(game, "ex_child")["uuid"] == uuid)
        later = game.call("import_kept", {"decisions": {uuid: "skip"}})
        t.check("the copy does not count later: the design here is still the one in conflict", later["skipped"] == 1 and later["new"] == 0, later)
        game.call("remove_design", copy["id"])

        # (a placement of it: a replacement brings it up to date)
        game.call("clear_area", 195, 195, 215, 215)
        game.call("track", "ex_child", 200, 200, 0)
        placed_before = len(game.call("instances"))
        replaced = game.call("import_kept", {"decisions": {uuid: "replace"}})
        t.check("replacing takes the incoming content", replaced["replaced"] == 1 and info(game, "ex_child")["parts"] == 2, replaced)
        t.check("... keeps the id, name and uuid", info(game, "ex_child")["name"] == "Ex child" and info(game, "ex_child")["uuid"] == uuid)
        t.check("... and counts as a new version", info(game, "ex_child")["version"] == changed["version"] + 1, info(game, "ex_child"))
        t.check("... without making another design", len(game.call("designs_named", "Ex child")) == 1)
        placements = game.call("instances")
        t.check("... and the placement of it is still there, without conflicts", len(placements) == placed_before and all(p["conflicts"] == 0 for p in placements), placements)
        settled = game.call("import_kept", {})
        t.check("after that the same import is up to date", settled["new"] == 0 and settled["same"] == 2 and not settled.get("conflicts"), settled)

        # Everything gone: the import brings it back, with the child linked into the parent.
        game.call("remove_design", "ex_parent")
        game.call("remove_design", "ex_child")
        fresh = game.call("import_kept", {})
        t.check("with nothing here both designs are made", fresh["new"] == 2, fresh)
        parent = game.call("designs_named", "Ex parent")
        child = game.call("designs_named", "Ex child")
        t.check("... under their names", len(parent) == 1 and len(child) == 1, (parent, child))
        t.check("... with the child inside the parent again", info(game, parent[0]["id"])["children"] == [child[0]["id"]], info(game, parent[0]["id"]))
        t.check("... and the uuids they had", bool(parent[0]["uuid"]) and bool(child[0]["uuid"]))

        # As copies (what a test of the export wants): every design is made new, none is matched.
        copied = game.call("import_kept", {"copies": True})
        t.check("copies are made even of designs that are here", copied["new"] == 2 and copied["same"] == 0, copied)
        t.check("... and only one of each keeps the uuid", len({d.get("uuid") for d in game.call("designs_named", "Ex parent")}) == 2)
    finally:
        rcon.close()
        t.stop_server()

    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
