"""Bob's Adjustable Inserters: an inserter whose pickup and drop spots were changed keeps them in a blueprint, its placements and the figures.

Runs in an instance of its own (c, no client) with a mods folder of this mod, Bob's Adjustable Inserters and Bob's Library (.itest/mods-bobins,
made here from the zips in .itest/mod-downloads/bobangel the first time). Not part of run_all: it needs those mods.

  - the figures count the spot the inserter really picks up from (a chest two tiles away), and how long its swing takes there (a short one
    moves much more), against the game and against every spot measured by tools/flow/inserter_geometry.py;
  - capturing keeps the spots, and a placement built from the blueprint has them, turned with it;
  - a reach changed in the editor and saved reaches every placement, a turned one too, with no conflict;
  - a reach changed on a placement with Bob's keys (its own event, no event of the game) counts as a change made there.

Usage: python tools/tests/bob_inserters_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import os
import pathlib
import subprocess
import sys

os.environ["LB_HEADLESS"] = "1"
os.environ.setdefault("LB_INSTANCE", "c")

import integration_test as t  # noqa: E402

ROOT = _paths.ROOT
MODS = ROOT / ".itest" / "mods-bobins"
ZIPS = ROOT / ".itest" / "mod-downloads" / "bobangel"
X, Y = 1000, 1000


def mods_folder() -> pathlib.Path:
    if (MODS / "mod-list.json").exists():
        return MODS
    MODS.mkdir(parents=True, exist_ok=True)
    # (the folder of this mod by its bare name: a version in it has to match info.json's)
    for name, target in (("living-blueprints", ROOT), ("lb-screenshot-probe_0.1.0", ROOT / ".itest" / "mods" / "lb-screenshot-probe_0.1.0")):
        if not (MODS / name).exists():
            subprocess.run(["cmd", "/c", "mklink", "/J", str(MODS / name), str(target)], check=True, capture_output=True)
    for pattern in ("bobinserters_*.zip", "boblibrary_*.zip"):
        source = sorted(ZIPS.glob(pattern))[-1]
        if not (MODS / source.name).exists():
            os.link(source, MODS / source.name)
    enabled = {"base": True, "elevated-rails": False, "quality": False, "recycler": False, "space-age": False, "boblibrary": True,
               "bobinserters": True, "living-blueprints": True, "lb-screenshot-probe": True}
    (MODS / "mod-list.json").write_text(json.dumps({"mods": [{"name": k, "enabled": v} for k, v in enabled.items()]}, indent=1))
    return MODS


def inserters(game, x1, y1, x2, y2):
    """The inserters in an area, with their pickup and drop spots relative to them."""
    return json.loads(game.run(
        "local out = {} for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{area = {{%d, %d}, {%d, %d}}, type = 'inserter'}) do "
        "out[#out + 1] = {x = e.position.x, y = e.position.y, px = e.pickup_position.x - e.position.x, py = e.pickup_position.y - e.position.y, "
        "dx = e.drop_position.x - e.position.x, dy = e.drop_position.y - e.position.y} end "
        "table.sort(out, function(a, b) return a.x + a.y < b.x + b.y end) rcon.print(helpers.table_to_json(out))" % (x1, y1, x2, y2)))


def spots(found):
    return [(round(i["px"], 2), round(i["py"], 2)) for i in found]


LAB = "living-blueprints-lab"
FIXTURES = (_paths.TOOLS / "fixtures")


def compare(game, fixture, seconds=120):
    """A design opened in the editor: for each machine (recipe, figures, maximum, what the game made a second over `seconds`)."""
    design = game.call("import_text", (FIXTURES / fixture).read_text().strip())["ids"][-1]
    if not game.call("lab_open", design).get("ok"):
        return []
    box = json.loads(game.run(
        "local x1, y1, x2, y2 = 1e9, 1e9, -1e9, -1e9 "
        "for _, e in pairs(game.surfaces['%s'].find_entities_filtered{type = {'assembling-machine', 'inserter', 'transport-belt'}}) do "
        "x1 = math.min(x1, e.position.x) y1 = math.min(y1, e.position.y) x2 = math.max(x2, e.position.x) y2 = math.max(y2, e.position.y) end "
        "rcon.print(helpers.table_to_json({x1 - 3, y1 - 3, x2 + 3, y2 + 3}))" % LAB))
    count = ("local out = {} for _, e in pairs(game.surfaces['%s'].find_entities_filtered{type = 'assembling-machine', area = {{%f, %f}, {%f, %f}}}) "
             "do out[#out + 1] = {x = e.position.x, y = e.position.y, done = e.products_finished} end rcon.print(helpers.table_to_json(out))" % (LAB, *box))
    game.wait_ticks(1800)
    report = game.call("flow_report_on", LAB, *box)
    before = {(m["x"], m["y"]): m["done"] for m in json.loads(game.run(count))}
    game.wait_ticks(seconds * 60)
    after = {(m["x"], m["y"]): m["done"] for m in json.loads(game.run(count))}
    game.call("lab_commit")
    out = []
    for m in sorted(report.get("machines", []), key=lambda m: (m["recipe"], m["y"])):
        made = [(after[k] - before[k]) / seconds for k in after if abs(k[0] - m["x"]) < 0.1 and abs(k[1] - m["y"]) < 0.1]
        out.append((m["recipe"], round(m["crafts"] or 0, 3), m["max"], round(made[0], 3) if made else None))
    return out


def main() -> int:
    t.MODS = mods_folder()
    game = t.Game(t.start_server())
    try:
        game.call("strict", False)
        game.call("clear_area", X - 5, Y - 5, X + 80, Y + 60)
        t.check("Bob's mod lets inserters have spots of their own", game.run("rcon.print(tostring(prototypes.entity['inserter'].allow_custom_vectors))").strip() == "true")
        # A chest of iron plates two tiles behind an inserter, which reaches it (Bob's long reach); a gear machine in front, an inserter and a chest
        # after it.
        game.run(
            "local s = game.surfaces.nauvis "
            "local c = s.create_entity{name = 'infinity-chest', position = {%d.5, %d.5}, force = 'player'} "
            "c.set_infinity_container_filter(1, {name = 'iron-plate', count = 50, index = 1}) "
            "s.create_entity{name = 'assembling-machine-2', position = {%d.5, %d.5}, force = 'player'}.set_recipe('iron-gear-wheel') "
            "s.create_entity{name = 'electric-energy-interface', position = {%d, %d}, force = 'player'} "
            "s.create_entity{name = 'medium-electric-pole', position = {%d.5, %d.5}, force = 'player'} "
            "local i = s.create_entity{name = 'inserter', position = {%d.5, %d.5}, direction = defines.direction.west, force = 'player'} "
            "i.pickup_position = {%d.5, %d.5} "
            "s.create_entity{name = 'inserter', position = {%d.5, %d.5}, direction = defines.direction.west, force = 'player'} "
            "s.create_entity{name = 'infinity-chest', position = {%d.5, %d.5}, force = 'player'} "
            % (X, Y + 1, X + 4, Y + 1, X + 1, Y + 4, X + 2, Y + 3, X + 2, Y + 1, X, Y + 1, X + 6, Y + 1, X + 7, Y + 1))
        t.check("the inserter picks up two tiles behind it", spots(inserters(game, X - 1, Y - 1, X + 10, Y + 5))[0] == (-2, 0))
        report = game.call("flow_report", X - 1, Y - 1, X + 10, Y + 5)
        crafts = [m.get("crafts") or 0 for m in report.get("machines", [])]
        t.check("the figures count the chest it reaches: the gear machine gets plates", crafts and crafts[0] > 0.3, report.get("machines"))
        # (a swing of the same length as its own reach, half a turn: as fast as an inserter of the game, 0.88 a second, so 0.44 gears)
        t.check("a reach that swings as far as its own moves as fast", crafts and abs(crafts[0] - 0.44) < 0.05, crafts)

        # A short swing: the chest two tiles north of the inserter, the drop a tile north-east, an eighth of a turn. Measured 3.8 plates a second
        # (tools/flow/inserter_geometry.json), enough for the gear machine's 1.5 gears; at an inserter's usual rate it would make 0.44.
        SX, SY = X, Y + 20
        game.run(
            "local s = game.surfaces.nauvis "
            "local c = s.create_entity{name = 'infinity-chest', position = {%d.5, %d.5}, force = 'player'} "
            "c.set_infinity_container_filter(1, {name = 'iron-plate', count = 50, index = 1}) "
            "s.create_entity{name = 'assembling-machine-2', position = {%d.5, %d.5}, force = 'player'}.set_recipe('iron-gear-wheel') "
            "s.create_entity{name = 'electric-energy-interface', position = {%d, %d}, force = 'player'} "
            "s.create_entity{name = 'medium-electric-pole', position = {%d.5, %d.5}, force = 'player'} "
            "local i = s.create_entity{name = 'inserter', position = {%d.5, %d.5}, direction = defines.direction.west, force = 'player'} "
            "i.pickup_position = {%d.5, %d.5} i.drop_position = {%d.7, %d.3} "
            "s.create_entity{name = 'fast-inserter', position = {%d.5, %d.5}, direction = defines.direction.west, force = 'player'} "
            "s.create_entity{name = 'infinity-chest', position = {%d.5, %d.5}, force = 'player'} "
            % (SX + 2, SY - 1, SX + 4, SY + 1, SX + 8, SY + 4, SX + 5, SY + 3, SX + 2, SY + 1, SX + 2, SY - 1, SX + 3, SY, SX + 6, SY + 1,
               SX + 7, SY + 1))
        report = game.call("flow_report", SX - 1, SY - 2, SX + 10, SY + 5)
        crafts = [m.get("crafts") or 0 for m in report.get("machines", [])]
        t.check("a short swing moves more: the gear machine runs at full speed in the figures", crafts and crafts[0] > 1.4, report.get("machines"))
        game.wait_ticks(1200)
        made = int(game.run("local a = game.surfaces.nauvis.find_entities_filtered{name = 'assembling-machine-2', position = {%d.5, %d.5}}[1] "
                            "rcon.print(tostring(a.products_finished))" % (SX + 4, SY + 1)).strip())
        state = game.run("local s = game.surfaces.nauvis local a = s.find_entities_filtered{name = 'assembling-machine-2', position = {%d.5, %d.5}}[1] "
                         "local i = s.find_entities_filtered{name = 'inserter', position = {%d.5, %d.5}}[1] "
                         "local n = {} for k, v in pairs(defines.entity_status) do n[v] = k end "
                         "rcon.print(serpent.line({n[a.status], a.get_inventory(defines.inventory.crafter_input).get_contents(), n[i.status], i.energy, i.pickup_target and i.pickup_target.name, "
                         "i.drop_target and i.drop_target.name, i.pickup_position, i.drop_position, i.held_stack.valid_for_read and i.held_stack.count}))" % (SX + 4, SY + 1, SX + 2, SY + 1)).strip()
        t.check("and in the game it does: about 1.5 gears a second", made >= 25, (made, state))
        game.call("clear_area", SX - 2, SY - 3, SX + 12, SY + 6)

        design = game.call("create_design", "long reach", X - 1, Y - 1, X + 10, Y + 5)
        stored = [e["settings"] for e in game.call("definition", design["id"])["elements"] if e["name"] == "inserter"]
        t.check("the blueprint keeps the inserter's own pickup spot", any((s or {}).get("pickup_position") == [-2, 0] for s in stored), stored)

        def place(ax, direction):
            # (the design's blueprint built as a player builds it, turned, its ghosts revived: the mod takes it as a placement)
            game.run(
                "__living-blueprints__ local made = storage.lb.mirrors['%s'][1].build_blueprint{surface = game.surfaces.nauvis, force = 'player', "
                "position = {%d, %d}, direction = %d, build_mode = defines.build_mode.forced, raise_built = true} "
                "for _, g in pairs(made or {}) do if g.valid and g.name == 'entity-ghost' then g.revive{raise_revive = true} end end"
                % (design["id"], X + ax, Y + 2, direction))
            game.wait_ticks(240)
        place(20, 0)
        place(40, 4)
        north = lambda: spots(inserters(game, X + 12, Y - 8, X + 32, Y + 12))
        east = lambda: spots(inserters(game, X + 32, Y - 8, X + 52, Y + 12))
        t.check("two placements", len(game.call("instances")) == 2, game.call("instances"))
        t.check("a placement built from the blueprint has the spot", north()[0] == (-2, 0), north())
        t.check("and one turned a quarter has it turned: it picks up two tiles north", east()[0] == (0, -2), east())

        # The reach shortened to one tile in the editor, and saved.
        t.check("the design opens in the editor", game.call("lab_open", design["id"]).get("ok"))
        edited = game.run(
            "for _, i in pairs(game.surfaces['living-blueprints-lab'].find_entities_filtered{name = 'inserter'}) do "
            "if math.abs(i.pickup_position.x - i.position.x + 2) < 0.01 then i.pickup_position = {i.position.x - 1, i.position.y} rcon.print('yes') end end").strip()
        t.check("the long reach is in the editor too", edited == "yes", edited)
        saved = game.call("lab_commit")
        game.wait_ticks(300)
        t.check("saving it makes no conflict", saved.get("conflicts") == 0, saved)
        t.check("the placement gets the shorter reach", north()[0] == (-1, 0), north())
        t.check("and the turned one, turned", east()[0] == (0, -1), east())
        t.check("still no conflict in either", all(i["conflicts"] == 0 for i in game.call("instances")), game.call("instances"))

        # A reach changed on a placement with Bob's keys raises only Bob's event.
        game.run(
            "local i = game.surfaces.nauvis.find_entities_filtered{name = 'inserter', area = {{%d, %d}, {%d, %d}}}[1] "
            "i.pickup_position = {i.position.x - 2, i.position.y} "
            "script.raise_event(defines.events.on_bobs_inserter_adjusted, {entity = i})" % (X + 12, Y - 8, X + 32, Y + 12))
        t.wait_until(lambda: game.call("instance", 1).get("local_changes"), 20)
        t.check("a reach changed on a placement with Bob's keys is a change made there", game.call("instance", 1).get("local_changes"),
                game.call("instance", 1))
        # The swing model against every spot measured (tools/flow/inserter_geometry.py): within 3 % for nine in ten, 16 % at worst.
        measured = json.loads((_paths.TOOLS / "flow" / "inserter_geometry.json").read_text())
        for kind, rows in measured.items():
            model = game.call("swing_rates", kind, [[r["pickup"], r["drop"]] for r in rows])
            errors_by_spot = sorted(abs(m - r["rate"]) / r["rate"] for m, r in zip(model, rows))
            t.check(f"the swing of {kind} as measured: within 3 % for nine spots in ten, 16 % at worst",
                    errors_by_spot[int(len(errors_by_spot) * 0.9)] < 0.03 and errors_by_spot[-1] < 0.16,
                    (errors_by_spot[len(errors_by_spot) // 2], errors_by_spot[int(len(errors_by_spot) * 0.9)], errors_by_spot[-1]))
        # Designs of players with Bob's (tools/fixtures/bob_*.txt), opened in the editor: the figures of each machine against what it makes there.
        game.run("game.forces.player.research_all_technologies() local f = game.forces.player "
                 "f.inserter_stack_size_bonus = 0 f.bulk_inserter_capacity_bonus = 0 f.belt_stack_size_bonus = 0")
        near = compare(game, "bob_near_drop_cable.txt")
        t.check("cable dropped on the near lane is counted there: every machine's figures as in the game, within 0.05 a second",
                near and all(abs(f - g) <= 0.05 for _, f, _, g in near), near)
        # The same with a hand of three: the circuit inserters take cable from both lanes, from the near one as it comes and the full far one
        # between, and lose time going to and fro (the near-lane cable machine read 0.73 where the game makes 0.54).
        game.run("game.forces.player.inserter_stack_size_bonus = 2")
        near = compare(game, "bob_near_drop_cable.txt")
        t.check("taking from both lanes with a hand of three: every machine's figures as in the game, within 0.12 a second",
                near and all(abs(f - g) <= 0.12 for _, f, _, g in near), near)
        game.run("game.forces.player.inserter_stack_size_bonus = 0")
        # Three cable machines putting on the one lane two circuit machines take from, with a hand of three: the lane is backed up from where the
        # cable is taken off past the top and middle machines, whose inserters share the gaps; the bottom one, at the start of the belt, finds room
        # at once (the figures gave the middle all it wanted and the top what was left: 0.42 where the game makes 0.68).
        game.run("game.forces.player.inserter_stack_size_bonus = 2")
        queue = compare(game, "cable_queue_one_lane.txt")
        t.check("drops along a backed-up lane share its gaps: every machine's figures as in the game, within 0.12 a second",
                queue and all(abs(f - g) <= 0.12 for _, f, _, g in queue), queue)
        game.run("game.forces.player.inserter_stack_size_bonus = 0")
        # An inserter that takes plates from the belt right beside the machine (pickup three tiles off, drop a tile along): the belt brings the
        # items from the far side, so the hand waits for them; with a hand of one and of three.
        for hand in (1, 3):
            game.run(f"game.forces.player.inserter_stack_size_bonus = {hand - 1}")
            short = compare(game, "bob_short_swing_gears.txt")
            t.check(f"a short swing from a belt with a hand of {hand}: the gears' figures as in the game, within 5 %",
                    short and all(g and abs(f - g) <= 0.05 * g for _, f, _, g in short), short)
        game.run("game.forces.player.inserter_stack_size_bonus = 0")
        errors = game.call("strict", False).get("errors") or {}
        t.check("no error caught", not errors, errors)
    finally:
        game.rcon.close()
        t.stop_server()
    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
