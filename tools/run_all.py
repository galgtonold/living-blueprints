"""Runs every player-level test: on a few games at once, each a headless server and one joined client (see RUNNERS).

Starting the server and the windowed client costs most of the time in each test, so the
suites run back to back against the same game instead of restarting it for each one. Each
test module is unchanged; the runner only stands in for its server, client and shutdown calls.
The unit tests (tests/run_core_tests.py, no game) run beside them, with the checks of the texts.

Usage: python tools/run_all.py                  every suite (before a release)
       python tools/run_all.py ux_test gui_test  only these suites: the ones picked for a change
       python tools/run_all.py --texts ...      also the text checks (glossary, game terms) and the unit tests, which run
                                                with every suite anyway
       python tools/run_all.py --changed          only the suites that cover the files changed since
                                                  the last fully green run (all of them for a file
                                                  with no entry in AFFECTS)
       python tools/run_all.py --list             the suites and what covers what
       python tools/run_all.py flow_test:loop+fuel  only these steps of a suite of steps (see STEP_SUITES)
       add --jobs=N to spread the suites over N games at once (default 4, the instances in RUNNERS; --jobs=1 runs them all on `t`): each
           game takes the next unit from a shared queue when it is free (see Queue);
           each game's output is in .itest/run-INSTANCE.log
       add --profile to print each suite's slowest stretches between checks (always kept in .itest/steps.json)
       add --stop to shut the game down afterwards
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import contextlib
import hashlib
import importlib
import json
import os
import pathlib
import re
import subprocess
import sys
import time
import traceback

# The tests run in an instance of their own (other ports, folders and pid files), so a sample game being played goes on.
os.environ.setdefault("LB_INSTANCE", "t")
# (its clients load light graphics, see player_test.LEAN_GRAPHICS: several run at once)
os.environ.setdefault("LB_CLIENT_LEAN", "1")
# (and the mods of .itest/mods with Remove Animations, which only changes pictures: see run_mods)
os.environ.setdefault("LB_MODS", "mods-run")

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

# player_test first: it checks the world as the first suite leaves it, so it runs before the
# headless suite has placed its own designs there.
SUITES = [
    "player_test",
    "sync_test",
    "guard_test",
    "nested_player_test",
    "gui_test",
    "ux_test",
    "dropped_items_test",
    "resave_test",
    "reach_test",
    "hand_ghost_test",
    "empty_design_test",
    "new_blueprint_test",
    "plain_params_test",
    "flip_inside_test",
    "grid_test",
    "empty_child_test",
    "copies_test",
    "versions_test",
    "subpart_test",
    "foundation_test",
    "editor_test",
    "roundtrip_test",
    "exchange_test",
    "sharing_test",
    "wire_state_test",
    "params_test",
    "flow_test",
    "freshness_test",
    "fluid_test",
    "fixture_test",
    "belt_limit_test",
    "silo_test",
    "quality_test",
    "wire_lane_test",
    "underground_supply_test",
]


# The suites that mostly wait for the figures of the editing area, run with the game at FIGURE_SPEED (see run_suites).
FIGURE_SUITES = {"flow_test", "freshness_test", "fluid_test", "fixture_test", "belt_limit_test", "silo_test", "quality_test", "wire_lane_test",
                 "underground_supply_test"}
FIGURE_SPEED = 16
# A unit run again after its client was dropped (see run_queue) runs the game no faster than this, its long waits too (integration_test.FAST_SPEED):
# the client of a busy computer could not keep up with 16 to 32 (flow_test's in_line, beside freshness_test's bacteria_spread, lost its client on
# two games in a row; alone it passes in 7 s).
GENTLE_SPEED = 8

ROOT = pathlib.Path(__file__).resolve().parent.parent
KEEP = t.ITEST / f"keep{t.SUFFIX}.json"
GREEN = t.ITEST / "last-green.json"
TIMINGS = t.ITEST / "timings.json"
# (the slowest stretches of each suite, see slowest_steps)
STEPS = t.ITEST / "steps.json"
# Which suites exercise which source files. A file that is not listed here (or a listed one that matches
# "*") can affect anything, so a change to it runs every suite.
AFFECTS = {
    "runtime/gui.lua": ["gui_test", "ux_test", "empty_design_test", "hand_ghost_test", "editor_test"],
    "runtime/flow/rates.lua": ["editor_test", "silo_test", "belt_limit_test"],
    "runtime/base/item_key.lua": ["quality_test", "flow_test", "silo_test", "belt_limit_test", "gui_test"],
    "runtime/flow/flow_graph.lua": ["flow_test", "freshness_test", "fluid_test", "fixture_test", "belt_limit_test", "silo_test", "quality_test"],
    "core/flow.lua": ["flow_test", "freshness_test"],
    "core/freshness.lua": ["freshness_test"],
    "runtime/lab/flow.lua": ["flow_test", "fluid_test", "fixture_test", "belt_limit_test", "silo_test", "quality_test"],
    "core/flow_cause.lua": ["flow_test", "fluid_test", "fixture_test", "belt_limit_test", "silo_test", "quality_test", "params_test"],
    "runtime/flow/flow_explain.lua": ["flow_test", "fluid_test", "fixture_test", "belt_limit_test", "silo_test", "quality_test", "params_test"],
    "runtime/flow/root_cause.lua": ["fixture_test", "fluid_test", "flow_test"],
    "runtime/gui/dashboard.lua": ["fluid_test", "editor_test"],
    "locale/en/locale.cfg": ["gui_test", "ux_test"],
    "runtime/placements/map.lua": ["ux_test", "gui_test", "player_test"],
    "runtime/placements/copies.lua": ["copies_test"],
    "runtime/gui/copies.lua": ["copies_test"],
    "runtime/library/versions.lua": ["versions_test"],
    "runtime/gui/versions.lua": ["versions_test"],
    "runtime/placements/map_actions.lua": ["ux_test", "gui_test"],
    "runtime/placements/alerts.lua": ["gui_test", "ux_test"],
    "runtime/lab.lua": ["ux_test", "nested_player_test", "hand_ghost_test", "dropped_items_test",
                        "empty_design_test",
    "empty_child_test", "reach_test", "editor_test"],
    "runtime/placements/world.lua": ["foundation_test", "sync_test", "ux_test", "roundtrip_test"],
    "runtime/library/library.lua": ["roundtrip_test", "ux_test", "gui_test", "exchange_test", "new_blueprint_test", "flip_inside_test"],
    "runtime/library/exchange.lua": ["roundtrip_test", "exchange_test", "sharing_test", "params_test", "editor_test"],
    "core/fingerprint.lua": ["exchange_test"],
    "runtime/library/sharing.lua": ["sharing_test", "exchange_test", "ux_test", "gui_test"],
    "core/expand.lua": ["roundtrip_test", "sync_test", "params_test"],
    "core/params.lua": ["params_test", "plain_params_test"],
    "runtime/placements/parametrize.lua": ["params_test"],
    "core/plain_params.lua": ["plain_params_test"],
    "runtime/library/plain_blueprint.lua": ["plain_params_test"],
    "runtime/placements/adopt.lua": ["plain_params_test", "ux_test", "nested_player_test", "player_test", "dropped_items_test", "new_blueprint_test"],
    "runtime/parts/supply.lua": ["underground_supply_test", "fixture_test", "flow_test"],
    "runtime/parts/wire.lua": ["underground_supply_test", "wire_lane_test", "fixture_test"],
    "runtime/library/grid_order.lua": ["grid_test"],
    "runtime/gui/tabs.lua": ["grid_test", "gui_test", "ux_test"],
    "runtime/placements/sync.lua": ["sync_test", "ux_test", "resave_test", "nested_player_test", "subpart_test", "foundation_test"],
}
MOD_FILES = ["control.lua", "data.lua", "data-final-fixes.lua", "settings.lua", "info.json", "locale/en/locale.cfg"]


def source_files():
    paths = [ROOT / name for name in MOD_FILES]
    # (the folders inside too: runtime/lab, runtime/gui, ... A change there left a kept game running the code from before)
    paths += sorted((ROOT / "runtime").rglob("*.lua")) + sorted((ROOT / "core").rglob("*.lua"))
    return paths


def file_hashes() -> dict:
    return {path.relative_to(ROOT).as_posix(): hashlib.sha256(path.read_bytes()).hexdigest() for path in source_files()}


def affects_key(name: str) -> str:
    """The AFFECTS entry for a file: the parts of a split module (runtime/gui/tabs.lua) count as the module."""
    for module in ("gui", "lab"):
        if name.startswith(f"runtime/{module}_"):
            return f"runtime/{module}.lua"
    return name


def changed_suites() -> list:
    """The suites to run for what changed since the last fully green run."""
    try:
        before = json.loads(GREEN.read_text())
    except (OSError, ValueError):
        return list(SUITES)
    now = file_hashes()
    chosen = set()
    for name, digest in now.items():
        if before.get(name) == digest:
            continue
        key = affects_key(name)
        if key not in AFFECTS:
            return list(SUITES)
        chosen.update(AFFECTS[key])
    return [name for name in SUITES if name in chosen]


# The mods of run_all's games: those of .itest/mods (this mod and the test probe, linked) and Remove Animations 2.0.3
# (mods.factorio.com/mod/remove-animations: data-final-fixes that drop the frames of animations, nothing else). A client joined with it in about
# 21 s and 5.4 GB at most, against 27 s and 7.2 GB without (.itest/client_cost.py, Dec 2026). Not in the play, showcase or video games, which
# should move. Its zip is kept in .itest/extra-mods (not in Git); without it the games run without it.
EXTRA_MODS = {"remove-animations": "remove-animations_2.0.3.zip"}


def run_mods() -> None:
    """Makes the mods folder of run_all's games (t.MODS, .itest/mods-run) when it is missing or out of date."""
    if t.MODS.name != "mods-run":
        return
    base = t.ITEST / "mods"
    t.MODS.mkdir(exist_ok=True)
    for name in ("living-blueprints", "lb-screenshot-probe_0.1.0"):
        link = t.MODS / name
        if not link.exists():
            subprocess.run(["cmd", "/c", "mklink", "/J", str(link), str((base / name).resolve())], check=True, capture_output=True)
    (t.MODS / "mod-settings.dat").write_bytes((base / "mod-settings.dat").read_bytes())
    listed = json.loads((base / "mod-list.json").read_text(encoding="utf-8"))
    for name, zip_name in EXTRA_MODS.items():
        source = t.ITEST / "extra-mods" / zip_name
        if source.exists() and not (t.MODS / zip_name).exists():
            (t.MODS / zip_name).write_bytes(source.read_bytes())
        if (t.MODS / zip_name).exists():
            listed["mods"] = [m for m in listed["mods"] if m["name"] != name] + [{"name": name, "enabled": True}]
    text = json.dumps(listed, indent=2)
    if not (t.MODS / "mod-list.json").exists() or (t.MODS / "mod-list.json").read_text(encoding="utf-8") != text:
        (t.MODS / "mod-list.json").write_text(text, encoding="utf-8")


def fingerprint() -> str:
    """The mod's code and the test probe. A game started from other code is restarted, since the
    running game does not pick up changed mod files. (game.reload_script cannot do it either: measured 2026-12-08, the server
    refuses with "Reload script data is too large: 7606992 > 1048576" - in multiplayer the scripts are sent to the clients,
    and this mod's are far past that 1 MiB limit.)"""
    digest = hashlib.sha256()
    paths = [ROOT / name for name in MOD_FILES]
    paths += sorted((ROOT / "runtime").rglob("*.lua")) + sorted((ROOT / "core").rglob("*.lua"))
    paths.append(t.MODS / "lb-screenshot-probe_0.1.0" / "control.lua")
    # (and the mods it runs with: a game kept from another folder of mods is started again)
    digest.update(str(t.MODS).encode())
    if (t.MODS / "mod-list.json").exists():
        paths.append(t.MODS / "mod-list.json")
    for path in paths:
        digest.update(path.read_bytes())
    return digest.hexdigest()


def running_game():
    """The kept server and client, if they still run from the same code and a player is joined."""
    kept = json.loads(KEEP.read_text()) if KEEP.exists() else {}
    # (a client started with other graphics than asked for now is started again, see player_test.LEAN_GRAPHICS)
    if kept.get("fingerprint") != fingerprint() or kept.get("lean", False) != (os.environ.get("LB_CLIENT_LEAN") == "1"):
        return None
    try:
        rcon = connect()
        if rcon.command("/c rcon.print(#game.connected_players)").strip() == "1":
            return rcon
        rcon.close()
    except (ConnectionError, OSError):
        pass
    return None


def connect() -> t.Rcon:
    """A new connection to the running server, since a suite may close the one it was given."""
    rcon = t.Rcon("127.0.0.1", t.RCON_PORT, t.RCON_PASSWORD, timeout=5)
    rcon.sock.settimeout(180)
    return rcon


def slowest_steps(name, began, before, count=8):
    """The stretches of a suite that took longest, each up to the check it ended with: (seconds, check)."""
    steps, last = [], began
    for (label, _, _), when in zip(t.RESULTS[before:], t.CHECK_TIMES[before:]):
        steps.append((round(when - last, 1), label))
        last = when
    return sorted(steps, reverse=True)[:count]


def run_unit(game, client_pid: str, name, profile=False, gentle=False):
    """Runs one unit on this runner's game: a suite, or some steps of a suite of steps ("flow_test:loop+fuel", see queue_units). Gives
    (failed checks, {suite or "suite:step": seconds}, slowest stretches)."""
    suite, _, steps = name.partition(":")
    # Some suites delete the client's pid file when they finish; the next one still reads it.
    pt.CLIENT_PID.write_text(client_pid)
    game.call("reset_all")
    # (and the hand: a suite that failed half way left an iron plate in it, and the next suite's blueprints could not be given)
    game.run("local p = game.players[1] if p and p.connected then p.clear_cursor() p.clear_cursor() end")
    # (and the view: the units run in any order, and one may have left the player on the map, where the map labels' hit boxes stand in the way
    # of what the next builds; sync_test found its machine "blocked by world entity" after params_test had failed on the map)
    if client_pid:
        pt.back_to_game_view(game)
    before = len(t.RESULTS)
    began = time.time()
    # (the suites that wait for figures: they are worked out a slice a tick, so a faster game has them sooner; these suites click through
    # the mod's interface, not with the mouse, so nothing waits on the client's own timing)
    game.run("game.speed = %d" % (min(FIGURE_SPEED, GENTLE_SPEED if gentle else FIGURE_SPEED) if suite in FIGURE_SUITES else 1))
    fast = t.FAST_SPEED
    if gentle:
        t.FAST_SPEED = GENTLE_SPEED
    os.environ["LB_STEPS"] = steps.replace("+", ",")
    t.STEP_TIMES.clear()
    try:
        importlib.import_module(suite).main()
    except Exception as error:  # a suite that raises counts as failed; the others still run
        # (with the suite's own lines it went through, last first: the message alone does not say which step failed)
        where = [f"{pathlib.Path(frame.filename).stem}:{frame.lineno}" for frame in traceback.extract_tb(error.__traceback__)
                 if pathlib.Path(frame.filename).parent == pathlib.Path(__file__).parent and pathlib.Path(frame.filename).stem != "run_all"]
        t.check(f"{name} ran to the end ({error})", False, " < ".join(reversed(where[-4:])))
    finally:
        os.environ.pop("LB_STEPS", None)
        t.FAST_SPEED = fast
    results = t.RESULTS[before:]
    failed = [label for label, ok, _ in results if not ok]
    game.run("game.speed = 1")
    seconds = round(time.time() - began, 1)
    print(f"== {name}: {len(results) - len(failed)} passed, {len(failed)} failed, {seconds:.1f} s", flush=True)
    stretches = slowest_steps(name, began, before)
    if profile:
        for took, label in stretches:
            print(f"     {took:6.1f} s  up to: {label[:110]}", flush=True)
    # (the times the next queue is planned by: a suite's, and each step's of a suite of steps)
    timings = {} if steps else {suite: seconds}
    timings.update({f"{suite}:{step}": took for step, took in t.STEP_TIMES.items()})
    return failed, timings, {name: stretches}


def run_suites(game, client_pid: str, suites, profile=False):
    """Runs the suites one after the other on this runner's game: (failures, {suite: seconds}, {suite: slowest stretches})."""
    failures = 0
    timings, steps = {}, {}
    for name in suites:
        failed, times, stretches = run_unit(game, client_pid, name, profile)
        failures += len(failed)
        timings.update(times)
        steps.update(stretches)
    return failures, timings, steps


def connected(game) -> bool:
    """Whether the test client is still joined (under load the server drops a client that falls behind: "wasn't fast enough to keep up")."""
    try:
        return game.run("rcon.print(tostring(#game.connected_players))").strip() == "1"
    except Exception:
        return False


def run_queue(game, client_pid: str, queue, label, restart_client, profile=False, headless=False):
    """Takes units from the shared queue (see Queue) and runs them until it is empty. A unit during which the client was dropped is put back for
    another game (once: see Queue.TRIES), its checks not counted, and this game's client is started again before it takes the next.
    Gives (failures, timings, slowest stretches, units put back)."""
    failures = 0
    timings, steps, again = {}, {}, []
    unit = None
    try:
        while True:
            if not headless and not connected(game):
                print("== the client is not joined: starting it again", flush=True)
                client_pid = restart_client()
            unit, tries = queue.take(label, headless)
            if unit is None:
                break
            before, warned = len(t.RESULTS), len(t.WARNINGS)
            if tries > 1:
                print(f"== {unit}: run again, the game at speed {GENTLE_SPEED} at most", flush=True)
            failed, times, stretches = run_unit(game, client_pid, unit, profile, gentle=tries > 1)
            if failed and not headless and not connected(game) and queue.put_back(unit):
                print(f"== {unit}: the client was dropped, put back in the queue (its {len(failed)} failed checks not counted)", flush=True)
                del t.RESULTS[before:], t.CHECK_TIMES[before:], t.WARNINGS[warned:]
                again.append(unit)
                unit = None
                continue
            queue.done(unit)
            unit = None
            failures += len(failed)
            # (not the times of a gentle run: the next queue would take the unit for longer than it is)
            if tries == 1:
                timings.update(times)
            steps.update(stretches)
    finally:
        # (this game ended half way through a unit, its server or client gone: another game takes it)
        if unit is not None and queue.put_back(unit):
            print(f"== {unit}: put back in the queue, this game ended", flush=True)
    return failures, timings, steps, again


def save_times(timings, steps) -> None:
    """Adds the times of the suites just run to the kept ones (a run of a few suites does not lose the others')."""
    for path, new in ((TIMINGS, timings), (STEPS, steps)):
        kept = json.loads(path.read_text()) if path.exists() else {}
        kept.update(new)
        path.write_text(json.dumps(kept, indent=1))


def selected_suites(argv):
    names = [a for a in argv if not a.startswith("--")]
    unknown = [n for n in names if n.partition(":")[0] not in SUITES]
    if unknown:
        raise SystemExit(f"unknown suite(s): {', '.join(unknown)}; choose from {', '.join(SUITES)}")
    if names:
        # (in the order of SUITES; some steps of a suite, "flow_test:loop+fuel", where its suite stands: see queue_units)
        return sorted(names, key=lambda n: (SUITES.index(n.partition(":")[0]), n))
    if "--changed" in argv:
        return changed_suites()
    return list(SUITES)


LOG_START = {}


def note_log_sizes() -> None:
    """Where the logs end when a run starts: a desync of an earlier run (the server and its log are kept between runs) is not this run's."""
    for log in (t.ITEST / f"server{t.SUFFIX}.out", t.ITEST / f"client-data{t.SUFFIX}" / "factorio-current.log"):
        LOG_START[log] = log.stat().st_size if log.exists() else 0


def desync_lines() -> list:
    """Lines about a desync in the log of the server and of the joined client: the client is a second machine of the game, so a place where the mod
    makes it diverge from the server shows here (the client is dropped, and says why)."""
    found = []
    for log in (t.ITEST / f"server{t.SUFFIX}.out", t.ITEST / f"client-data{t.SUFFIX}" / "factorio-current.log"):
        if log.exists():
            data = log.read_bytes()
            start = LOG_START.get(log, 0) if len(data) >= LOG_START.get(log, 0) else 0
            for line in data[start:].decode("utf-8", errors="replace").splitlines():
                if "desync" in line.lower():
                    found.append(f"{log.name}: {line.strip()[:200]}")
    return found


def free_memory_gb() -> float:
    """The computer's free memory (available physical memory, as Windows counts it), in GB."""
    import ctypes

    class Status(ctypes.Structure):
        _fields_ = [("length", ctypes.c_ulong), ("load", ctypes.c_ulong), ("total", ctypes.c_ulonglong), ("available", ctypes.c_ulonglong),
                    ("total_page", ctypes.c_ulonglong), ("available_page", ctypes.c_ulonglong), ("total_virtual", ctypes.c_ulonglong),
                    ("available_virtual", ctypes.c_ulonglong), ("extended", ctypes.c_ulonglong)]
    status = Status()
    status.length = ctypes.sizeof(Status)
    ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(status))
    return status.available / 2 ** 30


# What a client needs free before it starts loading, in GB: a lean one (player_test.LEAN_GRAPHICS) peaked at 4.1 GB while it
# loads the game's pictures.
CLIENT_PEAK_GB = 5
CLIENT_TURN = t.ITEST / "client-start.lock"


@contextlib.contextmanager
def client_start_turn():
    """One client of the runners loads at a time, and only with CLIENT_PEAK_GB free: started all at once, four of them each grew to 7 GB while
    loading, the computer ran out of memory, and none got to the end (each runner then gave up). Waits its turn; a runner that started
    its client and was ended leaves the lock file to the next (the lock is the file's, held by the open handle, not its being there)."""
    import msvcrt
    handle = open(CLIENT_TURN, "a+")
    waited = time.time()
    while True:
        try:
            msvcrt.locking(handle.fileno(), msvcrt.LK_NBLCK, 1)
            break
        except OSError:
            time.sleep(1)
    try:
        # (a client of full graphics peaked at 7.5 GB)
        need = CLIENT_PEAK_GB if os.environ.get("LB_CLIENT_LEAN") == "1" else 8
        while free_memory_gb() < need and time.time() - waited < 600:
            time.sleep(2)
        if time.time() - waited > 5:
            print(f"== start: waited {time.time() - waited:.0f} s for the turn to start a client ({free_memory_gb():.1f} GB free)", flush=True)
        yield
    finally:
        handle.seek(0)
        msvcrt.locking(handle.fileno(), msvcrt.LK_UNLCK, 1)
        handle.close()


def run_here(suites, argv) -> dict:
    """Runs the suites on this instance's own game (started, or the kept one reused): what a runner reports, see main."""
    started = time.time()
    real_stop_server = t.stop_server
    real_stop_client = pt.stop_client
    real_start_client, real_wait_for_player = pt.start_client, pt.wait_for_player
    client_pid = None
    again = []
    failures = 0
    game_up = False
    timings, steps = {}, {}
    # (the code the game runs: taken before it starts, and kept as that, so that code changed while the suites run is not
    # taken for loaded - the next run then reused a game with the old code)
    loaded = fingerprint()
    try:
        # (--fresh: a new world and client, even when a kept game could be reused: see QUIET_PARTS)
        headless = os.environ.get("LB_HEADLESS") == "1"
        kept = None if "--fresh" in argv or headless else running_game()
        if headless:
            # (a server with no client, for the steps that need no player: see HEADLESS_RUNNERS. Started new each run: it takes seconds)
            t.start_server().close()
            pt.CLIENT_PID.unlink(missing_ok=True)
            print(f"== start: server with no client up in {time.time() - started:.1f} s", flush=True)
        elif kept:
            kept.close()
            # The last run left its designs and placements on the test ground; clear it so the
            # suites start on the same empty ground as a fresh game.
            cleaner = connect()
            t.Game(cleaner).call("clear_area", -50, -50, 460, 60)
            # ... and the player's cursor and inventory, which the suites fill with blueprints.
            cleaner.command('/c local p = game.players[1] p.clear_cursor() p.get_main_inventory().clear()')
            # ... and the view: an earlier run may have left the player on the map or zoomed out (the game view's clicks then go
            # to the map's buttons, and the visual merge did not open).
            cleaner.command('/c local p = game.players[1] if p.character then p.set_controller{type = defines.controllers.character, '
                            'character = p.character} end p.zoom = 1')
            cleaner.close()
            print("== start: reusing the running server and client", flush=True)
        else:
            rcon = t.start_server()
            game = t.Game(rcon)
            # (a client that did not join is started again, twice at most: one left no trace at all, not even its log, and its game took no unit)
            for attempt in range(3):
                try:
                    with client_start_turn():
                        pt.start_client()
                        pt.wait_for_player(game)
                    break
                except RuntimeError:
                    if attempt == 2:
                        raise
                    print(f"== start: no player joined, starting the client again ({attempt + 2} of 3)", flush=True)
            rcon.close()
            print(f"== start: server and client joined in {time.time() - started:.1f} s", flush=True)
        client_pid = "" if headless else pt.CLIENT_PID.read_text().strip()
        game_up = True
        # (from here on the client never leaves on purpose: a wait with none joined stops at once, see integration_test.Game.wait_ticks)
        if not headless:
            os.environ["LB_CLIENT_EXPECTED"] = "1"

        # The suites ask for a server and a client as usual. These return the shared ones, and do not close them,
        # so a suite cannot close the game between suites.
        t.start_server = connect
        t.stop_server = lambda: None
        pt.start_client = lambda: None
        pt.stop_client = lambda: None
        pt.wait_for_player = lambda _game: None
        # (a runner started early, to wait until the others are done: see run_parallel)
        go = os.environ.get("LB_WAIT_FILE")
        if go:
            print("== waiting for the other games to finish", flush=True)
            while not pathlib.Path(go).exists():
                time.sleep(0.5)
        shared = t.Game(connect())
        # (each failed check says how the player's view stood, see integration_test.check)
        t.ON_FAILURE = lambda: {k: v for k, v in shared.view_state().items() if v not in (None, False, [], {})}
        queue_file = os.environ.get("LB_QUEUE")
        if queue_file:
            def restart_client():
                nonlocal client_pid
                pt.CLIENT_PID.write_text(client_pid)
                real_stop_client()
                with client_start_turn():
                    real_start_client()
                    waiter = t.Game(connect())
                    real_wait_for_player(waiter)
                    waiter.rcon.close()
                client_pid = pt.CLIENT_PID.read_text().strip()
                return client_pid
            failures, timings, steps, again = run_queue(shared, client_pid, Queue(pathlib.Path(queue_file)), t.INSTANCE, restart_client,
                                                        profile="--profile" in argv, headless=headless)
        else:
            failures, timings, steps = run_suites(shared, client_pid, suites, profile="--profile" in argv)
    finally:
        # The game stays up for the next run, so a run without mod changes skips the start-up.
        # Pass --stop to shut it down.
        if "--stop" in argv or not game_up or headless:
            if client_pid:
                subprocess.run(["taskkill", "/PID", client_pid, "/F"], capture_output=True)
            else:
                # (a client that was started but did not join: it is not left running, see client_start_turn)
                real_stop_client()
            real_stop_server()
            KEEP.unlink(missing_ok=True)
        elif client_pid:
            KEEP.write_text(json.dumps({"fingerprint": loaded, "lean": os.environ.get("LB_CLIENT_LEAN") == "1"}))

    # The client joined the server like a second machine of a multiplayer game: neither log may speak of a desync.
    if game_up:
        found = desync_lines()
        t.check("neither the server nor the client reports a desync", not found, found[:3])
        failures += 0 if not found else 1
    return {"failures": failures, "total": len(t.RESULTS), "game_up": game_up, "timings": timings, "steps": steps,
            "failed": [label for label, ok, _ in t.RESULTS if not ok], "warnings": [name for name, _ in t.WARNINGS], "again": again}


# The instances the suites are spread over (see run_parallel): each a server and a client of its own (ports, folders, pid files, see
# integration_test.PORT_OFFSET), kept running between runs like `t`. A full run on one game took about 1100 s; the suites mostly wait for
# the game (the commands, the figures worked out a slice a tick, the client drawing at speed 1), so several games side by side take
# a part of it each.
RUNNERS = ["t", "t2", "t3", "t4"]
# Servers with no client, beside them: they take only the steps that need no player (see headless_unit), run each tick once instead of twice
# (the client runs every tick too), start in seconds and have no client to lose. They are not kept between runs.
HEADLESS_RUNNERS = ["h1", "h2", "h3"]


def option(argv, name, default):
    for arg in argv:
        if arg.startswith(name + "="):
            return arg.split("=", 1)[1]
    return default


# The suites made of steps (a module-level STEPS, run by player_test.run_steps): the queue hands out their steps, a few at a time, to whichever game
# is free, so a long one is spread over the games (flow_test alone took 250 to 320 s while the others were done in about 200). Each step builds
# what it needs, in a place of its own.
STEP_SUITES = {"flow_test", "freshness_test", "fixture_test"}
# Steps shorter than this go to a game together, up to about this long: each unit costs a few seconds of setting up (reset_all and so on).
BUNDLE_SECONDS = 40


def step_kinds(suite):
    """The step names of a suite of steps, and those of them that need the joined player (its PLAYER_STEPS)."""
    module = importlib.import_module(suite)
    return [step.__name__ for step in module.STEPS], set(getattr(module, "PLAYER_STEPS", ()))


def headless_unit(unit) -> bool:
    """Whether a unit runs on a server with no client: some steps of a suite of steps, none of them one that needs the player."""
    suite, _, steps = unit.partition(":")
    return bool(steps) and suite in STEP_SUITES and not set(steps.split("+")) & step_kinds(suite)[1]


def queue_units(suites):
    """The units of a parallel run, the longest first (by the last runs' times, .itest/timings.json; a suite or step never timed counts as 30 or
    10 s): the suites, and the steps of those in STEP_SUITES in bundles of about BUNDLE_SECONDS ("flow_test:loop+fuel"), the steps that need the
    player bundled apart from the others (see headless_unit). player_test is first: it checks the world as the first suite leaves it."""
    known = json.loads(TIMINGS.read_text()) if TIMINGS.exists() else {}
    units = {}
    for name in suites:
        suite, _, steps = name.partition(":")
        if suite in STEP_SUITES and not steps:
            names, player = step_kinds(suite)
            for kind in (player, set(names) - player):
                bundles = []
                for step in sorted((n for n in names if n in kind), key=lambda n: -known.get(f"{suite}:{n}", 10)):
                    took = known.get(f"{suite}:{step}", 10)
                    bundle = next((b for b in bundles if b[0] + took <= BUNDLE_SECONDS), None)
                    if bundle is None:
                        bundle = [0.0, []]
                        bundles.append(bundle)
                    bundle[0] += took
                    bundle[1].append(step)
                for took, steps in bundles:
                    units[f"{suite}:{'+'.join(sorted(steps, key=names.index))}"] = took
        elif steps:
            units[name] = sum(known.get(f"{suite}:{step}", 10) for step in steps.split("+"))
        else:
            units[name] = known.get(name, 30)
    return sorted(units, key=lambda u: (u.partition(":")[0] != "player_test", -units[u]))


class Queue:
    """The units of a parallel run in a file all its games take from (.itest/queue.json, held by a lock while one reads or writes it): each game
    takes the next when it is done with the last, so a game that started late or took long does less, and the run ends when the last unit does.
    A unit put back (its client dropped, or its game ended) is taken again by the next game free, up to TRIES times in all."""
    TRIES = 2

    def __init__(self, path: pathlib.Path):
        self.path = path
        self.lock = path.with_suffix(".lock")

    @contextlib.contextmanager
    def state(self):
        import msvcrt
        with open(self.lock, "a+") as handle:
            while True:
                try:
                    msvcrt.locking(handle.fileno(), msvcrt.LK_NBLCK, 1)
                    break
                except OSError:
                    time.sleep(0.1)
            try:
                state = json.loads(self.path.read_text()) if self.path.exists() else {}
                yield state
                self.path.write_text(json.dumps(state, indent=1))
            finally:
                handle.seek(0)
                msvcrt.locking(handle.fileno(), msvcrt.LK_UNLCK, 1)

    def fill(self, units) -> None:
        with self.state() as state:
            state.clear()
            state.update({"waiting": list(units), "headless": [u for u in units if headless_unit(u)], "taken": {}, "done": [], "tries": {}})

    def take(self, label, headless=False):
        """The next unit for a game: for a server with no client the longest that needs no player; for a game with a client the longest that
        needs it, or else the shortest of the others (it helps with the short ones, while the long ones wait for the servers with no client, which
        start later and run them faster; it takes them all if those servers have ended)."""
        with self.state() as state:
            fits = [u for u in state["waiting"] if (u in state["headless"]) == headless]
            if not fits and not headless:
                fits = state["waiting"][::-1]
            if not fits:
                return None, 0
            unit = fits[0]
            state["waiting"].remove(unit)
            state["taken"][unit] = label
            state["tries"][unit] = state["tries"].get(unit, 0) + 1
            return unit, state["tries"][unit]

    def put_back(self, unit) -> bool:
        """Puts the unit back at the front, if it has tries left (False: it was tried TRIES times, its failures stand)."""
        with self.state() as state:
            state["taken"].pop(unit, None)
            if state["tries"].get(unit, 0) >= self.TRIES:
                state["done"].append(unit)
                return False
            state["waiting"].insert(0, unit)
            return True

    def done(self, unit) -> None:
        with self.state() as state:
            state["taken"].pop(unit, None)
            state["done"].append(unit)

    def left(self) -> list:
        """The units no game finished: waiting still, or taken by a game that ended without a word."""
        with self.state() as state:
            return state["waiting"] + list(state["taken"])


# The parts of a suite timed by the clock ("no tick of the work takes more than 10 ms"): beside three other games they failed by a few ticks,
# and alone on a game that had just run flow_test too (as on a game that has run for hours, see TESTING.md), while on a new game they pass. So a
# parallel run leaves them out of their suite (LB_SKIP) and runs them on a game of their own, QUIET_RUNNER: started new while the others run,
# it waits for them to finish and then runs these parts alone (LB_ONLY: see params_test.main), and is shut down afterwards.
QUIET_PARTS = {"params_test": ["run_variant_figures", "run_variant_large", "run_build_stutter", "run_slow_design"]}
QUIET_RUNNER = "t5"


def start_worker(instance, group, argv, label, env=None):
    """A `run_all.py --worker` of the suites `group` on `instance`; its lines are printed as they come, marked with `label`, and kept in
    .itest/run-INSTANCE.log. Gives (label, process, thread, report)."""
    import threading
    report = t.ITEST / f"run-report-{instance}.json"
    report.unlink(missing_ok=True)
    print(f"== [{label}] {', '.join(group) or 'units from the queue'}", flush=True)
    command = [sys.executable, "-u", __file__, "--worker", f"--report={report}"] + group + [a for a in argv if a in ("--stop", "--profile", "--fresh")]
    process = subprocess.Popen(command, env=dict(os.environ, LB_INSTANCE=instance, PYTHONIOENCODING="utf-8", **(env or {})),
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace")

    def relay():
        with open(t.ITEST / f"run-{instance}.log", "a" if label != instance else "w", encoding="utf-8") as log:
            for line in process.stdout:
                log.write(line)
                print(f"[{label}] {line.rstrip()}", flush=True)

    thread = threading.Thread(target=relay, daemon=True)
    thread.start()
    return label, process, thread, report


def collect(workers, total, times=True) -> None:
    """Waits for the workers and adds their reports to `total` (with their suites' times unless not `times`)."""
    for label, process, thread, report in workers:
        process.wait()
        thread.join()
        if not report.exists():
            # (a runner that stopped without its report: its suites count as failed, see .itest/run-INSTANCE.log)
            total["failures"] += 1
            total["total"] += 1
            total["game_up"] = False
            total["failed"].append(f"[{label}] the runner ended without its report (exit code {process.returncode})")
            continue
        part = json.loads(report.read_text())
        for key in ("failures", "total"):
            total[key] += part[key]
        total["game_up"] = total["game_up"] and part["game_up"]
        if times:
            total["timings"].update(part["timings"])
            total["steps"].update(part["steps"])
        total["failed"] += [f"[{label}] {name}" for name in part["failed"]]
        total["warnings"] += [f"[{label}] {name}" for name in part.get("warnings", [])]
        total["again"] += [f"[{label}] {name}" for name in part.get("again", [])]


def run_parallel(suites, count, argv) -> dict:
    """Runs the suites on `count` instances at once, each a worker of its own, and then the QUIET_PARTS of them alone on `t`; adds up the
    reports."""
    quiet = {name: parts for name, parts in QUIET_PARTS.items() if name in suites}
    skip = {"LB_SKIP": ",".join(part for parts in quiet.values() for part in parts)} if quiet else None
    go = t.ITEST / "quiet-go"
    go.unlink(missing_ok=True)
    quiet_worker = None
    if quiet:
        # (the times of these parts are not the suite's: the next plan takes the suite's time without them)
        quiet_worker = start_worker(QUIET_RUNNER, list(quiet), ["--fresh", "--stop"] + argv, QUIET_RUNNER,
                                    {"LB_ONLY": ",".join(part for parts in quiet.values() for part in parts), "LB_WAIT_FILE": str(go),
                                     # (full graphics: with the lean client, which loads pictures as they are first drawn, the large design's
                                     # check failed 4 of 4 times on a new game, old code too; with full graphics it passed 2 of 2)
                                     "LB_CLIENT_LEAN": "0"})
    queue = Queue(t.ITEST / "queue.json")
    units = queue_units(suites)
    queue.fill(units)
    print(f"== {len(units)} units in the queue: {', '.join(units)}", flush=True)
    workers = [start_worker(instance, [], argv, instance, dict(skip or {}, LB_QUEUE=str(queue.path))) for instance in RUNNERS[:count]]
    # (and servers with no client for the steps that need no player, as many as there are such units, up to HEADLESS_RUNNERS)
    spare = sum(1 for unit in units if headless_unit(unit))
    workers += [start_worker(instance, [], argv, instance, {"LB_QUEUE": str(queue.path), "LB_HEADLESS": "1"})
                for instance in HEADLESS_RUNNERS[:spare]]
    total = {"failures": 0, "total": 0, "game_up": True, "timings": {}, "steps": {}, "failed": [], "warnings": [], "again": []}
    collect(workers, total)
    # (units no game got to: every game ended, or one ended half way without putting its unit back)
    for unit in queue.left():
        total["failures"] += 1
        total["total"] += 1
        total["failed"].append(f"{unit} was not run to the end: no game was left to run it")
    go.write_text("go")
    if quiet_worker:
        collect([quiet_worker], total, times=False)
    go.unlink(missing_ok=True)
    return total


# The checks that failed in each of the last full runs (HISTORY_RUNS of them): what a failure of any run is set against, to tell a new one from
# one that comes and goes. Written by every full run, green or not.
HISTORY = t.ITEST / "check_history.json"
HISTORY_RUNS = 10


def check_name(label: str) -> str:
    """A failure's check, without the game it ran on ("[t2] name")."""
    return re.sub(r"^\[[^\]]*\] ", "", label)


def load_history() -> list:
    try:
        return json.loads(HISTORY.read_text(encoding="utf-8")).get("runs", [])
    except (OSError, ValueError):
        return []


def history_note(label: str, runs: list) -> str:
    """Whether a failed check is new (it passed in every full run kept) or one that failed before, and how often."""
    if not runs:
        return "(no full run recorded yet)"
    times = sum(check_name(label) in run["failed"] for run in runs)
    if not times:
        return f"(NEW: passed in all of the last {len(runs)} full runs)"
    return f"(known: failed in {times} of the last {len(runs)} full runs)"


def record_history(runs: list, failed: list) -> None:
    runs = (runs + [{"date": time.strftime("%Y-%m-%d %H:%M"), "failed": sorted({check_name(label) for label in failed})}])[-HISTORY_RUNS:]
    HISTORY.write_text(json.dumps({"runs": runs}, indent=1), encoding="utf-8")


def main() -> int:
    argv = sys.argv[1:]
    if "--list" in argv:
        for name in SUITES:
            covers = [f for f, suites in AFFECTS.items() if name in suites]
            print(f"{name:22} {', '.join(covers) or '(only runs for changes to files not listed in AFFECTS)'}")
        return 0
    note_log_sizes()
    suites = selected_suites(argv)
    if not suites:
        print("Nothing changed since the last green run: no suite needs to run.")
        return 0
    run_mods()
    started = time.time()
    worker = "--worker" in argv
    # (the units the queue would hand out: a suite of steps alone still goes to several games, see queue_units)
    count = min(int(option(argv, "--jobs", len(RUNNERS))), len(RUNNERS), len(suites) if worker else len(queue_units(suites)))
    # The texts: one word for one thing (docs/ui/glossary.md), and the game's own words where we name its things and its interface. Started
    # first and run beside the suites: they need no game, and game_terms_test takes over two minutes.
    # And the unit tests (tests/run_core_tests.py: under a second), so a failing one is seen with every run.
    # (only with every suite, or asked for with --texts: game_terms_test alone made a run of one 21-second part take 7 minutes)
    texts = suites == list(SUITES) or "--texts" in argv
    checkers = [] if worker or not texts else [
        (path.name, subprocess.Popen([sys.executable, str(path)], stdout=subprocess.PIPE,
                                     stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace"))
        for path in (_paths.ROOT / "tests" / "run_core_tests.py", _paths.TOOLS / "tests" / "glossary_test.py",
                     _paths.TOOLS / "tests" / "game_terms_test.py")]
    if worker or count <= 1:
        print(f"== suites: {'from the queue' if os.environ.get('LB_QUEUE') else ', '.join(suites)}", flush=True)
        result = run_here(suites, argv)
    else:
        print(f"== suites on {count} games at once", flush=True)
        result = run_parallel(suites, count, argv)
    if worker:
        pathlib.Path(option(argv, "--report", str(t.ITEST / "run-report.json"))).write_text(json.dumps(result))
        return 1 if result["failures"] else 0
    # (not the times of a run of some parts of a suite, LB_ONLY: they would plan the next full run as if the suite were short)
    if not os.environ.get("LB_ONLY"):
        save_times(result["timings"], result["steps"])
    failures = result["failures"]
    for checker, process in checkers:
        output, _ = process.communicate()
        t.check(f"{checker} passes", process.returncode == 0, output.strip().splitlines()[-5:])
        failures += 0 if process.returncode == 0 else 1
    total = result["total"] + len(checkers)
    elapsed = time.time() - started
    # Only a run of every suite, with no failures, moves the baseline that --changed compares against.
    if suites == list(SUITES) and result["game_up"] and not failures:
        GREEN.write_text(json.dumps(file_hashes()))
    runs = load_history()
    if result["failed"]:
        print("\nFailed, set against the last full runs (.itest/check_history.json):")
        for label in result["failed"]:
            print(f"  {label[:200]}  {history_note(label, runs)}")
    if suites == list(SUITES) and result["game_up"]:
        record_history(runs, result["failed"])
    if result.get("again"):
        print("\nPut back in the queue after the client was dropped, and run again:")
        for label in result["again"]:
            print(f"  {label[:200]}")
    if result["warnings"]:
        # (checks timed by the clock, see integration_test.timed_check: not failures, but worth a comparison with the old code)
        print("\nWarnings (timed by the clock; run the part alone on a new game for the old and the new code before taking one for a slowdown):")
        for label in result["warnings"]:
            print(f"  {label[:200]}")
    warned = f", {len(result['warnings'])} timing warnings" if result["warnings"] else ""
    print(f"\nAll suites: {total - failures} passed, {failures} failed{warned}, in {elapsed:.0f} s")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
