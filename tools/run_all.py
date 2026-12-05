"""Runs every player-level test in one session: one headless server and one joined client.

Starting the server and the windowed client costs most of the time in each test, so the
suites run back to back against the same game instead of restarting it for each one. Each
test module is unchanged; the runner only stands in for its server, client and shutdown calls.
The core unit tests run separately (tests/run_core_tests.py), since they need no game.

Usage: python tools/run_all.py                  every suite (do this once before handing over)
       python tools/run_all.py ux_test gui_test  only these suites, while iterating
       python tools/run_all.py --changed          only the suites that cover the files changed since
                                                  the last fully green run (all of them for a file
                                                  with no entry in AFFECTS)
       python tools/run_all.py --list             the suites and what covers what
       add --profile to print each suite's slowest stretches between checks (always kept in .itest/steps.json)
       add --stop to shut the game down afterwards
"""
import hashlib
import importlib
import json
import os
import pathlib
import subprocess
import sys
import time

# The tests run in an instance of their own (other ports, folders and pid files), so a sample game being played goes on.
os.environ.setdefault("LB_INSTANCE", "t")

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
    "empty_child_test",
    "subpart_test",
    "foundation_test",
    "editor_test",
    "roundtrip_test",
    "exchange_test",
    "sharing_test",
    "wire_state_test",
    "params_test",
    "flow_test",
    "fluid_test",
    "fixture_test",
    "belt_limit_test",
    "silo_test",
    "quality_test",
    "wire_lane_test",
    "underground_supply_test",
]


# The suites that mostly wait for the figures of the editing area, run with the game at FIGURE_SPEED (see run_suites).
FIGURE_SUITES = {"flow_test", "fluid_test", "fixture_test", "belt_limit_test", "silo_test", "quality_test", "wire_lane_test",
                 "underground_supply_test"}
FIGURE_SPEED = 16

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
    "runtime/rates.lua": ["editor_test", "silo_test", "belt_limit_test"],
    "runtime/item_key.lua": ["quality_test", "flow_test", "silo_test", "belt_limit_test", "gui_test"],
    "runtime/flow_graph.lua": ["flow_test", "fluid_test", "fixture_test", "belt_limit_test", "silo_test", "quality_test"],
    "core/flow.lua": ["flow_test"],
    "runtime/lab_flow.lua": ["flow_test", "fluid_test", "fixture_test", "belt_limit_test", "silo_test", "quality_test"],
    "core/flow_cause.lua": ["flow_test", "fluid_test", "fixture_test", "belt_limit_test", "silo_test", "quality_test", "params_test"],
    "runtime/flow_explain.lua": ["flow_test", "fluid_test", "fixture_test", "belt_limit_test", "silo_test", "quality_test", "params_test"],
    "runtime/root_cause.lua": ["fixture_test", "fluid_test", "flow_test"],
    "runtime/gui_dashboard.lua": ["fluid_test", "editor_test"],
    "locale/en/locale.cfg": ["gui_test", "ux_test"],
    "runtime/map.lua": ["ux_test", "gui_test", "player_test"],
    "runtime/map_actions.lua": ["ux_test", "gui_test"],
    "runtime/alerts.lua": ["gui_test", "ux_test"],
    "runtime/lab.lua": ["ux_test", "nested_player_test", "hand_ghost_test", "dropped_items_test",
                        "empty_design_test",
    "empty_child_test", "reach_test", "editor_test"],
    "runtime/world.lua": ["foundation_test", "sync_test", "ux_test", "roundtrip_test"],
    "runtime/library.lua": ["roundtrip_test", "ux_test", "gui_test", "exchange_test"],
    "runtime/exchange.lua": ["roundtrip_test", "exchange_test", "sharing_test", "params_test", "editor_test"],
    "core/fingerprint.lua": ["exchange_test"],
    "runtime/sharing.lua": ["sharing_test", "exchange_test", "ux_test", "gui_test"],
    "core/expand.lua": ["roundtrip_test", "sync_test", "params_test"],
    "core/params.lua": ["params_test"],
    "runtime/parametrize.lua": ["params_test"],
    "runtime/adopt.lua": ["ux_test", "nested_player_test", "player_test", "dropped_items_test"],
    "runtime/supply.lua": ["underground_supply_test", "fixture_test", "flow_test"],
    "runtime/wire.lua": ["underground_supply_test", "wire_lane_test", "fixture_test"],
    "runtime/sync.lua": ["sync_test", "ux_test", "resave_test", "nested_player_test", "subpart_test", "foundation_test"],
}
MOD_FILES = ["control.lua", "data.lua", "data-final-fixes.lua", "settings.lua", "info.json", "locale/en/locale.cfg"]


def source_files():
    paths = [ROOT / name for name in MOD_FILES]
    paths += sorted((ROOT / "runtime").glob("*.lua")) + sorted((ROOT / "core").glob("*.lua"))
    return paths


def file_hashes() -> dict:
    return {path.relative_to(ROOT).as_posix(): hashlib.sha256(path.read_bytes()).hexdigest() for path in source_files()}


def affects_key(name: str) -> str:
    """The AFFECTS entry for a file: the parts of a split module (runtime/gui_tabs.lua) count as the module."""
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


def fingerprint() -> str:
    """The mod's code and the test probe. A game started from other code is restarted, since the
    running game does not pick up changed mod files (game.reload_script does not)."""
    digest = hashlib.sha256()
    paths = [ROOT / name for name in MOD_FILES]
    paths += sorted((ROOT / "runtime").glob("*.lua")) + sorted((ROOT / "core").glob("*.lua"))
    paths.append(t.MODS / "lb-screenshot-probe_0.1.0" / "control.lua")
    for path in paths:
        digest.update(path.read_bytes())
    return digest.hexdigest()


def running_game():
    """The kept server and client, if they still run from the same code and a player is joined."""
    if not KEEP.exists() or json.loads(KEEP.read_text())["fingerprint"] != fingerprint():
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


def run_suites(game, client_pid: str, suites, profile=False) -> int:
    failures = 0
    # (the times of the suites not run now are kept: a run of a few suites does not lose the others')
    timings = json.loads(TIMINGS.read_text()) if TIMINGS.exists() else {}
    steps = json.loads(STEPS.read_text()) if STEPS.exists() else {}
    for name in suites:
        # Some suites delete the client's pid file when they finish; the next one still reads it.
        pt.CLIENT_PID.write_text(client_pid)
        game.call("reset_all")
        before = len(t.RESULTS)
        began = time.time()
        # (the suites that wait for figures: they are worked out a slice a tick, so a faster game has them sooner; these suites click through
        # the mod's interface, not with the mouse, so nothing waits on the client's own timing)
        game.run("game.speed = %d" % (FIGURE_SPEED if name in FIGURE_SUITES else 1))
        try:
            importlib.import_module(name).main()
        except Exception as error:  # a suite that raises counts as failed; the others still run
            t.check(f"{name} ran to the end ({error})", False)
        results = t.RESULTS[before:]
        failed = [label for label, ok, _ in results if not ok]
        failures += len(failed)
        game.run("game.speed = 1")
        timings[name] = round(time.time() - began, 1)
        print(f"== {name}: {len(results) - len(failed)} passed, {len(failed)} failed, {timings[name]:.1f} s",
              flush=True)
        steps[name] = slowest_steps(name, began, before)
        if profile:
            for seconds, label in steps[name]:
                print(f"     {seconds:6.1f} s  up to: {label[:110]}", flush=True)
    TIMINGS.write_text(json.dumps(timings, indent=1))
    STEPS.write_text(json.dumps(steps, indent=1))
    return failures


def selected_suites(argv):
    names = [a for a in argv if not a.startswith("--")]
    unknown = [n for n in names if n not in SUITES]
    if unknown:
        raise SystemExit(f"unknown suite(s): {', '.join(unknown)}; choose from {', '.join(SUITES)}")
    if names:
        return [n for n in SUITES if n in names]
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


def main() -> int:
    if "--list" in sys.argv:
        for name in SUITES:
            covers = [f for f, suites in AFFECTS.items() if name in suites]
            print(f"{name:22} {', '.join(covers) or '(only runs for changes to files not listed in AFFECTS)'}")
        return 0
    note_log_sizes()
    suites = selected_suites(sys.argv[1:])
    if not suites:
        print("Nothing changed since the last green run: no suite needs to run.")
        return 0
    print(f"== suites: {', '.join(suites)}", flush=True)
    started = time.time()
    real_stop_server = t.stop_server
    client_pid = None
    failures = 0
    game_up = False
    # (the code the game runs: taken before it starts, and kept as that, so that code changed while the suites run is not
    # taken for loaded - the next run then reused a game with the old code)
    loaded = fingerprint()
    try:
        kept = running_game()
        if kept:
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
            pt.start_client()
            pt.wait_for_player(game)
            rcon.close()
            print(f"== start: server and client joined in {time.time() - started:.1f} s", flush=True)
        client_pid = pt.CLIENT_PID.read_text().strip()
        game_up = True

        # The suites ask for a server and a client as usual. These return the shared ones, and do not close them,
        # so a suite cannot close the game between suites.
        t.start_server = connect
        t.stop_server = lambda: None
        pt.start_client = lambda: None
        pt.stop_client = lambda: None
        pt.wait_for_player = lambda _game: None
        shared = t.Game(connect())
        # (each failed check says how the player's view stood, see integration_test.check)
        t.ON_FAILURE = lambda: {k: v for k, v in shared.view_state().items() if v not in (None, False, [], {})}
        failures = run_suites(shared, client_pid, suites, profile="--profile" in sys.argv)
    finally:
        # The game stays up for the next run, so a run without mod changes skips the start-up.
        # Pass --stop to shut it down.
        if "--stop" in sys.argv or not game_up:
            if client_pid:
                subprocess.run(["taskkill", "/PID", client_pid, "/F"], capture_output=True)
            real_stop_server()
            KEEP.unlink(missing_ok=True)
        elif client_pid:
            KEEP.write_text(json.dumps({"fingerprint": loaded}))

    # The client joined the server like a second machine of a multiplayer game: neither log may speak of a desync.
    if game_up:
        found = desync_lines()
        t.check("neither the server nor the client reports a desync", not found, found[:3])
        failures += 0 if not found else 1
    # The texts: one word for one thing (docs/ui/glossary.md), and the game's own words where we name its things and its interface.
    for checker in ("glossary_test.py", "game_terms_test.py"):
        result = subprocess.run([sys.executable, str(pathlib.Path(__file__).with_name(checker))], capture_output=True, text=True)
        t.check(f"the texts pass {checker}", result.returncode == 0, result.stdout.strip().splitlines()[-5:])
        failures += 0 if result.returncode == 0 else 1
    total = len(t.RESULTS)
    elapsed = time.time() - started
    # Only a run of every suite, with no failures, moves the baseline that --changed compares against.
    if suites == list(SUITES) and game_up and not failures:
        GREEN.write_text(json.dumps(file_hashes()))
    print(f"\nAll suites: {total - failures} passed, {failures} failed, in {elapsed:.0f} s")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
