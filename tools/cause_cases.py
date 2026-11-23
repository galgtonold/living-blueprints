"""Pictures of the machines where the diagnosis (core/flow_cause.lua) and the cause oracle (tools/cause_oracle.py) disagree in the blueprint corpus:
each design built in the test game as tools/flow_validation.py builds it, the machines numbered, the places of the causes marked (red: what the
diagnosis names, blue: what the oracle finds helps), and beside it what each says, with the oracle's gain. To decide case by case who is right.

Usage: python tools/cause_cases.py [--match TEXT]      pictures in screenshots/cause_cases/
"""
import collections
import json
import os
import pathlib
import sys

os.environ.setdefault("LB_INSTANCE", "t")
os.environ["LB_HEADLESS"] = "0"  # (a client draws the pictures)

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import cause_bench as cb  # noqa: E402
import cause_compare as cc  # noqa: E402
import flow_validation as fv  # noqa: E402
import integration_test as t  # noqa: E402
import lab_session  # noqa: E402

from lupa import LuaRuntime  # noqa: E402
from PIL import Image, ImageDraw, ImageFont  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "screenshots" / "cause_cases"
SHOTS = t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "lb-cases"
SCRATCH = t.ITEST / "cause_cases"
WIDTH, HEIGHT, PANEL = 1400, 1000, 760

PLACES = r"""
return function(path)
  local g = dofile(path)
  local function tile(where)
    local x, y = tostring(where or ''):match('^(-?[%d.]+),(-?[%d.]+)$')
    return x and { x = tonumber(x) + 0.5, y = tonumber(y) + 0.5 } or nil
  end
  local lane, group, sink = {}, {}, {}
  for id, n in pairs(g.nodes) do
    local s = n.spec
    local w = tile(s.where)
    if w then
      for _, l in ipairs({ s.from, s.to, s.main, s.side, s.a, s.b }) do
        if type(l) == 'string' and not lane[l] then lane[l] = w end
      end
    end
    if (n.kind == 'tap' or n.kind == 'drop') and s.at then
      group[s.group or id] = { x = s.at.x, y = s.at.y }
    end
  end
  -- (a lane no belt node names: where an inserter on it stands)
  for id, n in pairs(g.nodes) do
    local s = n.spec
    if (n.kind == 'tap' or n.kind == 'drop') and s.at then
      for _, l in ipairs({ s.from, s.to }) do
        if type(l) == 'string' and not lane[l] then lane[l] = { x = s.at.x, y = s.at.y } end
      end
    end
    if n.kind == 'sink' then sink[id] = s.from end
  end
  for id, from in pairs(sink) do sink[id] = lane[from] end
  return { lane = lane, group = group, sink = sink, where = g.where }
end
"""


def places_of(graph: str) -> dict:
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("package.path = package.path .. ';%s/?.lua'" % ROOT.as_posix())
    return cb.to_py(lua.execute(PLACES)(graph))


def where_of(kind: str, key, places: dict, tiles=None):
    """Where a cause is (graph coordinates), or None: an inserter by its hand group, a lane, a dead end, a machine."""
    if kind == "inserter":
        return places["group"].get(key)
    if kind == "lane":
        if tiles:
            x, y = (float(v) for v in tiles[len(tiles) // 2].split(","))
            return {"x": x + 0.5, "y": y + 0.5}
        return places["lane"].get(key)
    if kind in ("dead_end", "dead_ends"):
        return places["sink"].get(key)
    if kind == "machine":
        w = places["where"].get(key)
        return {"x": w["x"], "y": w["y"]} if w else None
    return None


def describe_new(c: dict, places: dict, own: str) -> list:
    if not c:
        return ["(no cause: held back for no reason found)"]
    if c.get("demand"):
        return ["does as much as is used (demand)"]
    def who(mid):
        if mid == own:
            return "its own"
        return "the " + str((places["where"].get(mid) or {}).get("recipe") or mid) + " maker's"
    lines = []
    for r in (c.get("roots") if isinstance(c.get("roots"), list) else [])[:4]:
        kind, item = r["kind"], r.get("item")
        if kind == "inserter":
            lines.append(f"{who(r.get('machine'))} {'output' if r.get('side') == 'out' else 'input'} inserter too slow ({item})")
        elif kind == "machine":
            lines.append(f"too few makers of {item} (its maker at full speed)")
        elif kind == "lane":
            lines.append(f"belt full ({item})" + (f", crowded out by {r['by']}" if r.get("by") else ""))
        elif kind == "dead_end":
            lines.append(f"{item} piles up at a dead end")
        elif kind == "missing":
            lines.append(f"nothing brings {item}")
        else:
            lines.append(f"{kind} {item}")
    return lines or ["(no cause found)"]


def roots_of(case: dict) -> list:
    roots = (case["new"] or {}).get("roots")
    return roots if isinstance(roots, list) else []  # (an empty Lua table comes back as a dict)


def describe_oracle(case: dict) -> list:
    if case["oracle_class"] == "demand":
        return ["only takers further on help (demand)"]
    lines = []
    for o in case["oracle"][:4]:
        gain = o["helped"].get(case["machine"], 0)
        kind = o["kind"]
        text = {"missing": f"bring more {o['key']} straight in (no place to mark)", "inserter": f"faster inserter {o['key']} ({o.get('side')})",
                "lane": f"wider belt {o['key']}", "dead_ends": f"take away what piles at {o['key']}", "machine": f"faster machine {o['key']}"
                }.get(kind, f"{kind} {o['key']}")
        lines.append(f"{text}: +{gain * case['max']:.2f}/s")
    return lines or ["(nothing alone helps)"]


def open_cases(match=None) -> list:
    cases = []
    for graph, label, _ in cb.pairs_of("corpus", match):
        r = cb.bench_one((graph, label))
        if "error" in r:
            continue
        oracle = json.loads(label.read_text())
        solved = cb.to_py(cb.runtime()(str(graph)))
        for mid, v in r["verdicts"].items():
            if v["verdict"] in ("disagree", "missing"):
                m = solved["machines"][mid]
                causes = [c for c in oracle["causes"] if mid in c["helped"]]
                cases.append({"graph": str(graph), "label": oracle["label"], "machine": mid, "recipe": m.get("recipe"), "x": m.get("x"),
                              "y": m.get("y"), "crafts": m["crafts"], "max": m["max"], "limited_by": m["limited_by"], "new": m.get("cause"),
                              "oracle": causes, "oracle_class": "demand" if mid in oracle.get("demand", []) else "single"})
    return cases


def find_entry(game, label: str):
    index = json.loads((fv.SOURCE / "index.json").read_text())
    for key, meta in index.items():
        if not label.startswith(meta["title"]):
            continue
        text = (fv.SOURCE / f"{key}.txt").read_text()
        for entry in game.call("fv_list", text) or []:
            if f"{meta['title']} / {entry.get('label') or entry['index']}" == label:
                return text, entry["index"]
    return None, None


def main() -> int:
    argv = sys.argv[1:]
    match = argv[argv.index("--match") + 1] if "--match" in argv else None
    cases = open_cases(match)
    by_design = collections.defaultdict(list)
    for case in cases:
        by_design[case["label"]].append(case)
    print(f"{len(cases)} cases in {len(by_design)} designs", flush=True)
    OUT.mkdir(parents=True, exist_ok=True)
    SCRATCH.mkdir(parents=True, exist_ok=True)
    fv.MODELS, fv.WARM, fv.TRUTH = True, 1800, SCRATCH   # (built and settled; what it writes goes to a scratch folder, not the corpus)
    game = lab_session.open_game()
    font = ImageFont.truetype("arial.ttf", 19)
    bold = ImageFont.truetype("arialbd.ttf", 21)
    try:
        for number, (label, group) in enumerate(sorted(by_design.items()), 1):
            text, index = find_entry(game, label)
            if text is None:
                print("not found:", label)
                continue
            game.run("for _, e in pairs(game.surfaces.nauvis.find_entities_filtered({ area = { { 550, 1250 }, { 2200, 2400 } } })) do "
                     "if e.valid and e.type ~= 'character' then e.destroy() end end rendering.clear('')")
            fv.validate(game, text, index, label, 0)
            places = places_of(group[0]["graph"])
            # (where the design stands now: the offset that puts the most of the graph's machines on machines of the same recipe)
            built = json.loads(game.run(
                "local r = {} for _, e in pairs(game.surfaces.nauvis.find_entities_filtered({ area = { { 550, 1250 }, { 2200, 2400 } }, "
                "type = { 'assembling-machine', 'furnace' } })) do local rc = e.get_recipe() or (e.type == 'furnace' and e.previous_recipe) "
                "r[#r + 1] = { x = e.position.x, y = e.position.y, recipe = rc and (rc.name or (rc.name == nil and rc[1])) or '' } end "
                "rcon.print(helpers.table_to_json(r))"))
            wanted = places["where"]
            best, offset = -1, (0, 0)
            anchor = next(iter(wanted.values()))
            for b in built:
                if b["recipe"] != anchor.get("recipe"):
                    continue
                dx, dy = b["x"] - anchor["x"], b["y"] - anchor["y"]
                hits = sum(1 for w in wanted.values() if any(abs(o["x"] - w["x"] - dx) < 0.1 and abs(o["y"] - w["y"] - dy) < 0.1 for o in built))
                if hits > best:
                    best, offset = hits, (dx, dy)
            dx, dy = offset
            # The marks: the machines numbered, the causes in red (the diagnosis) and blue (the oracle).
            points = []
            draws = []
            for n, case in enumerate(group, 1):
                mx, my = case["x"] + dx, case["y"] + dy
                points.append((mx, my))
                draws.append("rendering.draw_circle({ color = { 1, 1, 0 }, radius = 2.0, width = 6, target = { %f, %f }, surface = s }) "
                             "rendering.draw_text({ text = '%d', color = { 1, 1, 0 }, scale = 4, target = { %f, %f }, surface = s, "
                             "alignment = 'center' })" % (mx, my, n, mx, my - 1.4))
                for r in roots_of(case)[:4]:
                    p = where_of(r["kind"], r["key"] if r["kind"] != "machine" else r["key"], places)
                    if p:
                        points.append((p["x"] + dx, p["y"] + dy))
                        draws.append("rendering.draw_circle({ color = { 1, 0.2, 0.2 }, radius = 0.7, width = 5, target = { %f, %f }, surface = s }) "
                                     "rendering.draw_text({ text = '%d', color = { 1, 0.3, 0.3 }, scale = 2, target = { %f, %f }, surface = s })"
                                     % (p["x"] + dx, p["y"] + dy, n, p["x"] + dx + 0.5, p["y"] + dy - 0.9))
                for o in case["oracle"][:4]:
                    p = where_of(o["kind"], o["key"], places, o.get("tiles"))
                    if p:
                        points.append((p["x"] + dx, p["y"] + dy))
                        draws.append("rendering.draw_circle({ color = { 0.3, 0.6, 1 }, radius = 0.95, width = 5, target = { %f, %f }, surface = s }) "
                                     "rendering.draw_text({ text = '%d', color = { 0.4, 0.7, 1 }, scale = 2, target = { %f, %f }, surface = s })"
                                     % (p["x"] + dx, p["y"] + dy, n, p["x"] + dx - 1.2, p["y"] + dy + 0.3))
            # (the whole design in the picture: all that was built, and the marks)
            box = json.loads(game.run(
                "local x1, y1, x2, y2 = 1e9, 1e9, -1e9, -1e9 for _, e in pairs(game.surfaces.nauvis.find_entities_filtered({ area = { { 550, 1250 }, "
                "{ 2200, 2400 } } })) do if e.type ~= 'character' then x1 = math.min(x1, e.position.x) y1 = math.min(y1, e.position.y) "
                "x2 = math.max(x2, e.position.x) y2 = math.max(y2, e.position.y) end end rcon.print(helpers.table_to_json({ x1, y1, x2, y2 }))"))
            xs = [box[0], box[2]] + [p[0] for p in points]
            ys = [box[1], box[3]] + [p[1] for p in points]
            cx, cy = (min(xs) + max(xs)) / 2, (min(ys) + max(ys)) / 2
            span_x, span_y = max(xs) - min(xs) + 8, max(ys) - min(ys) + 8
            zoom = min(WIDTH / (span_x * 32), HEIGHT / (span_y * 32), 2)
            name = "".join(ch if ch.isalnum() else "_" for ch in label.split("/")[-1].strip().lower())[:40].strip("_")  # (by design: a run for one stays apart)
            game.run("local s = game.surfaces.nauvis " + " ".join(draws) +
                     " game.take_screenshot({ player = game.players[1], surface = s, position = { %f, %f }, zoom = %f, resolution = { %d, %d }, "
                     "path = 'lb-cases/%s.png', show_entity_info = true, daytime = 0 }) rcon.print('ok')" % (cx, cy, zoom, WIDTH, HEIGHT, name))
            game.wait_ticks(30)
            t.wait_until(lambda: (SHOTS / f"{name}.png").exists(), 30)
            game.wait_ticks(30)
            shot = Image.open(SHOTS / f"{name}.png").convert("RGB")
            # The panel: what each says.
            sheet = Image.new("RGB", (WIDTH + PANEL, HEIGHT), (24, 24, 28))
            sheet.paste(shot, (0, 0))
            d = ImageDraw.Draw(sheet)
            x0, y = WIDTH + 24, 20
            d.text((x0, y), label[:58], font=bold, fill=(240, 240, 240))
            y += 34
            d.text((x0, y), "yellow: machine   red: diagnosis says   blue: oracle finds", font=font, fill=(170, 170, 170))
            y += 40
            for n, case in enumerate(group, 1):
                d.text((x0, y), f"{n}. {case['recipe']}  {case['crafts']:.2f} of {case['max']:.2f}/s  (solver: {case['limited_by']})",
                       font=bold, fill=(255, 230, 80))
                y += 30
                for line in describe_new(case["new"], places, case["machine"]):
                    d.text((x0 + 16, y), "Diagnosis: " + line, font=font, fill=(255, 120, 120))
                    y += 25
                for line in describe_oracle(case):
                    d.text((x0 + 16, y), "Oracle: " + line, font=font, fill=(120, 170, 255))
                    y += 25
                y += 14
            sheet.save(OUT / f"{name}.png")
            print(name, label, len(group), "machines", flush=True)
            game.run("rendering.clear('')")
    finally:
        lab_session.release(game)
    return 0


if __name__ == "__main__":
    sys.exit(main())
