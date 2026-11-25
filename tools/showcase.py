"""The mod portal's gallery pictures and the showcase video, made the same way every time.

Played on a real base: a copy of the megabase of tools/megabase.py (Klonan's "4k trains Megagrid", base game and Elevated Rails, with 26 of
its rows of machines made into blueprints and 715 placements). Its own instance (`v`: own ports, config and client folder, so the tests, the
play game and the sample game are untouched), its own mods folder with a copy of the mod as of the last commit (see snapshot_mod), and its own
copy of the save (the megabase's save is not changed). The scenes are played through the test interface as a player would, and the pictures
and the video's frames are taken by the game itself (the client renders 2560x1440; the pictures are scaled or cropped to 1920x1080). The
captions and the title are drawn on the frames afterwards as Factorio-style panels, in the game's own font. See tools/TESTING.md, "Gallery and
video".

Usage: python tools/showcase.py world      start the game, set the scene up (see prepare) and leave it running, to look at
       python tools/showcase.py gallery    the pictures, into docs/images/gallery (a fresh game: about 15 minutes)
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
    storage chest of fast inserters, as a player has them for the blueprint's fix."""
    for x, y in PORTS:
        run_lua(game, f"""
            local s, f = game.surfaces.nauvis, game.forces.player
            for _, e in pairs(s.find_entities_filtered{{area = {{{{{x - 8}, {y - 6}}}, {{{x + 8}, {y + 6}}}}}, type = {{'tree', 'simple-entity'}}}}) do e.destroy() end
            local at = s.find_non_colliding_position('roboport', {{{x}, {y}}}, 10, 1, true)
            local port = s.create_entity{{name = 'roboport', position = at, force = f}}
            port.insert({{name = 'construction-robot', count = 150}})
            local chest = s.create_entity{{name = 'storage-chest', force = f,
              position = s.find_non_colliding_position('storage-chest', {{at.x + 3, at.y + 3}}, 6, 0.5, true)}}
            chest.insert({{name = 'fast-inserter', count = 200}})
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
    robots(game)
    # (the megabase's robots are researched far: at that speed an upgrade is done before it can be seen)
    game.run("game.forces.player.worker_robots_speed_modifier = 0.6")
    bug(game)
    # (west of the district: the circuit line and the balancer, each with its parameters, built and powered, a roboport beside each)
    circuit_line(game)
    line_in_world(game)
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


# The bug: the gear row's middle-left machine has no input inserters, in the blueprint and so in every copy (it never gets plates). One copy, the
# third row of the block, was mended by hand with two plain inserters: the blueprint's fix runs into them.
BUG = [(5.5, 5.5), (7.5, 5.5)]


def bug(game: t.Game) -> None:
    elements = game.call("definition", GEAR)["elements"]
    for x, y in BUG:
        element = next(e for e in elements if e["name"] == "fast-inserter" and e["x"] == x and e["y"] == y)
        game.call("edit_definition", GEAR, {"op": "remove", "element_id": element["id"]})
    game.wait_ticks(120)
    hand = game.call("map_outlines", block(game)[2])["tile"]
    run_lua(game, f"""
        local s = game.surfaces.nauvis
        local mended = {{}}
        for _, e in pairs(s.find_entities_filtered{{area = {{{{-2300, 200}}, {{100, 2300}}}}, name = 'fast-inserter', to_be_deconstructed = true}}) do
          local at, d = e.position, e.direction
          if at.x > {hand['left']} and at.x < {hand['right']} and at.y > {hand['top'] + 3} and at.y < {hand['bottom'] - 3} then mended[#mended + 1] = {{at, d}} end
          e.destroy({{ raise_destroy = true }})
        end
        for _, m in pairs(mended) do
          s.create_entity{{name = 'inserter', position = m[1], direction = m[2], force = 'player', raise_built = true}}
        end
        rcon.print(#mended)""")
    game.wait_ticks(120)


def fix_bug(game: t.Game, pause: int = 0) -> None:
    """In the editor: the two missing inserters put back."""
    for x, y in BUG:
        game.call("lab_place", GEAR, "fast-inserter", x, y, 8)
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


def slot(game: t.Game, design: str) -> tuple:
    """Where a blueprint's parts stand in the editor (its own coordinates are relative to this)."""
    x, y = mod_lua(game, f"local s = storage.lb.lab.slots['{design}'] rcon.print(s.x .. ',' .. s.y)").strip().split(",")
    return float(x), float(y)


def starved(game: t.Game) -> tuple:
    """The machine of the gear row that the bug starves, in the editor."""
    sx, sy = slot(game, GEAR)
    return sx + 6.5, sy + 3.5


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
    hero_x = HERO[0] + 11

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
    camera(game, hero_x + 4, HERO[1] + 8, 0.8)
    t.wait_until(lambda: bots_flying(game, ROBOT_AREA) > 10, 60, 0.1)
    game.wait_ticks(20)
    keep(picture(game, "fix"), "02-fix-spreads")
    t.wait_until(lambda: game.run("rcon.print(tostring(game.surfaces.nauvis.count_entities_filtered{area = {{-2250, 235}, {-2100, 345}}, "
                                  "type = 'entity-ghost'}))").strip() == "0", 300, 2)
    game.wait_ticks(300)  # (the robots home)
    keep_others(game, rows[2])

    # The block: every row in its box, green; the one mended by hand amber. Pointing at a name shows what that copy makes.
    camera(game, hero_x, HERO[1] + 22, 0.9)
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
    game.run(RECORDER.replace(chr(10), ' '))
    game.run("game.speed = 0.3")
    marks = []

    def mark(heading, line=None, every=2, alt=False):
        marks.append((recording(game, True, every, alt) + 1, heading, line))

    def timelapse(heading, ghosts_area, cap=120):
        """The robots at work, a picture every half second of the game, until the plans in the area are built (at most `cap` frames)."""
        (x1, y1), (x2, y2) = ghosts_area
        game.run("game.forces.player.worker_robots_speed_modifier = 1.5")
        first = recording(game, True, every=30)
        marks.append((first + 1, heading, None))
        count = (f"rcon.print(tostring(game.surfaces.nauvis.count_entities_filtered{{area = {{{{{x1}, {y1}}}, {{{x2}, {y2}}}}}, "
                 "type = 'entity-ghost'}))")
        t.wait_until(lambda: game.run(count).strip() == "0" or frame_count() - first > cap, 300, 0.5)
        game.wait_ticks(60)
        recording(game, True, every=2)

    # 1. The district: rows of gear assemblers, all placements of one blueprint. Into one block; what one copy makes, from its name.
    camera(game, DISTRICT[0] + 30, DISTRICT[1] + 10, 0.28)
    mark("Living Blueprints", "Every copy stays linked to its blueprint")
    glide(game, hero_x, HERO[1] + 22, 0.9, 100)
    game.wait_ticks(10)
    show_info(game, rows[1])
    mark("What every copy makes", "Click its name")
    game.wait_ticks(110)
    recording(game, False)
    close_windows(game)

    # 2. The row in the editor: inputs and outputs added with one click, the figure at the end of the belt, the machine status.
    edit(game, GEAR)
    editor_look(game, 960, 1.05)
    mark("Add inputs and outputs", "One click: belts fed, products taken")
    game.wait_ticks(20)
    game.call("gui_click", "lb-wire")
    game.wait_ticks(50)
    recording(game, False)
    figures_ready(game)
    out = gear_out(game)
    mark("See what it makes", "At the end of every belt")
    game.wait_ticks(10)
    editor_glide(game, 1240, 2.6, 50, at=(out[0] - 2, out[1]))
    game.wait_ticks(40)
    editor_glide(game, 960, 1.05, 30)
    game.call("gui_click", "lb-efficiency")
    game.wait_ticks(10)
    mark("...and what holds it back", "This machine never gets plates")
    editor_glide(game, 1100, 1.9, 50, at=starved(game))
    game.wait_ticks(90)

    # 3. The fix, once: the two inserters put back; the machine runs. Save changes.
    mark("Fix it once")
    fix_bug(game, pause=10)
    game.wait_ticks(20)
    recording(game, False)
    figures_ready(game)
    recording(game, True)
    game.wait_ticks(70)
    game.call("gui_click", "lb-commit")
    game.wait_ticks(30)
    recording(game, False)
    leave_editor(game, save=True)

    # 4. Back in the block, out to the district: every copy has the fix as plans. The robots build them.
    camera(game, hero_x, HERO[1] + 22, 0.9)
    mark("Every copy gets the fix", "36 placements")
    game.wait_ticks(20)
    glide(game, DISTRICT[0], DISTRICT[1] + 12, 0.45, 70)
    game.wait_ticks(10)
    timelapse("Robots build it", ROBOT_AREA, cap=100)
    recording(game, False)
    keep_others(game, rows[2])
    game.run("game.forces.player.worker_robots_speed_modifier = 0.6")

    # 6. Parameters: the circuit line in the editor, its parameters (one chosen, two by formulas)...
    edit(game, LINE_IDS["line"])
    wire_up(game)
    editor_look(game, 760, 1.05)
    game.call("params_editor_open")
    game.wait_ticks(20)
    place_window(game, "lb-params", WIDTH - 1000, 200)
    mark("Parameters", "Furnaces and cable follow the circuits by formula")
    game.wait_ticks(100)
    recording(game, False)
    close_windows(game)
    leave_editor(game, save=False)

    # ...and in the world: one slider, and the whole line grows in its ratio; the robots build it.
    line = placements(game, LINE_IDS["line"])[0]["id"]
    camera(game, LINE[0] + 12, LINE[1] + 2, 0.85)
    game.call("params_values_open", line)
    place_window(game, "lb-pp", WIDTH - 780, 220)
    mark("One slider", "The whole line scales in its ratio")
    game.wait_ticks(30)
    game.call("gui_act", "lb-pp", "lb-pp-slider", "slide", 3)
    game.wait_ticks(24)
    game.call("gui_act", "lb-pp", "lb-pp-slider", "slide", 4)
    game.wait_ticks(40)
    timelapse("Robots build it", ((LINE[0] - 10, LINE[1] - 14), (LINE[0] + 50, LINE[1] + 20)), cap=90)
    recording(game, False)
    close_windows(game)

    # 7. The balancer: two sliders, and it picks the balancer that fits.
    balancer = placements(game, "sc-balancer")[0]["id"]
    camera(game, BALANCER[0] + 6, BALANCER[1] + 4, 1.6)
    game.call("params_values_open", balancer)
    place_window(game, "lb-pp", WIDTH - 780, 220)
    mark("Pick the size", "It picks the right balancer")
    game.wait_ticks(30)
    game.call("gui_act", "lb-pp", "lb-pp-slider", "slide", 4, 1)
    game.wait_ticks(40)
    game.call("gui_act", "lb-pp", "lb-pp-slider", "slide", 8, 2)
    game.wait_ticks(40)
    timelapse("Pick the size", ((BALANCER[0] - 20, BALANCER[1] - 20), (BALANCER[0] + 30, BALANCER[1] + 30)), cap=60)
    recording(game, False)
    close_windows(game)

    # 8. The whole factory, added up.
    camera(game, CIRCUITS[0], CIRCUITS[1], 0.55)
    main_window(game, 3)
    mark("Your whole factory", "Added up from every placement")
    game.wait_ticks(80)
    recording(game, False)
    close_windows(game)

    # 9. Out over the base, with the title.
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
