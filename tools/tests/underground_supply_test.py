"""A supply can stand where the other half of an underground belt would be in the next copy of a tiled design.

Right behind an underground exit with no entrance (facing the same way) it puts its items into the exit, as if they came up from below; right
after an underground entrance with no exit it takes away what goes down. Wiring up puts a supply behind such an exit, with what the machines
along it need, and a drain after such an entrance: neither half of the underground has to be part of the design.

Usage: python tools/tests/underground_supply_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import pathlib
import sys

import integration_test as t
import player_test as pt

LAB = "living-blueprints-lab"
EAST = 4


def main() -> int:
    with pt.joined_game() as game:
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
        # The bar of the figures, worked out again after a change: it never goes back, and ends full.
        game.run(f"game.surfaces['{LAB}'].create_entity{{name='wooden-chest', position={{x={ox + 20.5},y={oy + 20.5}}}, force=game.players[1].force}}")
        game.call("progress_log", True)
        game.rcon.command("/c __living-blueprints__ storage.lb.flow_change_log = true")
        game.call("flow_refresh_now")
        t.wait_until(lambda: (report().get("debug") or {}).get("job"), 30)
        t.wait_until(lambda: not report()["debug"].get("job"), 120)
        log = [value for _, value in game.call("progress_log")]
        t.check("the bar of the figures only goes forward and ends full", log and log[-1] == 1 and all(b >= a for a, b in zip(log, log[1:])), log)
        debug = report()["debug"]
        t.check("after a change, quick provisional figures are drawn before the real ones",
                debug.get("provisional") and debug.get("done") and debug["provisional"] <= debug["done"], debug)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # ---- robots between the chests of a design: a provider chest whose item a requester of the design asks for hands it on to that
        # requester (the requester gets what the provider is given, not all it asks for from outside); a provider chest whose item nothing in
        # the design asks for is a chest like any other (what takes from it takes what it is given)
        game.call("create_definition", "ug_robots")
        game.call("lab_open_player", "ug_robots")
        game.wait_ticks(60)
        o = game.call("lab_origin", "ug_robots")
        ox, oy = o["x"], o["y"]

        def cable_cell(x, y, chest_name, requested, plate="copper-plate", recipe="copper-cable"):
            """An infinity chest of plates, a burner inserter into a chest of the given kind; that chest's plates go on to a machine making
            `recipe` (through a requester chest asking for them when `requested`, else straight from the chest), whose products go into a wooden
            chest."""
            lua = (f"local s=game.surfaces['{LAB}'] local f=game.players[1].force "
                   f"local inf=s.create_entity{{name='infinity-chest', position={{x={ox + x},y={oy + y}}}, force=f}} "
                   f"inf.set_infinity_container_filter(1, {{name='{plate}', count=100, mode='at-least'}}) "
                   f"s.create_entity{{name='burner-inserter', position={{x={ox + x},y={oy + y + 1}}}, force=f, direction=0}} "
                   f"s.create_entity{{name='{chest_name}', position={{x={ox + x},y={oy + y + 2}}}, force=f}} ")
            feed_y = y + 2
            if requested:
                lua += (f"local r=s.create_entity{{name='requester-chest', position={{x={ox + x + 4},y={oy + y + 2}}}, force=f}} "
                        f"r.get_requester_point().add_section().set_slot(1, {{value='{plate}', min=100}}) ")
                x += 4
            lua += (f"s.create_entity{{name='fast-inserter', position={{x={ox + x},y={oy + feed_y + 1}}}, force=f, direction=0}} "
                    f"local a=s.create_entity{{name='assembling-machine-2', position={{x={ox + x},y={oy + feed_y + 3}}}, force=f}} a.set_recipe('{recipe}') "
                    f"s.create_entity{{name='fast-inserter', position={{x={ox + x},y={oy + feed_y + 5}}}, force=f, direction=0}} "
                    f"s.create_entity{{name='wooden-chest', position={{x={ox + x},y={oy + feed_y + 6}}}, force=f}} "
                    f"s.create_entity{{name='small-electric-pole', position={{x={ox + x + 1},y={oy + feed_y + 1}}}, force=f}} ")
            game.run(lua)
            return x

        requested_x = cable_cell(10.5, 10.5, "passive-provider-chest", True)
        # (its own item: a provider of the design that holds what a requester asks for hands it on, whichever cell it stands in)
        plain_x = cable_cell(30.5, 10.5, "passive-provider-chest", False, "iron-plate", "iron-stick")
        game.run(f"local s=game.surfaces['{LAB}'] local e=s.create_entity{{name='electric-energy-interface', position={{x={ox + 22},y={oy + 14}}}, "
                 "force=game.players[1].force} e.electric_buffer_size = 1e9 e.power_production = 1e8 "
                 f"for _, x in ipairs({{{ox + 12}, {ox + 16}, {ox + 20}, {ox + 24}, {ox + 28}}}) do s.create_entity{{name='small-electric-pole', "
                 f"position={{x=x, y={oy + 13.5}}}, force=game.players[1].force}} end")
        game.call("flow_refresh_now")
        t.wait_until(lambda: report().get("machines") and not (report().get("debug") or {}).get("job"), 120)
        cables = {round(m["x"] - ox, 1): m for m in report()["machines"] if m.get("recipe") in ("copper-cable", "iron-stick")}
        fed = cables.get(round(requested_x, 1))
        straight = cables.get(round(plain_x, 1))
        # (a burner inserter moves about 0.6 plates a second: the cable machine, 1.5 crafts a second at most, makes what that brings)
        t.check("a requester whose item a provider of the design holds gets what the provider is given, not all it asks for",
                fed and 0.3 < fed["crafts"] < 1.0, (fed, sorted(cables)))
        t.check("a provider chest whose item nothing in the design asks for passes on what it is given, as a chest does",
                straight and 0.3 < straight["crafts"] < 1.0, (straight, sorted(cables)))
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # ---- the editing area: an inserter built over another takes its place
        game.call("create_definition", "ug_inserter")
        game.call("lab_open_player", "ug_inserter")
        game.wait_ticks(60)
        o = game.call("lab_origin", "ug_inserter")
        ox, oy = o["x"], o["y"]
        game.run(f"local s=game.surfaces['{LAB}'] s.create_entity{{name='fast-inserter', position={{x={ox + 40.5},y={oy + 40.5}}}, force=game.players[1].force, direction=0}}")
        game.run("game.players[1].cursor_stack.set_stack({name='long-handed-inserter', count=10})")
        game.call("place_from_cursor", ox + 40.5, oy + 40.5, 0)
        now = game.run(f"local e=game.surfaces['{LAB}'].find_entities_filtered{{type='inserter', position={{x={ox + 40.5},y={oy + 40.5}}}}} "
                       "local out = {} for _, i in pairs(e) do out[#out+1] = i.name end rcon.print(table.concat(out, ','))").strip()
        t.check("in the editing area a long-handed inserter built over a fast one takes its place", now == "long-handed-inserter", now)
        game.run("game.players[1].clear_cursor()")
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # ---- a grid of snapping one tile narrower than the design: the copies interlock, and are shown, with nothing red where they share nothing
        pipes = game.call("import_text", ((_paths.TOOLS / "fixtures") / "pipe_column.txt").read_text().strip())["ids"][-1]
        game.call("lab_open_player", pipes)
        game.wait_ticks(60)
        box = game.call("lab_snap_state", True)["box"]
        width, height = box["right"] - box["left"], box["bottom"] - box["top"]
        game.call("lab_snap", width - 1, height, False)
        state = game.call("lab_snap_state", True)
        t.check("with a cell one tile narrower than the design the copies around are still shown as ghosts", state["ghosts"] > 0, state["ghosts"])
        red = game.run("local n = 0 for _, o in pairs(rendering.get_all_objects('living-blueprints')) do "
                       "if o.type == 'rectangle' and o.filled and o.color.r > 0.4 and o.color.g < 0.2 then n = n + 1 end end rcon.print(tostring(n))").strip()
        t.check("and nothing is marked red where the copies share nothing", red == "0", red)
        game.call("lab_commit_player")
        game.wait_ticks(30)
        game.call("create_definition", "ug_row")
        game.call("lab_open_player", "ug_row")
        game.wait_ticks(60)
        game.call("lab_place_child", "ug_row", pipes, 10, 10)
        t.wait_until(lambda: game.call("lab_pending_now")["pending"] >= 1, 10)
        game.call("lab_loop", "east", 3, 0)
        spots = [p["x"] for p in game.call("lab_pending_now")["positions"]]
        t.check("repeated inside another design, the copies are a cell apart (the cell of its snapping)",
                len(spots) == 3 and spots[1] - spots[0] == width - 1 and spots[2] - spots[1] == width - 1, spots)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # ---- a miner worked out on iron ore, placed on copper ore: its figures, and what its drain shows in Alt mode, are copper
        game.call("create_definition", "ug_miner")
        game.call("lab_open_player", "ug_miner")
        game.wait_ticks(60)
        o = game.call("lab_origin", "ug_miner")
        ox, oy = o["x"], o["y"]
        game.run(f"local s=game.surfaces['{LAB}'] local f=game.players[1].force "
                 f"s.create_entity{{name='electric-mining-drill', position={{x={ox + 31.5},y={oy + 31.5}}}, force=f, direction=8, raise_built=true}} "
                 f"for x = 30, 35 do s.create_entity{{name='transport-belt', position={{x={ox}+x+0.5,y={oy + 33.5}}}, force=f, direction={EAST}}} end")
        game.call("wire_run")
        game.wait_ticks(120)
        game.call("flow_refresh_now")

        def report():
            r = game.call("flow_last_report")
            return r if isinstance(r, dict) else {}
        t.wait_until(lambda: report().get("debug") and not report()["debug"].get("job") and report()["debug"].get("last"), 120)
        summary = game.call("lab_flow_summary").get("summary") or {}
        t.check("the miner's figures in the editing area give iron ore at its drain",
                any(m["name"] == "iron-ore" for m in summary.get("makes", [])) and any(d["items"] for d in summary.get("drains", [])), summary)
        game.call("lab_commit_player")
        game.wait_ticks(30)
        game.run("game.players[1].teleport({x=300, y=-30}, 'nauvis')")
        game.run("local s = game.surfaces.nauvis s.request_to_generate_chunks({x=300, y=0}, 2) s.force_generate_chunk_requests()")
        game.call("clear_area", 270, -20, 330, 20)
        game.run("local s = game.surfaces.nauvis for _, r in pairs(s.find_entities_filtered{area={{270,-20},{330,20}}, type='resource'}) do r.destroy() end "
                 "for x = 280, 320 do for y = -10, 10 do s.create_entity{name='copper-ore', position={x+0.5, y+0.5}, amount=5000} end end")
        game.call("give", "ug_miner")
        game.call("place_from_cursor", 300.5, 0.5, 0)
        game.wait_ticks(60)
        made = game.call("production")["produced"]
        t.check("placed on copper ore, the production counts copper ore, not iron ore", "item/copper-ore" in made and "item/iron-ore" not in made, made)
        marks = game.call("map_connection_marks", "ug_miner", None)
        sprites = [m["sprite"] for m in marks]
        t.check("and its drain shows copper ore in Alt mode", "item/copper-ore" in sprites and "item/iron-ore" not in sprites, marks)
        copper = [m for m in marks if m["sprite"] == "item/copper-ore"]
        # (the drill puts its ore on one lane: the marker sits on that lane's side of the east-going belt, as a supply's items do)
        t.check("the drain's marker sits on the lane the ore goes on, not across the belt",
                bool(copper) and all(abs(abs((m["y"] % 1) - 0.5) - 0.25) < 0.01 for m in copper), copper)
        info = " ".join(game.call("info_window_of", "ug_miner").get("lines") or [])
        t.check("the placement's window (a click or hover on its name) says it makes copper ore, not iron ore",
                "copper-ore" in info and "iron-ore" not in info, info)

        # ---- furnaces worked out on iron ore that smelt copper ore where they are placed: copper plates in the production, and no error on the way
        game.call("create_definition", "ug_smelt")
        game.call("lab_open_player", "ug_smelt")
        game.wait_ticks(60)
        o = game.call("lab_origin", "ug_smelt")
        ox, oy = o["x"], o["y"]
        game.run(f"local s=game.surfaces['{LAB}'] local f=game.players[1].force "
                 f"for x = 30, 38 do s.create_entity{{name='transport-belt', position={{x={ox}+x+0.5,y={oy + 30.5}}}, force=f, direction={EAST}}} end "
                 f"s.create_entity{{name='inserter', position={{x={ox + 34.5},y={oy + 31.5}}}, force=f, direction=0}} "
                 f"s.create_entity{{name='electric-furnace', position={{x={ox + 34.5},y={oy + 33.5}}}, force=f}} "
                 f"s.create_entity{{name='inserter', position={{x={ox + 34.5},y={oy + 35.5}}}, force=f, direction=0}} "
                 f"s.create_entity{{name='small-electric-pole', position={{x={ox + 33.5},y={oy + 35.5}}}, force=f}} "
                 f"for x = 30, 38 do s.create_entity{{name='transport-belt', position={{x={ox}+x+0.5,y={oy + 36.5}}}, force=f, direction={EAST}}} end")
        game.call("supply_place", LAB, ox + 29.5, oy + 30.5, EAST, ["iron-ore"], ["iron-ore"])
        game.call("wire_run")
        game.wait_ticks(300)
        game.call("flow_refresh_now")
        t.wait_until(lambda: report().get("debug") and not report()["debug"].get("job") and report()["debug"].get("last"), 120)
        game.call("lab_commit_player")
        game.wait_ticks(30)
        game.run("game.players[1].teleport({x=300, y=60}, 'nauvis')")
        game.run("local s = game.surfaces.nauvis s.request_to_generate_chunks({x=300, y=60}, 2) s.force_generate_chunk_requests()")
        game.call("clear_area", 280, 40, 330, 80)
        game.call("give", "ug_smelt")
        game.call("place_from_cursor", 300.5, 60.5, 0)
        game.wait_ticks(30)
        # (built for real, and given copper ore to smelt)
        game.run("local s = game.surfaces.nauvis for _, g in pairs(s.find_entities_filtered{area={{280,40},{330,80}}, type='entity-ghost'}) do "
                 "local name, position, direction, force = g.ghost_name, g.position, g.direction, g.force g.destroy() "
                 "s.create_entity{name=name, position=position, direction=direction, force=force, raise_built=true} end "
                 "for _, f in pairs(s.find_entities_filtered{area={{280,40},{330,80}}, type='furnace'}) do f.insert{name='copper-ore', count=20} "
                 "local i = s.create_entity{name='electric-energy-interface', position={f.position.x + 4, f.position.y + 4}, force='player'} "
                 "i.electric_buffer_size = 1e9 i.power_production = 1e8 / 60 i.energy = 5e8 "
                 "s.create_entity{name='substation', position={f.position.x + 4, f.position.y + 1}, force='player'} end")
        game.wait_ticks(300)
        made = game.call("production")["produced"]
        t.check("furnaces that smelt copper ore where they are placed count copper plates, not iron plates",
                "item/copper-plate" in made and "item/iron-plate" not in made, made)
        game.call("map_connection_marks", "ug_smelt", None)
        t.check("and the map is drawn with them without an error", True)
        # (the placements, their ore and power taken off the map again: the suites after this one build there, in any order, see run_all.Queue;
        # sync_test captured a belt of the miner's placement with its own machine)
        for area in ((270, -20, 330, 20), (280, 40, 330, 80)):
            game.call("clear_area", *area)
            game.run("local s = game.surfaces.nauvis for _, r in pairs(s.find_entities_filtered{area={{%d,%d},{%d,%d}}, type='resource'}) do "
                     "r.destroy() end" % area)

        # ---- research: a recipe productivity technology set in the research window reaches the recipe, and the figures of a machine that makes it
        game.call("create_definition", "ug_research")
        game.call("lab_open_player", "ug_research")
        game.wait_ticks(60)
        o = game.call("lab_origin", "ug_research")
        ox, oy = o["x"], o["y"]
        snapshot = game.call("research_snapshot")
        game.call("research_set", {"recipe:processing-unit-productivity": 3})
        bonus = game.run("rcon.print(tostring(game.forces['lb-editor'].recipes['processing-unit'].productivity_bonus))").strip()
        t.check("processing unit productivity set to level 3 gives its recipe +30% in the editing area", abs(float(bonus) - 0.3) < 1e-6, bonus)
        game.run(f"local s=game.surfaces['{LAB}'] local a=s.create_entity{{name='assembling-machine-2', position={{x={ox + 30.5},y={oy + 30.5}}}, "
                 f"force=game.players[1].force, raise_built=true}} a.set_recipe('processing-unit')")
        game.call("lab_flow_dump", "ug_research.lua")
        dumped = (t.ITEST / f"data{t.SUFFIX}" / "script-output" / "ug_research.lua").read_text()
        t.check("and the machine making processing units gives 1.3 of them a craft in the figures", "[\"processing-unit\"]=1.3" in dumped, dumped[:400])
        game.call("research_restore", snapshot)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # ---- a tiled smelter whose lines end where their items come up from an underground (a player's blueprint): the drain after such an exit
        # is a plain one in front of it, not an underground one, and is not taken for the feeder of the next copy's exit
        text = (_paths.TOOLS / "fixtures" / "underground_outputs.txt").read_text().strip()
        tiled = game.call("import_text", text)["ids"][-1]
        game.call("lab_open_player", tiled)
        t.wait_until(lambda: (lambda o: o.get("open") and not o.get("opening"))(game.call("lab_opening")), 120, 0.5)
        o = game.call("lab_origin", tiled)
        ox, oy = o["x"], o["y"]
        tests = "{'lb-supply', 'lb-supply-underground', 'electric-energy-interface'}"
        # (the blueprint came with the test parts of the editor it was made in: away with them, and wired up afresh)
        game.run(f"for _, e in pairs(game.surfaces['{LAB}'].find_entities_filtered{{area = {{{{{ox - 60}, {oy - 60}}}, {{{ox + 300}, {oy + 300}}}}}, "
                 f"name = {tests}}}) do e.destroy() end")
        report = game.call("wire_run")
        game.wait_ticks(5)
        placed = game.run(f"local r = {{}} for _, e in pairs(game.surfaces['{LAB}'].find_entities_filtered{{area = {{{{{ox - 60}, {oy - 60}}}, "
                          f"{{{ox + 300}, {oy + 300}}}}}, name = {{'lb-supply', 'lb-supply-underground'}}}}) do "
                          "r[#r + 1] = e.name .. (e.type == 'underground-belt' and ('/' .. e.belt_to_ground_type) or '') end rcon.print(table.concat(r, ' '))").split()
        t.check("each of the 14 lines that end after an underground exit gets a plain drain, and no underground one",
                report["outputs"] == 14 and placed.count("lb-supply") == 14 and "lb-supply-underground/output" not in placed, (report, placed))
        game.call("flow_refresh_now")
        t.wait_until(lambda: game.last_flow_report().get("machines") is not None and not (game.last_flow_report().get("debug") or {}).get("job"), 600, 0.5)
        drains = [e for e in game.last_flow_report().get("ends", []) if e.get("drain")]
        t.check("and iron plates arrive at every one of them", len(drains) == 14 and all("iron-plate" in (e.get("arriving") or "") for e in drains), drains)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # ---- the same for a pipe: a chemical plant whose input leaves under ground with no other half is fed below ground
        game.call("create_definition", "ug_pipe")
        game.call("edit_definition", "ug_pipe", {"op": "add", "element_id": "plant", "name": "chemical-plant", "x": 10.5, "y": 10.5, "direction": 0,
                                                 "settings": {"recipe": "lubricant"}})
        game.call("lab_open_player", "ug_pipe")
        t.wait_until(lambda: (lambda o: o.get("open") and not o.get("opening"))(game.call("lab_opening")), 120, 0.5)
        # (on the input's tile, its own side to the plant (south), its underground side away from it)
        game.call("lab_place", "ug_pipe", "pipe-to-ground", 9.5, 8.5, 8)
        report = game.call("wire_run")
        game.wait_ticks(300)
        o = game.call("lab_origin", "ug_pipe")
        joined = game.run(f"local s = game.surfaces['{LAB}'] local g = s.find_entities_filtered{{name = 'pipe-to-ground', position = {{{o['x'] + 9.5}, "
                          f"{o['y'] + 8.5}}}, radius = 0.5}}[1] local r = {{}} for _, c in pairs(g.get_fluid_box_pipe_connections(1)) do "
                          "if c.connection_type == 'underground' then r[#r + 1] = c.target and c.target.name or 'none' end end "
                          f"local plant = s.find_entities_filtered{{name = 'chemical-plant', position = {{{o['x'] + 10.5}, {o['y'] + 10.5}}}, radius = 0.5}}[1] "
                          "rcon.print(table.concat(r, ' ') .. ' ' .. tostring(plant.get_fluid_count('heavy-oil')))").split()
        t.check("an underground infinity pipe joins the pipe-to-ground below ground, and heavy oil reaches the plant through it",
                report["fluid_inputs"] == 1 and joined[0] == "lb-infinity-pipe-under-south" and float(joined[1]) > 0, (report, joined))
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # ---- labs: a lab fed from a belt passes its packs on to a second lab. Wiring up feeds red and green science (the first packs, in the game's
        # order); the figures count the two labs as one consumer of both packs, at their research speed over the seconds of a unit; in the editor the
        # labs use their packs at that pace
        game.call("create_definition", "ug_labs")
        game.call("lab_open_player", "ug_labs")
        t.wait_until(lambda: (lambda o: o.get("open") and not o.get("opening"))(game.call("lab_opening")), 120, 0.5)
        o = game.call("lab_origin", "ug_labs")
        ox, oy = o["x"], o["y"]

        def place(name, x, py, direction=0):
            return game.run(f"local s=game.surfaces['{LAB}'] local e=s.create_entity{{name='{name}', position={{x={ox + x},y={oy + py}}}, "
                            f"force=game.players[1].force, direction={direction}, raise_built=true}} rcon.print(e and e.name or 'none')").strip()

        placed = [place("lab", 20.5, 20.5), place("lab", 24.5, 20.5), place("medium-electric-pole", 22.5, 22.5),
                  place("inserter", 20.5, 22.5, 8), place("inserter", 22.5, 20.5, 12)]
        for x in range(17, 29):
            place("transport-belt", x + 0.5, 23.5, EAST)
        t.check("two labs, a pole, the belt's inserter and the one between the labs are built", "none" not in placed, placed)
        report = game.call("wire_run")
        t.check("wiring up feeds the labs red and green science", report["items"] == ["automation-science-pack", "logistic-science-pack"], report)
        game.wait_ticks(300)
        game.call("flow_refresh_now")
        t.wait_until(lambda: game.last_flow_report().get("machines") is not None and not (game.last_flow_report().get("debug") or {}).get("job"), 300, 0.5)
        labs = [m for m in game.last_flow_report().get("machines", []) if m.get("recipe") == "research"]
        speed = float(game.run(f"local l = game.surfaces['{LAB}'].find_entities_filtered{{type='lab', position={{{ox + 20.5}, {oy + 20.5}}}, radius=0.5}}[1] "
                               "rcon.print(tostring(l.prototype.get_researching_speed(l.quality) * (1 + l.force.laboratory_speed_modifier)))").strip())
        seconds = int(game.run("rcon.print(tostring(settings.global['lb-lab-unit-seconds'].value))").strip())
        t.check("the figures: one consumer for the chain, of both packs, at the two labs' speed over the seconds of a unit",
                len(labs) == 1 and set(labs[0].get("takes", {})) == {"automation-science-pack", "logistic-science-pack"}
                and abs(labs[0]["max"] - 2 * speed / seconds) < 0.005 * 2 * speed / seconds, (labs, speed, seconds))
        game.wait_ticks(1800)
        done = game.rcon.command("/sc __living-blueprints__ local n, labs = 0, 0 for _, units in pairs(storage.lb.lab.lab_done or {}) do n = n + units "
                                 "labs = labs + 1 end rcon.print(n .. ' ' .. labs)").split()
        expected = 2 * speed / seconds * 35  # (some 35 s of research in the 35 s since the packs came)
        t.check("in the editor both labs research, using their packs at about that pace", int(done[1]) == 2 and 0.5 * expected <= int(done[0]) <= 1.5 * expected,
                (done, expected))
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # ---- labs fed from a machine and from a chest, not a belt: an assembler makes red science from infinity chests of copper and gears and an
        # inserter puts it into a lab; a second lab takes red science from an infinity chest. Both labs are consumers in the figures, and the
        # assembler is not shown blocked (its packs go somewhere).
        game.call("create_definition", "ug_labs_fed")
        game.call("lab_open_player", "ug_labs_fed")
        t.wait_until(lambda: (lambda o: o.get("open") and not o.get("opening"))(game.call("lab_opening")), 120, 0.5)
        o = game.call("lab_origin", "ug_labs_fed")
        ox, oy = o["x"], o["y"]

        def put(name, x, py, direction=0, setup=""):
            return game.run(f"local s=game.surfaces['{LAB}'] local e=s.create_entity{{name='{name}', position={{x={ox + x},y={oy + py}}}, "
                            f"force=game.players[1].force, direction={direction}, raise_built=true}} {setup} rcon.print(e and e.name or 'none')").strip()

        def endless(item):
            return f"e.set_infinity_container_filter(1, {{name='{item}', count=50, mode='exactly'}})"

        # (an inserter faces the side it takes from: west, 12, for each of these)
        built = [put("assembling-machine-2", 19.5, 20.5, 0, "e.set_recipe('automation-science-pack')"),
                 put("infinity-chest", 16.5, 19.5, 0, endless("copper-plate")), put("inserter", 17.5, 19.5, 12),
                 put("infinity-chest", 16.5, 21.5, 0, endless("iron-gear-wheel")), put("inserter", 17.5, 21.5, 12),
                 put("inserter", 21.5, 20.5, 12), put("lab", 23.5, 20.5),
                 put("infinity-chest", 30.5, 20.5, 0, endless("automation-science-pack")), put("inserter", 31.5, 20.5, 12), put("lab", 33.5, 20.5),
                 put("substation", 21.5, 24.5), put("substation", 30.5, 24.5)]
        t.check("an assembler of red science feeding a lab, and a chest feeding another lab, are built", "none" not in built, built)
        game.call("wire_run")
        game.wait_ticks(300)
        game.call("flow_refresh_now")
        t.wait_until(lambda: game.last_flow_report().get("machines") is not None and not (game.last_flow_report().get("debug") or {}).get("job"), 300, 0.5)
        machines = game.last_flow_report().get("machines", [])
        research = [m for m in machines if m.get("recipe") == "research"]
        science = [m for m in machines if m.get("recipe") == "automation-science-pack"]
        t.check("both labs are consumers of red science in the figures (fed from a machine and from a chest)",
                len(research) == 2 and all(set(m.get("takes", {})) == {"automation-science-pack"} for m in research), research)
        t.check("the assembler making the packs runs (its packs go into the lab)",
                len(science) == 1 and (science[0].get("crafts") or 0) > 0, science)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
