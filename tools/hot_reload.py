"""Hot-reloads a mod's control-stage Lua into a running (multiplayer/headless) Factorio game over RCON.

game.reload_mods() does nothing in multiplayer, and a headless server is always multiplayer. Instead,
this re-executes the mod's current source files inside the mod's own Lua state with
`/c __<mod>__ <code>`: each already-loaded module is re-run and its table patched in place (so other
modules' `local x = require(...)` references see the new functions), then control.lua is re-run, which
re-registers every event handler, the remote interface and the commands.
"""
import json
import pathlib
import re

APPLY = r"""
local P = "__%MOD%__/"
local sources = __lb_hot_sources
__lb_hot_sources = nil
local function key(name)
  if name:sub(1, 2) == "__" then return name end
  return P .. name:gsub("%.lua$", ""):gsub("%.", "/") .. ".lua"
end
local env = setmetatable({}, { __index = _ENV })
env.require = function(name)
  local m = package.loaded[key(name)]
  if m == nil then error("hot reload: module was not loaded at startup: " .. name) end
  return m
end
local ok, err = pcall(function()
  -- Old command names come from the module before it is patched.
  local console = package.loaded[P .. "runtime/commands.lua"]
  local old_names = console and console.names and console.names() or {}
  for _, item in ipairs(sources) do
    local chunk = assert(load(item[2], "@" .. P .. item[1], "t", env))
    if item[1] == "control.lua" then
      for name in pairs(remote.interfaces) do
        if name == "%MOD%" then remote.remove_interface(name) end
      end
      for _, name in ipairs(old_names) do commands.remove_command(name) end
      chunk()
    else
      local fresh = chunk()
      local old = package.loaded[P .. item[1]]
      if type(old) == "table" and type(fresh) == "table" then
        for k in pairs(old) do if fresh[k] == nil then old[k] = nil end end
        for k, v in pairs(fresh) do old[k] = v end
      else
        package.loaded[P .. item[1]] = fresh
      end
    end
  end
end)
rcon.print(ok and ("HOT-OK " .. #sources) or ("HOT-ERR " .. tostring(err)))
"""


def lua_long_string(text: str) -> str:
    level = 0
    while f"]{'=' * level}]" in text:
        level += 1
    eq = "=" * level
    return f"[{eq}[\n{text}]{eq}]"  # a newline right after the opening bracket is dropped by Lua


def hot_reload(rcon, mod: str, mod_dir: pathlib.Path, overrides: dict | None = None) -> str:
    """Re-runs every module the mod loaded, then control.lua. overrides maps path -> source text."""
    overrides = overrides or {}
    loaded = rcon.command(
        f"/c __{mod}__ local t = {{}} for k in pairs(package.loaded) do t[#t + 1] = k end "
        f"rcon.print(helpers.table_to_json(t))").strip()
    prefix = f"__{mod}__/"
    paths = sorted(name[len(prefix):] for name in json.loads(loaded) if name.startswith(prefix))
    paths.append("control.lua")
    items = []
    for path in paths:
        text = overrides.get(path)
        if text is None:
            text = (mod_dir / path).read_text(encoding="utf-8-sig")
        items.append("{" + json.dumps(path) + "," + lua_long_string(text) + "}")
    rcon.command(f"/c __{mod}__ __lb_hot_sources = {{{','.join(items)}}}")
    return rcon.command(f"/c __{mod}__ " + APPLY.replace("%MOD%", mod)).strip()


def main() -> int:
    """Reloads this mod into the game that is already running on the test server."""
    import sys
    sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
    from rcon import Rcon
    root = pathlib.Path(__file__).resolve().parent.parent
    mod_dir = root / ".itest" / "mods" / "linked-blueprints_0.1.0"
    rcon = Rcon("127.0.0.1", 27015, "itest", timeout=30)
    try:
        print(hot_reload(rcon, "linked-blueprints", mod_dir))
    finally:
        rcon.close()
    return 0


if __name__ == "__main__":
    import sys
    sys.exit(main())
