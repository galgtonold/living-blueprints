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
The lanes must form a graph without loops (a loop raises an error).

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

Still to check as they come into use: a splitter with two inputs, input priority, an underground belt or a curve changing nothing, red / blue / turbo lanes (the table 7.5 / 15 / 22.5 / 30 is
from the belt speeds), mixed lanes merging on a full lane (here the main lane went first, but the shares of a mix were not measured), and the real rates of inserters.

(A game with nobody in it is paused, so the check lets a player join as the other tests do.)

## Left out on purpose, for now

Loops of belts, mixed lanes that clog on an item nobody takes, inserter timing (a fixed rate stands in), curves, power (assumed full), circuit logic, trains, robots, and fluids.

## The adapter

`runtime/flow_graph.lua` reads an area of a surface into the graph (`flow_graph.build`) and gives the answer back by tile (`flow_graph.solve`:
`tiles["x,y"] = {left, right}` with `flow` and `up_to`, the `ends` of belts that nothing reads, the `machines` with crafts and what holds them
back, and `notes` for what was not counted). Belts, curves, side-loads (both lanes of the side belt land on the near lane), undergrounds,
splitters (priority, filter, two inputs), the mod's supplies and drains, inserters between belt and machine (a fixed rate by kind, stack
bonus included, both lanes of a belt sharing it; a drop goes on the far lane) and machines (speed and productivity as the game reports
them, so modules and beacons count) are understood. `tools/flow_test.py` builds layouts and checks the answers; the rates of real inserters are
still an estimate.

## Next

The display at the ends of belts ("arriving", with "up to" beside it), then the rest of the checks above.
