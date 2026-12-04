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

# The story is told with one blueprint of our own: "Gear row", three fast assemblers making gears (a speed module each), fed from one slow
# belt, no beacons, placed four times in a column on the empty block west of the megabase's gear district. A full fast belt of plates comes to
# each from far off to the left and the gears go off far to the right, as in a factory. Two things hold the row back, one after the other: the
# last machine has a plain inserter, too slow for it (with it, the three use 14.3 plates a second, which the slow belt brings); with a bulk
# inserter they would use 18, and the slow belt brings 15: the last runs short. A fast belt, and all three run.
GEAR = "sc-gears"
GEARS = (-2366, 296)  # (the top left of the first row)
COLUMNS, ROWS, STEP = 1, 4, (22, 10)
FEED, OUT = 62, 70  # (how far the belts in and out reach, off the picture)
DISTRICT = (GEARS[0] + 4.5, GEARS[1] + 18)
ROBOT_AREA = ((GEARS[0] - 8, GEARS[1] - 6), (GEARS[0] + 17, GEARS[1] + 56))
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
    for old in MODS.glob("living-blueprints_*"):  # (from before the folder lost its version: the game takes the bare name or the current version)
        if os.path.isjunction(old) or old.is_symlink():
            os.rmdir(old)
        else:
            shutil.rmtree(old)
    target = MODS / "living-blueprints"
    # (a link there, to the repository as the other instances have it, is taken away as a link: emptied as a folder, it took the repository's own
    # files with it)
    if os.path.isjunction(target) or target.is_symlink():
        os.rmdir(target)
    elif target.exists():
        shutil.rmtree(target)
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
    # (the pictures are laid out for a 2560x1440 screen: a smaller one, as when the computer's display is off, puts the windows off the pictures)
    size = game.run("local r = game.players[1].display_resolution rcon.print(r.width .. 'x' .. r.height)").strip()
    if size != f"{WIDTH}x{HEIGHT}":
        raise RuntimeError(f"the client's screen is {size}, not {WIDTH}x{HEIGHT} (is the display on? LB_WINDOW_SIZE sets the window)")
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
    return game.rcon.command("/sc __living-blueprints__ " + " ".join(line.strip() for line in code.splitlines() if line.strip()))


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


# (the gallery tells the fix with the inserter alone: a belt that turned from yellow to red between before and after looked like a change of its
# own. The video keeps the slow belt as the second thing to fix.)
SLOW_BELT = True


def gear_row() -> list:
    """The parts of a gear row, as (name, x, y, direction, recipe) from its top left: a slow belt of iron plates along the top, three fast
    assemblers (a speed module each: 6 plates a second), each with a bulk inserter in (the last a plain one: too slow) and one out, the gears on
    a fast belt along the bottom, small poles."""
    belt, east = ("transport-belt" if SLOW_BELT else "fast-transport-belt"), 4
    # (the gears go out on a fast belt: the bulk inserters put them all on its far lane, and a slow belt's lane takes 7.5 a second)
    parts = [(belt, x + 0.5, 0.5, east, None) for x in range(9)] + [("fast-transport-belt", x + 0.5, 6.5, east, None) for x in range(9)]
    for k in range(3):
        cx = 1.5 + 3 * k
        parts += [("inserter" if k == 2 else "bulk-inserter", cx, 1.5, 0, None),
                  ("assembling-machine-3", cx, 3.5, 0, "iron-gear-wheel"), ("bulk-inserter", cx, 5.5, 0, None)]
    for x in (0.5, 5.5, 8.5):
        parts += [("small-electric-pole", x, 1.5, 0, None), ("small-electric-pole", x, 5.5, 0, None)]
    return parts


# (a speed module in every assembler of the area, and the requests for them that building from plans leaves done: robots would bring them)
MODULES = """
local s = game.surfaces.nauvis
for _, m in pairs(s.find_entities_filtered{area = {{%(x1)s, %(y1)s}, {%(x2)s, %(y2)s}}, name = 'assembling-machine-3'}) do
  local inv = m.get_module_inventory()
  if inv.get_item_count('speed-module') == 0 then inv.insert({name = 'speed-module', count = 1}) end
end
for _, r in pairs(s.find_entities_filtered{area = {{%(x1)s, %(y1)s}, {%(x2)s, %(y2)s}}, type = 'item-request-proxy'}) do r.destroy() end
"""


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
    """The gear row made a blueprint (built once and taken), placed four times in a column, built as robots would, its poles joined to each
    other and to the base; a fast belt from far off to each row's start, one from its end far off, fed and emptied there (off the picture); a
    roboport below with what its fix needs."""
    ox, oy = GEARS
    area = (ox - FEED - 4, oy - 6, ox + OUT + 4, oy + 52)
    for instance in placements(game, GEAR):
        game.call("drop_instance", instance["id"])
    game.call("remove_design", GEAR)
    clear(game, *area)
    game.run(f"for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{{area = {{{{{area[0]}, {area[1]}}}, {{{area[2]}, {area[3]}}}}}, "
             "type = {'tree', 'simple-entity', 'cliff'}}) do e.destroy() end")
    put(game, gear_row(), ox, oy)
    run_lua(game, MODULES % {"x1": ox, "y1": oy, "x2": ox + 9, "y2": oy + 7})
    # (the row's poles wired in a plain chain, along the top, along the bottom and once between them at the left: built by script, each pole was
    # wired to every other in reach, criss-cross)
    run_lua(game, f"""
        local s = game.surfaces.nauvis
        local function c(p) return p.get_wire_connector(defines.wire_connector_id.pole_copper, true) end
        local poles = s.find_entities_filtered{{area = {{{{{ox}, {oy}}}, {{{ox + 9}, {oy + 7}}}}}, name = 'small-electric-pole'}}
        for _, p in pairs(poles) do c(p).disconnect_all() end
        table.sort(poles, function(a, b) if a.position.y ~= b.position.y then return a.position.y < b.position.y end return a.position.x < b.position.x end)
        for i = 2, #poles do if poles[i].position.y == poles[i - 1].position.y then c(poles[i - 1]).connect_to(c(poles[i])) end end
        c(poles[1]).connect_to(c(poles[#poles / 2 + 1]))""")
    game.call("capture", GEAR, ox, oy, ox + 9, oy + 7)
    clear(game, *area)
    game.call("rename", GEAR, "Gear row")
    game.call("design_meta", GEAR, "Intermediates", "Gears from iron plates: one belt in, one out.")
    for r in range(ROWS):
        game.call("clear_cursor")
        game.call("give", GEAR)
        game.call("place_from_cursor", ox + 4.5, oy + 3.5 + STEP[1] * r, 0)
        game.wait_ticks(5)
    game.call("clear_cursor")
    game.wait_ticks(30)
    build = (f"local n = 0 for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{{area = {{{{{area[0]}, {area[1]}}}, {{{area[2]}, {area[3]}}}}}, "
             "type = 'entity-ghost'}) do g.revive({ raise_revive = true }) n = n + 1 end rcon.print(tostring(n))")
    t.wait_until(lambda: game.wait_ticks(20) or game.run(build).strip() == "0", 60, 0.2)
    run_lua(game, MODULES % {"x1": area[0], "y1": area[1], "x2": area[2], "y2": area[3]})
    # (the copies wired to each other: each to the one below it, at the left)
    run_lua(game, f"""
        local s = game.surfaces.nauvis
        local poles = s.find_entities_filtered{{area = {{{{{ox - 6}, {oy - 6}}}, {{{ox + 18}, {oy + 52}}}}}, name = 'small-electric-pole'}}
        for _, a in pairs(poles) do
          for _, b in pairs(s.find_entities_filtered{{position = a.position, radius = 7.4, name = 'small-electric-pole'}}) do
            local dx, dy = b.position.x - a.position.x, b.position.y - a.position.y
            if math.abs(dx) < 0.1 and math.abs(dy - 6) < 0.1 then
              a.get_wire_connector(defines.wire_connector_id.pole_copper, true).connect_to(b.get_wire_connector(defines.wire_connector_id.pole_copper, true))
            end
          end
        end""")
    instances = sorted(placements(game, GEAR), key=lambda i: i["anchor"]["y"])
    print("gear rows:", len(instances), [(i["anchor"]["x"], i["anchor"]["y"]) for i in instances], flush=True)
    # (the belts from far off and to far off: fast belts, so a full belt comes to the row's slow one)
    feed = []
    for i in instances:
        box = game.call("map_outlines", i["id"])["tile"]
        top, bottom, left, right = box["top"] + 0.5, box["bottom"] - 0.5, box["left"], box["right"]
        parts = [("fast-transport-belt", x + 0.5, top, 4, None) for x in range(int(left - FEED), int(left))]
        parts += [("fast-transport-belt", x + 0.5, bottom, 4, None) for x in range(int(right), int(right + OUT - 12))]
        put(game, parts, 0, 0)
        feed.append("{{%s, %s}, {%s, %s}}" % (left - FEED + 0.5, top, right + OUT - 12 - 0.5, bottom))
    # (a medium pole beside the bottom row's left pole, chained to the base's grid)
    first = game.run(f"local p = game.surfaces.nauvis.find_entities_filtered{{area = {{{{{ox - 1}, {oy + 30}}}, {{{ox + 3}, {oy + 40}}}}}, name = 'small-electric-pole'}}[1] "
                     "rcon.print(p.position.x .. ',' .. p.position.y)").strip()
    px, py = (float(v) for v in first.split(","))
    run_lua(game, POWER_CHAIN % {"x": px, "y": py, "waypoints": "{{%s, %s}}" % (ox + 4, oy + 44), "x1": area[0], "x2": area[2], "y1": area[1], "y2": area[3]})
    roboport(game, ox + 6, oy + 48, {"bulk-inserter": 60, "fast-inserter": 20, "fast-transport-belt": 120})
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
    # (the base's power comes from its own power plants, none of them in a blueprint: left out of the factory's production, as a player
    # leaves it out with the checkbox on its page; shown, it stood at the top in red, all of it missing)
    mod_lua(game, "storage.lb.prod_settings = storage.lb.prod_settings or {} storage.lb.prod_settings['power'] = { excluded = true }")
    # (the megabase's robots are researched far: at that speed an upgrade is done before it can be seen)
    game.run("game.forces.player.worker_robots_speed_modifier = 0.6")
    gear_district(game)
    # (west of the district: the circuit line and the balancer, each with its parameters, built and powered, a roboport beside each)
    circuit_line(game)
    circuit_pairs(game)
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


# The bugs: the third machine's plain inserter (bug_spot), and the slow belt along the top. For the gallery's conflict, one copy (the third row)
# had its inserter swapped by hand for a fast one (mend_by_hand): the blueprint's fix runs into it.
def bug_spot(game: t.Game) -> tuple:
    """Where the slow inserter stands, in the blueprint's own coordinates, and which way it faces."""
    element = next(e for e in game.call("definition", GEAR)["elements"] if e["name"] == "inserter")
    return element["x"], element["y"], element.get("direction", 0)


def top_belt(game: t.Game) -> list:
    """The belt along the top, in the blueprint's own coordinates, left to right."""
    belts = [e for e in game.call("definition", GEAR)["elements"] if e["name"] == "transport-belt"]
    if not belts:
        return []
    top = min(e["y"] for e in belts)
    return sorted(((e["x"], e["y"], e.get("direction", 4)) for e in belts if e["y"] == top), key=lambda b: b[0])


def mend_by_hand(game: t.Game) -> None:
    box = game.call("map_outlines", block(game)[2])["tile"]
    run_lua(game, f"""
        local s = game.surfaces.nauvis
        local i = s.find_entities_filtered{{area = {{{{{box['left']}, {box['top']}}}, {{{box['right']}, {box['bottom']}}}}}, name = 'inserter'}}[1]
        s.create_entity{{name = 'fast-inserter', position = i.position, direction = i.direction, force = 'player', fast_replace = true, spill = false,
          raise_built = true}}""")
    game.wait_ticks(120)


def lab_replace(game: t.Game, name: str, spots: list) -> None:
    """In the editor: the parts at `spots` (the blueprint's own coordinates) replaced by `name`, as a player builds over them."""
    sx, sy = slot(game, GEAR)
    for x, y, _ in spots:
        game.run(f"local s = game.surfaces['living-blueprints-lab'] "
                 f"local old = s.find_entities_filtered{{position = {{{sx + x}, {sy + y}}}, radius = 0.3, type = {{'inserter', 'transport-belt'}}}}[1] "
                 f"if old then s.create_entity{{name = '{name}', position = old.position, direction = old.direction, force = old.force, "
                 "fast_replace = true, spill = false, raise_built = true} end")


def fix_bug(game: t.Game, pause: int = 0) -> None:
    """In the editor: the slow inserter made a bulk inserter, the top belt a fast one."""
    lab_replace(game, "bulk-inserter", [bug_spot(game)])
    lab_replace(game, "fast-transport-belt", top_belt(game))


# The circuit line: electronic circuits from copper ore, three rows of slow machines (assembling machine 1) on fast belts, each row a cell
# repeated eastwards. One parameter, the circuit assemblers, sets the others by their ratio (a cable assembler makes 2 cable a second, a circuit
# assembler takes 3; an electric furnace makes 0.625 copper plates a second, a cable assembler takes 1). Built where the gear district's west
# side is clear.
LINE = (-2370, 262)
LINE_FEED = 40  # (how far its belts of ore and plates reach to the west)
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


# The overview's example of figures a calculator gets wrong: electronic circuits as players build them, a cable assembler handing its cable
# straight to the circuit assembler below it, but one cable assembler to each circuit assembler instead of three to two (a cable assembler 2
# makes 3 cable a second, a circuit assembler 2 takes 4.5): each circuit assembler runs at two thirds. In one pair the cable goes over by a plain
# inserter, about 2.5 a second: that pair is shorter still. Built and taken where the ground is empty, north-west of the gear district.
PAIRS = (-2440, 241)
PAIRS_ID, PAIRS_COUNT, SLOW_PAIR = "sc-pairs", 4, 0  # (the first pair: beside the editor's window, for the picture of the fix)


def pair_entities(k: int) -> list:
    """The parts of the k-th pair (3 wide), as (name, x, y, direction, recipe), from the top left of the build: copper plates along the top,
    the cable assembler, the inserter that hands the cable down, the circuit assembler, its circuits out on the belt below it and iron plates
    in by a long inserter from the belt below that."""
    north, south, east = 0, 8, 4
    x = 3 * k
    belt = "fast-transport-belt"
    hand = "inserter" if k == SLOW_PAIR else "fast-inserter"
    return ([(belt, x + i + 0.5, 0.5, east, None) for i in range(3)] +
            [("fast-inserter", x + 1.5, 1.5, north, None), ("small-electric-pole", x + 0.5, 1.5, north, None),
             ("assembling-machine-2", x + 1.5, 3.5, north, "copper-cable"),
             (hand, x + 1.5, 5.5, north, None), ("small-electric-pole", x + 0.5, 5.5, north, None),
             ("assembling-machine-2", x + 1.5, 7.5, north, "electronic-circuit"),
             ("long-handed-inserter", x + 0.5, 9.5, south, None), ("fast-inserter", x + 1.5, 9.5, north, None),
             ("small-electric-pole", x + 2.5, 9.5, north, None)] +
            [(belt, x + i + 0.5, 10.5, east, None) for i in range(3)] + [(belt, x + i + 0.5, 11.5, east, None) for i in range(3)])


def circuit_pairs(game: t.Game) -> None:
    """The pairs made a blueprint: built, taken, and the ground cleared again."""
    ox, oy = PAIRS
    game.call("remove_design", PAIRS_ID)
    clear(game, ox - 2, oy - 2, ox + 3 * PAIRS_COUNT + 2, oy + 14)
    put(game, [part for k in range(PAIRS_COUNT) for part in pair_entities(k)], ox, oy)
    game.call("capture", PAIRS_ID, ox, oy, ox + 3 * PAIRS_COUNT, oy + 12)
    clear(game, ox - 2, oy - 2, ox + 3 * PAIRS_COUNT + 2, oy + 14)
    game.call("rename", PAIRS_ID, "Electronic circuits")
    game.call("design_meta", PAIRS_ID, "Circuits", "Cable handed straight to the circuit assemblers, one to one.")


def overview_shots(game: t.Game) -> None:
    """The overview's pictures of the pairs (see PAIRS) in the editor: the figures, with each machine's status; and the editor with its window
    after the fix, the plain cable inserter swapped for a fast one. Kept with the gallery's (`python tools/showcase.py overview` takes them alone, in the
    running world, beside the pictures taken before)."""
    if not META and (RAW / "meta.json").exists():
        META.update(json.loads((RAW / "meta.json").read_text(encoding="utf-8")))
    if not on_nauvis(game):
        leave_editor(game, save=False)
    edit(game, PAIRS_ID)
    wire_up(game)
    sx, sy = slot(game, PAIRS_ID)
    slow = (sx + 3 * SLOW_PAIR + 1.5, sy + 5.5)
    game.call("gui_click", "lb-efficiency")
    figures_ready(game)
    editor_look(game, 900, 1.6)
    points = {"inserter": screen_of(game, *slow), "middle": screen_of(game, sx + 6, sy + 6), "out": screen_of(game, sx + 3 * PAIRS_COUNT + 2, sy + 10.5)}
    keep(picture(game, "ov-figures"), "ov-figures", points)
    # (the fix, made as a player makes it: the plain inserter swapped for a fast one, and the figures again)
    run_lua(game, f"""
        local s = game.players[1].surface
        local old = s.find_entity('inserter', {{{slow[0]}, {slow[1]}}})
        if old then local d = old.direction old.destroy()
          s.create_entity{{name = 'fast-inserter', position = {{{slow[0]}, {slow[1]}}}, direction = d, force = 'player', raise_built = true}} end""")
    figures_ready(game)
    # (the first pair just right of the editor's window, so a picture of the fix can show both at their size)
    left, _, right, _ = editor_box(game)
    editor_look(game, 405 + (right - left) / 2 * 32 * 1.6, 1.6)
    keep(picture(game, "ov-editor"), "ov-editor", {"inserter": screen_of(game, *slow), "save": button_point(game, "lb-commit")})
    game.call("gui_click", "lb-efficiency")
    leave_editor(game, save=False)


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
    # (the cells taken away before the line is: its box touches their first column, and took their belts, a furnace and the first cable
    # assembler as parts of the line's own, stacked on the first copies')
    clear(game, ox - 6, oy - 4, ox + 60, oy + 34)
    put(game, [(n, x, y, d, None) for n, x, y, d in LINE_JOINS], ox, oy)
    game.call("capture", LINE_IDS["line"], ox - 1, oy, ox, oy + 17)
    clear(game, ox - 6, oy - 4, ox + 60, oy + 34)
    machine = {"id": "machine", "name": "machine", "type": "entity", "default": "assembling-machine-1", "entity_type": "assembling-machine"}
    for kind in ("C", "E"):
        element = next(e for e in game.call("definition", LINE_IDS[kind])["elements"] if e["name"] == "assembling-machine-1")
        game.call("params_define", LINE_IDS[kind], {"params": [machine], "bindings": {element["id"]: {"sets": [{"path": "name", "param": "machine"}]}}})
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
            if kind in ("C", "E"):
                patches[link["link"]]["params"] = {"machine": {"param": "machine"}}
    defined = game.call("params_define", LINE_IDS["line"], {
        "params": [
            {"id": "circuits", "name": "circuits", "type": "number", "default": 2, "min": 1, "max": 4, "integer": True},
            {"id": "cable", "name": "cable", "type": "number", "default": 3, "integer": True, "formula": "ceil(circuits * 1.5)"},
            {"id": "furnaces", "name": "furnaces", "type": "number", "default": 5, "integer": True, "formula": "ceil(circuits * 2.4)"},
            machine,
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
    """The balancer blueprint placed beside the line (2 to 4) and left as plans, with no robots near: a change of its sliders shows the new plans
    at once, nothing is built: its placement."""
    game.call("clear_cursor")
    game.call("give", "sc-balancer")
    game.call("place_from_cursor", BALANCER[0], BALANCER[1], 0)
    game.wait_ticks(30)
    game.call("clear_cursor")
    return placements(game, "sc-balancer")[0]["id"]


def show_info(game: t.Game, instance_id: int, beside: bool = False) -> None:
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
    if beside:  # (right of the placement's box instead of over it)
        sx, sy = (box["right"] - vx) * 32 * vz + WIDTH / 2 + 40, sy - 10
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
    roboport(game, ax + 46, ay + 4, {"electric-furnace": 20, "assembling-machine-1": 20, "assembling-machine-2": 20, "fast-inserter": 60, "long-handed-inserter": 20,
                                     "fast-transport-belt": 200, "small-electric-pole": 60})
    # (the copper ore and the iron plates come on fast belts from far to the west, off the picture, where the feeding script puts them)
    clear(game, ax - LINE_FEED - 1, ay - 0.9, ax - 0.1, ay + 18.9)
    put(game, [("fast-transport-belt", x + 0.5, y, 4, None) for y in (ay + 0.5, ay + 17.5) for x in range(int(ax - LINE_FEED), int(ax))], 0, 0)
    run_lua(game, FEEDER % {"ox": ax - LINE_FEED + 0.5, "oy": ay + 0.5, "ix": ax - LINE_FEED + 0.5, "iy": ay + 17.5, "outy": ay + 23.5,
                            "x1": ax, "x2": ax + 60})
    return instance["id"]


# The balancer: one blueprint with two sliders, inputs (2 to 4) and outputs (3 to 8); a rule picks which balancer it places. The balancers are the
# community's "Belt Balancers Book" (in the flow corpus, tools/flow_fetch_blueprints.py), one of each size.
BALANCER_BOOK = t.ITEST / "flow_blueprints" / "-KioxPCe3zEvkTMzU2KN.txt"
BALANCER = (-2306, 262)  # (east of the circuit line's roboport, inside the block with the gear rows)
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
    clear(game, ox - 14, oy - 22, ox + 14, oy + 26)
    game.run(f"for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{{area = {{{{{ox - 14}, {oy - 22}}}, {{{ox + 14}, {oy + 26}}}}}, "
             "type = {'tree', 'simple-entity', 'cliff'}}) do e.destroy() end")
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

def picture(game: t.Game, name: str, gui: bool = True, position=None, zoom: float = 1.0, alt: bool = True) -> pathlib.Path:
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


RAW = ROOT / "screenshots" / "gallery-raw"  # (the pictures as the game took them, and what annotate needs of them: see annotate)
META = {}


def keep(path: pathlib.Path, name: str, points: dict = None) -> pathlib.Path:
    """A picture as the game took it, kept for annotate (in screenshots/gallery-raw, 2560x1440), with the places on it its callouts point at
    (`points`: in pixels of the 1920 picture)."""
    RAW.mkdir(parents=True, exist_ok=True)
    target = RAW / f"{name}.png"
    shutil.copyfile(path, target)
    META[name] = {"points": points or {}}
    (RAW / "meta.json").write_text(json.dumps(META, indent=1), encoding="utf-8")
    print("raw:", target.name, flush=True)
    return target


def box_center(box) -> tuple:
    return (box[0] + box[2]) / 2, (box[1] + box[3]) / 2


def button_point(game: t.Game, name: str):
    """The middle of a button on the 1920 picture, or None when it can't be found (its callout is then left out)."""
    try:
        return box_center(element_box(game, name)[0])
    except RuntimeError as error:
        print("no point for", name, error, flush=True)
        return None


def window_point(game: t.Game, name: str) -> tuple:
    """The middle of a window on the 1920 picture: found as a button is (element_box); a window that shows no change greyed, by its corner."""
    try:
        return box_center(element_box(game, name)[0])
    except RuntimeError:
        x, y = (float(v) for v in game.run(f"local f = game.players[1].gui.screen['{name}'] rcon.print(f.location.x .. ',' .. f.location.y)").strip().split(","))
        return x / SCALE + 300, y / SCALE + 200


def slot(game: t.Game, design: str) -> tuple:
    """Where a blueprint's parts stand in the editor (its own coordinates are relative to this)."""
    x, y = mod_lua(game, f"local s = storage.lb.lab.slots['{design}'] rcon.print(s.x .. ',' .. s.y)").strip().split(",")
    return float(x), float(y)


def starved(game: t.Game) -> tuple:
    """The machine of the gear row that the bug starves, in the editor."""
    sx, sy = slot(game, GEAR)
    machines = [e for e in game.call("definition", GEAR)["elements"] if e["name"] == "assembling-machine-3"]
    return sx + sum(m["x"] for m in machines) / len(machines), sy + machines[0]["y"]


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


def balancer_built(game: t.Game, length: int = 12) -> None:
    """The balancer's plans built (as robots would), and its belts drawn out where they begin and end, as belts from and to the rest of the
    factory, with some plates on them (for the gallery's picture: the video leaves it as plans)."""
    ox, oy = BALANCER
    x1, y1, x2, y2 = ox - 14, oy - 22, ox + 14, oy + 26
    build = (f"local n = 0 for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{{area = {{{{{x1}, {y1}}}, {{{x2}, {y2}}}}}, "
             "type = 'entity-ghost'}) do g.revive({ raise_revive = true }) n = n + 1 end rcon.print(tostring(n))")
    t.wait_until(lambda: game.wait_ticks(20) or game.run(build).strip() == "0", 60, 0.2)
    box = game.call("map_outlines", placements(game, "sc-balancer")[0]["id"])["tile"]
    run_lua(game, f"""
        local s = game.surfaces.nauvis
        local step = {{[0] = {{0, -1}}, [4] = {{1, 0}}, [8] = {{0, 1}}, [12] = {{-1, 0}}}}
        local starts = {{}}
        local belts = s.find_entities_filtered{{area = {{{{{box['left']}, {box['top']}}}, {{{box['right']}, {box['bottom']}}}}}, type = 'transport-belt'}}
        for _, b in pairs(belts) do
          local v, n = step[b.direction], b.belt_neighbours
          for _, way in pairs({{{{n.inputs, -1}}, {{n.outputs, 1}}}}) do
            if #way[1] == 0 and v then
              for k = 1, {length} do
                local at = {{b.position.x + v[1] * k * way[2], b.position.y + v[2] * k * way[2]}}
                if not s.can_place_entity{{name = b.name, position = at, direction = b.direction, force = 'player'}} then break end
                local e = s.create_entity{{name = b.name, position = at, direction = b.direction, force = 'player'}}
                if way[2] < 0 and k == {length} then starts[#starts + 1] = e end
              end
            end
          end
        end
        storage.balancer_starts = starts""")
    for _ in range(12):
        game.run("for _, e in pairs(storage.balancer_starts or {}) do if e.valid then for i = 1, 2 do e.get_transport_line(i).insert_at_back({name = 'iron-plate', count = 1}) end end end")
        game.wait_ticks(40)


def gallery(game: t.Game) -> None:
    """The pictures as the game takes them, with the places their callouts point at; `annotate` makes the gallery of them."""
    shutil.rmtree(RAW, ignore_errors=True)
    META.clear()
    mend_by_hand(game)
    rows = block(game)
    hero_x, hero_y = hero(game)

    # The gear row in the editor with its inputs and outputs: the figure at the end of the output belt; the machine status, which shows the slow
    # inserter; the performance report.
    edit(game, GEAR)
    wire_up(game)
    out = gear_out(game)
    editor_look(game, 1240, 2.6, at=(out[0] - 2, out[1]))
    keep(picture(game, "belt-ends"), "03-belt-ends", {"out": screen_of(game, out[0] + 1.1, out[1] - 0.1),
                                                       "wire": button_point(game, "lb-wire")})
    game.call("gui_click", "lb-efficiency")
    figures_ready(game)
    editor_look(game, 960, 2.1, at=starved(game))
    sx, sy = slot(game, GEAR)
    bx, by, _ = bug_spot(game)
    keep(picture(game, "status"), "04-machine-status", {"inserter": screen_of(game, sx + bx, sy + by),
                                                         "button": button_point(game, "lb-efficiency")})
    game.call("gui_click", "lb-dashboard-open")
    game.wait_ticks(30)
    place_window(game, "lb-dashboard", WIDTH - 900, 260)
    editor_look(game, 700, 1.3)
    path = picture(game, "report")
    keep(path, "05-performance-report", {"report": window_point(game, "lb-dashboard")})
    game.call("gui_click", "lb-efficiency")
    leave_editor(game, save=False)

    # One copy before the fix (for the picture of before and after: the top row, close), and the map's view of a placement (for the overview).
    top = game.call("map_outlines", rows[0])["tile"]
    close_up = ((top["left"] + top["right"]) / 2, (top["top"] + top["bottom"]) / 2 - 0.5, 1.8)
    camera(game, *close_up)
    keep(picture(game, "before"), "02-before")
    camera(game, hero_x + 3, hero_y - 5, 1.2)
    keep(picture(game, "map"), "ov-map", {"name": screen_of(game, *map_button(game, "lb-map-name", rows[1]))})

    # Fix it once: the inserter and the belt, in the editor. Every copy gets them as plans, and the robots build them.
    edit(game, GEAR)
    wire_up(game)
    fix_bug(game)
    figures_ready(game)
    sx, sy = slot(game, GEAR)
    editor_look(game, 960, 1.8, at=(sx + 4.5, sy + 3.5))
    keep(picture(game, "fixed"), "02-editor")
    leave_editor(game, save=True)
    camera(game, hero_x, hero_y - 5, 1.5)
    t.wait_until(lambda: bots_flying(game, ROBOT_AREA) > 6, 60, 0.1)
    game.wait_ticks(30)
    # (and what one copy makes, from a click on its name: the window beside the row, clear of the robots)
    show_info(game, rows[1], beside=True)
    keep(picture(game, "robots"), "ov-robots", {"name": screen_of(game, *map_button(game, "lb-map-name", rows[1]))})
    close_windows(game)
    (x1, y1), (x2, y2) = ROBOT_AREA
    t.wait_until(lambda: game.run(f"local s, a = game.surfaces.nauvis, {{{{{x1}, {y1}}}, {{{x2}, {y2}}}}} rcon.print(tostring("
                                  "s.count_entities_filtered{area = a, type = 'entity-ghost'} + s.count_entities_filtered{area = a, to_be_upgraded = true}))")
                 .strip() == "0", 400, 2)
    game.wait_ticks(600)  # (the robots home, the machines running)
    camera(game, *close_up)
    keep(picture(game, "after"), "02-after")

    # The column: every row in its box, green; the one mended by hand amber. A click on a name shows what that copy makes.
    camera(game, hero_x, hero_y, 0.95)
    show_info(game, rows[1])
    keep(picture(game, "placements"), "01-placements", {"name": screen_of(game, *map_button(game, "lb-map-name", rows[1]))})
    close_windows(game)

    # The conflict: the inserter mended by hand against the blueprint's.
    game.call("merge_part_click", rows[2], False)
    game.wait_ticks(40)
    path = picture(game, "conflict")
    keep(path, "06-conflict", {"window": window_point(game, "lb-merge-part")})
    game.call("gui_click", "lb-merge-part-cancel")
    close_windows(game)

    # Blueprints inside blueprints: the circuit line in the editor is three cells, each a blueprint of its own, repeated in a row.
    edit(game, LINE_IDS["line"])
    wire_up(game)
    editor_look(game, 960, 1.05)
    lx, ly = slot(game, LINE_IDS["line"])
    keep(picture(game, "nested"), "09-nested", {"cell": screen_of(game, lx + 2.5, ly + CELL_ROWS["C"] + 3.5),
                                               "row": screen_of(game, lx + 1 + 3 * 5, ly + CELL_ROWS["F"] + 3.5)})
    # Parameters: the circuit line in the editor, with its parameters (one chosen, two worked out by formulas, the machine)...
    game.call("params_editor_open")
    game.wait_ticks(30)
    place_window(game, "lb-params", WIDTH - 1000, 200)
    editor_look(game, 760, 1.05)
    path = picture(game, "line-editor")
    keep(path, "10-line-parameters", {"window": window_point(game, "lb-params")})
    close_windows(game)
    leave_editor(game, save=False)
    # ...and in the world, set to 4 circuit assemblers: 10 furnaces and 6 cable assemblers came with them; its ore and plates come from the west.
    line_ready(game, 4)
    camera(game, LINE[0] + 6, LINE[1] + 4, 0.7)
    game.call("params_values_open", placements(game, LINE_IDS["line"])[0]["id"])
    game.wait_ticks(20)
    place_window(game, "lb-pp", WIDTH - 780, 220)
    path = picture(game, "line")
    keep(path, "11-line-scaled", {"slider": box_center(element_box(game, "lb-pp-slider")[0])})
    close_windows(game)

    # The balancer: 4 belts in, 8 out, the balancer the rules picked for that, built, with its belts.
    balancer = placements(game, "sc-balancer")[0]["id"]
    game.call("params_values_open", balancer)
    game.call("gui_act", "lb-pp", "lb-pp-slider", "slide", 4, 1)
    game.call("gui_act", "lb-pp", "lb-pp-slider", "slide", 8, 2)
    game.wait_ticks(60)
    close_windows(game)
    balancer_built(game)
    box = game.call("map_outlines", balancer)["tile"]
    centre = ((box["left"] + box["right"]) / 2, (box["top"] + box["bottom"]) / 2)
    camera(game, centre[0] + 6, centre[1], 1.1)
    game.call("params_values_open", balancer)
    game.wait_ticks(20)
    place_window(game, "lb-pp", WIDTH - 780, 220)
    keep(picture(game, "balancer"), "12-balancer", {"balancer": screen_of(game, box["right"], centre[1])})
    close_windows(game)

    # The whole factory: what every placement makes and uses, added up (the base's power left out: it is made outside the blueprints).
    camera(game, CIRCUITS[0], CIRCUITS[1], 0.55)
    main_window(game, 3)
    keep(picture(game, "production"), "08-production")
    close_windows(game)

    # The library, in folders.
    camera(game, CIRCUITS[0], CIRCUITS[1], 0.55)
    main_window(game, 1)
    game.call("gui_click", "lb-folder-go-Circuits", {"path": "Circuits"}, True)
    game.wait_ticks(20)
    keep(picture(game, "library"), "07-library")
    close_windows(game)
    overview_shots(game)
    annotate()


# ---- the gallery's callouts and the overview ------------------------------------------------------------------------------------------------------
# Made from the pictures the game took (screenshots/gallery-raw), without the game: `python tools/showcase.py annotate`. Each picture keeps the
# screenshot as the main thing and gets at most a callout or two: a Factorio-style label with a thin line to what it is about, and where a figure
# is small, a magnified inset of it. Points come from the capture (meta.json); offsets and sizes are in pixels of the 1920 picture.
ANNOTATIONS = {
    "01-placements": [{"point": "name", "shift": (-45, 0), "text": "Every copy shows its blueprint", "offset": (-335, 170)}],
    "03-belt-ends": [{"point": "wire", "heading": "1  Add inputs and outputs",
                      "text": "Test belts and power, only in the editor: never placed", "offset": (520, 140)},
                     {"point": "out", "heading": "2  Read the numbers", "text": "What comes out, each second", "offset": (-200, 330),
                      "inset": {"dx": 70, "size": (200, 70), "zoom": 2.6}}],
    "04-machine-status": [{"point": "button", "heading": "Machine status", "text": "This button marks what holds each machine back",
                           "offset": (520, 60)},
                          {"point": "inserter", "text": "Too slow for its machine", "offset": (-420, -170)}],
    "05-performance-report": [{"point": "report", "shift": (-300, 150), "text": "How fast it runs, the biggest problems first", "offset": (-460, 180)}],
    "06-conflict": [{"point": "window", "shift": (0, 222), "heading": "Changed a copy by hand?",
                     "text": "When the blueprint then changes the same part, you choose: yours or the blueprint's", "offset": (0, 198)}],
    "09-nested": [{"point": "cell", "shift": (202, 0), "heading": "A blueprint inside a blueprint", "text": "Change the cell once: every line that holds it follows",
                   "offset": (380, 0)},
                  {"point": "row", "heading": "Repeated in a row", "text": "As many copies as the placement asks for", "offset": (380, -110)}],
    "10-line-parameters": [{"point": "window", "shift": (-298, 200), "heading": "The blueprint's parameters",
                            "text": "One number chosen, the others follow by formula", "offset": (-262, 180)}],
    "11-line-scaled": [{"point": "slider", "shift": (0, 180), "heading": "Made from the parameters",
                        "text": "Each placement gets this window: one slider for the whole line", "offset": (-130, 380)}],
    "12-balancer": [{"point": "balancer", "heading": "Two parameters, two sliders",
                     "text": "4 belts in, 8 out: its rules picked this balancer", "offset": (260, 300)}],
}
LONG_RUN = [{"point": "out", "heading": "3.9 a second, not 6", "text": "Cable one to one: each circuit assembler runs at two thirds",
             "offset": (-20, 190)},
            {"point": "inserter", "heading": "A plain inserter", "text": "Too slow for the cable: this pair is shorter still", "offset": (905, -130)}]
GALLERY_ORDER = ["01-placements", "02-fix-spreads", "03-belt-ends", "04-machine-status", "05-performance-report", "06-conflict",
                 "07-library", "08-production", "09-nested", "10-line-parameters", "11-line-scaled", "12-balancer"]
CREAM = (255, 230, 192)


def gui_note(image, heading, text, size: int, at: tuple, anchor: str = "centre", alpha: float = 1.0) -> tuple:
    """A small Factorio window: the heading as its title, the text in its light panel (or only the text, when there is no heading). `at` is its
    middle, or with anchor "bottom-left" that corner. Gives its box."""
    from PIL import Image, ImageDraw
    title_size, text_size = size, round(size * 0.78)
    face = font("SemiBold", text_size)
    measure = ImageDraw.Draw(image)
    pad, inner_x, inner_y = 12, 18, 12
    bar = round(title_size * 1.5)
    text_w = measure.textlength(text, font=face) if text else 0
    title_w = measure.textlength(heading, font=font("Bold", title_size)) + 4 + 14 + 60 if heading else 0
    width = max(title_w, text_w + 2 * inner_x) + 2 * pad
    panel_h = text_size + 2 * inner_y + 6 if text else 0
    height = pad + (bar + 6 if heading else 0) + panel_h + pad
    if anchor == "bottom-left":
        x1, y1 = at[0], at[1] - height
    else:
        x1, y1 = at[0] - width / 2, at[1] - height / 2
    box = (int(x1), int(y1), int(x1 + width), int(y1 + height))
    layer = Image.new("RGBA", image.size, (0, 0, 0, 0))
    top = gui_window(layer, box, heading, size=title_size) if heading else box[1] + pad
    if text:
        panel = (box[0] + pad, top, box[2] - pad, top + panel_h)
        gui_panel(layer, panel)
        ImageDraw.Draw(layer).text((panel[0] + inner_x, panel[1] + inner_y - text_size * 0.12), text, font=face, fill=WHITE)
    if alpha < 1:
        layer.putalpha(layer.getchannel("A").point(lambda a: int(a * alpha)))
    image.alpha_composite(layer)
    return box


def label_box(image, text: str, centre: tuple, size: int = 36, heading: str = None) -> tuple:
    """A callout's label: a small Factorio window centred at `centre` (see gui_note); its box."""
    return gui_note(image, heading, text, size, centre)


def leader(image, start: tuple, box: tuple) -> None:
    """A thin line from `start` (with a dot there) to the nearest point of `box`'s edge."""
    from PIL import Image, ImageDraw
    x = min(max(start[0], box[0]), box[2])
    y = min(max(start[1], box[1]), box[3])
    layer = Image.new("RGBA", image.size, (0, 0, 0, 0))
    draw = ImageDraw.Draw(layer, "RGBA")
    draw.line((start, (x, y)), fill=(20, 20, 20, 220), width=7)
    draw.line((start, (x, y)), fill=CREAM + (255,), width=3)
    r = 8
    draw.ellipse((start[0] - r, start[1] - r, start[0] + r, start[1] + r), fill=ORANGE + (255,), outline=(20, 20, 20, 255), width=3)
    image.alpha_composite(layer)


def callout(image, point: tuple, spec: dict, source=None) -> None:
    """One callout on `image` (1920x1080): a label at the point plus `offset`, a line to the point, and an optional magnified inset of what is
    beside the point (taken from `source`, the picture before any callout)."""
    from PIL import Image, ImageDraw
    centre = (point[0] + spec["offset"][0], point[1] + spec["offset"][1])
    inset = spec.get("inset")
    if inset:
        w, h = inset["size"]
        cx, cy = point[0] + inset.get("dx", 0), point[1] + inset.get("dy", 0)
        region = (int(cx - w / 2), int(cy - h / 2), int(cx + w / 2), int(cy + h / 2))
        zoomed = (source or image).crop(region).resize((int(w * inset["zoom"]), int(h * inset["zoom"])), Image.LANCZOS)
        ix, iy = int(centre[0] - zoomed.width / 2), int(centre[1] - zoomed.height / 2)
        draw = ImageDraw.Draw(image, "RGBA")
        draw.rectangle(region, outline=CREAM + (255,), width=3)
        # (the magnified part in a Factorio window of its own, in its deep frame)
        frame = (ix - 16, iy - 16, ix + zoomed.width + 16, iy + zoomed.height + 16)
        layer = Image.new("RGBA", image.size, (0, 0, 0, 0))
        gui_window(layer, frame)
        gui_deep(layer, (ix - 4, iy - 4, ix + zoomed.width + 4, iy + zoomed.height + 4))
        image.alpha_composite(layer)
        image.paste(zoomed.convert("RGBA"), (ix, iy))
        leader(image, ((region[0] + region[2]) / 2, region[1] if frame[3] < region[1] else region[3]), frame)
        box = label_box(image, spec["text"], (centre[0], frame[1] - (70 if spec.get("heading") else 40)), 34, heading=spec.get("heading"))
    else:
        box = label_box(image, spec["text"], centre, 34, heading=spec.get("heading"))
        leader(image, point, box)


def raw_picture(name: str):
    from PIL import Image
    return Image.open(RAW / f"{name}.png").convert("RGB").resize((1920, 1080), Image.LANCZOS).convert("RGBA")


def annotate() -> None:
    """The gallery (docs/images/gallery, 1920x1080) from the pictures the game took: each with its callouts; the fix as before and after side by
    side; and the overview (00-overview.png)."""
    meta = json.loads((RAW / "meta.json").read_text(encoding="utf-8"))
    GALLERY.mkdir(parents=True, exist_ok=True)
    for old in GALLERY.glob("*.png"):
        old.unlink()
    for name in GALLERY_ORDER:
        if name == "02-fix-spreads":
            image = before_after()
        else:
            image = raw_picture(name)
            source = image.copy()
            for spec in ANNOTATIONS.get(name, []):
                point = meta[name]["points"].get(spec["point"])
                if point:
                    shift = spec.get("shift", (0, 0))
                    callout(image, (point[0] + shift[0], point[1] + shift[1]), spec, source)
        image.convert("RGB").save(GALLERY / f"{name}.png", optimize=True)
        print("gallery:", name, flush=True)
    overview(meta).convert("RGB").save(GALLERY / "00-overview.png", optimize=True)
    print("gallery: 00-overview", flush=True)
    # (the portal's picture of the long run, beside its text: the pairs with their figures)
    if "ov-figures" in meta:
        image = raw_picture("ov-figures")
        source = image.copy()
        for spec in LONG_RUN:
            point = meta["ov-figures"]["points"][spec["point"]]
            callout(image, point, spec, source)
        image.convert("RGB").save(GALLERY.parent / "long-run.png", optimize=True)
        print("long-run", flush=True)


def before_after():
    """One copy before the fix (a slow inserter: the last machine short), the fix made once in the editor, and every copy after it (built by the
    robots), side by side."""
    from PIL import Image
    image = Image.new("RGBA", (1920, 1080), (20, 19, 18, 255))
    panels = (("02-before", "1  Before", "A slow inserter"), ("02-editor", "2  Fix it in the editor", "Once, in the blueprint"),
              ("02-after", "3  Every copy follows", "Robots build the fix"))
    width, gap = 634, 9
    for k, (name, heading, line) in enumerate(panels):
        third = raw_picture(name).crop((960 - width // 2, 0, 960 + width // 2, 1080))
        image.paste(third, (k * (width + gap), 0))
        label_box(image, line, (k * (width + gap) + width / 2, 110), 34, heading=heading)
    return image


def raw_region(name: str, centre: tuple, width: float, size: tuple):
    """A part of a picture as the game took it (2560 across, sharper than the 1920 copy): `centre` and `width` in pixels of the 1920 picture,
    the part as wide as `size` is tall in its ratio, scaled to `size`."""
    from PIL import Image
    image = Image.open(RAW / f"{name}.png").convert("RGBA")
    k = image.width / 1920
    height = width * size[1] / size[0]
    cx = min(max(centre[0], width / 2), 1920 - width / 2)
    cy = min(max(centre[1], height / 2), 1080 - height / 2)
    box = tuple(int(v * k) for v in (cx - width / 2, cy - height / 2, cx + width / 2, cy + height / 2))
    return image.crop(box).resize(size, Image.LANCZOS)


def wrap(text: str, face, width: float) -> list:
    from PIL import Image, ImageDraw
    measure = ImageDraw.Draw(Image.new("RGB", (1, 1)))
    lines, line = [], ""
    for word in text.split():
        trial = (line + " " + word).strip()
        if line and measure.textlength(trial, font=face) > width:
            lines.append(line)
            line = word
        else:
            line = trial
    return lines + ([line] if line else [])


# The overview, for the portal's page (shown about 900 pixels across): one Factorio window a row, each with its title, a picture in a deep frame
# and what it says beside it in the light panel, every edge on the same lines.
OVERVIEW = [
    {"picture": "ov-figures", "centre": (950, 500), "width": 960, "title": "Know what it really makes",
     "lead": "3.9 circuits a second, not the 6 a calculator gives.",
     "text": "Cable is handed over one to one, and one inserter is too slow. The editor works out what this layout settles at, and shows "
             "each machine's share and what holds it back."},
    {"picture": "ov-editor", "centre": (340, 525), "width": 680, "title": "Edit it like a build",
     "lead": "Open it on its own floor.", "mouse": "inserter",
     "text": "Change it with the game's own tools: here a fast inserter in place of the slow one. Save changes, and the blueprint is changed."},
    {"picture": "ov-robots", "centre": (1030, 500), "width": 820, "title": "Every copy follows",
     "lead": "Every placement gets the change.", "mouse": "name",
     "text": "It arrives as ghosts at each copy, and your robots build it. Click a placement's name to see what it makes. A copy you changed "
             "by hand asks you first."},
    {"picture": "11-line-scaled", "centre": (1218, 445), "width": 1180, "title": "Blueprints that scale", "mouse": "slider",
     "lead": "One slider sizes the whole line.",
     "text": "Blueprints inside blueprints, with parameters: choose 4 circuit assemblers, and the 6 cable assemblers and 10 furnaces they need "
             "come with them, by formula."},
]


def overview(meta: dict):
    """The overview (see OVERVIEW): 1200 across, the rows stacked; each row low (a 5:3 picture), so four fit in about the height three took."""
    from PIL import Image, ImageDraw
    W, margin, gap = 1200, 28, 24
    pad, bar = 12, 45
    pic = (560, 336)
    window_h = pad + bar + 6 + pic[1] + 8 + pad
    rows = [row for row in OVERVIEW if row["picture"] in meta or (RAW / f"{row['picture']}.png").exists()]
    H = 2 * margin + len(rows) * window_h + (len(rows) - 1) * gap
    image = blueprint_paper(W, H)
    lead_font, text_font = font("Bold", 27), font("Regular", 23)
    for k, row in enumerate(rows):
        x1, y1 = margin, margin + k * (window_h + gap)
        x2, y2 = W - margin, y1 + window_h
        top = gui_window(image, (x1, y1, x2, y2), row["title"], size=30)
        # (the picture in its deep frame, 4 pixels of frame round it)
        deep = (x1 + pad, top, x1 + pad + pic[0] + 8, top + pic[1] + 8)
        gui_deep(image, deep)
        if "point" in row:
            point = meta[row["picture"]]["points"][row["point"]]
            centre = (point[0] + row["shift"][0], point[1] + row["shift"][1])
        else:
            centre = row["centre"]
        picture_ = raw_region(row["picture"], centre, row["width"], pic)
        if row.get("mouse") in meta.get(row["picture"], {}).get("points", {}):
            # (the pointer where the row says: on the inserter just placed, on the name pointed at)
            at = meta[row["picture"]]["points"][row["mouse"]]
            scale = pic[0] / row["width"]
            draw_mouse(picture_, ((at[0] - centre[0]) * scale + pic[0] / 2 + 6, (at[1] - centre[1]) * scale + pic[1] / 2 + 6), False, None)
        image.alpha_composite(picture_, (deep[0] + 4, deep[1] + 4))
        # (the text in the sunken panel beside it, as tall as the picture's frame)
        panel = (deep[2] + pad + 4, deep[1] + 4, x2 - pad - 4, deep[3] - 4)
        gui_panel(image, panel)
        draw = ImageDraw.Draw(image)
        inner = panel[2] - panel[0] - 2 * 22
        leads, texts = wrap(row["lead"], lead_font, inner), wrap(row["text"], text_font, inner)
        y = (panel[1] + panel[3]) / 2 - (len(leads) * 35 + 12 + len(texts) * 31) / 2 - 4
        for line in leads:
            draw.text((panel[0] + 22, y), line, font=lead_font, fill=WHITE)
            y += 35
        y += 12
        for line in texts:
            draw.text((panel[0] + 22, y), line, font=text_font, fill=(225, 225, 225))
            y += 31
    return image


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


# ---- Factorio's own look -----------------------------------------------------------------------------------------------------------------------
# The game's window parts (tools/showcase-gui, as the AI Combinator launcher has them): the window's frame and the light frame of a panel inside
# it, each a 17-pixel square cut in nine (corners kept, edges and middle stretched); the strip of the title bar that the window is dragged by.
# A window: the frame in the game's grey, the title in its cream, the drag strip after it; inside it a light panel for text, or a deep one,
# sunken and dark, for a picture. Sizes are for a 1920 picture; `k` scales them.
GUI = ROOT / "tools" / "showcase-gui"
CREAM_TITLE, WHITE = (255, 230, 192), (255, 255, 255)


def nine_slice(name: str, width: int, height: int, corner: int = 8, k: float = 1.0):
    from PIL import Image
    src = Image.open(GUI / f"{name}.png").convert("RGBA")
    if k != 1.0:
        src = src.resize((round(src.width * k), round(src.height * k)), Image.LANCZOS)
        corner = round(corner * k)
    width, height = max(int(width), 2 * corner + 1), max(int(height), 2 * corner + 1)
    out = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    w, h, c = src.width, src.height, corner
    cols = [(0, c, 0, c), (c, w - c, c, width - c), (w - c, w, width - c, width)]
    rows = [(0, c, 0, c), (c, h - c, c, height - c), (h - c, h, height - c, height)]
    for sx1, sx2, dx1, dx2 in cols:
        for sy1, sy2, dy1, dy2 in rows:
            if dx2 > dx1 and dy2 > dy1:
                out.paste(src.crop((sx1, sy1, sx2, sy2)).resize((dx2 - dx1, dy2 - dy1), Image.LANCZOS), (dx1, dy1))
    return out


def gui_window(image, box, title: str = None, size: int = 30, k: float = 1.0) -> int:
    """A Factorio window on `image` (RGBA) at `box`, with its shadow, and the title bar when there is a title: gives where its content starts
    (the y below the title bar, or inside the frame)."""
    from PIL import Image, ImageDraw
    x1, y1, x2, y2 = (int(v) for v in box)
    shadow(image, (x1, y1, x2, y2))
    frame = nine_slice("window_frame", x2 - x1, y2 - y1, k=k)
    image.alpha_composite(frame, (x1, y1))
    pad = round(12 * k)
    if not title:
        return y1 + pad
    bold = font("Bold", size)
    draw = ImageDraw.Draw(image)
    bar = round(size * 1.5)
    # (centred on the bar by the letters' own height: the caps and the dots of the i, without what hangs below)
    _, top_, _, bottom_ = draw.textbbox((0, 0), "Ag", font=bold)
    _, cap_top, _, base = draw.textbbox((0, 0), "A", font=bold)
    text_y = y1 + pad + (bar - (base - cap_top)) / 2 - cap_top
    draw.text((x1 + pad + round(4 * k), text_y), title, font=bold, fill=CREAM_TITLE)
    # (the drag strip: from after the title to the window's edge, two thirds of the bar's height, in the game's ridged texture)
    start = x1 + pad + round(4 * k) + draw.textlength(title, font=bold) + round(14 * k)
    if x2 - pad - start > 20:
        strip_h = round(bar * 0.62)
        strip = tile_strip(int(x2 - pad - start), strip_h, k)
        image.alpha_composite(strip, (int(start), int(y1 + pad + (bar - strip_h) / 2)))
    return y1 + pad + bar + round(6 * k)


def tile_strip(width: int, height: int, k: float = 1.0):
    from PIL import Image
    t = max(2, round(4 * k))
    parts = {n: Image.open(GUI / f"draggable_space_{n}.png").convert("RGBA").resize((t, t), Image.LANCZOS) for n in ("top", "center", "bottom")}
    out = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    for y in range(0, height, t):
        part = parts["top"] if y == 0 else parts["bottom"] if y + t >= height else parts["center"]
        for x in range(0, width, t):
            out.alpha_composite(part, (x, y))
    return out


def gui_panel(image, box, k: float = 1.0) -> None:
    """The light panel inside a window (where its text stands), sunk in as the game's inside_shallow_frame: its edge drawn round the box (a dark
    line above, darker sides, a light line below; shallow_frame, cut from the game's gui-new.png, the window's own grey left out) and the black
    inner shadow along its inside edges (inner_glow, at half size, as the game draws it)."""
    from PIL import Image, ImageChops
    x1, y1, x2, y2 = (int(v) for v in box)
    s = 1.5 * k
    image.alpha_composite(Image.new("RGBA", (x2 - x1, y2 - y1), (62, 61, 62, 255)), (x1, y1))
    edge = Image.open(GUI / "shallow_frame.png").convert("RGBA")
    away = ImageChops.difference(edge.convert("RGB"), Image.new("RGB", edge.size, edge.getpixel((0, 0))[:3]))
    away = ImageChops.lighter(ImageChops.lighter(*away.split()[:2]), away.split()[2]).point(lambda v: 255 if v > 1 else 0)
    edge.putalpha(ImageChops.multiply(edge.getchannel("A"), away))
    c = round(8 * s)
    image.alpha_composite(nine_slice_image(edge, x2 - x1 + 2 * c, y2 - y1 + 2 * c, 8, s, hollow=True), (x1 - c, y1 - c))
    glow = Image.new("RGBA", (17, 17), (0, 0, 0, 255))
    glow.putalpha(Image.open(GUI / "inner_glow.png").convert("RGBA").getchannel("A"))
    image.alpha_composite(nine_slice_image(glow, x2 - x1, y2 - y1, 8, 0.5 * s, hollow=True), (x1, y1))


def nine_slice_image(src, width: int, height: int, corner: int, k: float, hollow: bool = False):
    """nine_slice for a picture already loaded; `hollow` leaves the middle out."""
    from PIL import Image
    src = src.resize((max(3, round(src.width * k)), max(3, round(src.height * k))), Image.LANCZOS)
    c = max(1, round(corner * k))
    out = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    w, h = src.width, src.height
    cols = [(0, c, 0, c), (c, w - c, c, width - c), (w - c, w, width - c, width)]
    rows = [(0, c, 0, c), (c, h - c, c, height - c), (h - c, h, height - c, height)]
    for i, (sx1, sx2, dx1, dx2) in enumerate(cols):
        for j, (sy1, sy2, dy1, dy2) in enumerate(rows):
            if hollow and i == 1 and j == 1:
                continue
            if dx2 > dx1 and dy2 > dy1 and sx2 > sx1 and sy2 > sy1:
                out.paste(src.crop((sx1, sy1, sx2, sy2)).resize((dx2 - dx1, dy2 - dy1), Image.LANCZOS), (dx1, dy1))
    return out


def gui_deep(image, box, k: float = 1.0) -> None:
    """The deep, sunken frame a picture sits in: dark, with the shade on its top and left edges and a light line along the bottom."""
    from PIL import ImageDraw
    x1, y1, x2, y2 = (int(v) for v in box)
    d = ImageDraw.Draw(image, "RGBA")
    d.rectangle((x1, y1, x2, y2), fill=(31, 30, 31, 255))
    e = max(2, round(3 * k))
    d.rectangle((x1, y1, x2, y1 + e), fill=(14, 13, 14, 255))
    d.rectangle((x1, y1, x1 + e, y2), fill=(18, 17, 18, 255))
    d.line((x1, y2, x2, y2), fill=(94, 92, 94, 255), width=max(1, round(2 * k)))
    d.line((x2, y1, x2, y2), fill=(70, 68, 70, 255), width=max(1, round(1 * k)))


def shadow(image, box) -> None:
    from PIL import Image, ImageDraw, ImageFilter
    x1, y1, x2, y2 = box
    layer = Image.new("RGBA", image.size, (0, 0, 0, 0))
    ImageDraw.Draw(layer).rectangle((x1 + 6, y1 + 8, x2 + 6, y2 + 8), fill=(0, 0, 0, 150))
    image.alpha_composite(layer.filter(ImageFilter.GaussianBlur(9)))


def caption(image, heading: str, line: str = None, alpha: float = 1.0) -> None:
    """A caption at the bottom left, as a small Factorio window (see gui_note)."""
    gui_note(image, heading, line, 46, (56, 1080 - 56), anchor="bottom-left", alpha=alpha)


def title(image, alpha: float = 1.0) -> None:
    """The title in the middle, as a Factorio window titled with the mod's name: its icon in a deep frame, and in the light panel beside it what
    it does."""
    from PIL import Image, ImageDraw
    icon = Image.open(ROOT / "docs" / "images" / "thumbnail-large.png").convert("RGBA").resize((168, 168), Image.LANCZOS)
    line_font, small_font = font("Bold", 40), font("SemiBold", 30)
    line, small = "Blueprints you edit like a build", "Every copy follows. A mod for Factorio 2.1"
    measure = ImageDraw.Draw(image)
    text_width = max(measure.textlength(line, font=line_font), measure.textlength(small, font=small_font))
    pad = 12
    width = pad + 184 + pad + text_width + 2 * 32 + pad
    height = pad + 96 + 6 + 184 + pad
    x1, y1 = (1920 - width) / 2, (1080 - height) / 2
    box = (int(x1), int(y1), int(x1 + width), int(y1 + height))
    layer = Image.new("RGBA", image.size, (0, 0, 0, 0))
    top = gui_window(layer, box, "Living Blueprints", size=64)
    deep = (box[0] + pad, top, box[0] + pad + 184, top + 184)
    gui_deep(layer, deep)
    layer.alpha_composite(icon, (deep[0] + 8, deep[1] + 8))
    panel = (deep[2] + pad, top, box[2] - pad, deep[3])
    gui_panel(layer, panel)
    draw = ImageDraw.Draw(layer)
    draw.text((panel[0] + 32, panel[1] + 42), line, font=line_font, fill=WHITE)
    draw.text((panel[0] + 32, panel[1] + 108), small, font=small_font, fill=(210, 210, 210))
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


def blueprint_paper(width: int, height: int):
    """Blueprint paper for the overview: the end card's ground, standing still, scaled to cover the whole picture."""
    from PIL import Image
    k = max(width / 1920, height / 1080)
    ground = end_background(0.35).resize((round(1920 * k), round(1080 * k)), Image.LANCZOS)
    x, y = (ground.width - width) // 2, (ground.height - height) // 2
    return ground.crop((x, y, x + width, y + height)).convert("RGBA")


def end_background(phase: float):
    """The end card's ground: dark blueprint paper with its grid, faint lines for the tiles and stronger ones every fifth, drifting slowly.
    (Nothing drawn on it: the cells drawn on it in chalk were busy behind the pictures.)"""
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
    return image.convert("RGBA")


END_FRAMES = 170  # (the end card, after the last recorded frame: a crossfade, then the title)


def compose(marks: list, out: pathlib.Path) -> tuple:
    """Every recorded frame at 1920x1080 with the caption of its part (fading in over a few frames) and the mouse, then the end card with the
    title: the number of frames, and the timeline (each mark with the first frame of the video it shows in). `marks`: (first frame, heading,
    line), a heading of None for no caption. Frames the game took black (the screen while the view goes between the editor and the world) are
    left out."""
    from PIL import Image, ImageStat
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(parents=True)
    files = sorted(FRAMES.glob("*.jpg"), key=lambda p: int(p.stem))
    n = 0
    last = None
    timeline = []
    pending = list(marks)
    for path in files:
        number = int(path.stem)
        if number in CUTS:
            continue
        image = Image.open(path).convert("RGB")
        if max(ImageStat.Stat(image.resize((64, 36))).mean) < 8:
            continue
        current = None
        for mark in marks:
            if number >= mark[0]:
                current = mark
        while pending and number >= pending[0][0]:
            mark = pending.pop(0)
            timeline.append({"frame": n + 1, "heading": mark[1], "line": mark[2]})
        image = image.resize((1920, 1080), Image.LANCZOS).convert("RGBA")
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
    timeline.append({"frame": n + 1, "heading": "END", "line": None})
    for k in range(END_FRAMES):
        ground = end_background(k / END_FRAMES)
        fade = min(1.0, k / 24)
        image = Image.blend(last, ground, fade) if last is not None and fade < 1 else ground
        if k >= 12:
            title(image, min(1.0, (k - 12) / 12))
        n += 1
        image.convert("RGB").save(out / f"{n:05d}.jpg", quality=93)
    return n, timeline


# ---- the video's files ----------------------------------------------------------------------------------------------------------------------------
# What the recording noted (the captions' marks, the mouse, the frames left out) is kept beside its frames, so the video can be put together
# again without the game (`showcase.py compose`); the timeline (which caption starts at which frame of the video) is kept beside the video, so
# the clips can be cut from it (`showcase.py clips`).
STORY = FRAMES / "story.json"
TIMELINE = VIDEO / "showcase-timeline.json"
CLIPS = VIDEO / "clips"
WEB = VIDEO / "showcase-web.mp4"
# The clips for the portal, one a feature: from the first caption (heading, and line or None for any) to the first of the second, at most
# CLIP_LONGEST seconds (a longer stretch is played faster).
CLIP_SPANS = {
    "belt-ends": (("Add inputs and outputs", None), ("...and what holds it back", None)),
    "fix-spreads": (("Fix it once", "A faster belt"), ("Blueprints inside blueprints", None)),
    "parameters": (("Parameters", "Sliders, formulas and machine choices"), ("A blueprint you make", None)),
}
CLIP_LONGEST = 15


def ffmpeg_path() -> str:
    return shutil.which("ffmpeg") or r"C:\Users\Philipp\scoop\shims\ffmpeg.exe"


def save_story(marks: list) -> None:
    STORY.write_text(json.dumps({"marks": marks, "cursor": CURSOR, "cuts": sorted(CUTS)}), encoding="utf-8")


def load_story() -> list:
    story = json.loads(STORY.read_text(encoding="utf-8"))
    CURSOR[:] = [tuple(event) for event in story["cursor"]]
    CUTS.clear()
    CUTS.update(story["cuts"])
    return [tuple(mark) for mark in story["marks"]]


def encode_all(marks: list) -> pathlib.Path:
    """The frames with their captions and the mouse, and the end card, made into the video; then its web copy and the clips."""
    import tempfile
    work = pathlib.Path(tempfile.mkdtemp(prefix="lb-video-"))
    count, timeline = compose(marks, work)
    VIDEO.mkdir(parents=True, exist_ok=True)
    target = VIDEO / "showcase.mp4"
    subprocess.run([ffmpeg_path(), "-y", "-loglevel", "error", "-framerate", str(FPS), "-i", str(work / "%05d.jpg"), "-c:v", "libx264",
                    "-preset", "slow", "-crf", "26", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(target)], check=True)
    shutil.rmtree(work, ignore_errors=True)
    TIMELINE.write_text(json.dumps({"fps": FPS, "frames": count, "marks": timeline}, indent=1), encoding="utf-8")
    print(f"video: {target} ({count} frames, {count / FPS:.0f} s)", flush=True)
    clips()
    return target


def clips() -> None:
    """The web copy of the video (1280 wide) and the clips of CLIP_SPANS, cut from docs/video/showcase.mp4 by its timeline: H.264, no sound."""
    timeline = json.loads(TIMELINE.read_text(encoding="utf-8"))
    source = VIDEO / "showcase.mp4"
    web = ["-an", "-c:v", "libx264", "-preset", "slow", "-pix_fmt", "yuv420p", "-movflags", "+faststart"]
    subprocess.run([ffmpeg_path(), "-y", "-loglevel", "error", "-i", str(source), "-vf", "scale=1280:-2", "-crf", "27"] + web + [str(WEB)], check=True)
    print(f"web copy: {WEB} ({WEB.stat().st_size / 1e6:.1f} MB)", flush=True)
    CLIPS.mkdir(parents=True, exist_ok=True)

    def first(heading, line, after=0):
        for mark in timeline["marks"]:
            if mark["frame"] >= after and mark["heading"] == heading and (line is None or mark["line"] == line):
                return mark["frame"]
        raise RuntimeError(f"no caption {heading} / {line} in the timeline")

    for name, ((h1, l1), (h2, l2)) in CLIP_SPANS.items():
        start = first(h1, l1)
        end = first(h2, l2, start)
        seconds = (end - start) / timeline["fps"]
        speed = max(1.0, seconds / CLIP_LONGEST)
        target = CLIPS / f"{name}.mp4"
        subprocess.run([ffmpeg_path(), "-y", "-loglevel", "error", "-ss", f"{(start - 1) / timeline['fps']:.3f}", "-t", f"{seconds:.3f}",
                        "-i", str(source), "-vf", f"setpts=PTS/{speed:.3f},scale=1280:-2", "-r", str(FPS), "-crf", "26"] + web + [str(target)],
                       check=True)
        print(f"clip: {target} ({seconds / speed:.1f} s, {target.stat().st_size / 1e6:.1f} MB)", flush=True)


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
        """The robots at work, a picture every `every` ticks, until the plans in the area are built, upgraded and what goes is taken away (at
        most `cap` frames); the caption stays."""
        (x1, y1), (x2, y2) = area
        game.run("game.forces.player.worker_robots_speed_modifier = 1.5")
        first = recording(game, True, every=every, alt=True)
        count = (f"local s, a = game.surfaces.nauvis, {{{{{x1}, {y1}}}, {{{x2}, {y2}}}}} "
                 "rcon.print(tostring(s.count_entities_filtered{area = a, type = 'entity-ghost'} + s.count_entities_filtered{area = a, to_be_deconstructed = true}"
                 " + s.count_entities_filtered{area = a, to_be_upgraded = true}))")
        t.wait_until(lambda: game.run(count).strip() == "0" or frame_count() - first > cap, 400, 0.5)
        game.wait_ticks(every * 2)
        recording(game, True, every=2, alt=True)
        game.run("game.forces.player.worker_robots_speed_modifier = 0.6")

    def figures():
        """The figures worked out again after a change (the recording paused meanwhile: the estimate first, then the end)."""
        off()
        figures_ready(game)

    # 1. The gear rows: one blueprint, four placements, fed from off the picture. Into the column; what one copy makes, from its name.
    camera(game, DISTRICT[0], DISTRICT[1], 0.55)
    mark("Living Blueprints", "Every copy stays linked to its blueprint")
    hold(3.5)
    glide(game, hero_x, hero_y, 0.95, 150)
    hold(0.5)
    mark("What every copy makes", "Click a placement's name")
    click_map(game, *map_button(game, "lb-map-name", rows[1]))
    game.wait_ticks(4)
    box = game.call("map_outlines", rows[1])["tile"]
    sx, sy = screen_of(game, box["right"], box["top"])
    place_window(game, "lb-map-info", int(min(max(sx * SCALE + 40, 20), WIDTH - 700)), int(min(max(sy * SCALE, 20), HEIGHT - 400)))
    hold(4.5)
    close_windows(game)
    hold(0.5)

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
    editor_look(game, 1000, 1.7)
    mark("Add inputs and outputs", "One click: belts fed, products taken away")
    hold(1)
    click(game, "lb-wire")
    hold(1.5)
    figures()
    out = gear_out(game)
    mark("See what it makes", "The figures at the end of every belt")
    editor_glide(game, 1240, 2.6, 70, at=(out[0] - 2, out[1]))
    hold(3)
    editor_glide(game, 1000, 1.7, 50)
    mark("...and what holds it back", "Machine status: every machine, what it waits for")
    click(game, "lb-efficiency")
    hold(0.5)
    editor_glide(game, 1000, 2.3, 70, at=starved(game))
    mark("...and what holds it back", "The last machine's inserter is too slow")
    hold(4.5)

    # 3. The fixes, once: the slow inserter made a bulk one; then the belt is the limit, and a fast belt dragged over it. Save.
    sx, sy = slot(game, GEAR)
    x, y, _ = bug_spot(game)
    mark("Fix it once", "A bulk inserter for the slow one")
    mouse_to(game, *screen_of(game, sx + x, sy + y))
    lab_replace(game, "bulk-inserter", [bug_spot(game)])
    hold(1)
    figures()
    mark("Fix it once", "Now the belt cannot bring enough")
    hold(3)
    belt = top_belt(game)
    mark("Fix it once", "A faster belt")
    mouse_to(game, *screen_of(game, sx + belt[0][0], sy + belt[0][1]), kind="drag", to=screen_of(game, sx + belt[-1][0], sy + belt[-1][1]))
    for k in range(0, len(belt), 3):
        lab_replace(game, "fast-transport-belt", belt[k:k + 3])
        game.wait_ticks(7)
    hold(0.8)
    figures()
    mark("Fix it once", "Every machine at full speed")
    hold(3)
    click(game, "lb-commit")
    game.wait_ticks(20)
    if has_button(game, "lb-do-commit"):
        mark("Save it", "It says which placements it updates")
        hold(2.5)
        click(game, "lb-do-commit")
        game.wait_ticks(20)
    off()
    t.wait_until(lambda: on_nauvis(game) and not screen_has(game, "lb-banner"), 180, 0.5)
    game.wait_ticks(120)
    close_windows(game)

    # 4. Back at the column: every copy has the fixes as plans. The robots build them.
    camera(game, hero_x, hero_y, 0.95)
    mark("Every copy gets the fix", f"All {copies} placements, as plans for the robots")
    hold(3)
    mark("Robots build it")
    timelapse(ROBOT_AREA, cap=80)
    hold(1.5)
    off()

    # 5. Blueprints inside blueprints: the circuit line in the editor, made of three cells, each a blueprint of its own.
    edit(game, LINE_IDS["line"])
    wire_up(game)
    editor_look(game, 760, 1.05)
    left, top, right, bottom = editor_box(game)
    mark("Blueprints inside blueprints", "This line is three cells, each a blueprint of its own")
    hold(0.5)
    sx, sy = slot(game, LINE_IDS["line"])
    for row in CELL_ROWS.values():
        mouse_to(game, *screen_of(game, sx + 2.5, sy + row + 3), kind="point")
        hold(0.6)
    mark("Blueprints inside blueprints", "Change a cell, and every blueprint using it changes")
    hold(3)

    # 6. Parameters, quickly: the line's in the editor, then in the world: one slider, and the machines swapped.
    mark("Parameters", "Sliders, formulas and machine choices")
    click(game, "lb-params-open")
    game.wait_ticks(4)
    place_window(game, "lb-params", WIDTH - 1000, 200)
    hold(3)
    off()
    close_windows(game)
    leave_editor(game, save=False)
    line = placements(game, LINE_IDS["line"])[0]["id"]
    camera(game, LINE[0] + 12, LINE[1] + 2, 0.85)
    mark("One slider", "The line grows in its ratio")
    click_map(game, *map_button(game, "lb-pp-open", line))
    game.wait_ticks(4)
    place_window(game, "lb-pp", WIDTH - 780, 220)
    hold(0.6)
    slide(game, 3)
    hold(0.8)
    slide(game, 4)
    hold(1.2)
    mark("Swap the machines", "Assembling machine 1 becomes 2")
    click(game, "lb-pp-value", act=lambda: game.call("gui_act", "lb-pp", "lb-pp-value", "elem", "assembling-machine-2"))
    hold(1.2)
    mark("Robots build it")
    timelapse(((LINE[0] - 10, LINE[1] - 14), (LINE[0] + 50, LINE[1] + 20)), cap=60)
    hold(1)
    off()
    close_windows(game)

    # 7. The balancer: a blueprint made of the community's balancers, two sliders and rules that pick the one that fits. Its rules in the editor;
    # then in the world, size after size, as plans (nothing is built: the sizes are what matter).
    edit(game, "sc-balancer")
    editor_look(game, 700, 1.4)
    mark("A blueprint you make", "Its rules pick one of 18 balancers from the Belt Balancers Book")
    click(game, "lb-params-open")
    game.wait_ticks(4)
    place_window(game, "lb-params", WIDTH - 1100, 160)
    hold(4)
    off()
    close_windows(game)
    leave_editor(game, save=False)
    balancer = placements(game, "sc-balancer")[0]["id"]
    camera(game, BALANCER[0] + 4, BALANCER[1] + 6, 1.15)
    mark("Choose the belts", "Its rules place the balancer that fits")
    click_map(game, *map_button(game, "lb-pp-open", balancer))
    game.wait_ticks(4)
    place_window(game, "lb-pp", WIDTH - 780, 220)
    hold(0.8)
    inputs, outputs = 2, 4
    for new_in, new_out in ((2, 3), (3, 5), (4, 6), (4, 8)):
        if new_in != inputs:
            slide(game, new_in, 1)
        if new_out != outputs:
            slide(game, new_out, 2)
        inputs, outputs = new_in, new_out
        mark("Choose the belts", f"{inputs} belts in, {outputs} out")
        hold(1)
    hold(0.5)
    off()
    close_windows(game)

    # 8. The whole factory, added up.
    camera(game, CIRCUITS[0], CIRCUITS[1], 0.55)
    main_window(game, 3)
    mark("Your whole factory", "Added up from every placement")
    hold(4)
    off()
    close_windows(game)
    game.run("game.speed = 1")

    save_story(marks)
    return encode_all(marks)


def main() -> int:
    command = sys.argv[1] if len(sys.argv) > 1 else "gallery"
    if command == "stop":
        stop()
        return 0
    if command == "compose":
        encode_all(load_story())
        return 0
    if command == "clips":
        clips()
        return 0
    if command == "annotate":
        annotate()
        return 0
    if command == "overview":
        game = start()
        if PAIRS_ID not in names(game):
            circuit_pairs(game)
        overview_shots(game)
        annotate()
        return 0
    if command not in ("world", "gallery", "video"):
        print("unknown command", command)
        return 1
    global SLOW_BELT
    SLOW_BELT = command == "video"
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
