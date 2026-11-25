"""Packages the mod for Factorio.

Factorio requires an exact major.minor match, so the same sources are packaged
once per target version. Tests and tools are not shipped.

Usage: python tools/build.py [2.1] [2.0]    (2.1 when none is named)
"""
import json
import pathlib
import shutil
import sys
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
DIST = ROOT / "dist"
SHIPPED = ["control.lua", "data.lua", "data-final-fixes.lua", "settings.lua", "locale", "core", "runtime", "graphics", "simulations", "thumbnail.png",
           "LICENSE", "changelog.txt"]


def build(target: str) -> pathlib.Path:
    info = json.loads((ROOT / "info.json").read_text(encoding="utf-8"))
    info["factorio_version"] = target
    # (only the base game's version follows the target: the optional and hidden ones, Informatron and the load order, stay as info.json has them)
    info["dependencies"] = [f"base >= {target}.0"] + [d for d in info.get("dependencies", []) if d.split()[0] != "base"]
    folder_name = f"{info['name']}_{info['version']}"
    staging = DIST / target / folder_name
    if staging.exists():
        shutil.rmtree(staging)
    staging.mkdir(parents=True)
    (staging / "info.json").write_text(json.dumps(info, indent=2), encoding="utf-8")

    for entry in SHIPPED:
        source = ROOT / entry
        if source.is_dir():
            shutil.copytree(source, staging / entry, ignore=shutil.ignore_patterns("__pycache__"))
        else:
            shutil.copy2(source, staging / entry)

    archive = DIST / target / f"{folder_name}.zip"
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as zf:
        for path in sorted(staging.rglob("*")):
            if path.is_file():
                zf.write(path, path.relative_to(staging.parent).as_posix())
    return archive


def main(argv: list[str]) -> int:
    # (2.1 unless asked: the mod is for 2.1; `python tools/build.py 2.0` still makes the other)
    targets = argv or ["2.1"]
    for target in targets:
        print(build(target))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
