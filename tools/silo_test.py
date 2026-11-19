"""A rocket silo in the figures: it takes its three ingredients from belts and launches what it builds (nothing comes out of it), and its status says
how many rockets an hour it launches.

A silo with a belt on three sides (one fast inserter from each into the silo), made a design, opened in the editing area and wired up: the silo
builds a part every 3 seconds (50 a rocket: 24 rockets an hour), and gives no rocket parts out.

Usage: python tools/silo_test.py
"""
import sys

import integration_test as t
import player_test as pt
import belt_limit_test as bl

X = 2000
SILO = """
local s = game.surfaces.nauvis local f = game.forces.player
local X = %d
local function put(name, x, y, dir, extra)
  local spec = {name=name, position={x, y}, direction=dir or 0, force=f}
  for k, v in pairs(extra or {}) do spec[k] = v end
  return s.create_entity(spec)
end
put('rocket-silo', X + 4.5, 4.5)
for y = -3, 12 do put('express-transport-belt', X - 1.5, y + 0.5, defines.direction.south) end
for y = -3, 12 do put('express-transport-belt', X + 10.5, y + 0.5, defines.direction.south) end
for x = -3, 12 do put('express-transport-belt', X + x + 0.5, -1.5, defines.direction.east) end
-- (each turned so that it drops into the silo)
local function ins(x, y)
  local e = put('fast-inserter', x, y)
  local best, best_d
  for _, d in ipairs({0, 4, 8, 12}) do
    e.direction = d
    local p = e.drop_position
    local dist = (p.x - (X + 4.5)) ^ 2 + (p.y - 4.5) ^ 2
    if not best_d or dist < best_d then best, best_d = d, dist end
  end
  e.direction = best
end
ins(X - 0.5, 4.5) ins(X + 9.5, 4.5) ins(X + 4.5, -0.5)
put('substation', X - 3, 8)
local e = put('electric-energy-interface', X - 3, 11)
rcon.print('ok')
"""


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        lua = SILO % X
        machines = bl.open_design(game, "silo", lua, (X - 6, -5, X + 14, 15))
        silo = [m for m in machines if m.get("name") == "rocket-silo"]
        t.check("the rocket silo is one of the machines of the figures", len(silo) == 1, [(m.get("name"), m.get("recipe")) for m in machines])
        if silo:
            m = silo[0]
            t.check("fed from its belts it builds a part every 3 seconds", abs(m["crafts"] - 1 / 3) < 0.02, m)
            t.check("and its status says 24 rockets an hour", "[item=rocket-part] 24.0/h" in (m.get("lines") or [""])[0], m.get("lines"))
        summary = game.call("lab_flow_summary").get("summary") or {}
        takes = {e["name"]: e["rate"] for e in summary.get("takes", [])}
        makes = [e["name"] for e in summary.get("makes", [])]
        t.check("the design takes a third of each ingredient a second", all(abs(takes.get(n, 0) - 1 / 3) < 0.02
                for n in ("processing-unit", "low-density-structure", "rocket-fuel")), takes)
        t.check("and gives out no rocket parts", "rocket-part" not in makes, makes)
        shown = game.call("lab_rates_shown")
        t.check("the rates panel names no rocket parts as made", not [e for e in shown.get("outputs", []) if e["name"] == "rocket-part"], shown)
        bl.close(game)
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)

    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
