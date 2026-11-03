"""Hovers the mouse over elements in the sandbox game with the game's GUI inspector on (Ctrl+F5 and Ctrl+F6), and saves the part of the
screenshot around the cursor, where the inspector shows the element's class, sizes, style and children.

Usage: python tools/ui/sandbox_hover.py NAME X Y [NAME X Y ...]      (X, Y in pixels of the 2032 x 1111 sandbox screen)
"""
import pathlib
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent))
import sandbox  # noqa: E402
from PIL import Image  # noqa: E402

OUT = pathlib.Path(__file__).resolve().parent.parent.parent / ".itest" / "ui" / "hover"


def main(argv) -> int:
    OUT.mkdir(parents=True, exist_ok=True)
    for index in range(0, len(argv), 3):
        name, x, y = argv[index], int(argv[index + 1]), int(argv[index + 2])
        best, best_count = None, -1
        for attempt in range(3):
            # The inspector's tooltip needs the pointer to arrive and rest: come from a little way off, then wait.
            sandbox.ctl("move", str(x - 25 - attempt * 10), str(y - 15))
            time.sleep(0.4)
            sandbox.ctl("move", str(x + 2), str(y + 1))
            time.sleep(0.4)
            sandbox.ctl("move", str(x), str(y))
            time.sleep(1.6)
            image = Image.open(sandbox.shot("_hover")).convert("RGB")
            # (Near the right edge the panel opens to the left of the pointer, so the picture reaches both ways.)
            box = (max(0, x - 760), max(0, y - 340), min(image.width, x + 760), min(image.height, y + 560))
            crop = image.crop(box)
            # The tooltip is a cluster of red rectangles right of the pointer: more red means it is there.
            red = sum(1 for r, g, b in crop.getdata() if r > 200 and g < 60 and b < 60)
            if red > best_count:
                best, best_count = crop, red
            if red > 4000:
                break
        best.save(OUT / f"{name}.png")
        print(name, box)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
