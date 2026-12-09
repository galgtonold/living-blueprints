"""What each kind of inserter really moves, by hand size and by what is at its two ends: chest to chest ("direct"), chest to belt and belt to chest.
All rigs of a kind are built side by side and run together with the editing area sped up; the hand size is set per inserter (the override), so the
rate of every hand size is measured, not worked out. Results go to tools/flow/inserter_matrix.json (items a second), used by runtime/flow/inserter_rates.lua.

    LB_INSTANCE=t python tools/flow/inserter_matrix.py [kind ...]
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import sys
import time
from pathlib import Path

import integration_test as t
import player_test as pt

KINDS = ["inserter", "long-handed-inserter", "fast-inserter", "bulk-inserter", "stack-inserter", "burner-inserter"]
HANDS = list(range(1, 13))
PITCH = 12
COLUMNS = {"direct": 30, "to_belt": 56, "from_belt": 82}
NORTH, EAST = 0, 4


def main() -> int:
    kinds = sys.argv[1:] or KINDS
    rcon = t.start_server()
    game = t.Game(rcon)
    result_path = Path(__file__).with_name("inserter_matrix.json")
    results = {}
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        game.call("create_definition", "matrix")
        game.call("lab_open_player", "matrix")
        time.sleep(3)
        o = game.call("lab_origin", "matrix")
        ox, oy = o["x"], o["y"]

        def lua(code):
            return game.run("local s=game.surfaces['living-blueprints-lab'] local f=game.players[1].force " + code).strip()

        def put(name, x, y, direction=NORTH, item=None, hand=None):
            code = f"local e=s.create_entity{{name='{name}', position={{x={ox + x},y={oy + y}}}, force=f, direction={direction}}} "
            if item:
                code += f"e.set_infinity_container_filter(1, {{name='{item}', count=100, mode='at-least'}}) "
            if name == 'burner-inserter':
                code += "e.burner.inventory.insert{name='coal', count=50} "
            if hand:
                code += f"e.inserter_stack_size_override={hand} "
            lua(code)

        def power(x, y):
            x, y = int(x), int(y)
            lua(f"s.create_entity{{name='substation', position={{x={ox + x},y={oy + y}}}, force=f}} "
                f"local e=s.create_entity{{name='electric-energy-interface', position={{x={ox + x + 3},y={oy + y}}}, force=f}} "
                "e.electric_buffer_size=1e12 e.power_production=1e9 e.power_usage=0")

        def count(x, y):
            return int(lua(f"rcon.print(tostring(s.find_entities_filtered{{name='iron-chest', position={{x={ox + x},y={oy + y}}}, radius=0.4}}[1].get_item_count('iron-plate')))"))

        # Every kind's rigs side by side (rows); the hand size is the force's bonus, stepped through, as it is in a game (the per-inserter override is
        # capped lower, so it does not show the larger hands).
        lua("for _, e in pairs(s.find_entities_filtered{area={{%s,%s},{%s,%s}}}) do if e.name ~= 'character' then e.destroy() end end"
            % (ox + 20, oy + 5, ox + 110, oy + PITCH * len(kinds) + 30))
        watch = {}
        for index, kind in enumerate(kinds):
            d = 2 if kind == "long-handed-inserter" else 1
            y = 10.5 + index * PITCH
            hand = None
            x = COLUMNS["direct"] + 0.5
            put("infinity-chest", x, y, item="iron-plate")
            put(kind, x, y + d, NORTH)
            put("iron-chest", x, y + 2 * d)
            power(x + 3, y + 4)
            watch[(kind, "direct")] = [(x, y + 2 * d)]
            x = COLUMNS["to_belt"]
            for bx in range(x, x + 12):
                put("transport-belt", bx + 0.5, y + 2 * d, EAST)
            put("infinity-chest", x + 0.5, y, item="iron-plate")
            put(kind, x + 0.5, y + d, NORTH)
            ends = []
            for bx in (8.5, 9.5, 10.5, 11.5):
                put("fast-inserter", x + bx, y + 2 * d + 1, NORTH)
                put("iron-chest", x + bx, y + 2 * d + 2)
                ends.append((x + bx, y + 2 * d + 2))
            power(x + 2, y + 2 * d + 4)
            watch[(kind, "to_belt")] = ends
            x = COLUMNS["from_belt"]
            for bx in range(x, x + 14):
                put("transport-belt", bx + 0.5, y + 2, EAST)
            for bx in range(0, 6):
                put("infinity-chest", x + bx + 0.5, y, item="iron-plate")
                put("fast-inserter", x + bx + 0.5, y + 1, NORTH)
                put("fast-inserter", x + bx + 0.5, y + 3, 8)
                put("infinity-chest", x + bx + 0.5, y + 4, item="iron-plate")
            put(kind, x + 10.5, y + 2 - d, 8)
            put("iron-chest", x + 10.5, y + 2 - 2 * d)
            power(x + 8, y + 7)
            watch[(kind, "from_belt")] = [(x + 10.5, y + 2 - 2 * d)]
        time.sleep(4)
        print('belt stack bonus', game.run("rcon.print(tostring(game.players[1].force.belt_stack_size_bonus)..' '..tostring(game.players[1].force.stack_inserter_capacity_bonus))"))
        game.run("game.speed = 10")
        for hand in HANDS:
            game.run(f"local f=game.players[1].force f.inserter_stack_size_bonus={hand - 1} f.bulk_inserter_capacity_bonus={hand - 1}")
            # Four windows per hand size, the chests at the ends emptied before each (a full chest stops an inserter, and the fast ones fill 32 slots in
            # a minute); the rate is the mean of the four.
            sums = {key: 0.0 for key in watch}
            rounds = 4
            for _ in range(rounds):
                lua("for _, e in pairs(s.find_entities_filtered{name='iron-chest', area={{%s,%s},{%s,%s}}}) do e.clear_items_inside() end"
                    % (ox + 20, oy + 5, ox + 110, oy + PITCH * len(kinds) + 30))
                time.sleep(1)
                start = {k: sum(count(*p) for p in v) for k, v in watch.items()}
                tick0 = int(game.run("rcon.print(game.tick)").strip())
                time.sleep(5)
                tick1 = int(game.run("rcon.print(game.tick)").strip())
                seconds = (tick1 - tick0) / 60
                for key, points in watch.items():
                    sums[key] += (sum(count(*p) for p in points) - start[key]) / seconds / rounds
            for (kind, scenario), rate in sums.items():
                results.setdefault(kind, {"direct": {}, "to_belt": {}, "from_belt": {}})[scenario][str(hand)] = round(rate, 3)
            print("hand", hand, {k[0][:6] + k[1][:2]: round(v, 2) for k, v in sums.items()})
            result_path.write_text(json.dumps(results, indent=1))
        game.run("game.speed = 1")
    finally:
        rcon.close()
        t.stop_server()
        pt.stop_client()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
