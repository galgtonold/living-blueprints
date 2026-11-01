"""Many kinds of buildings go through a design and come out the same.

For each case a few buildings are made with their settings (modules, filters, circuit wires, train stops, turrets with
ammo, robots in a roboport...), a design is captured from them, and the design is built again in two ways: from its
blueprint (what a player places) and part by part (what a placement does). What stands there afterwards must read
the same as the original: the same parts in the same relative places with the same settings, and the same circuit
wires. A case that differs is a place where a design does not carry something.

Usage: python tools/roundtrip_test.py ["case name" ...]
"""
import sys

import integration_test as t
import player_test as pt

# Each case builds its buildings with the Lua variables s (surface), f (force), d (defines.direction), x and y (the
# corner of its area). Settings that the game refuses are skipped by pcall, so a case stays valid when one is missing.
CASES = {
    "machines with modules": """
        local m = s.create_entity{name='assembling-machine-2', position={x=x+2.5, y=y+2.5}, force=f}
        m.set_recipe('iron-gear-wheel') m.get_module_inventory().insert{name='speed-module', count=2}
        local b = s.create_entity{name='beacon', position={x=x+8.5, y=y+2.5}, force=f}
        b.get_module_inventory().insert{name='speed-module', count=2}
        local c = s.create_entity{name='chemical-plant', position={x=x+2.5, y=y+8.5}, force=f}
        c.set_recipe('sulfur')
        local k = s.create_entity{name='electric-furnace', position={x=x+8.5, y=y+8.5}, force=f}
    """,
    "inserters": """
        local a = s.create_entity{name='fast-inserter', position={x=x+1.5, y=y+1.5}, direction=d.east, force=f}
        pcall(function() a.set_filter(1, 'iron-plate') a.use_filters = true a.inserter_filter_mode = 'blacklist' end)
        pcall(function() a.inserter_stack_size_override = 2 end)
        local b = s.create_entity{name='stack-inserter', position={x=x+4.5, y=y+1.5}, direction=d.north, force=f}
        pcall(function() b.inserter_stack_size_override = 3 end)
        s.create_entity{name='long-handed-inserter', position={x=x+7.5, y=y+1.5}, direction=d.south, force=f}
    """,
    "belts": """
        for i = 0, 3 do s.create_entity{name='transport-belt', position={x=x+0.5+i, y=y+0.5}, direction=d.east, force=f} end
        s.create_entity{name='fast-transport-belt', position={x=x+4.5, y=y+0.5}, direction=d.south, force=f}
        s.create_entity{name='underground-belt', position={x=x+0.5, y=y+3.5}, direction=d.east, force=f, type='input'}
        s.create_entity{name='underground-belt', position={x=x+3.5, y=y+3.5}, direction=d.east, force=f, type='output'}
        local sp = s.create_entity{name='splitter', position={x=x+2, y=y+6.5}, direction=d.east, force=f}
        pcall(function() sp.splitter_input_priority = 'left' sp.splitter_output_priority = 'right' sp.splitter_filter = {name='iron-plate'} end)
        local l = s.create_entity{name='loader', position={x=x+7, y=y+3.5}, direction=d.east, force=f, type='output'}
        pcall(function() l.set_filter(1, 'copper-plate') end)
    """,
    "chests": """
        local a = s.create_entity{name='steel-chest', position={x=x+1.5, y=y+1.5}, force=f}
        pcall(function() a.get_inventory(defines.inventory.chest).set_bar(5) end)
        local b = s.create_entity{name='storage-chest', position={x=x+3.5, y=y+1.5}, force=f}
        pcall(function() b.storage_filter = {name='iron-plate'} end)
        s.create_entity{name='passive-provider-chest', position={x=x+5.5, y=y+1.5}, force=f}
        s.create_entity{name='buffer-chest', position={x=x+7.5, y=y+1.5}, force=f}
        s.create_entity{name='requester-chest', position={x=x+9.5, y=y+1.5}, force=f}
        s.create_entity{name='infinity-chest', position={x=x+11.5, y=y+1.5}, force=f}
    """,
    "circuits with wires": """
        local a = s.create_entity{name='constant-combinator', position={x=x+1.5, y=y+1.5}, force=f}
        local b = s.create_entity{name='arithmetic-combinator', position={x=x+4, y=y+1.5}, direction=d.east, force=f}
        pcall(function() b.get_or_create_control_behavior().parameters = {first_signal={type='virtual', name='signal-A'}, operation='+',
          second_constant=5, output_signal={type='virtual', name='signal-B'}} end)
        local l = s.create_entity{name='small-lamp', position={x=x+7.5, y=y+1.5}, force=f}
        pcall(function() l.get_or_create_control_behavior().circuit_condition = {first_signal={type='virtual', name='signal-B'}, comparator='>', constant=3} end)
        local D = s.create_entity{name='decider-combinator', position={x=x+4, y=y+5.5}, direction=d.east, force=f}
        a.get_wire_connector(defines.wire_connector_id.circuit_red, true).connect_to(b.get_wire_connector(defines.wire_connector_id.combinator_input_red, true))
        b.get_wire_connector(defines.wire_connector_id.combinator_output_red, true).connect_to(l.get_wire_connector(defines.wire_connector_id.circuit_red, true))
        a.get_wire_connector(defines.wire_connector_id.circuit_green, true).connect_to(D.get_wire_connector(defines.wire_connector_id.combinator_input_green, true))
    """,
    "fluids": """
        s.create_entity{name='pipe', position={x=x+1.5, y=y+1.5}, force=f}
        s.create_entity{name='pipe-to-ground', position={x=x+2.5, y=y+1.5}, direction=d.east, force=f}
        s.create_entity{name='storage-tank', position={x=x+5, y=y+2}, force=f}
        local p = s.create_entity{name='pump', position={x=x+8, y=y+1.5}, direction=d.east, force=f}
        pcall(function() p.fluidbox.set_filter(1, {name='water'}) end)
        local b = s.create_entity{name='boiler', position={x=x+2.5, y=y+6}, force=f}
        pcall(function() b.insert{name='coal', count=5} end)
        s.create_entity{name='steam-engine', position={x=x+8.5, y=y+7.5}, direction=d.south, force=f}
    """,
    "power and defence": """
        s.create_entity{name='substation', position={x=x+2, y=y+2}, force=f}
        s.create_entity{name='accumulator', position={x=x+5, y=y+2}, force=f}
        s.create_entity{name='solar-panel', position={x=x+8.5, y=y+2.5}, force=f}
        local g = s.create_entity{name='gun-turret', position={x=x+2, y=y+6}, force=f}
        pcall(function() g.insert{name='firearm-magazine', count=10} end)
        local r = s.create_entity{name='roboport', position={x=x+7, y=y+7}, force=f}
        pcall(function() r.insert{name='logistic-robot', count=2} r.insert{name='construction-robot', count=2} end)
        s.create_entity{name='radar', position={x=x+2.5, y=y+11.5}, force=f}
        s.create_entity{name='stone-wall', position={x=x+7.5, y=y+11.5}, force=f}
        s.create_entity{name='gate', position={x=x+9.5, y=y+11.5}, direction=d.east, force=f}
    """,
    "trains": """
        s.create_entity{name='straight-rail', position={x=x+1, y=y+1}, direction=d.north, force=f}
        s.create_entity{name='straight-rail', position={x=x+1, y=y+3}, direction=d.north, force=f}
        local stop = s.create_entity{name='train-stop', position={x=x+3, y=y+2}, direction=d.north, force=f}
        pcall(function() stop.backer_name = 'Test stop' stop.color = {r=1, g=0, b=0} end)
        s.create_entity{name='rail-signal', position={x=x+3.5, y=y+6.5}, direction=d.north, force=f}
        s.create_entity{name='rail-chain-signal', position={x=x+5.5, y=y+6.5}, direction=d.north, force=f}
    """,
    "requests and signals": """
        local r = s.create_entity{name='requester-chest', position={x=x+1.5, y=y+1.5}, force=f}
        pcall(function() local sec = r.get_logistic_sections().add_section() sec.set_slot(1, {value='iron-plate', min=100}) end)
        local b = s.create_entity{name='buffer-chest', position={x=x+3.5, y=y+1.5}, force=f}
        pcall(function() local sec = b.get_logistic_sections().add_section() sec.set_slot(1, {value='copper-plate', min=50}) end)
        local c = s.create_entity{name='constant-combinator', position={x=x+6.5, y=y+1.5}, force=f}
        pcall(function() local sec = c.get_or_create_control_behavior().add_section() sec.set_slot(1, {value={type='virtual', name='signal-A'}, min=7}) end)
        local mirrored = s.create_entity{name='decider-combinator', position={x=x+4, y=y+5.5}, direction=d.east, force=f}
        pcall(function() mirrored.mirroring = true end)
    """,
    "fuel and burners": """
        local a = s.create_entity{name='stone-furnace', position={x=x+2, y=y+2}, force=f}
        pcall(function() a.insert{name='coal', count=10} end)
        local b = s.create_entity{name='burner-inserter', position={x=x+5.5, y=y+2.5}, direction=d.east, force=f}
        pcall(function() b.insert{name='wood', count=2} end)
        local boiler = s.create_entity{name='boiler', position={x=x+2.5, y=y+7}, force=f}
        pcall(function() boiler.insert{name='solid-fuel', count=3} end)
    """,
    "other machines": """
        local lab = s.create_entity{name='lab', position={x=x+2.5, y=y+2.5}, force=f}
        s.create_entity{name='programmable-speaker', position={x=x+7.5, y=y+2.5}, force=f}
        s.create_entity{name='power-switch', position={x=x+2, y=y+6.5}, force=f}
    """,
}

OFFSETS = {"blueprint": 40, "sync": 80}


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        import player_test as player

        player.start_client()
        player.wait_for_player(game)
        game.call("ensure_character")
        game.run("game.surfaces.nauvis.request_to_generate_chunks({x=300,y=300}, 12) game.surfaces.nauvis.force_generate_chunk_requests()")
        game.run("for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{type={'locomotive', 'cargo-wagon', 'fluid-wagon'}}) do e.destroy() end")
        game.call("clear_area", 90, 90, 260, 460)

        only = [name for name in sys.argv[1:] if name in CASES]
        for row, (name, builder) in enumerate(CASES.items()):
            if only and name not in only:
                continue
            x, y = 100, 100 + row * 40
            area = (x, y, x + 20, y + 20)
            game.call("clear_area", x - 5, y - 5, x + 120, y + 25)
            # Plain ground everywhere the case builds, so water or a cliff in the test map cannot refuse a part.
            game.run("local t = {} for gx = %d, %d do for gy = %d, %d do t[#t + 1] = {name = 'grass-1', position = {x = gx, y = gy}} end end "
                     "game.surfaces.nauvis.set_tiles(t)" % (x - 6, x + 125, y - 6, y + 26))
            rcon.command("/c local s = game.surfaces.nauvis local f = game.forces.player local d = defines.direction "
                         "local x, y = %d, %d %s" % (x, y, " ".join(builder.split())))
            original = game.call("states", *area)
            wires = game.call("wire_count", *area)["count"]
            if not original:
                t.check(f"{name}: something was built", False, "nothing in the area")
                continue
            design = game.call("create_design", name, *area)["id"]
            stored = len(game.call("definition", design)["elements"])
            t.check(f"{name}: every part is in the design", stored == len(original), (stored, len(original)))

            # Exported as a blueprint string and imported again, the design keeps its parts and wires.
            came_back = game.call("exchange", [design])
            same_parts = len(came_back["designs"]) == 1 and len(came_back["designs"][0]["parts"]) == stored
            t.check(f"{name}: a string export and import keeps every part", same_parts, came_back)
            if same_parts and wires:
                t.check(f"{name}: and the wires", came_back["designs"][0]["wires"] == game.call("definition", design)["wires"], came_back)

            for how, offset in OFFSETS.items():
                bx, by = x + offset, y
                if how == "blueprint":
                    game.call("build_mirror", design, bx + 10, by + 10)
                else:
                    built = game.call("build_by_sync", design, bx, by)
                    if built["failed"]:
                        print("   not built by sync:", built["failed"])
                game.call("revive_ghosts", bx - 5, by - 5, bx + 30, by + 30)
                rebuilt = game.call("states", bx - 5, by - 5, bx + 30, by + 30)
                same = rebuilt == original
                detail = ""
                if not same:
                    only_a = [e for e in original if e not in rebuilt]
                    only_b = [e for e in rebuilt if e not in original]
                    detail = {"missing": [(e["name"], e["x"], e["y"], e["settings"][:120]) for e in only_a][:3],
                              "extra": [(e["name"], e["x"], e["y"], e["settings"][:120]) for e in only_b][:3]}
                t.check(f"{name}: built from its {how} the same parts with the same settings", same, detail)
                if wires:
                    got = game.call("wire_count", bx - 5, by - 5, bx + 30, by + 30)["count"]
                    t.check(f"{name}: built from its {how} the circuit wires are the same", got == wires, (wires, got))

        # Trains: kept apart from the parts. They come with the design's blueprint, the editing area and a string
        # export, but a placement never compares or rebuilds them, so a moving train is never a conflict.
        x, y = 100, 400
        game.call("clear_area", x - 5, y - 5, x + 120, y + 30)
        game.run("local t = {} for gx = %d, %d do for gy = %d, %d do t[#t + 1] = {name = 'grass-1', position = {x = gx, y = gy}} end end "
                 "game.surfaces.nauvis.set_tiles(t)" % (x - 6, x + 125, y - 6, y + 30))
        rcon.command("/c local s = game.surfaces.nauvis local f = game.forces.player local d = defines.direction local x, y = %d, %d "
                     "for i = 0, 8 do s.create_entity{name='straight-rail', position={x=x+1, y=y+1+i*2}, direction=d.north, force=f} end "
                     "s.create_entity{name='inserter', position={x=x+5.5, y=y+1.5}, direction=d.east, force=f} "
                     "local l = s.create_entity{name='locomotive', position={x=x+1, y=y+4}, orientation=0, force=f} l.insert{name='coal', count=7} "
                     "s.create_entity{name='cargo-wagon', position={x=x+1, y=y+11}, orientation=0, force=f} "
                     "pcall(function() l.train.schedule = {current=1, records={{station='A', wait_conditions={{type='time', ticks=300}}}}} end)" % (x, y))
        design = game.call("create_design", "Rails and train", x, y, x + 10, y + 18)["id"]
        stored = game.call("definition", design)
        names = [e["name"] for e in stored["elements"]]
        t.check("the train is kept with the design, apart from its parts",
                stored["trains"] == 2 and "locomotive" not in names and "straight-rail" in names and "inserter" in names, (stored["trains"], names))

        def trains_in(x1, y1, x2, y2):
            return game.run("local out = {} for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{type={'locomotive', 'cargo-wagon'}, "
                            "area={{%d,%d},{%d,%d}}}) do out[#out + 1] = e.name .. '@' .. e.position.x .. ',' .. e.position.y .. (e.type == 'locomotive' and (':coal' .. e.get_fuel_inventory().get_item_count('coal')) or '') end "
                            "table.sort(out) rcon.print(table.concat(out, ' '))" % (x1, y1, x2, y2)).strip()
        original = trains_in(x, y, x + 10, y + 18)
        # Built from the design's blueprint where rails exist: the same train (its fuel is an order the game fills).
        rcon.command("/c local s = game.surfaces.nauvis local f = game.forces.player local d = defines.direction local x, y = %d, %d "
                     "for i = 0, 8 do s.create_entity{name='straight-rail', position={x=x+41, y=y+1+i*2}, direction=d.north, force=f} end" % (x, y))
        game.call("build_mirror", design, x + 40 + 5, y + 7)
        game.call("revive_ghosts", x + 35, y - 5, x + 60, y + 25)
        rebuilt = trains_in(x + 40, y, x + 50, y + 18)
        t.check("the design's blueprint builds the locomotive and the wagon again",
                original != "" and rebuilt.count("locomotive") == 1 and rebuilt.count("cargo-wagon") == 1, (original, rebuilt))

        # The placement ignores the trains: a placement made where a train stands has no conflicts and no actions.
        instance = game.call("track", design, x, y, 0)["instance"]
        plan = game.call("sync_instance", instance)
        t.check("a train on a placement causes no conflicts and no actions", plan["conflicts"] == [] and plan["actions"] == [], plan)
        again = game.call("exchange", [design])
        t.check("a string export and import keeps the train", again["designs"] and again["designs"][0]["trains"] == 2, again)

        # The editing area shows the train and keeps it on saving.
        t.check("the player opens the design with a train", game.call("lab_open_player", design).get("ok") is True)
        origin = game.call("lab_origin", design)
        inside = game.run("rcon.print(#game.surfaces['linked-blueprints-lab'].find_entities_filtered{type={'locomotive', 'cargo-wagon'}})").strip()
        t.check("the train stands in the editing area", inside == "2", inside)
        t.wait_until(lambda: game.run("local l = game.surfaces['linked-blueprints-lab'].find_entities_filtered{type='locomotive'}[1] "
                                      "rcon.print(l and l.get_fuel_inventory().get_item_count('coal') or -1)").strip() == "7", 6)
        fuel = game.run("local l = game.surfaces['linked-blueprints-lab'].find_entities_filtered{type='locomotive'}[1] "
                        "rcon.print(l and l.get_fuel_inventory().get_item_count('coal') or -1)").strip()
        t.check("and its fuel is in it", fuel == "7", fuel)
        t.check("opening it unchanged shows no changes", game.call("lab_meta", None, None, None)["changes"] is False)
        game.call("lab_commit_player")
        t.check("saving keeps the train", game.call("definition", design)["trains"] == 2)
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)

    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
