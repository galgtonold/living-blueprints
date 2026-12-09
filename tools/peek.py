"""Reads the mod's storage, or the player's view, from the running test game (instance t), without changing the mod:
a console command (/c) cannot see the mod's storage.

    python tools/peek.py dragged.1          storage.lb.dragged[1]
    python tools/peek.py top 1              storage.lb.top, one level deep
    python tools/peek.py --view             what decides how the player sees and clicks (render mode, controller, windows ...)
    --instance=g                            another game than the test game t (the play game g has no test interface, though)

In a test: game.peek("dragged.1"), game.view_state().
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import os
import pathlib
import sys

# (the instance before the harness is imported: it reads it once)
for arg in sys.argv[1:]:
    if arg.startswith("--instance="):
        os.environ["LB_INSTANCE"] = arg.split("=", 1)[1]
os.environ.setdefault("LB_INSTANCE", "t")
sys.path.insert(0, str(pathlib.Path(__file__).parent))
import integration_test as t  # noqa: E402
import run_all  # noqa: E402


def main() -> int:
    args = [a for a in sys.argv[1:] if not a.startswith("--instance=")]
    game = t.Game(run_all.connect())
    if "--view" in args:
        result = game.view_state()
    else:
        path = args[0] if args else ""
        depth = int(args[1]) if len(args) > 1 else 4
        result = game.peek(path, depth, whole=True)
    print(json.dumps(result, indent=1, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
