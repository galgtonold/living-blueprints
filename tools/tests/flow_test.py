"""The item flow of a built layout (runtime/flow/flow_graph.lua): the adapter reads belts, splitters, supplies, side-loads and inserter-fed machines
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
from the game and the solver says what arrives where. Each layout is built on bare ground; the numbers are the ones the calibration
(tools/flow/flow_calibration.py) measured in the game.

Usage: python tools/tests/flow_test.py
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
    # (a yellow inserter with a hand of one takes 0.91 a second from a yellow belt that stands full before it: tools/flow/inserter_belts.py)
    t.check("the assembler is found, held back by its inserter", len(gear) == 1 and near(gear[0]["crafts"], 0.456, 0.01), str(result["machines"]))
    out = tile(result, x + 9.5, y + 3.5)
    t.check("its gears reach the end of the output belt on one lane", out and near(total(out["left"]["flow"]) + total(out["right"]["flow"]), 0.456, 0.02),
            str(out))
    end_of_iron = tile(result, x + 6.5, y + 0.5)
    t.check("the belt of iron is a dead end: nothing arrives at its end, but 4.07 a second could", total(end_of_iron["left"]["flow"]) == 0
            and near(end_of_iron["left"]["up_to"].get("iron-plate"), 4.07, 0.05), str(end_of_iron))


def inserter_toward(game, name, x, y, tx, ty):
    """An inserter at a spot whose drop target is the thing at (tx, ty): the direction is tried until it is."""
    for direction in ("north", "east", "south", "west"):
        fc.place(game, name, x, y, direction)
        found = game.run("local e = game.surfaces.nauvis.find_entities_filtered{name = '%s', position = {%s, %s}, radius = 0.4}[1] "
                         "local d = e.drop_target rcon.print(d and (d.position.x .. ',' .. d.position.y .. ',' .. d.bounding_box.left_top.x .. ',' "
                         ".. d.bounding_box.left_top.y .. ',' .. d.bounding_box.right_bottom.x .. ',' .. d.bounding_box.right_bottom.y) or 'none')"
                         % (name, x, y)).strip()
        if found != "none":
            _, _, lx, ly, rx, ry = [float(v) for v in found.split(",")]
            if lx - 0.01 <= tx <= rx + 0.01 and ly - 0.01 <= ty <= ry + 0.01:
                return True
        game.run("game.surfaces.nauvis.find_entities_filtered{name = '%s', position = {%s, %s}, radius = 0.4}[1].destroy()" % (name, x, y))
    return False


def stores(game):
    # A belt, an inserter into a chest and another out of it onto a second belt: the second belt gets what the inserter moves.
    x, y = BASE[0], BASE[1] + 60
    fc.clear(game, x, y, 20, 12)
    fc.belts(game, x + 1, y + 0.5, 8)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["iron-plate"], [], 5, 0)
    fc.place(game, "wooden-chest", x + 3.5, y + 2.5)
    fc.belts(game, x + 1, y + 4.5, 8)
    fc.drain(game, x + 9.5, y + 4.5)
    t.check("the inserter into the chest", inserter_toward(game, "inserter", x + 3.5, y + 1.5, x + 3.5, y + 2.5))
    t.check("the inserter out of the chest", inserter_toward(game, "inserter", x + 3.5, y + 3.5, x + 3.5, y + 4.5))
    result = report(game, x, y, 14, 9)
    second = tile(result, x + 8.5, y + 4.5)
    first = tile(result, x + 8.5, y + 0.5)
    got = total(second["left"]["flow"]) + total(second["right"]["flow"])
    t.check("a chest passes on what its inserters move: 0.86 a second", near(got, 0.86, 0.03), str(second))
    t.check("and the first belt is a dead end, with the rest it could carry beside it", total(first["left"]["flow"]) == 0
            and near(first["left"]["up_to"].get("iron-plate"), 4.14, 0.05), str(first))

    # An infinity chest with a filter is a supply, one at most 0 a drain.
    x, y = BASE[0], BASE[1] + 76
    fc.clear(game, x, y, 20, 12)
    fc.belts(game, x + 1, y + 1.5, 8)
    fc.drain(game, x + 9.5, y + 1.5)
    fc.place(game, "infinity-chest", x + 3.5, y + 3.5, "north",
             "e.infinity_container_filters = {{name = 'copper-plate', count = 50, mode = 'exactly', index = 1}}")
    inserter_toward(game, "fast-inserter", x + 3.5, y + 2.5, x + 3.5, y + 1.5)
    result = report(game, x, y, 14, 6)
    last = tile(result, x + 8.5, y + 1.5)
    got = total(last["left"]["flow"]) + total(last["right"]["flow"])
    t.check("an infinity chest feeds a belt at its inserter's rate (fast: 2.52)", near(got, 2.52, 0.05), str(last))

    # Machine to machine: gears made from the belt's iron go by inserter to a second machine that makes belts from gears and iron.
    x, y = BASE[0], BASE[1] + 90
    fc.clear(game, x, y, 20, 12)
    fc.belts(game, x + 1, y + 0.5, 10)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["iron-plate"], [], 5, 0)
    game.run("local s = game.surfaces.nauvis local f = game.forces.player "
             "s.create_entity{name = 'assembling-machine-1', position = {x = %s, y = %s}, force = f}.set_recipe('iron-gear-wheel') "
             "s.create_entity{name = 'assembling-machine-1', position = {x = %s, y = %s}, force = f}.set_recipe('transport-belt')"
             % (x + 3.5, y + 3.5, x + 7.5, y + 3.5))
    fc.belts(game, x + 5, y + 6.5, 6)
    fc.drain(game, x + 11.5, y + 6.5)
    ok = [inserter_toward(game, "inserter", x + 3.5, y + 1.5, x + 3.5, y + 2.5),
          inserter_toward(game, "inserter", x + 5.5, y + 3.5, x + 6.5, y + 3.5),
          inserter_toward(game, "inserter", x + 7.5, y + 1.5, x + 7.5, y + 2.5),
          inserter_toward(game, "inserter", x + 7.5, y + 5.5, x + 7.5, y + 6.5)]
    t.check("the four inserters stand the right way", all(ok), str(ok))
    result = report(game, x, y, 14, 9)
    crafts = sorted(m["crafts"] for m in result["machines"])
    t.check("the second machine makes belts from the first one's gears: 0.43 crafts a second each", len(crafts) == 2
            and near(crafts[0], 0.43, 0.02) and near(crafts[1], 0.43, 0.02), str(result["machines"]))


def loop(game):
    # A splitter sends half of 4 a second round a loop that side-loads back onto the belt before it. What goes in comes out: 2 on each lane.
    x, y = BASE[0], BASE[1] + 110
    fc.clear(game, x, y, 14, 8)
    fc.belts(game, x + 1, y + 0.5, 4)
    fc.place(game, "splitter", x + 5.5, y + 1)
    fc.belts(game, x + 6.5, y + 0.5, 4)
    fc.drain(game, x + 10.5, y + 0.5)
    fc.belts(game, x + 6.5, y + 1.5, 2)
    fc.belts(game, x + 8.5, y + 1.5, 2, "south")
    fc.belts(game, x + 8.5, y + 3.5, 6, "west")
    fc.belts(game, x + 2.5, y + 3.5, 3, "north")
    fc.supply(game, x + 0.5, y + 0.5, "east", ["iron-plate"], [], 4, 0)
    result = report(game, x, y, 12, 6)
    t.check("the loop is solved", "error" not in result, str(result.get("error")))
    last = tile(result, x + 9.5, y + 0.5)
    t.check("the model says 2 a second on each lane leave", near(last["left"]["flow"].get("iron-plate"), 2, 0.05)
            and near(last["right"]["flow"].get("iron-plate"), 2, 0.05), str(last))
    game.wait_ticks(5000)  # a loop fills over several rounds of it
    measured, = fc.run_and_read(game, [(x + 10.5, y + 0.5)])
    t.check("and the game agrees", near(measured["left"].get("iron-plate"), 2, 0.3) and near(measured["right"].get("iron-plate"), 2, 0.3), str(measured))


def underground_curve(game):
    # Belts, an underground belt, and a curve south out of its exit: both lanes arrive.
    x, y = BASE[0], BASE[1] + 130
    fc.clear(game, x, y, 14, 10)
    fc.belts(game, x + 1, y + 0.5, 2)
    game.run("local s = game.surfaces.nauvis local f = game.forces.player "
             "s.create_entity{name = 'underground-belt', position = {x = %s, y = %s}, direction = defines.direction.east, type = 'input', force = f} "
             "s.create_entity{name = 'underground-belt', position = {x = %s, y = %s}, direction = defines.direction.east, type = 'output', force = f}"
             % (x + 3.5, y + 0.5, x + 6.5, y + 0.5))
    fc.belts(game, x + 7.5, y + 0.5, 5, "south")
    fc.drain(game, x + 7.5, y + 5.5)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["iron-plate"], ["copper-plate"], 3, 4)
    result = report(game, x, y, 12, 8)
    last = tile(result, x + 7.5, y + 5.5)
    t.check("an underground exit that curves keeps both lanes", near(last["left"]["flow"].get("iron-plate") if isinstance(last["left"]["flow"], dict) else 0, 3)
            and near(last["right"]["flow"].get("copper-plate") if isinstance(last["right"]["flow"], dict) else 0, 4), str(last))


def underground_sideload(game):
    # A belt side-loading onto an underground entrance (or exit): only the lane of it on the open side of the tile gets on, on the near lane
    # (measured). Copper is on the side belt's west lane and gears on its east lane; the entrance is open to the west, so copper gets in.
    for slot, (target, wanted, unwanted, column) in enumerate([("entrance", "copper-plate", "iron-gear-wheel", 5.5), ("exit", "iron-gear-wheel", "copper-plate", 9.5)]):
        x, y = BASE[0], BASE[1] + 170 + slot * 14
        fc.clear(game, x, y, 18, 12)
        fc.belts(game, x + 1, y + 0.5, 4)
        game.run("local s = game.surfaces.nauvis local f = game.forces.player "
                 "s.create_entity{name = 'underground-belt', position = {x = %s, y = %s}, direction = defines.direction.east, type = 'input', force = f} "
                 "s.create_entity{name = 'underground-belt', position = {x = %s, y = %s}, direction = defines.direction.east, type = 'output', force = f}"
                 % (x + 5.5, y + 0.5, x + 9.5, y + 0.5))
        fc.belts(game, x + 10.5, y + 0.5, 3)
        fc.drain(game, x + 13.5, y + 0.5)
        fc.belts(game, x + column, y + 3.5, 3, "north")
        fc.supply(game, x + column, y + 4.5, "north", ["copper-plate"], ["iron-gear-wheel"], 3, 3)
        result = report(game, x, y, 16, 8)
        last = tile(result, x + 13.5, y + 0.5)
        right = last["right"]["flow"] if isinstance(last["right"]["flow"], dict) else {}
        t.check(f"the model lets only one lane of a side belt onto an underground {target}", near(right.get(wanted), 3, 0.05) and not right.get(unwanted), str(last))
        measured, = fc.run_and_read(game, [(x + 13.5, y + 0.5)])
        t.check(f"and the game does the same ({target})", near(measured["right"].get(wanted), 3, 0.3) and measured["right"].get(unwanted, 0) < 0.1, str(measured))


def splitter_pickup(game):
    # An inserter beside a splitter takes from the belt of the half next to it, after the split, and from the lane nearest to it first (measured:
    # iron 1.53 -> 0.8 on that output only, the other output and the other lane unchanged).
    x, y = BASE[0], BASE[1] + 200
    fc.clear(game, x, y, 14, 10)
    fc.belts(game, x + 1, y + 0.5, 4)
    fc.belts(game, x + 1, y + 1.5, 4)
    game.run("game.surfaces.nauvis.create_entity{name = 'splitter', position = {x = %s, y = %s}, direction = defines.direction.east, force = game.forces.player}" % (x + 5.5, y + 1.0))
    fc.belts(game, x + 6.5, y + 0.5, 3)
    fc.belts(game, x + 6.5, y + 1.5, 3)
    fc.drain(game, x + 9.5, y + 0.5)
    fc.drain(game, x + 9.5, y + 1.5)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["iron-plate"], ["copper-plate"], 3, 3)
    # an inserter takes iron from the top half of the splitter into a chest that voids it (the slowest plain inserter)
    fc.place(game, "infinity-chest", x + 5.5, y - 1.5, "north",
             "e.infinity_container_filters = {{name = 'iron-plate', count = 0, mode = 'exactly', index = 1}}")
    fc.place_inserter(game, "inserter", x + 5.5, y - 0.5, "infinity-chest")
    fc.power(game, x + 7.5, y - 0.5)
    result = game.call("flow_report", x - 1, y - 3, x + 12, y + 8)
    top, bottom = tile(result, x + 9.5, y + 0.5), tile(result, x + 9.5, y + 1.5)
    t.check("the model takes the inserter's iron off the top output only", near(top["left"]["flow"].get("iron-plate"), 1.5 - 0.86, 0.1)
            and near(bottom["left"]["flow"].get("iron-plate"), 1.5, 0.05) and near(top["right"]["flow"].get("copper-plate"), 1.5, 0.05), f"{top} {bottom}")
    measured_top, measured_bottom = fc.run_and_read(game, [(x + 9.5, y + 0.5), (x + 9.5, y + 1.5)])
    t.check("and the game does the same", measured_top["left"].get("iron-plate", 0) < 1.0 and near(measured_bottom["left"].get("iron-plate", 0), 1.5, 0.15),
            f"{measured_top} {measured_bottom}")


def curve_pickup(game):
    # An inserter takes less from a curve of belt than beside a straight one (tools/flow/inserter_curve.py): on the outer side across from where the belt
    # comes in at any hand, on the other outer side only with a bigger hand; beside the straight belt before the curve, nothing changes.
    x, y = BASE[0], BASE[1] + 600
    fc.clear(game, x, y, 12, 10)
    fc.belts(game, x + 3.5, y + 6.5, 4, "north")
    fc.belts(game, x + 3.5, y + 2.5, 4, "east")
    fc.place(game, "iron-chest", x + 3.5, y + 0.5)
    fc.place(game, "inserter", x + 3.5, y + 1.5, "south")  # across from where the belt comes in (facing in)
    fc.place(game, "iron-chest", x + 1.5, y + 2.5)
    fc.place(game, "inserter", x + 2.5, y + 2.5, "east")  # across from where it goes on (facing out)
    fc.place(game, "iron-chest", x + 5.5, y + 5.5)
    fc.place(game, "inserter", x + 4.5, y + 5.5, "west")  # beside the straight belt
    fc.power(game, x + 6.5, y + 0.5)
    spots = {"in": (x + 3.5, y + 1.5), "out": (x + 2.5, y + 2.5), "straight": (x + 4.5, y + 5.5)}
    try:
        game.run("game.forces.player.inserter_stack_size_bonus = 3")
        four = {name: game.call("inserter_rate_at", "nauvis", *spot) for name, spot in spots.items()}
        game.run("game.forces.player.inserter_stack_size_bonus = 0")
        one = {name: game.call("inserter_rate_at", "nauvis", *spot) for name, spot in spots.items()}
    finally:
        game.run("game.forces.player.inserter_stack_size_bonus = 0")
    t.check("with a hand of four the inserter on either outer side of a curve takes less (as measured), the one beside a straight belt the same",
            near(four["in"]["share"], 0.913, 0.005) and near(four["out"]["share"], 0.925, 0.005) and four["straight"]["share"] == 1
            and four["in"]["curve"] and not four["straight"]["curve"] and four["in"]["rate"] < four["straight"]["rate"], f"{four}")
    t.check("with a hand of one only the side the items come straight at loses", near(one["in"]["share"], 0.919, 0.005) and one["out"]["share"] == 1
            and not one["out"]["curve"], f"{one}")


def curve_blind(game):
    # A yellow inserter on the outer side of a red curve catches none of the items that pass one by one on the curve's inner lane: they all go on
    # (tools/flow/inserter_curve.py --sparse; a user's egg loop died of it). A fast inserter in its place catches every one.
    for row, kind in enumerate(("inserter", "fast-inserter")):
        x, y = BASE[0] + 20 * row, BASE[1] + 620
        fc.clear(game, x, y, 12, 10)
        for k in range(3, 6):
            fc.place(game, "fast-transport-belt", x + 3.5, y + k + 0.5, "north")
        for k in range(0, 4):
            fc.place(game, "fast-transport-belt", x + 3.5 + k, y + 2.5, "east")  # (the first of them the curve, a right turn)
        fc.supply(game, x + 3.5, y + 6.5, "north", [], ["iron-plate"], 0, 0.5)  # (the right lane: the inner one of a right turn)
        game.call("supply_make", x + 7.5, y + 2.5, "east", [], [], 0, 0)
        fc.place(game, "infinity-chest", x + 1.5, y + 2.5, "north",
                 "e.infinity_container_filters = {{name = 'iron-plate', count = 0, mode = 'exactly', index = 1}}")
        fc.place(game, kind, x + 2.5, y + 2.5, "east")  # (across from where the belt goes on: facing out)
        fc.power(game, x + 2.5, y + 0.5)
        drain = (x + 7.5, y + 2.5)
        result = game.call("flow_report", x - 1, y - 1, x + 12, y + 10)
        lane = (tile(result, *drain) or {}).get("right") or {}
        flow = lane.get("flow") if isinstance(lane, dict) else None
        passing = flow.get("iron-plate", 0) if isinstance(flow, dict) else 0
        measured = fc.run_and_read(game, [drain])[0]["right"].get("iron-plate", 0)
        if kind == "inserter":
            t.check("a yellow inserter on a red curve lets the plates on the inner lane go by: all 0.5 a second reach the drain, in the model and in the game",
                    near(passing, 0.5, 0.02) and near(measured, 0.5, 0.08), f"model {passing}, game {measured}")
        else:
            t.check("a fast inserter in its place catches them all, in the model and in the game", passing < 0.02 and measured < 0.05,
                    f"model {passing}, game {measured}")


def linked_belt(game):
    # A pair of linked belts, far apart and facing different ways, carries both lanes from the one to the other like an underground belt.
    x, y = BASE[0], BASE[1] + 214
    fc.clear(game, x, y, 20, 14)
    fc.belts(game, x + 1, y + 0.5, 2)
    game.run("local s = game.surfaces.nauvis local f = game.forces.player "
             "local a = s.create_entity{name = 'linked-belt', position = {x = %s, y = %s}, direction = defines.direction.east, type = 'input', force = f} "
             "local b = s.create_entity{name = 'linked-belt', position = {x = %s, y = %s}, direction = defines.direction.south, type = 'output', force = f} "
             "a.connect_linked_belts(b)" % (x + 3.5, y + 0.5, x + 12.5, y + 8.5))
    fc.belts(game, x + 12.5, y + 9.5, 2, "south")
    fc.drain(game, x + 12.5, y + 11.5)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["iron-plate"], ["copper-plate"], 3, 4)
    result = report(game, x, y, 16, 14)
    last = tile(result, x + 12.5, y + 11.5)
    flow = lambda lane: last[lane]["flow"] if isinstance(last[lane]["flow"], dict) else {}
    t.check("a linked belt carries both lanes to where it is paired", near(flow("left").get("iron-plate"), 3) and near(flow("right").get("copper-plate"), 4), str(last))
    measured, = fc.run_and_read(game, [(x + 12.5, y + 11.5)])
    t.check("and the game does the same", near(measured["left"].get("iron-plate", 0), 3, 0.3) and near(measured["right"].get("copper-plate", 0), 4, 0.3), str(measured))


def mining(game, only=None):
    # An electric mining drill puts 0.5 ore a second on the belt in front of it, 0.6 with 20% productivity; from the side of a belt it lands on the lane
    # next to it, from the end on the right lane; on two ores it gives them in the proportions of their tiles in its area (all measured).
    def ore(x0, y0, w, h, name):
        game.run("local s = game.surfaces.nauvis for dx = 0, %d do for dy = 0, %d do s.create_entity{name = '%s', position = {x = %s + dx, y = %s + dy}, amount = 1000000} end end"
                 % (w - 1, h - 1, name, x0, y0))

    def layout(slot, side, productivity=0.0, copper_rows=0):
        x, y = BASE[0], BASE[1] + 230 + slot * 16
        game.run("game.surfaces.nauvis.request_to_generate_chunks({x=%s, y=%s}, 3) game.surfaces.nauvis.force_generate_chunk_requests()" % (x + 10, y + 7))
        fc.clear(game, x, y, 22, 14)
        # (one ore on a tile. A drill goes through the ores under it in turn, so a patch laid out in rows would give long runs of one ore;
        # copper on two tiles in five, spread evenly, gives the proportion within a short window too.)
        if copper_rows:
            game.run("local s = game.surfaces.nauvis for dx = 0, 17 do for dy = 0, 8 do local name = ((dx + dy) %% 5 < 2) and 'copper-ore' or 'iron-ore' "
                     "s.create_entity{name = name, position = {x = %s + dx, y = %s + dy}, amount = 1000000} end end" % (x + 1, y + 3))
        else:
            ore(x + 1, y + 3, 18, 9, "iron-ore")
        cx, cy = x + 10.5, y + 7.5
        game.run("game.forces.player.mining_drill_productivity_bonus = %s" % productivity)
        direction = "west" if side == "east" else "east"
        game.run("game.surfaces.nauvis.create_entity{name = 'electric-mining-drill', position = {x = %s, y = %s}, direction = defines.direction.%s, force = game.forces.player}" % (cx, cy, direction))
        fc.place(game, "small-electric-pole", cx, y + 9.5)
        game.run("local e = game.surfaces.nauvis.create_entity{name = 'electric-energy-interface', position = {x = %s, y = %s}, force = game.forces.player} "
                 "e.electric_buffer_size = 1e10 e.power_production = 1e9 / 60 e.power_usage = 0" % (cx - 1.5, y + 10))
        if side == "parallel":
            bx, by, d, end = cx + 2, cy, "east", (cx + 10, cy)
        else:
            bx, by, d = (cx + 2 if side == "west" else cx - 2), cy + 3, "north"
            end = (bx, by - 8)
        fc.belts(game, bx, by, 8, d)
        fc.drain(game, end[0], end[1])
        return x, y, end

    for slot, (side, productivity, copper_rows, expected) in enumerate([
            ("parallel", 0.0, 0, {"right": {"iron-ore": 0.5}}),
            ("west", 0.0, 0, {"left": {"iron-ore": 0.5}}),
            ("east", 0.0, 0, {"right": {"iron-ore": 0.5}}),
            ("parallel", 0.2, 0, {"right": {"iron-ore": 0.6}}),
            ("parallel", 0.0, 2, {"right": {"iron-ore": 0.3, "copper-ore": 0.2}})]):
        if only is not None and slot != only:
            continue
        x, y, end = layout(slot, side, productivity, copper_rows)
        result = game.call("flow_report", x - 1, y - 1, x + 22, y + 16)
        last = tile(result, end[0], end[1])
        fine = True
        for lane, items in expected.items():
            flow = last[lane]["flow"] if isinstance(last[lane]["flow"], dict) else {}
            for item, rate in items.items():
                fine = fine and near(flow.get(item), rate, 0.03)
        other = "left" if "right" in expected else "right"
        fine = fine and total(last[other]["flow"]) < 0.01
        t.check(f"the model: a drill {side}, productivity {productivity}, {copper_rows} rows of copper gives {expected}", fine, f"{last} {result['notes']}")
        if copper_rows:
            # (a drill goes through the ores under it in turn, in long runs: the proportions show over ten minutes, not over one)
            game.run("game.speed = 100")
            game.wait_ticks(1200)
            game.call("supply_removed", end[0], end[1], True)
            game.wait_ticks(36000)
            taken = game.call("supply_removed", end[0], end[1], False)
            measured = {lane: {k: v / 600.0 for k, v in taken[lane].items()} if isinstance(taken[lane], dict) else {} for lane in ("left", "right")}
        else:
            was = fc.MEASURE
            fc.MEASURE = 5400  # (a long window: a drill takes a while to start)
            measured, = fc.run_and_read(game, [end])
            fc.MEASURE = was
        game_fine = True
        for lane, items in expected.items():
            for item, rate in items.items():
                game_fine = game_fine and near(measured[lane].get(item, 0), rate, 0.07)
        t.check("and the game gives the same", game_fine, str(measured))


def mining_layout(slot):
    """One drill layout of `mining` as a step of its own (each has its own place and sets the productivity it needs), so the shards of the
    suite can take them apart: the five together took 170 s beside other games."""
    def step(game):
        mining(game, slot)
    step.__name__ = f"mining_{slot}"
    return step


MINING = [mining_layout(slot) for slot in range(5)]


def fuel(game):
    # A stone furnace burns coal as it smelts: 90 kW over 4 MJ a coal, 3.2 s a plate, so 0.072 coal a plate and 0.0225 coal a second (measured: 0.0217).
    # Ore 3 a second and coal 1 a second on the two lanes of a belt; the furnace takes 0.3125 ore and 0.0225 coal.
    x, y = BASE[0], BASE[1] + 330
    game.run("game.surfaces.nauvis.request_to_generate_chunks({x=%s, y=%s}, 3) game.surfaces.nauvis.force_generate_chunk_requests()" % (x + 10, y + 7))
    fc.clear(game, x, y, 20, 12)
    fc.belts(game, x + 1, y + 0.5, 9)
    fc.drain(game, x + 10.5, y + 0.5)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["iron-ore"], ["coal"], 3, 1)
    game.run("game.surfaces.nauvis.create_entity{name = 'stone-furnace', position = {x = %s, y = %s}, force = game.forces.player}" % (x + 6, y + 3))
    fc.place_inserter(game, "fast-inserter", x + 5.5, y + 1.5, "stone-furnace")
    fc.place(game, "infinity-chest", x + 5.5, y + 5.5, "north",
             "e.infinity_container_filters = {{name = 'iron-plate', count = 0, mode = 'exactly', index = 1}}")
    fc.place_inserter(game, "fast-inserter", x + 5.5, y + 4.5, "infinity-chest")
    fc.place(game, "small-electric-pole", x + 7.5, y + 1.5)
    fc.place(game, "small-electric-pole", x + 7.5, y + 4.5)
    game.run("local e = game.surfaces.nauvis.create_entity{name = 'electric-energy-interface', position = {x = %s, y = %s}, force = game.forces.player} "
             "e.electric_buffer_size = 1e10 e.power_production = 1e9 / 60 e.power_usage = 0" % (x + 10, y + 3))
    game.wait_ticks(1800)
    result = game.call("flow_report", x - 1, y - 1, x + 12, y + 8)
    last = tile(result, x + 10.5, y + 0.5)
    flow = lambda lane: last[lane]["flow"] if isinstance(last[lane]["flow"], dict) else {}
    t.check("the model: the furnace takes 0.3125 ore and 0.0225 coal a second", near(flow("left").get("iron-ore"), 2.6875, 0.02) and near(flow("right").get("coal"), 0.9775, 0.005),
            f"{last} {result['notes']}")
    was = fc.MEASURE
    fc.MEASURE = 5400
    measured, = fc.run_and_read(game, [(x + 10.5, y + 0.5)])
    fc.MEASURE = was
    t.check("and the game agrees", near(measured["left"].get("iron-ore", 0), 2.6875, 0.08) and near(measured["right"].get("coal", 0), 0.9775, 0.03), str(measured))


def furnace_without_recipe(game):
    # A furnace that has not smelted yet has no recipe; the model gives it the one of the ore on the belt beside it, so what it works out
    # before the first ore arrives is what the game then does (see `fuel`: 0.3125 ore and 0.0225 coal a second, 0.3125 plates).
    x, y = BASE[0], BASE[1] + 345
    game.run("game.surfaces.nauvis.request_to_generate_chunks({x=%s, y=%s}, 3) game.surfaces.nauvis.force_generate_chunk_requests()" % (x + 10, y + 7))
    fc.clear(game, x, y, 20, 12)
    fc.belts(game, x + 1, y + 0.5, 9)
    fc.drain(game, x + 10.5, y + 0.5)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["iron-ore"], ["coal"], 3, 1)
    game.run("game.surfaces.nauvis.create_entity{name = 'stone-furnace', position = {x = %s, y = %s}, force = game.forces.player}" % (x + 6, y + 3))
    fc.place_inserter(game, "fast-inserter", x + 5.5, y + 1.5, "stone-furnace")
    fc.place(game, "infinity-chest", x + 5.5, y + 5.5, "north",
             "e.infinity_container_filters = {{name = 'iron-plate', count = 0, mode = 'exactly', index = 1}}")
    fc.place_inserter(game, "fast-inserter", x + 5.5, y + 4.5, "infinity-chest")
    result = game.call("flow_report", x - 1, y - 1, x + 12, y + 8)
    had = game.run("local f = game.surfaces.nauvis.find_entities_filtered{name = 'stone-furnace', position = {%s, %s}, radius = 1}[1] "
                   "rcon.print(tostring(f and f.get_recipe() or 'none'))" % (x + 6, y + 3)).strip()
    last = tile(result, x + 10.5, y + 0.5)
    flow = lambda lane: last[lane]["flow"] if isinstance(last[lane]["flow"], dict) else {}
    t.check("the furnace has no recipe yet, and the model still has it take 0.3125 ore a second",
            had == "none" and near(flow("left").get("iron-ore"), 2.6875, 0.02), f"{had} {last} {result['notes']}")


def drills_and_furnaces(game):
    # Two electric drills on one side of a belt (1 ore a second, on the near lane), coal on the other lane, and two stone furnaces taking from it
    # (0.3125 ore and 0.0225 coal a second each): what reaches the end is 1 - 0.625 = 0.375 ore and 1 - 0.045 = 0.955 coal.
    x0, k = BASE[0], int(BASE[1]) + 360
    game.run("game.surfaces.nauvis.request_to_generate_chunks({x=%s, y=%s}, 3) game.surfaces.nauvis.force_generate_chunk_requests()" % (x0 + 8, k))
    fc.clear(game, x0, k - 6, 18, 14)
    game.run("local s = game.surfaces.nauvis for dx = 1, 11 do for dy = -5, 0 do s.create_entity{name = 'iron-ore', position = {x = %s + dx, y = %s + dy}, amount = 1000000} end end" % (x0, k))
    game.run("game.forces.player.mining_drill_productivity_bonus = 0")
    fc.belts(game, x0 + 0.5, k + 0.5, 15)
    fc.drain(game, x0 + 15.5, k + 0.5)
    fc.supply(game, x0 - 0.5, k + 0.5, "east", [], ["coal"], 0, 1)
    for cx in (x0 + 3.5, x0 + 8.5):
        game.run("game.surfaces.nauvis.create_entity{name = 'electric-mining-drill', position = {x = %s, y = %s}, direction = defines.direction.south, force = game.forces.player}" % (cx, k - 1.5))
    for fx in (x0 + 4, x0 + 9):
        game.run("game.surfaces.nauvis.create_entity{name = 'stone-furnace', position = {x = %s, y = %s}, force = game.forces.player}" % (fx, k + 3))
        fc.place_inserter(game, "fast-inserter", fx - 0.5, k + 1.5, "stone-furnace")
        fc.place(game, "infinity-chest", fx - 0.5, k + 5.5, "north", "e.infinity_container_filters = {{name = 'iron-plate', count = 0, mode = 'exactly', index = 1}}")
        fc.place_inserter(game, "fast-inserter", fx - 0.5, k + 4.5, "infinity-chest")
    fc.place(game, "medium-electric-pole", x0 + 6.5, k + 1.5)
    game.run("local e = game.surfaces.nauvis.create_entity{name = 'electric-energy-interface', position = {x = %s, y = %s}, force = game.forces.player} "
             "e.electric_buffer_size = 1e10 e.power_production = 1e9 / 60 e.power_usage = 0" % (x0 + 7, k + 5))
    game.wait_ticks(1800)
    result = game.call("flow_report", x0 - 2, k - 7, x0 + 18, k + 8)
    last = tile(result, x0 + 15.5, k + 0.5)
    flow = lambda lane: last[lane]["flow"] if isinstance(last[lane]["flow"], dict) else {}
    t.check("the model: ore 0.375 and coal 0.955 reach the end", near(flow("left").get("iron-ore"), 0.375, 0.03) and near(flow("right").get("coal"), 0.955, 0.01),
            f"{last} {result['notes']}")
    was = fc.MEASURE
    fc.MEASURE = 7200
    measured, = fc.run_and_read(game, [(x0 + 15.5, k + 0.5)])
    fc.MEASURE = was
    t.check("and the game agrees", near(measured["left"].get("iron-ore", 0), 0.375, 0.1) and near(measured["right"].get("coal", 0), 0.955, 0.04), str(measured))


def fluid(game):
    # An assembling machine filling barrels takes 50 water a barrel. Water from an infinity pipe at 25 a second makes 0.5 barrels a second, whatever
    # the 3 empty barrels a second on the belt could do (the machine itself could do 3.75): 2.5 empty barrels a second reach the end of the belt.
    x, y = BASE[0], BASE[1] + 400
    game.run("game.surfaces.nauvis.request_to_generate_chunks({x=%s, y=%s}, 3) game.surfaces.nauvis.force_generate_chunk_requests()" % (x + 10, y + 7))
    fc.clear(game, x, y, 20, 12)
    fc.belts(game, x + 1, y + 0.5, 10)
    fc.drain(game, x + 11.5, y + 0.5)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["barrel"], [], 3, 0)
    game.run("local m = game.surfaces.nauvis.create_entity{name = 'assembling-machine-2', position = {x = %s, y = %s}, force = game.forces.player} game.forces.player.enable_all_recipes() m.set_recipe('water-barrel')" % (x + 6.5, y + 3.5))
    fc.place_inserter(game, "fast-inserter", x + 7.5, y + 1.5, "assembling-machine-2")
    game.call("pipe_rate_setup", x + 6, y + 1, "water", 25, True)  # (the machine's water connection is at the middle of its north side)
    fc.place(game, "infinity-chest", x + 6.5, y + 6.5, "north", "e.infinity_container_filters = {{name = 'water-barrel', count = 0, mode = 'exactly', index = 1}}")
    fc.place_inserter(game, "fast-inserter", x + 6.5, y + 5.5, "infinity-chest")
    fc.place(game, "medium-electric-pole", x + 9.5, y + 3.5)
    game.run("local e = game.surfaces.nauvis.create_entity{name = 'electric-energy-interface', position = {x = %s, y = %s}, force = game.forces.player} "
             "e.electric_buffer_size = 1e10 e.power_production = 1e9 / 60 e.power_usage = 0" % (x + 12, y + 4))
    game.wait_ticks(1800)
    result = game.call("flow_report", x - 1, y - 1, x + 14, y + 9)
    last = tile(result, x + 11.5, y + 0.5)
    flow = lambda lane: last[lane]["flow"] if isinstance(last[lane]["flow"], dict) else {}
    t.check("the model: 0.5 barrels a second are filled, 2.5 empty ones reach the end", near(flow("left").get("barrel"), 2.5, 0.05), f"{last} {result['notes']} {result['machines']}")
    was = fc.MEASURE
    fc.MEASURE = 5400
    measured, = fc.run_and_read(game, [(x + 11.5, y + 0.5)])
    fc.MEASURE = was
    t.check("and the game agrees", near(measured["left"].get("barrel", 0), 2.5, 0.12), str(measured))


def pumpjack(game):
    # A pumpjack on a full spring (300000) pumps 10 crude oil a second. An assembling machine filling crude-oil barrels takes 50 a barrel, so
    # 0.2 barrels a second are filled: 2.8 of the 3 empty barrels a second reach the end of the belt.
    x, y = BASE[0], BASE[1] + 520
    game.run("game.surfaces.nauvis.request_to_generate_chunks({x=%s, y=%s}, 3) game.surfaces.nauvis.force_generate_chunk_requests()" % (x + 10, y + 7))
    fc.clear(game, x, y, 20, 12)
    fc.belts(game, x + 1, y + 0.5, 10)
    fc.drain(game, x + 11.5, y + 0.5)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["barrel"], [], 3, 0)
    game.run("local s = game.surfaces.nauvis game.forces.player.enable_all_recipes() "
             "local m = s.create_entity{name = 'assembling-machine-2', position = {x = %s, y = %s}, force = game.forces.player} m.set_recipe('crude-oil-barrel') "
             "s.create_entity{name = 'crude-oil', position = {x = %s, y = %s}, amount = 300000} "
             "s.create_entity{name = 'pumpjack', position = {x = %s, y = %s}, direction = defines.direction.north, force = game.forces.player} "
             "for dx = 3.5, 6.5 do s.create_entity{name = 'pipe', position = {x = %s + dx, y = %s}, force = game.forces.player} end"
             % (x + 6.5, y + 3.5, x + 2.5, y + 3.5, x + 2.5, y + 3.5, x, y + 1.5))
    fc.place_inserter(game, "fast-inserter", x + 7.5, y + 1.5, "assembling-machine-2")
    fc.place(game, "infinity-chest", x + 6.5, y + 6.5, "north", "e.infinity_container_filters = {{name = 'crude-oil-barrel', count = 0, mode = 'exactly', index = 1}}")
    fc.place_inserter(game, "fast-inserter", x + 6.5, y + 5.5, "infinity-chest")
    fc.place(game, "medium-electric-pole", x + 4.5, y + 5.5)
    fc.place(game, "medium-electric-pole", x + 9.5, y + 3.5)
    game.run("local e = game.surfaces.nauvis.create_entity{name = 'electric-energy-interface', position = {x = %s, y = %s}, force = game.forces.player} "
             "e.electric_buffer_size = 1e10 e.power_production = 1e9 / 60 e.power_usage = 0" % (x + 12, y + 4))
    game.wait_ticks(1800)
    result = game.call("flow_report", x - 1, y - 1, x + 14, y + 9)
    last = tile(result, x + 11.5, y + 0.5)
    flow = lambda lane: last[lane]["flow"] if isinstance(last[lane]["flow"], dict) else {}
    t.check("the model: 0.2 barrels a second are filled, 2.8 empty ones reach the end", near(flow("left").get("barrel"), 2.8, 0.05), f"{last} {result['notes']} {result['machines']}")
    was = fc.MEASURE
    fc.MEASURE = 5400
    measured, = fc.run_and_read(game, [(x + 11.5, y + 0.5)])
    fc.MEASURE = was
    t.check("and the game agrees", near(measured["left"].get("barrel", 0), 2.8, 0.12), str(measured))


def boiler(game):
    # A boiler burns 1.8 MW: 0.45 coal a second (4 MJ a piece) for 60 steam a second, when the steam has somewhere to go (an unset infinity pipe
    # takes it away). Of 1 coal a second on the belt, 0.55 reach the end.
    x, y = BASE[0], BASE[1] + 560
    game.run("game.surfaces.nauvis.request_to_generate_chunks({x=%s, y=%s}, 3) game.surfaces.nauvis.force_generate_chunk_requests()" % (x + 10, y + 7))
    fc.clear(game, x, y, 20, 12)
    fc.belts(game, x + 1, y + 0.5, 10)
    fc.drain(game, x + 11.5, y + 0.5)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["coal"], [], 1, 0)
    game.run("game.surfaces.nauvis.create_entity{name = 'boiler', position = {x = %s, y = %s}, direction = defines.direction.north, force = game.forces.player}" % (x + 6.5, y + 3.0))
    fc.place_inserter(game, "fast-inserter", x + 7.5, y + 1.5, "boiler")
    game.run("game.surfaces.nauvis.create_entity{name = 'pipe', position = {x = %s, y = %s}, force = game.forces.player}" % (x + 4.5, y + 3.5))
    game.call("pipe_rate_setup", x + 4, y + 2, "water", 100, True)  # (an infinity pipe joins the pipe below it, as at the plant of the test above)
    game.call("pipe_rate_setup", x + 6, y + 1, None, 0, True)
    fc.place(game, "medium-electric-pole", x + 9.5, y + 2.5)
    game.run("local e = game.surfaces.nauvis.create_entity{name = 'electric-energy-interface', position = {x = %s, y = %s}, force = game.forces.player} "
             "e.electric_buffer_size = 1e10 e.power_production = 1e9 / 60 e.power_usage = 0" % (x + 12, y + 4))
    game.wait_ticks(1800)
    result = game.call("flow_report", x - 1, y - 1, x + 14, y + 9)
    last = tile(result, x + 11.5, y + 0.5)
    flow = lambda lane: last[lane]["flow"] if isinstance(last[lane]["flow"], dict) else {}
    t.check("the model: 0.45 coal a second is burned, 0.55 reach the end", near(flow("left").get("coal"), 0.55, 0.03), f"{last} {result['notes']} {result['machines']}")
    was = fc.MEASURE
    fc.MEASURE = 5400
    measured, = fc.run_and_read(game, [(x + 11.5, y + 0.5)])
    fc.MEASURE = was
    t.check("and the game agrees", near(measured["left"].get("coal", 0), 0.55, 0.06), str(measured))


def plastic(game):
    # A chemical plant makes plastic: 1 coal and 20 petroleum gas a second for 2 plastic, one craft a second at most. Gas from an infinity pipe at
    # 10 a second makes 0.5 crafts: 0.5 coal a second leave the belt (2.5 of 3 reach its end) and 1 plastic a second comes out.
    x, y = BASE[0], BASE[1] + 420
    game.run("game.surfaces.nauvis.request_to_generate_chunks({x=%s, y=%s}, 3) game.surfaces.nauvis.force_generate_chunk_requests()" % (x + 10, y + 7))
    fc.clear(game, x, y, 22, 16)
    game.run("game.forces.player.enable_all_recipes() local m = game.surfaces.nauvis.create_entity{name = 'chemical-plant', position = {x = %s, y = %s}, force = game.forces.player} m.set_recipe('plastic-bar')" % (x + 6.5, y + 3.5))
    # the water, gas ... connection of the plant: a ring of pipes shows where the first input fluidbox joins
    spot = game.run("local s = game.surfaces.nauvis local m = s.find_entities_filtered{name = 'chemical-plant', position = {%s, %s}, radius = 2}[1] "
                    "local ring = {} for dx = 5.5, 7.5 do ring[#ring + 1] = s.create_entity{name = 'pipe', position = {x = %s + dx - 5.5, y = %s}, force = game.forces.player} "
                    "ring[#ring + 1] = s.create_entity{name = 'pipe', position = {x = %s + dx - 5.5, y = %s}, force = game.forces.player} end "
                    "for dy = 2.5, 4.5 do ring[#ring + 1] = s.create_entity{name = 'pipe', position = {x = %s, y = %s + dy}, force = game.forces.player} "
                    "ring[#ring + 1] = s.create_entity{name = 'pipe', position = {x = %s, y = %s + dy}, force = game.forces.player} end "
                    "local n = m.get_fluid_box_neighbours(1)[1] local px, py = n.entity.position.x, n.entity.position.y for _, p in pairs(ring) do p.destroy() end rcon.print(px .. ' ' .. py)"
                    % (x + 6.5, y + 3.5, x + 5.5, y + 1.5, x + 5.5, y + 5.5, x + 4.5, y, x + 8.5, y)).split()
    gx, gy = float(spot[0]), float(spot[1])
    fc.belts(game, x + 1, y + 0.5, 12)
    fc.drain(game, x + 13.5, y + 0.5)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["coal"], [], 3, 0)
    fc.place_inserter(game, "fast-inserter", x + 6.5, y + 1.5, "chemical-plant")  # (the middle of the north side: the fluid connections are beside it)
    game.call("pipe_rate_setup", int(gx - 0.5), int(gy - 0.5), "petroleum-gas", 10, True)
    fc.belts(game, x + 3, y + 6.5, 10)
    fc.drain(game, x + 13.5, y + 6.5)
    fc.place_inserter(game, "fast-inserter", x + 6.5, y + 5.5, "transport-belt")
    fc.place(game, "medium-electric-pole", x + 9.5, y + 3.5)  # (its supply area, 7 by 7, must overlap the inserters at x + 6.5)
    game.run("local e = game.surfaces.nauvis.create_entity{name = 'electric-energy-interface', position = {x = %s, y = %s}, force = game.forces.player} "
             "e.electric_buffer_size = 1e10 e.power_production = 1e9 / 60 e.power_usage = 0" % (x + 12, y + 4))
    game.wait_ticks(1800)
    result = game.call("flow_report", x - 1, y - 1, x + 16, y + 10)
    coal_end = tile(result, x + 13.5, y + 0.5)
    plastic_end = tile(result, x + 13.5, y + 6.5)
    flow = lambda tl, lane: tl[lane]["flow"] if isinstance(tl[lane]["flow"], dict) else {}
    plastic_model = total(flow(plastic_end, "left")) + total(flow(plastic_end, "right"))
    t.check("the model: 0.5 coal a second is used and 1 plastic a second comes out", near(flow(coal_end, "left").get("coal"), 2.5, 0.05) and near(plastic_model, 1.0, 0.05),
            f"{coal_end} {plastic_end} {result['notes']} {result['machines']}")
    was = fc.MEASURE
    fc.MEASURE = 5400
    measured_coal, measured_plastic = fc.run_and_read(game, [(x + 13.5, y + 0.5), (x + 13.5, y + 6.5)])
    fc.MEASURE = was
    plastic_game = sum(measured_plastic["left"].values()) + sum(measured_plastic["right"].values())
    t.check("and the game agrees", near(measured_coal["left"].get("coal", 0), 2.5, 0.12) and near(plastic_game, 1.0, 0.1), f"{measured_coal} {measured_plastic}")


def sideload_priority(game):
    # A belt with both lanes full side-loads onto another from the south: only its west (upstream) lane gets on, as measured.
    x, y = BASE[0], BASE[1] + 150
    fc.clear(game, x, y, 14, 12)
    fc.belts(game, x + 1, y + 4.5, 10)
    fc.belts(game, x + 5.5, y + 8.5, 4, "north")
    fc.supply(game, x + 5.5, y + 9.5, "north", ["iron-plate"], ["copper-plate"], 0, 0)
    fc.drain(game, x + 11.5, y + 4.5)
    result = report(game, x, y, 14, 12)
    last = tile(result, x + 10.5, y + 4.5)
    right = last["right"]["flow"] if isinstance(last["right"]["flow"], dict) else {}
    t.check("a side-load with both lanes full lets only the upstream-side lane on", near(right.get("iron-plate"), 7.5) and not right.get("copper-plate"), str(last))


def display(game):
    ox, oy = BASE[0] + 100, BASE[1] + 100
    game.call("clear_area", ox - 5, oy - 5, ox + 40, oy + 40)
    game.call("place", "transport-belt", ox + 4.5, oy + 4.5, 0)
    design = game.call("create_design", "Flow display", ox + 4, oy + 4, ox + 8, oy + 8)["id"]
    t.check("the design opens", game.call("lab_open_player", design).get("ok") is True)
    origin = game.call("lab_origin", design)
    x, y = origin["x"] + 10, origin["y"] + 10
    game.run("local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force "
             "for i = 1, 4 do s.create_entity{name = 'transport-belt', position = {x = %s + i, y = %s}, direction = defines.direction.east, force = f} end"
             % (x + 0.5, y + 0.5))
    game.call("supply_make", x + 0.5, y + 0.5, "east", ["iron-plate"], [], 5, 0, "living-blueprints-lab")
    t.wait_until(lambda: game.call("flow_marks")["texts"], 10)
    texts = game.call("flow_marks")["texts"]
    t.check("a belt that simply ends is a dead end: nothing arrives, and what could is shown beside it", any("flow-dead-end" in s for s in texts)
            and any("5" in s and "flow-up-to" in s for s in texts), str(texts))
    # A drain (a supply tile with nothing chosen, as Wire up places) at the end takes everything.
    game.call("supply_make", x + 5.5, y + 0.5, "east", [], [], 0, 0, "living-blueprints-lab")
    t.wait_until(lambda: any("[item=iron-plate] 5/s" in s for s in game.call("flow_marks")["texts"]), 10)
    texts = game.call("flow_marks")["texts"]
    t.check("with a drain at the end, 5 a second arrive", any("[item=iron-plate] 5/s" in s for s in texts), str(texts))
    # A belt that only brings plates to an inserter, which takes them all into a chest, and ends after it: no dead end there (the design's own
    # lone belt stays one).
    dead_ends = lambda: sum("flow-dead-end" in s for s in game.call("flow_marks")["texts"])
    game.run("local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force "
             "for i = 1, 3 do s.create_entity{name = 'transport-belt', position = {x = %s + i, y = %s}, direction = defines.direction.east, force = f} end "
             "local ins = s.create_entity{name = 'fast-inserter', position = {x = %s, y = %s}, direction = defines.direction.north, force = f} "
             "if ins.pickup_position.y > ins.position.y then ins.direction = defines.direction.south end "
             "s.create_entity{name = 'wooden-chest', position = ins.drop_position, force = f}"
             % (x + 0.5, y + 14.5, x + 2.5, y + 15.5))
    game.call("supply_make", x + 0.5, y + 14.5, "east", ["iron-plate"], [], 1, 0, "living-blueprints-lab")
    game.wait_ticks(300)
    texts = game.call("flow_marks")["texts"]
    t.check("a belt an inserter empties, ending after it, is no dead end", dead_ends() == 1, texts)
    # (and without the inserter it is one again)
    game.run("for _, e in pairs(game.surfaces['living-blueprints-lab'].find_entities_filtered{name = {'fast-inserter', 'wooden-chest'}}) do e.destroy() end")
    t.wait_until(lambda: dead_ends() == 2, 10)
    t.check("without the inserter that belt is a dead end again", dead_ends() == 2, game.call("flow_marks")["texts"])

    # A splitter's priority changed with nothing built or removed shows within a few seconds, not after half a minute.
    game.run("local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force "
             "for dy = 0, 1 do for i = 1, 2 do s.create_entity{name = 'transport-belt', position = {x = %s + 7 + i, y = %s + dy}, direction = defines.direction.east, force = f} end end"
             % (x + 0.5, y + 4.5))
    game.run("local s = game.surfaces['living-blueprints-lab'] "
             "s.create_entity{name = 'transport-belt', position = {x = %s + 6, y = %s}, direction = defines.direction.east, force = game.players[1].force} "
             "s.create_entity{name = 'splitter', position = {x = %s + 7, y = %s + 0.5}, direction = defines.direction.east, force = game.players[1].force}"
             % (x + 0.5, y + 4.5, x + 0.5, y + 4.5))
    game.call("supply_make", x + 0.5 + 5, y + 4.5, "east", ["iron-plate"], [], 5, 0, "living-blueprints-lab")
    game.call("supply_make", x + 0.5 + 10, y + 4.5, "east", [], [], 0, 0, "living-blueprints-lab")
    game.call("supply_make", x + 0.5 + 10, y + 5.5, "east", [], [], 0, 0, "living-blueprints-lab")
    # (each end's own figure is in the ends of the summary)
    def halves():
        return [e for e in game.call("lab_flow_summary").get("ends", []) if "2.5/s" in (e.get("arriving") or "")]
    t.wait_until(lambda: len(halves()) >= 2, 10)
    t.check("a splitter shares the 5 a second evenly between two drains", len(halves()) >= 2, str(game.call("lab_flow_summary").get("ends")))
    # (ends facing east or west each have their own label beside their belt: merged, a dead end and the belt beside it read as one figure)
    marks = game.call("flow_marks")["texts"]
    t.check("and the two drains side by side each have their own label", sum(1 for m in marks if "2.5/s" in m) >= 2
            and not any("lb.flow-on-belts" in m for m in marks), str(marks))
    game.run("local s = game.surfaces['living-blueprints-lab'] for _, e in pairs(s.find_entities_filtered{name = 'splitter'}) do e.splitter_output_priority = 'left' end")
    def job_state():
        return game.rcon.command("/sc __living-blueprints__ local o = storage.lb.lab.open[1] local j = o and o.flow_job rcon.print(serpent.line({tick = game.tick, "
                        "units = storage.lb.flow_units_override, belts = storage.lb.flow_max_belts_override, parts = storage.lb.parts_per_step, "
                        "job = j and {slice = j.slice, reads = j.reads, graph = j.graph ~= nil, quick = j.quick_done, quick_yields = j.quick_yields, "
                        "yields = j.yields, solved = j.solved, changed = j.changed}}))").strip()
    t.check("a changed output priority shows within 3 seconds", t.wait_until(lambda: not halves(), 3),
            [game.call("flow_marks")["texts"], job_state()])

    # The same figures when the work is done a slice at a time, also when what is only in memory is lost half way (a save and load, a player who
    # joins late): the job is made again from what the save holds and ends on the same tick.
    game.call("flow_set_units", 1)
    game.run("local s = game.surfaces['living-blueprints-lab'] for _, e in pairs(s.find_entities_filtered{name = 'splitter'}) do e.splitter_output_priority = 'right' end")
    # (the quick estimate comes first, a unit a tick too: about 400 ticks for this layout, more than 10 s where the machine is busy with other
    # games. Its slices are counted apart, in quick_yields: so the real solving is waited for by the ticks the game ran, not the seconds)
    t.wait_until(lambda: "quick = true" in job_state() or not game.call("flow_job")["active"], 40)
    t.check("a changed design starts a job that is done in slices", t.wait_until(lambda: game.call("flow_job")["active"] and game.call("flow_job")["yields"] > 3, 10),
            [game.call("flow_job"), job_state()])
    before = game.call("flow_job")["yields"]
    game.call("flow_forget")
    t.check("and it goes on after what was in memory is lost", t.wait_until(lambda: game.call("flow_job")["yields"] > before + 2 or not game.call("flow_job")["active"], 10),
            str(game.call("flow_job")))
    game.call("flow_set_units", 0)
    t.check("and ends, with the same figures as before", t.wait_until(lambda: not game.call("flow_job")["active"], 20)
            and any("2.5/s" in m for m in game.call("flow_marks")["texts"]) is False, str(game.call("flow_marks")["texts"]))


def in_line(game):
    # An inserter behind a belt, in line with it, drops on its right lane (measured: also for a belt that faces the inserter).
    x, y = BASE[0], BASE[1] + 360
    game.run("game.surfaces.nauvis.request_to_generate_chunks({x=%s, y=%s}, 3) game.surfaces.nauvis.force_generate_chunk_requests()" % (x + 10, y + 7))
    fc.clear(game, x, y, 20, 12)
    fc.place(game, "infinity-chest", x + 5.5, y + 0.5, "north",
             "e.infinity_container_filters = {{name = 'iron-plate', count = 100, mode = 'at-least', index = 1}}")
    fc.place(game, "inserter", x + 5.5, y + 1.5, "north")
    fc.belts(game, x + 5.5, y + 2.5, 5, "south")
    fc.drain(game, x + 5.5, y + 7.5)
    fc.place(game, "small-electric-pole", x + 6.5, y + 1.5)
    game.run("local e = game.surfaces.nauvis.create_entity{name = 'electric-energy-interface', position = {x = %s, y = %s}, force = game.forces.player} "
             "e.electric_buffer_size = 1e10 e.power_production = 1e9 / 60 e.power_usage = 0" % (x + 9, y + 3))
    game.wait_ticks(600)
    result = game.call("flow_report", x - 1, y - 1, x + 12, y + 9)
    last = tile(result, x + 5.5, y + 7.5)
    t.check("the model puts the inserter's items on the right lane of a belt in line with it", total(last["right"]["flow"]) > 0.5 and total(last["left"]["flow"]) < 0.01, str(last))
    was = fc.MEASURE
    fc.MEASURE = 3600
    measured, = fc.run_and_read(game, [(x + 5.5, y + 7.5)])
    fc.MEASURE = was
    t.check("and the game agrees", sum(measured["right"].values()) > 0.5 and sum(measured["left"].values()) < 0.05, str(measured))


def cached_figures(game):
    # A change undone shows the figures of before at once, from those kept of the last states (lab_flow.cache_put), not worked out again.
    game.call("wire_state_run", "close")  # (the editing area of the step before may still be open)
    game.call("ensure_character")
    ox, oy = BASE[0] + 140, BASE[1] + 100
    game.call("clear_area", ox - 5, oy - 5, ox + 20, oy + 20)
    game.call("place", "transport-belt", ox + 4.5, oy + 4.5, 0)
    design = game.call("create_design", "Cached figures", ox + 4, oy + 4, ox + 8, oy + 8)["id"]
    t.check("the design for the kept figures opens", game.call("lab_open_player", design).get("ok") is True)
    origin = game.call("lab_origin", design)
    x, y = origin["x"] + 10, origin["y"] + 10
    lab = "living-blueprints-lab"
    game.run("local s = game.surfaces['%s'] local f = game.players[1].force "
             "for i = 1, 4 do s.create_entity{name = 'transport-belt', position = {x = %s + i, y = %s}, direction = defines.direction.east, force = f} end"
             % (lab, x + 0.5, y + 0.5))
    game.call("supply_make", x + 0.5, y + 0.5, "east", ["iron-plate"], [], 5, 0, lab)
    game.call("supply_make", x + 5.5, y + 0.5, "east", [], [], 0, 0, lab)
    arriving = lambda rate: any("[item=iron-plate] %s/s" % rate in s for s in game.call("flow_marks")["texts"])
    debug = lambda: game.last_flow_report().get("debug") or {}

    def supply(rate):
        game.run("local s = game.surfaces['%s'] for _, e in pairs(s.find_entities_filtered{name = 'lb-supply', position = {%s, %s}, radius = 0.4}) do "
                 "e.destroy() end" % (lab, x + 0.5, y + 0.5))
        game.call("supply_make", x + 0.5, y + 0.5, "east", ["iron-plate"], [], rate, 0, lab)
    t.check("5 a second arrive", t.wait_until(lambda: arriving(5) and not debug().get("job"), 15), str(game.call("flow_marks")["texts"]))
    supply(3)
    t.check("the supply set to 3 a second: 3 arrive", t.wait_until(lambda: arriving(3) and not debug().get("job"), 15), str(game.call("flow_marks")["texts"]))
    hits = debug().get("cache_hits") or 0
    supply(5)
    t.check("set back to 5, the 5 a second show at once, from the figures kept", t.wait_until(lambda: arriving(5), 1), str(game.call("flow_marks")["texts"]))
    state = debug()
    t.check("not worked out again: no work under way, one figure taken from those kept", (state.get("cache_hits") or 0) == hits + 1 and not state.get("job")
            and not state.get("stale"), state)
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def async_open(game):
    # A very large design opens a few steps at a time with a bar, not all in one tick, and ends up the same as when it opens at once.
    game.call("wire_state_run", "close")  # (the editing area of the step before is still open)
    game.call("ensure_character")
    ox, oy = BASE[0] + 200, BASE[1] + 300
    game.call("clear_area", ox - 5, oy - 5, ox + 80, oy + 80)
    game.run("local s = game.surfaces.nauvis local f = game.forces.player for x = 0, 59 do for y = 0, 66 do "
             "s.create_entity{name = 'transport-belt', position = {x = %s + x + 0.5, y = %s + y + 0.5}, direction = defines.direction.east, force = f} end end"
             % (ox, oy))
    design = game.call("create_design", "Many belts", ox, oy, ox + 60, oy + 67)["id"]
    started = game.call("lab_open_player_async", design)
    t.check("a large design starts to open", started.get("ok") is True, str(started))
    seen = {"bar": False, "steps": 0}

    def done():
        state = game.call("lab_opening")
        seen["bar"] = seen["bar"] or state.get("bar")
        seen["steps"] += 1
        return state.get("open")
    t.check("and ends up open", t.wait_until(done, 60, 0.05), str(game.call("lab_opening")))
    t.check("after more than one step (the bar was up while it went on)", seen["steps"] > 1, str(seen))
    count = int(game.run("local p = game.players[1] local s = game.surfaces['living-blueprints-lab'] "
                         "rcon.print(s.count_entities_filtered{name = 'transport-belt', force = p.force})").strip())
    t.check("with all of its belts standing there", count == 60 * 67, str(count))
    # Wiring up goes in steps too, and puts the supply a machine needs on its belt.
    game.run("local s = game.surfaces['living-blueprints-lab'] local p = game.players[1] local o = storage_origin_unused "
             if False else "local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force "
             "local c = game.players[1].position "
             "for i = 0, 5 do s.create_entity{name = 'transport-belt', position = {x = c.x + i + 0.5, y = c.y + 100.5}, direction = defines.direction.east, force = f} end "
             "s.create_entity{name = 'inserter', position = {x = c.x + 3.5, y = c.y + 101.5}, direction = defines.direction.north, force = f} "
             "local m = s.create_entity{name = 'assembling-machine-2', position = {x = c.x + 3.5, y = c.y + 103.5}, force = f} m.set_recipe('iron-gear-wheel')")
    game.wait_ticks(10)
    before = int(game.run("rcon.print(game.surfaces['living-blueprints-lab'].count_entities_filtered{name = 'lb-supply'})").strip())
    t.check("wiring up in steps starts", game.call("wire_async_start").get("ok") is True)
    seen_bar = {"v": False}

    def wired():
        state = game.call("wire_async_state")
        seen_bar["v"] = seen_bar["v"] or state.get("bar")
        return not state.get("wiring")
    t.check("and ends", t.wait_until(wired, 60, 0.05))
    after = int(game.run("rcon.print(game.surfaces['living-blueprints-lab'].count_entities_filtered{name = 'lb-supply'})").strip())
    t.check("with a supply on the belt of the machine", after > before, f"{before} -> {after}")
    # ... and saves the same way, in steps, with the same result as saving at once.
    started = game.call("lab_commit_player_async")
    t.check("saving a large design starts", started.get("ok") is True, str(started))
    steps = {"n": 0}

    def saved():
        state = game.call("lab_committing", design)
        steps["n"] += 1
        return not state.get("committing") and not state.get("open") and state
    final = t.wait_until(saved, 90, 0.05)
    t.check("and ends with the editing area closed and all of the belts in the design", final and final.get("elements") >= 60 * 67 + 8
            and steps["n"] > 1, f"{final} after {steps['n']} looks")


STEPS = [splitter, priority_and_filter, side_load, machine, stores, loop, underground_curve, sideload_priority, underground_sideload, splitter_pickup, curve_pickup, curve_blind,
         linked_belt, *MINING, fuel, drills_and_furnaces, furnace_without_recipe, fluid, pumpjack, boiler, plastic, in_line, display, cached_figures,
         async_open]

# The steps that need the joined player (map labels, the editing area): the others build on the map and read figures, and run_all hands them to
# servers with no client (see run_all.HEADLESS_RUNNERS).
PLAYER_STEPS = {"display", "cached_figures", "async_open"}


def main() -> int:
    with pt.joined_game() as game:
        pt.run_steps(game, STEPS)
    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
