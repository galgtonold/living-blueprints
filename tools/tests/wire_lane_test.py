"""Wiring up must not put an item on a lane of a belt where an inserter already puts another: that lane is fixed.

A gear assembler drops its gears on the south lane of a belt that runs east. Two machines further along take iron plates and copper plates from the
same belt. Wiring up feeds the free lane only: it must not put anything on the south lane, and says what it could not bring.
Also: requester chests ask for what their machines need; a recycler with no pole and nothing in front gets power and a drain; loaders count as
inserters.

Usage: python tools/tests/wire_lane_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import sys

import integration_test as t
import player_test as pt


def main() -> int:
    with pt.joined_game() as game:
        game.call("ensure_character")
        game.call("create_definition", "lanes")
        game.call("lab_open_player", "lanes")
        game.wait_ticks(60)  # (the editing area and the client settle)
        o = game.call("lab_origin", "lanes")
        ox, oy = o["x"], o["y"]

        def put(name, x, y, direction=0, recipe=None):
            lua = ("local s=game.surfaces['living-blueprints-lab'] local f=game.players[1].force "
                   f"local e=s.create_entity{{name='{name}', position={{x={ox + x},y={oy + y}}}, force=f, direction={direction}}} ")
            if recipe:
                lua += f"e.set_recipe('{recipe}') "
            lua += "rcon.print(e and e.name or 'none')"
            return game.run(lua).strip()

        east, north, south = 4, 0, 8
        for x in range(30, 50):
            put("transport-belt", x + 0.5, 40.5, east)
        # the gear assembler north of the belt, its output inserter dropping south onto the belt (an inserter's direction is the side it takes from)
        put("assembling-machine-1", 35.5, 37.5, recipe="iron-gear-wheel")
        put("inserter", 35.5, 39.5, north)
        # two machines south of the belt, taking iron plates and copper plates (their inserters take from the belt)
        put("assembling-machine-1", 42.5, 43.5, recipe="iron-stick")
        put("inserter", 42.5, 41.5, north)
        put("assembling-machine-1", 46.5, 43.5, recipe="copper-cable")
        put("inserter", 46.5, 41.5, north)
        put("medium-electric-pole", 44.5, 41.5)
        wired = game.call("wire_run")
        t.check("the wire-up does not put the gears' lane to use for another item", "iron-gear-wheel" not in wired.get("items", []), wired)
        entities = game.call("lab_entities", "lanes")
        supplies = [e for e in entities if e["name"] == "lb-supply"]
        t.check("a supply was placed for the free lane", len(supplies) >= 1, supplies)
        t.check("what the belt cannot carry is told", any(key in str(line) for line in wired.get("skipped", []) for key in ("lb.wire-inserter-side", "lb.wire-lane-taken", "lb.wire-two-items")), wired)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # An inserter puts gears (that nothing here uses) on the north lane; a machine further along takes copper plates. The copper, planned for the
        # north lane, goes on the south lane, which is free, instead of being left out.
        game.call("create_definition", "lanes2")
        game.call("lab_open_player", "lanes2")
        game.wait_ticks(60)  # (the editing area and the client settle)
        o = game.call("lab_origin", "lanes2")
        ox, oy = o["x"], o["y"]
        for x in range(30, 50):
            put("transport-belt", x + 0.5, 40.5, east)
        # (the gear machine south of the belt, its inserter dropping north onto the belt: on the far lane, the north one)
        put("assembling-machine-1", 35.5, 43.5, recipe="iron-gear-wheel")
        put("inserter", 35.5, 41.5, south)
        put("assembling-machine-1", 44.5, 37.5, recipe="copper-cable")
        put("inserter", 44.5, 39.5, south)
        put("medium-electric-pole", 40.5, 41.5)
        wired = game.call("wire_run")
        supplies = game.call("lab_flow_summary").get("supplies", [])
        feeding = [s for s in supplies if "copper-plate" in (s.get("left") or []) + (s.get("right") or [])]
        t.check("copper planned for the lane the gears are put on goes on the free lane, the south one",
                feeding and "copper-plate" in (feeding[0].get("right") or []) and not feeding[0].get("left"), (supplies, wired))
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # Requester chests that feed machines: wiring up has them ask for what the machines need and keeps them filled in the editing area, but not
        # with what the design puts into a provider chest itself (copper cable made beside, for the circuits): that the test robot network it puts
        # in brings from the provider, as the figures take robots to.
        game.call("create_definition", "requesters")
        game.call("lab_open_player", "requesters")
        game.wait_ticks(60)  # (the editing area and the client settle)
        o = game.call("lab_origin", "requesters")
        ox, oy = o["x"], o["y"]
        west = 12
        put("requester-chest", 30.5, 50.5)
        put("inserter", 31.5, 50.5, west)
        put("assembling-machine-1", 33.5, 50.5, recipe="iron-gear-wheel")
        put("assembling-machine-1", 40.5, 50.5, recipe="copper-cable")
        put("inserter", 42.5, 50.5, west)
        put("passive-provider-chest", 43.5, 50.5)
        put("requester-chest", 46.5, 50.5)
        put("inserter", 47.5, 50.5, west)
        put("assembling-machine-1", 49.5, 50.5, recipe="electronic-circuit")
        for x in (31.5, 38.5, 45.5, 50.5):
            put("medium-electric-pole", x, 52.5)
        wired = game.call("wire_run")
        game.wait_ticks(150)
        READ = ("local s = game.surfaces['living-blueprints-lab'] local o = {} for _, c in pairs(s.find_entities_filtered{name='requester-chest', "
                f"area={{{{{ox + 20},{oy + 40}}},{{{ox + 60},{oy + 60}}}}}}}) do local asks = {{}} "
                "for _, f in pairs(c.get_requester_point().filters or {}) do asks[#asks + 1] = f.name end table.sort(asks) "
                "o[#o + 1] = c.position.x - " + str(ox) + " .. ':' .. table.concat(asks, ',') .. ':' .. c.get_item_count('iron-plate') .. '/' .. c.get_item_count('copper-cable') end "
                "table.sort(o) rcon.print(table.concat(o, ' '))")
        chests = game.run(READ).strip().split(" ")
        print("requesters", wired.get("requests"), chests)
        t.check("wiring up has each requester ask for what the machine it feeds needs, the cable a provider holds too", wired.get("requests") == 3
                and chests[0].startswith("30.5:iron-plate:") and chests[1].startswith("46.5:copper-cable,iron-plate:"), (wired, chests))
        t.check("and keeps it filled with that in the editing area", chests[0].split(":")[2].split("/")[0] not in ("", "0")
                and chests[1].split(":")[2].split("/")[0] not in ("", "0"), chests)
        PORTS = ("local s = game.surfaces['living-blueprints-lab'] local o = {} for _, c in pairs(s.find_entities_filtered{type='logistic-container', "
                 f"area={{{{{ox + 20},{oy + 40}}},{{{ox + 60},{oy + 60}}}}}}}) do o[#o + 1] = tostring(c.logistic_network ~= nil) end "
                 "rcon.print(s.count_entities_filtered{name='lb-robot-network'} .. ' ' .. table.concat(o, ','))")
        ports = game.run(PORTS).strip()
        t.check("the chests, in no network, get the test robot network, and are in its network", wired.get("robots") == 1
                and ports.split(" ")[0] == "1" and "false" not in ports.split(" ")[1], (wired, ports))
        # (the cable is not filled from outside: it comes from the provider, as the cable machine makes it, of copper put in by hand here)
        game.run("local m = game.surfaces['living-blueprints-lab'].find_entities_filtered{name='assembling-machine-1', "
                 f"position={{{ox + 40.5},{oy + 50.5}}}}}[1] m.insert{{name='copper-plate', count=200}}")
        cable = lambda: int(game.run("local c = game.surfaces['living-blueprints-lab'].find_entities_filtered{name='assembling-machine-1', "
                                     f"position={{{ox + 49.5},{oy + 50.5}}}}}[1] rcon.print(c and c.products_finished or -1)").strip())
        t.wait_until(lambda: cable() > 0, 60)
        provider = game.run("local c = game.surfaces['living-blueprints-lab'].find_entities_filtered{name='passive-provider-chest', "
                            f"position={{{ox + 43.5},{oy + 50.5}}}}}[1] rcon.print(c.get_item_count('copper-cable'))").strip()
        t.check("the robots bring the cable from the provider, and the circuit machine makes circuits with it", cable() > 0 and int(provider) < 20,
                (cable(), provider))
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        def count(name, x1, y1, x2, y2):
            return int(game.run(f"rcon.print(game.surfaces['living-blueprints-lab'].count_entities_filtered{{name='{name}', "
                                f"area={{{{{ox + x1},{oy + y1}}},{{{ox + x2},{oy + y2}}}}}}})").strip())

        def done(name):
            return int(game.run(f"local m = game.surfaces['living-blueprints-lab'].find_entities_filtered{{name='{name}', "
                                f"area={{{{{ox + 20},{oy + 20}}},{{{ox + 70},{oy + 70}}}}}}}[1] rcon.print(m and m.products_finished or -1)").strip())

        # A recycler with no pole, fed by an inserter from a belt, nothing where it puts what it makes (a bug report: "Nothing to add", no power):
        # wiring up gives it scrap, a drain in front and power by a test pole, and it recycles.
        game.call("create_definition", "recycler")
        game.call("lab_open_player", "recycler")
        game.wait_ticks(60)  # (the editing area and the client settle)
        o = game.call("lab_origin", "recycler")
        ox, oy = o["x"], o["y"]
        put("recycler", 34, 34, north)
        for x in range(30, 37):
            put("transport-belt", x + 0.5, 37.5, east)
        put("inserter", 33.5, 36.5, south)
        wired = game.call("wire_run")
        print("recycler", wired)
        t.check("a recycler with nothing in front gets a drain there and its belt a supply", wired.get("outputs") == 1 and wired.get("inputs") == 1
                and "scrap" in wired.get("items", []), wired)
        t.check("a recycler no pole reaches gets power: a test pole and an interface", wired.get("power") == 1
                and count("lb-power-pole", 25, 25, 45, 45) >= 1 and count("electric-energy-interface", 0, 0, 80, 80) == 1, wired)
        t.wait_until(lambda: done("recycler") > 0, 30, 0.5)
        t.check("and it recycles, what it makes taken away", done("recycler") > 0, done("recycler"))
        again = game.call("wire_run")
        t.check("wiring up again adds nothing and keeps the drain", again.get("outputs") == 0 and again.get("power") == 0
                and count("lb-supply", 25, 25, 45, 45) == 2, again)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # An assembler fed and emptied by loaders: a loader is an inserter as fast as its belt. The belt into the loader gets a supply of plates, the one
        # out of the other loader a drain.
        game.call("create_definition", "loaders")
        game.call("lab_open_player", "loaders")
        game.wait_ticks(60)  # (the editing area and the client settle)
        o = game.call("lab_origin", "loaders")
        ox, oy = o["x"], o["y"]
        put("assembling-machine-1", 34.5, 34.5, recipe="iron-gear-wheel")
        for y in (28.5, 29.5, 30.5, 38.5, 39.5, 40.5):
            put("transport-belt", 34.5, y, south)
        game.run("local s, f = game.surfaces['living-blueprints-lab'], game.players[1].force "
                 f"s.create_entity{{name='loader', position={{{ox + 34.5}, {oy + 32}}}, direction={south}, force=f, type='input'}} "
                 f"s.create_entity{{name='loader', position={{{ox + 34.5}, {oy + 37}}}, direction={south}, force=f, type='output'}}")
        wired = game.call("wire_run")
        print("loaders", wired)
        t.check("a belt that runs into a loader into a machine gets a supply of what the machine needs", wired.get("inputs") == 1
                and wired.get("items") == ["iron-plate"], wired)
        t.check("and the belt out of a loader that empties it a drain", wired.get("outputs") == 1, wired)
        t.wait_until(lambda: done("assembling-machine-1") > 0, 30, 0.5)
        t.check("and the machine makes its gears", done("assembling-machine-1") > 0, done("assembling-machine-1"))
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # Loaders with nothing on their belt side: that side is an open end, as a belt's is. The one into the machine gets a supply of what the machine
        # needs, the one out of it a drain; a loader into a chest gets nothing. Wiring up again keeps them.
        game.call("create_definition", "open-loaders")
        game.call("lab_open_player", "open-loaders")
        game.wait_ticks(60)  # (the editing area and the client settle)
        o = game.call("lab_origin", "open-loaders")
        ox, oy = o["x"], o["y"]
        put("assembling-machine-1", 34.5, 34.5, recipe="iron-gear-wheel")
        put("iron-chest", 44.5, 34.5)
        game.run("local s, f = game.surfaces['living-blueprints-lab'], game.players[1].force "
                 f"s.create_entity{{name='loader', position={{{ox + 34.5}, {oy + 32}}}, direction={south}, force=f, type='input'}} "
                 f"s.create_entity{{name='loader', position={{{ox + 34.5}, {oy + 37}}}, direction={south}, force=f, type='output'}} "
                 f"s.create_entity{{name='loader', position={{{ox + 44.5}, {oy + 32}}}, direction={south}, force=f, type='input'}}")
        wired = game.call("wire_run")
        print("open loaders", wired)
        t.check("a loader into a machine with nothing behind it gets a supply there of what the machine needs", wired.get("inputs") == 1
                and wired.get("items") == ["iron-plate"] and count("lb-supply", 34, 30, 35, 31) == 1, wired)
        t.check("one out of it with nothing after it a drain, and the loader into a chest nothing", wired.get("outputs") == 1
                and count("lb-supply", 34, 38, 35, 39) == 1 and count("lb-supply", 40, 25, 50, 45) == 0, wired)
        t.wait_until(lambda: done("assembling-machine-1") > 0, 30, 0.5)
        t.check("and the machine makes its gears", done("assembling-machine-1") > 0, done("assembling-machine-1"))
        again = game.call("wire_run")
        t.check("wiring up again keeps both and adds nothing", again.get("inputs") == 0 and again.get("outputs") == 0
                and count("lb-supply", 25, 25, 45, 45) == 2, again)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # Machines a pole of the design reaches get no test pole, though its group has no power yet (the game says such a machine is not connected
        # until the interface is in: a test pole went beside every machine); one the pole does not reach gets one.
        game.call("create_definition", "poles")
        game.call("lab_open_player", "poles")
        game.wait_ticks(60)  # (the editing area and the client settle)
        o = game.call("lab_origin", "poles")
        ox, oy = o["x"], o["y"]
        for x in (30.5, 33.5, 36.5, 39.5):
            put("assembling-machine-2", x, 35.5, recipe="iron-gear-wheel")
        put("medium-electric-pole", 33.5, 33.5)
        wired = game.call("wire_run")
        poles = game.run(f"local t = {{}} for _, e in pairs(game.surfaces['living-blueprints-lab'].find_entities_filtered{{name='lb-power-pole', "
                         f"area={{{{{ox + 20},{oy + 20}}},{{{ox + 50},{oy + 50}}}}}}}) do t[#t+1] = e.position.x - {ox} end rcon.print(table.concat(t, ' '))").strip()
        t.check("only the machine the design's pole does not reach gets a test pole", len(poles.split()) == 1 and 37 <= float(poles) <= 41.5, (poles, wired))

    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
