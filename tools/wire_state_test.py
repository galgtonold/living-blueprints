"""Wiring up a design full of noise (machines without recipes, many inserters) and then, after the noise is cleared away,
again: the second run must find the same thing the first one did.

Usage: python tools/wire_state_test.py
"""
import pathlib
import sys

import integration_test as t
import player_test as pt

PIECE = 3000
TEXT = "".join((pathlib.Path(__file__).parent / "data" / "noisy_wire.txt").read_text().split())


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        for start in range(0, len(TEXT), PIECE):
            game.call("corpus_append", TEXT[start:start + PIECE], start == 0)
        begun = game.call("corpus_begin")
        design = begun["designs"][0]
        game.call("corpus_open", design["id"], design["parts"])
        game.wait_ticks(4)
        first = game.call("wire_state_run", "wire")
        print("first", first)
        game.call("wire_state_run", "clear")
        game.wait_ticks(4)
        second = game.call("wire_state_run", "wire")
        print("second", second)
        t.check("supplies left over from earlier machines are set again to what the line needs",
                second.get("reconfigured", 0) >= 1 and "iron-plate" in second.get("items", []), second)
        third = game.call("wire_state_run", "wire")
        t.check("wiring a third time changes nothing", third.get("inputs", 0) == 0 and not third.get("reconfigured"), third)
        game.call("wire_state_run", "close")

        # The supply keeps the fastest belt full, and puts items in stacks when asked to.
        game.call("supply_flow_setup", 700, 700, "iron-plate", 1)
        game.wait_ticks(300)
        flow = game.call("supply_flow_count", 700, 700)
        # 20 belts, four items to a tile and lane when the lane is full.
        t.check("a lane of the fastest belt is kept full by the supply", flow["left"] >= 78 and flow["right"] >= 78, flow)
        game.call("supply_flow_setup", 700, 700, "iron-plate", 4)
        game.wait_ticks(300)
        stacked = game.call("supply_flow_count", 700, 700)
        t.check("a stack of 4 puts four items together", stacked["left"] > flow["left"], stacked)
        # A rate: at most that many items a second on a lane (2 a second for ten seconds on a belt that ends, so nothing is taken away).
        game.call("supply_flow_setup", 700, 700, "iron-plate", 1, 2, False)
        game.wait_ticks(600)
        slow = game.call("supply_flow_count", 700, 700)
        t.check("a lane with a rate of 2 a second gets about 20 items in ten seconds, not a full belt",
                14 <= slow["left"] <= 26 and 14 <= slow["right"] <= 26, slow)
        # A fluid supply with a rate: 10 units a second for five seconds is about 50 units in the pipe, not the 100 it would hold.
        set_up = game.call("pipe_rate_setup", 720, 700, "water", 10)
        t.check("a pipe with a rate keeps it", set_up["rate"] == 10 and set_up["fluid"] == "water", set_up)
        # (against the ticks that really passed: a long wait runs the game fast, and it can go on a little past what was asked)
        start = int(game.run("rcon.print(tostring(game.tick))").strip())
        game.wait_ticks(300)
        held = game.call("pipe_rate_amount", 720, 700)
        seconds = (int(game.run("rcon.print(tostring(game.tick))").strip()) - start) / 60
        t.check("and puts out only that much fluid (10 a second, give or take a third)", 10 * seconds * 0.67 <= held["amount"] <= 10 * seconds * 1.33 + 5
                and held["amount"] < 100, (held, seconds))
        # A drill without ore and a pump away from the water are built where the design has them.
        game.run("local s = game.surfaces.nauvis local t = {} for x = 800, 812 do for y = 800, 812 do t[#t + 1] = {name = 'grass-1', position = {x = x, y = y}} end end s.set_tiles(t)")
        drill = game.call("build_bare", "electric-mining-drill", 805.5, 805.5)
        pump = game.call("build_bare", "offshore-pump", 809.5, 805.5)
        t.check("a mining drill without ore is left as a ghost", drill["ok"] and drill["ghost"], drill)
        t.check("an offshore pump away from the water is left as a ghost", pump["ok"] and pump["ghost"], pump)
        lake = game.call("foundation_probe", 820.5, 820.5)
        t.check("a part standing in water gets landfill under it (9 tiles), a pump none", lake["ghosts"] == 9 and lake["pump_added"] == 0, lake)
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)

    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
