"""Collects a set of blueprint strings from factorioprints.com for the flow validation (tools/flow/flow_validation.py): item-only designs that
stand on their own (balancers, smelting columns, circuit and gear lines ...), small enough to simulate. They go to .itest/flow_blueprints
(not committed: they are other people's work).

Usage: python tools/flow/flow_fetch_blueprints.py [how_many]
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import pathlib
import sys
import urllib.parse
import urllib.request

ROOT = _paths.ROOT
OUT = ROOT / ".itest" / "flow_blueprints"
BASE = "https://facorio-blueprints.firebaseio.com"
WANTED = ["balancer", "smelt", "furnace", "circuit", "gear", "mall", "sushi", "belt", "splitter", "assembler", "plates", "science", "lane"]
AVOID = ["oil", "refinery", "nuclear", "train", "rail", "fluid", "pipe", "book", "robot", "bot", "logistic", "circuit network", "combinator",
         "rocket", "space", "power", "solar", "steam", "water", "chemical", "plastic", "sulfur", "uranium", "fuel"]


def get(path):
    with urllib.request.urlopen(BASE + path, timeout=60) as response:
        return json.loads(response.read())


def main() -> int:
    how_many = int(sys.argv[1]) if len(sys.argv) > 1 else 40
    OUT.mkdir(parents=True, exist_ok=True)
    query = urllib.parse.quote('"numberOfFavorites"')
    summaries = get(f"/blueprintSummaries.json?orderBy={query}&limitToLast=4000")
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
        if not text or len(text) > 60000:
            continue
        (OUT / f"{key}.txt").write_text(text)
        index[key] = {"title": title, "favourites": favourites}
        print(f"{key}  {favourites:5d}  {title}")
    (OUT / "index.json").write_text(json.dumps(index, indent=1))
    print(f"{len(index)} blueprints in {OUT}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
