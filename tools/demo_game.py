"""Starts a sample game to play and review by hand.

Starts the headless server with a sample world (a design "gear-cell" with two tracked copies),
then a windowed client that joins it. Both keep running after this script ends, so you can play.
Stop them with the pid files in .itest/ (server.pid and gui.pid), or taskkill.

The built world is saved to .itest/fixtures/sample.zip, and the next start loads that instead of
building it again (the world is rebuilt when this file's build code changed). It is also the world
the Windows Sandbox loads (see `--sandbox`).

Usage: python tools/demo_game.py              start the sample game, from the saved world when there is one
       python tools/demo_game.py --rebuild    build the world again
       python tools/demo_game.py --sandbox    also copy the saved world to tools/sandbox/saves/sample.zip
"""
import hashlib
import inspect
import pathlib
import shutil
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

COPIES = [(24.0, 24.0), (40.0, 24.0)]


def build_sample(game: t.Game) -> None:
    game.run("game.players[1].teleport({x=24, y=20})")
    game.call("clear_area", 0, 0, 60, 60)
    game.call("place", "transport-belt", 0.5, 0.5, 4)
    game.call("place", "inserter", 3.5, 5.5, 4)
    game.call("place", "assembling-machine-1", 6.5, 5.5, 0, "iron-gear-wheel")
    game.call("capture", "gear-cell", 0, 0, 10, 10)
    game.call("clear_area", 0, 0, 60, 60)

    for anchor_x, anchor_y in COPIES:
        game.call("give", "gear-cell")
        game.call("place_from_cursor", anchor_x, anchor_y, 0)
        time.sleep(3)


FIXTURES = t.ITEST / "fixtures"
SAMPLE = FIXTURES / "sample.zip"
STAMP = FIXTURES / "sample.stamp"


def build_stamp() -> str:
    """Identifies the code that builds the world, so a changed sample is not loaded from an old save."""
    return hashlib.sha256((inspect.getsource(build_sample) + repr(COPIES)).encode()).hexdigest()


def save_sample(game: t.Game) -> None:
    game.run("game.auto_save('fixture')")
    saved = t.ITEST / "data" / "saves" / "_autosave-fixture.zip"
    for _ in range(40):
        if saved.exists():
            break
        time.sleep(0.5)
    time.sleep(1)
    FIXTURES.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(saved, SAMPLE)
    STAMP.write_text(build_stamp())


def main() -> int:
    reuse = SAMPLE.exists() and STAMP.exists() and STAMP.read_text() == build_stamp() and "--rebuild" not in sys.argv
    rcon = t.start_server(SAMPLE if reuse else None)
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        if reuse:
            print("Loaded the saved sample world.")
        else:
            build_sample(game)
            save_sample(game)
        if "--sandbox" in sys.argv:
            target = t.ROOT / "tools" / "sandbox" / "saves" / "sample.zip"
            shutil.copyfile(SAMPLE, target)
            print(f"Copied the sample world to {target}")
        listed = [i for i in game.call("instances") if i["definition"] == "gear-cell"]
        print(f"Sample ready: {len(listed)} tracked copies of 'Gear cell'.")
    finally:
        rcon.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
