-- Tests of the steady-state flow model (core/flow.lua): belts, splitters, side-loads, machines and inserters, by hand-made graphs.
local flow = require("core.flow")

local function near(actual, expected, message)
  if math.abs((actual or 0) - expected) > 1e-6 then
    error((message or "") .. ": expected " .. expected .. ", got " .. tostring(actual), 2)
  end
end

return function(check)
  check("a lane carries what is put in, up to its capacity", function()
    local g = flow.graph()
    g:source("s", { out = "a", items = { iron = 5 } }):sink("k", { from = "a" })
    near(flow.solve(g).lanes.a.total, 5)
    local h = flow.graph()
    h:source("s", { out = "a", items = { iron = 10 } }):sink("k", { from = "a" })
    near(flow.solve(h).lanes.a.total, 7.5, "a yellow lane takes 7.5")
  end)

  check("a splitter shares a lane evenly, and says each side could get all of it", function()
    local g = flow.graph()
    g:source("s", { out = "in", items = { iron = 5 } })
    g:splitter("sp", { from = "in", to = { "l", "r" } })
    g:sink("kl", { from = "l" }):sink("kr", { from = "r" })
    local r = flow.solve(g)
    near(r.lanes.l.total, 2.5, "left gets half")
    near(r.lanes.r.total, 2.5, "right gets half")
    near(r.lanes.l.up_to_total, 5, "left could get all of it")
    near(r.lanes.r.up_to_total, 5, "so could right")
  end)

  check("a splitter whose one side is a dead end gives the other side everything", function()
    local g = flow.graph()
    g:source("s", { out = "in", items = { iron = 5 } })
    g:splitter("sp", { from = "in", to = { "l", "r" } })
    g:sink("kl", { from = "l", drain = false }):sink("kr", { from = "r" })
    local r = flow.solve(g)
    near(r.lanes.l.total, 0)
    near(r.lanes.r.total, 5)
  end)

  check("a splitter priority side takes what it can, the other gets the rest", function()
    local g = flow.graph()
    g:edge("in", 15)
    g:source("s", { out = "in", items = { iron = 9 } })
    g:splitter("sp", { from = "in", to = { "l", "r" }, priority = 1 })
    g:sink("kl", { from = "l" }):sink("kr", { from = "r" })
    local r = flow.solve(g)
    near(r.lanes.l.total, 7.5, "the priority lane is filled")
    near(r.lanes.r.total, 1.5, "and the rest goes on")
  end)

  check("a filter sends its item one way and the rest the other", function()
    local g = flow.graph()
    g:source("s", { out = "in", items = { iron = 3, copper = 2 } })
    g:splitter("sp", { from = "in", to = { "l", "r" }, filter = { item = "iron", side = 1 } })
    g:sink("kl", { from = "l" }):sink("kr", { from = "r" })
    local r = flow.solve(g)
    near(r.lanes.l.flow.iron, 3)
    near(r.lanes.l.flow.copper, 0)
    near(r.lanes.r.flow.copper, 2)
  end)

  check("a side-load fills what the main lane leaves", function()
    local g = flow.graph()
    g:source("m", { out = "main", items = { iron = 6 } })
    g:source("s", { out = "side", items = { copper = 4 } })
    g:merge("mg", { main = "main", side = "side", to = "out" })
    g:sink("k", { from = "out" })
    local r = flow.solve(g)
    near(r.lanes.out.flow.iron, 6, "the main lane goes first")
    near(r.lanes.out.flow.copper, 1.5, "the side lane gets the room that is left")
  end)

  -- A gear assembler: 2 iron -> 1 gear in half a second, so 2 crafts a second at full speed.
  local function gear_line(iron, speed, belt_end_drains)
    local g = flow.graph()
    g:source("s", { out = "a", items = { iron = iron } })
    g:machine("gear", { inputs = { iron = 2 }, outputs = { gear = 1 }, time = 0.5, speed = speed or 1 })
    g:tap("t", { from = "a", to = "b", machine = "gear", rate = 10 })
    g:drop("d", { from = "b", to = "c", machine = "gear", rate = 10 })
    g:sink("k", { from = "c", drain = belt_end_drains ~= false })
    return g
  end

  check("a machine runs as fast as it can when it is fed enough", function()
    local r = flow.solve(gear_line(5))
    near(r.machines.gear.crafts, 2, "two crafts a second")
    near(r.lanes.c.flow.gear, 2, "two gears a second")
    near(r.lanes.c.flow.iron, 1, "and the iron it did not need goes on")
    assert(r.machines.gear.limited_by == "speed")
  end)

  check("a machine is held back by its scarcest ingredient", function()
    local r = flow.solve(gear_line(3))
    near(r.machines.gear.crafts, 1.5)
    near(r.lanes.c.flow.gear, 1.5)
    assert(r.machines.gear.limited_by == "input:iron", tostring(r.machines.gear.limited_by))
  end)

  check("a machine whose products have nowhere to go stops", function()
    local r = flow.solve(gear_line(5, 1, false))
    near(r.machines.gear.crafts, 0)
    assert(r.machines.gear.limited_by:sub(1, 6) == "output", tostring(r.machines.gear.limited_by))
  end)

  check("modules and beacons are a speed, productivity a bonus on the products", function()
    local g = flow.graph()
    g:edge("a", 8)
    g:source("s", { out = "a", items = { iron = 8 } })
    g:machine("gear", { inputs = { iron = 2 }, outputs = { gear = 1 }, time = 0.5, speed = 2, productivity = 0.5 })
    g:tap("t", { from = "a", to = "b", machine = "gear", rate = 20 })
    g:drop("d", { from = "b", to = "c", machine = "gear", rate = 20 })
    g:sink("k", { from = "c" })
    local r = flow.solve(g)
    near(r.machines.gear.crafts, 4, "speed 2 doubles the crafts")
    near(r.lanes.c.flow.gear, 6, "and each craft gives 1.5 gears")
  end)

  check("the rate of an inserter limits what a machine can take", function()
    local g = gear_line(5)
    g.nodes.t.spec.rate = 1.66
    local r = flow.solve(g)
    near(r.machines.gear.crafts, 0.83)
  end)

  check("a second machine uses what the first makes", function()
    local g = flow.graph()
    g:source("s", { out = "a", items = { iron = 5 } })
    g:machine("gear", { inputs = { iron = 2 }, outputs = { gear = 1 }, time = 0.5 })
    g:machine("belt", { inputs = { gear = 1, iron = 1 }, outputs = { belt = 2 }, time = 0.5 })
    g:tap("t1", { from = "a", to = "b", machine = "gear" })
    g:drop("d1", { from = "b", to = "c", machine = "gear" })
    g:tap("t2", { from = "c", to = "d", machine = "belt" })
    g:tap("t3", { from = "d", to = "e", machine = "belt" })
    g:drop("d2", { from = "e", to = "f", machine = "belt" })
    g:sink("k", { from = "f" })
    local r = flow.solve(g)
    -- Iron 5 a second: the gear machine takes 4 for 2 gears, leaving 1 for the belt machine, which needs 1 per craft: 1 craft a second.
    near(r.machines.gear.crafts, 2)
    near(r.machines.belt.crafts, 1)
    near(r.lanes.f.flow.belt, 2)
  end)

  check("a loop settles: what goes round is what the side lane has room for, the rest leaves", function()
    local g = flow.graph()
    g:source("s", { out = "in", items = { iron = 4 } })
    g:merge("m", { main = "in", side = "back", to = "z" })
    g:splitter("sp", { from = "z", to = { "out", "back" } })
    g:sink("k", { from = "out" })
    local r = flow.solve(g)
    near(r.lanes.out.total, 4, "all that comes in leaves")
    near(r.lanes.back.total, 3.5, "the loop is as full as the main lane leaves room for")
    near(r.lanes.z.total, 7.5, "so the belt after the merge is full")
  end)

  check("a loop that nothing feeds is empty, and one with a machine in it runs", function()
    local g = flow.graph()
    g:source("s", { out = "in", items = {} })
    g:merge("m", { main = "in", side = "back", to = "z" })
    g:splitter("sp", { from = "z", to = { "out", "back" } })
    g:sink("k", { from = "out" })
    near(flow.solve(g).lanes.z.total, 0)
  end)

  check("two lanes that join share the room fairly, and what one cannot use goes to the other", function()
    local g = flow.graph()
    g:source("a", { out = "x", items = { iron = 6 } })
    g:source("b", { out = "y", items = { copper = 6 } })
    g:join("j", { a = "x", b = "y", to = "z" })
    g:sink("k", { from = "z" })
    local r = flow.solve(g)
    near(r.lanes.z.flow.iron, 3.75)
    near(r.lanes.z.flow.copper, 3.75)
    local h = flow.graph()
    h:source("a", { out = "x", items = { iron = 2 } })
    h:source("b", { out = "y", items = { copper = 6 } })
    h:join("j", { a = "x", b = "y", to = "z" })
    h:sink("k", { from = "z" })
    local q = flow.solve(h)
    near(q.lanes.z.flow.iron, 2)
    near(q.lanes.z.flow.copper, 5.5)
  end)

  check("one inserter on both lanes of a dead-end belt takes only what the machine uses; nothing is invented", function()
    local g = flow.graph()
    g:source("a", { out = "a", items = { iron = 4 } }):source("b", { out = "b", items = { iron = 4 } })
    g:machine("gear", { inputs = { iron = 2 }, outputs = { gear = 1 }, time = 0.5 })
    g:tap("t1", { from = "a", to = "a2", machine = "gear", rate = 10, group = "ins" })
    g:tap("t2", { from = "b", to = "b2", machine = "gear", rate = 10, group = "ins" })
    g:sink("k1", { from = "a2", drain = false }):sink("k2", { from = "b2", drain = false })
    g:source("e", { out = "e", items = {} }):drop("d", { from = "e", to = "o", machine = "gear" }):sink("ko", { from = "o" })
    local r = flow.solve(g)
    near(r.machines.gear.crafts, 2)
    near(r.lanes.a.total + r.lanes.b.total, 4, "the two lanes together give 4, not 8")
    assert(#r.lost == 0, "nothing is lost")
  end)

  check("a machine crowded out by another one's plans gets its room back when that one turns out to be starved", function()
    local g = flow.graph()
    g:edge("e1", 7.5):edge("e2", 7.5)
    g:source("sa", { out = "a", items = { iron = 1 } }):source("sb", { out = "b", items = { iron = 6 } })
    g:machine("A", { inputs = { iron = 1 }, outputs = { x = 1 }, time = 1 / 6 })
    g:machine("B", { inputs = { iron = 1 }, outputs = { x = 1 }, time = 1 / 6 })
    g:tap("ta", { from = "a", to = "a2", machine = "A" }):sink("ka", { from = "a2" })
    g:tap("tb", { from = "b", to = "b2", machine = "B" }):sink("kb", { from = "b2" })
    g:source("e", { out = "e0", items = {} })
    g:drop("da", { from = "e0", to = "e1", machine = "A" }):drop("db", { from = "e1", to = "e2", machine = "B" }):sink("ko", { from = "e2" })
    local r = flow.solve(g)
    near(r.machines.A.crafts, 1)
    near(r.machines.B.crafts, 6)
    near(r.lanes.e2.total, 7)
  end)

  check("two inserters each feed one ingredient: each limit is what that ingredient needs", function()
    local g = flow.graph()
    g:edge("a", 15):edge("b", 15)
    g:source("sa", { out = "a", items = { iron = 5 } }):source("sb", { out = "b", items = { cable = 5 } })
    g:machine("circuit", { inputs = { iron = 1, cable = 3 }, outputs = { circuit = 1 }, time = 0.1 })
    g:tap("ta", { from = "a", to = "a2", machine = "circuit", rate = 2.52 }):tap("tb", { from = "b", to = "b2", machine = "circuit", rate = 2.52 })
    g:sink("ka", { from = "a2" }):sink("kb", { from = "b2" })
    g:source("e", { out = "e0", items = {} }):drop("d", { from = "e0", to = "o", machine = "circuit" }):sink("ko", { from = "o" })
    near(flow.solve(g).machines.circuit.crafts, 0.84)
  end)

  check("a drop can be limited to some of a machine's products", function()
    local g = flow.graph()
    g:source("s", { out = "a", items = { iron = 4 } })
    g:machine("m", { inputs = { iron = 1 }, outputs = { x = 1, y = 1 }, time = 1 })
    g:tap("t", { from = "a", to = "a2", machine = "m" }):sink("k", { from = "a2" })
    g:source("e", { out = "e0", items = {} }):drop("d", { from = "e0", to = "o", machine = "m", only = { x = true } }):sink("ko", { from = "o" })
    g:source("e1", { out = "f0", items = {} }):drop("d2", { from = "f0", to = "p", machine = "m", only = { y = true } }):sink("kp", { from = "p" })
    near(flow.solve(g).machines.m.crafts, 1)
  end)

  check("a ring with a producer and a consumer runs, whichever way round they were declared", function()
    for _, tap_first in ipairs({ false, true }) do
      local g = flow.graph()
      g:machine("P", { inputs = {}, outputs = { gear = 1 }, time = 1 })
      g:machine("C", { inputs = { gear = 1 }, outputs = {}, time = 1 })
      if tap_first then
        g:tap("t", { from = "r1", to = "r2", machine = "C" }):drop("d", { from = "r0", to = "r1", machine = "P" })
      else
        g:drop("d", { from = "r0", to = "r1", machine = "P" }):tap("t", { from = "r1", to = "r2", machine = "C" })
      end
      g:pass("p", { from = "r2", to = "r0" })
      local r = flow.solve(g)
      near(r.machines.P.crafts, 1, "producer")
      near(r.machines.C.crafts, 1, "consumer")
    end
  end)

  check("a loop that is a dead end carries nothing", function()
    local g = flow.graph()
    g:source("s", { out = "in", items = { iron = 4 } })
    g:merge("m", { main = "in", side = "back", to = "z" })
    g:splitter("sp", { from = "z", to = { "out", "back" } })
    g:sink("k", { from = "out", drain = false })
    near(flow.solve(g).lanes.z.total, 0)
  end)

  check("a machine fed from two belts takes from both, not all from the first", function()
    local g = flow.graph()
    g:source("a", { out = "a", items = { iron = 5 } }):source("b", { out = "b", items = { iron = 5 } })
    g:machine("m", { inputs = { iron = 2 }, outputs = { gear = 1 }, time = 0.5 })
    g:tap("ta", { from = "a", to = "a2", machine = "m" }):tap("tb", { from = "b", to = "b2", machine = "m" })
    g:sink("ka", { from = "a2", drain = false }):sink("kb", { from = "b2", drain = false })
    g:source("e", { out = "e", items = {} }):drop("d", { from = "e", to = "o", machine = "m" }):sink("ko", { from = "o" })
    local r = flow.solve(g)
    near(r.machines.m.crafts, 2)
    near(r.lanes.a.total, 2, "half from the first belt")
    near(r.lanes.b.total, 2, "half from the second")
  end)

  check("two lanes of different items into a splitter with one output open: the output's room is shared, nothing is lost", function()
    local g = flow.graph()
    g:edge("z", 15)
    g:source("sa", { out = "a", items = { iron = 7.5 } }):source("sb", { out = "b", items = { copper = 7.5 } })
    g:join("j", { a = "a", b = "b", to = "z" })
    g:splitter("sp", { from = "z", to = { "o1", "o2" } })
    g:sink("k1", { from = "o1" }):sink("k2", { from = "o2", drain = false })
    local r = flow.solve(g)
    near(r.lanes.a.total, 3.75)
    near(r.lanes.b.total, 3.75)
    assert(#r.lost == 0, "nothing is lost")
  end)

  check("a machine that an upstream machine starves early still runs when that one turns out to need less (any declaration order)", function()
    local function build(first)
      local g = flow.graph()
      g:machine("M1", { inputs = { iron = 1, copper = 1 }, outputs = { g1 = 1 }, time = 1, speed = 4 })
      g:machine("M2", { inputs = { iron = 1 }, outputs = { g2 = 1 }, time = 1, speed = 4 })
      local steps = {
        function() g:source("s", { out = "a", items = { iron = 4 } }) end,
        function() g:tap("t1", { from = "a", to = "b", machine = "M1" }) end,
        function() g:tap("t2", { from = "b", to = "c", machine = "M2" }) end,
        function() g:sink("k", { from = "c", drain = false }) end,
        function() g:source("sc", { out = "cu", items = { copper = 1 } }):tap("tc", { from = "cu", to = "cu2", machine = "M1" }):sink("kc", { from = "cu2", drain = false }) end,
        function() g:source("e1", { out = "o0", items = {} }):drop("d1", { from = "o0", to = "o1", machine = "M1" }):sink("k1", { from = "o1" }) end,
        function() g:source("e2", { out = "p0", items = {} }):drop("d2", { from = "p0", to = "p1", machine = "M2" }):sink("k2", { from = "p1" }) end,
      }
      if first then
        steps[1], steps[#steps] = steps[#steps], steps[1]
      end
      for _, step in ipairs(steps) do step() end
      return flow.solve(g)
    end
    for _, flipped in ipairs({ false, true }) do
      local r = build(flipped)
      near(r.machines.M1.crafts, 1, "M1 is held to the copper there is")
      near(r.machines.M2.crafts, 3, "M2 gets the rest of the iron")
    end
  end)

  check("one inserter serving two lanes spends its rate in the recipe's proportions", function()
    for _, case in ipairs({ { rate = 1, speed = 2, crafts = 0.5 }, { rate = 2.31, speed = 2, crafts = 1.155 }, { rate = 5, speed = 2, crafts = 2 } }) do
      local g = flow.graph()
      g:source("s1", { out = "l", items = { iron = 7.5 } }):source("s2", { out = "r", items = { copper = 7.5 } })
      g:machine("m", { inputs = { iron = 1, copper = 1 }, outputs = { w = 1 }, time = 1, speed = case.speed })
      g:tap("t1", { from = "l", to = "l2", machine = "m", rate = case.rate, group = "i" }):sink("k1", { from = "l2" })
      g:tap("t2", { from = "r", to = "r2", machine = "m", rate = case.rate, group = "i" }):sink("k2", { from = "r2" })
      g:source("e", { out = "o0", items = {} }):drop("d", { from = "o0", to = "o1", machine = "m" }):sink("ko", { from = "o1" })
      near(flow.solve(g).machines.m.crafts, case.crafts, "rate " .. case.rate)
    end
    local g = flow.graph()
    g:source("s1", { out = "l", items = { iron = 7.5 } }):source("s2", { out = "r", items = { cable = 7.5 } })
    g:machine("m", { inputs = { iron = 1, cable = 3 }, outputs = { circuit = 1 }, time = 0.5, speed = 0.75 })
    g:tap("t1", { from = "l", to = "l2", machine = "m", rate = 2.52, group = "i" }):sink("k1", { from = "l2" })
    g:tap("t2", { from = "r", to = "r2", machine = "m", rate = 2.52, group = "i" }):sink("k2", { from = "r2" })
    g:source("e", { out = "o0", items = {} }):drop("d", { from = "o0", to = "o1", machine = "m" }):sink("ko", { from = "o1" })
    near(flow.solve(g).machines.m.crafts, 0.63, "a circuit machine on iron and cable, one fast inserter")
  end)

  check("a machine whose output is blocked does not take its ingredients, and the one after it is fed instead", function()
    local g = flow.graph()
    g:source("s", { out = "a", items = { iron = 4 } })
    g:machine("M1", { inputs = { iron = 1 }, outputs = { g1 = 1 }, time = 1, speed = 4 })
    g:machine("M2", { inputs = { iron = 1 }, outputs = { g2 = 1 }, time = 1, speed = 4 })
    g:tap("t1", { from = "a", to = "b", machine = "M1" }):tap("t2", { from = "b", to = "c", machine = "M2" }):sink("k", { from = "c", drain = false })
    g:source("e1", { out = "o0", items = {} }):drop("d1", { from = "o0", to = "o1", machine = "M1" }):sink("k1", { from = "o1", drain = false })
    g:source("e2", { out = "p0", items = {} }):drop("d2", { from = "p0", to = "p1", machine = "M2" }):sink("k2", { from = "p1" })
    local r = flow.solve(g)
    near(r.machines.M1.crafts, 0, "blocked")
    near(r.machines.M2.crafts, 4, "and M2 gets all the iron", 0.02)
    assert(#r.lost == 0, "consistent")
  end)

  check("a ring with a producer and a consumer gives the same answer in any declaration order", function()
    local seen
    for turn = 0, 5 do
      local g = flow.graph()
      g:machine("A", { inputs = { iron = 1 }, outputs = { gear = 1 }, time = 1, speed = 2 })
      g:machine("B", { inputs = { gear = 1 }, outputs = { x = 1 }, time = 1, speed = 2 })
      local steps = {
        function() g:source("s", { out = "in", items = { iron = 4 } }) end,
        function() g:merge("m", { main = "back", side = "in", to = "z" }) end,
        function() g:tap("ta", { from = "z", to = "z1", machine = "A" }) end,
        function() g:drop("da", { from = "z1", to = "z2", machine = "A" }) end,
        function() g:tap("tb", { from = "z2", to = "z3", machine = "B" }) end,
        function() g:splitter("sp", { from = "z3", to = { "out", "back" } }):sink("k", { from = "out" }) end,
        function() g:source("e", { out = "o0", items = {} }):drop("db", { from = "o0", to = "o1", machine = "B" }):sink("ko", { from = "o1" }) end,
      }
      for index = 1, #steps do steps[((index + turn - 1) % #steps) + 1]() end
      local r = flow.solve(g)
      local key = string.format("%.3f %.3f", r.machines.A.crafts, r.machines.B.crafts)
      seen = seen or key
      assert(key == seen, "order changes the answer: " .. key .. " against " .. seen)
      assert(#r.lost == 0, "consistent")
    end
  end)

  check("a recycler loop that sends back a quality the assembler does not use: the inserter jams, the recycler and the assembler stop", function()
    local function build(filter_out_uncommon)
      local g = flow.graph()
      g:machine("A", { inputs = { plate = 8 }, outputs = { chest = 1 }, time = 0.5, speed = 1.25 })
      g:machine("R", { inputs = { chest = 1 }, outputs = {}, time = 1, speed = 1 })
      g:machine("R_out", { inputs = {}, outputs = { plate = 1.9, ["plate@uncommon"] = 0.1 }, time = 1, speed = 0 })
      g:follow("R_out", "R")
      -- (the assembler's plates from a supply, its chests straight into the recycler)
      g:source("s", { out = "in0", items = { plate = 7.5 } }):tap("ta", { from = "in0", to = "in1", machine = "A", rate = 3 }):sink("x", { from = "in1", drain = false })
      g:source("h0", { out = "h", items = {} }):drop("hd", { from = "h", to = "h1", machine = "A", rate = 3 })
      g:tap("ht", { from = "h1", to = "h2", machine = "R", rate = 3 }):sink("hx", { from = "h2", drain = false })
      -- (the recycler's plates on a belt; an inserter puts them back on the assembler's belt, the uncommon ones too unless told not to)
      g:source("o0", { out = "o", items = {} }):drop("od", { from = "o", to = "o1", machine = "R_out" })
      local back = filter_out_uncommon and { plate = true } or { plate = true, ["plate@uncommon"] = true }
      g:splitter("pick", { from = "o1", to = { "o2", "hand" }, filter = { items = back, side = 2, overflow = true } })
      g:sink("oend", { from = "o2", drain = filter_out_uncommon })
      g:source("l0", { out = "loop0", items = {} }):merge("put", { main = "loop0", side = "hand", to = "loop1" })
      g:tap("tl", { from = "loop1", to = "loop2", machine = "A", rate = 3 }):sink("lend", { from = "loop2", drain = false })
      return g, flow.solve(g)
    end
    local g, r = build(false)
    assert(#g.trapped >= 1 and g.trapped[1].item == "plate@uncommon", "the uncommon plates are found trapped")
    near(r.machines.R.crafts, 0, "the recycler stops")
    near(r.machines.A.crafts, 0, "and the assembler, its chests with nowhere to go")
    local g2, r2 = build(true)
    assert(#g2.trapped == 0, "with the uncommon plates sent out, nothing is trapped")
    assert(r2.machines.A.crafts > 0.3, "and the loop runs: " .. r2.machines.A.crafts)
  end)

  check("a stack of furnaces on one belt is settled in one sweep: the first ones get all they need, the one at the frontier the rest", function()
    local n = 30
    local g = flow.graph()
    g:source("s", { out = "L0", items = { ore = 7.5 } })
    local cur = "L0"
    for c = 1, n do
      g:machine("f" .. c, { inputs = { ore = 1 }, outputs = { plate = 1 }, time = 1, speed = 1 })
      g:tap("t" .. c, { from = cur, to = "L" .. c, machine = "f" .. c, rate = 2 })
      cur = "L" .. c
      g:source("o" .. c, { out = "O" .. c, items = {} }):drop("d" .. c, { from = "O" .. c, to = "OO" .. c, machine = "f" .. c, rate = 2 }):sink("k" .. c, { from = "OO" .. c })
    end
    g:sink("end", { from = cur, drain = false })
    local job = flow.job(g)
    job:run(math.huge)
    local r = job.result
    near(r.machines.f1.crafts, 1, "the first furnace runs at full speed")
    near(r.machines.f7.crafts, 1, "the seventh too")
    near(r.machines.f8.crafts, 0.5, "the eighth gets what is left")
    near(r.machines.f9.crafts, 0, "the ninth nothing")
    for _, note in ipairs(r.notes) do assert(note.kind ~= "unsettled", "settles") end
    -- (a few rounds for the whole stack, not a turn of each furnace: the ones at full speed, the frontier and the starved ones are settled together)
    local nodes = 0
    for _ in pairs(g.nodes) do nodes = nodes + 1 end
    assert(job:units() < nodes * 60, "a few rounds' work: " .. job:units())
  end)

  check("a stack of furnaces whose inserters take ore and coal from the two lanes of one belt, short of ore: the same figures in a few rounds", function()
    local n = 40
    local g = flow.graph()
    g:source("s1", { out = "L0", items = { ore = 4 } }):source("s2", { out = "R0", items = { coal = 3 } })
    local cur = { L = "L0", R = "R0" }
    for c = 1, n do
      g:machine("f" .. c, { inputs = { ore = 1, coal = 0.1 }, outputs = { plate = 1 }, time = 3.2, speed = 2 })
      for _, lane in ipairs({ "L", "R" }) do
        local nxt = lane .. c
        g:tap("t" .. lane .. c, { from = cur[lane], to = nxt, machine = "f" .. c, rate = 2.31, group = "i" .. c })
        cur[lane] = nxt
      end
      g:source("o" .. c, { out = "O" .. c, items = {} }):drop("d" .. c, { from = "O" .. c, to = "OO" .. c, machine = "f" .. c, rate = 2.31 }):sink("k" .. c, { from = "OO" .. c })
    end
    g:sink("eL", { from = cur.L, drain = false }):sink("eR", { from = cur.R, drain = false })
    local job = flow.job(g)
    job:run(math.huge)
    local r = job.result
    local sum = 0
    for c = 1, n do sum = sum + r.machines["f" .. c].crafts end
    near(sum, 4, "the 4 ore a second are all smelted")
    near(r.machines.f1.crafts, 0.625, "the first furnace runs at full speed")
    near(r.machines.f7.crafts, 0.25, "the seventh gets what is left")
    near(r.machines.f8.crafts, 0, "the eighth nothing")
    for _, note in ipairs(r.notes) do assert(note.kind ~= "unsettled", "settles") end
    local nodes = 0
    for _ in pairs(g.nodes) do nodes = nodes + 1 end
    assert(job:units() < nodes * 60, "a few rounds' work: " .. job:units())
  end)

  check("a row of inserter-limited assemblers on a dead-end belt: the first ones run at their inserter's rate, the one at the frontier gets the rest", function()
    local n = 20
    local g = flow.graph()
    g:source("s1", { out = "L0", items = { iron = 7.5 } }):source("s2", { out = "R0", items = { copper = 7.5 } })
    local cur = { L = "L0", R = "R0" }
    for c = 1, n do
      g:machine("m" .. c, { inputs = { iron = 1, copper = 1 }, outputs = { gear = 1 }, time = 1, speed = 1 })
      for _, lane in ipairs({ "L", "R" }) do
        local nxt = lane .. "t" .. c
        g:tap("t" .. lane .. c, { from = cur[lane], to = nxt, machine = "m" .. c, rate = 0.86, group = "i" .. c })
        cur[lane] = nxt
      end
      g:source("o" .. c, { out = "O" .. c, items = {} }):drop("d" .. c, { from = "O" .. c, to = "OO" .. c, machine = "m" .. c, rate = 0.86 }):sink("k" .. c, { from = "OO" .. c })
    end
    g:sink("kL", { from = cur.L, drain = false }):sink("kR", { from = cur.R, drain = false })
    local r = flow.solve(g)
    local sum = 0
    for c = 1, n do sum = sum + r.machines["m" .. c].crafts end
    near(sum, 7.5, "the belt's 7.5 iron a second is all used")
    near(r.machines.m1.crafts, 0.43, "the first machine runs at its inserter's rate")
    assert(#r.lost == 0, "consistent")
    for _, note in ipairs(r.notes) do assert(note.kind ~= "unsettled", "settles") end
  end)

  check("inserters on one side of a belt with iron on both lanes: when the near lane is used up the far lane is taken from, the last ones as well", function()
    local g = flow.graph()
    g:source("s1", { out = "L0", items = { iron = 2 } }):source("s2", { out = "R0", items = { iron = 2 } })
    local cur = { L = "L0", R = "R0" }
    for c = 1, 3 do
      g:machine("m" .. c, { inputs = { iron = 1 }, outputs = { gear = 1 }, time = 1, speed = 3 })
      for _, lane in ipairs({ "L", "R" }) do
        local nxt = lane .. "t" .. c
        g:tap("t" .. lane .. c, { from = cur[lane], to = nxt, machine = "m" .. c, rate = 2.31, group = "i" .. c, near = lane == "R" or nil })
        cur[lane] = nxt
      end
      g:source("o" .. c, { out = "O" .. c, items = {} }):drop("d" .. c, { from = "O" .. c, to = "OO" .. c, machine = "m" .. c, rate = 10 }):sink("k" .. c, { from = "OO" .. c })
    end
    g:sink("kL", { from = cur.L, drain = false }):sink("kR", { from = cur.R, drain = false })
    local r = flow.solve(g)
    local sum = 0
    for c = 1, 3 do sum = sum + r.machines["m" .. c].crafts end
    near(sum, 4, "all four a second of the belt are used")
    near(r.machines.m1.crafts, 2.31, "the first runs at its inserter's rate")
    near(r.machines.m2.crafts, 1.69, "the second takes the rest, from the far lane too")
  end)

  check("a row of machines with several inserters each on a belt with ore on both lanes: the whole belt is used", function()
    local g = flow.graph()
    g:source("s1", { out = "L0", items = { ore = 7.5 } }):source("s2", { out = "R0", items = { ore = 7.5 } })
    local cur = { L = "L0", R = "R0" }
    for c = 1, 4 do
      g:machine("m" .. c, { inputs = { ore = 5 }, outputs = { q = 1 }, time = 1, speed = 1 })
      for i = 1, 4 do
        for _, lane in ipairs({ "L", "R" }) do
          local nxt = lane .. "t" .. c .. "_" .. i
          g:tap("t" .. lane .. c .. "_" .. i, { from = cur[lane], to = nxt, machine = "m" .. c, rate = 2.66, group = "i" .. c .. "_" .. i, near = lane == "R" or nil })
          cur[lane] = nxt
        end
      end
      g:source("o" .. c, { out = "O" .. c, items = {} }):drop("d" .. c, { from = "O" .. c, to = "OO" .. c, machine = "m" .. c, rate = 10 }):sink("k" .. c, { from = "OO" .. c })
    end
    g:sink("kL", { from = cur.L, drain = false }):sink("kR", { from = cur.R, drain = false })
    local r = flow.solve(g)
    local sum = 0
    for c = 1, 4 do sum = sum + r.machines["m" .. c].crafts end
    assert(math.abs(sum - 3) < 0.02, "15 ore a second make 3 crafts, got " .. sum)
  end)

  check("designs that share nothing are solved on their own, with the answers they have alone", function()
    local function row(g, tag, supply)
      g:source("s" .. tag, { out = "L" .. tag, items = { ore = supply } })
      g:machine("m" .. tag, { inputs = { ore = 5 }, outputs = { q = 1 }, time = 1, speed = 1 })
      g:tap("t" .. tag, { from = "L" .. tag, to = "N" .. tag, machine = "m" .. tag, rate = 2.5 })
      g:sink("k" .. tag, { from = "N" .. tag, drain = false })
      g:source("e" .. tag, { out = "O" .. tag, items = {} }):drop("d" .. tag, { from = "O" .. tag, to = "P" .. tag, machine = "m" .. tag, rate = 10 })
      g:sink("z" .. tag, { from = "P" .. tag })
    end
    local together = flow.graph()
    row(together, "a", 7.5)
    row(together, "b", 1)
    local alone_a, alone_b = flow.graph(), flow.graph()
    row(alone_a, "a", 7.5)
    row(alone_b, "b", 1)
    local r, a, b = flow.solve(together), flow.solve(alone_a), flow.solve(alone_b)
    near(r.machines.ma.crafts, a.machines.ma.crafts, "the rich design as alone")
    near(r.machines.mb.crafts, b.machines.mb.crafts, "the poor design as alone")
    near(r.machines.mb.crafts, 0.2, "1 ore a second makes 0.2 crafts")
    assert(r.lanes.Nb ~= nil and r.lanes.La ~= nil, "the lanes of both are in the answer")
  end)

  check("with a cache, a part that did not change is not worked out again, and one that did is", function()
    local function row(g, tag, supply)
      g:source("s" .. tag, { out = "L" .. tag, items = { ore = supply } })
      g:machine("m" .. tag, { inputs = { ore = 5 }, outputs = { q = 1 }, time = 1, speed = 1 })
      g:tap("t" .. tag, { from = "L" .. tag, to = "N" .. tag, machine = "m" .. tag, rate = 2.5 })
      g:sink("k" .. tag, { from = "N" .. tag, drain = false })
      g:source("e" .. tag, { out = "O" .. tag, items = {} }):drop("d" .. tag, { from = "O" .. tag, to = "P" .. tag, machine = "m" .. tag, rate = 10 })
      g:sink("z" .. tag, { from = "P" .. tag })
    end
    local cache = {}
    local first = flow.graph()
    row(first, "a", 7.5)
    row(first, "b", 1)
    local r1 = flow.solve(first, { cache = cache })
    local again = flow.graph()
    row(again, "a", 7.5)
    row(again, "b", 3)
    local r2 = flow.solve(again, { cache = cache })
    assert(rawequal(r1.lanes.La, r2.lanes.La), "the part that did not change is the one kept")
    assert(not rawequal(r1.lanes.Lb, r2.lanes.Lb), "the part that changed is worked out again")
    near(r1.machines.mb.crafts, 0.2, "1 ore a second")
    near(r2.machines.mb.crafts, 0.5, "3 ore a second, the inserter's 2.5 at most")
  end)

  check("solved a slice at a time, the answer is the same, reached after the same number of slices every time", function()
    local function build()
      local g = flow.graph()
      g:source("s1", { out = "L0", items = { ore = 7.5 } }):source("s2", { out = "R0", items = { ore = 7.5 } })
      local cur = { L = "L0", R = "R0" }
      for c = 1, 4 do
        g:machine("m" .. c, { inputs = { ore = 5 }, outputs = { q = 1 }, time = 1, speed = 1 })
        for i = 1, 4 do
          for _, lane in ipairs({ "L", "R" }) do
            local nxt = lane .. "t" .. c .. "_" .. i
            g:tap("t" .. lane .. c .. "_" .. i, { from = cur[lane], to = nxt, machine = "m" .. c, rate = 2.66, group = "i" .. c .. "_" .. i, near = lane == "R" or nil })
            cur[lane] = nxt
          end
        end
        g:source("o" .. c, { out = "O" .. c, items = {} }):drop("d" .. c, { from = "O" .. c, to = "OO" .. c, machine = "m" .. c, rate = 10 }):sink("k" .. c, { from = "OO" .. c })
      end
      g:sink("kL", { from = cur.L, drain = false }):sink("kR", { from = cur.R, drain = false })
      return g
    end
    local whole = flow.solve(build())
    local function sliced(size)
      local job = flow.job(build())
      local slices = 0
      while not job:run(size) do
        slices = slices + 1
      end
      return job.result, slices
    end
    local a, slices_a = sliced(500)
    local b, slices_b = sliced(500)
    assert(slices_a > 3, "it was given back more than a few times: " .. slices_a)
    assert(slices_a == slices_b, "the same number of slices every time")
    for c = 1, 4 do
      near(a.machines["m" .. c].crafts, whole.machines["m" .. c].crafts, "machine " .. c .. " as without slices")
    end
    assert(a.units == b.units and a.units > 0, "the units are counted")
    -- (and the same when the answer comes from the cache: the number of slices cannot depend on what a machine happens to have kept)
    local cache = {}
    local function cached_slices()
      local job = flow.job(build(), { cache = cache })
      local slices = 0
      while not job:run(500) do
        slices = slices + 1
      end
      return slices, job.result
    end
    local miss_slices = cached_slices()
    local hit_slices, hit = cached_slices()
    assert(miss_slices == slices_a, "without a hit: " .. miss_slices .. " against " .. slices_a)
    assert(hit_slices == miss_slices, "with a hit: " .. hit_slices .. " against " .. miss_slices)
    near(hit.machines.m1.crafts, whole.machines.m1.crafts, "the cached answer")
  end)

  check("a maker and the machine that uses what it makes, each limited by the other, reach the highest state they can keep", function()
    local g = flow.graph()
    g:source("iron", { out = "i", items = { iron = 7.5 } }):source("cu", { out = "c", items = { copper = 7.5 } })
    g:machine("cable", { inputs = { copper = 1 }, outputs = { cab = 2 }, time = 0.5, speed = 1.5 })
    g:machine("circ", { inputs = { iron = 1, cab = 3 }, outputs = { circuit = 1 }, time = 0.5, speed = 1.5 })
    g:tap("tc", { from = "c", to = "c2", machine = "cable", rate = 2.52 }):sink("kc", { from = "c2", drain = false })
    g:tap("ti", { from = "i", to = "i2", machine = "circ", rate = 2.52 }):sink("ki", { from = "i2", drain = false })
    g:source("e", { out = "h0", items = {} })
    g:drop("dh", { from = "h0", to = "h1", machine = "cable", rate = 2.52, only = { cab = true } })
    g:tap("th", { from = "h1", to = "h2", machine = "circ", rate = 2.52 }):sink("kh", { from = "h2", drain = false })
    g:source("e2", { out = "o0", items = {} }):drop("do", { from = "o0", to = "o1", machine = "circ" }):sink("ko", { from = "o1" })
    local r = flow.solve(g)
    near(r.machines.circ.crafts, 0.84, "the hand-over inserter carries 2.52 cable, 3 to a circuit")
    near(r.machines.cable.crafts, 1.26, "and the cable maker makes just that")
    assert(#r.lost == 0, "consistent")
  end)

  check("a machine whose output side-loads onto a full lane places nothing, whatever the order of declaration", function()
    for _, other_first in ipairs({ false, true }) do
      local g = flow.graph()
      g:source("full", { out = "main", items = { copper = 7.5 } })
      g:source("s", { out = "a", items = { iron = 7.5 } })
      if other_first then
        g:machine("X", { inputs = { iron = 1 }, outputs = { x = 1 }, time = 1, speed = 1 })
        g:tap("tx", { from = "a", to = "a1", machine = "X" })
        g:source("ex", { out = "xs", items = {} }):drop("dx", { from = "xs", to = "xo", machine = "X" }):sink("kxo", { from = "xo" })
      end
      g:machine("F", { inputs = { iron = 1 }, outputs = { steel = 1 }, time = 1, speed = 0.625 })
      g:tap("tf", { from = other_first and "a1" or "a", to = "a2", machine = "F" }):sink("kf", { from = "a2", drain = false })
      g:source("e", { out = "side0", items = {} }):drop("df", { from = "side0", to = "side", machine = "F" })
      g:merge("m", { main = "main", side = "side", to = "out" }):sink("ko", { from = "out" })
      local r = flow.solve(g)
      near(r.machines.F.crafts, 0, "the full lane leaves it no room")
    end
  end)

  check("machines tapping a loop that a supply side-loads into are fed", function()
    local g = flow.graph()
    g:source("s", { out = "in", items = { copper = 4 } })
    g:merge("m", { main = "back", side = "in", to = "z" })
    local from = "z"
    for k = 1, 3 do
      g:machine("M" .. k, { inputs = { copper = 1 }, outputs = { w = 1 }, time = 1, speed = 0.43 })
      g:tap("t" .. k, { from = from, to = "z" .. k, machine = "M" .. k })
      g:source("e" .. k, { out = "o" .. k, items = {} }):drop("d" .. k, { from = "o" .. k, to = "oo" .. k, machine = "M" .. k }):sink("k" .. k, { from = "oo" .. k })
      from = "z" .. k
    end
    g:splitter("sp", { from = from, to = { "out", "back" } }):sink("kout", { from = "out" })
    local r = flow.solve(g)
    for k = 1, 3 do near(r.machines["M" .. k].crafts, 0.43, "machine " .. k .. " runs at its speed") end
    assert(#r.lost == 0, "consistent")
  end)

  check("a chain of pass-through lanes is carried as one, with the same figures on every lane", function()
    local function build()
      local g = flow.graph()
      g:edge("b", 5):edge("c", 7.5)
      g:source("s", { out = "a", items = { iron = 10 } })
      g:pass("p1", { from = "a", to = "b" }):pass("p2", { from = "b", to = "c" }):pass("p3", { from = "c", to = "d" })
      g:machine("m", { inputs = { iron = 1 }, outputs = { gear = 1 }, time = 1, speed = 2 })
      g:tap("t", { from = "d", to = "e", machine = "m", rate = 2 }):sink("k", { from = "e" })
      g:source("o", { out = "o0", items = {} }):drop("dr", { from = "o0", to = "o1", machine = "m" }):sink("ko", { from = "o1" })
      return g
    end
    local small = flow.solve(build())
    local full = flow.solve(build(), { compact = false })
    for _, id in ipairs({ "a", "b", "c", "d", "e" }) do
      near(small.lanes[id].total, full.lanes[id].total, "flow on " .. id)
      near(small.lanes[id].up_to_total, full.lanes[id].up_to_total, "what could reach " .. id)
      near(small.lanes[id].capacity, full.lanes[id].capacity, "capacity of " .. id)
    end
    near(small.machines.m.crafts, full.machines.m.crafts)
    near(small.lanes.d.total, 5, "the narrowest lane lets 5 through")
    near(small.lanes.e.total, 3, "and the inserter takes 2 of it")
  end)

  check("a join with a priority serves that lane first", function()
    local g = flow.graph()
    g:source("a", { out = "x", items = { iron = 5 } })
    g:source("b", { out = "y", items = { copper = 5 } })
    g:join("j", { a = "x", b = "y", to = "z", priority = 1 })
    g:sink("k", { from = "z" })
    local r = flow.solve(g)
    near(r.lanes.z.flow.iron, 5)
    near(r.lanes.z.flow.copper, 2.5)
  end)

  check("taps of one inserter share its rate", function()
    local g = flow.graph()
    g:source("a", { out = "x", items = { iron = 5 } })
    g:source("b", { out = "y", items = { iron = 5 } })
    g:machine("gear", { inputs = { iron = 2 }, outputs = { gear = 1 }, time = 0.5 })
    g:tap("t1", { from = "x", to = "x2", machine = "gear", rate = 1, group = "ins" })
    g:tap("t2", { from = "y", to = "y2", machine = "gear", rate = 1, group = "ins" })
    g:sink("k1", { from = "x2" }):sink("k2", { from = "y2" })
    g:drop("d", { from = "q", to = "r", machine = "gear" })
    g:source("q0", { out = "q", items = {} }):sink("k3", { from = "r" })
    local r = flow.solve(g)
    near(r.machines.gear.crafts, 0.5, "one inserter, 1 item a second: half a craft")
  end)

  check("an inserter takes from the lane next to it first, and from the far lane only what the near one cannot give", function()
    local function run(near_rate)
      local g = flow.graph()
      g:source("a", { out = "x", items = { iron = near_rate } })
      g:source("b", { out = "y", items = { iron = 5 } })
      g:machine("gear", { inputs = { iron = 2 }, outputs = { gear = 1 }, time = 0.5 })
      g:tap("t1", { from = "x", to = "x2", machine = "gear", rate = 2, group = "ins", near = true })
      g:tap("t2", { from = "y", to = "y2", machine = "gear", rate = 2, group = "ins" })
      g:sink("k1", { from = "x2" }):sink("k2", { from = "y2" })
      g:drop("d", { from = "q", to = "r", machine = "gear" })
      g:source("q0", { out = "q", items = {} }):sink("k3", { from = "r" })
      return flow.solve(g)
    end
    local full = run(5)
    near(full.lanes.x2.flow.iron, 3, "the near lane gives the 2 a second")
    near(full.lanes.y2.flow.iron, 5, "the far lane is untouched")
    local short = run(0.5)
    near(short.lanes.y2.flow.iron, 3.5, "the far lane gives what the near one could not")
  end)

  check("an inserter with a filter takes only that item from a belt and puts only that item on one", function()
    local g = flow.graph()
    g:source("a", { out = "x", items = { iron = 3, copper = 3 } })
    g:machine("m", { inputs = { iron = 1, copper = 1 }, outputs = { plate = 1, dust = 1 }, time = 1 })
    g:tap("t", { from = "x", to = "x2", machine = "m", rate = 10, only = { iron = true } })
    g:sink("k", { from = "x2" })
    g:source("q", { out = "q0", items = {} })
    g:drop("d", { from = "q0", to = "q1", machine = "m", rate = 10, only = { dust = true } })
    g:sink("k2", { from = "q1" })
    local r = flow.solve(g)
    near((r.lanes.q1.flow or {}).plate or 0, 0, "the filter keeps the other product off")
  end)

  check("what could reach a lane through a loop is never more than what is put in", function()
    local g = flow.graph()
    g:source("s", { out = "in", items = { iron = 5 } })
    g:join("j", { a = "in", b = "back", to = "merged" })
    g:splitter("sp", { from = "merged", to = { "A", "B" } })
    g:sink("drain", { from = "A", drain = true })
    g:pass("p", { from = "B", to = "back" })
    local r = flow.solve(g)
    near(r.lanes.A.up_to_total, 5, "the drain could get what the supply gives, not the lane's capacity")
    near(r.lanes.A.total, 3.75, "and gets half the lane, as the loop holds the other half")
  end)

  check("a pass node carries a lane on to the next", function()
    local g = flow.graph()
    g:source("s", { out = "a", items = { iron = 4 } })
    g:pass("p", { from = "a", to = "b" })
    g:sink("k", { from = "b" })
    near(flow.solve(g).lanes.b.total, 4)
  end)
  check("one inserter feeding five ingredients from two lanes gives its rate shared by the recipe", function()
    local g = flow.graph()
    g:machine("m", { inputs = { a = 12, b = 18, c = 10, d = 2, e = 5 }, outputs = { x = 4 }, time = 3, speed = 1 })
    g:source("s1", { out = "i1", items = { a = 5000, b = 5000 } })
    g:source("s2", { out = "i2", items = { c = 3333, d = 3333, e = 3333 } })
    g:tap("t1", { from = "i1", to = "o1", machine = "m", rate = 2.52, near = true, group = "g" })
    g:tap("t2", { from = "i2", to = "o2", machine = "m", rate = 2.52, group = "g" })
    g:source("e3", { out = "i3", items = {} })
    g:drop("d", { from = "i3", to = "o3", machine = "m", rate = 2.52 })
    g:sink("k1", { from = "o1", drain = true }):sink("k2", { from = "o2", drain = true }):sink("k3", { from = "o3", drain = true })
    local r = flow.solve(g)
    assert(math.abs(r.machines.m.crafts - 2.52 / 47) < 0.0005, "crafts " .. tostring(r.machines.m.crafts))
  end)
  check("what one inserter cannot move of its near lane is taken from the far lane of the other", function()
    local g = flow.graph()
    for _, e in ipairs({ "a1", "oa1", "a2", "oa2", "b1", "ob1", "b2", "ob2", "i3", "o3" }) do g:edge(e, 15) end
    g:machine("m", { inputs = { f = 8, n = 3 }, outputs = { x = 5 }, time = 2.5, speed = 1 })
    g:source("sa1", { out = "a1", items = { n = 10000 } }):source("sa2", { out = "a2", items = { f = 10000 } })
    g:source("sb1", { out = "b1", items = { f = 10000 } }):source("sb2", { out = "b2", items = { n = 10000 } })
    g:tap("ta1", { from = "a1", to = "oa1", machine = "m", rate = 2.31, near = true, group = "A" })
    g:tap("ta2", { from = "a2", to = "oa2", machine = "m", rate = 2.31, group = "A" })
    g:tap("tb1", { from = "b1", to = "ob1", machine = "m", rate = 2.31, near = true, group = "B" })
    g:tap("tb2", { from = "b2", to = "ob2", machine = "m", rate = 2.31, group = "B" })
    g:source("e3", { out = "i3", items = {} }):drop("d", { from = "i3", to = "o3", machine = "m", rate = 2.52 }):sink("k3", { from = "o3", drain = true })
    for _, e in ipairs({ "oa1", "oa2", "ob1", "ob2" }) do g:sink("k" .. e, { from = e, drain = true }) end
    near(flow.solve(g).machines.m.crafts, 0.4, "the machine runs at its speed")
  end)

  check("rows of furnaces joined by splitters whose two outputs side-load onto one belt feed the assemblers after them", function()
    -- (three rows of six furnaces, each row's plates on the far lane of its belt; the rows are joined two at a time by a splitter whose outputs
    -- meet again by a side-load, and six assemblers take from the one belt that is left. The side-load once carried a limit below nothing
    -- upstream, and every machine was lowered to nothing.)
    local g = flow.graph()
    local n = 0
    local function id(prefix) n = n + 1; return prefix .. n end
    local rows = {}
    for r = 1, 3 do
      local ore = { id("e"), id("e") }
      local out = { id("e"), id("e") }
      for lane = 1, 2 do
        g:source(id("s"), { out = ore[lane], items = { ore = 7.5 } })
        g:source(id("s"), { out = out[lane], items = {} })
      end
      for f = 1, 6 do
        local m = "f" .. r .. "_" .. f
        g:machine(m, { inputs = { ore = 1 }, outputs = { plate = 1 }, time = 3.2, speed = 2 })
        local group = id("g")
        for lane = 1, 2 do
          local nx = id("e")
          g:tap(id("t"), { from = ore[lane], to = nx, machine = m, rate = 2.3, group = group, near = lane == 1 or nil })
          ore[lane] = nx
        end
        local nx = id("e")
        g:drop(id("d"), { from = out[2], to = nx, machine = m, rate = 2.3 })
        out[2] = nx
      end
      g:sink(id("k"), { from = ore[1], drain = false }):sink(id("k"), { from = ore[2], drain = false })
      rows[#rows + 1] = out
    end
    while #rows > 1 do
      local a, b = table.remove(rows, 1), table.remove(rows, 1)
      local joined = {}
      for lane = 1, 2 do
        local both, o1, o2, nx = id("e"), id("e"), id("e"), id("e")
        g:edge(both, 15)
        g:join(id("j"), { a = a[lane], b = b[lane], to = both })
        g:splitter(id("sp"), { from = both, to = { o1, o2 } })
        g:merge(id("m"), { main = o1, side = o2, to = nx })
        joined[lane] = nx
      end
      rows[#rows + 1] = joined
    end
    local bus = rows[1]
    for i = 1, 6 do
      local m = "a" .. i
      g:machine(m, { inputs = { plate = 2 }, outputs = { gear = 1 }, time = 0.5, speed = 0.75 })
      local group = id("g")
      for lane = 1, 2 do
        local nx = id("e")
        g:tap(id("t"), { from = bus[lane], to = nx, machine = m, rate = 2.3, group = group, near = lane == 1 or nil })
        bus[lane] = nx
      end
      local o0, o1 = id("e"), id("e")
      g:source(id("s"), { out = o0, items = {} }):drop(id("d"), { from = o0, to = o1, machine = m, rate = 2.3 }):sink(id("k"), { from = o1 })
    end
    g:sink(id("k"), { from = bus[1], drain = false }):sink(id("k"), { from = bus[2], drain = false })
    local r = flow.solve(g)
    -- (the one lane of plates that is left carries 7.5 a second: three assemblers at full speed, the fourth the rest)
    for i = 1, 3 do
      assert(math.abs(r.machines["a" .. i].crafts - 1.15) < 1e-3, "a" .. i .. " runs at its speed: " .. r.machines["a" .. i].crafts)
    end
    assert(math.abs(r.machines.a4.crafts - 0.3) < 1e-3, "a4 gets the rest: " .. r.machines.a4.crafts)
    for _, note in ipairs(r.notes) do
      assert(note.kind ~= "unsettled", "settled")
    end
  end)

  check("an inserter between belts that fills its hand leaves the machines after it on the belt what it does not take", function()
    -- (a furnace's plates pass an inserter that puts them on a second belt, which carries plates already and leads to a machine B and a dead
    -- end; machine A takes the rest further along the first belt)
    local function build(supply)
      local g = flow.graph()
      g:machine("F", { inputs = {}, outputs = { plate = 1 }, time = 1, speed = 4 })
      g:machine("A", { inputs = { plate = 1 }, outputs = {}, time = 1, speed = 3 })
      g:machine("B", { inputs = { plate = 1 }, outputs = {}, time = 1, speed = 1 })
      g:source("e", { out = "L0", items = {} })
      g:drop("dF", { from = "L0", to = "L1", machine = "F", rate = 100 })
      g:splitter("pick", { from = "L1", to = { "L2", "hand" }, filter = { items = { plate = true }, side = 2, overflow = true } })
      g:edge("hand", 0.83)
      g:tap("tA", { from = "L2", to = "L3", machine = "A", rate = 100 }):sink("endL", { from = "L3", drain = false })
      g:source("sM", { out = "M0", items = { plate = supply } })
      g:merge("put", { main = "M0", side = "hand", to = "M1" })
      g:tap("tB", { from = "M1", to = "M2", machine = "B", rate = 100 }):sink("endM", { from = "M2", drain = false })
      return flow.solve(g)
    end
    -- (B needs 1 a second: with half of it on its belt already the hand moves the other half, and A gets all it can do)
    local r = build(0.5)
    near(r.machines.F.crafts, 3.5, "F with B's belt at half")
    near(r.machines.A.crafts, 3, "A with B's belt at half")
    near(r.machines.B.crafts, 1, "B with its belt at half")
    -- (with all B needs on its belt the hand moves nothing, and A still gets all it can do)
    local r2 = build(1)
    near(r2.machines.F.crafts, 3, "F with B's belt full")
    near(r2.machines.A.crafts, 3, "A with B's belt full")
    near(r2.machines.B.crafts, 1, "B with its belt full")
  end)

  -- (an assembler makes chests of plates, a recycler makes them back into plates, which go onto the assembler's belt after a supply that fills
  -- part of it: the recycler's plates find room for only what the supply leaves, so the loop runs at that)
  local function recycler_loop(supply)
    local g = flow.graph()
    g:machine("A", { inputs = { plate = 1 }, outputs = { chest = 1 }, time = 1, speed = 3 })
    g:machine("R", { inputs = { chest = 1 }, outputs = {}, time = 1, speed = 3 })
    g:machine("R_out", { inputs = {}, outputs = { plate = 1 }, time = 1, speed = 0 })
    g:follow("R_out", "R")
    g:edge("L0", 1):edge("L1", 1):edge("L2", 1)
    g:source("s", { out = "L0", items = { plate = supply } })
    g:drop("od", { from = "L0", to = "L1", machine = "R_out" })
    g:tap("ta", { from = "L1", to = "L2", machine = "A", rate = 5 }):sink("x", { from = "L2", drain = true })
    g:source("h0", { out = "h", items = {} }):drop("hd", { from = "h", to = "h1", machine = "A", rate = 5 })
    g:tap("ht", { from = "h1", to = "h2", machine = "R", rate = 5 }):sink("hx", { from = "h2", drain = false })
    return g
  end

  check("a recycler loop whose plates find room for only part of what it makes runs at what finds room", function()
    for _, case in ipairs({ { 0.3, 0.7 }, { 0.5, 0.5 }, { 0.8, 0.2 } }) do
      local job = flow.job(recycler_loop(case[1]), {})
      job:run(math.huge)
      local r = job.result
      assert(math.abs(r.machines.R.crafts - case[2]) < 1e-3, "supply " .. case[1] .. ": the recycler runs at " .. case[2] .. ", got " .. r.machines.R.crafts)
      assert(math.abs(r.machines.A.crafts - case[2]) < 1e-3, "supply " .. case[1] .. ": the assembler runs at " .. case[2] .. ", got " .. r.machines.A.crafts)
    end
  end)

  check("a job whose quick estimate ran first on the same graph gives what a job of its own gives", function()
    -- (the game makes the real job, then the quick estimate on the same graph, runs the quick one and then the real one; a machine that joins
    -- the game later makes the real job alone: both must come to the same figures, a slice at a time too)
    local function figures(r)
      local out = {}
      for _, id in ipairs({ "A", "R", "R_out" }) do
        out[#out + 1] = string.format("%s=%.9f/%s", id, r.machines[id].crafts, tostring(r.machines[id].limited_by))
      end
      return table.concat(out, " ") .. " units " .. r.units
    end
    for _, supply in ipairs({ 0.3, 0.8 }) do
      local alone = flow.job(recycler_loop(supply), { work = 200000 })
      alone:run(math.huge)
      local g = recycler_loop(supply)
      local real = flow.job(g, { work = 200000 })
      local quick = flow.job(g, { work = 200000, quick = true })
      quick:run(math.huge)
      real:run(math.huge)
      assert(figures(real.result) == figures(alone.result), "after the quick estimate " .. figures(real.result) .. ", alone " .. figures(alone.result))
      -- (and in slices, the quick estimate's slices between the real job's)
      local g2 = recycler_loop(supply)
      local sliced = flow.job(g2, { work = 200000 })
      local quick2 = flow.job(g2, { work = 200000, quick = true })
      local done, quick_done = false, false
      while not done do
        if not quick_done then
          quick_done = quick2:run(50)
        end
        done = sliced:run(50)
      end
      local g3 = recycler_loop(supply)
      local sliced_alone = flow.job(g3, { work = 200000 })
      while not sliced_alone:run(50) do end
      assert(figures(sliced.result) == figures(sliced_alone.result), "in slices " .. figures(sliced.result) .. ", alone " .. figures(sliced_alone.result))
    end
  end)

  -- A filtered inserter's tap carries its filter in `only` (see runtime/flow/flow_graph.lua): what it does not let through cannot reach the machine.
  check("an ingredient only a filtered inserter passes by, filtered against it, cannot reach the machine", function()
    local g = flow.graph()
    g:source("s", { out = "a", items = { iron = 5, copper = 5 } })
    g:machine("m", { inputs = { iron = 1, copper = 1 }, outputs = { plate = 1 }, time = 1, speed = 1 })
    g:tap("t", { from = "a", to = "b", machine = "m", rate = 10, group = "i1", only = { iron = true } })
    g:sink("k", { from = "b" })
    g:source("e", { out = "d0", items = {} }):drop("d", { from = "d0", to = "d1", machine = "m", rate = 10 }):sink("kd", { from = "d1" })
    local dead, why = flow.dead_machines(g)
    assert(dead.m and why.m == "input:copper", "dead " .. tostring(dead.m) .. " " .. tostring(why.m))
    local r = flow.solve(g)
    near(r.machines.m.crafts, 0)
    assert(r.machines.m.limited_by == "input:copper", tostring(r.machines.m.limited_by))
  end)

  check("a product whose only taker is an inserter filtered against it has no way out", function()
    local g = flow.graph()
    g:source("s", { out = "a", items = { iron = 5 } })
    g:machine("A", { inputs = { iron = 1 }, outputs = { gear = 1 }, time = 1, speed = 1 })
    g:tap("ta", { from = "a", to = "a2", machine = "A", rate = 10 })
    g:sink("ka", { from = "a2" })
    -- (as much copper as B takes: more, and the supply would keep the dead-ended belt packed, where no inserter finds room to drop)
    g:source("s2", { out = "g0", items = { copper = 1 } })
    g:drop("da", { from = "g0", to = "g1", machine = "A", rate = 10 })
    g:machine("B", { inputs = { gear = 1, copper = 1 }, outputs = {}, time = 1, speed = 1 })
    g:tap("tb", { from = "g1", to = "g2", machine = "B", rate = 10, only = { copper = true } })
    g:sink("kg", { from = "g2", drain = false })
    local dead, why = flow.dead_machines(g)
    assert(dead.A and why.A == "output:gear", "A: " .. tostring(why.A))
    -- (and unfiltered, the same inserter is a way out)
    g.nodes.tb.spec.only = nil
    dead = flow.dead_machines(g)
    assert(not dead.A, "unfiltered, the gears have a way out")
    near(flow.solve(g).machines.A.crafts, 1, "and the machine runs")
  end)

  -- A filter splitter sends the item it filters to its side only and every other item to the other side only (the recyclers behind filter
  -- splitters of a scrap line: they took turns for items that never came, until the budget was gone with a supercapacitor chain at nothing).
  check("an item a filter splitter sends the other way cannot reach a machine behind it", function()
    local g = flow.graph()
    g:source("s", { out = "a", items = { ice = 5, holmium = 5 } })
    g:splitter("f", { from = "a", to = { "left", "right" }, filter = { items = { ice = true }, side = 2 } })
    g:machine("melt", { inputs = { ice = 1 }, outputs = {}, time = 1, speed = 1 })
    g:machine("wrong", { inputs = { holmium = 1 }, outputs = {}, time = 1, speed = 1 })
    g:tap("tm", { from = "right", to = "right2", machine = "melt", rate = 10 })
    g:tap("tw", { from = "right2", to = "right3", machine = "wrong", rate = 10 })
    g:sink("kr", { from = "right3" })
    g:sink("kl", { from = "left" })
    local dead, why = flow.dead_machines(g)
    assert(dead.wrong and why.wrong == "input:holmium", "wrong: " .. tostring(why.wrong))
    assert(not dead.melt, "the ice comes the filter's way")
    local r = flow.solve(g)
    near(r.machines.melt.crafts, 1)
    near(r.machines.wrong.crafts, 0)
  end)

  -- A machine with two inserters out, one onto a belt that a machine further up already fills and one straight into another machine: the belt
  -- one waits with its hand full and the other takes all it needs (a chemical science design of Space Exploration: the second gear assembler
  -- handed its gears to the motor assembler, and every machine of it was shown at 0, the loop of gears, motors and engines run down to nothing).
  check("a machine's inserter onto a belt filled further up leaves its products to its other inserter", function()
    local g = flow.graph()
    for _, m in ipairs({ "B", "A" }) do
      g:machine(m, { inputs = { plate = 1 }, outputs = { gear = 1 }, time = 1, speed = 1 })
      g:source("p" .. m, { out = "pl" .. m, items = { plate = 15 } })
      g:tap("tp" .. m, { from = "pl" .. m, to = "pe" .. m, machine = m, rate = 2 })
      g:sink("ke" .. m, { from = "pe" .. m })
    end
    g:machine("M", { inputs = { gear = 1, plate = 1 }, outputs = { motor = 1 }, time = 1, speed = 0.833 })
    g:source("pM", { out = "plM", items = { plate = 15 } })
    g:tap("tpM", { from = "plM", to = "peM", machine = "M", rate = 2 })
    g:sink("keM", { from = "peM" })
    g:machine("U", { inputs = { gear = 2, motor = 2 }, outputs = { engine = 1 }, time = 1, speed = 0.35 })
    -- (the gear belt: B's gears first, then A's, to U, and a dead end)
    g:source("l0", { out = "L0", items = {} })
    g:drop("dB", { from = "L0", to = "L1", machine = "B", rate = 2 })
    g:drop("dA", { from = "L1", to = "L2", machine = "A", rate = 2 })
    g:tap("tUg", { from = "L2", to = "L3", machine = "U", rate = 2 })
    g:sink("kL", { from = "L3", drain = false })
    -- (A's other inserter hands gears straight to M)
    g:edge("h1", 0.88)
    g:edge("h2", 0.88)
    g:edge("h3", 0.88)
    g:source("h0", { out = "h1", items = {} })
    g:drop("dAh", { from = "h1", to = "h2", machine = "A", rate = 0.88, only = { gear = true } })
    g:tap("tMh", { from = "h2", to = "h3", machine = "M", rate = 0.88 })
    g:sink("kh", { from = "h3", drain = false, hand = true })
    -- (the motors to U, a dead end too)
    g:source("q0", { out = "Q0", items = {} })
    g:drop("dM", { from = "Q0", to = "Q1", machine = "M", rate = 2 })
    g:tap("tUm", { from = "Q1", to = "Q2", machine = "U", rate = 2 })
    g:sink("kQ", { from = "Q2", drain = false })
    g:source("e0", { out = "E0", items = {} })
    g:drop("dU", { from = "E0", to = "E1", machine = "U", rate = 2 })
    g:sink("kE", { from = "E1" })
    local r = flow.solve(g)
    near(r.machines.U.crafts, 0.35, "U makes all it can")
    near(r.machines.M.crafts, 0.7, "M makes the motors it needs")
    near(r.machines.A.crafts, 0.7, "A's gears go to M")
    near(r.machines.B.crafts, 0.7, "B's gears to U by the belt")
  end)
end
