# Reading a design into the flow graph: slicing it, and updating it instead of rebuilding it

Status: a plan, not built. Written after the solver became a step machine (`flow.job`) and the reading of the world (`flow_graph.build`) was left as
the one step that cannot be cut up. It is the reason for the limit "largest design (belts)" (setting `lb-flow-max-belts`).

## What costs what

`flow_graph.build(surface, area)` is one function of about 1000 lines that reads every belt, inserter, machine, chest, pipe and drill of the area into
a graph. At 1500 parts it takes about 115 ms, at 3000 parts 250–450 ms, in one tick. The solver is no problem: it is cut into slices
(`flow.job`), and unchanged parts of a design are not solved again (the cache by content).

## 1. Slicing the reader (safe, mechanical)

The function's locals are shared by about twenty closures (`target_of`, `out_edge`, `network`, `assign_fuel`, `incoming`, ...). To keep them, the
reader becomes a builder object that is made once: `flow_graph.builder(surface, area)` returns `{ step = function() ... end }` where every phase of
today's function (belts, machines and drills, fluids, chests and fuel, inserters, drills, robots, lane nodes) is a closure inside the builder, and the
long loops of a phase (the belts, the inserters, the lanes) go through their list a few thousand entries a step. `step()` returns when it has used
its share of work. The graph is the same as today's, entry by entry.

Proof that nothing changed: the graph text of every saved design (`.itest/flow_truth*/*.lua`, saved by `tools/flow/flow_validation.py`) is compared between the whole
reader and the sliced one. This is mechanical and it catches any difference.

Multiplayer: a builder cannot be kept in the save (closures). Like the solver, a builder that is lost (a load, a joining player) is made again and
taken through the same number of steps (`open.flow_job.build_steps`). That is only the same graph if the world did not change in between, so a job
that sees a change of the number or the signature of the parts is dropped (it is, already), and the signature is looked at when the job ends.
The one gap: a change that neither the count nor the signature shows (a part moved by a tile, a chest filter changed). It would make the late
joiner's figures differ from the others' until the next change. The way to close it is to check the signature every few steps while the job runs
(cheap for a size where a job has steps at all), and to add the positions of the parts to the signature for a design that is being worked out.

Expected result: no step above about 10–20 ms for any size, and the limit goes (the setting stays, as a way to switch the figures off).

## 2. Updating the graph instead of building it again (risky, later)

Idea: when a part is built, removed or set, only the graph around it is made again. What makes it hard:

* A belt's lanes depend on its neighbours (curves, splitters, undergrounds, side-loads), so one part changes the nodes of up to eight tiles around it;
  an underground belt changes the lane of every tile between its ends; a splitter joins two belts.
* An inserter's taps depend on what stands at its two ends, and on the machine's recipe and fuel, and on every belt line that reaches the machine
  (the shares of a machine's inserters).
* Chests, pipes (fluid networks are whole networks), drills (what is under them) and robots (all the provider chests of a network) are global.
* The ids of nodes and lanes are numbered in reading order (`new_id`), so a graph made in pieces needs ids that stay put.

A way that keeps the risk small: update per connected piece. The graph is already solved per independent part (`components` in `core/flow.lua`);
the same cut applied to the world (belts, inserters and machines that touch each other) gives pieces that can be read on their own. A change dirties
the piece(s) it touches (and merges or splits them); only those are read again, the others keep their graph and their solution (the solver cache
already makes that last step free). Costs and risks: the pieces must be found without reading everything (kept from the last reading, by tile),
and the rules above (undergrounds, fluids, robots, chests that link pieces) must be handled by merging pieces, never by guessing. A wrong state
would carry over and show wrong figures until the next full reading, so there must be a safety net: a full reading in the background now and then
(sliced, as in 1), compared with the updated graph, and the update dropped if they differ (with a log line, so the cases are found in tests).

Recommendation: do 1 first (it removes the limit and is checkable entry by entry), measure what the reading costs after it, and only then decide if 2
is worth its risk. After 1 a change in a very large design costs a few seconds of background work, not a stall, which may be enough.
