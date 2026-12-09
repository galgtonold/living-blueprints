-- Tests of how runtime/flow/flow_graph.lua reads a design from the world and what figures it gives, on a stand-in world (tests/fake_world.lua):
-- belts and the mod's supplies, splitters, inserters feeding machines and taking from them, and the reasons a machine gives. Milliseconds each,
-- where the same in a game (tools/tests/flow_test.py) takes minutes.
local fake_world = require("tests.fake_world")

return function(check, assert_equal)
  local function near(actual, expected, tolerance, message)
    if math.abs(actual - expected) > (tolerance or 1e-6) then
      error((message or "values differ") .. ": expected " .. expected .. " (within " .. (tolerance or 1e-6) .. "), got " .. actual, 2)
    end
  end
  local function lanes(result, key, item)
    local tile = result.tiles[key]
    assert(tile, "no figures on the tile " .. key)
    return tile.left.flow[item] or 0, tile.right.flow[item] or 0
  end
  -- A supply of iron plates on a belt running east to a drain, `length` tiles of belt between them.
  local function iron_belt(world, y, length)
    world:supply(0.5, y, "east", { left = { "iron-plate" }, right = { "iron-plate" } })
    world:belt_run(1.5, y, "east", length)
    world:supply(1.5 + length, y, "east", nil)
  end
  -- A machine below the iron belt, fed by an inserter of `kind` and emptied by another onto a belt to a drain.
  local function fed_machine(kind, recipe, with_output)
    local world = fake_world.new()
    iron_belt(world, 0.5, 8)
    world:inserter(4.5, 1.5, "south", kind)
    world:machine(4.5, 3.5, recipe)
    if with_output ~= false then
      world:inserter(4.5, 5.5, "south", kind)
      world:belt_run(4.5, 6.5, "east", 4)
      world:supply(8.5, 6.5, "east", nil)
    end
    local result = world:solve()
    assert(not result.error, tostring(result.error))
    return result, result.machines[1]
  end

  check("a supply fills both lanes of a yellow belt, 7.5 a second each, all the way to the drain", function()
    local world = fake_world.new()
    iron_belt(world, 0.5, 5)
    local result = world:solve()
    assert(not result.error, tostring(result.error))
    local left, right = lanes(result, "5,0", "iron-plate")
    near(left, 7.5)
    near(right, 7.5)
    assert_equal(#result.ends, 1, "one end: the drain")
    assert_equal(result.ends[1].drain, true)
  end)

  check("a splitter with no priority shares a full belt evenly; with one, it all goes out on that side", function()
    for _, case in ipairs({ { priority = nil, top = 3.75, bottom = 3.75 }, { priority = "left", top = 7.5, bottom = 0 },
        { priority = "right", top = 0, bottom = 7.5 } }) do
      local world = fake_world.new()
      world:supply(0.5, 0.5, "east", { left = { "iron-plate" }, right = { "iron-plate" } })
      world:belt(1.5, 0.5, "east")
      world:splitter(2.5, 1, "east", case.priority)
      world:belt_run(3.5, 0.5, "east", 2)
      world:supply(5.5, 0.5, "east", nil)
      world:belt_run(3.5, 1.5, "east", 2)
      world:supply(5.5, 1.5, "east", nil)
      local result = world:solve()
      assert(not result.error, tostring(result.error))
      local name = "priority " .. tostring(case.priority)
      near(select(1, lanes(result, "4,0", "iron-plate")), case.top, 1e-6, name .. ", top")
      near(select(1, lanes(result, "4,1", "iron-plate")), case.bottom, 1e-6, name .. ", bottom")
    end
  end)

  check("a yellow inserter feeding a gear machine holds it back, and says so; what it makes goes out on the belt", function()
    local result, machine = fed_machine("inserter", "iron-gear-wheel")
    near(machine.max, 1.5, 1e-6, "an assembling machine 2 makes 1.5 gears a second at most")
    near(machine.crafts, 0.47, 0.05, "about 0.94 plates a second brought: 0.47 gears")
    assert_equal(machine.limited_by, "input:iron-plate")
    assert_equal(machine.diagnosis.kind, "inserter", "its inserter is too slow")
    local _, right = lanes(result, "6,6", "iron-gear-wheel")
    near(right, machine.crafts, 0.01, "the gears on the output belt")
  end)

  check("a fast inserter in its place brings about three times as much", function()
    local _, slow = fed_machine("inserter", "iron-gear-wheel")
    local _, fast = fed_machine("fast-inserter", "iron-gear-wheel")
    assert(fast.crafts > slow.crafts * 2.5, "fast " .. fast.crafts .. ", yellow " .. slow.crafts)
    assert(fast.crafts <= fast.max + 1e-9, "never above what the machine can make")
  end)

  check("a machine whose ingredient nothing brings makes nothing, and names that ingredient", function()
    local _, machine = fed_machine("fast-inserter", "electronic-circuit")
    near(machine.crafts, 0)
    assert_equal(machine.limited_by, "input:copper-cable")
    assert_equal(machine.diagnosis.kind, "missing")
  end)

  check("a machine with nothing to take what it makes out stops, and says it cannot get rid of it", function()
    local _, machine = fed_machine("fast-inserter", "iron-gear-wheel", false)
    near(machine.crafts, 0)
    assert_equal(machine.limited_by, "output:iron-gear-wheel")
    assert_equal(machine.diagnosis.kind, "no_output")
  end)
end
