"""What brings a player back from the remote view (for the return button). Usage: LB_INSTANCE=t python tools/remote_probe.py"""
import time

import integration_test as t
import player_test as pt


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        game.run("local p=game.players[1] p.set_controller{type=defines.controllers.remote, position={x=0,y=0}, surface=game.surfaces.nauvis}")
        time.sleep(1)
        print(game.run("local p=game.players[1] rcon.print(tostring(p.controller_type)..' char='..tostring(p.character)..' phys='..tostring(p.physical_controller_type)..' surf='..p.surface.name..' physsurf='..tostring(p.physical_surface and p.physical_surface.name))"))
        print(game.run("local p=game.players[1] rcon.print(tostring(pcall(function() p.exit_remote_view() end)))"))
        time.sleep(1)
        print(game.run("local p=game.players[1] rcon.print(tostring(p.controller_type)..' surf='..p.surface.name)"))
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
