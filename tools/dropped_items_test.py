"""Cancelling an edit gives nothing back, whatever the inventory holds.

What stands in the editing area was made from nothing (editing has unlimited items), so leaving it
neither fills the inventory nor drops items on the ground, near the player or in the editing area.

Usage: python tools/dropped_items_test.py
"""
import sys

import integration_test as t
import player_test as pt

STAND_AT = (444.0, 6.0)


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)

        game.call("ensure_character")
        game.run("game.players[1].teleport({x=%f, y=%f})" % STAND_AT)
        game.call("clear_area", 430, 0, 480, 25)
        game.run("game.surfaces.nauvis.request_to_generate_chunks({x=444, y=8}, 3) "
                 "game.surfaces.nauvis.force_generate_chunk_requests()")

        game.call("place", "transport-belt", 445.5, 4.5, 0)
        design = game.call("create_design", "Drop cell", 440, 0, 450, 10)["id"]
        game.call("clear_area", 430, 0, 480, 25)

        filled = game.call("fill_inventory")
        t.check("the player's inventory is full", filled.get("filled", 0) > 0, filled)

        opened = game.call("lab_open_player", design)
        t.check("the real player opens the design", opened.get("ok") is True, opened)
        built = game.call("lab_build_from_cursor", design, "inserter", 8.5, 3.5, 4)
        t.check("an inserter is placed in the editing area", built.get("placed") is True, built)

        discarded = game.call("discard_player")
        t.check("the edit is cancelled", discarded.get("ok") is True, discarded)

        # Nothing was made of the building: no items dropped near where the player stood.
        near_stand = game.call("ground_items", STAND_AT[0], STAND_AT[1], 8)
        t.check("no items are dropped near where the player came from",
                near_stand.get("count", 0) == 0, near_stand)
        # Nothing is left on the editing area's own surface: the building was removed, not kept.
        in_lab = game.call("ground_items", 0, 0, 100000, "linked-blueprints-lab")
        t.check("no items were left in the editing area", in_lab.get("count", 0) == 0, in_lab)
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)

    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
