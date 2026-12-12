-- Unit tests for design parameters (core/params.lua and the way core/expand.lua uses them).
-- Loaded by tests/test_core.lua; `check`, `assert_equal`, `state` and `build_definitions` come from there.
local expand = require("core.expand")
local params = require("core.params")

return function(check, assert_equal, state, build_definitions)
  local function count_of(map)
    local n = 0
    for _ in pairs(map) do
      n = n + 1
    end
    return n
  end

  check("expressions: arithmetic, comparison, functions and names", function()
    assert_equal(params.evaluate("1 + 2 * 3", {}), 7)
    assert_equal(params.evaluate("(1 + 2) * 3", {}), 9)
    assert_equal(params.evaluate("2 ^ 3 ^ 2", {}), 512, "power is right associative")
    assert_equal(params.evaluate("-a + b", { a = 2, b = 5 }), 3)
    assert_equal(params.evaluate("max(a, 4) + floor(2.7)", { a = 9 }), 11)
    assert_equal(params.evaluate("a > 3 and b == 2", { a = 4, b = 2 }), true)
    assert_equal(params.evaluate("if(a > 3, 10, 20)", { a = 1 }), 20)
    assert_equal(params.evaluate('mode == "fast"', { mode = "fast" }), true)
    assert_equal(params.evaluate("not (1 < 2)", {}), false)
    assert_equal(params.evaluate("7 % 4", {}), 3)
  end)

  check("expressions: errors give nil and a reason, never an error", function()
    for _, text in ipairs({ "", "1 +", "foo", "1 / 0", "(1", "1 $ 2", "min(", "unknown(1)", '"open' }) do
      local value, reason = params.evaluate(text, {})
      assert_equal(value, nil, text)
      assert_equal(type(reason), "string", text)
    end
  end)

  local function parametric()
    return {
      inner = {
        id = "inner", name = "inner",
        params = { { id = "q1", name = "recipe", type = "recipe", default = "iron-gear-wheel" } },
        bindings = { m = { sets = { { path = "settings.recipe", param = "q1" } } } },
        elements = { m = state("assembling-machine-1", 0.5, 0.5, 0, { recipe = "iron-gear-wheel" }) },
        children = {},
      },
      outer = {
        id = "outer", name = "outer",
        params = {
          { id = "p1", name = "recipe", type = "recipe", default = "iron-gear-wheel" },
          { id = "p2", name = "count", type = "number", default = 2, min = 1, max = 6, integer = true },
          { id = "p3", name = "belt", type = "entity", default = "transport-belt" },
          { id = "p4", name = "extra", type = "boolean", default = false },
          { id = "p5", name = "double", type = "number", default = 0, formula = "count * 2" },
        },
        bindings = {
          a = { sets = { { path = "settings.recipe", param = "p1" } } },
          b = { sets = { { path = "name", param = "p3" } } },
          c = { when = { { param = "p4", op = "truthy" } } },
        },
        elements = {
          a = state("assembling-machine-2", 0.5, 0.5, 0, { recipe = "iron-gear-wheel", modules = { 1, 2 } }),
          b = state("transport-belt", 4.5, 0.5, 4, {}),
          c = state("small-electric-pole", 6.5, 0.5, 0, {}),
        },
        children = {
          k1 = { definition = "inner", position = { x = 10, y = 0 }, rotation = 0, params = { q1 = { param = "p1" } },
            loop = { id = 1, index = 1, count = 2, count_param = "p2", step = { x = 3, y = 0 } } },
          k2 = { definition = "inner", position = { x = 13, y = 0 }, rotation = 0, params = { q1 = { param = "p1" } },
            loop = { id = 1, index = 2, count = 2, count_param = "p2", step = { x = 3, y = 0 } } },
        },
      },
    }
  end

  check("parameter values: defaults, overrides, clamping, derived", function()
    local values = params.values(parametric().outer, { p2 = 99, p1 = "copper-cable" })
    assert_equal(values.p1, "copper-cable")
    assert_equal(values.p2, 6, "clamped to the maximum")
    assert_equal(values.p5, 12, "derived from the count")
    assert_equal(params.values(parametric().outer, { p2 = 0 }).p2, 1, "clamped to the minimum")
    assert_equal(params.values(parametric().outer, { p2 = "x" }).p2, 2, "not a number: the default")
    assert_equal(params.values(parametric().outer).p4, false)
  end)

  check("a binding puts the value into the part, defaults change nothing", function()
    local definitions = parametric()
    local plain = expand.local_elements(definitions, "outer")
    assert_equal(plain.a.settings.recipe, "iron-gear-wheel")
    assert_equal(plain.b.name, "transport-belt")
    assert_equal(plain.c, nil, "the optional pole is off by default")
    local custom = expand.local_elements(definitions, "outer", { p1 = "copper-cable", p3 = "fast-transport-belt", p4 = true })
    assert_equal(custom.a.settings.recipe, "copper-cable")
    assert_equal(custom.a.settings.modules[2], 2, "the rest of the settings stays")
    assert_equal(custom.b.name, "fast-transport-belt")
    assert_equal(custom.b.direction, 4)
    assert_equal(custom.c.name, "small-electric-pole")
    assert_equal(definitions.outer.elements.a.settings.recipe, "iron-gear-wheel", "the stored part is not changed")
  end)

  check("editing shows every conditional part", function()
    local elements = expand.local_elements(parametric(), "outer", nil, true)
    assert_equal(elements.c.name, "small-electric-pole")
  end)

  check("a grid of copies follows the parameter of its rows, and the parameter of its columns", function()
    local function grid_definitions()
      local definitions = parametric()
      definitions.outer.params[#definitions.outer.params + 1] = { id = "p6", name = "rows", type = "number", default = 2, min = 1, max = 5, integer = true }
      local function child(position_x, position_y, column, row)
        return { definition = "inner", position = { x = position_x, y = position_y }, rotation = 0,
          loop = { id = "r" .. row, index = column, count = 2, count_param = "p2", step = { x = 3, y = 0 },
            grid = { id = "g1", rows = 2, row = row, gap = 0, direction = "south", step = { x = 0, y = 3 }, rows_param = "p6" } } }
      end
      definitions.outer.children = { k1 = child(10, 0, 1, 0), k2 = child(13, 0, 2, 0), k3 = child(10, 3, 1, 1), k4 = child(13, 3, 2, 1) }
      return definitions
    end
    local base = count_of(expand.local_elements(grid_definitions(), "outer", { p2 = 2, p6 = 2 }))
    assert_equal(base, 2 + 4, "two parts of its own, four copies in two rows")
    assert_equal(count_of(expand.local_elements(grid_definitions(), "outer", { p2 = 2, p6 = 3 })), 2 + 6, "a third row is laid on")
    assert_equal(count_of(expand.local_elements(grid_definitions(), "outer", { p2 = 2, p6 = 1 })), 2 + 2, "one row")
    assert_equal(count_of(expand.local_elements(grid_definitions(), "outer", { p2 = 4, p6 = 2 })), 2 + 8, "four columns, two rows")
    assert_equal(count_of(expand.local_elements(grid_definitions(), "outer", { p2 = 4, p6 = 3 })), 2 + 12, "four columns, three rows")
    local third = expand.local_elements(grid_definitions(), "outer", { p2 = 2, p6 = 3 })
    local found = false
    for _, element in pairs(third) do
      if element.position.y == 6.5 and element.position.x == 10.5 then
        found = true
      end
    end
    assert_equal(found, true, "the third row is a row further on")
  end)

  check("a child gets the parent's value, and a loop follows its count", function()
    local definitions = parametric()
    local default = expand.local_elements(definitions, "outer")
    assert_equal(count_of(default), 2 + 2, "two parts and a loop of two")
    assert_equal(default["k1/m"].settings.recipe, "iron-gear-wheel")
    local more = expand.local_elements(definitions, "outer", { p2 = 4, p1 = "copper-cable" })
    assert_equal(more["k1/m"].settings.recipe, "copper-cable", "the child's parameter follows the parent's")
    assert_equal(more["loop_1_3/m"].position.x, 16.5, "more copies go along the step")
    assert_equal(more["loop_1_4/m"].position.x, 19.5)
    assert_equal(count_of(more), 2 + 4)
    local fewer = expand.local_elements(definitions, "outer", { p2 = 1 })
    assert_equal(fewer["k2/m"], nil)
    assert_equal(fewer["k1/m"].name, "assembling-machine-1")
    assert_equal(count_of(fewer), 2 + 1)
  end)

  check("a test part beside the end of a repeat moves with its count", function()
    local definitions = parametric()
    -- (a drain after the last copy, a supply before the first, one beside the design's own belt)
    definitions.outer.tests = { { name = "lb-supply", x = 15.5, y = 0.5 }, { name = "lb-supply", x = 9.5, y = 0.5 },
      { name = "lb-supply", x = 4.5, y = 1.5 } }
    local anchors = expand.test_anchors(definitions, "outer")
    assert_equal(anchors[1], "k2", "the drain belongs to the last copy")
    assert_equal(anchors[2], "k1")
    assert_equal(anchors[3], false, "the design's own belt is nearer")
    local function at(values)
      local tests = expand.local_tests(definitions, "outer", values, anchors)
      return tests[1].x, tests[2].x, tests[3].x
    end
    local drain, supply, own = at({ p2 = 2 })
    assert_equal(drain, 15.5, "the stored count: where it was placed")
    assert_equal(supply, 9.5)
    assert_equal(own, 4.5)
    drain, supply = at({ p2 = 4 })
    assert_equal(drain, 21.5, "two copies more: two steps on")
    assert_equal(supply, 9.5, "the start of the row stays")
    drain = at({ p2 = 1 })
    assert_equal(drain, 12.5, "one copy: a step back")
    local tests = expand.local_tests(definitions, "outer", { p2 = 4 })
    assert_equal(tests[1].stored_x, 15.5, "where it was placed is kept")
    assert_equal(definitions.outer.tests[1].x, 15.5, "the stored test part is not changed")
  end)

  check("a test part beside the last row of a grid moves with its rows and columns", function()
    local definitions = parametric()
    definitions.outer.params[#definitions.outer.params + 1] = { id = "p6", name = "rows", type = "number", default = 2, min = 1, max = 5, integer = true }
    local function child(position_x, position_y, column, row)
      return { definition = "inner", position = { x = position_x, y = position_y }, rotation = 0,
        loop = { id = "r" .. row, index = column, count = 2, count_param = "p2", step = { x = 3, y = 0 },
          grid = { id = "g1", rows = 2, row = row, gap = 0, direction = "south", step = { x = 0, y = 3 }, rows_param = "p6" } } }
    end
    definitions.outer.children = { k1 = child(10, 0, 1, 0), k2 = child(13, 0, 2, 0), k3 = child(10, 3, 1, 1), k4 = child(13, 3, 2, 1) }
    definitions.outer.tests = { { name = "lb-supply", x = 15.5, y = 3.5 }, { name = "lb-supply", x = 15.5, y = 0.5 } }
    local tests = expand.local_tests(definitions, "outer", { p2 = 4, p6 = 3 })
    assert_equal(tests[1].x, 21.5, "the last row's end: two columns on")
    assert_equal(tests[1].y, 6.5, "and a row down")
    assert_equal(tests[2].x, 21.5, "the first row's end: two columns on")
    assert_equal(tests[2].y, 0.5, "and not down")
    tests = expand.local_tests(definitions, "outer", { p2 = 2, p6 = 1 })
    assert_equal(tests[1].y, 0.5, "one row: a row up")
  end)

  check("a link with a condition, and a link that places the design a parameter names", function()
    local definitions = parametric()
    definitions.alt = { id = "alt", name = "alt", elements = { z = state("lab", 0.5, 0.5) }, children = {} }
    definitions.outer.children = {
      opt = { definition = "inner", position = { x = 0, y = 5 }, rotation = 0, when = { { param = "p4", op = "truthy" } } },
      pick = { definition = "inner", position = { x = 0, y = 9 }, rotation = 0, design_param = "p6" },
    }
    definitions.outer.params[#definitions.outer.params + 1] = { id = "p6", name = "variant", type = "design", default = "inner" }
    local default = expand.local_elements(definitions, "outer")
    assert_equal(default["opt/m"], nil)
    assert_equal(default["pick/m"].name, "assembling-machine-1")
    local changed = expand.local_elements(definitions, "outer", { p4 = true, p6 = "alt" })
    assert_equal(changed["opt/m"].name, "assembling-machine-1")
    assert_equal(changed["pick/z"].name, "lab", "the other design is placed")
    assert_equal(changed["pick/m"], nil)
    local unknown = expand.local_elements(definitions, "outer", { p6 = "gone" })
    assert_equal(unknown["pick/m"].name, "assembling-machine-1", "an unknown design falls back to the default")
  end)

  check("instance placement uses the instance's values", function()
    local placed = expand.instance_elements(parametric(), "outer", { position = { x = 100, y = 100 }, rotation = 1,
      params = { p1 = "copper-cable" } })
    assert_equal(placed.a.settings.recipe, "copper-cable")
    assert_equal(placed.a.position.x, 100 - 0.5)
  end)

  check("sanitized overrides drop what no longer applies", function()
    local definitions = parametric()
    local kept = params.sanitize(definitions.outer, { p1 = "iron-gear-wheel", p2 = 4, gone = 1, p5 = 99 })
    assert_equal(kept.p1, nil, "equal to the default")
    assert_equal(kept.p2, 4)
    assert_equal(kept.gone, nil, "unknown parameter")
    assert_equal(kept.p5, nil, "derived values cannot be set")
  end)

  check("conditions", function()
    local values = { a = 3, b = "x", c = false }
    assert_equal(params.holds({ param = "a", op = ">=", value = 3 }, values), true)
    assert_equal(params.holds({ param = "a", op = "<", value = 3 }, values), false)
    assert_equal(params.holds({ param = "b", op = "==", value = "x" }, values), true)
    assert_equal(params.holds({ param = "b", op = "~=", value = "x" }, values), false)
    assert_equal(params.holds({ param = "c", op = "falsy" }, values), true)
    assert_equal(params.holds({ param = "gone", op = "==", value = 1 }, values), true, "a missing parameter does not hide anything")
  end)


  check("a design parameter that names a design containing the current one falls back to the link's design", function()
    local definitions = parametric()
    definitions.top = { id = "top", name = "top", elements = {}, children = {
      slot = { definition = "inner", position = { x = 0, y = 0 }, rotation = 0, design_param = "d" } },
      params = { { id = "d", name = "which", type = "design", default = "inner" } } }
    definitions.wrap = { id = "wrap", name = "wrap", elements = {}, children = {
      t = { definition = "top", position = { x = 0, y = 0 }, rotation = 0 } } }
    -- "wrap" contains "top": naming it inside "top" would be a cycle; "top" itself too.
    for _, value in ipairs({ "top", "wrap" }) do
      local elements = expand.local_elements(definitions, "top", { d = value })
      assert_equal(elements["slot/m"].name, "assembling-machine-1", value)
    end
  end)

  check("a design depends on those a design parameter may name", function()
    local definitions = parametric()
    definitions.top = { id = "top", name = "top", elements = {}, children = {},
      params = { { id = "d", name = "which", type = "design", default = "inner", options = { "inner", "outer" } } } }
    assert_equal(expand.depends_on(definitions, "top", "inner"), true)
    assert_equal(expand.depends_on(definitions, "top", "outer"), true)
    assert_equal(expand.depends_on(definitions, "inner", "top"), false)
    assert_equal(expand.depends_on(definitions, "top", "top"), false)
  end)

  check("if() takes the branch it is told to, false included", function()
    assert_equal(params.evaluate("if(1 > 0, false, 7)", {}), false)
    assert_equal(params.evaluate("if(1 < 0, 7, false)", {}), false)
    assert_equal(params.evaluate("if(2 > 1, 3, 4)", {}), 3)
    assert_equal(params.evaluate("if(n > 0, 10 / n, 0)", { n = 0 }), 0, "the branch not taken may divide by zero")
    assert_equal(params.evaluate("if(n > 0, 10 / n, 0)", { n = 5 }), 2)
    local value, reason = params.evaluate("if(n < 1, 10 / n, 0)", { n = 0 })
    assert_equal(value, nil, "the branch taken still fails")
    assert_equal(type(reason), "string")
  end)

  check("names the formulas use cannot be parameter names", function()
    assert_equal(params.clean_name("and"), "and_")
    assert_equal(params.clean_name("max"), "max_")
    assert_equal(params.clean_name("order"), "order")
  end)

  check("a choice whose default left its options takes the first option", function()
    local param = { id = "c", name = "c", type = "choice", options = { "x", "y" }, default = "gone" }
    assert_equal(params.coerce(param, "q"), "x")
    assert_equal(params.coerce({ id = "c", name = "c", type = "choice", options = {}, default = nil }, "q"), nil)
  end)

  check("wires and tiles follow the same children as the parts", function()
    local definitions = parametric()
    definitions.inner.wires = { { a = "m", ca = 1, b = "m", cb = 2 } }
    definitions.outer.wires = {}
    local wires = expand.local_wires(definitions, "outer", { p2 = 4 })
    assert_equal(#wires, 4, "a wire for each of the four copies of the loop")
    local fewer = expand.local_wires(definitions, "outer", { p2 = 1 })
    assert_equal(#fewer, 1)
  end)

  check("rules work a parameter out from others: the first rule that holds, else the default, in any order", function()
    local definition = { params = {
      { id = "a", name = "belt", type = "entity", default = "transport-belt",
        rules = { { when = { { param = "t", op = "==", value = "fast" } }, value = "fast-transport-belt" },
          { when = { { param = "n", op = ">=", value = 4 } }, value = "express-transport-belt" } } },
      { id = "t", name = "tier", type = "choice", options = { "basic", "fast" }, default = "basic" },
      { id = "n", name = "lanes", type = "number", default = 2 },
    } }
    local values = params.values(definition, {})
    assert_equal(values.a, "transport-belt", "no rule holds: the default")
    assert_equal(params.values(definition, { t = "fast" }).a, "fast-transport-belt", "a rule on a parameter listed after it")
    assert_equal(params.values(definition, { n = 6 }).a, "express-transport-belt", "another rule")
    assert_equal(params.values(definition, { t = "fast", n = 6 }).a, "fast-transport-belt", "the first one that holds wins")
    assert_equal(next(params.sanitize(definition, { a = "x" })), nil, "a derived parameter is not chosen")
    -- one derived parameter reading another
    definition.params[3] = { id = "n", name = "lanes", type = "number", default = 2,
      rules = { { when = { { param = "t", op = "==", value = "fast" } }, value = 4 } } }
    definition.params[1].rules = { definition.params[1].rules[2] }
    assert_equal(params.values(definition, { t = "fast" }).a, "express-transport-belt", "rules chained")
  end)

  check("formulas: ingredient of, product of and item facts, like the game's own parameters", function()
    local saved = params.facts
    params.facts = {
      recipe = function(name)
        local recipes = {
          ["steel-plate"] = { ingredients = { { type = "item", name = "iron-plate", amount = 5 } },
            products = { { type = "item", name = "steel-plate", amount = 1 } }, time = 16 },
          ["advanced-oil-processing"] = {
            ingredients = { { type = "fluid", name = "water", amount = 50 }, { type = "fluid", name = "crude-oil", amount = 100 } },
            products = { { type = "fluid", name = "heavy-oil", amount = 25 }, { type = "fluid", name = "light-oil", amount = 45 },
              { type = "fluid", name = "petroleum-gas", amount = 55 } }, time = 5 },
          ["electronic-circuit"] = { ingredients = { { type = "item", name = "iron-plate", amount = 1 },
            { type = "item", name = "copper-cable", amount = 3 } }, products = { { type = "item", name = "electronic-circuit", amount = 1 } }, time = 0.5 },
        }
        return recipes[name]
      end,
      item = function(name)
        return ({ ["iron-plate"] = { stack_size = 100, rocket_capacity = 1000 } })[name]
      end,
      recipe_of = function(name)
        return name
      end,
    }
    local ok, failure = pcall(function()
      assert_equal(params.evaluate("ingredient(r, 1)", { r = "steel-plate" }), "iron-plate")
      assert_equal(params.evaluate("item_ingredient(r, 2)", { r = "electronic-circuit" }), "copper-cable")
      assert_equal(params.evaluate("fluid_product(r, 3)", { r = "advanced-oil-processing" }), "petroleum-gas")
      assert_equal(params.evaluate("ingredient_amount(r, 2) * 2", { r = "electronic-circuit" }), 6)
      assert_equal(params.evaluate("crafting_time(r)", { r = "steel-plate" }), 16)
      assert_equal(params.evaluate("stack_size(ingredient(r, 1))", { r = "steel-plate" }), 100, "functions nest")
      assert_equal(params.evaluate("rocket_capacity(\"iron-plate\")", {}), 1000)
      assert_equal(params.evaluate('if(fast, item_ingredient(r, 1), "copper-plate")', { fast = false, r = "steel-plate" }), "copper-plate")
      assert_equal(params.evaluate("item_ingredient(r, 2)", { r = "steel-plate" }), "", "no second ingredient: nothing, the slot stays empty")
      assert_equal(params.evaluate("ingredient_amount(r, 2)", { r = "steel-plate" }), 0)
      assert_equal(params.evaluate("ingredient_amount(r, i)", { r = "electronic-circuit", i = "copper-cable" }), 3, "the amount of a named ingredient")
      assert_equal(params.evaluate("ingredient_amount(r, i)", { r = "electronic-circuit", i = "" }), 0)
      assert_equal(params.evaluate("stack_size(i)", { i = "" }), 0)
      local value, reason = params.evaluate("ingredient(r, 1)", { r = "nothing" })
      assert_equal(reason, "no-recipe|nothing")
      value, reason = params.evaluate("ingredient(3, 1)", {})
      assert_equal(reason, "not-text")
      -- a parameter worked out from one listed after it, and one from that (any order, as for numbers)
      local definition = { params = {
        { id = "i", name = "input", type = "item", formula = "item_ingredient(recipe, 1)", default = "copper-plate" },
        { id = "s", name = "stack", type = "number", formula = "stack_size(input)" },
        { id = "r", name = "recipe", type = "recipe", default = "steel-plate" },
      } }
      local values = params.values(definition, {})
      assert_equal(values.i, "iron-plate", "an item ingredient of a recipe parameter")
      assert_equal(values.s, 100, "a number from the item worked out")
      assert_equal(params.values(definition, { r = "electronic-circuit" }).i, "iron-plate")
      assert_equal(params.values(definition, { r = "nothing" }).i, "copper-plate", "no such recipe: the default")
      assert_equal(params.clean_name("ingredient"), "ingredient_", "the functions' names are taken")
    end)
    params.facts = saved
    assert(ok, failure)
    local _, reason = params.evaluate("ingredient(r, 1)", { r = "steel-plate" })
    assert_equal(reason, "no-facts", "outside the game")
  end)

  check("a signal bound before it was set (an empty condition) is made when the parameter writes it, of the parameter's kind", function()
    local state = { name = "inserter", position = { x = 0, y = 0 }, settings = { control_behavior = { circuit_condition = { comparator = "<" } } } }
    local sets = { { path = "settings.control_behavior.circuit_condition.first_signal.name", param = "i", kind = "item" },
      { path = "settings.control_behavior.circuit_condition.second_signal.name", param = "r", kind = "recipe" } }
    local result = params.apply_sets(state, sets, { i = "iron-plate", r = "iron-gear-wheel" })
    local condition = result.settings.control_behavior.circuit_condition
    assert(condition.first_signal and condition.first_signal.name == "iron-plate" and condition.first_signal.type == nil, "first signal made, an item")
    assert(condition.second_signal and condition.second_signal.name == "iron-gear-wheel" and condition.second_signal.type == "recipe", "second signal a recipe")
    assert(state.settings.control_behavior.circuit_condition.first_signal == nil, "the state given is left as it is")
  end)

  check("request slots bound to ingredient parameters follow the recipe; a missing ingredient leaves its slot empty", function()
    local saved = params.facts
    params.facts = {
      recipe = function(name)
        return ({
          ["electronic-circuit"] = { ingredients = { { type = "item", name = "iron-plate", amount = 1 }, { type = "item", name = "copper-cable", amount = 3 } },
            products = { { type = "item", name = "electronic-circuit", amount = 1 } }, time = 0.5 },
          ["steel-plate"] = { ingredients = { { type = "item", name = "iron-plate", amount = 5 } },
            products = { { type = "item", name = "steel-plate", amount = 1 } }, time = 16 },
        })[name]
      end,
      item = function(name)
        return ({ ["iron-plate"] = { stack_size = 100 }, ["copper-cable"] = { stack_size = 200 } })[name]
      end,
    }
    local ok, failure = pcall(function()
      local definition = { params = {
        { id = "r", name = "recipe", type = "recipe", default = "steel-plate" },
        { id = "i1", name = "recipe_item1", type = "item", formula = "item_ingredient(recipe, 1)" },
        { id = "n1", name = "recipe_count1", type = "number", formula = "ingredient_amount(recipe, recipe_item1) * 5" },
        { id = "i2", name = "recipe_item2", type = "item", formula = "item_ingredient(recipe, 2)" },
        { id = "n2", name = "recipe_count2", type = "number", formula = "ingredient_amount(recipe, recipe_item2) * 5" },
      } }
      local slot = "settings.request_filters.sections.#1.filters.#"
      local sets = { { path = slot .. "1.name", param = "i1" }, { path = slot .. "1.count", param = "n1" },
        { path = slot .. "2.name", param = "i2" }, { path = slot .. "2.count", param = "n2" } }
      local values = params.values(definition, {})
      assert_equal(values.i2, "", "steel has one ingredient: the second is nothing")
      local chest = { name = "requester-chest", settings = { request_filters = { sections = {
        { index = 1, filters = { { index = 1, name = "steel-plate", quality = "normal", comparator = "=", count = 40 } } },
        { index = 2, filters = { { index = 1, name = "coal", count = 5 } } } } } } }
      local placed = params.apply_sets(chest, sets, values)
      local filters = placed.settings.request_filters.sections[1].filters
      assert_equal(#filters, 1, "the empty slot is not made")
      assert_equal(filters[1].name, "iron-plate")
      assert_equal(filters[1].count, 25)
      assert_equal(placed.settings.request_filters.sections[2].filters[1].name, "coal", "the other sections stay")
      assert_equal(chest.settings.request_filters.sections[1].filters[1].name, "steel-plate", "the state given is not changed")
      -- the second slot is made when the recipe has a second ingredient, and emptied again
      local circuit = params.apply_sets(placed, sets, params.values(definition, { r = "electronic-circuit" }))
      filters = circuit.settings.request_filters.sections[1].filters
      assert_equal(#filters, 2)
      assert_equal(params.read_path(circuit, slot .. "2.name"), "copper-cable")
      assert_equal(params.read_path(circuit, slot .. "2.count"), 15)
      assert_equal(params.read_path(circuit, slot .. "1.count"), 5)
      local back = params.apply_sets(circuit, sets, values)
      assert_equal(#back.settings.request_filters.sections[1].filters, 1, "and emptied again")
      -- a chest with no requests at all gets the list
      local empty = params.apply_sets({ name = "requester-chest", settings = {} }, sets, params.values(definition, { r = "electronic-circuit" }))
      assert_equal(params.read_path(empty, slot .. "2.name"), "copper-cable")
      assert_equal(empty.settings.request_filters.sections[1].index, 1)
    end)
    params.facts = saved
    assert(ok, failure)
  end)

  check("a definition without parameters expands as before", function()
    local elements = expand.local_elements(build_definitions(), "line", { whatever = 1 })
    assert_equal(count_of(elements), 5)
  end)
end
