"""Collects the Pyanodon blueprints of factorioprints.com (anything whose title names Py) into .itest/py_blueprints, to try the flow model on the
compact, direct-insertion and buffered designs that mod produces. Not committed (other people's work).

Usage: python tools/flow/flow_fetch_py.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import pathlib
import re
import sys
import urllib.parse
import urllib.request

ROOT = _paths.ROOT
OUT = ROOT / ".itest" / "py_blueprints"
BASE = "https://facorio-blueprints.firebaseio.com"


def get(path):
    with urllib.request.urlopen(BASE + path, timeout=120) as response:
        return json.loads(response.read())


def main() -> int:
    OUT.mkdir(parents=True, exist_ok=True)
    query = urllib.parse.quote('"numberOfFavorites"')
    summaries = get(f"/blueprintSummaries.json?orderBy={query}&limitToLast=12000")
    pattern = re.compile(r"\bpy\b|pyanod|pyhightech|pycoal|pyalien|pypetro|\[py\]|\bpy ")
    found = sorted(((s.get("numberOfFavorites", 0), key, s.get("title") or "") for key, s in summaries.items() if pattern.search((s.get("title") or "").lower())), reverse=True)
    index = {}
    for favourites, key, title in found:
        try:
            data = get(f"/blueprints/{key}.json")
        except Exception as error:
            print("skipped", key, error)
            continue
        text = (data.get("blueprintString") or "").strip()
        if not text:
            continue
        (OUT / f"{key}.txt").write_text(text)
        index[key] = {"title": title, "favourites": favourites}
        print(f"{key} {favourites:4d} {len(text):6d} {title}".encode("ascii", "replace").decode())
    (OUT / "index.json").write_text(json.dumps(index, indent=1))
    print(len(index), "blueprints in", OUT)
    return 0


if __name__ == "__main__":
    sys.exit(main())
