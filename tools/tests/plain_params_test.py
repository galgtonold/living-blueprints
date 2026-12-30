"""The game's own parameters of a plain blueprint become the blueprint's: placed in the world, imported, and pasted into the editor.

Usage: python tools/tests/plain_params_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import base64
import json
import sys
import zlib

import integration_test as t
import player_test as pt

X, Y = 2820, -900


def text_of(recipe, wants, amount, parameters=None) -> str:
    """A mall cell: a machine, an inserter that picks its product, a chest asking for two ingredients."""
    filters = [{"index": i + 1, "name": name, "quality": "normal", "comparator": "=", "count": amount} for i, name in enumerate(wants) if name]
    if parameters is None:
        # (what the game adds to a request it builds)
        for entry in filters:
            entry["import_from"] = "nauvis"
    blueprint = {"item": "blueprint", "label": "Mall cell", "version": 562954248388608, "icons": [{"index": 1, "signal": {"name": "iron-chest"}}],
                 "entities": [
                     {"entity_number": 1, "name": "assembling-machine-2", "position": {"x": 1.5, "y": 1.5}, "recipe": recipe},
                     {"entity_number": 2, "name": "fast-inserter", "position": {"x": 3.5, "y": 1.5}, "direction": 4, "use_filters": True,
                      "filters": [{"index": 1, "name": recipe, "quality": "normal", "comparator": "="}]},
                     {"entity_number": 3, "name": "requester-chest", "position": {"x": 4.5, "y": 0.5},
                      "request_filters": {"sections": [{"index": 1, "filters": filters}]}}]}
    if parameters:
        blueprint["parameters"] = parameters
    return "0" + base64.b64encode(zlib.compress(json.dumps({"blueprint": blueprint}).encode(), 9)).decode()


RAW = text_of("parameter-0", ["parameter-1", "parameter-2"], 200, [
    {"type": "id", "id": "parameter-0", "name": "Product"},
    {"type": "id", "id": "parameter-1", "name": "First", "ingredient-of": "parameter-0"},
    {"type": "id", "id": "parameter-2", "name": "Second", "ingredient-of": "parameter-0"},
    {"type": "number", "number": "2", "name": "Crafts", "variable": "n"},
    {"type": "number", "number": "200", "name": "Amount", "formula": "n*100", "dependent": True}])
PIPE = text_of("pipe", ["iron-plate", None], 300)
BURNER = text_of("burner-inserter", ["iron-plate", "iron-gear-wheel"], 500)


def design(game, definition_id) -> dict:
    return json.loads(game.run("__living-blueprints__ local d = storage.lb.definitions[%s] rcon.print(helpers.table_to_json({params = d.params "
                               "or false, bindings = d.bindings or false, elements = d.elements}))" % json.dumps(definition_id)).strip())


def params_of(game, definition_id) -> list:
    return [(p["name"], p["type"], p.get("default"), p.get("formula")) for p in design(game, definition_id)["params"] or []]


def standing(game, x, y) -> list:
    """What stands around a spot: the recipe, the inserter's filter and the requests."""
    return json.loads(game.run(
        "local out = {} for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{area = {{%d, %d}, {%d, %d}}, force = 'player'}) do "
        "local ok, name = pcall(function() local r = g.get_recipe() return r and r.name or 'none' end) if ok then out[#out + 1] = name end "
        "if (g.type == 'entity-ghost' and g.ghost_type or g.type) == 'inserter' then local f = g.get_filter(1) "
        "out[#out + 1] = 'filter ' .. (f and (type(f.name) == 'string' and f.name or f.name.name) or 'none') end "
        "if (g.type == 'entity-ghost' and g.ghost_name or g.name) == 'requester-chest' then for _, s in pairs(g.get_logistic_sections().sections) do "
        "for _, f in pairs(s.filters) do if f.value then out[#out + 1] = f.value.name .. ' ' .. f.min end end end end end "
        "table.sort(out) rcon.print(helpers.table_to_json(out))" % (x - 6, y - 6, x + 6, y + 6)).strip())


def main() -> int:
    with pt.joined_game() as game:
        game.call("ensure_character")
        if game.call("lab_state")["open"]:
            game.call("discard_player")
            t.wait_until(lambda: not game.call("lab_state")["open"], 10)
        game.run("game.players[1].teleport({x=%d, y=%d})" % (X + 15, Y + 14))
        game.call("clear_area", X - 10, Y - 10, X + 60, Y + 30)
        game.run("local tiles = {} for x = %d, %d do for y = %d, %d do tiles[#tiles + 1] = {name = 'grass-1', position = {x, y}} end end "
                 "game.surfaces.nauvis.set_tiles(tiles)" % (X - 10, X + 60, Y - 10, Y + 30))

        # ---- placed in the world
        before = len(game.call("instances"))
        game.call("place_chosen", RAW, PIPE, X, Y)
        t.wait_until(lambda: len(game.call("instances")) == before + 1, 8)
        made = game.call("instances")
        t.check("a plain blueprint with parameters becomes a blueprint", len(made) == before + 1, made)
        first = made[-1]
        have = params_of(game, first["definition"])
        t.check("it has the game's parameters, with what was chosen as their defaults", have == [
            ("Product", "recipe", "pipe", None), ("Product_item", "item", "pipe", "item_product(Product, 1)"),
            ("First", "item", "iron-plate", "ingredient(Product, 1)"), ("Second", "item", None, "ingredient(Product, 2)"),
            ("Crafts", "number", 3, None), ("Amount", "number", 300, "Crafts*100")], have)
        t.check("what was built is left as it is", standing(game, X, Y) == ["filter pipe", "iron-plate 300", "pipe"], standing(game, X, Y))

        game.call("place_chosen", RAW, BURNER, X + 15, Y)
        t.wait_until(lambda: len(game.call("instances")) == before + 2, 8)
        made = game.call("instances")
        second = made[-1]
        t.check("placed again with other choices, it is another placement of the same blueprint",
                len(made) == before + 2 and second["definition"] == first["definition"], (first, second))
        values = json.loads(game.run("__living-blueprints__ rcon.print(helpers.table_to_json(storage.lb.instances[%s].params or {}))"
                                     % json.dumps(second["id"])).strip())
        t.check("with its own values", values == {"p1": "burner-inserter", "p5": 5}, values)
        burner = ["burner-inserter", "filter burner-inserter", "iron-gear-wheel 500", "iron-plate 500"]
        t.check("and what was built there is left as it is", standing(game, X + 15, Y) == burner, standing(game, X + 15, Y))

        game.call("params_set", first["id"], {"p1": "burner-inserter", "p5": 1})
        want = ["burner-inserter", "filter burner-inserter", "iron-gear-wheel 100", "iron-plate 100"]
        t.wait_until(lambda: standing(game, X, Y) == want, 8)
        t.check("another recipe chosen for the first placement changes its machine, filter and requests", standing(game, X, Y) == want,
                standing(game, X, Y))

        game.call("place_chosen", RAW, PIPE, X + 30, Y, 4)
        t.wait_until(lambda: len(game.call("instances")) == before + 3, 8)
        turned = game.call("instances")[-1]
        t.check("placed turned, it has its parameters too", params_of(game, turned["definition"]) == have and len(have) == 6, params_of(game, turned["definition"]))

        # ---- imported
        report = game.call("import_text", RAW)
        imported = report["ids"][0]
        got = design(game, imported)
        t.check("imported, the parameters are there and those not chosen are empty",
                [(p["name"], p.get("default")) for p in got["params"]]
                == [("Product", None), ("Product_item", None), ("First", None), ("Second", None), ("Crafts", 2), ("Amount", 200)], got["params"])
        t.check("no stand-in of the game's is left in it", "parameter-" not in json.dumps(got["elements"]), got["elements"])
        filled = json.dumps(game.call("params_expand", imported, {"p1": "burner-inserter"}, True))
        t.check("a value chosen fills the machine and the requests", filled.count("burner-inserter") >= 2 and "iron-gear-wheel" in filled, filled)
        game.call("lab_open_player", imported)
        t.wait_until(lambda: game.call("lab_state")["open"], 20)
        game.call("lab_param_update", "p1", "default", "burner-inserter")
        game.wait_ticks(30)
        game.call("lab_commit_player")
        t.wait_until(lambda: not game.call("lab_state")["open"], 20)
        saved = json.dumps(design(game, imported)["elements"])
        t.check("a default chosen in the editor is in the parts it saves", '"recipe": "burner-inserter"' in saved and "iron-gear-wheel" in saved, saved)
        t.check("and every part stays bound", len(design(game, imported)["bindings"]) == 3, design(game, imported)["bindings"])

        # ---- pasted into the editor
        host = game.call("import_text", text_of("pipe", ["coal", None], 7))["ids"][0]
        game.call("lab_open_player", host)
        t.wait_until(lambda: game.call("lab_state")["open"], 20)
        at = json.loads(game.run("rcon.print(helpers.table_to_json(game.players[1].position))").strip())
        links = len(game.call("pending_link_ids"))
        game.call("place_chosen", RAW, BURNER, int(at["x"]) + 12, int(at["y"]) + 12)
        t.wait_until(lambda: len(game.call("pending_link_ids")) == links + 1, 8)
        t.check("pasted into the editor it goes inside the open blueprint", len(game.call("pending_link_ids")) == links + 1)
        game.call("lab_commit_player")
        t.wait_until(lambda: not game.call("lab_state")["open"], 20)
        inside = game.call("links", host)
        t.check("as the blueprint made of it before, with the values chosen here", first["definition"] in json.dumps(inside)
                and "burner-inserter" in json.dumps(inside), inside)
        parts = json.dumps(game.call("params_expand", host, {}, True))
        t.check("so that its machine makes what was chosen", '"burner-inserter"' in parts, parts)
        game.run("game.players[1].clear_cursor()")
    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
