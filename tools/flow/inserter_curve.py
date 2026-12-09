"""What an inserter takes from a curve of belt, against the same inserter beside a straight belt: the model's pickup rates were measured on straight
belts only, and an inserter on the outside of a curve took too little in a user's Gleba design (it stalled; the model said it kept up).

A curve has two outer sides an inserter can stand on (its inner sides are the belt coming in and going out):
  facing_in   across the curve from where the belt comes in (the items come straight at the inserter, then turn away)
  facing_out  across the curve from where the belt goes on (the user's case: the items come from the inserter's side and leave across from it)
for a left and a right turn, each kind of inserter, three belt speeds, the belt moving on to a drain or backed up (no drain), with no inserter research
and with all of it. A supply fills both lanes of iron plates; the inserter takes from the curve into a chest, counted over a minute of game time
(a straight rig beside it, the inserter at the middle of a straight run, is the reference). Results go to tools/flow/inserter_curve.json.

    python tools/flow/inserter_curve.py [kind ...]        (a server with no client, instance cv)
    python tools/flow/inserter_curve.py --lua             (writes runtime/flow/inserter_curve_rates.lua from the results)
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import os
import pathlib
import sys

os.environ["LB_HEADLESS"] = "1"
os.environ.setdefault("LB_INSTANCE", "cv")

import integration_test as t  # noqa: E402

OUT = pathlib.Path(__file__).with_name("inserter_curve.json")
KINDS = ["inserter", "fast-inserter", "long-handed-inserter", "bulk-inserter", "stack-inserter"]
BELTS = ["transport-belt", "fast-transport-belt", "express-transport-belt"]
DIRECTION = {(0, -1): 0, (1, 0): 4, (0, 1): 8, (-1, 0): 12}
NAME = {(0, -1): "north", (1, 0): "east", (0, 1): "south", (-1, 0): "west"}
PITCH = 16
WARM, MEASURE = 900, 3600
SPARSE_RATE = 0.5  # items a second on the one lane, in the sparse rigs
SPARSE_OUT = pathlib.Path(__file__).with_name("inserter_curve_sparse.json")


def right_of(v):
    return (-v[1], v[0])


def left_of(v):
    return (v[1], -v[0])


def rigs():
    """(name, kind, belt, flow, shape, side) for every rig: shape 'left'/'right' turn or 'straight'; side facing_in/facing_out (straight: beside)."""
    out = []
    for kind in KINDS:
        for belt in BELTS:
            for flow in ("moving", "backed"):
                out.append((kind, belt, flow, "straight", "beside"))
                for shape in ("left", "right"):
                    for side in ("facing_in", "facing_out"):
                        out.append((kind, belt, flow, shape, side))
    return out


def build(game, index, rig):
    """Builds a rig at its place (a column per rig); gives the chest's position."""
    kind, belt, flow, shape, side = rig
    cx, cy = 40 + (index % 12) * PITCH + 0.5, 40 + (index // 12) * PITCH + 0.5
    d_in = (0, -1)  # the belt comes in going north
    d_out = d_in if shape == "straight" else right_of(d_in) if shape == "right" else left_of(d_in)
    lua = []

    def put(name, x, y, direction=0, extra=""):
        lua.append(f"local e = s.create_entity{{name='{name}', position={{{x},{y}}}, direction={direction}, force=f}} {extra}")
    # the belt in: four tiles up to the curve, the supply before them; the curve; four tiles on, and a drain after them when it moves
    for k in range(1, 5):
        put(belt, cx - k * d_in[0], cy - k * d_in[1], DIRECTION[d_in])
    put(belt, cx, cy, DIRECTION[d_out])
    for k in range(1, 5):
        put(belt, cx + k * d_out[0], cy + k * d_out[1], DIRECTION[d_out])
    supply = (cx - 5 * d_in[0], cy - 5 * d_in[1], NAME[d_in])
    drain = (cx + 5 * d_out[0], cy + 5 * d_out[1], NAME[d_out]) if flow != "backed" else None
    # where the inserter stands: across from where the belt comes in, or across from where it goes on (beside a straight belt: its right side)
    if shape == "straight":
        v = right_of(d_in)
    else:
        v = d_in if side == "facing_in" else (-d_out[0], -d_out[1])
    reach = 2 if kind == "long-handed-inserter" else 1
    ix, iy = cx + reach * v[0], cy + reach * v[1]
    chest = (cx + 2 * reach * v[0], cy + 2 * reach * v[1])
    # (an inserter's direction points to where it takes from)
    put(kind, ix, iy, DIRECTION[(-v[0], -v[1])])
    put("steel-chest", chest[0], chest[1])
    # power beside it, out of the way of the belt
    px, py = cx + 3 * (-v[0] if shape == "straight" else v[0]) + 3, cy + 3
    put("substation", px + 2, py + 2)
    put("electric-energy-interface", px + 5, py + 2, 0, "e.electric_buffer_size = 1e12 e.power_production = 1e9 e.power_usage = 0")
    game.run("local s = game.surfaces.nauvis local f = game.forces.player " + " ".join(lua))
    if flow.startswith("sparse"):
        # (single items, far apart, on one lane: does the inserter catch each one as it passes, or do some get by)
        left = ["iron-plate"] if flow.endswith("left") else []
        game.call("supply_make", supply[0], supply[1], supply[2], left, [] if left else ["iron-plate"], SPARSE_RATE if left else 0,
                  0 if left else SPARSE_RATE, "nauvis")
    else:
        game.call("supply_make", supply[0], supply[1], supply[2], ["iron-plate"], ["iron-plate"], 60, 60, "nauvis")
    if drain:
        game.call("supply_make", drain[0], drain[1], drain[2], [], [], 0, 0, "nauvis")
    return chest, drain


LUA = _paths.ROOT / "runtime" / "flow/inserter_curve_rates.lua"


def write_lua() -> None:
    """The curve against the straight belt, as a share of the straight rate: by kind, belt and side, at a hand of one (no research) and at the full
    hand (all of it), the moving and the backed-up belt and the left and right turn averaged. (No more than 1: a curve that took a little more in
    a minute's count was within the count's own spread.)"""
    results = json.loads(OUT.read_text())
    hands = {}
    for research, text in results["_hands"].items():
        stack, bulk = (int(v) for v in text.split(","))
        hands[research] = (1 + stack, 1 + bulk)
    lines = ["-- Generated by tools/flow/inserter_curve.py --lua from tools/flow/inserter_curve.json (measured in the game): what an inserter takes from a curve of",
             "-- belt, as a share of what it takes beside a straight belt, by kind, belt and the side of the curve it stands on (facing_in: across from",
             "-- where the belt comes in; facing_out: across from where it goes on), as { hand, share, hand, share } (`share`); and where it catches",
             "-- none of the items that pass one by one on the inner lane of the curve (`inner_blind`, tools/flow/inserter_curve_sparse.json: they all go by).",
             "return {", "  share = {"]
    for kind in KINDS:
        bulk = kind in ("bulk-inserter", "stack-inserter")
        lines.append(f'  ["{kind}"] = {{')
        for belt in BELTS:
            sides = []
            for side in ("facing_in", "facing_out"):
                points = []
                for research in ("none", "all"):
                    shares = []
                    for flow in ("moving", "backed"):
                        straight = results["|".join((kind, belt, flow, "straight", "beside"))][research]
                        for shape in ("left", "right"):
                            shares.append(results["|".join((kind, belt, flow, shape, side))][research] / straight)
                    points += [hands[research][1 if bulk else 0], round(min(1.0, sum(shares) / len(shares)), 3)]
                sides.append(f"{side} = {{ {', '.join(str(v) for v in points)} }}")
            lines.append(f'    ["{belt}"] = {{ {", ".join(sides)} }},')
        lines.append("  },")
    lines.append("  },")
    sparse = json.loads(SPARSE_OUT.read_text())
    lines.append("  inner_blind = {")
    for kind in KINDS:
        rows = []
        for belt in BELTS:
            sides = []
            for side in ("facing_in", "facing_out"):
                # (the inner lane: the left one of a left turn, the right one of a right turn; blind where it took none of them, with or without research)
                runs = [sparse["|".join((kind, belt, "sparse_" + shape, shape, side))] for shape in ("left", "right")]
                if all(run[r]["took"] == 0 and run[r]["passed"] > 0 for run in runs for r in ("none", "all")):
                    sides.append(f"{side} = true")
            if sides:
                rows.append(f'    ["{belt}"] = {{ {", ".join(sides)} }},')
        if rows:
            lines.append(f'  ["{kind}"] = {{')
            lines += rows
            lines.append("  },")
    lines.append("  },")
    lines.append("}")
    LUA.write_text(chr(10).join(lines) + chr(10), encoding="utf-8")
    print(f"wrote {LUA}")


def sparse() -> int:
    """Single items far apart on one lane (SPARSE_RATE): what share of them the inserter takes, the rest going on to the drain. On a straight belt
    an inserter waiting with an empty hand catches every one; a user's Gleba design lost its egg loop where an inserter on a curve let the eggs
    go by to the science chamber."""
    game = t.Game(t.start_server())
    results = {}
    try:
        game.run("local s = game.surfaces.nauvis s.request_to_generate_chunks({120, 120}, 8) s.force_generate_chunk_requests() "
                 "for _, e in pairs(s.find_entities_filtered{area = {{0, 0}, {260, 260}}}) do if e.type ~= 'character' then e.destroy() end end")
        all_rigs = []
        for kind in KINDS:
            for belt in BELTS:
                for lane in ("sparse_left", "sparse_right"):
                    all_rigs.append((kind, belt, lane, "straight", "beside"))
                    for shape in ("left", "right"):
                        for side in ("facing_in", "facing_out"):
                            all_rigs.append((kind, belt, lane, shape, side))
        built = [build(game, index, rig) for index, rig in enumerate(all_rigs)]
        took = lambda: json.loads(game.run("local s = game.surfaces.nauvis local out = {} " + " ".join(
            f"out[{i + 1}] = s.find_entities_filtered{{name='steel-chest', position={{{x},{y}}}, radius=0.3}}[1].get_item_count('iron-plate')"
            for i, ((x, y), _) in enumerate(built)) + " rcon.print(helpers.table_to_json(out))"))
        def passed(reset):
            out = []
            for _, d in built:
                removed = game.call("supply_removed", d[0], d[1], reset)
                out.append(sum((removed[side] or {}).get("iron-plate", 0) if isinstance(removed[side], dict) else 0 for side in ("left", "right")))
            return out
        for research in ("none", "all"):
            if research == "all":
                game.run("game.forces.player.research_all_technologies()")
            game.wait_ticks(WARM)
            game.run("for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{name = 'steel-chest'}) do e.clear_items_inside() end")
            passed(True)
            before = took()
            game.wait_ticks(2 * MEASURE)
            after, by = took(), passed(False)
            for rig, a, b, p in zip(all_rigs, before, after, by):
                results.setdefault("|".join(rig), {})[research] = {"took": b - a, "passed": p}
            SPARSE_OUT.write_text(json.dumps(results, indent=1))
        for kind in KINDS:
            for belt in BELTS:
                for lane in ("sparse_left", "sparse_right"):
                    row = [f"{kind[:12]:12} {belt[:7]:7} {lane[7:]:5}"]
                    for shape, side in [("straight", "beside"), ("left", "facing_in"), ("left", "facing_out"), ("right", "facing_in"), ("right", "facing_out")]:
                        r = results["|".join((kind, belt, lane, shape, side))]
                        row.append(f"{shape[0]}{side[7:9] or 'st'} " + "/".join(f"{r[k]['took']}:{r[k]['passed']}" for k in ("none", "all")))
                    print("  ".join(row), flush=True)
    finally:
        game.rcon.close()
        t.stop_server()
    return 0


def main() -> int:
    if "--lua" in sys.argv:
        write_lua()
        return 0
    global KINDS
    kinds = [a for a in sys.argv[1:] if a in KINDS]
    if kinds:
        KINDS = kinds
    if "--sparse" in sys.argv:
        return sparse()
    game = t.Game(t.start_server())
    results = json.loads(OUT.read_text()) if OUT.exists() else {}
    try:
        game.run("local s = game.surfaces.nauvis s.request_to_generate_chunks({120, 120}, 8) s.force_generate_chunk_requests() "
                 "for _, e in pairs(s.find_entities_filtered{area = {{0, 0}, {260, 260}}}) do if e.type ~= 'character' then e.destroy() end end")
        all_rigs = rigs()
        chests = [build(game, index, rig)[0] for index, rig in enumerate(all_rigs)]
        count = lambda: json.loads(game.run("local s = game.surfaces.nauvis local out = {} " + " ".join(
            f"out[{i + 1}] = s.find_entities_filtered{{name='steel-chest', position={{{x},{y}}}, radius=0.3}}[1].get_item_count('iron-plate')"
            for i, (x, y) in enumerate(chests)) + " rcon.print(helpers.table_to_json(out))"))
        for research in ("none", "all"):
            if research == "all":
                game.run("game.forces.player.research_all_technologies()")
            hands = game.run("local f = game.forces.player rcon.print(f.inserter_stack_size_bonus .. ',' .. f.bulk_inserter_capacity_bonus)").strip()
            game.wait_ticks(WARM)
            game.run("for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{name = 'steel-chest'}) do e.clear_items_inside() end")
            before, tick = count(), int(game.run("rcon.print(game.tick)"))
            game.wait_ticks(MEASURE)
            after, seconds = count(), (int(game.run("rcon.print(game.tick)")) - tick) / 60
            for rig, a, b in zip(all_rigs, before, after):
                key = "|".join(rig)
                results.setdefault(key, {})[research] = round((b - a) / seconds, 3)
            results.setdefault("_hands", {})[research] = hands
            OUT.write_text(json.dumps(results, indent=1))
            print(f"research {research} (bonuses {hands}): measured {len(all_rigs)} rigs", flush=True)
        # the curve against the straight belt, by kind, belt and flow
        for kind in KINDS:
            for belt in BELTS:
                for flow in ("moving", "backed"):
                    straight = results["|".join((kind, belt, flow, "straight", "beside"))]
                    row = [f"{kind[:12]:12} {belt[:7]:7} {flow:6} straight {straight['none']:5.2f}/{straight['all']:5.2f}"]
                    for shape in ("left", "right"):
                        for side in ("facing_in", "facing_out"):
                            r = results["|".join((kind, belt, flow, shape, side))]
                            row.append(f"{shape[0]}{side[7:9]} {r['none']:5.2f}/{r['all']:5.2f}")
                    print("  ".join(row), flush=True)
    finally:
        game.rcon.close()
        t.stop_server()
    return 0


if __name__ == "__main__":
    sys.exit(main())
