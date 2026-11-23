"""The causes of core/flow_cause.lua against the cause oracle (tools/cause_oracle.py), offline: every saved graph that has oracle labels is solved
with the editor's budget, its causes read, and compared machine by machine (tools/cause_compare.py) - a second or so a design, no game.

Two sets: the fixtures and scenarios (.itest/diagnosis_oracle, labelled by tools/diagnosis_oracle_test.py) and the blueprint corpus
(.itest/flow_truth, labelled by tools/cause_oracle.py --with-model). The old diagnosis on the same machines, as the game gave it, is in the
*.model.json beside them: the number to beat.

Usage: python tools/cause_bench.py [--set fixtures|corpus|all] [--match TEXT] [--verbose] [--workers N]
"""
import collections
import json
import os
import pathlib
import sys
import time
from multiprocessing import Pool

from lupa import LuaRuntime

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import cause_compare as cc  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parent.parent
ITEST = ROOT / ".itest"
WORK = 200000   # the editor's budget (runtime/lab_flow.lua)

LUA = r"""
local flow = require('core.flow')
local cause = require('core.flow_cause')
return function(path)
  local g = dofile(path)
  local r = flow.solve(g, { work = WORK })
  local causes = cause.explain(g, r)
  local out = { machines = {} }
  for id, m in pairs(r.machines) do
    local w = g.where and g.where[id] or {}
    local c = causes[id]
    out.machines[id] = { crafts = m.crafts, max = m.max, limited_by = tostring(m.limited_by), x = w.x, y = w.y, recipe = w.recipe, cause = c }
  end
  return out
end
"""

RUNTIME = None


def to_py(value):
    if hasattr(value, "items"):
        keys = list(value.keys())
        if keys and all(isinstance(k, int) for k in keys) and sorted(keys) == list(range(1, len(keys) + 1)):
            return [to_py(value[k]) for k in sorted(keys)]
        return {k: to_py(v) for k, v in value.items()}
    return value


def runtime():
    global RUNTIME
    if RUNTIME is None:
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute("package.path = package.path .. ';%s/?.lua'" % ROOT.as_posix())
        lua.execute("FLOW_NO_PROBE = true WORK = %d" % WORK)
        RUNTIME = lua.execute(LUA)
    return RUNTIME


PRIORITY = ["inserter", "machine", "lane", "dead_end", "supply", "missing"]


def as_model(root):
    """A root of flow_cause as the editor's cause fields that cause_compare reads."""
    kind = root["kind"]
    if kind == "inserter":
        return {"cause_kind": "inserter_out" if root.get("side") == "out" else "inserter", "cause_item": root.get("item"),
                "cause_sources": [root.get("machine")]}
    if kind == "machine":
        return {"cause_kind": "short", "cause_item": root.get("item"), "cause_sources": [root["key"]]}
    if kind == "lane":
        return {"cause_kind": "lane", "cause_item": root.get("item"), "cause_sources": []}
    if kind == "dead_end":
        return {"cause_kind": "blocked", "cause_item": root.get("item"), "cause_sources": []}
    return {"cause_kind": "supply", "cause_item": root.get("item"), "cause_sources": []}


def model_of(solved: dict, which: str) -> dict:
    """The machines as api.fv_causes gives them, with the primary root (which = "primary") or every root in turn (which = "any": the machine
    then appears once per root, see score)."""
    machines = []
    for id, m in solved["machines"].items():
        c = m.get("cause") or {}
        roots = c.get("roots") or []
        base = {"id": id, "x": m.get("x"), "y": m.get("y"), "recipe": m.get("recipe"), "crafts": m["crafts"], "max": m["max"],
                "diagnosis": {"kind": "demand"} if c.get("demand") else None}
        if roots:
            # (as runtime/flow_explain.lua names them: its own inserters, too few makers, other machines' inserters, a belt, a dead end...)
            def rank(r):
                if r["kind"] == "inserter" and r.get("machine") != id:
                    return 1.5
                return PRIORITY.index(r["kind"]) if r["kind"] in PRIORITY else 99
            ordered = sorted(roots, key=rank)
            base.update(as_model(ordered[0]))
            base["roots"] = [as_model(r) for r in ordered]
        machines.append(base)
    return {"machines": machines}


def bench_one(pair):
    graph, label = pair
    try:
        started = time.time()
        solved = to_py(runtime()(str(graph)))
        oracle = json.loads(pathlib.Path(label).read_text())
        model = model_of(solved, "primary")
        verdicts = cc.compare(model, oracle)
        # (agreement on any root: the machine's other roots tried in turn)
        by_id = {m["id"]: m for m in model["machines"]}
        any_agree = 0
        for mid, v in verdicts.items():
            if v["verdict"] == "agree":
                any_agree += 1
            elif v["verdict"] in ("disagree", "missing") and by_id.get(mid, {}).get("roots"):
                truth = [c for c in cc.oracle_causes_of(oracle, mid) if mid not in c.get("demand", [])]
                if any(cc.matches({**by_id[mid], **r}, c, oracle) for r in by_id[mid]["roots"] for c in truth):
                    any_agree += 1
        return {"graph": str(graph), "label": oracle["label"], "verdicts": verdicts, "any_agree": any_agree, "seconds": time.time() - started}
    except Exception as error:  # noqa: BLE001
        return {"graph": str(graph), "error": str(error)[:300]}


def pairs_of(which: str, match):
    found = []
    if which in ("fixtures", "all"):
        folder = ITEST / "diagnosis_oracle"
        for label in sorted(folder.glob("*.causes.json")):
            graph = folder / ("oracle_" + label.name.replace(".causes.json", ".lua"))
            if graph.exists():
                found.append((graph, label, label.with_name(label.name.replace(".causes.json", ".model.json"))))
    if which in ("corpus", "all"):
        folder = ITEST / "flow_truth"
        for label in sorted(folder.glob("*.causes.json")):
            graph = label.with_name(label.name.replace(".causes.json", ".lua"))
            model = label.with_name(label.name.replace(".causes.json", ".model.json"))
            # (the designs whose verdicts this version of the editor gave: the old system's numbers to beat)
            if graph.exists() and model.exists() and model.stat().st_mtime > graph.stat().st_mtime - 600:
                found.append((graph, label, model))
    if match:
        found = [f for f in found if match in json.loads(f[1].read_text()).get("label", "")]
    return found


def main() -> int:
    argv = sys.argv[1:]
    which = argv[argv.index("--set") + 1] if "--set" in argv else "all"
    match = argv[argv.index("--match") + 1] if "--match" in argv else None
    verbose = "--verbose" in argv
    workers = int(argv[argv.index("--workers") + 1]) if "--workers" in argv else max(1, (os.cpu_count() or 2) - 4)
    started = time.time()
    found = pairs_of(which, match)
    with Pool(workers) as pool:
        results = pool.map(bench_one, [(g, l) for g, l, _ in found], chunksize=1)
    totals = {"new": collections.Counter(), "old": collections.Counter()}
    any_total = 0
    misses = collections.Counter()
    for (graph, label, model_file), r in zip(found, results):
        if "error" in r:
            print(f"ERROR {graph.name}: {r['error']}")
            continue
        if not r["verdicts"]:
            continue
        mine = collections.Counter(v["verdict"] for v in r["verdicts"].values())
        totals["new"].update(mine)
        any_total += r["any_agree"]
        if model_file.exists():
            oracle = json.loads(label.read_text())
            totals["old"].update(v["verdict"] for v in cc.compare(json.loads(model_file.read_text()), oracle).values())
        if verbose or mine["disagree"] or mine["missing"]:
            print(f"{r['label'][:60]:<60} " + "  ".join(f"{k} {mine[k]:2}" for k in ("agree", "disagree", "missing", "joint", "unexplained")))
        for mid, v in r["verdicts"].items():
            if v["verdict"] in ("disagree", "missing"):
                truth = v["truth"][0]["kind"] if v["truth"] else "demand"
                misses[(v["said"]["kind"], truth)] += 1
                if verbose:
                    print(f"    {mid:<10} {str(v['recipe']):<24} new {v['said']}  oracle {v['truth'][:2]}")
    for name in ("old", "new"):
        c = totals[name]
        judged = c["agree"] + c["disagree"] + c["missing"]
        print(f"{name}: agree {c['agree']}/{judged} ({100 * c['agree'] / max(judged, 1):.0f}%), disagree {c['disagree']}, missing {c['missing']}")
    judged = totals["new"]["agree"] + totals["new"]["disagree"] + totals["new"]["missing"]
    print(f"new, any root: {any_total}/{judged} ({100 * any_total / max(judged, 1):.0f}%)")
    print("misses (new kind, oracle first cause):", dict(misses.most_common(12)))
    print(f"({len(found)} designs in {time.time() - started:.0f} s)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
