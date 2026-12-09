"""Builds the scenarios of risky layouts for the diagnosis (tools/scenarios/*.txt): each is built in the test game with the game's own entities,
then saved as a blueprint string, so the editor and the cause oracle see it as a player's blueprint (tools/tests/diagnosis_oracle_test.py).

The scenarios are gear cells along belts, as a factory has them: a belt of plates on top (y 0.5), a belt the products leave on at the bottom
(y 6.5), and a cell every 4 tiles: an inserter from the top belt into an assembling machine, an inserter from it onto the bottom belt, a pole.
Belts run east; an inserter's direction is where it picks up from.

Usage: python tools/flow/make_scenarios.py [name ...]
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import os
import pathlib
import sys

os.environ.setdefault("LB_INSTANCE", "t")

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

ROOT = _paths.ROOT
OUT = ROOT / "tools" / "scenarios"

HELPERS = """
local s = game.surfaces.nauvis
local O = { x = 2000, y = 2000 }
local function at(x, y) return { O.x + x, O.y + y } end
local function make(name, x, y, extra)
  local spec = { name = name, position = at(x, y), force = 'player' }
  for k, v in pairs(extra or {}) do spec[k] = v end
  local e = s.create_entity(spec)
  if not e then error('could not build ' .. name .. ' at ' .. x .. ',' .. y) end
  return e
end
local function belt(x1, x2, y, name, dir)
  for x = x1, x2 do make(name or 'transport-belt', x + 0.5, y, { direction = dir or defines.direction.east }) end
end
local N, E, S, W = defines.direction.north, defines.direction.east, defines.direction.south, defines.direction.west
-- a cell at x: inserter from the top belt into the machine, inserter from it onto the bottom belt, a pole
local function cell(x, recipe, machine, in_inserter, out_inserter)
  make(in_inserter or 'inserter', x + 1.5, 1.5, { direction = N })
  make(machine or 'assembling-machine-2', x + 1.5, 3.5, { recipe = recipe or 'iron-gear-wheel' })
  make(out_inserter or 'inserter', x + 1.5, 5.5, { direction = N })
  make('medium-electric-pole', x + 3.5, 2.5)
end
local function power(x)
  make('electric-energy-interface', x - 2, 3)
  make('medium-electric-pole', x - 0.5, 2.5)
end
s.request_to_generate_chunks(at(20, 5), 3) s.force_generate_chunk_requests()
for _, e in pairs(s.find_entities_filtered({ area = { at(-12, -6), at(60, 20) } })) do if e.type ~= 'character' then e.destroy() end end
s.build_checkerboard({ at(-12, -6), at(60, 20) })
"""

SCENARIOS = {
    # One input belt for more machines than it carries: the first machines take first, the last ones wait (the belt, not the machines).
    "belt_order": """
power(0)
belt(0, 40, 0.5) belt(0, 40, 6.5)
for i = 0, 8 do cell(2 + 4 * i) end
""",
    # The machines put more on the output lane than it carries (the inserters drop on the far lane): the output lane is full.
    "full_output_lane": """
power(0)
belt(0, 40, 0.5, 'fast-transport-belt') belt(0, 40, 6.5)
for i = 0, 8 do cell(2 + 4 * i) end
""",
    # The inserters are too slow for an assembling machine 3: plates come in slower than it would use them.
    "slow_inserters": """
power(0)
belt(0, 20, 0.5) belt(0, 20, 6.5)
for i = 0, 3 do cell(2 + 4 * i, 'iron-gear-wheel', 'assembling-machine-3', 'inserter', 'fast-inserter') end
""",
    # Both sides at their limit at once: two inserters bring 2 plates a craft as fast as one takes 1 gear a craft out. Neither alone helps.
    "two_limits": """
power(0)
belt(0, 12, 0.5) belt(0, 12, 6.5)
make('inserter', 2.5, 1.5, { direction = N })
make('inserter', 3.5, 1.5, { direction = N })
make('assembling-machine-3', 3.5, 3.5, { recipe = 'iron-gear-wheel' })
make('inserter', 3.5, 5.5, { direction = N })
make('medium-electric-pole', 5.5, 2.5)
""",
    # A splitter sends half of the plates on along another belt: the cells get half of what the belt brings.
    "splitter_shared": """
power(0)
belt(-8, -2, 0.5)
make('splitter', -0.5, 0, { direction = E })
belt(0, 30, -0.5) belt(0, 30, 0.5) belt(0, 30, 6.5)
for i = 0, 5 do cell(2 + 4 * i) end
""",
    # Too few makers of an intermediate: one gear machine puts gears onto the plate belt for four belt machines further on.
    "too_few_makers": """
power(0)
belt(0, 30, 0.5) belt(0, 30, 6.5)
make('inserter', 2.5, 1.5, { direction = N })
make('assembling-machine-2', 3.5, 3.5, { recipe = 'iron-gear-wheel' })
make('inserter', 4.5, 1.5, { direction = S })
make('medium-electric-pole', 5.5, 2.5)
for i = 1, 4 do cell(3 + 4 * i, 'transport-belt') end
""",
}


def main() -> int:
    names = sys.argv[1:] or list(SCENARIOS)
    OUT.mkdir(parents=True, exist_ok=True)
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        for name in names:
            body = SCENARIOS[name]
            built = game.run(HELPERS + body + """
local stack = game.players[1].cursor_stack
game.players[1].clear_cursor()
stack.set_stack({ name = 'blueprint' })
stack.create_blueprint({ surface = s, force = 'player', area = { at(-10, -4), at(58, 18) } })
stack.label = '%s'
helpers.write_file('scenario.txt', stack.export_stack(), false)
game.players[1].clear_cursor()
rcon.print('ok')""" % name).strip()
            if built != "ok":
                print(name, "FAILED", built[:300])
                continue
            text = (t.ITEST / f"data{t.SUFFIX}" / "script-output" / "scenario.txt").read_text().strip()
            (OUT / f"{name}.txt").write_text(text + "\n")
            print(name, "written", len(text))
    finally:
        rcon.close()
        t.stop_server()
        pt.stop_old_clients()
    return 0


if __name__ == "__main__":
    sys.exit(main())
