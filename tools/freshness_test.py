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
    t.check("the game agrees on the nutrients at the end, to within 2 % of fresh", game_out is not None and out is not None
            and abs(game_out - out) < 0.02, f"figures {out}, game {game_out}")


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


STEPS = [free_belt, backed_up, biochamber, full_speed, editor]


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
