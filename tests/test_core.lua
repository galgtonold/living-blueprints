-- Unit tests for the pure core. Run with: python tests/run_core_tests.py
local canonical = require("core.canonical")
local expand = require("core.expand")
local diff = require("core.diff")
local model = require("core.model")

local passed, failed = 0, 0

local function check(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
  else
    failed = failed + 1
    print("FAIL: " .. name .. "\n  " .. tostring(err))
  end
end

local function assert_equal(actual, expected, message)
  if actual ~= expected then
    error((message or "values differ") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual), 2)
  end
end

local function state(name, x, y, direction, settings)
  return {
    name = name,
    quality = "normal",
    direction = direction or 0,
    position = { x = x, y = y },
    settings = settings or {},
  }
end

local function sig(s)
  return canonical.of(s)
end

local function base_from(map)
  local base = {}
  for id, s in pairs(map) do
    base[id] = sig(s)
  end
  return base
end

local function count_ops(plan, op)
  local n = 0
  for _, action in ipairs(plan.actions) do
    if action.op == op then
      n = n + 1
    end
  end
  return n
end

local function conflict_ids(plan)
  local ids = {}
  for _, c in ipairs(plan.conflicts) do
    ids[c.element_id] = c.reason
  end
  return ids
end

-- Common fixtures -----------------------------------------------------------

local belt = state("transport-belt", 0, 0, 0)
local inserter = state("inserter", 1, 0, 4)
local machine = state("assembling-machine-1", 5, 5, 0)

check("canonical is order independent", function()
  assert_equal(canonical.of({ a = 1, b = { 2, 3 } }), canonical.of({ b = { 2, 3 }, a = 1 }))
end)

check("master adds an element, world free: add action", function()
  local plan = diff.plan({
    base = {},
    locals = {},
    extras = {},
    master = { ["ins"] = inserter },
  })
  assert_equal(count_ops(plan, "add"), 1)
  assert_equal(#plan.conflicts, 0)
end)

check("master changes a belt the player left alone: replace", function()
  local changed_belt = state("transport-belt", 0, 0, 4)
  local base = base_from({ belt = belt })
  local plan = diff.plan({
    base = base,
    locals = { belt = belt },
    extras = {},
    master = { belt = changed_belt },
  })
  assert_equal(count_ops(plan, "replace"), 1)
  assert_equal(#plan.conflicts, 0)
  assert_equal(plan.base_updates.belt, sig(changed_belt))
end)

check("master and player both changed the same belt differently: conflict", function()
  local base = base_from({ belt = belt })
  local master_belt = state("transport-belt", 0, 0, 4)
  local player_belt = state("transport-belt", 0, 0, 8)
  local plan = diff.plan({
    base = base,
    locals = { belt = player_belt },
    extras = {},
    master = { belt = master_belt },
  })
  assert_equal(conflict_ids(plan).belt ~= nil, true, "expected conflict on belt")
  assert_equal(count_ops(plan, "replace"), 0)
  assert_equal(plan.base_updates.belt, base.belt, "base must stay until resolved")
end)

check("master and player changed different settings of a splitter: both kept, no conflict", function()
  local function splitter(input, output, direction)
    local s = state("splitter", 0.5, 0, direction or 0)
    s.settings = { input_priority = input, output_priority = output }
    return s
  end
  local base_state = splitter("left", "none")
  local master_state = splitter("left", "right")
  local player_state = splitter("none", "none")
  local plan = diff.plan({
    base = base_from({ sp = base_state }), base_states = { sp = base_state }, base_sig = sig,
    locals = { sp = player_state }, extras = {}, master = { sp = master_state },
  })
  assert_equal(#plan.conflicts, 0)
  assert_equal(count_ops(plan, "replace"), 1)
  local merged = plan.actions[1].state
  assert_equal(merged.settings.input_priority, "none", "the player's change is kept")
  assert_equal(merged.settings.output_priority, "right", "the design's change is applied")
  assert_equal(plan.base_updates.sp, sig(master_state))
  -- (the same setting changed differently: still a conflict; a direction changed on one side and a setting on the other: merged)
  local clash = diff.plan({
    base = base_from({ sp = base_state }), base_states = { sp = base_state }, base_sig = sig,
    locals = { sp = splitter("right", "none") }, extras = {}, master = { sp = splitter("none", "none") },
  })
  assert_equal(#clash.conflicts, 1)
  local turned = diff.plan({
    base = base_from({ sp = base_state }), base_states = { sp = base_state }, base_sig = sig,
    locals = { sp = splitter("left", "none", 4) }, extras = {}, master = { sp = master_state },
  })
  assert_equal(#turned.conflicts, 0)
  assert_equal(turned.actions[1].state.direction, 4)
  assert_equal(turned.actions[1].state.settings.output_priority, "right")
end)

check("player added a power pole outside any master footprint: preserved", function()
  local base = base_from({ belt = belt })
  local pole = state("small-electric-pole", 20, 20)
  local plan = diff.plan({
    base = base,
    locals = { belt = belt },
    extras = { pole },
    master = { belt = belt },
  })
  assert_equal(#plan.conflicts, 0)
  assert_equal(#plan.actions, 0)
end)

check("master adds an inserter onto a player's pole: blocked conflict", function()
  local pole = state("small-electric-pole", 1, 0)
  local plan = diff.plan({
    base = {},
    locals = {},
    extras = { pole },
    master = { ins = inserter },
  }, {
    overlaps = function(a, b)
      return a.position.x == b.position.x and a.position.y == b.position.y
    end,
  })
  assert_equal(count_ops(plan, "add"), 0)
  assert_equal(conflict_ids(plan).ins ~= nil, true, "expected blocked conflict")
end)

check("with the sizes of parts, the grid finds what blocks a new part as trying every part does (a large part reaching over cells too)", function()
  local function half(s)
    return (s.size or 1) / 2, (s.size or 1) / 2
  end
  local function overlaps(a, b)
    local ax, ay = half(a)
    local bx, by = half(b)
    return math.abs(a.position.x - b.position.x) < ax + bx and math.abs(a.position.y - b.position.y) < ay + by
  end
  local extras = {}
  for i = 0, 40 do
    extras[#extras + 1] = { name = "wall", position = { x = i * 1.5 + 0.5, y = (i % 7) * 2 + 0.5 } }
  end
  extras[#extras + 1] = { name = "silo", position = { x = 30.5, y = 30.5 }, size = 9 }
  local master = {}
  for i = 0, 60 do
    master["m" .. i] = { name = "box", position = { x = (i * 3.7) % 60 + 0.5, y = (i * 2.3) % 40 + 0.5 }, size = (i % 3) + 1 }
  end
  local function blocked(options)
    local plan = diff.plan({ base = {}, locals = {}, extras = extras, master = master }, options)
    local result = {}
    for _, item in ipairs(plan.conflicts) do
      result[#result + 1] = item.element_id .. "=" .. tostring(item.blocker_id)
    end
    table.sort(result)
    return table.concat(result, " ")
  end
  local all, grid = blocked({ overlaps = overlaps }), blocked({ overlaps = overlaps, half_extents = half })
  assert_equal(grid, all, "the grid and every part disagree")
  assert_equal(all ~= "", true, "some part is blocked")
end)

check("master removes a machine the player did not touch: remove", function()
  local base = base_from({ machine = machine })
  local plan = diff.plan({
    base = base,
    locals = { machine = machine },
    extras = {},
    master = {},
  })
  assert_equal(count_ops(plan, "remove"), 1)
  assert_equal(plan.base_updates.machine, false)
end)

check("master removes a machine the player customised: conflict, not removed", function()
  local base = base_from({ machine = machine })
  local customised = state("assembling-machine-1", 5, 5, 0, { recipe = "gear" })
  local plan = diff.plan({
    base = base,
    locals = { machine = customised },
    extras = {},
    master = {},
  })
  assert_equal(count_ops(plan, "remove"), 0)
  assert_equal(conflict_ids(plan).machine ~= nil, true)
end)

check("player removed an element the master still has: respected, no re-add", function()
  local base = base_from({ ins = inserter })
  local plan = diff.plan({
    base = base,
    locals = {},
    extras = {},
    master = { ins = inserter },
  })
  assert_equal(#plan.actions, 0)
  assert_equal(#plan.conflicts, 0)
end)

check("player removed an element the master changed: conflict", function()
  local base = base_from({ ins = inserter })
  local plan = diff.plan({
    base = base,
    locals = {},
    extras = {},
    master = { ins = state("inserter", 1, 0, 8) },
  })
  assert_equal(conflict_ids(plan).ins ~= nil, true)
end)

check("player changed a setting, master unchanged: kept and reported", function()
  local base = base_from({ machine = machine })
  local plan = diff.plan({
    base = base,
    locals = { machine = state("assembling-machine-1", 5, 5, 0, { recipe = "gear" }) },
    extras = {},
    master = { machine = machine },
  })
  assert_equal(#plan.actions, 0)
  assert_equal(#plan.conflicts, 0)
  assert_equal(plan.local_changes[1], "machine")
end)

check("after applying a clean plan, a second plan is empty (idempotent)", function()
  local new_belt = state("transport-belt", 0, 0, 4)
  local input = {
    base = base_from({ belt = belt }),
    locals = { belt = belt },
    extras = {},
    master = { belt = new_belt, ins = inserter },
  }
  local first = diff.plan(input)
  assert_equal(#first.actions, 2)

  local next_base = {}
  for id, s in pairs(input.base) do
    next_base[id] = s
  end
  for id, sig_value in pairs(first.base_updates) do
    next_base[id] = sig_value or nil
  end
  local second = diff.plan({
    base = next_base,
    locals = { belt = new_belt, ins = inserter },
    extras = {},
    master = { belt = new_belt, ins = inserter },
  })
  assert_equal(#second.actions, 0)
  assert_equal(#second.conflicts, 0)
end)

-- A part replaced in the design (a new id at the same place) ---------------

-- (sizes and overlaps as the game has them, by a size in the state: 1 x 1 unless it says otherwise)
local function half_of(s)
  return (s.w or 1) / 2, (s.h or 1) / 2
end
local function overlap_of(a, b)
  local ax, ay = half_of(a)
  local bx, by = half_of(b)
  return math.abs(a.position.x - b.position.x) < ax + bx and math.abs(a.position.y - b.position.y) < ay + by
end
local REAL = { overlaps = overlap_of, half_extents = half_of }

-- The base given as states (as sync gives it), so what the player did can be told.
local function replaced_plan(base, locals, master, extras)
  return diff.plan({ base_states = base, base_sig = sig, locals = locals, extras = extras or {}, master = master }, REAL)
end

check("what the player did to a part: turned, settings, both, another part, nothing", function()
  local before = state("inserter", 1.5, 0.5, 4)
  assert_equal(diff.change_of(before, state("inserter", 1.5, 0.5, 8)), "turned")
  assert_equal(diff.change_of(before, state("inserter", 1.5, 0.5, 4, { filters = { "iron-plate" } })), "settings")
  assert_equal(diff.change_of(before, state("inserter", 1.5, 0.5, 0, { filters = { "iron-plate" } })), "turned-settings")
  assert_equal(diff.change_of(before, state("fast-inserter", 1.5, 0.5, 4)), "other")
  assert_equal(diff.change_of(before, state("inserter", 2.5, 0.5, 4)), "other")
  assert_equal(diff.change_of(before, state("inserter", 1.5, 0.5, 4)), nil)
  -- (a ghost of the very same part is the same part)
  local ghost = state("inserter", 1.5, 0.5, 4)
  ghost.ghost = true
  assert_equal(diff.change_of(before, ghost), nil)
  -- (no direction is north)
  local northward = state("inserter", 1.5, 0.5, 0)
  northward.direction = nil
  assert_equal(diff.change_of(state("inserter", 1.5, 0.5, 0), northward), nil)
end)

check("an inserter turned by hand that the design made a fast inserter: one conflict, which says it was turned", function()
  local old = state("inserter", 1.5, 0.5, 4)
  local plan = replaced_plan({ old = old, belt = belt }, { old = state("inserter", 1.5, 0.5, 8), belt = belt },
    { new = state("fast-inserter", 1.5, 0.5, 4), belt = belt })
  assert_equal(#plan.conflicts, 1, "one conflict for the one spot")
  local item = plan.conflicts[1]
  assert_equal(item.element_id, "new")
  assert_equal(item.code, "replaced")
  assert_equal(item.replaces, "old")
  assert_equal(item.change, "turned")
  assert_equal(item.part, "fast-inserter")
  -- Nothing is built or taken away until the player decides; the old part keeps its base meanwhile, the new one has none.
  assert_equal(#plan.actions, 0)
  assert_equal(plan.base_updates.old, sig(old))
  assert_equal(plan.base_updates.new, nil)
end)

check("an inserter whose settings the player changed, replaced in the design: one conflict that says settings", function()
  local old = state("inserter", 1.5, 0.5, 4)
  local plan = replaced_plan({ old = old }, { old = state("inserter", 1.5, 0.5, 4, { filters = { "coal" } }) },
    { new = state("fast-inserter", 1.5, 0.5, 4) })
  assert_equal(#plan.conflicts, 1)
  assert_equal(plan.conflicts[1].code, "replaced")
  assert_equal(plan.conflicts[1].change, "settings")
end)

check("a replaced part the player did not touch is no conflict: it goes and the new one comes", function()
  local old = state("inserter", 1.5, 0.5, 4)
  local plan = replaced_plan({ old = old }, { old = old }, { new = state("fast-inserter", 1.5, 0.5, 4) })
  assert_equal(#plan.conflicts, 0)
  assert_equal(count_ops(plan, "remove"), 1)
  assert_equal(count_ops(plan, "add"), 1)
end)

check("a new part of another size where a changed part was removed: two conflicts, not one", function()
  local old = state("inserter", 1.5, 1.5, 4)
  local big = state("assembling-machine-1", 1.5, 1.5, 0)
  big.w, big.h = 3, 3
  local plan = replaced_plan({ old = old }, { old = state("inserter", 1.5, 1.5, 8) }, { big = big })
  assert_equal(#plan.conflicts, 2)
  local codes = {}
  for _, item in ipairs(plan.conflicts) do
    codes[item.element_id] = item.code
  end
  assert_equal(codes.old, "master_removed")
  assert_equal(codes.big, "blocked")
end)

check("two parts replaced side by side, both changed by the player: each new part is paired with the old one at its place", function()
  local plan = replaced_plan(
    { a = state("inserter", 1.5, 0.5, 4), b = state("inserter", 3.5, 0.5, 4) },
    { a = state("inserter", 1.5, 0.5, 8), b = state("inserter", 3.5, 0.5, 0) },
    { x = state("fast-inserter", 1.5, 0.5, 4), y = state("fast-inserter", 3.5, 0.5, 4) })
  assert_equal(#plan.conflicts, 2)
  local replaces = {}
  for _, item in ipairs(plan.conflicts) do
    replaces[item.element_id] = item.replaces
  end
  assert_equal(replaces.x, "a")
  assert_equal(replaces.y, "b")
end)

check("keeping a turned inserter the design replaced: the new part counts as taken, the old one stands as the player's version of it", function()
  -- What resolving with Mine stores (see conflicts.resolve_element): the old id forgotten, the new id's base the design's part. The inserter that
  -- stands there is matched to the new id by its place (the two are of one kind): kept as the player's change, no conflict, nothing built.
  local fast = state("fast-inserter", 1.5, 0.5, 4)
  local plan = replaced_plan({ new = fast }, { new = state("inserter", 1.5, 0.5, 8) }, { new = fast })
  assert_equal(#plan.conflicts, 0)
  assert_equal(#plan.actions, 0)
  assert_equal(plan.local_changes[1], "new")
end)

check("the design's choice for a replaced part: once the old one is gone, the new one is built", function()
  -- What resolving with Blueprint stores: the old id forgotten, the new one without a base until it is built.
  local plan = replaced_plan({}, {}, { new = state("fast-inserter", 1.5, 0.5, 4) })
  assert_equal(#plan.conflicts, 0)
  assert_equal(count_ops(plan, "add"), 1)
end)

-- Expansion and nesting ----------------------------------------------------

local function build_definitions()
  local definitions = {}
  local beacon = model.new_definition("beacon", "Beacon")
  beacon.elements["b1"] = state("beacon", 0, 0, 0)
  beacon.elements["m1"] = state("speed-module", 0, 0, 0)
  definitions.beacon = beacon

  local line = model.new_definition("line", "Production line")
  line.elements["asm"] = state("assembling-machine-2", 0, 0, 0)
  line.children["beacon_left"] = { definition = "beacon", position = { x = -3, y = 0 }, rotation = 0 }
  line.children["beacon_right"] = { definition = "beacon", position = { x = 3, y = 0 }, rotation = 2 }
  definitions.line = line
  return definitions
end

check("nested expansion prefixes child ids with link ids", function()
  local elements = expand.local_elements(build_definitions(), "line")
  assert_equal(elements["asm"] ~= nil, true)
  assert_equal(elements["beacon_left/b1"] ~= nil, true)
  assert_equal(elements["beacon_right/m1"] ~= nil, true)
end)

check("child link rotation moves child elements around the link position", function()
  local elements = expand.local_elements(build_definitions(), "line")
  local right = elements["beacon_right/b1"]
  assert_equal(right.position.x, 3, "rotated 180 degrees: x stays at +3 offset origin")
  assert_equal(right.position.y, 0)
  assert_equal(right.direction, 8, "180 degrees adds 8 to a 16-direction system")
end)

check("instance transform rotates and offsets the whole definition", function()
  local placed = expand.instance_elements(build_definitions(), "line", {
    position = { x = 10, y = 10 },
    rotation = 1,
  })
  local asm = placed["asm"]
  assert_equal(asm.position.x, 10)
  assert_equal(asm.position.y, 10)
  assert_equal(asm.direction, 4)
end)

check("cyclic definitions are rejected", function()
  local definitions = {
    a = { id = "a", elements = {}, children = { x = { definition = "b", position = { x = 0, y = 0 } } } },
    b = { id = "b", elements = {}, children = { y = { definition = "a", position = { x = 0, y = 0 } } } },
  }
  local ok = pcall(expand.local_elements, definitions, "a")
  assert_equal(ok, false, "expected a cycle error")
  assert_equal(#model.validate(definitions, "a") > 0, true)
end)

check("a child reused twice produces distinct element ids", function()
  local elements = expand.local_elements(build_definitions(), "line")
  local count = 0
  for _ in pairs(elements) do
    count = count + 1
  end
  assert_equal(count, 1 + 2 * 2, "one assembler plus two beacons with two elements each")
end)

check("a design nested several levels deep, turned and flipped, comes out as when each level is turned in turn", function()
  -- (the way it was done before the turns of the levels were composed into one: each level's parts turned by its link, the placement's turn last)
  local function ref_transform(s, t)
    local p = expand.transform_position(s.position, t)
    local settings = s.settings
    if t.mirror then
      settings = {}
      for k, v in pairs(s.settings or {}) do
        settings[k] = v
      end
      local other = { left = "right", right = "left" }
      for _, k in ipairs({ "output_priority", "input_priority" }) do
        if other[settings[k]] then
          settings[k] = other[settings[k]]
        end
      end
    end
    return { name = s.name, quality = s.quality, direction = expand.placed_direction(s, t.rotation or 0, t.mirror),
      position = { x = p.x + t.position.x, y = p.y + t.position.y }, settings = settings }
  end
  local function ref_local(defs, id)
    local def = defs[id]
    local out = {}
    for eid, s in pairs(def.elements) do
      out[eid] = s
    end
    for lid, link in pairs(def.children or {}) do
      for ceid, cs in pairs(ref_local(defs, link.definition)) do
        local tr = ref_transform(cs, { position = link.position, rotation = link.rotation or 0 })
        local ch = link.part_overrides and link.part_overrides[ceid]
        if ch then
          tr.name = ch.name or tr.name
          tr.direction = ch.direction or tr.direction
          if ch.recipe then
            local st = {}
            for k, v in pairs(tr.settings or {}) do
              st[k] = v
            end
            st.recipe = ch.recipe
            tr.settings = st
          end
        end
        if not (ch and ch.removed) then
          out[lid .. "/" .. ceid] = tr
        end
      end
    end
    return out
  end
  local seed = 7
  local function rand(n)
    seed = (seed * 1103515245 + 12345) % 2147483648
    return seed % n
  end
  local defs = {}
  defs.leaf = { id = "leaf", name = "leaf", version = 1, children = {}, elements = {
    a = state("belt", 0.5, 0.5, 4), b = state("splitter", 2, 0.5, 2, { output_priority = "left" }), c = state("chest", -1.5, 3.5, 0),
    d = state("inserter", 1.5, -2.5, 12, { recipe = "gear" }) } }
  local below = "leaf"
  for level = 1, 4 do
    local id = "lvl" .. level
    local children = {}
    for k = 1, 2 do
      children["k" .. k] = { definition = below, position = { x = rand(20) - 10 + 0.5 * rand(2), y = rand(20) - 10 }, rotation = rand(4) }
    end
    if level == 2 then
      children.k1.part_overrides = { ["k2/a"] = { direction = 8, name = "fast-belt" }, ["k1/c"] = { removed = true }, ["k2/d"] = { recipe = "cable" } }
    end
    defs[id] = { id = id, name = id, version = 1, children = children, elements = { ["own" .. level] = state("pole", level + 0.5, 0.5, 0) } }
    below = id
  end
  local count = 0
  for rotation = 0, 3 do
    for _, mirror in ipairs({ false, true }) do
      local t = { position = { x = 10.5, y = -3 }, rotation = rotation, mirror = mirror or nil }
      local want = {}
      for eid, s in pairs(ref_local(defs, below)) do
        want[eid] = ref_transform(s, t)
      end
      local got = expand.instance_elements(defs, below, t)
      for eid, s in pairs(want) do
        count = count + 1
        assert_equal(canonical.of(got[eid] or "missing"), canonical.of(s), eid .. " turned " .. rotation .. (mirror and " flipped" or ""))
      end
      for eid in pairs(got) do
        assert_equal(want[eid] ~= nil, true, "no part " .. eid .. " more than before")
      end
    end
  end
  assert_equal(count > 8 * 60, true, "parts compared")
end)

require("tests.test_params")(check, assert_equal, state, build_definitions)
require("tests.test_plain_params")(check, assert_equal, state)
require("tests.test_flow")(check, assert_equal)
require("tests.test_freshness")(check, assert_equal)
require("tests.test_blueprint_book")(check, assert_equal)
require("tests.test_fingerprint")(check, assert_equal)
require("tests.test_flip")(check, assert_equal)
require("tests.test_runtime")(check, assert_equal)
require("tests.test_flow_world")(check, assert_equal)

print(string.format("core tests: %d passed, %d failed", passed, failed))
if failed > 0 then
  error(failed .. " core test(s) failed")
end
