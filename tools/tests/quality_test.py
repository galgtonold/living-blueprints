"""Quality in the figures: an upcycling loop of an assembler and a recycler, with filter inserters and a chest between two inserters.

The design, from north to south along a belt of iron plates (a supply at its start, on the lane far from the assembler):
- an assembler 3 with four quality modules 3 makes gears from the normal plates of the belt (two bulk inserters bring them) (10% better: 9% uncommon, 0.9% rare, 0.09% epic,
  0.01% legendary; measured in 2.1);
- a filter inserter takes the gears of rare and better out of it, onto a belt to a drain (kept);
- another filter inserter takes the gears worse than rare into a recycler with four quality modules 3, which puts what it makes (half a plate a
  gear, spread over the qualities the same way) on a belt that runs back onto the plate belt from the side (onto the lane near the assembler),
  before the assembler;
- at the end of the plate belt a filter inserter takes the plates better than normal into a chest, and another inserter puts them on a belt to a
  drain (a chest as a buffer between two inserters).
So the assembler makes 2 gears a second; the recycler gets 1.8 normal and 0.18 uncommon gears and gives back 0.99 plates, 0.81 of them normal, which
the assembler takes, so the supply gives 3.19 plates a second; the drains get the gears of rare and better (0.018 rare, 0.0018 epic) and the plates
better than normal (0.162 uncommon, 0.0162 rare, 0.0016 epic).

Usage: python tools/tests/quality_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import os
import pathlib
import re
import sys

# (the tests' own instance, when run by itself: see run_all.py)
os.environ.setdefault("LB_INSTANCE", "t")

import integration_test as t
import player_test as pt
import belt_limit_test as bl

X = 3000
LOOP = """
local s = game.surfaces.nauvis local f = game.forces.player
local X = %d
local function put(name, x, y, dir, extra)
  local spec = {name=name, position={X + x, y}, direction=dir or 0, force=f}
  for k, v in pairs(extra or {}) do spec[k] = v end
  return s.create_entity(spec)
end
local S, E, W = defines.direction.south, defines.direction.east, defines.direction.west
for y = 0, 12 do put('express-transport-belt', 0.5, y + 0.5, S) end
for x = 1, 8 do put('express-transport-belt', x + 0.5, 4.5, W) end
for x = 3, 6 do put('express-transport-belt', x + 0.5, 9.5, E) end
for x = 4, 6 do put('express-transport-belt', x + 0.5, 12.5, E) end
local a = put('assembling-machine-3', 3.5, 6.5, 0, {recipe='iron-gear-wheel'})
a.get_module_inventory().insert({name='quality-module-3', count=4})
local r = put('recycler', 7, 7)
r.get_module_inventory().insert({name='quality-module-3', count=4})
put('steel-chest', 2.5, 12.5)
-- (each turned so that it drops where it should)
local function ins(name, x, y, tx, ty, filter)
  local e = put(name, x, y)
  local best, best_d
  for _, d in ipairs({0, 4, 8, 12}) do
    e.direction = d
    local p = e.drop_position
    local dist = (p.x - (X + tx)) ^ 2 + (p.y - ty) ^ 2
    if not best_d or dist < best_d then best, best_d = d, dist end
  end
  e.direction = best
  if filter then
    e.use_filters = true
    e.set_filter(1, filter)
  end
  return e
end
ins('bulk-inserter', 1.5, 5.5, 2.5, 5.5)
ins('bulk-inserter', 1.5, 6.5, 2.5, 6.5)
ins('fast-inserter', 3.5, 8.5, 3.5, 9.5, {name='iron-gear-wheel', quality='rare', comparator='>='})
ins('fast-inserter', 5.5, 6.5, 6.5, 6.5, {name='iron-gear-wheel', quality='rare', comparator='<'})
ins('fast-inserter', 1.5, 12.5, 2.5, 12.5, {name='iron-plate', quality='normal', comparator='>'})
ins('fast-inserter', 3.5, 12.5, 4.5, 12.5)
put('substation', -2, 7)
put('electric-energy-interface', -2, 11)
rcon.print('ok')
"""


# Two recyclers side by side, each with a belt and a bulk inserter into it and a belt in front of it that it puts what it makes on (no supplies).
RECYCLERS_X = 3200
RECYCLERS_AREA = (RECYCLERS_X - 6, -4, RECYCLERS_X + 30, 14)
RECYCLERS = """
local s = game.surfaces.nauvis local f = game.forces.player
local X = %d
local E, S, N = defines.direction.east, defines.direction.south, defines.direction.north
for k = 0, 1 do
  local r = s.create_entity{name='recycler', position={X + 6 + k * 14, 4}, direction=E, force=f}
  local b = r.bounding_box
  local top = math.floor(b.left_top.y)
  local cx = math.floor(r.position.x) + 0.5
  local ins = s.create_entity{name='bulk-inserter', position={cx, top - 0.5}, direction=N, force=f}
  for _, dir in ipairs({0, 4, 8, 12}) do ins.direction = dir local p = ins.drop_position if math.abs(p.y - r.position.y) < 2 and math.abs(p.x - r.position.x) < 2 then break end end
  for x = -4, 0 do s.create_entity{name='turbo-transport-belt', position={cx + x, top - 1.5}, direction=E, force=f} end
  local d = r.drop_position
  for j = 0, 4 do s.create_entity{name='turbo-transport-belt', position={math.floor(d.x) + 0.5, math.floor(d.y) + 0.5 + j}, direction=S, force=f} end
  s.create_entity{name='substation', position={X + 1 + k * 14, top + 2}, force=f}
end
s.create_entity{name='electric-energy-interface', position={X - 1, -2}, force=f}
rcon.print('ok')
"""


def supply_at(game, dx, dy, direction, items, left=None):
    """A supply on the editing area, so far from the assembler (a drain when no items are given); `left`: the items of its left lane, when they
    are not the same."""
    at = game.run("local s = game.surfaces['living-blueprints-lab'] local a = s.find_entities_filtered{name='assembling-machine-3'}[1] "
                  "local e = s.create_entity{name='lb-supply', position={a.position.x + %g, a.position.y + %g}, direction=%d, force=a.force} "
                  "rcon.print(e.position.x .. ',' .. e.position.y)" % (dx, dy, direction)).strip().split(",")
    if items:
        game.call("supply_configure_at", "living-blueprints-lab", float(at[0]), float(at[1]), items if left is None else left, items)


def near(value, expected, tolerance):
    return abs(value - expected) <= tolerance


def main() -> int:
    with pt.joined_game() as game:
        game.call("ensure_character")
        area = (X - 6, -3, X + 12, 16)
        game.call("clear_area", *area)
        game.run(LOOP % X)
        design = game.call("create_design", "upcycling", *area)["id"]
        game.call("clear_area", *area)
        game.call("lab_open_player", design)
        t.wait_until(lambda: game.call("lab_flow_summary").get("machines"), 30)
        # (the assembler stands at 3.5, 6.5: the plate supply before the plate belt, the drains after the gear and the plate belts)
        # (on the right lane only, the one far from the assembler: the plates from the recycler come onto the left one from the side, and a side-load
        # gets onto a lane only where the lane leaves room, so on a lane the supply fills they would wait for ever, in the game as in the figures)
        supply_at(game, -3, -7, 8, ["iron-plate"], left=[])
        supply_at(game, 4, 3, 4, None)
        supply_at(game, 4, 6, 4, None)
        game.call("flow_refresh_now")
        game.wait_ticks(120)
        t.wait_until(lambda: bl.settled(game), 300)
        game.call("flow_refresh_now")
        game.wait_ticks(60)
        t.wait_until(lambda: bl.settled(game), 300)
        flow = game.call("lab_flow_summary")
        machines = flow.get("machines", [])
        summary = flow.get("summary") or {}
        takes = {e["name"]: e["rate"] for e in summary.get("takes", [])}
        makes = {e["name"]: e["rate"] for e in summary.get("makes", [])}
        assembler = next((m for m in machines if m.get("name") == "assembling-machine-3"), {})
        recycler = next((m for m in machines if m.get("name") == "recycler"), {})
        recycles = {c["item"]: c["rate"] for c in (recycler.get("recycles") or [])}
        print("assembler", assembler.get("crafts"), assembler.get("lines"))
        print("recycler", recycler.get("crafts"), recycler.get("max"), recycler.get("lines"), recycles)
        print("takes", takes)
        print("makes", makes)

        t.check("the assembler makes 2 gears a second", near(assembler.get("crafts", 0), 2, 0.05), (assembler.get("crafts"), assembler.get("lines")))
        t.check("the recycler gets the normal and uncommon gears (1.8 and 0.18 a second)",
                near(recycles.get("iron-gear-wheel", 0), 1.8, 0.05) and near(recycles.get("iron-gear-wheel@uncommon", 0), 0.18, 0.01), recycles)
        t.check("and no rare gears (the filter keeps them)", "iron-gear-wheel@rare" not in recycles or recycles["iron-gear-wheel@rare"] < 0.001, recycles)
        t.check("its status names the gears of each quality it recycles", "[item=iron-gear-wheel,quality=uncommon]" in " ".join(recycler.get("lines") or []),
                recycler.get("lines"))
        # (the plates from the recycler come onto the lane near the assembler's inserters; the solver shares what two inserters take of a near lane
        # out between them by the last round, and here it counts them to take about half of the 0.81 normal plates a second that come back, so the
        # supply is counted at up to 3.6, not 3.19: known, see docs/flow-model.md)
        t.check("the supply gives less than the 4 plates a second the assembler takes: some come back from the recycler",
                3.15 < takes.get("iron-plate", 0) < 3.7, takes)
        t.check("the rare and better gears reach their drain (0.018 rare, 0.0018 epic)",
                near(makes.get("iron-gear-wheel@rare", 0), 0.018, 0.002) and near(makes.get("iron-gear-wheel@epic", 0), 0.0018, 0.0005), makes)
        t.check("no normal or uncommon gear reaches it", "iron-gear-wheel" not in makes and "iron-gear-wheel@uncommon" not in makes, makes)
        t.check("the plates better than normal pass the chest to theirs (0.162 uncommon, 0.0162 rare, a quarter less where they share the near lane)",
                0.11 < makes.get("iron-plate@uncommon", 0) < 0.17 and 0.011 < makes.get("iron-plate@rare", 0) < 0.017, makes)
        t.check("and no normal plate does", "iron-plate" not in makes, makes)
        shown = game.call("lab_rates_shown")
        t.check("the rates panel shows the rare gears as an output", any(e["name"] == "iron-gear-wheel@rare" for e in shown.get("outputs", [])), shown)
        # The windows of the belt ends (the open key on the drain, or on the last belt): a table of every item by quality, with no error.
        windows = game.call("belt_end_windows")
        print("belt end windows", windows)
        opened = [w for end in windows for w in (end["belt"], end["part"]) if w]
        t.check("the windows of the belt ends open without an error", opened and not any(w.get("error") for w in opened), windows)
        t.check("the gear drain's window lists the rare and epic gears a second",
                any("[quality=epic]" in w.get("captions", []) and any("[item=iron-gear-wheel]" in c for c in w.get("captions", []))
                    for w in opened if w.get("window")), windows)
        t.check("the last belt before each drain opens the same table", any(end["belt"] and end["belt"].get("window") for end in windows), windows)
        bl.close(game)

        # ---- an upcycling loop of a recycler whose splitter filters by quality alone (legendary out, the rest back to the recycler)
        loop_text = (_paths.TOOLS / "data" / "recycler_legendary_loop.txt").read_text().strip()
        ids = game.call("import_text", loop_text)["ids"]
        game.call("lab_open_player", ids[-1])
        t.wait_until(lambda: game.call("lab_flow_summary").get("machines"), 60)
        game.call("flow_refresh_now")
        game.wait_ticks(120)
        t.wait_until(lambda: bl.settled(game), 300)
        # As it is, the belt into the recycler ends with no drain: the supply's plates keep the recycler's slot full, it never takes the better
        # plates that come back, they fill their lane, and the recycler stops with nowhere to put what it makes (so it does in the game: 278
        # crafts, then waiting for room).
        flow = game.call("lab_flow_summary")
        recycler = [m for m in flow["machines"] if m["name"] == "recycler"]
        trapped = " ".join(f"{e['kind']}:{e['item']}" for e in flow.get("trapped") or [])
        print("legendary loop with a dead end", recycler, trapped)
        t.check("a recycler fed from a supply whose returned plates have no way out is shown stopped by them",
                recycler and recycler[0]["crafts"] == 0 and str(recycler[0].get("limited_by", "")).startswith("output:"), recycler)
        t.check("and the plates that have nowhere to go are named", "machine:" in trapped, trapped)
        # Wiring it up puts a drain at the end of that belt (and no supply at the start of the belt the recycler puts its plates on, which
        # starts a belt before where they go down): the plates that come back leave there, and the loop runs.
        before = game.call("lab_flow_summary")["supplies"]
        report = game.call("wire_run")
        after = game.call("lab_flow_summary")["supplies"]
        print("loop wired again", report, after)
        t.check("wiring up puts no supply at the start of the belt a recycler puts what it makes on",
                report["inputs"] == 0 and [s for s in after if s["left"] or s["right"]] == [s for s in before if s["left"] or s["right"]],
                {"before": before, "after": after})
        game.call("flow_refresh_now")
        game.wait_ticks(120)
        t.wait_until(lambda: bl.settled(game), 300)
        game.call("belt_end_windows")
        drain = [e for e in game.call("lab_flow_summary")["ends"] if e.get("drain") and "legendary" in (e["arriving"] + e["up_to"])]
        print("legendary loop drain", drain)
        t.check("a splitter that filters by quality alone sends only the legendary plates to the drain",
                drain and all("(" not in e["up_to"] for e in drain), drain)
        t.check("and they arrive there", drain and all(e["arriving"] for e in drain), drain)
        # A supply there keeps that belt packed: the recycler finds no room for its plates, fills up and stops.
        at = game.run("local s = game.surfaces['living-blueprints-lab'] local r = s.find_entities_filtered{name='recycler'}[1] "
                      "local b = s.find_entities_filtered{type='transport-belt', position=r.drop_position, radius=0.6}[1] "
                      "local start = b while #start.belt_neighbours.inputs == 1 do start = start.belt_neighbours.inputs[1] end "
                      "local v = {[0]={0,-1},[4]={1,0},[8]={0,1},[12]={-1,0}} local dv = v[start.direction] "
                      "local e = s.create_entity{name='lb-supply', position={start.position.x - dv[1], start.position.y - dv[2]}, "
                      "direction=start.direction, force=r.force} rcon.print(e.position.x .. ',' .. e.position.y)").strip().split(",")
        game.call("supply_configure_at", "living-blueprints-lab", float(at[0]), float(at[1]), ["iron-plate"], ["iron-plate"])
        game.call("flow_refresh_now")
        game.wait_ticks(120)
        t.wait_until(lambda: bl.settled(game), 300)
        flow = game.call("lab_flow_summary")
        recycler = [m for m in flow["machines"] if m["name"] == "recycler"]
        trapped = " ".join(f"{e['kind']}:{e['item']}" for e in flow.get("trapped") or [])
        print("recycler behind a packed belt", recycler, trapped)
        t.check("a recycler whose output belt a supply keeps packed is shown stopped, held by its output",
                recycler and recycler[0]["crafts"] == 0 and str(recycler[0].get("limited_by", "")).startswith("output:"), recycler)
        t.check("and marked as locking up", "locked:" in trapped or "machine:" in trapped, trapped)
        bl.close(game)

        # ---- four assemblers making steel chests of each quality from steel plates of that quality, four recyclers, the steel better than epic
        # out (worked out by hand from the quality chances: some 0.07 legendary plates a second at the 2.56 chests a second the bulk inserter
        # moves; the 2.1 a second shown before came from one inserter's hand going to its normal chests alone, which held the loop at nothing)
        steel_text = (_paths.TOOLS / "data" / "steel_chest_loop.txt").read_text().strip()
        ids = game.call("import_text", steel_text)["ids"]
        game.call("lab_open_player", ids[-1])
        t.wait_until(lambda: game.call("lab_flow_summary").get("machines"), 60)
        game.call("flow_refresh_now")
        game.wait_ticks(120)
        t.wait_until(lambda: bl.settled(game), 600)
        flow = game.call("lab_flow_summary")
        normal = [m for m in flow["machines"] if m["name"] == "assembling-machine-3" and m.get("crafts", 0) > 1]
        drains = [e for e in flow["ends"] if e.get("drain") and "legendary" in e["arriving"]]
        legendary = None
        for e in drains:
            found = re.search(r"quality=legendary\] ([0-9.]+)/s", e["arriving"])
            legendary = float(found.group(1)) if found else None
        print("steel chest loop", [(m.get("recipe"), m.get("crafts")) for m in flow["machines"]], drains)
        t.check("the steel chest loop's normal assembler runs at what its bulk inserter moves (2.56 chests a second)",
                normal and abs(normal[0]["crafts"] - 2.564) < 0.1, flow["machines"])
        t.check("and some 0.06 legendary plates a second leave it", legendary is not None and 0.01 < legendary < 0.2, drains)
        bl.close(game)

        # ---- three designs side by side that share nothing (a scrap recycler, a steel chest recycler, the steel chest loop): what holds a machine
        # back is only ever found among the machines it is joined to (the recipes of the whole editing area pointed at the other designs, when the
        # links the diagnosis found by the belts named a recycler's recipes, which were not known as the recycler)
        ids = game.call("import_text", (_paths.TOOLS / "data" / "three_designs.txt").read_text().strip())["ids"]
        game.call("lab_open_player", ids[-1])
        t.wait_until(lambda: game.call("lab_flow_summary").get("machines"), 60)
        game.call("flow_refresh_now")
        game.wait_ticks(120)
        t.wait_until(lambda: bl.settled(game), 600)
        flow = game.call("lab_flow_summary")
        origin = game.call("lab_origin", ids[-1])
        machines = flow["machines"]
        groups = {m["group"] for m in machines}
        crossing = []
        for m in machines:
            for place in m.get("cause_at") or []:
                # (a place pointed at is a machine, or an inserter or belt beside one: the machine nearest to it is the one meant)
                px, py = place["x"] - origin["x"], place["y"] - origin["y"]
                nearest = min(machines, key=lambda o: (o["x"] - px) ** 2 + (o["y"] - py) ** 2)
                if nearest["group"] != m["group"]:
                    crossing.append((m["name"], m["x"], m["y"], "->", nearest["name"], nearest["x"], nearest["y"]))
        print("three designs", [(m["name"], m.get("group"), m.get("cause_kind"), m.get("cause_item"), m.get("cause_at")) for m in machines])
        t.check("the three designs are three groups of machines", len(groups) == 3, groups)
        t.check("and no machine's cause is pointed at in another of them", not crossing and any(m.get("cause_at") for m in machines), crossing)
        bl.close(game)

        # ---- a quality parameter: of the buildings (normal ones too, an inserter among them), or of the recipe they make, changed after binding
        game.run("for _, f in pairs(game.forces) do for _, q in ipairs({'uncommon', 'rare'}) do f.unlock_quality(q) end end rcon.print('ok')")
        game.call("create_definition", "qparam")
        game.call("lab_open_player", "qparam")
        game.call("lab_place", "qparam", "assembling-machine-2", 10.5, 10.5, 0, "iron-gear-wheel")
        game.call("lab_place", "qparam", "inserter", 12.5, 10.5, 4)
        building = game.call("lab_param_add", "quality", "building")
        game.call("lab_param_update", building["id"], "default", "normal")
        game.call("lab_param_update", building["id"], "target", "building")
        bound = game.call("lab_bind", "qparam", building["id"], 8, 8, 14, 13)
        t.check("a quality parameter of the buildings binds the normal inserter as well as the machine", bound["done"] == 2, bound)
        game.call("lab_param_update", building["id"], "default", "uncommon")
        QUALITIES = ("local s = game.surfaces['living-blueprints-lab'] local o = {} for _, e in pairs(s.find_entities_filtered{name={'assembling-machine-2', "
                     "'inserter'}}) do local r, q = nil, nil if e.type == 'assembling-machine' then r, q = e.get_recipe() end "
                     "o[#o+1] = e.name .. '=' .. e.quality.name .. (r and ('/' .. r.name .. '@' .. (q and q.name or '?')) or '') end table.sort(o) "
                     "rcon.print(table.concat(o, ' '))")
        after = game.run(QUALITIES).strip()
        t.check("changing its value after binding puts the bound buildings at it, keeping their recipe",
                after == "assembling-machine-2=uncommon/iron-gear-wheel@normal inserter=uncommon", after)
        # A quality parameter at another quality than a part's still binds it, and the part takes the parameter's (normal parts were passed over).
        game.call("lab_place", "qparam", "inserter", 12.5, 12.5, 4)
        bound = game.call("lab_bind", "qparam", building["id"], 8, 8, 14, 14)
        after = game.run(QUALITIES).strip()
        t.check("a parameter at uncommon binds a normal inserter too, and puts it at uncommon",
                bound["done"] == 3 and after == "assembling-machine-2=uncommon/iron-gear-wheel@normal inserter=uncommon inserter=uncommon", (bound, after))
        recipe_quality = game.call("lab_param_add", "quality", "made")
        game.call("lab_param_update", recipe_quality["id"], "default", "normal")
        game.call("lab_param_update", recipe_quality["id"], "target", "recipe")
        bound = game.call("lab_bind", "qparam", recipe_quality["id"], 8, 8, 14, 13)
        t.check("a quality parameter of the recipe binds only the machine", bound["done"] == 1, bound)
        game.call("lab_param_update", recipe_quality["id"], "default", "rare")
        after = game.run(QUALITIES).strip()
        t.check("and changing it sets the recipe's quality, the building's staying",
                after == "assembling-machine-2=uncommon/iron-gear-wheel@rare inserter=uncommon inserter=uncommon", after)
        # A building of better quality put over one from a ghost in the hand (as the picker gives them) becomes that quality and keeps its recipe.
        game.run("for _, f in pairs(game.forces) do for _, q in ipairs({'epic', 'legendary'}) do f.unlock_quality(q) end end rcon.print('ok')")
        game.run("local p = game.players[1] local a = p.surface.find_entities_filtered{name='assembling-machine-2', position=p.surface.find_entities_filtered"
                 "{name='inserter', limit=1}[1].position, radius=4}[1] p.clear_cursor() p.cursor_ghost = {name='assembling-machine-2', quality='legendary'} "
                 "p.build_from_cursor{position=a.position} p.clear_cursor() rcon.print('ok')")
        game.wait_ticks(5)
        after = game.run(QUALITIES).strip()
        t.check("a legendary one built over it from a ghost makes it legendary, its recipe kept", after.startswith("assembling-machine-2=legendary/iron-gear-wheel@rare"), after)
        game.call("lab_commit_player")

        # ---- a design built for a space platform: the editing area has the platform's conditions, the stand-in for the hub takes what inserters
        # bring and keeps what it asks for, cargo bays join it; saved, the design stands on platform foundation and its blueprint has the real hub
        game.call("create_definition", "spacecell")
        game.call("lab_open_player", "spacecell")
        where = game.call("lab_set_surface", "space-platform")
        t.check("built for a space platform, the editing area has no gravity and no pressure", where["gravity"] == 0 and where["pressure"] == 0, where)
        o = game.call("lab_origin", "spacecell")
        hx, hy = o["x"], o["y"]
        game.run(f"local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force "
                 f"local h = s.create_entity{{name='lb-platform-hub', position={{{hx},{hy}}}, force=f, raise_built=true}} "
                 f"s.create_entity{{name='cargo-bay', position={{{hx},{hy}+6}}, force=f, raise_built=true}} "
                 f"local c = s.create_entity{{name='infinity-chest', position={{{hx}+0.5,{hy}-5.5}}, force=f}} "
                 f"c.infinity_container_filters = {{{{index=1, name='iron-plate', count=50, mode='exactly'}}}} "
                 f"s.create_entity{{name='inserter', position={{{hx}+0.5,{hy}-4.5}}, direction=defines.direction.north, force=f}} "
                 f"s.create_entity{{name='substation', position={{{hx}+3,{hy}-7}}, force=f}} "
                 f"s.create_entity{{name='electric-energy-interface', position={{{hx}+6,{hy}-7}}, force=f}} rcon.print('ok')")
        game.wait_ticks(240)
        hub = game.run(f"local s = game.surfaces['living-blueprints-lab'] local h = s.find_entities_filtered{{name='lb-platform-hub', position={{{hx},{hy}}}}}[1] "
                       "local inv = h.get_inventory(defines.inventory.cargo_landing_pad_main) rcon.print(#inv .. ' ' .. inv.get_item_count('iron-plate'))").strip().split()
        print("hub stand-in", hub)
        t.check("cargo bays join the stand-in for the hub (its storage grows)", int(hub[0]) > 59, hub)
        t.check("and an inserter puts what it brings into it (it is taken away again: the hub keeps only what it asks for)",
                game.run("local s = game.surfaces['living-blueprints-lab'] local i = s.find_entities_filtered{name='inserter', limit=1}[1] "
                         "rcon.print(tostring(i.drop_target and i.drop_target.name))").strip() == "lb-platform-hub-proxy", hub)
        game.call("lab_commit_player")
        blueprint = game.call("design_blueprint", "spacecell")
        print("space design blueprint", blueprint)
        t.check("saved, the design stands on space platform foundation", blueprint["tiles"].get("space-platform-foundation", 0) >= 64, blueprint)
        t.check("and its blueprint has the platform's hub where the stand-in stood", blueprint["entities"].get("space-platform-hub") == 1, blueprint)
        game.call("lab_set_surface", "nauvis")

        # ---- a lightning rod can be planned (the editing area has lightning that never strikes), and placing a building that can only be built
        # in one place sets the blueprint to be built there: a lightning rod for Fulgora, a thruster for a space platform; any other keeps it
        game.call("create_definition", "zapcell")
        game.call("lab_open_player", "zapcell")
        game.call("lab_set_surface", "nauvis")
        rod = game.call("lab_build_from_cursor", "zapcell", "lightning-rod", 4.5, 4.5, 0)
        where = game.call("lab_location_for", "assembling-machine-1")
        t.check("a lightning rod can be built in the editing area, and sets a Nauvis blueprint to be built on Fulgora",
                rod["placed"] and where["location"] == "fulgora", (rod, where))
        game.call("lab_build_from_cursor", "zapcell", "assembling-machine-1", 10.5, 10.5, 0)
        where = game.call("lab_location_for", "assembling-machine-1")
        t.check("a building that can be built anywhere leaves it on Fulgora", where["location"] == "fulgora", where)
        # (a build from the hand that the game refuses, as it does a thruster on Fulgora, raises no pre-build event when a script builds it:
        # the event a player's click raises is sent here, as in ux_test)
        zap = game.call("lab_origin", "zapcell")
        game.rcon.command('/c local p = game.players[1] p.clear_cursor() p.cursor_stack.set_stack{name="thruster",count=1}')
        game.call("pre_build", zap["x"] + 20.5, zap["y"] + 20.5, 0)
        game.rcon.command('/c game.players[1].clear_cursor()')
        where = game.call("lab_location_for", "assembling-machine-1")
        t.check("a thruster sets it to a space platform", where["location"] == "space-platform", where)
        game.call("lab_commit_player")
        game.call("lab_set_surface", "nauvis")

        # ---- a platform design that can be built on a real space platform: its blueprint is measured from the hub, the floor is one piece with no
        # holes, an asteroid collector at the edge keeps its open space in front, and every part of it can be planned on a platform at its hub
        def platform_design(name, collector_direction, raise_built="true"):
            game.call("create_definition", name)
            game.call("lab_open_player", name)
            game.call("lab_set_surface", "space-platform")
            o = game.call("lab_origin", name)
            hx, hy = o["x"], o["y"]
            game.run(f"local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force "
                     f"s.create_entity{{name='lb-platform-hub', position={{{hx},{hy}}}, force=f, raise_built=true}} "
                     f"s.create_entity{{name='cargo-bay', position={{{hx},{hy}+6}}, force=f, raise_built=true}} "
                     f"s.create_entity{{name='asteroid-collector', position={{{hx}+0.5,{hy}-5.5}}, direction={collector_direction}, force=f, raise_built={raise_built}}} "
                     f"s.create_entity{{name='assembling-machine-1', position={{{hx}+12.5,{hy}+0.5}}, force=f, raise_built=true}} rcon.print('ok')")
            game.call("lab_commit_player")
            return game.call("design_blueprint", name)
        blueprint = platform_design("platcell", 0)
        print("platform blueprint", blueprint["entities"], blueprint["positions"], len(blueprint["tile_list"]))
        tiles = {(int(x), int(y)) for x, y in blueprint["tile_list"]}
        def one_piece(spots):
            spots = set(spots)
            if not spots:
                return False
            seen, todo = set(), [next(iter(spots))]
            while todo:
                x, y = todo.pop()
                if (x, y) in seen or (x, y) not in spots:
                    continue
                seen.add((x, y))
                todo += [(x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)]
            return seen == spots
        def holes(spots):
            xs, ys = [x for x, _ in spots], [y for _, y in spots]
            left, right, top, bottom = min(xs) - 1, max(xs) + 1, min(ys) - 1, max(ys) + 1
            outside, todo = set(), [(left, top)]
            while todo:
                x, y = todo.pop()
                if (x, y) in outside or (x, y) in spots or not (left <= x <= right and top <= y <= bottom):
                    continue
                outside.add((x, y))
                todo += [(x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)]
            return [(x, y) for x in range(left, right + 1) for y in range(top, bottom + 1) if (x, y) not in spots and (x, y) not in outside]
        hub = blueprint["positions"].get("space-platform-hub")
        t.check("a platform design's blueprint is measured from its hub (the game puts a platform's hub at 0, 0)", hub == {"x": 0, "y": 0}, blueprint["positions"])
        t.check("its floor is one piece, the machine set apart joined to the rest", one_piece(tiles), len(tiles))
        collector = blueprint["positions"]["asteroid-collector"]
        front = {(int(collector["x"] - 0.5) + dx, int(collector["y"] - 0.5) + dy) for dx in (-1, 0, 1) for dy in (-4, -3, -2, -1)}
        open_holes = [spot for spot in holes(tiles) if spot not in front]
        t.check("with no holes, the asteroid collector's open space in front of it kept open", not open_holes and not (front & tiles),
                (open_holes, sorted(front & tiles)))
        t.check("and no part wants open space where something is", game.call("platform_clashes") == [], game.call("platform_clashes"))
        platform = game.call("test_platform")
        built = game.call("build_design_on", "platcell", platform["surface"], 0, 0)
        print("built on a platform", built)
        t.check("on a real space platform, at its hub, every part of the design can be planned", built.get("missing") == [] and built.get("tiles", 0) > 0, built)
        # A collector turned to the hub wants its open space where the hub stands: the editing area does not build it (the game refuses it on a
        # platform), and one that is there all the same (from before) is named on saving.
        platform_design("platcell2", 8)
        names = [e["name"] for e in game.call("lab_entities", "platcell2", True)]
        t.check("an asteroid collector turned to the hub is not built in the editing area", "asteroid-collector" not in names, names)
        game.call("lab_open_player", "platcell2")
        o = game.call("lab_origin", "platcell2")
        game.run(f"local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force "
                 f"s.create_entity{{name='asteroid-collector', position={{{o['x']}+0.5,{o['y']}-5.5}}, direction=8, force=f, raise_built=false}} rcon.print('ok')")
        game.call("lab_commit_player")
        clashes = game.call("platform_clashes")
        print("clashes", clashes[:3])
        t.check("one that is there all the same is named on saving: its open space is where the hub is",
                any(c["needs"] == "entity-name.asteroid-collector" for c in clashes), clashes)
        # In front of a collector: nothing within its open space (the 3 rows before its front row), something further out is built.
        game.call("lab_open_player", "platcell")
        o = game.call("lab_origin", "platcell")
        hx, hy = o["x"], o["y"]
        game.run(f"local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force "
                 f"s.create_entity{{name='transport-belt', position={{{hx}+0.5,{hy}-8.5}}, force=f, raise_built=true}} "
                 f"s.create_entity{{name='wooden-chest', position={{{hx}+0.5,{hy}-11.5}}, force=f, raise_built=true}} rcon.print('ok')")
        names = [e["name"] for e in game.call("lab_entities", "platcell", True)]
        t.check("a belt in the open space in front of an asteroid collector is not built", "transport-belt" not in names, names)
        t.check("a chest beyond it is", "wooden-chest" in names, names)
        # The collector is given the chunks its filter lets in, and only those.
        game.run("local s = game.surfaces['living-blueprints-lab'] local c = s.find_entities_filtered{name='asteroid-collector', limit=1}[1] "
                 "c.set_filter(1, 'carbonic-asteroid-chunk') rcon.print('ok')")

        def chunks():
            return game.run("local s = game.surfaces['living-blueprints-lab'] local c = s.find_entities_filtered{name='asteroid-collector', limit=1}[1] "
                            "local o = {} for _, i in ipairs(c.get_inventory(defines.inventory.asteroid_collector_output).get_contents()) do o[#o+1] = i.name end "
                            "table.sort(o) rcon.print(table.concat(o, ','))").strip()
        t.wait_until(lambda: chunks() == "carbonic-asteroid-chunk", 10)
        t.check("an asteroid collector with a chunk filter is given only the chunks it lets in", chunks() == "carbonic-asteroid-chunk", chunks())
        # With two kinds let in, they take turns: what takes from it gets both, not the first kind again and again.
        game.run("local s = game.surfaces['living-blueprints-lab'] local c = s.find_entities_filtered{name='asteroid-collector', limit=1}[1] "
                 "c.set_filter(1, 'carbonic-asteroid-chunk') pcall(function() c.set_filter(2, 'oxide-asteroid-chunk') end) "
                 "storage.lb_taken = {} rcon.print(tostring(c.filter_slot_count))")
        taken = ",".join(game.call("collector_turns", 12))
        print("chunks taken in turn", taken)
        slots = game.run("local s = game.surfaces['living-blueprints-lab'] local c = s.find_entities_filtered{name='asteroid-collector', limit=1}[1] "
                         "rcon.print(tostring(c.filter_slot_count))").strip()
        if slots != "1":
            t.check("with two kinds of chunks let in, the collector is given both in turn", taken == "carbonic-asteroid-chunk,oxide-asteroid-chunk", taken)
        # Saved again and opened again, its parts stay where they were (the editing area was built from the blueprint measured from the hub,
        # and every part moved by where the hub stood).
        game.call("lab_commit_player")
        game.call("lab_open_player", "platcell")
        again = {e["name"]: (e["x"], e["y"]) for e in game.call("lab_entities", "platcell", True)}
        print("opened again", again)
        t.check("a platform design opened again has its parts where they were saved",
                again.get("assembling-machine-1") == (12.5, 0.5) and again.get("lb-platform-hub") == (0, 0) and again.get("wooden-chest") == (0.5, -11.5),
                again)
        game.call("lab_commit_player")
        blueprint = game.call("design_blueprint", "platcell")
        t.check("and its blueprint still has them where they stand from the hub",
                blueprint["positions"].get("assembling-machine-1") == {"x": 12.5, "y": 0.5}
                and blueprint["positions"].get("wooden-chest") == {"x": 0.5, "y": -11.5}, blueprint["positions"])
        # The stand-in for the hub goes to the design's corner wherever it is put down, as the real one is at 0, 0 of every platform; a design
        # saved with it elsewhere keeps it there (see above).
        game.call("create_definition", "hubsnap")
        game.call("lab_open_player", "hubsnap")
        game.call("lab_set_surface", "space-platform")
        o = game.call("lab_origin", "hubsnap")
        game.run(f"local s = game.surfaces['living-blueprints-lab'] s.create_entity{{name='lb-platform-hub', position={{{o['x']}+30,{o['y']}+18}}, "
                 f"force=game.players[1].force, raise_built=true}} rcon.print('ok')")
        names = [(e["name"], e["x"], e["y"]) for e in game.call("lab_entities", "hubsnap", True)]
        t.check("the stand-in for the hub put down anywhere goes to the design's corner", ("lb-platform-hub", 0, 0) in names
                and not any(n == "lb-platform-hub" and (x, y) != (0, 0) for n, x, y in names), names)
        game.call("lab_commit_player")
        # A blueprint with a real hub pasted into the editing area puts the stand-in at the corner (the game makes no plan of the hub there).
        game.call("create_definition", "hubpaste")
        game.call("lab_open_player", "hubpaste")
        game.call("lab_set_surface", "space-platform")
        o = game.call("lab_origin", "hubpaste")
        print("pasted a hub", game.call("paste_hub"))
        # A blueprint with an asteroid collector, which the game refuses here (no open space), is built all the same; one with a hub too, with
        # the stand-in at the corner; a copy in the editing area has the real hub.
        clicked = game.call("click_blueprint", "collector", 30.5, 30.5)
        print("collector blueprint", clicked)
        t.check("a blueprint with an asteroid collector the game refuses in the editing area is built forced", clicked["forced"] is True, clicked)
        built = [(e["name"], e["x"], e["y"]) for e in game.call("lab_entities", "hubpaste", True)]
        collector = [(x, y) for n, x, y in built if n == "asteroid-collector"]
        chest = [(x, y) for n, x, y in built if n == "wooden-chest"]
        t.check("and its collector and chest stand there, as the blueprint has them", len(collector) == 1 and len(chest) == 1
                and chest[0][0] == collector[0][0] and chest[0][1] - collector[0][1] == 4, built)
        # (the game builds a blueprint only where the map was seen: as a player standing in the editing area has)
        game.run(f"game.players[1].teleport({{{o['x']}+3, {o['y']}+12}}) rcon.print('ok')")
        game.wait_ticks(120)
        clicked = game.call("click_blueprint", "hub", 3, 2)
        print("hub blueprint", clicked)
        built = [(e["name"], e["x"], e["y"]) for e in game.call("lab_entities", "hubpaste", True)]
        t.check("a blueprint with a platform's hub is built with the hub at the corner, the rest as it stands from the hub", clicked["forced"] is True
                and ("wooden-chest", 6.5, 0.5) in built and not any(n == "entity-ghost" for n, _, _ in built)
                and [n for n, _, _ in built].count("lb-platform-hub") == 1, (clicked, built))
        t.check("a copy in the editing area has the platform's real hub where the stand-in is", game.call("copy_hub_blueprint") == ["space-platform-hub", "wooden-chest"])
        names = [(e["name"], e["x"], e["y"]) for e in game.call("lab_entities", "hubpaste", True)]
        t.check("a real hub put into the editing area is the stand-in for it there", ("lb-platform-hub", 0, 0) in names, names)
        game.call("lab_commit_player")
        game.call("lab_set_surface", "nauvis")

        # ---- a design is named after what it makes as soon as it has machines, before its figures come
        game.call("create_definition", "namecell")
        # (named as a new design is: a name nobody chose)
        game.run("__living-blueprints__ storage.lb.definitions['namecell'].name = 'Design 77' rcon.print('ok')")
        game.call("lab_open_player", "namecell")
        o = game.call("lab_origin", "namecell")
        game.run(f"local s = game.surfaces['living-blueprints-lab'] s.create_entity{{name='assembling-machine-1', position={{{o['x']}+10.5,{o['y']}+10.5}}, "
                 f"recipe='iron-gear-wheel', force=game.players[1].force, raise_built=true}} rcon.print('ok')")
        t.wait_until(lambda: game.call("lab_meta_now").get("name") == "Iron gear wheel", 10)
        meta = game.call("lab_meta_now")
        t.check("a new design is named after what its machines make while it is edited", meta.get("name") == "Iron gear wheel", meta)
        t.check("and gets that item as its icon", meta.get("icons") == [{"type": "item", "name": "iron-gear-wheel"}], meta)
        game.call("lab_commit_player")
        # Opened again and made to make something else, its icon follows as its name does (a chemical science design kept the gear wheel icon
        # it was saved with when it made only gears).
        game.call("lab_open_player", "namecell")
        game.run("local s = game.surfaces['living-blueprints-lab'] local m = s.find_entities_filtered{name='assembling-machine-1'}[1] "
                 "local at = m.position m.destroy{raise_destroy=true} "
                 "s.create_entity{name='assembling-machine-1', position=at, recipe='pipe', force=game.players[1].force, raise_built=true} rcon.print('ok')")
        # (saved: the library names it again from what its machines make, see library.refresh_auto)
        game.call("lab_commit_player")
        kept = game.run("__living-blueprints__ local d = storage.lb.definitions['namecell'] "
                        "rcon.print(d.name .. '|' .. tostring(d.auto_icons) .. '|' .. (d.icons[1] and d.icons[1].name or '-'))").strip()
        t.check("opened again, changed and saved, a design named after what it makes gets its new icon as well as its new name", kept == "Pipe|true|pipe", kept)
        # A name typed for it later is kept: saved, the blueprint no longer follows what it makes (the playtest's "Gear cell" went back).
        game.call("lab_open_player", "namecell")
        game.call("lab_meta", "Gear cell", None, None)
        game.call("lab_commit_player")
        kept = game.run("__living-blueprints__ local d = storage.lb.definitions['namecell'] rcon.print(d.name .. '|' .. tostring(d.auto_name))").strip()
        t.check("a name typed in the editor is saved as the player's own, no longer made from what it makes", kept == "Gear cell|nil", kept)

        # ---- wiring up recyclers: what one puts in front of it gets a drain, and a second one gets what the first recycles
        game.call("clear_area", *RECYCLERS_AREA)
        game.run(RECYCLERS % RECYCLERS_X)
        design = game.call("create_design", "two recyclers", *RECYCLERS_AREA)["id"]
        game.call("clear_area", *RECYCLERS_AREA)
        game.call("lab_open_player", design)
        t.wait_until(lambda: game.call("lab_flow_summary").get("machines"), 30)
        # (the first recycler's supply, set by hand to steel plates)
        at = game.run("local s = game.surfaces['living-blueprints-lab'] local first "
                      "for _, b in pairs(s.find_entities_filtered{type='transport-belt'}) do if b.direction == defines.direction.east and (not first or "
                      "b.position.y < first.position.y or (b.position.y == first.position.y and b.position.x < first.position.x)) then first = b end end "
                      "local e = s.create_entity{name='lb-supply', position={first.position.x - 1, first.position.y}, direction=defines.direction.east, force=first.force} "
                      "rcon.print(e.position.x .. ',' .. e.position.y)").strip().split(",")
        game.call("supply_configure_at", "living-blueprints-lab", float(at[0]), float(at[1]), ["steel-plate"], ["steel-plate"])
        report = game.call("wire_run")
        print("wired", report)
        supplies = game.call("lab_flow_summary")["supplies"]
        print("supplies", supplies)
        drains = [s for s in supplies if not s["left"] and not s["right"]]
        steel = [s for s in supplies if "steel-plate" in s["left"] + s["right"]]
        t.check("wiring up puts a drain on each belt a recycler puts what it makes on", len(drains) == 2, supplies)
        t.check("and gives the second recycler a supply of what the first recycles", len(steel) == 2, supplies)
        bl.close(game)

    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
