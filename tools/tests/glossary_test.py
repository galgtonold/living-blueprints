"""One word for one thing in the mod's texts: finds the words the glossary (docs/ui/glossary.md) says not to use in locale/en/locale.cfg.

Usage: python tools/tests/glossary_test.py        (exit code 1 when a discouraged word is found)
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import pathlib
import re
import sys

ROOT = _paths.ROOT
# word (regex) -> what to write instead
DISCOURAGED = {
    r"\binstances?\b": "placement",
    r"\bmaster\b": "blueprint",
    r"\blab\b(?!oratory)": "editor",
    r"\bediting areas?\b": "editor",
    r"\bfigures?\b": "production numbers",
    r"\bwir(e|ed|ing) up\b": "add inputs and outputs",
    r"\bdesign(s|'s|ed)?\b": "blueprint (the mod's blueprints are blueprints, see docs/ui/glossary.md)",
    r"\bsub-?blueprints?\b": "blueprint inside",
    r"\blinked blueprints\b": "Living Blueprints (the mod's name)",
}
# Parts of a text that are not ours to change (names of the game's things, the glossary's own examples).
ALLOWED_LINES = (re.compile(r"^\[?lab\b"), re.compile(r"entity-name"), re.compile(r"^\s*;"))


def main() -> int:
    found = []
    for number, line in enumerate((ROOT / "locale" / "en" / "locale.cfg").read_text(encoding="utf-8").splitlines(), 1):
        if line.startswith("["):
            continue
        if "=" not in line or any(pattern.search(line) for pattern in ALLOWED_LINES):
            continue
        key, text = line.split("=", 1)
        for pattern, instead in DISCOURAGED.items():
            if re.search(pattern, text, re.IGNORECASE):
                found.append((number, key, pattern, instead))
    for number, key, pattern, instead in found:
        print(f"locale.cfg:{number}: {key}: use '{instead}' ({pattern})")
    print(f"{len(found)} discouraged word(s)")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
