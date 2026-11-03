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

## Assumptions to check against the game (not yet done)

These are the rules the tests encode from memory of how Factorio behaves; each should be confirmed once on the headless server before the model is trusted on real designs.

1. A splitter shares each lane evenly and passes the overflow to the side with room; priority fills one side first.
2. A side-load fills only the near lane, and the main lane keeps its flow (the side lane fills the gaps).
3. An inserter drops on the far lane of a belt.
4. Where two sources merge on a full lane, the shares are as the rules above say, not proportional.
5. A lane's capacity is 7.5 / 15 / 22.5 / 30 items a second for yellow, red, blue and turbo belts (half of the belt's speed in items a second).

## Left out on purpose, for now

Loops of belts, mixed lanes that clog on an item nobody takes, inserter timing (a fixed rate stands in), curves, power (assumed full), circuit logic, trains, robots, and fluids.

## Next

The adapter (`runtime/flow_graph.lua`) that reads the built entities of the editing area into this graph, the five calibration checks, and the display at the ends of belts ("arriving", with "up to" beside it).
