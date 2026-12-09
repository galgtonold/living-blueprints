"""How long the mod holds a tick up with very large blueprints.

A blueprint from .itest/py_blueprints (or the one named) is tiled into a design of about N parts, imported, opened in the editing area, left to
run for a while and closed. Every handler of the mod is timed (runtime/base/perf.lua) and the worst times are printed: the aim is that none takes
more than a few milliseconds, so that the game keeps its UPS.

Usage: LB_INSTANCE=p FLOW_SOURCE=py_blueprints python tools/tests/perf_large.py [--parts N] [--bp KEY] [--wait TICKS]
       (instance p runs the Pyanodon mods without a client; the default instance t has the vanilla game and a client)
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import base64
import collections
import json
import os
import pathlib
import re
import sys
import time
import zlib

import os as _os
_os.environ.setdefault("LB_INSTANCE", "t")  # its own game, never the sample game
import integration_test as t
import player_test as pt

PIECE = 3000
WITH_CLIENT = os.environ.get("LB_INSTANCE", "") != "p" and os.environ.get("LB_HEADLESS") != "1"  # (LB_HEADLESS=1: the server alone)


def decode(text: str):
    return json.loads(zlib.decompress(base64.b64decode(text.strip()[1:])))


def encode(data) -> str:
    return "0" + base64.b64encode(zlib.compress(json.dumps(data, separators=(",", ":")).encode(), 9)).decode()


def blueprints_of(data):
    """Every plain blueprint inside a blueprint or a book (books nest)."""
    if "blueprint" in data:
        yield data["blueprint"]
    for entry in (data.get("blueprint_book") or {}).get("blueprints", []):
        yield from blueprints_of(entry)


def tiled(blueprint, parts: int):
    """A blueprint of about `parts` entities made of copies of `blueprint` side by side in a square."""
    entities = blueprint["entities"]
    xs = [e["position"]["x"] for e in entities]
    ys = [e["position"]["y"] for e in entities]
    width, height = max(xs) - min(xs) + 4, max(ys) - min(ys) + 4
    copies = max(1, round(parts / len(entities)))
    columns = max(1, int(copies ** 0.5))
    out = []
    for copy in range(copies):
        dx, dy = (copy % columns) * width, (copy // columns) * height
        base = len(out)
        for entity in entities:
            e = json.loads(json.dumps(entity))
            e["entity_number"] = base + entity["entity_number"]
            e["position"]["x"] += dx
            e["position"]["y"] += dy
            if "neighbours" in e:
                e["neighbours"] = [base + n for n in e["neighbours"]]
            out.append(e)
    wires = []
    for copy in range(copies):
        base = copy * len(entities)
        for a, ca, b, cb in blueprint.get("wires", []):
            wires.append([base + a, ca, base + b, cb])
    big = {key: value for key, value in blueprint.items() if key not in ("entities", "wires", "schedules")}
    big["entities"] = out
    big["wires"] = wires
    big["label"] = f"Perf {len(out)}"
    return {"blueprint": big}, len(out)


def pick(folder: pathlib.Path, key):
    """The blueprint to tile: one of about 150 parts (a block of machines with belts and inserters)."""
    best = None
    for path in sorted(folder.glob("*.txt")):
        if key and path.stem != key:
            continue
        try:
            data = decode(path.read_text())
        except Exception:
            continue
        for blueprint in blueprints_of(data):
            n = len(blueprint.get("entities", []))
            if n >= 40 and (best is None or abs(n - 150) < abs(len(best["entities"]) - 150)):
                best = blueprint
    return best


def log_times(log_path: pathlib.Path, since: int):
    """name -> list of milliseconds, from the 'perf' lines of the game's log after byte offset `since`."""
    times = collections.defaultdict(list)
    with open(log_path, "r", errors="ignore") as handle:
        handle.seek(since)
        for line in handle:
            match = re.search(r"living-blueprints: (?:perf )?(.+?):? Duration: ([0-9.]+)ms", line)
            if match:
                times[match.group(1)].append(float(match.group(2)))
    return times


def report(title: str, times) -> float:
    worst = 0.0
    print(f"\n{title}")
    rows = sorted(times.items(), key=lambda kv: -max(kv[1]))
    for name, values in rows[:14]:
        values = sorted(values)
        print(f"  {name:<42} max {values[-1]:9.1f} ms   p99 {values[int(len(values) * 0.99) - 1] if len(values) > 1 else values[0]:8.2f}   total {sum(values):9.1f}   n {len(values)}")
        worst = max(worst, values[-1])
    return worst


def main() -> int:
    argv = sys.argv[1:]
    parts = int(argv[argv.index("--parts") + 1]) if "--parts" in argv else 5000
    key = argv[argv.index("--bp") + 1] if "--bp" in argv else None
    wait = int(argv[argv.index("--wait") + 1]) if "--wait" in argv else 1800
    source = t.ITEST / os.environ.get("FLOW_SOURCE", "py_blueprints" if not WITH_CLIENT else "flow_blueprints")
    blueprint = pick(source, key)
    data, count = tiled(blueprint, parts)
    text = encode(data)
    print(f"design of {count} parts from a blueprint of {len(blueprint['entities'])} ({len(text)} characters)")
    rcon = t.start_server()
    game = t.Game(rcon)
    log_path = t.ITEST / f"data{t.SUFFIX}" / "factorio-current.log"
    try:
        if WITH_CLIENT:
            pt.start_client()
            pt.wait_for_player(game)
        if WITH_CLIENT:
            game.call("ensure_character")
        game.call("perf_enable", True)
        game.call("flow_set_max_belts", 20000)
        mark = log_path.stat().st_size
        began = time.time()
        for start in range(0, len(text), PIECE):
            game.call("corpus_append", text[start:start + PIECE], start == 0)
        begun = game.call("corpus_begin")
        print(f"import: {time.time() - began:.1f} s", {k: v for k, v in begun.items() if k != "designs"})
        design = begun["designs"][0]
        time.sleep(1)
        report("importing", log_times(log_path, mark))
        mark = log_path.stat().st_size
        began = time.time()
        opened = game.call("perf_open", design["id"])
        print(f"open: {time.time() - began:.1f} s", opened)
        game.wait_ticks(wait)
        worst_open = report("opening and then idling", log_times(log_path, mark))
        print("flow state:", game.call("flow_debug"))
        mark = log_path.stat().st_size
        began = time.time()
        wired = game.call("perf_wire")
        print(f"wire up: {time.time() - began:.1f} s", {k: wired.get(k) for k in ("inputs", "outputs", "error")})
        game.wait_ticks(wait // 2)
        worst_wire = report("wiring up and then idling", log_times(log_path, mark))
        mark = log_path.stat().st_size
        began = time.time()
        game.call("perf_copy")
        print(f"copy (Ctrl+C of everything): {time.time() - began:.1f} s")
        time.sleep(1)
        report("copying", log_times(log_path, mark))
        mark = log_path.stat().st_size
        began = time.time()
        committed = game.call("perf_commit")
        print(f"commit: {time.time() - began:.1f} s", committed)
        game.wait_ticks(60)
        worst_commit = report("committing", log_times(log_path, mark))
        mark = log_path.stat().st_size
        began = time.time()
        placed = game.call("perf_place", design["id"], 3000.5, 3000.5)
        print(f"place in the world (sync twice): {time.time() - began:.1f} s", placed)
        game.wait_ticks(wait // 2)
        worst_place = report("placing in the world and then idling", log_times(log_path, mark))
        mark = log_path.stat().st_size
        began = time.time()
        game.call("perf_close")
        print(f"close: {time.time() - began:.1f} s")
        game.wait_ticks(120)
        worst_close = max(worst_commit, worst_place, report("closing", log_times(log_path, mark)))
        print(f"\nworst single time: {max(worst_open, worst_wire, worst_close):.1f} ms")
    finally:
        rcon.close()
        t.stop_server()
        if WITH_CLIENT:
            pt.stop_old_clients()
    return 0


if __name__ == "__main__":
    sys.exit(main())
