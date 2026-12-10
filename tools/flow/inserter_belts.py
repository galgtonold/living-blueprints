"""What each kind of inserter moves to and from belts of every speed, with items lying one by one or in stacks (the belt stack size, Space Age's
stacked belts), normal and legendary. tools/flow/inserter_matrix.py measured on a yellow belt only, which brings and takes at most 15 items a
second: there a bulk inserter took 14 a second from it with any hand above eight, the belt's limit, not its own. On a turbo belt of stacks of four
a legendary one takes four times that.

Every rig of one belt stack size runs at once: for each belt, a supply of iron (lb-supply, as full as the belt takes, in stacks) with the arm
taking from it into a chest (from_belt), and an infinity chest with the arm putting onto a belt that runs into a drain (to_belt). The hand is the
force's bonus, stepped through as in tools/flow/inserter_matrix.py. Results go to tools/flow/inserter_belts.json: belt -> stack -> kind ->
quality -> scenario -> hand -> items a second; tools/flow/gen_inserter_belt_speed_rates.py makes runtime/flow/inserter_belt_speed_rates.lua of it.

    python tools/flow/inserter_belts.py [--stacks 1,4] [--rounds 3] [--ticks 600]
(It uses the shared test game, instance t, through tools/lab_session.py: never while run_all.py runs there.)
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import os
import sys

os.environ.setdefault("LB_INSTANCE", "t")
import lab_session  # noqa: E402

KINDS = ["inserter", "long-handed-inserter", "fast-inserter", "bulk-inserter", "stack-inserter"]
QUALITIES = ["normal", "legendary"]
BELTS = ["transport-belt", "fast-transport-belt", "express-transport-belt", "turbo-transport-belt"]
HANDS = list(range(1, 13))
PITCH = 7
NORTH, EAST, SOUTH = 0, 4, 8
SURFACE = "living-blueprints-lab"
RESULT = _paths.ROOT / "tools" / "flow" / "inserter_belts.json"


def main() -> int:
    argv = sys.argv[1:]
    stacks = [int(v) for v in argv[argv.index("--stacks") + 1].split(",")] if "--stacks" in argv else [1, 2, 3, 4]
    rounds = int(argv[argv.index("--rounds") + 1]) if "--rounds" in argv else 3
    ticks = int(argv[argv.index("--ticks") + 1]) if "--ticks" in argv else 600
    game = lab_session.open_game()
    game.call("reset_all")
    game.call("ensure_character")
    game.call("create_definition", "beltrig")
    game.call("lab_open_player", "beltrig")
    o = game.call("lab_origin", "beltrig")
    ox, oy = o["x"], o["y"]

    def lua(code):
        return game.rcon.command("/sc local s = game.surfaces['%s'] local f = game.forces['lb-editor'] or game.players[1].force %s" % (SURFACE, code)).strip()

    present = lua("local o = {} for _, n in pairs(%s) do if prototypes.entity[n] then o[#o + 1] = n end end rcon.print(table.concat(o, ','))"
                  % ("{" + ",".join("'%s'" % n for n in KINDS + BELTS) + "}")).split(",")
    kinds = [k for k in KINDS if k in present]
    belts = [b for b in BELTS if b in present]
    force = lua("rcon.print(f.name)")
    print("force", force, "kinds", kinds, "belts", belts)

    def put(name, x, y, direction=NORTH, quality="normal", item=None):
        code = ("local e = s.create_entity{name = '%s', position = {x = %s, y = %s}, force = f, direction = %d, quality = '%s'} "
                % (name, ox + x, oy + y, direction, quality))
        if item:
            code += "e.set_infinity_container_filter(1, {name = '%s', count = 100, mode = 'at-least'}) " % item
        lua(code)

    rows = [(k, q) for k in kinds for q in QUALITIES]
    width = 34 * len(belts)
    height = PITCH * len(rows) + 10

    def build(stack):
        lua("for _, e in pairs(s.find_entities_filtered{area = {{%s, %s}, {%s, %s}}}) do if e.type ~= 'character' then e.destroy() end end"
            % (ox - 2, oy - 2, ox + width + 20, oy + height + 10))
        # (power: an interface and substations over the whole area)
        lua("local e = s.create_entity{name = 'electric-energy-interface', position = {x = %s, y = %s}, force = f} e.electric_buffer_size = 1e12 "
            "e.power_production = 1e10 e.power_usage = 0" % (ox + 1, oy - 1))
        for sx in range(0, width + 18, 16):
            for sy in range(0, height + 8, 16):
                put("substation", sx + 1, sy - 1 if sy == 0 else sy + 0.0)
        watch = {}
        for r, (kind, quality) in enumerate(rows):
            d = 2 if kind == "long-handed-inserter" else 1
            y = 4.5 + r * PITCH
            for b, belt in enumerate(belts):
                x = 4 + 34 * b
                # from_belt: supply, 12 belts, the arm over the eighth taking into a chest (the belt stands full past it, as a belt that ends at its arms)
                game.call("supply_make", ox + x + 0.5, oy + y + 2 * d, "east", ["iron-plate"], ["iron-plate"], 0, 0, SURFACE, stack)
                for bx in range(1, 13):
                    put(belt, x + bx + 0.5, y + 2 * d, EAST)
                put(kind, x + 8.5, y + d, SOUTH, quality)
                put("steel-chest", x + 8.5, y)
                watch[(belt, kind, quality, "from_belt")] = ("chest", x + 8.5, y)
                # to_belt: an infinity chest, the arm putting on a belt that runs into a drain
                x2 = x + 16
                put("infinity-chest", x2 + 3.5, y, item="iron-plate")
                put(kind, x2 + 3.5, y + d, NORTH, quality)
                for bx in range(1, 12):
                    put(belt, x2 + bx + 0.5, y + 2 * d, EAST)
                game.call("supply_make", ox + x2 + 12.5, oy + y + 2 * d, "east", [], [], 0, 0, SURFACE, stack)
                watch[(belt, kind, quality, "to_belt")] = ("drain", x2 + 12.5, y + 2 * d)
        return watch

    results = json.loads(RESULT.read_text()) if RESULT.exists() else {}
    game.rcon.command("/sc game.speed = 50")  # (the rates are counted in ticks: the faster the better)
    for stack in stacks:
        lua("f.belt_stack_size_bonus = %d" % (stack - 1))
        watch = build(stack)
        game.wait_ticks(120)
        for hand in HANDS:
            lua("f.inserter_stack_size_bonus = %d f.bulk_inserter_capacity_bonus = %d" % (hand - 1, hand - 1))
            sums = {key: 0.0 for key in watch}
            game.wait_ticks(240)  # (hands of the old size swung out)
            for _ in range(rounds):
                lua("for _, e in pairs(s.find_entities_filtered{name = 'steel-chest', area = {{%s, %s}, {%s, %s}}}) do e.clear_items_inside() end"
                    % (ox - 2, oy - 2, ox + width + 20, oy + height + 10))
                for key, (what, x, y) in watch.items():
                    if what == "drain":
                        game.call("supply_removed", ox + x, oy + y, True, SURFACE)
                tick0 = int(game.rcon.command("/sc rcon.print(tostring(game.tick))").strip())
                game.wait_ticks(ticks)
                counts = {}
                chests = lua("local o = {} for _, e in pairs(s.find_entities_filtered{name = 'steel-chest', area = {{%s, %s}, {%s, %s}}}) do "
                             "o[#o + 1] = (e.position.x - %s) .. ',' .. (e.position.y - %s) .. '=' .. e.get_item_count('iron-plate') end "
                             "rcon.print(table.concat(o, ';'))" % (ox - 2, oy - 2, ox + width + 20, oy + height + 10, ox, oy))
                for part in chests.split(";"):
                    if part:
                        spot, n = part.split("=")
                        px, py = spot.split(",")
                        counts[(round(float(px), 1), round(float(py), 1))] = int(n)
                for key, (what, x, y) in watch.items():
                    if what == "drain":
                        removed = game.call("supply_removed", ox + x, oy + y, False, SURFACE)
                        counts[(round(x, 1), round(y, 1))] = sum((removed.get("left") or {}).values()) + sum((removed.get("right") or {}).values())
                seconds = (int(game.rcon.command("/sc rcon.print(tostring(game.tick))").strip()) - tick0) / 60
                for key, (what, x, y) in watch.items():
                    sums[key] += counts.get((round(x, 1), round(y, 1)), 0) / seconds / rounds
            for (belt, kind, quality, scenario), rate in sums.items():
                (results.setdefault(belt, {}).setdefault(str(stack), {}).setdefault(kind, {}).setdefault(quality, {})
                 .setdefault(scenario, {}))[str(hand)] = round(rate, 3)
            print("stack", stack, "hand", hand, {"%s/%s/%s/%s" % (b[:5], k[:4], q[:1], s_[:2]): round(v, 1) for (b, k, q, s_), v in sums.items()
                                                 if b == belts[-1]}, flush=True)
            RESULT.write_text(json.dumps(results, indent=1))
    game.rcon.command("/sc game.speed = 1")
    lua("f.belt_stack_size_bonus = 0 f.inserter_stack_size_bonus = 0 f.bulk_inserter_capacity_bonus = 0")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
