"""What an inserter moves from a belt or onto one when its pickup and drop spots are its own (Bob's Adjustable Inserters), by hand size: the
belt-side companion of tools/flow/inserter_geometry.py (chest to chest), with the same spots.

  from_belt   a full belt ends at the pickup spot, coming across the arm where it can, else along it (topped up at its start by script); the
              inserter drops into a chest.
  to_belt     the inserter takes from a chest and drops on a belt that starts there, across the arm where it can, else along it, and carries the
              items off (taken away two tiles on, and counted).

The hand is the force's bonus, stepped through. Results go to tools/flow/inserter_geometry_belts.json: by kind, scenario and hand, a list of
{pickup, drop, rate} in the order of inserter_geometry.rigs() (rate nil where the belt would cross the inserter or the other end).

    python tools/flow/inserter_geometry_belts.py [kind ...] [--seconds N] [--hands 1,2,3]
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import os
import pathlib
import sys

os.environ["LB_HEADLESS"] = "1"
os.environ.setdefault("LB_INSTANCE", "c")

import bob_inserters_test as bob  # noqa: E402
import inserter_geometry as geo  # noqa: E402
import integration_test as t  # noqa: E402

OUT = pathlib.Path(__file__).with_name("inserter_geometry_belts.json")
PITCH = 9
COLUMNS = 24
HANDS = [1, 2, 3, 5, 8, 12]
DIRECTION = {(0, -1): 0, (1, 0): 4, (0, 1): 8, (-1, 0): 12}


def belt_way(tile, avoid, ending):
    """A belt for `tile`: the way it runs, across the arm if it can (a quarter turn from the line to the inserter), else along it, and its tiles.
    `ending`: it ends on the tile, coming from two tiles before (a belt to take from, standing full as it does at the last machine); else it
    starts there and runs on two tiles (a belt to drop on). None where every way would stand on the inserter or on one of `avoid`."""
    x, y = tile
    across = [(0, -1), (0, 1)] if abs(x) >= abs(y) else [(1, 0), (-1, 0)]
    along = [(1, 0), (-1, 0)] if abs(x) >= abs(y) else [(0, -1), (0, 1)]
    for way in across + along:
        if ending:
            tiles = [(x - 2 * way[0], y - 2 * way[1]), (x - way[0], y - way[1]), (x, y)]
        else:
            tiles = [(x, y), (x + way[0], y + way[1]), (x + 2 * way[0], y + 2 * way[1])]
        if all(tl != (0, 0) and tl not in avoid for tl in tiles):
            return way, tiles, way in across
    return None


def plan(scenario):
    out = []
    for rig in geo.rigs():
        pickup, tile = tuple(rig["pickup"]), tuple(rig["tile"])
        belt = belt_way(pickup, {tile}, True) if scenario == "from_belt" else belt_way(tile, {pickup}, False)
        if not belt:
            out.append(dict(rig, belt=None))
        else:
            out.append(dict(rig, way=list(belt[0]), belt=[list(b) for b in belt[1]], across=belt[2]))
    return out


BUILD = r'''
local s = game.surfaces.nauvis
local kind, scenario, rigs, x0, y0, pitch, columns = %s, %s, %s, %d, %d, %d, %d
storage.geo = storage.geo or {}
local list = {}
for index, rig in ipairs(rigs) do
  if rig.belt then
    local ox = x0 + ((index - 1) %% columns) * pitch + 0.5
    local oy = y0 + math.floor((index - 1) / columns) * pitch + 0.5
    local dir = ({['0,-1'] = 0, ['1,0'] = 4, ['0,1'] = 8, ['-1,0'] = 12})[rig.way[1] .. ',' .. rig.way[2]]
    local belts = {}
    for _, b in ipairs(rig.belt) do
      belts[#belts + 1] = s.create_entity{name = 'transport-belt', position = {ox + b[1], oy + b[2]}, direction = dir, force = 'player'}
    end
    local arm = s.create_entity{name = kind, position = {ox, oy}, force = 'player'}
    arm.pickup_position = {ox + rig.pickup[1], oy + rig.pickup[2]}
    arm.drop_position = {ox + rig.drop[1], oy + rig.drop[2]}
    local entry = {index = index, first = belts[1], last = belts[#belts], count = 0}
    if scenario == 'from_belt' then
      entry.chest = s.create_entity{name = 'iron-chest', position = {ox + rig.tile[1], oy + rig.tile[2]}, force = 'player'}
    else
      local source = s.create_entity{name = 'infinity-chest', position = {ox + rig.pickup[1], oy + rig.pickup[2]}, force = 'player'}
      source.set_infinity_container_filter(1, {name = 'iron-plate', count = 100, index = 1})
    end
    list[#list + 1] = entry
  end
end
storage.geo[scenario .. kind] = list
rcon.print(#list)
'''

# (every 6 ticks: the belts to take from topped up at their start; what reached the end of the belts to drop on counted and taken off)
TICK = r'''
script.on_nth_tick(6, function()
  for key, list in pairs(storage.geo or {}) do
    local from = key:sub(1, 9) == 'from_belt'
    for _, entry in ipairs(list) do
      if from then
        for lane = 1, 2 do
          local line = entry.first.get_transport_line(lane)
          while line.can_insert_at_back() do line.insert_at_back({name = 'iron-plate', count = 1}) end
        end
      else
        for lane = 1, 2 do
          local line = entry.last.get_transport_line(lane)
          local n = line.get_item_count('iron-plate')
          if n > 0 then entry.count = entry.count + n line.clear() end
        end
      end
    end
  end
end)
rcon.print('ok')
'''

COUNT = r'''
local out = {}
for key, list in pairs(storage.geo or {}) do
  local counts = {}
  for _, entry in ipairs(list) do
    counts[#counts + 1] = {entry.index, entry.chest and entry.chest.get_item_count('iron-plate') or entry.count}
  end
  out[key] = counts
end
rcon.print(helpers.table_to_json(out))
'''


def main() -> int:
    kinds = [a for a in sys.argv[1:] if not a.startswith("--") and not a.replace(",", "").isdigit()] or geo.KINDS
    seconds = int(sys.argv[sys.argv.index("--seconds") + 1]) if "--seconds" in sys.argv else 60
    hands = [int(h) for h in sys.argv[sys.argv.index("--hands") + 1].split(",")] if "--hands" in sys.argv else HANDS
    t.MODS = bob.mods_folder()
    game = t.Game(t.start_server())
    results = json.loads(OUT.read_text()) if OUT.exists() else {}
    plans = {scenario: plan(scenario) for scenario in ("from_belt", "to_belt")}
    try:
        rows = (len(geo.rigs()) + COLUMNS - 1) // COLUMNS
        x0, y0 = 200, 200
        blocks = [(kind, scenario) for kind in kinds for scenario in plans]
        width, height = COLUMNS * PITCH * len(blocks) + 40, rows * PITCH + 40
        game.run(f"game.surfaces.nauvis.request_to_generate_chunks({{{x0 + width // 2}, {y0 + height // 2}}}, {max(width, height) // 32 + 2}) "
                 "game.surfaces.nauvis.force_generate_chunk_requests()")
        game.call("clear_area", x0 - 10, y0 - 10, x0 + width, y0 + height)
        game.run(
            "local s = game.surfaces.nauvis "
            f"for x = {x0 - 4}, {x0 + width}, 16 do for y = {y0 - 4}, {y0 + height}, 16 do "
            "  s.create_entity{name = 'substation', position = {x + 0.0, y + 0.0}, force = 'player'} end end "
            f"local e = s.create_entity{{name = 'electric-energy-interface', position = {{{x0 - 3}, {y0 - 3}}}, force = 'player'}} "
            "e.power_production = 1e9 e.electric_buffer_size = 1e10")
        game.run("storage.geo = {}")
        for index, (kind, scenario) in enumerate(blocks):
            built = game.run(BUILD % (json.dumps(kind), json.dumps(scenario), t.lua_value(plans[scenario]), x0 + index * COLUMNS * PITCH, y0, PITCH,
                                      COLUMNS)).strip()
            print(f"{kind} {scenario}: {built} rigs", flush=True)
        t.check("the belts are kept going", game.run(TICK).strip() == "ok")
        game.run("game.forces.player.belt_stack_size_bonus = 0")
        for hand in hands:
            game.run(f"game.forces.player.inserter_stack_size_bonus = {hand - 1} game.forces.player.bulk_inserter_capacity_bonus = {hand - 1}")
            game.run("game.speed = 1")
            # (the chests emptied and the counts started again, then a settle: a hand of the last size may still be on its way)
            game.run("for _, list in pairs(storage.geo) do for _, e in ipairs(list) do e.count = 0 if e.chest then e.chest.clear_items_inside() end end end")
            game.run("game.speed = 20")
            game.wait_ticks(600)
            before = json.loads(game.run(COUNT))
            game.wait_ticks(seconds * 60)
            after = json.loads(game.run(COUNT))
            for kind, scenario in blocks:
                key = scenario + kind
                rates = [None] * len(plans[scenario])
                start = {i: n for i, n in before[key]}
                for i, n in after[key]:
                    rates[i - 1] = round((n - start[i]) / seconds, 3)
                results.setdefault(kind, {}).setdefault(scenario, {})[str(hand)] = [
                    {"pickup": p["pickup"], "drop": p["drop"], "way": p.get("way"), "across": p.get("across"), "rate": r}
                    for p, r in zip(plans[scenario], rates)]
                got = [r for r in rates if r is not None]
                print(f"hand {hand} {kind} {scenario}: {len(got)} rigs, {min(got)} .. {max(got)} items/s", flush=True)
            OUT.write_text(json.dumps(results, indent=0))
        game.run("game.speed = 1")
    finally:
        game.rcon.close()
        t.stop_server()
    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
