"""GUI test through a real joined player.

Starts the headless server and a windowed client that joins it, sets up a tracked cell
with a conflict, and drives the player's interface through the remote test hooks:
toggle the frame, resolve with "Keep local", resolve with "Use master" while blocked,
then again after the blocker is removed, and close the frame.

Usage: python tools/tests/gui_test.py [--keep]
  --keep  leave the server and window running afterwards so the result can be looked at.
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import os
import sys

import integration_test as t
import player_test as pt

ANCHOR = (24.0, 24.0)
CONFLICT_POS = (31.5, 22.5)
SECOND_POS = (33.5, 26.5)  # local (12.5, 4.5) from the anchor at (21, 22)


def setup(game: "t.Game") -> None:
    game.call("ensure_character")
    game.run("game.players[1].teleport({x=20, y=20})")
    game.call("clear_area", 0, 0, 40, 40)
    game.call("place", "transport-belt", 4.5, 4.5, 0)
    game.call("place", "inserter", 6.5, 6.5, 4)
    game.call("place", "assembling-machine-1", 9.5, 6.5, 0, "iron-gear-wheel")
    game.call("capture", "gcell", 4, 4, 12, 12)
    game.call("clear_area", 20, 20, 40, 40)
    game.call("give", "gcell")
    game.call("place_from_cursor", ANCHOR[0], ANCHOR[1], 0)
    t.wait_until(lambda: [i for i in game.call("instances") if i["definition"] == "gcell"])


def make_conflict(game: "t.Game") -> None:
    game.call("place", "small-electric-pole", CONFLICT_POS[0], CONFLICT_POS[1], 0)
    game.call("edit_definition", "gcell", {"op": "add", "element_id": "e_gui", "name": "inserter",
                                           "x": 10.5, "y": 0.5, "direction": 4, "settings": {}})
    t.wait_until(lambda: instance_conflicts(game) >= 1)


def instance_conflicts(game: "t.Game") -> int:
    return [i for i in game.call("instances") if i["definition"] == "gcell"][0]["conflicts"]


def run_replaced_turned(game: "t.Game") -> None:
    """An inserter turned by hand, which the blueprint then swaps for a fast inserter: one conflict, and its default never leaves the spot empty."""
    game.call("clear_area", 50, 0, 100, 40)
    game.call("place", "iron-chest", 55.5, 6.5, 0)
    game.call("place", "inserter", 56.5, 6.5, 4)
    game.call("place", "iron-chest", 57.5, 6.5, 0)
    game.call("capture", "rcell", 55, 6, 58, 7)
    game.call("clear_area", 50, 0, 60, 20)
    game.call("give", "rcell")
    game.call("place_from_cursor", 80.5, 20.5, 0)
    found = t.wait_until(lambda: [i for i in game.call("instances") if i["definition"] == "rcell"])
    instance = found[0]
    area = "{{70, 10}, {90, 30}}"
    # (placed as ghosts: built, as robots would)
    game.run("for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{name='entity-ghost', area=%s}) do g.revive{raise_revive=true} end" % area)
    game.call("sync_instance", instance["id"])
    # Turned by hand.
    game.run("local i = game.surfaces.nauvis.find_entities_filtered{name='inserter', area=%s}[1] i.direction = defines.direction.south" % area)
    game.call("sync_instance", instance["id"])
    old = [e for e in game.call("definition", "rcell")["elements"] if e["name"] == "inserter"][0]
    game.call("edit_definition", "rcell", {"op": "remove", "element_id": old["id"]})
    game.call("edit_definition", "rcell", {"op": "add", "element_id": "fast", "name": "fast-inserter", "x": old["x"], "y": old["y"],
                                           "direction": old.get("direction", 4), "settings": {}})
    conflicts = t.wait_until(lambda: game.call("instance_conflicts", instance["id"]) or None, 6) or game.call("instance_conflicts", instance["id"])
    t.check("a turned part the blueprint replaces is one conflict, saying it was turned", len(conflicts) == 1 and conflicts[0]["code"] == "replaced"
            and conflicts[0]["replaces"] == old["id"] and conflicts[0]["change"] == "turned", conflicts)
    game.call("gui_click", "lb-merge-open", {"instance": instance["id"]})
    game.call("gui_click", "lb-merge-apply", {"instance": instance["id"]})
    spot = lambda: game.run("local s = game.surfaces.nauvis local n = 0 "
                            "for _, e in pairs(s.find_entities_filtered{area=%s}) do "
                            "if e.name == 'fast-inserter' or (e.name == 'entity-ghost' and e.ghost_name == 'fast-inserter') "
                            "or (e.name == 'inserter' and e.to_be_deconstructed()) then n = n + 1 end end rcon.print(tostring(n))" % area).strip()
    t.check("applying the merge as it comes swaps in the fast inserter (or orders it), never an empty spot",
            spot() != "0" and game.call("instance_conflicts", instance["id"]) == [], (spot(), game.call("instance_conflicts", instance["id"])))


def placed(game: "t.Game") -> None:
    """The example cell placed and tracked, as the parts after setup expect it (made once; a part run alone makes it itself)."""
    if not [i for i in game.call("instances") if i["definition"] == "gcell"]:
        setup(game)


def window(game: "t.Game") -> None:
    """The main window open, as the parts that work in it expect."""
    if not game.call("gui_state")["frame"]:
        game.call("gui_click", "lb-toggle")



def run_start(game: "t.Game") -> None:
    """The book of every design, and the window closed at the start."""
    placed(game)
    instances_now = [i for i in game.call("instances") if i["definition"] == "gcell"]
    t.check("example cell is tracked", len(instances_now) == 1, instances_now)

    everything = game.call("book_check", True)
    t.check("a book of every design for the blueprint library comes with empty blueprints for designs made later",
            everything["given"] == everything["designs"] and everything["filled"] == everything["designs"] and everything["empty"] == 10
            and everything["label"] == "Living Blueprints", everything)
    plain = game.call("book_check", False)
    t.check("and the book for a string export has none", plain["empty"] == 0 and plain["filled"] == plain["designs"], plain)

    state = game.call("gui_state")
    t.check("the window is closed at the start and nothing sits in the top bar (it opens from the shortcut bar)",
            state["button"] is False and state["frame"] is False, state)


def run_conflicts(game: "t.Game") -> None:
    """Conflicts: the alert, resolving with the design's part, keeping mine, the visual merge and the merge dialog."""
    placed(game)
    make_conflict(game)
    t.check("conflict is recorded on the instance", instance_conflicts(game) == 1)
    def alerts():
        text = game.run("local n = 0 for _, by_surface in pairs(game.players[1].get_alerts{type = defines.alert_type.custom}) do "
                        "for _, list in pairs(by_surface) do n = n + #list end end rcon.print(n)").strip()
        return text.isdigit() and int(text) >= 1
    t.wait_until(alerts, 8)
    alert_count = game.run("local n = 0 for _, by_surface in pairs(game.players[1].get_alerts{type = defines.alert_type.custom}) do "
                           "for _, list in pairs(by_surface) do n = n + #list end end rcon.print(n)").strip()
    t.check("a conflict raises an alert in the alert bar", alert_count.isdigit() and int(alert_count) >= 1, alert_count)

    state = game.call("gui_click", "lb-toggle")
    t.check("button opens the frame", state["frame"] is True, state)
    state = game.call("gui_select_tab", 2)  # (the placements tab, which is filled when it is first shown)
    t.check("frame shows a resolve button per conflict", state["resolve_buttons"] == 2, state)
    game.call("gui_select_tab", 1)
    # A refresh when nothing the window shows has changed leaves the very same window (nothing to lose under the player's hands); one that
    # follows a change builds it again.
    kept = game.call("refresh_main_window")
    t.check("a refresh that changes nothing leaves the main window as it is", kept["before"] is not None and kept["before"] == kept["after"], kept)
    game.call("create_definition", "refreshcheck")
    changed = game.call("refresh_main_window")
    t.check("and one after a change builds it again", changed["before"] is not None and changed["before"] != changed["after"], changed)

    game.call("remove_design", "refreshcheck")

    state = game.call("gui_overlay", True)
    t.check("overlay checkbox turns the map boxes on", state["overlay"] is True, state)

    # The pole that blocks the design's part is ordered removed, and the part follows once it is gone.
    state = game.call("gui_click", "lb-use-master", {"instance": 1, "element": "e_gui", "choice": "master"})
    marked = game.run("local n = 0 for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{name='small-electric-pole', position={%s, %s}, radius=0.5}) do "
                      "if e.to_be_deconstructed() then n = n + 1 end end rcon.print(n)" % CONFLICT_POS).strip()
    t.check("'Use master' orders the blocking pole removed", marked == "1", marked)
    t.check("the conflict is settled", instance_conflicts(game) == 0, game.call("instance", 1))
    def no_alerts():
        text = game.run("local n = 0 for _, by_surface in pairs(game.players[1].get_alerts{type = defines.alert_type.custom}) do "
                        "for _, list in pairs(by_surface) do n = n + #list end end rcon.print(n)").strip()
        return text == "0"
    # (taken away within a second, not left to fade)
    t.check("its alert is gone from the alert bar at once", t.wait_until(no_alerts, 1.5))
    game.call("destroy_at", "small-electric-pole", CONFLICT_POS[0], CONFLICT_POS[1])
    def built():
        return game.run("rcon.print(#game.surfaces.nauvis.find_entities_filtered{name='inserter', position={%s, %s}, radius=0.5} + #game.surfaces.nauvis.find_entities_filtered{ghost_name='inserter', position={%s, %s}, radius=0.5})" % (CONFLICT_POS + CONFLICT_POS)).strip() == "1"
    t.wait_until(built, 15)
    t.check("the design's part is placed once the pole is gone", built())

    # A second, independent conflict, resolved with "Keep local".
    game.call("place", "small-electric-pole", SECOND_POS[0], SECOND_POS[1], 0)
    game.call("edit_definition", "gcell", {"op": "add", "element_id": "e_gui2", "name": "inserter",
                                           "x": 12.5, "y": 4.5, "direction": 4, "settings": {}})
    t.wait_until(lambda: instance_conflicts(game) == 1)
    t.check("second conflict is recorded", instance_conflicts(game) == 1, game.call("instance", 1))
    state = game.call("gui_click", "lb-keep-local", {"instance": 1, "element": "e_gui2", "choice": "local"})
    t.check("'Keep local' clears the second conflict", instance_conflicts(game) == 0,
            game.call("instance", 1))
    t.check("frame shows no resolve buttons after 'Keep local'", state["resolve_buttons"] == 0, state)

    # Merge: a third conflict, gone through side by side and applied.
    game.call("place", "small-electric-pole", SECOND_POS[0] + 3, SECOND_POS[1], 0)
    game.call("edit_definition", "gcell", {"op": "add", "element_id": "e_gui3", "name": "inserter",
                                           "x": 15.5, "y": 4.5, "direction": 4, "settings": {}})
    game.call("place", "small-electric-pole", SECOND_POS[0] + 6, SECOND_POS[1], 0)
    game.call("edit_definition", "gcell", {"op": "add", "element_id": "e_gui4", "name": "inserter",
                                           "x": 18.5, "y": 4.5, "direction": 4, "settings": {}})
    t.wait_until(lambda: instance_conflicts(game) == 2)
    # Clicking a ringed part opens the visual merge: three pictures with buildings in them, and a switch.
    visual = game.call("merge_part_click", 1, False)
    t.check("clicking a conflicted part opens the visual merge",
            visual.get("opened") is True and visual.get("window") is True and visual.get("switches") == 1, visual)
    t.check("its pictures show buildings", all(count > 0 for count in visual["views"][:2]), visual)
    visual = game.call("merge_part_click", 1, True)
    t.check("the switch moves the choice and the result picture follows", visual.get("window") is True, visual)

    t.check("choosing mine, the result picture is the world's: nothing of the design's choice stays in it",
            visual["views"][2] == visual["views"][1], visual)
    # The pictures zoom in and back out with their buttons, all three together.
    zoom_of = lambda: float(game.run("local f = game.players[1].gui.screen['lb-merge-part'] local function find(e, n) if e.name == n then return e end "
                                     "for _, c in pairs(e.children) do local r = find(c, n) if r then return r end end end "
                                     "rcon.print(find(f, 'lb-merge-view-1').zoom .. ' ' .. find(f, 'lb-merge-view-3').zoom)").split()[0])
    zoom_before = zoom_of()
    game.call("gui_click", "lb-merge-zoom-in")
    t.check("the zoom button brings the pictures closer", zoom_of() > zoom_before, (zoom_before, zoom_of()))
    game.call("gui_click", "lb-merge-zoom-out")
    t.check("and the other button takes them back out", abs(zoom_of() - zoom_before) < 1e-6, (zoom_before, zoom_of()))
    # Through the conflicts: a small button for each is drawn, and the window steps from one to the next.

    first = game.call("merge_part_state")
    t.check("each conflict has a small button on the map", first.get("buttons") == 2, first)
    game.call("gui_click", "lb-merge-part-next")
    second = game.call("merge_part_state")
    t.check("next goes to the other conflict", second.get("window") and second.get("first") != first.get("first"), [first, second])
    game.call("gui_click", "lb-merge-part-prev")
    t.check("previous comes back", game.call("merge_part_state").get("first") == first.get("first"))
    # Where the window was put stays when it opens again; alt mode shows while it is open and goes back after.
    game.run("local p = game.players[1] p.game_view_settings.show_entity_info = false p.gui.screen['lb-merge-part'].location = {x = 321, y = 111}")
    game.call("gui_click", "lb-merge-part-cancel")
    t.check("closing the visual merge puts alt mode back", game.run("rcon.print(tostring(game.players[1].game_view_settings.show_entity_info))").strip() == "false")
    # Opened again by the small button beside the part, as a player does on the map: it is drawn in the game view and on the map alike (a
    # client of a reused test game often stays on the map, where a click on the part itself finds nothing)
    # (the main window, back after Cancel, is a dialog that takes map clicks: closed first, as a player does with Escape)
    game.run("local p = game.players[1] if p.gui.screen['lb-frame'] then p.opened = nil end")
    t.wait_until(lambda: game.run("rcon.print(tostring(game.players[1].opened == nil))").strip() == "true", 5)
    button = game.call("map_button", "lb-merge-part-open")
    clicked = game.call("map_click", button.get("x", 0), button.get("y", 0))
    t.check("the small button of a conflict is hit", clicked.get("action") == "lb-merge-part-open", (button, clicked))
    t.wait_until(lambda: game.call("merge_part_state").get("window"), 5)
    where = game.run("local f = game.players[1].gui.screen['lb-merge-part'] rcon.print(f.location.x .. ',' .. f.location.y .. ',' .. tostring(game.players[1].game_view_settings.show_entity_info))").strip()
    t.check("the visual merge opens where it was, with alt mode on", where == "321,111,true", where)
    game.call("gui_click", "lb-merge-part-cancel")
    t.check("cancelling closes the visual merge",
            game.run("rcon.print(game.players[1].gui.screen['lb-merge-part'] and 1 or 0)").strip() == "0")
    state = game.call("gui_click", "lb-merge-open", {"instance": 1})
    # Two conflicts are two rows of the merge dialog, each with its own switch; one is flipped.
    game.call("gui_click", "lb-merge-pick-e_gui3", {"element": "e_gui3"})
    merge_open = game.run("rcon.print(game.players[1].gui.screen['lb-merge'] and 1 or 0)").strip()
    t.check("the merge dialog opens for a placement with conflicts", merge_open == "1", merge_open)
    game.call("gui_click", "lb-merge-apply", {"instance": 1})
    t.check("applying the merge resolves the conflict", instance_conflicts(game) == 0, game.call("instance", 1))
    t.check("the merge dialog closes after applying",
            game.run("rcon.print(game.players[1].gui.screen['lb-merge'] and 1 or 0)").strip() == "0")
    # The quick buttons: keep everything as it is.
    game.call("place", "small-electric-pole", SECOND_POS[0] + 6, SECOND_POS[1], 0)
    game.call("edit_definition", "gcell", {"op": "add", "element_id": "e_gui4", "name": "inserter",
                                           "x": 18.5, "y": 4.5, "direction": 4, "settings": {}})
    t.wait_until(lambda: instance_conflicts(game) == 1)
    game.call("gui_click", "lb-resolve-all-local", {"instance": 1, "choice": "local"})
    t.check("'Keep all mine' resolves the conflicts", instance_conflicts(game) == 0, game.call("instance", 1))


def run_show(game: "t.Game") -> None:
    """Showing a placement only moves the camera."""
    placed(game)
    window(game)
    # Showing a placement only moves the camera: the window stays open and no extra bar appears.
    frame_before = game.call("gui_state")["frame"]
    game.call("gui_click", "lb-show", {"instance": 1})
    bar = game.run("rcon.print(game.players[1].gui.screen['lb-return'] and 1 or 0)").strip()
    controller = game.run("rcon.print(game.players[1].controller_type == defines.controllers.remote and 1 or 0)").strip()
    t.check("showing a placement moves the view there and leaves the windows as they were",
            bar == "0" and controller == "1" and game.call("gui_state")["frame"] is frame_before, (bar, controller, frame_before, game.call("gui_state")["frame"]))
    game.run("local p = game.players[1] p.set_controller{type=defines.controllers.character, character=p.character}")


def run_design_list(game: "t.Game") -> None:
    """The designs tab: search, sorting, and folders set from the editing panel."""
    placed(game)
    window(game)
    # The designs tab finds designs by name and sorts them.
    shown = game.call("design_view", "", "name")["open_buttons"]
    none = game.call("design_view", "no such design", "name")["open_buttons"]
    t.check("the search hides designs that do not match", shown > none, (shown, none))
    game.call("design_view", "gcell", "placed")
    t.check("a search by name finds the design", game.call("gui_state")["open_buttons"] >= 1)
    game.call("design_view", "", "name")

    def cards():
        return len(game.call("gui_names", "lb-frame", "lb-slot-")["names"])

    # Folders: a design is put in a folder through the folder window of its editing panel (saved with the design), and the list is explored
    # like a file browser.
    game.call("lab_open_player", "gcell")
    game.call("gui_click", "lb-meta-group-pick")
    t.check("the folder window opens for the design being edited",
            game.run("rcon.print(game.players[1].gui.screen['lb-folder-window'] and 1 or 0)").strip() == "1")
    game.call("gui_type", "lb-folder-window", "lb-fp-name", "Smelting/Iron")
    game.call("gui_click", "lb-fp-new")
    game.call("gui_click", "lb-fp-apply")
    game.call("lab_commit_player")
    t.check("the design is in the folder that was made, once saved",
            game.call("definition", "gcell")["group"] == "Smelting/Iron", game.call("definition", "gcell")["group"])
    game.call("design_view", "", "name")
    t.check("the list shows the folder, not the design, at the top",
            cards() == 0 and game.call("gui_names", "lb-frame", "lb-folder-go-")["names"] == ["lb-folder-go-Smelting"],
            game.call("gui_names", "lb-frame", "lb-folder-go-"))
    game.call("gui_click", "lb-folder-go-Smelting", {"path": "Smelting"}, True)
    game.call("gui_click", "lb-folder-go-Iron", {"path": "Smelting/Iron"}, True)
    t.check("inside the folders the design is listed, with the trail above it",
            cards() == 1 and len(game.call("gui_names", "lb-frame", "lb-folder-crumb-")["names"]) == 3)
    game.call("gui_click", "lb-folder-go", {"path": "Smelting"})
    t.check("up goes back one folder", cards() == 0)
    game.call("design_view", "gcell", "name")
    t.check("a search finds the design in any folder", cards() == 1)
    game.call("design_view", "", "name")
    game.call("lab_open_player", "gcell")
    game.call("gui_click", "lb-meta-group-pick")
    game.call("gui_click", "lb-fp-up", {"path": ""})
    game.call("gui_click", "lb-fp-apply")
    game.call("lab_commit_player")
    t.check("moving to the top folder takes the design out again", game.call("definition", "gcell")["group"] == "")
    game.call("design_view", "", "name")
    t.check("and it is back in the top list", cards() == 1)


def run_list_folders(game: "t.Game") -> None:
    """Folders made, renamed and deleted in the list itself."""
    placed(game)
    window(game)
    # Folders made and renamed in the list itself.
    game.call("gui_click", "lb-new-folder")
    t.check("a new folder opens the folder dialog",
            game.run("rcon.print(game.players[1].gui.screen['lb-folder-edit'] and 1 or 0)").strip() == "1")
    game.call("gui_type", "lb-folder-edit", "lb-fe-name", "Mall")
    game.call("gui_type", "lb-folder-edit", "lb-fe-description", "Shops and such")
    game.call("gui_confirm", "lb-folder-edit", "lb-fe-name")
    t.check("a folder is made in the list with a name and Enter",
            "lb-folder-go-Mall" in game.call("gui_names", "lb-frame", "lb-folder-go-")["names"],
            game.call("gui_names", "lb-frame", "lb-folder-go-"))
    game.call("gui_click", "lb-folder-rename", {"path": "Mall"})
    game.call("gui_type", "lb-folder-edit", "lb-fe-name", "Factory/Mall")
    game.call("gui_confirm", "lb-folder-edit", "lb-fe-name")
    t.check("the description moves with the folder",
            game.call("folder_meta", "Factory/Mall")["description"] == "Shops and such")
    t.check("a folder renamed with a path is moved into the other folder",
            ("lb-folder-go-Factory" in game.call("gui_names", "lb-frame", "lb-folder-go-")["names"]
             and "lb-folder-go-Mall" not in game.call("gui_names", "lb-frame", "lb-folder-go-")["names"]),
            game.call("gui_names", "lb-frame", "lb-folder-go-"))
    game.call("gui_click", "lb-folder-go-Factory", {"path": "Factory"}, True)
    t.check("the moved folder is inside", game.call("gui_names", "lb-frame", "lb-folder-go-")["names"] == ["lb-folder-go-Mall"])
    game.call("gui_click", "lb-new-design")
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-folder-go", {"path": ""})
    game.call("gui_click", "lb-folder-go-Factory", {"path": "Factory"}, True)
    game.call("gui_click", "lb-folder-go-Mall", {"path": "Factory/Mall"}, True)
    game.call("gui_click", "lb-folder-go", {"path": ""})
    # A folder with a design in it is deleted with the design, after a question; a click on it gives a book.
    game.call("create_definition", "gone_one")
    game.call("design_meta", "gone_one", "Factory/Mall", "")
    game.call("gui_click", "lb-folder-delete", {"path": "Factory"})
    t.check("deleting a folder with designs in it asks first",
            game.run("rcon.print(game.players[1].gui.screen['lb-confirm'] and 1 or 0)").strip() == "1")
    game.call("gui_click", "lb-do-delfolder", {"path": "Factory"})
    t.check("the folder and its design are gone",
            "gone_one" not in [d["id"] for d in game.call("designs_overview")]
            and "lb-folder-go-Factory" not in game.call("gui_names", "lb-frame", "lb-folder-go-")["names"],
            game.call("gui_names", "lb-frame", "lb-folder-go-"))


def run_flow_limit(game: "t.Game") -> None:
    """The limit of the flow figures, set from the chat by an administrator only."""
    # The limit of the flow figures is set from the chat, by an administrator only (it turns the figures off for everyone).
    was_admin = game.run("rcon.print(tostring(game.players[1].admin))").strip() == "true"
    game.call("flow_set_max_belts", 0)  # (from the mod setting: a suite before may have set a limit)
    game.run("game.players[1].admin = false")
    game.call("command", "lb-flow-limit", "777")
    t.check("/lb-flow-limit is refused to a player who is no administrator", not game.call("flow_max_belts_now"),
            game.call("flow_max_belts_now"))
    game.run("game.players[1].admin = true")
    game.call("command", "lb-flow-limit", "777")
    t.check("/lb-flow-limit sets the largest design the figures are worked out for",
            game.call("flow_max_belts_now") == {"belts": 777}, game.call("flow_max_belts_now"))
    game.call("command", "lb-flow-limit", "default")
    t.check("and 'default' goes back to the mod setting",
            not game.call("flow_max_belts_now"))
    game.run("game.players[1].admin = %s" % ("true" if was_admin else "false"))


def run_search_enter(game: "t.Game") -> None:
    """Enter in the search opens the first design shown."""
    placed(game)
    window(game)
    # Enter in the search opens the first design shown for editing.
    game.call("design_view", "gcell", "name")
    game.call("gui_confirm", "lb-frame", "lb-design-search")
    game.wait_ticks(60)
    t.check("Enter in the search of the designs opens the first design in the editor (the list window is gone)",
            game.call("gui_state")["frame"] is False, game.call("gui_state"))
    game.call("gui_click", "lb-discard")
    game.call("design_view", "", "name")


def run_click_race(game: "t.Game") -> None:
    """A map click made in the same tick as a window click is dropped."""
    placed(game)
    # A click on the map is dropped when a click on a window was made in the same tick.
    raced = game.call("map_click_race", True)
    t.check("a map click made together with a window click does nothing", raced["pressed"] == 0, raced)
    raced = game.call("map_click_race", False)
    t.check("a map click alone is let through", raced["pressed"] == 1, raced)


def run_alt_marks(game: "t.Game") -> None:
    """What Alt mode shows at a placement's connections."""
    placed(game)
    # In Alt mode a placement shows what to bring to each of its connections: the items of each supply lane, side by side for a mixed belt,
    # a drain as an arrow out and the fluid of an infinity pipe.
    tests = [
        {"name": "lb-supply", "x": 0.5, "y": 2.5, "direction": 4,
         "data": {"supply": {"left": [{"name": "iron-plate"}], "right": [{"name": "iron-plate"}]}}},
        {"name": "lb-supply", "x": 2.5, "y": 2.5, "direction": 4,
         "data": {"supply": {"left": [{"name": "iron-plate"}], "right": [{"name": "copper-plate"}]}}},
        {"name": "lb-supply", "x": 4.5, "y": 2.5, "direction": 4, "data": {"supply": {"left": [], "right": []}}},
        {"name": "infinity-pipe", "x": 6.5, "y": 2.5, "direction": 0, "data": {"fluid": "water"}},
        {"name": "electric-energy-interface", "x": 8.5, "y": 2.5, "direction": 0, "data": {"grid": True}},
    ]
    marks = game.call("map_connection_marks", "gcell", tests)
    sprites = [m["sprite"] for m in marks]
    t.check("a supply of one item shows that item once", sprites.count("item/iron-plate") == 2, marks)
    copper = [m for m in marks if m["sprite"] == "item/copper-plate"]
    mixed = copper + [m for m in marks if m["sprite"] == "item/iron-plate" and copper and abs(m["x"] - copper[0]["x"]) < 0.01]
    t.check("a mixed supply shows both items side by side (left lane north of a belt going east)",
            len(mixed) == 2 and mixed[0]["y"] > mixed[1]["y"] and abs(mixed[0]["x"] - mixed[1]["x"]) < 0.01, marks)
    t.check("a drain and a fluid are shown, power is not (the game marks what has none)",
            "utility/export" in sprites and "fluid/water" in sprites and "utility/electricity_icon" not in sprites, marks)
    game.call("map_connection_marks", "gcell", [])


def run_production(game: "t.Game") -> None:
    """The production tab and the searches of the tabs."""
    placed(game)
    window(game)
    # The search of the main window searches what the open tab shows: the items of the production tab, the placements by their design.
    game.call("gui_select_tab", 3)
    game.call("gui_click", "lb-prod-unit-minute", {"unit": "minute"})
    everything = game.call("gui_search", "")
    geared = game.call("gui_search", "gear")
    t.check("searching the production tab for gear shows only the gear wheel",
            geared["items"] == ["item/iron-gear-wheel"] and len(everything["items"]) > 1, (everything, geared))
    game.call("gui_search", "")
    # A click on an item shows, on the right, where it is made and where it is used; the cross shows the placed designs again.
    def has(name):
        return game.run("local function find(e) if e.name == '%s' then return true end for _, c in pairs(e.children) do if find(c) then return true end end "
                        "return false end rcon.print(tostring(find(game.players[1].gui.screen['lb-frame'])))" % name).strip() == "true"
    game.call("gui_click", "lb-prod-item-1-1", {"key": "item/iron-gear-wheel"})
    shown = has("lb-prod-item-close")
    game.call("gui_click", "lb-prod-item-close")
    t.check("a click on an item of the production tab shows where it is made and used, and the cross takes it away",
            shown and not has("lb-prod-item-close"), shown)
    # The table: sorted by how much is missing at first, by any column on a click on its heading (a second click turns it round).
    def order():
        return game.run("local t local function find(e) if e.name == 'lb-prod-table' then t = e return end for _, c in pairs(e.children) do find(c) end end "
                        "find(game.players[1].gui.screen['lb-frame']) local out = {} for _, c in pairs(t and t.children or {}) do "
                        "if c.type == 'sprite-button' then out[#out+1] = c.tags.key end end rcon.print(table.concat(out, ' '))").strip().split()
    first = order()
    game.call("gui_click", "lb-prod-sort-name", {"column": "name"})
    by_name = order()
    game.call("gui_click", "lb-prod-sort-name", {"column": "name"})
    by_name_back = order()
    game.call("gui_click", "lb-prod-sort-balance", {"column": "balance"})
    t.check("the production table sorts by name on a click on its heading, and the other way round on a second",
            by_name == sorted(by_name, key=lambda k: "electricity" if k == "power" else k.split("/")[-1]) and by_name_back == list(reversed(by_name)) and len(first) > 1 and order() == first,
            (first, by_name, by_name_back))
    # An item left out of the production is not in the list; "show left out" shows it again. Use outside the designs is counted as used.
    game.call("gui_click", "lb-prod-item-1", {"key": "item/iron-gear-wheel"})
    game.call("gui_checked", "lb-prod-exclude", True, "item/iron-gear-wheel")
    game.call("gui_click", "lb-prod-item-close")
    left_out = order()
    game.call("gui_checked", "lb-prod-show-excluded", True)
    shown_again = order()
    game.call("gui_checked", "lb-prod-show-excluded", False)
    game.call("gui_checked", "lb-prod-exclude", False, "item/iron-gear-wheel")
    t.check("an item left out of the production is not listed, and shown again on request",
            "item/iron-gear-wheel" not in left_out and "item/iron-gear-wheel" in shown_again and "item/iron-gear-wheel" in order(), (left_out, shown_again))
    game.call("gui_click", "lb-prod-unit-second", {"unit": "second"})
    game.call("gui_click", "lb-prod-item-1", {"key": "item/iron-gear-wheel"})
    game.run("local function find(e) if e.name == 'lb-prod-extra' then return e end for _, c in pairs(e.children) do local r = find(c) if r then return r end end end "
             "find(game.players[1].gui.screen['lb-frame']).text = '2'")
    game.call("gui_click", "lb-prod-extra-ok", {"key": "item/iron-gear-wheel"})
    setting = game.call("production_setting", "item/iron-gear-wheel").get("extra")
    game.run("local function find(e) if e.name == 'lb-prod-extra' then return e end for _, c in pairs(e.children) do local r = find(c) if r then return r end end end "
             "find(game.players[1].gui.screen['lb-frame']).text = ''")
    game.call("gui_click", "lb-prod-extra-ok", {"key": "item/iron-gear-wheel"})
    cleared = game.call("production_setting", "item/iron-gear-wheel")
    game.call("gui_click", "lb-prod-item-close")
    game.call("gui_click", "lb-prod-unit-minute", {"unit": "minute"})
    t.check("the use of an item outside the designs is set on its page (2 a second), and taken away when emptied", setting == 2 and not cleared,
            (setting, cleared))
    game.call("gui_click", "lb-prod-unit-belts", {"unit": "belts"})
    t.check("the production tab can count in full belts", has("lb-prod-unit-belts") and has("lb-tabs"))
    game.call("gui_click", "lb-prod-unit-minute", {"unit": "minute"})
    game.call("gui_select_tab", 2)
    game.call("gui_click", "lb-prod-unit-minute", {"unit": "minute"})
    game.call("gui_select_tab", 2)
    none = game.call("gui_search", "no such design")
    found = game.call("gui_search", "gcell")
    t.check("searching the placements tab filters the placements by their design", none["cards"] == 0 and found["cards"] >= 1, (none, found))
    game.call("gui_search", "")
    # The designs are found by what their machines make and by what players call it: "gears" finds the gear design, "purple science" none.
    game.call("gui_select_tab", 1)
    by_product = game.call("gui_search", "iron gear wheel")
    by_nickname = game.call("gui_search", "gears")
    nothing = game.call("gui_search", "purple science")
    t.check("the designs are found by what they make, and by its everyday name", by_product["cards"] >= 1 and by_nickname["cards"] >= 1
            and nothing["cards"] == 0, (by_product, by_nickname, nothing))
    game.call("gui_search", "")
    game.call("gui_select_tab", 1)


def run_undo_close(game: "t.Game") -> None:
    """Undoing the placing forgets the placement; the close button."""
    placed(game)
    window(game)
    # Undoing the placing of a design forgets the placement.
    undone = game.call("undo_instance", 1)
    t.check("undoing a placement removes its buildings and forgets it",
            undone.get("undone", 0) > 0 and undone["tracked"] is False
            and not [i for i in game.call("instances") if i["definition"] == "gcell"], undone)

    state = game.call("gui_click", "lb-close-window")
    t.check("close button hides the frame", state["frame"] is False, state)


def run_upgrades(game: "t.Game") -> None:
    """Upgrades made in the world and in the design."""
    # An assembler upgraded in the world, and then the same upgrade made in the design (in the editor it is a new part): the same machine on
    # both sides, no conflict, and nothing in the world is taken down.
    game.call("clear_area", 50, 0, 90, 40)
    game.call("place", "assembling-machine-1", 60.5, 6.5, 0, "iron-gear-wheel")
    game.call("place", "small-electric-pole", 58.5, 4.5, 0)
    game.call("capture", "upgcell", 57, 3, 63, 10)
    game.call("clear_area", 50, 0, 90, 40)
    game.call("give", "upgcell")
    game.call("place_from_cursor", 75.0, 25.0, 0)
    t.wait_until(lambda: [i for i in game.call("instances") if i["definition"] == "upgcell"])
    instance = [i for i in game.call("instances") if i["definition"] == "upgcell"][0]
    game.call("revive_ghosts", 60, 10, 90, 40)
    t.wait_until(lambda: game.run("local a = game.surfaces.nauvis.find_entities_filtered{name='assembling-machine-1', area={{60,10},{90,40}}}[1] "
                                  "rcon.print(a and 'yes' or 'no')").strip() == "yes", 30)
    UPGRADE = ("local s = {surface} local a = s.find_entities_filtered{{name='assembling-machine-1', area={area}}}[1] "
               "local b = s.create_entity{{name='assembling-machine-2', position=a.position, direction=a.direction, force=a.force, fast_replace=true, "
               "spill=false}} b.set_recipe('iron-gear-wheel') rcon.print(b and 'ok' or 'none')")
    print("world upgrade", game.run(UPGRADE.format(surface="game.surfaces.nauvis", area="{{60,10},{90,40}}")))
    game.call("sync_instance", instance["id"])
    game.call("lab_open_player", "upgcell")
    print("design upgrade", game.run(UPGRADE.format(surface="game.surfaces['living-blueprints-lab']", area="nil")))
    game.call("lab_commit_player")
    game.call("sync_instance", instance["id"])
    conflicts = game.call("instance_conflicts", instance["id"])
    world = game.run("local s = game.surfaces.nauvis local o = {} for _, e in pairs(s.find_entities_filtered{type={'assembling-machine', 'entity-ghost'}, "
                     "area={{60,10},{90,40}}}) do o[#o+1] = e.name .. (e.to_be_deconstructed() and '-going' or '') end rcon.print(table.concat(o, ' '))").strip()
    t.check("the same upgrade made in the world and then in the design is no conflict", conflicts == [], conflicts)
    t.check("and the upgraded assembler stays, with nothing new waiting to be built", world == "assembling-machine-2", world)

    # Upgraded in the design alone (a better assembler with a module, a new part in the editor): the one standing there is upgraded in place, with
    # what is in it, not taken down and built again; the module follows once it stands.
    game.call("clear_area", 50, 0, 90, 40)
    game.call("place", "assembling-machine-1", 60.5, 6.5, 0, "iron-gear-wheel")
    game.call("place", "small-electric-pole", 58.5, 4.5, 0)
    game.call("capture", "upgcell2", 57, 3, 63, 10)
    game.call("clear_area", 50, 0, 90, 40)
    game.call("give", "upgcell2")
    game.call("place_from_cursor", 75.0, 25.0, 0)
    t.wait_until(lambda: [i for i in game.call("instances") if i["definition"] == "upgcell2"])
    instance = [i for i in game.call("instances") if i["definition"] == "upgcell2"][0]
    game.call("revive_ghosts", 60, 10, 90, 40)
    AREA = "{{60,10},{90,40}}"
    game.run("local a = game.surfaces.nauvis.find_entities_filtered{name='assembling-machine-1', area=" + AREA + "}[1] "
             "rcon.print(a.insert{name='iron-plate', count=10})")
    game.call("sync_instance", instance["id"])
    game.call("lab_open_player", "upgcell2")
    game.run("local s = game.surfaces['living-blueprints-lab'] local a = s.find_entities_filtered{name='assembling-machine-1'}[1] "
             "local b = s.create_entity{name='assembling-machine-2', position=a.position, direction=a.direction, force=a.force, fast_replace=true, "
             "spill=false} b.set_recipe('iron-gear-wheel') b.get_module_inventory().insert{name='speed-module', count=1} rcon.print('ok')")
    game.call("lab_commit_player")
    game.call("sync_instance", instance["id"])
    ordered = game.run("local s = game.surfaces.nauvis local a = s.find_entities_filtered{name='assembling-machine-1', area=" + AREA + "}[1] "
                       "local ghosts = s.count_entities_filtered{type='entity-ghost', area=" + AREA + "} "
                       "rcon.print(tostring(a and a.to_be_upgraded()) .. ' ' .. tostring(a and a.to_be_deconstructed()) .. ' ' .. ghosts)").strip()
    t.check("a better assembler in the design has the one standing there upgraded in place, not taken down, with no plan over it",
            ordered == "true false 0", ordered)
    # (the robots' work, done as a player builds over it: the game's own swap, which keeps what is inside)
    print("plates before", game.run("local a = game.surfaces.nauvis.find_entities_filtered{name='assembling-machine-1', area=" + AREA + "}[1] "
                                    "rcon.print(a.get_item_count('iron-plate'))").strip())
    game.run("local p = game.players[1] local a = game.surfaces.nauvis.find_entities_filtered{name='assembling-machine-1', area=" + AREA + "}[1] "
             "p.teleport({a.position.x + 3, a.position.y + 3}) p.clear_cursor() p.cursor_stack.set_stack{name='assembling-machine-2', count=1} "
             "p.build_from_cursor{position=a.position} p.clear_cursor() rcon.print('ok')")
    game.call("sync_instance", instance["id"])
    game.call("sync_instance", instance["id"])
    conflicts = game.call("instance_conflicts", instance["id"])
    after = game.run("local s = game.surfaces.nauvis local a = s.find_entities_filtered{name='assembling-machine-2', area=" + AREA + "}[1] "
                     "local proxies = s.count_entities_filtered{name='item-request-proxy', area=" + AREA + "} "
                     "rcon.print(tostring(a and a.get_recipe() and a.get_recipe().name) .. ' ' .. tostring(a and a.get_item_count('iron-plate')) .. ' ' .. proxies "
                     ".. ' ' .. tostring(a and a.get_module_inventory().get_item_count()))").strip()
    print("after the upgrade", after, conflicts)
    t.check("once upgraded it keeps its recipe and the plates in it, with no conflict", after.split()[:2] == ["iron-gear-wheel", "10"]
            and conflicts == [], (after, conflicts))
    t.check("and the module the design added is asked for", after.split()[2] != "0" or after.split()[3] == "1", after)


def run_splitter_pictures(game: "t.Game") -> None:
    """The pictures of the visual merge show a splitter's settings (its priorities), as alt mode does in the game: two splitters that differ
    only in their priority looked the same in them."""
    game.call("clear_area", 50, 40, 100, 80)
    game.call("place", "splitter", 56, 45.5, 0)
    game.run("game.surfaces.nauvis.find_entity('splitter', {56, 45.5}).splitter_input_priority = 'left' rcon.print('ok')")
    game.call("capture", "scell", 54, 44, 58, 47)
    game.call("clear_area", 50, 40, 60, 50)
    game.call("give", "scell")
    game.call("place_from_cursor", 80, 60.5, 0)
    instance = t.wait_until(lambda: [i for i in game.call("instances") if i["definition"] == "scell"])[0]
    area = "{{70, 50}, {90, 70}}"
    game.run("for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{name='entity-ghost', area=%s}) do g.revive{raise_revive=true} end" % area)
    game.call("sync_instance", instance["id"])
    # (the same setting changed both ways: the player's input on the right, the blueprint's output on the left and its input on none)
    game.run("game.surfaces.nauvis.find_entities_filtered{name='splitter', area=%s}[1].splitter_input_priority = 'right'" % area)
    game.call("sync_instance", instance["id"])
    splitter = [e for e in game.call("definition", "scell")["elements"] if e["name"] == "splitter"][0]
    game.call("edit_definition", "scell", {"op": "replace", "element_id": splitter["id"], "name": "splitter", "x": splitter["x"], "y": splitter["y"],
                                           "direction": 0, "settings": {"input_priority": "none", "output_priority": "left"}})
    t.wait_until(lambda: game.call("instance_conflicts", instance["id"]) or None, 6)
    game.run("game.players[1].teleport({x=80, y=64})")
    visual = game.call("merge_part_click", instance["id"], False)
    shown = game.run("local f = game.players[1].gui.screen['lb-merge-part'] local function find(e, n) if e.name == n then return e end "
                     "for _, c in pairs(e.children) do local r = find(c, n) if r then return r end end end local out = {} "
                     "for view = 1, 3 do local c = find(f, 'lb-merge-view-' .. view) "
                     "local s = game.surfaces[c.surface_index].find_entities_filtered{name='splitter', position=c.position, radius=8}[1] "
                     "out[view] = s and (s.splitter_input_priority .. '/' .. s.splitter_output_priority) or 'none' end "
                     "rcon.print(table.concat(out, ' '))").strip()
    t.check("the pictures of the visual merge show each splitter's priorities: the blueprint's, the world's, and the result of the choice (the blueprint's at first)",
            shown == "none/left right/none none/left", (shown, visual))
    game.call("gui_click", "lb-merge-part-cancel")
    # The blueprint's choice for a part that differs only in its settings: the splitter is changed where it stands, not ordered taken down.
    game.call("gui_click", "lb-resolve-all-master", {"instance": instance["id"], "choice": "master"})
    after = game.run("local s = game.surfaces.nauvis local n = 0 for _, e in pairs(s.find_entities_filtered{area=%s}) do "
                     "if e.name == 'entity-ghost' or e.to_be_deconstructed() then n = n + 1 end end "
                     "local sp = s.find_entities_filtered{name='splitter', area=%s}[1] "
                     "rcon.print(sp.splitter_input_priority .. '/' .. sp.splitter_output_priority .. ' ' .. n)" % (area, area)).strip()
    t.check("resolved with the blueprint's choice, the splitter takes its settings in place, with nothing ordered taken down or built",
            after == "none/left 0" and game.call("instance_conflicts", instance["id"]) == [], (after, game.call("instance_conflicts", instance["id"])))


# The parts in their order. Each sets up what it needs when it runs alone (`LB_ONLY=run_conflicts,run_production`): the example cell placed,
# the main window open. Run all together, they follow one another on the same cell as before.
PARTS = (run_start, run_conflicts, run_show, run_design_list, run_list_folders, run_flow_limit, run_search_enter, run_click_race, run_alt_marks, run_production, run_undo_close, run_upgrades, run_replaced_turned, run_splitter_pictures)


def main() -> int:
    keep = "--keep" in sys.argv
    only = [name for name in os.environ.get("LB_ONLY", "").split(",") if name]
    unknown = [name for name in only if name not in {part.__name__ for part in PARTS}]
    if unknown:
        raise SystemExit(f"LB_ONLY: no such part of gui_test: {', '.join(unknown)}; parts: {', '.join(part.__name__ for part in PARTS)}")
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        for part in PARTS:
            if not only or part.__name__ in only:
                part(game)
    finally:
        rcon.close()
        if not keep:
            t.stop_server()
            pt.stop_client()

    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
