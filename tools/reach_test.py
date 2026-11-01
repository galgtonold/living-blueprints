"""A part far out in the outline saves, and the design still opens for editing afterwards.

A real joined player builds an inserter 150 tiles from the slot origin, inside the outline on its
right side. The save must succeed, and the design must open again for editing.

Usage: python tools/reach_test.py
"""
import sys

import integration_test as t
import player_test as pt

FAR = (150.5, 20.5)


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")

        game.call("clear_area", 0, 0, 40, 40)
        game.call("place", "transport-belt", 4.5, 4.5, 0)
        design = game.call("create_design", "Reach cell", 4, 4, 12, 12)["id"]
        game.call("clear_area", 0, 0, 40, 40)

        opened = game.call("lab_open_player", design)
        t.check("the real player opens the design", opened.get("ok") is True, opened)
        built = game.call("lab_build_beyond", design, "inserter", FAR[0], FAR[1])
        t.check("an inserter is placed far out in the outline", built.get("placed") is True, built)

        saved = game.call("lab_commit_player")
        t.check("a part on the outline's right side saves", "error" not in saved, saved)
        reopened = game.call("lab_open_player", design)
        t.check("the design opens for editing again afterwards", reopened.get("ok") is True, reopened)
        game.call("discard_player")
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)

    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
