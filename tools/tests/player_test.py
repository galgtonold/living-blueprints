"""Placement tracking test with a real joined player.

Starts the headless server (RCON) and a windowed client that joins it, then drives
the player over RCON: give the blueprint, place it with build_from_cursor, and check
that the mod tracked the placement as an instance.

Only the server and client started here are stopped; the user's own game is not touched.

Usage: python tools/tests/player_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import os
import pathlib
import contextlib
import subprocess
import sys
import time
import integration_test as t  # noqa: E402

ITEST = t.ITEST
CLIENT_CONFIG = ITEST / f"config-client{t.SUFFIX}.ini"
CLIENT_PID = ITEST / f"gui{t.SUFFIX}.pid"
ANCHOR = (24.0, 24.0)


def stop_old_clients() -> None:
    """Ends every test client still running, not only the one in the pid file: a second client left connected
    to the same server is a second player, with a second character."""
    script = ("Get-CimInstance Win32_Process -Filter \"Name='factorio.exe'\" | "
              "Where-Object { $_.CommandLine -like '*" + CLIENT_CONFIG.name + "*' } | "
              "ForEach-Object { Stop-Process -Id $_.ProcessId -Force }")
    subprocess.run(["powershell", "-NoProfile", "-Command", script], capture_output=True)
    CLIENT_PID.unlink(missing_ok=True)
    time.sleep(2)


STANDALONE = pathlib.Path("C:/Users/Philipp/factorio-standalone/bin/x64/factorio.exe")


@contextlib.contextmanager
def joined_game():
    """A server of this instance with the test client joined, for a suite: gives its Game; the connection, the server and the client are closed
    afterwards (run_all.py keeps its shared ones: it makes these steps do nothing)."""
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        start_client()
        wait_for_player(game)
        yield game
    finally:
        rcon.close()
        t.stop_server()
        stop_client()


def back_to_game_view(game, seconds=20) -> bool:
    """Brings the player back to the game view, by way of the remote view at zoom 1 (a client left on the map at zoom 1 stays there when only the
    zoom is set), then to the character. Whether the game view was reached."""
    view = lambda: game.run("local p = game.players[1] rcon.print(tostring(p and p.connected and p.render_mode == defines.render_mode.game))").strip()
    if view() == "true":
        return True
    game.run("local p = game.players[1] if p and p.connected then p.set_controller{type = defines.controllers.remote, position = p.position} "
             "p.zoom = 1 end")
    reached = t.wait_until(lambda: view() == "true", seconds)
    game.run("local p = game.players[1] if p and p.connected and p.character then "
             "p.set_controller{type = defines.controllers.character, character = p.character} p.zoom = 1 end")
    return reached and t.wait_until(lambda: view() == "true", seconds)


def run_steps(game, steps) -> None:
    """Runs the steps of a suite made of steps (each builds what it needs: they run in any order and any game), timing each. Only those named:
    on the command line (`flow_test.py loop fuel`), or in LB_STEPS (run_all hands out a suite's steps to its games, see run_all.queue_units)."""
    names = {step.__name__ for step in steps}
    wanted = [a for a in sys.argv[1:] if a in names] + [n for n in os.environ.get("LB_STEPS", "").split(",") if n]
    unknown = [n for n in wanted if n not in names]
    if unknown:
        raise RuntimeError(f"no such step: {', '.join(unknown)}")
    for step in steps:
        if not wanted or step.__name__ in wanted:
            began = time.time()
            step(game)
            t.STEP_TIMES[step.__name__] = round(time.time() - began, 1)
            print(f"== step {step.__name__}: {t.STEP_TIMES[step.__name__]:.1f} s", flush=True)


def stop_client() -> None:
    """Closes the test client this instance started, if it runs (run_all.py makes this do nothing while its shared client runs the suites)."""
    if CLIENT_PID.exists():
        subprocess.run(["taskkill", "/PID", CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
        CLIENT_PID.unlink(missing_ok=True)


# The graphics of a lean test client (LB_CLIENT_LEAN=1, set by run_all): with the game's defaults (very high: the high resolution sprites, all
# video memory, 32 loading threads) a client took 7 to 8 GB while it loaded and kept 5 GB, and four runners started at once used up the 64 GB
# of the computer (none of them got to the end of loading). The suites read the interface through the mod, not the pictures, so sprites of
# normal resolution, loaded when first drawn, do. (In the file given with --config: the game reads its settings from there.)
# The sprite atlas kept on disk, effects nobody looks at switched off, and no sound (--disable-audio, see start_client): a client joined in
# 22 s with 3.4 GB at most, against 32 s and 4.8 GB (.itest/client_cost.py, each started alone, Dec 2026); its first start, building the
# cache, took no longer than one without it.
LEAN_GRAPHICS = """
[graphics]
graphics-quality=medium
video-memory-usage=low
texture-streaming=true
max-threads=8
cache-sprite-atlas=true
high-quality-animations=false
show-smoke=false
show-clouds=false
show-decoratives=false
show-particles=false
show-item-shadows=false
show-inserter-shadows=false
show-animated-water=false
show-tree-distortion=false
"""


def start_client() -> None:
    import os
    lean = os.environ.get("LB_CLIENT_LEAN") == "1"
    t.instance_config("config-client", "client-data", LEAN_GRAPHICS if lean else "")
    stop_old_clients()
    import shutil
    # Pictures from earlier runs are not needed again; clearing them keeps the folder from growing.
    shutil.rmtree(t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "lb-probe", ignore_errors=True)
    # The standalone copy (factorio.com), when there is one: a client of the Steam build shares the Steam account with the player's own game, and
    # starting one disconnected the other (the play game while tests ran). LB_CLIENT_STEAM=1 uses the Steam build all the same.
    use_steam = os.environ.get("LB_CLIENT_STEAM") == "1" or not STANDALONE.exists()
    env = dict(os.environ, SteamAppId="427520", SteamGameId="427520") if use_steam else dict(os.environ)
    client = subprocess.Popen([str(t.FACTORIO if use_steam else STANDALONE), "--config", str(CLIENT_CONFIG), "--mp-connect",
                               f"127.0.0.1:{t.GAME_PORT}", "--mod-directory", str(t.MODS)]
                              # (a window of a set size, for pictures that look the same every time: tools/media/showcase.py)
                              + (["--window-size", os.environ["LB_WINDOW_SIZE"]] if os.environ.get("LB_WINDOW_SIZE") else [])
                              + (["--disable-audio"] if lean else [])
                              # With no monitor attached (the PC used remotely), DirectX finds no output and the window never opens
                              # ("Failed to enumerate adapter output"); OpenGL draws all the same.
                              + (["--force-opengl"] if os.environ.get("LB_CLIENT_OPENGL") == "1" else []), env=env)
    CLIENT_PID.write_text(str(client.pid))


def wait_for_player(game: "t.Game") -> None:
    for _ in range(90):
        text = game.rcon.command('/c rcon.print(#game.connected_players)').strip()
        if text == "1":
            time.sleep(5)  # let the joined player finish loading before the first action
            game.rcon.command('/c for _, p in pairs(game.connected_players) do pcall(p.exit_cutscene, p) end')
            return
        time.sleep(2)
    raise RuntimeError("no player joined the server")


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        start_client()
        wait_for_player(game)
        t.check("a real player joined the server", True)

        character = game.call("ensure_character")
        t.check("joined player has a character to build with", character.get("character") is True, character)
        game.run("game.players[1].teleport({x=20, y=20})")
        game.call("clear_area", 0, 0, 40, 40)
        game.call("place", "transport-belt", 4.5, 4.5, 0)
        game.call("place", "inserter", 6.5, 6.5, 4)
        game.call("place", "assembling-machine-1", 9.5, 6.5, 0, "iron-gear-wheel")
        game.call("clear_area", 20, 20, 40, 40)
        captured = game.call("capture", "pcell", 4, 4, 12, 12)
        t.check("captured the test cell", captured.get("elements") == 3, captured)

        game.call("clear_area", 20, 20, 40, 40)
        given = game.call("give", "pcell")
        t.check("blueprint is on the player's cursor", given.get("cursor") == "blueprint", given)

        # build_from_cursor returns no result, so success is judged from the world and the tracker below.
        game.call("place_from_cursor", ANCHOR[0], ANCHOR[1], 0)

        # Waits for the tracker to pick the placement up, instead of a fixed pause.
        t.wait_until(lambda: [i for i in game.call("instances") if i["definition"] == "pcell"])
        debug = game.call("debug_placement", 20, 20, 40, 40)
        listed = game.call("instances")
        matching = [i for i in listed if i["definition"] == "pcell"]

        # Factorio re-centres a placed blueprint, so the expected anchor comes from the ghosts themselves:
        # the element e1 is at local (0.5, 0.5), so the anchor is its ghost position minus that.
        ghosts = [e for e in debug["entities"] if e.get("tags")]
        e1 = [g for g in ghosts if g["tags"]["lb_el"] == "e1"]
        expected = {"x": e1[0]["x"] - 0.5, "y": e1[0]["y"] - 0.5} if e1 else None
        t.check("placement by the player is tracked as one instance",
                len(matching) == 1 and expected is not None
                and abs(matching[0]["anchor"]["x"] - expected["x"]) < 0.01
                and abs(matching[0]["anchor"]["y"] - expected["y"]) < 0.01, listed)

        entities = game.call("entities", 20, 20, 40, 40)
        t.check("the cell appeared in the world (built or ghost)", len(entities) >= 3, entities)

        # Lab with the real player: add an inserter inside the tiled area, commit, and expect the
        # placed instance to receive it. The player stands at the centre of the tiled area,
        # so the inserter goes within build reach of that point.
        opened = game.call("lab_open_player", "pcell")
        t.check("real player opens the definition in the lab", opened.get("ok") is True, opened)
        zoom = game.call("zoom_player")
        t.check("the lab view frames the design: close enough to work in, never closer than 1.2",
                0.4 <= zoom.get("zoom", 0) <= 1.2, zoom)
        edges = game.call("lab_edge_count")
        t.check("the editing area is outlined for the real player", edges.get("edges") == 1, edges)
        built = game.call("lab_build_from_cursor", "pcell", "inserter", 8.5, 3.5, 4)
        t.check("real player builds from the cursor inside the lab slot", built.get("placed") is True, built)
        committed = game.call("lab_commit_player")
        t.check("lab commit with the real player succeeds", "error" not in committed, committed)
        edges = game.call("lab_edge_count")
        t.check("the outline is removed once the edit is saved", edges.get("edges") == 0, edges)
        back = game.call("controller_player")
        t.check("after saving the player has one character, and it is theirs",
                back.get("characters") == 1 and back.get("has_character") and back.get("controller") == 1, back)
        instance = [i for i in game.call("instances") if i["definition"] == "pcell"][0]
        t.check("placed instance has no conflicts after the commit", instance["conflicts"] == 0, instance)
        # The lab inserter at local (8.5, 3.5) lands at the anchor plus that offset: (29.5, 25.5).
        world_now = game.call("entities", 28, 24, 32, 28)
        received = [e for e in world_now if e["name"] == "inserter"]
        t.check("placed instance received the new inserter in the world",
                len(received) == 1, world_now)

        # Camera mode: looking around from a remote view, then Save and Cancel. Both must put
        # the player back on the character and close the editing area.
        opened = game.call("lab_open_player", "pcell")
        t.check("real player reopens the definition", opened.get("ok") is True, opened)
        game.call("remote_view_player", 100, 100)
        view = game.call("controller_player")
        t.check("camera mode is active before saving", view.get("controller") != 1, view)
        committed = game.call("lab_commit_player")
        t.check("save from camera mode succeeds", "error" not in committed, committed)
        back = game.call("controller_player")
        t.check("save from camera mode returns the player to the character", back.get("controller") == 1, back)
        edges = game.call("lab_edge_count")
        t.check("save from camera mode closes the editing area", edges.get("edges") == 0, edges)

        opened = game.call("lab_open_player", "pcell")
        t.check("real player reopens the definition for cancel", opened.get("ok") is True, opened)
        game.call("remote_view_player", 100, 100)
        cancelled = game.call("discard_player")
        t.check("cancel from camera mode succeeds", cancelled.get("ok") is True, cancelled)
        back = game.call("controller_player")
        t.check("cancel from camera mode returns the player to the character", back.get("controller") == 1, back)
        edges = game.call("lab_edge_count")
        t.check("cancel from camera mode closes the editing area", edges.get("edges") == 0, edges)
        t.check("after cancelling there is still one character and it is the player's",
                back.get("characters") == 1 and back.get("has_character"), back)
    finally:
        rcon.close()
        t.stop_server()
        stop_client()

    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
