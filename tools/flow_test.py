"""The item flow of a built layout (runtime/flow_graph.lua): the adapter reads belts, splitters, supplies, side-loads and inserter-fed machines
from the game and the solver says what arrives where. Each layout is built on bare ground; the numbers are the ones the calibration
(tools/flow_calibration.py) measured in the game.

Usage: python tools/flow_test.py
"""
import os
import sys

os.environ.setdefault("LB_INSTANCE", "t")

import flow_calibration as fc  # noqa: E402
import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

BASE = (700.0, 900.0)


def report(game, x, y, w=16, h=12):
    return game.call("flow_report", x - 1, y - 1, x + w, y + h)


def tile(result, x, y):
    return result["tiles"].get(f"{int(x // 1)},{int(y // 1)}")


def total(flow):
    return sum(flow.values()) if isinstance(flow, dict) else 0


def near(value, wanted, tolerance=0.02):
    return abs((value or 0) - wanted) <= tolerance


def splitter(game):
    x, y = BASE
    fc.splitter_layout(game, x, y)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["iron-plate"], [], 5, 0)
    result = report(game, x, y)
    top, bottom = tile(result, x + 9.5, y + 0.5), tile(result, x + 9.5, y + 1.5)
    t.check("a splitter shares 5 a second evenly", near(top["left"]["flow"].get("iron-plate"), 2.5) and near(bottom["left"]["flow"].get("iron-plate"), 2.5),
            f"{top} {bottom}")
    t.check("each side could get all of it", near(top["left"]["up_to"].get("iron-plate"), 5), str(top))
    t.check("nothing arrives on the right lane", not top["right"]["flow"], str(top))
    t.check("no notes about things left out", not result["notes"], str(result["notes"]))


def priority_and_filter(game):
    x, y = BASE[0], BASE[1] + 14
    fc.splitter_layout(game, x, y)
    game.run("local s = game.surfaces.nauvis local e = s.find_entities_filtered{name = 'splitter', position = {%s, %s}, radius = 1}[1] "
             "e.splitter_output_priority = 'left'" % (x + 5.5, y + 1))
    fc.supply(game, x + 0.5, y + 0.5, "east", ["iron-plate"], [], 5, 0)
    result = report(game, x, y)
    top, bottom = tile(result, x + 9.5, y + 0.5), tile(result, x + 9.5, y + 1.5)
    t.check("a left priority sends everything left", near(top["left"]["flow"].get("iron-plate"), 5) and not bottom["left"]["flow"], f"{top} {bottom}")


def side_load(game):
    x, y = BASE[0], BASE[1] + 28
    fc.clear(game, x, y)
    fc.belts(game, x + 1, y + 0.5, 10)
    fc.belts(game, x + 5.5, y + 4.5, 4, "north")
    fc.drain(game, x + 11.5, y + 0.5)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["iron-plate"], ["copper-plate"], 3, 3)
    fc.supply(game, x + 5.5, y + 5.5, "north", ["iron-gear-wheel"], ["iron-gear-wheel"], 0, 0)
    result = report(game, x, y, 14, 8)
    last = tile(result, x + 10.5, y + 0.5)
    right = last["right"]["flow"]
    t.check("a side-load fills the right lane after the main lane's copper", near(right.get("copper-plate"), 3) and near(right.get("iron-gear-wheel"), 4.5),
            str(last))
    t.check("the left lane keeps its iron and gets no gears", near(last["left"]["flow"].get("iron-plate"), 3) and not last["left"]["flow"].get("iron-gear-wheel"),
            str(last))


def machine(game):
    x, y = BASE[0], BASE[1] + 44
    fc.clear(game, x, y, 20, 12)
    fc.belts(game, x + 1, y + 0.5, 6)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["iron-plate"], [], 5, 0)
    # An assembler on gears, an inserter from the belt into it and one from it onto a belt leading to a drain.
    game.run("local s = game.surfaces.nauvis local m = s.create_entity{name = 'assembling-machine-1', position = {x = %s, y = %s}, force = game.forces.player} "
             "m.set_recipe('iron-gear-wheel')" % (x + 3.5, y + 3.5))
    for direction in ("north", "south"):
        fc.place(game, "inserter", x + 3.5, y + 1.5, direction)
        target = game.run("local e = game.surfaces.nauvis.find_entities_filtered{name = 'inserter', position = {%s, %s}, radius = 0.4}[1] "
                          "rcon.print(tostring(e.drop_target and e.drop_target.name))" % (x + 3.5, y + 1.5)).strip()
        if target == "assembling-machine-1":
            break
        game.run("game.surfaces.nauvis.find_entities_filtered{name = 'inserter', position = {%s, %s}, radius = 0.4}[1].destroy()" % (x + 3.5, y + 1.5))
    fc.belts(game, x + 6.5, y + 3.5, 4)
    fc.drain(game, x + 10.5, y + 3.5)
    for direction in ("east", "west"):
        fc.place(game, "inserter", x + 5.5, y + 3.5, direction)
        target = game.run("local e = game.surfaces.nauvis.find_entities_filtered{name = 'inserter', position = {%s, %s}, radius = 0.4}[1] "
                          "rcon.print(tostring(e.drop_target and e.drop_target.name))" % (x + 5.5, y + 3.5)).strip()
        if target == "transport-belt":
            break
        game.run("game.surfaces.nauvis.find_entities_filtered{name = 'inserter', position = {%s, %s}, radius = 0.4}[1].destroy()" % (x + 5.5, y + 3.5))
    result = report(game, x, y, 14, 8)
    gear = [m for m in result["machines"] if m["recipe"] == "iron-gear-wheel"]
    t.check("the assembler is found, held back by its inserter", len(gear) == 1 and near(gear[0]["crafts"], 0.415, 0.01), str(result["machines"]))
    out = tile(result, x + 9.5, y + 3.5)
    t.check("its gears reach the end of the output belt on one lane", out and near(total(out["left"]["flow"]) + total(out["right"]["flow"]), 0.415, 0.02),
            str(out))
    end_of_iron = tile(result, x + 6.5, y + 0.5)
    t.check("the belt of iron is a dead end: nothing arrives at its end, but 4.17 a second could", total(end_of_iron["left"]["flow"]) == 0
            and near(end_of_iron["left"]["up_to"].get("iron-plate"), 4.17, 0.05), str(end_of_iron))


def display(game):
    ox, oy = BASE[0] + 100, BASE[1] + 100
    game.call("clear_area", ox - 5, oy - 5, ox + 40, oy + 40)
    game.call("place", "transport-belt", ox + 4.5, oy + 4.5, 0)
    design = game.call("create_design", "Flow display", ox + 4, oy + 4, ox + 8, oy + 8)["id"]
    t.check("the design opens", game.call("lab_open_player", design).get("ok") is True)
    origin = game.call("lab_origin", design)
    x, y = origin["x"] + 10, origin["y"] + 10
    game.run("local s = game.surfaces['linked-blueprints-lab'] local f = game.players[1].force "
             "for i = 1, 4 do s.create_entity{name = 'transport-belt', position = {x = %s + i, y = %s}, direction = defines.direction.east, force = f} end"
             % (x + 0.5, y + 0.5))
    game.call("supply_make", x + 0.5, y + 0.5, "east", ["iron-plate"], [], 5, 0, "linked-blueprints-lab")
    t.wait_until(lambda: game.call("flow_marks")["texts"], 10)
    texts = game.call("flow_marks")["texts"]
    t.check("a dead end at the end of the belt says nothing arrives, and what could", any("flow-dead-end" in s for s in texts)
            and any("5" in s and "flow-up-to" in s for s in texts), str(texts))
    game.run("local s = game.surfaces['linked-blueprints-lab'] s.create_entity{name = 'lb-supply', position = {x = %s, y = %s}, "
             "direction = defines.direction.east, force = game.players[1].force}" % (x + 5.5, y + 0.5))
    t.wait_until(lambda: any("[item=iron-plate] 5/s" in s for s in game.call("flow_marks")["texts"]), 10)
    texts = game.call("flow_marks")["texts"]
    t.check("with a drain at the end, 5 a second arrive", any("[item=iron-plate] 5/s" in s for s in texts), str(texts))


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        splitter(game)
        priority_and_filter(game)
        side_load(game)
        machine(game)
        display(game)
    finally:
        rcon.close()
        t.stop_server()
        fc.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
