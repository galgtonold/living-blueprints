"""Wiring up must not put an item on a lane of a belt where an inserter already puts another: that lane is fixed.

A gear assembler drops its gears on the south lane of a belt that runs east. Two machines further along take iron plates and copper plates from the
same belt. Wiring up feeds the free lane only: it must not put anything on the south lane, and says what it could not bring.

Usage: python tools/wire_lane_test.py
"""
import sys
import time

import integration_test as t
import player_test as pt


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        game.call("create_definition", "lanes")
        game.call("lab_open_player", "lanes")
        time.sleep(3)
        o = game.call("lab_origin", "lanes")
        ox, oy = o["x"], o["y"]

        def put(name, x, y, direction=0, recipe=None):
            lua = ("local s=game.surfaces['linked-blueprints-lab'] local f=game.players[1].force "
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
        t.check("what the belt cannot carry is told", any("inserter" in line for line in wired.get("skipped", [])), wired)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # An inserter puts gears (that nothing here uses) on the north lane; a machine further along takes copper plates. The copper, planned for the
        # north lane, goes on the south lane, which is free, instead of being left out.
        game.call("create_definition", "lanes2")
        game.call("lab_open_player", "lanes2")
        time.sleep(3)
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
        # with what the design puts into a provider chest itself (copper cable made beside, for the circuits).
        game.call("create_definition", "requesters")
        game.call("lab_open_player", "requesters")
        time.sleep(3)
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
        READ = ("local s = game.surfaces['linked-blueprints-lab'] local o = {} for _, c in pairs(s.find_entities_filtered{name='requester-chest', "
                f"area={{{{{ox + 20},{oy + 40}}},{{{ox + 60},{oy + 60}}}}}}}) do local asks = {{}} "
                "for _, f in pairs(c.get_requester_point().filters or {}) do asks[#asks + 1] = f.name end table.sort(asks) "
                "o[#o + 1] = c.position.x - " + str(ox) + " .. ':' .. table.concat(asks, ',') .. ':' .. c.get_item_count('iron-plate') .. '/' .. c.get_item_count('copper-cable') end "
                "table.sort(o) rcon.print(table.concat(o, ' '))")
        chests = game.run(READ).strip().split(" ")
        print("requesters", wired.get("requests"), chests)
        t.check("wiring up has each requester ask for what the machine it feeds needs", wired.get("requests") == 2
                and chests[0].startswith("30.5:iron-plate:") and chests[1].startswith("46.5:iron-plate:"), (wired, chests))
        t.check("and keeps it filled with that in the editing area", chests[0].split(":")[2].split("/")[0] not in ("", "0")
                and chests[1].split(":")[2].split("/")[0] not in ("", "0"), chests)
        t.check("but not with what the design puts into a provider chest (the copper cable)", chests[1].split(":")[2].split("/")[1] == "0"
                and "copper-cable" not in chests[1].split(":")[1], chests)
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)

    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
