"""User-experience flows: names instead of ids, lab auto-link, discard, rename,
the selection tool, and stop-tracking from the panel.

A windowed client joins the headless server, so the lab placement is a real player build.
Usage: python tools/tests/ux_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import sys

import integration_test as t
import player_test as pt


def main() -> int:
    with pt.joined_game() as game:
        game.call("ensure_character")
        game.run("game.players[1].teleport({x=20, y=20})")

        # Designs made from areas, named by the player.
        t.check("the player starts on the ordinary force", game.run("rcon.print(game.players[1].force.name)").strip() == "player",
                game.run("rcon.print(game.players[1].force.name)"))
        game.call("clear_area", 430, 0, 480, 25)
        game.call("place", "assembling-machine-1", 435.5, 5.5, 0, "iron-gear-wheel")
        child = game.call("create_design", "Gear machine", 430, 0, 440, 10)["id"]
        game.call("clear_area", 430, 0, 480, 25)
        game.call("place", "transport-belt", 435.5, 4.5, 0)
        parent = game.call("create_design", "Belt line", 430, 0, 440, 10)["id"]
        game.call("clear_area", 430, 0, 480, 25)
        t.check("designs are created with a name, not an id", game.call("links", parent)["name"] == "Belt line")

        # The selection tool: selecting nothing opens an empty designer, to start a design in.
        tool_state = game.call("tool", "select", 430, 0, 480, 25)
        t.check("selecting an empty area opens an empty designer, not a panel", tool_state["panel"] is False and tool_state["editing"] is True, tool_state)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")
        game.call("place", "transport-belt", 435.5, 4.5, 0)

        # Lab auto-link: open the parent, place the child's blueprint inside it with the cursor.
        game.call("give", child)
        opened = game.call("lab_open_player", parent)
        t.check("the parent design opens in the lab", opened.get("ok") is True, opened)
        origin = game.call("lab_origin", parent)
        t.check("the lab shows that a design is being edited", game.call("lab_state")["open"] == parent)
        t.check("the editing area is hidden from the remote view's surface list",
                game.run("rcon.print(tostring(game.forces.player.get_surface_hidden(game.surfaces['living-blueprints-lab'])))").strip() == "true")
        game.call("place_from_cursor", origin["x"] + 25.0, origin["y"] + 18.0, 0)
        # Nothing should change here, so this waits a few resolve cycles (30 ticks each) to be sure.
        game.wait_ticks(90)
        # The link is held until Save, so the design is not changed yet.
        t.check("the placed child waits for Save before the design changes",
                game.call("links", parent)["links"] == [])

        committed = game.call("lab_commit_player")
        links = game.call("links", parent)["links"]
        t.check("placing a child's blueprint in the lab links it when the design is saved",
                len(links) == 1 and links[0]["definition"] == child, links)
        t.check("committing the lab keeps the link", "error" not in committed
                and len(game.call("links", parent)["links"]) == 1, committed)
        own = game.call("definition", parent)["elements"]
        t.check("the child's parts are not copied into the parent's own elements",
                len(own) == 1 and own[0]["name"] == "transport-belt", own)

        # Discard leaves the stored design unchanged.
        game.call("lab_open_player", parent)
        # Cancel asks first; the confirmed discard closes the lab edit and returns the player.
        asked = game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")
        t.check("discard closes the lab edit once confirmed", game.call("lab_state")["open"] is False, asked)

        # The metadata panel: name, description and icons are saved with the design and carried by its blueprint.
        game.call("lab_open_player", parent)
        before_meta = game.call("lab_meta", None, None, None)
        t.check("opening a design for editing starts with no changes", before_meta["changes"] is False, before_meta)
        changed_meta = game.call("lab_meta", "Belt line renamed", "Carries items to the right.",
                                 "item:transport-belt,virtual:signal-A")
        t.check("typing in the metadata panel counts as a change", changed_meta["changes"] is True, changed_meta)
        game.call("lab_commit_player")
        saved = game.call("links", parent)
        t.check("the new name is saved", saved["name"] == "Belt line renamed", saved)
        mirror = game.call("mirror_meta", parent)
        t.check("the design's blueprint carries the description and icons",
                mirror.get("description") == "Carries items to the right."
                and mirror.get("icons") == ["transport-belt", "signal-A"] and mirror.get("label") == "Belt line renamed", mirror)

        # A child design whose parts are all deleted in the editing area is unlinked.
        game.call("clear_area", 480, 40, 520, 70)
        game.call("place", "transport-belt", 485.5, 44.5, 0)
        holder2 = game.call("create_design", "Holder two", 480, 40, 490, 50)["id"]
        game.call("clear_area", 480, 40, 520, 70)
        game.call("link", holder2, child, 10, 10, 0)
        game.call("lab_open_player", holder2)
        game.call("lab_prune")
        t.check("a child that still has its parts is kept", len(game.call("links", holder2)["links"]) == 1)
        game.rcon.command("/c __living-blueprints__ local s = game.surfaces['living-blueprints-lab'] local o = storage.lb.lab.slots['%s'] "
                     "for _, e in pairs(s.find_entities_filtered{area={{o.x+8,o.y+8},{o.x+30,o.y+30}}}) do "
                     "if e.type ~= 'character' then e.destroy() end end" % holder2)
        # The editor's own timer may drop it first; either way the link must be gone.
        game.call("lab_prune")
        left = int(game.rcon.command("/c __living-blueprints__ local o = storage.lb.lab.open[1] local n = 0 "
                                "for id in pairs(storage.lb.definitions['%s'].children) do if not o.removed[id] then n = n + 1 end end "
                                "rcon.print(n)" % holder2).strip())
        gone = left == 0
        t.check("deleting all of a child's parts takes its link out of the editing session", gone)
        game.call("lab_commit_player")
        t.check("the unlinked child is gone from the design after Save", len(game.call("links", holder2)["links"]) == 0,
                game.call("links", holder2))

        # Taking a child out in the editor keeps its buildings as the design's own.
        game.call("clear_area", 480, 40, 520, 70)
        game.call("place", "transport-belt", 485.5, 44.5, 0)
        holder3 = game.call("create_design", "Holder three", 480, 40, 490, 50)["id"]
        game.call("clear_area", 480, 40, 520, 70)
        game.call("link", holder3, child, 10, 10, 0)
        link_id = game.call("links", holder3)["links"][0]["id"]
        game.call("lab_open_player", holder3)
        inside = game.call("lab_contains")
        game.call("gui_click", "lb-child-detach", {"link": link_id})
        # Taking it out is in the game's undo queue (a marker, taken back by Ctrl+Z): the design inside comes back, and the buildings it left are drawn
        # as its own again, not twice.
        taken = game.call("lab_contains")
        queued = game.call("undo_queue_state")
        t.check("taking a design out of this one is in the game's undo queue", taken["saved"] == inside["saved"] - 1 and queued.get("tag"), (inside, taken, queued))
        game.call("undo_queue_apply")
        back = game.call("lab_contains")
        t.check("what Ctrl+Z does with it puts the design back inside", back["saved"] == inside["saved"], (inside, back))
        game.call("gui_click", "lb-child-detach", {"link": link_id})
        game.call("lab_commit_player")
        kept = game.call("definition", holder3)["elements"]
        t.check("a detached child's buildings become the design's own parts",
                len(game.call("links", holder3)["links"]) == 0 and any(e["name"] == "assembling-machine-1" for e in kept), kept)

        # A new empty design can be started from the window.
        game.call("gui_click", "lb-new-design")
        t.check("New design opens an empty design in the editing area", game.call("lab_state")["open"] not in (False, None))
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard") if game.call("lab_state")["open"] else None

        # Grid snapping is saved with the design and carried by its blueprint.
        game.call("lab_open_player", parent)
        snapped = game.call("lab_snap", 4, 2, True)
        t.check("setting the grid counts as a change", snapped["changes"] is True, snapped)
        game.call("lab_commit_player")
        mirror_snap = game.call("mirror_snap", parent)
        t.check("the blueprint carries the grid and absolute snapping",
                mirror_snap.get("x") == 4 and mirror_snap.get("y") == 2 and mirror_snap.get("absolute") is True, mirror_snap)
        # Shift and a direction move the grid of the blueprint in hand: the design keeps the new position, so the next one taken has it too (it
        # went back to the old one).
        game.run("game.players[1].cursor_stack.clear()")
        game.call("give", parent)
        before = game.call("blueprint_grid", parent)["relative"]
        moved = game.call("move_held_grid", 1, 1)
        t.wait_until(lambda: game.call("blueprint_grid", parent)["relative"] != before, 5)
        game.run("game.players[1].cursor_stack.clear()")
        game.call("give", parent)
        held = game.run("local g = game.players[1].cursor_stack.blueprint_position_relative_to_grid rcon.print(g.x .. ',' .. g.y)").strip()
        t.check("moving the grid of the blueprint in hand is kept: the next one taken has the new position",
                held == f"{moved['x']},{moved['y']}" and game.call("blueprint_grid", parent)["relative"] == moved, (before, moved, held))
        game.run("game.players[1].cursor_stack.clear()")

        # A saved child is taken out of the design by taking its parts out of the editing area (as the right mouse button does), on Save.
        game.call("clear_area", 480, 40, 520, 70)
        game.call("place", "transport-belt", 485.5, 44.5, 0)
        holder = game.call("create_design", "Holder", 480, 40, 490, 50)["id"]
        game.call("clear_area", 480, 40, 520, 70)
        game.call("link", holder, child, 10, 10, 0)
        links_now = game.call("links", holder)["links"]
        t.check("the design contains a child to remove", len(links_now) == 1, links_now)
        game.call("lab_open_player", holder)
        game.wait_ticks(90)  # (the editing area sees the child's parts first, as it does while a player looks)
        origin, link = game.call("lab_origin", holder), links_now[0]
        for part in game.call("definition", child)["elements"]:
            game.call("quick_mine_at", origin["x"] + link["position"]["x"] + part["x"], origin["y"] + link["position"]["y"] + part["y"])
        game.wait_ticks(90)
        t.check("taking a child's parts out counts as a change", game.call("lab_meta", None, None, None)["changes"] is True)
        game.call("lab_commit_player")
        t.check("the removed child is gone after Save", len(game.call("links", holder)["links"]) == 0,
                game.call("links", holder))

        # Settings changed in Factorio's own blueprint dialog come back into the design.
        game.run("local p = game.players[1] p.clear_cursor() p.get_main_inventory().clear()")
        game.call("give", parent)
        edited = game.call("native_edit", "Belt line v3", "Edited in the game's dialog.", "iron-plate")
        t.check("the game's own blueprint dialog changes the design", edited["taken"] is True, edited)
        taken_meta = game.call("mirror_meta", parent)
        t.check("the design took the label, description and icon from the dialog",
                game.call("links", parent)["name"] == "Belt line v3"
                and taken_meta.get("description") == "Edited in the game's dialog." and taken_meta.get("icons") == ["iron-plate"],
                (game.call("links", parent)["name"], taken_meta))
        game.run("game.players[1].clear_cursor()")

        # Placing the same plain blueprint again reuses its design instead of making Blueprint 2, 3...
        def blueprint_designs():
            return int(game.rcon.command("/c __living-blueprints__ local n=0 for _,d in pairs(storage.lb.definitions) do "
                                    "if d.name:find('^Blueprint') then n=n+1 end end rcon.print(n)").strip())
        game.call("lab_open_player", parent)
        origin = game.call("lab_origin", parent)
        known = blueprint_designs()
        counts = []
        for spot in (95, 115):
            game.rcon.command('/c local p = game.players[1] p.clear_cursor() p.cursor_stack.set_stack{name="blueprint"} '
                         'p.cursor_stack.set_blueprint_entities{{entity_number=1,name="transport-belt",position={x=0.5,y=0.5}},'
                         '{entity_number=2,name="transport-belt",position={x=1.5,y=0.5}},'
                         '{entity_number=3,name="inserter",position={x=3.5,y=0.5}}}')
            game.call("place_from_cursor", origin["x"] + spot + 0.5, origin["y"] + 60.5, 0)
            t.wait_until(lambda: blueprint_designs() - known >= 1, 6)
            game.wait_ticks(30)  # a second design made by mistake would appear right after the first
            counts.append(blueprint_designs() - known)
        t.check("the same plain blueprint placed twice makes one design, not two", counts == [1, 1], counts)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # The player is on the editor force while editing; everything is unlocked there, but nothing researched (the game would give the
        # player achievements for that research: Tech maniac, Research with each science pack).
        game.call("lab_open_player", parent)
        t.check("editing puts the player on the editor force",
                game.run("rcon.print(game.players[1].force.name)").strip() == "lb-editor")
        unlocked = game.run("local f = game.forces['lb-editor'] local n = 0 for _, t in pairs(f.technologies) do if t.researched then n = n + 1 end end "
                            "rcon.print(tostring(f.recipes['rocket-silo'].enabled) .. ',' .. tostring(f.recipes['processing-unit'].enabled) .. ',' .. n)").strip()
        t.check("everything is unlocked for the editor force, with no technology researched", unlocked == "true,true,0", unlocked)
        # Test parts stay with the design, apart from its parts, and are left out of its blueprint.
        game.call("lab_place", parent, "infinity-chest", 12.5, 12.5, 0)
        game.call("lab_place", parent, "electric-energy-interface", 14.5, 12.5, 0)
        t.check("a test part counts as a change", game.call("lab_meta", None, None, None)["changes"] is True)
        game.call("lab_commit_player")
        t.check("leaving the editing area gives the player their own force back",
                game.run("rcon.print(game.players[1].force.name)").strip() == "player")
        # A game from before: its editor force has everything researched. Its research is undone once, and everything is unlocked again.
        game.run("__living-blueprints__ game.forces['lb-editor'].research_all_technologies() "
                 "storage.lb.editor_unresearched, storage.lb.research_done, storage.lb.research_queue = nil, nil, nil rcon.print('ok')")
        state = lambda: game.run("__living-blueprints__ local f = game.forces['lb-editor'] local n = 0 for _, t in pairs(f.technologies) do "
                                 "if t.researched then n = n + 1 end end rcon.print(tostring(storage.lb.research_done) .. ',' .. n .. ',' .. "
                                 "tostring(f.recipes['rocket-silo'].enabled) .. ',' .. tostring(f.is_friend(game.forces.player)))").strip()
        t.check("an editor force researched before has its research undone, and keeps everything unlocked and its friends",
                t.wait_until(lambda: state() == "true,0,true,true", 30), state())
        stored = game.rcon.command("/c __living-blueprints__ local d = storage.lb.definitions['%s'] local n = {} "
                              "for _, e in pairs(d.elements) do n[#n+1] = e.name end rcon.print(#(d.tests or {}) .. ' ' .. table.concat(n, ','))"
                              % parent).strip()
        t.check("test parts are stored apart from the design's parts", stored.startswith("2 ") and "infinity" not in stored, stored)
        game.call("lab_open_player", parent)
        back = [e["name"] for e in game.call("lab_entities", parent)]
        t.check("the test parts are there again when the design is opened", "infinity-chest" in back and "electric-energy-interface" in back, back)
        t.check("nothing changed after reopening", game.call("lab_meta", None, None, None)["changes"] is False)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # A blueprint with drills (which need ore, and are built directly) is taken whole as a child design.
        game.call("lab_open_player", parent)
        origin = game.call("lab_origin", parent)
        def waiting_links():
            return int(game.rcon.command("/c __living-blueprints__ rcon.print(#(storage.lb.lab.open[1].links or {}))").strip())
        before_links = waiting_links()
        game.rcon.command('/c local p = game.players[1] p.clear_cursor() p.cursor_stack.set_stack{name="blueprint"} '
                     'p.cursor_stack.set_blueprint_entities{{entity_number=1,name="electric-mining-drill",position={x=0,y=0}},'
                     '{entity_number=2,name="electric-mining-drill",position={x=0,y=6}},'
                     '{entity_number=3,name="transport-belt",position={x=3.5,y=0.5}}}')
        game.call("place_from_cursor", origin["x"] + 90.5, origin["y"] + 60.5, 0)
        t.wait_until(lambda: waiting_links() == before_links + 1, 6)
        t.check("a blueprint with drills in it is taken whole as a child design", waiting_links() == before_links + 1,
                (before_links, waiting_links()))
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # Tiles (concrete) are part of a design and of its blueprint.
        game.run("game.surfaces.nauvis.request_to_generate_chunks({x=520, y=100}, 2) game.surfaces.nauvis.force_generate_chunk_requests()")
        game.call("clear_area", 500, 90, 540, 120)
        game.run("game.surfaces.nauvis.set_tiles{{name='concrete',position={x=510,y=100}},{name='concrete',position={x=511,y=100}},"
                 "{name='concrete',position={x=510,y=101}},{name='concrete',position={x=511,y=101}}}")
        game.call("place", "transport-belt", 510.5, 100.5, 0)
        tiled = game.call("create_design", "Tiled floor", 505, 95, 520, 110)["id"]
        counts = game.call("tile_counts", tiled)
        t.check("tiles placed on the ground are captured into a design and its blueprint",
                counts["stored"] == 4 and counts["carried"] == 4, counts)
        game.call("lab_open_player", tiled)
        tile_back = game.rcon.command("/c __living-blueprints__ local s = game.surfaces['living-blueprints-lab'] local o = storage.lb.lab.slots['%s'] "
                             "local n = 0 for _, tile in pairs(s.find_tiles_filtered{area={{o.x-5,o.y-5},{o.x+30,o.y+30}}}) do "
                             "if tile.name == 'concrete' then n = n + 1 end end rcon.print(n)" % tiled).strip()
        t.check("the design's tiles are there as real tiles in the editing area", tile_back == "4", repr(tile_back))
        t.check("opening a design with tiles shows no changes", game.call("lab_meta", None, None, None)["changes"] is False)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # A plain blueprint pasted in the editing area nests: it becomes a design inside the open one.
        game.call("lab_open_player", parent)
        origin = game.call("lab_origin", parent)
        game.rcon.command('/c local p = game.players[1] p.clear_cursor() p.cursor_stack.set_stack{name="blueprint"} '
                     'p.cursor_stack.set_blueprint_entities{{entity_number=1,name="transport-belt",position={x=0.5,y=0.5}},'
                     '{entity_number=2,name="transport-belt",position={x=1.5,y=0.5}},'
                     '{entity_number=3,name="inserter",position={x=3.5,y=0.5}}} '
                     '')
        game.call("place_from_cursor", origin["x"] + 40.5, origin["y"] + 40.5, 0)
        t.wait_until(lambda: sum(1 for e in game.call("lab_entities", parent)
                                 if e["ghost"] and e["x"] > origin["x"] + 38) == 3, 6)
        lab_now = game.call("lab_entities", parent)
        t.check("the pasted plain blueprint stands as real buildings, the parts of the design it becomes",
                sum(1 for e in lab_now if not e["ghost"] and e["x"] > origin["x"] + 38) == 3
                and not any(e["ghost"] and e["x"] > origin["x"] + 38 for e in lab_now), lab_now)
        game.call("lab_commit_player")
        links_after = game.call("links", parent)["links"]
        t.check("a plain blueprint pasted in the editing area becomes a child design", len(links_after) == 2, links_after)
        own_after = game.call("definition", parent)["elements"]
        t.check("the pasted blueprint's parts are not the parent's own elements", len(own_after) == 1, own_after)

        # Undoing a paste that became a blueprint inside takes it away again, with its parts (the game's own undo cannot: the pasted parts were
        # made the blueprint inside's own). The game's undo cannot be pressed from a script: its newest step is handed to the mod as undone.
        game.call("lab_open_player", parent)
        before_pending = len(game.call("pending_link_ids"))
        game.rcon.command('/c local p = game.players[1] p.clear_cursor() p.cursor_stack.set_stack{name="blueprint"} '
                     'p.cursor_stack.set_blueprint_entities{{entity_number=1,name="transport-belt",position={x=0.5,y=0.5}},'
                     '{entity_number=2,name="transport-belt",position={x=1.5,y=0.5}},'
                     '{entity_number=3,name="inserter",position={x=3.5,y=0.5}}} ')
        game.call("place_from_cursor", origin["x"] + 60.5, origin["y"] + 40.5, 0)
        t.wait_until(lambda: len(game.call("pending_link_ids")) == before_pending + 1, 6)
        undone = game.call("undo_top_as_undone")
        t.check("the paste's step in the undo queue knows the blueprint inside it became", undone.get("tagged") is True, undone)
        t.check("and undoing it takes the blueprint inside away again", undone.get("gone") == 1
                and len(game.call("pending_link_ids")) == before_pending, (undone, game.call("pending_link_ids")))
        game.run("game.players[1].clear_cursor()")
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # A blueprint that is not one of ours becomes a design when it is placed, with a placement of its own.
        before = len(game.call("instances"))
        # (as for a player who never had one linked: the game the suites share may have shown it already)
        game.rcon.command("/sc __living-blueprints__ storage.lb.adopt_explained = nil")
        game.call("clear_area", 600, 0, 660, 40)
        game.rcon.command('/c local p = game.players[1] p.clear_cursor() p.cursor_stack.set_stack{name="blueprint"} '
                     'p.cursor_stack.set_blueprint_entities{{entity_number=1,name="transport-belt",position={x=0.5,y=0.5}},'
                     '{entity_number=2,name="transport-belt",position={x=1.5,y=0.5}},'
                     '{entity_number=3,name="inserter",position={x=3.5,y=0.5}}} '
                     '')
        game.call("place_from_cursor", 620.5, 10.5, 0)
        t.wait_until(lambda: len(game.call("instances")) == before + 1, 6)
        made = game.call("instances")
        t.check("a plain blueprint becomes a tracked design when it is placed", len(made) == before + 1, made)
        # The first time, a window says what linking means, with a way to stop it.
        explained = t.wait_until(lambda: game.run("rcon.print(tostring(game.players[1].gui.screen['lb-adopt-explain'] ~= nil))").strip() == "true", 6)
        t.check("the first linked plain blueprint is explained in a window", explained)
        game.call("gui_click", "lb-adopt-ok")
        t.check("Got it closes it and keeps linking",
                game.run("rcon.print(tostring(game.players[1].gui.screen['lb-adopt-explain'] == nil) .. ' ' .. "
                         "tostring(game.players[1].mod_settings['lb-adopt-blueprints'].value))").strip() == "true true")
        # (shown again by hand, to try the other button)
        game.run("__living-blueprints__ storage.lb.adopt_explain = { [1] = 'Test' } rcon.print('ok')")
        t.wait_until(lambda: game.run("rcon.print(tostring(game.players[1].gui.screen['lb-adopt-explain'] ~= nil))").strip() == "true", 6)
        game.call("gui_click", "lb-adopt-off")
        t.check("Stop linking turns the player's setting off",
                game.run("rcon.print(tostring(game.players[1].mod_settings['lb-adopt-blueprints'].value))").strip() == "false")
        # (put back from the mod's own side: only the mod that owns a setting may change it, a console command's change does nothing)
        game.rcon.command("/sc __living-blueprints__ game.players[1].mod_settings['lb-adopt-blueprints'] = { value = true }")
        t.check("and the setting can be turned back on", game.run("rcon.print(tostring(game.players[1].mod_settings['lb-adopt-blueprints'].value))").strip() == "true")

        # The help: the "?" of the main window opens its page; every page opens, with its pictures; Escape closes it.
        def help_state():
            return game.run("local f = game.players[1].gui.screen['lb-help'] rcon.print(f and f.tags.page or '-')").strip()
        game.call("gui_click", "lb-toggle")
        has_help = game.run("local function find(e) if e.name == 'lb-help-open' then return e.tags.page end "
                            "for _, c in pairs(e.children) do local r = find(c) if r then return r end end end "
                            "rcon.print(find(game.players[1].gui.screen['lb-frame']) or '-')").strip()
        t.check("the main window has a ? that opens the help at the overview", has_help == "living-blueprints", has_help)
        game.call("gui_click", "lb-help-open", {"page": has_help})
        t.check("the help window opens at that page", help_state() == "living-blueprints", help_state())
        shown = []
        for page in ("designs", "library", "editor", "testparts", "rates", "placements", "parameters", "production", "settings"):
            game.call("gui_click", "lb-help-page-" + page, {"page": page})
            shown.append(help_state())
        t.check("every page of the help can be shown", shown == ["designs", "library", "editor", "testparts", "rates", "placements", "parameters",
                                                                  "production", "settings"], shown)
        game.run("game.players[1].gui.screen['lb-help'].destroy()")
        game.call("gui_click", "lb-help-open", {"page": "placements"})
        pictures = game.run("local n = 0 local function walk(e) if e.type == 'sprite' then n = n + 1 end for _, c in pairs(e.children) do walk(c) end end "
                            "walk(game.players[1].gui.screen['lb-help']) rcon.print(tostring(n))").strip()
        # (the placements on the map, a conflict on the map, and the visual merge)
        t.check("a page shows its pictures", pictures == "3", pictures)
        # The overview shows a live scene: a camera on the scenes' surface, where the copies are upgraded after a while.
        game.run("game.players[1].gui.screen['lb-help'].destroy()")
        game.call("gui_click", "lb-help-open", {"page": "living-blueprints"})
        camera = game.run("local function find(e) if e.type == 'camera' then return e end for _, c in pairs(e.children) do local r = find(c) if r then return r end end end "
                          "local c = find(game.players[1].gui.screen['lb-help']) rcon.print(c and game.surfaces[c.surface_index].name or '-')").strip()
        t.check("the overview shows a live scene", camera.startswith("lb-help-scenes"), camera)
        upgraded = t.wait_until(lambda: game.run("local s = game.surfaces['lb-help-scenes-3'] rcon.print(tostring(s and "
                                                 "#s.find_entities_filtered{name = 'assembling-machine-2'} or 0))").strip() == "4", 20, 0.3)
        t.check("and the scene plays: the copies are upgraded", upgraded)
        game.run("game.players[1].gui.screen['lb-help'].destroy()")
        game.call("gui_click", "lb-toggle")
        game.rcon.command('/c local p = game.players[1] p.clear_cursor() p.cursor_stack.set_stack{name="blueprint"} '
                     'p.cursor_stack.set_blueprint_entities{{entity_number=1,name="transport-belt",position={x=0.5,y=0.5}}} '
                     '')
        game.call("place_from_cursor", 640.5, 10.5, 0)
        game.wait_ticks(90)
        t.check("a single building is not turned into a design", len(game.call("instances")) == before + 1)

        # Copy and paste (a temporary blueprint in the hand) is never turned into a design.
        before_copy = len(game.call("instances"))
        game.call("clear_area", 500, 0, 560, 40)
        game.rcon.command('/c local p = game.players[1] p.clear_cursor() p.cursor_stack.set_stack{name="blueprint"} '
                     'p.cursor_stack.set_blueprint_entities{{entity_number=1,name="transport-belt",position={x=0.5,y=0.5}},'
                     '{entity_number=2,name="transport-belt",position={x=1.5,y=0.5}},'
                     '{entity_number=3,name="inserter",position={x=3.5,y=0.5}}} p.cursor_stack_temporary = true')
        game.call("place_from_cursor", 520.5, 10.5, 0)
        game.wait_ticks(90)
        t.check("a copy and paste of several buildings does not become a design",
                len(game.call("instances")) == before_copy, game.call("instances"))
        game.run("game.players[1].clear_cursor()")

        # In the editing area a pasted copy is built for real and is not added as a child design.
        game.call("lab_open_player", parent)
        origin = game.call("lab_origin", parent)
        links_before = len(game.call("links", parent)["links"])
        game.rcon.command('/c local p = game.players[1] p.clear_cursor() p.cursor_stack.set_stack{name="blueprint"} '
                     'p.cursor_stack.set_blueprint_entities{{entity_number=1,name="transport-belt",position={x=0.5,y=0.5}},'
                     '{entity_number=2,name="transport-belt",position={x=1.5,y=0.5}}} p.cursor_stack_temporary = true')
        game.call("place_from_cursor", origin["x"] + 55.5, origin["y"] + 55.5, 0)
        t.wait_until(lambda: len([e for e in game.call("lab_entities", parent) if e["x"] > origin["x"] + 53]) == 2, 6)
        pasted = [e for e in game.call("lab_entities", parent) if e["x"] > origin["x"] + 53]
        t.check("a copy pasted in the editing area is built for real", len(pasted) == 2 and not any(e["ghost"] for e in pasted), pasted)
        game.call("lab_commit_player")
        t.check("a copy pasted in the editing area is not added as a child design",
                len(game.call("links", parent)["links"]) == links_before, game.call("links", parent)["links"])
        game.run("game.players[1].clear_cursor()")

        # The editing area holds real buildings, including parts that normally need ore or water.
        game.call("lab_open_player", parent)
        lab_all = game.call("lab_entities", parent)
        t.check("the design's own parts and a linked child's parts all stand there as real buildings",
                any(e["name"] == "transport-belt" and not e["ghost"] for e in lab_all)
                and any(e["name"] == "assembling-machine-1" and not e["ghost"] for e in lab_all), lab_all)
        origin = game.call("lab_origin", parent)
        bx, by = origin["x"] + 60.5, origin["y"] + 60.5
        game.rcon.command('/c local p = game.players[1] p.clear_cursor() p.cursor_stack.set_stack{name="blueprint"} '
                     'p.cursor_stack.set_blueprint_entities{{entity_number=1,name="electric-mining-drill",position={x=0,y=0}},'
                     '{entity_number=2,name="assembling-machine-1",position={x=6,y=0},recipe="iron-gear-wheel"}} '
                     # A copy (Ctrl+C, Ctrl+V), not a blueprint item: its parts are built as they are.
                     'p.cursor_stack_temporary = true '
                     f'p.build_from_cursor{{position={{x={bx},y={by}}}}}')
        t.wait_until(lambda: any(e["name"] == "assembling-machine-1" and not e["ghost"] and e["x"] > 50
                                 for e in game.call("lab_entities", parent)), 4)
        placed = {e["name"]: e for e in game.call("lab_entities", parent)}
        t.check("a pasted blueprint's machine is built for real, not left as a ghost",
                "assembling-machine-1" in placed and any(not e["ghost"] and e["name"] == "assembling-machine-1" and e["x"] > 50
                                                          for e in game.call("lab_entities", parent)), placed)
        # (the drills of a blueprint are made after the game has placed its other parts, a few ticks later)
        t.wait_until(lambda: any(e["name"] == "electric-mining-drill" and not e["ghost"] for e in game.call("lab_entities", parent)), 6)
        t.check("a mining drill from a blueprint is built without ore under it",
                any(e["name"] == "electric-mining-drill" and not e["ghost"] for e in game.call("lab_entities", parent)),
                game.call("lab_entities", parent))
        # (the game builds it itself now, the floor taking the place of water: see data-final-fixes.lua, lb_floor)
        # (held in the editing area it becomes a ghost of a copy that draws no marks of where it can go, built as the real pump: lab.pump_hand)
        game.rcon.command('/c local p = game.players[1] p.clear_cursor() p.cursor_stack.set_stack{name="offshore-pump",count=1}')
        t.wait_until(lambda: game.run('local g = game.players[1].cursor_ghost rcon.print(tostring(g and g.name.name))').strip()
                     == "lb-nogrid-offshore-pump", 4)
        t.check("an offshore pump in the hand in the editing area is the copy that draws no marks of where it can go",
                game.run('local g = game.players[1].cursor_ghost rcon.print(tostring(g and g.name.name))').strip() == "lb-nogrid-offshore-pump")
        game.rcon.command(f'/c game.players[1].build_from_cursor{{position={{x={bx + 20},y={by}}}}}')
        t.wait_until(lambda: any(e["name"] == "offshore-pump" and not e["ghost"] for e in game.call("lab_entities", parent)), 4)
        t.check("an offshore pump from the hand is built without water",
                any(e["name"] == "offshore-pump" and not e["ghost"] for e in game.call("lab_entities", parent)),
                game.call("lab_entities", parent))
        # What the game only lets be built on a space platform is built in the editing area as well, wherever the player puts it.
        game.rcon.command('/c local p = game.players[1] p.clear_cursor() p.cursor_stack.set_stack{name="thruster",count=1}')
        game.call("pre_build", bx + 10, by + 40, 0)
        t.wait_until(lambda: any(e["name"] == "thruster" and not e["ghost"] for e in game.call("lab_entities", parent)), 4)
        t.check("a thruster, which the game builds only on a space platform, is built in the editing area",
                any(e["name"] == "thruster" and not e["ghost"] for e in game.call("lab_entities", parent)), game.call("lab_entities", parent))
        # A blueprint of drills with belts and poles between them: the drills are put where the game centred the blueprint, so they do not stand in
        # the way of the belts and poles (all of them are there, and all of them in the design made of it).
        game.rcon.command('/c local p = game.players[1] p.clear_cursor() p.cursor_stack.set_stack{name="blueprint"} '
                     'p.cursor_stack.set_blueprint_entities{'
                     '{entity_number=1,name="electric-mining-drill",position={x=1.5,y=1.5}},'
                     '{entity_number=2,name="electric-mining-drill",position={x=4.5,y=1.5}},'
                     '{entity_number=3,name="electric-mining-drill",position={x=1.5,y=5.5}},'
                     '{entity_number=4,name="electric-mining-drill",position={x=4.5,y=5.5}},'
                     '{entity_number=5,name="transport-belt",position={x=0.5,y=3.5}},'
                     '{entity_number=6,name="transport-belt",position={x=1.5,y=3.5}},'
                     '{entity_number=7,name="transport-belt",position={x=2.5,y=3.5}},'
                     '{entity_number=8,name="transport-belt",position={x=3.5,y=3.5}},'
                     '{entity_number=9,name="medium-electric-pole",position={x=0.5,y=7.5}},'
                     '{entity_number=10,name="medium-electric-pole",position={x=5.5,y=7.5}}}')
        game.call("paste_held", bx, by + 25)
        def around():
            counts = {}
            for e in game.call("lab_entities", parent):
                counts[e["name"]] = counts.get(e["name"], 0) + 1
            return counts
        t.wait_until(lambda: around().get("electric-mining-drill", 0) >= 5, 8)
        counts = around()
        t.check("a pasted blueprint of drills, belts and poles is all there", counts.get("electric-mining-drill", 0) >= 5
                and counts.get("medium-electric-pole", 0) >= 2 and counts.get("transport-belt", 0) >= 4, counts)
        # The blueprint of a design from another game (its tags name parts this game does not have) is a plain blueprint: its parts are built, not left
        # as ghosts waiting for a design that is not there.
        game.rcon.command('/c local p = game.players[1] p.clear_cursor() p.cursor_stack.set_stack{name="blueprint"} '
                     'p.cursor_stack.set_blueprint_entities{'
                     '{entity_number=1,name="transport-belt",position={x=0.5,y=0.5},tags={lb_def="gone",lb_el="e1",lb_total=3}},'
                     '{entity_number=2,name="transport-belt",position={x=1.5,y=0.5},tags={lb_def="gone",lb_el="e2",lb_total=3}},'
                     '{entity_number=3,name="inserter",position={x=2.5,y=0.5},tags={lb_def="gone",lb_el="e3",lb_total=3}}}')
        game.call("paste_held", bx + 40, by + 40)
        t.wait_until(lambda: any(e["name"] == "inserter" and not e["ghost"] and e["x"] > 90 for e in game.call("lab_entities", parent)), 6)
        t.check("a pasted blueprint with tags of a design this game does not have is built, not left as ghosts",
                any(e["name"] == "inserter" and not e["ghost"] and e["x"] > 90 for e in game.call("lab_entities", parent)),
                [e for e in game.call("lab_entities", parent) if e["x"] > 90])
        # A design of drills (three tiles wide) and belts and poles (one) is opened with every part where the design has it: the game centres a blueprint on
        # the boxes of its parts, which is not the middle of their positions.
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard") if game.call("lab_state")["open"] else None
        game.call("create_definition", "asym")
        for number, (name, x, y) in enumerate([("electric-mining-drill", 1.5, 1.5), ("electric-mining-drill", 4.5, 1.5),
                                               ("transport-belt", 0.5, 3.5), ("transport-belt", 1.5, 3.5), ("medium-electric-pole", 5.5, 7.5)]):
            game.call("edit_definition", "asym", {"op": "add", "element_id": "p%d" % number, "name": name, "x": x, "y": y, "direction": 0, "settings": {}})
        opened_asym = game.call("lab_open_player", "asym")
        t.wait_until(lambda: len(game.call("lab_entities", "asym")) >= 5, 8)
        game.call("lab_origin", "asym")
        standing = {(e["name"], round(e["x"], 1), round(e["y"], 1)) for e in game.call("lab_entities", "asym") if e["name"] != "iron-ore"}
        wanted = {(e["name"], round(e["x"], 1), round(e["y"], 1)) for e in game.call("definition", "asym")["elements"]}
        t.check("a design of drills, belts and poles opens with every part where the design has it", standing == wanted, [opened_asym, sorted(standing), sorted(wanted)])
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # Leaving the editing area gives nothing away: no items, and the cheat mode is back to what it was.
        def inventory_total():
            return int(game.run("local n = 0 for _, c in pairs(game.players[1].get_main_inventory().get_contents()) do "
                                "n = n + c.count end rcon.print(n)").strip())
        game.run("local p = game.players[1] p.clear_cursor() p.cheat_mode = false")
        items_before = inventory_total()
        game.call("lab_open_player", parent)
        origin = game.call("lab_origin", parent)
        game.run("local p = game.players[1] p.clear_cursor() p.cursor_stack.set_stack{name='transport-belt', count=1} "
                 f"p.build_from_cursor{{position={{x={origin['x'] + 50.5},y={origin['y'] + 50.5}}}}}")
        t.check("the editing area is always day",
                game.run("rcon.print(tostring(game.surfaces['living-blueprints-lab'].always_day))").strip() == "true")
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")
        t.wait_until(lambda: inventory_total() == items_before, 4)
        t.check("leaving the editing area gives no items",
                inventory_total() == items_before and game.run("local c = game.players[1].cursor_stack "
                "rcon.print(c.valid_for_read and c.name or 'empty')").strip() == "empty",
                (items_before, inventory_total()))
        t.check("leaving the editing area ends the free crafting it gave",
                game.run("rcon.print(tostring(game.players[1].cheat_mode))").strip() == "false")

        # A recipe changed in the design reaches the placements: a built machine changes in place, a ghost is redrawn.
        game.run("game.surfaces.nauvis.request_to_generate_chunks({x=710, y=20}, 4) "
                 "game.surfaces.nauvis.force_generate_chunk_requests()")
        game.call("clear_area", 660, 0, 760, 40)
        game.run("game.players[1].teleport({x=672, y=14})")
        game.call("place", "assembling-machine-1", 665.5, 5.5, 0, "iron-gear-wheel")
        game.call("place", "inserter", 662.5, 5.5, 4)
        recipe_design = game.call("create_design", "Recipe cell", 660, 0, 670, 10)["id"]
        game.call("clear_area", 660, 0, 760, 40)
        game.run("game.players[1].teleport({x=698, y=16})")
        game.run("local p = game.players[1] p.clear_cursor() p.get_main_inventory().clear()")
        game.call("give", recipe_design)
        game.call("place_from_cursor", 700, 20, 0)
        t.wait_until(lambda: len([i for i in game.call("instances") if i["definition"] == recipe_design]) >= 1, 6)
        game.run("game.players[1].teleport({x=728, y=16})")
        game.run("local p = game.players[1] p.clear_cursor() p.get_main_inventory().clear()")
        game.call("give", recipe_design)
        game.call("place_from_cursor", 730, 20, 0)
        t.wait_until(lambda: len([i for i in game.call("instances") if i["definition"] == recipe_design]) >= 2, 6)

        def machine_recipe(x1, x2):
            return game.run("local s = game.surfaces.nauvis for _, e in pairs(s.find_entities_filtered{area={{%d,0},{%d,40}}}) do "
                            "if e.name == 'assembling-machine-1' or (e.type == 'entity-ghost' and e.ghost_name == 'assembling-machine-1') then "
                            "local r = e.get_recipe() rcon.print(r and r.name or tostring(e.recipe)) return end end rcon.print('none')"
                            % (x1, x2)).strip()
        # The first placement is built for real; the second stays a plan.
        game.run("local s = game.surfaces.nauvis for _, e in pairs(s.find_entities_filtered{type='entity-ghost', area={{690,0},{715,40}}}) do e.revive() end")
        game.call("lab_open_player", recipe_design)
        game.run("local s = game.surfaces['living-blueprints-lab'] for _, e in pairs(s.find_entities_filtered{name='assembling-machine-1'}) do "
                 "e.set_recipe('copper-cable') end")
        game.call("lab_commit_player")
        t.wait_until(lambda: machine_recipe(690, 715) == "copper-cable", 8)
        t.check("a recipe changed in the design reaches a built machine, in place",
                machine_recipe(690, 715) == "copper-cable", machine_recipe(690, 715))
        t.check("a recipe changed in the design reaches a placement that is still a plan",
                machine_recipe(715, 750) == "copper-cable", machine_recipe(715, 750))

        # A part turned in the design is turned in place in the world, nothing is rebuilt.
        def world_entities(name, **extra):
            flags = "".join(f", {k}={str(v).lower()}" for k, v in extra.items())
            return int(game.run("rcon.print(#game.surfaces.nauvis.find_entities_filtered{name='%s', area={{690,0},{715,40}}%s})" % (name, flags)).strip())
        game.call("lab_open_player", recipe_design)
        game.run("local s = game.surfaces['living-blueprints-lab'] for _, e in pairs(s.find_entities_filtered{name='inserter'}) do "
                 "e.direction = defines.direction.west end")
        game.call("lab_commit_player")
        t.wait_until(lambda: game.run("local e = game.surfaces.nauvis.find_entities_filtered{name='inserter', "
                                      "area={{690,0},{715,40}}}[1] rcon.print(e and e.direction or -1)").strip() == "12", 8)
        turned = game.run("local e = game.surfaces.nauvis.find_entities_filtered{name='inserter', area={{690,0},{715,40}}}[1] "
                          "rcon.print(e and e.direction or -1)").strip()
        t.check("a part turned in the design is turned in place in the world", turned == "12", turned)

        # A replacement that is called off: the design goes back to what stands there, and the removal is cancelled.
        def swap_machine(new_name, recipe=None):
            game.call("lab_open_player", recipe_design)
            game.rcon.command("/c __living-blueprints__ local s = game.surfaces['living-blueprints-lab'] "
                         "for _, e in pairs(s.find_entities_filtered{name={'assembling-machine-1','assembling-machine-2'}}) do e.destroy() end")
            game.call("lab_place", recipe_design, new_name, 5.5, 5.5, 0, recipe)
            game.call("lab_commit_player")
            game.wait_ticks(150)
        swap_machine("assembling-machine-2")
        # (a better building of the same kind and size: upgraded in place with what is in it, as the game's upgrade planner does, not taken down)
        upgrading = int(game.run("local n = 0 for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{name='assembling-machine-1', "
                                 "area={{690,0},{715,40}}}) do if e.to_be_upgraded() then n = n + 1 end end rcon.print(n)").strip())
        t.check("replacing a built part with a better one of its kind orders it upgraded in place, not taken down",
                upgrading == 1 and world_entities("assembling-machine-1", to_be_deconstructed=True) == 0, upgrading)
        plans = int(game.run("rcon.print(#game.surfaces.nauvis.find_entities_filtered{type='entity-ghost', ghost_name='assembling-machine-2', "
                             "area={{690,0},{715,40}}})").strip())
        t.check("and no plan is put over it", plans == 0, plans)
        swap_machine("assembling-machine-1", "copper-cable")
        still = int(game.run("local n = 0 for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{name='assembling-machine-1', "
                             "area={{690,0},{715,40}}}) do if e.to_be_upgraded() then n = n + 1 end end rcon.print(n)").strip())
        t.check("putting the design back calls the waiting upgrade off", still == 0 and world_entities("assembling-machine-1") >= 1, still)
        # Once the old part is gone, its replacement comes as a ghost, not as a finished building.
        swap_machine("assembling-machine-2")
        game.run("for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{name='assembling-machine-1', area={{690,0},{715,40}}}) do e.destroy() end")
        t.wait_until(lambda: int(game.run("rcon.print(#game.surfaces.nauvis.find_entities_filtered{type='entity-ghost', "
                                          "ghost_name='assembling-machine-2', area={{690,0},{715,40}}})").strip()) >= 1, 8)
        ghosts = int(game.run("rcon.print(#game.surfaces.nauvis.find_entities_filtered{type='entity-ghost', ghost_name='assembling-machine-2', area={{690,0},{715,40}}})").strip())
        t.check("the replacement of a removed part is a ghost to build", ghosts >= 1 and world_entities("assembling-machine-2") == 0,
                (ghosts, world_entities("assembling-machine-2")))

        # An upgrade the robots carry out ends the wait: the placement's box goes green again at once (the wait was let go of with nothing left to
        # do, and the map was not drawn again: the box stayed amber).
        game.run("for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{type='entity-ghost', area={{690,0},{715,40}}}) do "
                 "g.revive({raise_revive = true}) end")
        game.wait_ticks(120)
        swap_machine("assembling-machine-3", "copper-cable")
        upgrading = int(game.run("local n = 0 for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{name='assembling-machine-2', "
                                 "area={{690,0},{715,40}}}) do if e.to_be_upgraded() then n = n + 1 end end rcon.print(n)").strip())
        placed = next(i for i in game.call("instances") if i["definition"] == recipe_design and 690 <= i["anchor"]["x"] <= 715)

        def box_green():
            tile = game.call("map_outlines", placed["id"])["tile"]
            return any(b.get("green") for b in game.call("map_outlines", placed["id"])["boxes"]
                       if tile and abs(b["left"] - tile["left"]) < 0.6 and abs(b["top"] - tile["top"]) < 0.6)
        amber = t.wait_until(lambda: not box_green(), 6)
        game.run("for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{name='assembling-machine-2', area={{690,0},{715,40}}}) do "
                 "if e.to_be_upgraded() then e.apply_upgrade() end end")
        t.check("an upgrade carried out ends the wait: the placement's box goes from amber to green",
                upgrading == 1 and amber and t.wait_until(box_green, 6) and world_entities("assembling-machine-3") == 1,
                (upgrading, amber, box_green(), world_entities("assembling-machine-3")))

        # Copying one part of a design does not make a placement; copying all of it does.
        before = len([i for i in game.call("instances") if i["definition"] == recipe_design])
        game.run("game.surfaces.nauvis.request_to_generate_chunks({x=760, y=20}, 2) "
                 "game.surfaces.nauvis.force_generate_chunk_requests()")
        game.call("clear_area", 750, 0, 790, 40)
        game.run("game.players[1].teleport({x=758, y=16})")
        game.run("local p = game.players[1] p.clear_cursor() p.get_main_inventory().clear() "
                 "p.cursor_stack.set_stack{name='blueprint'} p.cursor_stack.set_blueprint_entities{{entity_number=1, "
                 f"name='inserter', position={{x=0.5,y=0.5}}, tags={{lb_def='{recipe_design}', lb_el='e1', lb_total=2}}}}}}")
        game.call("place_from_cursor", 760, 20, 0)
        game.wait_ticks(90)
        t.check("copying one part of a design does not make a placement",
                len([i for i in game.call("instances") if i["definition"] == recipe_design]) == before)
        game.run("local p = game.players[1] p.clear_cursor() p.get_main_inventory().clear()")
        game.call("give", recipe_design)
        game.call("place_from_cursor", 775, 20, 0)
        t.wait_until(lambda: len([i for i in game.call("instances") if i["definition"] == recipe_design]) == before + 1, 6)
        t.check("copying the whole design makes a placement",
                len([i for i in game.call("instances") if i["definition"] == recipe_design]) == before + 1)

        # Leaving the editing area without having changed anything asks nothing.
        game.call("lab_open_player", parent)
        game.call("gui_click", "lb-discard")
        t.check("discarding an unchanged design needs no confirmation", game.call("lab_state")["open"] is False)
        game.call("lab_open_player", parent)
        origin = game.call("lab_origin", parent)
        game.run("local p = game.players[1] p.clear_cursor() p.cursor_stack.set_stack{name='transport-belt', count=1} "
                 f"p.build_from_cursor{{position={{x={origin['x'] + 70.5},y={origin['y'] + 70.5}}}}}")
        game.wait_ticks(30)
        game.call("gui_click", "lb-discard")
        t.check("discarding a changed design still asks first", game.call("lab_state")["open"] == parent)
        game.call("gui_click", "lb-do-discard")

        # A change in the world is noticed without pressing Recheck: the placement next to it is checked again.
        game.call("clear_area", 700, 0, 760, 30)
        tracked = game.call("track", parent, 710, 0, 0)["instance"]

        def checked_tick():
            return int(game.rcon.command(f"/c __living-blueprints__ rcon.print(storage.lb.instances[{tracked}].checked_tick or 0)").strip())
        before_tick = checked_tick()
        part = game.call("definition", parent)["elements"][0]
        # (on the tile of one of its parts: what is built beside its parts is no conflict with it, and does not make it be checked)
        game.call("place", "wooden-chest", 710 + part["x"], part["y"], 0)
        t.wait_until(lambda: checked_tick() > before_tick, 8)
        t.check("a building placed next to a placement makes it be checked again", checked_tick() > before_tick,
                (before_tick, checked_tick()))
        # The periodic sweep may check a placement by itself at any moment, so a far building must leave it
        # alone at least once in a few tries; a bug would check it every time.
        left_alone = False
        for attempt in range(3):
            before_tick = checked_tick()
            game.call("place", "wooden-chest", 600.5 + attempt * 2, 5.5, 0)
            game.wait_ticks(90)
            if checked_tick() == before_tick:
                left_alone = True
                break
        t.check("a building far from any placement does not", left_alone)

        # Renaming changes what players see, not the internal id.
        game.call("rename", child, "Gear machine v2")
        t.check("rename changes the displayed name", game.call("links", child)["name"] == "Gear machine v2")

        # Placements: track, then stop tracking from the panel (acting at once, taken back by Ctrl+Z, is the default).
        game.call("set_player_setting", "lb-confirm-untrack", False)
        instance = game.call("track", parent, 340, 0, 0)["instance"]
        game.call("gui_click", "lb-detach", {"instance": instance})
        t.check("stop tracking removes the placement from the list, at once",
                all(i["id"] != instance for i in game.call("instances")))
        # It is also in the game's undo queue (a marker, taken back by Ctrl+Z): its tag says what to take back, and taking back brings the placement.
        queued = game.call("undo_queue_state")
        t.check("stopping to track puts an item in the game's undo queue", queued.get("count", 0) >= 1 and queued.get("tag"), queued)
        game.call("undo_queue_apply")
        t.check("what Ctrl+Z does with that item brings the placement back", any(i["id"] == instance for i in game.call("instances")))
        game.call("gui_click", "lb-detach", {"instance": instance})

        # Map buttons: drawn next to each placement; a click on one finds its action.
        game.call("track", parent, 340, 0, 0)
        game.run("game.players[1].set_controller{type=defines.controllers.remote, position={x=345,y=5}}")
        t.wait_until(lambda: "x" in game.call("map_button", "lb-open-def"), 4)
        game.wait_ticks(60)  # the click counts as a press only once the game has switched to the map view
        edit_button = game.call("map_button", "lb-open-def")
        stop_button = game.call("map_button", "lb-detach")
        t.check("each placement has Edit and Stop tracking buttons in the map", "x" in edit_button and "x" in stop_button,
                (edit_button, stop_button))
        miss = game.call("map_click", edit_button["x"] + 500, edit_button["y"])
        t.check("a click away from the buttons does nothing", miss["hit"] is False and miss["pressed"] is False, miss)
        tracked = len(game.call("instances"))
        game.call("clear_hand")
        stop_hit = game.call("map_click", stop_button["x"], stop_button["y"])
        queued = game.call("undo_queue_state")
        t.check("a click on Stop tracking untracks at once, with no bar of its own: the game's undo (Ctrl+Z) takes it back",
                stop_hit["action"] == "lb-detach" and stop_hit["hit"] is True
                and game.run("rcon.print(game.players[1].gui.top['lb-undo-bar'] and 1 or 0)").strip() == "0"
                and queued.get("tag") is not None
                and len(game.call("instances")) == tracked - 1, (stop_hit, queued, tracked, len(game.call("instances"))))
        applied = game.call("undo_queue_apply")
        # (waited for: it failed once beside other test games, with nothing said of why; the detail says what was undone)
        t.wait_until(lambda: len(game.call("instances")) == tracked, 5)
        t.check("Ctrl+Z brings the placement back", len(game.call("instances")) == tracked,
                (applied, tracked, len(game.call("instances")), game.call("undo_queue_state")))
        game.run("game.players[1].set_controller{type=defines.controllers.character, "
                 "character=game.players[1].character}")
        t.wait_until(lambda: "x" in game.call("map_button", "lb-open-def"), 4)
        # The buttons are also in the normal game view; a click with something in the hand is a build, not a press.
        game.run("local p = game.players[1] p.clear_cursor() p.clear_cursor()")  # (a tool put away gives back what was held; twice empties the hand)
        edit_button = game.call("map_button", "lb-open-def")
        game_hit = game.call("map_click", edit_button["x"], edit_button["y"])
        t.check("the buttons also work in the normal game view with an empty hand",
                game_hit["hit"] is True and game_hit["pressed"] is True, game_hit)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")
        game.run("local c = game.players[1].gui.screen['lb-confirm'] if c then c.destroy() end")
        game.run("local p = game.players[1] p.cursor_stack.set_stack{name='iron-plate', count=1}")
        # Zoomed far out the game itself shows the map, where the buttons also work with something in the hand.
        game.run("game.players[1].zoom = 1")
        # (the client leaves the map when it has the new zoom: on a busy computer, with other test games beside it, ten ticks were not
        # always enough, the click was still a map click and pressed the button, and the editor it opened spoiled the steps after it)
        t.wait_until(lambda: game.run("rcon.print(tostring(game.players[1].render_mode == defines.render_mode.game))").strip() == "true", 5)
        held_hit = game.call("map_click", edit_button["x"], edit_button["y"])
        t.check("a click with an item in the hand is not a button press", held_hit["pressed"] is False, held_hit)
        game.run("game.players[1].clear_cursor()")

        # A blueprint kept from before the design grew (as in the blueprint library) is still a whole copy.
        game.call("clear_area", 540, 0, 600, 30)
        game.call("place", "transport-belt", 545.5, 4.5, 0)
        game.call("capture", "older", 540, 0, 560, 10)
        game.call("clear_area", 540, 0, 600, 30)
        # (and a blueprint of another design, renamed by the player: it is not written again when "older" changes. Every blueprint of every
        # design in every library was, at each save, and in a game of two the other player's game stood still a moment)
        game.call("place", "inserter", 545.5, 4.5, 0)
        game.call("capture", "untouched", 540, 0, 560, 10)
        game.call("clear_area", 540, 0, 600, 30)
        game.run("local p = game.players[1] p.clear_cursor() p.get_main_inventory().clear()")
        # (once its own blueprints are brought up to date after the capture, which would rightly write the label again)
        t.wait_until(lambda: game.run("__living-blueprints__ rcon.print(tostring(storage.lb.blueprints_dirty == nil))").strip() == "true", 6)
        game.call("give", "untouched")
        game.run("local p = game.players[1] p.cursor_stack.label = 'mine' p.get_main_inventory().insert(p.cursor_stack) p.clear_cursor()")
        game.call("give", "older")
        game.call("edit_definition", "older", {"op": "add", "element_id": "extra", "name": "transport-belt",
                                               "x": 3.5, "y": 0.5, "direction": 0, "settings": {}})
        # A blueprint the player already holds follows the design when it changes.
        t.wait_until(lambda: game.run("local c = game.players[1].cursor_stack rcon.print(c.valid_for_read and "
                                      "c.is_blueprint_setup() and #c.get_blueprint_entities() or -1)").strip() == "2", 6)
        held_parts = game.run("local c = game.players[1].cursor_stack "
                              "rcon.print(c.valid_for_read and c.is_blueprint_setup() and #c.get_blueprint_entities() or -1)").strip()
        t.check("a blueprint already in the hand is updated when its design changes", held_parts == "2", held_parts)
        other_label = game.run("local inv = game.players[1].get_main_inventory() local found = '-' for i = 1, #inv do local s = inv[i] "
                               "if s.valid_for_read and s.is_blueprint then found = tostring(s.label) end end rcon.print(found)").strip()
        t.check("a blueprint of another design is not written again", other_label == "mine", other_label)
        game.run("game.surfaces.nauvis.request_to_generate_chunks({x=450, y=30}, 2) "
                 "game.surfaces.nauvis.force_generate_chunk_requests() game.players[1].teleport({x=448, y=34})")
        game.call("clear_area", 430, 15, 480, 50)
        game.call("place_from_cursor", 450, 30, 0)
        t.wait_until(lambda: any(i["definition"] == "older" for i in game.call("instances")), 6)
        t.check("a blueprint saved before the design grew still places a tracked copy",
                any(i["definition"] == "older" for i in game.call("instances")), game.call("instances"))
        # Alt-select over buildings makes a design and opens it in the editor at once, without asking for a name.
        game.call("clear_area", 800, 0, 830, 20)
        game.call("place", "transport-belt", 805.5, 5.5, 0)
        game.call("place", "inserter", 807.5, 5.5, 4)
        tool_state = game.call("tool", "alt", 800, 0, 830, 20)
        # (at once when the ground of the next editing area was laid ahead, else in a few ticks while the game generates it)
        opened = t.wait_until(lambda: game.call("lab_state")["open"], 30)
        t.check("alt-selecting an area with buildings opens the editor, asking nothing", bool(opened), tool_state)
        ahead = t.wait_until(lambda: game.call("lab_next_slot_ready")["ready"], 60)
        t.check("meanwhile the ground of the next editing area is laid ahead, so the next new blueprint opens at once", bool(ahead))
        state = game.call("lab_state")
        t.check("the new design is named Design N and is the one being edited",
                bool(state["open"]) and game.call("links", state["open"])["name"].startswith("Blueprint "), state)

        # The upgrade planner inside the editor replaces the part at once, in place.
        origin = game.call("lab_origin", state["open"])
        spot = f"{{x={origin['x'] + 20.5}, y={origin['y'] + 20.5}}}"
        game.run("local s = game.surfaces['living-blueprints-lab'] local f = game.players[1].force "
                 f"local e = s.create_entity{{name='inserter', position={spot}, force=f}} "
                 "e.order_upgrade{force = f, target = 'fast-inserter', player = game.players[1]}")
        def lab_count(name):
            return int(game.run("rcon.print(#game.surfaces['living-blueprints-lab'].find_entities_filtered{name='%s', "
                                "position=%s, radius=1})" % (name, spot)).strip())
        t.wait_until(lambda: lab_count("fast-inserter") == 1, 6)
        t.check("an upgrade ordered in the editor is carried out at once",
                lab_count("fast-inserter") == 1 and lab_count("inserter") == 0, (lab_count("fast-inserter"), lab_count("inserter")))

        # An infinity chest offers its contents next to its window.
        chest = f"{{x={origin['x'] + 24.5}, y={origin['y'] + 20.5}}}"
        game.run("local s = game.surfaces['living-blueprints-lab'] "
                 f"game.players[1].opened = s.create_entity{{name='infinity-chest', position={chest}, force=game.players[1].force}}")
        t.wait_until(lambda: game.run("rcon.print((game.players[1].gui.relative['lb-infinity-a'] or "
                                      "game.players[1].gui.relative['lb-infinity-b']) and 1 or 0)").strip() == "1", 4)
        t.check("an infinity chest's window has a contents panel next to it",
                game.run("rcon.print((game.players[1].gui.relative['lb-infinity-a'] or "
                         "game.players[1].gui.relative['lb-infinity-b']) and 1 or 0)").strip() == "1")

        # Its contents are chosen in the panel: one item, always a full stack, and a switch turns it into a sink.
        game.call("infinity_set", 1, "iron-plate", False)
        filters = game.run("local c = game.players[1].opened rcon.print(serpent.line(c.infinity_container_filters))").strip()
        t.check("an item picked in the panel is provided as a full stack",
                "iron-plate" in filters and "100" in filters and "exactly" in filters, filters)
        game.call("infinity_set", 1, "iron-plate", True)
        filters = game.run("local c = game.players[1].opened rcon.print(serpent.line(c.infinity_container_filters))").strip()
        t.check("the switch makes the chest take in any amount", "at-most" in filters, filters)

        # Loaders are test parts: they stay with the design but are not part of it.
        loader = f"{{x={origin['x'] + 27.5}, y={origin['y'] + 20.5}}}"
        game.run("local s = game.surfaces['living-blueprints-lab'] "
                 f"local e = s.create_entity{{name='loader', position={loader}, force=game.players[1].force, type='output', "
                 "direction=defines.direction.east}")
        game.call("lab_commit_player")
        game.call("lab_open_player", state["open"])
        kept = game.run("local l = game.surfaces['living-blueprints-lab'].find_entities_filtered{name='loader'}[1] "
                        "rcon.print(l and l.loader_type or 'none')").strip()
        t.check("a loader placed in the editing area is kept with the design, as an output loader", kept == "output", kept)
        bonus = game.run("rcon.print(tostring(game.forces['lb-editor'].belt_stack_size_bonus))").strip()
        in_game = game.run("rcon.print(tostring(game.forces.player.belt_stack_size_bonus))").strip()
        # (as high as the game has researched, unless set in the research window: not the most there is)
        settings = game.call("research_snapshot").get("settings") or {}
        wanted = str(settings["belt_stack"]) if isinstance(settings, dict) and "belt_stack" in settings else in_game
        t.check("the editor force stacks items on belts as the game has researched", bonus == wanted, (bonus, in_game, settings))
        names = [e["name"] for e in game.call("definition", state["open"])["elements"]]
        t.check("the loader is not one of the design's parts", "loader" not in names, names)

        # Snap to grid: the options are there but greyed out until it is switched on.
        find_snap = ("local function find(e, n) if e.name == n then return e end for _, c in pairs(e.children) do "
                     "local r = find(c, n) if r then return r end end end ")
        game.call("rebuild_banner")
        snap_field = game.run(find_snap + "local f = find(game.players[1].gui.screen['lb-banner'], 'lb-meta-snap-x') "
                              "rcon.print(f and tostring(f.enabled) or 'missing')").strip()
        t.check("the snap to grid options are shown greyed out while it is off", snap_field == "false", snap_field)
        # No map tags: the names are drawn with the boxes, so they scale with the zoom.
        tags = game.run("rcon.print(#game.forces.player.find_chart_tags(game.surfaces.nauvis))").strip()
        t.check("the map has no chart tags for placements", tags == "0", tags)

    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
