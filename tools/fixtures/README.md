Blueprint strings of real designs that went wrong, kept for tests (read by tools/*_test.py and tools/design_probe.py).

- `circuit_belt_loop.txt`: 25 green-circuit machines, 3 supplies; the copper cable belt is wrongly joined to the circuit output belts, so circuits fill it.
  The diagnosis has to say the circuits (their belt) are the cause for every machine, not "waits for copper cables".
- `circuit_splitter_output.txt`: the same design with a splitter on the output that passes belt to a second line. The figure at the end of that line is bounded
  by what the machines make, not by the belt (up to 15/s was shown).
- `cable_belt_between_inserters.txt`: 3 cable and 2 circuit machines with a belt of cable between them; with inserter and belt stack research a circuit
  machine is held back by that belt, at a tile where inserters put on and take off. Its status named the belt `[entity=nil]` (the lane there had no tile).
- `bob_near_drop_cable.txt` (Bob's Adjustable Inserters): 3 cable and 2 circuit machines on one belt; two cable inserters drop on the near lane, so
  the cable goes on both lanes. The figures put it on the far lane only (the cable machines looked blocked). With a hand of three the
  circuit inserters take from both lanes and lose time going between them: the near-lane cable machine read 0.73 where the game makes 0.54.
- `cable_queue_one_lane.txt`: 3 cable machines put on the one lane 2 circuit machines take from; with a hand of three the lane backs up past
  the top and middle cable machines, whose inserters share the gaps. The figures let the upstream drops go first (top 0.42, game 0.68).
- `bob_short_swing_gears.txt` (Bob's Adjustable Inserters): a gear machine fed by an inserter whose pickup and drop are side by side at the far end
  of its reach, from a belt. The figures took a belt like a chest: 1.49 gears a second where the game makes 0.83 (a hand of one).
- `copper_bacteria_furnaces.txt` (Gleba): yumako mash into a copper-bacteria assembler, a filter splitter taking the spoilage to a nutrients
  machine, the bacteria on a long snake of belt past three furnaces to a dead end. The furnaces got no recipe (the ore formed past their
  inserters), the line stood still (bacteria were thought to reach the end of the spoilage belt), and the furnaces were told they needed
  8000115 more bacteria machines (the spoil point's own speed counted as what was lacked).
