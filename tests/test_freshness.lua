-- Tests of how spoiled items are where they go (core/freshness.lua), by hand-made graphs solved with core/flow.lua.
local flow = require("core.flow")
local freshness = require("core.freshness")

local function near(actual, expected, message)
  if math.abs((actual or -1) - expected) > 1e-6 then
    error((message or "") .. ": expected " .. expected .. ", got " .. tostring(actual), 2)
  end
end

-- (items that spoil, in seconds)
local LIFE = { mash = 100, jelly = 100, flux = 1000, egg = 200 }
local function life(item) return LIFE[item] end

-- A machine fed by two lanes from sources and putting its product on a drained lane.
local function machine_graph(spec, a_spoiled, b_spoiled, a_rate, b_rate)
  local g = flow.graph()
  g:edge("a1", 7.5):edge("a2", 7.5):edge("b1", 7.5):edge("b2", 7.5):edge("o0", 7.5):edge("o1", 7.5)
  g:source("sa", { out = "a1", items = { mash = a_rate or 10 }, spoiled = { mash = a_spoiled } })
  g:source("sb", { out = "b1", items = { jelly = b_rate or 10 }, spoiled = { jelly = b_spoiled } })
  g:tap("ta", { from = "a1", to = "a2", machine = "m", rate = 100 }):sink("ka", { from = "a2", drain = false })
  g:tap("tb", { from = "b1", to = "b2", machine = "m", rate = 100 }):sink("kb", { from = "b2", drain = false })
  g:machine("m", spec)
  g:source("so", { out = "o0", items = {} })
  g:drop("d", { from = "o0", to = "o1", machine = "m", rate = 100 }):sink("ko", { from = "o1" })
  return g
end

return function(check)
  check("freshness: a graph with nothing that spoils has no figures", function()
    local g = flow.graph()
    g:source("s", { out = "a", items = { iron = 5 } }):sink("k", { from = "a" })
    assert(freshness.compute(g, flow.solve(g), life) == nil)
  end)

  check("freshness: a lane adds its crossing time over the item's life to what the source put on", function()
    local g = flow.graph()
    g:edge("a", 7.5)
    g.edges.a.seconds = 10
    g:source("s", { out = "a", items = { mash = 5 }, spoiled = { mash = 0.2 } }):sink("k", { from = "a" })
    local f = freshness.compute(g, flow.solve(g), life)
    near(f.lanes.a.mash, 0.3, "0.2 + 10 s of 100")
    assert(#f.spoils == 0, "nothing spoils")
  end)

  check("freshness: a lane backed up from where it is taken off takes as much longer as it carries less", function()
    -- (a machine takes 1 a second of a lane fed 5: the lane before it stands packed, moving at 1 of its 7.5)
    local g = flow.graph()
    g:edge("a", 7.5):edge("b", 7.5):edge("o0", 1e6):edge("o1", 1e6)
    g.edges.a.seconds = 1
    g:source("s", { out = "a", items = { mash = 5 } })
    g:tap("t", { from = "a", to = "b", machine = "m", rate = 100 }):sink("k", { from = "b", drain = false })
    g:machine("m", { inputs = { mash = 1 }, outputs = { flux = 1 }, time = 1, speed = 1 })
    g:source("e", { out = "o0", items = {} }):drop("d", { from = "o0", to = "o1", machine = "m", rate = 100 }):sink("ko", { from = "o1" })
    local solution = flow.solve(g)
    near(solution.lanes.a.total, 1, "the machine takes 1 a second")
    local f = freshness.compute(g, solution, life)
    near(f.lanes.a.mash, 7.5 / 100, "1 s at full speed, 7.5 s backed up")
  end)

  check("freshness: a lane whose machine takes all it brings moves freely, though no more could be taken", function()
    local g = flow.graph()
    g:edge("a", 7.5):edge("b", 7.5):edge("o0", 1e6):edge("o1", 1e6)
    g.edges.a.seconds = 1
    g:source("s", { out = "a", items = { mash = 0.5 } })
    g:tap("t", { from = "a", to = "b", machine = "m", rate = 100 }):sink("k", { from = "b", drain = false })
    g:machine("m", { inputs = { mash = 1 }, outputs = { flux = 1 }, time = 1, speed = 1 })
    g:source("e", { out = "o0", items = {} }):drop("d", { from = "o0", to = "o1", machine = "m", rate = 100 }):sink("ko", { from = "o1" })
    local f = freshness.compute(g, flow.solve(g), life)
    near(f.lanes.a.mash, 1 / 100, "1 s, at full speed")
  end)

  check("freshness: a craft passes on its ingredients' average, each counted as the recipe takes it, and spoils from its start", function()
    local g = machine_graph({ inputs = { mash = 15, jelly = 12 }, outputs = { flux = 4 }, time = 6, speed = 2 }, 0.6, 0)
    local solution = flow.solve(g)
    near(solution.machines.m.crafts, 1 / 3, "at full speed")
    local f = freshness.compute(g, solution, life)
    -- (a craft takes 3 s; the input holds 2 crafts, so an item waits 1.5 crafts, 4.5 s)
    near(f.machines.m.inputs.mash, 0.6 + 4.5 / 100, "mash as a craft takes it")
    near(f.machines.m.inputs.jelly, 4.5 / 100, "jelly as a craft takes it")
    local base = (15 * (0.6 + 0.045) + 12 * 0.045) / 27
    near(f.machines.m.outputs.flux, base + 3 / 1000, "the product")
    near(f.lanes.o1.flux, base + 3 / 1000, "on its belt")
  end)

  check("freshness: a recipe whose products are always fresh gives them fresh", function()
    local g = machine_graph({ inputs = { mash = 15, jelly = 12 }, outputs = { egg = 1 }, time = 6, speed = 2 }, 0.6, 0.5)
    g.machines.m.fresh = { egg = true }
    local f = freshness.compute(g, flow.solve(g), life)
    near(f.machines.m.outputs.egg, 0, "fresh")
  end)

  check("freshness: an item that spoils on its way is named where it first does", function()
    local g = flow.graph()
    g:edge("a", 7.5):edge("b", 7.5)
    g.edges.a.seconds = 30
    g.edges.b.seconds = 30
    g:source("s", { out = "a", items = { mash = 5 }, spoiled = { mash = 0.5 } })
    g:pass("p", { from = "a", to = "b" }):sink("k", { from = "b" })
    local f = freshness.compute(g, flow.solve(g), life)
    near(f.lanes.b.mash, 1.1, "0.5 + 60 s of 100")
    assert(#f.spoils == 1 and f.spoils[1].lane == "b" and f.spoils[1].item == "mash", "it spoils on the second lane")
  end)

  check("freshness: every lane an item spoils on is listed, the warning names the first", function()
    local g = flow.graph()
    g:edge("a", 7.5):edge("b", 7.5)
    g.edges.a.seconds = 60
    g.edges.b.seconds = 60
    g:source("sa", { out = "a", items = { mash = 1 }, spoiled = { mash = 0.5 } }):sink("ka", { from = "a" })
    g:source("sb", { out = "b", items = { mash = 1 }, spoiled = { mash = 0.5 } }):sink("kb", { from = "b" })
    local f = freshness.compute(g, flow.solve(g), life)
    assert(#f.crossings == 2, "both lanes")
    assert(#f.spoils == 1, "one warning for the item")
  end)

  check("freshness: an item spoiling where it stands gives what it turns into fresh, and is no warning", function()
    -- (as runtime/flow/flow_graph.lua builds it: a `spoil` pseudo-machine taking the item off the lane and putting its result back)
    local g = flow.graph()
    g:edge("a", 7.5):edge("b", 7.5):edge("c", 7.5)
    g.edges.a.seconds = 1
    g:source("s", { out = "a", items = { mash = 1 }, spoiled = { mash = 0.9 } })
    g:machine("sp", { inputs = { mash = 1 }, outputs = { flux = 1 }, time = 1, speed = 1e6 })
    g.machines.sp.spoil = "mash"
    g:tap("t", { from = "a", to = "b", machine = "sp", rate = 1e6, only = { mash = true } })
    g:drop("d", { from = "b", to = "c", machine = "sp", rate = 1e6 }):sink("k", { from = "c" })
    local solution = flow.solve(g)
    near(solution.lanes.c.flow.flux, 1, "all of it turns")
    local f = freshness.compute(g, solution, life)
    near(f.lanes.c.flux, 0, "fresh")
    assert(#f.spoils == 0, "no warning")
  end)

  -- A machine made fresh eggs of mash, 0.1 a second (its input is held back), taken out by an inserter with a hand of `hand`.
  local function hand_graph(hand)
    local g = flow.graph()
    g:edge("a", 7.5):edge("b", 7.5):edge("o0", 7.5):edge("o1", 7.5)
    g:source("s", { out = "a", items = { mash = 0.1 } })
    g:tap("t", { from = "a", to = "b", machine = "m", rate = 100 }):sink("k", { from = "b", drain = false })
    g:machine("m", { inputs = { mash = 1 }, outputs = { egg = 1 }, time = 1, speed = 1 })
    g.machines.m.fresh = true
    g:source("e", { out = "o0", items = {} }):drop("d", { from = "o0", to = "o1", machine = "m", rate = 100, hand = hand }):sink("ko", { from = "o1" })
    return g
  end

  check("freshness: products wait in the output for a full hand, half a hand on average, from none to twice as long", function()
    local f = freshness.compute(hand_graph(3), flow.solve(hand_graph(3)), life)
    near(f.lanes.o1.egg, 15 / 200, "1.5 eggs stand there, made 0.1 a second: 15 s of 200")
    near(f.spread.o1.egg, 15 / 200, "as far either way")
  end)

  check("freshness: a hand whose products wait longer than they last: they leave spoiled, and turn on the lane they are put on", function()
    local g = hand_graph(50)
    g.edges.o1.seconds = 1 -- (a tile of belt)
    local f = freshness.compute(g, flow.solve(g), life)
    assert(f.lanes.o1.egg >= 0.99 and (f.spread.o1.egg or 0) == 0, "50 eggs take 500 s to make, well over their 200: " .. tostring(f.lanes.o1.egg))
    local found = false
    for _, crossing in ipairs(f.crossings) do
      found = found or (crossing.lane == "o1" and crossing.item == "egg" and crossing.share == 1)
    end
    assert(found, "all turn on the lane the inserter puts them on")
  end)

  check("freshness: a side-load mixes the two lanes by what each brings", function()
    local g = flow.graph()
    g:edge("m", 7.5):edge("s", 7.5):edge("o", 7.5)
    g:source("sm", { out = "m", items = { mash = 3 }, spoiled = { mash = 0.4 } })
    g:source("ss", { out = "s", items = { mash = 1 }, spoiled = { mash = 0 } })
    g:merge("j", { main = "m", side = "s", to = "o" }):sink("k", { from = "o" })
    local f = freshness.compute(g, flow.solve(g), life)
    near(f.lanes.o.mash, 0.3, "three parts at 0.4, one fresh")
  end)
end
