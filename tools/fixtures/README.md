Blueprint strings of real designs that went wrong, kept for tests (read by tools/*_test.py and tools/design_probe.py).

- `circuit_belt_loop.txt`: 25 green-circuit machines, 3 supplies; the copper cable belt is wrongly joined to the circuit output belts, so circuits fill it.
  The diagnosis has to say the circuits (their belt) are the cause for every machine, not "waits for copper cables".
- `circuit_splitter_output.txt`: the same design with a splitter on the output that passes belt to a second line. The figure at the end of that line is bounded
  by what the machines make, not by the belt (up to 15/s was shown).
