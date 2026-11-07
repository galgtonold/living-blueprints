"""Right click on a contained design in the editing panel: does the design open?"""
import time

import integration_test as t
import player_test as pt

ORIGIN = 4000


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        game.run("game.surfaces.nauvis.request_to_generate_chunks({x=%d,y=%d}, 3) game.surfaces.nauvis.force_generate_chunk_requests()" % (ORIGIN, ORIGIN))
        game.call("clear_area", ORIGIN - 5, ORIGIN - 5, ORIGIN + 40, ORIGIN + 40)
        game.call("place", "transport-belt", ORIGIN + 4.5, ORIGIN + 4.5, 0)
        game.call("place", "transport-belt", ORIGIN + 5.5, ORIGIN + 4.5, 0)
        child = game.call("create_design", "Belt pair", ORIGIN + 4, ORIGIN + 4, ORIGIN + 8, ORIGIN + 8)["id"]
        game.call("clear_area", ORIGIN - 5, ORIGIN - 5, ORIGIN + 40, ORIGIN + 40)
        game.call("place", "inserter", ORIGIN + 4.5, ORIGIN + 4.5, 0)
        parent = game.call("create_design", "Inserter cell", ORIGIN + 4, ORIGIN + 4, ORIGIN + 8, ORIGIN + 8)["id"]
        game.call("link", parent, child, 6, 0, 0)
        game.call("link", parent, child, 10, 0, 0)
        game.call("link", parent, child, 14, 0, 0)
        print("open parent", game.call("lab_open_player", parent))
        game.call("rebuild_banner")
        time.sleep(2)
        print("components", game.call("lab_components"))
        print("names", game.call("gui_names", "lb-banner", "lb-peek-"))
        print("click", game.call("gui_click", "lb-peek-" + child, {"definition": child}, True))
        time.sleep(3)
        print("lab state", game.call("lab_state"))
        print("confirm up", game.run("rcon.print(game.players[1].gui.screen['lb-confirm'] and 1 or 0)"))
        print("child", child)
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    main()
