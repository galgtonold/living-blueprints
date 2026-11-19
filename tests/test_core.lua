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

require("tests.test_params")(check, assert_equal, state, build_definitions)
require("tests.test_flow")(check, assert_equal)
require("tests.test_blueprint_book")(check, assert_equal)
require("tests.test_fingerprint")(check, assert_equal)

print(string.format("core tests: %d passed, %d failed", passed, failed))
if failed > 0 then
  error(failed .. " core test(s) failed")
end
