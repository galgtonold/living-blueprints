"""The GUI styles of the installed game, as a catalog to look up: each style with its type, the style it builds on, and the properties that
set its size and spacing (paddings, margins, spacings, sizes, font, font colour), with the parents' values filled in where it sets none.

It is read from the game's own data/core/prototypes/style.lua (run in a small Lua stand-in for the game's data stage) and written to
.itest/style-catalog.md, which is not committed: the file is the game's, the catalog only a way to read it. See docs/gui-design.md.

Usage: python tools/media/style_catalog.py [--find TEXT]   (--find prints the styles whose name contains TEXT)
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import sys

from lupa import LuaRuntime

import integration_test as t

GAME_DATA = t.FACTORIO.parent.parent.parent / "data"
OUT = t.ITEST / "style-catalog.md"
KEYS = ["padding", "top_padding", "right_padding", "bottom_padding", "left_padding", "margin", "top_margin", "right_margin", "bottom_margin",
        "left_margin", "horizontal_spacing", "vertical_spacing", "cell_padding", "width", "height", "size", "minimal_width", "maximal_width",
        "minimal_height", "maximal_height", "natural_width", "natural_height", "font", "font_color", "horizontally_stretchable",
        "vertically_stretchable", "use_header_filler"]

STAND_IN = r"""
-- Enough of the data stage for style.lua: data:extend, the default GUI style table, and the helpers it calls.
data = { raw = { ["gui-style"] = { default = { name = "default", type = "gui-style" } } }, is_demo = false }
function data:extend(list) for _, p in ipairs(list) do self.raw[p.type] = self.raw[p.type] or {} self.raw[p.type][p.name] = p end end
defines = setmetatable({}, { __index = function() return setmetatable({}, { __index = function(_, k) return k end }) end })
util = { copy = function(t) local function c(v) if type(v) ~= "table" then return v end local r = {} for k, x in pairs(v) do r[k] = c(x) end return r end return c(t) end,
  merge = function(list) local r = {} for _, t in ipairs(list) do for k, v in pairs(t) do r[k] = v end end return r end,
  by_pixel = function(x, y) return { x / 32, y / 32 } end }
function table.deepcopy(t) return util.copy(t) end
"""


def load():
    lua = LuaRuntime(unpack_returned_tuples=True)
    core = GAME_DATA / "core"
    lua.execute('package.path = "%s/?.lua;%s/lualib/?.lua;" .. package.path' % (core.as_posix(), core.as_posix()))
    lua.execute(STAND_IN)
    # (style.lua may require other core files: they are found through package.path)
    lua.execute('dofile("%s")' % (core / "prototypes" / "style.lua").as_posix())
    styles = lua.eval('data.raw["gui-style"].default')
    result = {}
    for name in list(styles.keys()):
        spec = styles[name]
        if lua.eval("type")(spec) != "table" or not spec["type"]:
            continue
        entry = {"type": spec["type"], "parent": spec["parent"]}
        for key in KEYS:
            value = spec[key]
            if value is not None:
                entry[key] = describe(lua, value)
        result[name] = entry
    return result


def describe(lua, value):
    if lua.eval("type")(value) == "table":
        parts = []
        for k in list(value.keys()):
            parts.append(f"{k}={value[k]}")
        return "{" + ", ".join(sorted(parts)) + "}"
    return value


def resolved(styles, name, key, seen=None):
    """The value of a property, from the style or the nearest parent that sets it."""
    seen = seen or set()
    while name and name not in seen:
        seen.add(name)
        entry = styles.get(name)
        if not entry:
            return None
        if key in entry:
            return entry[key]
        name = entry.get("parent")
    return None


def main() -> int:
    styles = load()
    find = sys.argv[sys.argv.index("--find") + 1] if "--find" in sys.argv else None
    lines = ["# GUI styles of the installed game", "", f"Read from {GAME_DATA / 'core' / 'prototypes' / 'style.lua'} by tools/media/style_catalog.py.",
             "Values in parentheses come from a parent.", ""]
    by_type = {}
    for name, entry in styles.items():
        by_type.setdefault(entry["type"], []).append(name)
    for kind in sorted(by_type):
        lines += [f"## {kind}", ""]
        for name in sorted(by_type[kind]):
            entry = styles[name]
            props = []
            for key in KEYS:
                if key in entry:
                    props.append(f"{key}={entry[key]}")
                else:
                    value = resolved(styles, entry.get("parent"), key)
                    if value is not None:
                        props.append(f"({key}={value})")
            lines.append(f"- `{name}` < {entry.get('parent') or '-'}: " + ", ".join(props))
            if find and find in name:
                print(lines[-1])
        lines.append("")
    OUT.write_text("\n".join(lines), encoding="utf-8")
    if not find:
        print(f"{len(styles)} styles written to {OUT}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
