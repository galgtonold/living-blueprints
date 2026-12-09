"""Parts of other mods that a mod completes with hidden parts of its own when it hears they were built (Miniloader Redux: the loader that does
the work; AAI Loaders: the tank of lubricant), in the editing area: the editing area builds a blueprint by script, and tells the mod a part comes
from (see lab.make_real), so the hidden parts are there and items get past the loaders (AAI's tank of lubricant is kept full); saving leaves
the blueprint as it was. Lane-filter loaders (one filter for each lane) in the figures, against what the game moves. And a miniloader's mode,
which Miniloader Redux keeps in its own storage, kept by a design and given back to what the editing area and a placement build.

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

LF = "hps__ml-miniloader-turbo-lf-l"


def check_lanes(game, x, y):
    """Lane-filter loaders (per_lane_filters: Miniloader Redux's lane filter mode) in the figures, against the game: the first slot is the left
    lane's, the second the right's; an item goes on, and is taken from, its own lane only. The case of the report: one loader takes copper off the
    right lane into a chest, the other puts it on the left lane."""
    import flow_calibration as fc
    fc.clear(game, x - 2, y - 2, 16, 12)

    def lane_loader(lx, ly, kind, slot, item):
        game.run("local e = game.surfaces.nauvis.create_entity{name = '%s', position = {%s, %s}, direction = defines.direction.east, type = '%s', "
                 "force = 'player'} e.set_filter(%d, '%s')" % (LF, lx, ly, kind, slot, item))
    # The swap: iron left and copper right come in; copper goes out on the left lane.
    fc.supply(game, x + 0.5, y + 0.5, "east", ["iron-plate"], ["copper-plate"])
    fc.belts(game, x + 1.5, y + 0.5, 3)
    lane_loader(x + 4.5, y + 0.5, "input", 2, "copper-plate")
    game.run("game.surfaces.nauvis.create_entity{name = 'iron-chest', position = {%s, %s}, force = 'player'}" % (x + 5.5, y + 0.5))
    lane_loader(x + 6.5, y + 0.5, "output", 1, "copper-plate")
    fc.belts(game, x + 7.5, y + 0.5, 3)
    fc.drain(game, x + 10.5, y + 0.5)
    fc.power(game, x + 5, y + 1)
    # From a chest of iron and copper: iron on the left lane, copper on the right.
    game.run("local e = game.surfaces.nauvis.create_entity{name = 'infinity-chest', position = {%s, %s}, force = 'player'} "
             "e.infinity_container_filters = {{index = 1, name = 'iron-plate', count = 100, mode = 'exactly'}, {index = 2, name = 'copper-plate', count = 100, mode = 'exactly'}}"
             % (x + 0.5, y + 5.5))
    game.run("local e = game.surfaces.nauvis.create_entity{name = '%s', position = {%s, %s}, direction = defines.direction.east, type = 'output', "
             "force = 'player'} e.set_filter(1, 'iron-plate') e.set_filter(2, 'copper-plate')" % (LF, x + 1.5, y + 5.5))
    fc.belts(game, x + 2.5, y + 5.5, 3)
    fc.drain(game, x + 5.5, y + 5.5)
    fc.power(game, x + 3, y + 6)
    model = game.call("flow_report", x - 1, y - 1, x + 14, y + 8)
    measured = fc.run_and_read(game, [(x + 10.5, y + 0.5), (x + 5.5, y + 5.5)])

    def figures(tx, ty):
        tile = model["tiles"].get(f"{tx},{ty}") or {}
        return {side: {k: v for k, v in ((tile.get(side) or {}).get("flow") or {}).items()} for side in ("left", "right")}

    def near(a, b):
        return set(a) == set(b) and all(abs(a[k] - b[k]) < 0.6 for k in a)
    swap, game_swap = figures(x + 9, y), measured[0]
    t.check("lane filters: copper taken off the right lane and put on the left, in the figures as in the game",
            near(swap["left"], game_swap["left"]) and near(swap["right"], game_swap["right"]) and game_swap["left"].get("copper-plate", 0) > 7,
            (swap, game_swap))
    split, game_split = figures(x + 4, y + 5), measured[1]
    t.check("lane filters: iron put on the left lane, copper on the right, in the figures as in the game",
            near(split["left"], game_split["left"]) and near(split["right"], game_split["right"]) and game_split["left"].get("iron-plate", 0) > 7,
            (split, game_split))

def lane_loaders(game, surface, area):
    """The hidden loaders of miniloaders in an area: name and filters, as 'name f1=.. f2=..', sorted."""
    return sorted(game.rcon.command(
        "/sc local out = {} for _, e in pairs(game.surfaces['%s'].find_entities_filtered{type = 'loader-1x1', area = %s}) do "
        "out[#out + 1] = e.name .. ' f1=' .. tostring(e.get_filter(1) and e.get_filter(1).name) .. ' f2=' .. tostring(e.get_filter(2) and e.get_filter(2).name) end "
        "rcon.print(table.concat(out, '|'))" % (surface, area)).strip().split("|"))


def check_mode_kept(game, x, y):
    """Miniloader Redux keeps a miniloader's mode (lane filters, one for each lane) in its own storage and in the tag its own blueprint gives:
    a design made of the map keeps it with the part (runtime/parts/compat.lua), the editing area builds the part with it, and so does a placement."""
    import flow_calibration as fc
    fc.clear(game, x - 2, y - 2, 16, 6)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["iron-plate"], ["copper-plate"])
    fc.belts(game, x + 1.5, y + 0.5, 3)
    fc.belts(game, x + 7.5, y + 0.5, 3)
    fc.drain(game, x + 10.5, y + 0.5)
    fc.power(game, x + 5, y + 2)
    game.run("local s = game.surfaces.nauvis "
             "s.create_entity{name = 'hps__ml-miniloader', position = {%s, %s}, direction = defines.direction.east, force = 'player', raise_built = true} "
             "s.create_entity{name = 'iron-chest', position = {%s, %s}, force = 'player', raise_built = true} "
             "s.create_entity{name = 'hps__ml-miniloader', position = {%s, %s}, direction = defines.direction.east, force = 'player', raise_built = true}"
             % (x + 4.5, y + 0.5, x + 5.5, y + 0.5, x + 6.5, y + 0.5))
    # (lane filter mode and the filter as its window sets them, in the mod's own storage: the first takes copper off the right lane, the second puts
    # it on the left)
    for slot, mx in ((2, x + 4.5), (1, x + 6.5)):
        game.rcon.command("/c __miniloader-redux__ local main = game.surfaces.nauvis.find_entities_filtered{name = 'hps__ml-miniloader', position = {%s, %s}, radius = 0.1}[1] "
                          "local ml = This.MiniLoader:getEntity(main.unit_number) ml.config.turbo_mode = true ml.config.lane_filter = true "
                          "ml.config.filters = {[%d] = {name = 'copper-plate', quality = 'normal', comparator = '='}} ml.config.filter_mode = 'whitelist' "
                          "This.MiniLoader:reconfigure(ml)" % (mx, y + 0.5, slot))
    game.wait_ticks(30)
    on_map = lane_loaders(game, "nauvis", "{{%s, %s}, {%s, %s}}" % (x, y, x + 12, y + 1))
    wanted = ["hps__ml-miniloader-turbo-lf-l f1=copper-plate f2=nil", "hps__ml-miniloader-turbo-lf-l f1=nil f2=copper-plate"]
    t.check("lane filter mode: set on the map", on_map == wanted, on_map)
    design = game.call("create_design", "Lane swap", x + 1, y, x + 10, y + 1)["id"]
    game.call("lab_open_player", design)
    game.wait_ticks(30)
    in_lab = lane_loaders(game, LAB, "{{-2, 4094}, {12, 4099}}")
    t.check("lane filter mode: the editing area builds the miniloaders with it and their filters", in_lab == wanted, in_lab)
    game.call("supply_configure_at", LAB, -0.5, 4096.5, ["iron-plate"], ["copper-plate"])
    game.call("wire_run")
    # (what stood on the belts after the loaders while they were being set up is taken off: then only what they move now comes there)
    after = ("/sc local out = {} for _, e in pairs(game.surfaces['%s'].find_entities_filtered{area = {{6, 4096}, {9, 4097}}, type = 'transport-belt'}) do "
             "for l = 1, 2 do local c = e.get_transport_line(l) if CLEAR then c.clear() else for _, i in pairs(c.get_contents()) do "
             "out[#out + 1] = l .. ':' .. i.name end end end end table.sort(out) rcon.print(table.concat(out, ' '))" % LAB)
    game.wait_ticks(60)
    game.rcon.command(after.replace("if CLEAR then", "if true then"))
    game.wait_ticks(300)
    seen = sorted(set(game.rcon.command(after.replace("if CLEAR then", "if false then")).strip().split()))
    if seen != ["1:copper-plate"]:
        q = ("/sc local out = {} for _, e in pairs(game.surfaces['%s'].find_entities_filtered{area = %s, type = 'loader-1x1'}) do "
             "local f = {} for i = 1, e.filter_slot_count do local x = e.get_filter(i) f[#f+1] = x and x.name or '-' end "
             "out[#out+1] = e.position.x .. ' ' .. e.loader_type .. ' dir' .. e.direction .. ' mode=' .. tostring(e.loader_filter_mode) .. ' f=' .. table.concat(f, ',') "
             ".. ' cb=' .. tostring(e.get_control_behavior() and serpent.line({e.get_control_behavior().circuit_set_filters, e.get_control_behavior().circuit_enable_disable})) end rcon.print(table.concat(out, ' | '))")
        print("MAPLD", game.rcon.command(q % ("nauvis", "{{%s, %s}, {%s, %s}}" % (x, y, x + 12, y + 1))))
        print("LABLD", game.rcon.command(q % (LAB, "{{-2, 4094}, {12, 4099}}")))
        print("CHEST", [game.rcon.command("/sc local c = game.surfaces['%s'].find_entities_filtered{name = 'iron-chest'}[1] rcon.print(serpent.line(c.get_inventory(defines.inventory.chest).get_contents()))" % LAB) for _ in range(5)])
    t.check("lane filter mode: in the editing area copper goes from the right lane onto the left, and nothing else comes after the loaders",
            seen == ["1:copper-plate"], seen)
    # A placement on the map: its plans carry the tag; built as a robot builds them (the revive event with the plan's tags), the mode is there.
    game.call("lab_commit_player")
    fc.clear(game, x - 4, y + 16, 20, 8)
    game.run("game.players[1].teleport({x = %s, y = %s}, 'nauvis') game.forces.player.chart('nauvis', {{%s, %s}, {%s, %s}})" % (x + 5, y + 23, x - 32, y - 32, x + 48, y + 64))
    game.wait_ticks(120)
    game.call("give", design)
    game.call("place_from_cursor", x + 5.5, y + 20.5, 0)
    area = "{{%s, %s}, {%s, %s}}" % (x - 4, y + 16, x + 16, y + 25)
    tagged = t.wait_until(lambda: (lambda v: v if v.startswith("2 ") else None)(game.rcon.command(
        "/sc local n, lane = 0, 0 for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{ghost_name = 'hps__ml-miniloader', area = %s}) do n = n + 1 "
        "local c = g.tags and g.tags.ml_config if c and c.lane_filter then lane = lane + 1 end end rcon.print(n .. ' ' .. lane)" % area).strip()), 15)
    t.check("lane filter mode: a placement's plans of the miniloaders carry it", tagged == "2 2", tagged)
    game.run("for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{ghost_name = 'hps__ml-miniloader', area = %s}) do g.revive{raise_revive = true} end" % area)
    game.wait_ticks(30)
    placed = lane_loaders(game, "nauvis", area)
    t.check("lane filter mode: built from them, the miniloaders have it and their filters", placed == wanted, placed)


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
        game.call("reset_all")
        check_lanes(game, 1200, 1200)
        game.call("reset_all")
        check_mode_kept(game, 1300, 1300)
    finally:
        rcon.close()
        t.stop_server()
        pt.stop_client()
    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
