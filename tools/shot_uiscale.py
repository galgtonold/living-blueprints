"""Pictures of the mod's windows at a larger interface scale (the client's own setting, as a player sets it in Settings > Interface), to see what is
cut off or runs past the screen.
Usage: python tools/shot_uiscale.py [scale]   (default 2.0)   Output: screenshots/uiscale-<scale>-*.png
"""
import os
import pathlib
import sys
import time

os.environ.setdefault("LB_INSTANCE", "t")

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402
import screenshots as shots  # noqa: E402

shots.SHOTS = t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "lb-probe"
TEXT = pathlib.Path(__file__).with_name("data") / "formula_example.txt"
SCALE = next((a for a in sys.argv[1:] if a.replace(".", "").isdigit()), "2.0")

# (the client's config is made again at every start: the scale is added to it right after)
_made = t.instance_config


def with_scale(name, folder):
    path = _made(name, folder)
    if name == "config-client":
        text = path.read_text(encoding="utf-8")
        if "[interface]" not in text:
            path.write_text(text.rstrip("\n") + f"\n\n[interface]\nui-scale-mode=manual-pixels\ncustom-ui-scale={SCALE}\n", encoding="utf-8")
    return path


t.instance_config = with_scale


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    tag = SCALE.replace(".", "")
    try:
        pt.start_client()
        pt.wait_for_player(game)
        time.sleep(3)
        game.call("ensure_character")
        print("scale", game.run("rcon.print(game.players[1].display_scale .. ' ' .. game.players[1].display_resolution.width .. 'x' .. game.players[1].display_resolution.height)").strip())
        game.call("import_text", TEXT.read_text().strip())
        game.rcon.command("/lb-probe on")
        game.call("gui_click", "lb-toggle")
        shots.mark(game, f"uiscale-{tag}-01-main")
        game.call("gui_select_tab", 3)
        shots.mark(game, f"uiscale-{tag}-02-production")
        game.call("gui_click", "lb-help-open", {"page": "linked-blueprints"})
        shots.mark(game, f"uiscale-{tag}-03-help")
        game.run("local f = game.players[1].gui.screen['lb-help'] if f then f.destroy() end")
        game.call("gui_click", "lb-toggle")
        designs = {d["name"]: d for d in game.call("designs_overview")}
        first = sorted(designs.values(), key=lambda d: -d["parts"])[0]["id"]
        game.call("lab_open_player", first)
        # (with its panel, as an opening from the window has it)
        game.rcon.command("/sc __linked-blueprints__ package.loaded['__linked-blueprints__/runtime/gui.lua'].opened(game.players[1], true)")
        time.sleep(2)
        shots.mark(game, f"uiscale-{tag}-04-editor")
        print("banner", game.run("local b = game.players[1].gui.screen['lb-banner'] rcon.print(b and (serpent.line(b.location) .. ' visible ' .. tostring(b.visible) "
                                 ".. ' h ' .. tostring(b.style.maximal_height) .. ' w ' .. tostring(b.style.minimal_width)) or 'none')").strip())
        game.call("params_editor_open")
        shots.mark(game, f"uiscale-{tag}-05-parameters")
        print(shots.pick_pictures())
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
