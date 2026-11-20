"""Pictures of the Production tab of the main window, with a small factory placed from the fixture designs (taken by the game itself in the test
instance's client).
Usage: python tools/shot_production.py   Output: screenshots/prod-*.png
"""
import os
import pathlib
import sys
import time

os.environ.setdefault("LB_INSTANCE", "t")

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402
import screenshots as shots  # noqa: E402

shots.SHOTS = t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "lb-probe"
FIXTURES = pathlib.Path(__file__).with_name("fixtures")
# (design, how many placements, whether its figures are worked out in the editor first: wired up and solved, as a player would)
FACTORY = [("steel_smelter.txt", 2, True), ("science_red_green.txt", 1, True), ("blue_science.txt", 1, False), ("military_science.txt", 1, False), ("acid_battery.txt", 1, False)]


def fixture_report(game):
    r = game.call("flow_last_report")
    return r if isinstance(r, dict) else {}


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        time.sleep(3)
        game.call("ensure_character")
        game.run("game.players[1].teleport({x=0, y=-40})")
        game.run("local s = game.surfaces[1] s.request_to_generate_chunks({x=400, y=50}, 16) s.force_generate_chunk_requests()")
        game.call("clear_area", -20, -20, 900, 200)
        game.run("local s = game.surfaces[1] local tiles = {} for x = -20, 900 do for y = -20, 200 do tiles[#tiles+1] = {name='grass-1', position={x, y}} end end s.set_tiles(tiles)")
        x = 0
        for name, count, measure in FACTORY:
            imported = game.call("import_text", (FIXTURES / name).read_text().strip())
            design = imported["ids"][-1]
            if measure:
                game.call("lab_open_player", design)
                game.wait_ticks(120)
                game.call("wire_run")
                game.wait_ticks(300)
                game.call("flow_refresh_now")
                t.wait_until(lambda: fixture_report(game).get("machines") and not (fixture_report(game).get("debug") or {}).get("job"), 240)
                print(name, "saved", game.call("lab_commit_player"))
                game.wait_ticks(60)
            for _ in range(count):
                game.run(f"game.players[1].teleport({{x={x}, y=0}})")
                game.call("give", design)
                print(name, game.call("place_from_cursor", x + 0.5, 20.5, 0))
                x += 150
        game.wait_ticks(120)
        print([(i["definition"], i.get("conflicts")) for i in game.call("instances")])
        game.run("game.players[1].teleport({x=300, y=-60})")
        game.rcon.command("/lb-probe on")
        game.call("gui_click", "lb-toggle")
        game.call("gui_select_tab", 3)
        shots.mark(game, "prod-01-tab")
        # One design chosen on the right: only what it makes and uses.
        found = game.run("local function find(e) if e.name:find('^lb%-prod%-design%-') then return e end for _, c in pairs(e.children) do "
                         "local r = find(c) if r then return r end end end local b = find(game.players[1].gui.screen['lb-frame']) "
                         "rcon.print(b and (b.name .. '	' .. b.tags.key) or '')").strip()
        if found:
            name, key = found.split("	")
            game.call("gui_click", name, {"key": key})
            shots.mark(game, "prod-02-one-design")
            game.call("gui_click", "lb-prod-show-all")
        game.call("gui_click", "lb-prod-unit-second", {"unit": "second"})
        shots.mark(game, "prod-03-per-second")
        game.call("gui_click", "lb-prod-unit-belts", {"unit": "belts"})
        shots.mark(game, "prod-04-belts")
        game.call("gui_click", "lb-prod-unit-minute", {"unit": "minute"})
        # An item clicked: its page, where it is made and where it is used. A fluid's too.
        rows = game.run("local out = {} local function walk(e) if e.type == 'sprite-button' and e.name:find('^lb%-prod%-item%-%d+$') then "
                        "out[#out+1] = e.name .. '=' .. e.tags.key end for _, c in pairs(e.children) do walk(c) end end "
                        "walk(game.players[1].gui.screen['lb-frame']) rcon.print(table.concat(out, ' '))").strip().split()
        rows = [r.split("=", 1) for r in rows]
        print("rows", rows)
        item = next((r for r in rows if r[1].startswith("item/")), None)
        fluid = next((r for r in rows if r[1].startswith("fluid/")), None)
        if item:
            game.call("gui_click", item[0], {"key": item[1]})
            shots.mark(game, "prod-05-item")
            game.call("gui_click", "lb-prod-item-close")
        if fluid:
            game.call("gui_click", fluid[0], {"key": fluid[1]})
            shots.mark(game, "prod-05b-fluid")
            game.call("gui_click", "lb-prod-item-close")
        game.call("gui_click", "lb-prod-sort-name", {"column": "name"})
        shots.mark(game, "prod-05c-by-name")
        game.call("gui_click", "lb-prod-sort-balance", {"column": "balance"})
        game.call("gui_select_tab", 1)
        shots.mark(game, "prod-06-designs-tab")
        game.call("gui_select_tab", 2)
        shots.mark(game, "prod-07-placements-tab")
        for extra in sys.argv[1:]:
            # (more steps given on the command line as name=click, e.g. prod-02-hour=lb-prod-unit-hour)
            label, _, click = extra.partition("=")
            game.call("gui_click", click)
            shots.mark(game, label)
        print(shots.pick_pictures())
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
