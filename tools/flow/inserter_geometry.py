"""What an inserter moves when its pickup and drop spots are its own (Bob's Adjustable Inserters): chest to chest, a hand of one, for every drop
tile within three tiles and the pickup tiles of one eighth of that square (the others are the same turned or flipped). All rigs run at once in a
headless game (instance c, the mods of tools/tests/bob_inserters_test.py), powered without end. Results go to tools/flow/inserter_geometry.json: by kind, a list
of {pickup = [x, y], drop = [x, y], rate = items a second}, the drop spot as Bob's sets it (the tile's middle, 0.2 further out).

    python tools/flow/inserter_geometry.py [kind ...] [--seconds N]
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import os
import pathlib
import sys

os.environ["LB_HEADLESS"] = "1"
os.environ.setdefault("LB_INSTANCE", "c")

import bob_inserters_test as bob  # noqa: E402
import integration_test as t  # noqa: E402

KINDS = ["inserter", "long-handed-inserter", "fast-inserter", "bulk-inserter"]
PICKUPS = [(-1, 0), (-2, 0), (-3, 0), (-1, -1), (-2, -1), (-3, -1), (-2, -2), (-3, -2), (-3, -3)]
PITCH = 8
OUT = pathlib.Path(__file__).with_name("inserter_geometry.json")


def drop_spot(tile):
    # (Bob's "far" drop: 0.2 past the tile's middle, away from the inserter, as the game's own inserters drop at 1.2)
    return [tile[0] + (0.2 if tile[0] > 0 else -0.2 if tile[0] < 0 else 0), tile[1] + (0.2 if tile[1] > 0 else -0.2 if tile[1] < 0 else 0)]


def rigs():
    out = []
    for pickup in PICKUPS:
        for dx in range(-3, 4):
            for dy in range(-3, 4):
                if (dx, dy) != (0, 0) and (dx, dy) != pickup:
                    out.append({"pickup": list(pickup), "tile": [dx, dy], "drop": drop_spot((dx, dy))})
    return out


BUILD = r'''
local s = game.surfaces.nauvis
local kind, rigs, x0, y0, pitch, columns = %s, %s, %d, %d, %d, %d
for index, rig in ipairs(rigs) do
  local ox = x0 + ((index - 1) %% columns) * pitch + 0.5
  local oy = y0 + math.floor((index - 1) / columns) * pitch + 0.5
  local source = s.create_entity{name = 'infinity-chest', position = {ox + rig.pickup[1], oy + rig.pickup[2]}, force = 'player'}
  source.set_infinity_container_filter(1, {name = 'iron-plate', count = 100, index = 1})
  s.create_entity{name = 'iron-chest', position = {ox + rig.tile[1], oy + rig.tile[2]}, force = 'player'}
  local arm = s.create_entity{name = kind, position = {ox, oy}, force = 'player'}
  arm.pickup_position = {ox + rig.pickup[1], oy + rig.pickup[2]}
  arm.drop_position = {ox + rig.drop[1], oy + rig.drop[2]}
end
rcon.print('ok')
'''

COUNT = r'''
local s = game.surfaces.nauvis
local rigs, x0, y0, pitch, columns = %s, %d, %d, %d, %d
local out = {}
for index, rig in ipairs(rigs) do
  local ox = x0 + ((index - 1) %% columns) * pitch + 0.5
  local oy = y0 + math.floor((index - 1) / columns) * pitch + 0.5
  local chest = s.find_entity('iron-chest', {ox + rig.tile[1], oy + rig.tile[2]})
  out[index] = chest and chest.get_item_count('iron-plate') or -1
end
rcon.print(helpers.table_to_json(out))
'''


def lua(value):
    return t.lua_value(value)


def main() -> int:
    kinds = [a for a in sys.argv[1:] if not a.startswith("--") and not a.isdigit()] or KINDS
    seconds = int(sys.argv[sys.argv.index("--seconds") + 1]) if "--seconds" in sys.argv else 60
    t.MODS = bob.mods_folder()
    game = t.Game(t.start_server())
    results = json.loads(OUT.read_text()) if OUT.exists() else {}
    layout = rigs()
    columns = 24
    try:
        rows = (len(layout) + columns - 1) // columns
        x0, y0 = 200, 200
        width, height = columns * PITCH * len(kinds) + 40, rows * PITCH + 40
        game.run(f"game.surfaces.nauvis.request_to_generate_chunks({{{x0 + width // 2}, {y0 + height // 2}}}, {max(width, height) // 32 + 2}) "
                 "game.surfaces.nauvis.force_generate_chunk_requests()")
        game.call("clear_area", x0 - 10, y0 - 10, x0 + width, y0 + height)
        # (power without end: one interface and substations over the whole field)
        game.run(
            "local s = game.surfaces.nauvis "
            f"for x = {x0 - 4}, {x0 + width}, 16 do for y = {y0 - 4}, {y0 + height}, 16 do "
            "  s.create_entity{name = 'substation', position = {x + 0.0, y + 0.0}, force = 'player'} end end "
            f"local e = s.create_entity{{name = 'electric-energy-interface', position = {{{x0 - 3}, {y0 - 3}}}, force = 'player'}} "
            "e.power_production = 1e9 e.electric_buffer_size = 1e10")
        origins = {}
        for index, kind in enumerate(kinds):
            ox = x0 + index * columns * PITCH
            origins[kind] = ox
            built = game.run(BUILD % (json.dumps(kind), lua(layout), ox, y0, PITCH, columns)).strip()
            t.check(f"{len(layout)} rigs of {kind} built", built == "ok", built)
        game.run("game.speed = 20")
        game.wait_ticks(600)
        before = {kind: json.loads(game.run(COUNT % (lua(layout), origins[kind], y0, PITCH, columns))) for kind in kinds}
        game.wait_ticks(seconds * 60)
        after = {kind: json.loads(game.run(COUNT % (lua(layout), origins[kind], y0, PITCH, columns))) for kind in kinds}
        game.run("game.speed = 1")
        for kind in kinds:
            results[kind] = [{"pickup": rig["pickup"], "drop": rig["drop"], "rate": round((a - b) / seconds, 3)}
                             for rig, b, a in zip(layout, before[kind], after[kind])]
            rates = [r["rate"] for r in results[kind]]
            print(f"{kind}: {min(rates)} .. {max(rates)} items/s", flush=True)
        OUT.write_text(json.dumps(results, indent=0))
    finally:
        game.rcon.close()
        t.stop_server()
    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
