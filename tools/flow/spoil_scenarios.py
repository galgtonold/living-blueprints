"""Writes the spoil scenarios of tools/flow/spoil_validation.py to tools/fixtures/spoil: small layouts for cases the spoil figures may get wrong,
each with its own supplies (items, freshness) and drains, so the validation runs them as they are set here.

Usage: python tools/flow/spoil_scenarios.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import base64
import json
import pathlib
import sys
import zlib

ROOT = _paths.ROOT
OUT = ROOT / "tools" / "fixtures" / "spoil"
FIXTURES = ROOT / "tools" / "fixtures"
EAST, SOUTH, WEST, NORTH = 4, 8, 12, 0


def decode(text):
    return json.loads(zlib.decompress(base64.b64decode(text.strip()[1:])))


def encode(data):
    return "0" + base64.b64encode(zlib.compress(json.dumps(data, separators=(",", ":")).encode(), 9)).decode()


class Layout:
    def __init__(self, label):
        self.label = label
        self.entities = []

    def add(self, name, x, y, direction=None, **extra):
        entity = {"entity_number": len(self.entities) + 1, "name": name, "position": {"x": x, "y": y}}
        if direction:
            entity["direction"] = direction
        entity.update(extra)
        self.entities.append(entity)
        return entity

    def supply(self, x, y, direction, left=(), right=(), fresh=1.0, fresh_right=None, rate=0, rate_right=None):
        """A supply (items on its lanes, how fresh, how many a second: 0 as many as fit) or, with no items, a drain."""
        self.add("lb-supply", x, y, direction, tags={"lb_supply": {
            "kind": "belt", "left": list(left) or {}, "right": list(right) or {}, "stack": {"left": 1, "right": 1},
            "rate": {"left": rate, "right": rate if rate_right is None else rate_right},
            "fresh": {"left": fresh, "right": fresh if fresh_right is None else fresh_right}}})

    def belts(self, x, y, count, direction=EAST, name="transport-belt"):
        dx, dy = {EAST: (1, 0), WEST: (-1, 0), SOUTH: (0, 1), NORTH: (0, -1)}[direction]
        for step in range(count):
            self.add(name, x + dx * step, y + dy * step, direction)

    def inserter(self, x, y, pickup, name="inserter", **extra):
        """An inserter that takes from the side `pickup` (the blueprint's direction) and drops on the other."""
        return self.add(name, x, y, pickup if pickup else None, **extra)

    def text(self):
        return encode({"blueprint": {"item": "blueprint", "label": self.label, "entities": self.entities, "version": 562954250027018}})


def chest_buffer(item, chest="wooden-chest", out="inserter", fresh=1.0):
    """`item` put in a chest faster than a slow inserter takes it out: the chest fills, and what it holds waits there long."""
    lay = Layout(f"{item} through a full {chest}")
    lay.supply(0.5, 0.5, EAST, [item], [item], fresh=fresh)
    lay.belts(1.5, 0.5, 4)
    lay.add("stone-wall", 5.5, 0.5)
    lay.inserter(4.5, 1.5, NORTH, "bulk-inserter")
    lay.add(chest, 4.5, 2.5)
    lay.inserter(4.5, 3.5, NORTH, out)
    lay.belts(4.5, 4.5, 4)
    lay.supply(8.5, 4.5, EAST)
    lay.add("medium-electric-pole", 3.5, 2.5)
    return lay


def spoils_before_chamber(fresh, length=24, past=1):
    """Mash put on `fresh` with nutrients on the other lane, `length` tiles of belt to a biochamber making nutrients: some mash spoils on
    the way, and its spoilage goes on to the belt's end `past` tiles beyond the chamber's inserter, which is a dead end."""
    lay = Layout(f"mash {round(fresh * 100)} % fresh, {length} tiles to a biochamber")
    lay.supply(0.5, 0.5, EAST, ["yumako-mash"], ["nutrients"], fresh=fresh, fresh_right=1.0)
    lay.belts(1.5, 0.5, length + past)
    end = 0.5 + length
    lay.inserter(end, 1.5, NORTH)
    lay.add("biochamber", end, 3.5, recipe="nutrients-from-yumako-mash")
    lay.inserter(end, 5.5, NORTH)
    lay.belts(end, 6.5, 3)
    lay.supply(end + 3, 6.5, EAST)
    lay.add("medium-electric-pole", end - 1, 1.5)
    lay.add("medium-electric-pole", end - 2, 5.5)
    return lay


def slow_bioflux(jelly_rate):
    """A bioflux biochamber beside a belt of mash and nutrients that goes on past it to a drain, its jelly brought `jelly_rate` a second
    (None: none at all), its output inserter onto a belt to a drain: the 30 mash it holds wait long, and some spoil in it."""
    label = f"bioflux, jelly {jelly_rate}/s" if jelly_rate else "bioflux, no jelly"
    lay = Layout(label)
    lay.supply(0.5, 0.5, EAST, ["yumako-mash"], ["nutrients"])
    lay.belts(1.5, 0.5, 7)
    lay.supply(8.5, 0.5, EAST)
    lay.inserter(4.5, 1.5, NORTH)
    lay.add("biochamber", 4.5, 3.5, recipe="bioflux")
    if jelly_rate:
        lay.supply(0.5, 6.5, EAST, ["jelly"], rate=jelly_rate)
        lay.belts(1.5, 6.5, 3)
        lay.inserter(3.5, 5.5, SOUTH)
    lay.inserter(5.5, 5.5, NORTH)
    lay.belts(5.5, 6.5, 3)
    lay.supply(8.5, 6.5, EAST)
    lay.add("medium-electric-pole", 2.5, 1.5)
    lay.add("medium-electric-pole", 6.5, 5.5)
    return lay


def burner_ring(width, height, chambers=4):
    """Fresh nutrients put onto a ring of belt from the side as fast as there is room, `chambers` biochambers below it that burn them (an inserter
    each that takes only nutrients, as fuel), making nutrients of mash from a belt below them that ends in a drain, and an inserter that takes
    only spoilage off the ring: the nutrients go round until a chamber needs fuel or they spoil. (A ring emptied by one inserter that never
    stops is no test of this: its swings fall on the same places of the ring each lap, which are filled again there, and the rest stands)"""
    lay = Layout(f"nutrient ring {width}x{height} burnt by {chambers} biochambers")
    x0, y0, x1, y1 = 0.5, 3.5, 0.5 + width - 1, 3.5 + height - 1
    for step in range(width - 1):
        lay.add("transport-belt", x0 + step, y0, EAST)
        lay.add("transport-belt", x1 - step, y1, WEST)
    for step in range(height - 1):
        lay.add("transport-belt", x1, y0 + step, SOUTH)
        lay.add("transport-belt", x0, y1 - step, NORTH)
    lay.supply(x0 + 2, y0 - 2, SOUTH, ["nutrients"], ["nutrients"])
    lay.add("transport-belt", x0 + 2, y0 - 1, SOUTH)
    only = lambda item: {"use_filters": True, "filters": [{"index": 1, "name": item, "quality": "normal", "comparator": "="}]}
    lay.inserter(x0 + 6, y0 - 1, SOUTH, "fast-inserter", **only("spoilage"))
    lay.belts(x0 + 6, y0 - 2, 3)
    lay.supply(x0 + 9, y0 - 2, EAST)
    lay.add("medium-electric-pole", x0 + 5, y0 - 1)
    # (the chambers, side by side below the ring; mash comes along a belt below them, and their nutrients go out on it to its drain)
    lay.supply(x0 - 1, y1 + 6, EAST, ["yumako-mash"])  # (their nutrients go out on the other lane)
    lay.belts(x0, y1 + 6, 3 * chambers + 2)
    lay.supply(x0 + 3 * chambers + 2, y1 + 6, EAST)
    for number in range(chambers):
        cx = x0 + 2 + 3 * number
        lay.add("biochamber", cx, y1 + 3, recipe="nutrients-from-yumako-mash")
        lay.inserter(cx, y1 + 1, NORTH, "fast-inserter", **only("nutrients"))
        lay.inserter(cx - 1, y1 + 5, SOUTH, "inserter", **only("yumako-mash"))
        lay.inserter(cx + 1, y1 + 5, NORTH, "inserter")
        lay.add("medium-electric-pole", cx, y1 + 5)
        if number % 2 == 0:
            lay.add("medium-electric-pole", cx + 1, y1 + 1)
    return lay


def fixture_with(name, label, fresh=None):
    """A fixture of the biochamber tests, its mash supply set to `fresh`."""
    data = decode((FIXTURES / name).read_text())
    data["blueprint"]["label"] = label
    if fresh is not None:
        for entity in data["blueprint"]["entities"]:
            spec = (entity.get("tags") or {}).get("lb_supply")
            if spec and "yumako-mash" in (spec.get("left") or []):
                spec["fresh"]["left"] = fresh
    return encode(data)


def main() -> int:
    OUT.mkdir(parents=True, exist_ok=True)
    texts = {
        "chest_mash": chest_buffer("yumako-mash").text(),
        "chest_nutrients": chest_buffer("nutrients", "iron-chest", "long-handed-inserter").text(),
        "chest_eggs": chest_buffer("pentapod-egg", "iron-chest", "burner-inserter").text(),
        "mash_spoils_on_way_15": spoils_before_chamber(0.15).text(),
        "bioflux_slow_jelly": slow_bioflux(0.06).text(),
        "bioflux_no_jelly": slow_bioflux(None).text(),
        "nutrient_ring": burner_ring(14, 6).text(),
        "nutrient_ring_long": burner_ring(30, 8, 6).text(),
        "mash_spoils_on_way_40": spoils_before_chamber(0.40, past=4).text(),
        "loop_mash_fresh": fixture_with("biochamber_nutrient_loop.txt", "nutrient loop, fresh mash"),
        "loop_mash_10": fixture_with("biochamber_nutrient_loop.txt", "nutrient loop, mash 10 % fresh", 0.10),
        "loop_mash_03": fixture_with("biochamber_nutrient_loop.txt", "nutrient loop, mash 3 % fresh", 0.03),
        "no_nutrients": fixture_with("biochamber_no_nutrients.txt", "no nutrients"),
        "mash_spoils_inside": fixture_with("biochamber_mash_spoils_inside.txt", "mash spoils inside a chamber with no nutrients"),
        "egg_loop": fixture_with("biochamber_egg_loop.txt", "egg loop"),
        "egg_supply": fixture_with("biochamber_egg_supply.txt", "egg supply"),
        "nutrient_inserter": fixture_with("biochamber_nutrient_inserter.txt", "nutrients held by an inserter"),
    }
    for name, text in texts.items():
        (OUT / f"{name}.txt").write_text(text)
    print(f"{len(texts)} scenarios in {OUT}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
