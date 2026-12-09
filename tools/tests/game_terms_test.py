"""Checks the mod's English texts against the game's own (the locale files of the Factorio install).

1. A name of the game's interface we quote ("Mod settings", "Per player", "Blueprint library", "Import string") must be the game's text for it,
   or one of our own captions: a player looks for exactly that word on the screen.
2. A thing of the game we name in words (an infinity chest, an asteroid collector, a cargo landing pad) is written as the game writes it: the
   same words, not joined by a hyphen or run together (the case may differ: the game starts its names with a capital, a sentence does not).

Usage: python tools/tests/game_terms_test.py        (exit code 1 when something does not match)
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import pathlib
import re
import sys

ROOT = _paths.ROOT
import integration_test as t  # noqa: E402

DATA = t.FACTORIO.parent.parent.parent / "data"
THINGS = ("entity-name", "item-name", "fluid-name", "recipe-name", "technology-name", "space-location-name", "quality-name",
          "asteroid-chunk-name", "tile-name")


def read_locale(path: pathlib.Path):
    """section -> key -> value."""
    sections, section = {}, ""
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.startswith("[") and line.endswith("]"):
            section = line[1:-1]
            continue
        if "=" in line and not line.lstrip().startswith((";", "#")):
            key, value = line.split("=", 1)
            sections.setdefault(section, {})[key] = value
    return sections


def plain(text: str) -> str:
    """A text as it reads: without rich-text tags, control keys and placeholders, with the ends trimmed."""
    text = re.sub(r"__CONTROL[A-Z_]*__[^_]*?__|__CONTROL_STYLE_(BEGIN|END)__|__\d+__|\[[^\]]*\]", "", text)
    text = re.sub(r"\s*\([^)]*\)\s*$", "", text)  # (a key in brackets after a name, as the game writes "Blueprint library (B)")
    return text.strip().rstrip(".:").lower()


def main() -> int:
    game = {}
    for path in sorted(DATA.glob("*/locale/en/*.cfg")):
        for section, entries in read_locale(path).items():
            game.setdefault(section, {}).update(entries)
    ours = read_locale(ROOT / "locale" / "en" / "locale.cfg")
    game_texts = {plain(value) for entries in game.values() for value in entries.values()}
    our_captions = {plain(value) for entries in ours.values() for value in entries.values() if len(value) < 60}
    problems = []

    # 1. Quoted names of the interface, and paths through the game's menus ("Settings > Mod settings > Per player").
    for section, entries in ours.items():
        for key, value in entries.items():
            names = re.findall(r'"([^"]{3,40})"', value)
            for path in re.findall(r"((?:[A-Z][\w ]*?\s*>\s*)+[A-Z][\w ]*)", value):
                names.extend(part.strip() for part in path.split(">"))
            for name in names:
                # (not a name: a placeholder, a tag, or an example value such as "Blueprint N" or "5.0/h")
                if "__" in name or name.startswith("[") or re.search(r"[0-9]| N$", name):
                    continue
                if plain(name) not in game_texts and plain(name) not in our_captions:
                    problems.append(f"{section}.{key}: \"{name}\" is no text of the game and no caption of ours")

    # 2. Things of the game named in words: the same words as the game's name.
    names = set()
    for section in THINGS:
        for value in game.get(section, {}).values():
            words = plain(value)
            if " " in words and len(words) <= 40 and not re.search(r"[^a-z \-]", words):
                names.add(words)
    for section, entries in ours.items():
        for key, value in entries.items():
            text = value.lower()
            for name in names:
                parts = name.split()
                # (the words joined otherwise: by hyphens, or run together)
                for variant in ("-".join(parts), "".join(parts)):
                    if re.search(r"(?<![\w=\-.])" + re.escape(variant) + r"(?![\w\-])", text) and not re.search(r"\[[^\]]*" + re.escape(variant), text):
                        problems.append(f"{section}.{key}: \"{variant}\" where the game writes \"{name}\"")

    for problem in sorted(set(problems)):
        print(problem)
    print(f"{len(set(problems))} problem(s)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
