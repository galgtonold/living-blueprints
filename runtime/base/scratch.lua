-- A blueprint of its own for a moment: `fn(stack)` gets an empty blueprint in a script inventory, which is destroyed again however `fn` ends (a script
-- inventory left behind is kept in the save for good). An error in `fn` is raised again after that. Gives what `fn` gives.
local scratch = {}

function scratch.with_blueprint(fn)
  local inventory = game.create_inventory(1)
  local stack = inventory[1]
  stack.set_stack({ name = "blueprint", count = 1 })
  local results = table.pack(pcall(fn, stack))
  inventory.destroy()
  if not results[1] then
    error(results[2], 0)
  end
  return table.unpack(results, 2, results.n)
end

return scratch
