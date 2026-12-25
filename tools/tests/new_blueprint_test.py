"""A new blueprint starts out right: one made by selecting an area is named and shown after what it makes at once, and a plain blueprint placed
in the world keeps its grid snapping when it becomes a blueprint.

Usage: python tools/tests/new_blueprint_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import sys

import integration_test as t
import player_test as pt


def stored(game, definition_id, key):
    text = game.run("__living-blueprints__ local d = storage.lb.definitions[%s] "
                    "rcon.print(helpers.table_to_json({ value = d and d.%s or false }))" % (json.dumps(definition_id), key)).strip()
    return json.loads(text)["value"]


def main() -> int:
    with pt.joined_game() as game:
        game.call("ensure_character")
        # (a corner no other suite uses: in the shared game a placement another suite left rebuilds its parts where it stood)
        game.run("game.players[1].clear_cursor()")
        # (an edit another suite left open in the shared game: a selection would go into it)
        if game.call("lab_state")["open"]:
            game.call("discard_player")
            t.wait_until(lambda: not game.call("lab_state")["open"], 10)
        game.call("clear_area", 2590, -910, 2710, -760)
        game.run("local tiles = {} for x = 2590, 2709 do for y = -910, -761 do tiles[#tiles + 1] = {name = 'grass-1', position = {x, y}} end end "
                 "game.surfaces.nauvis.set_tiles(tiles)")

        # ---- selecting an area: named after what it makes, with its icon, as it opens
        game.call("clear_area", 2600, -900, 2630, -880)
        game.call("place", "assembling-machine-1", 2605.5, -894.5, 0, "iron-gear-wheel")
        game.call("place", "inserter", 2608.5, -894.5, 4)
        game.call("tool", "alt", 2600, -900, 2630, -880)
        opened = t.wait_until(lambda: game.call("lab_state")["open"], 30)
        t.check("selecting an area opens the new blueprint in the editor", bool(opened))
        design = game.call("lab_state")["open"]
        name = game.call("links", design)["name"] if design else ""
        t.check("it is named after what it makes from the start, not Blueprint N",
                "gear" in name.lower() and not name.startswith("Blueprint"),
                (name, design, game.call("definition", design).get("elements") if design else None, game.call("lab_state")))
        icons = stored(game, design, "icons") if design else []
        t.check("and shown with the item it makes", isinstance(icons, list) and len(icons) == 1 and icons[0].get("name") == "iron-gear-wheel", icons)
        meta = game.call("lab_meta_now")
        t.check("the editing panel shows the same name and icon", meta.get("name") == name and meta.get("auto") is True
                and [i.get("name") for i in meta.get("icons") or []] == ["iron-gear-wheel"], meta)
        game.call("discard_player")
        t.wait_until(lambda: not game.call("lab_state")["open"], 10)

        # ---- a plain blueprint with absolute snapping placed in the world
        game.call("clear_area", 2660, -900, 2700, -860)
        game.rcon.command('/c local p = game.players[1] p.teleport({x=2670, y=-905}) p.clear_cursor() p.cursor_stack.set_stack{name="blueprint"} '
                          'local s = p.cursor_stack '
                          's.set_blueprint_entities{{entity_number=1,name="transport-belt",position={x=0.5,y=0.5}},'
                          '{entity_number=2,name="transport-belt",position={x=1.5,y=0.5}},'
                          '{entity_number=3,name="inserter",position={x=3.5,y=0.5}}} '
                          's.blueprint_snap_to_grid = {x=8, y=6} s.blueprint_absolute_snapping = true '
                          's.blueprint_position_relative_to_grid = {x=3, y=2}')
        before = len(game.call("instances"))
        game.call("place_from_cursor", 2680.5, -889.5, 0)
        t.wait_until(lambda: len(game.call("instances")) == before + 1, 6)
        made = game.call("instances")
        t.check("the plain blueprint becomes a tracked blueprint", len(made) == before + 1, made)
        adopted = made[-1]["definition"] if len(made) == before + 1 else None
        snap = stored(game, adopted, "snap") if adopted else False
        t.check("it keeps the blueprint's grid size and absolute snapping",
                isinstance(snap, dict) and snap.get("x") == 8 and snap.get("y") == 6 and snap.get("absolute") is True, snap)
        anchor = made[-1]["anchor"] if adopted else {}
        t.check("its grid lies where the game put the placement", isinstance(snap, dict) and anchor
                and snap.get("rx") == int(anchor["x"]) % 8 and snap.get("ry") == int(anchor["y"]) % 6, (snap, anchor))
        mirror = game.call("mirror_snap", adopted) if adopted else {}
        t.check("its blueprint snaps the same way", mirror.get("x") == 8 and mirror.get("y") == 6 and mirror.get("absolute") is True, mirror)
        game.run("game.players[1].clear_cursor()")

        # ---- solar power in the production report: made even when never opened in the editor, on average over the day
        game.call("clear_area", 2600, -840, 2640, -820)
        for x in range(2601, 2619, 3):
            game.call("place", "solar-panel", x + 0.5, -835.5, 0)
        game.call("place", "substation", 2610, -832, 0)
        day = json.loads(game.run("local s = game.surfaces.nauvis rcon.print(helpers.table_to_json({dusk = s.dusk, evening = s.evening, "
                                  "morning = s.morning, dawn = s.dawn, always = s.always_day, sun = s.get_property('solar-power'), "
                                  "mult = s.solar_power_multiplier}))").strip())
        share = 1 if day["always"] else day["dusk"] + (1 - day["dawn"]) + (day["evening"] - day["dusk"]) / 2 + (day["dawn"] - day["morning"]) / 2
        expected = 6 * 60000 * day["sun"] / 100 * day["mult"] * share
        before = game.call("production").get("power_made", 0)
        game.call("capture", "solarcell", 2600, -840, 2625, -830)
        game.call("track", "solarcell", 2600, -840, 0)
        after = game.call("production").get("power_made", 0)
        t.check("a solar field never opened in the editor counts what its panels make, over the day and night",
                abs((after - before) - expected) < 1, (after - before, expected, day))
        game.call("lab_open_player", "solarcell")
        game.call("lab_ensure_power")
        groups = [g for g in game.call("lab_power")["groups"] if g["makes_max"] > 0]
        t.check("in the editor its panels make that average, their peak the most", len(groups) == 1
                and abs(groups[0]["makes_max"] - 6 * 60000 * day["sun"] / 100) < 1
                and abs(groups[0]["makes"] - groups[0]["makes_max"] * share) < 1, (groups, share))
        game.call("discard_player")
        t.wait_until(lambda: not game.call("lab_state")["open"], 10)

        # ---- a plain blueprint pasted again (Shift) over its placement, after what was in the way is gone, makes no second blueprint
        game.call("clear_area", 2600, -810, 2640, -770)
        game.run("game.players[1].teleport({x=2610, y=-790})")
        game.rcon.command('/c local p = game.players[1] p.clear_cursor() p.cursor_stack.set_stack{name="blueprint"} local s = p.cursor_stack '
                          's.label = "Strip" s.set_blueprint_entities{{entity_number=1,name="transport-belt",position={x=0.5,y=0.5}},'
                          '{entity_number=2,name="transport-belt",position={x=1.5,y=0.5}},{entity_number=3,name="transport-belt",position={x=2.5,y=0.5}},'
                          '{entity_number=4,name="inserter",position={x=4.5,y=0.5}},{entity_number=5,name="inserter",position={x=5.5,y=0.5}}}')
        def design_count():
            return int(game.run("__living-blueprints__ local n = 0 for _ in pairs(storage.lb.definitions) do n = n + 1 end rcon.print(n)").strip())
        # (where the inserters land: a trial paste 20 tiles further down, with linking off, taken away again)
        game.rcon.command("/sc __living-blueprints__ game.players[1].mod_settings['lb-adopt-blueprints'] = { value = false }")
        game.call("place_from_cursor", 2610.5, -780.5, 0, False, False, "forced")
        spots = json.loads(game.run("local list = {} for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{area={{2600,-790},{2640,-770}}, "
                                    "ghost_name='inserter'}) do list[#list + 1] = {g.position.x, g.position.y} end "
                                    "rcon.print(helpers.table_to_json(list))").strip())
        game.call("clear_area", 2600, -790, 2640, -770)
        game.rcon.command("/sc __living-blueprints__ game.players[1].mod_settings['lb-adopt-blueprints'] = { value = true }")
        t.check("the trial paste shows where the inserters go", len(spots) == 2, spots)
        for x, y in spots:
            game.run("game.surfaces.nauvis.create_entity{name='stone-wall', position={%s, %s}, force='neutral'}" % (x, y - 20))
        placements, designs = len(game.call("instances")), design_count()
        game.call("place_from_cursor", 2610.5, -800.5, 0, False, False, "forced")
        t.wait_until(lambda: len(game.call("instances")) == placements + 1, 6)
        t.check("pasted with the inserters' spots in the way, it becomes a blueprint with a placement",
                len(game.call("instances")) == placements + 1 and design_count() == designs + 1, (game.call("instances"), design_count()))
        game.run("for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{area={{2600,-810},{2640,-790}}, name='stone-wall'}) do e.destroy() end")
        game.call("place_from_cursor", 2610.5, -800.5, 0, False, False, "forced")
        made = game.run("rcon.print(#game.surfaces.nauvis.find_entities_filtered{area={{2600,-810},{2640,-790}}, ghost_name='inserter'})").strip()
        game.wait_ticks(90)
        t.check("pasting it again over its placement makes no blueprint of what was in the way before", design_count() == designs + 1
                and made == "2", (design_count(), designs + 1, made))
        t.check("and no second placement", len(game.call("instances")) == placements + 1, game.call("instances"))
        game.run("game.players[1].clear_cursor()")

        # ---- a living blueprint pasted over its own buildings, which are no placement: they are linked again
        game.call("clear_area", 2650, -840, 2700, -790)
        game.run("game.players[1].teleport({x=2660, y=-842})")
        game.call("place", "assembling-machine-1", 2655.5, -835.5, 0, "iron-gear-wheel")
        game.call("place", "inserter", 2658.5, -835.5, 4)
        game.call("place", "wooden-chest", 2659.5, -835.5, 0)
        game.call("capture", "relinked", 2653, -838, 2661, -833)
        game.call("give", "relinked")
        # (where a paste at a point puts the design: pasted once on open ground, then that placement and its buildings taken away again)
        before = {i["id"] for i in game.call("instances")}
        game.run("game.players[1].teleport({x=2680, y=-820})")
        game.call("place_from_cursor", 2680.5, -815.5, 0)
        t.wait_until(lambda: len(game.call("instances")) > len(before), 6)
        trial = [i for i in game.call("instances") if i["id"] not in before]
        t.check("the blueprint pasted on open ground is a placement", len(trial) == 1, trial)
        if len(trial) == 1:
            offset = (2680.5 - trial[0]["anchor"]["x"], -815.5 - trial[0]["anchor"]["y"])
            game.call("drop_instance", trial[0]["id"])
            game.call("clear_area", 2665, -825, 2700, -800)
            game.call("give", "relinked")
            game.run("game.players[1].teleport({x=2660, y=-842})")
            count = len(game.call("instances"))
            game.call("place_from_cursor", 2653 + offset[0], -838 + offset[1], 0)
            t.wait_until(lambda: len(game.call("instances")) == count + 1, 6)
            linked = [i for i in game.call("instances") if i["definition"] == "relinked"]
            t.check("pasted over its own buildings, they become a placement of it", len(linked) == 1
                    and linked[0]["anchor"] == {"x": 2653, "y": -838} and linked[0]["conflicts"] == 0, linked)
        game.run("game.players[1].clear_cursor()")

        # ---- its blueprint turned and pasted over a placement: the turned one is the placement, the one it was pasted over is let go (its name
        # stayed on as it was turned before, over the new one; and its buildings, still standing while they waited to be removed, were linked again)
        game.call("clear_area", 2700, -860, 2760, -800)
        game.run("game.players[1].teleport({x=2730, y=-845})")
        game.call("place", "transport-belt", 2711.5, -835.5, 0)
        game.call("place", "transport-belt", 2711.5, -834.5, 0)
        game.call("place", "inserter", 2713.5, -833.5, 4)
        game.call("place", "assembling-machine-1", 2716.5, -833.5, 0, "iron-gear-wheel")
        game.call("place", "wooden-chest", 2719.5, -835.5, 0)
        game.call("capture", "turned", 2711, -836, 2721, -831)
        game.call("clear_area", 2700, -860, 2760, -800)
        revive = "for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{area={{2700,-860},{2760,-800}}, type='entity-ghost'}) do g.revive() end"
        of_turned = lambda: [i for i in game.call("instances") if i["definition"] == "turned"]  # noqa: E731
        game.call("give", "turned")
        game.call("place_from_cursor", 2730, -835, 0)
        t.wait_until(lambda: len(of_turned()) == 1, 6)
        game.run(revive)
        first = of_turned()
        game.call("give", "turned")
        game.call("place_from_cursor", 2730, -835, 4, False, False, "superforced")
        t.wait_until(lambda: [i["id"] for i in of_turned()] != [i["id"] for i in first], 6)
        game.wait_ticks(90)
        game.run("for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{area={{2700,-860},{2760,-800}}, to_be_deconstructed=true}) do "
                 "e.destroy{raise_destroy=true} end " + revive)
        game.wait_ticks(90)
        game.run("game.players[1].clear_cursor()")
        now = of_turned()
        t.check("pasted turned over its placement, the turned one is the only placement there", len(first) == 1 and len(now) == 1
                and now[0]["id"] != first[0]["id"] and now[0]["anchor"] != first[0]["anchor"], (first, now))
        names = game.run("local n = 0 for _, r in pairs(rendering.get_all_objects('living-blueprints')) do if r.type == 'text' and r.render_mode == 'game' "
                         "and type(r.text) == 'table' and r.text[1] == 'lb-map.map-name' and r.target.position.x > 2700 and r.target.position.x < 2760 "
                         "and r.target.position.y > -860 and r.target.position.y < -800 then n = n + 1 end end rcon.print(tostring(n))").strip()
        t.check("... with one name over it, not also the old one's as it was turned before", names == "1", names)

        # ---- pasted turned, with machines that have no pipes (an assembling machine 1; Krastorio 2's furnaces): their ghosts turn, but robots
        # build them facing north. Each one built was taken as a placement of its own, at a place of its own (a report with Companion Drones)
        area = "{{2770,-860},{2850,-800}}"
        game.call("clear_area", 2770, -860, 2850, -800)
        game.run("game.players[1].teleport({x=2810, y=-845})")
        game.call("place", "transport-belt", 2781.5, -835.5, 0)
        game.call("place", "transport-belt", 2781.5, -834.5, 0)
        game.call("place", "assembling-machine-1", 2784.5, -834.5, 0, "iron-gear-wheel")
        game.call("place", "assembling-machine-1", 2787.5, -834.5, 0, "iron-gear-wheel")
        game.call("place", "wooden-chest", 2789.5, -835.5, 0)
        game.call("capture", "pipeless", 2781, -836, 2791, -832)
        game.call("clear_area", 2770, -860, 2850, -800)
        of_pipeless = lambda: [i for i in game.call("instances") if i["definition"] == "pipeless"]  # noqa: E731
        for x, direction in ((2800, 4), (2825, 8)):
            game.call("give", "pipeless")
            game.call("place_from_cursor", x, -835, direction)
            game.wait_ticks(30)
        game.run("game.players[1].clear_cursor()")
        t.wait_until(lambda: len(of_pipeless()) == 2, 6)
        game.run("local s, f = game.surfaces.nauvis, game.players[1].force "
                 "local r = s.create_entity{name='roboport', position={x=2812, y=-820}, force=f} "
                 "s.create_entity{name='electric-energy-interface', position={x=2816, y=-820}, force=f} "
                 "s.create_entity{name='medium-electric-pole', position={x=2814.5, y=-821.5}, force=f} "
                 "r.insert{name='construction-robot', count=50} "
                 "local c = s.create_entity{name='storage-chest', position={x=2812.5, y=-815.5}, force=f} "
                 "for _, n in pairs({'assembling-machine-1', 'transport-belt', 'wooden-chest'}) do c.insert{name=n, count=20} end")
        ghosts = "rcon.print(tostring(#game.surfaces.nauvis.find_entities_filtered{area=%s, type='entity-ghost'}))" % area
        t.wait_until(lambda: game.run(ghosts).strip() == "0", 60)
        game.wait_ticks(90)
        built = of_pipeless()
        t.check("pasted turned, its machines without pipes built by robots: still one placement each, none wrong", len(built) == 2
                and all(i["conflicts"] == 0 for i in built), built)

    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
