"""An empty design opens in the editing area and can be discarded without an error.

A real joined player opens a design that has no parts. Opening must succeed (the spawn point
no longer depends on a removed size variable), and discarding must end the edit cleanly.

Usage: python tools/empty_design_test.py
"""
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

        game.call("create_definition", "empty_design")
        opened = game.call("lab_open_player", "empty_design")
        t.check("an empty design opens in the editing area", opened.get("ok") is True, opened)
        edges = game.call("lab_edge_count")
        t.check("the editing area is outlined", edges.get("edges") == 1, edges)
        discarded = game.call("discard_player")
        t.check("discarding an empty edit succeeds", discarded.get("ok") is True, discarded)
        edges = game.call("lab_edge_count")
        t.check("the outline is removed after discarding", edges.get("edges") == 0, edges)
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)

    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
