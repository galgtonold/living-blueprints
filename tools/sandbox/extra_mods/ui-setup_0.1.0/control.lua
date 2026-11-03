-- Test-only: puts a blueprint with parameters in the player's inventory and opens it, so its window can be photographed in the sandbox.
local STRING = "0eNp9UstOwzAQ/BXL56aieVAViQtfgOCIEHLiVVnJj2A7FVGUf2fthDYtEbf1enZm9jHwWnXQOjSBP7CBYwBNwSK7YVyJGlTMvmpQAc2RNVZ12sQ/Cb5x2Aa0JiJeoMEWNgToTGDCSEalgQUEx4QD1gonNARwfhursbHGU93bwD0ejVDJhCFIJDuDszs+RrSR8E0fu/GdXmACEu9cnl79h+l0DS5iCPHLI7wHXSsynmnRfKKBLI/qrfU4Gx94It5WlO6nKCq61M6Kl7+C+UIQjQdH2FWR4lZEIsnMkHKVu1hwX4zsVunLK/o0qcvQp1mFfuoJZdqBvO1vofbsrOyadAVfnVDkKqOVyYvknI1YY52mDRK0sTryBRvN80c+pq7+l90tZZ/oaPhV0TyLzTmiXFriSTgUtUqgdHU89XyibieP1X1+KA+Hal9URbnPx/EHFNXqrA=="
script.on_nth_tick(60, function(event)
  local p = game.players[1]
  if not p or storage.done then return end
  if not p.character then pcall(p.exit_cutscene, p) return end
  storage.done = true
  -- In the inventory, not in the hand: with something in the hand the inspector shows no hover panel on what cannot be clicked.
  local stack = p.get_main_inventory()[1]
  stack.set_stack({ name = "blueprint" })
  stack.import_stack(STRING)
  p.opened = stack
end)
