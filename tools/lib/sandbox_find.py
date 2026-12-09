"""Finds a named reference picture in a sandbox screenshot, so a click can say "the Save button"
instead of guessing pixel coordinates.

Factorio does not report where a child element of a window is drawn, so the position is found by
picture: `ref` cuts a small crop out of a screenshot and stores it under a name in tools/sandbox/refs/;
`find` takes a fresh screenshot and returns the centre of the best match. Matching is normalised
cross-correlation on grey values, so a changed background does not break it, only a changed look.
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import pathlib

import numpy as np
from PIL import Image

ROOT = _paths.ROOT
REFS = ROOT / "tools" / "sandbox" / "refs"
THRESHOLD = 0.9


def grey(image: Image.Image) -> np.ndarray:
    return np.asarray(image.convert("L"), dtype=np.float64)


def box_sum(a: np.ndarray, h: int, w: int) -> np.ndarray:
    """Sum of every h x w window of a (valid positions), by integral image."""
    integral = np.pad(a, ((1, 0), (1, 0))).cumsum(0).cumsum(1)
    return integral[h:, w:] - integral[:-h, w:] - integral[h:, :-w] + integral[:-h, :-w]


def match(screen: np.ndarray, template: np.ndarray):
    """Best position (top-left x, y) of template in screen and its score in -1..1."""
    h, w = template.shape
    sh, sw = screen.shape
    if h > sh or w > sw:
        return None, -1.0
    t = template - template.mean()
    t_norm = np.sqrt((t * t).sum())
    if t_norm == 0:
        return None, -1.0
    shape = (sh + h, sw + w)
    corr = np.fft.irfft2(np.fft.rfft2(screen, shape) * np.conj(np.fft.rfft2(t, shape)), shape)
    corr = corr[: sh - h + 1, : sw - w + 1]
    n = h * w
    local_sum = box_sum(screen, h, w)
    local_sq = box_sum(screen * screen, h, w)
    variance = np.maximum(local_sq - local_sum * local_sum / n, 1e-9)
    score = corr / (np.sqrt(variance) * t_norm)
    y, x = np.unravel_index(np.argmax(score), score.shape)
    return (int(x), int(y)), float(score[y, x])


def ref_path(name: str) -> pathlib.Path:
    return REFS / f"{name}.png"


def known():
    return sorted(p.stem for p in REFS.glob("*.png"))


def save_ref(name: str, screenshot: pathlib.Path, box) -> pathlib.Path:
    x1, y1, x2, y2 = box
    REFS.mkdir(parents=True, exist_ok=True)
    Image.open(screenshot).crop((x1, y1, x2, y2)).save(ref_path(name))
    return ref_path(name)


def find(name: str, screenshot: pathlib.Path):
    """Centre (x, y) of the reference in the screenshot and the score; the position is None when it is not there."""
    path = ref_path(name)
    if not path.exists():
        raise FileNotFoundError(f"no reference '{name}'; known: {', '.join(known()) or 'none'}")
    template = Image.open(path)
    position, score = match(grey(Image.open(screenshot)), grey(template))
    if position is None or score < THRESHOLD:
        return None, score
    return (position[0] + template.width // 2, position[1] + template.height // 2), score
