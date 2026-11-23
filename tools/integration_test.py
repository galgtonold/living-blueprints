"""Integration tests against a headless Factorio 2.1 server.

Each run creates a fresh save, starts a server with the mod, and drives it over
RCON through the mod's remote interface. Only the server started here is stopped;
the user's own Factorio sessions are never touched.

Usage: python tools/integration_test.py
"""
import json
import os
import pathlib
import shutil
import subprocess
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from rcon import Rcon  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parent.parent
ITEST = ROOT / ".itest"
# The sample game (tools/demo_game.py) runs in the main instance. The test runner sets LB_INSTANCE=t and gets an instance of its
# own: other config and data folders, other ports, other pid and save files, so a game being played is never touched.
INSTANCE = os.environ.get("LB_INSTANCE", "")
SUFFIX = "-" + INSTANCE if INSTANCE else ""
# (an instance can have a folder of mods of its own, mods-NAME: the Pyanodon instance `p`)
MODS = ITEST / (f"mods{SUFFIX}" if (ITEST / f"mods{SUFFIX}").exists() else "mods")
FACTORIO = pathlib.Path(r"C:\Program Files (x86)\Steam\steamapps\common\Factorio\bin\x64\factorio.exe")
CONFIG = ITEST / f"config{SUFFIX}.ini"
SAVE = ITEST / f"itest{SUFFIX}.zip"
PID_FILE = ITEST / f"server{SUFFIX}.pid"
PORT_OFFSET = {"": 0, "t": 1, "p": 2, "x": 3, "q": 4, "g": 6}.get(INSTANCE, 5)  # (q: a Pyanodon game to look at by hand)
RCON_PORT = 27015 + PORT_OFFSET
GAME_PORT = 34197 + PORT_OFFSET
SERVER_SETTINGS = ITEST / f"server-settings{SUFFIX}.json"
RCON_PASSWORD = "itest"
MAP_GEN = ITEST / f"map-gen-settings{SUFFIX}.json"
NO_RESOURCE = {"frequency": 1, "size": 0, "richness": 1}
FLAT_MAP_GEN = {
    "width": 0, "height": 0, "starting_area": 1, "peaceful_mode": True,
    "autoplace_controls": {name: dict(NO_RESOURCE) for name in
                           ["coal", "stone", "copper-ore", "iron-ore", "uranium-ore", "crude-oil", "water",
                            "trees", "enemy-base"]},
    "cliff_settings": {"name": "cliff", "cliff_elevation_0": 10, "cliff_elevation_interval": 40, "richness": 0},
    "property_expression_names": {"control:moisture:frequency": "1", "control:moisture:bias": "0",
                                  "control:aux:frequency": "1", "control:aux:bias": "0",
                                  "elevation": "0"},
    "starting_points": [{"x": 0, "y": 0}],
    "seed": 1,
}


def instance_config(name: str, data_folder: str) -> pathlib.Path:
    """The config file of this instance's `name` ("config" or "config-client"): the main instance's, with its own data folder.
    Made when missing. The client's login is copied into the instance's folder (it stays on this machine)."""
    main = ITEST / f"{name}.ini"
    path = ITEST / f"{name}{SUFFIX}.ini"
    if not INSTANCE:
        return main
    folder = ITEST / f"{data_folder}{SUFFIX}"
    folder.mkdir(parents=True, exist_ok=True)
    text = main.read_text(encoding="utf-8").replace(str(ITEST / data_folder), str(folder))
    if not path.exists() or path.read_text(encoding="utf-8") != text:
        path.write_text(text, encoding="utf-8")
    login = ITEST / data_folder / "player-data.json"
    if login.exists() and not (folder / "player-data.json").exists():
        shutil.copyfile(login, folder / "player-data.json")
    return path


def lua_value(value):
    if value is None:
        return "nil"
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return repr(value)
    if isinstance(value, str):
        return json.dumps(value)
    if isinstance(value, (list, tuple)):
        return "{" + ",".join(lua_value(item) for item in value) + "}"
    if isinstance(value, dict):
        def lua_key(key):
            text = str(key)
            return text if text.isidentifier() else f"[{json.dumps(text)}]"
        items = ",".join(f"{lua_key(key)}={lua_value(item)}" for key, item in value.items())
        return "{" + items + "}"
    raise TypeError(type(value))


def start_server(from_save=None) -> Rcon:
    """Starts the test server on a fresh flat map, or on a copy of a saved world (from_save)."""
    instance_config("config", "data")
    if PID_FILE.exists():
        stop_server()
    if SAVE.exists():
        SAVE.unlink()
    # A flat, empty test map. Generating the default terrain (ores, cliffs, trees, water) on the
    # server thread stalls the windowed client for many seconds on the first touch of each area.
    if from_save:
        shutil.copyfile(from_save, SAVE)
    else:
        generation = dict(FLAT_MAP_GEN)
        if INSTANCE in ("p", "q"):
            generation.pop("autoplace_controls")  # (the control names of the base game are not all valid with the Pyanodon mods)
        MAP_GEN.write_text(json.dumps(generation, indent=2), encoding="utf-8")
        subprocess.run([str(FACTORIO), "--config", str(CONFIG), "--create", str(SAVE), "--mod-directory", str(MODS),
                        "--map-gen-settings", str(MAP_GEN)], check=True, capture_output=True)
    # The test server only accepts this machine, so it does not ask the Steam auth server to verify
    # joining players. Without this, a client that is not launched through Steam is refused.
    example = FACTORIO.parent.parent.parent / "data" / "server-settings.example.json"
    settings = json.loads(example.read_text(encoding="utf-8"))
    settings.update({"name": "linked-blueprints-test", "visibility": {"public": False, "lan": False},
                     "require_user_verification": False})
    if INSTANCE == "p" or os.environ.get("LB_HEADLESS") == "1":
        settings["auto_pause"] = False  # (the Pyanodon instance runs without a client joined: its graphics take minutes and gigabytes to load)
    SERVER_SETTINGS.write_text(json.dumps(settings, indent=2), encoding="utf-8")
    process = subprocess.Popen([
        str(FACTORIO), "--config", str(CONFIG), "--start-server", str(SAVE),
        "--server-settings", str(SERVER_SETTINGS),
        "--mod-directory", str(MODS), "--rcon-port", str(RCON_PORT),
        "--rcon-password", RCON_PASSWORD, "--port", str(GAME_PORT),
    ], stdout=open(ITEST / f"server{SUFFIX}.out", "w"), stderr=subprocess.STDOUT)  # the server's own log, for a crash
    PID_FILE.write_text(str(process.pid))
    for _ in range(60):
        try:
            rcon = Rcon("127.0.0.1", RCON_PORT, RCON_PASSWORD, timeout=5)
            if rcon.command('/c rcon.print("ready")').strip() == "ready":
                # Chunk generation for lab slots can take a while.
                rcon.sock.settimeout(180)
                # The game starts without the crash-site cutscene, so a joining player can act at once.
                rcon.command('/c if remote.interfaces.freeplay then '
                             'remote.call("freeplay", "set_skip_intro", true) '
                             'remote.call("freeplay", "set_disable_crashsite", true) end')
                return rcon
            rcon.close()
        except (ConnectionError, OSError):
            pass
        time.sleep(1)
    raise RuntimeError("server did not start")


def wait_until(condition, timeout: float = 15.0, interval: float = 0.25):
    """Polls until condition() returns a value, so a step continues as soon as the game has caught up."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        value = condition()
        if value:
            return value
        time.sleep(interval)
    return condition()


def stop_server() -> None:
    if PID_FILE.exists():
        pid = PID_FILE.read_text().strip()
        subprocess.run(["taskkill", "/PID", pid, "/F"], capture_output=True)
        PID_FILE.unlink()
        time.sleep(2)


class ClientLost(RuntimeError):
    """The test client left the game (the server sent it away), so the server has paused."""


class Game:
    def __init__(self, rcon: Rcon):
        self.rcon = rcon

    def call(self, function: str, *args):
        rendered = "".join(", " + lua_value(arg) for arg in args)
        text = self.rcon.command(
            f'/c local ok, r = pcall(remote.call, "linked-blueprints", "{function}"{rendered}) '
            f'rcon.print(ok and r or ("LUA_ERROR " .. tostring(r)))'
        ).strip()
        if text.startswith("LUA_ERROR"):
            raise RuntimeError(f"{function} failed in Lua: {text}")
        try:
            return normalise(json.loads(text))
        except json.JSONDecodeError as error:
            raise RuntimeError(f"{function} returned non-JSON: {text!r}") from error

    def run(self, lua: str) -> str:
        return self.rcon.command(f"/c {lua}")

    def wait_ticks(self, ticks: int) -> None:
        """Lets the game run for this many ticks (60 are a second; the mod resolves every 30). For checks that
        something did not change, where there is no state to wait for."""
        # (a long wait runs the game as fast as it goes, about 750 ticks a second with the client joined: what happens in a tick is the same at any
        # speed, so measurements do not change; then the speed is put back)
        fast = ticks >= LONG_WAIT
        if fast:
            before = self.run("rcon.print(tostring(game.speed))").strip()
            self.run("game.speed = math.max(game.speed, %d)" % FAST_SPEED)
        start = int(self.run("rcon.print(game.tick)").strip())
        try:
            # (all the ticks, however slow the game: a wait cut short let a "nothing changed" check pass early, and a design settle for a tenth of
            # its time. Only a game that hardly moves, under 2 ticks a second, is an error)
            done = lambda: int(self.run("rcon.print(game.tick)").strip()) >= start + ticks
            if not wait_until(done, ticks / 20 + 5, 0.1) and INSTANCE != "p" and os.environ.get("LB_HEADLESS") != "1" \
                    and self.run("rcon.print(tostring(#game.connected_players))").strip() == "0":
                # (the server pauses with no one joined, and then moves a tick for each command: the polling here alone, about 10 ticks a
                # second. A client too slow for a fast game is sent away by the server, and a wait would crawl on without this)
                raise ClientLost(f"wait_ticks({ticks}): no client joined; the server has paused (was the test client too slow for the game speed?)")
            if not wait_until(done, ticks / 2 + 30, 0.1):
                now = int(self.run("rcon.print(game.tick)").strip())
                raise RuntimeError(f"wait_ticks({ticks}): the game ran only {now - start} ticks in {ticks / 2 + 30:.0f} s")
        finally:
            if fast:
                self.run("game.speed = %s" % (before or "1"))


# Waits of at least this many ticks run at FAST_SPEED (see Game.wait_ticks).
LONG_WAIT = 300
FAST_SPEED = 32

RESULTS = []


def check(name: str, condition: bool, detail=""):
    RESULTS.append((name, bool(condition), detail))
    marker = "PASS" if condition else "FAIL"
    print(f"{marker}: {name}" + (f"  [{detail}]" if detail and not condition else ""))


def normalise(value):
    # The JSON encoder renders an empty Lua table as {}; treat it as an empty list.
    if isinstance(value, dict):
        if not value:
            return []
        return {key: normalise(item) for key, item in value.items()}
    if isinstance(value, list):
        return [normalise(item) for item in value]
    return value


def entity_at(entities, name, x, y):
    for entity in entities:
        if entity["name"] == name and abs(entity["x"] - x) < 0.01 and abs(entity["y"] - y) < 0.01:
            return entity
    return None


def scenario(game: Game):
    game.call("clear_area", 0, 0, 60, 60)

    # World setup: a small cell placed by "the player".
    game.call("place", "transport-belt", 0.5, 0.5, 4)
    game.call("place", "inserter", 3.5, 5.5, 4)
    game.call("place", "assembling-machine-1", 6.5, 5.5, 0, "iron-gear-wheel")

    captured = game.call("capture", "cell", 0, 0, 10, 10)
    check("capture creates a definition with three elements", captured.get("elements") == 3, captured)

    defn = game.call("definition", "cell")
    machine = [e for e in defn["elements"] if e["name"] == "assembling-machine-1"]
    check("captured machine keeps its recipe as a setting",
          bool(machine) and machine[0]["settings"].get("recipe") == "iron-gear-wheel", machine)
    machine_id = machine[0]["id"]
    belt_id = [e for e in defn["elements"] if e["name"] == "transport-belt"][0]["id"]

    # Track the cell where it was built: nothing should change.
    instance = game.call("track", "cell", 0, 0, 0)["instance"]
    plan = game.call("sync_instance", instance)
    check("tracked, unchanged instance syncs with no actions",
          plan["actions"] == [] and plan["conflicts"] == [], plan)

    # Master adds an inserter; world is free there, so it is added automatically.
    game.call("edit_definition", "cell", {"op": "add", "element_id": "e_new", "name": "inserter",
                                          "x": 8.5, "y": 0.5, "direction": 4, "settings": {}})
    entities = game.call("entities", 0, 0, 20, 20)
    added = entity_at(entities, "inserter", 8.5, 0.5)
    check("master addition is applied automatically", added is not None, entities)

    # Player changes the machine's recipe. Master also changes it: conflict.
    game.call("set_recipe", 6.5, 5.5, "copper-cable")
    game.call("edit_definition", "cell", {"op": "replace", "element_id": machine_id, "name": "assembling-machine-1",
                                          "x": 6.5, "y": 5.5, "direction": 0,
                                          "settings": {"recipe": "electronic-circuit"}})
    state = game.call("instance", instance)
    flagged = [c for c in state["conflicts"] if c["element"] == machine_id]
    check("master and player change the same machine: flagged, not overwritten",
          len(flagged) == 1, state)
    entities = game.call("entities", 0, 0, 20, 20)
    machine_now = entity_at(entities, "assembling-machine-1", 6.5, 5.5)
    check("conflicting machine keeps the player's recipe",
          machine_now is not None and machine_now["recipe"] == "copper-cable", machine_now)

    # Player places a pole outside every footprint: must be preserved.
    game.call("place", "small-electric-pole", 30.5, 30.5, 0)
    game.call("sync_instance", instance)
    entities = game.call("entities", 25, 25, 35, 35)
    check("player's independent pole survives sync", entity_at(entities, "small-electric-pole", 30.5, 30.5) is not None)

    # Master removes the belt: untouched by the player, so it is marked for removal.
    game.call("edit_definition", "cell", {"op": "remove", "element_id": belt_id})
    entities = game.call("entities", 0, 0, 2, 2)
    belt = entity_at(entities, "transport-belt", 0.5, 0.5)
    check("untouched element removed by master is marked for deconstruction",
          belt is not None and belt["to_be_deconstructed"] is True, belt)

    # Once the change is in the world, a second pass must be a no-op.
    again = game.call("sync_instance", instance)
    additions = [a for a in again["actions"] if a["op"] in ("add", "replace")]
    check("repeat sync adds or replaces nothing", additions == [] and again["conflicts"] == [] or
          all(c["element"] == machine_id for c in again["conflicts"]), again)


def scenario_replace_and_block(game: Game):
    game.call("clear_area", 100, 0, 120, 20)
    game.call("place", "assembling-machine-1", 105.5, 5.5, 0, "iron-gear-wheel")
    game.call("capture", "cell2", 100, 0, 110, 10)
    instance = game.call("track", "cell2", 100, 0, 0)["instance"]

    # Untouched machine, master changes its recipe: replaced automatically, no conflict.
    defn = game.call("definition", "cell2")
    machine_id = [e for e in defn["elements"] if e["name"] == "assembling-machine-1"][0]["id"]
    game.call("edit_definition", "cell2", {"op": "replace", "element_id": machine_id,
                                           "name": "assembling-machine-1", "x": 5.5, "y": 5.5, "direction": 0,
                                           "settings": {"recipe": "electronic-circuit"}})
    state = game.call("instance", instance)
    check("untouched element replaced by master without conflict", state["conflicts"] == [], state)

    # Only the recipe changed: the machine is changed in place, not deconstructed and rebuilt.
    entities = game.call("entities", 100, 0, 110, 10)
    real = [e for e in entities if not e["ghost"]]
    machine = entity_at(real, "assembling-machine-1", 105.5, 5.5)
    check("a changed recipe is applied to the machine in place",
          machine is not None and machine["recipe"] == "electronic-circuit" and machine["to_be_deconstructed"] is False,
          entities)
    check("no second machine is built for a recipe change",
          len([e for e in entities if e["name"] == "assembling-machine-1"]) == 1, entities)

    # Player puts a pole where master wants to add an inserter: blocked, flagged.
    game.call("place", "small-electric-pole", 103.5, 3.5, 0)
    game.call("edit_definition", "cell2", {"op": "add", "element_id": "e_blocked", "name": "inserter",
                                           "x": 3.5, "y": 3.5, "direction": 4, "settings": {}})
    state = game.call("instance", instance)
    blocked = [c for c in state["conflicts"] if c["element"] == "e_blocked"]
    check("addition onto a player's pole is blocked and flagged", len(blocked) == 1, state)
    entities = game.call("entities", 100, 0, 110, 10)
    check("no inserter appears where the pole stands",
          entity_at(entities, "inserter", 103.5, 3.5) is None, entities)


def scenario_lab(game: Game):
    game.call("clear_area", 200, 0, 215, 15)
    game.call("place", "transport-belt", 200.5, 0.5, 0)
    game.call("capture", "lab_cell", 200, 0, 210, 10)
    belt_id = [e for e in game.call("definition", "lab_cell")["elements"]][0]["id"]

    opened = game.call("lab_open", "lab_cell")
    check("definition opens in the lab", opened.get("ok") is True, opened)
    slot = game.call("lab_entities", "lab_cell")
    belts = [e for e in slot if e["name"] == "transport-belt"]
    check("the lab slot shows the design exactly where it is defined (relative to the slot origin)",
          len(belts) == 1 and abs(belts[0]["x"] - 0.5) < 0.01 and abs(belts[0]["y"] - 0.5) < 0.01, slot)
    placed = game.call("lab_place", "lab_cell", "inserter", 3.5, 0.5, 4)
    check("player can edit inside the lab slot", placed.get("placed") is True, placed)

    committed = game.call("lab_commit")
    check("lab commit succeeds", "error" not in committed, committed)
    defn = game.call("definition", "lab_cell")
    names = sorted(e["name"] for e in defn["elements"])
    check("commit stores the lab contents as the new version",
          defn["version"] == 2 and "inserter" in names and "transport-belt" in names, defn)
    kept = [e for e in defn["elements"] if e["id"] == belt_id]
    check("untouched entities keep their element id across commit", len(kept) == 1, defn)

    # A save with no changes must leave every element where it was.
    def signature(d):
        return sorted((e["id"], e["name"], round(e["x"], 3), round(e["y"], 3)) for e in d["elements"])
    game.call("lab_open", "lab_cell")
    before = signature(game.call("definition", "lab_cell"))
    game.call("lab_commit")
    after = signature(game.call("definition", "lab_cell"))
    check("saving without changes leaves every element unchanged", before == after, {"before": before, "after": after})


def scenario_nested(game: Game):
    game.call("clear_area", 300, 0, 380, 30)
    game.call("place", "assembling-machine-1", 305.5, 5.5, 0, "iron-gear-wheel")
    game.call("capture", "nmachine", 300, 0, 310, 10)
    machine_id = game.call("definition", "nmachine")["elements"][0]["id"]

    game.call("create_definition", "nline")
    game.call("edit_definition", "nline", {"op": "add", "element_id": "belt", "name": "transport-belt",
                                           "x": 0.5, "y": 0.5, "direction": 0, "settings": {}})
    instance = game.call("track", "nline", 340, 0, 0)["instance"]

    # Link the machine 10 tiles east of the belt: it appears at (355.5, 5.5) in the placed line.
    linked = game.call("link", "nline", "nmachine", 10, 0, 0)
    check("linking a child into a parent is accepted", "error" not in linked, linked)
    entities = game.call("entities", 340, 0, 360, 10)
    check("linked child appears in the placed parent", entity_at(entities, "assembling-machine-1", 355.5, 5.5)
          is not None, entities)

    # A change to the child reaches the placed parent through its link.
    game.call("edit_definition", "nmachine", {"op": "replace", "element_id": machine_id,
                                              "name": "assembling-machine-1", "x": 5.5, "y": 5.5, "direction": 0,
                                              "settings": {"recipe": "electronic-circuit"}})
    game.call("sync_instance", instance)
    state = game.call("instance", instance)
    entities = game.call("entities", 340, 0, 360, 10)
    check("child change reaches the placed parent without conflicts", state["conflicts"] == [],
          {"state": state, "entities": entities})
    check("child machine is present in the placed parent after the change",
          entity_at(entities, "assembling-machine-1", 355.5, 5.5) is not None, entities)

    # Cycles are refused and leave both definitions alone.
    cyclic = game.call("link", "nmachine", "nline", 0, 0, 0)
    check("a link that would create a cycle is refused", "error" in cyclic, cyclic)
    selfref = game.call("link", "nline", "nline", 0, 0, 0)
    check("a definition cannot link itself", "error" in selfref, selfref)

    # Unlinking removes the child from the placed parent.
    removed = game.call("unlink", "nline", "nmachine")
    check("unlinking is accepted", "error" not in removed, removed)
    entities = game.call("entities", 340, 0, 360, 10)
    # Marked for deconstruction counts as removed: the player or bots take it down.
    check("unlinked child is removed from the placed parent",
          entity_at([e for e in entities if not e["to_be_deconstructed"]], "assembling-machine-1", 355.5, 5.5) is None,
          entities)


def main() -> int:
    rcon = start_server()
    try:
        game = Game(rcon)
        scenario(game)
        scenario_replace_and_block(game)
        scenario_lab(game)
        scenario_nested(game)
    finally:
        rcon.close()
        stop_server()
    failed = [name for name, ok, _ in RESULTS if not ok]
    print(f"\n{len(RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
