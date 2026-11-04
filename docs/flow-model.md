# Item flow model (first version)

`core/flow.lua` computes the steady state of items on belts: how much of each item reaches each point when the factory runs for ever. It is pure Lua with no game
calls, tested in `tests/test_flow.lua` (run with `python tests/run_core_tests.py`).

## The graph

A graph is built from lanes (called edges; one lane of a belt, with a capacity in items a second, 7.5 by default) and nodes that read and write lanes:

| Node | Meaning |
|---|---|
| `source` | puts fixed rates in (a supply, or a machine outside the model) |
| `sink` | takes everything that arrives (`drain = true`, the default), or nothing (`drain = false`, a dead end) |
| `tap` | an inserter taking from a lane for a machine: at most its `rate`, at most what the machine still wants |
| `drop` | an inserter putting a machine's output on a lane: at most its `rate`, at most the room in the lane |
| `splitter` | one lane in, two out: even share with the overflow going where there is room; `priority = 1 or 2`; `filter = { item, side }` |
| `merge` | a side-load: the main lane goes first, the side lane fills what is left |
| machine | `inputs` and `outputs` (item -> count a craft), `time`, `speed` (with modules and beacons), `productivity` |

## How it is solved

Every machine starts at full speed. A backward pass finds what each lane could take (a dead end takes nothing, a tap takes what its machine wants), a forward pass finds what
flows given that, and each machine is lowered to what it actually got and could place. Repeated until nothing changes: the highest steady state the factory can keep up.
A loop of lanes is cut open at one lane and solved by repeating until what comes round equals what went in (`result.notes` says `unsettled` when it does not).

## What it reports

`flow.solve(graph)` returns, for every lane, `flow` (what arrives, by item), `total`, `up_to` (what would arrive if the other branches of the splitters took nothing),
`up_to_total` and `capacity`; for every machine `crafts` a second, `max` and `limited_by` (`speed`, `input:<item>`, `output:<item>`).

## Checked against the game

`python tools/flow_calibration.py` builds each layout in a headless test game with the mod's supplies (an item at a rate on a lane) and drains (which count what they take
away), runs it for 15 seconds after a 15 second warm-up, and reads the drains. All nine rules held as the model assumes:

| Rule | Measured |
|---|---|
| A splitter shares a lane evenly (5 a second in) | 2.52 and 2.52 |
| One output full or a dead end: the other gets everything | 4.98 of 5 |
| An output priority sends everything to that side while it can take it | 4.98 and 0 |
| A filter sends its item one way and the rest the other | iron 2.99 left, copper 3.06 right |
| A side-load fills the near lane only (the right lane of an east-going belt coming from the south) | gears only on the right lane |
| The main lane keeps its share, the side lane fills what is left | copper 3.06 kept, gears 4.52 of the 4.5 room |
| A full main lane leaves the side-load nothing | gears 0, copper 7.57 |
| A yellow belt lane carries 7.5 items a second | 7.51 and 7.57 |
| An inserter on the south side drops on the far lane (left lane of an east-going belt) | left only (0.8 a second for a burner inserter from a chest) |

A second round (all 14 further rules held):

| Rule | Measured |
|---|---|
| Two inputs into one open output share it evenly (5 + 5 offered) | 3.75 and 3.81 |
| An input priority on the left takes the left belt first | 4.98 and 2.56 |
| An underground belt keeps both lanes | 3.0 left, 4.05 right |
| A curve keeps the left lane left | 2.98 left, 4.04 right |
| Red / blue lanes carry 15 / 22.5; mixed speeds hold to the slowest | 14.09 of 14; 22.62 of 24; 7.51 either order |
| Inserter, chest to belt / belt to chest | 0.86 / 0.87 a second |
| Long-handed inserter | 1.26 / 1.20 |
| Fast inserter | 2.52 / 2.53 |

The adapter's inserter rates are these measured figures (a stack bonus multiplies them). A loop takes several rounds of itself to fill, so it only agrees with the model after a while:
a loop of a splitter and a side-load carrying 4 a second settled at 2 and 2 on the two lanes after about 90 game seconds.

(A game with nobody in it is paused, so the check lets a player join as the other tests do.)

## Left out on purpose, for now

Mixed lanes (a lane carries one item; the two lanes of a belt can differ), how long a loop takes to fill, inserter timing beyond a fixed rate, power (assumed full), circuit logic, trains, robot travel time and robot counts (robots are taken as instant and unlimited, in one network), mining and fluids.

## The adapter

`runtime/flow_graph.lua` reads an area of a surface into the graph (`flow_graph.build`) and gives the answer back by tile (`flow_graph.solve`:
`tiles["x,y"] = {left, right}` with `flow` and `up_to`, the `ends` of belts that nothing reads, the `machines` with crafts and what holds them
back, and `notes` for what was not counted). Belts, curves, side-loads (both lanes of the side belt land on the near lane), undergrounds,
splitters (priority, filter, two inputs), the mod's supplies and drains, inserters between belt and machine (a fixed rate by kind, stack
bonus included, both lanes of a belt sharing it; a drop goes on the far lane) and machines (speed and productivity as the game reports
them, so modules and beacons count) are understood. `tools/flow_test.py` builds layouts and checks the answers; the rates of real inserters are
still an estimate.

## Next

Loops are solved by cutting each one open at a lane and repeating until what comes back equals what was put in. Chests are one pass-through
"machine" per item, an infinity chest with a filter a source or a drain, a requester chest takes from the provider chests at once, and
two stores joined by an inserter (machine to machine, chest to machine ...) go over a lane of their own that has room for just that.

## Validation on blueprints

`python tools/flow_fetch_blueprints.py` collects blueprint strings from factorioprints.com into `.itest/flow_blueprints`, and
`python tools/flow_validation.py` builds each one in a test game, puts a supply on every belt input and a drain on every exit, runs it for a
minute of game time, and holds the model's figures (what arrives at each exit, crafts of each machine) against what was measured.
`python tools/flow_inspect.py KEY INDEX` prints the model's flow per tile of one blueprint, to see where a figure goes wrong.

