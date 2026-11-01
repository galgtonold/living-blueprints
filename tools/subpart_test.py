"""Moving a design's own parts into a sub-design is not a conflict.

A parent design has two parts of its own and is tracked where they stand. The parts are then replaced by a
link to a child design that holds the same two parts in the same places. Nothing in the world changes, so the
placement must be in order at once: no conflict, nothing marked for removal, nothing built again.

Usage: python tools/subpart_test.py
"""
import sys

import integration_test as t
import player_test as pt

ORIGIN = 100


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")

        game.call("clear_area", ORIGIN - 5, ORIGIN - 5, ORIGIN + 40, ORIGIN + 40)
        game.call("place", "transport-belt", ORIGIN + 4.5, ORIGIN + 4.5, 0)
        game.call("place", "inserter", ORIGIN + 6.5, ORIGIN + 4.5, 4)
        child = game.call("create_design", "Sub child", ORIGIN + 4, ORIGIN + 4, ORIGIN + 12, ORIGIN + 12)["id"]
        parts = game.call("definition", child)["elements"]
        t.check("the child holds both parts", len(parts) == 2, parts)

        game.call("create_definition", "sub_parent")
        for index, part in enumerate(parts):
            game.call("edit_definition", "sub_parent", {"op": "add", "element_id": f"own{index}", "name": part["name"],
                                                        "x": part["x"], "y": part["y"], "direction": part["direction"],
                                                        "settings": part.get("settings") or {}})
        instance = game.call("track", "sub_parent", ORIGIN + 4, ORIGIN + 4, 0)["instance"]
        plan = game.call("sync_instance", instance)
        t.check("the parent is in order where it is tracked", plan["actions"] == [] and plan["conflicts"] == [], plan)

        # The own parts go; the child that holds the same parts takes their place.
        for index in range(len(parts)):
            game.call("edit_definition", "sub_parent", {"op": "remove", "element_id": f"own{index}"})
        linked = game.call("link", "sub_parent", child, 0, 0, 0)
        t.check("the child is linked in", "error" not in linked, linked)

        plan = game.call("sync_instance", instance)
        t.check("moving the parts into a child is no conflict", plan["conflicts"] == [], plan["conflicts"])
        t.check("moving the parts into a child changes nothing in the world", plan["actions"] == [], plan["actions"])
        marked = game.run("rcon.print(#game.surfaces.nauvis.find_entities_filtered{area={{%d,%d},{%d,%d}}, to_be_deconstructed=true})"
                          % (ORIGIN, ORIGIN, ORIGIN + 20, ORIGIN + 20)).strip()
        t.check("nothing is marked for removal", marked == "0", marked)
        listed = [i for i in game.call("instances") if i["id"] == instance]
        t.check("the placement stays tracked and clean", len(listed) == 1 and not listed[0].get("conflicts"), listed)
        # The same through the editing area, as a player does it: the own parts are deleted there and the child is
        # placed in the same spot. Saving must leave the placement in order straight away.
        game.call("clear_area", ORIGIN + 50, ORIGIN - 5, ORIGIN + 100, ORIGIN + 40)
        game.call("create_definition", "sub_parent2")
        for index, part in enumerate(parts):
            game.call("edit_definition", "sub_parent2", {"op": "add", "element_id": f"own{index}", "name": part["name"],
                                                         "x": part["x"], "y": part["y"], "direction": part["direction"],
                                                         "settings": part.get("settings") or {}})
        for part in parts:
            game.call("place", part["name"], ORIGIN + 54 + part["x"], ORIGIN + part["y"] + 0, part["direction"])
        instance2 = game.call("track", "sub_parent2", ORIGIN + 54, ORIGIN, 0)["instance"]
        t.check("the second parent is in order where it is tracked",
                game.call("sync_instance", instance2)["conflicts"] == [])
        t.check("the player opens the second parent", game.call("lab_open_player", "sub_parent2").get("ok") is True)
        game.run("local s = game.surfaces['linked-blueprints-lab'] "
                 "local slot = storage.lb.lab.slots['sub_parent2'] "
                 "for _, e in pairs(s.find_entities_filtered{area={{slot.x-1, slot.y-1}, {slot.x+30, slot.y+30}}}) do "
                 "if e.type ~= 'character' then e.destroy() end end")
        origin = game.call("lab_origin", "sub_parent2")
        game.call("give", child)
        game.call("place_from_cursor", origin["x"] + 2.0, origin["y"] + 1.0, 0)
        t.wait_until(lambda: game.call("lab_pending_now")["pending"] == 1, 6)
        t.check("the child is placed in the editing area", game.call("lab_pending_now")["pending"] == 1)
        game.call("lab_commit_player")
        print("links:", game.call("definition", "sub_parent2").get("children"), parts)
        # Looked at right after saving, before any periodic check could tidy it up.
        listed = [i for i in game.call("instances") if i["id"] == instance2]
        t.check("a placement is clean right after its parts moved into a child",
                len(listed) == 1 and not listed[0].get("conflicts"), listed)
        marked = game.run("rcon.print(#game.surfaces.nauvis.find_entities_filtered{area={{%d,%d},{%d,%d}}, to_be_deconstructed=true})"
                          % (ORIGIN + 50, ORIGIN - 5, ORIGIN + 80, ORIGIN + 20)).strip()
        t.check("nothing is marked for removal after saving", marked == "0", marked)
        game.wait_ticks(120)
        listed = [i for i in game.call("instances") if i["id"] == instance2]
        t.check("and it stays clean", len(listed) == 1 and not listed[0].get("conflicts"), listed)
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)

    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
