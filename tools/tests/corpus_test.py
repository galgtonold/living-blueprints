"""Wiring up against real blueprints: every blueprint string in a folder is imported, opened in the editing area, wired up
(twice), and closed, to find failures and edge cases the hand-made tests do not have.

The strings are plain text files (a blueprint or a book of them) in .itest/bp_corpus/, which is not part of the project.
Output: a summary on screen and the full report in .itest/corpus_report.json.

Usage: python tools/tests/corpus_test.py [folder] [--only=21,22]   (only the files with these numbers)
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import pathlib
import sys
import time

import integration_test as t
import player_test as pt

PIECE = 3000


def send(game: t.Game, text: str) -> None:
    for start in range(0, len(text), PIECE):
        game.call("corpus_append", text[start:start + PIECE], start == 0)


def ensure_client(game: t.Game) -> None:
    """The windowed client is dropped when it cannot keep up with the server (large designs are heavy to draw): it is
    started again and joins as the same player."""
    if game.rcon.command("/c rcon.print(#game.connected_players)").strip() != "0":
        return
    pt.start_client()
    pt.wait_for_player(game)


def main() -> int:
    arguments = [a for a in sys.argv[1:] if not a.startswith("--only=")]
    only = [a[len("--only="):].split(",") for a in sys.argv[1:] if a.startswith("--only=")]
    folder = pathlib.Path(arguments[0]) if arguments else t.ITEST / "bp_corpus"
    files = sorted(folder.glob("*.txt"), key=lambda p: (len(p.name), p.name))
    files = [f for f in files if f.name != "list.txt" and f.name != "index.txt"]
    if only:
        files = [f for f in files if any(f.stem.endswith("_" + n) for n in only[0])]
    rcon = t.start_server()
    game = t.Game(rcon)
    report = []
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        for path in files:
            text = "".join(path.read_text(encoding="utf-8", errors="ignore").split())
            if not text:
                continue
            began = time.time()
            try:
                ensure_client(game)
                send(game, text)
                begun = game.call("corpus_begin")
                if begun.get("error"):
                    report.append({"file": path.name, "import_error": begun["error"]})
                for design in begun.get("designs", []):
                    ensure_client(game)
                    entry = {"file": path.name, "name": design["name"], "parts": design["parts"], "trains": design["trains"]}
                    opened = game.call("corpus_open", design["id"], design["parts"])
                    opened = opened if isinstance(opened, dict) else {}  # an empty table comes back as a list
                    entry.update(opened)
                    if not (opened.get("error") or opened.get("open_failed") or opened.get("too_big")):
                        game.wait_ticks(4)  # inserters find the things they pick from and drop onto a tick later
                        entry.update(game.call("corpus_wire", design["id"]))
                    report.append(entry)
            except Exception as error:  # the server may die on a bad blueprint: that is a finding, then stop
                report.append({"file": path.name, "crash": repr(error)})
                print(f"{path.name}: CRASH {error!r}")
                break
            print(f"{path.name}: {len(begun.get('designs', []))} blueprints in {time.time() - began:.1f} s")
    finally:
        (t.ITEST / "corpus_report.json").write_text(json.dumps(report, indent=1))
        rcon.close()
        t.stop_server()
        pt.stop_old_clients()

    designs = [r for r in report if "name" in r]
    errors = [r for r in designs if r.get("error")]
    not_opened = [r for r in designs if r.get("open_failed")]
    ran = [r for r in designs if "inputs" in r]
    unstable = [r for r in ran if r.get("rerun_added")]
    wired = [r for r in ran if r["inputs"] + r["outputs"] + r["fluid_inputs"] + r["fluid_outputs"] > 0]
    reasons = {}
    for r in ran:
        for reason in r.get("skipped", []):
            # (a warning is a localised text: its key, and what it names)
            text = reason[0] if isinstance(reason, list) else str(reason)
            key = text[:60]
            reasons[key] = reasons.get(key, 0) + 1
    print(f"\n{len(designs)} blueprints: {len(ran)} wired up, {len(wired)} got something placed, "
          f"{len(not_opened)} could not open, {len(errors)} raised an error, {len(unstable)} added more on a second run")
    for r in errors[:10]:
        print("  ERROR", r["file"], r["name"], r["error"][:300])
    for r in unstable[:10]:
        print("  RERUN", r["file"], r["name"], r["rerun_added"])
    for reason, count in sorted(reasons.items(), key=lambda kv: -kv[1])[:12]:
        print(f"  {count:4} x {reason}")
    return 1 if errors or unstable else 0


if __name__ == "__main__":
    sys.exit(main())
