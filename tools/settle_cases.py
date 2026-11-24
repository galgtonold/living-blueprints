"""Hard cases for the settling of the solver (core/flow.lua), offline, each against its long-run answer worked out on its own.

Each case is a small graph built with the solver's own API (lanes in belt order, supplies, inserters, machines with a recipe, chests, drains,
dead ends, loops) and a linear program for its highest long-run steady state: the machines' speeds, the inserters' rates and the lanes' room
are limits, and every item balances - what is made is used or leaves at a drain; nothing piles up anywhere else in the long run. Compared are
the crafts of each recipe (the long run fixes those; which machine of a row gets more is the belts' order). The families:

  hold      machines that hold each other down: makers whose products only the next machines take, which wait for them (gears and belts)
  multi     the same with three or more items on shared belts (cable, circuits, gears)
  chest     the hold through a chest between the machines (the mall)
  catalyst  a loop with a catalyst that comes back short of whole (a saw back 99 times in 100, topped up by a saw maker; none, or its
            way back blocked)
  grades    grades of an ore made better, with byproducts going back to a grade before (as in Pyanodon's ore processing)

Usage: python tools/settle_cases.py [--match TEXT] [--work N] [--verbose]
"""
import pathlib
import sys
import time

import numpy as np
from lupa import LuaRuntime
from scipy.optimize import linprog

ROOT = pathlib.Path(__file__).resolve().parent.parent
TOLERANCE = 0.02   # of the truth (or of 1 craft a second, when the truth is small)

# A case: lanes (each a list of steps in belt order: ("tap", machine, rate), ("drop", machine, rate[, {item: True} it only puts down])), what feeds each lane
# (a supply {item: rate}, or None), how it ends ("drain", "dead", or ("into", other lane) for a loop or a side-load), machines {id: recipe},
# recipes {name: (time, inputs {item: n}, outputs {item: n})}, machine speed, lane capacity, and which recipes to compare.
LUA = r"""
local flow = require('core.flow')
return function(case)
  local g = flow.graph()
  local cap = case.capacity or 7.5
  local recipes = case.recipes
  for id, recipe_name in pairs(case.machines) do
    local r = recipes[recipe_name]
    g:machine(id, { inputs = r.inputs, outputs = r.outputs, time = r.time, speed = case.speed or 1, store = r.store or false })
  end
  local n = 0
  local function edge(cap_here)
    n = n + 1
    local id = 'e' .. n
    g:edge(id, cap_here or cap)
    return id
  end
  local heads, tails = {}, {}
  for _, lane in ipairs(case.lanes) do
    local first = edge(lane.capacity)
    heads[lane.name] = first
    if lane.supply then
      g:source('src_' .. lane.name, { items = lane.supply, out = first })
    else
      g:source('empty_' .. lane.name, { items = {}, out = first })
    end
    local here = first
    for i, step in ipairs(lane.steps or {}) do
      local after = edge(lane.capacity)
      local kind, machine, rate = step[1], step[2], step[3]
      if kind == 'tap' then
        g:tap(lane.name .. '_t' .. i, { from = here, to = after, machine = machine, rate = rate, group = lane.name .. '_g' .. i })
      else
        -- (a drop's fourth part: the only items it puts down, as a filter inserter)
        g:drop(lane.name .. '_d' .. i, { from = here, to = after, machine = machine, rate = rate, group = lane.name .. '_g' .. i, only = step[4] })
      end
      here = after
    end
    tails[lane.name] = here
  end
  for _, lane in ipairs(case.lanes) do
    local tail = tails[lane.name]
    if lane.ends == 'drain' then
      g:sink('drain_' .. lane.name, { from = tail, drain = true })
    elseif not lane.into and (lane.ends == 'dead' or lane.ends == nil) then
      g:sink('end_' .. lane.name, { from = tail, drain = false })
    end
  end
  -- (a lane that goes on into another: its tail joins the other's head - a loop when it is itself, or comes round)
  for _, lane in ipairs(case.lanes) do
    if lane.into then
      local target = heads[lane.into]
      -- the source of the target lane is replaced by a merge of what comes round and what it was fed
      local fed = edge()
      g.nodes['src_' .. lane.into] = nil
      g.nodes['empty_' .. lane.into] = nil
      for i, id in ipairs(g.order) do if id == 'src_' .. lane.into or id == 'empty_' .. lane.into then table.remove(g.order, i) break end end
      local target_lane
      for _, l in ipairs(case.lanes) do if l.name == lane.into then target_lane = l end end
      g:source('feed_' .. lane.into, { items = target_lane.supply or {}, out = fed })
      g:merge('loop_' .. lane.name, { main = tails[lane.name], side = fed, to = target })
    end
  end
  local r = flow.solve(g, { work = case.work, start = case.start, fixed = case.fixed })
  local out = { machines = {}, unsettled = false, iterations = r.iterations }
  for _, note in ipairs(r.notes or {}) do if note.kind == 'unsettled' then out.unsettled = true end end
  for id, m in pairs(r.machines) do out.machines[id] = { crafts = m.crafts, why = tostring(m.limited_by) } end
  return out
end
"""


def to_lua(lua, value):
    if isinstance(value, dict):
        return lua.table_from({k: to_lua(lua, v) for k, v in value.items()})
    if isinstance(value, (list, tuple)):
        return lua.table_from([to_lua(lua, v) for v in value])
    return value


def to_py(value):
    if hasattr(value, "items"):
        keys = list(value.keys())
        if keys and all(isinstance(k, int) for k in keys):
            return [to_py(value[k]) for k in sorted(keys)]
        return {k: to_py(v) for k, v in value.items()}
    return value


def truth(case: dict) -> dict:
    """The highest long-run steady state, by linear programming: crafts per machine, maximising what reaches the drains (weighted by the
    case's `value`, else every item 1). Lanes: what flows on a lane between two steps is what came onto it before, less what was taken; at
    most the lane's room. Items balance: nothing is left anywhere but at a drain (dead ends and loops hold nothing in the long run)."""
    machines = sorted(case["machines"])
    recipes = case["recipes"]
    speed = case.get("speed", 1)
    items = sorted({i for r in recipes.values() for side in (r["inputs"], r["outputs"]) for i in side}
                   | {i for lane in case["lanes"] for i in (lane.get("supply") or {})})
    # variables: crafts per machine, then per lane step and item the amount moved by that step (taken or put), then what each supply gives
    var = {}
    for m in machines:
        var[("c", m)] = len(var)
    for li, lane in enumerate(case["lanes"]):
        for si, step in enumerate(lane.get("steps") or []):
            for item in items:
                var[("s", li, si, item)] = len(var)
        for item in (lane.get("supply") or {}):
            var[("src", li, item)] = len(var)
        # (what comes round from the end of a lane that goes on into another, or into itself)
        if lane.get("into"):
            for item in items:
                var[("round", li, item)] = len(var)
    nvar = len(var)
    a_ub, b_ub, a_eq, b_eq = [], [], [], []
    bounds = [(0, None)] * nvar
    for m in machines:
        r = recipes[case["machines"][m]]
        bounds[var[("c", m)]] = (0, speed / r["time"])
    for li, lane in enumerate(case["lanes"]):
        for item, rate in (lane.get("supply") or {}).items():
            bounds[var[("src", li, item)]] = (0, rate)
    # flow on a lane after each step, per item: supply (and what comes round into it) + puts - takes; >= 0, and the total at most the room
    def flow_after(li, upto, item):
        row = np.zeros(nvar)
        lane = case["lanes"][li]
        if item in (lane.get("supply") or {}):
            row[var[("src", li, item)]] += 1
        # (what comes round from lanes that go on into this one: a variable of its own, equal to what leaves their end, see below)
        for lj, other in enumerate(case["lanes"]):
            if other.get("into") == lane["name"]:
                row[var[("round", lj, item)]] += 1
        for si, step in enumerate((lane.get("steps") or [])[:upto]):
            row[var[("s", li, si, item)]] += 1 if step[0] == "drop" else -1
        return row
    for li, lane in enumerate(case["lanes"]):
        cap = lane.get("capacity", case.get("capacity", 7.5))
        steps = lane.get("steps") or []
        for upto in range(len(steps) + 1):
            total = np.zeros(nvar)
            for item in items:
                row = flow_after(li, upto, item)
                a_ub.append(-row)
                b_ub.append(0)
                total += row
            a_ub.append(total)
            b_ub.append(cap)
        if lane.get("into"):
            for item in items:
                row = flow_after(li, len(steps), item)
                row[var[("round", li, item)]] -= 1
                a_eq.append(row)
                b_eq.append(0)
        # (a lane that ends nowhere holds nothing in the long run: what reaches its end is nothing; a lane into another hands it on)
        if lane.get("ends") == "dead" and not lane.get("into"):
            for item in items:
                a_eq.append(flow_after(li, len(steps), item))
                b_eq.append(0)
    # each step: an inserter moves at most its rate, only what the machine takes (a tap) or makes (a drop)
    for li, lane in enumerate(case["lanes"]):
        for si, step in enumerate(lane.get("steps") or []):
            kind, m, rate = step[0], step[1], step[2]
            r = recipes[case["machines"][m]]
            row = np.zeros(nvar)
            for item in items:
                only = step[3] if len(step) > 3 else None
                if (kind == "tap" and item in r["inputs"]) or (kind == "drop" and item in r["outputs"] and (not only or item in only)):
                    row[var[("s", li, si, item)]] = 1
                else:
                    bounds[var[("s", li, si, item)]] = (0, 0)
            a_ub.append(row)
            b_ub.append(rate)
    # each machine: takes exactly what its crafts use, puts exactly what they make
    for m in machines:
        r = recipes[case["machines"][m]]
        for item in items:
            taken, put = np.zeros(nvar), np.zeros(nvar)
            for li, lane in enumerate(case["lanes"]):
                for si, step in enumerate(lane.get("steps") or []):
                    if step[1] == m:
                        (taken if step[0] == "tap" else put)[var[("s", li, si, item)]] = 1
            if item in r["inputs"]:
                row = taken.copy()
                row[var[("c", m)]] -= r["inputs"][item]
                a_eq.append(row)
                b_eq.append(0)
            if item in r["outputs"]:
                row = put.copy()
                row[var[("c", m)]] -= r["outputs"][item]
                a_eq.append(row)
                b_eq.append(0)
    # objective: what reaches the drains, by value
    value = case.get("value", {})
    c = np.zeros(nvar)
    for li, lane in enumerate(case["lanes"]):
        if lane.get("ends") == "drain":
            for item in items:
                c -= value.get(item, 1) * flow_after(li, len(lane.get("steps") or []), item)
    result = linprog(c, A_ub=np.array(a_ub) if a_ub else None, b_ub=b_ub or None, A_eq=np.array(a_eq) if a_eq else None,
                     b_eq=b_eq or None, bounds=bounds, method="highs")
    if not result.success:
        return {"error": result.message}
    return {m: float(result.x[var[("c", m)]]) for m in machines}


def recipe(time, inputs, outputs, store=False):
    return {"time": time, "inputs": inputs, "outputs": outputs, "store": store}


GEAR = recipe(0.5, {"iron-plate": 2}, {"iron-gear-wheel": 1})
BELT = recipe(0.5, {"iron-plate": 1, "iron-gear-wheel": 1}, {"transport-belt": 2})
CABLE = recipe(0.5, {"copper-plate": 1}, {"copper-cable": 2})
CIRCUIT = recipe(0.5, {"iron-plate": 1, "copper-cable": 3}, {"electronic-circuit": 1})
INSERTER = recipe(0.5, {"iron-plate": 1, "iron-gear-wheel": 1, "electronic-circuit": 1}, {"inserter": 1})


def gears_and_belts(gears: int, belts: int, iron=7.5, rate=2.3, name=None):
    """Gear makers first on the iron belt, belt makers after them taking iron and the gears; belts to a drain."""
    machines = {f"g{i}": "gear" for i in range(gears)} | {f"b{i}": "belt" for i in range(belts)}
    return {"name": name or f"hold: {gears} gear makers, then {belts} belt makers, iron {iron}",
            "recipes": {"gear": GEAR, "belt": BELT}, "machines": machines,
            "lanes": [{"name": "iron", "supply": {"iron-plate": iron}, "ends": "dead",
                       "steps": [("tap", f"g{i}", rate) for i in range(gears)] + [("tap", f"b{i}", rate) for i in range(belts)]},
                      {"name": "gears", "ends": "dead",
                       "steps": [("drop", f"g{i}", rate) for i in range(gears)] + [("tap", f"b{i}", rate) for i in range(belts)]},
                      {"name": "belts", "ends": "drain", "steps": [("drop", f"b{i}", rate) for i in range(belts)]}],
            "compare": ["gear", "belt"]}


def circuits_and_inserters(cables=3, circuits=3, gears=2, inserters=4, iron=7.5, copper=7.5, rate=2.3):
    """Three items on shared belts: copper to cable makers; iron past gear makers to circuit makers (which take the cable) and on to inserter
    makers (which take iron, gears and circuits); inserters to a drain. Each maker can only get rid of what the next ones take."""
    m = {f"k{i}": "cable" for i in range(cables)} | {f"c{i}": "circuit" for i in range(circuits)} | {f"g{i}": "gear" for i in range(gears)} \
        | {f"n{i}": "inserter" for i in range(inserters)}
    return {"name": f"multi: {cables} cable, {gears} gear, {circuits} circuit, {inserters} inserter makers",
            "recipes": {"cable": CABLE, "circuit": CIRCUIT, "gear": GEAR, "inserter": INSERTER}, "machines": m,
            "lanes": [{"name": "copper", "supply": {"copper-plate": copper}, "ends": "dead", "steps": [("tap", f"k{i}", rate) for i in range(cables)]},
                      {"name": "iron", "supply": {"iron-plate": iron}, "ends": "dead",
                       "steps": [("tap", f"g{i}", rate) for i in range(gears)] + [("tap", f"c{i}", rate) for i in range(circuits)]
                       + [("tap", f"n{i}", rate) for i in range(inserters)]},
                      {"name": "cable", "ends": "dead",
                       "steps": [("drop", f"k{i}", rate) for i in range(cables)] + [("tap", f"c{i}", rate) for i in range(circuits)]},
                      {"name": "parts", "ends": "dead",
                       "steps": [("drop", f"g{i}", rate) for i in range(gears)] + [("drop", f"c{i}", rate) for i in range(circuits)]
                       + [("tap", f"n{i}", rate) for i in range(inserters)]},
                      {"name": "out", "ends": "drain", "steps": [("drop", f"n{i}", rate) for i in range(inserters)]}],
            "compare": ["cable", "gear", "circuit", "inserter"]}


def belts_through_chest(rate=2.3, iron=7.5):
    """The mall: gear makers on an iron belt, a belt maker after them whose belts go by inserter into a chest, the maker of underground belts
    taking them out of the chest and iron from the belt; underground belts to a drain."""
    UG = recipe(1, {"iron-plate": 10, "transport-belt": 5}, {"underground-belt": 2})
    CHEST = recipe(1e-3, {"transport-belt": 1}, {"transport-belt": 1}, store=True)
    return {"name": "chest: gears, a belt maker into a chest, underground belts out of it",
            "recipes": {"gear": GEAR, "belt": BELT, "ug": UG, "chest": CHEST},
            "machines": {"g0": "gear", "g1": "gear", "b0": "belt", "x": "chest", "u0": "ug"},
            "lanes": [{"name": "iron", "supply": {"iron-plate": iron}, "ends": "dead",
                       "steps": [("tap", "g0", rate), ("tap", "g1", rate), ("tap", "b0", rate), ("tap", "u0", rate)]},
                      {"name": "gears", "ends": "dead", "steps": [("drop", "g0", rate), ("drop", "g1", rate), ("tap", "b0", rate)]},
                      {"name": "hand1", "ends": "dead", "capacity": rate, "steps": [("drop", "b0", rate), ("tap", "x", rate)]},
                      {"name": "hand2", "ends": "dead", "capacity": rate, "steps": [("drop", "x", rate), ("tap", "u0", rate)]},
                      {"name": "out", "ends": "drain", "steps": [("drop", "u0", rate)]}],
            "compare": ["gear", "belt", "ug"]}


def saw_loop(saw_makers=1, back=0.99, blocked=False, rate=2.3, iron=7.5):
    """A catalyst that comes back short of whole: wood made from logs with a saw, which comes back 99 times in 100 onto a loop that brings it
    to the next craft; a saw maker tops the loop up (`saw_makers` 0: none, the loop runs dry). `blocked`: the saws that come back go to a belt
    that ends, not back into the loop (the inserter set the wrong way)."""
    WOOD = recipe(1, {"log": 1, "saw": 1}, {"wood": 4, "saw": back})
    SAW = recipe(5, {"iron-plate": 2}, {"saw": 1})
    SAW_ONLY = {"saw": True}  # (filter inserters: the saws one way, the wood the other)
    m = {f"w{i}": "wood" for i in range(3)} | {f"s{i}": "saw_maker" for i in range(saw_makers)}
    saws = {"name": "saws", "steps": [("drop", f"s{i}", rate) for i in range(saw_makers)]
            + [("tap", f"w{i}", rate) for i in range(3)] + ([] if blocked else [("drop", f"w{i}", rate, SAW_ONLY) for i in range(3)])}
    if blocked:
        saws["ends"] = "dead"
    else:
        saws["into"] = "saws"
        saws["ends"] = None
    lanes = [{"name": "logs", "supply": {"log": 15}, "ends": "dead", "steps": [("tap", f"w{i}", rate) for i in range(3)]},
             {"name": "iron", "supply": {"iron-plate": iron}, "ends": "dead", "steps": [("tap", f"s{i}", rate) for i in range(saw_makers)]},
             saws,
             {"name": "wood", "ends": "drain", "steps": [("drop", f"w{i}", rate, {"wood": True}) for i in range(3)]}]
    if blocked:
        lanes.append({"name": "lost_saws", "ends": "dead", "steps": [("drop", f"w{i}", rate, SAW_ONLY) for i in range(3)]})
    case = {"name": f"catalyst: saw back {back:.2f}, {saw_makers} saw maker(s){', saws sent away' if blocked else ''}"
                    f"{f', iron {iron:g} a second' if iron != 7.5 else ''}",
            "recipes": {"wood": WOOD, "saw_maker": SAW}, "machines": m, "lanes": lanes, "compare": ["wood", "saw_maker"],
            "value": {"saw": 0}}
    if saw_makers and not blocked and iron >= 7.5:
        # A saw maker that can put more saws onto the closed loop than it loses fills it, and full it jams: the plank makers cannot put their
        # saws back and stop (tools/loop_validation.py: every machine at nothing after an hour of game time). The long-run balance would have it
        # held to what the loop loses; the game has it take the gaps the others need.
        case["game"] = {name: 0.0 for name in m}
    return case


def grades(rate=2.3):
    """Ore grades made better, with byproducts back to the first grade (as in Pyanodon's ore processing): grade 1 from outside; two machines
    make grade 2 from grade 1 (and give some grade 1 back), two make grade 3 from grade 2 (and give grade 1 back); grade 1 that comes back
    joins the belt the outside grade 1 comes on, ahead of the first machines. Grade 3 to a drain."""
    UP1 = recipe(2, {"ore-1": 4}, {"ore-2": 2, "ore-1": 1})
    UP2 = recipe(2, {"ore-2": 3}, {"ore-3": 1, "ore-1": 1})
    m = {"a0": "up1", "a1": "up1", "c0": "up2", "c1": "up2"}
    ONE = {"ore-1": True}  # (filter inserters: each grade onto its own belt)
    return {"name": "grades: ore 1 -> 2 (some 1 back), 2 -> 3 (1 back), on a loop back to the start",
            "recipes": {"up1": UP1, "up2": UP2}, "machines": m,
            "lanes": [{"name": "ore1", "supply": {"ore-1": 3}, "into": "ore1",
                       "steps": [("tap", "a0", rate), ("tap", "a1", rate), ("drop", "a0", rate, ONE), ("drop", "a1", rate, ONE),
                                 ("drop", "c0", rate, ONE), ("drop", "c1", rate, ONE)]},
                      {"name": "ore2", "ends": "dead", "steps": [("drop", "a0", rate, {"ore-2": True}), ("drop", "a1", rate, {"ore-2": True}),
                                                                 ("tap", "c0", rate), ("tap", "c1", rate)]},
                      {"name": "ore3", "ends": "drain", "steps": [("drop", "c0", rate, {"ore-3": True}), ("drop", "c1", rate, {"ore-3": True})]}],
            "compare": ["up1", "up2"]}


def cases():
    return [gears_and_belts(4, 4), gears_and_belts(2, 6), gears_and_belts(6, 2), gears_and_belts(3, 3, iron=4.0),
            gears_and_belts(4, 4, rate=0.83, name="hold: 4 gear, 4 belt makers, slow inserters"),
            circuits_and_inserters(), circuits_and_inserters(cables=2, circuits=4, gears=1, inserters=6),
            belts_through_chest(),
            saw_loop(1), saw_loop(0), saw_loop(1, blocked=True), saw_loop(2, back=0.9), saw_loop(1, iron=0.02),
            grades()]


def main() -> int:
    argv = sys.argv[1:]
    match = argv[argv.index("--match") + 1] if "--match" in argv else None
    work = int(argv[argv.index("--work") + 1]) if "--work" in argv else 200000
    verbose = "--verbose" in argv
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("package.path = package.path .. ';%s/?.lua'" % ROOT.as_posix())
    lua.execute("FLOW_NO_PROBE = true")
    solve = lua.execute(LUA)
    good = 0
    chosen = [c for c in cases() if not match or match in c["name"]]
    for case in chosen:
        # (a case can carry what the game does instead, where the long-run balance is not what happens: a loop that jams)
        want = case.get("game") or truth(case)
        if "error" in want:
            print(f"{case['name'][:70]:<70} truth: {want['error']}")
            continue
        started = time.time()
        extra = {"start": want} if "--from-truth" in argv else {"fixed": want} if "--check-truth" in argv else {}
        got = to_py(solve(to_lua(lua, dict(case, work=work, **extra))))
        if "--check-truth" in argv:
            # (the truth's crafts evaluated in one round of the solver: what each machine really gets at them)
            short = [(m, round(want[m], 3), got["machines"][m]["why"]) for m in sorted(case["machines"])
                     if got["machines"][m]["why"] not in ("speed", "nil") and want[m] > 1e-6]
            print(f"    {case['name'][:60]}: machines the round model cannot give the truth's crafts: {short}")
        seconds = time.time() - started
        rows, ok = [], True
        for name in case["compare"]:
            ids = [m for m, r in case["machines"].items() if r == name]
            have = sum(got["machines"][m]["crafts"] for m in ids)
            should = sum(want[m] for m in ids)
            fine = abs(have - should) <= TOLERANCE * max(should, 1)
            ok = ok and fine
            rows.append(f"{name} {have:.2f}/{should:.2f}{'' if fine else ' X'}")
        good += ok
        print(f"{'ok ' if ok else 'BAD'} {case['name'][:66]:<66} {'  '.join(rows)}  [{got['iterations']} rounds"
              f"{', unsettled' if got['unsettled'] else ''}, {seconds * 1000:.0f} ms]")
        if verbose and not ok:
            for m in sorted(case["machines"]):
                print(f"      {m:<4} {case['machines'][m]:<10} solver {got['machines'][m]['crafts']:.3f} ({got['machines'][m]['why']})"
                      f"  truth {want[m]:.3f}")
    print(f"\n{good} of {len(chosen)} cases at their long-run answer (within {TOLERANCE:.0%})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
