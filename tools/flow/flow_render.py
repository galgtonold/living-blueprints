"""Draws the blueprints of the validation set as flat pictures (belts with arrows, splitters, inserters, machines, chests, poles), one PNG
each in screenshots/blueprints, from the strings in .itest/flow_blueprints (no game needed).

Usage: python tools/flow/flow_render.py [REPORT_JSON_TXT]   (the labels come from a tools/flow/flow_validation.py report; default .itest/flow_validation.txt)
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import base64
import json
import pathlib
import re
import sys
import zlib

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
from matplotlib.patches import Rectangle, FancyArrow  # noqa: E402

ROOT = _paths.ROOT
SOURCE = ROOT / ".itest" / "flow_blueprints"
OUT = ROOT / "screenshots" / "blueprints"
DIRS = {0: (0, -1), 4: (1, 0), 8: (0, 1), 12: (-1, 0)}
SIZES = {"splitter": (2, 1), "fast-splitter": (2, 1), "express-splitter": (2, 1), "electric-furnace": (3, 3), "stone-furnace": (2, 2), "steel-furnace": (2, 2),
         "beacon": (3, 3), "lab": (3, 3), "chemical-plant": (3, 3), "oil-refinery": (5, 5), "storage-tank": (3, 3), "medium-electric-pole": (1, 1),
         "substation": (2, 2), "radar": (3, 3), "centrifuge": (3, 3)}
BELT = {"transport-belt": "#d9b43a", "fast-transport-belt": "#d9503a", "express-transport-belt": "#3a8ad9", "turbo-transport-belt": "#7fbf3a"}


def size_of(name):
    if name in SIZES:
        return SIZES[name]
    if name.startswith("assembling-machine"):
        return (3, 3)
    return (1, 1)


def load(key, wanted):
    text = (SOURCE / f"{key}.txt").read_text().strip()
    data = json.loads(zlib.decompress(base64.b64decode(text[1:])))
    if "blueprint" in data:
        return data["blueprint"]
    found = []

    def walk(book):
        for entry in book.get("blueprints", []):
            if "blueprint" in entry:
                found.append(entry["blueprint"])
            elif "blueprint_book" in entry:
                walk(entry["blueprint_book"])
    walk(data["blueprint_book"])
    for bp in found:
        if (bp.get("label") or "") == wanted or str(wanted) == (bp.get("label") or ""):
            return bp
    for bp in found:
        if wanted and wanted in (bp.get("label") or ""):
            return bp
    return found[0] if found else None


def draw(bp, path, title):
    entities = bp.get("entities", [])
    if not entities:
        return False
    xs = [e["position"]["x"] for e in entities]
    ys = [e["position"]["y"] for e in entities]
    width, height = max(xs) - min(xs) + 6, max(ys) - min(ys) + 6
    scale = 0.22
    fig, ax = plt.subplots(figsize=(max(4, width * scale), max(3, height * scale + 0.6)), dpi=110)
    ax.set_aspect("equal")
    ax.invert_yaxis()
    ax.set_xlim(min(xs) - 3, max(xs) + 3)
    ax.set_ylim(max(ys) + 3, min(ys) - 3)
    ax.axis("off")
    ax.set_title(title, fontsize=8)
    for e in entities:
        name = e["name"]
        x, y = e["position"]["x"], e["position"]["y"]
        direction = e.get("direction", 0)
        w, h = size_of(name)
        if direction in (4, 12) and name.endswith("splitter"):
            w, h = h, w
        dx, dy = DIRS.get(direction, (0, -1))
        if name in BELT or "underground" in name:
            colour = BELT.get(name, "#8a8a8a")
            if "underground" in name:
                colour = "#6b4fa0"
            ax.add_patch(Rectangle((x - 0.5, y - 0.5), 1, 1, fc=colour, ec="none", alpha=0.5))
            ax.add_patch(FancyArrow(x - dx * 0.3, y - dy * 0.3, dx * 0.6, dy * 0.6, width=0.08, head_width=0.35, head_length=0.3, length_includes_head=True, fc="#222", ec="none"))
        elif name.endswith("splitter"):
            ax.add_patch(Rectangle((x - w / 2, y - h / 2), w, h, fc="#4aa56b", ec="#1d5a36", lw=0.6))
            ax.add_patch(FancyArrow(x - dx * 0.3, y - dy * 0.3, dx * 0.6, dy * 0.6, width=0.1, head_width=0.45, head_length=0.3, length_includes_head=True, fc="white", ec="none"))
        elif "inserter" in name:
            ax.add_patch(Rectangle((x - 0.35, y - 0.35), 0.7, 0.7, fc="#e8873a", ec="none"))
            ax.add_patch(FancyArrow(x, y, dx * 0.5, dy * 0.5, width=0.06, head_width=0.3, head_length=0.25, length_includes_head=True, fc="#5a2a00", ec="none"))
        elif "assembling" in name or name in ("chemical-plant", "oil-refinery", "centrifuge"):
            ax.add_patch(Rectangle((x - w / 2 + 0.05, y - h / 2 + 0.05), w - 0.1, h - 0.1, fc="#5b8fd1", ec="#1f4a85", lw=0.6))
            recipe = e.get("recipe")
            if recipe and w >= 3:
                ax.text(x, y, recipe.replace("-", "\n", 1)[:18], ha="center", va="center", fontsize=2.6, color="white")
        elif "furnace" in name:
            ax.add_patch(Rectangle((x - w / 2 + 0.05, y - h / 2 + 0.05), w - 0.1, h - 0.1, fc="#c4572d", ec="#7a2b10", lw=0.6))
        elif "chest" in name:
            ax.add_patch(Rectangle((x - 0.4, y - 0.4), 0.8, 0.8, fc="#a9825a", ec="#5e4426", lw=0.5))
        elif "pole" in name or name == "substation":
            ax.add_patch(Rectangle((x - w * 0.2, y - h * 0.2), w * 0.4, h * 0.4, fc="#555", ec="none"))
        elif name == "beacon":
            ax.add_patch(Rectangle((x - 1.4, y - 1.4), 2.8, 2.8, fc="#9b59b6", ec="none", alpha=0.6))
        else:
            ax.add_patch(Rectangle((x - w / 2 + 0.1, y - h / 2 + 0.1), w - 0.2, h - 0.2, fc="#bbb", ec="#777", lw=0.4))
    fig.savefig(path, bbox_inches="tight", facecolor="white")
    plt.close(fig)
    return True


def main():
    report = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / ".itest" / "flow_validation.txt"
    index = json.loads((SOURCE / "index.json").read_text())
    by_title = {meta["title"]: key for key, meta in index.items()}
    OUT.mkdir(parents=True, exist_ok=True)
    seen = set()
    for line in report.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            label = json.loads(line)["label"]
        except ValueError:
            continue
        if label in seen:
            continue
        seen.add(label)
        title, _, name = label.partition(" / ")
        key = by_title.get(title)
        if not key:
            continue
        bp = load(key, name)
        if bp is None:
            continue
        slug = re.sub(r"[^A-Za-z0-9]+", "-", label)[:70].strip("-")
        if draw(bp, OUT / f"{slug}.png", label):
            print(slug)


if __name__ == "__main__":
    main()
