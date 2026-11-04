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
(counted as instant and unlimited, in one network), and two stores joined by an inserter over a lane of their own. A belt that simply ends is a dead end: it takes nothing, the belt fills
up and what arrives overflows to wherever else there is room. Only a supply tile at the end (a drain, as Wire up places at an output) takes everything.

## Left out on purpose

Fluids, power (assumed full), circuit conditions, trains, mining, burner fuel (assumed supplied), a side-load onto an underground belt (not
counted), an inserter at a splitter or supply (not counted), robot travel time and robot counts, belt stacking, inserter quality, buffer and
storage chests as providers, furnaces that have not smelted yet (no recipe to read), and what a machine's inserters pick among several
ingredients on a mixed lane (taken as proportional). Most of these that the adapter meets are named in `notes`; not all (a furnace with no recipe, an inserter with no target, loaders and linked belts are skipped silently).

## Validation on blueprints

`python tools/flow_fetch_blueprints.py` collects blueprint strings from factorioprints.com into `.itest/flow_blueprints` (not committed),
`python tools/flow_validation.py [--load F] [--only KEY ...] [--match TEXT]` builds each one in a test game, enables the recipes, powers every
electric network, fuels burner machines, puts a supply on every belt input (as full as the belt takes, or `--load F` of its lane capacity)
and a drain on every open end of the model, brings machines that the model says cannot get rid of their products to that state, runs for a
minute of game time to settle, measures two consecutive minutes (the difference between them is printed as `drift`) and holds the model's
figures against them: what arrives at every exit, item by item, and the crafts of every machine (as crafts that went somewhere, so that
products piling up in a machine do not count). `python tools/flow_trace.py KEY LABEL` counts the items on every lane of every belt tile and
prints a map of where the model and the game differ, which is how the larger differences below were tracked down.

Results, generated from the report files of `tools/flow_validation.py` (`tools/flow_report.py` summarises them) (worst relative error over any
single exit and item; crafts of a recipe summed over its machines):

**Belt balancers** (factorioprints "Complete Belt Series", full inputs, no machines): every exit within 5% in
35 of 40.

**Other designs, full inputs** (23 designs: 0 with no machines, 13 with machines but none running, 10 with machines running)

* belts only: every exit within 5% in 0 of 0
* machines running: every exit within 5% in 6 of 10; crafts of every recipe within 5% in 6 of 10

| Design (machines running / machines) | worst exit | worst machine | recipe sums |
|---|---|---|---|
| Tiered Universal Smelters / Early-Game Universal Stone F (48/48) | 1% | 2% | 1% |
| Tiered Universal Smelters / Early-Game Universal Stone F (48/48) | 1% | 2% | 0% |
| Modular Green Circuits / 6. Green Circuits (10/10) | 58% | 79% | 49% |
| Production Mall for Belts/Inservers/Assemblers  / 7. Log (4/21) | 70% | 100% | 100% |
| 0.15 science setup (All 6 types, 1 pack per second) / Re (1/5) | 2% | 1% | 1% |
| 0.15 science setup (All 6 types, 1 pack per second) / Bl (1/15) | 2% | 0% | 0% |
| Ideal Smelting / Smelting[item=electric-furnace] (5/11) | 2% | 0% | 0% |
| Red and Green Science / 5. Red/Green Science (4/5) | 100% | 37% | 37% |
| Every science at 1 per second from yellow belts / 1 Mili (3/26) | 25% | 100% | 49% |
| Every science at 1 per second from yellow belts / 1 Scie (1/1) | 2% | 1% | 1% |

**Other designs, inputs at 60% of the belt** (14 designs: 0 with no machines, 4 with machines but none running, 10 with machines running)

* belts only: every exit within 5% in 0 of 0
* machines running: every exit within 5% in 5 of 10; crafts of every recipe within 5% in 6 of 10

| Design (machines running / machines) | worst exit | worst machine | recipe sums |
|---|---|---|---|
| Modular Green Circuits / 6. Green Circuits (8/10) | 39% | 100% | 32% |
| Production Mall for Belts/Inservers/Assemblers  / 7. Log (4/21) | 88% | 100% | 100% |
| 0.15 science setup (All 6 types, 1 pack per second) / Re (1/5) | 86% | 100% | 100% |
| 0.15 science setup (All 6 types, 1 pack per second) / Bl (2/15) | 1% | 4% | 0% |
| Compressed Green Circuits / Green Circuits (Compressed) (4/8) | 7% | 100% | 69% |
| Red Circuits / 12. Red Circuits (14/14) | 7% | 9% | 1% |
| Red Circuits / 12. Red Circuits (Blue Belt) (2/14) | 1% | 0% | 0% |
| Tiered Universal Smelters / Early-Game Universal Stone F (48/48) | 1% | 2% | 1% |
| Tiered Universal Smelters / Early-Game Universal Stone F (48/48) | 2% | 2% | 0% |
| Early game smelting / Basic Smelting (20/24) | 3% | 3% | 1% |

Reading it plainly (the claim this supports, and no more):

* **Verified against real blueprints' long-term averages: belts and smelting.** Splitters, side-loads, undergrounds, lanes, priorities and
  speeds agree on 35 of 40 balancers to within 5% on every exit (the other five get the totals right but not which belt gets which item). Both
  48-furnace tiered smelters (fed ore) agree to within 2% on every exit and every machine and 1% on recipe crafts, at full and at 60% inputs;
  "Early game smelting" agrees to 3% at 60%, and an electric-furnace smelter agrees at full inputs. (An earlier version of this test fed plates
  to the smelters, which gave 18-20% errors; that was a fault of the test, not the model.)
* **Not verified: assembler blocks.** Of the designs with several assemblers running, the model matches the game on the two Red Circuits blocks
  (recipes 0-1% at 60%) and not on modular green circuits, the mall, Red/Green science, the military block or the compressed green circuits
  (recipe sums 32-100% off). There are effectively four or five such designs, too few to give a percentage either way. Some runs are also
  unsteady (the two measuring minutes differ by more than 5%), so they are not long-term averages yet.
* Designs with machines but none running (13 at full inputs) are consistent between model and game but say nothing about machine rates.
* Inserter stack bonus: a hand of 2 gives 1.9 times the rate and a hand of 3 gives 2.6 times (measured, calibration script). Larger hands are
  extrapolated (0.6 more per extra item) and not measured.
* Not validated at all: robots, requester/provider/buffer chests, loops that contain machines, fluids. The validation set excludes those on
  purpose (`SKIP_WORDS` in `tools/flow_validation.py`). Chests and machine-to-machine inserters are checked in `tools/flow_test.py` against
  hand-computed figures, not against measurements. "Ideal Smelting steel" dropped out of the set when its input finder stopped seeing its inputs.

Where the model does not match (each was looked into):

* Unbalanced balancers: see above.
* Modular green circuits: at full inputs the model finds a lower steady state than the game (circuit makers 0.3 against 1.5 crafts a second).
  The makers hand cable to the circuit makers by inserter and put circuits on a belt whose lanes are full of plates; in the game the circuits
  displace plates (the test supply is not perfectly compressed), in the model plates go first. At 60% the recipe sums are off by 32% and one machine by 100%.
* Production mall, Red/Green science (also the 0.15 science set at 60%), the military science block and the compressed green circuits at
  60%: a machine or a line differs; not understood.
* Inserters pick among belt lanes and machines by timing: the model shares evenly, so the individual machines of a symmetric block differ
  from the game by up to a quarter while their sum over the recipe agrees.
* A drop onto a belt lane that is completely full gets nothing in the game and in the model (measured), but a lane that is merely very full
  behaves less sharply in the game; the test supplies fill lanes completely, which is harder on the model than a factory is.
* Some designs are also marked approximate by the solver itself (`~`): the modular green circuits and one Red Circuits copy at full inputs.

How the comparison is made, and its biases:

* `tools/flow_validation.py` builds each design in a test game, enables recipes, powers every electric network, fuels burner machines, puts
  a supply on each belt input (what its downstream machines take, as full as the belt takes, or `--load F` of its lane capacity) and a drain on
  every exit found by the game's own finder (a belt or splitter output with nothing in the way that no inserter takes from); every other belt end is a dead end, in the game and in the model, settles it, measures two
  consecutive windows (the difference is printed as `drift`, `UNSTEADY` above 5%) and compares exits item by item and machines as crafts that went somewhere.
* Machines the model calls output-blocked are filled with their products before measuring, so the game does not spend half an hour filling
  them. This pushes the game towards the model's state in designs with more than one steady state; it is a bias.
* The game side is kept in `.itest/flow_truth` by set-up, so only changed set-ups are measured again (`--remeasure` forces it; `--quick` runs
  a handful of designs). The game is run at its top speed, about 29 times real time.
* `tools/flow_trace.py` counts the items on every lane of every belt tile and maps where model and game differ; `tools/flow_dump.py` writes a
  design's graph as Lua so that a difference can be replayed away from the game.
