"""The pictures of the help pages about conflicts and parameters (graphics/help/*.png), taken in the test instance's windowed client from a gear line
built as the tips-and-tricks scenes build it (the mod's simulation_* interface):

- conflict-map: a row of copies, one changed by hand where its blueprint changed too: its box amber, the part ringed, its warning button.
- conflict-merge: the visual merge window of that part.
- params-list: the parameters window of a cell whose recipe, machine, machine quality and an extra inserter are its parameters (the machine and an
  optional part are what the game's own parameters cannot do).
- params-values: the values window of one of its placements.
- params-map: the row of copies with different values.

A window is cut out by comparing a picture with it to the same picture without it.
Usage: python tools/media/shot_help_pictures.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import os
import pathlib
import sys

os.environ.setdefault("LB_INSTANCE", "t")

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

ROOT = _paths.ROOT
OUT = ROOT / "graphics" / "help"
SHOTS = t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "lb-help"


# The sizes of the pictures of windows, as data.lua declares them.
SIZES = {"conflict-merge": (940, 554), "params-values": (580, 384), "params-list": (1108, 616)}


def shot(game, name: str) -> pathlib.Path:
    path = SHOTS / f"{name}.png"
    path.unlink(missing_ok=True)
    game.run("game.take_screenshot({ player = game.players[1], by_player = game.players[1], show_gui = true, path = 'lb-help/%s.png', "
             "show_entity_info = true, daytime = 0 })" % name)
    t.wait_until(lambda: path.exists() and path.stat().st_size > 0, 20, 0.2)
    game.wait_ticks(20)
    return path


def window_cut(game, name: str, window: str, target: str, margin: int = 0) -> None:
    """The window `window` of the screen, cut out of a picture by what changes when it is hidden."""
    from PIL import Image, ImageChops
    with_window = Image.open(shot(game, name + "-with")).convert("RGB")
    game.run("game.players[1].gui.screen['%s'].visible = false" % window)
    without = Image.open(shot(game, name + "-without")).convert("RGB")
    game.run("game.players[1].gui.screen['%s'].visible = true" % window)
    # (what else changed, a belt that moved on, a corner of the screen, is a few pixels in a column or a row; the window is the longest run of
    # columns and of rows that changed across much of it)
    mask = ImageChops.difference(with_window, without).convert("L").point(lambda v: 255 if v > 12 else 0)
    pixels, width, height = mask.load(), mask.width, mask.height

    def run(counts, step):
        best, start = (0, 0), None
        for index, count in enumerate(counts + [0]):
            if count > 20 and start is None:
                start = index
            elif count <= 20 and start is not None:
                if index - start > best[1] - best[0]:
                    best = (start, index)
                start = None
        return best[0] * step, best[1] * step
    left, right = run([sum(1 for y in range(0, height, 4) if pixels[x, y]) for x in range(0, width, 2)], 2)
    top, bottom = run([sum(1 for x in range(0, width, 4) if pixels[x, y]) for y in range(0, height, 2)], 2)
    if right <= left or bottom <= top:
        raise RuntimeError(f"{name}: the window was not seen")
    # (at the size data.lua declares for its sprite: the cut can be a few pixels off from one run to the next; it is the window's top left corner
    # that is exact, the rest is cut or filled from the picture)
    size = SIZES[target]
    with_window.crop((left, top, left + size[0], top + size[1])).save(OUT / f"{target}.png")
    print(target, right - left, bottom - top, "saved as", size)


def view_cut(game, name: str, target: str, width: int, height: int) -> None:
    """The middle of the game view, `width` × `height` pixels."""
    from PIL import Image
    image = Image.open(shot(game, name)).convert("RGB")
    cx, cy = image.width // 2, image.height // 2
    image.crop((cx - width // 2, cy - height // 2, cx + width // 2, cy + height // 2)).save(OUT / f"{target}.png")
    print(target, width, height)


def sim(game, function: str, *args):
    """A simulation_* function of the mod's interface (they return plain values, not the test interface's JSON)."""
    rendered = "".join(", " + t.lua_value(arg) for arg in args)
    text = game.run("rcon.print(helpers.table_to_json({ remote.call('living-blueprints', '%s'%s) }))" % (function, rendered)).strip()
    values = json.loads(text) if text.startswith("[") or text.startswith("{") else None
    if values is None:
        raise RuntimeError(f"{function}: {text}")
    return values[0] if isinstance(values, list) and values else (values.get("1") if isinstance(values, dict) else None)


def line(game, x: int, y: int, name: str):
    corners = sim(game, "simulation_line", x, y, 4, True)
    area = {"left_top": {"x": corners[0]["x"] + 0.2, "y": corners[0]["y"] + 0.2},
            "right_bottom": {"x": corners[0]["x"] + 3.8, "y": corners[0]["y"] + 6.8}}
    blueprint = sim(game, "simulation_make", area, name)
    for corner in corners[1:]:
        sim(game, "simulation_place", blueprint, corner["x"], corner["y"])
    game.run("for _, g in pairs(game.surfaces[1].find_entities_filtered{type = 'entity-ghost'}) do g.revive() end")
    return blueprint, corners


def look(game, x: float, y: float, zoom: float) -> None:
    game.run("local p = game.players[1] p.teleport({%s, %s}) p.zoom = %s" % (x, y, zoom))
    game.wait_ticks(30)


def main() -> int:
    SHOTS.mkdir(parents=True, exist_ok=True)
    OUT.mkdir(parents=True, exist_ok=True)
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        game.run("game.forces.player.recipes['copper-cable'].enabled = true "
                 "game.surfaces[1].request_to_generate_chunks({0, 0}, 4) game.surfaces[1].force_generate_chunk_requests() "
                 "game.surfaces[1].build_checkerboard({{-60, -40}, {60, 60}}) "
                 "for _, e in pairs(game.surfaces[1].find_entities_filtered{area = {{-60, -40}, {60, 60}}, type = {'tree', 'simple-entity', 'cliff', 'fish'}}) do e.destroy() end "
                 "game.surfaces[1].destroy_decoratives({area = {{-60, -40}, {60, 60}}})")

        # ---- conflicts: the third copy's machine set to copper cable by hand, then the blueprint's machine replaced by a faster one
        blueprint, corners = line(game, -8, -24, "Gear cell")
        game.wait_ticks(60)
        third = corners[2]
        game.run("local m = game.surfaces[1].find_entities_filtered{type = 'assembling-machine', position = {%s, %s}}[1] m.set_recipe('copper-cable') "
                 "m.insert({name = 'copper-plate', count = 20})" % (third["x"] + 1.5, third["y"] + 3.5))
        ids = sim(game, "simulation_placements", blueprint)
        sim(game, "simulation_check", ids[2])
        sim(game, "simulation_swap", blueprint, "assembling-machine-1", "assembling-machine-2")
        game.wait_ticks(120)
        for placement in ids:
            sim(game, "simulation_check", placement)
        game.wait_ticks(30)
        look(game, 0, -21, 1.6)
        view_cut(game, "conflict-map", "conflict-map", 700, 300)
        game.call("merge_part_click", ids[2], False)
        game.wait_ticks(30)
        window_cut(game, "conflict-merge", "lb-merge-part", "conflict-merge")
        game.call("gui_click", "lb-merge-part-cancel")

        # ---- parameters: one cell, four parameters; copies with different values
        blueprint, corners = line(game, -8, 6, "Assembler cell")
        machine = sim(game, "simulation_part", blueprint, "assembling-machine-1")
        sim(game, "simulation_add", blueprint, "fast-inserter", 0.5, 5.5, 0)
        extra = [e for e in game.call("definition", blueprint)["elements"] if e.get("name") == "fast-inserter"]
        extra_id = extra[0]["id"] if extra and "id" in extra[0] else sim(game, "simulation_part", blueprint, "fast-inserter")
        sim(game, "simulation_parameters", blueprint, {
            "params": [
                {"id": "recipe", "name": "Recipe", "type": "recipe", "default": "iron-gear-wheel"},
                {"id": "machine", "name": "Machine", "type": "entity", "default": "assembling-machine-1"},
                {"id": "quality", "name": "Machine quality", "type": "quality", "default": "normal"},
                {"id": "extra", "name": "Second output inserter", "type": "boolean", "default": False},
            ],
            "bindings": {
                machine: {"sets": [{"path": "settings.recipe", "param": "recipe"}, {"path": "name", "param": "machine"},
                                   {"path": "quality", "param": "quality"}]},
                extra_id: {"when": [{"param": "extra", "op": "truthy"}]},
            },
        })
        game.wait_ticks(60)
        ids = sim(game, "simulation_placements", blueprint)
        sim(game, "simulation_values", ids[2], {"recipe": "copper-cable", "machine": "assembling-machine-2"})
        sim(game, "simulation_values", ids[3], {"recipe": "copper-cable", "machine": "assembling-machine-2", "extra": True})
        game.wait_ticks(120)
        # (what robots would do: the upgrades and the new parts built)
        game.run("local s = game.surfaces[1] for _, e in pairs(s.find_entities_filtered{to_be_upgraded = true}) do e.apply_upgrade() end "
                 "for _, e in pairs(s.find_entities_filtered{to_be_deconstructed = true}) do e.destroy() end "
                 "for _, g in pairs(s.find_entities_filtered{type = 'entity-ghost'}) do g.revive() end")
        for placement in ids:
            sim(game, "simulation_check", placement)
        game.wait_ticks(60)
        look(game, 0, 9, 1.6)
        view_cut(game, "params-map", "params-map", 700, 300)
        game.call("params_values_open", ids[3])
        game.wait_ticks(30)
        window_cut(game, "params-values", "lb-pp", "params-values")
        game.run("local f = game.players[1].gui.screen['lb-pp'] if f then f.destroy() end")
        game.call("lab_open_player", blueprint)
        game.wait_ticks(120)
        game.call("params_editor_open")
        # (at the machine, which is bound to the first three: its parts and what binds them are on the right; a height that fits the four)
        game.run("local f = game.players[1].gui.screen['lb-params'] for _, c in pairs(f.children) do if c.name == 'lb-pm-body' then "
                 "c.style.height = 440 end end")
        # (the click fills the window again, at that height: the list is as high as the lines that fit in it)
        game.call("gui_act", "lb-params", "lb-pm-edit", "click", None, 2)
        game.run("game.players[1].gui.screen['lb-params'].force_auto_center()")
        game.wait_ticks(30)
        window_cut(game, "params-list", "lb-params", "params-list")
    finally:
        rcon.close()
        t.stop_server()
        pt.stop_old_clients()
    return 0


if __name__ == "__main__":
    sys.exit(main())
