"""Holds the spoil figures against the game over a long run: Gleba blueprints from the internet (.itest/spoil_blueprints, see
spoil_fetch_blueprints.py) and the scenarios of tools/fixtures/spoil (made here for cases the figures may get wrong) are each built in the
test game with Gleba's air pressure, fed fresh at their inputs and drained at their exits as tools/flow/flow_validation.py does, each biochamber
given a few nutrients once (as a player starts a loop), run for an hour of game time so everything that spoils has spoiled as it goes on
doing, then measured over a long window: what each machine makes, what each exit takes, and how many eggs hatch, against the figures.

Usage: python tools/flow/spoil_validation.py [--only KEY ...] [--match TEXT] [--own] [--internet] [--remeasure] [--limit N]
Writes .itest/spoil_validation.txt; the game's numbers are kept in .itest/spoil_truth (by blueprint and set-up) and measured again only
with --remeasure, so a change to the figures costs only the build and a short settle.
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import hashlib
import json
import os
import pathlib
import sys

os.environ.setdefault("LB_INSTANCE", "t")
os.environ.setdefault("LB_HEADLESS", "1")

import flow_validation as fv  # noqa: E402
import integration_test as t  # noqa: E402
import lab_session  # noqa: E402

ROOT = _paths.ROOT
INTERNET = ROOT / ".itest" / "spoil_blueprints"
OWN = ROOT / "tools" / "fixtures" / "spoil"
TRUTH = ROOT / ".itest" / "spoil_truth"
REPORT = ROOT / ".itest" / "spoil_validation.txt"  # (spoil_validation_own.txt with --own)
WARM = int(os.environ.get("SPOIL_WARM", 216000))       # an hour of game time before measuring
# An hour measured: a whole number of the lives of all of Gleba's items (eggs 15 minutes, nutrients 5, jelly 4, mash 3, bacteria 1). What
# spoils as it stands spoils in clumps (a belt's eggs age together, a full chest's stacks hatch one after another within minutes, then none for
# ten): a window of twenty minutes caught one clump or two, 18 % and 37 % off the average.
MEASURE = int(os.environ.get("SPOIL_MEASURE", 216000))
SETTLE = 5400                                           # (a cached run: furnaces take their recipe, the figures are read)
POLL = 300
# (nutrients put in each biochamber's fuel at the start: as many as an inserter keeps there. With 20, a chamber that feeds its own fuel back
# burnt them for minutes while its fuel inserter waited with one in its hand, which spoiled there: the inserter stood with spoilage for good
# and the loop died, which is how it starts, not how it runs)
FUEL_PRIME = int(os.environ.get("SPOIL_FUEL_PRIME", 5))
SKIP_WORDS = ["agricultural-tower", "captive", "spawner", "heating-tower", "rail", "train", "locomotive", "wagon", "roboport", "combinator",
              "decider", "arithmetic", "selector", "rocket-silo", "lab", "requester", "provider", "storage-chest", "buffer-chest", "recycler",
              "turret", "mining-drill", "boiler", "reactor", "pump", "programmable", "power-switch", "cargo", "space-platform"]
GLEBA_ITEMS = ["biochamber", "yumako", "jellynut", "bioflux", "nutrients", "pentapod", "bacteria", "spoilage", "agricultural"]

# Counts and takes away what hatched (the pentapods of eggs) around the box: they are counted once by their unit number. Enemies do not attack
# the player's force meanwhile (cease fire both ways).
HATCH_LUA = ("local s = game.surfaces.nauvis local seen = storage.sv_seen or {} storage.sv_seen = seen local n = 0 "
             "for _, e in pairs(s.find_entities_filtered{area = {{%s, %s}, {%s, %s}}, name = 'big-wriggler-pentapod-premature'}) do "
             "if e.valid and e.unit_number and not seen[e.unit_number] then seen[e.unit_number] = true n = n + 1 end e.destroy() end "
             "storage.sv_hatched = (storage.sv_hatched or 0) + n rcon.print(tostring(storage.sv_hatched))")


def usable(entry):
    names = entry["names"] if isinstance(entry["names"], dict) else {}
    if entry["count"] < 3 or entry["count"] > 900:
        return False
    if "lb-supply" in names:
        return True  # (a scenario of our own: its supplies say what it is about, a chest of mash with no biochamber too)
    if any(word in name for name in names for word in SKIP_WORDS):
        return False
    return "biochamber" in names or any(word in name for name in names for word in GLEBA_ITEMS)


def gleba(game, on):
    """(also: the connection waits up to ten minutes for an answer, a large design's figures take minutes in one call)
    Gleba's air pressure on the test world, so bacteria, eggs and the biochamber may be made there; enemies at peace with the player."""
    game.rcon.sock.settimeout(600)
    game.run("game.surfaces.nauvis.set_property('pressure', %d) game.forces.enemy.set_cease_fire('player', %s) "
             "game.forces.player.set_cease_fire('enemy', %s) game.forces.enemy.set_friend('player', %s)"
             % (2000 if on else 1000, str(on).lower(), str(on).lower(), str(on).lower()))


def prime(game, box):
    """A few nutrients in every biochamber (FUEL_PRIME), once: what a player puts in to start a loop. A chamber nothing feeds has burnt them long before
    the measuring starts."""
    game.run("for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{area = {{%s, %s}, {%s, %s}}, name = 'biochamber'}) do "
             "local f = e.get_fuel_inventory() if f then f.insert{name = 'nutrients', count = %d} end end "
             # (and every machine two crafts of its ingredients: a loop that needs one of its own products to start, eggs or bacteria, starts)
             "for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{area = {{%s, %s}, {%s, %s}}, type = 'assembling-machine'}) do "
             "local r = e.get_recipe() if r then for _, i in pairs(r.ingredients) do if i.type == 'item' then "
             "pcall(function() e.get_inventory(defines.inventory.crafter_input).insert{name = i.name, count = i.amount * 2} end) end end end end"
             % (box + (FUEL_PRIME,) + box))


def hatched(game, box):
    x1, y1, x2, y2 = box
    return int(game.run(HATCH_LUA % (x1 - 40, y1 - 40, x2 + 40, y2 + 40)).strip() or 0)


def run_for(game, box, ticks, poll=POLL):
    for _ in range(max(1, ticks // poll)):
        game.wait_ticks(poll)
        hatched(game, box)


def measure(game, box, inputs, outputs):
    run_for(game, box, WARM, 3600)  # (what hatches while it warms up is only taken away)
    for spot in outputs:
        game.call("supply_removed", spot["x"], spot["y"], True)
    for spot in inputs:
        game.call("supply_emitted", spot["x"], spot["y"], True)
    before = {(m["x"], m["y"]): (m["finished"], m["stock"]) for m in game.call("fv_machines", *box)}
    hatched_before = hatched(game, box)
    start = int(game.run("rcon.print(game.tick)"))
    run_for(game, box, MEASURE)
    seconds = (int(game.run("rcon.print(game.tick)")) - start) / 60
    machines = []
    for machine in game.call("fv_machines", *box):
        was = before.get((machine["x"], machine["y"]), (0, 0))
        machines.append({"x": machine["x"], "y": machine["y"], "recipe": machine.get("recipe"), "status": machine["status"],
                         # (the game counts the crafts productivity gives too, the figures only those that take ingredients; the stock is in those)
                         "made": ((machine["finished"] - was[0]) / (1 + (machine.get("bonus") or 0)) - (machine["stock"] - was[1])) / seconds})
    return {"base_crafts": True, "seconds": seconds, "machines": machines, "hatched": (hatched(game, box) - hatched_before) / seconds,
            "inputs": [game.call("supply_emitted", spot["x"], spot["y"], False) for spot in inputs],
            "drains": [game.call("supply_removed", spot["x"], spot["y"], False) for spot in outputs]}


def own_set_up(game, text, index, x, y):
    """A scenario that brings its supplies (fed as they are set in it: items, rate, freshness) and drains: built as it is, with power."""
    game.run("game.surfaces.nauvis.request_to_generate_chunks({x=%s, y=%s}, 6) game.surfaces.nauvis.force_generate_chunk_requests()" % (x + 40, y + 40))
    built = game.call("fv_build", text, index, x, y)
    game.wait_ticks(2)
    area = built["area"]
    box = (area[0][0] - 3, area[0][1] - 3, area[1][0] + 3, area[1][1] + 3)
    supplies = game.call("fv_supplies", *box)
    supplies = supplies if isinstance(supplies, list) else []
    game.run("game.speed = %d" % fv.SPEED)
    game.wait_ticks(120)
    for _ in range(3):
        if not game.call("fv_power_gaps", *box).get("added"):
            break
        game.wait_ticks(60)
    return {"box": box, "built": built, "failed": [], "setup": supplies,
            "inputs": [s for s in supplies if s.get("items")], "outputs": [s for s in supplies if not s.get("items")]}


def validate(game, text, index, label, slot, remeasure, own=False):
    x, y = 700.0 + (slot % 6) * 200, 1400.0 + (slot // 6) * 200
    game.run("storage.sv_seen = {} storage.sv_hatched = 0")
    ready = own_set_up(game, text, index, x, y) if own else fv.set_up(game, text, index, x, y)
    if "skipped" in ready:
        return {"label": label, "skipped": ready["skipped"]}
    box, inputs, outputs = ready["box"], ready["inputs"], ready["outputs"]
    prime(game, box)
    run_for(game, box, SETTLE)
    version = game.run("rcon.print(script.active_mods['base'])").strip()
    key = hashlib.sha1(json.dumps({"bp": hashlib.sha1(text.encode()).hexdigest(), "index": index, "setup": ready["setup"], "warm": WARM,
                                   "measure": MEASURE, "game": version, "primed": 2, "fuel": FUEL_PRIME}, sort_keys=True).encode()).hexdigest()
    cache = TRUTH / (key + ".json")
    if cache.exists() and not remeasure:
        truth = json.loads(cache.read_text())
        if not truth.get("base_crafts"):
            # (measured before the crafts productivity gives were taken out: taken out now, by the machines' productivity as built; the
            # stock, a few crafts at most over twenty minutes, is left as it was)
            bonus = {(m["x"], m["y"]): m.get("bonus") or 0 for m in game.call("fv_machines", *box)}
            for machine in truth["machines"]:
                machine["made"] = machine["made"] / (1 + bonus.get((machine["x"], machine["y"]), 0))
        model = game.call("flow_report", *box)
    else:
        model = game.call("flow_report", *box)  # (read before the long run too: the same build, settled as for a cached run)
        truth = measure(game, box, inputs, outputs)
        TRUTH.mkdir(parents=True, exist_ok=True)
        cache.write_text(json.dumps(truth))
    if "error" in model:
        return {"label": label, "skipped": "model: " + model["error"]}
    try:
        game.call("fv_dump", *box)
        dumped = (ROOT / ".itest" / f"data{t.SUFFIX}" / "script-output" / "flow_dump.lua").read_text()
        (TRUTH / (key + ".lua")).write_text(dumped)
        (TRUTH / (key + ".label")).write_text(label)
    except Exception:
        pass
    seconds = truth["seconds"]
    result = {"label": label, "key": key, "circuit": circuit_gated(text, index), "inputs": len(inputs), "outputs": len(outputs), "failed": ready["failed"],
              "notes": model.get("notes"), "machines": [], "drains": [], "spoiling": model.get("spoiling"),
              "hatched": {"measured": round(truth["hatched"], 4),
                          "model": round(sum(s.get("rate") or 0 for s in model.get("spoiling") or [] if s.get("hatches")), 4)}}
    predicted = {(round(m["x"], 1), round(m["y"], 1)): m for m in model["machines"]}
    for machine in truth["machines"]:
        expected = predicted.get((round(machine["x"], 1), round(machine["y"], 1)))
        result["machines"].append({"x": machine["x"], "y": machine["y"], "recipe": machine.get("recipe"), "measured": round(machine["made"], 4),
                                   "model": expected["crafts"] if expected else None,
                                   "why": expected.get("limited_by") if expected else None, "status": machine["status"]})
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
        result["drains"].append({"x": spot["x"], "y": spot["y"], "measured": {k: round(v, 3) for k, v in measured.items()},
                                 "model": {k: round(v, 3) for k, v in expected.items()}})
    return result


def errors(result):
    """The worst error at an exit (by item, floor 0.2 a second), at a machine (floor 0.02 crafts a second) and of the hatching (floor 0.005 a
    second), each as the difference over the larger figure."""
    worst = []
    for number, drain in enumerate(result["drains"]):
        for item in set(drain["measured"]) | set(drain["model"]):
            a, b = drain["measured"].get(item, 0.0), drain["model"].get(item, 0.0)
            worst.append((abs(a - b) / max(a, b, 0.2), f"exit {number + 1} {item} game {a:.3f} figures {b:.3f}"))
    for machine in result["machines"]:
        a, b = machine["measured"], machine["model"] or 0
        worst.append((abs(a - b) / max(a, b, 0.02), f"{machine['recipe']} at {machine['x']},{machine['y']} game {a:.3f} figures {b:.3f}"))
    a, b = result["hatched"]["measured"], result["hatched"]["model"]
    worst.append((abs(a - b) / max(a, b, 0.005), f"hatching game {a:.4f} figures {b:.4f}"))
    worst.sort(reverse=True)
    return worst


def circuit_gated(text, index):
    """How many entities of the design are switched or set by a circuit condition, which the figures do not follow (they depend on what the
    design is wired to where it stands: the belts of the Gleba ore builds run only while the ore chest holds less than 40)."""
    import base64
    import zlib
    try:
        data = json.loads(zlib.decompress(base64.b64decode(text.strip()[1:])))
    except Exception:
        return 0
    found = []

    def walk(obj):
        if "blueprint_book" in obj:
            for child in obj["blueprint_book"].get("blueprints", []):
                walk(child)
        elif "blueprint" in obj:
            found.append(obj["blueprint"])
    walk(data)
    if not 1 <= index <= len(found):
        return 0
    count = 0
    for entity in found[index - 1].get("entities", []):
        behaviour = entity.get("control_behavior") or {}
        if behaviour.get("circuit_enabled") or behaviour.get("circuit_set_filters") or behaviour.get("set_recipe")                 or behaviour.get("circuit_set_stack_size") or behaviour.get("connect_to_logistic_network"):
            count += 1
    return count


def summarise(result):
    if "skipped" in result:
        return f"{result['label'][:70]:70s} skipped: {str(result['skipped'])[:150]}"
    worst = errors(result)
    ran = sum(1 for m in result["machines"] if m["measured"] > 0.005)
    flag = "OK " if worst[0][0] <= 0.10 else ("CIR" if result.get("circuit") else "BAD")
    return f"{flag} {result['label'][:66]:66s} worst {worst[0][0] * 100:4.0f}%  {worst[0][1][:90]}  [{ran}/{len(result['machines'])} running]"


def designs(argv):
    """(key, title, text, folder) of the designs asked for: own scenarios first, then the internet's."""
    out = []
    if "--internet" not in argv and OWN.exists():
        for path in sorted(OWN.glob("*.txt")):
            out.append((path.stem, "own: " + path.stem, path.read_text().strip()))
    if "--own" not in argv and (INTERNET / "index.json").exists():
        for key, meta in json.loads((INTERNET / "index.json").read_text()).items():
            out.append((key, meta["title"], (INTERNET / f"{key}.txt").read_text().strip()))
    return out


def main() -> int:
    argv = sys.argv[1:]
    limit = int(argv[argv.index("--limit") + 1]) if "--limit" in argv else 1000
    only = []
    if "--only" in argv:
        for value in argv[argv.index("--only") + 1:]:
            if value.startswith("--") and value in ("--match", "--limit", "--own", "--internet", "--remeasure"):
                break
            only.append(value)
    match = argv[argv.index("--match") + 1] if "--match" in argv else None
    remeasure = "--remeasure" in argv
    game = lab_session.open_game()
    lines, slot = [], 0
    gleba(game, True)
    try:
        for key, title, text in designs(argv):
            if only and key not in only:
                continue
            if slot >= limit:
                break
            try:
                listed = game.call("fv_list", text)
            except Exception as error:
                print("cannot read", key, error)
                lab_session.release(game)
                lab_session.shutdown()
                game = lab_session.open_game()
                gleba(game, True)
                continue
            for entry in listed if isinstance(listed, list) else []:
                if slot >= limit or not usable(entry):
                    continue
                label = f"{title} / {entry.get('label') or entry['index']}"
                if match and match.lower() not in label.lower():
                    continue
                game.run("for _, e in pairs(game.surfaces.nauvis.find_entities_filtered({ area = { { 550, 1250 }, { 2200, %d } } })) do "
                         "if e.valid and e.type ~= 'character' then e.destroy() end end" % (1400 + (slot // 6 + 2) * 200 + 400))
                game.run("game.speed = 1")
                try:
                    result = validate(game, text, entry["index"], label, slot, remeasure, own="lb-supply" in (entry.get("names") or {}))
                except Exception as error:
                    import traceback
                    result = {"label": label, "skipped": f"failed: {error} " + traceback.format_exc().replace(chr(10), " | ")[-600:]}
                    # (a game that stopped answering spoils every call after it: a new one, and on with the next design)
                    lab_session.release(game)
                    lab_session.shutdown()
                    game = lab_session.open_game()
                    gleba(game, True)
                slot += 1
                line = summarise(result)
                print(line, flush=True)
                lines.append(line)
                lines.append("    " + json.dumps(result))
                print(lines[-1], flush=True)
    finally:
        gleba(game, False)
        game.run("game.speed = 1")
        lab_session.release(game)
    (REPORT.with_name("spoil_validation_own.txt") if "--own" in argv else REPORT).write_text("\n".join(lines))
    print(f"\nreport in {REPORT}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
