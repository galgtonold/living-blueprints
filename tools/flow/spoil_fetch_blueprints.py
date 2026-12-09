"""Collects Gleba blueprints from factorioprints.com for the spoil validation (tools/flow/spoil_validation.py): designs and books whose titles
name Gleba's items (bioflux, nutrients, eggs, bacteria ...). They go to .itest/spoil_blueprints (not committed: they are other people's
work); the validation picks the blueprints of each book that it can run on its own.

Usage: python tools/flow/spoil_fetch_blueprints.py [how_many]
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import pathlib
import sys
import urllib.parse
import urllib.request

ROOT = _paths.ROOT
OUT = ROOT / ".itest" / "spoil_blueprints"
BASE = "https://facorio-blueprints.firebaseio.com"
WANTED = ["gleba", "bioflux", "biochamber", "nutrient", "pentapod", "egg", "bacteria", "jelly", "yumako", "spoil", "agricultural"]
AVOID = ["ship", "platform", "racer", "carrier", "shuttle", "transport", "protect", "power", "reactor", "defen", "turret", "rail", "train"]


def get(path):
    with urllib.request.urlopen(BASE + path, timeout=120) as response:
        return json.loads(response.read())


def main() -> int:
    how_many = int(sys.argv[1]) if len(sys.argv) > 1 else 80
    OUT.mkdir(parents=True, exist_ok=True)
    query = urllib.parse.quote('"lastUpdatedDate"')
    summaries = get(f"/blueprintSummaries.json?orderBy={query}&limitToLast=15000")
    candidates = []
    for key, summary in summaries.items():
        title = (summary.get("title") or "").lower()
        if any(word in title for word in WANTED) and not any(word in title for word in AVOID):
            candidates.append((summary.get("numberOfFavorites", 0), key, summary.get("title")))
    candidates.sort(reverse=True)
    index = {}
    for favourites, key, title in candidates:
        if len(index) >= how_many:
            break
        try:
            data = get(f"/blueprints/{key}.json")
        except Exception as error:  # a blueprint that cannot be read is skipped
            print("skipped", key, error)
            continue
        text = (data.get("blueprintString") or "").strip()
        if not text or len(text) > 400000:
            continue
        (OUT / f"{key}.txt").write_text(text)
        index[key] = {"title": title, "favourites": favourites}
        print(f"{key}  {favourites:5d}  {title.encode('ascii', 'replace').decode()}")
    (OUT / "index.json").write_text(json.dumps(index, indent=1))
    print(f"{len(index)} blueprints in {OUT}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
