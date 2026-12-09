"""What the editor says holds each machine back, against the cause oracle (tools/flow/cause_oracle.py): for every machine the oracle finds held back, does
the editor's cause name one of the limits whose raising helps it?

The editor's cause (runtime/flow/root_cause.lua: kind, item, and the machines at the bottom of it) is matched with the oracle's causes of the machine:
  inserter     the inserters of one of the bottom machines that bring its ingredients (oracle: a tap group of that machine)
  inserter_out the inserters of one of the bottom machines that take its products out (oracle: a drop group of that machine)
  short        the bottom machines are too few, working at full speed (oracle: raising one of them, or a maker of the item, helps)
  lane, supply, blocked
               a belt lane (oracle: a lane run helps). Lanes are matched by kind only: the graph names a lane by its belt, the editor by its item.
A machine the oracle explains with no single limit is "joint" (two limits at once) or "unexplained" (no limit helps: nothing wants more, a dead end,
a missing ingredient, or a loop that holds itself); these are counted apart.

Usage: python tools/flow/cause_compare.py [--match TEXT] [--verbose]
       compare(model, oracle) from tests: model as api.fv_causes gives it, oracle as cause_oracle labels it.
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import os
import pathlib
import sys

ROOT = _paths.ROOT
TRUTH = ROOT / ".itest" / ("flow_truth" if os.environ.get("FLOW_SOURCE", "flow_blueprints") == "flow_blueprints" else "flow_truth_" + os.environ["FLOW_SOURCE"])



def oracle_causes_of(oracle: dict, machine_id: str) -> list:
    return [c for c in oracle["causes"] if machine_id in c["helped"]]


def matches(model_machine: dict, cause: dict, oracle: dict) -> bool:
    kind = model_machine.get("cause_kind")
    sources = set(model_machine.get("cause_sources") or [])
    if kind == "inserter":
        return cause["kind"] == "inserter" and cause.get("side") != "out" and cause.get("machine") in sources
    if kind == "inserter_out":
        return cause["kind"] == "inserter" and cause.get("side") != "in" and cause.get("machine") in sources
    if kind == "short":
        # (more of the item it is short of, brought to it, helps)
        if cause["kind"] == "missing":
            return cause["key"] == model_machine.get("cause_item")
        if cause["kind"] != "machine":
            return False
        if cause["key"] in sources:
            return True
        # (or another maker of the item: more of any of them helps)
        item = model_machine.get("cause_item")
        made = oracle["machines"].get(cause["key"], {}).get("recipe")
        return item is not None and made == item
    if kind == "supply":
        # (too little of an item that comes from outside: its lane, or nothing brings it at all)
        return cause["kind"] == "lane" or (cause["kind"] == "missing" and cause["key"] == model_machine.get("cause_item"))
    if kind == "blocked":
        # (an item with nowhere to go: a full lane, or a belt that ends where nothing takes it)
        return cause["kind"] in ("lane", "dead_ends")
    if kind == "lane":
        # (a lane full of an item: wider, or with a taker for what fills it; or a belt that brings too little of an ingredient, which is the
        # oracle's "more of it": its run raised alone changes nothing when the supply that fills it gives a belt's worth and no more)
        if cause["kind"] == "missing":
            # (the report names what fills the lane - ore crowding the coal out of a side-loaded lane - and the status what the machine waits for)
            waits_for = (model_machine.get("diagnosis") or {}).get("item")
            return cause["key"] in (model_machine.get("cause_item"), waits_for)
        return cause["kind"] in ("lane", "dead_ends")
    return False


def compare(model: dict, oracle: dict) -> dict:
    """{ machine id: verdict } for the machines the oracle finds held back; verdict is one of agree, disagree, missing (the editor names no
    cause), joint, unexplained (the oracle's own classes), with what each side said."""
    by_id = {m["id"]: m for m in model.get("machines", []) if m.get("id")}
    by_spot = {(round(m["x"], 1), round(m["y"], 1)): m for m in model.get("machines", []) if m.get("x") is not None}
    verdicts = {}
    for machine_id, machine in oracle["machines"].items():
        if not machine.get("held"):
            continue
        mine = by_id.get(machine_id)
        if mine is None and "x" in machine:
            mine = by_spot.get((round(machine["x"], 1), round(machine["y"], 1)))
        said = {"kind": mine and mine.get("cause_kind"), "item": mine and mine.get("cause_item"), "diagnosis": mine and (mine.get("diagnosis") or {}).get("kind"),
                "sources": mine and mine.get("cause_sources")}
        truth = [c for c in oracle_causes_of(oracle, machine_id) if machine_id not in c.get("demand", [])]
        if machine_id in oracle.get("demand", []):
            # (only a faster machine further on helps it: it does as much as is used, which the editor says as "demand", or no cause at all)
            diagnosis = (mine or {}).get("diagnosis") or {}
            # (or it names what holds those back, as the editor's "held back by what takes it" does)
            verdict = "agree" if mine and (diagnosis.get("kind") == "demand" or not mine.get("cause_kind")
                                           or any(matches(mine, cause, oracle) for cause in oracle_causes_of(oracle, machine_id))) else "disagree"
        elif machine_id in oracle.get("joint", []):
            verdict = "joint"
        elif machine_id in oracle.get("unexplained", []):
            verdict = "unexplained"
        elif not mine or not mine.get("cause_kind"):
            verdict = "missing"
        elif any(matches(mine, cause, oracle) for cause in truth):
            verdict = "agree"
        else:
            verdict = "disagree"
        verdicts[machine_id] = {"verdict": verdict, "said": said, "recipe": machine.get("recipe"),
                                "truth": [{k: c.get(k) for k in ("kind", "key", "machine", "side", "gain")} for c in truth[:4]]}
    return verdicts


def main() -> int:
    argv = sys.argv[1:]
    match = argv[argv.index("--match") + 1] if "--match" in argv else None
    verbose = "--verbose" in argv
    counts = {"agree": 0, "disagree": 0, "missing": 0, "joint": 0, "unexplained": 0}
    designs = 0
    for oracle_file in sorted(TRUTH.glob("*.causes.json")):
        model_file = oracle_file.with_name(oracle_file.name.replace(".causes.json", ".model.json"))
        if not model_file.exists():
            continue
        oracle = json.loads(oracle_file.read_text())
        if match and match not in oracle["label"]:
            continue
        verdicts = compare(json.loads(model_file.read_text()), oracle)
        if not verdicts:
            continue
        designs += 1
        mine = {k: 0 for k in counts}
        for verdict in verdicts.values():
            mine[verdict["verdict"]] += 1
            counts[verdict["verdict"]] += 1
        print(f"{oracle['label'][:56]:<56} " + "  ".join(f"{k} {v:2}" for k, v in mine.items()))
        if verbose:
            for machine_id, verdict in verdicts.items():
                if verdict["verdict"] in ("disagree", "missing"):
                    print(f"    {machine_id:<10} {str(verdict['recipe']):<22} editor {verdict['said']}  oracle {verdict['truth']}")
    judged = counts["agree"] + counts["disagree"] + counts["missing"]
    print(f"\n{designs} designs. Of {judged} held-back machines the oracle explains with one limit, the editor agrees on {counts['agree']}"
          f" ({100 * counts['agree'] / max(judged, 1):.0f}%), names another cause for {counts['disagree']}, none for {counts['missing']}. "
          f"Joint: {counts['joint']}, unexplained: {counts['unexplained']}.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
