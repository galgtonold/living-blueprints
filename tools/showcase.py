"""The mod portal's gallery pictures and the showcase video, made the same way every time.

Its own instance (`v`: own ports, config and client folder, so the tests, the play game and the sample game are untouched) with its own copy of
the mod (taken at start, see snapshot_mod). A small factory is laid out on clean grass from the fixture blueprints (tools/fixtures), each blueprint
placed several times, and the scenes are played through the test interface as a player would: the pictures and the video's frames are taken by
the game itself (the client renders 2560x1440; the pictures are scaled to 1920x1080). See tools/TESTING.md, "Gallery and video".

Usage: python tools/showcase.py world      start the game and lay out the factory, and leave it running (to look at, or for `gallery`/`video`)
       python tools/showcase.py gallery    the pictures, into docs/images/gallery (starts the game when it isn't running)
       python tools/showcase.py video      the video, into docs/video/showcase.mp4 (needs ffmpeg)
       python tools/showcase.py stop       stop the game
"""
import os
import pathlib
import shutil
import subprocess
import sys
import time

os.environ["LB_INSTANCE"] = "v"
os.environ.setdefault("LB_WINDOW_SIZE", "1920x1080")

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parent.parent
FIXTURES = ROOT / "tools" / "fixtures"
OUTPUT = t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "lb-showcase"
GALLERY = ROOT / "docs" / "images" / "gallery"
WIDTH, HEIGHT = 2560, 1440  # (the client's window; the gallery's pictures are scaled to 1920x1080)
SCALE = WIDTH / 1920  # (a world picture's zoom is given for 1920 pixels across)

# The factory: the area it stands on, and each blueprint (a fixture) with where its placements go (the centre of each).
AREA = (-40, -50, 260, 160)
FACTORY = [
    ("steel_smelter.txt", [(0, 0), (14, 0), (28, 0), (42, 0)]),
    ("science_red_green.txt", [(80, -14), (80, 10)]),
    ("military_science.txt", [(71, 27)]),
    ("red_circuit_loop.txt", [(150, -14), (150, 10)]),
    ("smelter_array.txt", [(0, 42), (14, 42), (28, 42), (42, 42)]),
]
# Values of the placements that differ from the blueprint's (the smelt cell's "speed": yellow belts and stone furnaces, or red and steel).
VALUES = {("smelter_array.txt", 1): {"p4": "red"}, ("smelter_array.txt", 3): {"p4": "red"}}
# Folders and descriptions, as a player would sort the library.
LIBRARY = {
    "steel_smelter.txt": ("Smelting", "Steel from iron plates, 48 furnaces in a column."),
    "smelter_array.txt": ("Smelting", "A small smelting cell. Choose yellow or red: belts, furnaces and poles follow."),
    "science_red_green.txt": ("Science", "Red and green science from plates."),
    "military_science.txt": ("Science", "Military science, with its own ammunition."),
    "red_circuit_loop.txt": ("Circuits", "Advanced circuits with their copper cable and plastic fed in."),
}


def running() -> bool:
    try:
        rcon = t.Rcon("127.0.0.1", t.RCON_PORT, t.RCON_PASSWORD, timeout=5)
        rcon.close()
        return True
    except (ConnectionError, OSError):
        return False


def attach() -> t.Game:
    return t.Game(t.Rcon("127.0.0.1", t.RCON_PORT, t.RCON_PASSWORD, timeout=60))


def snapshot_mod() -> None:
    """The instance's own copy of the mod (.itest/mods-v), as of the last commit: a game of the repository's files themselves breaks when they
    are edited while it starts (the client then loads other scripts than the server: a script mismatch), or plays half-done work."""
    import io
    import tarfile
    mods = t.ITEST / "mods-v"
    target = mods / "linked-blueprints_0.1.0"
    shutil.rmtree(target, ignore_errors=True)
    target.mkdir(parents=True)
    # (the last commit's files, not the working tree's: what is being edited in the folder may be half done)
    paths = ["info.json", "control.lua", "data.lua", "data-final-fixes.lua", "settings.lua", "thumbnail.png", "changelog.txt",
             "core", "runtime", "locale", "graphics", "simulations"]
    tracked = subprocess.run(["git", "-C", str(ROOT), "ls-tree", "--name-only", "HEAD"], capture_output=True, text=True, check=True).stdout.split()
    archive = subprocess.run(["git", "-C", str(ROOT), "archive", "--format=tar", "HEAD"] + [p for p in paths if p in tracked],
                             capture_output=True, check=True).stdout
    with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
        tar.extractall(target, filter="data")
    probe = mods / "lb-screenshot-probe_0.1.0"
    if not probe.exists():
        subprocess.run(["cmd", "/c", "mklink", "/J", str(probe), str(t.ITEST / "mods" / "lb-screenshot-probe_0.1.0")], check=True,
                       capture_output=True)
    for name in ("mod-list.json", "mod-settings.dat"):
        shutil.copyfile(t.ITEST / "mods" / name, mods / name)
    t.MODS = mods


def start() -> t.Game:
    if running():
        return attach()
    snapshot_mod()
    game = t.Game(t.start_server())
    pt.start_client()
    pt.wait_for_player(game)
    game.wait_ticks(60)
    return game


def clean_view(game: t.Game, gui: bool = True) -> None:
    """The player's screen without what a picture doesn't need: no minimap, research note, quickbar or shortcut bar."""
    game.run("local p = game.players[1] local v = p.game_view_settings "
             "v.show_minimap = false v.show_research_info = false v.show_quickbar = false v.show_shortcut_bar = false "
             "v.show_side_menu = false v.show_alert_gui = false v.show_controller_gui = false v.show_crafting_queue = false "
             "v.show_tool_bar = false v.show_hotkey_suggestions = false v.show_surface_list = false "
             "p.game_view_settings = v")


def lay_ground(game: t.Game) -> None:
    x1, y1, x2, y2 = AREA
    game.run("local s = game.surfaces.nauvis s.always_day = true "
             f"s.request_to_generate_chunks({{{(x1 + x2) // 2}, {(y1 + y2) // 2}}}, {max(x2 - x1, y2 - y1) // 64 + 2}) "
             "s.force_generate_chunk_requests()")
    game.call("clear_area", x1, y1, x2, y2)
    game.run(f"local s = game.surfaces.nauvis local tiles = {{}} for x = {x1}, {x2} do for y = {y1}, {y2} do "
             "tiles[#tiles + 1] = { name = 'grass-1', position = { x, y } } end end s.set_tiles(tiles) "
             f"s.destroy_decoratives({{ area = {{ {{ {x1}, {y1} }}, {{ {x2}, {y2} }} }} }})")


def build_factory(game: t.Game) -> dict:
    """Every blueprint of FACTORY imported and placed where it goes, built (the plans revived, as robots would), fed and powered: the name of each
    blueprint by fixture, and the placements."""
    import flow_validation as fv
    game.call("ensure_character")
    designs = {}
    for fixture, spots in FACTORY:
        design = game.call("import_text", (FIXTURES / fixture).read_text().strip())["ids"][-1]
        designs[fixture] = design
        for number, (x, y) in enumerate(spots):
            game.run(f"game.players[1].teleport({{x={x}, y={y - 30}}})")
            game.call("clear_cursor")
            game.call("give", design)
            game.call("place_from_cursor", x + 0.5, y + 0.5, 0)
            game.wait_ticks(5)
        # (values by where the placement stands: the placements in the order of their spots)
        own = sorted((i for i in game.call("instances") if i["definition"] == design), key=lambda i: (i["anchor"]["y"], i["anchor"]["x"]))
        ordered = sorted(range(len(spots)), key=lambda k: (spots[k][1], spots[k][0]))
        for rank, number in enumerate(ordered):
            if (fixture, number) in VALUES and rank < len(own):
                sim(game, "simulation_values", own[rank]["id"], VALUES[(fixture, number)])
                game.wait_ticks(30)
    game.call("clear_cursor")
    # (what robots would do with the values' changes: the upgrades made)
    game.run("for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{to_be_upgraded = true}) do e.apply_upgrade() end")
    refuel(game)
    x1, y1, x2, y2 = AREA
    game.run(f"for _ = 1, 3 do for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{{area = {{{{{x1}, {y1}}}, {{{x2}, {y2}}}}}, "
             "type = 'entity-ghost'}) do g.revive({ raise_revive = true }) end end")
    game.wait_ticks(10)
    placed = game.call("instances")
    for instance in placed:
        box = game.call("map_outlines", instance["id"])["tile"]
        area = [[box["left"], box["top"]], [box["right"], box["bottom"]]]
        externals = game.call("fv_externals", box["left"], box["top"], box["right"], box["bottom"])
        furnaces = game.run(f"rcon.print(tostring(game.surfaces.nauvis.count_entities_filtered{{area = {{{{{box['left']}, {box['top']}}}, "
                            f"{{{box['right']}, {box['bottom']}}}}}, type = 'furnace'}}))").strip()
        fed = fv.feed(game, area, externals if isinstance(externals, list) else [], {"stone-furnace": 1} if furnaces != "0" else {})
        game.call("fv_power", box["left"], box["top"], box["right"], box["bottom"])
        game.call("fv_power_gaps", box["left"] - 3, box["top"] - 3, box["right"] + 3, box["bottom"] + 3)
        print(instance["definition"], instance["id"], "fed" if "skipped" not in fed else fed["skipped"])
    return {"designs": designs, "placements": placed}


def refuel(game: t.Game) -> None:
    """Fuel in every furnace and boiler of the factory (an upgraded furnace starts empty)."""
    x1, y1, x2, y2 = AREA
    game.call("fv_fuel", x1, y1, x2, y2)


def sim(game: t.Game, function: str, *args):
    """A simulation_* function of the mod's interface (see tools/shot_help_pictures.py)."""
    import json
    rendered = "".join(", " + t.lua_value(arg) for arg in args)
    text = game.run("rcon.print(helpers.table_to_json({ remote.call('linked-blueprints', '%s'%s) }))" % (function, rendered)).strip()
    values = json.loads(text) if text[:1] in "[{" else None
    if values is None:
        raise RuntimeError(f"{function}: {text}")
    return values[0] if isinstance(values, list) and values else (values.get("1") if isinstance(values, dict) else None)


def picture(game: t.Game, name: str, gui: bool = True, position=None, zoom: float = 1.0, alt: bool = False) -> pathlib.Path:
    """A picture by the game: the player's screen with the windows open, looking where camera() or editor_look() set the view (the player's own
    zoom, set by a script, doesn't reach the client's screen: the view is given to the picture), or the world alone at `position` and `zoom`."""
    target = OUTPUT / f"{name}.png"
    target.unlink(missing_ok=True)
    veil(game)
    if gui:
        game.run("local p, v = game.players[1], storage.view "
                 "game.take_screenshot({ player = p, by_player = p, show_gui = true, position = v and { v.x, v.y } or nil, zoom = v and v.z or nil, "
                 f"path = 'lb-showcase/{name}.png', daytime = 0 }})")
    else:
        x, y = position
        game.run(f"game.take_screenshot({{ player = game.players[1], by_player = game.players[1], surface = game.surfaces.nauvis, "
                 f"position = {{ {x}, {y} }}, zoom = {zoom}, resolution = {{ {WIDTH}, {HEIGHT} }}, show_entity_info = {str(alt).lower()}, "
                 f"path = 'lb-showcase/{name}.png', daytime = 0, anti_alias = true }})")
    t.wait_until(lambda: target.exists() and target.stat().st_size > 0, 60, 0.5)
    game.wait_ticks(10)
    return target


def veil(game: t.Game) -> None:
    """An empty widget over the whole screen, on top: the client's mouse rests on it, so no button under the mouse shows its tooltip in a
    picture."""
    game.run("local s = game.players[1].gui.screen local v = s['showcase-veil'] "
             "if not v then v = s.add{ type = 'empty-widget', name = 'showcase-veil' } v.style.width = 4000 v.style.height = 3000 end "
             "v.location = { 0, 0 } v.bring_to_front()")
    game.wait_ticks(3)


def camera(game: t.Game, x: float, y: float, zoom: float) -> None:
    """The player's view on (x, y) at `zoom` (for 1920 pixels across), without a character in the way: the character is parked in a corner of the
    world and the player looks on as god controller."""
    x1, y1, _, _ = AREA
    game.run("local p = game.players[1] if p.controller_type == defines.controllers.character then "
             f"p.character.teleport({{{x1 + 2}, {y1 + 2}}}) p.set_controller({{ type = defines.controllers.god }}) end "
             f"if p.surface.name ~= 'nauvis' then return end p.teleport({{{x}, {y}}}) storage.view = {{ x = {x}, y = {y}, z = {zoom * SCALE} }}")
    game.wait_ticks(20)


def screen_has(game: t.Game, name: str) -> bool:
    return game.run(f"rcon.print(tostring(game.players[1].gui.screen['{name}'] ~= nil))").strip() == "true"


def on_nauvis(game: t.Game) -> bool:
    return game.run("rcon.print(tostring(game.players[1].surface.name == 'nauvis'))").strip() == "true"


def main_window(game: t.Game, tab=None) -> None:
    """The mod's window open (at `tab`: 1 blueprints, 2 placements, 3 production)."""
    if not screen_has(game, "lb-frame"):
        game.call("gui_click", "lb-toggle")
    if tab:
        game.call("gui_select_tab", tab)
    game.wait_ticks(20)


def close_windows(game: t.Game) -> None:
    game.run("for _, name in pairs({'lb-frame', 'lb-dashboard', 'lb-pp', 'lb-merge-part'}) do "
             "local f = game.players[1].gui.screen[name] if f then f.destroy() end end")


def place_window(game: t.Game, name: str, x: int, y: int) -> None:
    game.run(f"local f = game.players[1].gui.screen['{name}'] if f then f.location = {{{x}, {y}}} end")
    game.wait_ticks(5)


def edit(game: t.Game, design: str) -> None:
    """The blueprint opened in the editor from its button in the window, as a player opens it (with the character: the editor doesn't open
    for a player looking on as god controller)."""
    game.run("local p = game.players[1] if p.controller_type == defines.controllers.god then "
             "local c = game.surfaces.nauvis.find_entities_filtered{type = 'character'}[1] "
             "if c then p.set_controller({ type = defines.controllers.character, character = c }) end end")
    main_window(game, 1)
    game.call("gui_click", "lb-open-def", {"definition": design})
    # (a large blueprint opens in stages: it is open once the last is done)
    if not t.wait_until(lambda: (lambda o: o.get("open") and not o.get("opening"))(game.call("lab_opening")), 120, 0.5):
        raise RuntimeError("the editor did not open")
    game.wait_ticks(120)


def has_button(game: t.Game, name: str) -> bool:
    return game.run(f"local function find(e) if e.name == '{name}' then return true end for _, c in pairs(e.children) do "
                    "if find(c) then return true end end end rcon.print(tostring(find(game.players[1].gui.screen) or false))").strip() == "true"


def leave_editor(game: t.Game, save: bool) -> None:
    """Out of the editor by its own buttons: Save changes (and Save in the question that names the placements it updates), or Close (and Discard,
    when it asks)."""
    game.call("gui_click", "lb-commit" if save else "lb-discard")
    game.wait_ticks(15)
    for button in (("lb-do-commit",) if save else ("lb-do-discard",)):
        if has_button(game, button):
            game.call("gui_click", button)
    t.wait_until(lambda: on_nauvis(game) and not screen_has(game, "lb-banner"), 120, 0.5)
    game.wait_ticks(120)  # (the view back where it was before the editor, which the game settles a moment after)
    close_windows(game)


def editor_box(game: t.Game) -> tuple:
    text = game.rcon.command("/sc __linked-blueprints__ local o = storage.lb.lab.open[1] local b = o and o.box "
                             "rcon.print(b and (b.left .. ',' .. b.top .. ',' .. b.right .. ',' .. b.bottom) or '')").strip()
    return tuple(float(v) for v in text.split(","))


def editor_look(game: t.Game, screen_x: int, zoom: float) -> None:
    """The editor's view: the blueprint's middle at `screen_x` pixels from the left (of WIDTH), at `zoom` (for 1920 across)."""
    left, top, right, bottom = editor_box(game)
    real = zoom * SCALE
    x = (left + right) / 2 + (WIDTH / 2 - screen_x) / (32 * real)
    game.run(f"local p = game.players[1] p.teleport({{{x}, {(top + bottom) / 2}}}) storage.view = {{ x = {x}, y = {(top + bottom) / 2}, z = {real} }}")
    game.wait_ticks(20)


def figures_ready(game: t.Game) -> None:
    game.call("flow_refresh_now")
    t.wait_until(lambda: game.last_flow_report().get("machines") and not (game.last_flow_report().get("debug") or {}).get("job"), 300)
    game.wait_ticks(60)


def keep(path: pathlib.Path, name: str) -> pathlib.Path:
    """A picture into the gallery, at 1920x1080."""
    from PIL import Image
    GALLERY.mkdir(parents=True, exist_ok=True)
    target = GALLERY / f"{name}.png"
    Image.open(path).convert("RGB").resize((1920, 1080), Image.LANCZOS).save(target, optimize=True)
    print("gallery:", target.name)
    return target


def placements_of(game: t.Game, design: str) -> list:
    return [i["id"] for i in game.call("instances") if i["definition"] == design]


def gallery(game: t.Game, designs: dict) -> None:
    for old in GALLERY.glob("*.png"):
        old.unlink()
    clean_view(game)
    close_windows(game)
    game.wait_ticks(600)  # (the factory running a while: belts full, machines at work)

    # 1. The factory: every placement in its box, green as long as it is as its blueprint says.
    keep(picture(game, "overview", gui=False, position=(52, 11), zoom=0.42 * SCALE), "01-placements")

    # 2. A blueprint in the editor with Wire up's test parts: what each machine does, and what holds the blueprint back.
    edit(game, designs["science_red_green.txt"])
    game.call("gui_click", "lb-wire")
    game.wait_ticks(120)
    figures_ready(game)
    game.call("gui_click", "lb-dashboard-open")
    game.wait_ticks(30)
    place_window(game, "lb-dashboard", WIDTH - 850, 190)
    editor_look(game, 1105, 0.95 / SCALE)
    keep(picture(game, "editor"), "02-production-in-the-editor")
    leave_editor(game, save=False)

    # 3. Parameters: the smelt cell placed four times, yellow and red, and the window of one placement's values.
    cells = placements_of(game, designs["smelter_array.txt"])
    camera(game, 14.5, 42, 1.35)
    game.call("params_values_open", cells[1])
    game.wait_ticks(20)
    place_window(game, "lb-pp", WIDTH - 760, 160)
    keep(picture(game, "parameters"), "03-parameters")
    close_windows(game)

    # 4. Change it once: the steel smelter's stone furnaces made steel furnaces in the editor. A player built a chest in place of a furnace in the
    # last column by hand, so that one has a conflict.
    smelters = placements_of(game, designs["steel_smelter.txt"])
    game.run("local s = game.surfaces.nauvis local f = s.find_entities_filtered{name = 'stone-furnace', area = {{37, -26}, {49, -15}}}[1] "
             "local at = f.position f.destroy({ raise_destroy = true }) "
             "s.create_entity{name = 'wooden-chest', position = at, force = 'player', raise_built = true}")
    game.wait_ticks(60)
    edit(game, designs["steel_smelter.txt"])
    furnaces = game.run("local r = {} for _, f in pairs(game.players[1].surface.find_entities_filtered{name = 'stone-furnace'}) do "
                        "r[#r + 1] = f.position.x .. ',' .. f.position.y end rcon.print(table.concat(r, ' '))").split()
    for spot in furnaces:
        x, y = spot.split(",")
        game.call("lab_replace", float(x), float(y), "steel-furnace")
    game.wait_ticks(30)
    leave_editor(game, save=True)
    game.wait_ticks(120)
    keep(picture(game, "upgrade", gui=False, position=(21, -9), zoom=1.0 * SCALE), "04-change-once")

    # 5. The conflict: the three pictures of the merge, the blueprint's, the result of the choice, and what is there.
    camera(game, 38, -14, 1.1)
    game.call("merge_part_click", smelters[-1], False)
    game.wait_ticks(40)
    keep(picture(game, "conflict"), "05-conflict")
    game.call("gui_click", "lb-merge-part-cancel")
    close_windows(game)
    # (the robots' work: the furnaces upgraded)
    game.run("for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{to_be_upgraded = true}) do e.apply_upgrade() end")
    refuel(game)
    game.wait_ticks(60)

    # 6. The whole factory's production, added up from every placement.
    camera(game, 60, 9, 0.6)
    main_window(game, 3)
    keep(picture(game, "production"), "06-production")
    close_windows(game)

    # 7. The library, sorted into folders with descriptions.
    for fixture, (folder, description) in LIBRARY.items():
        edit(game, designs[fixture])
        game.call("lab_meta", None, description, None)
        game.call("lab_set_group", folder)
        leave_editor(game, save=True)
    camera(game, 60, 9, 0.6)
    main_window(game, 1)
    keep(picture(game, "library"), "07-library")
    close_windows(game)

    # 8. The factory again, with the conflict waiting in its amber box.
    keep(picture(game, "overview-conflict", gui=False, position=(52, 11), zoom=0.42 * SCALE), "08-placements-after")


# ---- the video ----------------------------------------------------------------------------------------------------------------------------------

VIDEO = ROOT / "docs" / "video"
FRAMES = t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "lb-video"
FPS = 30
# Roboports for the video's robots: where each stands (with its pole and power source beside it) and what its storage chest holds for the
# blueprint's changes (the steel furnaces of the steel smelter; the red smelt cell's furnaces, belts and poles).
ROBOPORTS = [(-8, 0), (56, 38)]  # (a roboport builds 55 tiles each way: the first reaches all four columns, x up to 47)
STOCK = {"steel-furnace": 300, "fast-transport-belt": 400, "medium-electric-pole": 50}

# The recorder: every `every` ticks while on, the player's screen as a numbered picture; and the camera, moved smoothly from where it is to a
# point and zoom over some ticks.
RECORDER = r'''
storage.rec = storage.rec or { n = 0, on = false, every = 2 }
script.on_event(defines.events.on_tick, function(e)
  local p = game.players[1]
  local c = storage.cam
  if c then
    local f = math.min(1, (e.tick - c.start) / c.ticks)
    local s = f * f * (3 - 2 * f)
    storage.view = { x = c.x1 + (c.x2 - c.x1) * s, y = c.y1 + (c.y2 - c.y1) * s, z = c.z1 * (c.z2 / c.z1) ^ s }
    if f >= 1 then storage.cam = nil end
  end
  local r, v = storage.rec, storage.view
  if r.on and p and e.tick %% r.every == 0 then
    r.n = r.n + 1
    game.take_screenshot({ player = p, by_player = p, show_gui = true, position = v and { v.x, v.y } or nil, zoom = v and v.z or nil,
      path = string.format('lb-video/%%05d.jpg', r.n), quality = 94, daytime = 0 })
  end
end)
rcon.print('ok')
'''


def recording(game: t.Game, on: bool, every: int = 2) -> int:
    """Recording on or off (a picture every `every` ticks: 2 is real time at 30 frames a second, more is faster); the number of the last frame.
    Off waits until the client has written every picture asked for: it draws them a little after their tick, so what the script does next
    would otherwise show in the last ones."""
    last = int(game.run(f"storage.rec.on = {str(on).lower()} storage.rec.every = {every} rcon.print(tostring(storage.rec.n))").strip())
    if not on:
        t.wait_until(lambda: frame_count() >= last, 120, 0.25)
        time.sleep(0.5)  # (the last picture whole on disk)
    return last


def glide(game: t.Game, x: float, y: float, zoom: float, ticks: int, wait: bool = True) -> None:
    """The camera moved smoothly to (x, y) at `zoom` (for 1920 across) over `ticks`."""
    game.run(f"local v = storage.view storage.cam = {{ start = game.tick, ticks = {ticks}, x1 = v.x, y1 = v.y, "
             f"x2 = {x}, y2 = {y}, z1 = v.z, z2 = {zoom * SCALE} }}")
    if wait:
        game.wait_ticks(ticks + 2)


def robots(game: t.Game) -> None:
    """Roboports with construction robots and a storage chest of what the changes will need, each with its own power."""
    for x, y in ROBOPORTS:
        game.run(f"local s = game.surfaces.nauvis local f = game.forces.player "
                 f"local port = s.create_entity{{name = 'roboport', position = {{{x}, {y}}}, force = f, raise_built = false}} "
                 f"port.insert({{name = 'construction-robot', count = 60}}) "
                 f"s.create_entity{{name = 'small-electric-pole', position = {{{x - 2.5}, {y - 2.5}}}, force = f}} "
                 f"local source = s.create_entity{{name = 'electric-energy-interface', position = {{{x - 4}, {y - 1}}}, force = f}} "
                 f"source.electric_buffer_size = 1e12 source.power_production = 1e12 / 60 source.power_usage = 0 "
                 f"local chest = s.create_entity{{name = 'storage-chest', position = {{{x - 0.5}, {y + 3.5}}}, force = f}} "
                 + " ".join(f"chest.insert({{name = '{name}', count = {count}}})" for name, count in STOCK.items()) +
                 f" s.create_entity{{name = 'storage-chest', position = {{{x + 1.5}, {y + 3.5}}}, force = f}}")


def frame_count() -> int:
    return len(list(FRAMES.glob("*.jpg")))


def captions_and_cards(marks: list, out: pathlib.Path) -> int:
    """Every recorded frame scaled to 1920x1080 with the caption of its part, between a title card and an end card; the number of frames."""
    from PIL import Image, ImageDraw, ImageFilter, ImageFont
    fonts = pathlib.Path("C:/Windows/Fonts")
    bold = lambda size: ImageFont.truetype(str(fonts / "segoeuib.ttf"), size)  # noqa: E731
    regular = lambda size: ImageFont.truetype(str(fonts / "segoeui.ttf"), size)  # noqa: E731
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(parents=True)
    n = 0

    def write(image):
        nonlocal n
        n += 1
        image.save(out / f"{n:05d}.jpg", quality=93)

    def card(title, line, seconds):
        icon = Image.open(ROOT / "docs" / "images" / "thumbnail-large.png").convert("RGB").resize((360, 360), Image.LANCZOS)
        base = Image.new("RGB", (1920, 1080), (24, 23, 21))
        base.paste(icon, ((1920 - 360) // 2, 230))
        draw = ImageDraw.Draw(base)
        for text, font, y, color in ((title, bold(84), 640, (240, 236, 228)), (line, regular(40), 760, (255, 186, 80))):
            width = draw.textlength(text, font=font)
            draw.text(((1920 - width) / 2, y), text, font=font, fill=color)
        frames = int(seconds * FPS)
        for k in range(frames):
            # (in and out of black over half a second)
            fade = min(1.0, k / (FPS / 2), (frames - 1 - k) / (FPS / 2))
            write(Image.blend(Image.new("RGB", base.size), base, max(0.0, fade)))

    card("Living Blueprints", "Blueprints that stay linked to every copy you place", 3.5)
    files = sorted(FRAMES.glob("*.jpg"), key=lambda p: int(p.stem))
    for path in files:
        number = int(path.stem)
        caption = None
        for start, text in marks:
            if number >= start:
                caption = text
        image = Image.open(path).convert("RGB").resize((1920, 1080), Image.LANCZOS)
        if caption:
            font = bold(46)
            draw = ImageDraw.Draw(image, "RGBA")
            width = draw.textlength(caption, font=font)
            x, y = (1920 - width) / 2, 960
            draw.rounded_rectangle((x - 36, y - 18, x + width + 36, y + 70), radius=14, fill=(16, 16, 16, 205))
            draw.text((x, y), caption, font=font, fill=(255, 236, 200))
        write(image)
    card("Living Blueprints", "On the Factorio mod portal", 4)
    return n


def video(game: t.Game, designs: dict) -> pathlib.Path:
    clean_view(game)
    close_windows(game)
    robots(game)
    game.wait_ticks(900)  # (the factory running a while: belts full, machines at work)
    refuel(game)
    shutil.rmtree(FRAMES, ignore_errors=True)
    game.run(" ".join(RECORDER.replace("%%", "%").splitlines()))
    # (slower than real time while recording, so that the client keeps up with a picture every other tick)
    game.run("game.speed = 0.35")
    marks = []

    def mark(text):
        marks.append((recording(game, True) + 1, text))

    # 1. Over the factory: every placement in its box.
    camera(game, 100, 10, 0.4)
    game.wait_ticks(10)
    mark("Every copy you place stays linked to its blueprint")
    glide(game, 24, 2, 0.62, 360)

    # 2. The steel smelter in the editor: its stone furnaces made steel furnaces, one after the other, and saved.
    recording(game, False)
    edit(game, designs["steel_smelter.txt"])
    editor_look(game, 1500, 0.72)
    mark("Change the blueprint once in the editor ...")
    game.wait_ticks(40)
    furnaces = game.run("local r = {} for _, f in pairs(game.players[1].surface.find_entities_filtered{name = 'stone-furnace'}) do "
                        "r[#r + 1] = f.position.x .. ',' .. f.position.y end rcon.print(table.concat(r, ' '))").split()
    furnaces.sort(key=lambda spot: float(spot.split(",")[1]))
    for spot in furnaces:
        x, y = spot.split(",")
        game.call("lab_replace", float(x), float(y), "steel-furnace")
        game.wait_ticks(2)
    game.wait_ticks(60)
    game.call("gui_click", "lb-commit")
    game.wait_ticks(50)  # (the question, which names the placements the change updates, a moment on screen)
    recording(game, False)  # (not the moment between the editor and the world, when the view still looks at the editor's place)
    leave_editor(game, save=True)

    # 3. Back in the world: every placement has its upgrade orders, and the robots carry them out (faster than real time).
    camera(game, 24, 0, 0.62)
    mark("... and every placement follows. Robots do the rest.")
    game.wait_ticks(120)
    recording(game, True, every=6)
    t.wait_until(lambda: refuel(game) or game.run("rcon.print(tostring(game.surfaces.nauvis.count_entities_filtered{to_be_upgraded = true}))")
                 .strip() == "0", 300, 1)
    recording(game, True, every=2)
    game.wait_ticks(60)

    # 4. Production before building: the science blueprint wired up in the editor, and its performance report.
    recording(game, False)
    edit(game, designs["science_red_green.txt"])
    editor_look(game, 1105, 0.95 / SCALE)
    mark("See what a blueprint makes before you build it")
    game.wait_ticks(40)
    game.call("gui_click", "lb-wire")
    game.wait_ticks(90)
    recording(game, False)
    figures_ready(game)
    recording(game, True)
    game.wait_ticks(40)
    game.call("gui_click", "lb-dashboard-open")
    place_window(game, "lb-dashboard", WIDTH - 850, 190)
    mark("... and what holds it back")
    game.wait_ticks(240)
    recording(game, False)
    leave_editor(game, save=False)

    # 5. Parameters: one smelt cell switched from yellow to red; the robots rebuild it.
    cells = placements_of(game, designs["smelter_array.txt"])
    camera(game, 22, 40, 1.05)
    game.call("params_values_open", cells[0])
    place_window(game, "lb-pp", WIDTH - 760, 160)
    mark("Parameters: every copy can choose its own")
    game.wait_ticks(60)
    game.call("gui_act", "lb-pp", "lb-pp-choice", "select", 2)
    game.wait_ticks(60)
    close_windows(game)
    recording(game, True, every=4)
    t.wait_until(lambda: refuel(game) or game.run("rcon.print(tostring(game.surfaces.nauvis.count_entities_filtered{area = {{-8, 36}, {52, 48}}, "
                                                "to_be_upgraded = true}))").strip() == "0", 600, 1)
    recording(game, True, every=2)
    game.wait_ticks(60)

    # 6. The whole factory, added up.
    recording(game, False)
    camera(game, 60, 9, 0.6)
    main_window(game, 3)
    mark("Your whole factory, added up from every placement")
    game.wait_ticks(240)
    recording(game, False)
    close_windows(game)
    last = recording(game, False)
    t.wait_until(lambda: frame_count() >= last, 120, 1)
    game.run("game.speed = 1")

    # The frames with their captions and the cards, made into the video.
    import tempfile
    work = pathlib.Path(tempfile.mkdtemp(prefix="lb-video-"))
    count = captions_and_cards(marks, work)
    VIDEO.mkdir(parents=True, exist_ok=True)
    target = VIDEO / "showcase.mp4"
    ffmpeg = shutil.which("ffmpeg") or r"C:\Users\Philipp\scoop\shims\ffmpeg.exe"
    subprocess.run([ffmpeg, "-y", "-loglevel", "error", "-framerate", str(FPS), "-i", str(work / "%05d.jpg"), "-c:v", "libx264", "-preset", "slow",
                    "-crf", "27", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(target)], check=True)
    shutil.rmtree(work, ignore_errors=True)
    print(f"video: {target} ({count} frames, {count / FPS:.0f} s)")
    return target


def main() -> int:
    command = sys.argv[1] if len(sys.argv) > 1 else "gallery"
    if command == "stop":
        if running():
            attach().rcon.close()
        t.stop_server()
        pt.stop_old_clients()
        return 0
    game = start()
    if command == "world":
        lay_ground(game)
        build_factory(game)
        clean_view(game)
        print("the showcase world is running")
        return 0
    if command == "gallery":
        lay_ground(game)
        made = build_factory(game)
        gallery(game, made["designs"])
        return 0
    if command == "video":
        lay_ground(game)
        made = build_factory(game)
        video(game, made["designs"])
        return 0
    print("unknown command", command)
    return 1


if __name__ == "__main__":
    sys.exit(main())
