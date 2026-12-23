"""Draws the mod's own button icons in the style of the game's tool-button icons (dark grey strokes, as utility/copy or utility/export).

Output: graphics/icons/history.png   64x64, shown at half size (data.lua: lb-history): a clock face whose ring is an arrow turning back
Usage: python tools/media/draw_icons.py
"""
import _paths  # noqa: F401
import math

from PIL import Image, ImageDraw

INK = (29, 28, 29, 255)  # the colour of the game's tool-button icons (core/graphics/icons/mip/reset.png)
BIG = 512  # drawn large, then made small: smooth edges


def history():
    image = Image.new("RGBA", (BIG, BIG), (0, 0, 0, 0))
    draw = ImageDraw.Draw(image)
    centre, radius, stroke = (BIG * 0.54, BIG * 0.52), BIG * 0.41, int(BIG * 0.125)
    # The ring, open at the lower left (angles clockwise from the right, y down).
    start, end = 215, 140 + 360
    box = [centre[0] - radius, centre[1] - radius, centre[0] + radius, centre[1] + radius]
    draw.arc(box, start, end, fill=INK, width=stroke)
    # The arrow head at the ring's end at the left, pointing on round the ring backwards (anticlockwise on screen).
    angle = math.radians(start)
    mid = radius - stroke / 2
    tip_base = (centre[0] + mid * math.cos(angle), centre[1] + mid * math.sin(angle))
    along = (math.sin(angle), -math.cos(angle))  # the way round, anticlockwise
    across = (math.cos(angle), math.sin(angle))
    half, length = stroke * 1.2, stroke * 1.25
    tip = (tip_base[0] + along[0] * length, tip_base[1] + along[1] * length)
    left = (tip_base[0] + across[0] * half, tip_base[1] + across[1] * half)
    right = (tip_base[0] - across[0] * half, tip_base[1] - across[1] * half)
    draw.polygon([tip, left, right], fill=INK)
    # The hands: one up, one towards four o'clock, with round ends.
    hand = int(stroke * 0.85)
    for to in ((centre[0], centre[1] - radius * 0.55), (centre[0] + radius * 0.42, centre[1] + radius * 0.24)):
        draw.line([centre, to], fill=INK, width=hand)
        for x, y in (centre, to):
            draw.ellipse([x - hand / 2, y - hand / 2, x + hand / 2, y + hand / 2], fill=INK)
    image.resize((64, 64), Image.LANCZOS).save(_paths.ROOT / "graphics" / "icons" / "history.png")


if __name__ == "__main__":
    history()
    print(_paths.ROOT / "graphics" / "icons" / "history.png")
