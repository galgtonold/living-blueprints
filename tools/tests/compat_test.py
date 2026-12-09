"""Other mods' entities through the mod's main paths: a smoke test for compatibility.

Every buildable entity that a mod of the set adds (not the base game, Space Age, Quality or Elevated Rails) is placed on its own (a machine with a
recipe it can make), captured as a blueprint, its figures worked out, the blueprint opened in the editing area and saved there, and placed once
more where it is built from ghosts. What fails - an error a test call returns, or one the guard of runtime/base/perf.lua caught in a handler - is listed by mod.

Runs in an instance of its own (no client) with the mods folder given; the folder needs this mod and lb-screenshot-probe (the test interface)
next to the mods to check.

Usage: python tools/tests/compat_test.py MODS_DIR [--limit N] [--only MOD]
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import collections
import json
import os
import pathlib
import sys

os.environ["LB_HEADLESS"] = "1"
os.environ.setdefault("LB_INSTANCE", "c")

import integration_test as t  # noqa: E402

OWN = {"base", "core", "space-age", "quality", "elevated-rails", "living-blueprints", "lb-screenshot-probe"}
TYPES = ["assembling-machine", "furnace", "inserter", "transport-belt", "underground-belt", "splitter", "loader", "loader-1x1", "container",
         "logistic-container", "infinity-container", "pipe", "pipe-to-ground", "storage-tank", "mining-drill", "lab", "boiler", "generator",
         "electric-pole", "beacon", "roboport", "rocket-silo", "linked-belt", "linked-container", "pump", "reactor", "heat-pipe", "accumulator",
         "solar-panel", "lamp", "radar", "wall", "gate", "turret", "ammo-turret", "electric-turret", "fluid-turret", "agricultural-tower",
         "asteroid-collector", "fusion-reactor", "fusion-generator", "lightning-attractor", "cargo-landing-pad", "cargo-bay", "thruster"]

LIST = r'''
local types = %s
local own = %s
local out = {}
for name, p in pairs(prototypes.get_entity_filtered({ { filter = "type", type = types } })) do
  local ok, history = pcall(prototypes.get_history, p.type, name)
  history = ok and history or nil
  local by = history and history.created or "?"
  if not own[by] and p.items_to_place_this and #p.items_to_place_this > 0 and not p.hidden then
    local recipe
    if p.type == "assembling-machine" or p.type == "furnace" then
      for category in pairs(p.crafting_categories or {}) do
        for rname, r in pairs(prototypes.get_recipe_filtered({ { filter = "category", category = category } })) do
          if not r.hidden and not recipe then recipe = rname end
        end
      end
    end
    out[#out + 1] = { name = name, type = p.type, mod = by, recipe = recipe, w = math.ceil(p.tile_width or 1), h = math.ceil(p.tile_height or 1) }
  end
end
table.sort(out, function(a, b) return a.mod .. a.name < b.mod .. b.name end)
rcon.print(helpers.table_to_json(out))
'''



# nauvis's surface properties as they are, and how to set them back (a planet's building is placed with its planet's conditions)
RECORD = ("storage.lb_compat_properties = {} "
          "for name in pairs(prototypes.surface_property) do storage.lb_compat_properties[name] = game.surfaces.nauvis.get_property(name) end")
RESTORE = "for name, value in pairs(storage.lb_compat_properties or {}) do game.surfaces.nauvis.set_property(name, value) end"


def guarded_errors(game):
    state = game.call("strict", False)
    return {label: e.get("count", 0) for label, e in (state.get("errors") or {}).items()}


def main() -> int:
    mods = pathlib.Path(sys.argv[1]).resolve()
    limit = int(sys.argv[sys.argv.index("--limit") + 1]) if "--limit" in sys.argv else 10 ** 6
    only = sys.argv[sys.argv.index("--only") + 1] if "--only" in sys.argv else None
    t.MODS = mods
    game = t.Game(t.start_server())
    problems = collections.defaultdict(list)
    tested = collections.Counter()
    try:
        game.call("strict", False)  # (an error in a handler is caught and counted, not fatal: the run goes on and reports it)
        surface_ok = game.run("rcon.print(game.surfaces.nauvis and 'yes' or 'no')").strip()
        entities = json.loads(game.run(LIST % (t.lua_value(TYPES), t.lua_value({name: True for name in OWN}))))
        entities = [e for e in entities if not only or e["mod"] == only][:limit]
        print(f"{len(entities)} entities of {len({e['mod'] for e in entities})} mods to check ({surface_ok})", flush=True)
        game.run(RECORD)
        x0, y0 = 2000, 2000
        for index, entity in enumerate(entities):
            x, y = x0 + (index % 20) * 80, y0 + (index // 20) * 60
            before = guarded_errors(game)
            step = "place"
            try:
                # (the cell and its placement beside it, as big as the building: Py's pastures are larger than a cell)
                game.call("clear_area", x - 2, y - 2, x + max(34, 2 * (8 + entity["w"]) + 4), y + max(20, 12 + entity["h"]))
                game.run(f"game.surfaces.nauvis.request_to_generate_chunks({{{x}, {y}}}, 2) game.surfaces.nauvis.force_generate_chunk_requests()")
                cx, cy = x + 4 + entity["w"] / 2, y + 4 + entity["h"] / 2
                # Placed where a player could place it: on the ground (landfill where the spot is water), or on a floor of the mod it comes from (Space Exploration's space
                # buildings stand on its platform scaffold, which a design made in space carries as its tiles). What no floor makes placeable
                # (a core miner needs a core fissure) is a limit of the test, not a fault. A building of one planet (its surface conditions: Cerys,
                # Moshine) gets those conditions on nauvis for its turn: the properties are set back before the next.
                game.run(RESTORE)
                floor = game.run(
                    "local s, name, at = game.surfaces.nauvis, %s, {%s, %s} "
                    "if s.can_place_entity{name = name, position = at, force = 'player'} then rcon.print('ground') return end "
                    "for _, c in pairs(prototypes.entity[name].surface_conditions or {}) do "
                    "  s.set_property(c.property, c.min ~= nil and c.min > -1e300 and c.min or c.max) end "
                    "if s.can_place_entity{name = name, position = at, force = 'player'} then rcon.print('conditions') return end "
                    "for _, tile in ipairs({'landfill', 'se-space-platform-scaffold', 'se-space-platform-plating', 'se-spaceship-floor'}) do "
                    "  if prototypes.tile[tile] then local tiles = {} "
                    "    for tx = %d, %d do for ty = %d, %d do tiles[#tiles + 1] = {name = tile, position = {tx, ty}} end end "
                    "    s.set_tiles(tiles) "
                    "    if s.can_place_entity{name = name, position = at, force = 'player'} then rcon.print(tile) return end end end "
                    "rcon.print('none')" % (json.dumps(entity["name"]), cx, cy, x, x + 8 + entity["w"], y, y + 8 + entity["h"])).strip()
                if floor == "none":
                    problems[entity["mod"]].append((entity["name"], "no floor here lets a player place it (a test limit, not a fault)"))
                    continue
                placed = game.run(
                    "local e = game.surfaces.nauvis.create_entity{name = %s, position = {%s, %s}, force = 'player'} "
                    "if e and %s and e.set_recipe then pcall(e.set_recipe, %s) end rcon.print(e and 'ok' or 'no')"
                    % (json.dumps(entity["name"]), cx, cy, "true" if entity.get("recipe") else "false", json.dumps(entity.get("recipe") or ""))).strip()
                if placed != "ok":
                    problems[entity["mod"]].append((entity["name"], "could not be placed on nauvis (a test limit, not a fault)"))
                    continue
                step = "capture"
                design = game.call("create_design", f"compat {entity['name']}", x, y, x + 8 + entity["w"], y + 8 + entity["h"])
                if not isinstance(design, dict) or "id" not in design:
                    problems[entity["mod"]].append((entity["name"], f"capture: {design}"))
                    continue
                step = "figures"
                report = game.call("flow_report", x, y, x + 8 + entity["w"], y + 8 + entity["h"])
                if isinstance(report, dict) and report.get("error"):
                    problems[entity["mod"]].append((entity["name"], f"figures: {report['error']}"))
                step = "editor"
                opened = game.call("lab_open", design["id"])
                if not opened.get("ok"):
                    problems[entity["mod"]].append((entity["name"], f"editor: {opened.get('error')}"))
                else:
                    step = "save"
                    saved = game.call("lab_commit")
                    if isinstance(saved, dict) and saved.get("error"):
                        problems[entity["mod"]].append((entity["name"], f"save: {saved['error']}"))
                step = "placement"
                game.call("track", design["id"], x + max(16, 8 + entity["w"] + 2), y, 0)
                game.wait_ticks(120)
                after = guarded_errors(game)
                caught = {label: n - before.get(label, 0) for label, n in after.items() if n > before.get(label, 0)}
                if caught:
                    problems[entity["mod"]].append((entity["name"], f"errors caught in {caught}"))
                tested[entity["mod"]] += 1
            except RuntimeError as error:
                problems[entity["mod"]].append((entity["name"], f"{step}: {str(error)[:300]}"))
    finally:
        state = game.call("strict", False)
        game.rcon.close()
        t.stop_server()
    print("\nmod".ljust(40), "checked  problems")
    for mod in sorted(set(tested) | set(problems)):
        print(f"{mod:40s} {tested[mod]:7d}  {len(problems[mod]):8d}")
        for name, what in problems[mod][:12]:
            print(f"    {name}: {what}")
    errors = state.get("errors") or {}
    if errors:
        print("\nerrors the guard caught:", json.dumps({k: {"count": v["count"], "message": v["message"][:400]} for k, v in errors.items()}, indent=1))
    real = sum(1 for mod in problems for _, what in problems[mod] if "a test limit" not in what)
    return 1 if real else 0


if __name__ == "__main__":
    sys.exit(main())
