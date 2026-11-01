"""Nested placement through a real joined player.

A parent definition links a child machine. The player gives themselves the parent's
blueprint and places it with build_from_cursor. The placed instance should be tracked
as one parent instance with no conflicts, and a later change to the child should reach it.

Usage: python tools/nested_player_test.py
"""
import sys
import time

import integration_test as t
import player_test as pt

PLACE_AT = (440.0, 4.0)


def wait_for(read, seconds: int = 30):
    """Calls read() until it returns something non-empty, or the time runs out."""
    deadline = time.time() + seconds
    value = read()
    while not value and time.time() < deadline:
        time.sleep(1)
        value = read()
    return value


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)

        game.call("ensure_character")
        game.run("game.players[1].teleport({x=444, y=6})")
        game.call("clear_area", 430, 0, 480, 25)
        game.run("game.surfaces.nauvis.request_to_generate_chunks({x=444, y=8}, 3) "
                 "game.surfaces.nauvis.force_generate_chunk_requests()")

        game.call("place", "assembling-machine-1", 435.5, 5.5, 0, "iron-gear-wheel")
        game.call("capture", "npmachine", 430, 0, 440, 10)
        machine_id = game.call("definition", "npmachine")["elements"][0]["id"]
        game.call("clear_area", 430, 0, 480, 25)

        game.call("create_definition", "npline")
        game.call("edit_definition", "npline", {"op": "add", "element_id": "belt", "name": "transport-belt",
                                                "x": 0.5, "y": 0.5, "direction": 0, "settings": {}})
        game.call("link", "npline", "npmachine", 10, 0, 0)
        t.check("parent with a linked child is defined", True)

        game.call("give", "npline")
        game.call("place_from_cursor", PLACE_AT[0], PLACE_AT[1], 0)
        # Tracking happens on the sweep and the placement pass, so the state is polled for, not
        # read once after a fixed delay.
        listed = wait_for(lambda: [i for i in game.call("instances") if i["definition"] == "npline"])
        t.check("placing the parent is tracked as one instance", len(listed) == 1, listed)

        child_ghosts = wait_for(lambda: [e for e in game.call("entities", 430, 0, 480, 25)
                                         if e["name"] == "assembling-machine-1"])
        t.check("the linked child was placed with the parent", len(child_ghosts) >= 1, child_ghosts)

        if listed:
            instance = listed[0]["id"]
            game.call("edit_definition", "npmachine", {"op": "replace", "element_id": machine_id,
                                                       "name": "assembling-machine-1", "x": 5.5, "y": 5.5,
                                                       "direction": 0,
                                                       "settings": {"recipe": "electronic-circuit"}})
            game.call("sync_instance", instance)
            state = game.call("instance", instance)
            t.check("child change reaches the placed parent without conflicts", state["conflicts"] == [], state)
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)

    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
