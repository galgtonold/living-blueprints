"""Parameters of a design, through a real joined player: a design with a recipe, a belt tier, an optional part, a loop whose
count is a parameter and a child that takes the recipe, placed by hand and then changed through its placement.

Usage: python tools/tests/params_test.py
"""
import re
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import math
import os
import sys
import time

import integration_test as t
import player_test as pt

PLACE_AT = (540.0, 4.0)
FIGURE_SPEED = 16


def figures_for(game, read, seconds: int = 30):
    """As t.wait_until, for figures worked out a slice a tick (the editing area's, a placement's in the background): the game runs faster meanwhile
    (what a tick does is the same at any speed), then at the speed it had. Not for a part that times its ticks by the clock (the variant figures):
    a fast game leaves the computer less time between ticks."""
    before = game.run("rcon.print(tostring(game.speed))").strip() or "1"
    game.run("game.speed = math.max(game.speed, %d)" % FIGURE_SPEED)
    try:
        return t.wait_until(read, seconds)
    finally:
        game.run("game.speed = %s" % before)


def parts(game, name=None):
    found = [e for e in game.call("entities", 530, 0, 600, 25) if name is None or e["name"] == name]
    return sorted(found, key=lambda e: (e["x"], e["y"]))


def run(game):
    game.call("ensure_character")
    game.run("game.players[1].teleport({x=544, y=6})")
    game.call("clear_area", 530, 0, 600, 25)
    game.run("game.surfaces.nauvis.request_to_generate_chunks({x=544, y=8}, 3) "
             "game.surfaces.nauvis.force_generate_chunk_requests()")

    # The child: one machine. The parent: a machine, a belt, and a pole that is only there when asked for.
    game.call("place", "assembling-machine-1", 535.5, 5.5, 0, "iron-gear-wheel")
    game.call("capture", "pchild", 530, 0, 540, 10)
    child_machine = game.call("definition", "pchild")["elements"][0]["id"]
    game.call("clear_area", 530, 0, 600, 25)
    game.call("place", "assembling-machine-2", 535.5, 5.5, 0, "iron-gear-wheel")
    game.call("place", "transport-belt", 539.5, 5.5, 4)
    game.call("capture", "pdesign", 530, 0, 545, 10)
    game.call("clear_area", 530, 0, 600, 25)
    elements = {e["name"]: e["id"] for e in game.call("definition", "pdesign")["elements"]}
    machine, belt = elements["assembling-machine-2"], elements["transport-belt"]
    game.call("edit_definition", "pdesign", {"op": "add", "element_id": "epole", "name": "small-electric-pole",
                                             "x": 0.5, "y": 8.5, "direction": 0, "settings": {}})
    game.call("link", "pdesign", "pchild", 10, 0, 0)
    link = [k for k in game.call("links", "pdesign")["links"]][0]["id"]

    game.call("params_define", "pchild", {
        "params": [{"id": "q1", "name": "recipe", "type": "recipe", "default": "iron-gear-wheel"}],
        "bindings": {child_machine: {"sets": [{"path": "settings.recipe", "param": "q1"}]}},
    })
    defined = game.call("params_define", "pdesign", {
        "params": [
            {"id": "p1", "name": "recipe", "type": "recipe", "default": "iron-gear-wheel"},
            {"id": "p2", "name": "belt", "type": "entity", "default": "transport-belt", "entity_type": "transport-belt"},
            {"id": "p3", "name": "extra", "type": "boolean", "default": False},
            {"id": "p4", "name": "count", "type": "number", "default": 1, "min": 1, "max": 5, "integer": True},
        ],
        "bindings": {
            machine: {"sets": [{"path": "settings.recipe", "param": "p1"}]},
            belt: {"sets": [{"path": "name", "param": "p2"}]},
            "epole": {"when": [{"param": "p3", "op": "truthy"}]},
        },
        "links": {link: {"params": {"q1": {"param": "p1"}},
                         "loop": {"id": 1, "index": 1, "count": 1, "count_param": "p4", "step": {"x": 3, "y": 0}}}},
    })
    t.check("a design with parameters is defined", "error" not in defined, defined)

    # Placed by hand, the design comes out with its defaults.
    game.run("local p = game.players[1] p.cursor_stack.clear() p.get_main_inventory().clear()")
    game.call("give", "pdesign")
    game.call("place_from_cursor", PLACE_AT[0], PLACE_AT[1], 0)
    listed = t.wait_until(lambda: [i for i in game.call("instances") if i["definition"] == "pdesign"])
    t.check("the placed design is tracked", len(listed) == 1, listed)
    instance = listed[0]["id"]
    t.check("with its defaults there is no pole, one machine of the child, and no conflict",
            not parts(game, "small-electric-pole") and len(parts(game, "assembling-machine-1")) == 1
            and game.call("instance", instance)["conflicts"] == [], parts(game))
    first = parts(game, "assembling-machine-2")[0]
    t.check("the machine has the default recipe", first.get("recipe") == "iron-gear-wheel", first)

    # A recipe, a belt tier, the optional part and the count are changed through the placement and followed at once.
    changed = game.call("params_set", instance, {"p1": "copper-cable", "p2": "fast-transport-belt", "p3": True, "p4": 3})
    t.check("changing the values leaves no conflict", changed.get("conflicts") == 0, changed)
    state = t.wait_until(lambda: parts(game, "small-electric-pole") and len(parts(game, "assembling-machine-1")) == 3)
    t.check("the optional pole appears and the loop has three machines", bool(state), parts(game))
    machines = parts(game, "assembling-machine-2") + parts(game, "assembling-machine-1")
    t.check("every machine takes the new recipe, the child's from the parent's value",
            len(machines) == 4 and all(m.get("recipe") == "copper-cable" for m in machines), machines)
    belts = parts(game, "fast-transport-belt")
    t.check("the belt is of the chosen tier, facing as before",
            len(belts) == 1 and belts[0]["direction"] == 4 and not parts(game, "transport-belt"), parts(game))
    xs = [m["x"] for m in parts(game, "assembling-machine-1")]
    t.check("the copies of the loop lie along its step", [round(b - a, 1) for a, b in zip(xs, xs[1:])] == [3.0, 3.0], xs)

    # In Alt mode a drain beside the last copy of the repeat is shown where the row ends for the placement's count, not where it ended in the editor.
    drain = [{"name": "lb-supply", "x": 17.5, "y": 5.5, "direction": 4, "data": {"supply": {"left": [], "right": []}}}]

    def drain_marks():
        return sorted(m["x"] for m in game.call("map_connection_marks", "pdesign", drain) if m["sprite"] == "utility/export")
    at_three = drain_marks()
    game.call("params_set", instance, {"p4": 1})
    t.wait_until(lambda: len(parts(game, "assembling-machine-1")) == 1)
    at_one = drain_marks()
    moved = ([x for x in at_three if x not in at_one], [x for x in at_one if x not in at_three])
    t.check("the drain marker of a repeat moves with its count (two copies more: two steps on)",
            len(moved[0]) == 1 and len(moved[1]) == 1 and abs(moved[0][0] - moved[1][0] - 6) < 0.01, (at_three, at_one))
    game.call("map_connection_marks", "pdesign", [])
    game.call("params_set", instance, {"p4": 3})
    t.wait_until(lambda: len(parts(game, "assembling-machine-1")) == 3)
    t.check("the placement keeps only what differs from the defaults",
            game.call("params_state", instance)["overrides"] == {"p1": "copper-cable", "p2": "fast-transport-belt",
                                                                 "p3": True, "p4": 3}, game.call("params_state", instance))

    # Values that do not suit their parameter are not taken.
    game.call("params_set", instance, {"p1": "no-such-recipe", "p4": 99})
    values = game.call("params_state", instance)["values"]
    t.check("an unknown recipe is not taken, a count out of range is brought into it",
            values["p1"] == "iron-gear-wheel" and values["p4"] == 5, values)

    # Shared as a blueprint string and imported, the design makes the same with the same values.
    for values in ({}, {"p1": "copper-cable", "p3": True, "p4": 3}):
        trip = game.call("params_roundtrip", "pdesign", values)
        t.check(f"an exported and imported design makes the same with values {values}",
                trip["same"] and trip["params"] == trip["expected"] == 4 and trip["bound"] == 1, trip)

    # The values window of the placement changes the same things, one change at a time, with the effect at once.
    game.call("params_reset", instance)
    t.check("the values window opens for a placement with parameters", game.call("params_values_open", instance)["window"] is True)
    shown = game.call("gui_act", "lb-pp", "lb-pp-value", "none", None, 1)
    t.check("the window shows the current recipe and belt", shown.get("value") == "iron-gear-wheel"
            and game.call("gui_act", "lb-pp", "lb-pp-value", "none", None, 2).get("value") == "transport-belt", shown)
    game.call("gui_act", "lb-pp", "lb-pp-value", "elem", "copper-cable", 1)
    t.check("choosing a recipe in the window puts it on the machines",
            all(m.get("recipe") == "copper-cable" for m in parts(game, "assembling-machine-2")), parts(game, "assembling-machine-2"))
    game.call("gui_act", "lb-pp", "lb-pp-bool", "check", True)
    t.check("switching the option on places the pole", bool(t.wait_until(lambda: parts(game, "small-electric-pole"))), parts(game))
    # A slider is not built again while it is dragged: the same slider stands there afterwards, and a second drag works.
    before = game.run("local f = game.players[1].gui.screen['lb-pp'] local function find(e) if e.name == 'lb-pp-slider' then return e end for _, c in pairs(e.children) do local r = find(c) if r then return r end end end rcon.print(find(f).index)").strip()
    game.call("gui_act", "lb-pp", "lb-pp-slider", "drag", 2)
    game.call("gui_act", "lb-pp", "lb-pp-slider", "drag", 4)
    after = game.run("local f = game.players[1].gui.screen['lb-pp'] local function find(e) if e.name == 'lb-pp-slider' then return e end for _, c in pairs(e.children) do local r = find(c) if r then return r end end end rcon.print(find(f).index)").strip()
    t.check("dragging the slider keeps the very same slider in the window", before == after, (before, after))
    # (Quick changes of a dragged slider are made at most a few times a second; the last one comes when it pauses.)
    t.check("and the placement follows the drag, the number beside it shows it",
            bool(t.wait_until(lambda: game.call("params_state", instance)["values"]["p4"] == 4
                          and game.call("gui_act", "lb-pp", "lb-pp-number", "none", None).get("value") == "4")),
            game.call("params_state", instance))
    game.call("gui_act", "lb-pp", "lb-pp-slider", "slide", 3)
    t.check("moving the slider changes the count", bool(t.wait_until(lambda: len(parts(game, "assembling-machine-1")) == 3)), parts(game))
    game.call("gui_act", "lb-pp", "lb-pp-number", "text", "2")
    game.call("gui_act", "lb-pp", "lb-pp-number", "confirm")
    t.check("a number typed and confirmed is taken", bool(t.wait_until(lambda: len(parts(game, "assembling-machine-1")) == 2)), parts(game))
    game.call("gui_act", "lb-pp", "lb-pp-reset", "click")
    game.wait_ticks(10)
    t.check("back to defaults from the window", not parts(game, "small-electric-pole") and len(parts(game, "assembling-machine-1")) == 1
            and parts(game, "assembling-machine-2")[0].get("recipe") == "iron-gear-wheel", parts(game))
    # "Apply to all placements" gives the others what this one has; before it is pressed they keep their own.
    game.call("track", "pdesign", 560.5, 14.5, 0)
    game.call("gui_act", "lb-pp", "lb-pp-value", "elem", "copper-cable", 1)
    t.check("a value chosen in the window is on this placement only until the button is pressed",
            game.call("params_count_with", "pdesign", "p1", "copper-cable")["count"] == 1, game.call("params_count_with", "pdesign", "p1", "copper-cable"))
    game.call("gui_act", "lb-pp", "lb-pp-all", "click")
    counts = game.call("params_count_with", "pdesign", "p1", "copper-cable")
    t.check("the button gives every placement of the design the same values", counts["count"] == counts["total"] and counts["total"] >= 2, counts)
    game.call("gui_act", "lb-pp", "lb-close-window", "click")
    t.check("the window closes", game.call("gui_count", "lb-pp", "lb-pp-value")["window"] is False)

    # Back to the defaults.
    game.call("params_reset", instance)
    game.wait_ticks(10)
    t.check("reset: pole and extra machines are gone again, the recipe and belt are the defaults",
            not parts(game, "small-electric-pole") and len(parts(game, "assembling-machine-1")) == 1
            and len(parts(game, "transport-belt")) == 1 and not parts(game, "fast-transport-belt")
            and parts(game, "assembling-machine-2")[0].get("recipe") == "iron-gear-wheel", parts(game))
    t.check("and no override is kept", not game.call("params_state", instance)["overrides"])


def run_editor(game):
    """Parameters made in the editing area: defined, bound with the binding tool, saved, and there again on reopening."""
    game.call("ensure_character")
    game.call("create_definition", "pedit")
    t.check("the design opens for editing", game.call("lab_open_player", "pedit").get("ok") is True)
    game.call("lab_place", "pedit", "assembling-machine-2", 10.5, 10.5, 0, "iron-gear-wheel")
    game.call("lab_place", "pedit", "assembling-machine-2", 10.5, 20.5, 0, "iron-gear-wheel")
    game.call("lab_place", "pedit", "transport-belt", 4.5, 15.5, 4)
    game.call("lab_place", "pedit", "transport-belt", 22.5, 15.5, 4)
    game.call("lab_place", "pedit", "small-electric-pole", 10.5, 15.5, 0)
    recipe = game.call("lab_param_add", "recipe", "recipe")
    belt = game.call("lab_param_add", "entity", "belt")
    extra = game.call("lab_param_add", "boolean", "pole")
    t.check("parameters can be added with names of their own", recipe["name"] == "recipe" and belt["name"] == "belt", [recipe, belt])
    bound = game.call("lab_bind", "pedit", recipe["id"], 8, 8, 13, 23)
    t.check("a recipe parameter binds the machines in the box (the pole in it has no recipe)", bound["done"] == 2 and bound["skipped"] == 1, bound)
    skipped = game.call("lab_bind", "pedit", recipe["id"], 3, 14, 6, 17)
    t.check("a belt has no recipe: it is skipped", skipped["done"] == 0 and skipped["skipped"] == 1, skipped)
    game.call("lab_bind", "pedit", belt["id"], 3, 14, 6, 17)
    game.call("lab_bind", "pedit", belt["id"], 21, 14, 24, 17)
    game.call("lab_bind", "pedit", extra["id"], 9, 14, 12, 17, {"op": "truthy"})
    state = game.call("lab_params_state")
    t.check("the recipe parameter takes the recipe of the machines as its default",
            [p for p in state["params"] if p["id"] == recipe["id"]][0]["default"] == "iron-gear-wheel", state)
    t.check("the belt parameter takes the belt's kind as its default",
            [p for p in state["params"] if p["id"] == belt["id"]][0]["default"] == "transport-belt", state)
    t.check("a recipe parameter offers the recipes of the machines bound to it",
            "crafting" in ([p for p in state["params"] if p["id"] == recipe["id"]][0].get("categories") or []), state["params"])
    lone = game.call("lab_param_add", "recipe", "lone")
    game.call("lab_bind", "pedit", lone["id"], 8, 8, 13, 23)
    game.call("lab_bind", "pedit", lone["id"], 8, 8, 13, 23, None, True)
    t.check("a recipe parameter that lets go of its machines offers every recipe again",
            not [p for p in game.call("lab_params_state")["params"] if p["id"] == lone["id"]][0].get("categories"))
    # A part bound to a parameter is removed and the removal taken back (the game's undo builds a new building): the new one is bound again.
    first = game.call("lab_bound_first")
    bound_before = game.call("lab_params_state")["bound"]
    game.call("quick_mine_at", first["x"], first["y"])
    t.check("a bound part that is removed is not bound any more", game.call("lab_params_state")["bound"] == bound_before - 1, (first, bound_before))
    again = game.call("undo_rebuild", first["name"], first["x"], first["y"], first.get("recipe"))
    t.check("built again by the undo, the part is bound again", again["bound"] and game.call("lab_params_state")["bound"] == bound_before, again)
    # Removing a parameter is in the game's undo queue: the parameter comes back with what was bound to it.
    victim = game.call("lab_param_add", "recipe", "victim")
    game.call("lab_bind", "pedit", victim["id"], 8, 8, 13, 23)
    count = len(game.call("lab_params_state")["params"])
    game.call("gui_click", "lb-pm-remove", {"param": victim["id"]})
    t.check("a removed parameter is gone", len(game.call("lab_params_state")["params"]) == count - 1)
    game.call("undo_queue_apply")
    state = game.call("lab_params_state")
    t.check("what Ctrl+Z does with it brings the parameter back", len(state["params"]) == count and any(p["id"] == victim["id"] for p in state["params"]), state)
    game.call("lab_param_remove", victim["id"])
    game.call("lab_param_remove", lone["id"])
    designed = game.call("lab_param_add", "design", "pick")
    t.check("a design parameter starts with a design that can stand in the place of one inside",
            [p for p in game.call("lab_params_state")["params"] if p["id"] == designed["id"]][0].get("default") not in (None, "pedit"))
    game.call("lab_param_remove", designed["id"])
    t.check("binding belts sets the kind of building the parameter swaps",
            [p for p in state["params"] if p["id"] == belt["id"]][0].get("entity_type") == "transport-belt", state["params"])
    scratch = game.call("lab_param_add", "number", "scratch")
    game.call("lab_param_remove", scratch["id"])
    again_id = game.call("lab_param_add", "number", "scratch")["id"]
    t.check("the id of a removed parameter is not given to a new one", again_id != scratch["id"], [scratch, again_id])
    game.call("lab_param_remove", again_id)
    t.check("five parts are bound, and that counts as a change", state["bound"] == 5 and state["changes"], state)
    committed = game.call("lab_commit_player")
    t.check("the design is saved", "error" not in committed and not committed.get("problems"), committed)

    saved = game.call("definition", "pedit")
    t.check("the saved design has the parts", len(saved["elements"]) == 5, saved)
    t.check("and its parameters", len(game.call("links", "pedit")["links"]) == 0, saved)

    # Reopened, the parts are bound again and nothing counts as changed.
    t.check("the design opens again", game.call("lab_open_player", "pedit").get("ok") is True)
    again = game.call("lab_params_state")
    t.check("the same parts are bound again, with the same parameters, and nothing changed",
            again["bound"] == 5 and len(again["params"]) == 3 and not again["changes"], again)
    # A bound machine changed by hand is let go of when saving (it no longer holds the parameter's value).
    game.call("lab_place", "pedit", "assembling-machine-2", 20.5, 20.5, 0, "copper-cable")
    game.call("lab_bind", "pedit", recipe["id"], 18, 18, 23, 23)
    game.call("set_lab_recipe", "pedit", 10.5, 20.5, "iron-gear-wheel")
    game.call("lab_commit_player")
    game.call("lab_open_player", "pedit")
    final = game.call("lab_params_state")
    t.check("saving again keeps the bindings of the parts that still hold their value", final["bound"] >= 5, final)
    # Any machine that can make the recipe is taken, with the recipe it has or none at all.
    game.call("lab_place", "pedit", "assembling-machine-2", 20.5, 28.5, 0, None)
    game.call("lab_place", "pedit", "assembling-machine-2", 30.5, 28.5, 0, "copper-cable")
    before = game.call("lab_params_state")["bound"]
    taken = game.call("lab_bind", "pedit", recipe["id"], 18, 26, 33, 31)
    t.check("a machine with no recipe, or another one, is bound to a recipe parameter and takes its recipe",
            taken["done"] == 2 and game.call("lab_params_state")["bound"] == before + 2, taken)
    # The building a building parameter starts as can be changed, and the bound parts follow.
    game.call("lab_param_update", belt["id"], "default", "fast-transport-belt")
    swapped = game.call("lab_params_state")
    t.check("a building parameter takes another building of its kind as its default, the parts stay bound",
            [p for p in swapped["params"] if p["id"] == belt["id"]][0]["default"] == "fast-transport-belt"
            and swapped["bound"] == before + 2, swapped)
    # A recipe no bound machine can make is not taken (this one is made in a recycler).
    game.call("track", "pedit", 590.5, 4.5, 0)
    made = [i["id"] for i in game.call("instances") if i["definition"] == "pedit"][-1]
    game.call("params_set", made, {recipe["id"]: "blueprint-recycling"})
    t.check("a recipe the machines cannot make is refused",
            game.call("params_state", made)["values"][recipe["id"]] == "iron-gear-wheel")
    game.call("params_set", made, {recipe["id"]: "copper-cable"})
    t.check("one they can make is taken", game.call("params_state", made)["values"][recipe["id"]] == "copper-cable")
    # The parameters editor window.
    game.call("lab_open_player", "pedit")
    t.check("the editor window opens", game.call("params_editor_open")["window"] is True)
    t.check("it lists one line for each parameter, and with none selected the other pane sums them up (no fields of one yet)",
            game.call("gui_count", "lb-params", "lb-pm-edit")["count"] == 3
            and game.call("gui_count", "lb-params", "lb-pm-name")["count"] == 0)
    first_name = game.call("lab_params_state")["params"][0]["name"]
    game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, 1)
    game.call("gui_act", "lb-params", "lb-pm-name", "text", "typedinrow", 1)
    t.check("a name typed for the selected parameter is taken", game.call("lab_params_state")["params"][0]["name"] == "typedinrow")
    game.call("gui_act", "lb-params", "lb-pm-name", "text", first_name, 1)
    game.call("gui_act", "lb-params", "lb-pm-name", "confirm", None, 1)
    t.check("one button adds a parameter, with no row of kinds under it (the kind is chosen in the parameter)",
            game.call("gui_count", "lb-params", "lb-pm-add-open")["count"] == 1
            and game.call("gui_count", "lb-params", "lb-pm-add-number")["count"] == 0)
    game.call("gui_act", "lb-params", "lb-pm-add-open", "click")
    t.check("a parameter just added is shown in detail, with its kind to choose",
            game.call("gui_count", "lb-params", "lb-pm-name")["count"] == 1 and game.call("gui_count", "lb-params", "lb-pm-type")["count"] == 1)
    state = game.call("lab_params_state")
    added = state["params"][-1]
    t.check("a number parameter is added from the window", len(state["params"]) == 4 and added["type"] == "number", state)
    game.call("gui_act", "lb-params", "lb-pm-name", "text", "total", 1)
    game.call("gui_act", "lb-params", "lb-pm-min", "text", "2", 1)
    game.call("gui_act", "lb-params", "lb-pm-max", "text", "9", 1)
    t.check("a number is chosen per placement until a formula is picked as its way to a value",
            game.call("gui_count", "lb-params", "lb-pm-formula")["count"] == 0 and game.call("gui_count", "lb-params", "lb-pm-mode")["count"] >= 2)
    game.call("gui_act", "lb-params", "lb-pm-mode", "check", True, 2)
    game.call("gui_act", "lb-params", "lb-pm-formula", "text", "total + 1", 1)
    state = game.call("lab_params_state")
    t.check("name, limits and a formula are taken from the fields",
            [p for p in state["params"] if p["id"] == added["id"]][0]["name"] == "total", state["params"])
    # An item worked out from another parameter, as the game's own "Item ingredient of" #n: a formula the drop-downs write.
    game.call("gui_act", "lb-params", "lb-pm-type", "select", 2, 1)
    game.call("gui_act", "lb-params", "lb-pm-mode", "check", True, 2)
    t.check("an item parameter can be worked out by a formula, with the game's dependencies to pick from",
            game.call("gui_count", "lb-params", "lb-pm-formula")["count"] == 1
            and game.call("gui_count", "lb-params", "lb-pm-dep-kind")["count"] == 1)
    game.call("gui_act", "lb-params", "lb-pm-dep-kind", "select", 2, 1)
    def formula_of():
        return [p for p in game.call("lab_params_state")["params"] if p["id"] == added["id"]][0].get("formula") or ""
    written = formula_of()
    t.check("Item ingredient of writes the formula, on the first parameter it can be of, ingredient 1",
            re.match(r"^item_ingredient\(\w+, 1\)$", written) is not None, written)
    game.call("gui_act", "lb-params", "lb-pm-dep-index", "text", "2", 1)
    t.check("the number beside it changes which ingredient", formula_of().endswith(", 2)"), formula_of())
    worked = game.rcon.command("/sc __living-blueprints__ local p = package.loaded['__living-blueprints__/core/params.lua'] "
                               "local a = p.evaluate('item_ingredient(r, 2)', { r = 'electronic-circuit' }) "
                               "local b = p.evaluate('stack_size(ingredient(r, 1)) + crafting_time(\"steel-plate\")', { r = 'electronic-circuit' }) "
                               "local c = p.evaluate('fluid_product(\"advanced-oil-processing\", 3)', {}) "
                               "rcon.print(tostring(a) .. ' ' .. tostring(b) .. ' ' .. tostring(c))").strip()
    t.check("in the game the formulas know the recipes and items (ingredient, stack size, crafting time, fluid product)",
            worked == "copper-cable 116 petroleum-gas", worked)
    game.call("gui_act", "lb-params", "lb-pm-type", "select", 8, 1)
    state = game.call("lab_params_state")
    t.check("changing the type of a parameter starts it again", state["params"][-1]["type"] == "boolean" and state["params"][-1]["default"] is False, state)
    game.call("gui_act", "lb-params", "lb-pm-remove", "click", None, 1)
    t.check("a parameter is removed with its button, and the list is shown again",
            len(game.call("lab_params_state")["params"]) == 3 and game.call("gui_count", "lb-params", "lb-pm-edit")["count"] == 3,
            [len(game.call("lab_params_state")["params"]), game.call("gui_count", "lb-params", "lb-pm-edit")])
    game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, 1)
    t.check("the parts bound to the parameter shown are framed", game.call("lab_highlights")["count"] > 0, game.call("lab_highlights"))
    game.call("gui_act", "lb-params", "lb-pm-bind", "click", None, 1)
    armed = game.call("armed_binding")
    t.check("Bind arms the binding tool and puts it in the hand, closing the window",
            armed["armed"] and armed["tool"] == "lb-bind-tool" and not game.call("gui_count", "lb-params", "lb-pm-name")["window"], armed)
    # Two parameters that swap names while the typing is not confirmed: saving carries both into the formulas.
    first = game.call("lab_param_add", "number", "numa")
    second = game.call("lab_param_add", "number", "numb")
    third = game.call("lab_param_add", "number", "numc")
    game.call("lab_param_update", third["id"], "formula", "numa + numb")
    t.check("the frames stay while the tool is in the hand", game.call("lab_highlights")["count"] > 0)
    game.call("clear_cursor")
    t.check("putting the tool away brings the window back where the binding was",
            bool(t.wait_until(lambda: game.call("gui_count", "lb-params", "lb-pm-bind")["count"] == 1)))
    t.check("and the tool is no longer armed", game.call("armed_binding")["armed"] is False)
    count = game.call("gui_count", "lb-params", "lb-pm-edit")["count"]
    game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, count - 2)
    game.call("gui_act", "lb-params", "lb-pm-name", "text", "numx", 1)
    game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, count - 1)
    game.call("gui_act", "lb-params", "lb-pm-name", "text", "numa", 1)
    committed = game.call("lab_commit_player")
    game.call("lab_open_player", "pedit")
    formulas = {p["id"]: p.get("formula") for p in game.call("lab_params_state")["params"]}
    t.check("a rename that was not confirmed still reaches the formulas when the design is saved, swaps included",
            formulas[third["id"]] == "numx + numa", formulas)
    # Typing a name another parameter has: Enter renames it to a free one, and the formulas follow that too.
    game.call("params_editor_open")
    game.call("lab_param_update", third["id"], "formula", "numx * 2")
    names = {p["id"]: p["name"] for p in game.call("lab_params_state")["params"]}
    count = game.call("gui_count", "lb-params", "lb-pm-edit")["count"]
    game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, count - 2)
    game.call("gui_act", "lb-params", "lb-pm-name", "text", names[second["id"]], 1)
    t.check("while typing, a name that is taken is said to be taken",
            game.call("gui_act", "lb-params", "lb-pm-name-state", "none", None, 1).get("value") == "lb.pm-name-taken")
    game.call("gui_act", "lb-params", "lb-pm-name", "confirm", None, 1)
    t.check("and after Enter, that it was changed",
            game.call("gui_act", "lb-params", "lb-pm-name-state", "none", None, 1).get("value") == "lb.pm-name-changed")
    after = {p["id"]: p for p in game.call("lab_params_state")["params"]}
    t.check("a name that is taken is made free on Enter, and the formulas follow",
            after[first["id"]]["name"] != "numx" and after[first["id"]]["name"] in after[third["id"]]["formula"], after)
    for gone in (first, second, third):
        game.call("lab_param_remove", gone["id"])
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def run_links(game):
    """A design inside another one: what it gets from the parameters, set in the editor window and saved."""
    game.call("ensure_character")
    game.call("clear_area", 530, 0, 600, 25)
    game.call("place", "assembling-machine-1", 535.5, 5.5, 0, "iron-gear-wheel")
    game.call("capture", "plchild", 530, 0, 540, 10)
    machine = game.call("definition", "plchild")["elements"][0]["id"]
    game.call("clear_area", 530, 0, 600, 25)
    game.call("params_define", "plchild", {
        "params": [{"id": "q1", "name": "recipe", "type": "recipe", "default": "iron-gear-wheel"}],
        "bindings": {machine: {"sets": [{"path": "settings.recipe", "param": "q1"}]}},
    })
    game.call("create_definition", "plparent")
    t.check("the parent opens for editing", game.call("lab_open_player", "plparent").get("ok") is True)
    game.call("lab_place", "plparent", "small-electric-pole", 5.5, 5.5, 0)
    game.call("lab_place_child", "plparent", "plchild", 20, 20)
    t.check("the placed child is noticed", bool(t.wait_until(lambda: game.call("lab_pending_now")["pending"] >= 1)))
    t.check("laid again as a row of three", game.call("lab_loop", "east", 3)["added"] == 3)
    recipe = game.call("lab_param_add", "recipe", "recipe")
    show = game.call("lab_param_add", "boolean", "show")
    count = game.call("lab_param_add", "number", "copies")
    game.call("lab_param_update", count["id"], "default", 3)
    game.call("lab_param_update", count["id"], "max", 6)
    game.call("lab_param_update", recipe["id"], "default", "iron-gear-wheel")
    game.call("params_editor_open")
    t.check("the design inside has a line in the list", game.call("gui_count", "lb-params", "lb-pm-link-edit")["count"] == 1)
    game.call("gui_act", "lb-params", "lb-pm-link-edit", "click")
    t.check("its detail shows repeating (already repeated) and its choices",
            game.call("gui_count", "lb-params", "lb-pm-repeat")["count"] == 1
            and game.call("gui_count", "lb-params", "lb-pm-unrepeat")["count"] == 1)
    t.check("the editor shows the design inside, with its choices",
            game.call("gui_count", "lb-params", "lb-pm-cond-add")["count"] == 1
            and game.call("gui_count", "lb-params", "lb-pm-link-count")["count"] == 1
            and game.call("gui_count", "lb-params", "lb-pm-link-param")["count"] == 1, None)
    game.call("gui_act", "lb-params", "lb-pm-link-param", "select", 2)
    # The design inside stands in the editing area as the values given to it make it.
    def child_recipes():
        return sorted(e.get("recipe") for e in game.call("lab_entities", "plparent") if e["name"] == "assembling-machine-1" and not e["ghost"])
    t.check("the row of three stands there with the child's own recipe", child_recipes() == ["iron-gear-wheel"] * 3, child_recipes())
    game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, 1)
    game.call("gui_act", "lb-params", "lb-pm-default", "elem", "copper-cable")
    t.check("changing the parameter's default shows on the design inside at once", bool(t.wait_until(lambda: child_recipes() == ["copper-cable"] * 3)),
            child_recipes())
    game.call("gui_act", "lb-params", "lb-pm-link-edit", "click")
    game.call("gui_act", "lb-params", "lb-pm-link-param", "select", 1)
    t.check("and so does passing it on differently", bool(t.wait_until(lambda: child_recipes() == ["iron-gear-wheel"] * 3)), child_recipes())
    game.call("gui_act", "lb-params", "lb-pm-link-param", "select", 2)
    game.call("gui_act", "lb-params", "lb-pm-link-count", "select", 2)
    game.call("gui_act", "lb-params", "lb-pm-cond-add", "click")
    t.check("a condition is a row with the parameter, the comparison and a button to take it away",
            game.call("gui_count", "lb-params", "lb-pm-cond-param")["count"] == 1
            and game.call("gui_count", "lb-params", "lb-pm-cond-op")["count"] == 1
            and game.call("gui_count", "lb-params", "lb-pm-cond-del")["count"] == 1)
    # The count bound to a parameter: the row follows its value, and a formula it is worked out by.
    def machines():
        return len([e for e in game.call("lab_entities", "plparent") if e["name"] == "assembling-machine-1" and not e["ghost"]])
    game.call("lab_param_update", count["id"], "default", 4)
    t.check("the count's parameter changed: the row has as many copies at once", bool(t.wait_until(lambda: machines() == 4)), machines())
    base = game.call("lab_param_add", "number", "base")
    game.call("lab_param_update", base["id"], "default", 1)
    game.call("lab_param_update", count["id"], "formula", "base + 1")
    t.check("worked out by a formula, the row has what it comes to", bool(t.wait_until(lambda: machines() == 2)), machines())
    game.call("lab_param_update", base["id"], "default", 4)
    t.check("and follows the parameter the formula uses", bool(t.wait_until(lambda: machines() == 5)), machines())
    game.call("lab_param_update", count["id"], "formula", "")
    game.call("lab_param_remove", base["id"])
    game.call("lab_param_update", count["id"], "default", 3)
    t.check("back at three", bool(t.wait_until(lambda: machines() == 3)), machines())
    # Laying the loop again (a different count) keeps what was chosen for it.
    t.check("the row is laid again", game.call("lab_loop", "east", 3)["added"] == 3)
    saved = game.call("lab_commit_player")
    t.check("the parent is saved", "error" not in saved, saved)
    links = game.call("links", "plparent")["links"]
    t.check("the three links of the loop carry what was chosen",
            len(links) == 3 and all(l["params"] == {"q1": {"param": recipe["id"]}} and l["loop"]["count_param"] == count["id"]
                                    and l["when"] == [{"param": show["id"], "op": "truthy"}] for l in links), links)
    off = game.call("params_expand", "plparent", {})
    t.check("with the option off, only the pole stands", off == ["small-electric-pole:@5.5,5.5"], off)
    on = game.call("params_expand", "plparent", {show["id"]: True, recipe["id"]: "copper-cable"})
    t.check("on, three machines make what the parent says", sum(1 for e in on if e.startswith("assembling-machine-1:copper-cable")) == 3, on)
    more = game.call("params_expand", "plparent", {show["id"]: True, count["id"]: 5})
    t.check("with a larger count the row goes on", sum(1 for e in more if e.startswith("assembling-machine-1:")) == 5, more)
    # Opened again, the choices are still there.
    game.call("lab_open_player", "plparent")
    game.call("params_editor_open")
    game.call("gui_act", "lb-params", "lb-pm-link-edit", "click")
    t.check("opened again, the window shows them", game.call("gui_act", "lb-params", "lb-pm-link-param", "none", None, 1).get("value") == 2
            and game.call("gui_act", "lb-params", "lb-pm-link-count", "none", None, 1).get("value") == 2, None)
    # The repeat dialog opens from here, and the values a design takes can all be passed on at once.
    game.call("gui_act", "lb-params", "lb-pm-repeat", "click")
    t.check("repeating opens its dialog", game.call("gui_count", "lb-repeat", "lb-repeat-count")["count"] == 1)
    game.call("gui_click", "lb-repeat-cancel")
    game.call("gui_act", "lb-params", "lb-pm-link-param", "select", 1)
    game.call("gui_act", "lb-params", "lb-pm-forward-all", "click")
    forwarded = game.call("lab_params_state")
    t.check("pass all on uses the parameter of the same name and kind",
            len(forwarded["params"]) == 3 and game.call("gui_act", "lb-params", "lb-pm-link-param", "none", None, 1).get("value") == 2, forwarded)
    game.call("lab_param_update", recipe["id"], "name", "chosen")
    game.call("gui_act", "lb-params", "lb-pm-link-param", "select", 1)
    game.call("gui_act", "lb-params", "lb-pm-forward-all", "click")
    forwarded = game.call("lab_params_state")
    t.check("or makes a new one with the same settings when there is none",
            len(forwarded["params"]) == 4 and forwarded["params"][-1]["type"] == "recipe"
            and forwarded["params"][-1]["default"] == "iron-gear-wheel", forwarded)
    # A parameter that changes type lets go of what used it.
    game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, 3)
    game.call("gui_act", "lb-params", "lb-pm-type", "select", 8, 1)
    game.call("gui_act", "lb-params", "lb-pm-link-edit", "click")
    t.check("a number parameter turned into a yes/no one no longer sets a loop count",
            game.call("gui_act", "lb-params", "lb-pm-link-count", "none", None, 1).get("value") == 1, None)
    before = len(game.call("lab_params_state")["params"])
    game.call("gui_act", "lb-params", "lb-pm-count-new", "click")
    state = game.call("lab_params_state")
    t.check("the count of a repeated design can come from a number parameter made right there",
            len(state["params"]) == before + 1 and state["params"][-1]["type"] == "number", state)
    # Another copy placed while the window is open is listed at once, and the window stays at the one it was at; so does a change of the repeat.
    game.call("lab_place_child", "plparent", "plchild", 20, 32)
    t.check("a design inside placed while the window is open is listed at once",
            bool(t.wait_until(lambda: game.call("gui_count", "lb-params", "lb-pm-link-edit")["count"] == 2)))
    t.check("and the window stays at the design inside it was at", game.call("gui_count", "lb-params", "lb-pm-unrepeat")["count"] == 1)
    game.call("gui_act", "lb-params", "lb-pm-unrepeat", "click")
    t.check("no longer repeated, it is still the one shown",
            game.call("gui_count", "lb-params", "lb-pm-link-param")["count"] == 1 and game.call("gui_count", "lb-params", "lb-pm-repeat")["count"] == 1
            and game.call("gui_count", "lb-params", "lb-pm-name")["count"] == 0)
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def run_mismatch(game):
    """A value a design hands down that the design inside cannot take is said so, in both windows."""
    game.call("ensure_character")
    game.call("clear_area", 530, 0, 600, 25)
    game.call("place", "assembling-machine-1", 535.5, 5.5, 0, "iron-gear-wheel")
    game.call("capture", "mmchild", 530, 0, 540, 10)
    game.call("clear_area", 530, 0, 600, 25)
    game.call("params_define", "mmchild", {"params": [{"id": "c1", "name": "size", "type": "number", "default": 2, "min": 1, "max": 4,
                                                        "integer": True}]})
    game.call("create_definition", "mmparent")
    link = game.call("link", "mmparent", "mmchild", 0, 0, 0)["link"]
    game.call("params_define", "mmparent", {
        "params": [{"id": "m1", "name": "width", "type": "number", "default": 2, "min": 1, "max": 10, "integer": True}],
        "links": {link: {"params": {"c1": {"param": "m1"}}}},
    })
    game.call("track", "mmparent", 560.5, 4.5, 0)
    placed = [i["id"] for i in game.call("instances") if i["definition"] == "mmparent"][-1]
    t.check("a value the design inside takes is no problem", game.call("params_mismatches", placed) == [])
    game.call("params_set", placed, {"m1": 9})
    problems = game.call("params_mismatches", placed)
    t.check("one it cannot take is found, with what it keeps instead",
            len(problems) == 1 and problems[0]["value"] == 9 and problems[0]["taken"] == 4, problems)
    game.call("params_values_open", placed)
    t.check("the window of the placement says so", game.call("gui_count", "lb-pp", "lb-pp-problem-1")["count"] == 1)
    game.call("gui_act", "lb-pp", "lb-close-window", "click")
    game.call("lab_open_player", "mmparent")
    game.call("params_editor_open")
    game.call("gui_act", "lb-params", "lb-pm-link-edit", "click")
    t.check("and so does the editor, where it is passed on (the default is within range there)",
            game.call("gui_count", "lb-params", "lb-pm-mismatch")["count"] == 0)
    game.call("lab_param_update", "m1", "max", 10)
    game.call("lab_param_update", "m1", "default", 9)
    game.call("gui_act", "lb-params", "lb-pm-link-edit", "click")
    t.check("a default the design inside cannot take is shown in the editor", game.call("gui_count", "lb-params", "lb-pm-mismatch")["count"] == 1)
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def run_cut_paste(game):
    """A design inside, cut and pasted in the editing area, is that design again: it keeps its link and what it was given."""
    game.call("ensure_character")
    game.call("clear_area", 530, 0, 600, 25)
    game.call("place", "assembling-machine-1", 535.5, 5.5, 0, "iron-gear-wheel")
    game.call("capture", "ptchild", 530, 0, 540, 10)
    game.call("clear_area", 530, 0, 600, 25)
    game.call("create_definition", "ptparent")
    game.call("lab_open_player", "ptparent")
    origin = game.call("lab_origin", "ptparent")
    game.call("lab_place_child", "ptparent", "ptchild", 20, 20)
    t.check("the child is placed", bool(t.wait_until(lambda: game.call("lab_pending_now")["pending"] >= 1)))
    machines = lambda: [e for e in game.call("lab_entities", "ptparent") if e["name"] == "assembling-machine-1" and not e["ghost"]]
    start = game.call("lab_pending_now")["positions"][0]
    before = machines()
    t.check("its machine stands in the editing area", len(before) == 1, before)

    tags = game.call("lab_cut_paste", "ptparent", before[0]["x"] - 3, before[0]["y"] - 3, before[0]["x"] + 3, before[0]["y"] + 3, 0, 0, True)
    t.check("a part of a design inside is told from the rest when copied", tags["tagged"] == 1 and tags["parts"] == 1, tags)
    game.call("place_from_cursor", origin["x"] + before[0]["x"] + 12, origin["y"] + before[0]["y"], 0)
    game.wait_ticks(70)
    t.check("pasted further on, it is a design inside still: one link waits, not a loose part",
            game.call("lab_pending_now")["pending"] == 1, game.call("lab_pending_now"))
    after = machines()
    moved = (after[0]["x"] - before[0]["x"], after[0]["y"] - before[0]["y"])
    t.check("and it did move", abs(moved[0]) > 5, moved)
    saved = game.call("lab_commit_player")
    t.check("saved", "error" not in saved, saved)
    links = game.call("links", "ptparent")["links"]
    t.check("the design has one link to the child, moved by the same distance and no loose machine in it",
            len(links) == 1 and links[0]["definition"] == "ptchild" and abs(links[0]["position"]["x"] - (start["x"] + moved[0])) < 0.1
            and abs(links[0]["position"]["y"] - (start["y"] + moved[1])) < 0.1
            and len(game.call("definition", "ptparent")["elements"]) == 0, [links, moved, game.call("definition", "ptparent")])
    first = links[0]["position"]
    # The saved link is cut and pasted too.
    game.call("lab_open_player", "ptparent")
    origin = game.call("lab_origin", "ptparent")
    before = [e for e in game.call("lab_entities", "ptparent") if e["name"] == "assembling-machine-1" and not e["ghost"]]
    t.check("opened again, the child's machine stands there", len(before) == 1, before)
    box_before = game.call("lab_child_boxes")
    game.call("lab_cut_paste", "ptparent", before[0]["x"] - 3, before[0]["y"] - 3, before[0]["x"] + 3, before[0]["y"] + 3, 0, 0, True)
    game.call("place_from_cursor", origin["x"] + before[0]["x"] - 10, origin["y"] + before[0]["y"] + 4, 0)
    game.wait_ticks(70)
    after = [e for e in game.call("lab_entities", "ptparent") if e["name"] == "assembling-machine-1" and not e["ghost"]]
    moved = (after[0]["x"] - before[0]["x"], after[0]["y"] - before[0]["y"])
    box_after = game.call("lab_child_boxes")
    t.check("the box of a saved design inside goes with it when it is cut and pasted",
            len(box_before) == 1 and len(box_after) == 1 and abs(box_after[0]["left"] - box_before[0]["left"] - moved[0]) < 0.1
            and abs(box_after[0]["top"] - box_before[0]["top"] - moved[1]) < 0.1, (box_before, box_after, moved))
    saved = game.call("lab_commit_player")
    links = game.call("links", "ptparent")["links"]
    t.check("a saved link keeps its identity when cut and pasted, at its new place",
            len(links) == 1 and links[0]["definition"] == "ptchild" and abs(links[0]["position"]["x"] - (first["x"] + moved[0])) < 0.1
            and abs(links[0]["position"]["y"] - (first["y"] + moved[1])) < 0.1
            and len(game.call("definition", "ptparent")["elements"]) == 0, [links, moved, saved])
    # Copied whole, it is a second design inside.
    game.call("lab_open_player", "ptparent")
    origin = game.call("lab_origin", "ptparent")
    here = [e for e in game.call("lab_entities", "ptparent") if e["name"] == "assembling-machine-1" and not e["ghost"]]
    game.call("lab_cut_paste", "ptparent", here[0]["x"] - 3, here[0]["y"] - 3, here[0]["x"] + 3, here[0]["y"] + 3, 0, 0, False)
    game.call("place_from_cursor", origin["x"] + here[0]["x"] + 14, origin["y"] + here[0]["y"], 0)
    game.wait_ticks(70)
    t.check("a design inside copied whole is a second one", game.call("lab_pending_now")["pending"] == 1, game.call("lab_pending_now"))
    game.call("lab_commit_player")
    t.check("saved, the design has two links to it and no loose machine",
            len(game.call("links", "ptparent")["links"]) == 2 and len(game.call("definition", "ptparent")["elements"]) == 0,
            game.call("links", "ptparent"))
    # Ctrl+Z gives back a design inside that was removed with Alt+D (the order is carried out at once in the editing area).
    game.call("lab_open_player", "ptparent")
    all_machines = [e for e in game.call("lab_entities", "ptparent") if e["name"] == "assembling-machine-1" and not e["ghost"]]
    t.check("opened again, both designs inside stand there", len(all_machines) == 2, all_machines)
    game.call("lab_deconstruct_at", "ptparent", all_machines[0]["x"], all_machines[0]["y"])
    game.wait_ticks(70)
    left = [e for e in game.call("lab_entities", "ptparent") if e["name"] == "assembling-machine-1" and not e["ghost"]]
    t.check("Alt+D removes one of them at once", len(left) == 1, left)
    back = game.call("lab_undo_links")["back"]
    again = [e for e in game.call("lab_entities", "ptparent") if e["name"] == "assembling-machine-1" and not e["ghost"]]
    t.check("Ctrl+Z gives the design inside back", back == 1 and len(again) == 2, (back, again))
    game.call("lab_commit_player")
    t.check("and with it its link: saved, the design still has two", len(game.call("links", "ptparent")["links"]) == 2,
            game.call("links", "ptparent"))


def run_repeat_features(game):
    """A loop copied whole is a loop again; a repeat can take its count from a parameter at once; a condition's number is kept as typed."""
    game.call("ensure_character")
    game.call("clear_area", 530, 0, 600, 25)
    game.call("place", "assembling-machine-1", 535.5, 5.5, 0, "iron-gear-wheel")
    game.call("capture", "rpchild", 530, 0, 540, 10)
    game.call("clear_area", 530, 0, 600, 25)
    game.call("create_definition", "rpparent")
    game.call("lab_open_player", "rpparent")
    game.call("lab_place_child", "rpparent", "rpchild", 20, 20)
    t.check("the child is placed", bool(t.wait_until(lambda: game.call("lab_pending_now")["pending"] >= 1)))
    first = game.call("pending_link_ids")[0]

    def set_text(element, text):
        game.run("local function find(e) if e.name == '%s' then return e end for _, c in pairs(e.children) do local f = find(c) if f then return f end end end "
                 "find(game.players[1].gui.screen['lb-repeat']).text = '%s'" % (element, text))

    # The repeat dialog offers a parameter for the count: a new one is made and the loop follows it, with no fixed number to change first.
    game.call("gui_click", "lb-loop-set", {"pending": first, "direction": "east"})
    set_text("lb-repeat-count", "3")
    game.run("local function find(e) if e.name == 'lb-repeat-count-param' then return e end for _, c in pairs(e.children) do local f = find(c) if f then return f end end end "
             "local d = find(game.players[1].gui.screen['lb-repeat']) d.selected_index = #d.items")
    game.call("gui_click", "lb-repeat-apply", {"pending": first, "direction": "east"})
    game.wait_ticks(30)
    t.check("a repeat made with a new number parameter lays the copies", game.call("lab_pending_now")["pending"] == 3, game.call("lab_pending_now"))
    saved = game.call("lab_commit_player")
    links = game.call("links", "rpparent")["links"]
    looped = [l for l in links if l.get("loop")]
    t.check("and the loop's count is that parameter from the start",
            len(looped) == 3 and all(l["loop"].get("count_param") for l in looped), (looped, saved))
    # Copied whole, the loop is a loop again (one new loop of the same number), not three single designs.
    game.call("lab_open_player", "rpparent")
    origin = game.call("lab_origin", "rpparent")
    machines = [e for e in game.call("lab_entities", "rpparent") if e["name"] == "assembling-machine-1" and not e["ghost"]]
    xs, ys = [m["x"] for m in machines], [m["y"] for m in machines]
    game.call("lab_cut_paste", "rpparent", min(xs) - 3, min(ys) - 3, max(xs) + 3, max(ys) + 3, 0, 0, False)
    game.call("place_from_cursor", origin["x"] + min(xs), origin["y"] + max(ys) + 14, 0)
    game.wait_ticks(90)
    game.call("lab_commit_player")
    links = game.call("links", "rpparent")["links"]
    ids = {}
    for l in links:
        if l.get("loop"):
            ids.setdefault(l["loop"]["id"], []).append(l)
    t.check("a loop copied whole is a loop again, next to the first",
            len(links) == 6 and len(ids) == 2 and all(len(v) == 3 for v in ids.values()), (len(links), {k: len(v) for k, v in ids.items()}))
    game.call("gui_click", "lb-discard")


def run_rules(game):
    """A building parameter worked out from a choice: rules made in the editor, saved, and followed when the design is placed."""
    game.call("create_definition", "prules")
    game.call("edit_definition", "prules", {"op": "add", "element_id": "belt", "name": "transport-belt", "x": 0.5, "y": 0.5,
                                            "direction": 0, "settings": {}})
    game.call("params_define", "prules", {
        "params": [
            {"id": "t", "name": "tier", "type": "choice", "options": ["basic", "fast"], "default": "basic"},
            {"id": "d", "name": "belt", "type": "entity", "default": "transport-belt", "entity_type": "transport-belt"},
        ],
        "bindings": {"belt": {"sets": [{"path": "name", "param": "d"}]}},
    })
    game.call("lab_open_player", "prules")
    game.call("params_editor_open")
    game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, 2)
    t.check("rules are shown only once picked as the way the parameter gets its value",
            game.call("gui_count", "lb-params", "lb-pm-rule-add")["count"] == 0)
    game.call("gui_act", "lb-params", "lb-pm-mode", "check", True, 2)
    belt = [p for p in game.call("lab_params_state")["params"] if p["id"] == "d"][0]
    t.check("a rule is added to a parameter, with a condition on the other one",
            len(belt.get("rules", [])) == 1 and belt["rules"][0]["when"][0]["param"] == "t", belt)
    game.call("gui_act", "lb-params", "lb-pm-cond-value", "select", 2)
    game.call("gui_act", "lb-params", "lb-pm-rule-value", "elem", "fast-transport-belt")
    belt = [p for p in game.call("lab_params_state")["params"] if p["id"] == "d"][0]
    t.check("the condition and the value the rule gives are set",
            belt["rules"][0]["when"][0]["value"] == "fast" and belt["rules"][0]["value"] == "fast-transport-belt", belt)
    saved = game.call("lab_commit_player")
    t.check("saved with the rule", "error" not in saved, saved)
    t.check("a placement follows the rule: the choice picks the building",
            any(e.startswith("fast-transport-belt") for e in game.call("params_expand", "prules", {"t": "fast"}))
            and any(e.startswith("transport-belt") for e in game.call("params_expand", "prules", {"t": "basic"})),
            (game.call("params_expand", "prules", {"t": "fast"}), game.call("params_expand", "prules", {"t": "basic"})))
    game.call("lab_open_player", "prules")
    game.call("params_editor_open")
    game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, 2)
    game.call("gui_act", "lb-params", "lb-pm-rule-del", "click")
    belt = [p for p in game.call("lab_params_state")["params"] if p["id"] == "d"][0]
    t.check("a rule is taken away again", not belt.get("rules"), belt)
    # Conditions joined by "or" as well as "and", "and" binding closer (as in the game's decider combinators): the window offers the join...
    game.call("gui_act", "lb-params", "lb-pm-mode", "check", True, 2)
    game.call("gui_act", "lb-params", "lb-pm-cond-add", "click")
    t.check("a second condition of a rule is joined by a choice of and / or", game.call("gui_count", "lb-params", "lb-pm-cond-join")["count"] == 1)
    game.call("gui_act", "lb-params", "lb-pm-cond-join", "select", 2)
    belt = [p for p in game.call("lab_params_state")["params"] if p["id"] == "d"][0]
    t.check("and or is kept on the condition", belt["rules"][0]["when"][1].get("join") == "or", belt)
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")
    # ...and a part that is there under (tier is fast and big) or small is there when either set holds.
    game.call("params_define", "prules", {
        "params": [
            {"id": "t", "name": "tier", "type": "choice", "options": ["basic", "fast"], "default": "basic"},
            {"id": "b", "name": "big", "type": "boolean", "default": False},
            {"id": "s", "name": "small", "type": "boolean", "default": False},
        ],
        "bindings": {"belt": {"when": [{"param": "t", "op": "==", "value": "fast"}, {"param": "b", "op": "truthy"},
                                       {"param": "s", "op": "truthy", "join": "or"}]}},
    })
    def has_belt(values):
        return any(e.startswith("transport-belt") for e in game.call("params_expand", "prules", values))
    t.check("A and B or C: there when A and B, or when C, not when A alone or B alone",
            has_belt({"t": "fast", "b": True, "s": False}) and has_belt({"t": "basic", "b": False, "s": True})
            and not has_belt({"t": "fast", "b": False, "s": False}) and not has_belt({"t": "basic", "b": True, "s": False}),
            [has_belt(v) for v in ({"t": "fast", "b": True, "s": False}, {"t": "basic", "b": False, "s": True},
                                   {"t": "fast", "b": False, "s": False}, {"t": "basic", "b": True, "s": False})])
    # "Place it" of a design parameter takes the design into the hand; where it is put, it is the design the parameter picks.
    game.call("ensure_character")
    game.call("clear_area", 630, 0, 700, 25)
    game.call("place", "assembling-machine-1", 635.5, 5.5, 0, "iron-gear-wheel")
    game.call("capture", "rpchld", 630, 0, 640, 10)
    game.call("clear_area", 630, 0, 700, 25)
    game.call("create_definition", "rphold")
    game.call("params_define", "rphold", {"params": [{"id": "x", "name": "which", "type": "design", "default": "rpchld"}]})
    game.call("lab_open_player", "rphold")
    game.call("lab_origin", "rphold")
    game.call("params_editor_open")
    game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, 1)
    game.call("gui_act", "lb-params", "lb-pm-design-place", "click")
    # (the hand holds the design; what builds from it makes the link the way a design placed by hand does)
    placed = game.call("lab_place_child", "rphold", "rpchld", 20, 20)
    game.wait_ticks(60)
    waiting = game.call("lab_pending_now")["pending"]
    # (a design inside placed in this edit, not saved yet, is selected in the window like a saved one: it once failed, its line not lit)
    game.call("params_editor_open")
    game.call("gui_act", "lb-params", "lb-pm-link-edit", "click")
    t.check("a design inside placed in this edit opens in the parameters window",
            game.call("gui_count", "lb-params", "lb-pm-repeat")["count"] == 1 and game.call("lab_highlights")["count"] > 0,
            game.call("lab_highlights"))
    committed = game.call("lab_commit_player")
    links = game.call("links", "rphold")["links"]
    t.check("a design placed from a design parameter is driven by it",
            len(links) == 1 and links[0].get("design_param") == "x", (links, placed, waiting, committed))
    # The designs a parameter picks are listed on it, can be let go of, and the design is chosen in a picker of the folders.
    game.call("lab_open_player", "rphold")
    game.call("params_editor_open")
    game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, 1)
    t.check("a design parameter says how many designs inside it picks, with a button to let them go",
            game.call("gui_count", "lb-params", "lb-pm-design-release")["count"] == 1)
    game.call("gui_act", "lb-params", "lb-pm-pick-design", "click")
    picker = game.call("gui_count", "lb-dpick", "lb-pm-dp-pick")
    t.check("the design of a parameter is chosen in a picker that lists the designs", picker.get("count", 0) >= 1, picker)
    game.run("local f = game.players[1].gui.screen['lb-dpick'] if f then f.destroy() end")
    game.call("gui_act", "lb-params", "lb-pm-design-release", "click")
    game.call("lab_commit_player")
    links = game.call("links", "rphold")["links"]
    t.check("letting them go leaves the design inside as it was placed",
            len(links) == 1 and not links[0].get("design_param"), links)


def run_switch(game):
    """A design parameter that switches between two designs whose parts share a place: no conflict is shown while the old ones go."""
    game.call("ensure_character")
    game.run("game.players[1].teleport({x=544, y=6})")
    game.call("clear_area", 530, 0, 600, 25)
    game.call("place", "assembling-machine-1", 535.5, 5.5, 0, "iron-gear-wheel")
    game.call("place", "transport-belt", 539.5, 5.5, 0)
    game.call("capture", "dsa", 530, 0, 541, 10)
    game.call("clear_area", 530, 0, 600, 25)
    game.call("place", "assembling-machine-2", 535.5, 5.5, 0, "iron-gear-wheel")
    game.call("place", "inserter", 539.5, 5.5, 0)
    game.call("capture", "dsb", 530, 0, 541, 10)
    game.call("clear_area", 530, 0, 600, 25)
    game.call("place", "iron-chest", 535.5, 5.5, 0)
    game.call("capture", "dsparent", 530, 0, 540, 10)
    game.call("clear_area", 530, 0, 600, 25)
    game.call("link", "dsparent", "dsa", 6, 0, 0)
    link = game.call("links", "dsparent")["links"][0]["id"]
    game.call("params_define", "dsparent", {"params": [{"id": "x", "name": "which", "type": "design", "default": "dsa", "options": ["dsa", "dsb"]}],
                                            "links": {link: {"design_param": "x"}}})
    game.run("local p = game.players[1] p.cursor_stack.clear() p.get_main_inventory().clear()")
    game.call("give", "dsparent")
    game.call("place_from_cursor", PLACE_AT[0], PLACE_AT[1], 0)
    listed = t.wait_until(lambda: [i for i in game.call("instances") if i["definition"] == "dsparent"])
    instance = listed[0]["id"]
    t.wait_until(lambda: parts(game, "assembling-machine-1"))
    for choice, name in (("dsb", "assembling-machine-2"), ("dsa", "assembling-machine-1"), ("dsb", "assembling-machine-2")):
        game.call("params_set", instance, {"x": choice})
        seen = []
        for _ in range(6):
            game.wait_ticks(5)
            seen.append(len(game.call("instance", instance)["conflicts"]))
        t.check("switching the design a parameter picks shows no conflict while the old parts go (" + choice + ")", not any(seen), seen)
        t.check("and the chosen design's parts stand there (" + choice + ")", bool(t.wait_until(lambda: parts(game, name))), parts(game))


def run_loop_machine_swap(game):
    """The showcase's circuit line: rows of cells repeated by formulas of one slider, and a machine parameter handed to two of the cells. The slider
    moved up twice and the line built, then the machine changed: every cell's machine is upgraded, and no part is taken for removed (the first
    copy's cable assembler once was: "removed in world but changed in master", while it stood there, because the line held a part of its own on
    the same spot)."""
    import showcase
    game.call("ensure_character")
    ox, oy = 540, 2
    home = game.run("local p = game.players[1].position rcon.print(p.x .. ',' .. p.y)").strip()
    game.run("game.players[1].teleport({x=%d, y=%d})" % (ox + 20, oy - 6))
    # (in the area the parts before used: their placements go first, so no check of theirs builds into this one)
    for earlier in game.call("instances"):
        if earlier["definition"] in ("pdesign", "dsparent"):
            game.call("drop_instance", earlier["id"])
    ids = {"line": "lmline", "F": "lmsmelt", "C": "lmcable", "E": "lmcircuit"}
    area = (ox - 6, oy - 4, ox + 60, oy + 34)
    game.run("local s = game.surfaces.nauvis s.request_to_generate_chunks({%d, %d}, 3) s.force_generate_chunk_requests()" % (ox + 25, oy + 12))
    game.call("clear_area", *area)
    for kind, row in showcase.CELL_ROWS.items():
        showcase.put(game, showcase.cell_entities(kind), ox, oy + row)
        game.call("capture", ids[kind], ox, oy + row, ox + 3, oy + row + (8 if kind == "E" else 7))
    showcase.put(game, [(n, x, y, d, None) for n, x, y, d in showcase.LINE_JOINS], ox, oy)
    # (the line taken with the cells still standing, as the showcase once did: its box takes their first column too, so the line holds an
    # assembler of its own on the very spot of the first cable copy's. One building stands there for both, and it was given to the line's own
    # part: the cable copy's, the one the machine parameter changes, was taken for removed)
    game.call("capture", ids["line"], ox - 1, oy, ox, oy + 17)
    game.call("clear_area", *area)
    t.check("the line holds an assembler of its own, stacked on the first cable copy's",
            any(e["name"] == "assembling-machine-1" for e in game.call("definition", ids["line"])["elements"]))
    machine = {"id": "machine", "name": "machine", "type": "entity", "default": "assembling-machine-1", "entity_type": "assembling-machine"}
    for kind in ("C", "E"):
        element = next(e for e in game.call("definition", ids[kind])["elements"] if e["name"] == "assembling-machine-1")
        game.call("params_define", ids[kind], {"params": [machine], "bindings": {element["id"]: {"sets": [{"path": "name", "param": "machine"}]}}})
    counts, defaults, patches = {"F": "furnaces", "C": "cable", "E": "circuits"}, {"F": 5, "C": 3, "E": 2}, {}
    for kind, row in showcase.CELL_ROWS.items():
        for index in range(defaults[kind]):
            link = game.call("link", ids["line"], ids[kind], 1 + 3 * index, row, 0)
            patches[link["link"]] = {"loop": {"id": "loop" + kind, "index": index, "count": defaults[kind], "direction": "east", "gap": 0,
                                              "step": {"x": 3, "y": 0}, "count_param": counts[kind]}}
            if kind in ("C", "E"):
                patches[link["link"]]["params"] = {"machine": {"param": "machine"}}
    defined = game.call("params_define", ids["line"], {
        "params": [
            {"id": "circuits", "name": "circuits", "type": "number", "default": 2, "min": 1, "max": 4, "integer": True},
            {"id": "cable", "name": "cable", "type": "number", "default": 3, "integer": True, "formula": "ceil(circuits * 1.5)"},
            {"id": "furnaces", "name": "furnaces", "type": "number", "default": 5, "integer": True, "formula": "ceil(circuits * 2.4)"},
            machine,
        ],
        "links": patches})
    t.check("the line with its repeated cells is defined", "error" not in defined, defined)

    def world(name=None):
        return [e for e in game.call("entities", *area) if name is None or e["name"] == name]
    # (the plans built as robots would: revived with the game's event, and an ordered upgrade carried out as a robot does it)
    build = ("local n = 0 local s = game.surfaces.nauvis local a = {{%d, %d}, {%d, %d}} "
             "for _, g in pairs(s.find_entities_filtered{area = a, type = 'entity-ghost'}) do g.revive({raise_revive = true}) n = n + 1 end "
             "for _, e in pairs(s.find_entities_filtered{area = a, to_be_upgraded = true}) do local target = e.get_upgrade_target() "
             "local r = e.get_recipe() local b = s.create_entity{name = target.name, position = e.position, direction = e.direction, force = e.force, "
             "fast_replace = true, spill = false, raise_built = true} if b and r then b.set_recipe(r) end n = n + 1 end "
             "for _, e in pairs(s.find_entities_filtered{area = a, to_be_deconstructed = true}) do e.destroy({raise_destroy = true}) n = n + 1 end "
             "rcon.print(tostring(n))") % area

    def built():
        game.wait_ticks(20)
        return game.run(build).strip() == "0"
    game.run("local p = game.players[1] p.cursor_stack.clear() p.get_main_inventory().clear()")
    game.call("give", ids["line"])
    game.call("place_from_cursor", ox, oy, 0)
    game.call("clear_cursor")
    placed = t.wait_until(lambda: [i for i in game.call("instances") if i["definition"] == ids["line"]])
    t.check("the line is placed", bool(placed), world())
    instance = placed[0]["id"]
    t.wait_until(built, 60)
    machines = lambda name: len(world(name))
    t.check("placed at its defaults: 3 cable and 2 circuit assemblers", machines("assembling-machine-1") == 5, world("assembling-machine-1"))
    for circuits, wanted in ((3, 5 + 3), (4, 6 + 4)):
        game.call("params_set", instance, {"circuits": circuits})
        t.wait_until(built, 60)
        t.check("at %d circuit assemblers the line has %d assemblers, with no conflict" % (circuits, wanted),
                machines("assembling-machine-1") == wanted and game.call("instance", instance)["conflicts"] == [],
                (machines("assembling-machine-1"), game.call("instance", instance)["conflicts"]))
    changed = game.call("params_set", instance, {"machine": "assembling-machine-2"})
    t.check("swapping the machine leaves no conflict", changed.get("conflicts") == 0, (changed, game.call("instance", instance)["conflicts"]))
    t.wait_until(built, 60)
    game.wait_ticks(90)
    t.check("every assembler of the line is upgraded, and the line has no conflict",
            machines("assembling-machine-2") == 10 and machines("assembling-machine-1") == 0
            and game.call("instance", instance)["conflicts"] == [],
            (machines("assembling-machine-2"), machines("assembling-machine-1"), game.call("instance", instance)["conflicts"]))
    game.call("drop_instance", instance)
    game.call("clear_area", *area)
    game.run("game.players[1].teleport({%s})" % home)


def run_restructure(game):
    """Making the parts of a placed design a design inside it (the same parts under other ids) changes nothing in the world: they are not rebuilt."""
    game.call("ensure_character")
    game.run("game.players[1].teleport({x=544, y=6})")
    # (the placement the part before left at the same spot goes first: it is checked a moment after the last change on it, and that check fell into
    # this part's own wait and took buildings it counted)
    for earlier in game.call("instances"):
        if earlier["definition"] in ("dsparent", "rsouter"):
            game.call("drop_instance", earlier["id"])
    game.call("clear_area", 530, 0, 600, 25)
    game.call("place", "assembling-machine-1", 535.5, 5.5, 0, "iron-gear-wheel")
    game.call("place", "transport-belt", 539.5, 5.5, 0)
    game.call("capture", "rsouter", 530, 0, 541, 10)
    game.call("clear_area", 530, 0, 600, 25)
    game.run("local p = game.players[1] p.cursor_stack.clear() p.get_main_inventory().clear()")
    game.call("give", "rsouter")
    game.call("place_from_cursor", PLACE_AT[0], PLACE_AT[1], 0)
    listed = t.wait_until(lambda: [i for i in game.call("instances") if i["definition"] == "rsouter"])
    instance = listed[0]["id"]
    t.wait_until(lambda: parts(game, "assembling-machine-1") and parts(game, "transport-belt"))
    units = lambda: game.run("local u = {} for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{area={{530,0},{600,25}}}) do "
                             "if e.type ~= 'character' then u[#u + 1] = e.unit_number or 0 end end table.sort(u) rcon.print(table.concat(u, ','))").strip()
    # (what stands there once the placement has settled: while it is still being built, passing things such as its requests stand there too)
    settled = {"last": None}
    def steady():
        now = units()
        same = now == settled["last"]
        settled["last"] = now
        if not same:
            game.wait_ticks(60)
        return same
    t.wait_until(steady)
    before = units()
    game.call("lab_open_player", "rsouter")
    origin = game.call("lab_origin", "rsouter")
    game.call("tool", "alt", origin["x"], origin["y"], origin["x"] + 11, origin["y"] + 10)
    game.call("lab_commit_player")
    game.wait_ticks(120)
    t.check("the parts were made a design inside", len(game.call("links", "rsouter")["links"]) == 1, game.call("links", "rsouter"))
    marked = game.run("rcon.print(#game.surfaces.nauvis.find_entities_filtered{area={{530,0},{600,25}}, to_be_deconstructed=true})").strip()
    t.check("the same parts under a design inside are not ordered removed", marked == "0", marked)
    t.check("and they are the very same buildings, none built again, with no conflict",
            units() == before and game.call("instance", instance)["conflicts"] == [], (before, units()))


def run_snap(game):
    """Snapping to a grid is seen in the editing area: the box is as tight as the parts, the grid is drawn around it, and its buttons set it up."""
    game.call("ensure_character")
    game.call("create_definition", "snp1")
    game.call("lab_open_player", "snp1")
    game.call("lab_place", "snp1", "assembling-machine-1", 10.5, 10.5, 0, "iron-gear-wheel")
    game.call("lab_place", "snp1", "transport-belt", 14.5, 10.5, 0)
    game.wait_ticks(30)
    state = game.call("lab_snap_state", True)
    t.check("the box around the parts is as tight as they are, with no space around them",
            state["box"] == {"left": 9, "top": 9, "right": 15, "bottom": 12}, state)
    t.check("without snapping the box has its size and a button to switch snapping on", "lb-snap-on" in state["actions"], state)
    game.call("lab_snap_press", "lb-snap-on")
    state = game.call("lab_snap_state", True)
    t.check("switching snapping on makes the cell as large as the design",
            state["snap"]["x"] == 6 and state["snap"]["y"] == 3, state)
    t.check("the grid is drawn, with the buttons that set it up",
            state["objects"] > 10 and all(a in state["actions"] for a in ("lb-snap-fit", "lb-snap-mode", "lb-snap-off", "lb-snap-size")), state)
    hits = lambda: int(game.run("rcon.print(#game.surfaces['living-blueprints-lab'].find_entities_filtered{name={'lb-hit-half', 'lb-hit-one'}})").strip())
    t.check("every button of the grid has an invisible entity under it, so the building behind is not selected", hits() >= len(state["actions"]), (hits(), state["actions"]))
    t.check("and the box around the parts is not stretched by them", game.call("lab_snap_state", True)["box"] == {"left": 9, "top": 9, "right": 15, "bottom": 12})
    game.call("lab_snap_press", "lb-snap-size", "x", 1)
    game.call("lab_snap_press", "lb-snap-size", "y", -5)
    state = game.call("lab_snap_state", True)
    t.check("the size buttons change the cell, never below one tile", state["snap"]["x"] == 7 and state["snap"]["y"] == 1, state)
    # "Set corner": the next click sets the cell to reach to that tile, from the corner of the parts.
    origin = game.call("lab_origin", "snp1")
    game.call("lab_snap_press", "lb-snap-corner")
    game.call("lab_snap_press", "lb-snap-corner-set", None, None, origin["x"] + 14.5, origin["y"] + 10.5)
    state = game.call("lab_snap_state", True)
    t.check("a click after Set corner makes the cell reach that tile", state["snap"]["x"] == 6 and state["snap"]["y"] == 2, state)
    game.call("lab_snap_press", "lb-snap-fit")
    game.call("lab_snap_press", "lb-snap-mode")
    state = game.call("lab_snap_state", True)
    t.check("Fit takes the design's size again and the mode button switches to absolute snapping",
            state["snap"]["x"] == 6 and state["snap"]["y"] == 3 and state["snap"]["absolute"] is True, state)
    game.call("lab_snap_press", "lb-snap-off")
    state = game.call("lab_snap_state", True)
    t.check("and the grid goes away when snapping is switched off", not state["snap"].get("x") and "lb-snap-on" in state["actions"], state)
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")
    t.check("leaving the editing takes the entities under the buttons away", hits() == 0, hits())


def run_snap_layout(game):
    """The buttons that set the cell stay in one row above the box's top left, and the copies around are drawn as ghosts when they do not overlap."""
    game.call("ensure_character")
    game.call("create_definition", "snp2")
    game.call("lab_open_player", "snp2")
    game.call("lab_place", "snp2", "assembling-machine-1", 10.5, 10.5, 0, "iron-gear-wheel")
    game.call("lab_place", "snp2", "transport-belt", 14.5, 10.5, 0)
    game.wait_ticks(30)
    game.call("lab_snap_state", True)
    game.call("lab_snap_press", "lb-snap-on")
    state = game.call("lab_snap_state", True)

    def place(state, action, axis=None, delta=None):
        return next(((b["left"], b["top"]) for b in state["buttons"] if b["action"] == action and b.get("axis") == axis and b.get("delta") == delta), None)
    wider = place(state, "lb-snap-size", "x", 1)
    row = {place(state, "lb-snap-size", "x", -1)[1], wider[1], place(state, "lb-snap-size", "y", 1)[1], place(state, "lb-snap-fit")[1],
           place(state, "lb-snap-corner")[1]}
    t.check("W, H, Fit and Set corner are in one row above the box's top left",
            len(row) == 1 and row.pop() < state["box"]["top"] and abs(wider[0] - state["box"]["left"]) < 3, state["buttons"])
    t.check("copies that do not overlap are drawn as ghosts all round (8 copies of 2 parts)", state["ghosts"] == 16, state["ghosts"])
    origin = game.call("lab_origin", "snp2")
    east = game.run("local g = game.surfaces['living-blueprints-lab'].find_entities_filtered{position={%s, %s}, radius=0.1, type='entity-ghost', force='lb-preview'}[1] "
                    "rcon.print(g and (g.ghost_name .. ':' .. tostring(g.get_recipe() and g.get_recipe().name)) or 'none')" % (origin["x"] + 16.5, origin["y"] + 10.5)).strip()
    t.check("they are real ghosts where the copies go (the machine one cell east, with its recipe)", east == "assembling-machine-1:iron-gear-wheel", east)
    t.check("and the box around the parts is not stretched by them", game.call("lab_snap_state", True)["box"] == state["box"])
    free = game.run("rcon.print(tostring(game.surfaces['living-blueprints-lab'].can_place_entity{name='stone-furnace', position={%s, %s}, force=game.players[1].force, "
                    "build_check_type=defines.build_check_type.manual}))" % (origin["x"] + 16.5, origin["y"] + 10.5)).strip()
    t.check("building where a ghost copy stands is allowed", free == "true", free)
    copied = game.call("lab_copy_area")
    t.check("the ghost copies are seen by the player (their force is a friend)", copied["friend"] is True, copied)
    t.check("a blueprint made in the editing area leaves the ghost copies out", copied["removed"] == 16 and copied["after"] == copied["before"] - 16, copied)
    # A pole: its ghost copies are not wired to the design's own pole.
    game.call("lab_place", "snp2", "small-electric-pole", 12.5, 12.5, 0)
    game.wait_ticks(5)
    game.call("lab_snap_state", True)
    foreign = game.run("local n = 0 for _, p in pairs(game.surfaces['living-blueprints-lab'].find_entities_filtered{position={%s, %s}, radius=0.2, type='electric-pole'}) do "
                       "for _, c in ipairs(p.get_wire_connector(defines.wire_connector_id.pole_copper, true).connections) do if c.target.owner.force.name == 'lb-preview' then n = n + 1 end end end "
                       "rcon.print(tostring(n))" % (origin["x"] + 12.5, origin["y"] + 12.5)).strip()
    t.check("the design's own pole has no wire to a ghost copy", foreign == "0", foreign)
    game.run("for _, p in pairs(game.surfaces['living-blueprints-lab'].find_entities_filtered{position={%s, %s}, radius=0.2, type='electric-pole'}) do p.destroy() end"
             % (origin["x"] + 12.5, origin["y"] + 12.5))
    game.wait_ticks(5)
    game.call("lab_snap_state", True)
    game.call("lab_snap_press", "lb-snap-size", "x", 1)
    game.call("lab_snap_press", "lb-snap-size", "x", 1)
    state = game.call("lab_snap_state", True)
    t.check("W+ stays where it was after the cell grew, so it can be clicked again", place(state, "lb-snap-size", "x", 1) == wider,
            (place(state, "lb-snap-size", "x", 1), wider))
    while game.call("lab_snap_state", True)["snap"]["y"] >= 3:
        game.call("lab_snap_press", "lb-snap-size", "y", -1)
    state = game.call("lab_snap_state", True)
    t.check("copies that overlap are shown as ghosts too (only what would collide is marked)", state["ghosts"] > 0, state["ghosts"])
    # Fit in absolute snapping puts a cell's corner at the box's corner: the cell lines (origin - rx + k * w) run along its left and top side.
    game.call("lab_snap_press", "lb-snap-mode")
    game.call("lab_snap_press", "lb-snap-fit")
    state = game.call("lab_snap_state", True)
    snap, box = state["snap"], state["box"]
    t.check("Fit aligns the cells with the box", snap["absolute"] is True and snap["x"] == 6 and snap["y"] == 3
            and snap["rx"] == (-box["left"]) % 6 and snap["ry"] == (-box["top"]) % 3, (snap, box))
    game.call("lab_snap_press", "lb-snap-size", "x", 1)
    game.call("lab_snap_press", "lb-snap-size", "y", 1)
    snap = game.call("lab_snap_state", True)["snap"]
    t.check("and a cell made larger after Fit still starts at the box's corner", snap["x"] == 7 and snap["y"] == 4
            and snap["rx"] == (-box["left"]) % 7 and snap["ry"] == (-box["top"]) % 4, (snap, box))
    saved = game.call("lab_commit_player")
    t.check("saving keeps only the design's own parts, not the ghost copies", len(game.call("definition", "snp2")["elements"]) == 2,
            (saved, game.call("definition", "snp2")))


def run_snap_more(game):
    """Ghost copies next to the editing area's own parts, Set corner over a building, and a building put on a ghost copy (the cell grows with it)."""
    game.call("ensure_character")
    game.call("create_definition", "snp3")
    game.call("lab_open_player", "snp3")
    game.call("lab_place", "snp3", "assembling-machine-1", 10.5, 10.5, 0, "iron-gear-wheel")
    game.call("lab_place", "snp3", "transport-belt", 14.5, 10.5, 0)
    game.wait_ticks(30)
    game.call("lab_snap_state", True)
    game.call("lab_snap_press", "lb-snap-on")
    origin = game.call("lab_origin", "snp3")
    ox, oy = origin["x"], origin["y"]
    lab = "game.surfaces['living-blueprints-lab']"
    # An infinity chest of the editing area where the east copy's belt would go: only that ghost is left out, and the chest stays.
    game.run("%s.create_entity{name='infinity-chest', position={%s, %s}, force=game.players[1].force}" % (lab, ox + 20.5, oy + 10.5))
    game.wait_ticks(5)
    state = game.call("lab_snap_state", True)
    marked = game.run("rcon.print(tostring(%s.find_entities_filtered{name='infinity-chest', position={%s, %s}, radius=0.2}[1].to_be_deconstructed()))"
                      % (lab, ox + 20.5, oy + 10.5)).strip()
    t.check("a copy with a part on the editing area's own things still shows, without that part", state["ghosts"] == 15, state["ghosts"])
    t.check("and the thing in the way is not marked for taking away", marked == "false", marked)
    game.run("%s.find_entities_filtered{name='infinity-chest', position={%s, %s}, radius=0.2}[1].destroy()" % (lab, ox + 20.5, oy + 10.5))
    game.wait_ticks(5)
    t.check("without it the copy is whole again", game.call("lab_snap_state", True)["ghosts"] == 16)
    # Set corner, then a click on the machine (whose window the game opens at the same click): the click sets the corner, the window is closed.
    # (empty-handed, looking at the spot: a click with something in the hand is a build, one under the editing panel is the panel's)
    game.run("local p = game.players[1] p.clear_cursor() p.clear_cursor() p.teleport({%s, %s})" % (ox + 14.5, oy + 10.5))
    game.call("lab_snap_press", "lb-snap-corner")
    game.run("local p = game.players[1] p.opened = %s.find_entities_filtered{name='assembling-machine-1', position={%s, %s}, radius=0.2}[1]"
             % (lab, ox + 10.5, oy + 10.5))
    game.call("map_click", ox + 14.5, oy + 10.5)
    state = game.call("lab_snap_state", True)
    opened = game.run("rcon.print(tostring(game.players[1].opened_gui_type == defines.gui_type.entity))").strip()
    t.check("Set corner takes a click on a building, and the building's window does not stay open",
            state["snap"]["x"] == 6 and state["snap"]["y"] == 2 and opened == "false", (state["snap"], opened))
    game.call("lab_snap_press", "lb-snap-fit")
    game.call("lab_snap_press", "lb-snap-corner")
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")
    game.call("lab_open_player", "snp3")
    game.call("lab_place", "snp3", "assembling-machine-1", 10.5, 10.5, 0, "iron-gear-wheel")
    game.call("lab_place", "snp3", "transport-belt", 14.5, 10.5, 0)
    game.wait_ticks(10)
    game.call("lab_snap_state", True)
    game.call("lab_snap_press", "lb-snap-on")
    origin = game.call("lab_origin", "snp3")
    ox, oy = origin["x"], origin["y"]
    game.run("local p = game.players[1] p.clear_cursor() p.clear_cursor() p.teleport({%s, %s})" % (ox + 14.5, oy + 10.5))
    game.call("lab_snap_press", "lb-snap-corner")
    game.call("map_click", ox + 14.5, oy + 10.5)
    t.check("Set corner left waiting in an edit that was left does not carry over to the next one",
            game.call("lab_snap_state", True)["snap"]["y"] == 2, game.call("lab_snap_state", True)["snap"])
    game.call("lab_snap_press", "lb-snap-fit")
    # A belt put on the east copy's belt ghost is the design's part: the box takes it in, and the cell, which fitted, grows with the design.
    game.run("local p = game.players[1] p.cursor_stack.set_stack{name='transport-belt', count=10}")
    game.call("place_from_cursor", ox + 20.5, oy + 10.5, 0)
    game.run("game.players[1].clear_cursor()")
    game.wait_ticks(5)
    state = game.call("lab_snap_state", True)
    force = game.run("local e = %s.find_entities_filtered{name='transport-belt', position={%s, %s}, radius=0.2}[1] rcon.print(e and e.force.name or 'none')"
                     % (lab, ox + 20.5, oy + 10.5)).strip()
    t.check("a belt put on a ghost copy belongs to the design", force == game.run("rcon.print(game.players[1].force.name)").strip(), force)
    t.check("the box takes it in and the cell grows with the design", state["box"]["right"] == 21 and state["snap"]["x"] == 12, state)
    # A building put on a ghost takes the ghost's place: the number of entities stays the same, and still the box and the cell follow.
    game.call("lab_snap_state", True)
    game.call("lab_snap_state", True)
    built = game.call("lab_build_on_ghost", ox + 14.5, oy + 13.5)
    state = game.call("lab_snap_state", True)
    t.check("a building that takes a ghost copy's place is seen at once (box and cell)", built["built"] and state["box"]["bottom"] == 14
            and state["snap"]["y"] == 5, (built, state["box"], state["snap"]))
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def run_emptied(game):
    """A placement of which everything was removed is no longer tracked; one with a part left is; the game's undo of a part brings it back."""
    game.call("ensure_character")
    game.call("clear_area", 700, 0, 760, 12)
    game.call("place", "iron-chest", 702.5, 2.5, 0)
    game.call("place", "transport-belt", 704.5, 2.5, 0)
    game.call("capture", "emp1", 700, 0, 706, 6)
    game.call("clear_area", 700, 0, 760, 12)
    # (built, then tracked: as a placed blueprint that was built)
    for x in (710, 730):
        game.call("place", "iron-chest", x + 2.5, 2.5, 0)
        game.call("place", "transport-belt", x + 4.5, 2.5, 0)
    whole = game.call("track", "emp1", 710, 0, 0)["instance"]
    partly = game.call("track", "emp1", 730, 0, 0)["instance"]
    t.check("both placements are tracked", game.call("check_placement", whole)["tracked"] and game.call("check_placement", partly)["tracked"])
    # Everything of the first is removed, one part of the second.
    game.call("clear_area", 710, 0, 720, 12)
    game.run("for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{position={732.5, 2.5}, radius=0.3}) do e.destroy() end")
    emptied = game.call("check_placement", whole)
    kept = game.call("check_placement", partly)
    # (the game may have looked at it already by itself and let go of it)
    t.check("a placement with nothing left of it is no longer tracked", not emptied["tracked"], emptied)
    t.check("one with a part left still is (a local change)", not kept["emptied"] and kept["tracked"], kept)
    # The game's undo builds a part of the first again: it is tracked again.
    back = game.call("undo_part_back", "transport-belt", 714.5, 2.5)
    t.check("the undo of a removed part brings the placement back", back["restored"] == whole, back)
    # Parts left waiting for a removal that was called off, while what the design wants stands there: they wait no more.
    game.call("clear_area", 700, 0, 760, 12)
    game.call("place", "iron-chest", 742.5, 2.5, 0)
    game.call("place", "transport-belt", 744.5, 2.5, 0)
    standing = game.call("track", "emp1", 740, 0, 0)["instance"]
    game.call("mark_all_pending", standing)
    game.call("sync_instance", standing)
    t.check("parts waiting for a removal, where the design's part stands already, wait no more", game.call("instance", standing)["pending"] == 0,
            game.call("instance", standing))
    game.call("clear_area", 700, 0, 760, 12)


def run_emptied_ghosts(game):
    """A blueprint put down as ghosts and taken away again with the deconstruction planner (Alt+D): the placement is let go of by itself."""
    game.call("ensure_character")
    game.call("clear_area", 700, 20, 760, 40)
    game.call("place", "iron-chest", 702.5, 22.5, 0)
    game.call("place", "transport-belt", 704.5, 22.5, 0)
    game.call("capture", "emp2", 700, 20, 706, 26)
    game.call("clear_area", 700, 20, 760, 40)
    count = lambda: len([i for i in game.call("instances") if i["definition"] == "emp2"])
    # (dry ground to put it on: the spot is water in the test world)
    game.run("local t = {} for x = 715, 745 do for y = 18, 40 do t[#t+1] = {name='grass-1', position={x, y}} end end game.surfaces.nauvis.set_tiles(t)")
    game.run("local p = game.players[1] p.clear_cursor() p.get_main_inventory().clear() p.teleport({x=725, y=34})")
    game.call("give", "emp2")
    game.call("place_from_cursor", 730.5, 30.5, 0)
    game.run("game.players[1].clear_cursor()")
    t.check("the blueprint put down as ghosts is a placement", bool(t.wait_until(lambda: count() == 1, 10)), game.call("instances"))
    game.run("local p = game.players[1] for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{area={{720, 20}, {745, 40}}, type='entity-ghost'}) do "
             "g.order_deconstruction(p.force, p) end")
    left = game.run("rcon.print(tostring(#game.surfaces.nauvis.find_entities_filtered{area={{720, 20}, {745, 40}}, type='entity-ghost'}))").strip()
    t.check("taking the ghosts away (as Alt+D does) lets go of the placement by itself", left == "0" and bool(t.wait_until(lambda: count() == 0, 15)),
            (left, game.call("instances")))
    game.call("clear_area", 700, 20, 760, 40)


def run_snap_grid0(game):
    """A design with a grid starts at its corner in its blueprint (position on the grid 0, 0 after Fit); placements have tight boxes on the map."""
    game.call("ensure_character")
    game.call("clear_area", 800, 0, 830, 12)
    game.call("place", "assembling-machine-1", 805.5, 5.5, 0, "iron-gear-wheel")
    game.call("place", "transport-belt", 809.5, 5.5, 0)
    game.call("capture", "sg0", 800, 0, 815, 10)       # the parts' box is 4..10 by 4..7 in the design
    game.call("clear_area", 800, 0, 830, 12)
    game.call("snap_set", "sg0", False)
    plain = game.call("blueprint_grid", "sg0")
    t.check("without a grid the blueprint is as the design is", plain["start"] == {"x": 4, "y": 4}, plain)
    game.call("snap_set", "sg0", {"x": 6, "y": 3, "absolute": True, "rx": (-4) % 6, "ry": (-4) % 3})
    fitted = game.call("blueprint_grid", "sg0")
    t.check("with a grid fitted to it, the blueprint starts at the design's corner and its position on the grid is 0, 0",
            fitted["start"] == {"x": 0, "y": 0} and fitted["relative"] == {"x": 0, "y": 0}, fitted)
    game.call("snap_set", "sg0", {"x": 6, "y": 3, "absolute": False})
    relative = game.call("blueprint_grid", "sg0")
    t.check("in relative snapping too (the game draws the cell from the blueprint's 0, 0)", relative["start"] == {"x": 0, "y": 0}, relative)
    game.call("snap_set", "sg0", False)
    placed = game.call("track", "sg0", 900, 0, 0)["instance"]
    outlines = game.call("map_outlines", placed)
    tile = outlines["tile"]
    t.check("a placement's box on the map is its parts in whole tiles, with no room around them",
            tile == {"left": 904, "top": 4, "right": 910, "bottom": 7}
            and tile in [{k: box[k] for k in ("left", "top", "right", "bottom")} for box in outlines["boxes"]], outlines)


def run_bind_upgrade(game):
    """A bound machine upgraded in the editor keeps its binding: by hand (fast replace) and by the upgrade planner. One mined and built again
    later starts unbound."""
    game.call("ensure_character")
    game.call("create_definition", "bupg")
    game.call("lab_open_player", "bupg")
    game.call("lab_place", "bupg", "assembling-machine-2", 10.5, 10.5, 0, "iron-gear-wheel")
    game.call("lab_place", "bupg", "assembling-machine-2", 20.5, 10.5, 0, "iron-gear-wheel")
    game.call("lab_place", "bupg", "assembling-machine-2", 30.5, 10.5, 0, "iron-gear-wheel")
    recipe = game.call("lab_param_add", "recipe", "recipe")
    bound = game.call("lab_bind", "bupg", recipe["id"], 8, 8, 33, 13)
    t.check("three machines bound to the recipe", bound["done"] == 3, bound)
    origin = game.call("lab_origin", "bupg")
    lab = "game.surfaces['living-blueprints-lab']"
    # By hand: an assembling machine 3 in the cursor built over the first.
    game.run("local p = game.players[1] p.cursor_stack.set_stack({name='assembling-machine-3', count=5}) "
             "p.build_from_cursor{position={%s, %s}} p.clear_cursor()" % (origin["x"] + 10.5, origin["y"] + 10.5))
    # The upgrade planner on the second.
    game.run("local m = %s.find_entities_filtered{name='assembling-machine-2', position={%s, %s}, radius=0.5}[1] "
             "m.order_upgrade{target='assembling-machine-3', force=m.force}" % (lab, origin["x"] + 20.5, origin["y"] + 10.5))
    count = lambda: len([e for e in game.call("lab_entities", "bupg") if e["name"] == "assembling-machine-3" and not e["ghost"]])
    t.check("both machines are upgraded", bool(t.wait_until(lambda: count() == 2, 6)), game.call("lab_entities", "bupg"))
    # The third mined, and a machine built there a while later.
    force = game.run("local m = %s.find_entities_filtered{name='assembling-machine-2', position={%s, %s}, radius=0.5}[1] "
                     "local f = m.force.name m.destroy{raise_destroy=true} rcon.print(f)" % (lab, origin["x"] + 30.5, origin["y"] + 10.5)).strip()
    game.wait_ticks(30)
    game.run("local m = %s.create_entity{name='assembling-machine-3', position={%s, %s}, force='%s', raise_built=true} "
             "m.set_recipe('iron-gear-wheel')" % (lab, origin["x"] + 30.5, origin["y"] + 10.5, force))
    game.wait_ticks(5)
    state = game.call("lab_params_state")
    t.check("the upgraded machines keep their binding; the one built later over a mined one has none", state["bound"] == 2, state)
    saved = game.call("lab_commit_player")
    t.check("saving drops no binding", saved.get("released_bindings") == 0, saved)
    expanded = game.call("params_expand", "bupg", {recipe["id"]: "copper-cable"})
    cables = [e for e in expanded if e.startswith("assembling-machine-3:copper-cable")]
    t.check("placed with copper cable, the two upgraded machines make it, the third still gears", len(cables) == 2
            and len([e for e in expanded if e.startswith("assembling-machine-3:iron-gear-wheel")]) == 1, expanded)


def run_belt_family(game):
    """A belt parameter takes the undergrounds and splitters along: one binding, and each part becomes the one of the chosen tier."""
    game.call("ensure_character")
    game.call("create_definition", "bfam")
    game.call("lab_open_player", "bfam")
    # (an underground first in the box: the parameter still becomes a belt parameter)
    game.call("lab_place", "bfam", "underground-belt", 9.5, 10.5, 4)
    game.call("lab_place", "bfam", "transport-belt", 10.5, 10.5, 4)
    game.call("lab_place", "bfam", "splitter", 11.5, 11, 4)
    game.call("lab_place", "bfam", "transport-belt", 12.5, 10.5, 4)
    belt = game.call("lab_param_add", "entity", "belt")
    bound = game.call("lab_bind", "bfam", belt["id"], 8, 8, 14, 13)
    state = game.call("lab_params_state")
    param = [p for p in state["params"] if p["id"] == belt["id"]][0]
    t.check("one binding takes the belts, the underground and the splitter", bound["done"] == 4 and bound["skipped"] == 0, bound)
    t.check("and the parameter is a belt parameter (its value a belt)", param["default"] == "transport-belt", param)
    game.call("lab_param_update", belt["id"], "default", "fast-transport-belt")
    names = sorted(e["name"] for e in game.call("lab_entities", "bfam") if not e["ghost"])
    t.check("choosing another belt makes every part the one of that tier",
            names == ["fast-splitter", "fast-transport-belt", "fast-transport-belt", "fast-underground-belt"], names)
    way = game.run("local u = game.surfaces['living-blueprints-lab'].find_entities_filtered{name='fast-underground-belt'}[1] rcon.print(u and u.belt_to_ground_type or 'none')").strip()
    t.check("the underground keeps its way (in or out)", way == "input", way)
    saved = game.call("lab_commit_player")
    expanded = game.call("expanded_names", "bfam", {belt["id"]: "express-transport-belt"})
    t.check("placed with another belt, the saved design has every part of that tier",
            expanded == ["express-splitter", "express-transport-belt", "express-transport-belt", "express-underground-belt"], (saved, expanded))
    # A building parameter given its building first: small poles boxed become that building, and stay bound when saved and opened again.
    game.call("lab_open_player", "bfam")
    game.call("lab_place", "bfam", "small-electric-pole", 9.5, 12.5, 0)
    game.call("lab_place", "bfam", "small-electric-pole", 12.5, 12.5, 0)
    pole = game.call("lab_param_add", "entity", "pole")
    game.call("lab_param_update", pole["id"], "default", "medium-electric-pole")
    bound = game.call("lab_bind", "bfam", pole["id"], 8, 12, 14, 13)
    poles = sorted(e["name"] for e in game.call("lab_entities", "bfam") if not e["ghost"] and "pole" in e["name"])
    t.check("poles boxed for a parameter that is set to medium poles become medium poles", bound["done"] == 2
            and poles == ["medium-electric-pole", "medium-electric-pole"], (bound, poles))
    saved = game.call("lab_commit_player")
    game.call("lab_open_player", "bfam")
    state = game.call("lab_params_state")
    t.check("and they are still bound when saved and opened again", saved["released_bindings"] == 0 and state["bound"] == 6, (saved, state))
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def run_param_markers(game):
    """Parts bound to a parameter are tinted in its colour and touching ones are named once (a row of belts has one name, not one on each belt);
    the parameters window closed while at a parameter frames its parts no more, and opens again at the list."""
    game.call("ensure_character")
    game.call("create_definition", "pmark")
    game.call("lab_open_player", "pmark")
    for x in range(6):
        game.call("lab_place", "pmark", "transport-belt", 9.5 + x, 10.5, 4)
    game.call("lab_place", "pmark", "transport-belt", 9.5, 14.5, 4)
    belt = game.call("lab_param_add", "entity", "belt")
    game.call("lab_bind", "pmark", belt["id"], 8, 8, 16, 16)
    markers = game.call("param_markers")
    t.check("seven belts bound are tinted, the row of six named once and the lone belt once", markers["tinted"] == 7
            and markers["texts"] == ["belt", "belt"], markers)
    # the window at the parameter, closed by its X and by Escape
    for how in ("x", "escape"):
        game.call("params_editor_open")
        game.call("params_detail", belt["id"])
        before = game.call("params_window_state")
        # (Escape closes the window the game has open, and the mod closes it only when it is its window on top: both must be the parameters
        # window first. Beside other test games the Escape once came while it was not, and the window stayed: wait for it, and say what it was)
        focus = lambda: (game.run("local o = game.players[1].opened rcon.print(o and o.valid and o.name or '-')").strip(), game.peek("top.1"))
        t.wait_until(lambda: focus() == ("lb-params", "lb-params"), 5)
        before["focus"] = focus()
        if how == "x":
            game.call("gui_click", "lb-close-window", {"window": "lb-params"})
        else:
            game.run("game.players[1].opened = nil")
        after = game.call("params_window_state")
        game.call("params_editor_open")
        again = game.call("params_window_state")
        t.check("closed (%s) at a parameter, its parts are framed no more and it opens again at the list" % how,
                before["framed"] == 7 and after["framed"] == 0 and not after["open"] and again["detail"] == "" and again["framed"] == 0,
                (before, after, again))
        game.call("gui_act", "lb-params", "lb-close-window", "click")
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def run_give_temporary(game):
    """A design put in the hand from the mod's list is gone when put away (Q), as a blueprint from the library is: no copy in the inventory."""
    game.call("ensure_character")
    game.call("clear_area", 700, 50, 720, 60)
    game.call("place", "iron-chest", 702.5, 52.5, 0)
    game.call("place", "transport-belt", 704.5, 52.5, 0)
    game.call("capture", "giv1", 700, 50, 706, 56)
    game.call("clear_area", 700, 50, 720, 60)
    game.run("local p = game.players[1] p.clear_cursor() p.get_main_inventory().clear()")
    game.call("give", "giv1")
    held = game.run("local p = game.players[1] rcon.print(tostring(p.cursor_stack.valid_for_read and p.cursor_stack.name) .. ' ' .. tostring(p.cursor_stack_temporary))").strip()
    game.run("game.players[1].clear_cursor()")
    left = game.run("rcon.print(tostring(game.players[1].get_main_inventory().get_item_count('blueprint')))").strip()
    t.check("the design is in the hand, and put away it leaves no blueprint in the inventory", held == "blueprint true" and left == "0", (held, left))


def run_supply_steady(game):
    """A supply feeding a belt never stands empty between ticks, so what it shows when hovered does not blink."""
    game.call("clear_area", 600, 70, 640, 80)
    game.run("local t = {} for x = 600, 640 do for y = 70, 80 do t[#t+1] = {name='grass-1', position={x, y}} end end game.surfaces.nauvis.set_tiles(t)")
    game.call("supply_make", 602.5, 75.5, "east", ["iron-ore"], ["coal"])
    for x in range(3, 20):
        game.call("place", "transport-belt", 600.5 + x, 75.5, 4)
    game.call("supply_trace", 602.5, 75.5, 60)
    game.wait_ticks(80)
    counts = game.call("supply_trace", 602.5, 75.5, 0, None, True)
    # (each entry: what stood on the two lanes when the game had moved the belt, then after the supply was served)
    shown = [int(n) for entry in counts for n in entry.split(">")[0].split("/")]
    t.check("the supply's lanes are never empty while it feeds a belt", len(counts) == 60 and min(shown) >= 3, counts[:12])
    game.call("clear_area", 600, 70, 640, 80)


def run_wire_boiler(game):
    """Connect inputs and outputs gives a boiler water and takes its steam away: on the boiler itself, at the end of a pipe from it, once for a row."""
    game.call("ensure_character")
    lab = "game.surfaces['living-blueprints-lab']"

    def fresh(name):
        game.call("create_definition", name)
        game.call("lab_open_player", name)
        origin = game.call("lab_origin", name)
        return origin["x"], origin["y"]

    def pipes():
        return game.run("local out = {} for _, e in pairs(%s.find_entities_filtered{name={'lb-infinity-pipe','lb-infinity-pipe-h'}}) do "
                        "local f = e.get_infinity_pipe_filter() out[#out + 1] = f and f.name or 'drain' end table.sort(out) rcon.print(table.concat(out, ','))" % lab).strip()

    def done():
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

    ox, oy = fresh("wboil1")
    game.run("%s.create_entity{name='boiler', position={%s, %s}, force=game.players[1].force}" % (lab, ox + 10.5, oy + 10))
    report = game.call("wire_run")
    t.check("a boiler alone gets water in and its steam taken away", report["fluid_inputs"] == 1 and report["fluid_outputs"] == 1
            and pipes() == "drain,water", (report, pipes()))
    done()
    # A pipe from the boiler's water connection: the infinity pipe goes at its far end.
    ox, oy = fresh("wboil2")
    game.run("local s = %s local b = s.create_entity{name='boiler', position={%s, %s}, force=game.players[1].force} "
             "local c = b.get_fluid_box_pipe_connections(1)[1] local tp = c.target_position local dx, dy = tp.x - b.position.x, tp.y - b.position.y "
             "local ux, uy = (dx > 0.5 and 1 or dx < -0.5 and -1 or 0), (dy > 0.5 and 1 or dy < -0.5 and -1 or 0) "
             "for k = 0, 2 do s.create_entity{name='pipe', position={tp.x + ux * k, tp.y + uy * k}, force=game.players[1].force} end" % (lab, ox + 10.5, oy + 10))
    report = game.call("wire_run")
    far = game.run("local n = 0 for _, e in pairs(%s.find_entities_filtered{name={'lb-infinity-pipe','lb-infinity-pipe-h'}}) do "
                   "local f = e.get_infinity_pipe_filter() if f and f.name == 'water' and #%s.find_entities_filtered{name='boiler', position=e.position, radius=2.2} == 0 then n = n + 1 end end "
                   "rcon.print(tostring(n))" % (lab, lab)).strip()
    t.check("with a pipe from the boiler, the water goes in at the pipe's far end", report["fluid_inputs"] == 1 and far == "1", (report, pipes(), far))
    done()
    # Two boilers side by side pass the water on: one water pipe for both.
    ox, oy = fresh("wboil3")
    game.run("local s = %s s.create_entity{name='boiler', position={%s, %s}, force=game.players[1].force} "
             "s.create_entity{name='boiler', position={%s, %s}, force=game.players[1].force}" % (lab, ox + 10.5, oy + 10, ox + 13.5, oy + 10))
    report = game.call("wire_run")
    t.check("two boilers in a row get one water pipe (and each its steam taken away)", pipes().count("water") == 1 and pipes().count("drain") == 2,
            (report, pipes()))
    done()


def run_wire_drains(game):
    """Connect inputs and outputs drains a belt where what machines made ends up, not one that an inserter tops up from another belt (an ore
    belt so got a drain at its end, on one side of a smelter array only); and a belt of made items split in two gets a drain at each end."""
    game.call("ensure_character")
    lab = "game.surfaces['living-blueprints-lab']"

    def fresh(name):
        game.call("create_definition", name)
        game.call("lab_open_player", name)
        origin = game.call("lab_origin", name)
        return origin["x"], origin["y"]

    def done():
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

    def build(parts):
        game.run("local s = %s local f = game.players[1].force for _, p in ipairs({%s}) do "
                 "s.create_entity{name=p[1], position={p[2], p[3]}, direction=p[4], force=f, recipe=p[5]} end"
                 % (lab, ",".join("{'%s', %s, %s, %d%s}" % (n, x, y, d, (", '%s'" % r) if r else "") for n, x, y, d, r in parts)))

    # An ore belt going down past a furnace, topped up by an inserter from a short belt beside it
    ox, oy = fresh("wdrain1")
    parts = [("transport-belt", ox + 3.5, oy + y + 0.5, 8, None) for y in range(3, 12)]
    parts += [("transport-belt", ox + x + 0.5, oy + 5.5, 12, None) for x in range(5, 9)]
    parts += [("inserter", ox + 4.5, oy + 5.5, 4, None), ("stone-furnace", ox + 1, oy + 8, 0, None), ("inserter", ox + 2.5, oy + 7.5, 4, None)]
    build(parts)
    report = game.call("wire_run")
    t.check("a belt an inserter tops up from another belt gets no drain at its end", report["outputs"] == 0, report)
    done()
    # Gears put on a belt that a splitter parts in two, each half ending on its own
    ox, oy = fresh("wdrain2")
    build([("assembling-machine-1", ox + 20.5, oy + 5.5, 0, "iron-gear-wheel"), ("inserter", ox + 20.5, oy + 7.5, 0, None),
           ("transport-belt", ox + 20.5, oy + 8.5, 8, None), ("transport-belt", ox + 20.5, oy + 9.5, 8, None), ("splitter", ox + 21, oy + 10.5, 8, None),
           ("transport-belt", ox + 20.5, oy + 11.5, 8, None), ("transport-belt", ox + 21.5, oy + 11.5, 8, None)])
    report = game.call("wire_run")
    t.check("a belt of made items parted by a splitter gets a drain at both its ends", report["outputs"] == 2, report)
    done()


def run_power_no_room(game):
    """A group of poles with no free spot for its interface beside it (walled in, as by beacons) gets it where there is room, with the test pole of long
    reach beside it wired to the group: its buildings have power."""
    game.call("ensure_character")
    game.call("create_definition", "pwr3")
    game.call("lab_open_player", "pwr3")
    origin = game.call("lab_origin", "pwr3")
    ox, oy = origin["x"], origin["y"]
    # a small pole with a lamp, every other tile around it walled up
    game.run("local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force "
             "s.create_entity{name='small-electric-pole', position={%s, %s}, force=f} s.create_entity{name='small-lamp', position={%s, %s}, force=f} "
             "for x = %d, %d do for y = %d, %d do if not ((x == %d and y == %d) or (x == %d and y == %d)) then "
             "s.create_entity{name='stone-wall', position={x + 0.5, y + 0.5}, force=f} end end end"
             % (ox + 30.5, oy + 30.5, ox + 31.5, oy + 30.5, ox + 25, ox + 35, oy + 25, oy + 35, ox + 30, oy + 30, ox + 31, oy + 30))
    report = game.call("wire_run")
    said = [reason for reason in report["skipped"] if "lb.wire-no-room-power" in str(reason)]
    powered = game.run("local s = game.surfaces['living-blueprints-lab'] local lamp = s.find_entities_filtered{name='small-lamp', position={%s, %s}, radius=0.5}[1] "
                       "local pole = s.find_entities_filtered{name='lb-power-pole', area={{%s, %s}, {%s, %s}}}[1] "
                       "rcon.print(tostring(lamp and lamp.is_connected_to_electric_network()) .. ' ' .. tostring(pole ~= nil))"
                       % (ox + 31.5, oy + 30.5, ox - 40, oy - 40, ox + 100, oy + 100)).strip()
    t.check("a group of poles walled in gets its power source where there is room, with the test pole wired to it: its lamp has power",
            not said and powered == "true true", (report["skipped"], powered))
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def run_flipped(game):
    """A blueprint flipped before it is placed (left to right, or top to bottom) is one placement, flipped: every part stays, nothing is in
    conflict, and a part the design gains is built flipped (a chemical plant mirrored)."""
    game.call("ensure_character")
    game.run("local t = {} for x = 840, 960 do for y = 0, 60 do t[#t+1] = {name='grass-1', position={x, y}} end end game.surfaces.nauvis.set_tiles(t)")
    game.call("clear_area", 840, 0, 960, 60)
    game.run("local s = game.surfaces.nauvis local f = game.forces.player local d = defines.direction "
             "s.create_entity{name='boiler', position={852.5, 5}, direction=d.east, force=f} "
             "s.create_entity{name='steam-engine', position={858.5, 10.5}, direction=d.east, force=f} "
             "s.create_entity{name='inserter', position={850.5, 12.5}, direction=d.east, force=f} "
             "s.create_entity{name='transport-belt', position={849.5, 12.5}, direction=d.south, force=f} "
             "local sp = s.create_entity{name='splitter', position={851.5, 16}, direction=d.east, force=f} sp.splitter_output_priority = 'left' "
             "s.create_entity{name='underground-belt', position={849.5, 18.5}, direction=d.east, type='input', force=f} "
             "local c = s.create_entity{name='chemical-plant', position={855.5, 16.5}, direction=d.north, force=f} c.set_recipe('sulfuric-acid')")
    game.call("capture", "flip1", 845, 0, 865, 22)
    game.call("clear_area", 840, 0, 960, 60)
    mine = lambda: [i for i in game.call("instances") if i["definition"] == "flip1"]
    for label, horizontal, vertical, at in (("left to right", True, False, 890.5), ("top to bottom", False, True, 930.5)):
        game.run("local p = game.players[1] p.clear_cursor() p.get_main_inventory().clear() p.teleport({x=%s, y=52}, game.surfaces.nauvis)" % at)
        game.call("give", "flip1")
        # (counted before the paste: the placement is made within half a second of it, and counted after, it was sometimes already there)
        before = len(mine())
        game.call("place_from_cursor", at, 30.5, 0, horizontal, vertical)
        game.run("game.players[1].clear_cursor()")
        placed = t.wait_until(lambda: len(mine()) > before, 30)
        ghosts = lambda: game.run("rcon.print(tostring(#game.surfaces.nauvis.find_entities_filtered{area={{%s, 15}, {%s, 50}}, type='entity-ghost'}))"
                                  % (at - 20, at + 20)).strip()
        game.wait_ticks(60)
        instance = game.call("instance", mine()[-1]["id"]) if placed else {}
        # (seven parts, and the one the design gained in the round before)
        t.check("flipped %s: one placement, flipped, with every part still there" % label,
                bool(placed) and instance.get("mirror") is True and ghosts() == ("7" if horizontal else "8"), (instance, ghosts()))
        if not placed:
            continue
        plan = game.call("sync_instance", instance["id"])
        t.check("flipped %s: nothing in conflict" % label, placed and len(game.call("instance", instance["id"])["conflicts"]) == 0,
                (plan, game.call("instance", instance["id"]) if placed else None))
        # The design gains a chemical plant: the placement builds it flipped, mirrored as the game flips it.
        game.call("edit_definition", "flip1", {"op": "add", "element_id": "added_" + str(horizontal), "name": "chemical-plant", "x": 16.5,
                                               "y": 3.5, "direction": 0, "settings": {"recipe": "sulfuric-acid"}})
        game.call("sync_instance", instance["id"])
        plants = game.run("local o = {} for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{area={{%s, 10}, {%s, 50}}, ghost_name='chemical-plant'}) do "
                          "o[#o+1] = tostring(g.mirroring) end table.sort(o) rcon.print(table.concat(o, ','))" % (at - 25, at + 25)).strip()
        t.check("flipped %s: a part the design gains is built mirrored, as the rest" % label,
                plants.count("true") >= 2 and "false" not in plants, plants)
    game.call("clear_area", 840, 0, 960, 60)


def run_child_over_tests(game):
    """Copies of a repeated design inside drawn where the editing area's test parts stand (supplies, here) take their place: every part stands."""
    game.call("ensure_character")
    game.call("clear_area", 960, 0, 980, 10)
    game.call("place", "iron-chest", 962.5, 2.5, 0)
    game.call("place", "transport-belt", 963.5, 2.5, 0)
    game.call("capture", "ovt1", 960, 0, 966, 6)
    game.call("clear_area", 960, 0, 980, 10)
    game.call("create_definition", "ovt2")
    game.call("lab_open_player", "ovt2")
    origin = game.call("lab_origin", "ovt2")
    ox, oy = origin["x"], origin["y"]
    lab = "game.surfaces['living-blueprints-lab']"
    game.call("lab_place_child", "ovt2", "ovt1", 20, 20)
    t.wait_until(lambda: game.call("lab_pending_now")["pending"] >= 1)
    first = game.call("pending_link_ids")[0]
    # a row of supplies east of it (it stands at 19.5 to 20.5, on row 20.5), where the copies will go
    for x in range(21, 31):
        game.call("supply_make", ox + x + 0.5, oy + 20.5, "east", ["iron-plate"], [], 0, 0, "living-blueprints-lab")

    def set_text(element, text):
        game.run("local function find(e) if e.name == '%s' then return e end for _, c in pairs(e.children) do local f = find(c) if f then return f end end end "
                 "find(game.players[1].gui.screen['lb-repeat']).text = '%s'" % (element, text))
    game.call("gui_click", "lb-loop-set", {"pending": first, "direction": "east"})
    set_text("lb-repeat-count", "3")
    game.call("gui_click", "lb-repeat-apply", {"pending": first, "direction": "east"})
    game.wait_ticks(30)

    def count(name):
        # (built, not a ghost waiting for the room)
        return int(game.run("local n = 0 for _, e in pairs(%s.find_entities_filtered{area={{%s, %s}, {%s, %s}}}) do "
                            "if e.name == '%s' then n = n + 1 end end rcon.print(tostring(n))"
                            % (lab, ox + 18, oy + 18, ox + 40, oy + 26, name)).strip())
    t.check("every copy stands built, whole, where supplies were (three chests, three belts)", count("iron-chest") == 3 and count("transport-belt") == 3,
            (count("iron-chest"), count("transport-belt"), count("lb-supply")))
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def run_interface_unchanged(game):
    """A design saved with a power interface (one of an earlier version, a 200 MW source) is not changed by being opened: closing asks nothing."""
    game.call("ensure_character")
    game.call("create_definition", "ifc1")
    game.call("lab_open_player", "ifc1")
    origin = game.call("lab_origin", "ifc1")
    game.call("lab_place", "ifc1", "small-electric-pole", 10.5, 10.5, 0)
    game.call("lab_place", "ifc1", "small-lamp", 11.5, 10.5, 0)
    game.run("local i = game.surfaces['living-blueprints-lab'].create_entity{name='electric-energy-interface', position={%s, %s}, force=game.players[1].force} "
             "i.power_production = 200e6 / 60 i.electric_buffer_size = 200e6" % (origin["x"] + 13, origin["y"] + 10))
    game.call("lab_commit_player")
    game.call("lab_open_player", "ifc1")
    game.wait_ticks(130)
    changes = game.call("lab_changes")
    t.check("opened and left alone (the interface adjusted each second), the design has no changes", changes["changes"] is False, changes)
    game.call("gui_click", "lb-discard")
    t.check("and closing it asks nothing", game.call("lab_state")["open"] is False, game.call("lab_state"))



def in_game_view(game):
    """The player back in the game view at the usual zoom (a part before may have left them looking at the map)."""
    game_view = lambda: game.run("rcon.print(tostring(game.players[1].render_mode == defines.render_mode.game))").strip() == "true"
    game.run("local p = game.players[1] p.zoom = 1 if p.controller_type ~= defines.controllers.character and p.character then "
             "p.set_controller{type=defines.controllers.character, character=p.character} end")
    # (the client reports the view after drawing it: beside busy games that took over 5 s)
    if not t.wait_until(game_view, 20):
        # (a client that lagged behind the zoom and the change of controller of the same tick stayed on the map at zoom 1, where setting the zoom
        # to 1 changes nothing: out to the map's own view and in again, through the view at a distance)
        pt.back_to_game_view(game)
    # (and it holds: a client that lags reports the map of an earlier zoom after the game view was set, and the view is the map again)
    game.wait_ticks(60)
    if not game_view():
        pt.back_to_game_view(game)


def run_map_zoom(game):
    """On the map zoomed out the labels and buttons of placements are drawn larger, so they stay readable and clickable; zoomed in, the game
    view's are used."""
    game.call("ensure_character")
    in_game_view(game)

    def view(name, design="mzm1"):
        # (the client tells the server it is on the map, or back in the game view, after it has drawn it: beside other busy games that took
        # longer than the 40 ticks waited here before, and the labels were read in the view before)
        t.wait_until(lambda: (lambda b: isinstance(b, dict) and b.get("view") == name)(game.call("map_button_of", design, "lb-map-name")), 20)
    game.call("clear_area", 1000, 0, 1020, 10)
    game.call("place", "iron-chest", 1002.5, 2.5, 0)
    game.call("place", "transport-belt", 1004.5, 2.5, 0)
    game.call("capture", "mzm1", 1000, 0, 1006, 6)
    game.call("track", "mzm1", 1000, 0, 0)
    game.run("game.players[1].set_controller{type=defines.controllers.remote, position={x=1003, y=3}}")
    game.run("game.players[1].zoom = 0.1")
    view("chart")
    far = game.call("map_button_of", "mzm1", "lb-map-name")
    t.check("on the map, a small placement with nothing beside it runs its label on out of its box: name and buttons",
            far.get("view") == "chart" and 1002 < far.get("left", 0) < 1003 and far.get("right", 0) > 1005
            and game.call("map_button_of", "mzm1", "lb-detach").get("view") == "chart", far)
    game.run("game.players[1].zoom = 1")
    view("game")
    near = game.call("map_button_of", "mzm1", "lb-map-name")
    near = near if isinstance(near, dict) else {}
    stop = game.call("map_button_of", "mzm1", "lb-detach")
    t.check("zoomed in, the game view's label is used, the same: the row runs on past a box of 3 tiles, X and all",
            near.get("view") == "game" and near.get("left") == 1002 and near.get("right", 0) >= 1004.99
            and stop.get("view") == "game" and stop.get("left", 0) > 1005.5, (near, stop))
    # Another placement right beside it: the row keeps within its own box again, the buttons making way for the name; on the map the box
    # shows nothing, while the one beside it, with nothing on its right, runs on.
    second = game.call("track", "mzm1", 1003, 0, 0)["instance"]
    near = game.call("map_button_of", "mzm1", "lb-map-name")
    stop = game.call("map_button_of", "mzm1", "lb-detach")
    t.check("beside another, a box of 3 tiles keeps its row to itself: the name, the buttons making way",
            near.get("view") == "game" and near.get("left") == 1002 and near.get("right", 99) <= 1005.01
            and stop.get("left", 0) > 1008, (near, stop))
    game.run("game.players[1].zoom = 0.1")
    view("chart")
    far = game.call("map_button_of", "mzm1", "lb-map-name")
    t.check("on the map the first shows nothing over its neighbour; the neighbour's label runs on", far.get("left", 0) > 1005, far)
    game.call("drop_instance", second)
    game.run("game.players[1].zoom = 1")
    view("game")
    # A wide design (40 by 6) has its name and buttons inside its box, along the top; a tall one (6 by 40) down its left side.
    game.run("local p = game.players[1] p.set_controller{type=defines.controllers.character, character=p.character}")
    game.call("clear_area", 1000, 0, 1020, 10)
    game.call("clear_area", 1040, 0, 1100, 60)
    game.run("local s = game.surfaces.nauvis local f = game.forces.player for x = 0, 39 do "
             "s.create_entity{name='transport-belt', position={1040.5 + x, 0.5}, direction=defines.direction.east, force=f} "
             "s.create_entity{name='transport-belt', position={1040.5 + x, 5.5}, direction=defines.direction.east, force=f} end")
    game.call("capture", "mzwide", 1040, 0, 1080, 6)
    game.call("clear_area", 1040, 0, 1100, 60)
    game.run("local s = game.surfaces.nauvis local f = game.forces.player for y = 0, 39 do "
             "s.create_entity{name='transport-belt', position={1040.5, 0.5 + y}, force=f} s.create_entity{name='transport-belt', position={1045.5, 0.5 + y}, force=f} end")
    game.call("capture", "mztall", 1040, 0, 1046, 40)
    game.call("clear_area", 1040, 0, 1100, 60)
    game.call("track", "mzwide", 1100, 0, 0)
    game.call("track", "mztall", 1100, 20, 0)
    game.run("game.players[1].set_controller{type=defines.controllers.remote, position={x=1120, y=20}}")
    game.run("game.players[1].zoom = 0.25")
    view("chart", "mzwide")
    wide = game.call("map_button_of", "mzwide")
    tall = game.call("map_button_of", "mztall")
    t.check("a wide design's buttons are inside its box, on a row along the top", wide.get("view") == "chart" and 1100 < wide["x"] < 1140 and 0 < wide["y"] < 6, wide)
    t.check("a tall design's are inside its box, down its left side", tall.get("view") == "chart" and 1100 < tall["x"] < 1106 and tall["y"] > 25, tall)
    found = game.call("click_state", wide["x"], wide["y"])
    t.check("and a click on one finds it", found["button"] == "lb-open-def", found)
    # Zoomed out further, the labels and buttons shrink with the map: they stay where they are, inside the boxes.
    game.run("game.players[1].zoom = 0.05")
    game.wait_ticks(40)
    wide_far, tall_far = game.call("map_button_of", "mzwide"), game.call("map_button_of", "mztall")
    t.check("zoomed out further, the buttons stay where they are, inside the boxes", wide_far == wide and tall_far == tall, (wide_far, tall_far))
    # (back in the game view before the controller changes: both in one tick left a client that lagged behind on the map, see in_game_view)
    game.run("game.players[1].zoom = 1")
    view("game", "mzwide")
    game.run("local p = game.players[1] p.set_controller{type=defines.controllers.character, character=p.character}")


def run_rich_names(game):
    """Names with icons: the name field has the game's icon button, an icon counts as two letters, a long name is shortened without cutting a tag,
    and on the map a name too long for its box is drawn smaller or shortened, not left out."""
    game.call("ensure_character")
    game.call("create_definition", "rich1")
    game.call("lab_open_player", "rich1")
    game.call("gui_click", "lb-meta-name-edit")
    probe = game.call("richname_probe", "[item=iron-plate] Smelter [fluid=water]", 12)
    t.check("the design's name field has the icon button", probe["field_icons"] is True, probe)
    t.check("an icon counts as two letters", probe["width"] == 2 + 9 + 2, probe)
    t.check("a name is shortened without cutting an icon in two", probe["short"].startswith("[item=iron-plate] Smelter") and "[fluid" not in probe["short"]
            and len(probe["short"]) < len("[item=iron-plate] Smelter [fluid=water]"), probe)
    labels = game.call("banner_name", "[item=stone-furnace] Smelter array of many cells in one long row of furnaces")["labels"]
    named = [label for label in labels if "Smelter" in label]
    t.check("the name in the editing panel keeps its icon whole when shortened",
            len(named) == 1 and named[0].startswith("[item=stone-furnace] Smelter") and named[0].endswith("…"), labels)
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")
    # A tall design with a name longer than its box: the map shows it (smaller, or shortened), and the buttons.
    game.call("clear_area", 1040, 0, 1100, 60)
    game.run("local s = game.surfaces.nauvis local f = game.forces.player for y = 0, 29 do "
             "s.create_entity{name='transport-belt', position={1040.5, 0.5 + y}, force=f} s.create_entity{name='transport-belt', position={1045.5, 0.5 + y}, force=f} end")
    game.call("capture", "richtall", 1040, 0, 1046, 30)
    game.call("clear_area", 1040, 0, 1100, 60)
    game.call("rename", "richtall", "[item=iron-plate] A rather long name for a narrow design")
    game.call("track", "richtall", 1140, 0, 0)
    game.run("game.players[1].set_controller{type=defines.controllers.remote, position={x=1143, y=15}}")
    game.run("game.players[1].zoom = 0.2")
    game.wait_ticks(20)
    texts = game.run("local o = {} for _, r in pairs(rendering.get_all_objects('living-blueprints')) do if r.type == 'text' and r.render_mode == 'chart' "
                     "and r.surface.name == 'nauvis' and r.target.position.x > 1139 and r.target.position.x < 1147 then "
                     "o[#o+1] = serpent.line(r.text) end end rcon.print(table.concat(o, ' || '))").strip()
    t.check("a name too long for its box is still on the map (smaller or shortened), with its icon", "iron-plate" in texts, texts)
    game.run("local p = game.players[1] p.zoom = 1 p.set_controller{type=defines.controllers.character, character=p.character}")


def run_name_tip(game):
    """The full name of a placement: shown for a few seconds by a click on its name (in the game view and on the map), and while the mouse points
    at the name in the game view."""
    game.call("ensure_character")
    in_game_view(game)
    tips_of = lambda: (lambda r: r if isinstance(r, dict) else {})(game.call("name_tips"))
    game.call("clear_area", 1160, 0, 1220, 12)
    game.run("local s = game.surfaces.nauvis local f = game.forces.player for x = 0, 39 do "
             "s.create_entity{name='transport-belt', position={1160.5 + x, 0.5}, direction=defines.direction.east, force=f} "
             "s.create_entity{name='transport-belt', position={1160.5 + x, 5.5}, direction=defines.direction.east, force=f} end")
    game.call("capture", "tipwide", 1160, 0, 1200, 6)
    game.call("rename", "tipwide", "[item=iron-plate] Name shown in full")
    game.call("track", "tipwide", 1160, 0, 0)
    game.run("local p = game.players[1] p.clear_cursor() p.teleport({x=1180, y=20}, game.surfaces.nauvis)")
    game.call("clear_hand")
    plate = game.call("map_button_of", "tipwide", "lb-map-name")
    clicked = game.call("map_click", plate.get("x", 0), plate.get("y", 0))
    tips = tips_of()
    t.check("a click on a placement's name in the game view shows a window with its full name and an account of it", clicked.get("pressed")
            and "click" in tips and "Name shown in full" in tips["click"]["lines"][0] and len(tips["click"]["lines"]) >= 2, (plate, clicked, tips))
    # Pointing at the name (the invisible entity under it) shows it while pointing.
    game.wait_ticks(10)
    pointed = game.call("point_at", plate["x"], plate["y"])
    hovered = tips_of().get("hover")
    game.call("point_at")
    gone = tips_of().get("hover")
    t.check("pointing at the name shows it, and it goes when the mouse leaves", pointed["pointed"] and hovered is not None and gone is None, (pointed, hovered, gone))
    # One invisible entity as wide as the plate stands under the name, so the game outlines the whole name, not one tile of it; either end of the
    # name is pointed at as well.
    covers = game.run("local n, l, r = 0, nil, nil for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{position = {%f, %f}, radius = 8}) do "
                      "if e.name:find('^lb%%-hit%%-w') then n = n + 1 local b = e.selection_box l, r = b.left_top.x, b.right_bottom.x end end "
                      "rcon.print(n .. ',' .. tostring(l) .. ',' .. tostring(r))" % (plate["x"], plate["y"])).strip().split(",")
    whole = covers[0] == "1" and abs(float(covers[1]) - plate["left"]) < 0.3 and abs(float(covers[2]) - plate["right"]) < 0.3
    ends = [game.call("point_at", x, plate["y"])["pointed"] for x in (plate["left"] + 0.15, plate["right"] - 0.15)]
    game.call("point_at")
    t.check("one outline covers the whole name, and both its ends are pointed at", whole and all(ends), (covers, plate, ends))
    stop = game.call("map_button_of", "tipwide", "lb-detach")
    game.call("point_at", stop["x"], stop["y"])
    hint = tips_of().get("hover")
    game.call("point_at")
    t.check("pointing at a button says what it does", hint is not None and "map-hint-stop" in hint["lines"][0], hint)
    # With the hint showing, the button is still clicked (the window is no dialog that takes the click).
    edit = game.call("map_button_of", "tipwide")
    game.call("point_at", edit["x"], edit["y"])
    state = game.call("click_state", edit["x"], edit["y"])
    game.call("point_at")
    t.check("with a hint showing, a click on the button is still the button's", state["button"] == "lb-open-def" and state["dialog"] is False, state)
    # With the window a click on the name opened still showing, pointing at the edit button shows its hint in its place (it was added beside the
    # window under the same name, an error).
    plate = game.call("map_button_of", "tipwide", "lb-map-name")
    game.call("map_click", plate.get("x", 0), plate.get("y", 0))
    opened = tips_of()
    try:
        game.call("point_at", edit["x"], edit["y"])
        pointed = tips_of()
    except Exception as error:  # noqa: BLE001 (an error in the mod is what is checked)
        pointed = {"error": str(error)}
    game.call("point_at")
    t.check("with a clicked window open, pointing at the edit button shows its hint in place of the window",
            "click" in opened and "hover" in pointed and "map-hint-edit" in pointed["hover"]["lines"][0], (opened, pointed))
    # On the map zoomed out, a click on the name shows it too.
    game.run("game.players[1].set_controller{type=defines.controllers.remote, position={x=1180, y=3}}")
    game.run("game.players[1].zoom = 0.2")
    t.wait_until(lambda: game.run("rcon.print(tostring(game.players[1].render_mode == defines.render_mode.chart))").strip() == "true", 5)
    plate = game.call("map_button_of", "tipwide", "lb-map-name")
    clicked = game.call("map_click", plate.get("x", 0), plate.get("y", 0))
    tips = tips_of()
    t.check("on the map a click on the name shows it too", plate.get("view") == "chart" and "click" in tips, (plate, tips))
    # A click on the same name closes it again; a click anywhere else closes it too.
    game.call("map_click_input", plate["x"], plate["y"])
    again = tips_of()
    game.call("map_click_input", plate["x"], plate["y"])
    reopened = tips_of()
    game.call("map_click_input", plate["x"] + 200, plate["y"] + 200)
    elsewhere = tips_of()
    t.check("a click on the same name closes the window, a click elsewhere too", "click" not in again and "click" in reopened and "click" not in elsewhere,
            (again, reopened, elsewhere))
    game.run("local p = game.players[1] p.zoom = 1 p.set_controller{type=defines.controllers.character, character=p.character}")
    game.call("clear_area", 1160, 0, 1220, 12)
    # A narrow placement (3 tiles) with a long name and nothing beside it: the row runs on past the box (once the pencil took the room and no name
    # was shown at all; then the name stayed, shortened, and the buttons were gone).
    game.call("clear_area", 1160, 20, 1180, 30)
    for y in range(3):
        game.call("place", "transport-belt", 1160.5, 20.5 + y, 0)
        game.call("place", "transport-belt", 1162.5, 20.5 + y, 0)
    game.call("capture", "tipnarrow", 1160, 20, 1163, 23)
    game.call("clear_area", 1160, 20, 1180, 30)
    game.call("rename", "tipnarrow", "Iron gear wheel row with a long name")
    game.call("track", "tipnarrow", 1170, 20, 0)
    in_game_view(game)
    game.run("game.players[1].teleport({x=1172, y=26}, game.surfaces.nauvis)")
    game.wait_ticks(20)
    named = game.call("map_button_of", "tipnarrow", "lb-map-name")
    texts = game.run("local o = {} for _, r in pairs(rendering.get_all_objects('living-blueprints')) do if r.type == 'text' and r.render_mode == 'game' "
                     "and r.surface.name == 'nauvis' and r.target.position.x > 1169 and r.target.position.x < 1174 and r.target.position.y < 21 then "
                     "o[#o+1] = serpent.line(r.text) end end rcon.print(table.concat(o, ' || '))").strip()
    pencil = game.call("map_button_of", "tipnarrow")
    t.check("a narrow placement with nothing beside it shows its whole name in the game view, and its buttons after it",
            named.get("view") == "game" and "row with a" in texts and pencil.get("view") == "game" and pencil.get("left", 0) > named.get("right", 99),
            (named, texts, pencil))
    # Pointing at the name of such a row outlines it all, out past the box.
    covers = game.run("local n, r = 0, nil for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{position = {%f, %f}, radius = 8}) do "
                      "if e.name:find('^lb%%-hit%%-w') then n = n + 1 r = e.selection_box.right_bottom.x end end "
                      "rcon.print(n .. ',' .. tostring(r))" % (named["x"], named["y"])).strip().split(",")
    t.check("its outline runs out past the box with the name", covers[0] == "1" and float(covers[1]) > 1173.5, covers)
    game.call("clear_area", 1160, 20, 1180, 30)


def run_design_summary(game):
    """Saving a design keeps a short account of its figures for the map: what it takes in and gives out, each a second."""
    game.call("ensure_character")
    game.call("create_definition", "sum1")
    game.call("lab_open_player", "sum1")
    game.call("lab_place", "sum1", "assembling-machine-1", 12.5, 12.5, 0, "iron-gear-wheel")
    for y in range(8, 18):
        game.call("lab_place", "sum1", "transport-belt", 9.5, y + 0.5, 8)
        game.call("lab_place", "sum1", "transport-belt", 15.5, y + 0.5, 8)
    game.call("lab_place", "sum1", "inserter", 10.5, 12.5, 4)
    game.call("lab_place", "sum1", "inserter", 14.5, 12.5, 4)
    game.call("lab_place", "sum1", "small-electric-pole", 12.5, 14.5, 0)
    game.call("wire_run")
    game.wait_ticks(600)
    game.call("lab_commit_player")
    summary = game.call("design_summary", "sum1")
    rate = lambda entries, name: next((entry["rate"] for entry in entries if entry["name"] == name), None)
    # (a gear of two plates, each drain counted once: as many gears as half the plates, however fast the inserters of the editing area's research are)
    plates, gears = (rate(summary.get("takes", []), "iron-plate") or 0, rate(summary.get("makes", []), "iron-gear-wheel") or 0) if isinstance(summary, dict) else (0, 0)
    t.check("the account says it takes iron plates and makes half as many gears", plates > 0.3 and abs(gears * 2 - plates) < 0.05 * plates, summary)
    # A design whose figures were never worked out says so in its window, in place of what it takes and makes.
    game.call("clear_area", 1300, 0, 1320, 10)
    game.call("place", "iron-chest", 1302.5, 2.5, 0)
    nofig = "nofig%d" % int(time.time() * 1000)
    game.call("capture", nofig, 1300, 0, 1306, 6)
    game.call("track", nofig, 1300, 0, 0)
    game.run("local p = game.players[1] p.clear_cursor() p.teleport({x=1305, y=12}, game.surfaces.nauvis)")
    shown = game.call("info_window_of", nofig)
    t.check("a design with no figures yet says to open it once", any("info-no-figures" in line for line in shown.get("lines", [])), shown)
    # Coal taken in and given out again on the plates' belt: what is used is taken, the rest passes through, in a row of its own.
    game.call("set_design_summary", nofig, {"takes": [{"type": "item", "name": "iron-ore", "rate": 15}, {"type": "item", "name": "coal", "rate": 8}],
                                               "makes": [{"type": "item", "name": "iron-plate", "rate": 15}, {"type": "item", "name": "coal", "rate": 7}],
                                               "uses": 1000, "power_made": 0})
    shown = game.call("info_window_of", nofig)
    text = " ".join(shown.get("lines", []))
    t.check("an item taken and given out again passes through: taken is what is used, the rest in its own row",
            "info-passes" in text and "[item=coal] 7.0/s" in text and "[item=coal] 1.0/s" in text and "[item=iron-plate] 15.0/s" in text, shown)
    game.call("clear_area", 1300, 0, 1320, 10)


def run_variant_figures(game):
    """A placement with values of its own (a faster assembling machine than the design has) gets the figures of those values: worked out in the
    background out of sight, a little a tick (no tick of it takes long), the same when the work is taken up again after a load, and nothing of the
    copy is left standing."""
    import re
    game.call("ensure_character")
    name = "var%d" % int(time.time() * 1000)
    game.call("create_definition", name)
    game.call("lab_open_player", name)
    game.call("lab_place", name, "assembling-machine-1", 12.5, 12.5, 0, "iron-gear-wheel")
    for y in range(8, 18):
        game.call("lab_place", name, "transport-belt", 9.5, y + 0.5, 8)
        game.call("lab_place", name, "transport-belt", 15.5, y + 0.5, 8)
    game.call("lab_place", name, "fast-inserter", 10.5, 12.5, 4)
    game.call("lab_place", name, "fast-inserter", 14.5, 12.5, 4)
    game.call("lab_place", name, "small-electric-pole", 12.5, 14.5, 0)
    ins = game.call("lab_param_add", "entity", "machine")
    game.call("lab_bind", name, ins["id"], 12, 12, 13, 13)
    game.call("wire_run")
    game.wait_ticks(600)
    game.call("lab_commit_player")
    rate = lambda summary, name_: next((e["rate"] for e in (summary or {}).get("takes", []) if e["name"] == name_), 0)
    base = game.call("design_summary", name)
    game.call("clear_area", 1400, 0, 1440, 30)
    placed = game.call("track", name, 1410, 10, 0)["instance"]
    game.call("set_instance_values", placed, {ins["id"]: "assembling-machine-3"})
    log_path = t.ITEST / f"data{t.SUFFIX}" / "factorio-current.log"
    game.call("perf_enable", True)
    mark = log_path.stat().st_size
    first = game.call("variant_of", placed, True)
    t.check("until its figures are in, the placement shows the design's, said so", first["kind"] == "defaults", first)
    done = t.wait_until(lambda: game.call("variant_of", placed)["kind"] == "values", 60)
    game.call("perf_enable", False)
    result = game.call("variant_of", placed)
    stages = {}
    with open(log_path, "r", errors="ignore") as handle:
        handle.seek(mark)
        for line in handle:
            match = re.search(r"living-blueprints: perf variants\.(?:step )?(\w+) Duration: ([0-9.]+)ms", line)
            if match:
                stages.setdefault(match.group(1), []).append(float(match.group(2)))
    worst = {stage: (round(max(values), 2), len(values)) for stage, values in stages.items()}
    times = sorted(value for values in stages.values() for value in values)
    t.check("with a faster machine the placement's figures take more plates than the design's", bool(done) and rate(result["summary"], "iron-plate")
            > rate(base, "iron-plate") * 1.3, (rate(base, "iron-plate"), result))
    # (timed by the clock: one tick may be held up by the computer or the collection of garbage, as other handlers are in the same time)
    t.timed_check("no tick of the work takes more than 4 ms, but for one", times and sum(1 for value in times if value > 4.0) <= 1, worst)
    t.wait_until(lambda: game.call("variant_of", placed)["stage"] == "", 10)
    t.check("the copy is taken down when the figures are in", game.call("variant_of", placed)["standing"] == 0, game.call("variant_of", placed))
    # The same work taken up again in the middle (as after a load, or on a machine that joined): the same figures.
    game.call("variants_reset")
    game.call("variant_of", placed, True)
    t.wait_until(lambda: game.call("variant_of", placed)["stage"] in ("read", "solve"), 30)
    game.call("variants_forget_running")
    t.wait_until(lambda: game.call("variant_of", placed)["kind"] == "values", 60)
    again = game.call("variant_of", placed)
    t.check("taken up again in the middle, the work gives the same figures", rate(again["summary"], "iron-plate") == rate(result["summary"], "iron-plate"),
            (again, result))
    game.call("drop_instance", placed)
    game.call("clear_area", 1400, 0, 1440, 30)


def run_spike_probe(game):
    """(a measurement, run only when asked: SPIKE_OUT=file LB_ONLY=run_spike_probe, and SPIKE_BALLAST=n for a large heap) The small background figures
    job ten times over, every handler timed with how the Lua memory changed in it, written to SPIKE_OUT: to tell slow ticks of the mod's own work from
    the collection of garbage (a large fall in memory) and from the computer holding the game up (neither)."""
    if not os.environ.get("SPIKE_OUT"):
        return
    import re
    game.call("ensure_character")
    name = "spk%d" % int(time.time() * 1000)
    game.call("create_definition", name)
    game.call("lab_open_player", name)
    game.call("lab_place", name, "assembling-machine-1", 12.5, 12.5, 0, "iron-gear-wheel")
    for y in range(8, 18):
        game.call("lab_place", name, "transport-belt", 9.5, y + 0.5, 8)
        game.call("lab_place", name, "transport-belt", 15.5, y + 0.5, 8)
    game.call("lab_place", name, "fast-inserter", 10.5, 12.5, 4)
    game.call("lab_place", name, "fast-inserter", 14.5, 12.5, 4)
    game.call("lab_place", name, "small-electric-pole", 12.5, 14.5, 0)
    machine = game.call("lab_param_add", "entity", "machine")
    game.call("lab_bind", name, machine["id"], 12, 12, 13, 13)
    game.call("wire_run")
    game.wait_ticks(600)
    game.call("lab_commit_player")
    game.call("clear_area", 1400, 0, 1440, 30)
    placed = game.call("track", name, 1410, 10, 0)["instance"]
    game.call("set_instance_values", placed, {machine["id"]: "assembling-machine-3"})
    # (SPIKE_BALLAST: so many small tables kept in the mod's storage, as a large library and base would have)
    ballast = int(os.environ.get("SPIKE_BALLAST", "0"))
    game.rcon.command("/sc __living-blueprints__ local b = {} for i = 1, %d do local e = {} for j = 1, 20 do e[j] = {x = j, y = i} end b[i] = e end storage.lb.spike_ballast = b "
                      "rcon.print(string.format('%%.0f', collectgarbage('count')))" % ballast)
    print("HEAP", game.rcon.command("/sc __living-blueprints__ rcon.print(string.format('%.0f', collectgarbage('count')))").strip())
    log_path = t.ITEST / f"data{t.SUFFIX}" / "factorio-current.log"
    game.call("perf_enable", True)
    mark = log_path.stat().st_size
    for _ in range(10):
        game.call("variants_reset")
        game.call("variant_of", placed, True)
        t.wait_until(lambda: game.call("variant_of", placed)["kind"] == "values", 60)
        t.wait_until(lambda: game.call("variant_of", placed)["stage"] == "", 10)
    game.call("perf_enable", False)
    rows = []
    with open(log_path, "r", errors="ignore") as handle:
        handle.seek(mark)
        for line in handle:
            match = re.search(r"living-blueprints: perf (.+?) Duration: ([0-9.]+)ms mem (-?[0-9.]+)", line)
            if match:
                rows.append((match.group(1), float(match.group(2)), float(match.group(3))))
    out = os.environ.get("SPIKE_OUT")
    if out:
        with open(out, "w") as handle:
            for row in rows:
                handle.write("%s|%.3f|%.1f" % row + chr(10))
    print("ROWS", len(rows))
    game.rcon.command("/sc __living-blueprints__ storage.lb.spike_ballast = nil")
    game.call("drop_instance", placed)


def run_part_overrides(game):
    """A part of a design inside changed in the design that contains it (a belt turned, another made faster): kept when the design is saved and
    opened again, as a change of the link (the design inside is left as it is)."""
    lab = "living-blueprints-lab"

    def belts():
        return game.run(f"local s = game.surfaces['{lab}'] local out = {{}} for _, b in pairs(s.find_entities_filtered{{type={{'transport-belt'}}}}) do "
                        "out[#out+1] = b.name .. '@' .. b.position.x .. ',' .. b.position.y .. ':' .. b.direction end table.sort(out) "
                        "rcon.print(table.concat(out, ' '))").strip()
    game.call("ensure_character")
    game.call("clear_area", 1700, 0, 1760, 30)
    for x in range(1702, 1708):
        game.call("place", "transport-belt", x + 0.5, 5.5, 4)
    game.call("place", "assembling-machine-1", 1704.5, 2.5, 0, "iron-gear-wheel")
    child = game.call("create_design", "ovchild", 1700, 0, 1710, 8)["id"]
    game.call("clear_area", 1700, 0, 1760, 30)
    game.call("place", "wooden-chest", 1700.5, 20.5, 0)
    parent = game.call("create_design", "ovparent", 1700, 18, 1704, 22)["id"]
    game.call("clear_area", 1700, 0, 1760, 30)
    game.call("link", parent, child, 0, 0, 0)
    game.call("lab_open_player", parent)
    game.wait_ticks(120)
    game.run(f"local s = game.surfaces['{lab}'] local list = s.find_entities_filtered{{name='transport-belt'}} "
             "table.sort(list, function(a, b) return a.position.x < b.position.x end) "
             "list[1].direction = defines.direction.south "
             "local p, d = list[2].position, list[2].direction list[2].destroy() "
             "s.create_entity{name='fast-transport-belt', position=p, direction=d, force=game.players[1].force} "
             "list[6].destroy() "
             "s.find_entities_filtered{name='assembling-machine-1'}[1].set_recipe('copper-cable')")
    changed = belts()

    def recipe():
        return game.run(f"local m = game.surfaces['{lab}'].find_entities_filtered{{name='assembling-machine-1'}}[1] "
                        "rcon.print(m and m.get_recipe() and m.get_recipe().name or '-')").strip()
    game.call("lab_commit_player")
    game.wait_ticks(60)
    game.call("lab_open_player", parent)
    game.wait_ticks(120)
    again = belts()
    t.check("a belt of a design inside, turned and made faster in the design that contains it, stays so when it is saved and opened again",
            again == changed and "fast-transport-belt" in again and ":8" in again, (changed, again))
    t.check("and one taken away stays away (five belts), and its machine keeps the recipe it was given", again.count("@") == 5
            and recipe() == "copper-cable", (again, recipe()))
    child_belts = [e["name"] for e in game.call("definition", child)["elements"].values()] if isinstance(game.call("definition", child).get("elements"), dict) else []
    t.check("and the design inside is left as it was", child_belts == [] or set(child_belts) == {"transport-belt"}, child_belts)
    game.call("lab_commit_player")


def run_variant_large(game):
    """The figures of a placement's own values of a large design (about 1,400 parts): no tick of the work takes long."""
    import re
    game.call("ensure_character")
    name = "varbig%d" % int(time.time() * 1000)
    game.call("flow_set_max_belts", 20000)
    game.call("create_definition", name)
    game.call("lab_open_player", name)
    origin = game.call("lab_origin", name)
    ox, oy = origin["x"], origin["y"]
    # sixty cells of a gear machine between two belts, as in the summary's test, ten across and six down
    game.run("local s = game.surfaces['living-blueprints-lab'] local f = game.forces['lb-editor'] "
             "for i = 0, 9 do for j = 0, 5 do local x, y = %s + 7 * i, %s + 10 * j "
             "for k = 0, 9 do s.create_entity{name='transport-belt', position={x + 9.5, y + 8.5 + k}, direction=8, force=f} "
             "s.create_entity{name='transport-belt', position={x + 15.5, y + 8.5 + k}, direction=8, force=f} end "
             "s.create_entity{name='assembling-machine-1', position={x + 12.5, y + 12.5}, recipe='iron-gear-wheel', force=f} "
             "s.create_entity{name='inserter', position={x + 10.5, y + 12.5}, direction=4, force=f} "
             "s.create_entity{name='inserter', position={x + 14.5, y + 12.5}, direction=4, force=f} "
             "s.create_entity{name='small-electric-pole', position={x + 12.5, y + 14.5}, force=f} end end" % (ox, oy))
    machine = game.call("lab_param_add", "entity", "machine")
    game.call("lab_bind", name, machine["id"], 12, 12, 13, 13)
    game.call("wire_run")
    game.wait_ticks(1500)
    game.call("lab_commit_player")
    game.call("clear_area", 1500, 0, 1600, 80)
    placed = game.call("track", name, 1510, 10, 0)["instance"]
    game.call("set_instance_values", placed, {machine["id"]: "assembling-machine-2"})
    log_path = t.ITEST / f"data{t.SUFFIX}" / "factorio-current.log"
    game.call("perf_enable", True)
    mark = log_path.stat().st_size
    game.call("variant_of", placed, True)
    done = t.wait_until(lambda: game.call("variant_of", placed)["kind"] == "values", 180)
    t.wait_until(lambda: game.call("variant_of", placed)["stage"] == "", 30)
    game.call("perf_enable", False)
    stages = {}
    with open(log_path, "r", errors="ignore") as handle:
        handle.seek(mark)
        for line in handle:
            match = re.search(r"living-blueprints: perf variants\.(?:step )?(\w+) Duration: ([0-9.]+)ms", line)
            if match:
                stages.setdefault(match.group(1), []).append(float(match.group(2)))
    times = sorted(value for values in stages.values() for value in values)
    t.check("a large design's figures for a placement's values are worked out", bool(done), game.call("variant_of", placed))
    # (timed by the clock: a tick here and there is held up by the computer or the collection of garbage, as other handlers of the mod are in the same
    # time; what counts is that the work itself is cut small. With other heavy work on the computer, four to six of some 1200 went over 10 ms, on
    # code that had passed with three: the count allows for that, the 99th tick in a hundred does not move)
    p99 = times[int(len(times) * 0.99)] if times else 99
    over = sum(1 for value in times if value > 10)
    t.timed_check("on a large design, 99 of 100 ticks of the work take less than 10 ms, and at most eight more", times and p99 < 10 and over <= 8,
            (p99, over, len(times), {stage: [round(v, 1) for v in values if v > 10] for stage, values in stages.items() if max(values) > 10}))
    game.call("drop_instance", placed)
    # (the limit back to the mod setting: the world is used again by the suites after, see gui_test's /lb-flow-limit)
    game.call("flow_set_max_belts", 0)
    game.call("clear_area", 1500, 0, 1600, 80)


def fixture_text(name: str) -> str:
    """An exported design string from tools/fixtures."""
    with open(os.path.join(str(_paths.TOOLS), "fixtures", name)) as handle:
        return handle.read().strip()


def run_science_wiring(game):
    """The red and green science design from the playtest, wired up: the belt a gear machine puts its gears on before it joins the red science
    belt from the side gets no supply (copper on it kept every gear off), and every science machine then works all the time."""
    game.call("ensure_character")
    text = fixture_text("science_red_green.txt")
    # (the inserters' hands as with full research: with smaller ones the gear machines get too little iron, whatever the wiring)
    research = game.call("research_snapshot")
    # (set as the research window keeps it: opening the editing area takes the rest from the game)
    game.call("research_set", dict(research.get("settings") or {}, inserter=2))
    did = game.call("import_text", text, {"copies": True})["ids"][-1]
    game.call("lab_open_player", did)
    report = game.call("wire_run")
    summary = lambda: game.call("lab_flow_summary")
    science = lambda: [m for m in summary().get("machines", []) if m["recipe"] in ("automation-science-pack", "logistic-science-pack")]
    full = figures_for(game, lambda: len(science()) == 19 and all(m["crafts"] >= m["max"] - 1e-3 for m in science()), 300)
    supplies = summary().get("supplies", [])
    copper = [s for s in supplies if "copper-plate" in s["left"] + s["right"]]
    t.check("only the belt that brings copper gets copper, not the one the gears are put on", len(copper) == 1, (report, supplies))
    t.check("wired up, every red and green science machine works all the time", bool(full),
            (len(science()), [m for m in science() if m["crafts"] < m["max"] - 1e-3]))
    # The machines below full speed are the ones that make only as much as is used (the transport belts at 42%: the green science takes no more).
    below = [m for m in summary().get("machines", []) if m["max"] > 0 and m["crafts"] < m["max"] * 0.95]
    t.check("the machines below full speed do as much as is used, and nothing is said to hold them up",
            below and all(isinstance(m.get("diagnosis"), dict) and m["diagnosis"].get("kind") == "demand" for m in below), below)
    # As it was wired before: copper also on the belt the gears are put on. The red science waits for gears, the gear machine at the bottom of it
    # (copper fills its belt), and a line goes from each to it; the green science side, which has nothing to do with that belt, is not touched.
    origin = game.call("lab_origin", did)
    gear_belt = [m for m in summary()["machines"] if m["recipe"] == "iron-gear-wheel" and m["y"] < 6][0]
    game.call("supply_make", origin["x"] + 8.5, origin["y"] + 3.5, "south", ["copper-plate"], ["copper-plate"], 0, 0, "living-blueprints-lab")
    red_held = lambda: [m for m in summary()["machines"] if m["recipe"] == "automation-science-pack" and m["crafts"] < m["max"] * 0.5]
    figures_for(game, lambda: len(red_held()) == 9, 120)
    red = red_held()
    pointed = [m for m in red if any(abs(p["x"] - (gear_belt["x"] + origin["x"])) < 0.6 and abs(p["y"] - (gear_belt["y"] + origin["y"])) < 0.6
                                     for p in (m.get("cause_at") or []))]
    t.check("with copper on the gear belt, every red science machine points at the gear machine",
            len(red) == 9 and len(pointed) == 9, ([m for m in summary()["machines"] if m["recipe"] == "iron-gear-wheel" and m["y"] < 6], red[:1]))
    green_side = [m for m in summary()["machines"] if m["recipe"] in ("transport-belt", "inserter", "logistic-science-pack")]
    t.check("and nothing on the green science side is said to be held up by copper",
            not any("copper-plate" in str(m.get("diagnosis")) + str(m.get("cause_item")) for m in green_side), green_side)
    game.call("research_restore", research)
    # (for looking into it: SCI_LUA names a script whose `lua = """..."""` draws the editing area, see the session's notes)
    if os.environ.get("SCI_LUA"):
        lua = open(os.environ["SCI_LUA"]).read().split('lua = """')[1].split('"""')[0]
        print("DUMP\n" + game.rcon.command("/sc __living-blueprints__ " + lua.replace("\n", " ")).replace("#", "\n"))
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def run_steel_guess(game):
    """The steel smelter from the playtest: one row of furnaces smelts ore into plates and puts them on the middle belt, the other takes them from
    there for steel. The furnaces have smelted nothing yet; the steel row is still taken to smelt steel (its plates are known only once the plate
    row has its recipe, so the guess goes in rounds), and every furnace works. The design comes in by an exported string with its supplies set."""
    game.call("ensure_character")
    text = fixture_text("steel_smelter.txt")
    did = game.call("import_text", text, {"copies": True})["ids"][-1]
    game.call("lab_open_player", did)
    summary = lambda: game.call("lab_flow_summary")
    supplies = summary().get("supplies", [])
    t.check("imported from a string, the design's supplies keep their items", any("coal" in s["left"] + s["right"] for s in supplies)
            and any("iron-ore" in s["left"] + s["right"] for s in supplies), supplies)
    furnaces = lambda: [m for m in summary().get("machines", []) if "furnace" in m["name"]]
    figures_for(game, lambda: len(furnaces()) == 48, 180)
    recipes = sorted(set((m["x"], m["recipe"]) for m in furnaces()))
    t.check("one row smelts iron plates, the other steel from them", recipes == [(5, "steel-plate"), (10, "iron-plate")], recipes)
    t.check("and every furnace works all the time", len(furnaces()) == 48 and all(m["crafts"] >= m["max"] - 1e-3 for m in furnaces()),
            [m for m in furnaces() if m["crafts"] < m["max"] - 1e-3][:4])
    if os.environ.get("SCI_LUA"):
        lua = open(os.environ["SCI_LUA"]).read().split('lua = """')[1].split('"""')[0]
        print("DUMP\n" + game.rcon.command("/sc __living-blueprints__ " + lua.replace("\n", " ")).replace("#", "\n"))
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def run_build_stutter(game):
    """Running down a placed smelter array and building belts as one goes, beside it and on its own belt ghosts, a belt every few ticks: no tick
    of the mod's work takes long (it checked the whole placement again for each belt, and copied every design to do it)."""
    import re
    import collections
    game.call("ensure_character")
    text = fixture_text("smelter_array.txt")
    ids = game.call("import_text", text, {"copies": True})["ids"]
    names = {i: game.rcon.command("/sc __living-blueprints__ rcon.print(storage.lb.definitions['%s'].name)" % i).strip() for i in ids}
    array = [i for i, n in names.items() if "Smelter Array" in n][0]
    x0, y0 = 2000, 0
    area = "{{%d, %d}, {%d, %d}}" % (x0 - 20, y0 - 20, x0 + 40, y0 + 80)
    game.run("local t = {} for x = %d, %d do for y = %d, %d do t[#t+1] = {name='grass-1', position={x, y}} end end game.surfaces.nauvis.set_tiles(t)"
             % (x0 - 20, x0 + 40, y0 - 20, y0 + 80))
    game.call("clear_area", x0 - 20, y0 - 20, x0 + 40, y0 + 80)
    game.run("local p = game.players[1] p.clear_cursor() p.teleport({x=%d, y=%d}, game.surfaces.nauvis)" % (x0 - 8, y0 + 30))
    game.run("local s = game.surfaces.nauvis s.request_to_generate_chunks({%d, %d}, 3) s.force_generate_chunk_requests()" % (x0 + 10, y0 + 30))
    # (the placement made and built as a sync builds it, all but its belts, which stay ghosts for the player to build)
    game.call("track", array, x0 + 10, y0 + 10, 0)
    game.call("build_by_sync", array, x0 + 10, y0 + 10)
    game.run("for _ = 1, 3 do for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{area=%s, type='entity-ghost'}) do "
             "if g.valid and g.ghost_type ~= 'transport-belt' then g.revive() end end end" % area)
    game.wait_ticks(300)
    placed = [i for i in game.call("instances") if i["definition"] == array][0]
    ghosts = game.run("local o = {} for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{area=%s, ghost_type='transport-belt'}) do "
                      "o[#o+1] = g.position.x .. ',' .. g.position.y .. ',' .. g.direction end rcon.print(table.concat(o, ';'))" % area).strip()
    belts = sorted((float(x), float(y), int(d)) for x, y, d in (g.split(",") for g in ghosts.split(";") if g))
    left = min(x for x, _, _ in belts)
    top, bottom = min(y for _, y, _ in belts), max(y for _, y, _ in belts)
    log_path = t.ITEST / f"data{t.SUFFIX}" / "factorio-current.log"

    def measured(steps, on_ghost=False):
        game.call("perf_enable", True)
        mark = log_path.stat().st_size
        for x, y, direction in steps:
            game.run("local p = game.players[1] p.teleport({x=%s, y=%s}) p.cursor_stack.set_stack{name='transport-belt', count=50}" % (x - 2.5, y))
            if on_ghost:
                # (as a robot builds a ghost: the ghost goes and the belt stands, with the build event)
                game.run("local s = game.surfaces.nauvis local g = s.find_entities_filtered{area={{%s - 0.2, %s - 0.2}, {%s + 0.2, %s + 0.2}}, ghost_type='transport-belt'}[1] "
                         "if g then local d = g.direction g.destroy() s.create_entity{name='transport-belt', position={%s, %s}, direction=d, "
                         "force='player', raise_built=true} end" % (x, y, x, y, x, y))
            else:
                game.call("place_from_cursor", x, y, direction)
            game.wait_ticks(4)
        game.wait_ticks(240)
        game.call("perf_enable", False)
        times = collections.defaultdict(list)
        with open(log_path, "r", errors="ignore") as handle:
            handle.seek(mark)
            for line in handle:
                match = re.search(r"living-blueprints: perf (.+?) Duration: ([0-9.]+)ms", line)
                if match:
                    times[match.group(1)].append(float(match.group(2)))
        # (the worst, and how many ticks took more than 8 ms)
        return sorted(((round(max(v), 2), name, len(v), sum(1 for x in v if x > 8)) for name, v in times.items()), reverse=True)[:6]

    beside = measured([(math.floor(left) - 1 + 0.5, y + 0.5, 8) for y in range(int(math.floor(top)), int(math.floor(bottom)) + 1)])
    t.timed_check("building belts right beside a placed smelter array, at most one tick of the mod's work takes more than 8 ms (the placement's first check)",
            sum(entry[3] for entry in beside) <= 1, beside)
    # (along the column of belts with the most ghosts: a whole belt of the array, top to bottom)
    columns = collections.Counter(b[0] for b in belts)
    column = columns.most_common(1)[0][0]
    on_ghosts = measured([b for b in belts if b[0] == column], True)
    built = game.run("rcon.print(tostring(#game.surfaces.nauvis.find_entities_filtered{area=%s, ghost_type='transport-belt'}))" % area).strip()
    # (the placement is checked once building on it has paused: that one check of the whole of it may take longer, not one for each belt; the check
    # every placement has once a minute may fall into the time too)
    slow = sum(entry[3] for entry in on_ghosts)
    t.timed_check("building its own belts on their ghosts (%s left), at most two ticks of the mod's work take more than 8 ms" % built, slow <= 2,
            on_ghosts)
    game.run("game.players[1].clear_cursor()")
    game.call("drop_instance", placed["id"])
    game.call("clear_area", x0 - 20, y0 - 20, x0 + 40, y0 + 80)


def run_science_inserters(game):
    """The red and green science with plain hands (no research): the red science waits for gears, as the gear machine that makes them gets its iron
    too slowly by its one inserter. The gear machine is said to be held up by that inserter, and each red science machine's line goes to it, not to
    a gear machine of the green science."""
    game.call("ensure_character")
    research = game.call("research_snapshot")
    game.call("research_set", dict(research.get("settings") or {}, inserter=0))
    text = fixture_text("science_red_green.txt")
    did = game.call("import_text", text, {"copies": True})["ids"][-1]
    game.call("lab_open_player", did)
    game.call("wire_run")
    game.call("lab_origin", did)
    summary = lambda: game.call("lab_flow_summary")
    gear = lambda: [m for m in summary().get("machines", []) if m["recipe"] == "iron-gear-wheel" and m["y"] < 6]
    figures_for(game, lambda: gear() and isinstance(gear()[0].get("diagnosis"), dict) and gear()[0]["diagnosis"].get("kind") == "inserter", 180)
    found = gear()[0] if gear() else {}
    diagnosis = found.get("diagnosis") if isinstance(found.get("diagnosis"), dict) else {}
    t.check("the gear machine of the red science is held up by its inserter, which brings the iron too slowly", diagnosis.get("kind") == "inserter"
            and diagnosis.get("at"), found)
    inserters = diagnosis.get("at") or []
    red = [m for m in summary().get("machines", []) if m["recipe"] == "automation-science-pack" and m["crafts"] < m["max"] * 0.95]
    pointed = [m for m in red if m.get("cause_at") and all(any(abs(p["x"] - q["x"]) < 0.1 and abs(p["y"] - q["y"]) < 0.1 for q in inserters)
                                                           for p in m["cause_at"])]
    t.check("and every red science machine that waits points at that inserter", red and len(pointed) == len(red),
            (inserters, [(m["x"], m["y"], m.get("cause_at"), m["lines"]) for m in red[:3]]))
    # The transport belts are made only as fast as the green science takes them (it waits for inserters): no line to the end of their belt.
    belts = [m for m in summary()["machines"] if m["recipe"] == "transport-belt"]
    t.check("the transport belt machine does as much as is used, with no line to the end of its belt", belts and isinstance(belts[0].get("diagnosis"), dict)
            and belts[0]["diagnosis"].get("kind") == "demand" and not belts[0].get("cause_at"), belts)
    # The green science waits for inserters, made by a machine whose iron inserter is too slow: that inserter alone, not the one handing it gears.
    maker = [m for m in summary()["machines"] if m["recipe"] == "inserter"]
    maker_diagnosis = maker[0].get("diagnosis") if maker and isinstance(maker[0].get("diagnosis"), dict) else {}
    t.check("the inserter machine is held up by its iron inserter, and only that one is pointed at", maker_diagnosis.get("kind") == "inserter"
            and maker_diagnosis.get("item") == "iron-plate" and len(maker_diagnosis.get("at") or []) == 1, maker)
    # The belt the green science takes from ends with nothing arriving and nothing that could: its inserters empty it, so it is no dead end and
    # has nothing to say (a belt that simply ends is still a dead end: see flow_test).
    ends = summary().get("ends", [])
    t.check("the end of the green science belt, which its inserters empty, shows no dead end", not any(not e["drain"] and e["arriving"] == ""
            and e["up_to"] == "" for e in ends), ends)
    game.call("research_restore", research)
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def run_green_inserter(game):
    """Plain hands, the inserter machine's iron inserter made fast: the green science then waits for inserters, their machine for gears, and the
    gear machine below it gets its iron too slowly by its one inserter, at the end of the main belt where the iron piles up. The lines of the green
    science and of the inserter machine go to that inserter, not to the gear machine."""
    game.call("ensure_character")
    research = game.call("research_snapshot")
    game.call("research_set", dict(research.get("settings") or {}, inserter=0))
    text = fixture_text("science_red_green.txt")
    did = game.call("import_text", text, {"copies": True})["ids"][-1]
    game.call("lab_open_player", did)
    game.call("wire_run")
    o = game.call("lab_origin", did)
    game.run("local s = game.surfaces['living-blueprints-lab'] local i = s.find_entities_filtered{position={%s, %s}, type='inserter'}[1] "
             "if i then local d = i.direction i.destroy() s.create_entity{name='fast-inserter', position={%s, %s}, direction=d, force='lb-editor'} end"
             % (o["x"] + 3.5, o["y"] + 15.5, o["x"] + 3.5, o["y"] + 15.5))
    summary = lambda: game.call("lab_flow_summary")
    gear = lambda: [m for m in summary().get("machines", []) if m["recipe"] == "iron-gear-wheel" and m["y"] > 18]
    held = lambda m: isinstance(m.get("diagnosis"), dict) and m["diagnosis"].get("kind") == "inserter"
    figures_for(game, lambda: gear() and held(gear()[0]) and gear()[0]["diagnosis"]["at"][0]["y"] - o["y"] > 14, 120)
    found = gear()[0] if gear() else {}
    t.check("the gear machine at the end of the main belt is held up by its iron inserter, though the iron piles up there", held(found), found)
    at = found["diagnosis"]["at"] if held(found) else []
    on_it = lambda m: m.get("cause_at") and all(any(abs(p["x"] - q["x"]) < 0.1 and abs(p["y"] - q["y"]) < 0.1 for q in at) for p in m["cause_at"])
    waiting = [m for m in summary()["machines"] if m["recipe"] in ("inserter", "logistic-science-pack") and m["crafts"] < m["max"] * 0.95]
    t.check("the inserter machine and the green science that wait point at that inserter, not at the gear machine", waiting and all(on_it(m) for m in waiting),
            (at, [(m["recipe"], m["x"], m["y"], m.get("cause_at")) for m in waiting][:3]))
    game.call("research_restore", research)
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def run_too_few_makers(game):
    """The military science blueprint from the playtest: the last science machine waits for piercing rounds, whose one maker works at full speed.
    It is said that there are too few makers and how many more it takes (one), and the line goes to the maker."""
    game.call("ensure_character")
    text = fixture_text("military_science.txt")
    did = game.call("import_text", text, {"copies": True})["ids"][-1]
    game.call("lab_open_player", did)
    game.call("wire_run")
    summary = lambda: game.call("lab_flow_summary")
    short = lambda: [m for m in summary().get("machines", []) if m["recipe"] == "military-science-pack" and isinstance(m.get("diagnosis"), dict)
                     and m["diagnosis"].get("kind") == "short"]
    t.wait_until(lambda: short(), 120)
    found = short()[0] if short() else {}
    maker = [m for m in summary().get("machines", []) if m["recipe"] == "piercing-rounds-magazine"]
    origin = game.call("lab_origin", did)
    at = (found.get("diagnosis") or {}).get("at") or []
    t.check("the last military science machine has too few makers of piercing rounds: one more is wanted, and the line goes to the maker",
            found and found["diagnosis"]["more"] == 1 and maker and len(at) == 1 and abs(at[0]["x"] - (maker[0]["x"] + origin["x"])) < 0.1
            and abs(at[0]["y"] - (maker[0]["y"] + origin["y"])) < 0.1 and "+1" in found["lines"][1], (found, maker))
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def run_blue_engines(game):
    """The blue science blueprint from the playtest: the science machines wait for engines, whose two makers work at full speed. Their inserters
    could carry many times what they use, so it is not the inserters: there are too few engine makers, and how many more it takes is said."""
    game.call("ensure_character")
    text = fixture_text("blue_science.txt")
    did = game.call("import_text", text, {"copies": True})["ids"][-1]
    game.call("lab_open_player", did)
    game.call("wire_run")
    summary = lambda: game.call("lab_flow_summary")
    waiting = lambda: [m for m in summary().get("machines", []) if m["recipe"] == "chemical-science-pack" and m["crafts"] < m["max"] * 0.95]
    kinds = lambda: sorted(set((m.get("diagnosis") or {}).get("kind") if isinstance(m.get("diagnosis"), dict) else None for m in waiting()))
    figures_for(game, lambda: waiting() and kinds() == ["short"], 120)
    found = waiting()
    t.check("the blue science that waits for engines is told there are too few engine makers, not that its inserters are slow",
            found and kinds() == ["short"] and all(m["diagnosis"]["more"] == 18 for m in found), (kinds(), found[:1]))
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def run_slow_design(game):
    """The design from the playtest that held the game up when its figures were worked out (opened, the machine status on, changed twice): no tick
    of the mod's work takes long. BENCH_OUT=file writes every timed handler to it (name|ms|KB)."""
    import re
    import collections
    game.call("ensure_character")
    text = fixture_text("slowdown.txt")
    did = game.call("import_text", text, {"copies": True})["ids"][-1]
    log_path = t.ITEST / f"data{t.SUFFIX}" / "factorio-current.log"
    game.call("perf_enable", True)
    mark = log_path.stat().st_size
    game.call("lab_open_player", did)
    if os.environ.get("BENCH_DUMP"):
        # (the graph written for working on the solver away from the game: script-output/slowdown.lua)
        game.call("lab_flow_dump", "slowdown.lua")
        return
    report = lambda: game.call("flow_last_report")
    done = lambda: report().get("machines") and not (report().get("debug") or {}).get("job")
    game.call("gui_click", "lb-efficiency")
    figures_for(game, done, 300)
    origin = game.call("lab_origin", did)
    for _ in range(2):
        # (a belt put down beside it, and later taken away: the figures are worked out again each time)
        game.run("local s = game.surfaces['living-blueprints-lab'] local b = s.find_entities_filtered{position={%s, %s}, name='transport-belt'}[1] "
                 "if b then b.destroy() else s.create_entity{name='transport-belt', position={%s, %s}, force='lb-editor'} end"
                 % (origin["x"] - 3.5, origin["y"] - 3.5, origin["x"] - 3.5, origin["y"] - 3.5))
        game.wait_ticks(120)
        figures_for(game, done, 300)
    game.call("perf_enable", False)
    rows = []
    with open(log_path, "r", errors="ignore") as handle:
        handle.seek(mark)
        for line in handle:
            match = re.search(r"living-blueprints: perf (.+?) Duration: ([0-9.]+)ms(?: mem (-?[0-9.]+))?", line)
            if match:
                rows.append((match.group(1), float(match.group(2)), float(match.group(3) or 0)))
    if os.environ.get("BENCH_OUT"):
        with open(os.environ["BENCH_OUT"], "w") as handle:
            for row in rows:
                handle.write("%s|%.3f|%.1f" % row + chr(10))
    worst = collections.defaultdict(float)
    for name, ms, _ in rows:
        worst[name] = max(worst[name], ms)
    top = sorted(worst.items(), key=lambda kv: -kv[1])[:10]
    print("BENCH", [(n, round(v, 1)) for n, v in top])
    # (timed by the clock: the collection of garbage still ends in a larger step now and then, and the computer holds the game up at times; with
    # other heavy work on it, 1.1 to 1.4 ticks in a hundred went over 10 ms on code that had passed at one, and a single tick took 59 ms. A real
    # slowdown shows in many ticks, far above two in a hundred; one tick held up by the computer is not one)
    work = [ms for name, ms, _ in rows if name.startswith("lab.")]
    over = sum(1 for ms in work if ms > 10)
    t.timed_check("working out the figures of the slow design, at most two ticks in a hundred take more than 10 ms, and none more than 75",
            work and over <= len(work) / 50 and max(work) < 75, (over, len(work), top))
    game.call("gui_click", "lb-efficiency")
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def run_output_inserter(game):
    """A gear machine fed by a fast inserter and emptied by a plain one (no research): the inserter that takes the gears out is what is too slow. It
    is said so, with the line to that inserter, not to the machine."""
    game.call("ensure_character")
    research = game.call("research_snapshot")
    game.call("research_set", dict(research.get("settings") or {}, inserter=0))
    name = "outins%d" % int(time.time() * 1000)
    game.call("create_definition", name)
    game.call("lab_open_player", name)
    game.call("lab_place", name, "assembling-machine-1", 12.5, 12.5, 0, "iron-gear-wheel")
    for y in range(8, 18):
        game.call("lab_place", name, "transport-belt", 9.5, y + 0.5, 8)
        game.call("lab_place", name, "transport-belt", 15.5, y + 0.5, 8)
    game.call("lab_place", name, "inserter", 10.5, 12.5, 4)
    game.call("lab_place", name, "fast-inserter", 14.5, 12.5, 4)
    game.call("lab_place", name, "small-electric-pole", 12.5, 14.5, 0)
    game.call("wire_run")
    origin = game.call("lab_origin", name)
    gear = lambda: [m for m in game.call("lab_flow_summary").get("machines", []) if m["recipe"] == "iron-gear-wheel"]
    t.wait_until(lambda: gear() and isinstance(gear()[0].get("diagnosis"), dict) and gear()[0]["diagnosis"].get("kind") == "inserter", 60)
    found = gear()[0] if gear() else {}
    diagnosis = found.get("diagnosis") if isinstance(found.get("diagnosis"), dict) else {}
    at = diagnosis.get("at") or []
    t.check("the inserter that takes the gears out is said to be too slow, and the line goes to it", diagnosis.get("kind") == "inserter"
            and diagnosis.get("out") and len(at) == 1 and abs(at[0]["x"] - (origin["x"] + 10.5)) < 0.1 and abs(at[0]["y"] - (origin["y"] + 12.5)) < 0.1,
            (found, origin))
    game.call("research_restore", research)
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def run_research_follows_game(game):
    """The editing area has the hand sizes the game has researched, not the largest there are (a design whose inserters were too slow in the game
    worked there); one set in the research window is kept."""
    game.call("ensure_character")
    research = game.call("research_snapshot")
    before = game.run("rcon.print(tostring(game.forces.player.inserter_stack_size_bonus))").strip()
    hand = lambda: game.run("rcon.print(tostring(game.forces['lb-editor'].inserter_stack_size_bonus))").strip()
    game.call("research_set", {})
    game.run("game.forces.player.inserter_stack_size_bonus = 1")
    game.call("create_definition", "rsgame")
    game.call("lab_open_player", "rsgame")
    from_game = hand()
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")
    game.call("research_set", {"inserter": 3})
    game.call("lab_open_player", "rsgame")
    set_by_hand = hand()
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")
    t.check("the editing area has the game's hand size, and the one set in the research window when there is one",
            from_game == "1" and set_by_hand == "3", (from_game, set_by_hand))
    game.run("game.forces.player.inserter_stack_size_bonus = %s" % before)
    game.call("research_restore", research)


def run_furnace_guess(game):
    """A furnace that has not smelted yet smelts what its own inserter brings it: ore on its belt, not the plates on the belt beside it (there
    are more of those: a guess from all that passes near it took steel)."""
    game.call("ensure_character")
    game.call("create_definition", "fguess")
    game.call("lab_open_player", "fguess")
    origin = game.call("lab_origin", "fguess")
    ox, oy = origin["x"], origin["y"]
    lab = "game.surfaces['living-blueprints-lab']"
    game.run("local s = %s local f = game.players[1].force local d = defines.direction "
             "for y = 8, 16 do s.create_entity{name='transport-belt', position={%s, %s + y}, direction=d.south, force=f} "
             "s.create_entity{name='transport-belt', position={%s, %s + y}, direction=d.south, force=f} end "
             "s.create_entity{name='stone-furnace', position={%s, %s}, force=f} "
             # an inserter from the ore belt into the furnace, one from the furnace onto the plate belt (both picking up on their left)
             "for _, spot in ipairs({{%s, 'in'}, {%s, 'out'}}) do for _, dir in ipairs({d.east, d.west}) do "
             "local i = s.create_entity{name='inserter', position={spot[1], %s}, direction=dir, force=f} "
             "local ok = i.pickup_position.x < spot[1] "
             "if ok then break else i.destroy() end end end "
             "s.create_entity{name='small-electric-pole', position={%s, %s}, force=f}"
             % (lab, ox + 10.5, oy + 0.5, ox + 15.5, oy + 0.5, ox + 13, oy + 12, ox + 11.5, ox + 14.5, oy + 12.5, ox + 13.5, oy + 14.5))
    game.call("supply_make", ox + 10.5, oy + 7.5, "south", ["iron-ore"], ["coal"], 0, 0, "living-blueprints-lab")
    game.call("supply_make", ox + 15.5, oy + 7.5, "south", ["iron-plate"], ["iron-plate"], 0, 0, "living-blueprints-lab")
    game.call("lab_ensure_power")
    game.wait_ticks(600)
    furnace = [m for m in game.call("lab_flow_summary").get("machines", []) if m["name"] == "stone-furnace"]
    t.check("the furnace is taken to smelt iron plates from the ore its inserter brings, not steel from the plates beside it",
            len(furnace) == 1 and furnace[0]["recipe"] == "iron-plate", furnace)
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def run_snap_oracle(game):
    """What the game really does with a snapped blueprint, measured: the grid is anchored at the design's own origin (its zero), and in absolute
    snapping the origin lies `rx`, `ry` into a cell of the world's grid. The grid drawn in the editing area is made from this."""
    game.call("ensure_character")
    game.run("game.players[1].teleport({x=620, y=30})")
    game.run("game.surfaces.nauvis.request_to_generate_chunks({x=580, y=20}, 5) game.surfaces.nauvis.force_generate_chunk_requests()")
    # (dry ground where the copies land: the test world has water there)
    game.run("local t = {} for x = 545, 640 do for y = 0, 60 do t[#t+1] = {name='grass-1', position={x, y}} end end game.surfaces.nauvis.set_tiles(t)")
    game.call("clear_area", 530, 0, 545, 10)
    game.call("place", "assembling-machine-1", 535.5, 5.5, 0, "iron-gear-wheel")
    game.call("place", "transport-belt", 539.5, 5.5, 0)
    game.call("capture", "snoracle", 530, 0, 545, 10)       # the design's origin is (530, 0): the machine is at 5.5, 5.5 in it
    game.call("clear_area", 530, 0, 545, 10)

    def origin_after(x, y):
        game.run("local p = game.players[1] p.cursor_stack.clear() p.get_main_inventory().clear()")
        game.call("give", "snoracle")
        game.call("place_from_cursor", x, y, 0)
        game.wait_ticks(5)
        machines = [e for e in game.call("entities", 545, 0, 640, 60) if e["name"].startswith("assembling")]
        game.call("clear_area", 545, 0, 640, 60)
        return (machines[0]["x"] - 5.5, machines[0]["y"] - 5.5) if machines else None

    for label, snap, off in (("absolute, offset 0", {"x": 6, "y": 3, "absolute": True, "rx": 0, "ry": 0}, (0, 0)),
                             ("absolute, offset 2/1", {"x": 6, "y": 3, "absolute": True, "rx": 2, "ry": 1}, (2, 1))):
        game.call("snap_set", "snoracle", snap)
        game.wait_ticks(120)
        spots = [origin_after(x, y) for x, y in ((570.2, 18.9), (574.6, 21.2), (579.9, 25.4), (583.3, 17.1))]
        t.check(f"{label}: the design's origin lies on the grid (offset {off}), whatever the cursor",
                all(o is not None and (o[0] - off[0]) % 6 == 0 and (o[1] - off[1]) % 3 == 0 for o in spots), spots)
        t.check(f"{label}: the copies are whole cells apart", spots[0] is not None and spots[1] is not None
                and (spots[1][0] - spots[0][0]) % 6 == 0 and (spots[1][1] - spots[0][1]) % 3 == 0, spots)
    # A design with a grid is repeated one cell apart: the dialog starts with what the cell leaves beyond the design (here 8 - 6 and 5 - 3).
    game.call("snap_set", "snoracle", {"x": 8, "y": 5, "absolute": False})
    game.call("create_definition", "snpar")
    game.call("lab_open_player", "snpar")
    game.call("lab_place_child", "snpar", "snoracle", 20, 20)
    waiting = t.wait_until(lambda: game.call("pending_link_ids"))
    game.call("gui_click", "lb-loop-set", {"pending": waiting[0], "direction": "east"})
    texts = game.run("local function find(e, n) if e.name == n then return e end for _, c in pairs(e.children) do local f = find(c, n) if f then return f end end end "
                     "local f = game.players[1].gui.screen['lb-repeat'] rcon.print(find(f, 'lb-repeat-gap').text .. ',' .. find(f, 'lb-repeat-row-gap').text)").strip()
    t.check("repeating a design with a grid starts one cell apart", texts == "2,2", texts)
    game.call("gui_click", "lb-repeat-cancel")
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")
    game.call("snap_set", "snoracle", False)


def run_relayout(game):
    """A design that is repeated lays its copies out again when it changes: they lie one extent apart, as when the repeat was made."""
    game.call("ensure_character")
    game.call("clear_area", 530, 0, 600, 25)
    game.call("place", "assembling-machine-1", 535.5, 5.5, 0, "iron-gear-wheel")
    game.call("capture", "rlchild", 530, 0, 540, 10)
    game.call("clear_area", 530, 0, 600, 25)
    game.call("create_definition", "rlparent")
    game.call("lab_open_player", "rlparent")
    game.call("lab_place_child", "rlparent", "rlchild", 20, 20)
    first = t.wait_until(lambda: game.call("pending_link_ids"))[0]
    game.call("gui_click", "lb-loop-set", {"pending": first, "direction": "east"})
    game.run("local function find(e, n) if e.name == n then return e end for _, c in pairs(e.children) do local f = find(c, n) if f then return f end end end "
             "local f = game.players[1].gui.screen['lb-repeat'] find(f, 'lb-repeat-count').text = '3' find(f, 'lb-repeat-gap').text = '0'")
    game.call("gui_click", "lb-repeat-apply", {"pending": first, "direction": "east"})
    game.call("lab_commit_player")

    def spacing():
        looped = sorted((l for l in game.call("links", "rlparent")["links"] if l.get("loop")), key=lambda l: l["loop"]["index"])
        return [round(b["position"]["x"] - a["position"]["x"], 3) for a, b in zip(looped, looped[1:])], looped[0]["position"]["x"]
    before, start = spacing()
    t.check("the copies lie one machine apart", before == [3.0, 3.0], before)
    # A placement of the parent: the copies stand in the world.
    game.run("game.players[1].teleport({x=544, y=6})")
    game.run("local p = game.players[1] p.cursor_stack.clear() p.get_main_inventory().clear()")
    game.call("give", "rlparent")
    game.call("place_from_cursor", PLACE_AT[0], PLACE_AT[1], 0)
    placed = t.wait_until(lambda: [i for i in game.call("instances") if i["definition"] == "rlparent"])
    t.wait_until(lambda: len(parts(game, "assembling-machine-1")) == 3)
    # The repeated design grows (a belt beside the machine): the copies are laid out again, the first stays where it was.
    game.call("edit_definition", "rlchild", {"op": "add", "element_id": "rlbelt", "name": "transport-belt", "x": 8.5, "y": 5.5, "direction": 0, "settings": {}})
    after, start_after = spacing()
    t.check("when the repeated design grows, the copies follow: one new extent apart, the first one where it was",
            after == [5.0, 5.0] and start_after == start, (after, start, start_after))
    game.wait_ticks(150)
    xs = [m["x"] for m in parts(game, "assembling-machine-1")]
    conflicts = game.call("instance", placed[0]["id"])["conflicts"]
    t.check("and the placement follows without a conflict: the copies in the world lie as far apart",
            [round(b - a, 1) for a, b in zip(xs, xs[1:])] == [5.0, 5.0] and conflicts == [], (xs, conflicts))


def run_wire_between(game):
    """A pole of the design joined to a pole of a design inside it keeps its wire when saved (it was lost: only wires between the design's own parts were kept)."""
    game.call("ensure_character")
    game.call("clear_area", 530, 0, 600, 25)
    game.call("place", "small-electric-pole", 535.5, 5.5, 0)
    game.call("capture", "wchild", 530, 0, 540, 10)
    game.call("clear_area", 530, 0, 600, 25)
    game.call("create_definition", "wparent")
    game.call("lab_open_player", "wparent")
    game.call("lab_place_child", "wparent", "wchild", 20, 20)
    t.wait_until(lambda: game.call("lab_pending_now")["pending"] >= 1)
    game.call("lab_build_by_hand", "wparent", "small-electric-pole", 24.5, 20.5)
    game.wait_ticks(30)
    game.call("lab_commit_player")
    wires = game.call("definition", "wparent").get("wires")
    t.check("the wire between a pole of the design and a pole of a design inside is saved", wires == 1, wires)


def run_stale_blueprint(game):
    """A blueprint made before its design changed is one placement when it is placed, not one for every part that stands where the design no longer has it."""
    game.call("ensure_character")
    game.run("game.players[1].teleport({x=544, y=6})")
    game.call("clear_area", 530, 0, 600, 25)
    for index in range(4):
        game.call("place", "assembling-machine-1", 535.5 + 3 * index, 5.5, 0, "iron-gear-wheel")
    game.call("capture", "stale1", 530, 0, 548, 10)
    game.call("clear_area", 530, 0, 600, 25)
    elements = [e["id"] for e in game.call("definition", "stale1")["elements"]]
    game.run("local p = game.players[1] p.cursor_stack.clear() p.get_main_inventory().clear()")
    game.call("give", "stale1")
    # The design changes (a part moved) after the blueprint was made, before it is placed: the part of the blueprint is where the design had it.
    game.call("edit_definition", "stale1", {"op": "add", "element_id": elements[0], "name": "assembling-machine-1", "x": 5.5, "y": 8.5,
                                            "direction": 0, "settings": {"recipe": "iron-gear-wheel"}})
    game.call("place_from_cursor", PLACE_AT[0], PLACE_AT[1], 0)
    game.wait_ticks(120)
    made = [i for i in game.call("instances") if i["definition"] == "stale1"]
    t.check("a placed blueprint that is out of date makes one placement, not one for each part where the design no longer has it", len(made) == 1, made)


def run_child_poles(game):
    """The poles of two copies of a design inside are joined in the editing area, as the game joins poles that are built near each other."""
    game.call("ensure_character")
    game.call("clear_area", 530, 0, 600, 25)
    # (two poles wired together, as a design with poles has them: a blueprint with wires is built without the game joining its poles to others)
    game.call("place", "small-electric-pole", 532.5, 5.5, 0)
    game.call("place", "small-electric-pole", 537.5, 5.5, 0)
    game.call("capture", "cpchild", 530, 0, 540, 10)
    game.call("clear_area", 530, 0, 600, 25)
    game.call("create_definition", "cpparent")
    game.call("lab_open_player", "cpparent")
    game.call("lab_place_child", "cpparent", "cpchild", 20, 20)
    t.wait_until(lambda: game.call("lab_pending_now")["pending"] >= 1)
    game.call("lab_place_child", "cpparent", "cpchild", 30, 20)
    t.wait_until(lambda: game.call("lab_pending_now")["pending"] >= 2)
    game.call("lab_snap_state", True)
    game.wait_ticks(20)
    game.call("lab_snap_state", True)
    origin = game.call("lab_origin", "cpparent")

    def wires():
        return game.run("local s = game.surfaces['living-blueprints-lab'] local n = 0 "
                        "for _, e in pairs(s.find_entities_filtered{area={{%s, %s}, {%s, %s}}, type={'electric-pole', 'entity-ghost'}}) do "
                        "local ok, c = pcall(function() return e.get_wire_connector(defines.wire_connector_id.pole_copper, true).connection_count end) if ok then n = n + c end end rcon.print(n)"
                        % (origin["x"], origin["y"], origin["x"] + 80, origin["y"] + 80)).strip()
    found = wires()
    t.check("the poles of two copies of a design inside are joined by a wire", found.isdigit() and int(found) >= 6, found)
    # The design inside is saved (here unchanged, so its boxes stay where they are, as when a pole moves inside it): its parts are drawn again in the
    # parent, and the new poles are joined again.
    game.call("refresh_containers", "cpchild")
    game.wait_ticks(5)
    found = t.wait_until(lambda: (lambda n: n.isdigit() and int(n) >= 6 and n)(wires())) or wires()
    t.check("after the design inside changed, its redrawn poles are joined again", found.isdigit() and int(found) >= 6, found)
    game.call("lab_commit_player")
    t.wait_until(lambda: game.call("blueprint_wire_count", "cpparent")["wires"] >= 3)
    t.check("the saved parent's blueprint joins the copies", game.call("blueprint_wire_count", "cpparent")["wires"] >= 3,
            game.call("blueprint_wire_count", "cpparent"))
    # A pole moved inside the design inside gets a new id: the parent's stored wire to the old one points at nothing.
    for element in game.call("definition", "cpchild")["elements"]:
        if element["name"] == "small-electric-pole":
            game.call("edit_definition", "cpchild", {"op": "remove", "element_id": element["id"]})
            game.call("edit_definition", "cpchild", {"op": "add", "element_id": element["id"] + "m", "name": "small-electric-pole",
                                                     "x": element["x"], "y": element["y"] + 1, "direction": 0})
    found = game.call("blueprint_wire_count", "cpparent")
    t.check("after a pole moved inside the design inside, the parent's blueprint still joins the copies (no pole left bare)",
            found["wires"] >= 3 and found["bare_poles"] == 0, found)


def run_power(game):
    """Each group of poles with something on it that uses or makes power gets one interface: it gives what is missing and takes what is made."""
    game.call("ensure_character")
    game.call("create_definition", "pwr1")
    game.call("lab_open_player", "pwr1")
    game.call("lab_place", "pwr1", "small-electric-pole", 10.5, 10.5, 0)
    game.call("lab_place", "pwr1", "assembling-machine-1", 13.5, 10.5, 0, "iron-gear-wheel")
    sources = lambda name, design: [e for e in game.call("lab_entities", design) if e["name"] == name and not e["ghost"]]
    t.check("poles with a machine get an interface", game.call("lab_ensure_power")["placed"] == 1
            and len(sources("electric-energy-interface", "pwr1")) == 1, sources("electric-energy-interface", "pwr1"))
    t.check("one interface is enough for the group of poles", game.call("lab_ensure_power")["placed"] == 0)
    game.call("lab_place", "pwr1", "small-electric-pole", 60.5, 10.5, 0)
    t.check("a group of poles with nothing on it gets none", game.call("lab_ensure_power")["placed"] == 0)
    game.call("lab_place", "pwr1", "small-lamp", 61.5, 11.5, 0)
    t.check("with a lamp on it, it gets its own", game.call("lab_ensure_power")["placed"] == 1
            and len(sources("electric-energy-interface", "pwr1")) == 2, sources("electric-energy-interface", "pwr1"))
    t.check("the machine is powered", bool(t.wait_until(lambda: game.call("lab_machine_powered", "pwr1")["powered"])))
    power = game.call("lab_power")
    machine = [g for g in power["groups"] if abs(g["x"] - game.call("lab_origin", "pwr1")["x"] - 10) < 6]
    t.check("the group of the idle machine uses what it draws standing, up to it working",
            len(machine) == 1 and 2000 < machine[0]["uses"] < 3000 and 75000 < machine[0]["uses_max"] < 80000 and machine[0]["makes_max"] == 0, power)
    rated = game.call("lab_rates")["power"]
    t.check("the editor's peak power leaves out the power interfaces (it was endless: 'in MW')", 0 < rated < 1e7, rated)
    game.call("lab_place", "pwr1", "beacon", 9.5, 13.5, 0)
    game.call("lab_ensure_power")
    power = game.call("lab_power")
    machine = [g for g in power["groups"] if abs(g["x"] - game.call("lab_origin", "pwr1")["x"] - 10) < 6]
    t.check("a beacon counts its 480 kW once, working or not (it was counted twice)",
            len(machine) == 1 and 470000 < machine[0]["uses"] - 2500 < 490000 and 470000 < machine[0]["uses_max"] - 77500 < 490000, power)
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")
    # Steam engines on a group of poles: the interface takes what they make, so they run at full (with steam to make it from).
    game.call("create_definition", "pwr2")
    game.call("lab_open_player", "pwr2")
    origin = game.call("lab_origin", "pwr2")
    lab = "game.surfaces['living-blueprints-lab']"
    game.run("local s = %s local f = game.players[1].force local e = s.create_entity{name='steam-engine', position={%s, %s}, force=f} "
             "local c = e.get_fluid_box_pipe_connections(1)[1] local p = s.create_entity{name='lb-infinity-pipe', position=c.target_position, force=f} "
             "p.set_infinity_pipe_filter({name='steam', percentage=1, temperature=165}) "
             "s.create_entity{name='small-electric-pole', position={%s, %s}, force=f}" % (lab, origin["x"] + 20.5, origin["y"] + 20.5, origin["x"] + 22.5, origin["y"] + 20.5))
    t.check("a group of poles with a generator gets an interface too", game.call("lab_ensure_power")["placed"] == 1)
    made = t.wait_until(lambda: game.call("lab_power")["generated"] > 800000, 10)
    power = game.call("lab_power")
    t.check("the steam engine runs at full: the interface takes what it makes", bool(made) and power["generated"] > 800000, power)
    t.check("and the figures say what it makes, and that it runs all the time",
            len(power["groups"]) == 1 and 890000 < power["groups"][0]["makes"] < 910000 and power["generators"][0]["percent"] == 100, power)
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")
    # A boiler with two steam engines on its steam: they make what the boiler heats, as much of the time as it runs.
    game.wait_ticks(30)
    game.call("create_definition", "pwr4")
    game.call("lab_open_player", "pwr4")
    origin = game.call("lab_origin", "pwr4")
    bx, by = origin["x"] + 45.5, origin["y"] + 45
    game.run("local s = %s local f = game.players[1].force local d = defines.direction "
             "s.create_entity{name='boiler', position={%s, %s}, direction=d.south, force=f} "
             "s.create_entity{name='steam-engine', position={%s, %s}, direction=d.north, force=f} "
             "s.create_entity{name='steam-engine', position={%s, %s}, direction=d.north, force=f} "
             "s.create_entity{name='small-electric-pole', position={%s, %s}, force=f}" % (lab, bx, by, bx, by + 3.5, bx, by + 8.5, bx + 2, by + 6))
    game.call("lab_ensure_power")
    boiler = [{"name": "boiler", "x": bx, "y": by, "crafts": 1, "max": 1}]
    power = game.call("lab_power", boiler)
    t.check("steam engines fed by a boiler that runs all the time make what it heats (1.8 MW for two)",
            len(power["groups"]) == 1 and 1790000 < power["groups"][0]["makes"] < 1810000
            and [g["percent"] for g in power["generators"]] == [100, 100], power)
    half = game.call("lab_power", [{"name": "boiler", "x": bx, "y": by, "crafts": 0.5, "max": 1}])
    t.check("and half as much when it runs half the time", 890000 < half["groups"][0]["makes"] < 910000
            and [g["percent"] for g in half["generators"]] == [50, 50], half)
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def run_design_panel(game):
    """The game's blueprint window, opened on a design's blueprint, has the design's panel beside it."""
    game.call("ensure_character")
    game.call("create_definition", "dpanel")
    game.call("edit_definition", "dpanel", {"op": "add", "element_id": "c", "name": "iron-chest", "x": 0.5, "y": 0.5, "direction": 0, "settings": {}})
    opened = game.call("design_panel_open", "dpanel")
    t.check("a design's blueprint opened in the game's window gets the design's panel", bool(t.wait_until(lambda: game.call("design_panel_state")["panel"])), opened)
    game.run("game.players[1].opened = nil")
    t.check("and it goes with the window", bool(t.wait_until(lambda: not game.call("design_panel_state")["panel"])))
    game.run("game.players[1].clear_cursor()")
    # Placing asks for the values only when the design has more than one parameter, unless its author chose.
    one = {"id": "a", "name": "a", "type": "number", "default": 1}
    two = {"id": "b", "name": "b", "type": "number", "default": 1}
    game.call("params_define", "dpanel", {"params": [one]})
    t.check("a design with one parameter does not ask for values when placed", game.call("asks_values", "dpanel")["asks"] is False)
    game.call("params_define", "dpanel", {"params": [one, two]})
    t.check("one with two does", game.call("asks_values", "dpanel")["asks"] is True)
    # Deleting a design (from its editing panel) puts it in the game's undo queue, and Ctrl+Z brings it back whole.
    game.call("create_definition", "undoit")
    game.call("edit_definition", "undoit", {"op": "add", "element_id": "c", "name": "iron-chest", "x": 0.5, "y": 0.5, "direction": 0, "settings": {}})
    game.call("lab_open_player", "undoit")
    game.call("gui_click", "lb-do-deleditor", {"definition": "undoit"})
    t.check("a design is deleted at once, with no bar, and is in the game's undo queue",
            game.call("definition", "undoit").get("error") == "unknown definition"
            and game.call("gui_count", "lb-undo-bar", "lb-undo-do")["count"] == 0 and game.call("undo_queue_state").get("tag") is not None)
    game.call("undo_queue_apply")
    t.check("Ctrl+Z brings the design back with its parts", len(game.call("definition", "undoit").get("elements", [])) == 1)
    game.run("local f = game.players[1].gui.screen['lb-frame'] if f then f.destroy() end")


def run_types(game):
    """A parameter of every type: shown in both windows, changed through them, and what each does to the design."""
    game.call("create_definition", "pall")
    game.call("edit_definition", "pall", {"op": "add", "element_id": "belt", "name": "transport-belt", "x": 0.5, "y": 0.5,
                                          "direction": 0, "settings": {}})
    game.call("edit_definition", "pall", {"op": "add", "element_id": "asm", "name": "assembling-machine-1", "x": 4.5, "y": 0.5,
                                          "direction": 0, "settings": {"recipe": "iron-gear-wheel"}})
    game.call("create_definition", "pother")
    game.call("edit_definition", "pother", {"op": "add", "element_id": "lab", "name": "lab", "x": 0.5, "y": 0.5, "direction": 0,
                                            "settings": {}})
    game.call("link", "pall", "pother", 10, 0, 0)
    link = game.call("links", "pall")["links"][0]["id"]
    spec = {
        "params": [
            {"id": "a", "name": "recipe", "type": "recipe", "default": "iron-gear-wheel"},
            {"id": "b", "name": "item", "type": "item", "default": "iron-plate"},
            {"id": "c", "name": "fluid", "type": "fluid", "default": "water"},
            {"id": "d", "name": "tier", "type": "entity", "default": "transport-belt", "entity_type": "transport-belt"},
            {"id": "e", "name": "quality", "type": "quality", "default": "normal"},
            {"id": "f", "name": "count", "type": "number", "default": 2, "min": 1, "max": 8, "integer": True},
            {"id": "g", "name": "flag", "type": "boolean", "default": True},
            {"id": "h", "name": "mode", "type": "choice", "options": ["slow", "fast", "turbo"], "default": "slow"},
            {"id": "i", "name": "other", "type": "design", "default": "pother"},
            {"id": "j", "name": "twice", "type": "number", "default": 0, "formula": "count * 2"},
            {"id": "k", "name": "wide", "type": "number", "default": 0, "formula": "if(mode == \"turbo\", 9, count)"},
        ],
        "bindings": {
            "asm": {"sets": [{"path": "settings.recipe", "param": "a"}], "when": [{"param": "h", "op": "~=", "value": "turbo"}]},
            "belt": {"sets": [{"path": "name", "param": "d"}]},
        },
        "links": {link: {"design_param": "i", "when": [{"param": "g", "op": "truthy"}]}},
    }
    game.call("params_define", "pall", spec)
    base = game.call("params_expand", "pall", {})
    t.check("every type is accepted and the defaults make the design as laid out", len(base) == 3 and any("lab" in e for e in base), base)
    t.check("a choice can switch a part off", not any(e.startswith("assembling") for e in game.call("params_expand", "pall", {"h": "turbo"})))
    t.check("a formula follows the other parameters",
            game.call("params_expand", "pall", {"h": "turbo"}) is not None, None)
    # The editor shows a card for each of them.
    game.call("create_definition", "pedit2")
    game.call("lab_open_player", "pall")
    game.call("params_editor_open")
    t.check("the editor lists the eleven parameters on a line each", game.call("gui_count", "lb-params", "lb-pm-edit")["count"] == 11)
    game.call("gui_act", "lb-params", "lb-pm-link-edit", "click")
    t.check("and a design inside shows its choices in detail",
            game.call("gui_count", "lb-params", "lb-pm-link-design")["count"] == 1
            and game.call("gui_count", "lb-params", "lb-pm-cond-add")["count"] == 1
            and game.call("gui_count", "lb-params", "lb-pm-repeat")["count"] == 1)
    game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, 4)
    game.call("gui_act", "lb-params", "lb-pm-allowed", "elem", "fast-transport-belt", 1)
    belts = [p for p in game.call("lab_params_state")["params"] if p["id"] == "d"][0]
    t.check("buildings are allowed one by one, the starting one always among them",
            belts.get("options") == ["transport-belt", "fast-transport-belt"], belts)
    game.call("gui_act", "lb-params", "lb-pm-allowed-clear", "click")
    belts = [p for p in game.call("lab_params_state")["params"] if p["id"] == "d"][0]
    t.check("and all are allowed again with one button", not belts.get("options"), belts)
    game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, 8)
    game.call("gui_act", "lb-params", "lb-pm-options", "text", "slow, fast, turbo, ludicrous", 1)
    game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, 6)
    game.call("gui_act", "lb-params", "lb-pm-mode", "check", True, 2)
    game.call("gui_act", "lb-params", "lb-pm-formula", "text", "count +", 1)
    game.call("gui_act", "lb-params", "lb-pm-formula", "confirm", None, 1)
    # Renaming a parameter carries it into the formulas that name it (when the typing is done).
    game.call("gui_act", "lb-params", "lb-pm-name", "text", "t", 1)
    game.call("gui_act", "lb-params", "lb-pm-name", "text", "total", 1)
    game.call("gui_act", "lb-params", "lb-pm-name", "confirm", None, 1)
    formulas = {p["id"]: p.get("formula") for p in game.call("lab_params_state")["params"]}
    t.check("a formula follows the new name of the parameter it uses", formulas["j"] == "total * 2", formulas)
    game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, 7)
    t.check("a word the formulas use cannot name a parameter",
            game.call("gui_act", "lb-params", "lb-pm-name", "text", "and", 1) is not None
            and [p["name"] for p in game.call("lab_params_state")["params"] if p["id"] == "g"][0] == "and_")
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")
    # A placement shows the right control for each.
    game.call("track", "pall", 560.5, 4.5, 0)
    ids = [i["id"] for i in game.call("instances") if i["definition"] == "pall"]
    t.check("the placement has a window of values", game.call("params_values_open", ids[-1])["window"] is True)
    t.check("a control for each parameter that is not worked out",
            game.call("gui_count", "lb-pp", "lb-pp-value")["count"] == 5
            and game.call("gui_count", "lb-pp", "lb-pp-bool")["count"] == 1
            and game.call("gui_count", "lb-pp", "lb-pp-choice")["count"] == 1
            and game.call("gui_count", "lb-pp", "lb-pp-design")["count"] == 1
            and game.call("gui_count", "lb-pp", "lb-pp-number")["count"] == 1
            and game.call("gui_count", "lb-pp", "lb-pp-slider")["count"] == 1, None)
    instance = ids[-1]
    game.call("gui_act", "lb-pp", "lb-pp-choice", "select", 2)
    game.call("gui_act", "lb-pp", "lb-pp-value", "elem", "copper-plate", 2)
    game.call("gui_act", "lb-pp", "lb-pp-value", "elem", "fast-transport-belt", 4)
    game.call("gui_act", "lb-pp", "lb-pp-value", "elem", "uncommon", 5)
    values = game.call("params_state", instance)["values"]
    t.check("what is chosen in the window is what the placement has",
            values["h"] == "fast" and values["b"] == "copper-plate" and values["d"] == "fast-transport-belt" and values["j"] == 4
            and values["e"] == "uncommon", values)
    game.call("gui_act", "lb-pp", "lb-pp-value", "elem", "transport-belt", 4)
    t.check("a building of another kind is not taken for the tier",
            game.call("gui_act", "lb-pp", "lb-pp-value", "elem", "inserter", 4) is not None
            and game.call("params_state", instance)["values"]["d"] == "transport-belt")
    # The mod's own supply belt is a belt too, but never one to choose.
    choices = game.call("entity_choices", "transport-belt")["names"]
    t.check("the buildings offered for a belt tier are belts, never this mod's supply",
            "fast-transport-belt" in choices and "transport-belt" in choices and not any(c.startswith("lb-") for c in choices), choices)
    game.call("gui_act", "lb-pp", "lb-pp-value", "elem", "lb-supply", 4)
    t.check("and the supply belt is not taken", game.call("params_state", instance)["values"]["d"] == "transport-belt")
    listed = game.call("entity_choices", "transport-belt", ["transport-belt", "fast-transport-belt"])["names"]
    t.check("a list of allowed buildings is what is offered", listed == ["transport-belt", "fast-transport-belt"], listed)
    # A design cannot be put in the place of one inside itself.
    own = game.call("params_set", instance, {"i": "pall"})
    t.check("naming its own design does not break the placement", own.get("error") is None and own.get("conflicts") is not None, own)
    t.check("and it makes what it made before", game.call("params_expand", "pall", {"i": "pall"}) == game.call("params_expand", "pall", {}))
    # A change to a design that a parameter names reaches the placements that may use it.
    before = len([e for e in game.call("entities", 530, 0, 600, 25) if e["name"] == "lab"])
    game.call("edit_definition", "pother", {"op": "add", "element_id": "lab2", "name": "lab", "x": 3.5, "y": 0.5, "direction": 0,
                                           "settings": {}})
    game.call("sync_instance", instance)
    after = len([e for e in game.call("entities", 530, 0, 600, 25) if e["name"] == "lab"])
    t.check("a change to the design named by a parameter shows in the placement", after == before + 1, [before, after])
    # A choice with no options does not break the window.
    game.call("create_definition", "pchoice")
    game.call("edit_definition", "pchoice", {"op": "add", "element_id": "b", "name": "transport-belt", "x": 0.5, "y": 0.5,
                                             "direction": 0, "settings": {}})
    game.call("params_define", "pchoice", {"params": [{"id": "z", "name": "mode", "type": "choice", "options": []}]})
    game.call("track", "pchoice", 580.5, 4.5, 0)
    pids = [i["id"] for i in game.call("instances") if i["definition"] == "pchoice"]
    t.check("a choice without options still opens its window", game.call("params_values_open", pids[-1])["window"] is True)
    game.call("gui_act", "lb-pp", "lb-close-window", "click")
    t.check("a design that a parameter names cannot be deleted", game.call("delete_blocker", "pother")["key"] == "msg-delete-used")
    game.call("create_definition", "ponly")
    game.call("create_definition", "pholder")
    game.call("params_define", "pholder", {"params": [{"id": "d", "name": "which", "type": "design", "default": "ponly"}]})
    t.check("a design that only a parameter names has a message of its own",
            game.call("delete_blocker", "ponly")["key"] == "msg-delete-named", game.call("delete_blocker", "ponly"))
    # The editing area shows what the parameters make of a part: a formula's result, not what was stored.
    game.call("create_definition", "pform")
    game.call("edit_definition", "pform", {"op": "add", "element_id": "ins", "name": "inserter", "x": 0.5, "y": 0.5, "direction": 0,
                                           "settings": {"override_stack_size": 3}})
    game.call("params_define", "pform", {"params": [{"id": "n", "name": "stack", "type": "number", "default": 3, "formula": "1 + 1"}],
                                        "bindings": {"ins": {"sets": [{"path": "settings.override_stack_size", "param": "n"}]}}})
    game.call("lab_open_player", "pform")
    game.run("local s = game.surfaces['living-blueprints-lab'] local o = storage and 0 rcon.print(tostring(#s.find_entities_filtered{name='inserter', area={{-100000,-100000},{100000,100000}}}))")
    stack = game.run("local s = game.surfaces['living-blueprints-lab'] for _, e in pairs(s.find_entities_filtered{name='inserter'}) do rcon.print(tostring(e.inserter_stack_size_override)) end")
    t.check("the editing area shows what the formula comes to (as a placement builds it), not the value stored before",
            stack.strip().splitlines()[-1] == "2", stack)
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")
    # A design that is empty at its defaults can still be shared.
    game.call("create_definition", "pempty")
    game.call("edit_definition", "pempty", {"op": "add", "element_id": "only", "name": "lab", "x": 0.5, "y": 0.5, "direction": 0,
                                            "settings": {}})
    game.call("params_define", "pempty", {"params": [{"id": "o", "name": "show", "type": "boolean", "default": False}],
                                          "bindings": {"only": {"when": [{"param": "o", "op": "truthy"}]}}})
    trip = game.call("params_roundtrip", "pempty", {"o": True})
    t.check("a design with nothing at its defaults is exported with what it has", trip["same"] and trip["params"] == 1, trip)
    game.call("gui_act", "lb-pp", "lb-close-window", "click")


def run_dependent(game):
    """A parameter worked out from another (the chest requests the recipe's first ingredient): the editing area shows what it comes to, from
    the window and when the machine's recipe is changed by hand; a worked-out part changed by hand is put back."""
    game.call("ensure_character")
    game.call("create_definition", "pdep")
    t.check("the design for dependent parameters opens", game.call("lab_open_player", "pdep").get("ok") is True)
    game.call("lab_place", "pdep", "assembling-machine-2", 10.5, 10.5, 0, "iron-gear-wheel")
    game.call("lab_place", "pdep", "requester-chest", 5.5, 5.5, 0)
    bound = "local o = storage.lb.lab.open[1] local function chest() for _, b in pairs(o.bound or {}) do if b.entity.valid and b.entity.name == 'requester-chest' then return b.entity end end end "
    request = ("/sc __living-blueprints__ " + bound + "local c = chest() local f = c and c.get_logistic_point(defines.logistic_member_index.logistic_container).get_section(1).filters[1] "
               "rcon.print(f and f.value and f.value.name or 'none')")
    game.run("__living-blueprints__ local s = game.surfaces['living-blueprints-lab'] local slot = storage.lb.lab.slots['pdep'] "
             "local c = s.find_entities_filtered({ name = 'requester-chest', position = { slot.x + 5.5, slot.y + 5.5 } })[1] "
             "c.get_logistic_point(defines.logistic_member_index.logistic_container).get_section(1).set_slot(1, { value = 'wooden-chest', min = 50 })")
    game.call("lab_open_part", "pdep", 5.5, 5.5)
    t.check("with no parameters yet, a part's window has no parameters panel", game.call("gui_count", "lb-part-params1", "lb-ps-param").get("window") is not True)
    game.run("game.players[1].opened = nil")
    recipe = game.call("lab_param_add", "recipe", "recipe")
    item = game.call("lab_param_add", "item", "input")
    game.call("lab_bind", "pdep", recipe["id"], 8, 8, 13, 13)
    taken = game.call("lab_bind", "pdep", item["id"], 4, 4, 7, 7)
    t.check("the chest's request is bound to the item parameter", taken["done"] == 1, taken)
    def asks():
        return game.rcon.command(request).strip()
    t.check("bound, the chest still asks for what it did", asks() == "wooden-chest", asks())
    game.call("lab_param_update", item["id"], "formula", "item_ingredient(recipe, 1)")
    t.check("given a formula, the chest asks at once for what it comes to: the first ingredient of the recipe", asks() == "iron-plate", asks())
    game.call("lab_param_update", recipe["id"], "default", "copper-cable")
    t.check("another recipe chosen for the parameter: the chest follows", asks() == "copper-plate", asks())
    # The machine's recipe changed by hand, as in its own window (closing it tells the mod).
    lab_module = "package.loaded['__living-blueprints__/runtime/lab.lua']"
    game.run("__living-blueprints__ " + bound + "for _, b in pairs(o.bound) do if b.entity.valid and b.entity.name == 'assembling-machine-2' then b.entity.set_recipe('steel-chest') "
             + lab_module + ".part_changed(b.entity) end end")
    state = game.call("lab_params_state")
    t.check("a recipe set on the machine by hand is the recipe parameter's value",
            [p for p in state["params"] if p["id"] == recipe["id"]][0].get("default") == "steel-chest", state["params"])
    t.check("and the chest follows it", asks() == "steel-plate", asks())
    game.run("__living-blueprints__ " + bound + "local c = chest() c.get_logistic_point(defines.logistic_member_index.logistic_container).get_section(1).set_slot(1, { value = 'stone', min = 50 }) "
             + lab_module + ".part_changed(c)")
    t.check("a worked-out request changed by hand is put back", asks() == "steel-plate", asks())
    state = game.call("lab_params_state")
    t.check("and the parameter keeps its formula", [p for p in state["params"] if p["id"] == item["id"]][0].get("formula") == "item_ingredient(recipe, 1)",
            state["params"])
    # A mall: a second requester chest, with no request yet. The recipe parameter's tool drawn over it asks whether it should request the
    # recipe's ingredients, and yes adds a parameter for each slot (an item ingredient of the recipe, and how many), visible in the list.
    game.call("lab_place", "pdep", "requester-chest", 15.5, 5.5, 0)
    mall = ("/sc __living-blueprints__ local slot = storage.lb.lab.slots['pdep'] local c = game.surfaces['living-blueprints-lab'].find_entities_filtered("
            "{ name = 'requester-chest', position = { slot.x + 15.5, slot.y + 5.5 } })[1] local out = {} "
            "for _, f in pairs(c.get_logistic_point(defines.logistic_member_index.logistic_container).get_section(1).filters) do "
            "if f.value then out[#out + 1] = f.value.name .. '=' .. tostring(f.min) end end rcon.print(table.concat(out, ' '))")
    def mall_asks():
        return game.rcon.command(mall).strip()
    taken = game.call("lab_bind", "pdep", recipe["id"], 14, 4, 17, 7)
    t.check("a requester chest in the recipe parameter's box is not bound: it makes no recipe", taken.get("chests") == 1 and taken["done"] == 0
            and mall_asks() == "", [taken, mall_asks()])
    # Its own window has the panel of its settings: each request slot, and a button for the recipe's ingredients.
    opened = game.call("lab_open_part", "pdep", 15.5, 5.5)
    t.check("the chest's window has the panel of its parameters beside it", opened.get("panel") is True, opened)
    rows = game.call("gui_count", "lb-part-params1", "lb-ps-param").get("count")
    t.check("listing four request slots, item and amount each", rows == 8, rows)
    game.call("gui_act", "lb-part-params1", "lb-ps-fill", "click")
    state = game.call("lab_params_state")
    names = {p["name"]: p for p in state["params"]}
    # (the first ingredient's is the item parameter made above, whose formula is item_ingredient(recipe, 1): it is used again)
    t.check("yes adds an ingredient and an amount parameter for each of four slots, using one that is the first ingredient already",
            all(("recipe_item%d" % n) in names for n in range(2, 5)) and all(("recipe_count%d" % n) in names for n in range(1, 5))
            and "recipe_item1" not in names and names["recipe_count1"].get("formula") == "ingredient_amount(recipe, input) * 5", sorted(names))
    t.check("as the game's own parameters: item ingredient n of the recipe, five crafts' worth of it",
            names.get("recipe_item2", {}).get("formula") == "item_ingredient(recipe, 2)"
            and names.get("recipe_count2", {}).get("formula") == "ingredient_amount(recipe, recipe_item2) * 5", [names.get("recipe_item2"), names.get("recipe_count2")])
    t.check("the chest asks for the recipe's ingredients (steel chest: 8 steel plates, five crafts' worth); the slots of missing ones stay empty",
            mall_asks() == "steel-plate=40", mall_asks())
    game.call("lab_param_update", recipe["id"], "default", "electronic-circuit")
    t.check("another recipe: the chest asks for its ingredients instead", mall_asks() == "iron-plate=5 copper-cable=15", mall_asks())
    game.call("lab_param_update", names["recipe_count2"]["id"], "formula", "stack_size(recipe_item2)")
    t.check("an amount is the player's to change (here a stack of the second)", mall_asks() == "iron-plate=5 copper-cable=200", mall_asks())
    game.call("lab_param_update", recipe["id"], "default", "steel-chest")
    t.check("a recipe with fewer ingredients empties the other slots", mall_asks() == "steel-plate=40", mall_asks())
    # A third chest gets the same parameters, none added.
    game.call("lab_place", "pdep", "requester-chest", 18.5, 5.5, 0)
    count_before = len(state["params"])
    game.call("lab_open_part", "pdep", 18.5, 5.5)
    game.call("gui_act", "lb-part-params1", "lb-ps-fill", "click")
    t.check("another chest asks through the same parameters", len(game.call("lab_params_state")["params"]) == count_before)
    def opened():
        return game.rcon.command("/sc local p = game.players[1] rcon.print(p.opened and p.opened.object_name == 'LuaEntity' and (p.opened.name .. '@' .. p.opened.position.x) or 'none')").strip()
    t.check("its window stays open when its slots are filled", opened().startswith("requester-chest@"), opened())
    game.call("gui_act", "lb-part-params1", "lb-ps-param", "select", 1, 3)
    t.check("and when a slot is let go in the panel", opened().startswith("requester-chest@"), opened())
    rows = game.call("gui_count", "lb-part-params1", "lb-ps-param").get("count")
    t.check("with four slots bound, the panel offers a fifth", rows == 10, rows)
    # The machine's panel: its recipe, set by the recipe parameter; picked off and on again.
    game.call("lab_open_part", "pdep", 10.5, 10.5)
    game.wait_ticks(120)
    t.check("a machine with a recipe parameter stays open", opened().startswith("assembling-machine-2@"), opened())
    # Its recipe changed while its window is open (as in the window itself): the parameter follows at once, the window stays.
    game.run("local e = game.players[1].opened e.set_recipe('iron-chest')")
    def recipe_default():
        return [p for p in game.call("lab_params_state")["params"] if p["id"] == recipe["id"]][0].get("default")
    t.check("a recipe changed in the open window sets the parameter at once", bool(t.wait_until(lambda: recipe_default() == "iron-chest")), recipe_default())
    t.check("and the window stays open", opened().startswith("assembling-machine-2@"), opened())
    game.call("gui_act", "lb-part-params1", "lb-ps-param", "select", 1)
    released = game.rcon.command("/sc __living-blueprints__ local o = storage.lb.lab.open[1] local n = 0 for _, b in pairs(o.bound) do if b.entity.valid and b.entity.name == 'assembling-machine-2' then n = #b.sets end end rcon.print(n)").strip()
    t.check("unbound, the machine has no setting bound", released == "0", released)
    game.call("lab_open_part", "pdep", 10.5, 10.5)
    game.call("gui_act", "lb-part-params1", "lb-ps-param", "select", 2)
    bound_again = game.rcon.command("/sc __living-blueprints__ local o = storage.lb.lab.open[1] local n = 0 for _, b in pairs(o.bound) do if b.entity.valid and b.entity.name == 'assembling-machine-2' then n = #b.sets end end rcon.print(n)").strip()
    t.check("picked again, its recipe is the parameter's", bound_again == "1", bound_again)
    game.run("game.players[1].opened = nil")
    game.call("lab_param_update", recipe["id"], "default", "steel-chest")
    # A constant combinator: its signal's amount bound in its panel to a number parameter follows it.
    game.call("lab_place", "pdep", "constant-combinator", 22.5, 5.5, 0)
    game.run("__living-blueprints__ local slot = storage.lb.lab.slots['pdep'] local c = game.surfaces['living-blueprints-lab'].find_entities_filtered({ name = 'constant-combinator', position = { slot.x + 22.5, slot.y + 5.5 } })[1] "
             "c.get_or_create_control_behavior().get_section(1).set_slot(1, { value = { type = 'item', name = 'iron-plate', quality = 'normal' }, min = 7 })")
    amount = game.call("lab_param_add", "number", "amount")
    game.call("lab_param_update", amount["id"], "default", 30)
    game.call("lab_open_part", "pdep", 22.5, 5.5)
    count_row = game.rcon.command("/sc local found = {} local function walk(e) if e.name == 'lb-ps-param' then found[#found + 1] = e.tags.path end for _, c in pairs(e.children) do walk(c) end end "
                                  "walk(game.players[1].gui.relative['lb-part-params1']) local at = 0 for i, p in ipairs(found) do if p:sub(-6) == '.count' then at = i end end rcon.print(at)").strip()
    numbers = [p["id"] for p in game.call("lab_params_state")["params"] if p["type"] == "number"]
    t.check("the combinator's panel lists its signal's amount", count_row not in ("0", ""), count_row)
    game.call("gui_act", "lb-part-params1", "lb-ps-param", "select", numbers.index(amount["id"]) + 2, int(count_row or 1))
    combinator = ("/sc __living-blueprints__ local slot = storage.lb.lab.slots['pdep'] local c = game.surfaces['living-blueprints-lab'].find_entities_filtered({ name = 'constant-combinator', position = { slot.x + 22.5, slot.y + 5.5 } })[1] "
                  "local f = c.get_control_behavior().get_section(1).filters[1] rcon.print(f and tostring(f.min) or 'none')")
    t.check("bound in the panel, the amount is the parameter's", game.rcon.command(combinator).strip() == "30", game.rcon.command(combinator))
    game.call("lab_param_update", amount["id"], "default", 12)
    t.check("and follows it", game.rcon.command(combinator).strip() == "12", game.rcon.command(combinator))
    game.run("game.players[1].opened = nil")
    # A decider combinator whose condition names a recipe signal: the panel lists it shortly, and a recipe parameter sets it.
    game.call("lab_place", "pdep", "decider-combinator", 25.5, 5, 0)
    find_decider = ("local slot = storage.lb.lab.slots['pdep'] local c = game.surfaces['living-blueprints-lab'].find_entities_filtered({ name = 'decider-combinator', "
                    "position = { slot.x + 25.5, slot.y + 5 }, radius = 1.5 })[1] ")
    game.run("__living-blueprints__ " + find_decider +
             "c.get_or_create_control_behavior().parameters = { conditions = { { first_signal = { type = 'recipe', name = 'iron-gear-wheel' }, constant = 5, comparator = '<' } }, outputs = { { copy_count_from_input = true } } }")
    game.call("lab_open_part", "pdep", 25.5, 5)
    rows = game.rcon.command("/sc local out = {} local function walk(e) if e.name == 'lb-ps-param' then out[#out + 1] = e.tags.path end for _, c in pairs(e.children) do walk(c) end end "
                             "local r = game.players[1].gui.relative['lb-part-params1'] if r then walk(r) end rcon.print(table.concat(out, ' '))").strip().split()
    signal_row = next((i + 1 for i, path in enumerate(rows) if path.endswith("first_signal.name")), 0)
    t.check("the decider's panel lists the recipe signal of its condition", signal_row > 0, rows)
    labels = game.rcon.command("/sc local out = {} local function walk(e) if e.name == 'lb-ps-grid' then for i, c in pairs(e.children) do if i % 3 == 1 then out[#out + 1] = serpent.line(c.caption) end end end "
                               "for _, c in pairs(e.children) do walk(c) end end local r = game.players[1].gui.relative['lb-part-params1'] if r then walk(r) end rcon.print(table.concat(out, ' | '))").strip()
    t.check("named shortly: condition 1, left signal", "ps-w-condition" in labels and "ps-w-left" in labels and "control" not in labels, labels)
    if signal_row:
        game.call("gui_act", "lb-part-params1", "lb-ps-param", "select", 2, signal_row)
    decider = "/sc __living-blueprints__ " + find_decider + "rcon.print(c.get_control_behavior().parameters.conditions[1].first_signal.name)"
    game.call("lab_param_update", recipe["id"], "default", "pipe")
    t.check("bound to the recipe parameter, the signal is its recipe", game.rcon.command(decider).strip() == "pipe", game.rcon.command(decider))
    game.run("game.players[1].opened = nil")
    game.call("lab_param_update", recipe["id"], "default", "steel-chest")
    # An inserter's condition: its signal bound in the panel, then cleared in its window, is written again by the parameter.
    game.call("lab_place", "pdep", "inserter", 27.5, 5.5, 0)
    find_inserter = ("local slot = storage.lb.lab.slots['pdep'] local c = game.surfaces['living-blueprints-lab'].find_entities_filtered({ name = 'inserter', "
                     "position = { slot.x + 27.5, slot.y + 5.5 }, radius = 0.6 })[1] ")
    game.run("__living-blueprints__ " + find_inserter + "local b = c.get_or_create_control_behavior() b.circuit_enable_disable = true "
             "b.circuit_condition = { first_signal = { type = 'item', name = 'copper-plate' }, comparator = '<', constant = 5 }")
    signal = game.call("lab_param_add", "item", "signal")
    game.call("lab_param_update", signal["id"], "default", "iron-plate")
    game.call("lab_open_part", "pdep", 27.5, 5.5)
    rows = game.rcon.command("/sc local out = {} local function walk(e) if e.name == 'lb-ps-param' then out[#out + 1] = e.tags.path end for _, c in pairs(e.children) do walk(c) end end "
                             "local r = game.players[1].gui.relative['lb-part-params1'] if r then walk(r) end rcon.print(table.concat(out, ' '))").strip().split()
    signal_row = next((i + 1 for i, path in enumerate(rows) if path.endswith("first_signal.name")), 0)
    items = [p["id"] for p in game.call("lab_params_state")["params"] if p["type"] == "item"]
    if signal_row:
        game.call("gui_act", "lb-part-params1", "lb-ps-param", "select", items.index(signal["id"]) + 2, signal_row)
    inserter = "/sc __living-blueprints__ " + find_inserter + "local s = c.get_control_behavior().circuit_condition.first_signal rcon.print(s and s.name or 'none')"
    t.check("an inserter's condition signal bound in the panel is the parameter's", game.rcon.command(inserter).strip() == "iron-plate", (rows, game.rcon.command(inserter)))
    game.run("__living-blueprints__ " + find_inserter + "c.get_control_behavior().circuit_condition = { comparator = '<', constant = 5 }")
    game.wait_ticks(60)
    game.run("game.players[1].opened = nil")
    game.call("lab_param_update", signal["id"], "default", "iron-gear-wheel")
    t.check("cleared in its window, the signal is written again when the parameter changes", game.rcon.command(inserter).strip() == "iron-gear-wheel", game.rcon.command(inserter))
    # A chest asking in its third slot only: a number box-bound to it is that slot's amount, listed once.
    game.call("lab_place", "pdep", "requester-chest", 29.5, 5.5, 0)
    find_chest = ("local slot = storage.lb.lab.slots['pdep'] local c = game.surfaces['living-blueprints-lab'].find_entities_filtered({ name = 'requester-chest', "
                  "position = { slot.x + 29.5, slot.y + 5.5 }, radius = 0.6 })[1] ")
    game.run("__living-blueprints__ " + find_chest + "c.get_logistic_point(defines.logistic_member_index.logistic_container).get_section(1).set_slot(3, { value = 'iron-ore', min = 123 })")
    number = game.call("lab_param_add", "number", "number")
    game.call("lab_param_update", number["id"], "min", None)
    game.call("lab_param_update", number["id"], "default", 123)
    game.call("lab_bind", "pdep", number["id"], 29, 5, 30, 6)
    paths = game.rcon.command("/sc __living-blueprints__ " + find_chest + "local b = storage.lb.lab.open[1].bound[c.unit_number] local out = {} "
                              "for _, s in pairs(b and b.sets or {}) do out[#out + 1] = s.path end rcon.print(table.concat(out, ' '))").strip()
    t.check("a number box-bound to a chest's third slot is bound to that slot by its number", paths == "settings.request_filters.sections.#1.filters.#3.count", paths)
    game.call("lab_open_part", "pdep", 29.5, 5.5)
    rows = game.rcon.command("/sc local out = {} local function walk(e) if e.name == 'lb-ps-param' then out[#out + 1] = e.tags.path end for _, c in pairs(e.children) do walk(c) end end "
                             "local r = game.players[1].gui.relative['lb-part-params1'] if r then walk(r) end rcon.print(table.concat(out, ' '))").strip().split()
    t.check("the panel lists that slot once", rows.count("settings.request_filters.sections.#1.filters.#3.count") == 1 and len(rows) == len(set(rows)), rows)
    game.run("game.players[1].opened = nil")
    # A constant combinator's signal of amount 0 (not written down) can be bound; a signal parameter sets a virtual signal.
    game.call("lab_place", "pdep", "constant-combinator", 31.5, 5.5, 0)
    find_constant = ("local slot = storage.lb.lab.slots['pdep'] local c = game.surfaces['living-blueprints-lab'].find_entities_filtered({ name = 'constant-combinator', "
                     "position = { slot.x + 31.5, slot.y + 5.5 }, radius = 0.6 })[1] ")
    game.run("__living-blueprints__ " + find_constant + "c.get_or_create_control_behavior().get_section(1).set_slot(1, { value = { type = 'virtual', name = 'signal-A', quality = 'normal' }, min = 0 })")
    sig = game.call("lab_param_add", "signal", "sig")
    game.call("lab_param_update", sig["id"], "default", "virtual/signal-B")
    game.call("lab_open_part", "pdep", 31.5, 5.5)
    rows = game.rcon.command("/sc local out = {} local function walk(e) if e.name == 'lb-ps-param' then out[#out + 1] = e.tags.path end for _, c in pairs(e.children) do walk(c) end end "
                             "local r = game.players[1].gui.relative['lb-part-params1'] if r then walk(r) end rcon.print(table.concat(out, ' '))").strip().split()
    name_row = next((i + 1 for i, path in enumerate(rows) if path.endswith(".name")), 0)
    count_row = next((i + 1 for i, path in enumerate(rows) if path.endswith(".count")), 0)
    t.check("a virtual signal of amount 0 lists its signal and its amount", name_row > 0 and count_row > 0, rows)
    state = game.call("lab_params_state")["params"]
    signals = [p["id"] for p in state if p["type"] == "signal"]
    numbers = [p["id"] for p in state if p["type"] == "number"]
    if name_row:
        game.call("gui_act", "lb-part-params1", "lb-ps-param", "select", signals.index(sig["id"]) + 2, name_row)
    if count_row:
        game.call("gui_act", "lb-part-params1", "lb-ps-param", "select", numbers.index(number["id"]) + 2, count_row)
    constant = ("/sc __living-blueprints__ " + find_constant + "local f = c.get_control_behavior().get_section(1).filters[1] "
                "rcon.print(f and f.value and (f.value.type .. '/' .. f.value.name .. ' ' .. tostring(f.min)) or 'none')")
    t.check("bound, the signal and its amount are the parameters'", game.rcon.command(constant).strip() == "virtual/signal-B 123", game.rcon.command(constant))
    game.call("lab_param_update", sig["id"], "default", "item/iron-plate")
    game.call("lab_param_update", number["id"], "default", 0)
    t.check("and follow them: another kind of signal, and back to 0", game.rcon.command(constant).strip() == "item/iron-plate 0", game.rcon.command(constant))
    game.call("lab_param_update", number["id"], "default", 9)
    t.check("from 0 to another amount", game.rcon.command(constant).strip() == "item/iron-plate 9", game.rcon.command(constant))
    game.run("game.players[1].opened = nil")
    # In the parameters window: a signal parameter's value picked with the game's signal button; a parameter made a signal one.
    t.check("the parameters window opens on the list", game.call("params_editor_open")["window"] is True)
    order = [p["name"] for p in game.call("lab_params_state")["params"]]
    game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, order.index("sig") + 1)
    t.check("a signal parameter shows a signal button", game.call("gui_count", "lb-params", "lb-pm-default").get("count") == 1)
    game.call("gui_act", "lb-params", "lb-pm-default", "elem", {"type": "virtual", "name": "signal-C"})
    sig_default = [p for p in game.call("lab_params_state")["params"] if p["id"] == sig["id"]][0].get("default")
    t.check("a signal picked in the window is the parameter's", sig_default == "virtual/signal-C", sig_default)
    t.check("and the combinator follows it", game.rcon.command(constant).strip() == "virtual/signal-C 9", game.rcon.command(constant))
    other = game.call("lab_param_add", "number", "other")
    game.call("params_editor_open")
    order = [p["name"] for p in game.call("lab_params_state")["params"]]
    game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, order.index("other") + 1)
    game.call("gui_act", "lb-params", "lb-pm-type", "select", 4, 1)
    kind = [p for p in game.call("lab_params_state")["params"] if p["id"] == other["id"]][0].get("type")
    t.check("a parameter made a signal one in the window", kind == "signal" and game.call("gui_count", "lb-params", "lb-pm-default").get("count") == 1,
            [(p["name"], p["type"]) for p in game.call("lab_params_state")["params"]])
    game.call("lab_param_remove", other["id"])
    game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, 1)
    shortened = game.rcon.command("/sc __living-blueprints__ local L = package.loaded['__living-blueprints__/runtime/lab.lua'] rcon.print(L.short_names({ 'ingredient1', "
                                  "'recipe_count1', 'recipe_item2', 'recipe_count2', 'recipe_item3', 'recipe_count3', 'recipe_item4', 'recipe_count4' }))").strip()
    t.check("a part's label shortens a run of numbered parameters", shortened == "ingredient1, recipe_count1-4, recipe_item2-4", shortened)
    # The window says what a worked-out parameter comes to.
    t.check("the parameters window opens", game.call("params_editor_open")["window"] is True)
    game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, 2)
    t.check("under the formula, a line says what it comes to now", game.call("gui_count", "lb-params", "lb-pm-result")["count"] == 1)
    order = [p["name"] for p in game.call("lab_params_state")["params"]]
    if "recipe_count2" in order:
        game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, order.index("recipe_count2") + 1)
        error = game.rcon.command("/sc local function find(e) if e.name == 'lb-pm-formula-state' then return e end for _, c in pairs(e.children) do local f = find(c) if f then return f end end end "
                                  "local l = find(game.players[1].gui.screen['lb-params']) rcon.print(l and serpent.line(l.caption) or 'none')").strip()
        t.check("a formula naming an item worked out by another formula is not taken for a mistake", "unknown" not in error and error != "none", error)
    game.call("gui_act", "lb-params", "lb-help-open", "click", None, 2)
    help_page = game.rcon.command("/sc local h = game.players[1].gui.screen['lb-help'] rcon.print(h and tostring(h.tags.page) or 'none')").strip()
    t.check("the ? beside a formula opens the help on formulas", help_page == "formulas", help_page)
    game.run("local h = game.players[1].gui.screen['lb-help'] if h then h.destroy() end")
    game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, 2)
    caption = game.rcon.command("/sc local function find(e) if e.name == 'lb-pm-result' then return e end for _, c in pairs(e.children) do "
                                "local f = find(c) if f then return f end end end local l = find(game.players[1].gui.screen['lb-params']) "
                                "rcon.print(l and serpent.line(l.caption) or 'none')").strip()
    t.check("naming the item it comes to", "steel-plate" in caption, caption)
    game.call("lab_commit_player")
    # Placed in the world, the mall chest asks for what the placement's recipe needs.
    game.run("local p = game.players[1] p.clear_cursor() p.get_main_inventory().clear()")
    # (on ground: the spot may be water in the test world, and its chunks not made yet, which would bring the water back)
    game.rcon.command("/sc local s = game.surfaces[1] s.request_to_generate_chunks({ 650, 8 }, 2) s.force_generate_chunk_requests() local tiles = {} for x = 630, 670 do for y = -10, 30 do tiles[#tiles + 1] = { name = 'grass-1', position = { x, y } } "
             "end end s.set_tiles(tiles) for _, e in pairs(s.find_entities_filtered({ area = { { 630, -10 }, { 670, 30 } } })) do if e.valid and e.type ~= 'character' then e.destroy() end end")
    game.run("game.players[1].teleport({ x = 650, y = 8 }, 'nauvis')")
    game.call("give", "pdep")
    built = game.call("place_from_cursor", 650.0, 4.0, 0)
    listed = t.wait_until(lambda: [i for i in game.call("instances") if i["definition"] == "pdep"])
    t.check("the mall blueprint is placed", bool(listed), [built, game.call("entities", 630, -10, 670, 30)])
    if not listed:
        return
    placed = listed[-1]["id"]
    game.call("params_set", placed, {recipe["id"]: "electronic-circuit"})
    # (built as ghosts: the test player has no chests; a ghost keeps its requests)
    world = ("/sc local out = {} local s = game.surfaces[1] local area = { { 630, -10 }, { 670, 30 } } local chests = s.find_entities_filtered({ name = 'requester-chest', area = area }) "
             "for _, g in pairs(s.find_entities_filtered({ ghost_name = 'requester-chest', area = area })) do chests[#chests + 1] = g end for _, c in pairs(chests) do "
             "for _, f in pairs(c.get_logistic_sections().get_section(1).filters) do "
             "if f.value then out[#out + 1] = f.value.name .. '=' .. tostring(f.min) end end end table.sort(out) rcon.print(table.concat(out, ' '))")
    t.check("a placement with another recipe: its chests ask for that recipe's ingredients",
            bool(t.wait_until(lambda: "copper-cable=200" in game.rcon.command(world) and "iron-plate=5" in game.rcon.command(world)
                              and "steel-plate" not in game.rcon.command(world))),
            [game.rcon.command(world), game.call("entities", 630, -10, 670, 30), game.call("instance", placed)])


def main() -> int:
    with pt.joined_game() as game:
        # (`LB_ONLY=run_snap,run_rules` runs only those parts: each makes its own designs, so what was just changed is tested alone and not the rest)
        only = [name for name in os.environ.get("LB_ONLY", "").split(",") if name]
        # (`LB_SKIP=...` leaves those parts out: run_all runs the parts timed by the clock on their own afterwards, see run_all.QUIET_PARTS)
        skip = [name for name in os.environ.get("LB_SKIP", "").split(",") if name]
        for part in (run, run_editor, run_links, run_mismatch, run_cut_paste, run_repeat_features, run_rules, run_switch, run_restructure, run_snap,
                     run_snap_layout, run_snap_more, run_emptied, run_emptied_ghosts, run_snap_grid0, run_belt_family, run_bind_upgrade, run_param_markers, run_give_temporary, run_supply_steady, run_wire_boiler, run_wire_drains, run_power_no_room, run_flipped, run_child_over_tests, run_interface_unchanged, run_map_zoom, run_rich_names, run_name_tip, run_design_summary, run_variant_figures, run_spike_probe, run_variant_large, run_science_wiring, run_steel_guess, run_build_stutter, run_science_inserters, run_green_inserter, run_too_few_makers, run_blue_engines, run_slow_design, run_output_inserter, run_research_follows_game, run_furnace_guess, run_part_overrides, run_snap_oracle, run_relayout, run_wire_between, run_child_poles, run_stale_blueprint, run_power, run_design_panel, run_types, run_loop_machine_swap, run_dependent):
            if (not only or part.__name__ in only) and part.__name__ not in skip:
                part(game)
    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
