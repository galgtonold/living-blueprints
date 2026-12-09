"""Starts a sample game to play and review by hand.

Starts the headless server with a sample world (a design "gear-cell" with two tracked copies),
then a windowed client that joins it. Both keep running after this script ends, so you can play.
Stop them with the pid files in .itest/ (server.pid and gui.pid), or taskkill.

The built world is saved to .itest/fixtures/sample.zip, and the next start loads that instead of
building it again (the world is rebuilt when this file's build code changed). It is also the world
the Windows Sandbox loads (see `--sandbox`).

Usage: python tools/demo_game.py              start the sample game, from the saved world when there is one
       python tools/demo_game.py --rebuild    build the world again
       python tools/demo_game.py --sandbox    also copy the saved world to tools/sandbox/saves/sample.zip
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import hashlib
import inspect
import pathlib
import shutil
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

COPIES = [(24.0, 24.0), (40.0, 24.0)]


def build_sample(game: t.Game) -> None:
    game.run("game.players[1].teleport({x=24, y=20})")
    game.call("clear_area", 0, 0, 60, 60)
    game.call("place", "transport-belt", 0.5, 0.5, 4)
    game.call("place", "inserter", 3.5, 5.5, 4)
    game.call("place", "assembling-machine-1", 6.5, 5.5, 0, "iron-gear-wheel")
    game.call("capture", "gear-cell", 0, 0, 10, 10)
    game.call("clear_area", 0, 0, 60, 60)

    for anchor_x, anchor_y in COPIES:
        game.call("give", "gear-cell")
        game.call("place_from_cursor", anchor_x, anchor_y, 0)
        time.sleep(3)
    parametric_sample(game)
    for command in showroom_commands():
        game.run(command)
    game.run("game.players[1].teleport({x=24, y=20})")


def parametric_sample(game: t.Game) -> None:
    """A design with parameters: a machine whose recipe and belt tier are chosen, an optional pole, and a row of furnaces
    (their kind and their number chosen too), placed once with its defaults."""
    game.call("clear_area", 0, 38, 60, 60)
    game.call("place", "stone-furnace", 12.0, 44.0, 0)
    game.call("capture", "furnace-cell", 11, 43, 13, 45)
    furnace = game.call("definition", "furnace-cell")["elements"][0]["id"]
    game.call("clear_area", 0, 38, 60, 60)
    game.call("params_define", "furnace-cell", {
        "params": [{"id": "q1", "name": "furnace", "type": "entity", "default": "stone-furnace", "entity_type": "furnace"}],
        "bindings": {furnace: {"sets": [{"path": "name", "param": "q1"}]}},
    })
    game.call("place", "assembling-machine-2", 4.5, 44.5, 0, "iron-gear-wheel")
    game.call("place", "inserter", 6.5, 44.5, 4)
    game.call("place", "transport-belt", 7.5, 44.5, 4)
    game.call("capture", "param-cell", 0, 40, 10, 50)
    game.call("clear_area", 0, 38, 60, 60)
    elements = {e["name"]: e["id"] for e in game.call("definition", "param-cell")["elements"]}
    game.call("edit_definition", "param-cell", {"op": "add", "element_id": "pole", "name": "small-electric-pole",
                                                "x": 7.5, "y": 2.5, "direction": 0, "settings": {}})
    game.call("edit_definition", "param-cell", {"op": "add", "element_id": "filt", "name": "fast-inserter", "x": 3.5, "y": 6.5,
                                                "direction": 4, "settings": {"filters": [{"index": 1, "name": "iron-plate", "quality": "normal", "comparator": "="}]}})
    links = []
    for x in (11.0, 15.0, 19.0):
        links.append(game.call("link", "param-cell", "furnace-cell", x, 4.0, 0)["link"])
    patches = {}
    for index, link in enumerate(links):
        patches[link] = {"params": {"q1": {"param": "p5"}},
                         "loop": {"id": "loopS", "index": index, "count": 3, "direction": "east", "gap": 2,
                                  "step": {"x": 4, "y": 0}, "count_param": "p4"}}
    game.call("params_define", "param-cell", {
        "params": [
            {"id": "p1", "name": "recipe", "type": "recipe", "default": "iron-gear-wheel"},
            {"id": "p2", "name": "belt", "type": "entity", "default": "transport-belt", "entity_type": "transport-belt"},
            {"id": "p3", "name": "pole", "type": "boolean", "default": False},
            {"id": "p4", "name": "furnaces", "type": "number", "default": 3, "min": 1, "max": 8, "integer": True},
            {"id": "p5", "name": "furnace", "type": "entity", "default": "stone-furnace", "entity_type": "furnace"},
            {"id": "p6", "name": "item", "type": "item", "default": "iron-plate"},
        ],
        "bindings": {
            elements["assembling-machine-2"]: {"sets": [{"path": "settings.recipe", "param": "p1"}]},
            elements["transport-belt"]: {"sets": [{"path": "name", "param": "p2"}]},
            "pole": {"when": [{"param": "p3", "op": "truthy"}]},
            "filt": {"sets": [{"path": "settings.filters.1.name", "param": "p6"}]},
        },
        "links": patches,
    })
    game.run("local p = game.players[1] p.cursor_stack.clear() p.get_main_inventory().clear()")
    game.call("give", "param-cell")
    game.call("place_from_cursor", 24.0, 46.0, 0)
    time.sleep(3)
    # The parts stand there as buildings (not plans), so their settings can be seen on them.
    game.run("for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{type='entity-ghost', area={{0, 38}, {60, 60}}}) do g.revive{raise_revive = true} end")


SHOWROOM = (80, 0)  # top left of the showroom, east of the two copies


def showroom_commands() -> list:
    """A rich set of buildings to try things on, one themed row each, and the items to build more of them."""
    rows = [
        # (y, [(entity, recipe)])
        (2, [(n, None) for n in ("transport-belt", "fast-transport-belt", "express-transport-belt", "turbo-transport-belt",
                                 "underground-belt", "fast-underground-belt", "express-underground-belt",
                                 "splitter", "fast-splitter", "express-splitter", "loader", "fast-loader")]),
        (6, [(n, None) for n in ("burner-inserter", "inserter", "long-handed-inserter", "fast-inserter",
                                 "bulk-inserter", "stack-inserter", "filter-inserter", "wooden-chest", "iron-chest",
                                 "steel-chest", "passive-provider-chest", "storage-chest", "requester-chest")]),
        (10, [("assembling-machine-1", "iron-gear-wheel"), ("assembling-machine-2", "electronic-circuit"),
              ("assembling-machine-3", "advanced-circuit"), ("stone-furnace", None), ("steel-furnace", None),
              ("electric-furnace", None), ("chemical-plant", "plastic-bar"), ("lab", None),
              ("beacon", None), ("centrifuge", None)]),
        (16, [("small-electric-pole", None), ("medium-electric-pole", None), ("big-electric-pole", None),
              ("substation", None), ("steam-engine", None), ("boiler", None), ("solar-panel", None),
              ("accumulator", None), ("lamp", None), ("radar", None), ("roboport", None)]),
        (24, [("pipe", None), ("pipe-to-ground", None), ("pump", None), ("storage-tank", None),
              ("oil-refinery", "basic-oil-processing"), ("chemical-plant", "sulfur"), ("fluid-wagon", None),
              ("gun-turret", None), ("stone-wall", None), ("gate", None)]),
    ]
    # Every command is one rcon packet (4096 bytes at most), so each starts with the helpers it uses.
    header = " ".join([
        "local s = game.surfaces.nauvis local f = game.forces.player",
        f"local ox, oy = {SHOWROOM[0]}, {SHOWROOM[1]}",
        "local function put(name, x, y, recipe) if not prototypes.entity[name] then return end local ok, e = pcall(function() return s.create_entity{name = name, position = {x = ox + x, y = oy + y}, force = f} end) if ok and e and recipe and e.set_recipe then pcall(e.set_recipe, recipe) end end",
    ])
    prepare = [
        "s.request_to_generate_chunks({ox + 40, oy + 30}, 4) s.force_generate_chunk_requests()",
        # Bare ground for the showroom: trees and rocks go, water becomes grass.
        "local tiles = {} for x = ox, ox + 90 do for y = oy, oy + 60 do tiles[#tiles + 1] = {name = 'grass-1', position = {x = x, y = y}} end end s.set_tiles(tiles)",
        "for _, e in pairs(s.find_entities_filtered{area = {{ox, oy}, {ox + 90, oy + 60}}}) do if e.valid and e.type ~= 'character' then e.destroy() end end",
    ]
    lines = []
    for y, things in rows:
        x = 2.0
        for name, recipe in things:
            size = {"oil-refinery": 5, "roboport": 4, "beacon": 3, "centrifuge": 3, "lab": 3, "storage-tank": 3,
                    "boiler": 3, "steam-engine": 3, "radar": 3, "chemical-plant": 3, "fluid-wagon": 3,
                    "assembling-machine-1": 3, "assembling-machine-2": 3, "assembling-machine-3": 3,
                    "electric-furnace": 3, "steel-furnace": 2, "stone-furnace": 2, "substation": 2,
                    "big-electric-pole": 2, "solar-panel": 3, "accumulator": 2, "splitter": 2, "fast-splitter": 2,
                    "express-splitter": 2, "gate": 1}.get(name, 1)
            half = size / 2.0
            lines.append(f"put({name!r}, {x + half}, {y + half}, {recipe!r})".replace("None", "nil"))
            x += size + 1
    # Ore patches with drills on them, and a spring with a pumpjack.
    patches = [("iron-ore", 2), ("copper-ore", 14), ("coal", 26), ("stone", 38), ("uranium-ore", 50)]
    for name, px in patches:
        lines.append(f"for x = {px}, {px + 8} do for y = 32, 40 do s.create_entity{{name = {name!r}, position = {{x = ox + x + 0.5, y = oy + y + 0.5}}, amount = 500000}} end end")
        lines.append(f"put('electric-mining-drill', {px + 2}, 35, nil) put('burner-mining-drill', {px + 6}, 35, nil)")
    lines.append("s.create_entity{name = 'crude-oil', position = {x = ox + 64.5, y = oy + 35.5}, amount = 300000} put('pumpjack', 64.5, 35.5, nil)")
    lines.append("put('offshore-pump', 72.5, 35.5, nil)")
    # Items to build more with.
    items = ["transport-belt", "fast-transport-belt", "underground-belt", "splitter", "inserter", "fast-inserter",
             "long-handed-inserter", "assembling-machine-2", "assembling-machine-3", "electric-furnace",
             "iron-chest", "medium-electric-pole", "pipe", "pipe-to-ground", "pump", "storage-tank",
             "chemical-plant", "oil-refinery", "electric-mining-drill", "burner-mining-drill", "pumpjack",
             "offshore-pump", "stone-brick", "concrete", "landfill", "blueprint", "blueprint-book",
             "iron-plate", "copper-plate", "steel-plate", "electronic-circuit", "productivity-module",
             "speed-module", "efficiency-module", "coal", "iron-ore", "copper-ore", "water-barrel"]
    quoted = ", ".join(repr(i) for i in items)
    lines.append(f"local p = game.players[1] for _, n in ipairs({{{quoted}}}) do if prototypes.item[n] then p.insert{{name = n, count = math.min(200, prototypes.item[n].stack_size)}} end end")
    commands = [header + " " + part for part in prepare]
    batch = ""
    for line in lines:
        if len(header) + len(batch) + len(line) > 3500:
            commands.append(header + batch)
            batch = ""
        batch += " " + line
    commands.append(header + batch)
    return commands


FIXTURES = t.ITEST / "fixtures"
SAMPLE = FIXTURES / "sample.zip"
STAMP = FIXTURES / "sample.stamp"


def build_stamp() -> str:
    """Identifies the code that builds the world, so a changed sample is not loaded from an old save."""
    return hashlib.sha256((inspect.getsource(build_sample) + inspect.getsource(parametric_sample) + inspect.getsource(showroom_commands) + repr(COPIES)).encode()).hexdigest()


def save_sample(game: t.Game) -> None:
    game.run("game.auto_save('fixture')")
    saved = t.ITEST / "data" / "saves" / "_autosave-fixture.zip"
    for _ in range(40):
        if saved.exists():
            break
        time.sleep(0.5)
    time.sleep(1)
    FIXTURES.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(saved, SAMPLE)
    STAMP.write_text(build_stamp())


def main() -> int:
    reuse = SAMPLE.exists() and STAMP.exists() and STAMP.read_text() == build_stamp() and "--rebuild" not in sys.argv
    rcon = t.start_server(SAMPLE if reuse else None)
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        if reuse:
            print("Loaded the saved sample world.")
        else:
            build_sample(game)
            save_sample(game)
        if "--sandbox" in sys.argv:
            target = t.ROOT / "tools" / "sandbox" / "saves" / "sample.zip"
            shutil.copyfile(SAMPLE, target)
            print(f"Copied the sample world to {target}")
        listed = [i for i in game.call("instances") if i["definition"] == "gear-cell"]
        print(f"Sample ready: {len(listed)} tracked copies of 'Gear cell'.")
    finally:
        rcon.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
