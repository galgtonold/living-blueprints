"""Runs the solver on the graphs that tools/flow_validation.py saved (.itest/flow_truth/*.lua) and compares each machine's crafts with what the game
did (the .json next to it), without a game. A solver change is judged in seconds.

Usage: python tools/flow_offline.py [--match TEXT] [--verbose] [--latest]
"""
import json
import pathlib
import sys
import time

from lupa import LuaRuntime

ROOT = pathlib.Path(__file__).resolve().parent.parent
import os
TRUTH = ROOT / ".itest" / ("flow_truth" if os.environ.get("FLOW_SOURCE", "flow_blueprints") == "flow_blueprints" else "flow_truth_" + os.environ["FLOW_SOURCE"])


def main() -> int:
    argv = sys.argv[1:]
    match = argv[argv.index("--match") + 1] if "--match" in argv else None
    verbose = "--verbose" in argv
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("package.path = package.path .. ';%s/?.lua'" % ROOT.as_posix())
    if os.environ.get("FLOW_NO_PROBE"):
        lua.execute("FLOW_NO_PROBE = true")
    solve = lua.eval("function(path) local g = dofile(path) local flow = require('core.flow') local t = os.clock() "
                     "local r = flow.solve(g, { work = 200000 }) local out = {} "
                     "for id, m in pairs(r.machines) do local w = g.where and g.where[id] "
                     "if w then out[#out + 1] = { x = w.x, y = w.y, crafts = m.crafts, max = m.max, why = tostring(m.limited_by) } end end "
                     "return out, os.clock() - t, r.iterations end")
    rows = []
    # (only graphs measured in the game: a graph saved with the editor's verdicts alone, flow_validation.py --models, has no measurement)
    graphs = sorted(g for g in TRUTH.glob("*.lua") if g.with_suffix(".json").exists())
    if "--latest" in argv:
        # (only the newest measurement of each design: older ones are of earlier set-ups of the test)
        newest = {}
        for graph in graphs:
            label = graph.with_suffix(".label").read_text() if graph.with_suffix(".label").exists() else graph.stem[:8]
            if label not in newest or graph.stat().st_mtime > newest[label].stat().st_mtime:
                newest[label] = graph
        graphs = sorted(newest.values())
    for graph in graphs:
        label = (graph.with_suffix(".label")).read_text() if graph.with_suffix(".label").exists() else graph.stem[:8]
        if match and match not in label:
            continue
        if any(word in label for word in ("Alien Sample 01", "Jaw crusher with filter")):
            continue  # (cannot be run as it is: see EXCLUDED_LABELS in flow_validation.py)
        truth = json.loads(graph.with_suffix(".json").read_text())
        model, seconds, iterations = solve(str(graph))
        predicted = {(round(m["x"], 1), round(m["y"], 1)): m for m in (model.values() if hasattr(model, "values") else model)}
        worst, ran, total = 0.0, 0, 0
        lines = []
        for m in truth["machines"]:
            p = predicted.get((round(m["x"], 1), round(m["y"], 1)))
            if p is None:
                continue
            total += 1
            scale = max(p["max"], 1e-9)
            error = abs(p["crafts"] - m["made"]) / scale
            if m["made"] > 0.01 * scale:
                ran += 1
            worst = max(worst, error)
            lines.append(f"    {m['recipe']:<22} game {m['made']:6.3f}  model {p['crafts']:6.3f}  max {p['max']:5.2f}  {p['why']}")
        rows.append((label, worst, ran, total, seconds, iterations))
        print(f"{label[:62]:<62} worst machine {worst * 100:4.0f}% of max  running {ran}/{total}  {seconds:5.2f}s  {iterations} rounds")
        if verbose:
            print("\n".join(lines))
    bad = [r for r in rows if r[1] > 0.05]
    print(f"\n{len(rows) - len(bad)} of {len(rows)} designs within 5% of max on every machine")
    return 0


if __name__ == "__main__":
    sys.exit(main())
