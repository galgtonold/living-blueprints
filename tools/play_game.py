"""A Space Age game to play and test by hand over a long time, always in the same save.

No enemies, every resource at its largest (frequency, size and richness 6), a big starting area. The world is made once, in `.itest/play/play.zip`; every
later start loads that same file, so what was built stays while the mod is changed and rebuilt (the mod's own migrations run on load, as for a
player updating it). It is its own instance (`g`: own ports, config and client folder), so the sample game (Pi, instance q) and the tests are untouched.

Usage: python tools/play_game.py            start the server on the save (made on the first run) and a windowed client that joins it
       python tools/play_game.py --save     save the game now
       python tools/play_game.py --stop     save, then stop the server and the client
       python tools/play_game.py --new      start again from a fresh world (the old save is kept as play-old.zip)
       python tools/play_game.py --megabase play the megabase instead (Klonan's 4k trains Megagrid with 26 blueprints and 715 placements
                                            set up by tools/tests/megabase.py; base and Elevated Rails, no Space Age). Its own save,
                                            .itest/play/megabase.zip (a copy of the set-up save on the first start), kept like the play save.
       python tools/play_game.py --bob      a Space Age game with Bob's Adjustable Inserters (and its library), its research done, to try the
                                            inserters' own pickup and drop spots: its own save, .itest/play/bob.zip, and mods folder,
                                            .itest/mods-bob-play (made from the zips in .itest/mod-downloads/bobangel).
                                            --stop and --save act on whichever is running.

After `python tools/build.py`, do `--stop` and start again to play with the new mod.
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import os
import pathlib
import shutil
import subprocess
import sys
import time

os.environ["LB_INSTANCE"] = "g"
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

FOLDER = t.ITEST / "play"
PLAY_SAVE = FOLDER / "play.zip"
RUNNING = FOLDER / "running.txt"  # which save the running game is: the play save or the megabase
MEGABASE_SAVE = FOLDER / "megabase.zip"
MEGABASE_SET_UP = t.ITEST / "data-m" / "saves" / "lb-megabase-715-placements.zip"
MEGABASE_MODS = t.ITEST / "mods-mega-play"
BOB_SAVE = FOLDER / "bob.zip"
BOB_MODS = t.ITEST / "mods-bob-play"
BOB_ZIPS = t.ITEST / "mod-downloads" / "bobangel"


def use_megabase() -> None:
    """The megabase in place of the play save: its save and its mods (base, Elevated Rails, this mod)."""
    global PLAY_SAVE
    PLAY_SAVE = MEGABASE_SAVE
    t.MODS = MEGABASE_MODS


def use_bob() -> None:
    """The Bob's game in place of the play save: Space Age, Bob's Adjustable Inserters and its library, this mod."""
    global PLAY_SAVE
    PLAY_SAVE = BOB_SAVE
    t.MODS = BOB_MODS
    if (BOB_MODS / "mod-list.json").exists():
        return
    BOB_MODS.mkdir(parents=True, exist_ok=True)
    root = pathlib.Path(__file__).resolve().parent.parent
    # (this mod by its bare name: a folder with a version in its name has to match info.json's)
    subprocess.run(["cmd", "/c", "mklink", "/J", str(BOB_MODS / "living-blueprints"), str(root)], check=True, capture_output=True)
    for pattern in ("bobinserters_*.zip", "boblibrary_*.zip"):
        source = sorted(BOB_ZIPS.glob(pattern))[-1]
        os.link(source, BOB_MODS / source.name)
    enabled = {"base": True, "elevated-rails": True, "quality": True, "recycler": True, "space-age": True, "boblibrary": True,
               "bobinserters": True, "living-blueprints": True}
    (BOB_MODS / "mod-list.json").write_text(json.dumps({"mods": [{"name": k, "enabled": v} for k, v in enabled.items()]}, indent=1))


SETTINGS = FOLDER / "map-gen-settings.json"
MAX = {"frequency": 6, "size": 6, "richness": 6}
NONE = {"frequency": 0, "size": 0, "richness": 0}

MAP_GEN = {
    "starting_area": 6,
    "peaceful_mode": True,
    "autoplace_controls": {
        "iron-ore": dict(MAX), "copper-ore": dict(MAX), "coal": dict(MAX), "stone": dict(MAX),
        "uranium-ore": dict(MAX), "crude-oil": dict(MAX),
        "enemy-base": dict(NONE),
    },
    "seed": 20261111,
}


def make_world() -> None:
    t.instance_config("config", "data")
    FOLDER.mkdir(parents=True, exist_ok=True)
    SETTINGS.write_text(json.dumps(MAP_GEN, indent=2), encoding="utf-8")
    made = subprocess.run([str(t.FACTORIO), "--config", str(t.CONFIG), "--create", str(PLAY_SAVE), "--mod-directory", str(t.MODS),
                    "--map-gen-settings", str(SETTINGS)], capture_output=True, text=True)
    if not PLAY_SAVE.exists():
        raise RuntimeError("the world could not be made: " + made.stdout[-600:] + made.stderr[-600:])


def server_running() -> bool:
    return t.PID_FILE.exists() and subprocess.run(["tasklist", "/FI", f"PID eq {t.PID_FILE.read_text().strip()}"],
                                                    capture_output=True, text=True).stdout.find(t.PID_FILE.read_text().strip()) >= 0


def connect():
    rcon = t.Rcon("127.0.0.1", t.RCON_PORT, t.RCON_PASSWORD, timeout=30)
    rcon.sock.settimeout(180)
    return rcon


def start_server() -> "t.Rcon":
    t.instance_config("config", "data")
    example = t.FACTORIO.parent.parent.parent / "data" / "server-settings.example.json"
    settings = json.loads(example.read_text(encoding="utf-8"))
    settings.update({"name": "living-blueprints-play", "visibility": {"public": False, "lan": False},
                     "require_user_verification": False, "autosave_interval": 5, "autosave_only_on_server": True})
    t.SERVER_SETTINGS.write_text(json.dumps(settings, indent=2), encoding="utf-8")
    process = subprocess.Popen([
        str(t.FACTORIO), "--config", str(t.CONFIG), "--start-server", str(PLAY_SAVE), "--server-settings", str(t.SERVER_SETTINGS),
        "--mod-directory", str(t.MODS), "--rcon-port", str(t.RCON_PORT), "--rcon-password", t.RCON_PASSWORD, "--port", str(t.GAME_PORT),
    ], stdout=open(t.ITEST / f"server{t.SUFFIX}.out", "w"), stderr=subprocess.STDOUT)
    t.PID_FILE.write_text(str(process.pid))
    for _ in range(600):  # (the megabase takes minutes to load)
        try:
            rcon = connect()
            if rcon.command('/c rcon.print("ready")').strip() == "ready":
                return rcon
            rcon.close()
        except (ConnectionError, OSError):
            pass
        time.sleep(1)
    raise RuntimeError("the server did not start")


def save(rcon) -> bool:
    """Saves the running game over the play save and waits until the file is written (a Space Age save takes several seconds: stopping the server
    three seconds after asking killed it in the middle of saving, and the play save stayed an hour old). True when the file was written."""
    before = PLAY_SAVE.stat().st_mtime if PLAY_SAVE.exists() else 0
    rcon.command("/c game.server_save()")
    for _ in range(1200):  # (the megabase's save takes a while)
        time.sleep(0.5)
        if PLAY_SAVE.exists() and PLAY_SAVE.stat().st_mtime > before:
            # (written: the size settles once the game has finished with it)
            size = -1
            while PLAY_SAVE.stat().st_size != size:
                size = PLAY_SAVE.stat().st_size
                time.sleep(1)
            return True
    print("(the play save was not written in ten minutes)")
    return False


def stop() -> None:
    if t.PID_FILE.exists():
        try:
            rcon = connect()
            saved = save(rcon)
            rcon.close()
        except (ConnectionError, OSError):
            print("(the server could not be asked to save: it is stopped as it is)")
            saved = False
        if not saved:
            # (never stopped unsaved: the play is in it)
            print("Not stopped: the game could not be saved. Save it from the game, then run --stop again.")
            return
        t.stop_server()
    pt.stop_old_clients()
    print(f"Saved and stopped. The save is {PLAY_SAVE}")


def main() -> int:
    if "--megabase" in sys.argv or (not {"--new"} & set(sys.argv) and RUNNING.exists() and RUNNING.read_text().strip() == "megabase"
                                    and {"--stop", "--save"} & set(sys.argv)):
        use_megabase()
    running_bob = RUNNING.exists() and RUNNING.read_text().strip() == "bob"
    if "--bob" in sys.argv or (not {"--new"} & set(sys.argv) and running_bob and {"--stop", "--save"} & set(sys.argv)):
        use_bob()
    if "--stop" in sys.argv:
        stop()
        return 0
    if "--save" in sys.argv:
        rcon = connect()
        print("Saved." if save(rcon) else "Not saved.")
        rcon.close()
        return 0
    if "--new" in sys.argv and PLAY_SAVE.exists():
        stop()
        shutil.move(str(PLAY_SAVE), str(FOLDER / "play-old.zip"))
    if t.PID_FILE.exists() and server_running():
        print("The play game is already running (python tools/play_game.py --stop to stop it).")
        return 0
    if PLAY_SAVE == MEGABASE_SAVE and not PLAY_SAVE.exists():
        shutil.copyfile(MEGABASE_SET_UP, PLAY_SAVE)
    made = not PLAY_SAVE.exists()
    if made:
        print("Making the world ...")
        make_world()
    FOLDER.mkdir(parents=True, exist_ok=True)
    RUNNING.write_text("megabase" if PLAY_SAVE == MEGABASE_SAVE else "bob" if PLAY_SAVE == BOB_SAVE else "play")
    rcon = start_server()
    # No enemies at all: no expansion, no attacks, whatever the map made.
    rcon.command("/c game.map_settings.enemy_expansion.enabled = false game.map_settings.enemy_evolution.enabled = false")
    if made:
        rcon.command('/c if remote.interfaces.freeplay then remote.call("freeplay", "set_skip_intro", true) '
                     'remote.call("freeplay", "set_disable_crashsite", true) end')
        if PLAY_SAVE == BOB_SAVE:
            # (Bob's research of the inserters done, so their spots can be set from the start)
            rcon.command("/c for name, tech in pairs(game.forces.player.technologies) do "
                         "if name:find('inserter', 1, true) then tech.researched = true end end")
    pt.start_client()
    pt.wait_for_player(rcon and t.Game(rcon))
    rcon.command("/c for _, p in pairs(game.connected_players) do p.admin = true end")
    if made:
        save(rcon)
    rcon.close()
    print(("Made and started" if made else "Loaded") + f" the play game. Save: {PLAY_SAVE}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
