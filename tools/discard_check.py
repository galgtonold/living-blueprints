"""Opens Py blueprints in an editing area (instance p) and says which ones the mod already thinks are changed ("discard" would ask)."""
import json, os, pathlib, sys
os.environ.setdefault("LB_INSTANCE", "p")
import lab_session
SOURCE = pathlib.Path(__file__).resolve().parent.parent / ".itest" / "py_blueprints"
index = json.loads((SOURCE / "index.json").read_text())
game = lab_session.open_game()
try:
    slot = 0
    for key, meta in index.items():
        text = (SOURCE / f"{key}.txt").read_text()
        try:
            listed = game.call("fv_list", text)
        except Exception as error:
            continue
        for entry in listed if isinstance(listed, list) else []:
            if slot >= int(sys.argv[1] if len(sys.argv) > 1 else 10):
                raise SystemExit
            built = game.call("fv_build", text, entry["index"], 3000 + 120 * (slot % 5), 3000 + 120 * (slot // 5))
            game.wait_ticks(600)
            later = game.call("lab_changes")
            print("   after 10 s:", later)
            print(meta["title"], "/", entry.get("label"), "changed:", built.get("changed"), built.get("changed_detail") and str(built.get("changed_detail"))[:200])
            slot += 1
finally:
    lab_session.release(game)
