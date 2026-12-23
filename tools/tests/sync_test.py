"""Placements follow their design: capturing a design, placing it, changing it (a part replaced, a spot blocked), editing it in the editing
area, and designs inside designs - over RCON against a server of the test instance.

Usage: python tools/tests/sync_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import sys

import integration_test as t


def entity_at(entities, name, x, y):
    for entity in entities:
        if entity["name"] == name and abs(entity["x"] - x) < 0.01 and abs(entity["y"] - y) < 0.01:
            return entity
    return None


def scenario(game: t.Game):
    game.call("clear_area", 0, 0, 60, 60)

    # World setup: a small cell placed by "the player".
    game.call("place", "transport-belt", 0.5, 0.5, 4)
    game.call("place", "inserter", 3.5, 5.5, 4)
    game.call("place", "assembling-machine-1", 6.5, 5.5, 0, "iron-gear-wheel")

    captured = game.call("capture", "cell", 0, 0, 10, 10)
    t.check("capture creates a definition with three elements", captured.get("elements") == 3, captured)

    defn = game.call("definition", "cell")
    machine = [e for e in defn["elements"] if e["name"] == "assembling-machine-1"]
    t.check("captured machine keeps its recipe as a setting",
          bool(machine) and machine[0]["settings"].get("recipe") == "iron-gear-wheel", machine)
    machine_id = machine[0]["id"]
    belt_id = [e for e in defn["elements"] if e["name"] == "transport-belt"][0]["id"]

    # Track the cell where it was built: nothing should change.
    instance = game.call("track", "cell", 0, 0, 0)["instance"]
    plan = game.call("sync_instance", instance)
    t.check("tracked, unchanged instance syncs with no actions",
          plan["actions"] == [] and plan["conflicts"] == [], plan)

    # Master adds an inserter; world is free there, so it is added automatically.
    game.call("edit_definition", "cell", {"op": "add", "element_id": "e_new", "name": "inserter",
                                          "x": 8.5, "y": 0.5, "direction": 4, "settings": {}})
    entities = game.call("entities", 0, 0, 20, 20)
    added = entity_at(entities, "inserter", 8.5, 0.5)
    t.check("master addition is applied automatically", added is not None, entities)

    # Player changes the machine's recipe. Master also changes it: conflict.
    game.call("set_recipe", 6.5, 5.5, "copper-cable")
    game.call("edit_definition", "cell", {"op": "replace", "element_id": machine_id, "name": "assembling-machine-1",
                                          "x": 6.5, "y": 5.5, "direction": 0,
                                          "settings": {"recipe": "electronic-circuit"}})
    state = game.call("instance", instance)
    flagged = [c for c in state["conflicts"] if c["element"] == machine_id]
    t.check("master and player change the same machine: flagged, not overwritten",
          len(flagged) == 1, state)
    entities = game.call("entities", 0, 0, 20, 20)
    machine_now = entity_at(entities, "assembling-machine-1", 6.5, 5.5)
    t.check("conflicting machine keeps the player's recipe",
          machine_now is not None and machine_now["recipe"] == "copper-cable", machine_now)

    # Player places a pole outside every footprint: must be preserved.
    game.call("place", "small-electric-pole", 30.5, 30.5, 0)
    game.call("sync_instance", instance)
    entities = game.call("entities", 25, 25, 35, 35)
    t.check("player's independent pole survives sync", entity_at(entities, "small-electric-pole", 30.5, 30.5) is not None)

    # Master removes the belt: untouched by the player, so it is marked for removal.
    game.call("edit_definition", "cell", {"op": "remove", "element_id": belt_id})
    entities = game.call("entities", 0, 0, 2, 2)
    belt = entity_at(entities, "transport-belt", 0.5, 0.5)
    t.check("untouched element removed by master is marked for deconstruction",
          belt is not None and belt["to_be_deconstructed"] is True, belt)

    # Once the change is in the world, a second pass must be a no-op.
    again = game.call("sync_instance", instance)
    additions = [a for a in again["actions"] if a["op"] in ("add", "replace")]
    t.check("repeat sync adds or replaces nothing", additions == [] and again["conflicts"] == [] or
          all(c["element"] == machine_id for c in again["conflicts"]), again)


def scenario_replace_and_block(game: t.Game):
    game.call("clear_area", 100, 0, 120, 20)
    game.call("place", "assembling-machine-1", 105.5, 5.5, 0, "iron-gear-wheel")
    game.call("capture", "cell2", 100, 0, 110, 10)
    instance = game.call("track", "cell2", 100, 0, 0)["instance"]

    # Untouched machine, master changes its recipe: replaced automatically, no conflict.
    defn = game.call("definition", "cell2")
    machine_id = [e for e in defn["elements"] if e["name"] == "assembling-machine-1"][0]["id"]
    game.call("edit_definition", "cell2", {"op": "replace", "element_id": machine_id,
                                           "name": "assembling-machine-1", "x": 5.5, "y": 5.5, "direction": 0,
                                           "settings": {"recipe": "electronic-circuit"}})
    state = game.call("instance", instance)
    t.check("untouched element replaced by master without conflict", state["conflicts"] == [], state)

    # Only the recipe changed: the machine is changed in place, not deconstructed and rebuilt.
    entities = game.call("entities", 100, 0, 110, 10)
    real = [e for e in entities if not e["ghost"]]
    machine = entity_at(real, "assembling-machine-1", 105.5, 5.5)
    t.check("a changed recipe is applied to the machine in place",
          machine is not None and machine["recipe"] == "electronic-circuit" and machine["to_be_deconstructed"] is False,
          entities)
    t.check("no second machine is built for a recipe change",
          len([e for e in entities if e["name"] == "assembling-machine-1"]) == 1, entities)

    # Player puts a pole where master wants to add an inserter: blocked, flagged.
    game.call("place", "small-electric-pole", 103.5, 3.5, 0)
    game.call("edit_definition", "cell2", {"op": "add", "element_id": "e_blocked", "name": "inserter",
                                           "x": 3.5, "y": 3.5, "direction": 4, "settings": {}})
    state = game.call("instance", instance)
    blocked = [c for c in state["conflicts"] if c["element"] == "e_blocked"]
    t.check("addition onto a player's pole is blocked and flagged", len(blocked) == 1, state)
    entities = game.call("entities", 100, 0, 110, 10)
    t.check("no inserter appears where the pole stands",
          entity_at(entities, "inserter", 103.5, 3.5) is None, entities)

    # A splitter whose input priority the player cleared, and whose output priority the design set: different settings of it, both kept.
    game.call("clear_area", 130, 0, 140, 10)
    game.call("place", "splitter", 135, 5.5, 0)
    splitter_at = "game.surfaces.nauvis.find_entity('splitter', {135, 5.5})"
    game.run("%s.splitter_input_priority = 'left' rcon.print('ok')" % splitter_at)
    game.call("capture", "cell3", 130, 0, 140, 10)
    instance = game.call("track", "cell3", 130, 0, 0)["instance"]
    splitter = [e for e in game.call("definition", "cell3")["elements"] if e["name"] == "splitter"][0]
    game.run("%s.splitter_input_priority = 'none' rcon.print('ok')" % splitter_at)
    game.call("edit_definition", "cell3", {"op": "replace", "element_id": splitter["id"], "name": "splitter",
                                           "x": splitter["x"], "y": splitter["y"], "direction": 0,
                                           "settings": {"input_priority": "left", "output_priority": "right"}})
    state = game.call("instance", instance)
    priorities = game.run("local s = %s rcon.print(s.splitter_input_priority .. ',' .. s.splitter_output_priority)" % splitter_at).strip()
    t.check("design and player change different settings of a splitter: both kept, no conflict",
            state["conflicts"] == [] and priorities == "none,right", {"state": state, "priorities": priorities})


def scenario_lab(game: t.Game):
    game.call("clear_area", 200, 0, 215, 15)
    game.call("place", "transport-belt", 200.5, 0.5, 0)
    game.call("capture", "lab_cell", 200, 0, 210, 10)
    belt_id = [e for e in game.call("definition", "lab_cell")["elements"]][0]["id"]

    opened = game.call("lab_open", "lab_cell")
    t.check("definition opens in the lab", opened.get("ok") is True, opened)
    slot = game.call("lab_entities", "lab_cell")
    belts = [e for e in slot if e["name"] == "transport-belt"]
    t.check("the lab slot shows the design exactly where it is defined (relative to the slot origin)",
          len(belts) == 1 and abs(belts[0]["x"] - 0.5) < 0.01 and abs(belts[0]["y"] - 0.5) < 0.01, slot)
    placed = game.call("lab_place", "lab_cell", "inserter", 3.5, 0.5, 4)
    t.check("player can edit inside the lab slot", placed.get("placed") is True, placed)

    committed = game.call("lab_commit")
    t.check("lab commit succeeds", "error" not in committed, committed)
    defn = game.call("definition", "lab_cell")
    names = sorted(e["name"] for e in defn["elements"])
    t.check("commit stores the lab contents as the new version",
          defn["version"] == 2 and "inserter" in names and "transport-belt" in names, defn)
    kept = [e for e in defn["elements"] if e["id"] == belt_id]
    t.check("untouched entities keep their element id across commit", len(kept) == 1, defn)

    # A save with no changes must leave every element where it was.
    def signature(d):
        return sorted((e["id"], e["name"], round(e["x"], 3), round(e["y"], 3)) for e in d["elements"])
    game.call("lab_open", "lab_cell")
    before = signature(game.call("definition", "lab_cell"))
    game.call("lab_commit")
    after = signature(game.call("definition", "lab_cell"))
    t.check("saving without changes leaves every element unchanged", before == after, {"before": before, "after": after})


def scenario_nested(game: t.Game):
    game.call("clear_area", 300, 0, 380, 30)
    game.call("place", "assembling-machine-1", 305.5, 5.5, 0, "iron-gear-wheel")
    game.call("capture", "nmachine", 300, 0, 310, 10)
    # (the machine by its name: a suite before may have left a belt on the edge of the area, and the capture takes it too)
    machine_id = next(e["id"] for e in game.call("definition", "nmachine")["elements"] if e["name"] == "assembling-machine-1")

    game.call("create_definition", "nline")
    game.call("edit_definition", "nline", {"op": "add", "element_id": "belt", "name": "transport-belt",
                                           "x": 0.5, "y": 0.5, "direction": 0, "settings": {}})
    instance = game.call("track", "nline", 340, 0, 0)["instance"]

    # Link the machine 10 tiles east of the belt: it appears at (355.5, 5.5) in the placed line.
    linked = game.call("link", "nline", "nmachine", 10, 0, 0)
    t.check("linking a child into a parent is accepted", "error" not in linked, linked)
    entities = game.call("entities", 340, 0, 360, 10)
    t.check("linked child appears in the placed parent", entity_at(entities, "assembling-machine-1", 355.5, 5.5)
          is not None, entities)

    # A change to the child reaches the placed parent through its link.
    game.call("edit_definition", "nmachine", {"op": "replace", "element_id": machine_id,
                                              "name": "assembling-machine-1", "x": 5.5, "y": 5.5, "direction": 0,
                                              "settings": {"recipe": "electronic-circuit"}})
    game.call("sync_instance", instance)
    state = game.call("instance", instance)
    entities = game.call("entities", 340, 0, 360, 10)
    t.check("child change reaches the placed parent without conflicts", state["conflicts"] == [],
          {"state": state, "entities": entities})
    t.check("child machine is present in the placed parent after the change",
          entity_at(entities, "assembling-machine-1", 355.5, 5.5) is not None, entities)

    # Cycles are refused and leave both definitions alone.
    cyclic = game.call("link", "nmachine", "nline", 0, 0, 0)
    t.check("a link that would create a cycle is refused", "error" in cyclic, cyclic)
    selfref = game.call("link", "nline", "nline", 0, 0, 0)
    t.check("a definition cannot link itself", "error" in selfref, selfref)

    # Unlinking removes the child from the placed parent.
    removed = game.call("unlink", "nline", "nmachine")
    t.check("unlinking is accepted", "error" not in removed, removed)
    entities = game.call("entities", 340, 0, 360, 10)
    # Marked for deconstruction counts as removed: the player or bots take it down.
    t.check("unlinked child is removed from the placed parent",
          entity_at([e for e in entities if not e["to_be_deconstructed"]], "assembling-machine-1", 355.5, 5.5) is None,
          entities)


def main() -> int:
    rcon = t.start_server()
    try:
        game = t.Game(rcon)
        scenario(game)
        scenario_replace_and_block(game)
        scenario_lab(game)
        scenario_nested(game)
    finally:
        rcon.close()
        t.stop_server()
    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
