"""Earlier versions of a blueprint (runtime/library/versions.lua, the window in runtime/gui/versions.lua).

A save keeps the blueprint as it was before, a save without changes and a rename do not; unchanged parts are the same tables in the versions and the
blueprint (what keeps many versions small); restoring a version from the editing panel makes it the blueprint again, rebuilds the editing area and
updates a placement, and can itself be undone by restoring the version before it; at most twenty versions a blueprint, the oldest go first, those of
deleted blueprints before all others when the budget is reached; a version that holds a blueprint that is gone since is refused.

Usage: python tools/tests/versions_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import os
import sys

os.environ.setdefault("LB_INSTANCE", "t")  # its own game, never the sample game

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

MOD = "__living-blueprints__/runtime/"


def main() -> int:
    with pt.joined_game() as game:
        game.wait_ticks(60)
        game.call("ensure_character")
        game.call("versions_budget", None)

        def versions(id_):
            return game.call("versions_of", id_)["list"]

        def parts(id_):
            return game.call("design_info", id_)["parts"]

        def edit(id_, builds=()):
            t.check(f"{id_} opens", game.call("lab_open_player", id_).get("ok") is True)
            for name, x, y in builds:
                game.call("lab_build_from_cursor", id_, name, x, y)
            return game.call("lab_commit_player")

        game.call("create_definition", "ver_a")
        game.add_part("ver_a", "ver_a1", "wooden-chest", 0.5, 0.5)
        t.check("a new blueprint has no versions", versions("ver_a") == [])

        edit("ver_a", [("iron-chest", 3.5, 0.5)])
        listed = versions("ver_a")
        t.check("a save keeps the blueprint as it was before", len(listed) == 1 and listed[0]["parts"] == 1 and parts("ver_a") == 2, listed)
        t.check("... with what the save changed", listed and listed[0]["added"] == 1 and listed[0]["removed"] == 0, listed)
        shared = game.call("versions_shared", "ver_a", 1, "now")
        t.check("the part the save did not change is the same table in the version and the blueprint", shared.get("shared") == 1, shared)

        edit("ver_a")
        t.check("a save without changes keeps no version", len(versions("ver_a")) == 1, versions("ver_a"))
        game.call("rename", "ver_a", "Versions test")
        t.check("a rename keeps no version", len(versions("ver_a")) == 1, versions("ver_a"))

        edit("ver_a", [("iron-chest", 5.5, 0.5)])
        listed = versions("ver_a")
        t.check("a second save keeps a second version, newest first", [v["parts"] for v in listed] == [2, 1], listed)

        # A change of the parts that is no save (here the test interface's own; in the game a design linked in from the world, a renamed value)
        # leaves the versions as they were: each is put together from the design and what the versions after it changed.
        game.call("create_definition", "ver_c")
        game.add_part("ver_c", "c1", "wooden-chest", 0.5, 0.5)
        edit("ver_c", [("iron-chest", 3.5, 0.5)])
        edit("ver_c", [("iron-chest", 5.5, 0.5)])
        game.add_part("ver_c", "c9", "steel-chest", 7.5, 0.5)
        game.call("edit_definition", "ver_c", {"op": "remove", "element_id": "c1"})
        oldest, newest = game.call("versions_shared", "ver_c", 1, 2), game.call("versions_shared", "ver_c", 2, "now")
        t.check("versions stay as they were saved when the parts change outside a save", oldest.get("first") == 1 and oldest.get("second") == 2
                and newest.get("second") == 3, [oldest, newest])

        # A placement of it follows a restore.
        game.call("clear_area", 600, 600, 640, 620)
        game.run("game.players[1].teleport({610, 600})")
        game.call("give", "ver_a")
        game.call("place_from_cursor", 610, 610, 0)
        game.wait_ticks(30)
        count_lua = ("local n = 0 for _, e in pairs(game.surfaces.nauvis.find_entities_filtered({area = {{600, 600}, {640, 620}}})) do "
                     "local name = e.type == 'entity-ghost' and e.ghost_name or e.name if name:find('chest') then n = n + 1 end end rcon.print(tostring(n))")
        chests = lambda: game.run(count_lua).strip()  # noqa: E731
        t.check("the placement has the three chests", chests() == "3", chests())

        t.check("ver_a opens for the restore", game.call("lab_open_player", "ver_a").get("ok") is True)
        result = game.call("versions_restore", "ver_a", 1)
        t.check("the versions button's picture exists", result.get("sprite") is True, result)
        t.check("restoring asks first", result.get("asked") is True, result)
        t.check("restoring the oldest version makes it the blueprint again", parts("ver_a") == 1, game.call("design_info", "ver_a"))
        t.check("... the editing area stays open and is built again from it", result.get("open") == "ver_a"
                and [e["name"] for e in game.call("lab_entities", "ver_a")] == ["wooden-chest"], game.call("lab_entities", "ver_a"))
        t.check("... the name stays as it is now", game.call("design_info", "ver_a").get("name", "Versions test") == "Versions test")
        listed = versions("ver_a")
        t.check("... and the blueprint as it was before the restore is the newest version", [v["parts"] for v in listed] == [3, 2, 1], listed)
        done = t.wait_until(lambda: chests() == "1", 10)
        t.check("... the placement follows", bool(done), chests())

        result = game.call("versions_restore", "ver_a", 3)
        t.check("restoring the version from before the restore undoes it", parts("ver_a") == 3, game.call("design_info", "ver_a"))
        game.call("lab_commit_player")

        # At most twenty versions a blueprint: the oldest go first.
        for number in range(22):
            edit("ver_a", [("wooden-chest", 0.5 + number, 3.5)])
        listed = versions("ver_a")
        t.check("at most twenty versions are kept", len(listed) == 20, len(listed))
        t.check("... the newest of them", listed and listed[0]["parts"] == 3 + 21, listed[:2])

        # The budget of all versions together: those of deleted blueprints go first, never the last of the blueprint just saved.
        game.call("create_definition", "ver_gone")
        game.add_part("ver_gone", "g1", "wooden-chest", 0.5, 0.5)
        edit("ver_gone", [("iron-chest", 3.5, 0.5)])
        t.check("the second blueprint has a version", len(versions("ver_gone")) == 1)
        game.rcon.command("/sc __living-blueprints__ package.loaded['%slibrary/library.lua'].remove('ver_gone')" % MOD)
        stats = game.call("versions_budget", 5)["stats"]
        edit("ver_a", [("iron-chest", 9.5, 5.5)])
        stats = game.call("versions_of", "ver_a")["stats"]
        t.check("over the budget, the oldest versions go and those of the deleted blueprint first", stats["designs"] == 1 and stats["entries"] < 21, stats)
        t.check("... the last version of the blueprint just saved stays", len(versions("ver_a")) >= 1, stats)
        game.call("versions_budget", None)

        # A version that holds a blueprint that is gone since is refused.
        game.call("create_definition", "ver_kid")
        game.add_part("ver_kid", "k1", "wooden-chest", 0.5, 0.5)
        game.call("create_definition", "ver_mom")
        game.add_part("ver_mom", "m1", "iron-chest", 0.5, 0.5)
        linked = game.call("link", "ver_mom", "ver_kid", 4, 0, 0)
        t.check("the blueprint inside is linked", "link" in linked, linked)
        edit("ver_mom", [("wooden-chest", 0.5, 4.5)])
        game.call("unlink", "ver_mom", linked.get("link"))
        game.rcon.command("/sc __living-blueprints__ package.loaded['%slibrary/library.lua'].remove('ver_kid')" % MOD)
        before = game.call("design_info", "ver_mom")
        t.check("ver_mom opens", game.call("lab_open_player", "ver_mom").get("ok") is True)
        game.call("versions_restore", "ver_mom", 1)
        t.check("a version that holds a deleted blueprint is not restored", game.call("design_info", "ver_mom") == before,
                game.call("design_info", "ver_mom"))
        game.call("lab_commit_player")
    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
