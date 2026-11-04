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

A *round* works out what flows when every machine is offered a given number of crafts a second. It has three passes:

1. a potential pass: what could reach each lane;
2. a backward pass: what the nodes after each lane could still take, as a limit per item and a limit on the lane's total. A dead end takes
   nothing. Where several things draw on one limit (the taps that feed one machine, the two sides of a join, the side lane of a merge) each
   gets what the others left, as the last round found it. The taps of one machine share what it wants fairly (water-filling over what could
   reach each of them); the taps of one inserter share its rate in the proportions of the recipe;
3. a forward pass: what really flows. A splitter shares evenly with the overflow going where there is room, priorities and filters apply, a
   side-load puts the lane on the upstream side of the belt it loads onto first (measured) and the other gets what is left.

A loop of lanes is cut open at one lane and started from what it would carry if nothing held it back.

The *machines* are settled one after the other in the order the items meet them, so that an upstream machine takes what it needs before one
downstream, as a belt does. Each is offered all it can do while the others keep what they have; what it then gets of its scarcest ingredient
and can place is what it does. That is offered again until it is something the machine really gets (machines that share an inserter or a belt
only claim a share). The sweeps alternate direction and repeat until nothing moves. The whole is then tried a second time from the state in
which every machine is offered everything at once, and the better result is kept (the one that holds together, then the one with more crafts),
because machines that hold each other down have more than one steady state and the belts reach the highest.

This is a heuristic: it is not proven to find the highest steady state, and in rare layouts (mixed lanes jammed by a dead end) the answer
depends on the order in which the parts were declared. `result.lost` lists where items went in and did not come out, where a dead end
received flow, and machines whose balance does not hold; `result.notes` says `unsettled` when the iteration did not settle or its budget
(`options.work`, in node-rounds, used by the editor) ran out. In both cases the editor shows the figure with a `~`.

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

A second round (all further rules held, 26 of 26 in the script):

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
| A side-loading belt with both lanes full: only its upstream-side lane gets on (the lane further against the direction of the belt it loads onto); the other gets what is left | iron 7.51 alone; iron 3 + copper 4.5 |
| An underground exit into a turned belt, and a splitter output into a lone turned belt, keep the lanes (a curve) | 3.01 / 3.99; 1.5 left |

The adapter's inserter rates are these measured figures (a stack bonus multiplies them). A loop takes several rounds of itself to fill, so it only agrees with the model after a while:
a loop of a splitter and a side-load carrying 4 a second settled at 2 and 2 on the two lanes after about 90 game seconds.

(A game with nobody in it is paused, so the check lets a player join as the other tests do.)

## The adapter

`runtime/flow_graph.lua` reads an area of a surface into the graph (`flow_graph.build`) and gives the answer back by tile (`flow_graph.solve`:
`tiles["x,y"] = {left, right}` with `flow` and `up_to`, the `ends` of belts that nothing reads, the `open_ends` (ends that take everything), the
`machines` with crafts and what holds them back, `lost`, `approximate` and `notes` for what was not counted). It understands belts, curves,
side-loads (both lanes of the side belt land on the near lane, the upstream-side lane first), undergrounds (paired geometrically: the game
does not say which exit an entrance has), splitters (priority, filter, two inputs), the mod's supplies and drains, inserters between belts,
machines and chests (a rate by kind, stack bonus included, both lanes of a belt sharing it; a drop goes on the far lane), machines (speed and
productivity as the game reports them, so modules and beacons count), chests (one pass-through "machine" per item that can reach it; an
infinity chest with a filter a source or a drain; a chest nothing takes from a drain), requester chests fed from provider chests by robots
(counted as instant and unlimited, in one network), and two stores joined by an inserter over a lane of their own. An open belt end takes
everything (it hands its items on to the rest of the factory) unless something stands in its way.

## Left out on purpose

Fluids, power (assumed full), circuit conditions, trains, mining, burner fuel (assumed supplied), a side-load onto an underground belt (not
counted), an inserter at a splitter or supply (not counted), robot travel time and robot counts, belt stacking, inserter quality, buffer and
storage chests as providers, furnaces that have not smelted yet (no recipe to read), and what a machine's inserters pick among several
ingredients on a mixed lane (taken as proportional). Each of these that the adapter meets is named in `notes`.

## Validation on blueprints

`python tools/flow_fetch_blueprints.py` collects blueprint strings from factorioprints.com into `.itest/flow_blueprints` (not committed),
`python tools/flow_validation.py [--load F] [--only KEY ...] [--match TEXT]` builds each one in a test game, enables the recipes, powers every
electric network, fuels burner machines, puts a supply on every belt input (as full as the belt takes, or `--load F` of its lane capacity)
and a drain on every open end of the model, brings machines that the model says cannot get rid of their products to that state, runs for a
minute of game time to settle, measures two consecutive minutes (the difference between them is printed as `drift`) and holds the model's
figures against them: what arrives at every exit, item by item, and the crafts of every machine (as crafts that went somewhere, so that
products piling up in a machine do not count). `python tools/flow_trace.py KEY LABEL` counts the items on every lane of every belt tile and
prints a map of where the model and the game differ, which is how the larger differences below were tracked down.

Results (worst relative error over any single exit and item; crafts of a recipe summed over its machines):

| Set | Designs | every exit within 5% | recipe crafts within 5% |
|---|---|---|---|
| Belt balancers (factorioprints "Complete Belt Series"), full inputs, no machines | 40 | 35 | (no machines) |
| Other designs, full inputs: belt-only (7), no machine running in game or model (14), machines running (10) | 31 | 25 | 25 |
| The 10 designs in which machines run, full inputs: tiered smelters (2), modular green circuits, mall, Red/Green science (2 sets), Ideal smelting steel, military science, a science block | 10 | 5 | 5 |
| the same designs with inputs at 60% of the belt (8 run so far) | 8 | 3 | 3 |

So the honest reading is: the belt side (splitters, side-loads, undergrounds, lanes, priorities, speeds) is validated on 40 + 7 designs
(35 and 6 of them within 5% on every single exit and item); the machine side is validated on 10 designs, and there it agrees for half of
them. 14 of the 31 "machine" designs have no machine running in the game as set up (smelting columns need ore, not plates), which the
model and the game agree on, but which says nothing about machine rates; they are listed as idle.

Where the model does not match (each was looked into; except modular green circuits the solver reports no inconsistency, the answers are
consistent but different):

* Unbalanced balancers (3 to 2, 4 to 5, 5 to 3, 5 to 4, 5 to 1): which output belt gets which item differs, the totals are right.
* The tiered stone-furnace smelter (two copies): steel output and crafts match (to 2%), but the iron left over at the exits is 18-20% off
  at full inputs (the design is also unsteady: the two measuring minutes differ by more than 5%), and at 60% the model leaves iron at the exits
  where the game uses it all. Its input end is a loop of splitters, undergrounds and a west-facing splitter.
* Modular green circuits at full inputs: the model finds a lower steady state than the game (circuit makers 0.3 against 1.5 crafts a
  second). The makers hand cable to the circuit makers by inserter and put circuits on a belt whose lanes are completely full of plates;
  in the game the circuits displace plates (the test supply is not perfectly compressed), in the model plates go first. At 60% inputs the
  recipe sums agree (0%) and the worst exit is off by 9%.
* Production mall: the model has the gear assemblers output-blocked where the game runs one; Red/Green science and the military
  science block: a gear/belt assembler pair and a magazine line differ; not understood.
* Inserters pick among belt lanes and machines by timing: the model shares evenly, so the individual machines of a symmetric block differ
  from the game by up to a quarter while their sum over the recipe agrees.
* A drop onto a belt lane that is completely full gets nothing in the game and in the model (measured), but a lane that is merely very full
  behaves less sharply in the game; the test supplies fill lanes completely, which is harder on the model than a factory is.

The comparison is made by `tools/flow_validation.py` (about 10 minutes for a full pass at the game's top speed; `--quick` for a handful of
designs; the measured numbers are kept in `.itest/flow_truth` by set-up, so only changed set-ups are run again: `--remeasure` forces it) and
summarised with `tools/flow_report.py`. `tools/flow_dump.py` writes a design's graph as Lua so a difference can be replayed away from the game.
