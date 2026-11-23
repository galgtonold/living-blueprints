"""Spot checks of the cause oracle in the real game: does making the change it names really make the machines do more?

For each design of tools/diagnosis_oracle_test.py (its oracle labels in .itest/diagnosis_oracle), the design is opened in the editor and wired up as
there, the game runs, and the crafts of the machines the oracle finds held back are counted. Then the oracle's biggest causes (on a machine's own
side, the kinds a player can change by building) are made in the world one at a time, the way a player would:
  inserter   the inserter replaced by the next faster one (inserter -> fast -> bulk)
  lane       every belt tile of the run one tier faster
  machine    the assembling machine one tier faster
and the crafts are counted again. A cause holds when the machines it should help do at least a few percent more; the change is undone after.

Usage: python tools/cause_spotcheck.py [name ...] [--causes N] [--kinds lane,machine,inserter]
"""
import json
import os
import pathlib
import sys

os.environ.setdefault("LB_INSTANCE", "t")

import fixture_test as fx  # noqa: E402
import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parent.parent
LABELS = t.ITEST / "diagnosis_oracle"
NO_BONUS = {"rails_one_inserter"}
FASTER = {"burner-inserter": "inserter", "inserter": "fast-inserter", "fast-inserter": "bulk-inserter",
          # (no long-handed inserter is faster: a fast one reaches a tile less, and the swap cut the line instead of speeding it up)
          "transport-belt": "fast-transport-belt", "fast-transport-belt": "express-transport-belt",
          "underground-belt": "fast-underground-belt", "fast-underground-belt": "express-underground-belt",
          "splitter": "fast-splitter", "fast-splitter": "express-splitter",
          "assembling-machine-1": "assembling-machine-2", "assembling-machine-2": "assembling-machine-3",
          "stone-furnace": "steel-furnace"}
WARM, WINDOW = 7200, 14400   # ticks: a settle after each change, then the count (a science pack takes 24 s, and more of an ingredient has to
                             # come along the belt first: a minute counted a craft or none)
HOLDS = 0.1                  # of the gain the oracle expects, at least this much seen in the game (its gain is for a limit raised 4 times;
                             # a faster building is 1.3 to 2.3 times: the question is whether the cause matters, not by how much)


def rates(game, window):
    """Crafts a second of every machine, by position, over `window` ticks."""
    before = {(m["x"], m["y"]): m["done"] for m in game.call("lab_crafts")}
    game.wait_ticks(window)
    after = game.call("lab_crafts")
    return {(m["x"], m["y"]): (m["done"] - before.get((m["x"], m["y"]), m["done"])) * 60 / window for m in after}


def near(rates_by_spot, key):
    """The rate of the machine at a spot (the nearest within half a tile), or None when no machine stands there: a miss counted as 0 crafts
    made every cause look as if it did nothing."""
    best = min(rates_by_spot, key=lambda k: (k[0] - key[0]) ** 2 + (k[1] - key[1]) ** 2, default=None)
    if best is None or (best[0] - key[0]) ** 2 + (best[1] - key[1]) ** 2 > 0.25:
        return None
    return rates_by_spot[best]


def places(cause, oracle, shift):
    """Where the buildings of a cause stand now (the oracle's positions moved by where the design opened this time)."""
    dx, dy = shift
    if cause["kind"] == "inserter" and cause.get("at"):
        return [(cause["at"]["x"] + dx, cause["at"]["y"] + dy)]
    if cause["kind"] == "lane":
        out = []
        for tile in cause.get("tiles", []):
            x, y = (float(v) for v in tile.split(","))
            out.append((x + 0.5 + dx, y + 0.5 + dy))
        return out
    if cause["kind"] == "machine":
        m = oracle["machines"].get(cause["key"], {})
        return [(m["x"] + dx, m["y"] + dy)] if "x" in m else []
    return []


LINE = """
local s = game.players[1].surface
local todo, seen, out = {}, {}, {}
for _, p in ipairs(%s) do
  local e = s.find_entities_filtered({ position = p, radius = 0.3, type = { 'transport-belt', 'underground-belt' } })[1]
  if e then todo[#todo + 1] = e end
end
while #todo > 0 do
  local e = table.remove(todo)
  if e.valid and not seen[e.unit_number] then
    seen[e.unit_number] = true
    out[#out + 1] = e.position.x .. ',' .. e.position.y
    local near = e.belt_neighbours
    for _, list in pairs({ near.inputs, near.outputs }) do
      for _, n in pairs(list) do
        if n.type == 'transport-belt' or n.type == 'underground-belt' then todo[#todo + 1] = n end
      end
    end
    if e.type == 'underground-belt' and e.neighbours then todo[#todo + 1] = e.neighbours end
  end
end
rcon.print(table.concat(out, ' '))
"""


def whole_line(game, spots):
    """The belts of the whole line through the given tiles (on along the belt both ways, through undergrounds, not past a splitter): the oracle
    names a run by the tiles of its passes only, and a line made faster in a few of its tiles is still as slow as the rest."""
    if not spots:
        return spots
    seeds = "{" + ",".join("{%s,%s}" % (x, y) for x, y in spots) + "}"
    text = game.run(LINE % seeds).strip()
    return [tuple(float(v) for v in pair.split(",")) for pair in text.split()] if text else spots


def main() -> int:
    argv = sys.argv[1:]
    per = int(argv[argv.index("--causes") + 1]) if "--causes" in argv else 3
    # (--kinds lane,machine: only these kinds of causes tried)
    kinds = tuple(argv[argv.index("--kinds") + 1].split(",")) if "--kinds" in argv else ("inserter", "lane", "machine")
    names = [a for a in argv if not a.startswith("--") and not a.isdigit()]
    designs = sorted(p for folder in ("fixtures", "scenarios") for p in (ROOT / "tools" / folder).glob("*.txt") if not names or p.stem in names)
    results = []
    rcon = t.start_server()
    game = t.Game(rcon)
    snapshot = None
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        snapshot = game.call("research_snapshot")
        for design in designs:
            label_file, model_file = LABELS / f"{design.stem}.causes.json", LABELS / f"{design.stem}.model.json"
            if not label_file.exists() or not model_file.exists():
                continue
            oracle, model = json.loads(label_file.read_text()), json.loads(model_file.read_text())
            causes = [c for c in oracle["causes"] if c["kind"] in kinds
                      and any(id not in c.get("demand", []) for id in c["helped"])][:per]
            if not causes or "origin" not in model:
                continue
            bonus = {"inserter": 0, "stack_inserter": 0, "belt_stack": 0} if design.parent.name == "scenarios" or design.stem in NO_BONUS \
                else {"inserter": 3, "stack_inserter": 11, "belt_stack": 3}
            game.call("research_set", bonus)
            fx.FIXTURES = design.parent
            design_id = fx.load(game, design.name)
            t.wait_until(lambda: game.call("lab_state").get("open"), 30)
            origin = game.call("lab_origin", design_id)
            shift = (origin["x"] - model["origin"]["x"], origin["y"] - model["origin"]["y"])
            game.wait_ticks(WARM)
            base = rates(game, WINDOW)
            held = [m for m in oracle["machines"].values() if m.get("held") and "x" in m]
            found = [m for m in held if near(base, (m["x"] + shift[0], m["y"] + shift[1])) is not None]
            print(f"{design.stem:<26} {len(found)}/{len(held)} held machines found; crafting now: "
                  f"{sum(1 for m in found if near(base, (m['x'] + shift[0], m['y'] + shift[1])) > 0)}", flush=True)
            if not found:
                results.append((design.stem, "-", "-", "machines not found", None))
                game.call("gui_click", "lb-discard")
                game.call("gui_click", "lb-do-discard")
                t.wait_until(lambda: not game.call("lab_state").get("open"), 30)
                continue
            for cause in causes:
                spots = places(cause, oracle, shift)
                if cause["kind"] == "lane":
                    spots = whole_line(game, spots)
                done = []
                for x, y in spots:
                    probe = game.run("local s = game.players[1].surface local e = s.find_entities_filtered({ position = { %s, %s }, radius = 0.3 })[1] "
                                     "rcon.print(e and e.name or '')" % (x, y)).strip()
                    faster = FASTER.get(probe)
                    if faster:
                        got = game.call("lab_replace", x, y, faster)
                        if got.get("now"):
                            done.append((x, y, probe))
                if not done:
                    results.append((design.stem, cause["kind"], cause["key"], "could not be built", None))
                    continue
                game.wait_ticks(WARM)
                now = rates(game, WINDOW)
                helped = []
                for machine_id in cause["helped"]:
                    m = oracle["machines"].get(machine_id, {})
                    if "x" not in m or machine_id in cause.get("demand", []):
                        continue
                    key = (m["x"] + shift[0], m["y"] + shift[1])
                    before, after = near(base, key), near(now, key)
                    if before is None or after is None:
                        continue
                    helped.append((machine_id, round(before, 3), round(after, 3), m["max"]))
                more = [h for h in helped if h[2] > h[1]]
                # (all the machines it should help together, against the oracle's gain for them: one machine's count over minutes is a few crafts)
                expected = sum(cause["helped"][h[0]] * h[3] for h in helped)
                seen = sum(h[2] - h[1] for h in helped)
                verdict = "holds" if expected > 0 and seen >= HOLDS * expected else ("partly" if seen > 0 else "not seen")
                results.append((design.stem, cause["kind"], cause["key"], verdict, helped[:4]))
                print(f"{design.stem:<26} {cause['kind']:<9} {str(cause['key'])[:22]:<22} {verdict:<10} "
                      f"seen {seen:.3f}/s of {expected:.3f}/s expected, {len(more)}/{len(helped)} machines more", flush=True)
                # (undone, for the next cause: the old buildings back)
                for x, y, name in done:
                    game.call("lab_replace", x, y, name)
                game.wait_ticks(600)
            game.call("gui_click", "lb-discard")
            game.call("gui_click", "lb-do-discard")
            t.wait_until(lambda: not game.call("lab_state").get("open"), 30)
    finally:
        if snapshot:
            game.call("research_restore", snapshot)
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    held = [r for r in results if r[3] == "holds"]
    tried = [r for r in results if r[3] in ("holds", "partly", "not seen")]
    print(f"\n{len(held)} of {len(tried)} causes tried in the game hold, {sum(1 for r in tried if r[3] == 'partly')} partly "
          f"({len(results) - len(tried)} could not be built or found).")
    (LABELS / "spotcheck.json").write_text(json.dumps(results, indent=1, default=str))
    return 0


if __name__ == "__main__":
    sys.exit(main())
