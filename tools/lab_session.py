"""A test game that stays up between runs of the flow tools (calibration, validation, probes), so each run does not pay the minute or more it takes
to create a world, start the server and join a client.

`open_game()` attaches to the game of instance `t` when it is running with the same mod code as now, otherwise starts it. Nothing here stops it
afterwards; `python tools/lab_session.py stop` does. Only instance `t` is ever used, never the sample game.
"""
import hashlib
import json
import os
import pathlib
import subprocess
import sys
import time

os.environ.setdefault("LB_INSTANCE", "t")
# (the Pyanodon instance runs without a client, and so does a tool that needs no player, LB_HEADLESS=1: a client simulates every tick a second
# time, and one too slow for a fast game is sent away by the server)
WITH_CLIENT = os.environ.get("LB_INSTANCE", "t") != "p" and os.environ.get("LB_HEADLESS") != "1"
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402
from rcon import Rcon  # noqa: E402

SESSION = t.ITEST / f"flow-session{t.SUFFIX}.json"
MOD_DIRS = ["core", "runtime", "locale"]


def mod_hash() -> str:
    """What the running game would have loaded: every file of the mod itself (not tools, tests or docs)."""
    digest = hashlib.sha1()
    files = [p for name in MOD_DIRS if (t.ROOT / name).exists() for p in sorted((t.ROOT / name).rglob("*")) if p.is_file()]
    files += [p for p in sorted(t.ROOT.glob("*.lua")) + sorted(t.ROOT.glob("*.json")) if p.is_file()]
    for path in files:
        digest.update(str(path.relative_to(t.ROOT)).encode())
        digest.update(path.read_bytes())
    return digest.hexdigest()


def _alive(pid_file: pathlib.Path) -> bool:
    if not pid_file.exists():
        return False
    out = subprocess.run(["tasklist", "/FI", f"PID eq {pid_file.read_text().strip()}"], capture_output=True, text=True).stdout
    return "factorio" in out.lower()


def _attach():
    if not SESSION.exists() or json.loads(SESSION.read_text()).get("mod") != mod_hash() \
            or json.loads(SESSION.read_text()).get("client", True) != WITH_CLIENT:
        return None
    if not (_alive(t.PID_FILE) and (not WITH_CLIENT or _alive(pt.CLIENT_PID))):
        return None
    try:
        rcon = Rcon("127.0.0.1", t.RCON_PORT, t.RCON_PASSWORD, timeout=5)
        if WITH_CLIENT and rcon.command('/c rcon.print(#game.connected_players)').strip() != "1":
            rcon.close()
            return None
        rcon.sock.settimeout(180)
        return rcon
    except (ConnectionError, OSError):
        return None


def open_game():
    """The Game of the running test world (reused), or of a new one."""
    rcon = _attach()
    if rcon is not None:
        game = t.Game(rcon)
        game.run("game.speed = 1")
        return game
    shutdown()
    rcon = t.start_server()
    game = t.Game(rcon)
    if WITH_CLIENT:
        pt.start_client()
        pt.wait_for_player(game)
    SESSION.write_text(json.dumps({"mod": mod_hash(), "started": time.time(), "client": WITH_CLIENT}))
    return game


def release(game) -> None:
    """Leaves the game running; only the connection is closed."""
    try:
        game.rcon.close()
    except OSError:
        pass


def shutdown() -> None:
    t.stop_server()
    if pt.CLIENT_PID.exists():
        subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
        pt.CLIENT_PID.unlink()
    SESSION.unlink(missing_ok=True)


if __name__ == "__main__":
    if sys.argv[1:] == ["stop"]:
        shutdown()
        print("stopped")
    else:
        game = open_game()
        print("ready, tick", game.run("rcon.print(game.tick)").strip())
        release(game)
