-- Tests of the runtime modules that need no game: how figures are written (runtime/base/format.lua), names with icons
-- (runtime/library/richname.lua), item keys of a quality (runtime/base/item_key.lua, with a stand-in for the game's prototypes) and the causes at
-- the bottom of each machine's shortfall (runtime/flow/root_cause.lua).
local format = require("runtime.base.format")
local richname = require("runtime.library.richname")
local item_key = require("runtime.base.item_key")
local root_cause = require("runtime.flow.root_cause")

return function(check, assert_equal)
  -- ---- format
  check("a rate is whole above a hundred, one decimal above one, two significant digits below", function()
    assert_equal(format.rate(150.4), "150")
    assert_equal(format.rate(2.345), "2.3")
    assert_equal(format.rate(1 / 30), "0.033", "a slow item is not 0.0")
    assert_equal(format.rate(0), "0")
    assert_equal(format.rate(0 / 0), "0", "not a number")
  end)

  check("a kept rate keeps three significant digits below a tenth, and nothing below a hundred-millionth", function()
    assert_equal(format.kept(0.123456), 0.12)
    assert_equal(format.kept(0.0012345), 0.00123)
    assert_equal(format.kept(1e-9), nil)
  end)

  check("a readable rate is a second, a minute, or how long one takes", function()
    assert_equal(format.readable(2.5), "2.5/s")
    assert_equal(format.readable(0.1), "6.0/min")
    local every = format.readable(1 / (11 * 3600))
    assert_equal(type(every), "table", "a localised 'every'")
    assert_equal(every[1], "lb.every")
    assert_equal(every[2], "11 h")
    assert_equal(format.readable(1 / (3 * 86400))[2], "3.0 d")
  end)

  check("a rate too small for its unit is written in a larger one, with the unit", function()
    assert_equal(format.small(5 / 3600), "5.0/h")
    assert_equal(format.small(2 / 86400), "2.0/d")
    local write = function(value) return string.format("%g", value) end
    assert_equal(format.in_unit(0.5, 60, write), "30", "a minute's figure as written")
    assert_equal(format.in_unit(0.001, 1, write), "3.6/h", "a thousandth a second reads per hour")
  end)

  check("electric power is in the unit that suits it", function()
    assert_equal(format.watts(1.5e9), "1.50 GW")
    assert_equal(format.watts(2.5e6), "2.50 MW")
    assert_equal(format.watts(1500), "1.5 kW")
    assert_equal(format.watts(999.4), "999 W")
  end)

  -- ---- richname
  check("an icon in a name is two letters wide, a letter of several bytes one", function()
    assert_equal(richname.width("abc"), 3)
    assert_equal(richname.width("[item=iron-plate]ab"), 4)
    assert_equal(richname.width("äb"), 2)
    assert_equal(richname.width(nil), 0)
  end)

  check("a name too long is shortened with an ellipsis, never cutting a tag and with no space before it", function()
    assert_equal(richname.shorten("short", 10), "short", "one that fits is left")
    assert_equal(richname.shorten("[item=iron-plate] Iron smelting", 6), "[item=iron-plate] Ir…")
    assert_equal(richname.shorten("ab[item=x]cd", 3), "ab…", "the tag is left out whole")
    assert_equal(richname.shorten("ab cd", 4), "ab…", "the space before the ellipsis goes")
  end)

  -- ---- item_key (the game's prototypes stood in for: a quality "rare", a fluid "water")
  check("an item of a quality is one key, split back into its name and quality", function()
    local before = prototypes
    prototypes = { quality = { normal = {}, rare = {} }, fluid = { water = {} } }
    local ok, err = pcall(function()
      assert_equal(item_key.of("iron-plate", "rare"), "iron-plate@rare")
      assert_equal(item_key.of("iron-plate", "normal"), "iron-plate", "a normal one is its name")
      assert_equal(item_key.of("iron-plate", { name = "rare" }), "iron-plate@rare", "a quality given as a prototype")
      local name, quality = item_key.split("iron-plate@rare")
      assert_equal(name, "iron-plate")
      assert_equal(quality, "rare")
      name, quality = item_key.split("odd@thing")
      assert_equal(name, "odd@thing", "an @ that is no quality stays in the name")
      assert_equal(quality, nil)
      assert_equal(item_key.icon("water"), "[fluid=water]")
      assert_equal(item_key.icon("iron-plate@rare"), "[item=iron-plate,quality=rare]")
      assert_equal(item_key.icon("lb-heat"), "[item=heat-pipe]", "heat shows as a heat pipe")
    end)
    prototypes = before
    if not ok then
      error(err, 0)
    end
  end)

  -- ---- root_cause
  local function machines()
    return {
      { id = "m1", recipe = "gear", crafts = 0.5, max = 1, x = 0, y = 0,
        diagnosis = { kind = "input", roots = { { kind = "supply", item = "iron", at = { { x = 5, y = 0 }, { x = 1, y = 0 } }, sources = { "s1" } } } } },
      { id = "m2", recipe = "gear", crafts = 0.2, max = 1,
        diagnosis = { kind = "supplier_blocked", roots = { { kind = "supply", item = "iron" }, { kind = "lane", item = "copper" } } } },
      { id = "m3", recipe = "circuit", crafts = 1, max = 1 },
      { id = "m4", recipe = "gear", crafts = 0.1, max = 1, diagnosis = { kind = "demand", roots = { { kind = "supply", item = "x" } } } },
    }
  end

  check("the cause that loses the most comes first, a machine with two causes sharing its loss between them", function()
    local list = machines()
    local causes, entries = root_cause.resolve(list)
    assert_equal(#entries, 4, "every machine with a recipe")
    assert_equal(#causes, 2)
    assert_equal(causes[1].kind .. ":" .. causes[1].item, "supply:iron")
    assert_equal(math.abs(causes[1].lost - 0.9) < 1e-9, true, "half of m1 and half of m2's 0.8: " .. causes[1].lost)
    assert_equal(causes[1].count, 2)
    assert_equal(causes[1].direct, 1, "m2 only waits on it further away")
    assert_equal(causes[2].kind .. ":" .. causes[2].item, "lane:copper")
  end)

  check("each machine held back points at its first cause, the nearest places first", function()
    local list = machines()
    root_cause.resolve(list)
    local m1, m2, m3, m4 = list[1], list[2], list[3], list[4]
    assert_equal(m1.cause_kind, "supply")
    assert_equal(m1.cause_direct, true)
    assert_equal(m1.cause_at[1].x, 1, "the nearer place first")
    assert_equal(m1.cause_sources[1], "s1")
    assert_equal(m2.cause_direct, false)
    assert_equal(m2.cause_sources[1], "m2", "with no source named, itself")
    assert_equal(m3.cause_kind, nil, "a machine at full speed is not held back")
    assert_equal(m4.cause_kind, nil, "nor one that makes only as much as is used")
  end)
end
