"""A belt that cannot carry what its machines want is named as the cause, at the spot where its capacity runs out.

Furnace stacks and gear makers built from code, made a design, opened in the editing area and wired up:
- A: 32 electric furnaces (20 ore/s) on a yellow input belt (15/s): the furnaces at the end say the transport belt is full, and the line goes to
  where the ore runs out on it; not only "waits for ore".
- B: the input is an express belt; each yellow output lane takes 16 furnaces' plates (10/s, 7.5 fit): the furnaces at the end say their output
  belt is full, and name it.
- D: an express input belt that goes under a yellow underground pair: the underground belt is named, not the express belt.
- E: 8 furnaces (5 ore/s) on a yellow belt: nothing is too slow, nothing is said.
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


def open_design(game, title, lua, area):
    """Builds it on nauvis, makes a design of it, opens it and wires it up; the machines with their status lines."""
    game.call("clear_area", *area)
    game.run(lua)
    design = game.call("create_design", title, *area)["id"]
    game.call("clear_area", *area)
    game.call("lab_open_player", design)
    t.wait_until(lambda: game.call("lab_flow_summary").get("machines"), 30)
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
