"""The mod's Lua run from Python (lupa), for the tools that solve flow graphs away from the game: a runtime that finds the mod's modules,
and tables handed between the two."""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import pathlib

from lupa import LuaRuntime

ROOT = _paths.ROOT


def new_runtime() -> LuaRuntime:
    """A Lua runtime in which require("core.flow") and the like load the mod's own files (ahead of anything in the current folder)."""
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("package.path = '%s/?.lua;' .. package.path" % ROOT.as_posix())
    return lua


def to_py(value):
    """A Lua table as Python: a list when its keys are 1..n, a dict otherwise (nested tables too)."""
    if hasattr(value, "items"):
        keys = list(value.keys())
        if keys and all(isinstance(k, int) for k in keys) and sorted(keys) == list(range(1, len(keys) + 1)):
            return [to_py(value[k]) for k in sorted(keys)]
        return {k: to_py(v) for k, v in value.items()}
    return value


def to_lua(lua: LuaRuntime, value):
    """Python dicts, lists and tuples as Lua tables (nested too)."""
    if isinstance(value, dict):
        return lua.table_from({k: to_lua(lua, v) for k, v in value.items()})
    if isinstance(value, (list, tuple)):
        return lua.table_from([to_lua(lua, v) for v in value])
    return value
