"""Draws the mod's thumbnail (thumbnail.png, 144x144, as the mod portal and the game's mod list show it), and a larger copy for the portal page
(docs/images/thumbnail-large.png, 576x576).

The picture: a blueprint sheet in the middle, a gear cell drawn on it in white, and three copies of the cell around it in the world, each joined to
the sheet by a glowing line - the copies follow the blueprint. Drawn at four times the size and scaled down, so the edges are smooth.

Usage: python tools/make_thumbnail.py
"""
import math
import pathlib

from PIL import Image, ImageDraw, ImageFilter

ROOT = pathlib.Path(__file__).resolve().parent.parent
SIZE = 576  # drawn here, scaled to 144

BACKGROUND_TOP, BACKGROUND_BOTTOM = (34, 33, 31), (20, 19, 18)   # the game's dark panels
PAPER, PAPER_EDGE, GRID = (36, 96, 160), (124, 186, 245), (64, 128, 192)
INK = (236, 244, 255)
LINK = (255, 170, 40)                                             # the game's orange, for what is linked
COPY_FLOOR, COPY_EDGE = (58, 56, 52), (96, 92, 86)


def vertical_gradient(size, top, bottom):
    image = Image.new("RGB", (size, size))
    draw = ImageDraw.Draw(image)
    for y in range(size):
        t = y / (size - 1)
        draw.line([(0, y), (size, y)], fill=tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)))
    return image


def gear(draw, cx, cy, radius, teeth, color, width):
    """A gear outline: a toothed ring and a hub."""
    points = []
    for index in range(teeth * 4):
        angle = 2 * math.pi * index / (teeth * 4)
        r = radius if index % 4 in (1, 2) else radius * 0.78
        points.append((cx + r * math.cos(angle), cy + r * math.sin(angle)))
    draw.line(points + [points[0]], fill=color, width=width, joint="curve")
    hub = radius * 0.28
    draw.ellipse([cx - hub, cy - hub, cx + hub, cy + hub], outline=color, width=width)


def cell(draw, x, y, scale, color, width):
    """A gear cell as a blueprint shows it: a belt along the top, an inserter, the machine with a gear in it, an inserter, a belt below."""
    s = scale
    # belts: a lane of chevrons
    for row in (0, 1):
        by = y + (0 if row == 0 else 5.2 * s)
        draw.rectangle([x, by, x + 4 * s, by + 0.8 * s], outline=color, width=width)
        for k in range(4):
            cx = x + (k + 0.5) * s
            draw.line([(cx - 0.18 * s, by + 0.2 * s), (cx + 0.12 * s, by + 0.4 * s), (cx - 0.18 * s, by + 0.6 * s)], fill=color, width=width)
    # inserters: a short arm each
    for iy in (1.0 * s, 4.4 * s):
        draw.line([(x + 2 * s, y + iy), (x + 2 * s, y + iy + 0.6 * s)], fill=color, width=width)
        draw.ellipse([x + 1.85 * s, y + iy + 0.22 * s, x + 2.15 * s, y + iy + 0.52 * s], outline=color, width=width)
    # the machine: a square with a gear
    draw.rectangle([x + 0.5 * s, y + 1.8 * s, x + 3.5 * s, y + 4.4 * s], outline=color, width=width)
    gear(draw, x + 2 * s, y + 3.1 * s, 0.95 * s, 8, color, width)


def glow_line(base, start, end, color, width):
    """A line with a soft glow around it."""
    glow = Image.new("RGBA", base.size, (0, 0, 0, 0))
    ImageDraw.Draw(glow).line([start, end], fill=color + (150,), width=width * 4)
    glow = glow.filter(ImageFilter.GaussianBlur(width * 2))
    base.alpha_composite(glow)
    ImageDraw.Draw(base).line([start, end], fill=color + (255,), width=width)


def draw():
    image = vertical_gradient(SIZE, BACKGROUND_TOP, BACKGROUND_BOTTOM).convert("RGBA")
    d = ImageDraw.Draw(image)
    # the copies in the world: four smaller cells in the corners, around the sheet
    box_w, box_h, copy_scale = 124, 148, 19
    margin = 34
    copies = [(margin, margin), (SIZE - margin - box_w, margin), (margin, SIZE - margin - box_h), (SIZE - margin - box_w, SIZE - margin - box_h)]
    sheet = (SIZE / 2 - 118, SIZE / 2 - 132, SIZE / 2 + 118, SIZE / 2 + 132)  # left, top, right, bottom of the blueprint sheet
    centre = (SIZE / 2, SIZE / 2)
    for cx, cy in copies:
        glow_line(image, (cx + box_w / 2, cy + box_h / 2), centre, LINK, 7)
    d = ImageDraw.Draw(image)
    for cx, cy in copies:
        d.rounded_rectangle([cx, cy, cx + box_w, cy + box_h], radius=10, fill=COPY_FLOOR, outline=LINK, width=6)
        cell(d, cx + (box_w - 4 * copy_scale) / 2, cy + (box_h - 6 * copy_scale) / 2, copy_scale, (214, 208, 196), 4)
    # the blueprint sheet: a curled-corner paper with a grid
    left, top, right, bottom = sheet
    d.rounded_rectangle([left, top, right, bottom], radius=14, fill=PAPER, outline=PAPER_EDGE, width=6)
    for gx in range(int(left) + 24, int(right) - 6, 24):
        d.line([(gx, top + 8), (gx, bottom - 8)], fill=GRID, width=2)
    for gy in range(int(top) + 24, int(bottom) - 6, 24):
        d.line([(left + 8, gy), (right - 8, gy)], fill=GRID, width=2)
    sheet_scale = 30
    cell(d, (left + right) / 2 - 2 * sheet_scale, (top + bottom) / 2 - 3 * sheet_scale, sheet_scale, INK, 6)
    # a small "live" mark on the sheet: two arcs, as a refresh sign
    mx, my, mr = right - 30, top + 30, 15
    d.arc([mx - mr, my - mr, mx + mr, my + mr], start=200, end=340, fill=LINK, width=6)
    d.arc([mx - mr, my - mr, mx + mr, my + mr], start=20, end=160, fill=LINK, width=6)
    d.polygon([(mx + mr + 8, my - 6), (mx + mr - 8, my - 6), (mx + mr, my + 6)], fill=LINK)
    d.polygon([(mx - mr - 8, my + 6), (mx - mr + 8, my + 6), (mx - mr, my - 6)], fill=LINK)
    return image.convert("RGB")


def main() -> int:
    large = draw()
    (ROOT / "docs" / "images").mkdir(parents=True, exist_ok=True)
    large.save(ROOT / "docs" / "images" / "thumbnail-large.png")
    large.resize((144, 144), Image.LANCZOS).save(ROOT / "thumbnail.png")
    print("written", ROOT / "thumbnail.png", ROOT / "docs" / "images" / "thumbnail-large.png")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
