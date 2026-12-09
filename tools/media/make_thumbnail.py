"""Draws the mod's logo and icons.

The logo: three blueprint sheets fanned as the game shows a blueprint book, each painted the way Factorio paints its blueprint icon (three folds,
a fine grain, a dashed light rim). Each sheet carries the same plan in chalk - a machine with a gear, an arrow in and an arrow out - and below it a
green heartbeat, the "living" part. The copies behind are fainter. Everything is placed by measuring what was drawn, so it sits centred.

Written:
  thumbnail.png                       144x144, the mod portal and the game's mod list
  docs/images/thumbnail-large.png     576x576, the portal page and the README
  graphics/icons/living-blueprints.png 64x64, one sheet on its own (no fan, no background), for the shortcut bar and the selection tool

Drawn at 1152 px and scaled down. Usage: python tools/media/make_thumbnail.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import math
import pathlib
import random

from PIL import Image, ImageDraw, ImageFilter

ROOT = _paths.ROOT
S = 1152                       # the logo is drawn this big, then scaled
W, H = 600, 660                # one sheet
INSET = 40                     # the dashed rim, inside the sheet's edge
TOP = (INSET, INSET, W - INSET, 360)          # where the plan sits
BOTTOM = (INSET, 360, W - INSET, H - INSET)   # where the heartbeat sits
ANGLES, POSITIONS = [14, 4, -6], [(40, 190), (190, 150), (350, 176)]

CHALK, CHALK_FAINT = (232, 243, 253), (150, 198, 238)
DASH = (160, 206, 234)
LIVE, LIVE_FAINT = (118, 238, 92), (120, 200, 120)     # the game's "working" green


def background(size):
    im = Image.new("RGBA", (size, size))
    d = ImageDraw.Draw(im)
    for y in range(size):
        t = y / (size - 1)
        d.line([(0, y), (size, y)], fill=tuple(round(a + (b - a) * t) for a, b in zip((44, 42, 39), (20, 19, 18))) + (255,))
    return im


def paper(seed):
    """The blueprint paper: three folds lighter in their middle, a fine grain, a darker edge and a dashed rim whose dashes fit each side evenly."""
    rnd = random.Random(seed)
    im = Image.new("RGBA", (W, H))
    px = im.load()
    dark, light = (38, 102, 170), (55, 142, 206)
    for x in range(W):
        t = math.sin(((x / W * 3) % 1.0) * math.pi)
        base = [dark[i] + (light[i] - dark[i]) * (0.25 + 0.75 * t) for i in range(3)]
        for y in range(H):
            n = rnd.uniform(-6, 6)
            px[x, y] = tuple(max(0, min(255, round(base[i] + n))) for i in range(3)) + (255,)
    im = im.filter(ImageFilter.GaussianBlur(1.2))
    d = ImageDraw.Draw(im)
    d.rectangle([0, 0, W - 1, H - 1], outline=(28, 76, 136), width=8)
    x0, y0, x1, y1 = INSET, INSET, W - INSET, H - INSET

    def dashes(start, length):
        n = max(1, round(length / 74))
        seg = length / n
        for k in range(n):
            yield start + k * seg + seg * 0.2, start + k * seg + seg * 0.8

    for a, b in dashes(x0, x1 - x0):
        d.line([(a, y0), (b, y0)], fill=DASH, width=10)
        d.line([(a, y1), (b, y1)], fill=DASH, width=10)
    for a, b in dashes(y0, y1 - y0):
        d.line([(x0, a), (x0, b)], fill=DASH, width=10)
        d.line([(x1, a), (x1, b)], fill=DASH, width=10)
    for cx, cy in ((x0, y0), (x1, y0), (x0, y1), (x1, y1)):
        d.line([(cx - 5, cy), (cx + 5, cy)], fill=DASH, width=10)
    return im


def line(d, pts, color, width):
    """A line with round ends."""
    d.line(pts, fill=color, width=width, joint="curve")
    r = width / 2
    for x, y in (pts[0], pts[-1]):
        d.ellipse([x - r, y - r, x + r, y + r], fill=color)


def arrow(d, x0, x1, y, color, width, head):
    line(d, [(x0, y), (x1 - head * 0.6, y)], color, width)
    d.polygon([(x1, y), (x1 - head, y - head * 0.7), (x1 - head, y + head * 0.7)], fill=color)


def gear(size, color, teeth=10, hole=0.34, groove=0.58):
    """A flat gear seen straight on, filled like the game's gear: chunky, softly rounded teeth, a hole in the middle and a thin groove on its face."""
    k = 4
    n = size * k
    c = n / 2
    tip, root = n / 2 * 0.98, n / 2 * 0.76
    step = 2 * math.pi / teeth
    pts = []
    for i in range(teeth):
        a = i * step - math.pi / 2
        for frac, rad in ((0.0, root), (0.14, root), (0.24, tip), (0.56, tip), (0.66, root), (1.0, root)):
            pts.append((c + rad * math.cos(a + frac * step), c + rad * math.sin(a + frac * step)))
    mask = Image.new("L", (n, n), 0)
    ImageDraw.Draw(mask).polygon(pts, fill=255)
    mask = mask.filter(ImageFilter.GaussianBlur(k * 2.2)).point(lambda v: 255 if v > 128 else 0)
    d = ImageDraw.Draw(mask)
    h = n / 2 * hole
    d.ellipse([c - h, c - h, c + h, c + h], fill=0)
    r = n / 2 * groove
    d.ellipse([c - r, c - r, c + r, c + r], outline=0, width=int(n * 0.035))
    mask = mask.resize((size, size), Image.LANCZOS)
    piece = Image.new("RGBA", (size, size), color + (255,))
    piece.putalpha(mask)
    return piece


def plan(layer, color, width):
    """The machine (a square with the gear), an arrow in, an arrow out, drawn around (300, 200)."""
    d = ImageDraw.Draw(layer)
    s = 190
    x0, y0 = 300 - s / 2, 200 - s / 2
    d.rounded_rectangle([x0, y0, x0 + s, y0 + s], radius=22, outline=color, width=width)
    piece = gear(146, color)
    layer.alpha_composite(piece, (round(300 - piece.width / 2), round(200 - piece.height / 2)))
    arrow(d, x0 - 120, x0 - 22, 200, color, width, 34)
    arrow(d, x0 + s + 22, x0 + s + 120, 200, color, width, 34)


def glow(layer, radius):
    """Lays a soft halo of what the layer holds under it."""
    out = Image.new("RGBA", layer.size, (0, 0, 0, 0))
    out.alpha_composite(layer.filter(ImageFilter.GaussianBlur(radius)))
    out.alpha_composite(layer.filter(ImageFilter.GaussianBlur(radius / 2)))
    out.alpha_composite(layer)
    return out


def sheet(seed, front):
    p = paper(seed)
    color, green = (CHALK, LIVE) if front else (CHALK_FAINT, LIVE_FAINT)
    width = 16 if front else 12
    # the plan, centred in the upper part
    layer = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    plan(layer, color, width)
    piece = layer.crop(layer.getbbox())
    p.alpha_composite(piece, (round((TOP[0] + TOP[2] - piece.width) / 2), round((TOP[1] + TOP[3] - piece.height) / 2)))
    # the heartbeat: its beat on the sheet's centre line, flat ends of equal length, in the middle of the lower part
    w, a, y, m = W - 2 * INSET - 80, 90, 160, 60
    pts = [(m, y), (m + 0.36 * w, y), (m + 0.42 * w, y + 0.3 * a), (m + 0.5 * w, y - a), (m + 0.58 * w, y + 0.55 * a), (m + 0.64 * w, y),
           (m + w, y)]
    layer = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    line(ImageDraw.Draw(layer), pts, green, 18 if front else 12)
    if front:
        layer = glow(layer, 14)
    p.alpha_composite(layer, (round(W / 2 - (m + w / 2)), round((BOTTOM[1] + BOTTOM[3]) / 2 - y)))
    return p


def fan(sheets):
    """The sheets fanned, each with its shadow, on a clear canvas cropped to what they cover."""
    canvas = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    for p, angle, at in zip(sheets, ANGLES, POSITIONS):
        turned = p.rotate(angle, expand=True, resample=Image.BICUBIC)
        shade = Image.new("RGBA", (S, S), (0, 0, 0, 0))
        mask = Image.new("L", (S, S), 0)
        mask.paste(turned.split()[3], at)
        shade.paste((0, 0, 0, 160), mask=mask)
        canvas.alpha_composite(shade.filter(ImageFilter.GaussianBlur(22)), (16, 22))
        canvas.alpha_composite(turned, at)
    return canvas.crop(canvas.getbbox())


def logo():
    piece = fan([sheet(10, False), sheet(11, False), sheet(12, True)])
    im = background(S)
    im.alpha_composite(piece, (round((S - piece.width) / 2), round((S - piece.height) / 2)))
    return im.convert("RGB")


def icon(size):
    """One sheet on its own, slightly turned, on a clear background, for the shortcut bar and the cursor."""
    p = sheet(12, True).rotate(-6, expand=True, resample=Image.BICUBIC)
    side = max(p.size)
    square = Image.new("RGBA", (side, side), (0, 0, 0, 0))
    square.alpha_composite(p, ((side - p.width) // 2, (side - p.height) // 2))
    return square.resize((size, size), Image.LANCZOS)


def main() -> int:
    large = logo()
    large.resize((576, 576), Image.LANCZOS).save(ROOT / "docs" / "images" / "thumbnail-large.png")
    large.resize((144, 144), Image.LANCZOS).save(ROOT / "thumbnail.png")
    (ROOT / "graphics" / "icons").mkdir(parents=True, exist_ok=True)
    icon(64).save(ROOT / "graphics" / "icons" / "living-blueprints.png")
    print("written thumbnail.png, docs/images/thumbnail-large.png, graphics/icons/living-blueprints.png")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
