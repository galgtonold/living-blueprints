"""Compares the item flow model with the game on real blueprints: each blueprint from .itest/flow_blueprints (see flow_fetch_blueprints.py)
is built in a test game, fed by supplies at its belt inputs and drained at its outputs, run for a while, and what the model says (what arrives
at each output, how often each machine crafts) is held against what was measured.

Usage: python tools/flow_validation.py [--limit N] [--only KEY ...]
Writes .itest/flow_validation.txt.
"""
import json
import os
import pathlib
import subprocess
import sys

os.environ.setdefault("LB_INSTANCE", "t")  # its own game, never the sample game

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOURCE = ROOT / ".itest" / "flow_blueprints"
REPORT = ROOT / ".itest" / "flow_validation.txt"
WARM, MEASURE = 5400, 3600
SKIP_WORDS = ["pipe", "pump", "tank", "rail", "train", "locomotive", "wagon", "roboport", "arithmetic", "decider", "selector", "radar", "oil",
              "refinery", "chemical", "boiler", "steam", "offshore", "centrifuge", "reactor", "rocket", "mining-drill", "power-switch",
              "programmable", "turret", "lab", "requester", "provider", "storage-chest", "buffer-chest", "foundry", "recycler", "biochamber"]
DIRECTIONS = {0: "north", 4: "east", 8: "south", 12: "west"}


def usable(info):
    names = info["names"] if isinstance(info["names"], dict) else {}
    if info["count"] < 4 or info["count"] > 700:
        return False
    if any(word in name for name in names for word in SKIP_WORDS):
        return False
    return any(("assembling" in name or "furnace" in name or name == "splitter" or "splitter" in name) for name in names)


def total(flow):
    return sum(flow.values()) if isinstance(flow, dict) else 0


def validate(game, text, index, label, slot):
    x, y = 700.0 + (slot % 6) * 160, 1400.0 + (slot // 6) * 160
    game.run("game.surfaces.nauvis.request_to_generate_chunks({x=%s, y=%s}, 6) game.surfaces.nauvis.force_generate_chunk_requests()" % (x + 40, y + 40))
    built = game.call("fv_build", text, index, x, y)
    area = built["area"]
    ends = built["ends"]
    externals = built["externals"] if isinstance(built["externals"], list) else []
    def unique(spots):
        seen, kept = set(), []
        for spot in spots if isinstance(spots, list) else []:
            key = (round(spot["x"], 1), round(spot["y"], 1))
            if key not in seen:
                seen.add(key)
                kept.append(spot)
        return kept
    inputs = unique(ends["inputs"])
    box = (area[0][0] - 3, area[0][1] - 3, area[1][0] + 3, area[1][1] + 3)
    # Every open belt end of the model gets a drain: the model takes an open end to hand its items on, so the game does the same.
    first = game.call("flow_report", *box)
    outputs = unique(first.get("open_ends", []))
    taken_spots = {(round(s["x"], 1), round(s["y"], 1)) for s in inputs}
    outputs = [s for s in outputs if (round(s["x"], 1), round(s["y"], 1)) not in taken_spots]
    if not inputs or not outputs:
        return {"label": label, "skipped": f"{len(inputs)} inputs, {len(outputs)} outputs found"}
    pool = externals or ["iron-plate", "copper-plate"]
    failed = []
    def put(*args):
        try:
            game.call("supply_make", *args)
        except Exception:
            near = game.run("local r = {} for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{position = {%s, %s}, radius = 1.2}) do "
                            "r[#r + 1] = e.name .. '@' .. e.position.x .. ',' .. e.position.y end rcon.print(table.concat(r, ' '))" % args[:2])
            failed.append([args[0], args[1], near[:200]])
    for number, spot in enumerate(inputs):
        left = [pool[(2 * number) % len(pool)]]
        right = [pool[(2 * number + 1) % len(pool)]] if len(pool) > 1 else []
        put(spot["x"], spot["y"], DIRECTIONS[spot["direction"]], left, right, 0, 0)
    for spot in outputs:
        put(spot["x"], spot["y"], DIRECTIONS[spot["direction"]], [], [], 0, 0)
    game.run("game.speed = 8")
    for _ in range(WARM // 600):
        game.call("fv_fuel", *box)
        game.wait_ticks(600)
    model = game.call("flow_report", *box)
    if "error" in model:
        return {"label": label, "skipped": "model: " + model["error"]}
    for spot in outputs:
        game.call("supply_removed", spot["x"], spot["y"], True)
    for spot in inputs:
        game.call("supply_emitted", spot["x"], spot["y"], True)
    before = {(m["x"], m["y"]): (m["finished"], m["stock"]) for m in game.call("fv_machines", *box)}
    start = int(game.run("rcon.print(game.tick)"))
    for _ in range(MEASURE // 600):
        game.call("fv_fuel", *box)
        game.wait_ticks(600)
    seconds = (int(game.run("rcon.print(game.tick)")) - start) / 60
    machines_now = game.call("fv_machines", *box)
    result = {"label": label, "inputs": len(inputs), "outputs": len(outputs), "externals": externals, "powered": built["powered"],
              "ghosts": built["ghosts"], "placing_failed": failed, "notes": model["notes"], "lost": model.get("lost"), "approximate": model.get("approximate"), "iterations": model.get("iterations"), "machines": [], "drains": []}
    predicted = {(round(m["x"], 1), round(m["y"], 1)): m for m in model["machines"]}
    for machine in machines_now:
        spot = (round(machine["x"], 1), round(machine["y"], 1))
        was = before.get((machine["x"], machine["y"]), (0, 0))
        # crafts that went somewhere: those done, less those that stayed in the machine
        made = (machine["finished"] - was[0] - (machine["stock"] - was[1])) / seconds
        expected = predicted.get(spot)
        result["machines"].append({"recipe": machine.get("recipe"), "measured": round(made, 3), "model": expected["crafts"] if expected else None,
                                   "status": machine["status"]})
    result["inputs_detail"] = []
    for spot in inputs:
        emitted = game.call("supply_emitted", spot["x"], spot["y"], False)
        tile = model["tiles"].get(f"{int(spot['x'] // 1)},{int(spot['y'] // 1)}")
        result["inputs_detail"].append({"measured": {lane: {k: round(v / seconds, 2) for k, v in (emitted[lane] if isinstance(emitted[lane], dict) else {}).items()} for lane in ("left", "right")},
                                        "model": {lane: tile[lane]["flow"] if tile and isinstance(tile[lane]["flow"], dict) else {} for lane in ("left", "right")} if tile else None})
    for spot in outputs:
        taken = game.call("supply_removed", spot["x"], spot["y"], False)
        measured = {}
        for lane in ("left", "right"):
            for item, count in (taken[lane] if isinstance(taken[lane], dict) else {}).items():
                measured[item] = measured.get(item, 0) + count / seconds
        tile = model["tiles"].get(f"{int(spot['x'] // 1)},{int(spot['y'] // 1)}")
        expected = {}
        for lane in ("left", "right"):
            for item, rate in (tile[lane]["flow"] if tile and isinstance(tile[lane]["flow"], dict) else {}).items():
                expected[item] = expected.get(item, 0) + rate
        result["drains"].append({"measured": {k: round(v, 2) for k, v in measured.items()}, "model": expected})
    return result


def errors(result):
    """The worst relative error of the model, by recipe (crafts a second) and by item at the exits, ignoring figures under 0.05 a second."""
    worst, where = 0.0, ""
    recipes, items = {}, {}
    for machine in result["machines"]:
        entry = recipes.setdefault(machine["recipe"], [0.0, 0.0])
        entry[0] += machine["model"] or 0
        entry[1] += machine["measured"]
    for drain in result["drains"]:
        for item, rate in drain["measured"].items():
            items.setdefault(item, [0.0, 0.0])[1] += rate
        for item, rate in drain["model"].items():
            items.setdefault(item, [0.0, 0.0])[0] += rate
    for label, table in (("recipe", recipes), ("item", items)):
        for name, (model, measured) in table.items():
            if max(model, measured) < 0.05:
                continue
            error = abs(model - measured) / max(model, measured)
            if error > worst:
                worst, where = error, f"{label} {name}"
    return worst, where


def summarise(result):
    if "skipped" in result:
        return f"{result['label'][:60]:60s} skipped: {result['skipped'][:150]}"
    machine_measured = sum(m["measured"] for m in result["machines"])
    machine_model = sum(m["model"] or 0 for m in result["machines"])
    drain_measured = sum(sum(d["measured"].values()) for d in result["drains"])
    drain_model = sum(sum(d["model"].values()) for d in result["drains"])
    worst, where = errors(result)
    return (f"{result['label'][:60]:60s} crafts {machine_model:7.2f}/{machine_measured:7.2f}   outputs {drain_model:7.2f}/{drain_measured:7.2f}   "
            f"worst {worst * 100:4.0f}% ({where})")


def main() -> int:
    argv = sys.argv[1:]
    limit = int(argv[argv.index("--limit") + 1]) if "--limit" in argv else 12
    only = [a for a in (argv[argv.index("--only") + 1:] if "--only" in argv else []) if not a.startswith("--")]
    match = argv[argv.index("--match") + 1] if "--match" in argv else None
    index = json.loads((SOURCE / "index.json").read_text())
    rcon = t.start_server()
    game = t.Game(rcon)
    lines, slot = [], 0
    try:
        pt.start_client()
        pt.wait_for_player(game)
        for key, meta in index.items():
            if only and key not in only:
                continue
            if slot >= limit:
                break
            text = (SOURCE / f"{key}.txt").read_text()
            try:
                listed = game.call("fv_list", text)
            except Exception as error:  # a string the game cannot read
                print("cannot read", key, error)
                continue
            for entry in listed if isinstance(listed, list) else []:
                if slot >= limit:
                    break
                if not usable(entry):
                    continue
                label = f"{meta['title']} / {entry.get('label') or entry['index']}"
                if match and match not in label:
                    continue
                try:
                    result = validate(game, text, entry["index"], label, slot)
                except Exception as error:
                    result = {"label": label, "skipped": f"failed: {error}"}
                slot += 1
                line = summarise(result)
                print(line, flush=True)
                lines.append(line)
                lines.append("    " + json.dumps(result)[:9000])
    finally:
        rcon.close()
        t.stop_server()
        subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    REPORT.write_text("\n".join(lines))
    print(f"\nreport in {REPORT}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
