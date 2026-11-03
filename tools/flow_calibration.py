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


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        # (A game with nobody in it pauses, so a player joins, as in the other tests.)
        pt.start_client()
        pt.wait_for_player(game)
        experiments(game)
    finally:
        rcon.close()
        t.stop_server()
        subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    differs = [r for r in RESULTS if not r[3]]
    print(f"\n{len(RESULTS) - len(differs)} of {len(RESULTS)} rules hold as assumed")
    return 1 if differs else 0


if __name__ == "__main__":
    sys.exit(main())
