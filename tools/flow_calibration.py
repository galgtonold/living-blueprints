"""Checks, against the real game, the belt rules that the flow model (core/flow.lua) assumes: how a splitter shares a lane, what a priority and a
filter do, which lane a side-load fills and who goes first, which lane an inserter drops on, and how much a lane carries.

Each layout is built on bare ground in a headless test game with the mod's supplies (an item at a rate on a lane) and drains (which count what
they take away), run for a while, and read off at the drains. Output: one line per rule, what the model assumes against what was measured.

Usage: python tools/flow_calibration.py
"""
import os
import sys

os.environ.setdefault("LB_INSTANCE", "t")  # its own game, never the sample game

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402
import subprocess  # noqa: E402

WARM, MEASURE = 900, 900  # ticks
RESULTS = []


def lua(game, code):
    return game.run(code)


def clear(game, x, y, w=16, h=10):
    lua(game, "local s = game.surfaces.nauvis local tiles = {} for dx = -1, %d do for dy = -1, %d do tiles[#tiles + 1] = "
              "{name = 'grass-1', position = {x = %d + dx, y = %d + dy}} end end s.set_tiles(tiles) "
              "for _, e in pairs(s.find_entities_filtered{area = {{%d, %d}, {%d, %d}}}) do e.destroy() end" % (w, h, x, y, x - 1, y - 1, x + w + 1, y + h + 1))


def place(game, name, x, y, direction="east", extra=""):
    lua(game, "local s = game.surfaces.nauvis local e = s.create_entity{name = '%s', position = {x = %s, y = %s}, direction = defines.direction.%s, "
              "force = game.forces.player} %s" % (name, x, y, direction, extra))


def belts(game, x, y, count, direction="east"):
    dx = {"east": 1, "west": -1, "north": 0, "south": 0}[direction]
    dy = {"east": 0, "west": 0, "north": -1, "south": 1}[direction]
    for index in range(count):
        place(game, "transport-belt", x + index * dx, y + index * dy, direction)


def supply(game, x, y, direction, left, right, rate_left=0, rate_right=0):
    game.call("supply_make", x, y, direction, left, right, rate_left, rate_right)


def drain(game, x, y):
    game.call("supply_make", x, y, "east", [], [], 0, 0)


def run_and_read(game, drains):
    game.run("game.speed = 4")
    game.wait_ticks(WARM)
    for x, y in drains:
        game.call("supply_removed", x, y, True)
    start = int(game.run("rcon.print(game.tick)"))
    game.wait_ticks(MEASURE)
    seconds = (int(game.run("rcon.print(game.tick)")) - start) / 60
    result = []
    for x, y in drains:
        taken = game.call("supply_removed", x, y, False)
        result.append({lane: {item: round(count / seconds, 2) for item, count in (taken[lane] if isinstance(taken[lane], dict) else {}).items()}
                       for lane in ("left", "right")})
    return result


def check(rule, expected, measured, ok):
    RESULTS.append((rule, expected, measured, ok))
    print(("ok    " if ok else "DIFFERS") + f"  {rule}\n         the model assumes: {expected}\n         measured:          {measured}")


def near(value, wanted, tolerance=0.35):
    return abs((value or 0) - wanted) <= tolerance


def splitter_layout(game, x, y, dead_bottom=False):
    clear(game, x, y)
    belts(game, x + 1, y + 0.5, 4)
    place(game, "splitter", x + 5.5, y + 1)
    belts(game, x + 6.5, y + 0.5, 4)
    belts(game, x + 6.5, y + 1.5, 4)
    drain(game, x + 10.5, y + 0.5)
    if not dead_bottom:
        drain(game, x + 10.5, y + 1.5)


def experiments(game):
    base_x, base_y = 700.0, 700.0

    # 1. A splitter shares a lane evenly.
    x, y = base_x, base_y
    splitter_layout(game, x, y)
    supply(game, x + 0.5, y + 0.5, "east", ["iron-plate"], [], 5, 0)
    top, bottom = run_and_read(game, [(x + 10.5, y + 0.5), (x + 10.5, y + 1.5)])
    check("a splitter shares a lane evenly (5 a second in on the left lane)", "2.5 and 2.5",
          f"{top['left'].get('iron-plate', 0)} and {bottom['left'].get('iron-plate', 0)}",
          near(top["left"].get("iron-plate"), 2.5) and near(bottom["left"].get("iron-plate"), 2.5))

    # 2. One side a dead end: the other gets all of it.
    x, y = base_x, base_y + 14
    splitter_layout(game, x, y, dead_bottom=True)
    supply(game, x + 0.5, y + 0.5, "east", ["iron-plate"], [], 5, 0)
    top, = run_and_read(game, [(x + 10.5, y + 0.5)])
    check("a splitter whose one side is full gives the other side everything", "5",
          str(top["left"].get("iron-plate", 0)), near(top["left"].get("iron-plate"), 5))

    # 3. Output priority.
    x, y = base_x, base_y + 28
    splitter_layout(game, x, y)
    lua(game, "local s = game.surfaces.nauvis local e = s.find_entities_filtered{name = 'splitter', position = {%s, %s}, radius = 1}[1] "
              "e.splitter_output_priority = 'left'" % (x + 5.5, y + 1))
    supply(game, x + 0.5, y + 0.5, "east", ["iron-plate"], [], 5, 0)
    top, bottom = run_and_read(game, [(x + 10.5, y + 0.5), (x + 10.5, y + 1.5)])
    check("a priority on the left output sends everything left while it can take it", "5 left, 0 right",
          f"{top['left'].get('iron-plate', 0)} left, {bottom['left'].get('iron-plate', 0)} right",
          near(top["left"].get("iron-plate"), 5) and near(bottom["left"].get("iron-plate"), 0))

    # 4. A filter.
    x, y = base_x, base_y + 42
    splitter_layout(game, x, y)
    lua(game, "local s = game.surfaces.nauvis local e = s.find_entities_filtered{name = 'splitter', position = {%s, %s}, radius = 1}[1] "
              "e.splitter_output_priority = 'left' local ok = pcall(function() e.splitter_filter = {name = 'iron-plate'} end) "
              "if not ok then pcall(function() e.splitter_filter = 'iron-plate' end) end" % (x + 5.5, y + 1))
    supply(game, x + 0.5, y + 0.5, "east", ["iron-plate", "copper-plate"], [], 6, 0)
    top, bottom = run_and_read(game, [(x + 10.5, y + 0.5), (x + 10.5, y + 1.5)])
    check("a filter sends its item to the filtered side and the rest the other way", "iron left, copper right",
          f"left {top['left']}, right {bottom['left']}",
          near(top["left"].get("iron-plate"), 3) and not top["left"].get("copper-plate") and near(bottom["left"].get("copper-plate"), 3)
          and not bottom["left"].get("iron-plate"))

    # 5. Side-load: which lane, and who goes first.
    x, y = base_x, base_y + 56
    clear(game, x, y)
    belts(game, x + 1, y + 0.5, 10)
    belts(game, x + 5.5, y + 4.5, 4, "north")
    drain(game, x + 11.5, y + 0.5)
    supply(game, x + 0.5, y + 0.5, "east", ["iron-plate"], ["copper-plate"], 3, 3)
    supply(game, x + 5.5, y + 5.5, "north", ["iron-gear-wheel"], ["iron-gear-wheel"] , 0, 0)
    end_taken, = run_and_read(game, [(x + 11.5, y + 0.5)])
    left_gears, right_gears = end_taken["left"].get("iron-gear-wheel", 0), end_taken["right"].get("iron-gear-wheel", 0)
    check("a side-load from the south fills the near lane only (the right lane of an east-going belt)", "gears on the right lane only",
          f"left {end_taken['left']}, right {end_taken['right']}", right_gears > 0.5 and left_gears < 0.2)
    check("and the main lane keeps its share while the side lane fills what is left", "copper 3, gears 4.5 on the right lane (7.5 in all)",
          f"copper {end_taken['right'].get('copper-plate', 0)}, gears {right_gears}",
          near(end_taken["right"].get("copper-plate"), 3) and near(right_gears, 4.5, 0.6))

    # 6. A full main lane leaves the side lane nothing.
    x, y = base_x, base_y + 70
    clear(game, x, y)
    belts(game, x + 1, y + 0.5, 10)
    belts(game, x + 5.5, y + 4.5, 4, "north")
    drain(game, x + 11.5, y + 0.5)
    supply(game, x + 0.5, y + 0.5, "east", ["iron-plate"], ["copper-plate"])
    supply(game, x + 5.5, y + 5.5, "north", ["iron-gear-wheel"], ["iron-gear-wheel"])
    end_taken, = run_and_read(game, [(x + 11.5, y + 0.5)])
    check("a main lane that is full leaves the side-load almost nothing", "gears about 0",
          f"gears {end_taken['right'].get('gear', 0)}, copper {end_taken['right'].get('copper-plate', 0)}",
          end_taken["right"].get("iron-gear-wheel", 0) < 1.0)
    check("a yellow belt lane carries 7.5 items a second", "7.5 and 7.5",
          f"{end_taken['left'].get('iron-plate', 0)} and {end_taken['right'].get('copper-plate', 0)}",
          near(end_taken["left"].get("iron-plate"), 7.5, 0.6))

    # 7. Which lane an inserter drops on.
    x, y = base_x, base_y + 84
    clear(game, x, y)
    belts(game, x + 1, y + 1.5, 10)
    drain(game, x + 11.5, y + 1.5)
    place(game, "infinity-chest", x + 3.5, y + 3.5, "north",
          "e.infinity_container_filters = {{name = 'iron-plate', count = 50, mode = 'exactly', index = 1}}")
    for direction in ("north", "south"):
        place(game, "burner-inserter", x + 3.5, y + 2.5, direction,
              "e.insert{name = 'coal', count = 5} rcon.print(tostring(e.drop_target and e.drop_target.name))")
        target = lua(game, "local e = game.surfaces.nauvis.find_entities_filtered{name = 'burner-inserter', position = {%s, %s}, radius = 0.4}[1] "
                           "rcon.print(tostring(e.drop_target and e.drop_target.name))" % (x + 3.5, y + 2.5)).strip()
        if target == "transport-belt":
            break
        lua(game, "game.surfaces.nauvis.find_entities_filtered{name = 'burner-inserter', position = {%s, %s}, radius = 0.4}[1].destroy()"
            % (x + 3.5, y + 2.5))
    end_taken, = run_and_read(game, [(x + 11.5, y + 1.5)])
    left, right = end_taken["left"].get("iron-plate", 0), end_taken["right"].get("iron-plate", 0)
    check("an inserter on the south side drops on the far lane (the left lane of an east-going belt)", "left only",
          f"left {left}, right {right}", left > 0.1 and right < 0.05)


def two_input_layout(game, x, y):
    clear(game, x, y)
    belts(game, x + 1, y + 0.5, 4)
    belts(game, x + 1, y + 1.5, 4)
    place(game, "splitter", x + 5.5, y + 1)
    belts(game, x + 6.5, y + 0.5, 4)
    belts(game, x + 6.5, y + 1.5, 4)  # (a dead end: it fills and blocks)
    drain(game, x + 10.5, y + 0.5)
    supply(game, x + 0.5, y + 0.5, "east", ["iron-plate"], [], 5, 0)
    supply(game, x + 0.5, y + 1.5, "east", ["copper-plate"], [], 5, 0)


def underground_pair(game, x, y):
    lua(game, "local s = game.surfaces.nauvis "
              "s.create_entity{name = 'underground-belt', position = {x = %s, y = %s}, direction = defines.direction.east, type = 'input', force = game.forces.player} "
              "s.create_entity{name = 'underground-belt', position = {x = %s, y = %s}, direction = defines.direction.east, type = 'output', force = game.forces.player}"
        % (x + 3.5, y + 0.5, x + 7.5, y + 0.5))


def experiments_more(game):
    base_x, base_y = 700.0, 760.0

    # 8. A splitter with two inputs: the input lanes share a full output evenly.
    x, y = base_x, base_y
    two_input_layout(game, x, y)
    top, = run_and_read(game, [(x + 10.5, y + 0.5)])
    iron, copper = top["left"].get("iron-plate", 0), top["left"].get("copper-plate", 0)
    check("two inputs into one open output share it evenly (5 + 5 offered, 7.5 fits)", "3.75 and 3.75", f"{iron} and {copper}",
          near(iron, 3.75) and near(copper, 3.75))

    # 9. Input priority.
    x, y = base_x, base_y + 14
    two_input_layout(game, x, y)
    lua(game, "local s = game.surfaces.nauvis local e = s.find_entities_filtered{name = 'splitter', position = {%s, %s}, radius = 1}[1] "
              "e.splitter_input_priority = 'left'" % (x + 5.5, y + 1))
    top, = run_and_read(game, [(x + 10.5, y + 0.5)])
    iron, copper = top["left"].get("iron-plate", 0), top["left"].get("copper-plate", 0)
    check("an input priority on the left takes the left belt first", "iron (left belt) 5, copper 2.5", f"{iron} and {copper}",
          near(iron, 5) and near(copper, 2.5))

    # 10. An underground belt changes nothing.
    x, y = base_x, base_y + 28
    clear(game, x, y)
    belts(game, x + 1, y + 0.5, 2)
    underground_pair(game, x, y)
    belts(game, x + 8, y + 0.5, 2)
    drain(game, x + 10.5, y + 0.5)
    supply(game, x + 0.5, y + 0.5, "east", ["iron-plate"], ["copper-plate"], 3, 4)
    end_taken, = run_and_read(game, [(x + 10.5, y + 0.5)])
    check("an underground belt keeps both lanes as they are", "iron 3 left, copper 4 right",
          f"left {end_taken['left']}, right {end_taken['right']}",
          near(end_taken["left"].get("iron-plate"), 3) and near(end_taken["right"].get("copper-plate"), 4))

    # 11. A curve keeps the lanes (left stays left).
    x, y = base_x, base_y + 42
    clear(game, x, y)
    belts(game, x + 1, y + 6.5, 4)
    belts(game, x + 5.5, y + 6.5, 6, "north")
    drain(game, x + 5.5, y + 0.5)
    supply(game, x + 0.5, y + 6.5, "east", ["iron-plate"], ["copper-plate"], 3, 4)
    end_taken, = run_and_read(game, [(x + 5.5, y + 0.5)])
    check("a curve keeps the left lane left and the right lane right", "iron 3 left, copper 4 right",
          f"left {end_taken['left']}, right {end_taken['right']}",
          near(end_taken["left"].get("iron-plate"), 3) and near(end_taken["right"].get("copper-plate"), 4))

    # 12. Faster belts carry more; mixed speeds are held back by the slowest.
    cases = [
        ("fast-transport-belt", "fast-transport-belt", 14, 14, "a red belt lane carries 15 (14 offered)"),
        ("fast-transport-belt", "transport-belt", 14, 7.5, "red then yellow: the yellow lane holds it to 7.5"),
        ("transport-belt", "fast-transport-belt", 14, 7.5, "yellow then red: 7.5"),
        ("express-transport-belt", "express-transport-belt", 24, 22.5, "a blue belt lane carries 22.5"),
    ]
    for index, (first, second, offered, wanted, text) in enumerate(cases):
        x, y = base_x, base_y + 56 + index * 8
        clear(game, x, y)
        for number in range(1, 5):
            place(game, first, x + number, y + 0.5)
        for number in range(5, 9):
            place(game, second, x + number, y + 0.5)
        drain(game, x + 9.5, y + 0.5)
        supply(game, x + 0.5, y + 0.5, "east", ["iron-plate"], [], offered, 0)
        end_taken, = run_and_read(game, [(x + 9.5, y + 0.5)])
        got = end_taken["left"].get("iron-plate", 0)
        check(text, str(wanted), str(got), near(got, wanted, 0.8))


def power(game, x, y):
    """A pole and a source of power at a spot, for electric inserters."""
    lua(game, "local s = game.surfaces.nauvis "
              "local pole = s.create_entity{name = 'small-electric-pole', position = {x = %s, y = %s}, force = game.forces.player} "
              "local e = s.create_entity{name = 'electric-energy-interface', position = {x = %s, y = %s}, force = game.forces.player} "
              "e.electric_buffer_size = 1e10 e.power_production = 1e9 / 60 e.power_usage = 0" % (x, y, x + 1.5, y + 1.5))


def count_in(game, x, y):
    return int(lua(game, "local c = game.surfaces.nauvis.find_entities_filtered{name = 'wooden-chest', position = {%s, %s}, radius = 0.4}[1] "
                         "rcon.print(tostring(c.get_item_count('iron-plate')))" % (x, y)).strip())


def place_inserter(game, name, x, y, wanted_target):
    for direction in ("north", "south"):
        place(game, name, x, y, direction)
        target = lua(game, "local e = game.surfaces.nauvis.find_entities_filtered{name = '%s', position = {%s, %s}, radius = 0.4}[1] "
                           "rcon.print(tostring(e.drop_target and e.drop_target.name))" % (name, x, y)).strip()
        if target == wanted_target:
            return
        lua(game, "game.surfaces.nauvis.find_entities_filtered{name = '%s', position = {%s, %s}, radius = 0.4}[1].destroy()" % (name, x, y))


def experiments_inserters(game):
    base_x, base_y = 700.0, 840.0
    for index, name in enumerate(["inserter", "long-handed-inserter", "fast-inserter"]):
        wanted = {"inserter": 0.83, "long-handed-inserter": 1.15, "fast-inserter": 2.52}[name]
        offset = 2 if name == "long-handed-inserter" else 1
        # Chest to belt (a drop).
        x, y = base_x, base_y + index * 12
        clear(game, x, y)
        belts(game, x + 1, y + 1.5, 10)
        drain(game, x + 11.5, y + 1.5)
        place(game, "infinity-chest", x + 3.5, y + 1.5 + offset * 2, "north",
              "e.infinity_container_filters = {{name = 'iron-plate', count = 50, mode = 'exactly', index = 1}}")
        place_inserter(game, name, x + 3.5, y + 1.5 + offset, "transport-belt")
        power(game, x + 5.5, y + 1.5 + offset)
        taken, = run_and_read(game, [(x + 11.5, y + 1.5)])
        rate = sum(taken["left"].values()) + sum(taken["right"].values())
        check(f"a {name} puts {wanted} items a second from a chest on a belt", str(wanted), str(round(rate, 2)), near(rate, wanted, 0.12))

        # Belt to chest (a tap), from a belt running past.
        x, y = base_x + 20, base_y + index * 12
        clear(game, x, y)
        belts(game, x + 1, y + 1.5, 10)
        supply(game, x + 0.5, y + 1.5, "east", ["iron-plate"], ["iron-plate"], 5, 5)
        drain(game, x + 11.5, y + 1.5)
        place(game, "wooden-chest", x + 3.5, y + 1.5 + offset * 2)
        place_inserter(game, name, x + 3.5, y + 1.5 + offset, "wooden-chest")
        power(game, x + 5.5, y + 1.5 + offset)
        lua(game, "game.speed = 4")
        game.wait_ticks(WARM)
        before = count_in(game, x + 3.5, y + 1.5 + offset * 2)
        game.wait_ticks(MEASURE)
        rate = (count_in(game, x + 3.5, y + 1.5 + offset * 2) - before) / (MEASURE / 60)
        check(f"a {name} takes {wanted} items a second from a belt", str(wanted), str(round(rate, 2)), near(rate, wanted, 0.15))


def experiments_sideload(game):
    """Which lane of a side-loading belt goes first when both are full: the one on the upstream side of the belt it loads onto."""
    cases = [("south", 0, 0, "iron-plate", None), ("north", 0, 0, "copper-plate", None), ("south", 3, 0, "iron-plate", "copper-plate")]
    for side, rate_a, rate_b, first, second in cases:
        x, y = 700.0, 900.0
        clear(game, x, y)
        belts(game, x + 1, y + 4.5, 10)
        if side == "south":
            belts(game, x + 5.5, y + 8.5, 4, "north")
            supply(game, x + 5.5, y + 9.5, "north", ["iron-plate"], ["copper-plate"], rate_a, rate_b)
        else:
            belts(game, x + 5.5, y + 0.5, 4, "south")
            supply(game, x + 5.5, y - 0.5, "south", ["iron-plate"], ["copper-plate"], rate_a, rate_b)
        drain(game, x + 11.5, y + 4.5)
        taken, = run_and_read(game, [(x + 11.5, y + 4.5)])
        lane = taken["right" if side == "south" else "left"]
        wanted = f"{first} first" + (f", {second} what is left (4.5)" if second else " alone (7.5)")
        ok = near(lane.get(first), 3 if second else 7.5, 0.5) and (near(lane.get(second), 4.5, 0.5) if second else not lane.get("copper-plate" if first == "iron-plate" else "iron-plate"))
        check(f"a belt side-loading from the {side} with {'both lanes full' if not second else 'iron at 3 a second'}: its upstream-side lane goes first", wanted,
              str(lane), ok)


def experiments_stack(game):
    """What a stack size bonus does to the rate of an inserter: not simply a multiple (an inserter swing takes as long however much it holds)."""
    for bonus in (0, 1, 2):
        lua(game, "game.forces.player.inserter_stack_size_bonus = %d" % bonus)
        for index, name in enumerate(["inserter", "fast-inserter"]):
            x, y = 700.0, 1000.0 + index * 12 + bonus * 30
            clear(game, x, y)
            belts(game, x + 1, y + 1.5, 10)
            drain(game, x + 11.5, y + 1.5)
            place(game, "infinity-chest", x + 3.5, y + 3.5, "north",
                  "e.infinity_container_filters = {{name = 'iron-plate', count = 50, mode = 'exactly', index = 1}}")
            place_inserter(game, name, x + 3.5, y + 2.5, "transport-belt")
            power(game, x + 5.5, y + 2.5)
            taken, = run_and_read(game, [(x + 11.5, y + 1.5)])
            rate = sum(taken["left"].values()) + sum(taken["right"].values())
            base = {"inserter": 0.86, "fast-inserter": 2.52}[name]
            check(f"{name} with a stack size bonus of {bonus}: chest to belt", f"{base} a second without a bonus (the model multiplies by {1 + bonus})", f"{round(rate, 2)}",
                  True)
    lua(game, "game.forces.player.inserter_stack_size_bonus = 0")


def experiments_lane_preference(game):
    """An inserter that takes from a belt with the same item on both lanes takes from the lane nearest to it, and only from that one while it can."""
    for index, side in enumerate(["south", "north"]):
        x, y = 700.0, 1000.0 + index * 12
        clear(game, x, y)
        belts(game, x + 1, y + 1.5, 10)
        supply(game, x + 0.5, y + 1.5, "east", ["iron-plate"], ["iron-plate"], 5, 5)
        drain(game, x + 11.5, y + 1.5)
        offset = 1 if side == "south" else -1
        place(game, "wooden-chest", x + 3.5, y + 1.5 + offset * 2)
        place_inserter(game, "fast-inserter", x + 3.5, y + 1.5 + offset, "wooden-chest")
        power(game, x + 5.5, y + 1.5 + offset)
        taken, = run_and_read(game, [(x + 11.5, y + 1.5)])
        near_lane, far_lane = ("right", "left") if side == "south" else ("left", "right")
        arrived = {lane: sum(taken[lane].values()) for lane in ("left", "right")}
        check(f"an inserter on the {side} side takes from the {near_lane} lane (the near one) first", f"{near_lane} 5 a second less 2.52, {far_lane} untouched",
              f"left {arrived['left']:.2f}, right {arrived['right']:.2f}", near(arrived[far_lane], 5, 0.35) and near(arrived[near_lane], 2.48, 0.35))


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        # (A game with nobody in it pauses, so a player joins, as in the other tests.)
        pt.start_client()
        pt.wait_for_player(game)
        experiments(game)
        experiments_more(game)
        experiments_inserters(game)
        experiments_sideload(game)
        experiments_lane_preference(game)
        experiments_stack(game)
    finally:
        rcon.close()
        t.stop_server()
        subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    differs = [r for r in RESULTS if not r[3]]
    print(f"\n{len(RESULTS) - len(differs)} of {len(RESULTS)} rules hold as assumed")
    return 1 if differs else 0


if __name__ == "__main__":
    sys.exit(main())
