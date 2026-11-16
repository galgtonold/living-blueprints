"""A supply can stand where the other half of an underground belt would be in the next copy of a tiled design.

Right behind an underground exit with no entrance (facing the same way) it puts its items into the exit, as if they came up from below; right
after an underground entrance with no exit it takes away what goes down. Wiring up puts a supply behind such an exit, with what the machines
along it need, and a drain after such an entrance: neither half of the underground has to be part of the design.

Usage: python tools/underground_supply_test.py
"""
import sys

import integration_test as t
import player_test as pt

LAB = "linked-blueprints-lab"
EAST = 4


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")

        # ---- fed from below, drained below
        game.call("create_definition", "ug_feed")
        game.call("lab_open_player", "ug_feed")
        game.wait_ticks(60)
        o = game.call("lab_origin", "ug_feed")
        ox, oy = o["x"], o["y"]
        y = oy + 40.5

        def build(name, x, extra=""):
            lua = (f"local s=game.surfaces['{LAB}'] local e=s.create_entity{{name='{name}', position={{x={ox + x},y={y}}}, force=game.players[1].force, "
                   f"direction={EAST}{extra}}} rcon.print(e and e.name or 'none')")
            return game.run(lua).strip()

        t.check("an underground exit with no entrance is built", build("underground-belt", 30.5, ", type='output'") == "underground-belt")
        for x in range(31, 36):
            build("transport-belt", x + 0.5)
        t.check("and an entrance with no exit after the belt", build("underground-belt", 36.5, ", type='input'") == "underground-belt")
        game.call("supply_place", LAB, ox + 29.5, y, EAST, ["iron-plate"], ["copper-plate"])
        game.call("supply_place", LAB, ox + 37.5, y, EAST, [], [])

        def lanes(x):
            return game.run(f"local s=game.surfaces['{LAB}'] local b=s.find_entities_filtered{{position={{x={ox + x},y={y}}}, type={{'transport-belt','underground-belt'}}}}[1] "
                            "local out = {} for i = 1, b.get_max_transport_line_index() do local l = b.get_transport_line(i) "
                            "out[#out+1] = (l.get_item_count('iron-plate')) .. ':' .. (l.get_item_count('copper-plate')) end rcon.print(table.concat(out, ' '))").strip()

        t.wait_until(lambda: lanes(34.5) != "0:0 0:0", 20)
        on_belt = lanes(34.5).split()
        t.check("the supply behind the exit puts its items into it: iron on the left lane, copper on the right",
                on_belt[0].startswith(("1", "2", "3", "4")) and on_belt[0].endswith(":0") and on_belt[1].startswith("0:") and on_belt[1] != "0:0", on_belt)
        game.wait_ticks(300)
        entrance = lanes(36.5).split()
        t.check("the supply after the entrance takes away what goes down: nothing piles up below", all(lane in ("0:0", "1:0", "0:1", "1:1") for lane in entrance), entrance)
        t.check("so the belt keeps moving", lanes(33.5) != "0:0 0:0", lanes(33.5))
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # ---- wiring up: a gear machine fed by an exit with no entrance
        game.call("create_definition", "ug_wire")
        game.call("lab_open_player", "ug_wire")
        game.wait_ticks(60)
        o = game.call("lab_origin", "ug_wire")
        ox, oy = o["x"], o["y"]
        build("underground-belt", 30.5, ", type='output'")
        for x in range(31, 40):
            build("transport-belt", x + 0.5)
        t.check("an entrance with no exit at the end", build("underground-belt", 40.5, ", type='input'") == "underground-belt")
        game.run(f"local s=game.surfaces['{LAB}'] local f=game.players[1].force "
                 f"local a=s.create_entity{{name='assembling-machine-1', position={{x={ox + 35.5},y={y + 3}}}, force=f}} a.set_recipe('iron-gear-wheel') "
                 f"s.create_entity{{name='inserter', position={{x={ox + 35.5},y={y + 1}}}, force=f, direction=0}} "
                 f"s.create_entity{{name='small-electric-pole', position={{x={ox + 36.5},y={y + 1}}}, force=f}}")
        # a second line: a gear machine (fed from an infinity chest) puts its gears on a belt that goes down an entrance with no exit
        yb = y + 8
        game.run(f"local s=game.surfaces['{LAB}'] local f=game.players[1].force "
                 f"for x = 31, 39 do s.create_entity{{name='transport-belt', position={{x={ox}+x+0.5,y={yb}}}, force=f, direction={EAST}}} end "
                 f"s.create_entity{{name='underground-belt', type='input', position={{x={ox + 40.5},y={yb}}}, force=f, direction={EAST}}} "
                 f"local a=s.create_entity{{name='assembling-machine-1', position={{x={ox + 35.5},y={yb - 3}}}, force=f}} a.set_recipe('iron-gear-wheel') "
                 f"s.create_entity{{name='inserter', position={{x={ox + 35.5},y={yb - 1}}}, force=f, direction=0}} "
                 f"local c=s.create_entity{{name='infinity-chest', position={{x={ox + 35.5},y={yb - 6}}}, force=f}} "
                 f"c.set_infinity_container_filter(1, {{name='iron-plate', count=50, index=1}}) "
                 f"s.create_entity{{name='inserter', position={{x={ox + 35.5},y={yb - 5}}}, force=f, direction=0}} "
                 f"s.create_entity{{name='small-electric-pole', position={{x={ox + 36.5},y={yb - 1}}}, force=f}}")
        wired = game.call("wire_run")
        behind = game.run(f"local e=game.surfaces['{LAB}'].find_entities_filtered{{name='lb-supply-underground', position={{x={ox + 29.5},y={y}}}}}[1] "
                          "rcon.print(e and (tostring(e.direction) .. ' ' .. e.belt_to_ground_type) or 'none')").strip()
        t.check("wiring up puts an underground supply behind the exit with no entrance: an entrance, facing the same way", behind == f"{EAST} input", (behind, wired))
        t.check("with iron plates for the gear machine", "iron-plate" in wired.get("items", []), wired)
        after = game.run(f"local e=game.surfaces['{LAB}'].find_entities_filtered{{name='lb-supply-underground', position={{x={ox + 41.5},y={yb}}}}}[1] "
                         "rcon.print(e and e.belt_to_ground_type == 'output' and 'drain' or 'none')").strip()
        t.check("and a drain after the entrance with no exit that the gears go down: an underground exit", after == "drain", (after, wired))
        game.wait_ticks(600)
        piled = game.run(f"local s=game.surfaces['{LAB}'] local n = 0 for _, b in pairs(s.find_entities_filtered{{area={{{{{ox + 31},{yb - 0.5}}},{{{ox + 41},{yb + 0.5}}}}}, type={{'transport-belt','underground-belt'}}}}) do "
                         "for i = 1, b.get_max_transport_line_index() do n = n + b.get_transport_line(i).get_item_count() end end rcon.print(tostring(n))").strip()
        t.check("the gears do not pile up on their belt", int(piled) < 20, piled)
        again = game.call("wire_run")
        count = game.run(f"rcon.print(tostring(#game.surfaces['{LAB}'].find_entities_filtered{{name={{'lb-supply','lb-supply-underground'}}, area={{{{{ox + 20},{y - 3}}},{{{ox + 50},{yb + 3}}}}}}}))").strip()
        t.check("wiring up again keeps the two and adds none", count == "2", (count, again))
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # ---- a requester chest always has what it asks for: the machine it feeds is held back by nothing but its inserter
        game.call("create_definition", "ug_requester")
        game.call("lab_open_player", "ug_requester")
        game.wait_ticks(60)
        o = game.call("lab_origin", "ug_requester")
        ox, oy = o["x"], o["y"]
        game.run(f"local s=game.surfaces['{LAB}'] local f=game.players[1].force "
                 f"local c=s.create_entity{{name='requester-chest', position={{x={ox + 30.5},y={oy + 30.5}}}, force=f}} "
                 f"c.get_requester_point().add_section().set_slot(1, {{value='copper-plate', min=100}}) "
                 f"s.create_entity{{name='fast-inserter', position={{x={ox + 30.5},y={oy + 31.5}}}, force=f, direction=0}} "
                 f"local a=s.create_entity{{name='assembling-machine-2', position={{x={ox + 30.5},y={oy + 33.5}}}, force=f}} a.set_recipe('copper-cable') "
                 f"s.create_entity{{name='fast-inserter', position={{x={ox + 30.5},y={oy + 35.5}}}, force=f, direction=0}} "
                 f"s.create_entity{{name='wooden-chest', position={{x={ox + 30.5},y={oy + 36.5}}}, force=f}} "
                 f"s.create_entity{{name='small-electric-pole', position={{x={ox + 31.5},y={oy + 31.5}}}, force=f}}")
        game.call("wire_run")
        # a power interface that comes as a blueprint has it (empty, never set up by the editor) is the group's power all the same
        game.run(f"local s=game.surfaces['{LAB}'] for _, e in pairs(s.find_entities_filtered{{name='electric-energy-interface', area={{{{{ox},{oy}}},{{{ox + 60},{oy + 60}}}}}}}) do e.destroy() end "
                 f"local e=s.create_entity{{name='electric-energy-interface', position={{x={ox + 33},y={oy + 31}}}, force=game.players[1].force}} "
                 "e.electric_buffer_size = 0 e.power_production = 0")
        game.wait_ticks(130)
        energy = game.run(f"local e=game.surfaces['{LAB}'].find_entities_filtered{{name='electric-energy-interface', position={{x={ox + 33},y={oy + 31}}}, radius=1}}[1] "
                          "rcon.print(e and tostring(e.energy) or 'none')").strip()
        t.check("a power interface the editor did not set up itself (from a blueprint, or an undo) is kept charged", energy not in ("none", "0") and float(energy) > 1e6, energy)
        game.call("flow_refresh_now")

        def report():
            r = game.call("flow_last_report")
            return r if isinstance(r, dict) else {}
        t.wait_until(lambda: report().get("machines") and not (report().get("debug") or {}).get("job"), 120)
        machine = [m for m in report()["machines"] if m.get("recipe") == "copper-cable"]
        t.check("a machine fed from a requester chest is not short of what the chest asks for",
                machine and machine[0].get("cause_kind") not in ("supply", "short") and machine[0]["crafts"] > 0, machine)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)

    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
