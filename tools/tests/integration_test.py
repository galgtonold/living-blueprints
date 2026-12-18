"""The test harness every suite and tool uses (imported as `t`): a Factorio 2.1 server of its own instance on a fresh save, driven over RCON
through the mod's remote interface (`Game`), and the checks a suite records (`check`, `RESULTS`). Only the server started here is stopped; the
user's own Factorio sessions are never touched. The suite that used to live here is tools/tests/sync_test.py.
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import os
import pathlib
import shutil
import subprocess
import sys
import time
from rcon import Rcon  # noqa: E402

ROOT = _paths.ROOT
ITEST = ROOT / ".itest"
# The sample game (tools/demo_game.py) runs in the main instance. The test runner sets LB_INSTANCE=t and gets an instance of its
# own: other config and data folders, other ports, other pid and save files, so a game being played is never touched.
INSTANCE = os.environ.get("LB_INSTANCE", "")
SUFFIX = "-" + INSTANCE if INSTANCE else ""
# (an instance can have a folder of mods of its own, mods-NAME: the Pyanodon instance `p`; LB_MODS names one for all instances of a tool:
# run_all's, see run_all.run_mods)
MODS = ITEST / (os.environ.get("LB_MODS") or (f"mods{SUFFIX}" if (ITEST / f"mods{SUFFIX}").exists() else "mods"))
FACTORIO = pathlib.Path(r"C:\Program Files (x86)\Steam\steamapps\common\Factorio\bin\x64\factorio.exe")
CONFIG = ITEST / f"config{SUFFIX}.ini"
SAVE = ITEST / f"itest{SUFFIX}.zip"
PID_FILE = ITEST / f"server{SUFFIX}.pid"
PORT_OFFSET = {"": 0, "t": 1, "p": 2, "x": 3, "q": 4, "g": 6, "v": 7, "r": 8,
               "t2": 31, "t3": 32, "t4": 33, "t5": 34, "t6": 35, "t7": 36, "t8": 37, "t9": 38, "h1": 39, "h2": 40, "h3": 41, "cv": 42}.get(INSTANCE, 5)  # (q: a Pyanodon game to look at by hand; v: showcase; r: a second test runner; t2.. the parallel runners of run_all, past 27031-27036, which Steam holds)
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


def instance_config(name: str, data_folder: str, extra: str = "") -> pathlib.Path:
    """The config file of this instance's `name` ("config" or "config-client"): the main instance's, with its own data folder, and `extra`
    after it (sections of settings: the game takes its settings from this file, see player_test.LEAN_GRAPHICS). Made when missing. The client's
    login is copied into the instance's folder (it stays on this machine)."""
    main = ITEST / f"{name}.ini"
    path = ITEST / f"{name}{SUFFIX}.ini"
    if not INSTANCE:
        return main
    folder = ITEST / f"{data_folder}{SUFFIX}"
    folder.mkdir(parents=True, exist_ok=True)
    text = main.read_text(encoding="utf-8").replace(str(ITEST / data_folder), str(folder)) + extra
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
        if INSTANCE in ("p", "q", "c"):
            generation.pop("autoplace_controls")  # (the control names of the base game are not all valid with overhaul mods: Pyanodon, compat_test)
        MAP_GEN.write_text(json.dumps(generation, indent=2), encoding="utf-8")
        subprocess.run([str(FACTORIO), "--config", str(CONFIG), "--create", str(SAVE), "--mod-directory", str(MODS),
                        "--map-gen-settings", str(MAP_GEN)], check=True, capture_output=True)
    # The test server only accepts this machine, so it does not ask the Steam auth server to verify
    # joining players. Without this, a client that is not launched through Steam is refused.
    example = FACTORIO.parent.parent.parent / "data" / "server-settings.example.json"
    settings = json.loads(example.read_text(encoding="utf-8"))
    settings.update({"name": "living-blueprints-test", "visibility": {"public": False, "lan": False},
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
                # An error in a handler of the mod stops the test, not only the log (see the guard in runtime/base/perf.lua).
                rcon.command('/c local i = remote.interfaces["living-blueprints"] if i and i.strict then remote.call("living-blueprints", "strict", true) end')
                return rcon
            rcon.close()
        except (ConnectionError, OSError):
            pass
        time.sleep(1)
    raise RuntimeError("server did not start")


def wait_until(condition, timeout: float = 15.0, interval: float = 0.1):
    """Polls until condition() returns a value, so a step continues as soon as the game has caught up. (Every tenth of a second: a quarter
    left each of the some hundred waits of a full run an eighth of a second late on average)"""
    deadline = time.time() + timeout
    looked = time.time()
    while time.time() < deadline:
        value = condition()
        if value:
            return value
        # (a client dropped while a step waits for state the player makes: said within seconds, not after every remaining wait has run out -
        # a dropped client once left fixture_test waiting out 300 s per check for half an hour. Only under run_all, whose client never leaves)
        if time.time() - looked > 3:
            looked = time.time()
            client_gone("wait_until")
        time.sleep(interval)
    return condition()


# (the game of the running suite, set by Game(): for wait_until, which is given only a condition)
_GAME = None


def client_gone(where: str) -> None:
    """Raises ClientLost when run_all's client (LB_CLIENT_EXPECTED) is no longer joined."""
    if _GAME is None or os.environ.get("LB_CLIENT_EXPECTED") != "1" or INSTANCE == "p" or os.environ.get("LB_HEADLESS") == "1":
        return
    if _GAME.rcon.command("/c rcon.print(tostring(#game.connected_players))").strip() == "0":
        raise ClientLost(f"{where}: the client is no longer joined; the server has paused (was the test client too slow for the game speed?)")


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
        global _GAME
        self.rcon = rcon
        _GAME = self

    def call(self, function: str, *args):
        rendered = "".join(", " + lua_value(arg) for arg in args)
        text = self.rcon.command(
            f'/c local ok, r = pcall(remote.call, "living-blueprints", "{function}"{rendered}) '
            f'rcon.print(ok and r or ("LUA_ERROR " .. tostring(r)))'
        ).strip()
        if text.startswith("LUA_ERROR"):
            raise RuntimeError(f"{function} failed in Lua: {text}")
        try:
            result = normalise(json.loads(text))
        except json.JSONDecodeError as error:
            raise RuntimeError(f"{function} returned non-JSON: {text!r}") from error
        # (an opening or save of the editing area that was refused is said where it happens, with its reason: most steps call them without
        # looking at the answer, and a refusal showed only as a check further on that waited out its time for figures that never came. A
        # refusal because the client is gone ends the step at once)
        if function.startswith("lab_") and isinstance(result, dict) and result.get("ok") is False:
            client_gone(function)
            print(f"   note: {function}{tuple(args)!r} was refused: {result.get('error')!r}", flush=True)
        return result

    def run(self, lua: str) -> str:
        return self.rcon.command(f"/c {lua}")

    def add_part(self, design: str, element_id: str, name: str, x: float, y: float, settings=None):
        """Adds a part to a design's definition by its id (no editing area), facing north."""
        self.call("edit_definition", design, {"op": "add", "element_id": element_id, "name": name, "x": x, "y": y, "direction": 0,
                                              "settings": settings or {}})

    def last_flow_report(self) -> dict:
        """The editing area's last flow figures (machines, lanes, debug of the job), or {} before there are any."""
        report = self.call("flow_last_report")
        return report if isinstance(report, dict) else {}

    def peek(self, path: str = "", depth: int = 4, whole: bool = False):
        """A value of the mod's storage (storage.lb), by keys joined with dots ("dragged.1"): what a /c command cannot see. See tools/peek.py."""
        result = self.call("storage_peek", path, depth)
        return result if whole else (result.get("value") if isinstance(result, dict) else None)

    def view_state(self) -> dict:
        """What decides how the player sees and clicks: render mode, controller, open windows, the mod's window on top, a held refresh."""
        result = self.call("view_state")
        return result if isinstance(result, dict) else {}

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
        # (a client joined when the wait began and gone during it was sent away: said within seconds, not after the wait's whole time - 455 s
        # for a wait of 9000 ticks, with the server paused. Under run_all, whose client never leaves on purpose (LB_CLIENT_EXPECTED), one gone
        # before the wait is said at once; elsewhere a wait begun with no one joined, as a test that leaves on purpose, waits as before)
        watch = INSTANCE != "p" and os.environ.get("LB_HEADLESS") != "1"
        if watch and self.run("rcon.print(tostring(#game.connected_players))").strip() == "0":
            if os.environ.get("LB_CLIENT_EXPECTED") == "1":
                raise ClientLost(f"wait_ticks({ticks}): no client joined; the server has paused (was the test client too slow for the game speed?)")
            watch = False
        looked = [time.time()]
        try:
            # (all the ticks, however slow the game: a wait cut short let a "nothing changed" check pass early, and a design settle for a tenth of
            # its time. Only a game that hardly moves, under 2 ticks a second, is an error)
            def done():
                if watch and time.time() - looked[0] > 3:
                    looked[0] = time.time()
                    if self.run("rcon.print(tostring(#game.connected_players))").strip() == "0":
                        raise ClientLost(f"wait_ticks({ticks}): the client left during the wait; the server has paused (was the test client too slow "
                                         "for the game speed?)")
                return int(self.run("rcon.print(game.tick)").strip()) >= start + ticks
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


# Waits of at least this many ticks run at FAST_SPEED (see Game.wait_ticks). (Not lower: map labels, button rows and clicks need the client to
# draw at speed 1 during shorter waits, and broke at 60)
LONG_WAIT = 300
FAST_SPEED = 32

RESULTS = []
# (when each check was made, by the clock: run_all --profile shows the slowest stretches between checks)
CHECK_TIMES = []


def summary() -> int:
    """Prints how many checks passed and failed, and gives the exit code of a suite (1 when any failed)."""
    failed = [name for name, ok, _ in RESULTS if not ok]
    print(f"\n{len(RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


# Called on a failed check for what to add to its line (run_all.py sets it to the player's view, see Game.view_state): the state that decided a
# failure is then in the failure itself, and the cause is often plain without a run to find it.
ON_FAILURE = None


def check(name: str, condition: bool, detail=""):
    RESULTS.append((name, bool(condition), detail))
    CHECK_TIMES.append(time.time())
    marker = "PASS" if condition else "FAIL"
    print(f"{marker}: {name}" + (f"  [{detail}]" if detail and not condition else ""))
    if not condition and ON_FAILURE is not None:
        try:
            print(f"      view: {ON_FAILURE()}")
        except Exception as error:  # (a game that is gone says nothing more)
            print(f"      view: (not read: {error})")


# The timed checks that were not met (name, detail), see timed_check; run_all lists them at the end.
WARNINGS = []
# What each step of a suite of steps took, s (see player_test.run_steps): run_all keeps them as "suite:step" to plan its queue.
STEP_TIMES = {}


def timed_check(name: str, condition: bool, detail=""):
    """A check timed by the clock ("no tick takes more than 10 ms"): one not met is a warning, not a failure. They depend on what else the
    computer does: with other programs busy they failed for the code of the last green run as much as for the new one, so a run that fails
    on them says nothing of the change. A warning is the sign to run the part alone on a new game for the old and the new code and compare
    (see TESTING.md)."""
    if condition:
        check(name, True)
        return
    RESULTS.append((name, True, detail))
    CHECK_TIMES.append(time.time())
    WARNINGS.append((name, detail))
    print(f"WARN: {name}  [{detail}]")


def normalise(value):
    # The JSON encoder renders an empty Lua table as {}; treat it as an empty list.
    if isinstance(value, dict):
        if not value:
            return []
        return {key: normalise(item) for key, item in value.items()}
    if isinstance(value, list):
        return [normalise(item) for item in value]
    return value
