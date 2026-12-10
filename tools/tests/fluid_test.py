"""Fluid figures at drains and the efficiency of machines in the editing area.

A chemical plant cracks light oil with water into petroleum gas; infinity pipes feed it and a drain (an infinity pipe with no fluid chosen) takes the gas
away. The figure at the drain is what arrives, as at the end of a belt; the plant's figure is what it does of what it could. Without the light oil
the plant waits, and nothing arrives.

Usage: python tools/tests/fluid_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import sys

import integration_test as t
import player_test as pt


def main() -> int:
    with pt.joined_game() as game:
        game.call("ensure_character")
        game.call("create_definition", "fluidlab")
        game.call("lab_open_player", "fluidlab")
        game.wait_ticks(60)  # (the editing area and the client settle)
        origin = game.call("lab_origin", "fluidlab")
        ox, oy = origin["x"], origin["y"]

        def put(name, x, y, fluid=None, recipe=None, direction=0):
            lua = ("local s=game.surfaces['living-blueprints-lab'] local f=game.players[1].force "
                   f"local e=s.create_entity{{name='{name}', position={{x={ox + x},y={oy + y}}}, force=f, direction={direction}}} ")
            if fluid:
                lua += f"e.set_infinity_pipe_filter({{name='{fluid}', percentage=1, mode='at-least'}}) "
            if recipe:
                lua += f"e.set_recipe('{recipe}') "
            lua += "rcon.print(e and e.name or 'none')"
            return game.run(lua).strip()

        def report():
            return game.call("flow_last_report")

        put("chemical-plant", 30.5, 30.5, recipe="light-oil-cracking")
        put("lb-infinity-pipe", 29.5, 28.5, fluid="water")
        put("lb-infinity-pipe", 31.5, 28.5, fluid="light-oil")
        put("lb-infinity-pipe", 29.5, 32.5)
        put("lb-infinity-pipe", 31.5, 32.5)
        t.wait_until(lambda: report().get("fluid_ends"), 20)
        ends = report().get("fluid_ends", [])
        t.check("a drain shows the fluid that arrives at it", len(ends) == 1 and ends[0]["fluid"] == "petroleum-gas" and ends[0]["flow"] > 0, ends)
        plant = [m for m in report().get("machines", []) if m["name"] == "chemical-plant"]
        t.check("the plant works at its full speed", plant and plant[0]["crafts"] > 0 and plant[0]["limited_by"] == "speed", plant)
        # What the infinity pipes give is what the plant takes (30 light oil and 30 water a craft), no longer an amount left open ("?" in the
        # production tab).
        takes = {e["name"]: e["rate"] for e in (game.call("lab_flow_summary").get("summary") or {}).get("takes", [])}
        wanted = plant[0]["crafts"] * 30 if plant else 0
        t.check("the design takes the light oil and water its plant uses from the infinity pipes",
                wanted > 0 and abs(takes.get("light-oil", 0) - wanted) < 0.1 and abs(takes.get("water", 0) - wanted) < 0.1, (takes, wanted))

        # The light oil stops coming: the plant waits for it and nothing arrives at the drain.
        game.run(f"local s=game.surfaces['living-blueprints-lab'] for _, e in pairs(s.find_entities_filtered{{name='lb-infinity-pipe', position={{x={ox + 31.5},y={oy + 28.5}}}, radius=0.4}}) do e.destroy() end")
        t.wait_until(lambda: [m for m in report().get("machines", []) if m["name"] == "chemical-plant" and m["crafts"] == 0], 20)
        plant = [m for m in report().get("machines", []) if m["name"] == "chemical-plant"]
        t.check("without the light oil the plant waits for it", plant and plant[0]["crafts"] == 0 and plant[0]["limited_by"] == "input:light-oil", plant)
        t.check("and nothing arrives at the drain", all(e["flow"] == 0 for e in report().get("fluid_ends", [])), report().get("fluid_ends"))

        # The efficiency view writes the figures over the machines without errors.
        game.call("gui_click", "lb-efficiency")
        game.wait_ticks(30)
        t.check("the efficiency view can be turned on", game.call("lab_state").get("open") == "fluidlab", game.call("lab_state"))
        # Away from the editing area (the map view of the real world) while the design is open: its windows give way to one button that returns.
        game.run("local p=game.players[1] p.set_controller{type=defines.controllers.remote, position={x=0,y=0}, surface=game.surfaces.nauvis}")
        game.wait_ticks(10)
        state = game.run("local p=game.players[1] local t=p.gui.screen['lb-toolbar'] rcon.print(tostring(p.surface.name)..'|'..tostring(t and t.visible)..'|'..tostring(p.gui.screen['lb-away'] ~= nil))").strip()
        t.check("looking at another surface hides the top bar and shows the return button", state.endswith("false|true") and not state.startswith("living-blueprints-lab"), state)
        game.call("gui_click", "lb-away-return")
        game.wait_ticks(10)
        state = game.run("local p=game.players[1] local t=p.gui.screen['lb-toolbar'] rcon.print(tostring(p.surface.name)..'|'..tostring(t and t.visible)..'|'..tostring(p.gui.screen['lb-away'] ~= nil))").strip()
        t.check("the return button brings the player and the top bar back", state == "living-blueprints-lab|true|false", state)
        # The problem at the bottom: the roots of each machine (core/flow_cause.lua) grouped by kind and item, the one that loses most first. Circuit
        # machines that lack iron and cable machines held up by them share one cause, the iron; a second, small problem ranks below it.
        def fake(recipe, crafts, roots, x):
            return {"recipe": recipe, "crafts": crafts, "max": 1, "x": x, "y": 0, "name": "assembling-machine-2",
                    "diagnosis": {"kind": "supplier_blocked", "roots": [{"kind": k, "item": i, "at": [], "sources": []} for k, i in roots]}}
        causes = game.call("root_causes", [
            fake("electronic-circuit", 0, [("supply", "iron-plate")], 1), fake("electronic-circuit", 0.1, [("supply", "iron-plate")], 2),
            fake("copper-cable", 0.3, [("supply", "iron-plate")], 3), fake("copper-cable", 0.5, [("supply", "iron-plate")], 4),
            fake("iron-gear-wheel", 0.7, [("blocked", "iron-gear-wheel")], 5),
        ])
        t.check("machines with one root share one cause, the iron, the biggest problem",
                causes and causes[0]["kind"] == "supply" and causes[0]["item"] == "iron-plate" and causes[0]["count"] == 4, causes)
        t.check("a machine whose product has nowhere to go is a problem of its own", any(c["kind"] == "blocked" and c["item"] == "iron-gear-wheel" for c in causes), causes)
        # A mistake in a design: the circuit machine puts its circuits on the belt its cables come on, a belt that ends in a dead end. The cable machine
        # cannot get rid of its cables, and the circuit machine waits for them; the diagnosis says where the trouble is (the belt, clogged), not
        # that one waits and the other cannot leave.
        def chest(x, y, item):
            game.run("local s=game.surfaces['living-blueprints-lab'] local f=game.players[1].force "
                     f"local e=s.create_entity{{name='infinity-chest', position={{x={ox + x},y={oy + y}}}, force=f}} "
                     f"e.set_infinity_container_filter(1, {{name='{item}', count=100, mode='at-least'}})")

        north, west, south = 0, 12, 8
        east = 4
        for x in range(30, 53):
            put("transport-belt", x + 0.5, 100.5, direction=east)
        put("assembling-machine-2", 35.5, 97.5, recipe="copper-cable")
        put("inserter", 35.5, 99.5, direction=north)  # takes from the machine, drops on the belt
        chest(32.5, 97.5, "copper-plate")
        put("inserter", 33.5, 97.5, direction=west)  # takes from the chest, drops into the machine
        put("assembling-machine-2", 44.5, 103.5, recipe="electronic-circuit")
        put("inserter", 43.5, 101.5, direction=north)  # takes cables from the belt
        put("inserter", 45.5, 101.5, direction=south)  # puts circuits on the same belt (the mistake)
        chest(41.5, 103.5, "iron-plate")
        put("inserter", 42.5, 103.5, direction=west)
        # A second circuit machine further along the same belt: it has iron and takes cables from the belt, but the belt is full of circuits that
        # cannot leave. It is held up by those circuits, not "waiting for cables".
        put("assembling-machine-2", 49.5, 103.5, recipe="electronic-circuit")
        put("inserter", 48.5, 101.5, direction=north)
        chest(53.5, 103.5, "iron-plate")
        put("inserter", 52.5, 103.5, direction=east)
        t.wait_until(lambda: [m for m in report().get("machines", []) if m["recipe"] == "copper-cable" and m.get("diagnosis")], 30)
        cables = [m for m in report().get("machines", []) if m["recipe"] == "copper-cable"]
        circuits = [m for m in report().get("machines", []) if m["recipe"] == "electronic-circuit"]
        t.check("the circuit machine is named the root: its circuits have nowhere to go (the belt ends)",
                circuits and (circuits[0].get("diagnosis") or {}).get("kind") == "stuck", circuits)
        late = [m for m in report().get("machines", []) if m["recipe"] == "electronic-circuit" and m["x"] > 48]
        ldiag = (late[0].get("diagnosis") if late else None) or {}
        # (it has no inserter to take its circuits out either: that, which stops it whatever arrives, may be what it is told)
        t.check("a circuit machine further along, that has iron and cables passing, is held up by the circuits on its belt (or has nothing to take them out)",
                ldiag.get("kind") in ("supplier_blocked", "stuck", "no_output") and ldiag.get("root") and ldiag["root"][0] == "electronic-circuit", late)
        cdiag = (cables[0].get("diagnosis") if cables else None) or {}
        t.check("the cable machine is told its belt is clogged by the circuits, not by its own cables",
                cdiag.get("kind") in ("output_dead_end", "consumer_blocked") and cdiag.get("root") == ["electronic-circuit"], cables)
        # The analysis window: opens, lists the problems with the root cause first, and has a line for every machine.
        game.call("gui_click", "lb-dashboard-open")
        game.wait_ticks(10)
        text = game.run("local f=game.players[1].gui.screen['lb-dashboard'] if not f then rcon.print('none') return end local out={} "
                        "local function flat(c) if type(c)~='table' then return tostring(c) end local p={} for i=2,#c do p[#p+1]=flat(c[i]) end "
                        "if c[1]=='' then return table.concat(p) end return c[1]..'('..table.concat(p, ',')..')' end "
                        "local function walk(e) if e.type=='label' then out[#out+1]=flat(e.caption) end "
                        "for _, c in pairs(e.children) do walk(c) end end walk(f) rcon.print(table.concat(out, ' ## '))")
        t.check("the analysis window opens", text.strip() != "none", text)
        t.check("it lists a group for the circuit machine that has nowhere to put its circuits", "lb.flow-stuck([virtual-signal=right-arrow][item=electronic-circuit]" in text, text)
        # The machines tab: machines alike are one row, with a button that takes the view to them, the next one at each press.
        rows = game.run("local f=game.players[1].gui.screen['lb-dashboard'] local function find(e) if e.name=='lb-dash-machines' then return e end "
                        "for _, c in pairs(e.children) do local r=find(c) if r then return r end end end local g=find(f) local n, most=0, 0 "
                        "for _, c in pairs(g.children) do if c.tags and c.tags.action=='lb-dash-go' then n=n+1 most=math.max(most, #c.tags.positions) end end "
                        "rcon.print(n .. ',' .. most)").strip()
        machines = len(report().get("machines") or [])
        n_rows, most = (int(v) for v in rows.split(","))
        t.check("every machine is in a row of the report's machines tab, those alike in one", 0 < n_rows <= machines, (rows, machines))
        positions = game.run("local f=game.players[1].gui.screen['lb-dashboard'] local function find(e) if e.name=='lb-dash-machines' then return e end "
                             "for _, c in pairs(e.children) do local r=find(c) if r then return r end end end local g=find(f) "
                             "for _, c in pairs(g.children) do if c.tags and c.tags.action=='lb-dash-go' then "
                             "rcon.print(c.name .. ';' .. helpers.table_to_json(c.tags.positions)) return end end").strip()
        name, at = positions.split(";", 1)
        at = json.loads(at)
        game.call("gui_click", name, {"action": "lb-dash-go", "positions": at})
        first = game.run("local p=game.players[1].position rcon.print(p.x .. ',' .. p.y)").strip()
        game.call("gui_click", name, {"action": "lb-dash-go", "positions": at})
        second = game.run("local p=game.players[1].position rcon.print(p.x .. ',' .. p.y)").strip()
        t.check("the row's button takes the view to its machines, the next at each press",
                [float(v) for v in first.split(",")] == [float(at[0]["x"]), float(at[0]["y"])], (first, at[:2]))
        t.check("pressed again, to the next of them (the same, when it is the only one)", (second != first) == (len(at) > 1), (first, second, at))
        game.run("local f=game.players[1].gui.screen['lb-dashboard'] if f then f.destroy() end")
        # An inserter swapped for another kind is a change the figures follow at once (they are dimmed, and worked out again), not after the regular check.
        before = report().get("debug", {}).get("last", 0)
        game.run("local s=game.surfaces['living-blueprints-lab'] for _, e in pairs(s.find_entities_filtered{name='inserter', position={x=%s,y=%s}, radius=0.4}) do e.destroy() end "
                 "s.create_entity{name='fast-inserter', position={x=%s,y=%s}, force=game.players[1].force, direction=0}" % (ox + 35.5, oy + 99.5, ox + 35.5, oy + 99.5))
        t.wait_until(lambda: report().get("debug", {}).get("last", 0) > before, 6)
        t.check("swapping an inserter for a faster one starts new figures at once", report().get("debug", {}).get("last", 0) > before, report().get("debug"))

        # A machine that empties barrels makes water as well as empty barrels. An inserter takes the barrels, never the water (it carried both,
        # and the water filled its hand); with no pipe for the water the machine stops, and is told so, not that the inserter is too slow.
        def barrels():
            found = [m for m in report().get("machines", []) if m.get("recipe") == "empty-water-barrel"]
            return found[0] if found else None

        put("assembling-machine-2", 130.5, 30.5, recipe="empty-water-barrel")
        put("inserter", 129.5, 28.5, direction=0)
        put("inserter", 129.5, 32.5, direction=0)
        for bx in (129.5, 130.5, 131.5):
            put("transport-belt", bx, 27.5, direction=4)
            put("transport-belt", bx, 33.5, direction=4)
        game.call("supply_make", ox + 128.5, oy + 27.5, "east", ["water-barrel"], [], 0, 0, "living-blueprints-lab")
        game.call("supply_make", ox + 132.5, oy + 33.5, "east", [], [], 0, 0, "living-blueprints-lab")
        t.wait_until(lambda: barrels() and barrels().get("diagnosis"), 20)
        machine = barrels() or {}
        t.check("with no pipe for its water the barrel machine stops, and is told nothing takes the water from its pipes",
                machine.get("crafts") == 0 and machine.get("limited_by") == "output:water"
                and (machine.get("diagnosis") or {}).get("kind") == "no_pipe", machine)
        put("lb-infinity-pipe", 130.5, 32.5)
        t.wait_until(lambda: barrels() and barrels().get("crafts", 0) > 0, 20)
        machine = barrels() or {}
        t.check("with a drain for the water it empties barrels, as fast as the inserter takes them out", machine.get("crafts", 0) > 0.5, machine)
        # (the ends of belts, not the drain of the water: that says what arrives at it, as it should)
        ends = [e for e in (report().get("ends") or []) if "forward" in e and "[fluid=water]" in json.dumps(e)]
        t.check("and no water comes onto the belt", not ends, ends)

        # A pump between pipes takes what the machines before it leave over: heavy oil comes at 20 a second, the lubricant plant before the pump
        # takes its 10 first, and the cracking plant after the pump, which could take 20, gets the other 10 (as a pump switched on by the level of
        # the pipes before it, the usual way of giving lubricant the first share).
        put("pipe", 59.5, 28.5)
        put("lb-infinity-pipe", 59.5, 27.5)
        game.call("lab_pipe_rate", ox + 59.5, oy + 27.5, "heavy-oil", 20)
        put("chemical-plant", 60.5, 30.5, recipe="lubricant")
        put("lb-infinity-pipe", 59.5, 32.5)
        put("pipe", 58.5, 28.5)
        pump = put("pump", 57, 28.5, direction=12)
        put("pipe", 55.5, 28.5)
        put("chemical-plant", 54.5, 30.5, recipe="heavy-oil-cracking")
        put("lb-infinity-pipe", 53.5, 28.5, fluid="water")
        put("lb-infinity-pipe", 53.5, 32.5)

        def plants():
            found = {m["recipe"]: m for m in report().get("machines", []) if m["name"] == "chemical-plant" and m.get("recipe") in ("lubricant", "heavy-oil-cracking")}
            return found if len(found) == 2 else None

        t.wait_until(lambda: plants() and plants()["heavy-oil-cracking"]["crafts"] > 0 and not report().get("debug", {}).get("stale"), 20)
        found = plants() or {}
        lube, crack = found.get("lubricant", {}), found.get("heavy-oil-cracking", {})
        t.check("the pump is built", pump == "pump", pump)
        t.check("the lubricant plant before the pump works at its full speed (10 heavy oil a second)",
                abs(lube.get("crafts", 0) - lube.get("max", -1)) < 0.01, found)
        t.check("the cracking plant after the pump gets the other 10 a second: half its speed",
                abs(crack.get("crafts", 0) - crack.get("max", 0) / 2) < 0.02 and crack.get("max", 0) > 0, found)

        # A nuclear reactor heats a heat exchanger through a heat pipe: the exchanger turns water into steam at its full speed (it takes 10 MW), and
        # the reactor, which makes 40 MW whether it is used or not, has a quarter of its heat used.
        put("nuclear-reactor", 100.5, 50.5)
        put("heat-pipe", 100.5, 47.5)
        exchanger = put("heat-exchanger", 100.5, 46, direction=0)
        put("lb-infinity-pipe-h", 98.5, 46.5, fluid="water")
        put("lb-infinity-pipe", 100.5, 44.5)

        def nuclear():
            ms = report().get("machines", [])
            reactor = [m for m in ms if m["name"] == "nuclear-reactor"]
            heater = [m for m in ms if m["name"] == "heat-exchanger"]
            return (reactor[0], heater[0]) if reactor and heater else None

        t.wait_until(lambda: nuclear() and nuclear()[1].get("crafts", 0) > 0 and not report().get("debug", {}).get("stale"), 20)
        found = nuclear() or ({}, {})
        reactor, heater = found
        t.check("the heat exchanger is built", exchanger == "heat-exchanger", exchanger)
        t.check("the heat exchanger makes steam at its full speed", heater.get("max", 0) > 0 and abs(heater.get("crafts", 0) - heater.get("max", -1)) < 0.01, found)
        t.check("the reactor has a quarter of its heat used (10 of 40 MW)", abs(reactor.get("heat_used", -1) - 0.25) < 0.01, found)
        status = [m for m in game.call("lab_flow_summary").get("machines", []) if m["name"] == "nuclear-reactor"]
        t.check("and its status says so", status and any("lb.flow-heat-used(25)" in line for line in status[0].get("lines", [])), status)

        # A steam engine in place of the drain uses 30 steam a second: the heat exchanger makes only that much (of the 103 it could), and the reactor
        # has some 7% of its heat used, not a quarter: what nothing uses backs up.
        game.run("local s=game.surfaces['living-blueprints-lab'] for _, e in pairs(s.find_entities_filtered{name='lb-infinity-pipe', position={x=%s,y=%s}, radius=0.4}) do e.destroy() end"
                 % (ox + 100.5, oy + 44.5))
        engine = put("steam-engine", 100.5, 42, direction=0)

        def engine_on():
            found = nuclear()
            return found if found and found[1].get("crafts", 1) < found[1].get("max", 0) * 0.9 and not report().get("debug", {}).get("stale") else None

        t.wait_until(engine_on, 20)
        reactor, heater = nuclear() or ({}, {})
        t.check("the steam engine is built", engine == "steam-engine", engine)
        t.check("the heat exchanger makes only the steam the engine uses (30 a second)", abs(heater.get("crafts", 0) - 30 / 103.09 * heater.get("max", 0)) < 0.02,
                (reactor, heater))
        t.check("and the reactor has some 7% of its heat used", abs(reactor.get("heat_used", -1) - 0.25 * 30 / 103.09) < 0.01, reactor)

    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
