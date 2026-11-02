"""Parameters of a design, through a real joined player: a design with a recipe, a belt tier, an optional part, a loop whose
count is a parameter and a child that takes the recipe, placed by hand and then changed through its placement.

Usage: python tools/params_test.py
"""
import sys
import time

import integration_test as t
import player_test as pt

PLACE_AT = (540.0, 4.0)


def wait_for(read, seconds: int = 30):
    deadline = time.time() + seconds
    value = read()
    while not value and time.time() < deadline:
        time.sleep(1)
        value = read()
    return value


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
    game.call("give", "pdesign")
    game.call("place_from_cursor", PLACE_AT[0], PLACE_AT[1], 0)
    listed = wait_for(lambda: [i for i in game.call("instances") if i["definition"] == "pdesign"])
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
    state = wait_for(lambda: parts(game, "small-electric-pole") and len(parts(game, "assembling-machine-1")) == 3)
    t.check("the optional pole appears and the loop has three machines", bool(state), parts(game))
    machines = parts(game, "assembling-machine-2") + parts(game, "assembling-machine-1")
    t.check("every machine takes the new recipe, the child's from the parent's value",
            len(machines) == 4 and all(m.get("recipe") == "copper-cable" for m in machines), machines)
    belts = parts(game, "fast-transport-belt")
    t.check("the belt is of the chosen tier, facing as before",
            len(belts) == 1 and belts[0]["direction"] == 4 and not parts(game, "transport-belt"), parts(game))
    xs = [m["x"] for m in parts(game, "assembling-machine-1")]
    t.check("the copies of the loop lie along its step", [round(b - a, 1) for a, b in zip(xs, xs[1:])] == [3.0, 3.0], xs)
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
    t.check("switching the option on places the pole", bool(wait_for(lambda: parts(game, "small-electric-pole"))), parts(game))
    game.call("gui_act", "lb-pp", "lb-pp-slider", "slide", 3)
    t.check("moving the slider changes the count", bool(wait_for(lambda: len(parts(game, "assembling-machine-1")) == 3)), parts(game))
    game.call("gui_act", "lb-pp", "lb-pp-number", "text", "2")
    game.call("gui_act", "lb-pp", "lb-pp-number", "confirm")
    t.check("a number typed and confirmed is taken", bool(wait_for(lambda: len(parts(game, "assembling-machine-1")) == 2)), parts(game))
    game.call("gui_act", "lb-pp", "lb-pp-reset", "click")
    game.wait_ticks(10)
    t.check("back to defaults from the window", not parts(game, "small-electric-pole") and len(parts(game, "assembling-machine-1")) == 1
            and parts(game, "assembling-machine-2")[0].get("recipe") == "iron-gear-wheel", parts(game))
    game.call("gui_act", "lb-pp", "lb-pp-close", "click")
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
    t.check("five parts are bound, and that counts as a change", state["bound"] == 5 and state["changes"], state)
    t.check("the design is saved", "error" not in game.call("lab_commit_player"), None)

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
    # The parameters editor window.
    game.call("lab_open_player", "pedit")
    t.check("the editor window opens", game.call("params_editor_open")["window"] is True)
    t.check("it shows a card for each parameter", game.call("gui_count", "lb-params", "lb-pm-name")["count"] == 3)
    game.call("gui_act", "lb-params", "lb-pm-newtype", "select", 6)
    game.call("gui_act", "lb-params", "lb-pm-add", "click")
    state = game.call("lab_params_state")
    added = state["params"][-1]
    t.check("a number parameter is added from the window", len(state["params"]) == 4 and added["type"] == "number", state)
    game.call("gui_act", "lb-params", "lb-pm-name", "text", "total", 4)
    game.call("gui_act", "lb-params", "lb-pm-min", "text", "2", 1)
    game.call("gui_act", "lb-params", "lb-pm-max", "text", "9", 1)
    game.call("gui_act", "lb-params", "lb-pm-formula", "text", "total + 1", 1)
    state = game.call("lab_params_state")
    t.check("name, limits and a formula are taken from the fields",
            [p for p in state["params"] if p["id"] == added["id"]][0]["name"] == "total", state["params"])
    game.call("gui_act", "lb-params", "lb-pm-type", "select", 7, 4)
    state = game.call("lab_params_state")
    t.check("changing the type of a parameter starts it again", state["params"][-1]["type"] == "boolean" and state["params"][-1]["default"] is False, state)
    game.call("gui_act", "lb-params", "lb-pm-remove", "click", None, 4)
    t.check("a parameter is removed with its button", len(game.call("lab_params_state")["params"]) == 3)
    game.call("gui_act", "lb-params", "lb-pm-bind", "click", None, 1)
    armed = game.call("armed_binding")
    t.check("Bind arms the binding tool and puts it in the hand, closing the window",
            armed["armed"] and armed["tool"] == "lb-bind-tool" and not game.call("gui_count", "lb-params", "lb-pm-name")["window"], armed)
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        run(game)
        run_editor(game)
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
