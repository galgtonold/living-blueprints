"""Private and shared designs, with one real player and a second player made up (a design given to player index 2, who is not in the game).

Checks the rules of runtime/library/sharing.lua through the real handlers of the window: what a player sees, that only the maker shares or takes back,
that sharing takes the designs inside along, that a placement is the force's, that the book given to the player holds only what they see, that
what is imported is private, and that the designs of a player who is removed go to everyone. The two real clients (the edit lock, a player who
leaves, desync) are tools/tests/mp_share_test.py.

Usage: python tools/tests/sharing_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import sys

import integration_test as t
import player_test as pt


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        # (the suites before this one leave blueprints in the inventory; the hand must be able to take a book)
        game.run("local p = game.players[1] p.clear_cursor() p.get_main_inventory().clear()")
        me = next(p["index"] for p in game.call("mp_players"))
        other = me + 1  # (not in the game)

        t.check("with one player nothing is told apart", game.call("mp_sharing", "none")["enforced"] is False)
        game.call("clear_area", 600, 600, 670, 640)
        for x in (600.5, 610.5, 620.5, 630.5, 640.5, 650.5, 660.5):
            game.call("place", "transport-belt", x, 600.5, 0)
        mine = game.call("mp_create_design", me, "Mine", 600, 600, 604, 602)["id"]
        theirs = game.call("mp_create_design", me, "Theirs", 610, 600, 614, 602)["id"]
        inside = game.call("mp_create_design", me, "Inside", 620, 600, 624, 602)["id"]
        placed = game.call("mp_create_design", me, "Placed", 630, 600, 634, 602)["id"]
        game.call("mp_claim_index", other, theirs)
        t.check("a design made with one player in the game is seen by that player", "Mine" in game.call("mp_visible", me) and "Theirs" in game.call("mp_visible", me))
        game.call("mp_enforce", True)

        # --- who sees what
        t.check("a design is its maker's and private", game.call("mp_sharing", mine) == {"owner": me, "shared": False, "enforced": True}, game.call("mp_sharing", mine))
        names = game.call("mp_visible", me)
        t.check("a player sees their own designs and not the private ones of the other", "Mine" in names and "Theirs" not in names, names)
        listed = " ".join(game.call("mp_list", me))
        t.check("... also in the list the window shows", "Mine" in listed and "Theirs" not in listed, listed)
        t.check("the library everyone shares holds nothing that is private", "Mine" not in game.call("mp_shared_names"), game.call("mp_shared_names"))

        # --- the toggle
        game.call("mp_click", me, "lb-share", {"definition": theirs})
        t.check("only a design's maker can share it", game.call("mp_sharing", theirs)["shared"] is False and "Theirs" not in game.call("mp_visible", me))
        game.call("mp_click", me, "lb-share", {"definition": mine})
        t.check("the maker shares it", game.call("mp_sharing", mine)["shared"] is True and "Mine" in game.call("mp_shared_names"))
        game.call("mp_click", me, "lb-share", {"definition": mine})
        t.check("... and takes it back", game.call("mp_sharing", mine)["shared"] is False and "Mine" not in game.call("mp_shared_names"))

        # --- the designs inside
        linked = game.call("link", mine, inside, 10, 0, 0)
        t.check("a design is linked into another", "error" not in linked, linked)
        game.call("mp_click", me, "lb-share", {"definition": mine})
        t.check("sharing a design shares the designs inside it", game.call("mp_sharing", inside)["shared"] is True and "Inside" in game.call("mp_shared_names"),
                game.call("mp_sharing", inside))
        game.call("mp_click", me, "lb-share", {"definition": inside})
        t.check("a design inside a shared one cannot be made private", game.call("mp_sharing", inside)["shared"] is True)
        game.call("mp_click", me, "lb-share", {"definition": mine})
        t.check("once the design that holds it is private, it can", game.call("mp_sharing", mine)["shared"] is False)
        game.call("mp_click", me, "lb-share", {"definition": inside})
        t.check("... and then the inner design can follow", game.call("mp_sharing", inside)["shared"] is False)

        # --- placements are the force's
        game.call("clear_area", 700, 700, 730, 720)
        game.call("mp_track", me, placed, 700, 700)
        t.check("a placed design is shared", game.call("mp_sharing", placed)["shared"] is True and "Placed" in game.call("mp_shared_names"))
        game.call("mp_click", me, "lb-share", {"definition": placed})
        t.check("a placed design cannot be made private", game.call("mp_sharing", placed)["shared"] is True)
        game.call("mp_track", me, mine, 740, 700)
        t.check("placing a design shares the designs inside it too", game.call("mp_sharing", inside)["shared"] is True and game.call("mp_sharing", mine)["shared"] is True)

        # --- what the player takes out of the game
        game.call("mp_click", me, "lb-give-book", {})
        book = game.call("mp_cursor_designs", me)
        t.check("the book of every design holds the designs the player sees", "Mine" in book and "Placed" in book, book)
        t.check("... and none that is the other player's private design", "Theirs" not in book, book)
        game.run("game.players[1].clear_cursor()")

        # --- what comes in is private
        plain = game.call("mp_create_design", me, "Plain", 630, 600, 634, 602)["id"]
        game.call("keep_export", [plain])
        game.call("remove_design", plain)
        t.check("a design that is gone is not in the list", "Plain" not in game.call("mp_visible", me))
        brought = game.call("mp_import_kept", me, {})
        again = game.call("designs_named", "Plain")
        t.check("importing makes the design again", brought["new"] == 1 and len(again) == 1, brought)
        t.check("... and it is the importer's and private", game.call("mp_sharing", again[0]["id"]) == {"owner": me, "shared": False, "enforced": True},
                game.call("mp_sharing", again[0]["id"]))

        # --- a book in the hand is imported like a string
        hand = game.call("mp_hand_roundtrip", me, [mine], {})
        t.check("a book taken in the hand is read, and what is in it is up to date", hand["given"] >= 1 and hand["new"] == 0 and hand["same"] == 2, hand)
        empty = game.call("mp_hand_roundtrip", me, [], {})
        t.check("an empty hand has nothing to import", empty["reason"] == "msg-import-no-item" or empty["given"] == 0, empty)

        # --- what another player keeps private is neither matched nor linked to by an import
        secret = game.call("mp_create_design", me, "Secret", 640, 600, 644, 602)["id"]
        game.call("mp_claim_index", other, secret)
        game.call("keep_export", [secret])
        seen = game.call("mp_import_kept", me, {})
        t.check("an import does not match the private design of another player: it makes a design of its own", seen["new"] == 1 and seen["same"] == 0, seen)
        t.check("... and the private design is untouched", game.call("mp_sharing", secret)["owner"] == other)

        # --- the blueprint the mod keeps of a design is that design, not a new one
        mirror = game.call("mp_hand_mirror", me, mine)
        t.check("importing the mod's own blueprint of a design makes nothing", mirror["new"] == 0, mirror)

        # --- a deleted private design is private again when the delete is taken back
        gone = game.call("mp_create_design", me, "Gone", 650, 600, 654, 602)["id"]
        game.call("mp_open", me, gone)
        game.call("mp_click", me, "lb-do-deleditor", {"definition": gone})
        t.check("a design is deleted", "Gone" not in game.call("mp_visible", me))
        game.call("undo_queue_apply")  # (Ctrl+Z of the player who deleted it)
        t.check("taking the delete back brings it back as its maker's, private", game.call("mp_sharing", gone) == {"owner": me, "shared": False, "enforced": True},
                game.call("mp_sharing", gone))
        # Ctrl+Y deletes it again (the game drops the step from its redo queue, so the mod does it), and it is in the undo queue again for Ctrl+Z.
        redone = game.call("redo_latest")
        t.check("Ctrl+Y deletes it again, and Ctrl+Z can take that back", redone.get("done") is True and redone.get("tag") is not None
                and "Gone" not in game.call("mp_visible", me), redone)
        game.call("undo_queue_apply")
        t.check("which brings it back once more", "Gone" in game.call("mp_visible", me), game.call("mp_visible", me))

        # --- the window end to end: a conflict, a choice, the import, and taking the replace back
        undo_me = game.call("mp_create_design", me, "UndoMe", 660, 600, 664, 602)["id"]
        game.call("keep_export", [undo_me])
        game.call("edit_definition", undo_me, {"op": "add", "element_id": "u2", "name": "wooden-chest", "x": 2.5, "y": 0.5, "direction": 0, "settings": {}})
        t.check("the design has a second part here", game.call("design_info", undo_me)["parts"] == 2)
        game.call("gui_click", "lb-exchange", {})
        game.call("exchange_fill_kept")
        game.call("gui_act", "lb-exchange-window", "lb-import-apply", "click")
        listed = game.call("gui_act", "lb-exchange-window", "lb-import-choice-1", "select", 1)
        t.check("the window asks about the design that differs", listed.get("count") == 1, listed)
        game.call("gui_act", "lb-exchange-window", "lb-import-apply", "click")
        t.check("choosing Replace makes the design what came in", game.call("design_info", undo_me)["parts"] == 1, game.call("design_info", undo_me))
        game.call("undo_queue_apply")
        t.check("the undo brings it back as it was", game.call("design_info", undo_me)["parts"] == 2, game.call("design_info", undo_me))
        # (Ctrl+Z reaches the import through the game's undo queue: a design edited since is not put back over those edits)
        game.call("gui_click", "lb-exchange", {})
        game.call("exchange_fill_kept")
        game.call("gui_act", "lb-exchange-window", "lb-import-apply", "click")
        game.call("gui_act", "lb-exchange-window", "lb-import-choice-1", "select", 1)
        game.call("gui_act", "lb-exchange-window", "lb-import-apply", "click")
        game.call("edit_definition", undo_me, {"op": "add", "element_id": "u3", "name": "iron-chest", "x": 3.5, "y": 0.5, "direction": 0, "settings": {}})
        game.call("edit_definition", undo_me, {"op": "add", "element_id": "u4", "name": "iron-chest", "x": 4.5, "y": 0.5, "direction": 0, "settings": {}})
        queue = game.call("undo_queue_apply")
        t.check("taking the import back by Ctrl+Z is refused once the design was edited since", game.call("design_info", undo_me)["parts"] == 3, (queue, game.call("design_info", undo_me)))

        # --- the owner can share and take back a design while editing it (the toggle is in the editing panel)
        own = game.call("mp_create_design", me, "OpenOwn", 630, 600, 634, 602)["id"]
        game.call("mp_open", me, own)
        game.call("mp_click", me, "lb-share", {"definition": own})
        t.check("the owner shares a design they have open", game.call("mp_sharing", own)["shared"] is True)
        game.call("mp_click", me, "lb-share", {"definition": own})
        t.check("... and takes it back while it is still open", game.call("mp_sharing", own)["shared"] is False, game.call("mp_sharing", own))
        game.call("mp_discard", me)

        # --- a player who is removed leaves their designs to everyone
        game.call("mp_release_owner", other)
        t.check("the private designs of a removed player are shared", game.call("mp_sharing", theirs)["shared"] is True and "Theirs" in game.call("mp_visible", me))
    finally:
        try:
            game.call("mp_enforce", False)
        except Exception:
            pass
        rcon.close()
        t.stop_server()
        pt.stop_client()

    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
