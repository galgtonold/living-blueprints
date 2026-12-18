"""How the mod scales: a large library, deep nesting, many placements, parameters, the editor, the main window, saving and loading.

Builds, in its own game (instance t, with a client), a library of many designs in a deep folder tree, a design of thousands of parts, a tree of
designs nested several levels deep, a design with a parameter that repeats a child, and many placements in the world. Each action is timed in the
game (what the tick it runs in costs), and between them the game idles while every handler of the mod is timed (runtime/base/perf.lua): what the mod
costs per tick is added up, so a steady loss of UPS shows as the mean and a stutter as the worst ticks.

Usage: python tools/tests/perf_scale.py [--designs N] [--placements N] [--depth N] [--parts N] [--idle TICKS] [--no-save]
Results also go to .itest/perf_scale.json.
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import collections
import json
import os
import re
import sys
import time

os.environ.setdefault("LB_INSTANCE", "t")  # its own game, never the sample game

import integration_test as t  # noqa: E402
import perf_large as pl  # noqa: E402
import player_test as pt  # noqa: E402

LOG = t.ITEST / f"data{t.SUFFIX}" / "factorio-current.log"
RESULTS = {"actions": {}, "idle": {}}


def arg(name, default):
    argv = sys.argv[1:]
    return int(argv[argv.index(name) + 1]) if name in argv else default


def timed(game, label, function, *args):
    """Calls the mod's interface and returns what it gives; prints how long the call held the tick up (measured in the game)."""
    rendered = "".join(", " + t.lua_value(a) for a in args)
    started = time.perf_counter()
    text = game.rcon.command(
        f'/c local p = helpers.create_profiler() local ok, r = pcall(remote.call, "living-blueprints", "{function}"{rendered}) p.stop() '
        f'rcon.print({{"", "TIMED ", p}}) rcon.print(ok and r or ("LUA_ERROR " .. tostring(r)))').strip()
    wall = time.perf_counter() - started
    match = re.search(r"TIMED Duration: ([0-9.]+)ms", text)
    ms = float(match.group(1)) if match else wall * 1000
    body = text.split("\n", 1)[1] if "\n" in text else ""
    if body.startswith("LUA_ERROR"):
        raise RuntimeError(f"{function} failed: {body}")
    RESULTS["actions"].setdefault(label, []).append(ms)
    print(f"  {label:<48} {ms:9.1f} ms")
    try:
        return t.normalise(json.loads(body)) if body else None
    except json.JSONDecodeError:
        return body


def mark():
    return LOG.stat().st_size


def per_tick(since):
    """What the mod's handlers cost in each tick since the log offset: tick -> ms, and name -> list of ms."""
    ticks = collections.defaultdict(float)
    names = collections.defaultdict(list)
    with open(LOG, "r", errors="ignore") as handle:
        handle.seek(since)
        for line in handle:
            found = re.search(r"living-blueprints: perf (.+?) Duration: ([0-9.]+)ms(?: mem [-0-9.]+)?(?: tick (-?\d+))?", line)
            if not found:
                continue
            name, ms, tick = found.group(1), float(found.group(2)), found.group(3)
            names[name].append(ms)
            # (only the handlers the game calls: the pieces measured inside them are in their handler's time already)
            if tick is not None and (name.startswith("event") or name.startswith("every")):
                ticks[int(tick)] += ms
    return ticks, names


def idle(game, label, ticks_to_wait):
    """Lets the game run, then reports the mod's cost per tick: mean, the 99th percentile, the worst, and how many ticks were heavy."""
    since = mark()
    start = int(game.run("rcon.print(game.tick)").strip())
    game.wait_ticks(ticks_to_wait)
    end = int(game.run("rcon.print(game.tick)").strip())
    time.sleep(0.5)
    ticks, names = per_tick(since)
    span = max(1, end - start)
    values = sorted(ticks.values())
    total = sum(values)
    p99 = values[int(len(values) * 0.99) - 1] if len(values) > 1 else (values[0] if values else 0)
    worst = values[-1] if values else 0
    heavy = sum(1 for v in values if v > 4)
    row = {"ticks": span, "mean": total / span, "p99_active": p99, "worst": worst, "over_4ms": heavy,
           "top": sorted(((n, max(v), sum(v)) for n, v in names.items()), key=lambda x: -x[1])[:6]}
    RESULTS["idle"][label] = row
    print(f"  idle {label}: {span} ticks, mean {row['mean']:.3f} ms/tick, worst {worst:.1f} ms, ticks over 4 ms: {heavy}")
    for name, most, sum_ms in row["top"]:
        print(f"      {name:<40} max {most:8.2f}  total {sum_ms:9.1f}")
    return row


def handlers_since(since, label):
    """The worst handler times (an action's work left for the next ticks) since the offset."""
    ticks, names = per_tick(since)
    worst = max(ticks.values()) if ticks else 0
    RESULTS["actions"].setdefault(label + " (following ticks, worst)", []).append(worst)
    print(f"  {label + ' (following ticks, worst)':<48} {worst:9.1f} ms")
    top = sorted(((n, max(v)) for n, v in names.items()), key=lambda x: -x[1])[:4]
    for name, most in top:
        print(f"      {name:<40} max {most:8.2f}")


def library_text(count):
    """A book of about `count` designs made of the flow test blueprints (each 20 to 400 parts), each named apart."""
    sources = []
    for path in sorted((t.ITEST / "flow_blueprints").glob("*.txt")):
        try:
            data = pl.decode(path.read_text())
        except Exception:
            continue
        for blueprint in pl.blueprints_of(data):
            n = len(blueprint.get("entities", []))
            if 20 <= n <= 400:
                sources.append(blueprint)
    book = []
    for index in range(count):
        blueprint = dict(sources[index % len(sources)])
        blueprint["label"] = f"Scale {index:03d}"
        book.append({"index": index, "blueprint": blueprint})
    return pl.encode({"blueprint_book": {"item": "blueprint-book", "label": "Scale", "blueprints": book, "active_index": 0,
                                          "version": 562949956108288}}), sources


def import_text(game, label, text):
    for start in range(0, len(text), pl.PIECE):
        game.call("corpus_append", text[start:start + pl.PIECE], start == 0)
    return timed(game, label, "corpus_begin")


def size_of(blueprint):
    xs = [e["position"]["x"] for e in blueprint["entities"]]
    ys = [e["position"]["y"] for e in blueprint["entities"]]
    return max(xs) - min(xs) + 4, max(ys) - min(ys) + 4


def main() -> int:
    designs_n = arg("--designs", 200)
    placements_n = arg("--placements", 100)
    depth = arg("--depth", 6)
    parts = arg("--parts", 5000)
    idle_ticks = arg("--idle", 1800)
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        game.call("perf_enable", True)
        print("empty game")
        idle(game, "empty game", 600)

        print(f"\nlibrary of {designs_n} designs")
        text, sources = library_text(designs_n)
        since = mark()
        made = import_text(game, f"import a book of {designs_n} designs", text)["designs"]
        handlers_since(since, "import of the book")
        ids = [d["id"] for d in made]
        since = mark()
        for index, design_id in enumerate(ids):
            folder = f"Area {index % 6}/Block {index % 5}/Line {index % 4}/Cell {index % 3}"
            if index < 3:
                timed(game, "put a design in a folder", "design_meta", design_id, folder, "")
            else:
                game.call("design_meta", design_id, folder, "")
        handlers_since(since, "folders")
        idle(game, "library", idle_ticks // 2)

        print(f"\na design of {parts} parts")
        big_source = pl.pick(t.ITEST / "flow_blueprints", None)
        big, count = pl.tiled(big_source, parts)
        since = mark()
        big_id = import_text(game, f"import a design of {count} parts", pl.encode(big))["designs"][0]["id"]
        handlers_since(since, "import of the big design")

        print(f"\nnested {depth} levels deep (two of the level below in each)")
        leaf = min(sources, key=lambda b: abs(len(b["entities"]) - 60))
        leaf_id = import_text(game, "import the leaf", pl.encode({"blueprint": dict(leaf, label="Scale leaf")}))["designs"][0]["id"]
        w, h = size_of(leaf)
        below, size = leaf_id, [w, h]
        for level in range(1, depth + 1):
            nid = f"scale_nest{level}"
            game.call("create_definition", nid)
            timed(game, f"link a child (level {level})", "link", nid, below, 0, 0, 0)
            if level % 2:
                timed(game, f"link a child (level {level})", "link", nid, below, size[0] + 2, 0, 0)
                size = [size[0] * 2 + 2, size[1]]
            else:
                timed(game, f"link a child (level {level})", "link", nid, below, 0, size[1] + 2, 0)
                size = [size[0], size[1] * 2 + 2]
            below = nid
        top_nest = below
        print(f"  the top holds {2 ** depth} leaves of {len(leaf['entities'])} parts, {size[0]:.0f} x {size[1]:.0f} tiles")

        print("\na design with a parameter that repeats a child")
        game.call("create_definition", "scale_param")
        game.call("link", "scale_param", leaf_id, 0, 0, 0)
        link = game.call("links", "scale_param")["links"][0]["id"]
        defined = timed(game, "define a parameter", "params_define", "scale_param", {
            "params": [{"id": "n", "name": "count", "type": "number", "default": 1, "min": 1, "max": 40, "integer": True}],
            "links": {link: {"loop": {"id": 1, "index": 1, "count": 1, "count_param": "n", "step": {"x": w + 2, "y": 0}}}}})
        assert "error" not in defined, defined

        print(f"\n{placements_n} placements")
        # (the ground under them made first: on ground not yet made nothing can be built, and every check would find all of it missing)
        spots = [(250 + (index % 10) * 100, 250 + (index // 10) * 100) for index in range(placements_n)]
        spots_lua = ",".join("{%d,%d}" % spot for spot in spots)
        game.run("local s = game.surfaces.nauvis for _, p in ipairs({%s}) do s.request_to_generate_chunks({p[1], p[2]}, 3) end "
                 "for _, p in ipairs({{250, -400}, {-600, 300}, {-700, -700}}) do s.request_to_generate_chunks({p[1], p[2]}, 10) end "
                 "s.force_generate_chunk_requests()" % spots_lua)

        def place(label, design_id, x, y):
            """Put down as a player does: the design's blueprint in the hand, built where the cursor is (its ghosts and their events)."""
            game.run("game.players[1].teleport({%d, %d})" % (x, y - 12))
            game.call("give", design_id)
            if label:
                timed(game, label, "place_from_cursor", x, y, 0)
            else:
                game.call("place_from_cursor", x, y, 0)

        def place_built(label, design_id, x, y):
            """A placement as the game has it once its blueprint was put down: registered, and its parts built (as plans) by a sync. (Putting large
            blueprints down from the hand far from the start was not reliable in the test world.)"""
            mod = '__living-blueprints__/runtime/'
            text = game.rcon.command(
                "/sc __living-blueprints__ local L = package.loaded local instances, library, sync = L['%splacements/instances.lua'], L['%slibrary/library.lua'], L['%splacements/sync.lua'] "
                "local p = helpers.create_profiler() local inst = instances.register(library.read_lazily(), '%s', game.surfaces.nauvis, 'player', {x = %d, y = %d}, 0) "
                "inst.base = {} sync.instance(inst.id, library.read_lazily()) p.stop() rcon.print({'', 'TIMED ', p}) rcon.print(tostring(inst.id))"
                % (mod, mod, mod, design_id, x, y)).strip()
            found = re.search(r"TIMED Duration: ([0-9.]+)ms", text)
            if label and found:
                RESULTS["actions"].setdefault(label, []).append(float(found.group(1)))
                print(f"  {label:<48} {float(found.group(1)):9.1f} ms")
            return int(text.split()[-1])

        since = mark()
        for index in range(placements_n):
            x, y = spots[index]
            # (the first ones put down from the hand, as a player does; the rest registered and built)
            if index < 30:
                label = f"put a design down (with {index} placed)" if index < 3 else None
                place(label, ids[index % len(ids)], x, y)
            else:
                place_built("place and build a design" if index in (30, placements_n - 1) else None, ids[index % len(ids)], x, y)
        game.run("local p = game.players[1] p.cursor_stack.clear() p.teleport({0, 0})")
        param_placed = place_built("place and build the parameter design", "scale_param", 250, -400)
        place_built("place and build the nested design", top_nest, -600, 300)
        place_built("place and build the big design", big_id, -700, -700)
        game.wait_ticks(60)
        listed = game.call("instances")
        print(f"  {len(listed)} placements tracked")
        handlers_since(since, "placing")
        idle(game, "placements being built", idle_ticks)
        # (and built, as robots would: a base that stands)
        built = game.run("local n = 0 for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{type = 'entity-ghost'}) do "
                         "if g.valid and g.revive({raise_revive = true}) then n = n + 1 end end rcon.print(tostring(n))").strip()
        print(f"  {built} ghosts built")
        idle(game, "all placed", idle_ticks)

        print("\nmaking a blueprint of an area")
        # (a few loose buildings, as a player would select a small build of their own, and the area of a placement)
        game.call("clear_area", 1200, 1200, 1240, 1230)
        for i in range(6):
            game.call("place", "assembling-machine-2", 1203.5 + i * 5, 1203.5, 0, "iron-gear-wheel")
            game.call("place", "inserter", 1203.5 + i * 5, 1205.5, 0)
            game.call("place", "wooden-chest", 1203.5 + i * 5, 1206.5, 0)
        for x in range(1201, 1232):
            game.call("place", "transport-belt", x + 0.5, 1208.5, 4)
        first = listed[0]
        for label, box in (("a few loose buildings", (1200, 1200, 1235, 1212)),
                           ("the area of a placement", (first["anchor"]["x"], first["anchor"]["y"], first["anchor"]["x"] + 8, first["anchor"]["y"] + 8))):
            since = mark()
            timed(game, f"select {label}", "tool", "alt", *box)
            t.wait_until(lambda: not game.call("lab_opening").get("opening"), 120, 0.5)
            game.wait_ticks(60)
            handlers_since(since, f"selecting {label}")
            with open(LOG, encoding="utf-8", errors="replace") as handle:
                handle.seek(since)
                for line in handle.read().splitlines():
                    found = re.search(r"living-blueprints: (([a-z][^:]*, [^:]*): .*?Duration: ([0-9.]+)ms)", line)
                    if found and float(found.group(3)) > 2 and not found.group(2).startswith("perf "):
                        print("      " + found.group(1))
            timed(game, f"close after selecting {label}", "perf_close")
            # (a player takes some seconds before the next selection: the ground of the next editing area is laid ahead meanwhile)
            game.wait_ticks(300)
        if "--capture-only" in sys.argv:
            return 0

        print("\nparameters of the placed design")
        for value in (10, 40, 5, 1):
            since = mark()
            timed(game, f"set the count to {value}", "params_set", param_placed, {"n": value})
            game.wait_ticks(120)
            handlers_since(since, f"count {value}")

        print("\nthe main window")
        since = mark()
        timed(game, "main window (open, each tab, refresh)", "perf_gui")
        game.wait_ticks(10)
        _, names = per_tick(since)
        for name, values in sorted(pl.log_times(LOG, since).items(), key=lambda kv: -max(kv[1])):
            if name.startswith("gui, "):
                RESULTS["actions"].setdefault(name, []).append(max(values))
                print(f"      {name:<44} {max(values):8.1f} ms")
        timed(game, "production totals", "production")
        idle(game, "main window open", idle_ticks // 2)

        print("\nthe editor")
        for label, design_id in (("nested design", top_nest), ("big design", big_id), ("library design", ids[0])):
            since = mark()
            timed(game, f"open the {label}", "lab_open_player_async", design_id)
            t.wait_until(lambda: not game.call("lab_opening").get("opening"), 120, 0.5)
            handlers_since(since, f"opening the {label}")
            idle(game, f"{label} open", idle_ticks // 2)
            since = mark()
            timed(game, f"save the {label}", "lab_commit_player_async")
            t.wait_until(lambda: not game.call("lab_committing", design_id)["committing"], 120, 0.5)
            game.wait_ticks(120)
            handlers_since(since, f"saving the {label}")
            timed(game, f"close after the {label}", "perf_close")
            game.wait_ticks(60)

        print("\nexport and import")
        timed(game, "export the whole library", "keep_export", ids + [big_id, top_nest])
        timed(game, "import the whole library again", "import_kept", {})

        if "--no-save" not in sys.argv:
            print("\nsaving and loading the game")
            auto = t.ITEST / f"data{t.SUFFIX}" / "saves" / "_autosave-scale.zip"
            if auto.exists():
                auto.unlink()
            began = time.perf_counter()
            game.run('game.auto_save("scale")')
            t.wait_until(lambda: auto.exists() and auto.stat().st_size > 0, 120, 0.1)
            saved = time.perf_counter() - began
            RESULTS["actions"]["save the game (wall)"] = [saved * 1000]
            print(f"  save: {saved:.1f} s, {auto.stat().st_size / 1e6:.1f} MB")
            path = t.ITEST / "scale.zip"
            import shutil
            shutil.copyfile(auto, path)
            rcon.close()
            t.stop_server()
            pt.stop_old_clients()
            began = time.perf_counter()
            rcon = t.start_server(from_save=path)
            game = t.Game(rcon)
            loaded = time.perf_counter() - began
            pt.start_client()
            pt.wait_for_player(game)
            joined = time.perf_counter() - began
            RESULTS["actions"]["load the game (wall, server)"] = [loaded * 1000]
            RESULTS["actions"]["load and join (wall)"] = [joined * 1000]
            print(f"  load: server {loaded:.1f} s, with the player joined {joined:.1f} s")
            idle(game, "after loading", idle_ticks)

        (t.ITEST / "perf_scale.json").write_text(json.dumps(RESULTS, indent=1))
        print("\nslowest actions:")
        for name, values in sorted(RESULTS["actions"].items(), key=lambda kv: -max(kv[1]))[:20]:
            print(f"  {name:<56} {max(values):9.1f} ms")
    finally:
        rcon.close()
        t.stop_server()
        pt.stop_old_clients()
    return 0


if __name__ == "__main__":
    sys.exit(main())
