"""The cause oracle: what really holds each machine of a design back, found the slow and sure way. The solver is run on the design's flow graph
(.itest/flow_truth/*.lua, saved by tools/flow_validation.py; or any graph file given), then once more for every limit of the design with that limit
raised: an inserter (all inserters of one hand group) four times as fast, a lane of a belt run four times as wide, a machine four times as fast.
A limit whose raising makes a machine that is held back do more is a cause of that machine; how much more the machines do in all is what it costs.

Offline, in Python with the solver loaded through lupa (as tools/flow_offline.py): no game, minutes for the whole corpus. The answers are kept next to
each graph as <graph>.causes.json, and are the labels the diagnosis is measured against (see tools/cause_compare.py).

A machine held back that no single raised limit helps is "joint" when raising every limit near it at once does (two limits at once, each alone gains
nothing), else "unexplained" (the solver's steady state is below what the limits allow, or a loop holds itself down).

Usage: python tools/cause_oracle.py [--match TEXT] [--graph FILE] [--limit N] [--force] [--with-model] [--workers N] [--verbose]
"""
import json
import os
import pathlib
import sys
import time

from lupa import LuaRuntime

ROOT = pathlib.Path(__file__).resolve().parent.parent
TRUTH = ROOT / ".itest" / ("flow_truth" if os.environ.get("FLOW_SOURCE", "flow_blueprints") == "flow_blueprints" else "flow_truth_" + os.environ["FLOW_SOURCE"])

FACTOR = 4
HELD = 0.95          # a machine below this share of its max is held back
GAIN = 0.02          # a machine helped by a raised limit does at least this share of its max more
WORK = 400000        # the solver's budget for each run: generous, the oracle has time

LUA = r"""
local flow = require('core.flow')
local oracle = {}

local function load(path)
  return dofile(path)
end

local function solve(g)
  local r = flow.solve(g, { work = WORK })
  local out = { machines = {}, lanes = {}, unsettled = false, lost = #(r.lost or {}) }
  for id, m in pairs(r.machines) do
    out.machines[id] = { crafts = m.crafts, max = m.max, why = tostring(m.limited_by) }
  end
  out.items = {}
  for id, lane in pairs(r.lanes or {}) do
    out.lanes[id] = lane.total or 0
    local items = {}
    for item, rate in pairs(lane.flow or {}) do
      if rate > 1e-6 then items[#items + 1] = item end
    end
    out.items[id] = items
  end
  for _, note in ipairs(r.notes or {}) do
    if note.kind == "unsettled" then out.unsettled = true end
  end
  return out
end

-- The limits of a graph: inserter hand groups (taps and drops with a rate, by group), lane runs (lanes joined by plain passes), machines.
function oracle.limits(path)
  local g = load(path)
  local parent = {}
  local function find(e)
    while parent[e] and parent[e] ~= e do e = parent[e] end
    return e
  end
  for id in pairs(g.edges) do parent[id] = id end
  for _, id in ipairs(g.order) do
    local node = g.nodes[id]
    if node.kind == "pass" and node.spec.from and node.spec.to and g.edges[node.spec.from] and g.edges[node.spec.to] then
      local a, b = find(node.spec.from), find(node.spec.to)
      if a ~= b then parent[b] = a end
    end
  end
  local runs = {}
  for id, edge in pairs(g.edges) do
    if edge.capacity and edge.capacity < 1e5 then
      local root = find(id)
      runs[root] = runs[root] or {}
      table.insert(runs[root], id)
    end
  end
  local groups = {}
  for _, id in ipairs(g.order) do
    local node = g.nodes[id]
    if (node.kind == "tap" or node.kind == "drop") and node.spec.rate then
      local key = node.spec.group or id
      groups[key] = groups[key] or {}
      table.insert(groups[key], id)
    end
  end
  local list = {}
  for key, nodes in pairs(groups) do
    local first = g.nodes[nodes[1]].spec
    list[#list + 1] = { kind = "inserter", key = key, members = nodes, machine = first.machine, at = first.at, inserter = first.inserter,
      side = g.nodes[nodes[1]].kind == "tap" and "in" or "out" }
  end
  -- (where each lane of a run lies: the belt tiles its passes name)
  local where_of = {}
  for _, id in ipairs(g.order) do
    local node = g.nodes[id]
    if node.kind == "pass" and node.spec.where then
      where_of[node.spec.from] = where_of[node.spec.from] or node.spec.where
      where_of[node.spec.to] = where_of[node.spec.to] or node.spec.where
    end
  end
  for root, edges in pairs(runs) do
    local tiles, seen = {}, {}
    for _, edge in ipairs(edges) do
      local w = where_of[edge]
      if w and not seen[w] then seen[w] = true tiles[#tiles + 1] = w end
    end
    list[#list + 1] = { kind = "lane", key = root, members = edges, capacity = g.edges[root].capacity, tiles = tiles }
  end
  for id in pairs(g.machines) do
    list[#list + 1] = { kind = "machine", key = id, members = { id } }
  end
  -- (and what is not a capacity: belts that end where nothing takes anything, all given a taker at once; and each item the machines take that
  -- nothing in the design brings, given to them where they are)
  local ends = {}
  for _, id in ipairs(g.order) do
    local node = g.nodes[id]
    if node.kind == "sink" and node.spec.drain == false and not node.spec.hand then
      ends[#ends + 1] = id
    end
  end
  for _, id in ipairs(ends) do
    list[#list + 1] = { kind = "dead_ends", key = id, members = { id }, lane = g.nodes[id].spec.from }
  end
  -- (and each item the machines take, brought to all of them in plenty: what more of it would do, whether it comes from outside or is made
  -- here by too few machines)
  local missing = {}
  for _, m in pairs(g.machines) do
    for item in pairs(m.inputs or {}) do
      if not missing[item] then
        missing[item] = true
        list[#list + 1] = { kind = "missing", key = item, members = { item } }
      end
    end
  end
  return list
end

-- A machine's own side of the graph: the lanes that bring its ingredients (back from its taps, through belts only, to where they begin or a
-- machine puts onto them) and the lanes that take its products (on from its drops, through belts only, to where they end or a machine takes
-- from them); its own inserter groups; and the dead ends its products reach. By belts: passes, splitters, joins, merges, and the lane going on
-- past another machine's tap or drop.
function oracle.sides(path)
  local g = load(path)
  local into, out_of = {}, {}   -- lane -> nodes that write it, nodes that read it
  local function inputs_of(node)
    local spec = node.spec
    if node.kind == "merge" then return { spec.main, spec.side } end
    if node.kind == "join" then return { spec.a, spec.b } end
    return { spec.from }
  end
  local function outputs_of(node)
    local spec = node.spec
    if node.kind == "splitter" then return spec.to or {} end
    if node.kind == "source" then return { spec.out } end
    return { spec.to }
  end
  for _, id in ipairs(g.order) do
    local node = g.nodes[id]
    for _, lane in ipairs(inputs_of(node)) do if lane then out_of[lane] = out_of[lane] or {} table.insert(out_of[lane], id) end end
    for _, lane in ipairs(outputs_of(node)) do if lane then into[lane] = into[lane] or {} table.insert(into[lane], id) end end
  end
  local sides = {}
  for machine in pairs(g.machines) do
    local lanes, groups, ends = {}, {}, {}
    local todo = {}
    for _, id in ipairs(g.order) do
      local node = g.nodes[id]
      if (node.kind == "tap" or node.kind == "drop") and node.spec.machine == machine then
        groups[node.spec.group or id] = true
        if node.kind == "tap" then
          todo[#todo + 1] = { lane = node.spec.from, back = true }
        else
          todo[#todo + 1] = { lane = node.spec.to, back = false }
        end
      end
    end
    local seen = {}
    while #todo > 0 do
      local step = table.remove(todo)
      local key = tostring(step.back) .. step.lane
      if step.lane and not seen[key] then
        seen[key] = true
        lanes[step.lane] = true
        local nodes = step.back and into[step.lane] or out_of[step.lane] or {}
        for _, id in ipairs(nodes) do
          local node = g.nodes[id]
          if node.kind == "sink" and node.spec.drain == false and not node.spec.hand then
            ends[id] = true
          elseif node.kind == "pass" or node.kind == "splitter" or node.kind == "merge" or node.kind == "join"
              or ((node.kind == "tap" or node.kind == "drop") and node.spec.machine ~= machine) then
            -- (on along the belt: a tap or drop of another machine lets the lane go on)
            local next_lanes = step.back and inputs_of(node) or outputs_of(node)
            if node.kind == "tap" or node.kind == "drop" then
              next_lanes = { step.back and node.spec.from or node.spec.to }
            end
            for _, lane in ipairs(next_lanes) do
              todo[#todo + 1] = { lane = lane, back = step.back }
            end
          end
        end
      end
    end
    sides[machine] = { lanes = lanes, groups = groups, ends = ends }
  end
  return sides
end

-- Solves the graph with the given limits raised (a list of { kind, members }), or as it is.
function oracle.solve(path, raised)
  local g = load(path)
  for _, limit in ipairs(raised or {}) do
    for _, member in ipairs(limit.members) do
      if limit.kind == "inserter" then
        g.nodes[member].spec.rate = g.nodes[member].spec.rate * FACTOR
      elseif limit.kind == "lane" then
        g.edges[member].capacity = g.edges[member].capacity * FACTOR
      elseif limit.kind == "machine" then
        local m = g.machines[member]
        m.max = m.max * FACTOR
        if m.base_max then m.base_max = m.base_max * FACTOR end
      elseif limit.kind == "dead_ends" then
        g.nodes[member].spec.drain = true
      elseif limit.kind == "missing" then
        -- (brought to every machine that takes it: a supply of its own with an inserter of its own straight into the machine)
        local n = 0
        for id, m in pairs(g.machines) do
          if m.inputs and m.inputs[member] and (limit.only == nil or limit.only == id) then
            n = n + 1
            local tag = "oracle_" .. member .. "_" .. n
            g:edge(tag .. "_in", 1e9)
            g:edge(tag .. "_out", 1e9)
            g:source(tag .. "_supply", { items = { [member] = 1e9 }, out = tag .. "_in" })
            g:tap(tag .. "_tap", { from = tag .. "_in", to = tag .. "_out", machine = id, rate = 1e9, group = tag })
            g:sink(tag .. "_drain", { drain = true, from = tag .. "_out" })
          end
        end
      end
    end
  end
  return solve(g)
end

-- What a limit uses now: the most any lane of a run carries; what the inserters of a group move (the lane after a tap carries what it did not
-- take, the lane after a drop what it put down too), against their rate.
function oracle.use(path, limit, lanes)
  if limit.kind == "lane" then
    local most = 0
    for _, member in ipairs(limit.members) do
      most = math.max(most, lanes[member] or 0)
    end
    return most
  end
  local g = load(path)
  local moved, rate = 0, 0
  for _, member in ipairs(limit.members) do
    local spec = g.nodes[member].spec
    moved = moved + math.abs((lanes[spec.to] or 0) - (lanes[spec.from] or 0))
    rate = math.max(rate, spec.rate or 0)
  end
  return moved, rate
end

return oracle
"""


def to_py(value):
    if hasattr(value, "items"):
        keys = list(value.keys())
        if keys and all(isinstance(k, int) for k in keys) and sorted(keys) == list(range(1, len(keys) + 1)):
            return [to_py(value[k]) for k in sorted(keys)]
        return {k: to_py(v) for k, v in value.items()}
    return value


def to_lua(lua, value):
    if isinstance(value, dict):
        return lua.table_from({k: to_lua(lua, v) for k, v in value.items()})
    if isinstance(value, list):
        return lua.table_from([to_lua(lua, v) for v in value])
    return value


def make_runtime():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("package.path = package.path .. ';%s/?.lua'" % ROOT.as_posix())
    lua.execute("FLOW_NO_PROBE = true")
    lua.execute("FACTOR = %d WORK = %d" % (FACTOR, WORK))
    return lua, lua.execute(LUA)


def held(machine):
    return machine["max"] > 0 and machine["crafts"] < machine["max"] * HELD


RUNTIME = None


def runtime():
    global RUNTIME
    if RUNTIME is None:
        RUNTIME = make_runtime()
    return RUNTIME


def prepare(path: pathlib.Path) -> dict:
    """The design as it is: the machines, which are held back, and the limits worth raising (those used at least half)."""
    lua, oracle = runtime()
    started = time.time()
    base = to_py(oracle.solve(str(path), None))
    machines = base["machines"]
    try:
        where = to_py(lua.eval("function(p) return dofile(p).where end")(str(path))) or {}
    except Exception:
        where = {}
    # (only machines of the design: the graph has stand-ins too, a chest is a "machine" that takes anything)
    held_ids = sorted(id for id, m in machines.items() if held(m) and id in where)
    recipes = to_py(lua.eval("function(p) local g = dofile(p) local out = {} for id, m in pairs(g.machines) do "
                             "local i, o = {}, {} for k in pairs(m.inputs or {}) do i[#i + 1] = k end for k in pairs(m.outputs or {}) do o[#o + 1] = k end "
                             "out[id] = { inputs = i, outputs = o } end return out end")(str(path))) or {}
    limits = to_py(oracle.limits(str(path)))
    sides = {}
    for machine, side in (to_py(oracle.sides(str(path))) or {}).items():
        if True:  # (every machine: a held one's makers have sides too)
            sides[machine] = {k: sorted((side.get(k) or {}).keys()) if isinstance(side.get(k), dict) else [] for k in ("lanes", "groups", "ends")}
    # (a limit used far below what it allows cannot hold anything back: raising it changes nothing, and its run is skipped; likewise a machine below
    # its full speed)
    tried = []
    lua_lanes = to_lua(lua, base["lanes"])
    for limit in limits:
        if limit["kind"] == "lane":
            use = oracle.use(str(path), to_lua(lua, limit), lua_lanes)
            limit["use"] = round(use, 3)
            if use < 0.5 * limit["capacity"]:
                continue
        elif limit["kind"] == "inserter":
            moved, rate = oracle.use(str(path), to_lua(lua, limit), lua_lanes)
            limit["use"], limit["rate"] = round(moved, 3), rate
            if moved < 0.5 * rate:
                continue
        elif limit["kind"] == "machine":
            m = machines.get(limit["key"])
            if not (m and m["max"] > 0 and m["crafts"] >= m["max"] * HELD):
                continue
        tried.append(limit)
    label = path.with_suffix(".label").read_text() if path.with_suffix(".label").exists() else path.stem[:8]
    return {"path": str(path), "label": label, "base": base, "where": where, "held": held_ids, "limits": limits, "tried": tried if held_ids else [],
            "recipes": recipes, "sides": sides, "seconds": time.time() - started}


def upstream_of(recipes: dict, start: str) -> set:
    """The machines that make, directly or further back, what `start` takes (by the recipes of the design's machines, not by the belts)."""
    makers = {}
    for id, r in recipes.items():
        for item in (r.get("outputs") or []):
            makers.setdefault(item, set()).add(id)
    seen, todo = set(), [start]
    while todo:
        here = todo.pop()
        for item in (recipes.get(here, {}).get("inputs") or []):
            for maker in makers.get(item, ()):
                if maker not in seen:
                    seen.add(maker)
                    todo.append(maker)
    return seen


def relax(args) -> dict:
    """The crafts of every machine with the given limits raised."""
    path, limits = args
    lua, oracle = runtime()
    started = time.time()
    result = to_py(oracle.solve(path, to_lua(lua, limits)))
    return {"crafts": {id: m["crafts"] for id, m in result["machines"].items()}, "seconds": time.time() - started}


def own_side(limit: dict, machine: str, prep: dict, before: dict) -> bool:
    """Whether a limit is on the machine's own side (see oracle.sides): what brings its ingredients or takes its products, its makers, an
    ingredient nothing brings. Else it holds the machine back only through what takes its products, and the machine does as much as is used."""
    side = prep.get("sides", {}).get(machine, {})
    kind = limit["kind"]
    # (the inserters and belts of its makers, further back, are its own side too: gears come too slowly when the gear maker's plates do)
    makers = [prep.get("sides", {}).get(m, {}) for m in before[machine]]
    if kind == "inserter":
        return any(limit["key"] in s.get("groups", []) for s in [side, *makers])
    if kind == "lane":
        return any(lane in s.get("lanes", []) for s in [side, *makers] for lane in limit.get("members", []))
    if kind == "dead_ends":
        if not any(end in side.get("ends", []) for end in limit.get("members", [])):
            return False
        # (it reaches the machine's way out: a jam when another item piles there; when only its own products do, a cause only if nothing in the
        # design takes them, else the end only takes what the machines after it do not, and the machine does as much as is used)
        recipes = prep.get("recipes", {})
        own = set(recipes.get(machine, {}).get("outputs") or [])
        piled = set(prep["base"].get("items", {}).get(limit.get("lane"), []) or [])
        if piled - own:
            return True
        taken = {item for id, r in recipes.items() if id != machine for item in (r.get("inputs") or [])}
        return not (own & taken)
    if kind == "missing":
        recipes = prep.get("recipes", {})
        return any(limit["key"] in (recipes.get(m, {}).get("inputs") or []) for m in [machine, *before[machine]])
    if kind == "machine":
        return limit["key"] == machine or limit["key"] in before[machine]
    return True


def assemble(prep: dict, single: list, together) -> dict:
    machines, held_ids = prep["base"]["machines"], prep["held"]
    recipes = prep.get("recipes") or {}
    before = {id: upstream_of(recipes, id) for id in held_ids}
    causes = []
    for limit, result in zip(prep["tried"], single):
        helped = {}
        for id in held_ids:
            after = result["crafts"].get(id)
            if after is not None:
                more = (after - machines[id]["crafts"]) / machines[id]["max"]
                if more >= GAIN:
                    helped[id] = round(more, 4)
        # (what all machines do more, in machines' worth of work: a raised limit that helps some by taking from others gains less)
        total = sum((result["crafts"].get(id, 0) - m["crafts"]) / m["max"] for id, m in machines.items() if m["max"] > 0)
        if helped:
            # (a faster machine that makes nothing this one takes helps it only by using more of what it makes, further on or through a machine
            # it shares a consumer with: this one does as much as is used, which is no fault of it: "demand". A faster machine before it is a
            # cause: too few makers.)
            demand = sorted(id for id in helped if not own_side(limit, id, prep, before))
            entry = {k: limit[k] for k in ("kind", "key", "machine", "at", "inserter", "side", "capacity", "use", "rate", "lane", "tiles") if limit.get(k) is not None}
            entry.update({"helped": helped, "gain": round(total, 4), "demand": demand})
            causes.append(entry)
    explained = {id for cause in causes for id in cause["helped"]}
    # (the machines that only a faster machine further on helps: they do as much as is used)
    demand = sorted(id for id in explained if all(id in c["demand"] for c in causes if id in c["helped"]))
    joint, unexplained = [], []
    for id in held_ids:
        if id in explained:
            continue
        after = together["crafts"].get(id) if together else None
        more = (after - machines[id]["crafts"]) / machines[id]["max"] if after is not None else 0
        (joint if more >= GAIN else unexplained).append(id)
    causes.sort(key=lambda c: -c["gain"])
    where = prep["where"]
    seconds = prep["seconds"] + sum(r["seconds"] for r in single) + (together["seconds"] if together else 0)
    return {
        "label": prep["label"], "graph": pathlib.Path(prep["path"]).name, "seconds": round(seconds, 1), "unsettled": prep["base"]["unsettled"],
        "lost": prep["base"]["lost"],
        "machines": {id: {**m, "held": id in held_ids, **({"x": where[id]["x"], "y": where[id]["y"], "recipe": where[id].get("recipe")} if id in where else {})}
                     for id, m in machines.items()},
        "tried": len(prep["tried"]), "causes": causes, "demand": demand, "joint": joint, "unexplained": unexplained,
    }


def safe(function, args):
    try:
        return function(args)
    except Exception as error:  # (a graph the solver cannot run as it is: reported, not labelled)
        return {"error": str(error)[:200]}


def safe_prepare(path):
    return safe(prepare, path)


def safe_relax(args):
    return safe(relax, args)


def refine_one(args):
    """The machines a "bring more X" helps, X brought to each of them alone: (machine, item, its crafts then)."""
    path, checks = args
    lua, oracle = runtime()
    out = []
    for machine, item in checks:
        result = to_py(oracle.solve(path, to_lua(lua, [{"kind": "missing", "key": item, "members": [item], "only": machine}])))
        out.append((machine, item, (result["machines"].get(machine) or {}).get("crafts")))
    return out


def refine(paths: list, workers: int) -> None:
    """A "bring more X" that helps a machine only when X is brought to every machine that takes it helps it through the machines further on (they
    take its products once they have X): for that machine it is no cause of its own, it does as much as is used. Checked by bringing X to the
    machine alone; the labels are corrected in place."""
    jobs, labels = [], {}
    for path in paths:
        label_file = pathlib.Path(path).with_suffix(".causes.json")
        if not label_file.exists():
            continue
        label = json.loads(label_file.read_text())
        checks = [(mid, c["key"]) for c in label["causes"] if c["kind"] == "missing" for mid in c["helped"] if mid not in c.get("demand", [])]
        if checks:
            labels[str(path)] = (label_file, label)
            jobs.append((str(path), checks))
    from multiprocessing import Pool
    with Pool(workers) as pool:
        results = pool.map(refine_one, jobs, chunksize=1)
    changed = 0
    for (path, _), found in zip(jobs, results):
        label_file, label = labels[path]
        for machine, item, crafts in found:
            m = label["machines"].get(machine, {})
            before = m.get("crafts", 0)
            if crafts is None or crafts - before < GAIN * max(m.get("max", 1), 1e-9):
                for c in label["causes"]:
                    if c["kind"] == "missing" and c["key"] == item and machine in c["helped"] and machine not in c.setdefault("demand", []):
                        c["demand"].append(machine)
                        changed += 1
        # (a machine every cause of which is now through the machines further on does as much as is used)
        for machine, m in label["machines"].items():
            if m.get("held") and machine not in label.get("demand", []):
                own = [c for c in label["causes"] if machine in c["helped"] and machine not in c.get("demand", [])]
                through = [c for c in label["causes"] if machine in c["helped"] and machine in c.get("demand", [])]
                if not own and through:
                    label.setdefault("demand", []).append(machine)
        label_file.write_text(json.dumps(label, indent=1))
    print(f"(refined: {changed} 'bring more' causes of {len(jobs)} designs found to help only through the machines further on)")


def main() -> int:
    argv = sys.argv[1:]
    match = argv[argv.index("--match") + 1] if "--match" in argv else None
    limit = int(argv[argv.index("--limit") + 1]) if "--limit" in argv else None
    graphs = [pathlib.Path(argv[argv.index("--graph") + 1])] if "--graph" in argv else sorted(TRUTH.glob("*.lua"))
    if "--with-model" in argv:
        # (only the graphs the editor's verdicts were saved for, tools/flow_validation.py --models: those can be compared)
        graphs = [g for g in graphs if g.with_suffix(".model.json").exists()]
    if "--newer" in argv:
        # (only the graphs saved after a time, seconds since 1970: what an oracle run started earlier does not have)
        newer = float(argv[argv.index("--newer") + 1])
        graphs = [g for g in graphs if g.stat().st_mtime > newer]
    force = "--force" in argv
    chosen = []
    for path in graphs:
        label = path.with_suffix(".label").read_text() if path.with_suffix(".label").exists() else path.stem[:8]
        if match and match not in label:
            continue
        if any(word in label for word in ("Alien Sample 01", "Jaw crusher with filter")):
            continue
        if path.with_suffix(".causes.json").exists() and not force:
            continue
        chosen.append(path)
    if limit:
        chosen = chosen[:limit]
    from multiprocessing import Pool
    workers = int(argv[argv.index("--workers") + 1]) if "--workers" in argv else max(1, (os.cpu_count() or 2) - 4)
    started = time.time()
    with Pool(workers) as pool:
        # (the work of every design is spread over the processes run by run, not design by design: one large design is most of it)
        preps = pool.map(safe_prepare, chosen, chunksize=1)
        jobs, owners = [], []
        for index, prep in enumerate(preps):
            if "error" in prep:
                print(f"{chosen[index].name[:20]} ERROR {prep['error'][:120]}")
                continue
            for limit_ in prep["tried"]:
                jobs.append((prep["path"], [limit_]))
                owners.append(index)
            if prep["held"]:
                # (every limit at once, for the machines no single one helps)
                jobs.append((prep["path"], prep["limits"]))
                owners.append(-index - 1)
        results = pool.map(safe_relax, jobs, chunksize=1)
    by_graph = {}
    for owner, result in zip(owners, results):
        if owner >= 0:
            by_graph.setdefault(owner, {"single": [], "together": None})["single"].append(result)
        else:
            by_graph.setdefault(-owner - 1, {"single": [], "together": None})["together"] = result
    for index, prep in enumerate(preps):
        if "error" in prep:
            continue
        got = by_graph.get(index, {"single": [], "together": None})
        bad = [r for r in got["single"] + ([got["together"]] if got["together"] else []) if "error" in r]
        if bad:
            print(f"{prep['label'][:60]} ERROR {bad[0]['error'][:120]}")
            continue
        out = assemble(prep, got["single"], got["together"])
        pathlib.Path(prep["path"]).with_suffix(".causes.json").write_text(json.dumps(out, indent=1))
    refine([str(p) for p in chosen] if "--refine" not in argv else [str(p) for p in graphs], workers)
    summarise(match)
    print(f"({len(chosen)} designs labelled in {time.time() - started:.0f} s)")
    return 0


def summarise(match=None):
    totals = {"held": 0, "explained": 0, "joint": 0, "unexplained": 0}
    done = 0
    for target in sorted(TRUTH.glob("*.causes.json")):
        out = json.loads(target.read_text())
        if match and match not in out["label"]:
            continue
        n_held = sum(1 for m in out["machines"].values() if m["held"])
        explained = len({id for c in out["causes"] for id in c["helped"]})
        totals["held"] += n_held
        totals["explained"] += explained
        totals["joint"] += len(out["joint"])
        totals["unexplained"] += len(out["unexplained"])
        top = out["causes"][0] if out["causes"] else None
        if n_held:
            print(f"{out['label'][:56]:<56} held {n_held:3}  causes {len(out['causes']):3}  joint {len(out['joint']):2}  unexpl {len(out['unexplained']):2}  "
                  f"{out['seconds']:6.1f}s  top: {top['kind'] + ' ' + str(top['key'])[:20] if top else '-'}")
        done += 1
    print(f"\n{done} designs: {totals['held']} machines held back, {totals['explained']} with a single cause, {totals['joint']} joint, "
          f"{totals['unexplained']} unexplained")


if __name__ == "__main__":
    sys.exit(main())
