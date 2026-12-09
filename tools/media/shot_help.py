"""Pictures of the help window (taken by the game itself in the test instance's client).
Usage: python tools/media/shot_help.py   Output: screenshots/help-*.png
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import os
import sys
import time

os.environ.setdefault("LB_INSTANCE", "t")

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402
import screenshots as shots  # noqa: E402

shots.SHOTS = t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "lb-probe"


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        time.sleep(3)
        game.call("ensure_character")
        game.rcon.command("/lb-probe on")
        game.call("gui_click", "lb-toggle")
        game.call("gui_click", "lb-help-open", {"page": "living-blueprints"})
        shots.mark(game, "help-01-overview")
        # (the live scene a few seconds on: the copies being upgraded)
        game.wait_ticks(260)
        shots.mark(game, "help-01b-overview-later")
        for page in ("editor", "rates", "placements", "production", "parameters", "settings"):
            game.call("gui_click", "lb-help-page-" + page, {"page": page})
            shots.mark(game, "help-02-" + page)
        game.call("gui_click", "lb-help-page-placements", {"page": "placements"})
        # (scrolled down to the scene, and at the moment of the conflict)
        game.run("local function find(e) if e.type == 'scroll-pane' and e.style.name == 'scroll_pane_in_shallow_frame' then return e end "
                 "for _, c in pairs(e.children) do local r = find(c) if r then return r end end end "
                 "local p = find(game.players[1].gui.screen['lb-help']) if p then p.scroll_to_bottom() end")
        game.wait_ticks(400)
        shots.mark(game, "help-03-conflict-scene")
        # (the pictures of conflicts and parameters, each scrolled into view)
        for page, pictures in (("placements", ("conflict-map", "conflict-merge")), ("parameters", ("params-list", "params-values", "params-map"))):
            game.call("gui_click", "lb-help-page-" + page, {"page": page})
            for picture in pictures:
                game.run("local function find(e) if e.type == 'sprite' and e.sprite == 'lb-help-%s' then return e end "
                         "for _, c in pairs(e.children) do local r = find(c) if r then return r end end end "
                         "local function pane(e) if e.type == 'scroll-pane' and e.style.name == 'scroll_pane_in_shallow_frame' then return e end "
                         "for _, c in pairs(e.children) do local r = pane(c) if r then return r end end end "
                         "local w = game.players[1].gui.screen['lb-help'] local p, i = pane(w), find(w) if p and i then p.scroll_to_element(i, 'top-third') end" % picture)
                shots.mark(game, "help-04-" + picture)
        print(shots.pick_pictures())
    finally:
        rcon.close()
        t.stop_server()
        pt.stop_client()
    return 0


if __name__ == "__main__":
    sys.exit(main())
