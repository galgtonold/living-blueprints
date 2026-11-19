"""A belt that cannot carry what its machines want is named as the cause, at the spot where its capacity runs out.

Furnace stacks and gear makers built from code, made a design, opened in the editing area and wired up:
- A: 32 electric furnaces (20 ore/s) on a yellow input belt (15/s): the furnaces at the end say the transport belt is full, and the line goes to
  where the ore runs out on it; not only "waits for ore".
- B: the input is an express belt; each yellow output lane takes 16 furnaces' plates (10/s, 7.5 fit): the furnaces at the end say their output
  belt is full, and name it.
- D: an express input belt that goes under a yellow underground pair: the underground belt is named, not the express belt.
- E: 8 furnaces (5 ore/s) on a yellow belt: nothing is too slow, nothing is said.
- G: 24 furnaces on all a yellow belt brings of iron ore, placed and smelting stone: the production tab says 15 stone and 7.5 bricks.
- H: research that makes low density structures more productive is in the production figures at once, and the design's figures are worked
  out again in the background.
- F: the plates of 16 furnaces go along one yellow lane (7.5/s) on to 4 gear makers that want 12 a second: the gear makers that get none name the
  belt, not the furnaces (which wait themselves, their lane full).

Usage: python tools/belt_limit_test.py
"""
import sys

import integration_test as t
import player_test as pt

# A furnace stack (or assemblers) at (X, 0) on nauvis: an input belt going south at x = X + 0.5, a machine on each side of it, an output belt outside
# each; with UG, the input belt goes under an underground pair of that kind first.
STACK = """
local s = game.surfaces.nauvis local f = game.forces.player
local X, ROWS, IN, OUT, MACHINE, RECIPE, UG = %d, %d, '%s', '%s', '%s', %s, %s
local function put(name, x, y, dir, extra)
  local spec = {name=name, position={x, y}, direction=dir or 0, force=f}
  for k, v in pairs(extra or {}) do spec[k] = v end
  return s.create_entity(spec)
end
local function ins(x, y, tx)
  local e = put('fast-inserter', x, y, defines.direction.east)
  if (e.drop_position.x - x) * (tx - x) < 0 then e.direction = defines.direction.west end
end
if UG then
  put(IN, X + 0.5, -6.5, defines.direction.south)
  put(UG, X + 0.5, -5.5, defines.direction.south, {type='input'})
  put(UG, X + 0.5, -2.5, defines.direction.south, {type='output'})
  put(IN, X + 0.5, -1.5, defines.direction.south)
  put(IN, X + 0.5, -0.5, defines.direction.south)
end
for y = 0, ROWS * 3 - 1 do
  put(IN, X + 0.5, y + 0.5, defines.direction.south)
  put(OUT, X + 6.5, y + 0.5, defines.direction.south)
  put(OUT, X - 5.5, y + 0.5, defines.direction.south)
end
for r = 0, ROWS - 1 do
  local y = r * 3 + 1.5
  local a = put(MACHINE, X + 3.5, y) local b = put(MACHINE, X - 2.5, y)
  if RECIPE then a.set_recipe(RECIPE) b.set_recipe(RECIPE) end
  ins(X + 1.5, y, X + 3) ins(X + 5.5, y, X + 7) ins(X - 0.5, y, X - 2) ins(X - 4.5, y, X - 6)
  put('medium-electric-pole', X + 1.5, y - 1) put('medium-electric-pole', X - 0.5, y - 1)
end
rcon.print('ok')
"""

# (F: the east output belt goes on south past four gear makers, which put their gears on an express belt)
CHAIN = """
for y = 48, 61 do put('transport-belt', X + 6.5, y + 0.5, defines.direction.south) put('express-transport-belt', X + 12.5, y + 0.5, defines.direction.south) end
for r = 0, 3 do
  local y = 48 + r * 3 + 1.5
  local m = put('assembling-machine-2', X + 9.5, y) m.set_recipe('iron-gear-wheel')
  ins(X + 7.5, y, X + 9) ins(X + 11.5, y, X + 12.5) put('medium-electric-pole', X + 7.5, y - 1)
end
rcon.print('ok')"""


def report(game):
    r = game.call("flow_last_report")
    return r if isinstance(r, dict) else {}


def settled(game):
    r = report(game)
    return bool(r.get("machines")) and not (r.get("debug") or {}).get("job")


def figured(game):
    """Whether the editing area has finished its figures once since it opened (with or without machines)."""
    debug = report(game).get("debug") or {}
    return bool(debug.get("done")) and not debug.get("job")


def open_design(game, title, lua, area):
    """Builds it on nauvis, makes a design of it, opens it and wires it up; the machines with their status lines."""
    game.call("clear_area", *area)
    game.run(lua)
    design = game.call("create_design", title, *area)["id"]
    game.call("clear_area", *area)
    game.call("lab_open_player", design)
    # (the first figures of the design as it opened: its furnaces have no recipe until it is wired up, so it has no machines yet to wait for, and a
    # wait for them took its whole 30 seconds every time)
    t.wait_until(lambda: figured(game), 30)
    game.call("wire_run")
    game.call("flow_refresh_now")
    game.wait_ticks(120)
    t.wait_until(lambda: settled(game), 300)
    game.call("flow_refresh_now")
    game.wait_ticks(60)
    t.wait_until(lambda: settled(game), 300)
    return game.call("lab_flow_summary").get("machines", [])


def close(game):
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def held(machines, recipe=None):
    return [m for m in machines if m["crafts"] < m["max"] * 0.95 and (recipe is None or m["recipe"] == recipe)]


def kind(m):
    return (m.get("diagnosis") or {}).get("kind")


def line(m):
    lines = m.get("lines") or []
    return lines[1] if len(lines) > 1 else ""


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")

        machines = open_design(game, "belt-a", STACK % (1000, 16, "transport-belt", "express-transport-belt", "electric-furnace", "nil", "nil"),
                               (990, -2, 1012, 50))
        starved = held(machines)
        t.check("A: furnaces at the end of a yellow input belt that is too slow are held back", len(starved) >= 4, len(starved))
        t.check("A: they name the transport belt, full, not the ore alone", starved and all(
            kind(m) == "belt" and m["diagnosis"].get("belt") == "transport-belt" and m["diagnosis"].get("item") == "iron-ore"
            and "[entity=transport-belt] full" in line(m) for m in starved), [(kind(m), line(m)) for m in starved])
        t.check("A: and their line goes to where the ore runs out on it", starved and all(m["diagnosis"].get("at") for m in starved), starved[:1])
        shown = game.call("lab_rates_shown")
        ore = [e for e in shown.get("inputs", []) if e["name"] == "iron-ore"]
        plates = [e for e in shown.get("outputs", []) if e["name"] == "iron-plate"]
        t.check("A: the rates panel says what the yellow belt brings (15 ore/s), with the 20 the furnaces could take after it",
                ore and abs(ore[0]["rate"] - 15) < 0.5 and abs(ore[0].get("full", 0) - 20) < 0.5, shown)
        t.check("A: and the plates that come of it", plates and abs(plates[0]["rate"] - 15) < 0.5, shown)
        close(game)

        machines = open_design(game, "belt-b", STACK % (1100, 16, "express-transport-belt", "transport-belt", "electric-furnace", "nil", "nil"),
                               (1090, -2, 1112, 50))
        starved = held(machines)
        t.check("B: furnaces whose yellow output lane is full say so and name the belt", starved and all(
            kind(m) == "lane_full" and "[entity=transport-belt] full" in line(m) for m in starved), [(kind(m), line(m)) for m in starved])
        close(game)

        machines = open_design(game, "belt-d", STACK % (1300, 16, "express-transport-belt", "express-transport-belt", "electric-furnace", "nil",
                                                         "'underground-belt'"), (1290, -9, 1312, 50))
        starved = held(machines)
        t.check("D: an express belt that goes under a yellow underground pair names the underground belt", starved and all(
            kind(m) == "belt" and m["diagnosis"].get("belt") == "underground-belt" for m in starved), [(kind(m), line(m)) for m in starved])
        close(game)

        machines = open_design(game, "belt-e", STACK % (1400, 4, "transport-belt", "transport-belt", "electric-furnace", "nil", "nil"),
                               (1390, -2, 1412, 14))
        t.check("E: furnaces a yellow belt can feed are not held back", machines and not held(machines),
                [(m["recipe"], line(m)) for m in held(machines)])
        close(game)

        # G: 24 electric furnaces take all a yellow belt brings of iron ore (15 a second). Saved, placed, and smelting stone there: the production tab
        # says 15 stone and 7.5 bricks (two stones a brick, on the same belt), not the 30 and 15 the furnaces could smelt.
        open_design(game, "belt-g", STACK % (1600, 12, "transport-belt", "express-transport-belt", "electric-furnace", "nil", "nil"),
                    (1590, -2, 1612, 38))
        design = game.call("lab_flow_summary").get("summary") or {}
        game.call("lab_commit_player")
        game.wait_ticks(30)
        definition = [d["id"] for d in game.call("designs_overview") if d["name"] == "belt-g"]
        built = game.call("build_by_sync", definition[0], 1600, 100)
        game.call("revive_ghosts", 1590, 90, 1612, 140)
        game.call("track", definition[0], 1600, 100, 0)
        # (powered, so the furnaces take up the stone: a furnace's recipe comes from what it smelts)
        game.run("local s = game.surfaces.nauvis local e = s.create_entity{name='electric-energy-interface', position={1599, 98}, force='player'} "
                 "e.power_production = 1e8 e.electric_buffer_size = 1e9 "
                 "for _, f in pairs(s.find_entities_filtered{area={{1590,90},{1612,140}}, name='electric-furnace'}) do "
                 "f.insert({name='stone', count=10}) end rcon.print('ok')")
        t.wait_until(lambda: "stone-brick" in game.run("local f = game.surfaces.nauvis.find_entities_filtered{area={{1590,90},{1612,140}}, "
                                                       "name='electric-furnace'}[1] rcon.print(f and f.get_recipe() and f.get_recipe().name or 'none')"), 20)
        totals = game.call("production")
        stone, bricks = totals["consumed"].get("item/stone", 0), totals["produced"].get("item/stone-brick", 0)
        t.check("G: furnaces smelting stone on the yellow belt that brought 15 iron ore: 15 stone and 7.5 bricks a second, not 30 and 15",
                abs(stone - 15) < 0.5 and abs(bricks - 7.5) < 0.3, (stone, bricks, built.get("built"), design.get("caps"), totals, game.run(
                "local f = game.surfaces.nauvis.find_entities_filtered{area={{1590,90},{1612,140}}, name='electric-furnace'}[1] "
                "rcon.print(tostring(f and f.get_recipe() and f.get_recipe().name) .. ' ' .. tostring(f and f.previous_recipe))")))

        # H: research that makes a recipe more productive is in the figures of a saved design: at once where they are the machines' full speed (this
        # design has no supplies for its three ingredients), and the design's own figures are worked out again in the background.
        open_design(game, "belt-h", STACK % (1700, 2, "express-transport-belt", "express-transport-belt", "assembling-machine-2", "'low-density-structure'",
                                             "nil"), (1690, -2, 1712, 8))
        game.call("lab_commit_player")
        game.wait_ticks(30)
        definition = [d["id"] for d in game.call("designs_overview") if d["name"] == "belt-h"][0]
        game.call("track", definition, 1700, 200, 0)
        made = lambda: game.call("production")["produced"].get("item/low-density-structure", 0)
        before = made()
        tech = "game.forces.player.technologies['low-density-structure-productivity']"
        game.run(tech + ".researched = true rcon.print('ok')")
        after = made()
        t.check("H: researched productivity (+10%) is in the production figures of a placed design at once", before > 0 and abs(after / before - 1.1) < 0.02,
                (before, after))
        recomputed = lambda: definition + "|" in game.rcon.command(
            "/c __linked-blueprints__ local r = {} for key in pairs((storage.lb.variants or {}).results or {}) do if key:find('|r' .. storage.lb.research_epoch "
            ".. '|', 1, true) then r[#r + 1] = key end end rcon.print(table.concat(r, ' '))")
        t.check("H: and the design's figures are worked out again in the background", t.wait_until(recomputed, 120))
        game.run(tech + ".researched = false rcon.print('ok')")

        chain = (STACK % (1500, 16, "express-transport-belt", "transport-belt", "electric-furnace", "nil", "nil")).replace("rcon.print('ok')", CHAIN)
        machines = open_design(game, "belt-f", chain, (1490, -2, 1516, 64))
        gears = held(machines, "iron-gear-wheel")
        named = [m for m in gears if kind(m) == "belt"]
        t.check("F: gear makers that get no plates name the yellow belt that brings them, full", named and all(
            m["diagnosis"].get("belt") == "transport-belt" and m["diagnosis"].get("item") == "iron-plate" for m in named),
            [(kind(m), line(m)) for m in gears])
        t.check("F: none of them points at the furnaces as held back", not [m for m in gears if kind(m) == "supplier_blocked"],
                [(kind(m), line(m)) for m in gears])
        close(game)
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)

    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
