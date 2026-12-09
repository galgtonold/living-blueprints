"""Pictures of the fluid figures and the machine efficiency (screenshots/fluid-*.png)."""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import sys
import time

import integration_test as t
import player_test as pt
import screenshots as shots

shots.SHOTS = t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "lb-probe"


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        time.sleep(3)
        game.call("ensure_character")
        game.call("create_definition", "fluidlab")
        game.call("lab_open_player", "fluidlab")
        time.sleep(3)
        o = game.call("lab_origin", "fluidlab")
        ox, oy = o["x"], o["y"]

        def put(name, x, y, fluid=None, recipe=None):
            lua = ("local s=game.surfaces['living-blueprints-lab'] local f=game.players[1].force "
                   f"local e=s.create_entity{{name='{name}', position={{x={ox + x},y={oy + y}}}, force=f}} ")
            if fluid:
                lua += f"e.set_infinity_pipe_filter({{name='{fluid}', percentage=1, mode='at-least'}}) "
            if recipe:
                lua += f"e.set_recipe('{recipe}') "
            game.run(lua)

        put("chemical-plant", 30.5, 30.5, recipe="light-oil-cracking")
        put("lb-infinity-pipe", 29.5, 28.5, fluid="water")
        put("lb-infinity-pipe", 31.5, 28.5, fluid="light-oil")
        put("lb-infinity-pipe", 29.5, 32.5)
        put("chemical-plant", 40.5, 30.5, recipe="light-oil-cracking")
        put("lb-infinity-pipe", 39.5, 28.5, fluid="water")
        put("lb-infinity-pipe", 39.5, 32.5)
        game.rcon.command("/lb-probe on")
        game.run(f"game.players[1].teleport({{x={ox + 36}, y={oy + 30}}}, 'living-blueprints-lab')")
        game.rcon.command("/c game.players[1].zoom = 1.2")
        time.sleep(8)
        shots.mark(game, "fluid-01-figures")
        game.call("gui_click", "lb-efficiency")
        time.sleep(8)
        shots.mark(game, "fluid-02-efficiency")
        print(shots.pick_pictures())
    finally:
        rcon.close()
        t.stop_server()
        pt.stop_client()
    return 0


if __name__ == "__main__":
    sys.exit(main())
