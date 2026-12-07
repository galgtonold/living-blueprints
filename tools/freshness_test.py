"""How fresh items are where they go (core/freshness.lua), held against the game: layouts on bare ground with Gleba's items, the figures
read from the flow report and the spoil percent of the items the game has on the belts, averaged over a minute of game time.

Usage: python tools/freshness_test.py [step ...]
"""
import os
import sys
import time

os.environ.setdefault("LB_INSTANCE", "t")

import flow_calibration as fc  # noqa: E402
import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

BASE = (1300.0, 900.0)
# (game seconds to settle: a backed-up belt of mash takes about a minute to be as old as it stays; then samples every half second)
WARM_TICKS = 60 * 150
SAMPLES = 40
SAMPLE_TICKS = 30


def report(game, x, y, w=20, h=12):
    return game.call("flow_report", x - 1, y - 1, x + w, y + h)


def tile(result, x, y):
    return result["tiles"].get(f"{int(x // 1)},{int(y // 1)}")


def figure(result, x, y, item):
    """How spoiled `item` is as it leaves the tile, by the figures: the average over the lanes that carry it, by their flow."""
    entry = tile(result, x, y) or {}
    total, weight = 0.0, 0.0
    for side in ("left", "right"):
        lane = entry.get(side) or {}
        rate = (lane.get("flow") or {}).get(item, 0)
        spoiled = (lane.get("spoiled") or {}).get(item)
        if rate > 0 and spoiled is not None:
            total += rate * spoiled
            weight += rate
    return total / weight if weight else None


def feed(game, x, y):
    """Nutrients for the biochamber at a spot (it burns them), as a player would keep it fuelled."""
    game.run("local b = game.surfaces.nauvis.find_entities_filtered{name = 'biochamber', position = {%s, %s}, radius = 1}[1] "
             "if b then local f = b.get_fuel_inventory() f.clear() f.insert{name = 'nutrients', count = 20} end" % (x, y))


def measured(game, spots, item, chamber=None):
    """How spoiled `item` is on the belt tiles `spots` in the game: the average over SAMPLES readings, each item counted once a reading."""
    game.wait_ticks(WARM_TICKS)
    sums = {spot: [0.0, 0] for spot in spots}
    for index in range(SAMPLES):
        if chamber and index % 10 == 0:
            feed(game, *chamber)
        for spot in spots:
            for lane in (1, 2):
                read = game.call("lane_spoiled", spot[0], spot[1], lane, item)
                if read["count"] > 0:
                    sums[spot][0] += read["spoiled"] * read["count"]
                    sums[spot][1] += read["count"]
        game.wait_ticks(SAMPLE_TICKS)
    return {spot: (total / count if count else None) for spot, (total, count) in sums.items()}


def power(game, x, y):
    """A medium pole and a source of power beside it."""
    game.run("local s = game.surfaces.nauvis "
             "s.create_entity{name = 'medium-electric-pole', position = {x = %s, y = %s}, force = game.forces.player} "
             "local e = s.create_entity{name = 'electric-energy-interface', position = {x = %s, y = %s}, force = game.forces.player} "
             "e.electric_buffer_size = 1e10 e.power_production = 1e9 / 60 e.power_usage = 0" % (x, y, x + 1.5, y + 1.5))


def free_belt(game):
    """Mash put on 80 % fresh, a little at a time, crosses 30 tiles of yellow belt: it spoils as long as the crossing takes."""
    x, y = BASE
    fc.clear(game, x, y, 34, 4)
    fc.belts(game, x + 1, y + 0.5, 30)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["yumako-mash"], ["yumako-mash"], 2, 2)
    game.call("supply_fresh_set", x + 0.5, y + 0.5, 0.8)
    fc.drain(game, x + 31.5, y + 0.5)
    result = report(game, x, y, 34, 4)
    end_figure = figure(result, x + 30.5, y + 0.5, "yumako-mash")
    # (30 tiles at 1.875 a second, 16 s, of mash's 180)
    t.check("the figures: mash leaves 30 tiles of free belt 16 s older", end_figure is not None and abs(end_figure - (0.2 + 16 / 180)) < 0.005,
            str(end_figure))
    game_value = measured(game, [(x + 30.5, y + 0.5)], "yumako-mash")[(x + 30.5, y + 0.5)]
    t.check("the game agrees at the end of the belt, to within 1 % of fresh", game_value is not None and end_figure is not None
            and abs(game_value - end_figure) < 0.01, f"figures {end_figure}, game {game_value}")
    t.check("the outputs say nothing spoils", not result.get("spoils"), str(result.get("spoils")))


def backed_up(game):
    """Mash put on as fast as it goes onto 10 tiles of red belt that run into 10 of yellow: the red part stands packed and moves only as fast
    as the yellow belt takes it, half its speed, so it takes as long as yellow belt."""
    x, y = BASE[0], BASE[1] + 4
    fc.clear(game, x, y, 24, 3)
    for index in range(10):
        fc.place(game, "fast-transport-belt", x + 1.5 + index, y + 0.5, "east")
    fc.belts(game, x + 11.5, y + 0.5, 10)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["yumako-mash"], ["yumako-mash"], 0, 0)
    game.call("supply_fresh_set", x + 0.5, y + 0.5, 0.8)
    fc.drain(game, x + 21.5, y + 0.5)
    result = report(game, x, y, 24, 3)
    end_figure = figure(result, x + 20.5, y + 0.5, "yumako-mash")
    # (20 tiles at the yellow belt's 1.875 a second, 10.7 s, of mash's 180; moving freely the red ones would take half as long)
    t.check("the figures: the packed red belt takes as long as yellow", end_figure is not None and abs(end_figure - (0.2 + 20 / 1.875 / 180)) < 0.005,
            str(end_figure))
    game_value = measured(game, [(x + 20.5, y + 0.5)], "yumako-mash")[(x + 20.5, y + 0.5)]
    t.check("the game agrees at the end of the belt, to within 1 % of fresh", game_value is not None and end_figure is not None
            and abs(game_value - end_figure) < 0.01, f"figures {end_figure}, game {game_value}")


def chamber_layout(game, x, y, rate, fresh):
    """A biochamber making nutrients from the mash of a supply (each lane `rate` a second, `fresh`), a fast inserter from the belt into it
    and a bulk inserter from it onto a belt to a drain."""
    fc.clear(game, x, y, 16, 10)
    fc.belts(game, x + 1, y + 0.5, 10)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["yumako-mash"], ["yumako-mash"], rate, rate)
    game.call("supply_fresh_set", x + 0.5, y + 0.5, fresh)
    game.run("game.forces.player.recipes['nutrients-from-yumako-mash'].enabled = true")
    game.run("local s = game.surfaces.nauvis local m = s.create_entity{name = 'biochamber', position = {x = %s, y = %s}, force = game.forces.player} "
             "m.set_recipe('nutrients-from-yumako-mash')" % (x + 5.5, y + 3.5))
    feed(game, x + 5.5, y + 3.5)
    fc.place_inserter(game, "fast-inserter", x + 5.5, y + 1.5, "biochamber")
    fc.belts(game, x + 5.5, y + 6.5, 6)
    fc.place_inserter(game, "bulk-inserter", x + 5.5, y + 5.5, "transport-belt")
    # (and an inserter that gives it back some of its nutrients to burn: with none brought, a biochamber does not run in the figures)
    fc.place_inserter(game, "inserter", x + 6.5, y + 5.5, "biochamber")
    fc.drain(game, x + 11.5, y + 6.5)
    power(game, x + 8.5, y + 3.5)


def biochamber(game):
    """Mash at 90 % fed a little slower than a biochamber making nutrients uses it: the nutrients start as spoiled as the mash a craft took,
    which waited for the rest of the craft in the machine."""
    x, y = BASE[0], BASE[1] + 8
    chamber_layout(game, x, y, 0.5, 0.9)
    result = report(game, x, y, 16, 10)
    chamber = [m for m in result["machines"] if m.get("recipe") == "nutrients-from-yumako-mash"]
    t.check("the biochamber is found, held back by the mash", len(chamber) == 1 and abs(chamber[0]["crafts"] - 0.25) < 0.01, str(result["machines"]))
    out = figure(result, x + 10.5, y + 6.5, "nutrients")
    spot = (x + 10.5, y + 6.5)
    game_out = measured(game, [spot], "nutrients", chamber=(x + 5.5, y + 3.5))[spot]
    print(f"   nutrients at the end: figures {out}, game {game_out}")
    t.check("the game agrees on the nutrients at the end, to within 2 % of fresh", game_out is not None and out is not None
            and abs(game_out - out) < 0.02, f"figures {out}, game {game_out}")
    t.check("the outputs say nothing spoils", not result.get("spoils"), str(result.get("spoils")))


def full_speed(game):
    """Mash at 90 % fed faster than the biochamber uses it: the belt backs up (its near lane moves as fast as the inserter takes, its far one
    stands) and the machine's input stands full, an item waiting for the crafts before it."""
    x, y = BASE[0], BASE[1] + 20
    chamber_layout(game, x, y, 2, 0.9)
    result = report(game, x, y, 16, 10)
    chamber = [m for m in result["machines"] if m.get("recipe") == "nutrients-from-yumako-mash"]
    t.check("the biochamber is held back by its output inserter", len(chamber) == 1 and chamber[0]["limited_by"] == "output:nutrients",
            str(result["machines"]))
    out = figure(result, x + 10.5, y + 6.5, "nutrients")
    spot = (x + 10.5, y + 6.5)
    game_out = measured(game, [spot], "nutrients", chamber=(x + 5.5, y + 3.5))[spot]
    print(f"   nutrients at the end: figures {out}, game {game_out}; spoils {result.get('spoils')}")
    # (3 %: the figures say 24.8 % spoiled; the game read 26.7, 26.8 and 27.6 in three runs, by how the far lane happens to stand)
    t.check("the game agrees on the nutrients at the end, to within 3 % of fresh", game_out is not None and out is not None
            and abs(game_out - out) < 0.03, f"figures {out}, game {game_out}")


def settled(game):
    r = game.last_flow_report()
    return bool(r.get("machines")) and not (r.get("debug") or {}).get("job")


def shown_entry(shown, group, name):
    found = [e for e in shown.get(group, []) if e["name"] == name]
    return found[0] if found else {}


def editor(game):
    """The biochamber line made a blueprint and opened in the editing area: the rates panel says how fresh the mash comes in and the nutrients go
    out, and the supply's window has a Freshness slider that the figures follow."""
    x, y = BASE[0], BASE[1] + 32
    chamber_layout(game, x, y, 0.5, 0.9)
    area = (x - 1, y - 1, x + 16, y + 10)
    design = game.call("create_design", "freshness", *area)["id"]
    game.call("clear_area", *area)
    game.call("lab_open_player", design)
    # (the supply comes into the blueprint as a part with nothing chosen: it is set again there, as a player would)
    surface = game.run("rcon.print(game.players[1].surface.name)").strip()
    at = game.call("supply_window_open_west", surface)
    game.call("supply_configure_at", surface, at["x"], at["y"], ["yumako-mash"], ["yumako-mash"])
    game.call("object_rate_set", surface, at["x"], at["y"], 0.5)
    game.call("supply_fresh_set", at["x"], at["y"], 0.9, surface)
    game.call("flow_refresh_now")
    game.wait_ticks(120)
    t.wait_until(lambda: settled(game) and shown_entry(game.call("lab_rates_shown"), "outputs", "nutrients").get("spoiled") is not None, 300)
    shown = game.call("lab_rates_shown")
    mash, nutrients = shown_entry(shown, "inputs", "yumako-mash"), shown_entry(shown, "outputs", "nutrients")
    t.check("the rates panel: mash comes in 90 % fresh", abs(mash.get("spoiled", -1) - 0.1) < 0.001, shown)
    t.check("and the nutrients go out as fresh as the figures on bare ground had them", abs(nutrients.get("spoiled", -1) - 0.1403) < 0.005, shown)
    texts = game.call("flow_marks")["texts"]
    t.check("the belt end says how fresh the nutrients are", any("[item=nutrients]" in s and "lb.flow-fresh|86" in s for s in texts), texts)
    t.check("and only the items that arrive: no 'up to' line for the same figure", not any(s.startswith("lb.flow-up-to") for s in texts), texts)
    game.call("supply_window_open_west", surface)
    probe = game.call("supply_window_probe", None, None)
    t.check("the supply's window has a Freshness slider at 90", probe.get("fresh_slider") == 90 and probe.get("fresh_text") == "90", probe)
    probe = game.call("supply_window_probe", "lb-supply-LFs", 50)
    t.check("moving it to 50 sets the supply to half fresh", abs(probe.get("fresh", 0) - 0.5) < 1e-6 and probe.get("fresh_text") == "50", probe)
    game.call("flow_refresh_now")
    t.wait_until(lambda: abs(shown_entry(game.call("lab_rates_shown"), "inputs", "yumako-mash").get("spoiled", -1) - 0.5) < 0.001, 60)
    shown = game.call("lab_rates_shown")
    nutrients = shown_entry(shown, "outputs", "nutrients")
    t.check("the figures follow: the nutrients go out 40 % less fresh", abs(nutrients.get("spoiled", -1) - 0.5403) < 0.005, shown)
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def drain_rates(game, spots, warm, ticks):
    """What the drains at `spots` take a second in the game, by item, both lanes together, after `warm` ticks, over `ticks`."""
    game.wait_ticks(warm)
    for x, y in spots:
        game.call("supply_removed", x, y, True)
    start = int(game.run("rcon.print(game.tick)"))
    game.wait_ticks(ticks)
    seconds = (int(game.run("rcon.print(game.tick)")) - start) / 60
    out = []
    for x, y in spots:
        taken = game.call("supply_removed", x, y, False)
        rates = {}
        for lane in ("left", "right"):
            for item, count in (taken[lane] if isinstance(taken[lane], dict) else {}).items():
                rates[item] = rates.get(item, 0) + count / seconds
        out.append(rates)
    return out


def arriving(result, x, y):
    """What arrives on a tile by the figures, by item, both lanes together."""
    entry = tile(result, x, y) or {}
    rates = {}
    for side in ("left", "right"):
        for item, rate in ((entry.get(side) or {}).get("flow") or {}).items():
            rates[item] = rates.get(item, 0) + rate
    return rates


def spoils_on_way(game):
    """Mash put on 3 % fresh (5.4 s left) on 20 tiles of yellow belt: it spoils about ten tiles on, and spoilage comes to the drain instead."""
    x, y = BASE[0], BASE[1] + 44
    fc.clear(game, x, y, 24, 3)
    fc.belts(game, x + 1, y + 0.5, 20)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["yumako-mash"], ["yumako-mash"], 1, 1)
    game.call("supply_fresh_set", x + 0.5, y + 0.5, 0.03)
    fc.drain(game, x + 21.5, y + 0.5)
    result = report(game, x, y, 24, 3)
    at_drain = arriving(result, x + 20.5, y + 0.5)
    spoiling = [s for s in result.get("spoiling") or [] if s["item"] == "yumako-mash"]
    t.check("the figures: spoilage, not mash, comes to the drain", abs(at_drain.get("spoilage", 0) - 2) < 0.01 and at_drain.get("yumako-mash", 0) == 0,
            str(at_drain))
    t.check("and the mash spoils about ten tiles on (5.4 s at 1.875 tiles a second)", spoiling and all(8 <= s["x"] - x <= 12 for s in spoiling),
            str(spoiling))
    game_rates = drain_rates(game, [(x + 21.5, y + 0.5)], 600, 1800)[0]
    t.check("the game agrees: the drain gets spoilage at 2 a second, no mash", abs(game_rates.get("spoilage", 0) - 2) < 0.1
            and game_rates.get("yumako-mash", 0) < 0.05, str(game_rates))


def bacteria_at_end(game):
    """Copper bacteria put on as fast as they go onto a dead-end belt of 2 tiles behind their supply, an electric furnace's inserter at its end:
    the bacteria stand until they spoil into copper ore, as many a second as the 3 tiles hold over their minute (12 a lane: 0.4 a second, less
    than the furnace could smelt), and the furnace smelts that."""
    x, y = BASE[0], BASE[1] + 48
    fc.clear(game, x, y, 14, 10)
    fc.belts(game, x + 1, y + 0.5, 2)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["copper-bacteria"], ["copper-bacteria"], 0, 0)
    game.run("local s = game.surfaces.nauvis s.create_entity{name = 'electric-furnace', position = {x = %s, y = %s}, force = game.forces.player}"
             % (x + 2.5, y + 3.5))
    fc.place_inserter(game, "fast-inserter", x + 2.5, y + 1.5, "electric-furnace")
    fc.belts(game, x + 2.5, y + 6.5, 4)
    fc.place_inserter(game, "fast-inserter", x + 2.5, y + 5.5, "transport-belt")
    fc.drain(game, x + 6.5, y + 6.5)
    power(game, x + 5.5, y + 3.5)
    result = report(game, x, y, 14, 10)
    furnace = [m for m in result["machines"] if m.get("recipe") == "copper-plate"]
    spoiling = [s for s in result.get("spoiling") or [] if s["item"] == "copper-bacteria"]
    expected = 2 * 12 / 60
    t.check("the figures: the furnace smelts the ore of the bacteria that spoil at the belt end", len(furnace) == 1
            and abs(furnace[0]["crafts"] - expected) < 0.02, str(result["machines"]))
    t.check("and the belt end says the bacteria spoil into copper ore there", spoiling and spoiling[0]["result"] == "copper-ore"
            and abs(sum(s["rate"] for s in spoiling) - expected) < 0.02, str(spoiling))
    plates = drain_rates(game, [(x + 6.5, y + 6.5)], 60 * 150, 60 * 300)[0].get("copper-plate", 0)
    t.check("the game agrees on the plates, to within 15 %", abs(plates - expected) < 0.15 * expected, f"figures {expected:.3f}, game {plates:.3f}")


def bacteria_before_end(game):
    """As bacteria_at_end, but the belt goes on 4 tiles past the furnace's inserter: the ore of the bacteria that spoil past it has nowhere to go
    and stands there for good, so only the 3 tiles up to the inserter count (0.4 a second again). And the furnace is told it smelts copper ore,
    though no ore comes to it before it has smelted any."""
    x, y = BASE[0], BASE[1] + 76
    fc.clear(game, x, y, 14, 10)
    fc.belts(game, x + 1, y + 0.5, 6)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["copper-bacteria"], ["copper-bacteria"], 0, 0)
    game.run("local s = game.surfaces.nauvis s.create_entity{name = 'electric-furnace', position = {x = %s, y = %s}, force = game.forces.player}"
             % (x + 2.5, y + 3.5))
    fc.place_inserter(game, "fast-inserter", x + 2.5, y + 1.5, "electric-furnace")
    fc.belts(game, x + 2.5, y + 6.5, 4)
    fc.place_inserter(game, "fast-inserter", x + 2.5, y + 5.5, "transport-belt")
    fc.drain(game, x + 6.5, y + 6.5)
    power(game, x + 5.5, y + 3.5)
    result = report(game, x, y, 14, 10)
    furnace = [m for m in result["machines"] if m.get("recipe") == "copper-plate"]
    expected = 2 * 12 / 60
    t.check("the figures: the furnace beside the belt before its end smelts the ore of the bacteria that spoil up to it", len(furnace) == 1
            and abs(furnace[0]["crafts"] - expected) < 0.02, str(result["machines"]))
    plates = drain_rates(game, [(x + 6.5, y + 6.5)], 60 * 150, 60 * 300)[0].get("copper-plate", 0)
    t.check("the game agrees on the plates, to within 15 %", abs(plates - expected) < 0.15 * expected, f"figures {expected:.3f}, game {plates:.3f}")


def spoiled_before_furnaces(game):
    """Copper bacteria put on 15 % fresh (9 seconds left, some 17 tiles of yellow belt) go past two furnaces at tiles 24 and 27 to a dead end at
    30: they spoil before the first one, which smelts all the ore, and the second gets none; nothing reaches the end as bacteria."""
    x, y = BASE[0], BASE[1] + 104
    fc.clear(game, x, y, 36, 10)
    fc.belts(game, x + 1, y + 0.5, 30)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["copper-bacteria"], [], 0.2, 0)
    game.call("supply_fresh_set", x + 0.5, y + 0.5, 0.15)
    for fx in (24.5, 27.5):
        game.run("game.surfaces.nauvis.create_entity{name = 'electric-furnace', position = {x = %s, y = %s}, force = game.forces.player}" % (x + fx, y + 3.5))
        fc.place_inserter(game, "fast-inserter", x + fx, y + 1.5, "electric-furnace")
    fc.belts(game, x + 24.5, y + 6.5, 8)
    for fx in (24.5, 27.5):
        fc.place_inserter(game, "fast-inserter", x + fx, y + 5.5, "transport-belt")
    fc.drain(game, x + 32.5, y + 6.5)
    power(game, x + 30.5, y + 3.5)
    game.run("game.surfaces.nauvis.create_entity{name = 'medium-electric-pole', position = {x = %s, y = %s}, force = game.forces.player}" % (x + 21.5, y + 3.5))
    result = report(game, x, y, 36, 10)
    furnaces = sorted((m for m in result["machines"] if m.get("recipe") == "copper-plate"), key=lambda m: m["x"])
    spoiling = [s for s in result.get("spoiling") or [] if s["item"] == "copper-bacteria"]
    t.check("the figures: the bacteria spoil before the first furnace", spoiling and spoiling[0]["x"] < x + 24.5 and not spoiling[0].get("at_end"),
            str(spoiling))
    t.check("and the first furnace smelts all the ore, the second none", len(furnaces) == 2 and abs(furnaces[0]["crafts"] - 0.2) < 0.01
            and furnaces[1]["crafts"] < 0.01, str([(m["x"], m["crafts"]) for m in furnaces]))
    t.check("and no bacteria reach the belt end", arriving(result, x + 30.5, y + 0.5).get("copper-bacteria", 0) < 0.001, str(arriving(result, x + 30.5, y + 0.5)))
    plates = drain_rates(game, [(x + 32.5, y + 6.5)], 60 * 60, 60 * 300)[0].get("copper-plate", 0)
    made = game.run("local t = {} for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{area = {{%s, %s}, {%s, %s}}, name = 'electric-furnace'}) do "
                    "t[#t + 1] = e.position.x .. '=' .. e.products_finished end rcon.print(table.concat(t, ' '))" % (x, y, x + 36, y + 10)).strip()
    counts = dict((float(k), int(v)) for k, v in (part.split("=") for part in made.split()))
    t.check("the game agrees: the plates, to within 15 %, all from the first furnace", abs(plates - 0.2) < 0.03
            and counts.get(x + 27.5, 0) == 0 and counts.get(x + 24.5, 0) > 0, f"plates {plates:.3f}, made {made}")


def bacteria_spread(game):
    """Copper bacteria made of mash put on 40 % fresh, taken out by an inserter with a hand of three (they wait in the machine for a full hand,
    some none and some twice as long): they spoil over a stretch of their belt, not on one tile, and the furnaces beside that stretch share the
    ore as in the game, each within a quarter of all of it. The belt ends in a drain, which takes the spoilage and what is left."""
    x, y = BASE[0], BASE[1] + 118
    fc.clear(game, x, y, 48, 14)
    game.run("game.forces.player.recipes['copper-bacteria'].enabled = true")
    bonus = game.run("rcon.print(game.forces.player.inserter_stack_size_bonus)").strip()
    game.run("game.forces.player.inserter_stack_size_bonus = 2")
    # (copper bacteria are made only at Gleba's pressure: Nauvis is given it for the step)
    pressure = game.run("rcon.print(tostring(game.surfaces.nauvis.get_property('pressure')))").strip()
    game.run("game.surfaces.nauvis.set_property('pressure', 2000)")
    try:
        fc.belts(game, x + 1, y + 0.5, 6)
        fc.supply(game, x + 0.5, y + 0.5, "east", ["yumako-mash"], ["yumako-mash"], 0, 0)
        game.call("supply_fresh_set", x + 0.5, y + 0.5, 0.4)
        game.run("local m = game.surfaces.nauvis.create_entity{name = 'assembling-machine-3', position = {x = %s, y = %s}, force = game.forces.player} "
                 "m.set_recipe('copper-bacteria')" % (x + 5.5, y + 3.5))
        fc.place_inserter(game, "fast-inserter", x + 5.5, y + 1.5, "assembling-machine-3")
        # (its products onto a belt east past three furnaces below it, to a drain that takes the spoilage, and what the furnaces leave)
        fc.belts(game, x + 5.5, y + 6.5, 40)
        fc.drain(game, x + 45.5, y + 6.5)
        fc.place_inserter(game, "inserter", x + 5.5, y + 5.5, "transport-belt")
        spots = (19.5, 27.5, 35.5)
        for fx in spots:
            game.run("game.surfaces.nauvis.create_entity{name = 'electric-furnace', position = {x = %s, y = %s}, force = game.forces.player}" % (x + fx, y + 9.5))
            fc.place_inserter(game, "fast-inserter", x + fx, y + 7.5, "electric-furnace")
            # (and its plates out into a chest that empties itself)
            fc.place(game, "infinity-chest", x + fx, y + 12.5, "north", "e.remove_unfiltered_items = true")
            fc.place_inserter(game, "fast-inserter", x + fx, y + 11.5, "infinity-chest")
        power(game, x + 8.5, y + 3.5)
        # (a pole beside each furnace's inserter, which the furnace's pole would not reach)
        for px, py in ((15.5, 8.5), (20.5, 7.5), (28.5, 7.5), (36.5, 7.5)):
            game.run("game.surfaces.nauvis.create_entity{name = 'medium-electric-pole', position = {x = %s, y = %s}, force = game.forces.player}" % (x + px, y + py))
        result = report(game, x, y, 48, 14)
        furnaces = sorted((m for m in result["machines"] if m.get("recipe") == "copper-plate"), key=lambda m: m["x"])
        total = sum(m["crafts"] for m in furnaces) or 1
        figures = [m["crafts"] / total for m in furnaces]
        game.wait_ticks(60 * 120)
        before = [int(game.run("rcon.print(game.surfaces.nauvis.find_entity('electric-furnace', {%s, %s}).products_finished)" % (x + fx, y + 9.5)))
                  for fx in spots]
        game.wait_ticks(60 * 1500)
        after = [int(game.run("rcon.print(game.surfaces.nauvis.find_entity('electric-furnace', {%s, %s}).products_finished)" % (x + fx, y + 9.5)))
                 for fx in spots]
        made = [a - b for a, b in zip(after, before)]
        shares = [m / max(1, sum(made)) for m in made]
        print(f"   furnace shares: figures {[round(f, 2) for f in figures]}, game {[round(g, 2) for g in shares]} ({sum(made)} plates)")
        t.check("the figures: the bacteria spoil over a stretch, more than one place", len([s for s in result.get("spoiling") or []
                if s["item"] == "copper-bacteria"]) > 1, str(result.get("spoiling")))
        t.check("and the furnaces share the ore as in the game, each within a quarter", len(figures) == 3 and sum(made) >= 10
                and all(abs(f - g) <= 0.25 for f, g in zip(figures, shares)), f"figures {figures}, game {shares}, made {made}")
    finally:
        game.run("game.forces.player.inserter_stack_size_bonus = %s" % (bonus or "0"))
        game.run("game.surfaces.nauvis.set_property('pressure', %s)" % (pressure or "1000"))


def filtered_branch(game):
    """Copper bacteria past a splitter that filters spoilage to its right, whose right belt ends: no bacteria come down that belt, so none spoil
    at its end into ore that would have nowhere to go (and stop the splitter in the figures). All the bacteria go on to the drain."""
    x, y = BASE[0], BASE[1] + 90
    fc.splitter_layout(game, x, y, dead_bottom=True)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["copper-bacteria"], ["copper-bacteria"], 0.5, 0.5)
    game.run("local e = game.surfaces.nauvis.find_entity('splitter', {%s, %s}) e.splitter_filter = {name = 'spoilage'} "
             "e.splitter_output_priority = 'right'" % (x + 5.5, y + 1))
    spoilers = game.call("flow_spoilers", x - 1, y - 1, x + 16, y + 10)["spoilers"]
    t.check("the figures: no bacteria spoil at the end of the spoilage belt", not [s for s in spoilers if s["y"] == y + 1.5], str(spoilers))
    arriving = (tile(report(game, x, y, 16, 3), x + 10.5, y + 0.5) or {})
    total = sum((arriving.get(side) or {}).get("flow", {}).get("copper-bacteria", 0) if isinstance((arriving.get(side) or {}).get("flow"), dict) else 0
                for side in ("left", "right"))
    t.check("and all the bacteria go on to the drain", abs(total - 1.0) < 0.01, str(arriving))


def eggs_hatch(game):
    """Pentapod eggs left standing at a belt end hatch: the figures warn."""
    x, y = BASE[0], BASE[1] + 62
    fc.clear(game, x, y, 8, 3)
    fc.belts(game, x + 1, y + 0.5, 3)
    fc.supply(game, x + 0.5, y + 0.5, "east", ["pentapod-egg"], ["pentapod-egg"], 0.1, 0.1)
    result = report(game, x, y, 8, 3)
    hatching = [s for s in result.get("spoiling") or [] if s.get("hatches")]
    t.check("the figures: eggs left standing at the belt end hatch there", hatching and hatching[0]["item"] == "pentapod-egg"
            and hatching[0].get("result") is None, str(result.get("spoiling")))
    # (taken away again before they hatch in the test world)
    fc.clear(game, x, y, 8, 3)


STEPS = [free_belt, backed_up, biochamber, full_speed, editor, spoils_on_way, bacteria_at_end, bacteria_before_end, spoiled_before_furnaces, bacteria_spread, filtered_branch, eggs_hatch]


def main() -> int:
    with pt.joined_game() as game:
        wanted = [a for a in sys.argv[1:] if a in {s.__name__ for s in STEPS}]
        for step in STEPS:
            if not wanted or step.__name__ in wanted:
                began = time.time()
                step(game)
                print(f"== step {step.__name__}: {time.time() - began:.1f} s", flush=True)
    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
