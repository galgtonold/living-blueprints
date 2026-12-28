-- The mod's storage as a new game starts it: what control.lua sets up on init and on every change of the mod's configuration, and what the
-- tests' reset (api.reset_all) puts back after clearing it.
local store = {}

-- (the tables every part of the mod may read without checking)
function store.ensure()
  storage.lb = storage.lb or {}
  storage.lb.library = storage.lb.library or {}
  storage.lb.instances = storage.lb.instances or {}
  storage.lb.next_instance = storage.lb.next_instance or 1
  storage.lb.pending = storage.lb.pending or {}
  storage.lb.render = storage.lb.render or {}
  -- The per-player window state that is read often, keyed by player index. Other per-player tables (pick and
  -- bar requests, held items, overlay, ...) are created by the code that first writes them, and every reader
  -- copes with one missing, as does a save made before the key existed.
  for _, key in ipairs({ "top", "stack", "merge", "filter", "tabs", "panel", "design_view", "rate_unit", "picker",
      "edit_stack", "renaming_meta" }) do
    storage.lb[key] = storage.lb[key] or {}
  end
end

return store
