"""The mod portal's gallery pictures and the showcase video, made the same way every time.

Played on a real base: a copy of the megabase of tools/megabase.py (Klonan's "4k trains Megagrid", base game and Elevated Rails, with 26 of
its rows of machines made into blueprints and 715 placements). Its own instance (`v`: own ports, config and client folder, so the tests, the
play game and the sample game are untouched), its own mods folder with a copy of the mod as of the last commit (see snapshot_mod), and its own
copy of the save (the megabase's save is not changed). The scenes are played through the test interface as a player would, and the pictures
and the video's frames are taken by the game itself (the client renders 2560x1440; the pictures are scaled or cropped to 1920x1080). The
captions and the title are drawn on the frames afterwards as Factorio-style panels, in the game's own font. See tools/TESTING.md, "Gallery and
video".

Usage: python tools/showcase.py world      start the game, set the scene up (see prepare) and leave it running, to look at
       python tools/showcase.py gallery    the pictures, into docs/images/gallery (a fresh game: about 10 minutes)
       python tools/showcase.py video      the video, into docs/video/showcase.mp4 (a fresh game; needs ffmpeg: about 15 minutes)
       python tools/showcase.py stop       stop the game
"""
import json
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
OUTPUT = t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "lb-showcase"
GALLERY = ROOT / "docs" / "images" / "gallery"
WIDTH, HEIGHT = 2560, 1440  # (the client's window; the gallery's pictures are scaled to 1920x1080)
SCALE = WIDTH / 1920  # (a zoom is given for 1920 pixels across)
FONTS = pathlib.Path(r"C:\Program Files (x86)\Steam\steamapps\common\Factorio\data\core\fonts")

MEGABASE = t.ITEST / "data-m" / "saves" / "lb-megabase-715-placements.zip"  # (made by tools/megabase.py setup)
MODS = t.ITEST / "mods-v-mega"

# The story is told with one blueprint: "Iron gear wheel row 1", a row of six assemblers that the megabase repeats 36 times, four rows to a block,
# in a district of blocks. HERO is the anchor of the first row of the block the camera looks at; robots stand in the lanes between the blocks.
GEAR = "d17"
HERO = (-2187, 298)
DISTRICT = (-2176, 300)
PORTS = [(-2224, 289), (-2176, 289), (-2128, 289)]
CIRCUITS = (-1792, 641)  # (a cell of electronic circuit rows, with its train stations)
# The copper cable rows were made blueprints of their own by tools/megabase.py, but they are part of the advanced circuit rows (counted twice
# in the factory's production): they are taken out.
CABLE = ["d13", "d14", "d15", "d16"]
# Folders and descriptions, as a player sorts the library: by the start of the name.
LIBRARY = {
    "Electronic circuit": ("Circuits", "Electronic circuits from copper cable and iron plates, with beacons."),
    "Advanced circuit": ("Circuits", "Advanced circuits with their own copper cable."),
    "Processing unit": ("Circuits", "Processing units, fed by train."),
    "Plastic bar": ("Oil", "Plastic from petroleum gas and coal."),
    "Iron gear wheel": ("Intermediates", "Gears from iron plates: one belt in, one out."),
    "Low density structure": ("Rocket parts", "Low density structures from copper, steel and plastic."),
}


def running() -> bool:
    try:
        rcon = t.Rcon("127.0.0.1", t.RCON_PORT, t.RCON_PASSWORD, timeout=5)
        rcon.close()
        return True
    except (ConnectionError, OSError):
        return False


def attach() -> t.Game:
    game = t.Game(t.Rcon("127.0.0.1", t.RCON_PORT, t.RCON_PASSWORD, timeout=60))
    game.rcon.sock.settimeout(600)
    return game


def snapshot_mod() -> None:
    """The instance's own mods folder (.itest/mods-v-mega): the megabase's mods (base and Elevated Rails, tools/megabase.py) and a copy of this
    mod as of the last commit. A game of the repository's files themselves breaks when they are edited while it starts (the client then loads
    other scripts than the server: a script mismatch), or plays half-done work."""
    import io
    import tarfile
    target = MODS / "linked-blueprints_0.1.0"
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
    probe = MODS / "lb-screenshot-probe_0.1.0"
    if not probe.exists():
        subprocess.run(["cmd", "/c", "mklink", "/J", str(probe), str(t.ITEST / "mods" / "lb-screenshot-probe_0.1.0")], check=True,
                       capture_output=True)
    for name in ("mod-list.json", "mod-settings.dat"):
        shutil.copyfile(t.ITEST / "mods-mega" / name, MODS / name)
    t.MODS = MODS


def start(fresh: bool = False) -> t.Game:
    """The showcase game: a copy of the megabase with the client joined (a fresh one: what an earlier run changed is gone)."""
    if running() and not fresh:
        return attach()
    stop()
    snapshot_mod()
    try:
        t.start_server(from_save=MEGABASE)
    except RuntimeError:
        pass  # (the megabase takes a minute to load: still loading)
    if not t.wait_until(running, 900, 3):
        raise RuntimeError("the showcase server did not start")
    game = attach()
    # (the test interface acts for player 1: the megabase's author, who isn't here, is removed, so the joined player takes that place)
    game.run("game.remove_offline_players()")
    pt.start_client()
    if not t.wait_until(lambda: game.run("rcon.print(tostring(#game.connected_players))").strip() == "1", 900, 3):
        raise RuntimeError("the client did not join")
    game.wait_ticks(120)
    return game


def stop() -> None:
    if running():
        attach().rcon.close()
    t.stop_server()
    pt.stop_old_clients()


def run_lua(game: t.Game, code: str) -> str:
    """Lua of several lines (comments and line breaks allowed) as one command."""
    lines = [line.strip() for line in code.splitlines()]
    return game.run(" ".join(line for line in lines if line and not line.startswith("--")))


def mod_lua(game: t.Game, code: str) -> str:
    """Lua in the mod's own state (its storage)."""
    return game.rcon.command("/sc __linked-blueprints__ " + " ".join(line.strip() for line in code.splitlines() if line.strip()))


# ---- the scene -----------------------------------------------------------------------------------------------------------------------------------

def clean_view(game: t.Game) -> None:
    """The player's screen without what a picture doesn't need: no minimap, research note, quickbar or shortcut bar."""
    game.run("local p = game.players[1] local v = p.game_view_settings "
             "v.show_minimap = false v.show_research_info = false v.show_quickbar = false v.show_shortcut_bar = false "
             "v.show_side_menu = false v.show_alert_gui = false v.show_controller_gui = false v.show_crafting_queue = false "
             "v.show_tool_bar = false v.show_hotkey_suggestions = false v.show_surface_list = false "
             "p.game_view_settings = v game.surfaces.nauvis.always_day = true")


def names(game: t.Game) -> dict:
    """The name of every blueprint, by id."""
    text = mod_lua(game, "local r = {} for id, d in pairs(storage.lb.definitions) do r[id] = d.name end rcon.print(helpers.table_to_json(r))")
    return json.loads(text)


def placements(game: t.Game, design: str) -> list:
    return [i for i in game.call("instances") if i["definition"] == design]


def block(game: t.Game) -> list:
    """The four rows of the block the camera looks at, top to bottom."""
    rows = [i for i in placements(game, GEAR) if i["anchor"]["x"] == HERO[0] and HERO[1] <= i["anchor"]["y"] < HERO[1] + 40]
    return [i["id"] for i in sorted(rows, key=lambda i: i["anchor"]["y"])]


def robots(game: t.Game) -> None:
    """Roboports in the lanes between the blocks, powered from the blocks' own poles (a chain of medium poles), with construction robots and a
    storage chest of express belts, as a player has them for upgrades."""
    for x, y in PORTS:
        run_lua(game, f"""
            local s, f = game.surfaces.nauvis, game.forces.player
            for _, e in pairs(s.find_entities_filtered{{area = {{{{{x - 8}, {y - 6}}}, {{{x + 8}, {y + 6}}}}}, type = {{'tree', 'simple-entity'}}}}) do e.destroy() end
            local at = s.find_non_colliding_position('roboport', {{{x}, {y}}}, 10, 1, true)
            local port = s.create_entity{{name = 'roboport', position = at, force = f}}
            port.insert({{name = 'construction-robot', count = 150}})
            local chest = s.create_entity{{name = 'storage-chest', force = f,
              position = s.find_non_colliding_position('storage-chest', {{at.x + 3, at.y + 3}}, 6, 0.5, true)}}
            chest.insert({{name = 'express-transport-belt', count = 1500}})
            -- (poles from beside the roboport to the nearest pole of the base, at most 8 tiles apart)
            local function connect(a, b)
              a.get_wire_connector(defines.wire_connector_id.pole_copper, true).connect_to(b.get_wire_connector(defines.wire_connector_id.pole_copper, true))
            end
            local target, best = nil, math.huge
            for _, p in pairs(s.find_entities_filtered{{position = at, radius = 60, type = 'electric-pole'}}) do
              local d = (p.position.x - at.x) ^ 2 + (p.position.y - at.y) ^ 2
              if d < best then target, best = p, d end
            end
            local last = s.create_entity{{name = 'medium-electric-pole', force = f,
              position = s.find_non_colliding_position('medium-electric-pole', {{at.x + 2.5, at.y - 2.5}}, 3, 0.5, true)}}
            for _ = 1, 12 do
              local dx, dy = target.position.x - last.position.x, target.position.y - last.position.y
              local d = math.sqrt(dx * dx + dy * dy)
              if d <= 8.5 then connect(last, target) break end
              local step = s.find_non_colliding_position('medium-electric-pole', {{last.position.x + dx / d * 8, last.position.y + dy / d * 8}}, 2, 0.5, true)
              local pole = s.create_entity{{name = 'medium-electric-pole', force = f, position = step}}
              connect(last, pole)
              last = pole
            end
        """)


def prepare(game: t.Game) -> None:
    """The scene as a player has it: the library sorted into folders, robots by the gear district, a gear row's belt mended by hand with a yellow
    belt (the hand change the blueprint's next change runs into)."""
    clean_view(game)
    game.run("game.speed = 1")
    for design in CABLE:
        for instance in placements(game, design):
            game.call("drop_instance", instance["id"])
        game.call("remove_design", design)
    for design, name in names(game).items():
        for start_of_name, (folder, description) in LIBRARY.items():
            if name.startswith(start_of_name):
                game.call("design_meta", design, folder, description)
    robots(game)
    # (the megabase's robots are researched far: at that speed an upgrade is done before it can be seen)
    game.run("game.forces.player.worker_robots_speed_modifier = 0.6")
    # (the third row of the block: two belt pieces where only its own belts run, swapped for yellow ones)
    rows = block(game)
    box = game.call("map_outlines", rows[2])["tile"]
    run_lua(game, f"""
        local s = game.surfaces.nauvis
        local belts = s.find_entities_filtered{{area = {{{{{box['left']}, {box['top'] + 3}}}, {{{box['right']}, {box['bottom'] - 3}}}}}, name = 'fast-transport-belt'}}
        table.sort(belts, function(a, b) return a.position.y < b.position.y or (a.position.y == b.position.y and a.position.x < b.position.x) end)
        for i = 3, 4 do
          local b = belts[i] local at, d = b.position, b.direction
          b.destroy({{ raise_destroy = true }})
          s.create_entity{{name = 'transport-belt', position = at, direction = d, force = 'player', raise_built = true}}
        end
    """)
    game.wait_ticks(300)


def recipe_parameter(game: t.Game) -> None:
    """The gear row's recipe made a parameter (its assemblers bound to it), as a player sets one up in the editor."""
    machines = [e["id"] for e in game.call("definition", GEAR)["elements"] if e["name"] == "assembling-machine-3"]
    defined = game.call("params_define", GEAR, {
        "params": [{"id": "recipe", "name": "Recipe", "type": "recipe", "default": "iron-gear-wheel"}],
        "bindings": {m: {"sets": [{"path": "settings.recipe", "param": "recipe"}]} for m in machines}})
    if "error" in defined:
        raise RuntimeError(f"params_define: {defined}")
    game.wait_ticks(120)


# ---- pictures --------------------------------------------------------------------------------------------------------------------------------------

def picture(game: t.Game, name: str, gui: bool = True, position=None, zoom: float = 1.0, alt: bool = False) -> pathlib.Path:
    """A picture by the game: the player's screen with the windows open, looking where camera() or editor_look() set the view (the player's own
    zoom, set by a script, doesn't reach the client's screen: the view is given to the picture), or the world alone at `position` and `zoom`."""
    target = OUTPUT / f"{name}.png"
    target.unlink(missing_ok=True)
    veil(game)
    if gui:
        game.run("local p, v = game.players[1], storage.view "
                 "game.take_screenshot({ player = p, by_player = p, show_gui = true, position = v and { v.x, v.y } or nil, zoom = v and v.z or nil, "
                 f"show_entity_info = {str(alt).lower()}, path = 'lb-showcase/{name}.png', daytime = 0 }})")
    else:
        x, y = position
        game.run(f"game.take_screenshot({{ player = game.players[1], by_player = game.players[1], surface = game.surfaces.nauvis, "
                 f"position = {{ {x}, {y} }}, zoom = {zoom * SCALE}, resolution = {{ {WIDTH}, {HEIGHT} }}, show_entity_info = {str(alt).lower()}, "
                 f"path = 'lb-showcase/{name}.png', daytime = 0, anti_alias = true }})")
    t.wait_until(lambda: target.exists() and target.stat().st_size > 0, 120, 0.5)
    game.wait_ticks(10)
    return target


def veil(game: t.Game) -> None:
    """An empty widget over the whole screen, on top: the client's mouse rests on it, so no button under the mouse shows its tooltip in a
    picture. (Not named lb-: the mod takes a screen with its own windows on it as busy.)"""
    game.run("local s = game.players[1].gui.screen local v = s['showcase-veil'] "
             "if not v then v = s.add{ type = 'empty-widget', name = 'showcase-veil' } v.style.width = 4000 v.style.height = 3000 end "
             "v.location = { 0, 0 } v.bring_to_front()")
    game.wait_ticks(3)


def camera(game: t.Game, x: float, y: float, zoom: float) -> None:
    """The player's view on (x, y) at `zoom` (for 1920 pixels across), without a character in the way: the player looks on as god controller
    (the character is kept where it stands, for the editor: see edit)."""
    game.run("local p = game.players[1] if p.controller_type == defines.controllers.character then "
             "storage.showcase_character = p.character p.set_controller({ type = defines.controllers.god }) end "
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
    game.wait_ticks(30)


def close_windows(game: t.Game) -> None:
    game.run("for _, name in pairs({'lb-frame', 'lb-dashboard', 'lb-pp', 'lb-merge-part'}) do "
             "local f = game.players[1].gui.screen[name] if f then f.destroy() end end")


def place_window(game: t.Game, name: str, x: int, y: int) -> None:
    game.run(f"local f = game.players[1].gui.screen['{name}'] if f then f.location = {{{x}, {y}}} end")
    game.wait_ticks(5)


def edit(game: t.Game, design: str) -> None:
    """The blueprint opened in the editor from its button in the window, as a player opens it (with the character: the editor doesn't open
    for a player looking on as god controller)."""
    game.run("local p, c = game.players[1], storage.showcase_character if p.controller_type == defines.controllers.god and c and c.valid then "
             "p.set_controller({ type = defines.controllers.character, character = c }) end")
    main_window(game, 1)
    game.call("gui_click", "lb-open-def", {"definition": design})
    # (a large blueprint opens in stages: it is open once the last is done)
    if not t.wait_until(lambda: (lambda o: o.get("open") and not o.get("opening"))(game.call("lab_opening")), 180, 0.5):
        raise RuntimeError("the editor did not open")
    game.wait_ticks(90)


def has_button(game: t.Game, name: str) -> bool:
    return game.run(f"local function find(e) if e.name == '{name}' then return true end for _, c in pairs(e.children) do "
                    "if find(c) then return true end end end rcon.print(tostring(find(game.players[1].gui.screen) or false))").strip() == "true"


def leave_editor(game: t.Game, save: bool) -> None:
    """Out of the editor by its own buttons: Save changes (and Save in the question that names the placements it updates), or Close (and Discard,
    when it asks)."""
    if not has_button(game, "lb-do-commit"):
        game.call("gui_click", "lb-commit" if save else "lb-discard")
        game.wait_ticks(15)
    for button in (("lb-do-commit",) if save else ("lb-do-discard",)):
        if has_button(game, button):
            game.call("gui_click", button)
    t.wait_until(lambda: on_nauvis(game) and not screen_has(game, "lb-banner"), 180, 0.5)
    game.wait_ticks(120)  # (the view back where it was before the editor, which the game settles a moment after)
    close_windows(game)


def editor_box(game: t.Game) -> tuple:
    text = mod_lua(game, "local o = storage.lb.lab.open[1] local b = o and o.box "
                         "rcon.print(b and (b.left .. ',' .. b.top .. ',' .. b.right .. ',' .. b.bottom) or '')").strip()
    return tuple(float(v) for v in text.split(","))


def editor_look(game: t.Game, screen_x: int, zoom: float, at=None) -> None:
    """The editor's view: the blueprint's middle (or the point `at`) at `screen_x` pixels from the left (of 1920), at `zoom` (for 1920 across)."""
    left, top, right, bottom = editor_box(game)
    x, y = at or ((left + right) / 2, (top + bottom) / 2)
    real = zoom * SCALE
    x = x + (960 - screen_x) * SCALE / (32 * real)
    game.run(f"local p = game.players[1] p.teleport({{{x}, {y}}}) storage.view = {{ x = {x}, y = {y}, z = {real} }}")
    game.wait_ticks(20)


def figures_ready(game: t.Game) -> None:
    game.call("flow_refresh_now")
    t.wait_until(lambda: game.last_flow_report().get("machines") and not (game.last_flow_report().get("debug") or {}).get("job"), 300)
    game.wait_ticks(60)


def wire_up(game: t.Game) -> None:
    """Add inputs and outputs, and the figures worked out."""
    game.call("gui_click", "lb-wire")
    game.wait_ticks(120)
    figures_ready(game)


def gear_out(game: t.Game) -> tuple:
    """Where the gears leave the blueprint in the editor: the end of its output belt (the test part that takes them; waited for until gears
    reach it)."""
    # (the right end, leading east: the left one is beside the power source, whose label covers its figure)
    text = run_lua(game, """
        local best
        for _, e in pairs(game.players[1].surface.find_entities_filtered{name = 'lb-supply'}) do
          if e.direction == defines.direction.east and (not best or e.position.x > best.position.x) then best = e end
        end
        rcon.print(best and (best.position.x .. ',' .. best.position.y .. ',' .. best.unit_number) or '')""").strip()
    if not text:
        raise RuntimeError("no output found in the editor")
    x, y, number = text.split(",")
    t.wait_until(lambda: game.run(f"local e = game.get_entity_by_unit_number({number}) rcon.print(tostring(e and "
                                  "(e.get_transport_line(1).get_item_count() + e.get_transport_line(2).get_item_count()) or 0))").strip() != "0", 120, 1)
    game.wait_ticks(120)  # (the figure settled)
    return float(x), float(y)


def editor_belts(game: t.Game, name: str) -> list:
    """The positions of the blueprint's parts of `name` in the editor, top to bottom and left to right."""
    left, top, right, bottom = editor_box(game)
    text = game.run(f"local r = {{}} for _, e in pairs(game.players[1].surface.find_entities_filtered{{name = '{name}', "
                    f"area = {{{{{left}, {top}}}, {{{right}, {bottom}}}}}}}) do r[#r + 1] = e.position.x .. ',' .. e.position.y end "
                    "rcon.print(table.concat(r, ' '))").split()
    spots = [tuple(float(v) for v in spot.split(",")) for spot in text]
    return sorted(spots, key=lambda p: (p[0], p[1]))


def upgrades_left(game: t.Game, area) -> int:
    (x1, y1), (x2, y2) = area
    return int(game.run(f"rcon.print(tostring(game.surfaces.nauvis.count_entities_filtered{{area = {{{{{x1}, {y1}}}, {{{x2}, {y2}}}}}, "
                        "to_be_upgraded = true}))").strip())


def bots_flying(game: t.Game, area) -> int:
    (x1, y1), (x2, y2) = area
    return int(game.run(f"rcon.print(tostring(game.surfaces.nauvis.count_entities_filtered{{area = {{{{{x1}, {y1}}}, {{{x2}, {y2}}}}}, "
                        "type = 'construction-robot'}))").strip())


ROBOT_AREA = ((-2250, 235), (-2100, 345))


def keep_others(game: t.Game, hand_mended: int) -> None:
    """The conflicts the change found on other rows (the last rows of some blocks were built with their belt ends turned another way than
    the blueprint's) settled as a player settles them: the merge window, Keep all mine, Apply. Only the row mended by hand keeps its conflict."""
    for instance in placements(game, GEAR):
        if instance["id"] != hand_mended and instance.get("conflicts"):
            game.call("gui_click", "lb-merge-open", {"instance": instance["id"]})
            game.call("gui_click", "lb-merge-all-local", {"choice": "local"})
            game.call("gui_click", "lb-merge-apply", {"instance": instance["id"]})
    game.run("local f = game.players[1].gui.screen['lb-merge'] if f then f.destroy() end")
    game.wait_ticks(60)
    left = [i["id"] for i in placements(game, GEAR) if i.get("conflicts")]
    print("rows with conflicts left:", left, flush=True)


def keep(path: pathlib.Path, name: str, crop=None) -> pathlib.Path:
    """A picture into the gallery, at 1920x1080 (`crop`: the part of the 2560x1440 picture to keep, 16:9)."""
    from PIL import Image
    GALLERY.mkdir(parents=True, exist_ok=True)
    target = GALLERY / f"{name}.png"
    image = Image.open(path).convert("RGB")
    if crop:
        image = image.crop(crop)
    image.resize((1920, 1080), Image.LANCZOS).save(target, optimize=True)
    print("gallery:", target.name, flush=True)
    return target


def change_belts(game: t.Game, pause: int = 0) -> None:
    """In the editor: the gear row's fast belts made express belts, a few at a time (one command for each few: a command each took a
    third of a second of the recording)."""
    spots = editor_belts(game, "fast-transport-belt")
    for start in range(0, len(spots), 6):
        game.run(" ".join(f"remote.call('linked-blueprints', 'lab_replace', {x}, {y}, 'express-transport-belt')" for x, y in spots[start:start + 6]))
        if pause:
            game.wait_ticks(pause)


def gallery(game: t.Game) -> None:
    for old in GALLERY.glob("*.png"):
        old.unlink()
    rows = block(game)
    hero_x = HERO[0] + 11  # (the middle of a row)

    # The gear row in the editor, with its inputs and outputs: what comes out at the end of the belt, and the performance report.
    edit(game, GEAR)
    wire_up(game)
    out = gear_out(game)
    editor_look(game, 1240, 2.6, at=(out[0] - 2, out[1]))
    keep(picture(game, "belt-ends"), "03-belt-ends")
    game.call("gui_click", "lb-dashboard-open")
    game.wait_ticks(30)
    place_window(game, "lb-dashboard", WIDTH - 900, 260)
    editor_look(game, 830, 0.95)
    keep(picture(game, "report"), "04-performance-report")
    leave_editor(game, save=False)

    # Change it once: the gear row's belts made express belts. Every placement gets its upgrade orders, and the robots set to work.
    edit(game, GEAR)
    change_belts(game)
    leave_editor(game, save=True)
    camera(game, DISTRICT[0], DISTRICT[1] + 12, 0.5)
    t.wait_until(lambda: bots_flying(game, ROBOT_AREA) > 30, 60, 0.2)
    game.wait_ticks(30)
    keep(picture(game, "spreading"), "02-change-spreads")
    t.wait_until(lambda: upgrades_left(game, ROBOT_AREA) == 0, 300, 2)
    game.wait_ticks(300)  # (the robots home)
    keep_others(game, rows[2])

    # The block: every row in its box with its name, green; the one mended by hand amber, its conflict waiting.
    camera(game, hero_x, HERO[1] + 22, 0.9)
    keep(picture(game, "placements"), "01-placements")

    # The conflict: the merge of the hand-mended belt, the blueprint's view, the result and the world's.
    game.call("merge_part_click", rows[2], False)
    game.wait_ticks(40)
    keep(picture(game, "conflict"), "05-conflict")
    game.call("gui_click", "lb-merge-part-cancel")
    close_windows(game)

    # Parameters: the gear row's recipe is a parameter; the last row of the block makes iron sticks instead (the recipes shown, as with Alt).
    recipe_parameter(game)
    game.call("params_set", rows[3], {"recipe": "iron-stick"})
    game.wait_ticks(120)
    camera(game, hero_x + 8, HERO[1] + 30, 1.25)
    game.call("params_values_open", rows[3])
    game.wait_ticks(20)
    place_window(game, "lb-pp", WIDTH - 780, 220)
    keep(picture(game, "parameters", alt=True), "06-parameters")
    close_windows(game)

    # The whole factory: what every placement makes and uses, added up.
    camera(game, CIRCUITS[0], CIRCUITS[1], 0.55)
    main_window(game, 3)
    keep(picture(game, "production"), "07-production")
    close_windows(game)

    # The library, in folders.
    camera(game, CIRCUITS[0], CIRCUITS[1], 0.55)
    main_window(game, 1)
    game.call("gui_click", "lb-folder-go-Circuits", {"path": "Circuits"}, True)
    game.wait_ticks(20)
    keep(picture(game, "library"), "08-library")
    close_windows(game)


# ---- the video ------------------------------------------------------------------------------------------------------------------------------------

VIDEO = ROOT / "docs" / "video"
FRAMES = t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "lb-video"
FPS = 30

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
  if r.on and p and e.tick % r.every == 0 then
    r.n = r.n + 1
    game.take_screenshot({ player = p, by_player = p, show_gui = true, position = v and { v.x, v.y } or nil, zoom = v and v.z or nil,
      path = string.format('lb-video/%05d.jpg', r.n), quality = 94, daytime = 0, show_entity_info = r.alt or false })
  end
end)
rcon.print('ok')
'''


def frame_count() -> int:
    return len(list(FRAMES.glob("*.jpg")))


def recording(game: t.Game, on: bool, every: int = 2, alt: bool = False) -> int:
    """Recording on or off (a picture every `every` ticks: 2 is real time at 30 frames a second, more is faster); the number of the last frame.
    Off waits until the client has written every picture asked for: it draws them a little after their tick, so what the script does next
    would otherwise show in the last ones."""
    # (the game as fast as the client keeps up with the pictures: about ten a second)
    speed = min(1.0, 0.3 * every / 2) if on else 0.3
    last = int(game.run(f"storage.rec.on = {str(on).lower()} storage.rec.every = {every} storage.rec.alt = {str(alt).lower()} "
                        f"game.speed = {speed} rcon.print(tostring(storage.rec.n))").strip())
    if not on:
        t.wait_until(lambda: frame_count() >= last, 180, 0.25)
        time.sleep(0.5)  # (the last picture whole on disk)
    return last


def glide(game: t.Game, x: float, y: float, zoom: float, ticks: int, wait: bool = True) -> None:
    """The camera moved smoothly to (x, y) at `zoom` (for 1920 across) over `ticks`."""
    game.run(f"local v = storage.view storage.cam = {{ start = game.tick, ticks = {ticks}, x1 = v.x, y1 = v.y, "
             f"x2 = {x}, y2 = {y}, z1 = v.z, z2 = {zoom * SCALE} }}")
    if wait:
        game.wait_ticks(ticks + 2)


def editor_glide(game: t.Game, screen_x: int, zoom: float, ticks: int, at=None) -> None:
    """In the editor: the camera moved smoothly as editor_look would set it."""
    left, top, right, bottom = editor_box(game)
    x, y = at or ((left + right) / 2, (top + bottom) / 2)
    x = x + (960 - screen_x) * SCALE / (32 * zoom * SCALE)
    glide(game, x, y, zoom, ticks)


def font(kind: str, size: int):
    from PIL import ImageFont
    return ImageFont.truetype(str(FONTS / f"Lilittium-{kind}.ttf"), size)


ORANGE, BEIGE = (255, 166, 50), (255, 230, 192)


def frame_box(draw, box) -> None:
    """A Factorio window: dark grey with a light top edge and a dark bottom one, in a black outline."""
    x1, y1, x2, y2 = box
    draw.rectangle((x1 - 2, y1 - 2, x2 + 2, y2 + 2), fill=(10, 10, 10, 220))
    draw.rectangle(box, fill=(49, 48, 49, 242))
    draw.line((x1, y1, x2, y1), fill=(96, 94, 96, 255), width=2)
    draw.line((x1, y1, x1, y2), fill=(72, 71, 72, 255), width=2)
    draw.line((x1, y2, x2, y2), fill=(22, 21, 22, 255), width=2)
    draw.line((x2, y1, x2, y2), fill=(28, 27, 28, 255), width=2)


def inset_box(draw, box) -> None:
    """The sunken panel inside a Factorio window."""
    x1, y1, x2, y2 = box
    draw.rectangle(box, fill=(36, 35, 36, 250))
    draw.line((x1, y1, x2, y1), fill=(14, 14, 14, 255), width=3)
    draw.line((x1, y2, x2, y2), fill=(80, 78, 80, 255), width=1)


def shadow(image, box) -> None:
    from PIL import Image, ImageDraw, ImageFilter
    x1, y1, x2, y2 = box
    layer = Image.new("RGBA", image.size, (0, 0, 0, 0))
    ImageDraw.Draw(layer).rectangle((x1 + 6, y1 + 8, x2 + 6, y2 + 8), fill=(0, 0, 0, 150))
    image.alpha_composite(layer.filter(ImageFilter.GaussianBlur(9)))


def caption(image, heading: str, line: str = None, alpha: float = 1.0) -> None:
    """A caption at the bottom left, as a Factorio window: the heading in orange, the line in beige on the sunken panel."""
    from PIL import Image, ImageDraw
    heading_font, line_font = font("Bold", 46), font("SemiBold", 34)
    measure = ImageDraw.Draw(image)
    width = max(measure.textlength(heading, font=heading_font), measure.textlength(line, font=line_font) if line else 0) + 68
    height = 86 + (66 if line else 0)
    x1, y1 = 56, 1080 - 56 - height
    box = (x1, y1, x1 + width, y1 + height)
    layer = Image.new("RGBA", image.size, (0, 0, 0, 0))
    shadow(layer, box)
    draw = ImageDraw.Draw(layer, "RGBA")
    frame_box(draw, box)
    draw.text((x1 + 34, y1 + 15), heading, font=heading_font, fill=ORANGE)
    if line:
        inset_box(draw, (x1 + 14, y1 + 80, x1 + width - 14, y1 + height - 14))
        draw.text((x1 + 34, y1 + 88), line, font=line_font, fill=BEIGE)
    if alpha < 1:
        layer.putalpha(layer.getchannel("A").point(lambda a: int(a * alpha)))
    image.alpha_composite(layer)


def title(image, alpha: float = 1.0) -> None:
    """The title in the middle, as a Factorio window: the mod's icon, its name in orange and what it does in beige."""
    from PIL import Image, ImageDraw
    icon = Image.open(ROOT / "docs" / "images" / "thumbnail-large.png").convert("RGBA").resize((168, 168), Image.LANCZOS)
    name_font, line_font, small_font = font("Bold", 84), font("SemiBold", 38), font("SemiBold", 30)
    name, line, small = "Living Blueprints", "Blueprints that stay linked to every copy you place", "A mod for Factorio 2.1, on the mod portal"
    measure = ImageDraw.Draw(image)
    text_width = max(measure.textlength(name, font=name_font), measure.textlength(line, font=line_font))
    width, height = 168 + 48 + text_width + 96, 300
    x1, y1 = (1920 - width) / 2, (1080 - height) / 2
    box = (x1, y1, x1 + width, y1 + height)
    layer = Image.new("RGBA", image.size, (0, 0, 0, 0))
    shadow(layer, box)
    draw = ImageDraw.Draw(layer, "RGBA")
    frame_box(draw, box)
    inset_box(draw, (x1 + 18, y1 + 18, x1 + 18 + 196, y1 + height - 18))
    layer.alpha_composite(icon, (int(x1 + 32), int(y1 + (height - 168) / 2)))
    tx = x1 + 18 + 196 + 40
    draw.text((tx, y1 + 40), name, font=name_font, fill=ORANGE)
    draw.text((tx, y1 + 150), line, font=line_font, fill=BEIGE)
    draw.text((tx, y1 + 206), small, font=small_font, fill=(190, 182, 168))
    if alpha < 1:
        layer.putalpha(layer.getchannel("A").point(lambda a: int(a * alpha)))
    image.alpha_composite(layer)


def compose(marks: list, out: pathlib.Path) -> int:
    """Every recorded frame at 1920x1080 with the caption of its part (fading in over a few frames), and the title over the last part; the number
    of frames. `marks`: (first frame, heading, line), a heading of None for no caption, "TITLE" for the title."""
    from PIL import Image
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(parents=True)
    files = sorted(FRAMES.glob("*.jpg"), key=lambda p: int(p.stem))
    n = 0
    for path in files:
        number = int(path.stem)
        current = None
        for mark in marks:
            if number >= mark[0]:
                current = mark
        image = Image.open(path).convert("RGB").resize((1920, 1080), Image.LANCZOS).convert("RGBA")
        if current and current[1]:
            fade = min(1.0, (number - current[0] + 1) / 6)
            if current[1] == "TITLE":
                title(image, fade)
            else:
                caption(image, current[1], current[2], fade)
        n += 1
        image.convert("RGB").save(out / f"{n:05d}.jpg", quality=93)
    return n


def video(game: t.Game) -> pathlib.Path:
    rows = block(game)
    hero_x = HERO[0] + 11
    shutil.rmtree(FRAMES, ignore_errors=True)
    game.run(RECORDER.replace("\n", " "))
    # (slower than real time while recording, so that the client keeps up with a picture every other tick)
    game.run("game.speed = 0.3")
    marks = []

    def mark(heading, line=None, every=2, alt=False):
        marks.append((recording(game, True, every, alt) + 1, heading, line))

    # 1. The district: rows of gear assemblers, every one a placement of the same blueprint. Into one block.
    camera(game, DISTRICT[0] + 30, DISTRICT[1] + 10, 0.28)
    mark("Living Blueprints", "Every copy stays linked to its blueprint")
    glide(game, hero_x, HERO[1] + 22, 0.85, 100)
    game.wait_ticks(30)

    # 2. The row in the editor, with its inputs and outputs: into the end of the output belt, then the performance report.
    recording(game, False)
    edit(game, GEAR)
    editor_look(game, 960, 1.05)
    game.call("gui_click", "lb-wire")
    game.wait_ticks(60)
    figures_ready(game)
    out = gear_out(game)
    mark("See what it makes", "Before you build it")
    game.wait_ticks(16)
    editor_glide(game, 1240, 2.6, 60, at=(out[0] - 2, out[1]))
    game.wait_ticks(40)
    editor_glide(game, 830, 0.95, 36)
    game.call("gui_click", "lb-dashboard-open")
    place_window(game, "lb-dashboard", WIDTH - 900, 260)
    mark("...and what holds it back", "A lane full of gears")
    game.wait_ticks(80)

    # 3. The fix, once: the belts made express belts, quickly; Save changes, and its question.
    mark("Change it once", "Express belts in the blueprint")
    change_belts(game, pause=4)
    game.wait_ticks(16)
    game.call("gui_click", "lb-commit")
    game.wait_ticks(30)
    recording(game, False)
    leave_editor(game, save=True)

    # 4. Back in the block, out to the district: every copy has its upgrade orders. Then the robots, as a time-lapse.
    camera(game, hero_x, HERO[1] + 22, 0.85)
    mark("Every copy follows", "36 placements, one change")
    game.wait_ticks(24)
    glide(game, DISTRICT[0], DISTRICT[1] + 12, 0.45, 70)
    game.wait_ticks(24)
    # (the robots as a time-lapse: a picture every half second of the game, at most about five seconds of the video)
    game.run("game.forces.player.worker_robots_speed_modifier = 1.5")
    first = recording(game, True, every=30)
    marks.append((first + 1, "Robots do the rest", None))
    t.wait_until(lambda: upgrades_left(game, ROBOT_AREA) < 5 or frame_count() - first > 150, 300, 0.5)
    game.wait_ticks(60)
    recording(game, False)
    keep_others(game, rows[2])

    # 5. Parameters: the recipe of one row switched in its values window; the row makes iron sticks.
    recipe_parameter(game)
    camera(game, hero_x + 8, HERO[1] + 30, 1.25)
    game.call("params_values_open", rows[2])
    place_window(game, "lb-pp", WIDTH - 780, 220)
    mark("Each copy chooses", "Parameters: here, the recipe", alt=True)
    game.wait_ticks(40)
    game.call("gui_act", "lb-pp", "lb-pp-value", "elem", "iron-stick")
    game.wait_ticks(80)
    recording(game, False)
    close_windows(game)

    # 6. The whole factory, added up.
    camera(game, CIRCUITS[0], CIRCUITS[1], 0.55)
    main_window(game, 3)
    mark("Your whole factory", "Added up from every placement")
    game.wait_ticks(90)
    recording(game, False)
    close_windows(game)

    # 7. Out over the base, with the title.
    camera(game, CIRCUITS[0], CIRCUITS[1], 0.55)
    mark("TITLE")
    glide(game, CIRCUITS[0], CIRCUITS[1] - 40, 0.22, 150)
    game.wait_ticks(40)
    last = recording(game, False)
    t.wait_until(lambda: frame_count() >= last, 180, 1)
    game.run("game.speed = 1")

    # The frames with their captions, made into the video.
    import tempfile
    work = pathlib.Path(tempfile.mkdtemp(prefix="lb-video-"))
    count = compose(marks, work)
    VIDEO.mkdir(parents=True, exist_ok=True)
    target = VIDEO / "showcase.mp4"
    ffmpeg = shutil.which("ffmpeg") or r"C:\Users\Philipp\scoop\shims\ffmpeg.exe"
    subprocess.run([ffmpeg, "-y", "-loglevel", "error", "-framerate", str(FPS), "-i", str(work / "%05d.jpg"), "-c:v", "libx264", "-preset", "slow",
                    "-crf", "26", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(target)], check=True)
    shutil.rmtree(work, ignore_errors=True)
    print(f"video: {target} ({count} frames, {count / FPS:.0f} s)")
    return target


def main() -> int:
    command = sys.argv[1] if len(sys.argv) > 1 else "gallery"
    if command == "stop":
        stop()
        return 0
    if command not in ("world", "gallery", "video"):
        print("unknown command", command)
        return 1
    game = start(fresh=True)
    prepare(game)
    if command == "world":
        print("the showcase world is running")
    elif command == "gallery":
        gallery(game)
    else:
        video(game)
    return 0


if __name__ == "__main__":
    sys.exit(main())
