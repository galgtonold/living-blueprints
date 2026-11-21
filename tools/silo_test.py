"""A rocket silo in the figures: it takes its three ingredients from belts and launches what it builds (nothing comes out of it), what it sends up
as cargo (as many of an item as a rocket lifts, by weight), and its status says how much cargo a second and how many rockets an hour.

A silo with a belt on three sides (one fast inserter from each into the silo), made a design, opened in the editing area and wired up: the silo
builds a part every 3 seconds (50 a rocket: 24 rockets an hour), and gives no rocket parts out. With a fourth belt of cargo on its south side:
- iron plates (1 kg: 1000 a rocket) through four bulk inserters: the rockets set the pace, 1000 every 150 seconds;
- steel chests (20 kg: 50 a rocket) through one fast inserter: 50 every 150 seconds;
- iron plates through one fast inserter: the inserter sets the pace, and the rockets wait for their cargo.

Usage: python tools/silo_test.py
"""
import sys

import integration_test as t
import player_test as pt
import belt_limit_test as bl

X = 2000
SILO = """
local s = game.surfaces.nauvis local f = game.forces.player
local X, CARGO, COUNT, INSERTER = %d, %s, %d, '%s'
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
if CARGO then
  for x = 1, 8 do put('express-transport-belt', X + x + 0.5, 10.5, defines.direction.east) end
  for i = 1, COUNT do
    local e = put(INSERTER, X + i + 1.5, 9.5)
    local best, best_d
    for _, d in ipairs({0, 4, 8, 12}) do
      e.direction = d
      local p = e.drop_position
      local dist = (p.x - (X + 4.5)) ^ 2 + (p.y - 4.5) ^ 2
      if not best_d or dist < best_d then best, best_d = d, dist end
    end
    e.direction = best
  end
end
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
        lua = SILO % (X, "nil", 0, "fast-inserter")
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

        # With four productivity modules 3 the silo works at 0.4 (a part every 7.5 seconds), but each craft makes 1.4 parts: a rocket every 268
        # seconds, 13.4 an hour (9.6 when the productivity was left out).
        lua = SILO % (X + 500, "nil", 0, "fast-inserter")
        lua = lua.replace("rcon.print('ok')", "s.find_entities_filtered{name='rocket-silo', position={X + 4.5, 4.5}}[1].get_module_inventory()"
                          ".insert({name='productivity-module-3', count=4}) rcon.print('ok')")
        machines = bl.open_design(game, "silo-prod", lua, (X + 494, -5, X + 514, 15))
        silo = [m for m in machines if m.get("name") == "rocket-silo"]
        print("silo with productivity", silo and silo[0].get("lines"), silo and silo[0].get("crafts"))
        t.check("a silo with productivity modules counts the parts they add: 13.4 rockets an hour",
                silo and "[item=rocket-part] 13.4/h" in (silo[0].get("lines") or [""])[0], silo and silo[0].get("lines"))
        bl.close(game)

        for index, (cargo, count, inserter, rate, full) in enumerate((("iron-plate", 4, "bulk-inserter", 1000 / 150, True),
                                                                      ("steel-chest", 1, "fast-inserter", 50 / 150, True),
                                                                      ("iron-plate", 1, "fast-inserter", None, False))):
            x = X + 100 * (index + 1)
            # (made a design and opened by hand, so that the cargo supply, put at the start of the south belt in the editing area, is there before
            # wiring up: four tiles west of the silo's middle and six south)
            area = (x - 6, -5, x + 14, 15)
            game.call("clear_area", *area)
            game.run(SILO % (x, "'%s'" % cargo, count, inserter))
            design = game.call("create_design", "silo-%d" % index, *area)["id"]
            game.call("clear_area", *area)
            game.call("lab_open_player", design)
            t.wait_until(lambda: game.call("lab_flow_summary").get("machines"), 30)
            at = game.run("local s = game.surfaces['linked-blueprints-lab'] local silo = s.find_entities_filtered{name='rocket-silo'}[1] "
                          "local e = s.create_entity{name='lb-supply', position={silo.position.x - 4, silo.position.y + 6}, direction=defines.direction.east, "
                          "force=silo.force} rcon.print(e.position.x .. ',' .. e.position.y)").strip().split(",")
            game.call("supply_configure_at", "linked-blueprints-lab", float(at[0]), float(at[1]), [cargo], [cargo])
            game.call("wire_run")
            game.call("flow_refresh_now")
            game.wait_ticks(120)
            t.wait_until(lambda: bl.settled(game), 300)
            game.call("flow_refresh_now")
            game.wait_ticks(60)
            t.wait_until(lambda: bl.settled(game), 300)
            machines = game.call("lab_flow_summary").get("machines", [])
            silo = [m for m in machines if m.get("name") == "rocket-silo"]
            m = silo[0] if silo else {}
            sent = {c["item"]: c["rate"] for c in (m.get("cargo") or [])}
            line = (m.get("lines") or [""])[0]
            if rate:
                t.check("%s through %d %s: %.2f a second go up, the rockets setting the pace" % (cargo, count, inserter, rate),
                        abs(sent.get(cargo, 0) - rate) < 0.05 and m.get("crafts", 0) > 0.32, (sent, m.get("crafts"), m.get("lines")))
            else:
                t.check("%s through one %s: fewer go up than rockets could take, and the silo waits for them" % (cargo, inserter),
                        0 < sent.get(cargo, 0) < 1000 / 150 - 0.5 and m.get("crafts", 1) < 0.3, (sent, m.get("crafts"), m.get("lines")))
                t.check("and the line under it says it waits for that cargo", "[item=%s] cargo" % cargo in " ".join(m.get("lines") or []), m.get("lines"))
            t.check("and the status names the cargo a second (%s)" % cargo, "[item=%s]" % cargo in line and "/s" in line, m.get("lines"))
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
