"""Puts tools/ and its folders on the import path, so that every tool imports the others by name wherever it lies (one copy of this
file in each folder, the same in all: a script run directly finds the one beside it). TOOLS is tools/, ROOT the project folder."""
import pathlib
import sys

TOOLS = next(folder for folder in pathlib.Path(__file__).resolve().parents if (folder / "run_all.py").exists())
ROOT = TOOLS.parent
for folder in ("media", "flow", "tests", "lib", ""):
    path = str(TOOLS / folder) if folder else str(TOOLS)
    if path not in sys.path:
        sys.path.insert(0, path)
