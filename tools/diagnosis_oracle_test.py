"""The editor's diagnosis against the cause oracle, on real designs opened in the editor: the fixtures (tools/fixtures/*.txt) and the scenarios of
risky layouts (tools/scenarios/*.txt). Each is opened, wired up, its flow graph written out and labelled by the oracle (tools/cause_oracle.py: every
limit raised in turn), and for every machine the oracle finds held back the editor's cause is checked against it (tools/cause_compare.py).

Usage: python tools/diagnosis_oracle_test.py [name ...] [--report]
  --report  only print the table (no checks), for measuring the diagnosis while it is rebuilt
"""
import json
import os
import pathlib
import sys
from multiprocessing import Pool

os.environ.setdefault("LB_INSTANCE", "t")

import cause_compare  # noqa: E402
import cause_oracle  # noqa: E402
import fixture_test as fx  # noqa: E402
import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parent.parent
DESIGNS = [p for folder in ("fixtures", "scenarios") for p in sorted((ROOT / "tools" / folder).glob("*.txt"))]
OUT = t.ITEST / "diagnosis_oracle"
# (fixtures seen in a game with no hand bonus)
NO_BONUS = {"rails_one_inserter"}
SCRIPT_OUTPUT = t.ITEST / f"data{t.SUFFIX}" / "script-output"


def label(pool, graph: pathlib.Path) -> dict:
    prep = cause_oracle.safe_prepare(graph)
    if "error" in prep:
        raise RuntimeError(prep["error"])
    jobs = [(prep["path"], [limit]) for limit in prep["tried"]]
    if prep["held"]:
        jobs.append((prep["path"], prep["limits"]))
    results = pool.map(cause_oracle.safe_relax, jobs, chunksize=1) if jobs else []
    single, together = (results[:-1], results[-1]) if prep["held"] else (results, None)
    return cause_oracle.assemble(prep, single, together)


def main() -> int:
    argv = sys.argv[1:]
    report = "--report" in argv
    names = [a for a in argv if not a.startswith("--")]
    designs = [p for p in DESIGNS if not names or p.stem in names]
    OUT.mkdir(parents=True, exist_ok=True)
    totals = {"agree": 0, "disagree": 0, "missing": 0, "joint": 0, "unexplained": 0}
    rcon = t.start_server()
    game = t.Game(rcon)
    snapshot = None
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        # (the research the fixtures were seen in, see fixture_test)
        snapshot = game.call("research_snapshot")
        game.call("research_set", {"inserter": 3, "stack_inserter": 11, "belt_stack": 3})
        with Pool(max(1, (os.cpu_count() or 2) - 4)) as pool:
            for design in designs:
                if design.parent.name == "scenarios" or design.stem in NO_BONUS:
                    # (the scenarios are seen with no hand bonus, as an early game has them; so are some fixtures, see fixture_test)
                    game.call("research_set", {"inserter": 0, "stack_inserter": 0, "belt_stack": 0})
                fx.FIXTURES = design.parent
                design_id = fx.load(game, design.name)
                t.wait_until(lambda: game.call("lab_state").get("open"), 30)
                name = f"oracle_{design.stem}.lua"
                model = game.call("lab_causes", name)
                # (where the design stood in the editor: the oracle's positions are of this opening, see cause_spotcheck)
                model["origin"] = game.call("lab_origin", design_id)
                graph = OUT / name
                graph.write_text((SCRIPT_OUTPUT / name).read_text())
                oracle = label(pool, graph)
                (OUT / f"{design.stem}.causes.json").write_text(json.dumps(oracle, indent=1))
                (OUT / f"{design.stem}.model.json").write_text(json.dumps(model, indent=1))
                verdicts = cause_compare.compare(model, oracle)
                mine = {k: 0 for k in totals}
                for verdict in verdicts.values():
                    mine[verdict["verdict"]] += 1
                    totals[verdict["verdict"]] += 1
                print(f"{design.parent.name}/{design.stem:<26} " + "  ".join(f"{k} {v:2}" for k, v in mine.items()))
                for machine_id, verdict in verdicts.items():
                    if verdict["verdict"] in ("disagree", "missing"):
                        print(f"    {machine_id:<10} {str(verdict['recipe']):<22} editor {verdict['said']}  oracle {verdict['truth']}")
                if not report:
                    t.check(f"{design.stem}: the editor names a cause the oracle confirms for every machine held back by one limit",
                            mine["disagree"] == 0 and mine["missing"] == 0, mine)
                game.call("gui_click", "lb-discard")
                game.call("gui_click", "lb-do-discard")
                # (closed before the next one opens: an editor still closing refuses to open another)
                t.wait_until(lambda: not game.call("lab_state").get("open"), 30)
                if design.parent.name == "scenarios" or design.stem in NO_BONUS:
                    game.call("research_set", {"inserter": 3, "stack_inserter": 11, "belt_stack": 3})
    finally:
        if snapshot:
            game.call("research_restore", snapshot)
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    judged = totals["agree"] + totals["disagree"] + totals["missing"]
    print(f"\nOf {judged} held-back machines with a single cause the editor agrees on {totals['agree']}, names another for {totals['disagree']}, "
          f"none for {totals['missing']}. Joint {totals['joint']}, unexplained {totals['unexplained']}.")
    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed and not report else 0


if __name__ == "__main__":
    sys.exit(main())
