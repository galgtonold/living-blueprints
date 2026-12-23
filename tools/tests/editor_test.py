"""The editing area: item plans become items, rates, designs made from a selection, and editing a sub-design.

Usage: python tools/tests/editor_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import sys

import integration_test as t
import player_test as pt

ORIGIN = 500


def main() -> int:
    with pt.joined_game() as game:
        game.call("ensure_character")
        game.run("game.surfaces.nauvis.request_to_generate_chunks({x=%d,y=%d}, 3) game.surfaces.nauvis.force_generate_chunk_requests()"
                 % (ORIGIN, ORIGIN))
        game.call("clear_area", ORIGIN - 5, ORIGIN - 5, ORIGIN + 40, ORIGIN + 40)
        game.call("place", "transport-belt", ORIGIN + 4.5, ORIGIN + 4.5, 0)
        game.call("place", "transport-belt", ORIGIN + 5.5, ORIGIN + 4.5, 0)
        child = game.call("create_design", "Belt pair", ORIGIN + 4, ORIGIN + 4, ORIGIN + 8, ORIGIN + 8)["id"]
        game.call("clear_area", ORIGIN - 5, ORIGIN - 5, ORIGIN + 40, ORIGIN + 40)
        game.call("place", "inserter", ORIGIN + 4.5, ORIGIN + 4.5, 0)
        parent = game.call("create_design", "Inserter cell", ORIGIN + 4, ORIGIN + 4, ORIGIN + 8, ORIGIN + 8)["id"]
        game.call("link", parent, child, 6, 0, 0)

        # ---- item plans in the editing area
        t.check("the player opens the design", game.call("lab_open_player", parent).get("ok") is True)
        game.call("rebuild_banner")
        picked = game.call("icon_pick", 1, "iron-plate")
        t.check("the icon preview shows the chosen icon, and the action buttons sit in a row of their own below the name",
                picked.get("icons") == 1 and picked.get("pushed") is True, picked)
        game.call("icon_pick", 2, "copper-plate")
        game.call("icon_pick", 3, "iron-gear-wheel")
        picked = game.call("icon_pick", 4, "electronic-circuit")
        t.check("four chosen icons are four icons in the preview", picked.get("icons") == 4, picked)
        game.call("icon_pick", 4, None)
        game.call("icon_pick", 3, None)
        picked = game.call("icon_pick", 2, None)
        t.check("clearing icons leaves the plain blueprint", picked.get("icons") == 1, picked)
        picked = game.call("icon_pick", 1, None)
        t.check("with no icon chosen only the blueprint is drawn", picked.get("icons") == 0, picked)
        game.call("lab_meta", None, None, "")
        origin = game.call("lab_origin", parent)
        spot = "{x=%s, y=%s}" % (origin["x"] + 30.5, origin["y"] + 30.5)
        game.run("local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force "
                 "local m = s.create_entity{name='assembling-machine-2', position=%s, force=f} m.set_recipe('iron-gear-wheel') "
                 "s.create_entity{name='item-request-proxy', position=m.position, force=f, target=m, "
                 "modules={{id={name='speed-module'}, items={in_inventory={{inventory=defines.inventory.crafter_modules, stack=0},"
                 "{inventory=defines.inventory.crafter_modules, stack=1}}}}}}" % spot)

        def modules():
            return game.run("local m = game.surfaces['living-blueprints-lab'].find_entities_filtered{name='assembling-machine-2', "
                            "position=%s, radius=1}[1] rcon.print(tostring(m.get_module_inventory().get_item_count('speed-module')))"
                            % spot).strip()
        t.wait_until(lambda: modules() == "2", 6)
        t.check("a plan to insert modules is carried out at once in the editing area", modules() == "2", modules())
        proxies = game.run("rcon.print(#game.surfaces['living-blueprints-lab'].find_entities_filtered{type='item-request-proxy'})").strip()
        t.check("no item plan is left standing", proxies == "0", proxies)

        # ---- rates: 0.75 crafting speed, +20% per speed module, 0.5 s per gear
        t.wait_until(lambda: game.call("lab_rates")["machines"] == 1, 4)
        figures = game.call("lab_rates")
        gears = [e for e in figures["outputs"] if e["name"] == "iron-gear-wheel"]
        plates = [e for e in figures["inputs"] if e["name"] == "iron-plate"]
        t.check("the design makes gear wheels at the machine's speed with its modules",
                bool(gears) and abs(gears[0]["rate"] * 60 - 126) < 0.5, figures)
        t.check("and needs iron plates for them", bool(plates) and abs(plates[0]["rate"] * 60 - 252) < 0.5, figures)

        t.check("the design's most electric power counts the modules' extra consumption (150 kW, +100%)",
                abs(figures["power"] - 300000) < 30000, figures["power"])
        # ---- a machine's own productivity adds to the rest: an electromagnetic plant (speed 2, +50 %) makes 4 circuits a second, 6 with it
        plant = "{x=%s, y=%s}" % (origin["x"] + 38, origin["y"] + 30)
        game.run("local s = game.surfaces['living-blueprints-lab'] local m = s.create_entity{name='electromagnetic-plant', position=%s, "
                 "force=game.players[1].force} m.set_recipe('electronic-circuit')" % plant)
        t.wait_until(lambda: game.call("lab_rates")["machines"] == 2, 4)
        circuits = [e for e in game.call("lab_rates")["outputs"] if e["name"] == "electronic-circuit"]
        t.check("an electromagnetic plant's own 50 % productivity counts in the figures",
                bool(circuits) and abs(circuits[0]["rate"] - 6) < 0.01, circuits)
        game.run("for _, m in pairs(game.surfaces['living-blueprints-lab'].find_entities_filtered{name='electromagnetic-plant'}) do m.destroy() end")
        t.wait_until(lambda: game.call("lab_rates")["machines"] == 1, 4)
        game.call("gui_click", "lb-rate-unit-hour", {"unit": "hour"})
        pressed = game.run("local function find(e, n) if e.name == n then return e end for _, c in pairs(e.children) do local r = find(c, n) if r then return r end end end "
                           "local b = find(game.players[1].gui.screen['lb-banner'], 'lb-rate-unit-hour') rcon.print(b and tostring(b.toggled) or 'none')").strip()
        t.check("the chosen unit is the one pressed in", pressed == "true", pressed)

        # ---- right click on a module takes it out
        game.run("local m = game.surfaces['living-blueprints-lab'].find_entities_filtered{name='assembling-machine-2', position=%s, radius=1}[1] "
                 "game.surfaces['living-blueprints-lab'].create_entity{name='item-request-proxy', position=m.position, force=game.players[1].force, target=m, "
                 "removal_plan={{id={name='speed-module'}, items={in_inventory={{inventory=defines.inventory.crafter_modules, stack=0}}}}}}" % spot)
        t.wait_until(lambda: modules() == "1", 6)
        t.check("a module marked for removal is taken out and stays out", modules() == "1", modules())

        # ---- a pasted infinity chest keeps its contents
        chest = "{x=%s, y=%s}" % (origin["x"] + 20.5, origin["y"] + 20.5)
        game.run("local s = game.surfaces['living-blueprints-lab'] local p = game.players[1] local f = p.force "
                 "local c = s.create_entity{name='infinity-chest', position=%s, force=f} "
                 "c.infinity_container_filters = {{name='iron-plate', count=100, mode='exactly', index=1}} "
                 "p.clear_cursor() p.cursor_stack.set_stack{name='blueprint'} "
                 "p.cursor_stack.create_blueprint{surface=s, force=f, area={{c.position.x - 0.5, c.position.y - 0.5}, "
                 "{c.position.x + 0.5, c.position.y + 0.5}}} p.cursor_stack_temporary = true" % chest)
        game.call("place_from_cursor", origin["x"] + 25.5, origin["y"] + 20.5, 0)
        copied = game.run("local c = game.surfaces['living-blueprints-lab'].find_entities_filtered{name='infinity-chest', "
                          "position={x=%s, y=%s}, radius=0.5}[1] rcon.print(c and serpent.line(c.infinity_container_filters) or 'none')"
                          % (origin["x"] + 25.5, origin["y"] + 20.5)).strip()
        t.check("a copied and pasted infinity chest keeps what it provides", "iron-plate" in copied, copied)
        game.run("game.players[1].clear_cursor()")

        # ---- a quick bar slot with an item nobody has is in the hand as a ghost
        pressed = game.call("hotbar_press", 3, "stone-furnace")
        t.check("a quick bar item that is not in the inventory is in the hand as a ghost", pressed.get("ghost") == "stone-furnace", pressed)
        game.run("game.players[1].clear_cursor()")
        # (a module as well, as the item picker hands it out: not only things that are built)
        pressed = game.call("hotbar_press", 4, "speed-module")
        t.check("a quick bar module that is not in the inventory is in the hand, as from the item picker",
                "speed-module" in (pressed.get("ghost"), pressed.get("stack")), pressed)
        game.run("game.players[1].clear_cursor()")

        # ---- the item picker (E) holds the game's own chooser
        game.call("picker_open")
        found = game.call("picker_open")
        t.check("the picker lists the items of a group", found.get("chooser") is True, found)
        reused = game.call("picker_reuse")
        t.check("the picker is built once and shown fresh when it opens again",
                reused.get("same") and reused.get("hidden") and reused.get("visible") and reused.get("first") and reused.get("text") == "", reused)
        t.check("a hidden picker is no dialog in the way of the map's buttons", reused.get("in_the_way") is False, reused)
        # (choosing in the panel where the design is built while the picker is open: the picker stays, and is filled for the new place)
        game.call("rebuild_banner")
        game.call("picker_open", True)
        places = int(game.run("local function f(e) if e.name == 'lb-meta-surface' then return e end for _, c in pairs(e.children) do local r = f(c) if r then return r end end end "
                              "local d = f(game.players[1].gui.screen['lb-banner']) rcon.print(tostring(d and #d.items or 0))").strip())
        if places > 1:
            game.call("gui_act", "lb-banner", "lb-meta-surface", "select", places)
            game.wait_ticks(150)
            shown = game.run("local p = game.players[1] local f = p.gui.screen['lb-picker'] rcon.print(tostring(f and f.visible) .. ' ' .. tostring(p.opened and p.opened.name))").strip()
            t.check("changing where the design is built leaves the item picker open", shown == "true lb-picker", shown)
            game.call("gui_act", "lb-banner", "lb-meta-surface", "select", 1)
            game.call("picker_open")
        # (the quality row, as the game's chooser has it once a better quality is researched)
        game.run("game.forces.player.unlock_quality('uncommon') rcon.print('ok')")
        picked = game.call("picker_quality_pick", "assembling-machine-2", "uncommon")
        t.check("the picker offers the qualities the force has", picked.get("row_visible") and "uncommon" in picked.get("offered", []), picked)
        t.check("a quality chosen in the picker is pressed and the building comes into the hand in it",
                picked.get("pressed") == "uncommon" and picked.get("hand") == "assembling-machine-2" and picked.get("hand_quality") == "uncommon", picked)
        t.check("opened again, the picker is back at normal quality", picked.get("reopened") == "normal", picked)

        # ---- a design made from the selected parts
        before = game.call("links", parent)["links"]
        selection = game.call("tool", "alt", origin["x"] + 28, origin["y"] + 28, origin["x"] + 34, origin["y"] + 34)
        t.check("selecting parts in the editing area makes a sub-design waiting to be saved",
                game.call("lab_pending_now")["pending"] == 1, selection)
        t.check("the machine stands on as a real building of the new sub-design",
                game.run("rcon.print(#game.surfaces['living-blueprints-lab'].find_entities_filtered{name='assembling-machine-2', "
                         "position=%s, radius=1, type='assembling-machine'})" % spot).strip() == "1")
        game.call("lab_commit_player")
        own_names = [e["name"] for e in game.call("definition", parent)["elements"]]
        t.check("the machine is no longer saved as a part of this design", "assembling-machine-2" not in own_names, own_names)
        links = game.call("links", parent)["links"]
        t.check("saving keeps the new sub-design as a child", len(links) == len(before) + 1, links)

        # ---- editing a sub-design from its parent, and back
        t.check("the player opens the parent again", game.call("lab_open_player", parent).get("ok") is True)
        game.call("gui_click", "lb-child-edit", {"definition": child})
        t.check("the sub-design opens for editing", game.call("lab_state")["open"] == child, game.call("lab_state"))
        banner = game.run("rcon.print(game.players[1].gui.screen['lb-banner'] and 1 or 0)").strip()
        t.check("the editing panel is shown for the sub-design", banner == "1", banner)
        game.call("gui_click", "lb-discard")
        t.check("finishing the sub-design returns to the parent", game.call("lab_state")["open"] == parent, game.call("lab_state"))

        # The production report is a window beside the work: with it open, the pencil on the box of a blueprint inside still opens it (outside the
        # report; a click on the report itself is the report's).
        game.call("gui_click", "lb-dashboard-open")
        # (the buttons of the boxes are drawn a moment after the editor opens)
        t.wait_until(lambda: "x" in game.call("lab_button", "lb-child-edit"), 6)
        pencil = game.call("lab_button", "lb-child-edit")
        t.check("the box of the blueprint inside has a pencil", "x" in pencil, pencil)
        if "x" in pencil:
            px, py = pencil["x"], pencil["y"]
            # (the player looks at the pencil: it is in the middle of the screen, where the report is)
            game.run("game.players[1].teleport({%s, %s}) rcon.print('ok')" % (px, py))
            under = game.call("map_click", px, py)
            t.check("a click on the report over the pencil is the report's", under.get("pressed") is False and game.call("lab_state")["open"] == parent, under)
            # (dragged to the right edge, the report leaves the middle of the screen free)
            game.call("move_window", "lb-dashboard", "right", 0)
            game.run("game.players[1].teleport({%s, %s}) rcon.print('ok')" % (px, py))
            # (with something in the hand a click builds; the suite before may have left something there)
            game.call("clear_cursor")
            clicked = game.call("map_click", px, py)
            t.check("with the report dragged aside, the pencil opens the blueprint inside", clicked.get("pressed") is True
                    and game.call("lab_state")["open"] == child, (clicked, game.call("lab_state")))
            if game.call("lab_state")["open"] == child:
                game.call("gui_click", "lb-discard")
        if game.run("rcon.print(game.players[1].gui.screen['lb-dashboard'] and 1 or 0)").strip() == "1":
            game.call("gui_click", "lb-close-window", {"window": "lb-dashboard"})

        # With unsaved changes there is a choice of three; saving comes first.
        game.call("lab_build_from_cursor", parent, "wooden-chest", 40.5, 40.5, 0)
        game.call("gui_click", "lb-child-edit", {"definition": child})
        confirm = game.run("rcon.print(game.players[1].gui.screen['lb-confirm'] and 1 or 0)").strip()
        t.check("changes to the parent are asked about before a sub-design opens",
                confirm == "1" and game.call("lab_state")["open"] == parent)
        game.call("gui_click", "lb-do-leavesave")
        names = [e["name"] for e in game.call("definition", parent)["elements"]]
        t.check("save and edit saves the parent's changes", "wooden-chest" in names, names)
        t.check("and opens the sub-design", game.call("lab_state")["open"] == child, game.call("lab_state"))
        game.call("gui_click", "lb-discard")
        t.check("finishing it returns to the saved parent", game.call("lab_state")["open"] == parent)
        game.call("gui_click", "lb-child-edit", {"definition": child})
        t.check("the sub-design is open again", game.call("lab_state")["open"] == child)
        game.call("gui_click", "lb-crumb-1", {"depth": 1})
        t.check("the trail at the top of the panel goes straight to the design that waits", game.call("lab_state")["open"] == parent, game.call("lab_state"))
        game.call("gui_click", "lb-discard")
        back = game.call("controller_player")
        t.check("after a stack of sub-design edits the player has one character and controls it",
                back.get("characters") == 1 and back.get("has_character") and back.get("controller") == 1, back)

        # ---- back and forward along the designs the player has been in, and a design that is not inside the open one
        game.call("gui_click", "lb-open-def", {"definition": parent})
        game.call("gui_click", "lb-child-edit", {"definition": child})
        t.check("(the sub-design is open)", game.call("lab_state")["open"] == child, game.call("lab_state"))
        game.call("gui_click", "lb-nav-back")
        t.check("back goes to the design that was open before", game.call("lab_state")["open"] == parent, game.call("lab_state"))
        game.call("gui_click", "lb-nav-forward")
        t.check("forward goes on to the sub-design again", game.call("lab_state")["open"] == child, game.call("lab_state"))
        game.call("gui_click", "lb-nav-back")
        game.call("create_definition", "nav_other")
        game.call("edit_definition", "nav_other", {"op": "add", "element_id": "n1", "name": "wooden-chest", "x": 0.5, "y": 0.5, "direction": 0, "settings": {}})
        game.call("rename", "nav_other", "Unrelated design")
        game.call("gui_click", "lb-open-def", {"definition": "nav_other"})
        t.check("a design that is not inside the open one replaces it", game.call("lab_state")["open"] == "nav_other", game.call("lab_state"))
        game.call("gui_click", "lb-discard")
        t.check("... and no trail leads back to the one before: closing it leaves the editor", not game.call("lab_state").get("open"), game.call("lab_state"))

        # ---- wiring up: a belt that a machine takes from gets an input, a belt it puts onto gets an output
        t.check("the player opens the parent to wire it up", game.call("lab_open_player", parent).get("ok") is True)
        origin = game.call("lab_origin", parent)
        ox, oy = origin["x"] + 90, origin["y"] + 90
        game.run("local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force local d = defines.direction "
                 "for i = 0, 2 do s.create_entity{name='transport-belt', position={x=%s + i, y=%s}, direction=d.east, force=f} end "
                 "s.create_entity{name='inserter', position={x=%s, y=%s}, direction=d.south, force=f} "
                 "local m = s.create_entity{name='assembling-machine-2', position={x=%s, y=%s}, force=f} m.set_recipe('iron-gear-wheel') "
                 "s.create_entity{name='inserter', position={x=%s, y=%s}, direction=d.south, force=f} "
                 "for i = 0, 1 do s.create_entity{name='transport-belt', position={x=%s + i, y=%s}, direction=d.east, force=f} end"
                 % (ox + 0.5, oy + 0.5, ox + 1.5, oy + 1.5, ox + 1.5, oy + 3.5, ox + 1.5, oy + 5.5, ox + 0.5, oy + 6.5))
        picked = game.run("local s = game.surfaces['living-blueprints-lab'] local i = s.find_entities_filtered{name='inserter', position={x=%s, y=%s}, radius=0.4}[1] "
                          "rcon.print(tostring(i.pickup_target and i.pickup_target.name) .. ' -> ' .. tostring(i.drop_target and i.drop_target.name))"
                          % (ox + 1.5, oy + 1.5)).strip()
        wired = game.call("wire_run")
        t.check("wiring up places an input for the belt a machine takes from, an output for the one it fills",
                wired["inputs"] == 1 and wired["outputs"] == 1, (picked, wired))
        t.check("the input provides what the machine needs", wired["items"] == ["iron-plate"], wired)
        again = game.call("wire_run")
        t.check("wiring up twice does not place a second set", again["inputs"] == 0 and again["outputs"] == 0, again)
        # The right mouse button takes a building away at once, and what it took is in the undo queue (and not in the inventory).
        qx, qy = ox + 60.5, oy - 60.5
        game.run("game.surfaces['living-blueprints-lab'].create_entity{name='wooden-chest', position={x=%s, y=%s}, force=game.players[1].force}" % (qx, qy))
        quick = game.call("quick_mine_at", qx, qy)
        t.check("the instant removal takes the building away, keeps nothing and can be undone", quick["gone"] and quick["undo_items"] == 1 and quick["kept"] == 0, quick)
        # A splitter where a belt line starts takes a supply behind each of its two sides; one where it ends gets a drain on each.
        sx, sy = ox + 40, oy - 40
        game.run("local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force local d = defines.direction "
                 "s.create_entity{name='splitter', position={x=%s, y=%s}, direction=d.east, force=f} "
                 "for i = 1, 3 do s.create_entity{name='transport-belt', position={x=%s + i, y=%s}, direction=d.east, force=f} end "
                 "s.create_entity{name='inserter', position={x=%s, y=%s}, direction=d.north, force=f} "
                 "local m = s.create_entity{name='assembling-machine-2', position={x=%s, y=%s}, force=f} m.set_recipe('iron-gear-wheel') "
                 "s.create_entity{name='inserter', position={x=%s, y=%s}, direction=d.north, force=f} "
                 "for i = 2, 3 do s.create_entity{name='transport-belt', position={x=%s + i, y=%s}, direction=d.east, force=f} end "
                 "s.create_entity{name='splitter', position={x=%s, y=%s}, direction=d.east, force=f}"
                 % (sx + 0.5, sy + 1, sx + 0.5, sy + 0.5, sx + 2.5, sy + 1.5, sx + 2.5, sy + 3.5, sx + 2.5, sy + 5.5,
                    sx + 0.5, sy + 6.5, sx + 4.5, sy + 7))
        splitters = game.call("wire_run")
        count = game.run("rcon.print(#game.surfaces['living-blueprints-lab'].find_entities_filtered{name='lb-supply', area={{%s, %s}, {%s, %s}}})"
                         % (sx - 2, sy - 1, sx + 8, sy + 9)).strip()
        where = game.run("local o = {} for _, e in pairs(game.surfaces['living-blueprints-lab'].find_entities_filtered{name='lb-supply', area={{%s, %s}, {%s, %s}}}) do o[#o+1] = (e.position.x - %s)..','..(e.position.y - %s) end rcon.print(table.concat(o, ' '))"
                         % (sx - 2, sy - 1, sx + 8, sy + 9, sx, sy)).strip()
        t.check("a splitter at the start of a belt line gets two supplies, one at the end two drains", count == "4", (count, where, splitters))
        # A machine that burns fuel is given fuel as well: a furnace on a belt gets coal on it.
        fx, fy = ox + 40, oy - 20
        game.run("local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force local d = defines.direction "
                 "for i = 0, 3 do s.create_entity{name='transport-belt', position={x=%s + i, y=%s}, direction=d.east, force=f} end "
                 "s.create_entity{name='inserter', position={x=%s, y=%s}, direction=d.north, force=f} "
                 "s.create_entity{name='stone-furnace', position={x=%s, y=%s}, force=f}"
                 % (fx + 0.5, fy + 0.5, fx + 1.5, fy + 1.5, fx + 2, fy + 3))
        fuelled = game.call("wire_run")
        t.check("a furnace's belt is wired up with coal for it to burn", "coal" in fuelled.get("items", []), fuelled)
        t.check("a furnace without a recipe is assumed to smelt iron: its belt gets ore as well", "iron-ore" in fuelled.get("items", []), fuelled)
        # ... unless what it feeds needs something else: a furnace that puts into a cable maker smelts copper.
        gx, gy = ox + 52, oy - 20
        game.run("local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force local d = defines.direction "
                 "for i = 0, 3 do s.create_entity{name='transport-belt', position={x=%s + i, y=%s}, direction=d.east, force=f} end "
                 "s.create_entity{name='inserter', position={x=%s, y=%s}, direction=d.north, force=f} "
                 "s.create_entity{name='stone-furnace', position={x=%s, y=%s}, force=f} "
                 "s.create_entity{name='inserter', position={x=%s, y=%s}, direction=d.west, force=f} "
                 "local c = s.create_entity{name='assembling-machine-2', position={x=%s, y=%s}, force=f} c.set_recipe('copper-cable')"
                 % (gx + 0.5, gy + 0.5, gx + 1.5, gy + 1.5, gx + 2, gy + 3, gx + 3.5, gy + 3.5, gx + 5.5, gy + 3.5))
        smelted = game.call("wire_run")
        t.check("a furnace without a recipe that feeds a cable maker is wired up for copper ore", "copper-ore" in smelted.get("items", []), smelted)
        # Parts can stand in the margin around the design's square: wiring up sees them as well, and so does Clear.
        hx, hy = ox + 20, oy - 12
        game.run("local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force local d = defines.direction "
                 "for i = 0, 3 do s.create_entity{name='transport-belt', position={x=%s + i, y=%s}, direction=d.east, force=f} end "
                 "s.create_entity{name='inserter', position={x=%s, y=%s}, direction=d.north, force=f} "
                 "s.create_entity{name='stone-furnace', position={x=%s, y=%s}, force=f}"
                 % (hx + 0.5, hy + 0.5, hx + 1.5, hy + 1.5, hx + 2, hy + 3))
        margin_wired = game.call("wire_run")
        stood = game.run("rcon.print(#game.surfaces['living-blueprints-lab'].find_entities_filtered{name='lb-supply', area={{%s, %s}, {%s, %s}}})"
                         % (hx - 3, hy - 3, hx + 8, hy + 6)).strip()
        t.check("a belt line in the margin above the design is wired up", int(stood) >= 1 and margin_wired.get("inputs", 0) >= 1, (stood, margin_wired))
        # A pole added later in the margin, with a lamp on it, gets its interface when wiring up as well (a pole with nothing on it gets none).
        px, py = ox + 90, oy - 25
        game.run("local s = game.surfaces['living-blueprints-lab'] "
                 "s.create_entity{name='medium-electric-pole', position={x=%s, y=%s}, force=game.players[1].force} "
                 "s.create_entity{name='small-lamp', position={x=%s, y=%s}, force=game.players[1].force}" % (px + 0.5, py + 0.5, px + 1.5, py + 1.5))
        game.call("wire_run")
        powered = game.run("rcon.print(#game.surfaces['living-blueprints-lab'].find_entities_filtered{name='electric-energy-interface', area={{%s, %s}, {%s, %s}}})"
                           % (px - 5, py - 5, px + 6, py + 6)).strip()
        t.check("a pole in the margin with a lamp on it gets an interface when wiring up", int(powered) >= 1, powered)
        # Two items needed from one belt get a chest each, one on each side of the belt; what a machine of the design
        # makes (cable for the circuits) is not asked for.
        def circuits_row(bx, by, with_cable_maker):
            lua = ("local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force local d = defines.direction "
                   "for i = 0, 7 do s.create_entity{name='transport-belt', position={x=%s + i, y=%s}, direction=d.east, force=f} end "
                   "s.create_entity{name='inserter', position={x=%s, y=%s}, direction=d.north, force=f} "
                   "local m = s.create_entity{name='assembling-machine-2', position={x=%s, y=%s}, force=f} m.set_recipe('electronic-circuit') "
                   % (bx + 0.5, by + 0.5, bx + 5.5, by + 1.5, bx + 5.5, by + 3.5))
            if with_cable_maker:
                lua += ("local c = s.create_entity{name='assembling-machine-2', position={x=%s, y=%s}, force=f} c.set_recipe('copper-cable') "
                        "s.create_entity{name='inserter', position={x=%s, y=%s}, direction=d.east, force=f}"
                        % (bx + 9.5, by + 3.5, bx + 7.5, by + 3.5))
            game.run(lua)

        def supplies(bx, by):
            found = game.call("supply_slots", "living-blueprints-lab", bx - 5, by - 5, bx + 12, by + 5)["supplies"]
            return ",".join(found)

        ax, ay = ox - 35, oy - 45
        circuits_row(ax, ay, True)
        circuits_row(ax, ay + 25, False)
        game.call("wire_run")
        t.check("what the design makes itself is not supplied: the belt next to the cable maker gets iron only",
                supplies(ax, ay) == "L:iron-plate R:iron-plate", supplies(ax, ay))
        game.wait_ticks(180)
        lanes = game.run("local s = game.surfaces['living-blueprints-lab'] local b = s.find_entities_filtered{name='transport-belt', position={x=%s, y=%s}, radius=0.4}[1] "
                         "for lane = 1, 2 do local names = {} for _, c in ipairs(b.get_transport_line(lane).get_contents()) do names[#names + 1] = c.name end "
                         "table.sort(names) rcon.print(lane .. '=' .. table.concat(names, '+') .. ' ') end" % (ax + 4.5, ay + 25.5)).strip()
        t.check("the supply puts one item on each lane of the belt", "1=copper-cable" in lanes and "2=iron-plate" in lanes, lanes)
        t.check("two items needed from one belt are one supply, one item for each lane",
                supplies(ax, ay + 25) == "L:copper-cable R:iron-plate", supplies(ax, ay + 25))
        # A machine fed from two belts: each item goes on one belt, the heavier one on the belt whose inserter is faster.
        cx, cy = ox - 35, oy + 20
        game.run("local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force local d = defines.direction "
                 "local m = s.create_entity{name='assembling-machine-2', position={x=%s, y=%s}, force=f} m.set_recipe('electronic-circuit') "
                 "for i = 0, 7 do s.create_entity{name='transport-belt', position={x=%s + i, y=%s}, direction=d.east, force=f} "
                 "s.create_entity{name='transport-belt', position={x=%s + i, y=%s}, direction=d.east, force=f} end "
                 "s.create_entity{name='fast-inserter', position={x=%s, y=%s}, direction=d.north, force=f} "
                 "s.create_entity{name='inserter', position={x=%s, y=%s}, direction=d.south, force=f}"
                 % (cx + 0.5, cy + 0.5, cx - 3.5, cy - 2.5, cx - 3.5, cy + 3.5, cx + 0.5, cy - 1.5, cx + 0.5, cy + 2.5))
        # (with one item to a swing: the editing force has every hand size researched, which would let one inserter bring both)
        game.run("game.players[1].force.inserter_stack_size_bonus = 0")
        fed = game.call("wire_run")
        north = supplies(cx - 3, cy - 2)
        south = supplies(cx - 3, cy + 3)
        # Cable is wanted faster (4.5 a second) than the fast inserter brings (2.3): it gets the faster belt, the iron
        # the other, so each belt brings something different. What the inserters cannot bring is the machine status's to say, not wiring's.
        t.check("each belt brings its own item, and wiring up says nothing of slow inserters",
                north == "L:copper-cable R:copper-cable" and south == "L:iron-plate R:iron-plate"
                and not any("too slowly" in str(reason) for reason in fed["skipped"]), (north, south, fed["skipped"]))
        # A belt between two machines of the design (the cable maker puts cable on it, the circuit maker takes it) is an intermediate
        # belt: nothing is put on it; the circuit maker's iron goes on its other belt.
        mx, my = ox + 40, oy + 45
        game.run("local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force local d = defines.direction "
                 "for i = 0, 2 do s.create_entity{name='transport-belt', position={x=%s + i, y=%s}, direction=d.east, force=f} "
                 "s.create_entity{name='transport-belt', position={x=%s + i, y=%s}, direction=d.east, force=f} end "
                 "local a = s.create_entity{name='assembling-machine-2', position={x=%s, y=%s}, force=f} a.set_recipe('copper-cable') "
                 "s.create_entity{name='inserter', position={x=%s, y=%s}, direction=d.north, force=f} "
                 "local b = s.create_entity{name='assembling-machine-2', position={x=%s, y=%s}, force=f} b.set_recipe('electronic-circuit') "
                 "s.create_entity{name='inserter', position={x=%s, y=%s}, direction=d.north, force=f} "
                 "s.create_entity{name='inserter', position={x=%s, y=%s}, direction=d.south, force=f}"
                 % (mx + 0.5, my + 0.5, mx + 0.5, my + 6.5, mx + 1.5, my - 2.5, mx + 1.5, my - 0.5,
                    mx + 2.5, my + 3.5, mx + 2.5, my + 1.5, mx + 2.5, my + 5.5))
        game.call("wire_run")
        t.check("an intermediate belt, between the machine that makes an item and the one that uses it, gets no supply",
                supplies(mx, my) == "", supplies(mx, my))
        t.check("the other ingredient goes on the machine's other belt", supplies(mx, my + 7) == "L:iron-plate R:iron-plate", supplies(mx, my + 7))
        # Three ingredients over two belts: every ingredient is on one of them, and a belt never repeats the item of the
        # other while an ingredient has no belt.
        dx, dy = ox - 35, oy + 45
        game.run("local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force local d = defines.direction "
                 "local m = s.create_entity{name='assembling-machine-2', position={x=%s, y=%s}, force=f} m.set_recipe('chemical-science-pack') "
                 "for i = 0, 7 do s.create_entity{name='transport-belt', position={x=%s + i, y=%s}, direction=d.east, force=f} "
                 "s.create_entity{name='transport-belt', position={x=%s + i, y=%s}, direction=d.east, force=f} end "
                 "s.create_entity{name='inserter', position={x=%s, y=%s}, direction=d.north, force=f} "
                 "s.create_entity{name='inserter', position={x=%s, y=%s}, direction=d.south, force=f}"
                 % (dx + 0.5, dy + 0.5, dx - 3.5, dy - 2.5, dx - 3.5, dy + 3.5, dx + 0.5, dy - 1.5, dx + 0.5, dy + 2.5))
        game.call("wire_run")
        first = supplies(dx - 3, dy - 2)
        second = supplies(dx - 3, dy + 3)
        wanted = {"engine-unit", "advanced-circuit", "sulfur"}
        t.check("three ingredients over two belts: each is on a belt",
                all(item in first + second for item in wanted), (first, second))
        # A machine with fluid ingredients gets an infinity pipe for each fluid it takes in.
        game.run("local s = game.surfaces['living-blueprints-lab'] local m = s.create_entity{name='chemical-plant', "
                 "position={x=%s, y=%s}, force=game.players[1].force} m.set_recipe('sulfur')" % (ox + 30.5, oy + 30.5))
        fluid = game.call("wire_run")
        t.check("open fluid connections of a machine get infinity pipes", fluid["fluid_inputs"] >= 2, fluid)
        pipes = game.run("local out = {} for _, e in pairs(game.surfaces['living-blueprints-lab'].find_entities_filtered{name={'lb-infinity-pipe','lb-infinity-pipe-h'}}) do "
                         "local f = e.get_infinity_pipe_filter() out[#out + 1] = f and f.name or 'none' end table.sort(out) rcon.print(table.concat(out, ','))").strip()
        t.check("the pipes carry the fluids of the recipe", "water" in pipes and "petroleum-gas" in pipes, pipes)
        # Pipes already leading away from a machine: the supply or drain goes on an open end of those pipes.
        rx, ry = ox - 30, oy + 20
        game.run("local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force "
                 "local r = s.create_entity{name='oil-refinery', position={x=%s, y=%s}, force=f} r.set_recipe('basic-oil-processing') "
                 "for i = 3, 5 do s.create_entity{name='pipe', position={x=%s, y=%s - i}, force=f} end" % (rx + 0.5, ry + 0.5, rx + 2.5, ry + 0.5))
        game.call("wire_run")
        drains = game.run("local out = {} for _, e in pairs(game.surfaces['living-blueprints-lab'].find_entities_filtered{name={'lb-infinity-pipe','lb-infinity-pipe-h'}, "
                          "area={{%s, %s}, {%s, %s}}}) do local f = e.get_infinity_pipe_filter() out[#out + 1] = f and (f.name .. ':' .. f.percentage) or 'drain' end "
                          "table.sort(out) rcon.print(table.concat(out, ','))" % (rx - 8, ry - 12, rx + 8, ry + 8)).strip()
        t.check("an oil refinery with pipes leading away gets its crude oil in and its gas drained at the pipes' end",
                drains == "crude-oil:1,drain", drains)
        # The windows of a supply and of an infinity pipe, which have none in the game.
        chosen = game.call("object_window_set", "living-blueprints-lab", cx - 4.5, cy - 2.5, "coal", "iron-ore")
        t.check("the window of a supply sets the item for each lane", chosen.get("left") == "coal" and chosen.get("right") == "iron-ore", chosen)
        chosen = game.call("object_window_set", "living-blueprints-lab", cx - 4.5, cy - 2.5, "both:copper-ore")
        t.check("one slot puts the same item on both lanes", chosen.get("left") == "copper-ore" and chosen.get("right") == "copper-ore", chosen)
        chosen = game.call("object_window_set", "living-blueprints-lab", cx - 4.5, cy - 2.5, "both:coal+iron-ore+stone")
        t.check("several slots mix their items on both lanes (a sushi belt)", chosen.get("left") == "coal+iron-ore+stone" and chosen.get("right") == "coal+iron-ore+stone", chosen)
        chosen = game.call("object_window_set", "living-blueprints-lab", cx - 4.5, cy - 2.5, "coal+stone", "iron-ore")
        t.check("with the lanes apart, each has its own items", chosen.get("left") == "coal+stone" and chosen.get("right") == "iron-ore", chosen)
        game.call("object_window_set", "living-blueprints-lab", cx - 4.5, cy - 2.5, "coal", "iron-ore")
        rated = game.call("object_rate_set", "living-blueprints-lab", cx - 4.5, cy - 2.5, 4)
        t.check("and the items a second of a lane, typed in the window", rated.get("rate") == 4, rated)
        game.call("object_window_set", "living-blueprints-lab", cx - 4.5, cy - 2.5, "both:coal")
        probe = game.call("supply_window_probe", None, None)
        t.check("with both lanes the same the right lane is still shown, greyed out", probe.get("right_slot") is True and probe.get("right_enabled") is False, probe)
        game.call("object_window_set", "living-blueprints-lab", cx - 4.5, cy - 2.5, "coal", "iron-ore")
        probe = game.call("supply_window_probe", None, None)
        t.check("with the lanes apart the right lane's slots can be used", probe.get("right_slot") is True and probe.get("right_enabled") is True, probe)
        probe = game.call("supply_window_probe", "lb-supply-LRs", 12.5)
        t.check("the slider of the items a second sets the rate and shows it in the field", probe.get("rate") == 12.5 and probe.get("rate_text") == "12.5", probe)
        probe = game.call("supply_window_probe", "lb-supply-LSs", 3)
        t.check("the slider of the stack sets the stack", probe.get("stack") == 3, probe)
        game.call("object_rate_set", "living-blueprints-lab", cx - 4.5, cy - 2.5, 4)
        probe = game.call("supply_window_probe", None, None)
        t.check("a rate typed in the field moves the slider", probe.get("rate_slider") == 4, probe)
        game.run("game.surfaces['living-blueprints-lab'].create_entity{name='lb-infinity-pipe', position={x=%s, y=%s}, force=game.players[1].force}"
                 % (rx - 9.5, ry + 8.5))
        pipe_set = game.call("object_window_set", "living-blueprints-lab", rx - 9.5, ry + 8.5, "crude-oil", None)
        t.check("the window of an infinity pipe sets its fluid", pipe_set.get("fluid") == "crude-oil", pipe_set)
        pipe_rated = game.call("object_rate_set", "living-blueprints-lab", rx - 9.5, ry + 8.5, 25)
        t.check("and the fluid a second it puts out", pipe_rated.get("rate") == 25, pipe_rated)
        game.call("object_rate_set", "living-blueprints-lab", rx - 9.5, ry + 8.5, 0)
        pipe_none = game.call("object_window_set", "living-blueprints-lab", rx - 9.5, ry + 8.5, None, None)
        t.check("with no fluid chosen it is a drain", pipe_none.get("fluid") is False, pipe_none)
        # A shoreline pump can be built on the editing area's floor by hand and from a blueprint (the cursor showed it red, and it was built all
        # the same), and still not on land out in the world (see data-final-fixes.lua, lb_floor)
        placeable = game.run(
            "local s, f = game.surfaces['living-blueprints-lab'], game.players[1].force local out = {} "
            "for _, check in ipairs({'manual', 'blueprint_ghost'}) do out[#out + 1] = tostring(s.can_place_entity{name = 'offshore-pump', "
            "position = {%s, %s}, force = f, build_check_type = defines.build_check_type[check]}) end "
            "local n, land = game.surfaces.nauvis, nil for x = -60, 60, 3 do local p = {x = x + 0.5, y = 40.5} "
            "if not land and n.get_tile(p).collides_with('ground_tile') and n.count_entities_filtered{area = {{p.x - 4, p.y - 4}, {p.x + 4, p.y + 4}}} == 0 "
            "then land = p end end out[#out + 1] = land and tostring(n.can_place_entity{name = 'offshore-pump', position = land, force = f, "
            "build_check_type = defines.build_check_type.manual}) or 'no land' rcon.print(table.concat(out, ','))" % (rx - 14.5, ry + 12.5)).strip()
        t.check("a shoreline pump can be built on the editing area's floor, by hand and from a blueprint, and still not on land in the world",
                placeable == "true,true,false", placeable)
        # A shoreline pump and a mining drill placed here start with water and with ore, and are set through their window.
        pump = game.call("ground_part_place", "living-blueprints-lab", "offshore-pump", rx - 14.5, ry + 12.5, "offshore-pump")
        t.check("a shoreline pump in the editing area starts with water, and the hand holding it is answered", pump.get("fluid") == "water" and pump.get("held"), pump)
        pump_set = game.call("object_window_set", "living-blueprints-lab", rx - 14.5, ry + 12.5, "crude-oil", None)
        t.check("the window of a pump sets the fluid it puts out", pump_set.get("fluid") == "crude-oil", pump_set)
        game.wait_ticks(5)
        pumped = game.run("rcon.print(serpent.line(game.surfaces['living-blueprints-lab'].find_entities_filtered{type='offshore-pump', position={%s,%s}, radius=0.6}[1].get_fluid_contents()))" % (rx - 14.5, ry + 12.5))
        t.check("the pump holds that fluid", "crude-oil" in pumped, pumped)
        drill = game.call("ground_part_place", "living-blueprints-lab", "electric-mining-drill", rx - 14.5, ry + 16.5, "electric-mining-drill")
        game.wait_ticks(10)
        dug = game.run("rcon.print(tostring(game.surfaces['living-blueprints-lab'].find_entities_filtered{name='electric-mining-drill', position={%s,%s}, radius=0.6}[1].mining_target and 'iron-ore'))" % (rx - 14.5, ry + 16.5))
        t.check("a mining drill in the editing area starts on iron ore, which it already digs", drill.get("resource") == "iron-ore" and drill.get("held") and dug.strip() == "iron-ore", (drill, dug))
        drill_set = game.call("object_window_set", "living-blueprints-lab", rx - 14.5, ry + 16.5, "copper-ore", None)
        t.check("the window of a drill lays another resource under it", drill_set.get("resource") == "copper-ore", drill_set)
        # A drill with nothing where it puts its ore out says so: a belt, chest or machine is missing there, not an inserter (it needs none).
        # (the words for each machine are kept while the efficiency view is on)
        if game.rcon.command("/sc __living-blueprints__ rcon.print(tostring(storage.lb.efficiency_view and storage.lb.efficiency_view[1] or false))").strip() != "true":
            game.call("gui_click", "lb-efficiency")
        game.call("flow_refresh_now")
        why_text = ("/sc __living-blueprints__ local open = storage.lb.lab.open[1] local out = {} "
                    "for _, w in pairs(open and open.flow_why or {}) do out[#out + 1] = serpent.line(w.text) end rcon.print(table.concat(out, ' | '))")
        t.check("a drill that drops its ore on nothing is told that nothing stands where it puts it, not that an inserter is missing",
                t.wait_until(lambda: any("lb.flow-why-no-drop" in w and "copper-ore" in w for w in game.rcon.command(why_text).split(" | ")), 15)
                and not any("lb.flow-why-no-output" in w and "copper-ore" in w for w in game.rcon.command(why_text).split(" | ")),
                [game.rcon.command(why_text), [m for m in game.last_flow_report().get("machines", []) if "drill" in str(m.get("name"))],
                 (game.last_flow_report().get("debug"))])
        # The game lets a drill go only where there is something to dig: while a drill is held in the editing area, its floor holds a hidden one
        # everywhere (supply.FLOOR_ORE), none where a drill digs, so a drill is built on empty floor by hand and from a blueprint, and digs only the
        # ore it was given. With no drill in the hand there is none (every look at the area would go through a hundred thousand of them).
        floor_ore = ("rcon.print(tostring(game.surfaces['living-blueprints-lab'].count_entities_filtered{name = 'lb-floor-ore', area = {{%s, %s}, {%s, %s}}}))"
                     % (rx - 60, ry - 20, rx + 20, ry + 60))
        game.run("game.players[1].clear_cursor()")
        t.check("with no drill in the hand, the floor holds none of the hidden ore", t.wait_until(lambda: game.run(floor_ore).strip() == "0", 10),
                game.run(floor_ore))
        game.run("game.players[1].cursor_stack.set_stack({name = 'electric-mining-drill', count = 1})")
        t.check("a drill in the hand lays it", t.wait_until(lambda: int(game.run(floor_ore).strip() or 0) > 1000, 5), game.run(floor_ore))
        drills = game.run(
            "local s, f = game.surfaces['living-blueprints-lab'], game.players[1].force local out = {} "
            "for _, check in ipairs({'manual', 'blueprint_ghost'}) do out[#out + 1] = tostring(s.can_place_entity{name = 'electric-mining-drill', "
            "position = {%s, %s}, force = f, build_check_type = defines.build_check_type[check]}) end "
            "out[#out + 1] = s.count_entities_filtered{name = 'lb-floor-ore', area = {{%s, %s}, {%s, %s}}} rcon.print(table.concat(out, ','))"
            % (rx - 24.5, ry + 16.5, rx - 17, ry + 14, rx - 12, ry + 19)).strip()
        t.check("a mining drill can be built on empty floor by hand and from a blueprint, and none of the hidden ore lies where one digs",
                drills == "true,true,0", drills)
        game.run("game.players[1].clear_cursor()")
        gone = t.wait_until(lambda: game.run(floor_ore).strip() == "0", 10)
        where = "" if gone else game.run(
            "local s = game.surfaces['living-blueprints-lab'] local chunks = {} "
            "for _, o in pairs(s.find_entities_filtered{name = 'lb-floor-ore', area = {{%s, %s}, {%s, %s}}}) do "
            "local k = math.floor(o.position.x / 32) .. ':' .. math.floor(o.position.y / 32) chunks[k] = (chunks[k] or 0) + 1 end "
            "local st = storage and nil local out = {} for k, n in pairs(chunks) do out[#out + 1] = k .. '=' .. n end "
            "rcon.print(table.concat(out, ' ') .. ' tick ' .. game.tick)" % (rx - 60, ry - 20, rx + 20, ry + 60))
        state = "" if gone else game.rcon.command(
            "/c __living-blueprints__ local s = storage.lb.floor_ore local laid = {} for k in pairs(s.laid) do laid[#laid + 1] = k end "
            "local h = {} for k in pairs(s.holding) do h[#h + 1] = tostring(k) end "
            "rcon.print('clear ' .. #s.clear .. ' laid ' .. table.concat(laid, ',') .. ' holding ' .. table.concat(h, ',') .. "
            "' next ' .. tostring(storage.lb.lab.next_slot) .. ' ready ' .. tostring(storage.lb.lab.ground_ready_slot))")
        t.check("and it goes again when the hand is empty", gone, [game.run(floor_ore), where, state])
        # Pollution over the editing area goes slowly by itself: Clear items takes it away with the items (both start a test afresh), and there is
        # no button of its own for it.
        polluted = ("/sc __living-blueprints__ local lab = package.loaded['__living-blueprints__/runtime/lab.lua'] local s, a = lab.editing_area(game.players[1]) "
                    "local total = 0 for x = a.left_top.x + 16, a.right_bottom.x, 32 do for y = a.left_top.y + 16, a.right_bottom.y, 32 do "
                    "total = total + s.get_pollution({x, y}) end end rcon.print(tostring(math.floor(total)))")
        game.rcon.command("/sc __living-blueprints__ local lab = package.loaded['__living-blueprints__/runtime/lab.lua'] local s, a = lab.editing_area(game.players[1]) "
                          "s.pollute({a.left_top.x + 40, a.left_top.y + 40}, 5000)")
        before = int(game.rcon.command(polluted).strip() or 0)
        # (the test hook opens the editing area without its panel and toolbar, which opening by the buttons draws: drawn here as they do)
        game.call("rebuild_banner")
        buttons = game.rcon.command("/sc local found = {} local function walk(e) if e.name == 'lb-clear-pollution' or e.name == 'lb-clear-items' then "
                                    "found[#found + 1] = e.name end for _, c in pairs(e.children) do walk(c) end end local bar = game.players[1].gui.screen['lb-toolbar'] "
                                    "if bar then walk(bar) end table.sort(found) rcon.print(bar and table.concat(found, ',') or 'no toolbar')").strip()
        t.check("the toolbar has Clear items, and no button of its own for pollution", buttons == "lb-clear-items", buttons)
        game.call("gui_click", "lb-clear-items")
        after = int(game.rcon.command(polluted).strip() or 0)
        t.check("and Clear items takes away the pollution over the editing area too", before >= 4000 and after == 0, (before, after))
        # A belt a mining drill puts ore on, with nothing taking it off, ends in a drain (an output), also with no inserter anywhere.
        game.call("ground_part_place", "living-blueprints-lab", "electric-mining-drill", rx - 30.5, ry + 36.5, "electric-mining-drill")
        game.run("local s = game.surfaces['living-blueprints-lab'] for i = 0, 5 do s.create_entity{name = 'transport-belt', "
                 "position = {x = %s + i, y = %s}, direction = defines.direction.east, force = game.players[1].force} end" % (rx - 30.5, ry + 34.5))
        game.wait_ticks(5)
        game.call("wire_run")
        belt_end = game.run("local s = game.surfaces['living-blueprints-lab'] "
                            "rcon.print(#s.find_entities_filtered{name = 'lb-supply', area = {{%s, %s}, {%s, %s}}})" % (rx - 25, ry + 33, rx - 22, ry + 36)).strip()
        t.check("a belt that only a mining drill puts ore on gets a drain at its end", belt_end == "1", belt_end)
        # A belt line that starts with an underground belt gets its supply behind the entrance, as one that starts with a belt does.
        game.run("local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force local x, y = %s, %s "
                 "s.create_entity{name = 'underground-belt', position = {x = x, y = y}, direction = defines.direction.east, type = 'input', force = f} "
                 "s.create_entity{name = 'underground-belt', position = {x = x + 3, y = y}, direction = defines.direction.east, type = 'output', force = f} "
                 "for i = 4, 7 do s.create_entity{name = 'transport-belt', position = {x = x + i, y = y}, direction = defines.direction.east, force = f} end "
                 "s.create_entity{name = 'inserter', position = {x = x + 5, y = y + 1}, direction = defines.direction.north, force = f} "
                 "local m = s.create_entity{name = 'assembling-machine-2', position = {x = x + 5, y = y + 3}, force = f} m.set_recipe('iron-gear-wheel')"
                 % (rx - 30.5, ry + 44.5))
        game.wait_ticks(5)
        game.call("wire_run")
        behind = game.run("local s = game.surfaces['living-blueprints-lab'] rcon.print(#s.find_entities_filtered{name = 'lb-supply', area = {{%s, %s}, {%s, %s}}})"
                          % (rx - 32, ry + 43, rx - 30.9, ry + 46)).strip()
        t.check("a belt line that starts with an underground belt gets a supply behind the entrance", behind == "1", behind)
        # A machine with three ingredients, one belt: the belt carries two of them. A second belt added later is given the third, not an ingredient
        # the machine already gets (wiring up again takes into account what the first supply brings).
        game.run("local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force local x, y = %s, %s "
                 "for i = 0, 5 do s.create_entity{name = 'transport-belt', position = {x = x + i, y = y}, direction = defines.direction.east, force = f} end "
                 "s.create_entity{name = 'inserter', position = {x = x + 3, y = y + 1}, direction = defines.direction.north, force = f} "
                 "local m = s.create_entity{name = 'assembling-machine-2', position = {x = x + 3, y = y + 3}, force = f} m.set_recipe('inserter')"
                 % (rx - 30.5, ry + 52.5))
        game.wait_ticks(5)
        game.call("wire_run")
        first = game.run("local s = game.surfaces['living-blueprints-lab'] local o = {} for _, e in pairs(s.find_entities_filtered{name = 'lb-supply', area = {{%s, %s}, {%s, %s}}}) do "
                         "o[#o+1] = e.position.x end rcon.print(#o)" % (rx - 32, ry + 51, rx - 30.9, ry + 54)).strip()
        t.check("the first wiring puts a supply behind the belt of a machine with three ingredients", first == "1", first)
        game.run("local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force local x, y = %s, %s "
                 "for i = 0, 5 do s.create_entity{name = 'transport-belt', position = {x = x + i, y = y + 6}, direction = defines.direction.east, force = f} end "
                 "s.create_entity{name = 'inserter', position = {x = x + 3, y = y + 5}, direction = defines.direction.south, force = f} "
                 % (rx - 30.5, ry + 52.5))
        game.wait_ticks(5)
        game.call("wire_run")
        both = game.call("supply_items_near", rx - 32, ry + 51, rx - 30.9, ry + 60)
        t.check("the belt added later is given what the machine does not get yet, not what the first belt brings", both.get("overlap") is False and both.get("count") == 2, both)
        # The research window has a slider for each number; moving it sets the editing force and the value beside it.
        research_before = game.call("research_snapshot")
        game.call("gui_click", "lb-research-open")
        moved = game.call("research_slider", "inserter", 3)
        t.check("a slider of the research window sets the hand size bonus of the editing force", moved.get("found") and moved.get("bonus") == 3 and moved.get("shown") == "+3", moved)
        # (what the slider sets is kept in the game: handed back, so it does not change the figures of the suites after this one)
        game.call("research_restore", research_before)
        # Two belts side-loading onto the belt a machine takes from are both fed, not only the first belt of the line.
        game.run("local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force local x, y = %s, %s "
                 "for i = 0, 6 do s.create_entity{name = 'transport-belt', position = {x = x + i, y = y}, direction = defines.direction.east, force = f} end "
                 "for i = 1, 3 do s.create_entity{name = 'transport-belt', position = {x = x + 2, y = y - 4 + i}, direction = defines.direction.south, force = f} end "
                 "for i = 1, 3 do s.create_entity{name = 'transport-belt', position = {x = x + 4, y = y + 4 - i}, direction = defines.direction.north, force = f} end "
                 "s.create_entity{name = 'inserter', position = {x = x + 6, y = y + 1}, direction = defines.direction.north, force = f} "
                 "local m = s.create_entity{name = 'assembling-machine-2', position = {x = x + 6, y = y + 3}, force = f} m.set_recipe('iron-gear-wheel')"
                 % (rx - 30.5, ry + 70.5))
        game.wait_ticks(5)
        game.call("wire_run")
        starts = game.call("supply_items_near", rx - 33, ry + 64, rx - 20, ry + 76)
        t.check("belts that side-load onto the belt a machine takes from each get a supply", starts.get("count") == 3, starts)
        jack = game.call("ground_part_place", "living-blueprints-lab", "pumpjack", rx - 14.5, ry + 20.5, "pumpjack")
        t.check("a pumpjack starts on crude oil", jack.get("resource") == "crude-oil", jack)
        # Drills placed one after the other in a row (a drag) each find ore, and setting one leaves the others digging.
        for index in range(4):
            game.call("ground_part_place", "living-blueprints-lab", "electric-mining-drill", rx - 30.5 + 3 * index, ry + 16.5, None)
        game.wait_ticks(10)
        def targets():
            return game.run("local out = {} for i = 0, 3 do local d = game.surfaces['living-blueprints-lab'].find_entities_filtered{name='electric-mining-drill', position={%s + 3 * i, %s}, radius=0.6}[1] "
                            "out[#out + 1] = d.mining_target and d.mining_target.name or 'none' end rcon.print(table.concat(out, ','))" % (rx - 30.5, ry + 16.5)).strip()
        t.check("drills placed in a row all find ore", targets() == "iron-ore,iron-ore,iron-ore,iron-ore", targets())
        game.call("object_window_set", "living-blueprints-lab", rx - 27.5, ry + 16.5, "copper-ore", None)
        game.wait_ticks(10)
        t.check("setting one drill leaves its neighbours digging", "none" not in targets().split(","), targets())
        pasted = game.call("settings_paste", "living-blueprints-lab", rx - 27.5, ry + 16.5, rx - 21.5, ry + 16.5)
        t.check("pasted settings carry the resource to another drill", pasted.get("resource") == "copper-ore", pasted)
        # The ore laid for a drill lies under the drill only and goes with it.
        game.call("ground_part_place", "living-blueprints-lab", "electric-mining-drill", rx - 40.5, ry + 16.5, None)
        gone = game.call("drill_remove", "living-blueprints-lab", rx - 40.5, ry + 16.5)
        t.check("a drill has ore under itself only (3x3) and takes it along when it goes", gone.get("before") == 9 and gone.get("after") == 0, gone)
        # The infinity pipe joins front and back only, and is turned like a pipe with an orientation.
        turned = game.call("pipe_turn", "living-blueprints-lab", rx - 9.5, ry + 8.5)
        t.check("the infinity pipe joins only front and back: turned, it runs east to west",
                turned.get("name") == "lb-infinity-pipe-h", turned)
        game.run("local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force "
                 "s.create_entity{name='pipe', position={x=%s, y=%s}, force=f} s.create_entity{name='pipe', position={x=%s, y=%s}, force=f} "
                 "s.create_entity{name='pipe', position={x=%s, y=%s}, force=f}" % (rx - 8.5, ry + 8.5, rx - 9.5, ry + 7.5, rx - 10.5, ry + 8.5))
        sideways = game.run("local s = game.surfaces['living-blueprints-lab'] local e = s.find_entities_filtered{name='lb-infinity-pipe-h', "
                            "position={x=%s, y=%s}, radius=0.4}[1] local n = 0 for _, c in ipairs(e.get_fluid_box_pipe_connections(1)) do "
                            "if c.target then n = n + 1 end end rcon.print(tostring(n))" % (rx - 9.5, ry + 8.5)).strip()
        t.check("with pipes on all four sides it joins the two it faces and not the one above", sideways == "2", sideways)
        cleared = game.call("lab_clear_items")
        t.check("clearing the editing area empties belts and machines",
                (lambda r: r.get("before", 0) >= 1 and r.get("belt_items") == 0)(cleared), cleared)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # ---- a sub-design repeated in both directions: copies in a row, and rows
        t.check("the player opens the parent to repeat a sub-design in a grid", game.call("lab_open_player", parent).get("ok") is True)
        base = [link for link in game.call("links", parent)["links"] if link["definition"] == child][0]
        game.call("gui_click", "lb-loop-set", {"link": base["id"], "direction": "east"})
        for field, value in (("lb-repeat-count", "3"), ("lb-repeat-rows", "4")):
            game.run("local function find(e) if e.name == '%s' then return e end for _, c in pairs(e.children) do "
                     "local f = find(c) if f then return f end end end "
                     "local f = find(game.players[1].gui.screen['lb-repeat']) f.text = '%s'" % (field, value))
        game.call("gui_click", "lb-repeat-apply", {"link": base["id"], "direction": "east"})
        t.check("three copies in four rows lay twelve copies", game.call("lab_pending_now")["pending"] == 12, game.call("lab_pending_now"))
        def field_text(field):
            return game.run("local function find(e) if e.name == '%s' then return e end for _, c in pairs(e.children) do "
                            "local f = find(c) if f then return f end end end "
                            "local f = find(game.players[1].gui.screen['lb-repeat']) rcon.print(f and f.text or 'none')" % field).strip()
        for ref_name, direction in (("east", "east"), ("south", "south")):
            game.call("gui_click", "lb-repeat-cancel")
            game.call("gui_click", "lb-loop-set", {"pending": game.call("pending_link_ids")[1], "direction": direction})
            t.check("the dialog of a grid (3 by 4) opened from the %s arrow shows its own numbers, not the default" % ref_name,
                    [field_text("lb-repeat-count"), field_text("lb-repeat-rows")] == (["3", "4"] if direction == "east" else ["4", "3"]),
                    (field_text("lb-repeat-count"), field_text("lb-repeat-rows")))
        game.call("gui_click", "lb-repeat-cancel")
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # ---- a sub-design repeated along a direction
        t.check("the player opens the parent to repeat a sub-design", game.call("lab_open_player", parent).get("ok") is True)
        base = [link for link in game.call("links", parent)["links"] if link["definition"] == child][0]
        game.call("gui_click", "lb-loop-set", {"link": base["id"], "direction": "east"})
        game.run("local function find(e) if e.name == 'lb-repeat-count' then return e end for _, c in pairs(e.children) do "
                 "local f = find(c) if f then return f end end end "
                 "local f = find(game.players[1].gui.screen['lb-repeat']) f.text = '4'")
        game.call("gui_click", "lb-repeat-apply", {"link": base["id"], "direction": "east"})
        t.check("repeating a sub-design lays the copies as one loop waiting to be saved",
                game.call("lab_pending_now")["pending"] == 4, game.call("lab_pending_now"))
        # Reopened (before saving), the dialog shows what the loop has: four, not the default of two.
        def shown_count():
            return game.run("local function find(e) if e.name == 'lb-repeat-count' then return e end for _, c in pairs(e.children) do "
                            "local f = find(c) if f then return f end end end "
                            "local f = find(game.players[1].gui.screen['lb-repeat']) rcon.print(f and f.text or 'none')").strip()
        game.call("gui_click", "lb-loop-set", {"pending": game.call("pending_link_ids")[1], "direction": "east"})
        t.check("the dialog of a loop still waiting to be saved shows its count", shown_count() == "4", shown_count())
        game.call("gui_click", "lb-repeat-cancel")
        game.call("lab_commit_player")
        looped = sorted((link for link in game.call("links", parent)["links"] if link.get("loop")), key=lambda l: l["loop"]["index"])
        steps = {round(b["position"]["x"] - a["position"]["x"], 3) for a, b in zip(looped, looped[1:])}
        t.check("the copies are one loop of four that follow one another by the same step",
                len(looped) == 4 and len({l["loop"]["id"] for l in looped}) == 1 and len(steps) == 1 and steps != {0.0}, looped)
        # The loop is changed later: ten copies in all, from the same first copy.
        game.call("lab_open_player", parent)
        first = looped[0]
        game.call("gui_click", "lb-loop-set", {"link": first["id"], "direction": "east"})
        t.check("the dialog of a saved loop shows its count of four, not two", shown_count() == "4", shown_count())
        for other in looped[1:]:
            game.call("gui_click", "lb-repeat-cancel")
            game.call("gui_click", "lb-loop-set", {"link": other["id"], "direction": "east"})
            t.check("and so does the dialog opened by another copy of it", shown_count() == "4", (other["loop"], shown_count()))
            break
        game.call("gui_click", "lb-repeat-cancel")
        game.call("gui_click", "lb-loop-set", {"link": first["id"], "direction": "east"})
        game.run("local function find(e) if e.name == 'lb-repeat-count' then return e end for _, c in pairs(e.children) do "
                 "local f = find(c) if f then return f end end end "
                 "local f = find(game.players[1].gui.screen['lb-repeat']) f.text = '10'")
        game.call("gui_click", "lb-repeat-apply", {"link": first["id"], "direction": "east"})
        game.call("lab_commit_player")
        looped = [link for link in game.call("links", parent)["links"] if link.get("loop")]
        t.check("a loop's count is changed afterwards, from the same first copy",
                len(looped) == 10 and min(l["position"]["x"] for l in looped) == first["position"]["x"], len(looped))
        game.call("gui_click", "lb-discard")
        # A loop is taken out as one: all its copies go, and nothing of it is counted afterwards.
        game.call("lab_open_player", parent)
        game.wait_ticks(60)
        saved_loop = game.call("lab_contains")
        t.check("a saved loop of ten is ten links of one design", saved_loop["saved"] == 11 and saved_loop["detach"] is not None, saved_loop)
        game.call("gui_click", "lb-child-detach", saved_loop["detach"])
        gone = game.call("lab_contains")
        t.check("taking a saved loop out removes all its copies at once", gone["saved"] == 1 and gone["pending"] == 0, gone)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")
        game.call("lab_open_player", parent)
        loop_first = [l for l in game.call("links", parent)["links"] if l.get("loop")][0]
        game.call("gui_click", "lb-loop-set", {"link": loop_first["id"], "direction": "east"})
        game.run("local function find(e) if e.name == 'lb-repeat-count' then return e end for _, c in pairs(e.children) do "
                 "local f = find(c) if f then return f end end end "
                 "find(game.players[1].gui.screen['lb-repeat']).text = '10'")
        game.call("gui_click", "lb-repeat-apply", {"link": loop_first["id"], "direction": "east"})
        game.wait_ticks(60)
        shown = game.call("lab_contains")
        others = shown["saved"]
        t.check("a loop of ten counts as ten links of one design", shown["pending"] == 10 and shown["detach"] is not None, shown)
        # Rates follow what is built, with a loop of sub-designs in the area too.
        machines_before = game.call("lab_rates")["machines"]
        game.call("lab_place", parent, "assembling-machine-1", 150.5, 150.5, 0, "iron-gear-wheel")
        machines_after = game.call("lab_rates")["machines"]
        t.check("a machine added next to a loop of sub-designs is counted in the rates", machines_after == machines_before + 1, (machines_before, machines_after))
        game.call("gui_click", "lb-child-detach", shown["detach"])
        after = game.call("lab_contains")
        t.check("taking the loop out removes all its copies", after["pending"] == 0 and after["saved"] == others, after)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # A long loop makes the editing area grow instead of stopping at its edge.
        game.call("lab_open_player", parent)
        small = game.call("lab_area_size")["size"]
        first = [l for l in game.call("links", parent)["links"] if l.get("loop")][0]
        game.call("gui_click", "lb-loop-set", {"link": first["id"], "direction": "east"})
        game.run("local function find(e) if e.name == 'lb-repeat-count' then return e end for _, c in pairs(e.children) do "
                 "local f = find(c) if f then return f end end end "
                 "local f = find(game.players[1].gui.screen['lb-repeat']) f.text = '60' local function gap(e) if e.name == 'lb-repeat-gap' then return e end for _, c in pairs(e.children) do "
                 "local g = gap(c) if g then return g end end end gap(game.players[1].gui.screen['lb-repeat']).text = '10'")
        game.call("gui_click", "lb-repeat-apply", {"link": first["id"], "direction": "east"})
        t.check("a loop of sixty copies is laid in full, and the editing area grew to hold it",
                game.call("lab_pending_now")["pending"] == 60 and game.call("lab_area_size")["size"] > small,
                (game.call("lab_pending_now"), small, game.call("lab_area_size")))
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")
        # The area grows upward as well: a loop that goes north past the band around the area is laid in full, and a part built beyond the
        # band is taken in and saved with the design.
        game.call("lab_open_player", parent)
        first = [l for l in game.call("links", parent)["links"] if l.get("loop")][0]
        game.call("gui_click", "lb-loop-set", {"link": first["id"], "direction": "north"})
        game.run("local function find(e) if e.name == 'lb-repeat-count' then return e end for _, c in pairs(e.children) do "
                 "local f = find(c) if f then return f end end end "
                 "local f = find(game.players[1].gui.screen['lb-repeat']) f.text = '24' local function gap(e) if e.name == 'lb-repeat-gap' then return e end "
                 "for _, c in pairs(e.children) do local g = gap(c) if g then return g end end end gap(game.players[1].gui.screen['lb-repeat']).text = '3' "
                 "local function rows(e) if e.name == 'lb-repeat-rows' then return e end for _, c in pairs(e.children) do local g = rows(c) if g then return g end end end "
                 "local r = rows(game.players[1].gui.screen['lb-repeat']) if r then r.text = '1' end")
        game.call("gui_click", "lb-repeat-apply", {"link": first["id"], "direction": "north"})
        north = game.call("lab_pending_now")
        t.check("a loop that goes north past the band around the area is laid in full",
                north["pending"] == 24 and min(p["y"] for p in north["positions"]) < -40,
                (north["pending"], sorted(p["y"] for p in north["positions"])[:3], game.call("links", parent)["links"][:1]))
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")
        game.call("lab_open_player", parent)
        origin = game.call("lab_origin", parent)
        game.call("lab_build_ghost", parent, "transport-belt", 100.5, -70.5)
        game.call("lab_commit_player")
        game.call("lab_open_player", parent)
        found = game.run("rcon.print(#game.surfaces['living-blueprints-lab'].find_entities_filtered{name='transport-belt', position={x=%s, y=%s}, radius=0.5})"
                         % (origin["x"] + 100.5, origin["y"] - 70.5)).strip()
        t.check("a belt built beyond the band above the area is taken into the design and saved", found == "1", found)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")
        game.call("lab_open_player", parent)
        t.check("a design with a loop of sub-designs opens without changes: their real buildings are not its own",
                game.call("lab_changes")["changes"] is False, game.call("lab_changes"))
        game.call("gui_click", "lb-discard")

        # A pole built by hand next to another is joined to it, as it is outside the editing area.
        t.check("the player opens the parent to place poles", game.call("lab_open_player", parent).get("ok") is True)
        origin = game.call("lab_origin", parent)
        game.call("lab_build_ghost", parent, "small-electric-pole", 100.5, 100.5)
        game.call("lab_build_ghost", parent, "small-electric-pole", 104.5, 100.5)
        joined = game.run("local s = game.surfaces['living-blueprints-lab'] local p = s.find_entities_filtered{name='small-electric-pole', "
                          "position={x=%s, y=%s}, radius=0.5}[1] rcon.print(tostring(p and p.get_wire_connector(defines.wire_connector_id.pole_copper, true).connection_count or -1))"
                          % (origin["x"] + 104.5, origin["y"] + 100.5)).strip()
        t.check("a pole built by hand in the editing area is joined to the pole next to it", joined == "1", joined)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # A mining drill and a pump saved with the design stand there again when it is opened.
        game.call("lab_open_player", parent)
        origin = game.call("lab_origin", parent)
        game.call("ground_part_place", "living-blueprints-lab", "electric-mining-drill", origin["x"] + 122.5, origin["y"] + 130.5, None)
        game.call("ground_part_place", "living-blueprints-lab", "offshore-pump", origin["x"] + 128.5, origin["y"] + 130.5, None)
        listed = [c for c in game.call("lab_components") if c["name"] == "electric-mining-drill"]
        t.check("the components list follows what is built, before the design is saved", listed and listed[0]["count"] == 1, listed)
        game.call("lab_commit_player")
        game.call("lab_open_player", parent)
        origin = game.call("lab_origin", parent)
        count = game.run("local s = game.surfaces['living-blueprints-lab'] rcon.print(#s.find_entities_filtered{name='electric-mining-drill', position={x=%s, y=%s}, radius=0.6} .. ',' .. #s.find_entities_filtered{name='offshore-pump', position={x=%s, y=%s}, radius=0.6})"
                         % (origin["x"] + 122.5, origin["y"] + 130.5, origin["x"] + 128.5, origin["y"] + 130.5)).strip()
        t.check("a drill and a pump of the design are there again when it is opened", count == "1,1", count)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # ---- sharing: a design with its loops, test parts and group, exported with what it contains and imported again
        game.call("lab_open_player", parent)
        origin = game.call("lab_origin", parent)
        game.call("supply_place", "living-blueprints-lab", origin["x"] + 120.5, origin["y"] + 120.5, 4,
                  [{"name": "iron-plate"}], [{"name": "copper-plate"}])
        game.call("lab_set_group", "Smelting/Iron")
        game.call("lab_commit_player")
        shared = game.call("exchange_roundtrip", parent)
        mine = [d for d in shared["after"] if d.get("group") == "Smelting/Iron"]
        t.check("a design with its group comes back from its blueprint string in the same group", len(mine) == 1, shared)
        t.check("and with the designs it contains, loops included", mine and any(x.endswith("#10") for x in mine[0]["inside"]), shared)
        t.check("and its test parts", mine and mine[0]["tests"] >= 1, shared)
        t.check("and the designs inside it come back too", len(shared["after"]) == len(shared["before"]), shared)

        # The list of designs shows a loop as one row.
        rows = game.call("design_view", "", "name")
        loop_rows = len(game.call("links", parent)["links"]) - len([l for l in game.call("links", parent)["links"] if l.get("loop")]) + 1
        t.check("a loop of sub-designs is one row in the list of designs, not a row for each copy",
                rows.get("unlink_buttons") == loop_rows or rows.get("unlink_buttons", 99) < len(game.call("links", parent)["links"]), (rows, loop_rows))
        game.run("local f = game.players[1].gui.screen['lb-frame'] if f then f.destroy() end")

        # ---- the input and output setups, and a concrete ghost
        t.check("the player opens the parent for the setups", game.call("lab_open_player", parent).get("ok") is True)
        origin = game.call("lab_origin", parent)

        # The supply is picked as an item in the picker's group for the test parts and placed from the hand.
        game.call("gui_click", "lb-picker-item-lb-supply", {"item": "lb-supply"})
        game.call("place_from_cursor", origin["x"] + 62.0, origin["y"] + 60.5, 0)
        supplies_there = game.call("supply_slots", "living-blueprints-lab", origin["x"] + 59, origin["y"] + 58, origin["x"] + 66, origin["y"] + 64)
        t.check("a supply picked and placed stands in the editing area", len(supplies_there["supplies"]) == 1, supplies_there)
        game.call("gui_click", "lb-picker-item-lb-supply", {"item": "lb-supply"})
        game.call("place_from_cursor", origin["x"] + 82.0, origin["y"] + 60.5, 0)
        drains_there = game.call("supply_slots", "living-blueprints-lab", origin["x"] + 79, origin["y"] + 58, origin["x"] + 86, origin["y"] + 64)
        t.check("a new supply has no item chosen: it takes away what comes in",
                drains_there["supplies"] == ["L: R:"], drains_there)
        game.run("game.surfaces['living-blueprints-lab'].create_entity{name='tile-ghost', ghost_name='concrete', "
                 "position={x=%s, y=%s}, force=game.players[1].force}" % (origin["x"] + 40.5, origin["y"] + 70.5))
        game.wait_ticks(30)
        tile = game.run("rcon.print(game.surfaces['living-blueprints-lab'].get_tile(%d, %d).name)"
                        % (origin["x"] + 40, origin["y"] + 70)).strip()
        t.check("a concrete ghost placed in the editing area becomes concrete", tile == "concrete", tile)
        game.run("game.players[1].clear_cursor()")
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")
        # A discarded edit leaves no tiles behind for the next time the design is opened.
        game.call("lab_open_player", parent)
        origin = game.call("lab_origin", parent)
        left = game.run("rcon.print(game.surfaces['living-blueprints-lab'].get_tile(%d, %d).name)"
                        % (origin["x"] + 40, origin["y"] + 70)).strip()
        t.check("a tile laid in a discarded edit is gone when the design is opened again", left.startswith("lb-floor"), left)
        t.check("and the design shows no changes", game.call("lab_meta", None, None, None)["changes"] is False)
        # A change of the name only changes nothing for the placements; a part added does.
        game.call("lab_meta", "Renamed only", None, None)
        named = game.call("lab_changes")
        t.check("a new name is a change, but not one that reaches the placements", named["changes"] is True and named["for_placements"] is False, named)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # ---- a change to a sub-design that would put parts on top of its container's own parts is asked about
        game.call("create_definition", "ov_child")
        game.call("edit_definition", "ov_child", {"op": "add", "element_id": "b", "name": "transport-belt",
                                                  "x": 0.5, "y": 0.5, "direction": 0, "settings": {}})
        game.call("create_definition", "ov_parent")
        game.call("edit_definition", "ov_parent", {"op": "add", "element_id": "own", "name": "inserter",
                                                   "x": 4.5, "y": 0.5, "direction": 0, "settings": {}})
        game.call("link", "ov_parent", "ov_child", 2, 0, 0)
        game.call("lab_open_player", "ov_child")
        game.call("lab_build_from_cursor", "ov_child", "wooden-chest", 2.5, 0.5, 0)
        game.call("gui_click", "lb-commit")
        game.call("gui_click", "lb-do-commit")
        asked = game.run("rcon.print(game.players[1].gui.screen['lb-confirm'] and 1 or 0)").strip()
        unchanged = len(game.call("definition", "ov_child")["elements"])
        t.check("saving a change that overlaps a container's parts asks first", asked == "1" and unchanged == 1, (asked, unchanged))
        game.call("gui_click", "lb-do-commitforce")
        t.check("saving anyway saves it", len(game.call("definition", "ov_child")["elements"]) == 2)

        # ---- the help is the mod's own window (ux_test opens every page): Informatron is not offered pages any more
        offered = game.run("rcon.print(tostring(remote.interfaces['living-blueprints'].informatron_menu ~= nil))").strip()
        t.check("the mod offers Informatron no help pages", offered == "false", offered)

        # ---- the production tab adds up the placements
        game.call("create_definition", "prod_cell")
        game.call("edit_definition", "prod_cell", {"op": "add", "element_id": "m", "name": "assembling-machine-2",
                                                   "x": 1.5, "y": 1.5, "direction": 0, "settings": {"recipe": "iron-gear-wheel"}})
        game.call("track", "prod_cell", ORIGIN + 70, ORIGIN + 70, 0)
        game.call("track", "prod_cell", ORIGIN + 80, ORIGIN + 70, 0)
        totals = game.call("production")
        gear = totals["produced"].get("item/iron-gear-wheel", 0)
        plates = totals["consumed"].get("item/iron-plate", 0)
        t.check("the production tab adds the machines of every placement",
                abs(gear - 3.0) < 0.01 and abs(plates - 6.0) < 0.01 and totals["machines"] == 2, totals)
        # Placements on another surface (another planet): the tab can show the production of each surface, or of all.
        game.run("if not game.surfaces['lb-test-moon'] then game.create_surface('test-moon') end rcon.print('ok')")
        game.call("track", "prod_cell", 10, 10, 0, "test-moon")
        everywhere = game.call("production")
        home = game.call("production", "nauvis")
        moon = game.call("production", "test-moon")
        print("production by surface", everywhere["surfaces"], home["machines"], moon["machines"])
        t.check("the production tab knows the surfaces its placements stand on",
                sorted(s["name"] for s in everywhere["surfaces"]) == ["nauvis", "test-moon"] and everywhere["machines"] == 3, everywhere)
        t.check("and shows one surface's alone", home["machines"] == 2 and moon["machines"] == 1
                and abs(moon["produced"].get("item/iron-gear-wheel", 0) - 1.5) < 0.01, (home, moon))
        # Beacons and drills count in the totals worked out from the parts: a beacon with two speed modules next to a gear machine speeds it up as
        # the game does (modules times distribution effectivity times the profile for one beacon), and a drill gives its ore.
        slots = [{"inventory": 1, "stack": 0}, {"inventory": 1, "stack": 1}]
        game.call("create_definition", "prod_beacon")
        game.call("edit_definition", "prod_beacon", {"op": "add", "element_id": "m", "name": "assembling-machine-2",
                                                     "x": 1.5, "y": 1.5, "direction": 0, "settings": {"recipe": "iron-gear-wheel"}})
        game.call("edit_definition", "prod_beacon", {"op": "add", "element_id": "b", "name": "beacon", "x": 5.5, "y": 1.5, "direction": 0,
                                                     "settings": {"items": [{"id": {"name": "speed-module"}, "items": {"in_inventory": slots}}]}})
        game.call("edit_definition", "prod_beacon", {"op": "add", "element_id": "d", "name": "electric-mining-drill", "x": 1.5, "y": 8.5,
                                                     "direction": 0})
        game.call("track", "prod_beacon", ORIGIN + 70, ORIGIN + 90, 0, "test-moon")
        boost = float(game.run("local b = prototypes.entity.beacon local m = prototypes.item['speed-module'].module_effects "
                               "rcon.print(tostring(2 * m.speed * b.distribution_effectivity * ((b.profile or {})[1] or 1)))").strip())
        mining = float(game.run("rcon.print(tostring(game.forces.player.mining_drill_productivity_bonus))").strip())
        moon = game.call("production", "test-moon")
        gears = moon["produced"].get("item/iron-gear-wheel", 0) - 1.5
        t.check("the Production tab counts a beacon's modules in the machines it reaches", abs(gears - 1.5 * (1 + boost)) < 0.01,
                (gears, boost, moon))
        t.check("and a drill's ore (iron ore where none is under it)", abs(moon["produced"].get("item/iron-ore", 0) - 0.5 * (1 + mining)) < 0.01, moon)
        t.check("the drill is not counted as a machine making something from a recipe", moon["machines"] == 2, moon)
        if not game.call("gui_click", "lb-toggle").get("frame"):
            game.call("gui_click", "lb-toggle")
        game.call("gui_select_tab", 3)
        has_choice = game.run("local function find(e, n) if e.name == n then return e end for _, c in pairs(e.children) do local r = find(c, n) if r then return r end end end "
                              "local d = find(game.players[1].gui.screen['lb-frame'], 'lb-prod-surface') rcon.print(d and #d.items or 0)").strip()
        t.check("with placements on two surfaces the tab offers all, or each of them", has_choice == "3", has_choice)
        game.call("gui_click", "lb-toggle")
        game.call("gui_click", "lb-toggle")
        game.call("gui_click", "lb-prod-unit-hour", {"unit": "hour"})
        shown = game.run("local function find(e, n) if e.name == n then return e end for _, c in pairs(e.children) do local r = find(c, n) if r then return r end end end "
                         "local b = find(game.players[1].gui.screen['lb-frame'], 'lb-prod-unit-hour') rcon.print(b and tostring(b.toggled) or 'none')").strip()
        t.check("the production tab is built and shows the chosen unit", shown == "true", shown)
        # A design chosen on the right shows only its own items, and the button above the lists shows all again.
        find = ("local function find(e, n) if e.name == n then return e end for _, c in pairs(e.children) do local r = find(c, n) if r then return r end "
                "end end local f = game.players[1].gui.screen['lb-frame'] ")
        game.call("gui_click", "lb-prod-design-prod_cell|full", {"key": "prod_cell|full"})
        chosen = game.run(find + "local b = find(f, 'lb-prod-design-prod_cell|full') rcon.print(tostring(b and b.toggled) .. ' ' .. tostring(find(f, 'lb-prod-show-all') ~= nil))").strip()
        t.check("choosing a design in the production tab shows only its items, with a button to show all", chosen == "true true", chosen)
        game.call("gui_click", "lb-prod-show-all")
        cleared = game.run(find + "rcon.print(tostring(find(f, 'lb-prod-show-all') ~= nil))").strip()
        t.check("and the button shows all again", cleared == "false", cleared)
        game.call("gui_click", "lb-close-window")

        # ---- dependencies: what a design contains, what contains it, who makes what it needs
        game.call("create_definition", "dep_plates")
        game.call("edit_definition", "dep_plates", {"op": "add", "element_id": "f", "name": "stone-furnace",
                                                    "x": 1, "y": 1, "direction": 0, "settings": {"recipe": "iron-plate"}})
        # Fuel that gets into a machine by itself while the design is open is not an edit.
        game.call("lab_open_player", "dep_plates")
        t.check("(before the coal) the furnace design is unchanged", game.call("lab_changes")["changes"] is False, game.call("lab_changes"))
        game.run("local p = game.players[1] local f = p.surface.find_entities_filtered{name='stone-furnace', position=p.position, radius=200}[1] "
                 "if f and not rawget(_G, 'nocoal') then f.fuel_inventory.insert{name='coal', count=3} end")
        game.wait_ticks(10)
        t.check("a design is not changed by coal that arrived in its furnace", game.call("lab_changes")["changes"] is False, game.call("lab_changes"))
        game.call("gui_click", "lb-discard")
        game.call("create_definition", "dep_user")
        game.call("edit_definition", "dep_user", {"op": "add", "element_id": "m", "name": "assembling-machine-2",
                                                  "x": 1.5, "y": 1.5, "direction": 0, "settings": {"recipe": "iron-gear-wheel"}})
        game.call("create_definition", "dep_outer")
        game.call("link", "dep_outer", "dep_user", 0, 0, 0)
        deps = game.call("dependencies", "dep_user")
        t.check("a design is listed in the design that contains it", len(deps["used_by"]) == 1 and deps["used_by"][0].startswith("dep_outer"), deps["used_by"])
        gears = [e for e in deps["needs"] if e["key"] == "item/iron-plate"]
        t.check("a design that needs plates lists the design that makes them", bool(gears) and len(gears[0]["designs"]) == 1, deps["needs"])
        game.call("gui_click", "lb-tree", {"definition": "dep_user"})
        tree = game.run("rcon.print(game.players[1].gui.screen['lb-tree-window'] and 1 or 0)").strip()
        t.check("the dependency window opens", tree == "1", tree)
        game.run("local f = game.players[1].gui.screen['lb-tree-window'] if f then f.destroy() end")

        # ---- designs go out as blueprint strings and come back in; a copy of a design is a design
        exported = game.call("exchange", [parent])
        t.check("a design exported as a string is imported as a design with the same parts, and the designs inside it",
                any("inserter" in d["parts"] for d in exported["designs"]) and len(exported["designs"]) >= 2, exported)
        both = game.call("exchange", [parent, child])
        t.check("a book of designs comes back as the designs and what they contain", len(both["designs"]) >= 2, both)
        refused = game.call("import_text", "this is not a blueprint string")
        t.check("a string that is not a blueprint is refused", refused["created"] == 0 and refused["reason"] == "msg-import-invalid", refused)
        copy = game.call("duplicate", parent)
        t.check("a copy of a design has its own name", copy["id"] is not None and copy["name"].endswith("copy"), copy)

        # ---- the map buttons give way to a dialog
        instance = game.call("track", parent, ORIGIN + 20, ORIGIN + 20, 0)["instance"]
        game.run("game.players[1].set_controller{type=defines.controllers.remote, position={x=%d,y=%d}}" % (ORIGIN + 22, ORIGIN + 22))
        t.wait_until(lambda: "x" in game.call("map_button", "lb-open-def"), 4)
        stop = game.call("map_button", "lb-detach")
        game.call("gui_click", "lb-detach", {"instance": instance})
        hit = game.call("map_click", stop["x"], stop["y"])
        t.check("a map button is not pressed while a dialog is open", hit["pressed"] is False, hit)

        # ---- a player with no character (god, as in a sandbox game) edits too, and is god again where they were afterwards
        game.run("local p = game.players[1] for _, name in pairs({'lb-confirm', 'lb-frame'}) do if p.gui.screen[name] then p.gui.screen[name].destroy() end end")
        game.call("ensure_character")
        game.run("local p = game.players[1] storage.parked_character = p.character p.set_controller{type=defines.controllers.god} "
                 "p.teleport({x=%d, y=%d}, game.surfaces.nauvis)" % (ORIGIN + 30, ORIGIN + 30))
        opened = game.call("lab_open_player", parent)
        t.check("a player in god mode, with no character, opens a blueprint in the editor", opened.get("ok") is True, opened)
        game.call("gui_click", "lb-discard")
        back = game.run("local p = game.players[1] rcon.print(tostring(p.controller_type == defines.controllers.god) .. ',' .. p.surface.name .. ',' "
                        ".. math.floor(p.position.x) .. ',' .. math.floor(p.position.y))").strip()
        t.check("...and is back as god, where they were", back == "true,nauvis,%d,%d" % (ORIGIN + 30, ORIGIN + 30), back)
        game.run("local p = game.players[1] local c = storage.parked_character if c and c.valid then p.set_controller{type=defines.controllers.character, character=c} end")

        # ---- a part moved by a mod (Even Pickier Dollies teleports it and raises script_raised_teleported): the box round the design follows
        game.call("create_definition", "moved")
        game.call("lab_open_player", "moved")
        game.wait_ticks(60)
        o = game.call("lab_origin", "moved")
        ox, oy = o["x"], o["y"]
        lab = "game.surfaces['living-blueprints-lab']"
        game.run(f"for _, x in pairs({{30.5, 32.5}}) do {lab}.create_entity{{name='wooden-chest', position={{{ox} + x, {oy + 30.5}}}, force=game.players[1].force}} end")
        key = "/c __living-blueprints__ local s = storage.lb.lab.open[1] rcon.print(tostring(s and s.outline_key))"
        t.wait_until(lambda: game.rcon.command(key).strip() not in ("", "nil"), 10)
        game.wait_ticks(200)
        before = game.rcon.command(key).strip()
        game.rcon.command(f"/c __lb-screenshot-probe__ local e = {lab}.find_entity('wooden-chest', {{{ox + 32.5},{oy + 30.5}}}) local old = e.position "
                          f"e.teleport({{{ox + 38.5},{oy + 33.5}}}) script.raise_script_teleported{{entity = e, old_position = old, old_surface_index = e.surface.index}}")
        t.wait_until(lambda: game.rcon.command(key).strip() != before, 10)
        after = game.rcon.command(key).strip()
        t.check("a part moved by a mod widens the box round the design to where it is now", after != before
                and after.split(":")[2] != before.split(":")[2], (before, after))
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
