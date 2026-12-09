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

A loop of lanes is cut open at one lane and started from what it would carry if nothing held it back. Each round goes once round it, from what the round before left where it is cut. Three rules keep that true to the long run:
in a graph with loops a machine puts down no more than what it took in the round lets it make (offered more than it gets, as in a turn, it
made the rest of nothing, and the loop carried it on: three wood makers that get back 99 saws of 100 kept their loop full with no saw maker);
a round asked again is made again while what goes round the loops still moves; and a settling ends only when the loops stand still too (or
come back to where they were two sweeps before: the turns top a full loop up a little and the sweeps after take it off again). A loop fills
or runs dry one lap a round, so a loop that loses 1 in 100 takes a few thousand rounds to empty. Checked in `tools/flow/settle_cases.py`: a
catalyst that comes back 99 or 90 times in 100 (topped up by a saw maker: as much as the loop loses; none: nothing runs; the saws sent to a
belt that ends: nothing runs), and ore grades with byproducts going back to the start. The cases use filter inserters; an inserter that puts
everything a machine makes onto a closed loop fills it with the main product, which jams it, as in the game. A closed loop jams in the game when something tops it up faster than it loses: a
saw maker on the saw loop, or a supply side-loaded onto a loop of ore that machines give back. Full, the top-up takes the gaps that the
machines putting the item back need; they keep it in their output and stop, and so does everything (after an hour of game time every
machine stood still, the loop packed). The long-run balance would have the top-up held to what the loop loses; the model instead finds,
after settling, a machine that only makes the item and is held back by room on a loop with no drain for it, where other machines put it
back (`loop_locks`), and settles again with those machines at nothing. A top-up short of something else (a saw maker with too little iron)
does not jam it, and runs at what the loop loses. Checked in the game by `tools/flow/loop_validation.py`: the designs are built from the recipes of a
test-only mod (`tools/test_mod/lb-test-recipes`, in instance r: .itest/mods-r), run through `tools/flow/flow_validation.py` for an hour of game time,
and all five agree with the model (the two topped-up saw loops and the ore grades jam; a saw loop with no saw maker stands still; saws sent
out of the design keep one plank maker going at what the saw maker makes).

Before the settling, the machines that cannot run in the long run at all are found (`dead_machines`): one an ingredient can reach from no
supply and no machine that runs, or whose products can reach no way out (a drain, or a machine that runs and takes them; a chest nothing can
take from fills up, so does the end of a belt). Whether, not how much, so a belt shared with other machines cannot make a machine look dead;
repeated until no more are found. They start at nothing and get no turn. Machines in a production ring (one makes what another takes and so
on round to itself, by recipe) are left to the settling. A mall whose chain of chests could not run anywhere slid there one machine at a time
over thousands of rounds and showed the figures of wherever the budget stopped it; found at once, it settles in a few dozen.

The *machines* are settled one after the other in the order the items meet them, so that an upstream machine takes what it needs before one
downstream, as a belt does. Each is offered all it can do while the others keep what they have; what it then gets of its scarcest ingredient
and can place is what it does. That is offered again until it is something the machine really gets (machines that share an inserter or a belt
only claim a share). The sweeps alternate direction and repeat until nothing moves. The whole is then tried a second time from the state in
which every machine is offered everything at once, and the better result is kept (the one that holds together, then the one with more crafts),
because machines that hold each other down have more than one steady state and the belts reach the highest.

Shortcuts that give the same answer with less work (a row of machines on a belt, such as a stack of furnaces, is the common case):

- A part where every machine runs at full speed when all of them are offered everything at once is done after that one round.
- A part with no loop and no splitter, where no machine is fed over a lane that ends in a dead end, depends only on the machines before it
  on its belts. Its machines are swept once, in that order. The sweep back and the second try from the all-at-once state are skipped,
  because each would find the same state. A machine short of room for what it makes still gets the sweep back.
  That one sweep is done in batches: a round at what every machine is offered settles every machine whose machines before it are settled,
  that gets what it is offered, and that could not get more. It runs at full speed, or none of an ingredient gets past its inserters
  (in the potential pass, which a dead end does not cut short), or its inserters move all they can. The others are offered what they got,
  or everything again when they got all they asked. The first machine not settled after three rounds gets a turn of its own. A stack of
  furnaces is settled in a few rounds, however long it is.
- The second try is also skipped where it would start from the state the first one settled in.
- A round asked for with the same offers as the round just made (a machine offered everything, right after the one before it settled) is
  taken from that round.

This is a heuristic: it is not proven to find the highest steady state, and in rare layouts (mixed lanes jammed by a dead end) the answer
depends on the order in which the parts were declared. Known to fail: machines that hold each other down (a belt maker whose belts go only by
inserter into the makers that use them, which wait for those belts) on a belt they share with machines before them (gear makers that take
the iron first when everything runs). Settled one at a time they slide down together, and never back up; lowered all at once from full speed
the shared belt starves them at once. The early-game logistics mall of the corpus falls toward nothing as the budget grows, where in the game
(and in the long run, its end products going into chests nothing takes from) that chain keeps running. Moving such groups together while
keeping the belt order needs a different way of settling; tried and taken out again: groups found by what limits each machine (the
reasons do not show the holding), and a third try lowered from full speed (the shared belt). After three sweeps of a settling a machine moves only half of the way to its new rate: two makers that hold each other down otherwise swing between full speed and nothing, as they do in the game, and the settling never ends (the pairs of `tools/flow/settle_cases.py` now settle at their long-run answer; the case with four items sharing belt sides still falls to nothing, even started from its answer - left as it is, several items on one side of a belt being rare - and the loops now reach theirs, see "A loop of lanes" above). `result.lost` lists where items went in and did not come out, where a dead end
received flow, and machines whose balance does not hold; `result.notes` says `unsettled` when the iteration did not settle or its budget
(`options.work`, in node-rounds, used by the editor) ran out. In both cases the editor shows the figure with a `~`.

## What it reports

`flow.solve(graph)` returns, for every lane, `flow` (what arrives, by item), `total`, `up_to` (what would arrive if the other branches of the splitters took nothing),
`up_to_total` and `capacity`; for every machine `crafts` a second, `max` and `limited_by` (`speed`, `input:<item>`, `output:<item>`).

## Checked against the game

`python tools/flow/flow_calibration.py` builds each layout in a headless test game with the mod's supplies (an item at a rate on a lane) and drains (which count what they take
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
| A belt side-loading onto an underground entrance (exit): only its lane on the open side gets in (the upstream side for an entrance, the downstream side for an exit), on the near lane of the main belt | copper 3.01 or gears 3.01, not both; both items on a plain belt |
| An inserter beside a splitter takes from the belt of its half, after the split, from the lane nearest to it | iron on that output 1.53 -> 0.8, the other output and lane unchanged |
| An inserter takes from the lane nearest to it first; two inserters feeding a machine each serve the items of their near lane | the Red/Green science machines take all plates from one lane |
| An electric mining drill gives 0.5 ore a second (0.6 with +20% productivity); from the side of a belt on the near lane, from the end on the right lane | 0.5 / 0.6; left, right, right |
| A drill on two ores gives them in the proportions of their tiles, over a long time (in turns, so short windows show long runs of one ore) | 38% copper over 8 minutes on 40% of tiles |
| A stone furnace burns 0.0225 coal a second while it smelts (90 kW, 4 MJ a coal) | 0.0217 measured |
| Fluids: a machine takes what a recipe needs from the network it is joined to; water at 25 a second fills 0.5 barrels a second; 10 gas a second makes 0.5 plastic crafts | barrels 2.5 of 3 empty ones left on the belt; plastic 1.0 a second |
| A pumpjack pumps its spring's yield (10 crude oil a second on a full spring); an assembling machine filling crude-oil barrels on it fills 0.2 a second | barrels 2.8 of 3 empty ones left on the belt |
| A boiler burns 1.8 MW (0.45 coal a second) for 60 steam a second; the steam is taken to be used, as steam engines and turbines are not modelled | coal 0.55 of 1 a second left on the belt |

The adapter's inserter rates are these measured figures (a stack bonus multiplies them). A loop takes several rounds of itself to fill, so it only agrees with the model after a while:
a loop of a splitter and a side-load carrying 4 a second settled at 2 and 2 on the two lanes after about 90 game seconds.

(A game with nobody in it is paused, so the check lets a player join as the other tests do.)

## The adapter

`runtime/flow/flow_graph.lua` reads an area of a surface into the graph (`flow_graph.build`) and gives the answer back by tile (`flow_graph.solve`:
`tiles["x,y"] = {left, right}` with `flow` and `up_to`, the `ends` of belts that nothing reads, the `open_ends` (ends that take everything), the
`machines` with crafts and what holds them back, `lost`, `approximate` and `notes` for what was not counted). It understands belts, curves,
side-loads (both lanes of the side belt land on the near lane, the upstream-side lane first; onto an underground entrance or exit only one lane
of the side belt gets in, the one on the open side of the tile: measured), undergrounds (paired geometrically: the game does not say which exit an
entrance has), linked belts (an entrance hands over to the exit it is paired with, wherever that is), splitters (priority, filter, two inputs; an inserter beside one takes from the belt of the half next to it, after the split: measured), the mod's
supplies and drains, inserters between belts,
machines and chests (a rate by kind, stack bonus included, both lanes of a belt sharing it; a drop goes on the far lane), machines (speed and
productivity as the game reports them, so modules and beacons count), chests (one pass-through "machine" per item that can reach it; an
infinity chest with a filter a source or a drain; a chest nothing takes from a drain), logistic chests with robots counted as instant and
unlimited (a provider chest hands on to the requester chests of the design what they ask for, and is otherwise a chest like any other; a
requester chest whose item no provider of the design holds gets it from outside), and two stores joined by an inserter over a lane of their own. Inserters have filters (white or black list), take from the lane nearest to them
first, and share their rate over what the machine asks of them. Mining drills are machines with no ingredients: the cycle is the mining time of
what is under them (averaged by tiles) over the mining speed, the products times the productivity, and what they mine goes on the lane of the
drop point (the lane next to the drill when it drops from the side, the right one from the end) or straight into a machine or chest. Burner
machines (furnaces, burner drills) burn fuel as an ingredient (power times the time of a craft, over the energy of the fuel and the machine's
efficiency: 0.072 coal a plate in a stone furnace) when an inserter brings them something that burns; with none on any belt or in any chest they
are taken to be fuelled by hand, unless all they can burn spoils (a biochamber's nutrients): then the fuel is an ingredient nothing brings, and they
do not run. One that gets its fuel back from what it makes (a loop) runs as if it had been filled once. An inserter that drops onto the ground
where another picks up hands its items over to it: the two are one move. Items standing at a belt end are taken first come, first served: from
the inserter nearest the end that takes them back, as many spoil a second as stand there over their life less what is taken (none when they are
taken faster), and those past it all spoil, as do the few at the front of its own tile that it never reaches: it takes those nearest it, just come
(three of four with a hand of 1 or 2, two with 3, one with 4 to 6, none with 8 or a bulk inserter's 4; `flow_graph.front_standing`). Fluids are networks: the pipes the game joins are one network, infinity pipes and offshore pumps supply it (at
their rate, or without limit), machines that make a fluid put it in and machines that take it draw from it, and what nobody takes backs up, so
producers are held to what is used; something the model does not know in a network (a pumpjack, a boiler) is assumed to supply whatever is asked. A belt that simply ends is a dead end: it takes nothing, the belt fills
up and what arrives overflows to wherever else there is room. Only a supply tile at the end (a drain, as Wire up places at an output) takes everything.

Items of a quality are items of their own (`runtime/base/item_key.lua`: "iron-plate" for a normal one, "iron-plate@rare" for a rare one, shown with the
quality in its icon): a machine's recipe quality is the quality of its ingredients, and its products are spread over that quality and the better
ones by its quality chance (the game's `effects.quality`; one tier better at the chance, each tier after that a tenth as often: measured in 2.1,
four quality modules 3 gave 89% normal, 9.75% uncommon, 0.9% rare, 0.1% epic gears, the same for a recycler), never past the best quality the
force has. A furnace smelts at the quality of what it is given. Filters of inserters and splitters compare quality as the filter says (=, >, <,
>=, <=, !=; none: every quality); a filter of a quality alone, with no item, takes every item of that quality (an upcycling loop's
"legendary only" inserter). An inserter from a belt to a belt is a splitter on each lane it reaches, whose filtered side is its hand and may
overflow (what it does not pick up goes on along the belt), the two lanes joined at its rate, the near one first, and its hand side-loaded onto
the lane it drops on (or taken away on a drain). A product's average amount counts 2.1's `extra_count_fraction` (a gear recycles to half a plate).

A recycler takes whatever reaches it that it can recycle, each item of each quality with a recipe of its own: each is a machine, and they share
the recycler's time through a lane of their own that carries its seconds of work (as many a second as its speed). How busy it is is what its
recipes take of that time. What a recycler makes is put down (in front of it, as a drill does, or by its inserters) by a twin of each recipe
that follows it (`Graph:follow`): a machine with no ingredients that makes as many crafts as the recipe did when the graph was last solved; the
graph is solved again until that holds still (two or three times for a loop that gives back a quarter of what goes round it). Solved in one go
with an upcycling loop closed (the plates the recycler gives go back to the assembler that makes the gears it takes), the settling lowered each
machine of the loop for the next until all stood still at nothing. A twin's products are put down item by item as far as there is room for
each; what finds no room on the lane at all (more than the lane can take, or a lane a supply keeps packed, where a belt fed from a supply with
nothing taken off before the drop has no gap) holds the recipe it follows back, between rounds, to what fits. Still without room once held
back, the room shrinks with what it does, and it is shown locked up (stopped, "no room for ... on its belt"). A loop whose returning items
are only short of what the recycler takes of them item by item is not counted as locking up (its time is shared first come, so such a
shortfall is as often the model's as the game's). A recycler takes one item at a time and keeps taking it while it comes: when one of
its items comes from a supply that keeps its lane packed, its slot never runs empty, and it takes nothing else (`Graph:one_at_a_time`, applied in
`flow.trap`): what comes back to it then only leaves by a drain, and with none it fills its lane and the recycler stops (as the game does: a scrap
loop and an iron plate loop with their input belt ending in nothing both stood still after a few hundred crafts). An inserter that carries several
items from one machine to another (a bulk inserter moving chests of every quality to a recycler) shares its hand among them by what the machine
makes of each; in turn, its first item took all of it, and the machine stood still for the others. Known: where the recycled items come onto the lane near the inserters of a machine that has two, the
inserters are counted to take about half of them from it (the share of a near lane among inserters is worked out from what reached it in the
last round); the rest is not counted, so the supply of the plates is shown too high (3.6 a second, not 3.19, in `tools/tests/quality_test.py`) and
what leaves the loop a quarter too low. Items that are put where nothing ever takes them away (`flow.trap`, before the solving: what can be taken off each lane further
on, and what can reach it) fill the belt in the game: an inserter between belts that would put such an item down jams, and a machine that
follows another (a recycler) and makes an item none of its inserters can get away stops, and the one it follows with it. The editor names
the item at the inserter or machine. A steel chest loop that sent uncommon plates back to an assembler set to normal ran at 0.38 crafts a
second at first in the game, 0.08 after ten minutes, on its way to standing still; the figures show it standing still.

## Freshness

`core/freshness.lua` takes the solved graph and says how spoiled each item is where it goes: a fraction, 0 fresh and 1 spoiled, carried
by item along the lanes in the order they feed each other. A supply puts its items on at the freshness set in its window (100 % unless
changed); the editor shows it on the supply's Freshness slider, shown only for items that spoil.

- A lane adds the time an item takes to cross it over the item's life (`get_spoil_ticks`). An underground counts its length, a supply tile nothing.
- A lane backed up from where it is taken off (no room left, carrying less than it could and less than its sources bring) moves as much more
  slowly as it carries less: a lane taking 1 of the 7.5 it could takes 7.5 times as long. A machine that takes all its lane brings leaves it moving freely.
- A machine's input holds `1 + ceil(1.166 / cycle)` crafts; an item waits about all but half a craft of that when the machine runs at speed
  or is held back by its output, half a craft otherwise. A product starts at the count-weighted average of its spoiling ingredients (as the game
  does: 15 mash at 60 % spoiled and 12 jelly fresh make bioflux at 33.5 %), ages through the craft and, when the output holds it back, while it waits.
  Its fuel passes nothing on, however spoiled (a machine's `burns`: nutrients from bioflux are as spoiled as the bioflux, not as the nutrients
  the chamber burns).
  It also waits for the inserter that takes it out (`product_wait`, by Little's law: what stands in the output over how many are made a
  second): an inserter with a hand of more than one waits for a full hand, so half a hand stands there; held back by room, a product made
  by chance (copper bacteria, one craft in ten) still has a couple standing. Measured: 1.6 bacteria stand behind a hand of three, they leave
  30 % spoiled, the figures 27 %; 2.1 behind a slow inserter, 49 % against 50 %. A hand that takes longer to fill than the products last
  never fills: they spoil in the output, and what leaves turns on the lane the inserter puts it on, after that inserter (bacteria behind
  a hand of eleven: the game's first furnace beside their belt smelted all the ore, and so do the figures).
  An arm never takes more than the machine's output holds (as many crafts as its input holds): the machine stops with its output full and
  the arm takes what is there, so its hand counts as at most that (`flow_graph.held_hands`). A product made by chance that fills the output
  before the arm's hand is full stops the machine each time, until the arm, busy with the other products, has finished its swing and come back
  (one and a half of its swings) and the arm that feeds it has caught up (one of its swings). Measured: copper bacteria behind an arm with a
  hand of ten (the editor's inserter research at 9): the output holds 3, the machine stood 3.3 s every 3 bacteria and made 1.10 crafts a
  second of its 1.25, the figures 1.09; the bacteria left 33 % spoiled, the figures 35 %.
- Each lane carries a spread too: how far its youngest and oldest items are from the average, as a fraction of their life. A product that
  waits for a hand gets that wait (some wait none, some twice as long); a merge keeps the youngest and the oldest of both sides.
  Products the recipe marks `reset_freshness_on_craft` (pentapod eggs, bacteria) come out fresh. Chests pass items on as they came.
- Where an item would spoil completely on its way, the editor names it under the production figures ("spoils on its way through the blueprint", or "in a machine before it is used").

Measured with `tools/tests/freshness_test.py`: a free yellow belt and a packed red belt behind a yellow one within 1 %; a biochamber held back by its
input 14.0 % against 14.4 % in the game, held back by its output 24.8 % against 25.9 %.

Items that spoil turn into what they spoil into (the game's spoil result, of the same quality), in the flow itself:

- At a belt end, what nothing takes stands and spoils, the front item first: a `spoil` pseudo-machine of the graph takes it off the lane and
  puts its result back, at most as many a second as the standing lane holds over the item's life (four items a tile and lane, back to where
  items are put on it). The inserters all along the standing stretch take from the result too: copper bacteria left standing become copper
  ore for a row of furnaces beside the belt, and a furnace with no recipe is guessed from that ore. What spoils past the inserter nearest the
  end that takes the result has nowhere to go and stands there for good, so only the stretch back from that inserter counts (all of it when
  none takes the result). Those that stand for good (past the nearest inserter, or at the front of its tile) are each replaced, when one
  spoils, by the next that comes, as old as the lane's items where the inserter takes them, so each lasts its life less that age (eggs at the
  front of a supply belt a biochamber takes 0.026 a second from, half aged on their way up: 0.0086 hatch a second, the game 0.0096; counted
  as fresh they read half that). Items a filter splitter keeps off a belt (bacteria behind its spoilage side) do not spoil at its end. Measured: two
  tiles of bacteria behind their supply feed a furnace 0.4 ore a second, the game makes it within 15 %, the same with four more tiles past the
  furnace's inserter; a copper-bacteria blueprint (bacteria, their spoilage to nutrients, their ore to plates) read 0.031
  plates and nutrients a second, the game 0.030 and 0.032 over ten minutes.
- On the way: the reading solves the design once (fully: a quick solving leaves how fast machines take their items, and so how old the
  items of a backed-up belt are, unsettled), finds where each item first spoils on each lane by the figures above, and reads it again with a
  `spoil` pseudo-machine there. With a spread, they turn over a stretch: the oldest where the average plus the spread reaches 1, the
  youngest last; shares of a sixteenth of all of it are gathered into one place, where half of the share has spoiled, which turns that part
  of what the lane carries a second (the rest at the last place). If the furnaces beside such a stretch had no recipe, they are guessed again
  with the places found. Measured: bacteria of 40 % mash behind a hand of three, past three furnaces 8 tiles apart: the game's furnaces
  smelted 34, 41 and 25 % of the ore over 25 minutes, the figures say 50, 30 and 20 %. The inserters along a belt end's standing stretch take its spoil result only after
  their own tap on the passing lane (`spare` taps in core/flow.lua), so ore that spoiled before a row of furnaces goes to the first of them. Mash put on 3 % fresh spoils ten tiles along, and spoilage reaches the
  drain, as in the game.
- A belt end locks: what spoils while it waits stands where the inserters take from, and they take only what their machine uses. Unless
  something along the standing stretch takes the spoil result (a filter inserter taking spoilage away), each item that spoils there takes one
  of the places for good, until the lane holds only spoilage and stops (measured: nutrients on a belt that ends at a biochamber whose output
  stood full waited longer than they keep; their spoilage filled the tile and the chamber never ran again). So when the items there wait
  longer than they keep (what stands back from the nearest taker over what it takes, against their life from the freshest place of the
  stretch), the inserters there take nothing more, and the reading is solved again with the lock (a few times while new ones turn up), as what
  the locked machines took no longer goes. Eggs that hatch leave nothing behind and lock nothing.
- In a machine's input: its inserters keep it filled to the crafts `freshness.buffered_crafts` says, and the items of one kind there share a
  slot that ages as a whole and spoils all at once. A machine that stands (no fuel, another ingredient missing, no water) takes as many a
  second as it holds over the time they keep; one that crafts slowly fewer (the slot grows younger by what it takes: with `c` taken a second,
  `H` held and `L` their life, `c / -ln(1 - cL/H)`), none once it takes them faster than they spoil, and none of the ingredient that holds it
  back (its slot is nearly empty). Nothing is put in again until the output is emptied of what they turned into, so a cycle also takes half
  the time to fill the slot and the time to empty it (30 mash of a bioflux chamber with no jelly: 180 s, 16 and 36, 0.129 a second; the game
  0.13). Fuel that spoils counts too: a biochamber holds about 5 nutrients (its inserter keeps it at that), so with fresh ones they keep
  their 5 minutes. Items taken from where they stand at a belt end keep their whole life there, as their wait on the belt is counted at the
  end already. What they turn into goes into the output, where the inserters that take its products take it
  too (one that hands it straight to a machine only if that machine takes it); with none that can, it stays, and the inserters bring no more.
  A `spoil` pseudo-machine beside the machine, fed by its inserters and emptied by those, after the first solving (`leak:` places of
  `flow_graph.spoil_points`). Measured: two biochambers with no nutrients beside a belt of mash, long-handed inserters taking their
  spoilage: 8 mash each turned to spoilage together every 3 minutes, 0.089 a second for both, the figures 0.089; egg biochambers with no water
  gave 0.37 spoilage a second from the 60 nutrients each held, agricultural science with no nutrients hatched the 2 eggs each held.
  The game counts the crafts a biochamber's own 50 % productivity gives in `products_finished`; the figures count crafts that take ingredients.
- In a chest: its inserters put into the first slot with room and take from the last that holds something, so one slot is filled and
  emptied and, once it stands full, the others stand for good (measured: slot 32 of an iron chest held eggs 5 % spoiled, the 31 before it up
  to 99 %). What goes through is as fresh as it came, as the figures have it. What spoils in the standing slots into something stays there
  (mash became 9 stacks of spoilage and more, and the mash went on through the last slot); what hatches leaves its slot empty, which is
  filled again: a full chest of eggs takes as many a second as its other slots hold over their life (`chest_hold` of the reading; 620 eggs
  over 15 minutes, 0.69 a second). Full: the lane that feeds it stands backed up behind its inserter, or stands at a belt end.
- On a belt loop (lanes that lead back to themselves through belts, splitters and the places of inserters, not through machines): what goes
  round is taken by the inserters along it by chance, so of what comes on, `e = exp(-c L / N)` reach the end of their life before they are
  taken (`c` taken off a second, `N` going round, by flow and crossing time, `L` the life they have left as they come on), and `c e / (1 - e)`
  spoil a second, on the lane where they come on (all `N / L` when nothing is taken). The lanes of the loop are as spoiled as those still good
  there on average. What comes on from a machine held back by room waits there less when spoiling makes room faster, so the spoiling is solved
  where both agree (`loops` of `core/freshness.lua`). A loop that is full is not packed: where items are taken off a gap opens and goes round
  to where they come on, and what spoils takes a place until its filter inserter takes it off, then leaves a gap that goes on from there. So
  it holds fewer by what is taken times the seconds from there to where items come on, and by what spoils times half a lap and the seconds
  from its filter on (a ring of 36 tiles held 128 to 139 nutrients, not 144). The filter is there only once the spoiling is known, so a
  design that spoils on a loop is read once more. Measured: a Gleba book's bioflux row, whose nutrient chamber fills a ring of nutrients that
  ten bioflux chambers burn from, spoiled 1.08 a second to a filter inserter, the figures 0.91 (they aged the ring once round and had none);
  rings of 36 and 72 tiles that four and six biochambers burn from (`nutrient_ring` scenarios): 0.354 and 0.744 a second, the figures 0.36
  and 0.69 (0.42 and 0.87 counted packed). Not so a ring emptied by one inserter that never stops: its swings fall on the same places each lap, which are filled again there
  while the rest stands, and more spoils than this says (0.30 against 0.11). What spoils on a lane is put on it for the inserters further on:
  a filter inserter that takes spoilage off a ring takes it only so.
- An egg that hatches leaves nothing and is named as a warning, under the figures and at the place. Eggs standing on a belt age together and
  hatch together, a batch at a time: over a window shorter than a few of their 15 minutes the game's count is that of one batch or two.

The pseudo-machines are no machines of the figures (not shown, not counted for power or names); the editor labels where something spoils:
one label a stretch ("[bacteria] → [ore]"), under the outlined tile where most of it spoils, and a dot on each other place of the stretch.
A machine whose craft takes an item already spoiled is still only a warning: what the game does with it there is not modelled.

## Left out on purpose

Power (assumed full: a machine without power counts as running), circuit conditions, trains, robot travel time and robot counts, belt stacking,
inserter quality, buffer and storage chests as providers, pumpjacks and boilers (their
fluid networks are assumed to supply what is asked), pipe throughput (a long pipe carries less than a short one), fluid mixing and temperatures,
and what a machine's inserters pick among several ingredients on a mixed lane (taken as proportional). Machine fill times (how long a buffer takes
to fill) are not modelled: the model gives the state that is reached for ever. Most of these that the adapter meets are named in `notes`; not
all (a furnace with no recipe, an inserter with no target, loaders and a side-load onto a linked belt are skipped silently).

## Validation on blueprints

`python tools/flow/flow_fetch_blueprints.py` collects blueprint strings from factorioprints.com into `.itest/flow_blueprints` (not committed),
`python tools/flow/flow_validation.py [--load F] [--only KEY ...] [--match TEXT]` builds each one in a test game, enables the recipes, powers every
electric network, fuels burner machines, puts a supply on every belt input (as full as the belt takes, or `--load F` of its lane capacity)
and a drain on every exit the game's own finder sees (every other belt end is a dead end), brings machines that the model says cannot get rid of their products to that state, runs for a
minute of game time to settle, measures two consecutive minutes (the difference between them is printed as `drift`) and holds the model's
figures against them: what arrives at every exit, item by item, and the crafts of every machine (as crafts that went somewhere, so that
products piling up in a machine do not count). `python tools/flow/flow_trace.py KEY LABEL` counts the items on every lane of every belt tile and
prints a map of where the model and the game differ, which is how the larger differences below were tracked down.

Results (worst relative error over any single exit and item; machines as a share of their maximum; crafts of a recipe summed over its machines).
They come from the report files of `tools/flow/flow_validation.py`; `python tools/flow/flow_offline.py` replays the saved graphs against the saved game
figures without a game, which is how a solver change is tried in seconds.

**Belt balancers** (factorioprints "Complete Belt Series", full inputs, no machines): every exit within 5% in 35 of 40.
The five that miss (3 to 2, 4 to 5, 5 to 1, 5 to 3, 5 to 4) get the totals right but not which belt gets which item.

**Base-game designs, full inputs** (22 designs: 0 with no machines, 14 with machines but none running, 8 with machines running). The assembler and science designs were measured after half an hour of game time with no pre-filling of blocked machines (`--long`); the smelters, which have no buffers, after a minute.

* every exit within 5%: 21 of 22 (machines idle: 14 of 14; machines running: 7 of 8)
* every machine within 5% of its maximum, designs with machines running: 8 of 8; crafts of every recipe within 5%: 8 of 8

| Design (machines running / machines) | worst exit | worst machine | recipe sums |
|---|---|---|---|
| Tiered Universal Smelters / Early-Game Universal Stone F (48/48) | 1% | 2% | 1% |
| Tiered Universal Smelters / Early-Game Universal Stone F (48/48) | 2% | 2% | 0% |
| Modular Green Circuits / 6. Green Circuits (10/10) long | 19% | 0% | 0% |
| 0.15 science setup (All 6 types, 1 pack per second) / Re (1/5) long | 2% | 1% | 1% |
| 0.15 science setup (All 6 types, 1 pack per second) / Bl (1/15) long | 2% | 0% | 0% |
| Red and Green Science / 5. Red/Green Science (4/5) long | 2% | 0% | 0% |
| Every science at 1 per second from yellow belts / 1 Mili (3/26) long | 2% | 2% | 0% |
| Every science at 1 per second from yellow belts / 1 Scie (1/1) long | 2% | 0% | 0% |

**Pyanodon designs, full inputs (instance `p`)** (51 designs: 11 with no machines, 28 with machines but none running, 12 with machines running)

* every exit within 5%: 34 of 51 (belts only: 9 of 11; machines idle: 20 of 28; machines running: 5 of 12)
* every machine within 5% of its maximum, designs with machines running: 5 of 12; crafts of every recipe within 5%: 8 of 12

| Design (machines running / machines) | worst exit | worst machine | recipe sums |
|---|---|---|---|
| Pyanodon Mod Blueprints (discontinued due to changes to (14/40) | 41% | 62% | 1% |
| Jolene's Pyanodon / Niobium concentrate (2/4) | 100% | 100% | 100% |
| Jolene's Pyanodon / Titanium rejects (4/4) | 2% | 2% | 1% |
| Jolene's Pyanodon / Jaw crusher with filter (3/4) | 34% | 1% | 0% |
| Jolene's Pyanodon / Crushed coal (2/2) | 2% | 2% | 0% |
| Jolene's Pyanodon / Copper grade 1 (2/2) | 2% | 2% | 2% |
| Jolene's Pyanodon / Coarse coal (2/2) | 3% | 0% | 0% |
| Jolene's Pyanodon / Crushed quartz (2/4) | 5% | 91% | 1% |
| Jolene's Pyanodon / Cellulose (6/6) | 100% | 100% | 100% |
| Jolene's Pyanodon / Basic substrate (6/6) | 54% | 100% | 54% |
| Jolene's Pyanodon / Filtration media (2/2) | 60% | 64% | 53% |
| Pyanodons Early game Furnace / Stone Burners I/O [item=s (9/9) | 47% | 7% | 1% |

Reading it plainly (the claim this supports, and no more):

* **Verified against real blueprints' long-term averages: belts, smelting and the assembler blocks of the base-game set.** Splitters,
  side-loads, undergrounds, lanes, priorities and speeds agree on 35 of 40 balancers to within 5% on every exit (the other five get the totals
  right but not which belt gets which item). Both 48-furnace smelters (fed ore) agree to within 2%. Of the nine base-game designs with machines
  running, eight agree on every machine to within 3% of its maximum (modular green circuits, Red/Green science, the military block, the 0.15
  science set among them). The production mall agrees too: measured over half an hour of game time with nothing pre-filled, none of its machines runs in the game, as the model says (an earlier 90-second measurement caught chests that were still filling, and its pre-filling borrowed the model's own prediction, which had shown 60% disagreement that was not real).
* **Pyanodon designs (instance `p`, the user's own Py mods): partly verified.** Of 51 designs, only 12 have machines running in the game; the
  rest are idle there too (they need fluids or intermediates the test does not supply, or name recipes this Py version no longer has); the
  model agrees with the game on that (a pass), but it checks no rates. Of the 12, the ore-processing lines with filtered inserters and byproducts (titanium rejects, crushed coal, copper
  grade 1, coarse coal) agree to within 3%; the rest differ (see below). Running Py designs found four faults, all fixed: the model ignored inserter
  filters, inserters that drop on a splitter or on a drain, the 2.1 field for a product's chance (`independent_probability`; before, every
  product was counted as certain), and an inserter's rate being given to the near lane's item first when the machine takes two items by one inserter.
* Designs with machines but none running: the model and the game agree that nothing runs, which is a correct long-run prediction (a design
  that starves or blocks is predicted to starve or block) and counts as a pass. It tests less than a running design, though: no machine rate is
  checked, and where the machines idle only because the test cannot feed them (a fluid or an intermediate it does not supply, a recipe the
  game version no longer has) the design is not exercised the way it would be in a factory.
* Inserter stack bonus: a hand of 2 gives 1.9 times the rate and a hand of 3 gives 2.6 times (measured, calibration script). Larger hands are
  extrapolated (0.6 more per extra item) and not measured.
* Not validated at all: robots, requester/provider/buffer chests, fluids. (Loops that contain machines: five designs of tools/flow/loop_validation.py, see "A loop of lanes".) The base-game set excludes those on
  purpose (`SKIP_WORDS` in `tools/flow/flow_validation.py`). Chests and machine-to-machine inserters are checked in `tools/tests/flow_test.py` against
  hand-computed figures, not against measurements.

Rules found by looking at the game while tracking differences (the calibration script holds the lane preference):

* An inserter takes from the lane nearest to it first, and from the far lane only what the near lane cannot give; where several inserters feed
  one machine, what a near lane cannot give is asked of the far lanes of the others. An inserter that must move two items takes them in the
  proportions the machine asks, whichever lane each is on, up to its rate. (Red/Green science: the machines take all their plates from one lane
  and the neighbouring belt's plates are never touched.)
* Several inserters that put what a machine makes somewhere take it in turns: each gets the same share, one that can take less leaves the rest.
* A machine's chances (`independent_probability`, `shared_probability`) are expected values; filters of inserters (white or black list) limit
  what an inserter takes from a belt, puts on one, or moves between machines.
* An inserter that reaches into two lanes shares its rate over everything the machine takes in the recipe's proportions, also when some item
  is short on its lane (the lane's cap must not change the proportions). The settle then looks, between what a machine got when offered
  everything and what it settles at, for the highest rate at which its inserters can hold (a machine with five ingredients on two belts and one
  inserter: Biological Samples 15% off before, 3% after).
* A furnace that has not smelted yet has no recipe in the game (it takes one from the first ore an inserter puts in). The model solves the
  design without it, reads what arrives on the belts around it and gives it the recipe of the most plentiful item it could smelt.
* Validation: a design that takes more items from outside than its inputs have lanes is supplied as a sushi belt (items take turns on a lane,
  up to three a lane); machines and inserters that no pole of the design reaches get a pole and a source, since the blueprint relies on poles it
  does not contain (Uranium grade 1: idle in the game, now 4 of 4 running and agreeing).
* A machine the sweeps leave above what it can take or place is brought down one at a time, which also removes states where a maker and its
  user each hold the other up on paper.

Where the model does not match (each was looked into):

* Unbalanced balancers (11 of 60 belt designs, found when all 60 were run): the totals agree, but which belt gets which item does not. The game
  gives some exits pure copper and the others a fixed mix; the model gives every exit the same mix. A splitter hands out the items of a mixed
  lane in turn, so what each output gets depends on the order of the items, not only their proportions; the model keeps proportions. Predicting
  it needs a model of the item sequences (a simulation at the level of single items), which is not attempted.
* Modular green circuits: all machines agree to 1%, one circuit exit is 19% off (not understood).
* Not run on purpose: the alien sample block (one belt shared by three ingredients that side-load from two sides, so one never arrives, and its machines burn fuel nothing brings) and the jaw crusher with filter (its inserter filters are set by circuit). Both are skipped by the validation (`EXCLUDED_LABELS`) and the offline comparison.
* Pyanodon (of 129 designs: 85 idle in both, 33 with machines running, 11 skipped for having no input or output; 20 of the 33 agree on every exit and machine to within 5%): the 40-machine alien sample block (belt priority between rows of machines: the model starts the first rows right but blocks two
  machines the game runs), crushed quartz (the totals agree, the game gives the downstream machines more), niobium concentrate (unsteady in the game), jaw crusher with filter (the total is
  right, how one machine's output splits over two exits is not), cellulose (28%), filtration media (54%: a 25-gravel, 30-sand recipe fed by five belts), basic substrate (8%), tailings dust (15%): inserter limits and timing, not yet understood, the
  early-game furnace block (ash exit 47% off). Not understood yet.
* Inserters pick among belt lanes and machines by timing: the model shares evenly, so the individual machines of a symmetric block can
  differ from the game while their sum over the recipe agrees.
* A drop onto a belt lane that is completely full gets nothing in the game and in the model (measured), but a lane that is merely very full
  behaves less sharply in the game; the test supplies fill lanes completely, which is harder on the model than a factory is.
* So does a drop onto a lane that a supply keeps packed but that moves at less than its speed, held back further on (a splitter's
  half that shares the way out with the other): it carries less than it could, yet it stands packed with no gap. With nothing taken off
  between the supply and the drop, the drop gets nothing, and its machine stops once its output is full. Measured on a rocket fuel
  blueprint whose two biochambers put their spoilage on a filter splitter: one could never put it down, so only the other's jelly kept
  spoiling (game 0.211 a second, the figures 0.21; they read 0.41).

How the comparison is made, and its biases:

* `tools/flow/flow_validation.py` builds each design in a test game, enables recipes, powers every electric network, fuels burner machines, puts
  a supply on each belt input (what its downstream machines take, as full as the belt takes, or `--load F` of its lane capacity) and a drain on
  every exit found by the game's own finder (a belt or splitter output with nothing in the way that no inserter takes from); every other belt end is a dead end, in the game and in the model, settles it, measures two
  consecutive windows (the difference is printed as `drift`, `UNSTEADY` above 5%) and compares exits item by item and machines as crafts that went somewhere.
* Machines the model calls output-blocked are filled with their products before measuring, so the game does not spend half an hour filling
  them. This pushes the game towards the model's state in designs with more than one steady state; it is a bias.
* The game side is kept in `.itest/flow_truth` by set-up, so only changed set-ups are measured again (`--remeasure` forces it; `--quick` runs
  a handful of designs). The game is run at its top speed, about 29 times real time.
* `tools/flow/flow_trace.py` counts the items on every lane of every belt tile and maps where model and game differ; `tools/flow/flow_validation.py` saves every graph next to the
  game's figures (`.itest/flow_truth/*.lua`), `tools/flow/flow_offline.py` replays them, `tools/flow/flow_render.py` draws the blueprints, `tools/lab_session.py`
  keeps one test game running between runs, and `tools/flow/flow_fetch_py.py` collects the Pyanodon blueprints (`FLOW_SOURCE=py_blueprints LB_INSTANCE=p`).


The infinity pipe joins front and back only (see `data.lua`), so a boiler's or a plant's connection takes it only from one side; a plain pipe between them joins either way.
