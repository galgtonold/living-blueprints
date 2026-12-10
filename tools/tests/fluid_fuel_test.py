"""Parts of other mods that burn a fluid (an energy source of type "fluid", as Diesel Machines' inserters and assembling machine): Wire up feeds
their fuel box with an infinity pipe of a fluid that burns, as it feeds a machine's ingredients, and says nothing when one side of the box has no
room and another does (an inserter's box is open on all four sides). With the fuel in, the parts run in the game and the line makes gears.

The parts come from a small test mod, tools/fixtures/mods/lb-fluid-fuel-test (an inserter and an assembling machine with one "input-output" fuel
box each, and a fuel fluid of its own). Runs in an instance of its own (f) with a mods folder of this mod, that one and lb-screenshot-probe
(.itest/mods-fuel, made here the first time), a client joined. Not part of run_all: it needs that mod.
Usage: python tools/tests/fluid_fuel_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import os
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
MODS = ROOT / ".itest" / "mods-fuel"


def mods_folder() -> pathlib.Path:
    if (MODS / "mod-list.json").exists():
        return MODS
    MODS.mkdir(parents=True, exist_ok=True)
    # (the folders by their bare names: a version in them has to match info.json's)
    for name, target in (("living-blueprints", ROOT), ("lb-screenshot-probe_0.1.0", ROOT / ".itest" / "mods" / "lb-screenshot-probe_0.1.0"),
                         ("lb-fluid-fuel-test", ROOT / "tools" / "fixtures" / "mods" / "lb-fluid-fuel-test")):
        if not (MODS / name).exists():
            subprocess.run(["cmd", "/c", "mklink", "/J", str(MODS / name), str(target)], check=True, capture_output=True)
    enabled = {"base": True, "elevated-rails": False, "quality": False, "recycler": False, "space-age": False,
               "living-blueprints": True, "lb-screenshot-probe": True, "lb-fluid-fuel-test": True}
    (MODS / "mod-list.json").write_text(json.dumps({"mods": [{"name": k, "enabled": v} for k, v in enabled.items()]}, indent=1))
    return MODS


mods_folder()
os.environ.setdefault("LB_INSTANCE", "f")
os.environ.setdefault("LB_MODS", "mods-fuel")

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

FUEL = "lb-test-diesel"
NORTH, EAST = 0, 4


def main() -> int:
    with pt.joined_game() as game:
        game.call("ensure_character")
        game.call("create_definition", "fuel")
        t.check("the editing area opens", game.call("lab_open_player", "fuel").get("ok") is True)
        game.call("rebuild_banner")
        # A belt of iron past a diesel inserter into a diesel assembler making gears, a diesel inserter out onto a belt; no fuel anywhere.
        for x in range(8, 13):
            game.call("lab_place", "fuel", "transport-belt", x + 0.5, 7.5, EAST)
            game.call("lab_place", "fuel", "transport-belt", x + 0.5, 13.5, EAST)
        game.call("lab_place", "fuel", "lb-diesel-assembler", 10.5, 10.5, NORTH, "iron-gear-wheel")
        game.call("lab_place", "fuel", "lb-diesel-inserter", 10.5, 8.5, NORTH)
        game.call("lab_place", "fuel", "lb-diesel-inserter", 10.5, 12.5, NORTH)
        wired = game.call("wire_run")
        t.check("Wire up gives each of the three parts that burn a fluid an infinity pipe of fuel, and has nothing to say about the sides with no room",
                wired.get("fluid_inputs") == 3 and wired.get("skipped") == [], wired)
        def fuelled():
            """For each diesel part, whether its fuel box holds some of the fuel: "yes"/"no", in the order found."""
            text = game.run("local out = {} for _, e in pairs(game.surfaces['living-blueprints-lab'].find_entities_filtered{name = "
                            "{'lb-diesel-inserter', 'lb-diesel-assembler'}}) do local box = e.get_fluid(1) "
                            "out[#out + 1] = (box and box.name == '%s' and box.amount > 0) and 'yes' or 'no' end rcon.print(table.concat(out, ','))" % FUEL)
            return [v for v in text.strip().split(",") if v]
        t.wait_until(lambda: fuelled() == ["yes"] * 3, 10)
        t.check("the fuel reaches all three of them in the game", fuelled() == ["yes"] * 3, fuelled())
        # (they run on it: gears arrive at the drain Wire up put at the end of the belt out)
        t.wait_until(lambda: any("[item=iron-gear-wheel]" in s for s in game.call("flow_marks")["texts"]), 20)
        arrived = game.rcon.command("/sc __living-blueprints__ local n = 0 for _, e in pairs(game.surfaces['living-blueprints-lab'].find_entities_filtered"
                                    "{name = 'lb-diesel-assembler'}) do n = n + e.products_finished end rcon.print(tostring(n))").strip()
        t.wait_until(lambda: int(game.rcon.command("/sc __living-blueprints__ local n = 0 for _, e in pairs(game.surfaces['living-blueprints-lab']"
                                                   ".find_entities_filtered{name = 'lb-diesel-assembler'}) do n = n + e.products_finished end "
                                                   "rcon.print(tostring(n))").strip() or 0) > int(arrived or 0), 20)
        made = game.rcon.command("/sc __living-blueprints__ local n = 0 for _, e in pairs(game.surfaces['living-blueprints-lab'].find_entities_filtered"
                                 "{name = 'lb-diesel-assembler'}) do n = n + e.products_finished end rcon.print(tostring(n))").strip()
        t.check("and run on it: the assembling machine makes gears", int(made or 0) > int(arrived or 0), (arrived, made))
        # The belt in only brings plates to the inserter, which takes them all, and ends after it: no dead end shown there.
        texts = game.call("flow_marks")["texts"]
        t.check("the belt the inserter empties shows no dead end", not any("flow-dead-end" in s for s in texts), texts)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")
    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
