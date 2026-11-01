"""Runs the pure Lua core tests with lupa (embedded Lua), outside Factorio.

Usage: python tests/run_core_tests.py
"""
import pathlib
import sys

from lupa import LuaRuntime

ROOT = pathlib.Path(__file__).resolve().parent.parent


def main() -> int:
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(f'package.path = "{(ROOT / "?.lua").as_posix()};" .. package.path')
    try:
        lua.execute(f'dofile("{(ROOT / "tests" / "test_core.lua").as_posix()}")')
    except Exception as error:  # lupa raises LuaError on failed assertions
        print(error, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
