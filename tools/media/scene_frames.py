"""Frames of the mod's moving scenes, one a second, on a contact sheet per scene (screenshots/frames-<scene>.png), to look at a scene as a sequence:
does every second follow from the one before, is what it shows a sensible way of working.

- The tips-and-tricks simulations (simulations/*.lua), run as tools/tests/simulation_test.py runs them; each frame is the simulation camera's view (where
  its camera is put, or its player), at its zoom, with a yellow ring where its cursor is.
- The scenes of the help window (runtime/gui/help_scenes.lua), with the window open at the page that shows the scene; each frame is what the window's
  camera shows.

Usage: python tools/media/scene_frames.py [scene ...] [--seconds N]     scenes: linked-copies first-blueprint production conflicts parameters
                                                                          help-copies help-conflict help-parameters
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import os
import pathlib
import re
import shutil
import sys

os.environ.setdefault("LB_INSTANCE", "t")

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402
import simulation_test as sim  # noqa: E402

ROOT = _paths.ROOT
OUT = ROOT / "screenshots"
FRAMES = t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "lb-frames"
TIPS = ["linked-copies", "first-blueprint", "production", "conflicts", "parameters"]
HELP = {"help-copies": ("living-blueprints", "copies"), "help-conflict": ("placements", "conflict"), "help-parameters": ("parameters", "parameters")}
# (the tips window shows its simulation about this large)
TIP_VIEW = (880, 500)


def follow(game, name: str, seconds: int, view: str) -> None:
    """Every second a picture: `view` is Lua giving `surface, position, zoom, width, height` (and may draw a ring for a moment)."""
    game.run("storage.frames = { n = 0, name = %s, until_tick = game.tick + %d } "
             "script.on_nth_tick(60, function(e) local f = storage.frames if not f or e.tick > f.until_tick then return end f.n = f.n + 1 "
             "local surface, position, zoom, width, height, alt = (function() %s end)() "
             "game.take_screenshot({ player = game.players[1], surface = surface, position = position, zoom = zoom, resolution = { width, height }, "
             "path = 'lb-frames/' .. f.name .. '-' .. string.format('%%03d', f.n) .. '.png', show_entity_info = alt or false, daytime = 0 }) end) "
             "rcon.print('ok')" % (sim.lua_string(name), seconds * 60 + 30, view))
    game.wait_ticks(seconds * 60 + 90)
    game.run("storage.frames = nil")


# (the stand-in keeps what the scene sets of its camera, see simulation_test.STAND_IN: storage.sim_view)
TIP_CAMERA = (
    "local v = storage.sim_view or {} local p = game.players[1] "
    "local at = v.camera_position or (v.camera_player and v.camera_player.valid and v.camera_player.position) or p.position "
    "if v.cursor then rendering.draw_circle({ color = { 1, 0.85, 0.1 }, radius = 0.4, width = 4, target = v.cursor, surface = p.surface, "
    "time_to_live = 30 }) end "
    "return game.surfaces[v.camera_surface_index or (v.camera_player and v.camera_player.valid and v.camera_player.surface.index) or 1], at, "
    "(v.camera_zoom or 1) * 0.85, %d, %d, v.camera_alt_info" % TIP_VIEW
)


def help_camera(scene: str) -> str:
    text = (ROOT / "runtime" / "gui/help_scenes.lua").read_text(encoding="utf-8")
    surface = re.search(r'local SURFACE = "([^"]+)"', text).group(1)
    spec = re.search(scene + r" = \{ x = [-\d.]+, y = [-\d.]+, cells = \d+, camera = \{ x = ([-\d.]+), y = ([-\d.]+) \}, zoom = ([\d.]+), "
                     r"width = (\d+), height = (\d+)", text)
    x, y, zoom, width, height = spec.groups()
    return f"return game.surfaces['{surface}'], {{ x = {x}, y = {y} }}, {zoom}, {width}, {height}, false"


def sheet(name: str) -> pathlib.Path | None:
    from PIL import Image, ImageDraw
    files = sorted(FRAMES.glob(f"{name}-*.png"))
    if not files:
        return None
    first = Image.open(files[0])
    width = 440
    height = int(first.height * width / first.width)
    columns = 4
    rows = (len(files) + columns - 1) // columns
    out = Image.new("RGB", (columns * (width + 6), rows * (height + 22)), (20, 20, 20))
    draw = ImageDraw.Draw(out)
    for index, path in enumerate(files):
        image = Image.open(path).convert("RGB").resize((width, height))
        x, y = (index % columns) * (width + 6), (index // columns) * (height + 22)
        out.paste(image, (x, y + 20))
        draw.text((x + 4, y + 4), f"{index + 1} s", fill=(255, 220, 120))
    OUT.mkdir(exist_ok=True)
    target = OUT / f"frames-{name}.png"
    out.save(target)
    return target


def main() -> int:
    args = sys.argv[1:]
    seconds = int(args[args.index("--seconds") + 1]) if "--seconds" in args else 0
    wanted = [a for a in args if a in TIPS or a in HELP] or TIPS + list(HELP)
    shutil.rmtree(FRAMES, ignore_errors=True)
    made = []
    for name in wanted:
        rcon = t.start_server()
        game = t.Game(rcon)
        try:
            pt.start_client()
            pt.wait_for_player(game)
            if name in TIPS:
                sim.run(game, name)
                follow(game, name, seconds or 40, TIP_CAMERA)
            else:
                page, scene = HELP[name]
                game.call("gui_click", "lb-help-open", {"page": page})
                game.wait_ticks(30)
                follow(game, name, seconds or 30, help_camera(scene))
            made.append(sheet(name))
        finally:
            try:
                rcon.close()
            except Exception:
                pass
            t.stop_server()
            pt.stop_old_clients()
    print("\n".join(str(path) for path in made if path))
    return 0


if __name__ == "__main__":
    sys.exit(main())
