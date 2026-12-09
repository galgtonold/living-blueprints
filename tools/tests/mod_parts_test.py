"""Parts of other mods that a mod completes with hidden parts of its own when it hears they were built (Miniloader Redux: the loader that does
the work; AAI Loaders: the tank of lubricant), in the editing area: the editing area builds a blueprint by script, and tells the mod a part comes
from (see lab.make_real), so the hidden parts are there and items get past the loaders (AAI's tank of lubricant is kept full); saving leaves
the blueprint as it was.

Runs in instance t9 with `.itest/mods-misc` (AAI Loaders, Miniloader Redux and the rest, this mod and lb-screenshot-probe as junctions), a
client joined. Not part of run_all (another set of mods).

Usage: python tools/tests/mod_parts_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import os
import sys

os.environ.setdefault("LB_INSTANCE", "t9")
os.environ.setdefault("LB_MODS", "mods-misc")

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402
import flow_calibration as fc  # noqa: E402

LAB = "living-blueprints-lab"


def lab_names(game):
    """What stands in the editing area of the design open (not the hidden ground or the mod's own buttons), sorted."""
    return game.rcon.command(
        "/sc __living-blueprints__ local lab = package.loaded['__living-blueprints__/runtime/lab.lua'] local s, a = lab.editing_area(game.players[1]) "
        "local out = {} for _, e in pairs(s.find_entities_filtered{area = {a.left_top, a.right_bottom}, type = 'resource', invert = true}) do "
        "if not e.name:find('^lb%-') then out[#out + 1] = e.name end end table.sort(out) rcon.print(table.concat(out, ','))").strip().split(",")


def belt_items(game, x, y):
    """The items on the belt at (x, y) of the editing area."""
    return int(game.rcon.command(
        "/sc local e = game.surfaces['%s'].find_entities_filtered{position = {%s, %s}, radius = 0.4, type = 'transport-belt'}[1] "
        "local n = 0 if e then for l = 1, 2 do n = n + #e.get_transport_line(l).get_contents() end end rcon.print(tostring(n))" % (LAB, x, y)).strip() or 0)


def line(game, x, y, loader, extra_input="", extra_output=""):
    """A supply, belt, an input loader, a chest, an output loader, belt and a drain, on the map, built as a player builds (the mods hear of it)."""
    game.run("local s = game.surfaces.nauvis for _, e in pairs(s.find_entities_filtered{area = {{%s, %s}, {%s, %s}}}) do "
             "if e.type ~= 'character' then e.destroy() end end" % (x - 2, y - 2, x + 14, y + 4))
    for i in range(3):
        game.call("place", "transport-belt", x + 1.5 + i, y + 0.5, 4)
        game.call("place", "transport-belt", x + 7.5 + i, y + 0.5, 4)
    game.run("local s = game.surfaces.nauvis "
             "s.create_entity{name = '%s', position = {%s, %s}, direction = defines.direction.east, force = 'player', raise_built = true %s} "
             "s.create_entity{name = 'iron-chest', position = {%s, %s}, force = 'player', raise_built = true} "
             "s.create_entity{name = '%s', position = {%s, %s}, direction = defines.direction.east, force = 'player', raise_built = true %s} "
             "s.create_entity{name = 'medium-electric-pole', position = {%s, %s}, force = 'player', raise_built = true}"
             % (loader, x + 4.5, y + 0.5, extra_input, x + 5.5, y + 0.5, loader, x + 6.5, y + 0.5, extra_output, x + 5.5, y + 1.5))
    # (a supply of iron at the start and a drain at the end, as a line under test has: the blueprint takes them along as its inputs and outputs)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["iron-plate"], ["iron-plate"])
    fc.drain(game, x + 10.5, y + 0.5)

def check_loaders(game, title, loader, hidden, x, y, extra_input="", extra_output=""):
    line(game, x, y, loader, extra_input, extra_output)
    design = game.call("create_design", title, x + 1, y, x + 10, y + 1)["id"]
    def parts():
        return sorted(e["name"] for e in game.call("definition", design)["elements"] if not e["name"].startswith("lb-"))
    saved = parts()
    t.check(f"{title}: the editing area opens", game.call("lab_open_player", design).get("ok") is True)
    if not game.rcon.command("/sc __living-blueprints__ rcon.print(tostring(storage.lb.efficiency_view and storage.lb.efficiency_view[1] or false))").strip() == "true":
        game.call("gui_click", "lb-efficiency")
    game.wait_ticks(30)
    names = lab_names(game)
    t.check(f"{title}: the mod's hidden parts are made in the editing area too", all(names.count(h) == 2 for h in hidden), names)
    # (the supply and the drain came along with the blueprint)
    def supplies():
        return game.rcon.command("/sc local out = {} for _, e in pairs(game.surfaces['%s'].find_entities_filtered{name = 'lb-supply'}) do "
                                 "out[#out + 1] = e.position.x .. ',' .. e.position.y end rcon.print(table.concat(out, ' '))" % LAB).strip().split()
    found = supplies()
    spots = sorted((tuple(float(v) for v in s.split(",")) for s in found), key=lambda p: p[0])
    t.check(f"{title}: the supply and the drain come along into the editing area", len(spots) == 2, found)
    if len(spots) != 2:
        return
    (sx, sy), (dx, dy) = spots
    game.call("supply_configure_at", LAB, sx, sy, ["iron-plate"], ["iron-plate"])
    # (Add inputs and outputs, as a player presses it: it brings the power; what it runs, the toolbar comes a moment after opening)
    game.call("wire_run")
    # The first belt after the output loader: items get past both loaders.
    after = (dx - 2, dy)
    t.check(f"{title}: iron gets past the loaders in the editing area", t.wait_until(lambda: belt_items(game, *after) > 0, 15), belt_items(game, *after))
    marks = t.wait_until(lambda: (lambda m: m if any("[item=iron-plate]" in s and "flow-up-to" not in s for s in m) else None)(game.call("flow_marks")["texts"]), 30)
    t.check(f"{title}: and the figures say iron arrives at the end, no dead end", bool(marks) and not any("flow-dead-end" in s for s in marks),
            game.call("flow_marks")["texts"])
    game.call("lab_commit_player")
    t.check(f"{title}: saving leaves the blueprint as it was (the hidden parts are not in it)", parts() == saved, (saved, parts()))


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        game.call("reset_all")
        check_loaders(game, "Miniloaders", "hps__ml-miniloader", ["hps__ml-miniloader-l", "hps__ml-miniloader-i"], 900, 900)
        game.call("reset_all")
        check_loaders(game, "AAI loaders", "aai-loader", ["aai-loader-pipe"], 700, 700, ", type = 'input'", ", type = 'output'")
    finally:
        rcon.close()
        t.stop_server()
        pt.stop_client()
    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
