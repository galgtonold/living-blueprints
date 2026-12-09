"""Compares the item flow model with the game on real blueprints: each blueprint from .itest/flow_blueprints (see flow_fetch_blueprints.py)
is built in a test game, fed by supplies at its belt inputs and drained at its outputs, run for a while, and what the model says (what arrives
at each output, how often each machine crafts) is held against what was measured.

Usage: python tools/flow/flow_validation.py [--limit N] [--only KEY ...] [--models] [--from N]
Writes .itest/flow_validation.txt.
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import hashlib
import json
import os
import pathlib
import sys

os.environ.setdefault("LB_INSTANCE", "t")  # its own game, never the sample game
os.environ.setdefault("LB_HEADLESS", "1")  # (no player needed: the server alone, without a client that runs every tick a second time)

import integration_test as t  # noqa: E402
import lab_session  # noqa: E402
import player_test as pt  # noqa: E402

ROOT = _paths.ROOT
# (FLOW_SOURCE=py_blueprints: the Pyanodon designs, to be run in the Pyanodon instance, LB_INSTANCE=p)
SOURCE = ROOT / ".itest" / os.environ.get("FLOW_SOURCE", "flow_blueprints")
REPORT = ROOT / ".itest" / ("flow_validation.txt" if os.environ.get("FLOW_SOURCE", "flow_blueprints") == "flow_blueprints" else "flow_validation_" + os.environ["FLOW_SOURCE"] + ".txt")
TRUTH = ROOT / ".itest" / ("flow_truth" if SOURCE.name == "flow_blueprints" else "flow_truth_" + SOURCE.name)  # what the game did, kept by set-up: it does not change until the blueprint, the set-up or the game does
WARM, MEASURE = 5400, int(os.environ.get("FLOW_MEASURE", 5400))  # (FLOW_MEASURE: a longer window for designs with probabilistic products, which are noisy over 90 s)
# --long: no pre-filling of blocked machines; instead the game runs for an hour of its own time (a minute or two of ours) before measuring, so buffers
# (chests, furnaces' output) fill as they would in a factory and the game side does not borrow the model's prediction.
LONG, LONG_WARM = False, int(os.environ.get("FLOW_LONG_WARM", 216000))
SPEED = 1000  # (the most the game allows; this machine does about 1800 ticks a second on these designs, 30 times real time)
QUICK = False
MODELS = False   # --models: only the graph and the editor's verdicts (for tools/flow/cause_compare.py), no measuring
# The quick set: balancers, a smelter column, circuit blocks, science blocks, a loop-heavy input end.
QUICK_SET = ["-KjZ17-ZfirKJBYRQT9X", "-KoqgcmWqjJGLf6csjL4", "-Km3O-6daMY2OZru9ipg", "-Kj8bHstSx0LnWi6rqhU", "-KjZIX7kOZQkjNigDi9o",
             "-Kp6eLXuhwCqXBXr0ltW", "-Kk6cdb-zf28mDs51D5-"]
LOAD = 0.0  # 0: inputs as full as the belt takes them; otherwise this share of the belt's lane capacity on each lane
SKIP_WORDS = ["pump", "rail", "train", "locomotive", "wagon", "roboport", "arithmetic", "decider", "selector", "radar",
              "boiler", "steam", "offshore", "centrifuge", "reactor", "rocket", "mining-drill", "power-switch",
              "programmable", "combinator", "turret", "lab", "requester", "provider", "storage-chest", "buffer-chest", "foundry", "recycler", "biochamber"]
EXTRA_EXTERNALS = []  # (set per design from its index entry's "externals", see validate)
DIRECTIONS = {0: "north", 4: "east", 8: "south", 12: "west"}


# Designs that cannot be run as they are: the alien sample block shares one belt between three ingredients that arrive by side-loading from
# two sides (one never reaches the machines) and its machines burn fuel that nothing brings. The jaw crusher design sets its inserter filters by circuit.
EXCLUDED_LABELS = ["Alien Sample 01", "Jaw crusher with filter"]


def usable(info):
    names = info["names"] if isinstance(info["names"], dict) else {}
    if info["count"] < 4 or info["count"] > 700:
        return False
    if any(word in name for name in names for word in SKIP_WORDS):
        return False
    types = info.get("types") if isinstance(info.get("types"), dict) else {}
    return any(("assembling" in name or "furnace" in name or "splitter" in name or types.get(name) in ("assembling-machine", "furnace", "splitter")) for name in names)


def total(flow):
    return sum(flow.values()) if isinstance(flow, dict) else 0


REMEASURE = False


def measure(game, box, inputs, outputs, stuck):
    """Runs the game and reads what it did: crafts that went somewhere for every machine, what every exit took, what every input put on."""
    if stuck:
        game.call("fv_prefill", stuck)
        game.wait_ticks(1800)

    def window():
        for spot in outputs:
            game.call("supply_removed", spot["x"], spot["y"], True)
        for _ in range(MEASURE // 600):
            game.call("fv_fuel", *box)
            game.wait_ticks(600)
        return [sum(sum(v for v in (taken[lane] if isinstance(taken[lane], dict) else {}).values()) for lane in ("left", "right")) / (MEASURE / 60)
                for taken in (game.call("supply_removed", spot["x"], spot["y"], False) for spot in outputs)]
    first_window = [0.0] * len(outputs) if QUICK else window()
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
    machines = []
    for machine in game.call("fv_machines", *box):
        was = before.get((machine["x"], machine["y"]), (0, 0))
        # crafts that went somewhere: those done, less those that stayed in the machine
        machines.append({"x": machine["x"], "y": machine["y"], "recipe": machine.get("recipe"), "status": machine["status"],
                         "made": (machine["finished"] - was[0] - (machine["stock"] - was[1])) / seconds})
    return {"seconds": seconds, "first_window": first_window, "machines": machines,
            "inputs": [game.call("supply_emitted", spot["x"], spot["y"], False) for spot in inputs],
            "drains": [game.call("supply_removed", spot["x"], spot["y"], False) for spot in outputs]}


def set_up(game, text, index, x, y):
    """Builds design `index` of a blueprint string at (x, y) as the validation runs it: a supply at every input (what the machines after it
    take from outside, else plates or ore), a drain at every exit, fluids, power, the game at full speed. Gives {built, box, inputs, outputs,
    externals, setup, failed}, or {skipped: why} when it has no input or no exit."""
    game.run("game.surfaces.nauvis.request_to_generate_chunks({x=%s, y=%s}, 6) game.surfaces.nauvis.force_generate_chunk_requests()" % (x + 40, y + 40))
    built = game.call("fv_build", text, index, x, y)
    game.wait_ticks(2)  # (the belts and inserters find their neighbours)
    fed = feed(game, built["area"], built["externals"] if isinstance(built["externals"], list) else [], built.get("counts", {}))
    if "skipped" not in fed:
        game.run("game.speed = %d" % SPEED)
        # (what no pole of the design reaches gets one: the model counts every machine as powered)
        game.wait_ticks(120)
        for _ in range(3):
            if not game.call("fv_power_gaps", *fed["box"]).get("added"):
                break
            game.wait_ticks(60)
    return dict(fed, built=built)


def feed(game, area, externals, counts):
    """What stands in `area` fed as the validation runs it: a supply at every input (what the machines after it take from outside, else plates or
    ore), a drain at every exit, fluids. Gives {box, inputs, outputs, externals, setup, failed}, or {skipped: why} when it has no input or no exit.
    (also tools/media/showcase.py, for the placements of its factory)"""
    ends = game.call("fv_ends", area[0][0], area[0][1], area[1][0], area[1][1])
    # (items the design's index entry says come from outside too, though a machine of it makes them: the grade 1 ore of tools/flow/loop_validation.py,
    # which its machines also give back)
    externals = externals + [item for item in EXTRA_EXTERNALS if item not in externals]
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
    # A drain (what Wire up places) at every exit the game's own finder sees: a belt or splitter output with nothing in the way that no inserter
    # takes from. Any other belt end is a dead end, in the game and in the model.
    outputs = unique(ends["outputs"])
    taken_spots = {(round(s["x"], 1), round(s["y"], 1)) for s in inputs}
    outputs = [s for s in outputs if (round(s["x"], 1), round(s["y"], 1)) not in taken_spots]
    if not inputs or not outputs:
        return {"skipped": f"{len(inputs)} inputs, {len(outputs)} outputs found"}
    # Smelting designs take ore (their furnaces have no recipe until something is put in them); everything else gets plates.
    smelting = any("furnace" in name for name in counts)
    pool = externals or (["iron-ore", "copper-ore"] if smelting else ["iron-plate", "copper-plate"])
    failed = []
    setup = []

    def put(*args):
        setup.append(list(args))
        try:
            game.call("supply_make", *args)
        except Exception:
            near = game.run("local r = {} for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{position = {%s, %s}, radius = 1.2}) do "
                            "r[#r + 1] = e.name .. '@' .. e.position.x .. ',' .. e.position.y end rcon.print(table.concat(r, ' '))" % args[:2])
            failed.append([args[0], args[1], near[:200]])
    wanted = game.call("fv_needs", *box, inputs) if inputs else []
    for number, spot in enumerate(inputs):
        # what the machines downstream of this input take (of what no machine in the design makes), items beyond two share the lanes
        needs = [item for item in (wanted[number] if number < len(wanted) and isinstance(wanted[number], list) else []) if item in externals]
        if needs:
            # (more than two: items take turns on a lane, as on a sushi belt)
            left = needs[0::2]
            right = needs[1::2]
            if os.environ.get("FV_BOTH_LANES") and len(needs) == 1:
                right = left  # (the way Wire up supplies one item: on both lanes)
        else:
            left = [pool[(2 * number) % len(pool)]]
            right = [pool[(2 * number + 1) % len(pool)]] if len(pool) > 1 else []
        rate = round(LOAD * spot.get("capacity", 7.5), 3) if LOAD else 0
        put(spot["x"], spot["y"], DIRECTIONS[spot["direction"]], left, right, rate, rate)
    for spot in outputs:
        put(spot["x"], spot["y"], DIRECTIONS[spot["direction"]], [], [], 0, 0)
    # Fluids a machine needs come from an infinity pipe on each open input connection; an open output takes away what is made.
    try:
        game.call("fv_fluids", *box)
    except Exception:
        pass
    return {"box": box, "inputs": inputs, "outputs": outputs, "externals": externals, "setup": setup, "failed": failed}


def validate(game, text, index, label, slot):
    ready = set_up(game, text, index, 700.0 + (slot % 6) * 160, 1400.0 + (slot // 6) * 160)
    if "skipped" in ready:
        return {"label": label, "skipped": ready["skipped"]}
    built, box, inputs, outputs = ready["built"], ready["box"], ready["inputs"], ready["outputs"]
    externals, setup, failed = ready["externals"], ready["setup"], ready["failed"]
    # (a short settle first in either mode: furnaces take their recipe from what arrives, and the model reads it)
    for _ in range(WARM // 600):
        game.call("fv_fuel", *box)
        game.wait_ticks(600)
    model = game.call("flow_report", *box)
    if "error" in model:
        return {"label": label, "skipped": "model: " + model["error"]}
    # Machines the model says cannot get rid of their products are brought to that state at once, rather than left to fill up over minutes
    # (a furnace takes half an hour of game time to fill its output).
    stuck = [[m["x"], m["y"]] for m in model["machines"] if m["crafts"] < 0.01 * max(m["max"], 1e-9) and str(m.get("limited_by", "")).startswith("output")]
    if LONG:
        stuck = []
    version = game.run("rcon.print(script.active_mods['base'])").strip()
    key_text = json.dumps({"bp": hashlib.sha1(text.encode()).hexdigest(), "index": index, "load": LOAD, "setup": setup, "stuck": stuck,
                           "warm": LONG_WARM if LONG else WARM, "measure": MEASURE, "quick": QUICK, "game": version}, sort_keys=True, default=str)
    if os.environ.get("FV_BOTH_LANES"):
        key_text += "both lanes"  # (a measurement of its own: the cached ones keep their keys)
    cache_file = TRUTH / (hashlib.sha1(key_text.encode()).hexdigest() + ".json")
    if MODELS:
        truth = None
    elif cache_file.exists() and not REMEASURE:
        truth = json.loads(cache_file.read_text())
        truth["cached"] = True
    else:
        if LONG:
            for _ in range(LONG_WARM // 600):
                game.call("fv_fuel", *box)
                game.wait_ticks(600)
        truth = measure(game, box, inputs, outputs, stuck)
        TRUTH.mkdir(parents=True, exist_ok=True)
        cache_file.write_text(json.dumps(truth))
    # The graph the model solved, next to what the game did with it, so the solver can be tried on it away from the game (tools/flow/flow_offline.py).
    try:
        game.call("fv_dump", *box)
        dumped = (ROOT / ".itest" / f"data{t.SUFFIX}" / "script-output" / "flow_dump.lua").read_text()
        (TRUTH / (cache_file.stem + ".lua")).write_text(dumped)
        (TRUTH / (cache_file.stem + ".label")).write_text(label)
        # (and what the editor says holds each machine back, for comparing with the cause oracle: tools/flow/cause_compare.py)
        (TRUTH / (cache_file.stem + ".model.json")).write_text(json.dumps(game.call("fv_causes", *box)))
    except Exception:
        pass
    if MODELS:
        return {"label": label, "skipped": "models only: " + cache_file.stem}
    seconds = truth["seconds"]
    machines_now = truth["machines"]
    first_window = truth["first_window"]
    result = {"label": label, "load": LOAD, "inputs": len(inputs), "outputs": len(outputs), "externals": externals, "powered": built["powered"],
              "ghosts": built["ghosts"], "placing_failed": failed, "notes": model["notes"], "lost": model.get("lost"), "approximate": model.get("approximate"), "iterations": model.get("iterations"), "machines": [], "drains": []}
    predicted = {(round(m["x"], 1), round(m["y"], 1)): m for m in model["machines"]}
    for machine in machines_now:
        spot = (round(machine["x"], 1), round(machine["y"], 1))
        made = machine["made"]
        expected = predicted.get(spot)
        result["machines"].append({"recipe": machine.get("recipe"), "measured": round(made, 3), "model": expected["crafts"] if expected else None, "why": expected.get("limited_by") if expected else None,
                                   "status": machine["status"]})
    result["inputs_detail"] = []
    for number, spot in enumerate(inputs):
        emitted = truth["inputs"][number]
        tile = model["tiles"].get(f"{int(spot['x'] // 1)},{int(spot['y'] // 1)}")
        result["inputs_detail"].append({"measured": {lane: {k: round(v / seconds, 2) for k, v in (emitted[lane] if isinstance(emitted[lane], dict) else {}).items()} for lane in ("left", "right")},
                                        "model": {lane: tile[lane]["flow"] if tile and isinstance(tile[lane]["flow"], dict) else {} for lane in ("left", "right")} if tile else None})
    for number, spot in enumerate(outputs):
        taken = truth["drains"][number]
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
    result["cached"] = bool(truth.get("cached"))
    result["drift"] = round(max([abs(a - sum(d["measured"].values())) for a, d in zip(first_window, result["drains"])] or [0]), 2)
    return result


def errors(result):
    """The worst errors of the model: for any one exit and item, for any one machine, and for the sum over a recipe. Each as the difference over
    the larger figure, with a floor so that noise on tiny figures does not count (1 item a second for exits, 0.05 crafts for machines)."""
    exit_worst, exit_where = 0.0, ""
    for number, drain in enumerate(result["drains"]):
        for item in set(drain["measured"]) | set(drain["model"]):
            measured, model = drain["measured"].get(item, 0.0), drain["model"].get(item, 0.0)
            error = abs(model - measured) / max(measured, model, 1.0)
            if error > exit_worst:
                exit_worst, exit_where = error, f"exit {number + 1} {item}"
    machine_worst, machine_where = 0.0, ""
    recipes = {}
    for number, machine in enumerate(result["machines"]):
        measured, model = machine["measured"], machine["model"] or 0
        error = abs(model - measured) / max(measured, model, 0.05)
        if error > machine_worst:
            machine_worst, machine_where = error, f"machine {number + 1} {machine.get('recipe')}"
        entry = recipes.setdefault(machine.get("recipe"), [0.0, 0.0])
        entry[0] += model
        entry[1] += measured
    recipe_worst = max([abs(m - c) / max(m, c, 0.05) for m, c in recipes.values()] or [0])
    return exit_worst, exit_where, machine_worst, machine_where, recipe_worst


def summarise(result):
    if "skipped" in result:
        return f"{result['label'][:60]:60s} skipped: {result['skipped'][:150]}"
    exit_worst, exit_where, machine_worst, machine_where, recipe_worst = errors(result)
    approx = " ~" if result.get("approximate") else ""
    ran = sum(1 for m in result["machines"] if m["measured"] > 0.05)
    approx += f"  [{ran}/{len(result['machines'])} machines running]" + ("  IDLE" if result["machines"] and not ran else "")
    if result.get("drift", 0) > 0.05 * max(1.0, sum(sum(d["measured"].values()) for d in result["drains"])):
        approx += "  UNSTEADY"
    return (f"{result['label'][:56]:56s} load {result['load'] or 'full':>5}  worst exit {exit_worst * 100:3.0f}% ({exit_where[:24]})  "
            f"worst machine {machine_worst * 100:3.0f}% ({machine_where[:22]})  recipes {recipe_worst * 100:3.0f}%  drift {result['drift']}{approx}")


def rejoin(game) -> None:
    """The test client joined again when it has left: with no one joined the server pauses, and every wait runs into its time limit."""
    if lab_session.WITH_CLIENT and game.run("rcon.print(tostring(#game.connected_players))").strip() == "0":
        print("(the test client has left the game; joining it again)", flush=True)
        game.run("game.speed = 1")
        pt.start_client()
        pt.wait_for_player(game)


def main() -> int:
    argv = sys.argv[1:]
    limit = int(argv[argv.index("--limit") + 1]) if "--limit" in argv else 12
    only = []
    if "--only" in argv:
        for value in argv[argv.index("--only") + 1:]:
            if value.startswith("--") and not value.startswith("---") and value in ("--match", "--load", "--limit"):
                break
            only.append(value)
    match = argv[argv.index("--match") + 1] if "--match" in argv else None
    # (--from N: the first N designs passed over, as a run cut short left them done; designs come in the same order every time)
    start_at = int(argv[argv.index("--from") + 1]) if "--from" in argv else 0
    global LOAD, WARM, MEASURE, QUICK, REMEASURE, LONG, MODELS
    MODELS = "--models" in argv
    LONG = "--long" in argv
    REMEASURE = "--remeasure" in argv
    LOAD = float(argv[argv.index("--load") + 1]) if "--load" in argv else 0.0
    QUICK = "--quick" in argv
    if QUICK:
        # About ten minutes: a handful of designs that cover the rules, a shorter settle, one window, faster.
        WARM, MEASURE = 3000, 2400
        if not only:
            only = list(QUICK_SET)
        limit = min(limit, 12)
    index = json.loads((SOURCE / "index.json").read_text())
    game = lab_session.open_game()
    lines, slot = [], 0
    try:
        for key, meta in index.items():
            if only and key not in only:
                continue
            if slot >= limit:
                break
            text = (SOURCE / f"{key}.txt").read_text()
            global EXTRA_EXTERNALS
            EXTRA_EXTERNALS = list(meta.get("externals") or [])
            try:
                listed = game.call("fv_list", text)
            except Exception as error:  # a string the game cannot read
                print("cannot read", key, error)
                continue
            taken_here = 0
            for entry in listed if isinstance(listed, list) else []:
                if slot >= limit:
                    break
                if not usable(entry):
                    continue
                if QUICK and taken_here >= (3 if key == "-KjZ17-ZfirKJBYRQT9X" else 1):
                    break  # (a few of the balancers, one design of each of the others)
                taken_here += 1
                label = f"{meta['title']} / {entry.get('label') or entry['index']}"
                if match and match not in label:
                    continue
                if any(word in label for word in EXCLUDED_LABELS):
                    continue
                if slot < start_at:
                    slot += 1
                    continue
                # (the designs checked before are taken down: they would only cost the game time)
                game.run("for _, e in pairs(game.surfaces.nauvis.find_entities_filtered({ area = { { 550, 1250 }, { %d, %d } } })) do "
                         "if e.valid and e.type ~= 'character' then e.destroy() end end" % (700 + 6 * 160 + 400, 1400 + (slot // 6 + 2) * 160 + 400))
                rejoin(game)
                try:
                    result = validate(game, text, entry["index"], label, slot)
                except t.ClientLost:
                    # (the client was too slow for the game's speed and the server sent it away: joined again, the design checked again)
                    rejoin(game)
                    try:
                        result = validate(game, text, entry["index"], label, slot)
                    except Exception as error:
                        result = {"label": label, "skipped": f"failed: {error}"}
                except Exception as error:
                    result = {"label": label, "skipped": f"failed: {error}"}
                slot += 1
                line = summarise(result)
                print(line, flush=True)
                lines.append(line)
                lines.append("    " + json.dumps(result))
    finally:
        lab_session.release(game)
    if MODELS:  # (the measured report stays as it was)
        return 0
    REPORT.write_text("\n".join(lines))
    print(f"\nreport in {REPORT}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
