"""Real designs that went wrong (tools/fixtures/), opened, wired up and read back.

circuit_belt_loop: the circuit machines at the end of the line cannot put their circuits on a lane that is full, so the cable machines that feed them
directly cannot get rid of their cables. The cause is the full lane of circuits, for every machine that is held back, not "waits for copper cables".
circuit_splitter_output: the same with a splitter; what could arrive at the end of the output belt is never more than all the machines make.

Usage: python tools/fixture_test.py
"""
import sys
import time
from pathlib import Path

import integration_test as t
import player_test as pt

FIXTURES = Path(__file__).with_name("fixtures")


def load(game, name):
    game.call("import_text", (FIXTURES / name).read_text().strip())
    designs = game.call("designs_overview")
    design = designs[-1]["id"]
    game.call("lab_open_player", design)
    time.sleep(5)
    game.call("wire_run")
    time.sleep(10)
    game.call("flow_refresh_now")
    # (until the figures are worked out: done a slice a tick, they take longer on a large design than a fixed wait)
    t.wait_until(lambda: report(game).get("machines") and not (report(game).get("debug") or {}).get("job"), 180)
    game.wait_ticks(60)
    t.wait_until(lambda: report(game).get("machines") and not (report(game).get("debug") or {}).get("job"), 180)
    return design


def report(game):
    r = game.call("flow_last_report")
    return r if isinstance(r, dict) else {}


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    snapshot = None
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        # (the figures depend on the research of the editing area: the state the other suites leave is not the one these designs were seen in)
        # (the research of a game that has everything: how the designs were seen. Kept in the game, so that it holds when the designs are opened;
        # the figures change a lot with it, a design that is held back with a hand of 3 works with one of 0 and the other way round)
        snapshot = game.call("research_snapshot")
        game.call("research_set", {"inserter": 3, "stack_inserter": 11, "belt_stack": 3})
        load(game, "circuit_belt_loop.txt")
        machines = report(game).get("machines", [])
        held = [m for m in machines if m["max"] > 0 and m["crafts"] < m["max"] * 0.95]
        t.check("some machines are held back in the faulty design", len(held) >= 3, len(held))
        circuits = [m for m in held if m["recipe"] == "electronic-circuit"]
        t.check("every circuit machine that is held back is told its output lane is full of circuits",
                circuits and all((m.get("diagnosis") or {}).get("kind") == "lane_full" and m["diagnosis"]["root"] == ["electronic-circuit"] for m in circuits), circuits)
        cables = [m for m in held if m["recipe"] == "copper-cable" and m["crafts"] < m["max"] * 0.5]
        t.check("the cable machines that cannot deliver are held up by the circuits, not by their own cables",
                cables and all((m.get("diagnosis") or {}).get("kind") == "consumer_blocked" and m["diagnosis"]["root"] == ["electronic-circuit"] for m in cables), cables)
        t.check("no machine of it is blamed on waiting for cables alone",
                not any((m.get("diagnosis") or {}).get("kind") is None and (m.get("limited_by") or "").startswith("input:copper-cable") for m in held), held)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        load(game, "circuit_splitter_output.txt")
        ends = report(game).get("ends", [])
        circuit_ends = [e for e in ends if "electronic-circuit" in e.get("arriving", "") or "electronic-circuit" in e.get("up_to", "")]
        t.check("the end of the output belt shows what is made, and no more than the machines make at most",
                circuit_ends and "10/s" in circuit_ends[0]["up_to"] and "10/s" in circuit_ends[0]["arriving"], circuit_ends)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # What could still arrive at the end of a belt that splits to several rows of machines is what the supply brings less what all of them
        # take: 7.5 a second of circuits and of plastic on their lanes, 18 machines that take 3 of each, so 4.5 at every end (each row's end
        # counted as if the others took nothing came to 6.5, and the end past the splitters to the whole 7.5).
        game.call("research_restore", snapshot)
        load(game, "red_circuit_loop.txt")
        ends = game.call("lab_flow_summary").get("ends", [])
        circuit_ends = [e for e in ends if "electronic-circuit" in (e.get("up_to") or "")]
        t.check("every end of the circuit and plastic belt could get at most what the machines leave: 4.5 a second",
                len(circuit_ends) >= 3 and all("[item=electronic-circuit] 4.5/s" in e["up_to"] and "[item=plastic-bar] 4.5/s" in e["up_to"] for e in circuit_ends),
                circuit_ends)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # Cable machines that hand their cable straight to circuit machines: the inserters between them are what is too slow (they swing as fast as
        # they can), on both sides, and the lines go to them, not to the cable machines.
        load(game, "cable_inserters.txt")
        machines = game.call("lab_flow_summary").get("machines", [])
        circuits = [m for m in machines if m["recipe"] == "electronic-circuit"]
        cables = [m for m in machines if m["recipe"] == "copper-cable"]
        t.check("circuit machines fed cable straight from the cable machines are held up by those inserters",
                circuits and all(m.get("cause_kind") == "inserter" and m.get("cause_item") == "copper-cable" for m in circuits), circuits)
        t.check("and the cable machines by their inserters that hand the cable over, not by a full belt",
                cables and all(m.get("cause_kind") == "inserter" for m in cables), cables)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # A row of circuit machines whose output belt fills up at the last of them: that machine, and the cable machine held up by it, point at the
        # belt where the circuits are put on, not at a machine.
        load(game, "circuit_full_lane.txt")
        machines = game.call("lab_flow_summary").get("machines", [])
        last = [m for m in machines if m["recipe"] == "electronic-circuit" and m["crafts"] < m["max"] * 0.9]
        places = game.call("lab_machine_places", [m["x"] for m in last], [m["y"] for m in last]) if last else []
        t.check("the circuit machine whose output belt is full points at the belt, where it puts the circuits on",
                last and places and all(abs(p["y"] - m["y"]) >= 1.5 and abs(p["x"] - m["x"]) < 1.5 for m, ps in zip(last, places) for p in ps),
                (last, places))
        # Wiring up from the top bar is in the game's undo queue: what it added goes again.
        game.call("import_text", (FIXTURES / "circuit_belt_loop.txt").read_text().strip())
        design = game.call("designs_overview")[-1]["id"]
        game.call("lab_open_player", design)
        time.sleep(5)

        def count():
            # (the editing area is all that is on that surface while one design is open)
            return int(game.run("rcon.print(game.surfaces['linked-blueprints-lab'].count_entities_filtered{force='lb-editor'})").strip())

        # (the design came with its inputs: they are taken out, so that there is something to add)
        game.run("for _, e in pairs(game.surfaces['linked-blueprints-lab'].find_entities_filtered{name='lb-supply'}) do e.destroy() end")
        before = count()
        game.call("gui_click", "lb-wire")
        game.wait_ticks(60)
        wired = count()
        t.check("wiring up adds inputs and outputs", wired > before, (before, wired))
        game.call("undo_queue_apply")
        t.check("what Ctrl+Z does with it takes them away again", count() == before, (before, wired, count()))
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")
    finally:
        if snapshot:
            game.call("research_restore", snapshot)
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)

    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
