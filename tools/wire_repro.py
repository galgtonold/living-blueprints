"""A blueprint string (file) imported, opened and wired up: what the wire-up says. Usage: LB_INSTANCE=t python tools/wire_repro.py <file>"""
import sys
import time

import integration_test as t
import player_test as pt


def main() -> int:
    text = open(sys.argv[1]).read().strip()
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        game.call("import_text", text)
        design = game.call("designs_overview")[0]["id"]
        print("open", game.call("lab_open_player", design))
        time.sleep(4)
        print("wire", game.call("wire_run"))
        time.sleep(8)
        print("wire again", game.call("wire_run"))
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
