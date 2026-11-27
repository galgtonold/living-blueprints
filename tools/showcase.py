"""The mod portal's gallery pictures and the showcase video, made the same way every time.

Played on a real base: a copy of the megabase of tools/megabase.py (Klonan's "4k trains Megagrid", base game and Elevated Rails, with 26 of
its rows of machines made into blueprints and 715 placements). Its own instance (`v`: own ports, config and client folder, so the tests, the
play game and the sample game are untouched), its own mods folder with a copy of the mod as of the last commit (see snapshot_mod), and its own
copy of the save (the megabase's save is not changed). The scenes are played through the test interface as a player would, and the pictures
and the video's frames are taken by the game itself (the client renders 2560x1440; the pictures are scaled or cropped to 1920x1080). The
captions and the title are drawn on the frames afterwards as Factorio-style panels, in the game's own font, with the mouse pointer of each
click (see CURSOR) and an end card. The story's blueprint is one of the scene's own, a gear row placed twelve times (see gear_district). See
tools/TESTING.md, "Gallery and video".

Usage: python tools/showcase.py world      start the game, set the scene up (see prepare) and leave it running, to look at
       python tools/showcase.py gallery    the pictures, into docs/images/gallery (a fresh game: about 15 minutes)
       python tools/showcase.py video      the video, into docs/video/showcase.mp4 (a fresh game; needs ffmpeg: about 30 minutes)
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

# The story is told with one blueprint of our own: "Gear row", six assemblers making gears from one belt of plates, no beacons, placed twelve
# times (three columns of four rows) on the empty block west of the megabase's gear district, with clear ground between the copies, so each
# placement's box stands on its own. The camera looks at the middle column; a roboport stands below the district.
GEAR = "sc-gears"
GEARS = (-2372, 296)  # (the top left of the district)
COLUMNS, ROWS, STEP = 3, 4, (22, 10)
DISTRICT = (GEARS[0] + 31, GEARS[1] + 18)
ROBOT_AREA = ((GEARS[0] - 6, GEARS[1] - 6), (GEARS[0] + 72, GEARS[1] + 60))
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
    """The rows of the middle column of the gear district, top to bottom."""
    rows = placements(game, GEAR)
    columns = sorted({i["anchor"]["x"] for i in rows})
    middle = columns[len(columns) // 2]
    return [i["id"] for i in sorted((i for i in rows if i["anchor"]["x"] == middle), key=lambda i: i["anchor"]["y"])]


def hero(game: t.Game) -> tuple:
    """The middle of the district's middle column."""
    boxes = [game.call("map_outlines", i)["tile"] for i in block(game)]
    return (boxes[0]["left"] + boxes[0]["right"]) / 2, (boxes[0]["top"] + boxes[-1]["bottom"]) / 2


def gear_row() -> list:
    """The parts of a gear row, as (name, x, y, direction, recipe) from its top left: a belt of iron plates along the top, six assemblers, each
    with an inserter in and one out (the third has none in: the bug), the gears on a belt along the bottom, small poles between."""
    belt, east = "fast-transport-belt", 4
    parts = [(belt, x + 0.5, 0.5, east, None) for x in range(18)] + [(belt, x + 0.5, 6.5, east, None) for x in range(18)]
    for k in range(6):
        cx = 1.5 + 3 * k
        if k != 2:
            parts.append(("bulk-inserter", cx, 1.5, 0, None))
        parts += [("assembling-machine-2", cx, 3.5, 0, "iron-gear-wheel"), ("fast-inserter", cx, 5.5, 0, None)]
    for x in (0.5, 6.5, 12.5, 17.5):
        parts += [("small-electric-pole", x, 1.5, 0, None), ("small-electric-pole", x, 5.5, 0, None)]
    return parts


# (the gear rows kept running: iron plates put on the first piece of each row's top belt, and the gears taken off the last piece of its bottom
# belt; and the circuit line's, see FEEDER. One handler for both: a second on_nth_tick(15) would take the place of the first.)
GEAR_FEEDER = r"""
storage.gear_feed = %(rows)s
script.on_nth_tick(15, function()
  local s = game.surfaces.nauvis
  local c = storage.feed
  if c then
    for _, put in pairs({{c.ore, 'copper-ore'}, {c.iron, 'iron-plate'}}) do
      local belt = s.find_entity('fast-transport-belt', put[1])
      if belt then for i = 1, 2 do local line = belt.get_transport_line(i) for _ = 1, 2 do line.insert_at_back({name = put[2], count = 1}) end end end
    end
    local last
    for _, b in pairs(s.find_entities_filtered{area = {{c.x1, c.out_y - 0.4}, {c.x2, c.out_y + 0.4}}, name = 'fast-transport-belt'}) do
      if not last or b.position.x > last.position.x then last = b end
    end
    if last then last.get_transport_line(1).clear() last.get_transport_line(2).clear() end
  end
  for _, row in pairs(storage.gear_feed or {}) do
    local belt = s.find_entity('fast-transport-belt', row[1])
    if belt then for i = 1, 2 do local line = belt.get_transport_line(i) for _ = 1, 4 do line.insert_at_back({name = 'iron-plate', count = 1}) end end end
    local out = s.find_entity('fast-transport-belt', row[2])
    if out then out.get_transport_line(1).clear() out.get_transport_line(2).clear() end
  end
end)
"""


def gear_district(game: t.Game) -> None:
    """The gear row made a blueprint (built once and taken), placed twelve times, built as robots would, its poles joined to each other and to
    the base, fed, and a roboport below it with what its fix needs."""
    ox, oy = GEARS
    for instance in placements(game, GEAR):
        game.call("drop_instance", instance["id"])
    game.call("remove_design", GEAR)
    clear(game, ox - 6, oy - 6, ox + 72, oy + 52)
    game.run(f"for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{{area = {{{{{ox - 6}, {oy - 6}}}, {{{ox + 72}, {oy + 52}}}}}, "
             "type = {'tree', 'simple-entity', 'cliff'}}) do e.destroy() end")
    put(game, gear_row(), ox, oy)
    # (the row's poles wired in a plain chain, along the top, along the bottom and once between them at the left: built by script, each pole was
    # wired to every other in reach, criss-cross)
    run_lua(game, f"""
        local s = game.surfaces.nauvis
        local function c(p) return p.get_wire_connector(defines.wire_connector_id.pole_copper, true) end
        local poles = s.find_entities_filtered{{area = {{{{{ox}, {oy}}}, {{{ox + 18}, {oy + 7}}}}}, name = 'small-electric-pole'}}
        for _, p in pairs(poles) do c(p).disconnect_all() end
        table.sort(poles, function(a, b) if a.position.y ~= b.position.y then return a.position.y < b.position.y end return a.position.x < b.position.x end)
        for i = 2, #poles do if poles[i].position.y == poles[i - 1].position.y then c(poles[i - 1]).connect_to(c(poles[i])) end end
        c(poles[1]).connect_to(c(poles[#poles / 2 + 1]))""")
    game.call("capture", GEAR, ox, oy, ox + 18, oy + 7)
    clear(game, ox - 6, oy - 6, ox + 72, oy + 52)
    game.call("rename", GEAR, "Gear row")
    game.call("design_meta", GEAR, "Intermediates", "Gears from iron plates: one belt in, one out.")
    for c in range(COLUMNS):
        for r in range(ROWS):
            game.call("clear_cursor")
            game.call("give", GEAR)
            game.call("place_from_cursor", ox + 9 + STEP[0] * c, oy + 3.5 + STEP[1] * r, 0)
            game.wait_ticks(5)
    game.call("clear_cursor")
    game.wait_ticks(30)
    build = (f"local n = 0 for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{{area = {{{{{ox - 6}, {oy - 6}}}, {{{ox + 72}, {oy + 52}}}}}, "
             "type = 'entity-ghost'}) do g.revive({ raise_revive = true }) n = n + 1 end rcon.print(tostring(n))")
    t.wait_until(lambda: game.wait_ticks(20) or game.run(build).strip() == "0", 60, 0.2)
    # (the copies wired to each other: each to the one below it, at the left, and the columns along their top: one network)
    run_lua(game, f"""
        local s = game.surfaces.nauvis
        local poles = s.find_entities_filtered{{area = {{{{{ox - 6}, {oy - 6}}}, {{{ox + 72}, {oy + 52}}}}}, name = 'small-electric-pole'}}
        for _, a in pairs(poles) do
          for _, b in pairs(s.find_entities_filtered{{position = a.position, radius = 7.4, name = 'small-electric-pole'}}) do
            local dx, dy = b.position.x - a.position.x, b.position.y - a.position.y
            if (math.abs(dx) < 0.1 and math.abs(dy - 6) < 0.1) or (math.abs(dy) < 0.1 and math.abs(dx - 5) < 0.1) then
              a.get_wire_connector(defines.wire_connector_id.pole_copper, true).connect_to(b.get_wire_connector(defines.wire_connector_id.pole_copper, true))
            end
          end
        end""")
    instances = sorted(placements(game, GEAR), key=lambda i: (i["anchor"]["x"], i["anchor"]["y"]))
    print("gear rows:", len(instances), [(i["anchor"]["x"], i["anchor"]["y"]) for i in instances[:5]], flush=True)
    # (a medium pole beside the bottom left row's pole, chained to the base's grid)
    first = game.run(f"local p = game.surfaces.nauvis.find_entities_filtered{{area = {{{{{ox - 1}, {oy + 30}}}, {{{ox + 3}, {oy + 40}}}}}, name = 'small-electric-pole'}}[1] "
                     "rcon.print(p.position.x .. ',' .. p.position.y)").strip()
    px, py = (float(v) for v in first.split(","))
    run_lua(game, POWER_CHAIN % {"x": px, "y": py, "waypoints": "{{%s, %s}}" % (ox - 4, oy + 44), "x1": ox - 6, "x2": ox + 72, "y1": oy - 6, "y2": oy + 52})
    roboport(game, ox + 31, oy + 46, {"bulk-inserter": 100, "fast-inserter": 60})
    feed = []
    for i in instances:
        box = game.call("map_outlines", i["id"])["tile"]
        feed.append("{{%s, %s}, {%s, %s}}" % (box["left"] + 0.5, box["top"] + 0.5, box["right"] - 0.5, box["bottom"] - 0.5))
    run_lua(game, GEAR_FEEDER % {"rows": "{" + ", ".join(feed) + "}"})


def prepare(game: t.Game) -> None:
    """The scene as a player has it: the library sorted into folders, robots by the gear district, the gear row's bug (see BUG) in the
    blueprint and every copy (one copy mended by hand), and west of the district the circuit line and the balancer."""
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
    # (the megabase's robots are researched far: at that speed an upgrade is done before it can be seen)
    game.run("game.forces.player.worker_robots_speed_modifier = 0.6")
    gear_district(game)
    bug(game)
    # (west of the district: the circuit line and the balancer, each with its parameters, built and powered, a roboport beside each)
    circuit_line(game)
    line_in_world(game)
    run_lua(game, GEAR_FEEDER % {"rows": "storage.gear_feed"})
    balancers(game)
    balancer_in_world(game)
    # (the figures of both worked out in the editor, as a player has looked at them before: the window about a placement shows them)
    for design in (LINE_IDS["line"], GEAR):
        edit(game, design)
        wire_up(game)
        keep_figures(game)
        leave_editor(game, save=False)
    game.wait_ticks(600)


def keep_figures(game: t.Game) -> None:
    """The open blueprint's figures kept as its own, as the editor keeps them when a blueprint is closed unchanged (with inputs and outputs
    added, closing asks to discard them, and the figures are not kept: the scene keeps them all the same)."""
    mod_lua(game, "local o = storage.lb.lab.open[1] if o and o.flow_summary then storage.lb.summaries = storage.lb.summaries or {} "
                  "storage.lb.summaries[o.definition] = o.flow_summary end")


# The bug: the gear row's third machine has no input inserter, in the blueprint and so in every copy (it never gets plates). One copy, the third
# row of the middle column, was mended by hand with a plain fast inserter: the blueprint's fix runs into it.
def bug_spot(game: t.Game) -> tuple:
    """Where the missing inserter goes, in the blueprint's own coordinates, and which way it faces (as the other machines' inputs)."""
    elements = game.call("definition", GEAR)["elements"]
    machines = sorted((e for e in elements if e["name"] == "assembling-machine-2"), key=lambda e: e["x"])
    m = machines[2]
    other = next(e for e in elements if e["name"] == "bulk-inserter" and e["x"] == machines[1]["x"])
    return m["x"], m["y"] + (other["y"] - machines[1]["y"]), other.get("direction", 0)


def bug(game: t.Game) -> None:
    hand = block(game)[2]
    box = game.call("map_outlines", hand)["tile"]
    run_lua(game, f"""
        local s = game.surfaces.nauvis
        local ms = s.find_entities_filtered{{area = {{{{{box['left']}, {box['top']}}}, {{{box['right']}, {box['bottom']}}}}}, name = 'assembling-machine-2'}}
        table.sort(ms, function(a, b) return a.position.x < b.position.x end)
        local m = ms[3]
        local i = s.find_entities_filtered{{area = {{{{ms[2].position.x - 0.4, {box['top']}}}, {{ms[2].position.x + 0.4, ms[2].position.y - 1}}}}, name = 'bulk-inserter'}}[1]
        s.create_entity{{name = 'fast-inserter', position = {{m.position.x, i.position.y}}, direction = i.direction, force = 'player', raise_built = true}}
        rcon.print('mended')""")
    game.wait_ticks(120)


def fix_bug(game: t.Game, pause: int = 0) -> None:
    """In the editor: the missing inserter put back."""
    x, y, direction = bug_spot(game)
    game.call("lab_place", GEAR, "bulk-inserter", x, y, direction)
    if pause:
        game.wait_ticks(pause)


# The circuit line: electronic circuits from copper ore, three rows of slow machines (assembling machine 1) on fast belts, each row a cell
# repeated eastwards. One parameter, the circuit assemblers, sets the others by their ratio (a cable assembler makes 2 cable a second, a circuit
# assembler takes 3; an electric furnace makes 0.625 copper plates a second, a cable assembler takes 1). Built where the gear district's west
# side is clear.
LINE = (-2370, 262)
LINE_IDS = {"line": "sc-line", "F": "sc-smelt", "C": "sc-cable", "E": "sc-circuit"}
LINE_NAMES = {"line": "Electronic circuit line", "F": "Copper smelting cell", "C": "Copper cable cell", "E": "Electronic circuit cell"}
CELL_ROWS = {"F": 0, "C": 8, "E": 16}  # (the top of each row in the line)


def cell_entities(kind: str) -> list:
    """The parts of one cell (3 wide), as (name, x, y, direction, recipe), relative to its top left."""
    north, east, west = 0, 4, 12
    belt = "fast-transport-belt"
    if kind in ("F", "C"):
        machine = ("electric-furnace", None) if kind == "F" else ("assembling-machine-1", "copper-cable")
        return ([(belt, x + 0.5, 0.5, east, None) for x in range(3)] +
                [("fast-inserter", 1.5, 1.5, north, None), ("small-electric-pole", 0.5, 1.5, north, None),
                 (machine[0], 1.5, 3.5, north, machine[1]),
                 ("fast-inserter", 1.5, 5.5, north, None), ("small-electric-pole", 0.5, 5.5, north, None)] +
                [(belt, x + 0.5, 6.5, west, None) for x in range(3)])
    return ([(belt, x + 0.5, 0.5, east, None) for x in range(3)] + [(belt, x + 0.5, 1.5, east, None) for x in range(3)] +
            [("long-handed-inserter", 0.5, 2.5, north, None), ("fast-inserter", 1.5, 2.5, north, None), ("small-electric-pole", 2.5, 2.5, north, None),
             ("assembling-machine-1", 1.5, 4.5, north, "electronic-circuit"),
             ("fast-inserter", 1.5, 6.5, north, None), ("small-electric-pole", 2.5, 6.5, north, None)] +
            [(belt, x + 0.5, 7.5, east, None) for x in range(3)])


# (the belts at the left that carry each row's product down to the next row)
LINE_JOINS = [("fast-transport-belt", -0.5, 6.5, 8), ("fast-transport-belt", -0.5, 7.5, 8), ("fast-transport-belt", -0.5, 8.5, 4),
              ("fast-transport-belt", -0.5, 14.5, 8), ("fast-transport-belt", -0.5, 15.5, 8), ("fast-transport-belt", -0.5, 16.5, 4)]


def put(game: t.Game, parts: list, ox: float, oy: float) -> None:
    lines = []
    for name, x, y, direction, recipe in parts:
        lines.append(f"do local e = s.create_entity{{name = '{name}', position = {{{ox + x}, {oy + y}}}, direction = {direction}, force = 'player'}} "
                     + (f"e.set_recipe('{recipe}') " if recipe else "") + "end")
    for start in range(0, len(lines), 12):
        game.run("local s = game.surfaces.nauvis " + " ".join(lines[start:start + 12]))


def clear(game: t.Game, x1, y1, x2, y2) -> None:
    game.run(f"for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{{area = {{{{{x1}, {y1}}}, {{{x2}, {y2}}}}}}}) do "
             "if e.valid and e.type ~= 'character' then e.destroy() end end")


def circuit_line(game: t.Game) -> None:
    """The line's blueprints made (a cell of each kind built and taken, the joining belts taken as the line), linked with their repeats, and the
    parameter defined."""
    ox, oy = LINE
    for design in LINE_IDS.values():
        game.call("remove_design", design)
    clear(game, ox - 6, oy - 4, ox + 60, oy + 34)
    for kind, row in CELL_ROWS.items():
        put(game, cell_entities(kind), ox, oy + row)
        game.call("capture", LINE_IDS[kind], ox, oy + row, ox + 3, oy + row + (8 if kind == "E" else 7))
    put(game, [(n, x, y, d, None) for n, x, y, d in LINE_JOINS], ox, oy)
    game.call("capture", LINE_IDS["line"], ox - 1, oy, ox, oy + 17)
    clear(game, ox - 6, oy - 4, ox + 60, oy + 34)
    for key, name in LINE_NAMES.items():
        game.call("rename", LINE_IDS[key], name)
        game.call("design_meta", LINE_IDS[key], "Circuits" if key == "line" else "Circuits/Cells",
                  "Circuits from copper ore and iron plates. One slider sets the circuit assemblers; furnaces and cable follow." if key == "line" else "")
    counts = {"F": "furnaces", "C": "cable", "E": "circuits"}
    patches = {}
    # (as many copies stored as the default, 2 circuit assemblers, gives: the editor shows the stored ones, a placement as many as its value says)
    defaults = {"F": 5, "C": 3, "E": 2}
    for kind, row in CELL_ROWS.items():
        for index in range(defaults[kind]):
            link = game.call("link", LINE_IDS["line"], LINE_IDS[kind], 1 + 3 * index, row, 0)
            patches[link["link"]] = {"loop": {"id": "loop" + kind, "index": index, "count": defaults[kind], "direction": "east", "gap": 0,
                                              "step": {"x": 3, "y": 0}, "count_param": counts[kind]}}
    defined = game.call("params_define", LINE_IDS["line"], {
        "params": [
            {"id": "circuits", "name": "circuits", "type": "number", "default": 2, "min": 1, "max": 4, "integer": True},
            {"id": "cable", "name": "cable", "type": "number", "default": 3, "integer": True, "formula": "ceil(circuits * 1.5)"},
            {"id": "furnaces", "name": "furnaces", "type": "number", "default": 5, "integer": True, "formula": "ceil(circuits * 2.4)"},
        ],
        "links": patches})
    print("line", defined, flush=True)


# (a chain of medium poles from the pole at (x, y) through the waypoints to the nearest pole of the base outside `avoid`, at most 8 tiles apart)
POWER_CHAIN = """
local s, f = game.surfaces.nauvis, game.forces.player
local function connect(a, b)
  a.get_wire_connector(defines.wire_connector_id.pole_copper, true).connect_to(b.get_wire_connector(defines.wire_connector_id.pole_copper, true))
end
local last = s.find_entities_filtered{position = {%(x)s, %(y)s}, radius = 1, type = 'electric-pole'}[1]
local function step_to(goal)
  for _ = 1, 40 do
    local dx, dy = goal.x - last.position.x, goal.y - last.position.y
    local d = math.sqrt(dx * dx + dy * dy)
    if d <= 8.5 then return d end
    local at = {last.position.x + dx / d * 8, last.position.y + dy / d * 8}
    for _, e in pairs(s.find_entities_filtered{position = at, radius = 2, type = {'tree', 'simple-entity'}}) do e.destroy() end
    local pole = s.create_entity{name = 'medium-electric-pole', force = f, position = s.find_non_colliding_position('medium-electric-pole', at, 3, 0.5, true)}
    connect(last, pole)
    last = pole
  end
end
for _, w in pairs(%(waypoints)s) do
  if step_to({x = w[1], y = w[2]}) then
    local pole = s.create_entity{name = 'medium-electric-pole', force = f, position = s.find_non_colliding_position('medium-electric-pole', w, 3, 0.5, true)}
    connect(last, pole) last = pole
  end
end
-- (the base's grid: the network of the gear district's poles)
local grid = s.find_entities_filtered{position = {-2186.5, 299.5}, radius = 1, type = 'electric-pole'}[1].electric_network_id
local target, best = nil, math.huge
for _, p in pairs(s.find_entities_filtered{position = last.position, radius = 250, type = 'electric-pole'}) do
  local q = p.position
  if p.electric_network_id == grid and not (q.x > %(x1)s and q.x < %(x2)s and q.y > %(y1)s and q.y < %(y2)s) then
    local d = (q.x - last.position.x) ^ 2 + (q.y - last.position.y) ^ 2
    if d < best then target, best = p, d end
  end
end
step_to(target.position)
connect(last, target)
"""

# (the line kept running without test parts in sight: copper ore and iron plates put on the first pieces of its input belts, and the circuits taken
# off the last piece of its output belt, by a small script of the scene, not the mod)
FEEDER = r"""
storage.feed = { ore = {%(ox)s, %(oy)s}, iron = {%(ix)s, %(iy)s}, out_y = %(outy)s, x1 = %(x1)s, x2 = %(x2)s }
script.on_nth_tick(15, function()
  local c, s = storage.feed, game.surfaces.nauvis
  if not c then return end
  for _, put in pairs({{c.ore, 'copper-ore'}, {c.iron, 'iron-plate'}}) do
    local belt = s.find_entity('fast-transport-belt', put[1])
    if belt then for i = 1, 2 do local line = belt.get_transport_line(i) for _ = 1, 2 do line.insert_at_back({name = put[2], count = 1}) end end end
  end
  local last
  for _, b in pairs(s.find_entities_filtered{area = {{c.x1, c.out_y - 0.4}, {c.x2, c.out_y + 0.4}}, name = 'fast-transport-belt'}) do
    if not last or b.position.x > last.position.x then last = b end
  end
  if last then last.get_transport_line(1).clear() last.get_transport_line(2).clear() end
end)
"""


def roboport(game: t.Game, x: float, y: float, items: dict) -> None:
    """A roboport near (x, y) with construction robots, a pole to the nearest of ours, and a storage chest of `items`."""
    stock = " ".join(f"chest.insert({{name = '{name}', count = {count}}})" for name, count in items.items())
    pole = run_lua(game, f"""
        local s, f = game.surfaces.nauvis, game.forces.player
        for _, e in pairs(s.find_entities_filtered{{area = {{{{{x - 8}, {y - 8}}}, {{{x + 8}, {y + 8}}}}}, type = {{'tree', 'simple-entity'}}}}) do e.destroy() end
        local at = s.find_non_colliding_position('roboport', {{{x}, {y}}}, 8, 1, true)
        local port = s.create_entity{{name = 'roboport', position = at, force = f}}
        port.insert({{name = 'construction-robot', count = 100}})
        local pole = s.create_entity{{name = 'medium-electric-pole', force = f, position = s.find_non_colliding_position('medium-electric-pole', {{at.x + 3, at.y - 3}}, 3, 0.5, true)}}
        local chest = s.create_entity{{name = 'storage-chest', force = f, position = s.find_non_colliding_position('storage-chest', {{at.x + 3, at.y + 3}}, 6, 0.5, true)}}
        {stock}
        rcon.print(pole.position.x .. ',' .. pole.position.y)
    """).strip()
    px, py = (float(v) for v in pole.split(","))
    run_lua(game, POWER_CHAIN % {"x": px, "y": py, "waypoints": "{}", "x1": px - 0.2, "x2": px + 0.2, "y1": py - 0.2, "y2": py + 0.2})


def balancer_in_world(game: t.Game) -> int:
    """The balancer blueprint placed beside the line (2 to 4), built, with a roboport for its changes: its placement."""
    game.call("clear_cursor")
    game.call("give", "sc-balancer")
    game.call("place_from_cursor", BALANCER[0], BALANCER[1], 0)
    game.wait_ticks(30)
    game.call("clear_cursor")
    instance = placements(game, "sc-balancer")[0]
    ax, ay = instance["anchor"]["x"], instance["anchor"]["y"]
    build = (f"local n = 0 for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{{area = {{{{{ax - 2}, {ay - 2}}}, {{{ax + 20}, {ay + 20}}}}}, "
             "type = 'entity-ghost'}) do g.revive({ raise_revive = true }) n = n + 1 end rcon.print(tostring(n))")
    t.wait_until(lambda: game.wait_ticks(20) or game.run(build).strip() == "0", 60, 0.2)
    roboport(game, ax + 6, ay + 26, {"transport-belt": 200, "underground-belt": 40, "splitter": 40})
    return instance["id"]


def show_info(game: t.Game, instance_id: int) -> None:
    """The small window about a placement, as a click on its name opens it, put beside the name on the picture (the game puts it where the
    player's own view has the name: the pictures look elsewhere)."""
    box = game.call("map_outlines", instance_id)["tile"]
    hit = game.run(f"local e = game.surfaces.nauvis.find_entities_filtered{{area = {{{{{box['left'] - 2}, {box['top'] - 3}}}, {{{box['right']}, {box['top'] + 1}}}}}, "
                   "name = {'lb-hit-one', 'lb-hit-half'}}[1] rcon.print(e and (e.position.x .. ',' .. e.position.y) or '')").strip()
    x, y = (float(v) for v in hit.split(","))
    # (a click on the name: the window stays a few seconds; pointing keeps it only while the client's own mouse is there)
    game.call("map_click", x, y)
    game.wait_ticks(5)
    view = game.run("local v = storage.view rcon.print(v.x .. ',' .. v.y .. ',' .. v.z)").strip().split(",")
    vx, vy, vz = (float(v) for v in view)
    sx, sy = (box["left"] - vx) * 32 * vz + WIDTH / 2, (box["top"] - vy) * 32 * vz + HEIGHT / 2
    place_window(game, "lb-map-info", int(min(max(sx, 20), WIDTH - 700)), int(min(max(sy + 30, 20), HEIGHT - 400)))


def line_in_world(game: t.Game) -> int:
    """The circuit line placed west of the gear district, built (as robots would), powered from the base and fed: its placement."""
    game.call("clear_cursor")
    game.call("give", LINE_IDS["line"])
    game.call("place_from_cursor", LINE[0], LINE[1], 0)
    game.wait_ticks(30)
    game.call("clear_cursor")
    instance = placements(game, LINE_IDS["line"])[0]
    ax, ay = instance["anchor"]["x"], instance["anchor"]["y"]
    # (the plans built as robots would; they come over a few ticks after placing)
    build = (f"local n = 0 for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{{area = {{{{{ax - 2}, {ay - 2}}}, {{{ax + 60}, {ay + 30}}}}}, "
             "type = 'entity-ghost'}) do g.revive({ raise_revive = true }) n = n + 1 end rcon.print(tostring(n))")
    t.wait_until(lambda: game.wait_ticks(20) or game.run(build).strip() == "0", 60, 0.2)
    # (a pole beside the line's corner, then along above it, so the chain stays clear of the line as it grows east)
    game.run(f"local s = game.surfaces.nauvis local p = s.create_entity{{name = 'medium-electric-pole', force = 'player', position = {{{ax - 0.5}, {ay - 1.5}}}}} "
             f"local q = s.find_entities_filtered{{position = {{{ax + 1.5}, {ay + 1.5}}}, radius = 1, type = 'electric-pole'}}[1] "
             "p.get_wire_connector(defines.wire_connector_id.pole_copper, true).connect_to(q.get_wire_connector(defines.wire_connector_id.pole_copper, true))")
    run_lua(game, POWER_CHAIN % {"x": ax - 0.5, "y": ay - 1.5, "waypoints": "{{%s, %s}}" % (ax + 48, ay - 1.5),
                                 "x1": ax - 2, "x2": ax + 60, "y1": ay - 3, "y2": ay + 30})
    # (a roboport east of the line, on the chain's power, with what a longer line needs)
    roboport(game, ax + 46, ay + 4, {"electric-furnace": 20, "assembling-machine-1": 20, "fast-inserter": 60, "long-handed-inserter": 20,
                                     "fast-transport-belt": 200, "small-electric-pole": 60})
    run_lua(game, FEEDER % {"ox": ax + 1.5, "oy": ay + 0.5, "ix": ax + 1.5, "iy": ay + 17.5, "outy": ay + 23.5, "x1": ax, "x2": ax + 60})
    return instance["id"]


# The balancer: one blueprint with two sliders, inputs (2 to 4) and outputs (3 to 8); a rule picks which balancer it places. The balancers are the
# community's "Belt Balancers Book" (in the flow corpus, tools/flow_fetch_blueprints.py), one of each size.
BALANCER_BOOK = t.ITEST / "flow_blueprints" / "-KioxPCe3zEvkTMzU2KN.txt"
BALANCER = (-2430, 262)
INPUTS, OUTPUTS = range(2, 5), range(3, 9)


def balancers(game: t.Game) -> str:
    """The balancers imported, one blueprint each, and the balancer blueprint that picks among them: its id."""
    import base64
    import json
    import zlib
    book = json.loads(zlib.decompress(base64.b64decode(BALANCER_BOOK.read_text().strip()[1:])))
    wanted = {f"{i} to {o}": None for i in INPUTS for o in OUTPUTS}
    for entry in book["blueprint_book"]["blueprints"]:
        label = entry["blueprint"].get("label", "")
        size = label.split(" (")[0]
        if size in wanted and wanted[size] is None:
            entry["blueprint"]["label"] = f"Balancer {size}"
            text = "0" + base64.b64encode(zlib.compress(json.dumps({"blueprint": entry["blueprint"]}).encode())).decode()
            made = game.call("import_text", text)
            wanted[size] = made["ids"][-1]
            game.call("design_meta", wanted[size], "Logistics/Balancers", "From the community's Belt Balancers Book.")
    missing = [size for size, design in wanted.items() if design is None]
    if missing:
        raise RuntimeError(f"balancers missing from the book: {missing}")
    ox, oy = BALANCER
    clear(game, ox - 2, oy - 2, ox + 2, oy + 2)
    game.call("capture", "sc-balancer", ox - 1, oy - 1, ox + 1, oy + 1)
    game.call("rename", "sc-balancer", "Belt balancer")
    game.call("design_meta", "sc-balancer", "Logistics", "Choose how many belts go in and out: it places the right balancer.")
    link = game.call("link", "sc-balancer", wanted["2 to 4"], 0, 0, 0)["link"]
    rules = [{"when": [{"param": "inputs", "op": "==", "value": i}, {"param": "outputs", "op": "==", "value": o}], "value": wanted[f"{i} to {o}"]}
             for i in INPUTS for o in OUTPUTS]
    defined = game.call("params_define", "sc-balancer", {
        "params": [
            {"id": "inputs", "name": "inputs", "type": "number", "default": 2, "min": INPUTS[0], "max": INPUTS[-1], "integer": True},
            {"id": "outputs", "name": "outputs", "type": "number", "default": 4, "min": OUTPUTS[0], "max": OUTPUTS[-1], "integer": True},
            {"id": "balancer", "name": "balancer", "type": "design", "default": wanted["2 to 4"], "rules": rules},
        ],
        "links": {link: {"design_param": "balancer"}}})
    print("balancer", defined, flush=True)
    return "sc-balancer"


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
    game.run("for _, name in pairs({'lb-frame', 'lb-dashboard', 'lb-pp', 'lb-merge-part', 'lb-map-info', 'lb-params'}) do "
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
    """The editor's figures worked out to the end (not the quick estimate shown first, its figures marked with a ~)."""
    game.call("flow_refresh_now")
    t.wait_until(lambda: game.last_flow_report().get("machines") and not (game.last_flow_report().get("debug") or {}).get("job"), 300)
    # (the figures drawn at the belt ends and on the machines: those of the estimate carry a ~; the status's lines are no text, and are passed over)
    provisional = ("local o = storage.lb.lab.open[1] local n = 0 for _, m in ipairs(o and o.flow_marks or {}) do "
                   "local ok, text = pcall(function() return m.valid and m.text end) "
                   "if ok and text and serpent.line(text):find('~', 1, true) then n = n + 1 end end rcon.print(n)")
    t.wait_until(lambda: mod_lua(game, provisional).strip() == "0", 120, 0.5)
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


def slot(game: t.Game, design: str) -> tuple:
    """Where a blueprint's parts stand in the editor (its own coordinates are relative to this)."""
    x, y = mod_lua(game, f"local s = storage.lb.lab.slots['{design}'] rcon.print(s.x .. ',' .. s.y)").strip().split(",")
    return float(x), float(y)


def starved(game: t.Game) -> tuple:
    """The machine of the gear row that the bug starves, in the editor."""
    sx, sy = slot(game, GEAR)
    elements = game.call("definition", GEAR)["elements"]
    m = sorted((e for e in elements if e["name"] == "assembling-machine-2"), key=lambda e: e["x"])[2]
    return sx + m["x"], sy + m["y"]


def line_ready(game: t.Game, value: int) -> None:
    """The circuit line set to `value` circuit assemblers in its values window, and built by its robots."""
    line = placements(game, LINE_IDS["line"])[0]["id"]
    game.call("params_values_open", line)
    game.call("gui_act", "lb-pp", "lb-pp-slider", "slide", value)
    game.wait_ticks(30)
    close_windows(game)
    ax, ay = LINE[0] - 8, LINE[1] - 12
    t.wait_until(lambda: game.run(f"rcon.print(tostring(game.surfaces.nauvis.count_entities_filtered{{area = {{{{{ax - 2}, {ay - 2}}}, {{{ax + 50}, {ay + 30}}}}}, "
                                  "type = 'entity-ghost'}))").strip() == "0", 300, 1)


def gallery(game: t.Game) -> None:
    for old in GALLERY.glob("*.png"):
        old.unlink()
    rows = block(game)
    hero_x, hero_y = hero(game)

    # The gear row in the editor with its inputs and outputs: the figure at the end of the output belt; the machine status, which shows the machine
    # the bug starves; the performance report.
    edit(game, GEAR)
    wire_up(game)
    out = gear_out(game)
    editor_look(game, 1240, 2.6, at=(out[0] - 2, out[1]))
    keep(picture(game, "belt-ends"), "03-belt-ends")
    game.call("gui_click", "lb-efficiency")
    game.wait_ticks(60)
    editor_look(game, 1100, 1.9, at=starved(game))
    keep(picture(game, "status"), "04-machine-status")
    game.call("gui_click", "lb-dashboard-open")
    game.wait_ticks(30)
    place_window(game, "lb-dashboard", WIDTH - 900, 260)
    editor_look(game, 830, 0.95)
    keep(picture(game, "report"), "05-performance-report")
    game.call("gui_click", "lb-efficiency")
    leave_editor(game, save=False)

    # Fix it once: the two inserters put back in the editor. Every copy gets them as ghosts, and the robots build them.
    edit(game, GEAR)
    wire_up(game)
    fix_bug(game)
    figures_ready(game)
    leave_editor(game, save=True)
    camera(game, hero_x + 4, hero_y - 10, 0.8)
    t.wait_until(lambda: bots_flying(game, ROBOT_AREA) > 10, 60, 0.1)
    game.wait_ticks(20)
    keep(picture(game, "fix"), "02-fix-spreads")
    (x1, y1), (x2, y2) = ROBOT_AREA
    t.wait_until(lambda: game.run(f"rcon.print(tostring(game.surfaces.nauvis.count_entities_filtered{{area = {{{{{x1}, {y1}}}, {{{x2}, {y2}}}}}, "
                                  "type = 'entity-ghost'}))").strip() == "0", 300, 2)
    game.wait_ticks(300)  # (the robots home)
    keep_others(game, rows[2])

    # The block: every row in its box, green; the one mended by hand amber. Pointing at a name shows what that copy makes.
    camera(game, hero_x, hero_y, 0.9)
    show_info(game, rows[1])
    keep(picture(game, "placements"), "01-placements")
    close_windows(game)

    # The conflict: the hand-placed inserters against the blueprint's.
    game.call("merge_part_click", rows[2], False)
    game.wait_ticks(40)
    keep(picture(game, "conflict"), "06-conflict")
    game.call("gui_click", "lb-merge-part-cancel")
    close_windows(game)

    # Parameters: the circuit line in the editor, with its parameters (one chosen, two worked out by formulas)...
    edit(game, LINE_IDS["line"])
    wire_up(game)
    game.call("params_editor_open")
    game.wait_ticks(30)
    place_window(game, "lb-params", WIDTH - 1000, 200)
    editor_look(game, 760, 1.05)
    keep(picture(game, "line-editor"), "07-line-parameters")
    close_windows(game)
    leave_editor(game, save=False)
    # ...and in the world, set to 4 circuit assemblers: 10 furnaces and 6 cable assemblers came with them.
    line_ready(game, 4)
    camera(game, LINE[0] + 12, LINE[1] + 2, 0.85)
    game.call("params_values_open", placements(game, LINE_IDS["line"])[0]["id"])
    game.wait_ticks(20)
    place_window(game, "lb-pp", WIDTH - 780, 220)
    keep(picture(game, "line"), "08-line-scaled")
    close_windows(game)

    # The balancer: 4 belts in, 8 out, and the balancer the rules picked for that.
    balancer = placements(game, "sc-balancer")[0]["id"]
    game.call("params_values_open", balancer)
    game.call("gui_act", "lb-pp", "lb-pp-slider", "slide", 4, 1)
    game.call("gui_act", "lb-pp", "lb-pp-slider", "slide", 8, 2)
    t.wait_until(lambda: game.run("rcon.print(tostring(game.surfaces.nauvis.count_entities_filtered{area = {{-2450, 240}, {-2400, 290}}, "
                                  "type = 'entity-ghost'}))").strip() == "0", 300, 1)
    game.wait_ticks(120)
    camera(game, BALANCER[0] + 6, BALANCER[1] + 4, 1.6)
    game.call("params_values_open", balancer)
    game.wait_ticks(20)
    place_window(game, "lb-pp", WIDTH - 780, 220)
    keep(picture(game, "balancer"), "09-balancer")
    close_windows(game)

    # The whole factory: what every placement makes and uses, added up.
    camera(game, CIRCUITS[0], CIRCUITS[1], 0.55)
    main_window(game, 3)
    keep(picture(game, "production"), "10-production")
    close_windows(game)

    # The library, in folders.
    camera(game, CIRCUITS[0], CIRCUITS[1], 0.55)
    main_window(game, 1)
    game.call("gui_click", "lb-folder-go-Circuits", {"path": "Circuits"}, True)
    game.wait_ticks(20)
    keep(picture(game, "library"), "11-library")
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


# ---- the mouse ----------------------------------------------------------------------------------------------------------------------------------
# The pictures the game takes have no mouse in them. What the scene clicks is put down as it is done: (frame, kind, x, y, x2, y2), in pixels of
# the 1920 frame, kind "click" or "drag" (pressed from x, y to x2, y2). compose() draws a mouse that moves to each in the frames before it.
CURSOR = []
CUTS = set()  # (recorded frames left out of the video: a button greyed for a tick, to find it)
BOXES = t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "lb-box"

FIND = r"""
local p = game.players[1]
local want = %(tags)s
local found = {}
local function find(e)
  if e.name == '%(name)s' then
    local ok = true
    for k, v in pairs(want) do if not e.tags or e.tags[k] ~= v then ok = false end end
    if ok then found[#found + 1] = e end
  end
  for _, c in pairs(e.children) do find(c) end
end
for _, root in pairs({p.gui.screen, p.gui.top, p.gui.left, p.gui.center, p.gui.relative}) do find(root) end
local e = found[%(nth)d]
storage.showcase_el = e
if not e then rcon.print('') return end
if e.type == 'slider' then rcon.print(e.get_slider_minimum() .. ',' .. e.get_slider_maximum()) else rcon.print('found') end
"""


def lua_value(value) -> str:
    return f"'{value}'" if isinstance(value, str) else str(value).lower() if isinstance(value, bool) else str(value)


def rec_frame(game: t.Game) -> int:
    """The frame the next tick's picture will be."""
    return int(game.run("rcon.print(tostring(storage.rec and storage.rec.n or 0))").strip()) + 1


def element_box(game: t.Game, name: str, tags: dict = None, nth: int = 1):
    """Where a GUI element is on the screen (1920 pixels), and a slider's range: from two pictures of the screen, the element greyed in one, at an
    empty spot of the map (nothing behind the windows moves between them)."""
    from PIL import Image, ImageChops
    lua_tags = "{" + ", ".join(f"{k} = {lua_value(v)}" for k, v in (tags or {}).items()) + "}"
    found = run_lua(game, FIND % {"name": name, "tags": lua_tags, "nth": nth}).strip()
    if not found:
        raise RuntimeError(f"no element {name} {tags or ''}")
    shutil.rmtree(BOXES, ignore_errors=True)
    recording_on = game.run("rcon.print(tostring(storage.rec and storage.rec.on or false))").strip() == "true"
    first = rec_frame(game)
    shot = ("game.take_screenshot({ player = game.players[1], by_player = game.players[1], show_gui = true, surface = game.surfaces.nauvis, "
            "position = {0, -30000}, path = 'lb-box/%s.png', daytime = 0 })")
    game.run("storage.showcase_el.enabled = false " + shot % "off")
    game.wait_ticks(1)
    game.run("storage.showcase_el.enabled = true " + shot % "on")
    game.wait_ticks(1)
    if recording_on:
        CUTS.update(range(first, rec_frame(game)))
    paths = [BOXES / "off.png", BOXES / "on.png"]
    t.wait_until(lambda: all(p.exists() and p.stat().st_size > 0 for p in paths), 60, 0.2)
    time.sleep(0.3)
    a, b = (Image.open(p).convert("L") for p in paths)
    box = ImageChops.difference(a, b).point(lambda v: 255 if v > 24 else 0).getbbox()
    if not box:
        raise RuntimeError(f"element {name} not seen")
    box = tuple(v / SCALE for v in box)
    slider = tuple(float(v) for v in found.split(",")) if "," in found else None
    return box, slider


def screen_of(game: t.Game, x: float, y: float) -> tuple:
    """A point of the world on the frame (1920 pixels), as the view is now."""
    vx, vy, vz = (float(v) for v in game.run("local v = storage.view rcon.print(v.x .. ',' .. v.y .. ',' .. v.z)").strip().split(","))
    return ((x - vx) * 32 * vz + WIDTH / 2) / SCALE, ((y - vy) * 32 * vz + HEIGHT / 2) / SCALE


def mouse_to(game: t.Game, x: float, y: float, kind: str = "click", to=None) -> None:
    """The mouse goes to (x, y) on the frame and clicks there (or presses and drags to `to`); the time for it to get there is waited first."""
    game.wait_ticks(36)
    frame = rec_frame(game)
    CURSOR.append((frame, kind, x, y) + (tuple(to) if to else (x, y)))


def click(game: t.Game, name: str, tags: dict = None, act=None) -> None:
    """A button clicked with the mouse: it moves there, then the click (gui_click, or `act`)."""
    box, _ = element_box(game, name, tags)
    mouse_to(game, (box[0] + box[2]) / 2, (box[1] + box[3]) / 2)
    if act:
        act()
    else:
        game.call("gui_click", name, tags or {})


def slide(game: t.Game, value: int, nth: int = 1) -> None:
    """A slider of the values window dragged to `value` with the mouse."""
    box, (low, high) = element_box(game, "lb-pp-slider", None, nth)
    old = int(float(game.run("rcon.print(tostring(storage.showcase_el.slider_value))").strip()))
    pad = 10
    def at(v):
        return box[0] + pad + (v - low) / max(1, high - low) * (box[2] - box[0] - 2 * pad), (box[1] + box[3]) / 2
    mouse_to(game, *at(old), kind="drag", to=at(value))
    game.wait_ticks(16)
    game.call("gui_act", "lb-pp", "lb-pp-slider", "slide", value, nth)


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


MOVE = 22  # (frames the mouse takes to reach what it clicks)


def mouse_at(number: int):
    """Where the mouse is in recorded frame `number`, whether it is pressed, and how far into a click it is (for the ring): None when it is not
    shown. It comes in a little before its first click, moves from one to the next, and goes some seconds after the last."""
    previous = nxt = None
    for event in CURSOR:
        if event[0] <= number:
            previous = event
        elif nxt is None:
            nxt = event
    def ease(f):
        return f * f * (3 - 2 * f)
    def rest(event):
        return (event[4], event[5]) if event[1] == "drag" else (event[2], event[3])
    if previous and previous[1] == "drag" and number - previous[0] < MOVE * 0.7:
        f = ease((number - previous[0]) / (MOVE * 0.7))
        return (previous[2] + (previous[4] - previous[2]) * f, previous[3] + (previous[5] - previous[3]) * f), True, None
    if nxt and nxt[0] - number <= MOVE:
        f = ease(1 - (nxt[0] - number) / MOVE)
        if previous and nxt[0] - previous[0] <= 240:
            start = rest(previous)
        else:
            start = (nxt[2] + 160, nxt[3] + 120)
        return (start[0] + (nxt[2] - start[0]) * f, start[1] + (nxt[3] - start[1]) * f), nxt[1] == "drag" and f > 0.95, None
    if previous and number - previous[0] <= 150:
        ring = (number - previous[0]) / 9 if previous[1] == "click" and number - previous[0] < 9 else None
        return rest(previous), False, ring
    return None


def draw_mouse(image, at, pressed: bool, ring) -> None:
    """The game's own kind of mouse pointer: a white arrow with a dark edge, and a ring where it clicks."""
    from PIL import Image, ImageDraw, ImageFilter
    x, y = at
    layer = Image.new("RGBA", image.size, (0, 0, 0, 0))
    draw = ImageDraw.Draw(layer, "RGBA")
    if ring is not None:
        r = 10 + 26 * ring
        draw.ellipse((x - r, y - r, x + r, y + r), outline=ORANGE + (int(255 * (1 - ring)),), width=5)
    k = 1.45 * (0.9 if pressed else 1.0)
    arrow = [(0, 0), (0, 25), (6, 19.5), (10.5, 29), (14.5, 27.2), (10.2, 18), (18, 18)]
    points = [(x + px * k, y + py * k) for px, py in arrow]
    shade = Image.new("RGBA", image.size, (0, 0, 0, 0))
    ImageDraw.Draw(shade).polygon([(px + 3, py + 4) for px, py in points], fill=(0, 0, 0, 120))
    image.alpha_composite(shade.filter(ImageFilter.GaussianBlur(3)))
    draw.polygon(points, fill=(255, 255, 255, 255), outline=(20, 20, 20, 255), width=2)
    image.alpha_composite(layer)


def end_background(phase: float):
    """The end card's ground: dark blueprint paper with its grid, and on it, faintly, the same cell drawn again and again in rows, as copies of
    one blueprint; all of it drifting slowly."""
    from PIL import Image, ImageDraw
    import math
    image = Image.new("RGB", (1920, 1080), (16, 38, 68))
    draw = ImageDraw.Draw(image, "RGBA")
    for r in range(1000, 0, -40):
        draw.ellipse((960 - r * 1.5, 540 - r, 960 + r * 1.5, 540 + r), fill=(40, 84, 140, 10))
    shift = phase * 48
    for k in range(-2, 1920 // 32 + 3):
        x = k * 32 + shift % 160 - 160
        major = (k % 5) == 0
        draw.line((x, 0, x, 1080), fill=(140, 190, 240, 46 if major else 18), width=2 if major else 1)
    for k in range(-2, 1080 // 32 + 3):
        y = k * 32
        major = (k % 5) == 0
        draw.line((0, y, 1920, y), fill=(140, 190, 240, 46 if major else 18), width=2 if major else 1)
    chalk = (210, 232, 252, 34)
    for row in range(3):
        for col in range(-1, 6):
            cx, cy = col * 400 + 200 + shift % 400 - (0 if row % 2 else 200), row * 400 + 140
            s = 64
            draw.rectangle((cx - s, cy - s, cx + s, cy + s), outline=chalk, width=4)
            pts = []
            for i in range(33):
                a = 2 * math.pi * i / 32
                rr = s * 0.48 if i % 4 in (1, 2) else s * 0.36
                pts.append((cx + rr * math.cos(a), cy + rr * math.sin(a)))
            draw.line(pts, fill=chalk, width=4)
            for side in (-1, 1):
                by = cy + side * (s + 44)
                draw.rectangle((cx - 160, by - 14, cx + 160, by + 14), outline=chalk, width=3)
                for j in range(-3, 4):
                    bx = cx + j * 46
                    draw.line((bx - 6, by - 7, bx + 6, by, bx - 6, by + 7), fill=chalk, width=3)
                draw.line((cx, cy + side * s, cx, by - side * 14), fill=chalk, width=4)
    return image.convert("RGBA")


END_FRAMES = 170  # (the end card, after the last recorded frame: a crossfade, then the title)


def compose(marks: list, out: pathlib.Path) -> int:
    """Every recorded frame at 1920x1080 with the caption of its part (fading in over a few frames) and the mouse, then the end card with the
    title; the number of frames. `marks`: (first frame, heading, line), a heading of None for no caption."""
    from PIL import Image
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(parents=True)
    files = sorted(FRAMES.glob("*.jpg"), key=lambda p: int(p.stem))
    n = 0
    last = None
    for path in files:
        number = int(path.stem)
        if number in CUTS:
            continue
        current = None
        for mark in marks:
            if number >= mark[0]:
                current = mark
        image = Image.open(path).convert("RGB").resize((1920, 1080), Image.LANCZOS).convert("RGBA")
        last = image.copy()
        mouse = mouse_at(number)
        if mouse:
            draw_mouse(image, *mouse)
        if current and current[1]:
            # (the same caption again, after a pause of the recording or a time-lapse, goes on without fading in again)
            start = current[0]
            for earlier in reversed([m for m in marks if m[0] < current[0]]):
                if earlier[1] != current[1]:
                    break
                start = earlier[0]
            caption(image, current[1], current[2], min(1.0, (number - start + 1) / 6))
        n += 1
        image.convert("RGB").save(out / f"{n:05d}.jpg", quality=93)
    for k in range(END_FRAMES):
        ground = end_background(k / END_FRAMES)
        fade = min(1.0, k / 24)
        image = Image.blend(last, ground, fade) if last is not None and fade < 1 else ground
        if k >= 12:
            title(image, min(1.0, (k - 12) / 12))
        n += 1
        image.convert("RGB").save(out / f"{n:05d}.jpg", quality=93)
    return n


def map_button(game: t.Game, action: str, instance: int) -> tuple:
    """Where a placement's button on the map is (the game view's): `action` lb-open-def (its pencil), lb-pp-open (its values) or lb-map-name."""
    if action == "lb-open-def":
        key, value = "definition", "'%s'" % next(i["definition"] for i in game.call("instances") if i["id"] == instance)
    else:
        key, value = "instance", str(instance)
    near = game.call("map_outlines", instance)["tile"]
    text = mod_lua(game, f"""
        local best
        for _, b in ipairs(storage.lb.map_buttons and storage.lb.map_buttons[1] or {{}}) do
          if b.action == '{action}' and b.view ~= 'chart' and b.tags and b.tags.{key} == {value} then
            local x, y = (b.left + b.right) / 2, (b.top + b.bottom) / 2
            local d = (x - {near['left']}) ^ 2 + (y - {near['top']}) ^ 2
            if not best or d < best[3] then best = {{x, y, d}} end
          end
        end
        rcon.print(best and (best[1] .. ',' .. best[2]) or '')""").strip()
    if not text:
        raise RuntimeError(f"no map button {action} for {instance}")
    x, y = (float(v) for v in text.split(","))
    return x, y


def click_map(game: t.Game, x: float, y: float) -> None:
    """A click on the map at (x, y) with the mouse."""
    mouse_to(game, *screen_of(game, x, y))
    game.call("map_click", x, y)


def video(game: t.Game) -> pathlib.Path:
    rows = block(game)
    hero_x, hero_y = hero(game)
    copies = len(placements(game, GEAR))
    shutil.rmtree(FRAMES, ignore_errors=True)
    CURSOR.clear()
    CUTS.clear()
    game.run(RECORDER.replace(chr(10), ' '))
    game.run("game.speed = 0.3")
    marks = []

    def mark(heading, line=None):
        marks.append((recording(game, True, 2, alt=True) + 1, heading, line))

    def hold(seconds):
        game.wait_ticks(int(seconds * 60))

    def off():
        recording(game, False, alt=True)

    def timelapse(area, cap=120, every=30):
        """The robots at work, a picture every `every` ticks, until the plans in the area are built and what goes is taken away (at most `cap`
        frames); the caption stays."""
        (x1, y1), (x2, y2) = area
        game.run("game.forces.player.worker_robots_speed_modifier = 1.5")
        first = recording(game, True, every=every, alt=True)
        count = (f"local s, a = game.surfaces.nauvis, {{{{{x1}, {y1}}}, {{{x2}, {y2}}}}} "
                 "rcon.print(tostring(s.count_entities_filtered{area = a, type = 'entity-ghost'} + s.count_entities_filtered{area = a, to_be_deconstructed = true}))")
        t.wait_until(lambda: game.run(count).strip() == "0" or frame_count() - first > cap, 400, 0.5)
        game.wait_ticks(every * 2)
        recording(game, True, every=2, alt=True)
        game.run("game.forces.player.worker_robots_speed_modifier = 0.6")

    # 1. The district: rows of gear assemblers, all placements of one blueprint. Into its middle column; what one copy makes, from its name.
    camera(game, DISTRICT[0], DISTRICT[1], 0.32)
    mark("Living Blueprints", "Every copy stays linked to its blueprint")
    hold(4)
    glide(game, hero_x, hero_y, 0.9, 170)
    hold(1)
    mark("What every copy makes", "Click a placement's name")
    click_map(game, *map_button(game, "lb-map-name", rows[1]))
    game.wait_ticks(4)
    box = game.call("map_outlines", rows[1])["tile"]
    sx, sy = screen_of(game, box["left"], box["top"])
    place_window(game, "lb-map-info", int(min(max(sx * SCALE, 20), WIDTH - 700)), int(min(max(sy * SCALE + 30, 20), HEIGHT - 400)))
    hold(6)
    close_windows(game)
    hold(1)

    # 2. Its blueprint opened from the pencil by its name; in the editor, inputs and outputs added with one click, the figure at the end of the
    # belt, the machine status.
    mark("Open its blueprint", "The pencil by its name")
    game.run("local p, c = game.players[1], storage.showcase_character if p.controller_type == defines.controllers.god and c and c.valid then "
             "p.set_controller({ type = defines.controllers.character, character = c }) end")
    click_map(game, *map_button(game, "lb-open-def", rows[1]))
    game.wait_ticks(10)
    off()
    if not t.wait_until(lambda: (lambda o: o.get("open") and not o.get("opening"))(game.call("lab_opening")), 180, 0.5):
        raise RuntimeError("the editor did not open")
    game.wait_ticks(90)
    editor_look(game, 960, 1.3)
    mark("Add inputs and outputs", "One click: belts fed, products taken away")
    hold(1.5)
    click(game, "lb-wire")
    hold(2)
    off()
    figures_ready(game)
    out = gear_out(game)
    mark("See what it makes", "The figures at the end of every belt")
    hold(1)
    editor_glide(game, 1240, 2.6, 80, at=(out[0] - 2, out[1]))
    hold(4)
    editor_glide(game, 960, 1.3, 60)
    mark("...and what holds it back", "This machine never gets iron plates")
    click(game, "lb-efficiency")
    hold(0.5)
    editor_glide(game, 1100, 2.0, 80, at=starved(game))
    hold(5)

    # 3. The fix, once: the inserter put back; the machine runs. Save changes.
    mark("Fix it once", "Put the missing inserter back")
    sx, sy = slot(game, GEAR)
    x, y, _ = bug_spot(game)
    mouse_to(game, *screen_of(game, sx + x, sy + y))
    fix_bug(game)
    hold(1.5)
    off()
    figures_ready(game)
    mark("Fix it once", "The machine runs at full speed")
    hold(3.5)
    click(game, "lb-commit")
    game.wait_ticks(20)
    if has_button(game, "lb-do-commit"):
        mark("Save it", "It says which placements it updates")
        hold(3.5)
        click(game, "lb-do-commit")
        game.wait_ticks(20)
    off()
    t.wait_until(lambda: on_nauvis(game) and not screen_has(game, "lb-banner"), 180, 0.5)
    game.wait_ticks(120)
    close_windows(game)

    # 4. Back in the column, out to the district: every copy has the fix as plans. The robots build them.
    camera(game, hero_x, hero_y, 0.9)
    mark("Every copy gets the fix", f"All {copies} placements, as plans for the robots")
    hold(3.5)
    glide(game, DISTRICT[0], DISTRICT[1] + 4, 0.42, 120)
    hold(1)
    mark("Robots build it")
    timelapse(ROBOT_AREA, cap=110)
    hold(1.5)
    off()
    keep_others(game, rows[2])

    # 5. Parameters: the circuit line in the editor, its parameters (one chosen, two by formulas)...
    edit(game, LINE_IDS["line"])
    wire_up(game)
    editor_look(game, 760, 1.05)
    mark("Parameters", "Your blueprint can have sliders")
    hold(1.5)
    click(game, "lb-params-open")
    game.wait_ticks(4)
    place_window(game, "lb-params", WIDTH - 1000, 200)
    mark("Parameters", "Furnaces and cable follow the circuits by formula")
    hold(7)
    off()
    close_windows(game)
    leave_editor(game, save=False)

    # ...and in the world: one slider, and the whole line grows in its ratio; the robots build it.
    line = placements(game, LINE_IDS["line"])[0]["id"]
    camera(game, LINE[0] + 12, LINE[1] + 2, 0.85)
    mark("One slider", "The whole line grows in its ratio")
    hold(1)
    click_map(game, *map_button(game, "lb-pp-open", line))
    game.wait_ticks(4)
    place_window(game, "lb-pp", WIDTH - 780, 220)
    hold(2)
    slide(game, 3)
    hold(1.5)
    slide(game, 4)
    hold(2.5)
    mark("One slider", "Robots build the new machines")
    timelapse(((LINE[0] - 10, LINE[1] - 14), (LINE[0] + 50, LINE[1] + 20)), cap=100)
    hold(2)
    off()
    close_windows(game)

    # 6. The balancer: a blueprint made of the community's balancers, two sliders, and rules that pick the one that fits. First in the editor, where
    # its rules are made...
    edit(game, "sc-balancer")
    editor_look(game, 700, 1.4)
    mark("A blueprint you make", "Its rules pick one of 18 balancers from the Belt Balancers Book")
    hold(1.5)
    click(game, "lb-params-open")
    game.wait_ticks(4)
    place_window(game, "lb-params", WIDTH - 1100, 160)
    hold(7.5)
    off()
    close_windows(game)
    leave_editor(game, save=False)

    # ...then in the world, size after size.
    balancer = placements(game, "sc-balancer")[0]["id"]
    camera(game, BALANCER[0] + 7, BALANCER[1] + 5, 1.15)
    mark("Choose the belts", "Its rules place the balancer that fits")
    hold(1)
    click_map(game, *map_button(game, "lb-pp-open", balancer))
    game.wait_ticks(4)
    place_window(game, "lb-pp", WIDTH - 780, 220)
    hold(1.5)
    inputs, outputs = 2, 4
    area = ((BALANCER[0] - 20, BALANCER[1] - 20), (BALANCER[0] + 30, BALANCER[1] + 30))
    for new_in, new_out in ((2, 3), (3, 5), (4, 6), (4, 8)):
        if new_in != inputs:
            slide(game, new_in, 1)
            hold(0.6)
        if new_out != outputs:
            slide(game, new_out, 2)
        inputs, outputs = new_in, new_out
        mark("Choose the belts", f"{inputs} belts in, {outputs} out")
        hold(1.5)
        timelapse(area, cap=40, every=12)
        hold(1.5)
    off()
    close_windows(game)

    # 7. The whole factory, added up.
    camera(game, CIRCUITS[0], CIRCUITS[1], 0.55)
    main_window(game, 3)
    mark("Your whole factory", "Added up from every placement")
    hold(6)
    off()
    close_windows(game)
    game.run("game.speed = 1")

    # The frames with their captions and the mouse, and the end card, made into the video (and a smaller copy, under 30 MB, to send).
    import tempfile
    work = pathlib.Path(tempfile.mkdtemp(prefix="lb-video-"))
    count = compose(marks, work)
    VIDEO.mkdir(parents=True, exist_ok=True)
    target = VIDEO / "showcase.mp4"
    ffmpeg = shutil.which("ffmpeg") or r"C:\Users\Philipp\scoop\shims\ffmpeg.exe"
    subprocess.run([ffmpeg, "-y", "-loglevel", "error", "-framerate", str(FPS), "-i", str(work / "%05d.jpg"), "-c:v", "libx264", "-preset", "slow",
                    "-crf", "26", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(target)], check=True)
    small = ROOT / "screenshots" / "showcase-small.mp4"
    subprocess.run([ffmpeg, "-y", "-loglevel", "error", "-i", str(target), "-vf", "scale=1280:-2", "-c:v", "libx264", "-preset", "slow",
                    "-crf", "28", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(small)], check=True)
    shutil.rmtree(work, ignore_errors=True)
    print(f"video: {target} ({count} frames, {count / FPS:.0f} s); small copy {small}")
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
