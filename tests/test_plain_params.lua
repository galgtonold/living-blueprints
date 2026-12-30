-- The game's own blueprint parameters made a design's (core/plain_params.lua).
local plain = require("core.plain_params")
local params = require("core.params")

return function(check, assert_equal, state)
  local RECIPES = {
    ["burner-inserter"] = { ingredients = { { type = "item", name = "iron-plate", amount = 1 }, { type = "item", name = "iron-gear-wheel", amount = 2 } },
      products = { { type = "item", name = "burner-inserter", amount = 1 } }, time = 0.5 },
    ["pipe"] = { ingredients = { { type = "item", name = "iron-plate", amount = 3 } }, products = { { type = "item", name = "pipe", amount = 1 } }, time = 1 },
  }
  local function with_facts(run)
    local before = params.facts
    params.facts = {
      recipe = function(name) return RECIPES[name] end,
      item = function() return { stack_size = 50, rocket_capacity = 100 } end,
      recipe_of = function(name) return RECIPES[name] and name end,
    }
    local ok, failure = pcall(run)
    params.facts = before
    if not ok then
      error(failure, 0)
    end
  end
  local function slot(index, name, count)
    return { index = index, name = name, quality = "normal", comparator = "=", count = count }
  end
  -- A mall cell: a machine, and a chest that asks for the two ingredients.
  local function cell(recipe, first, second, count)
    local filters = {}
    if first then filters[#filters + 1] = slot(1, first, count) end
    if second then filters[#filters + 1] = slot(2, second, count) end
    return { state("assembling-machine-2", 1.5, 1.5, 0, { recipe = recipe }),
      state("requester-chest", 4.5, 1.5, 0, { request_filters = { sections = { { index = 1, filters = filters } } } }) }
  end
  local MALL = {
    { type = "id", id = "parameter-0", name = "Product" },
    { type = "id", id = "parameter-1", name = "First", ["ingredient-of"] = "parameter-0" },
    { type = "id", id = "parameter-2", name = "Second", ["ingredient-of"] = "parameter-0" },
    { type = "number", number = "200", name = "Amount" },
  }
  local function filters_of(part)
    return part.settings.request_filters.sections[1].filters
  end

  check("plain parameters: a recipe, its ingredients and an amount become ours", function()
    local translated = plain.translate(MALL, cell("parameter-0", "parameter-1", "parameter-2", 200))
    local kinds = {}
    for _, param in ipairs(translated.params) do
      kinds[#kinds + 1] = param.name .. ":" .. param.type .. ":" .. (param.formula or "-")
    end
    assert_equal(table.concat(kinds, " "), "Product:recipe:- First:item:ingredient(Product, 1) Second:item:ingredient(Product, 2) Amount:number:-")
    assert_equal(translated.bindings[1].sets[1].path, "settings.recipe")
    assert_equal(#translated.bindings[2].sets, 4)
    assert_equal(#translated.notes, 0)
  end)

  check("plain parameters: with nothing chosen the parts are empty, and a choice fills them again", function()
    with_facts(function()
      local raw = cell("parameter-0", "parameter-1", "parameter-2", 200)
      local translated = plain.translate(MALL, raw)
      local empty = plain.emptied(translated, raw)
      assert_equal(empty[1].settings.recipe, nil)
      assert_equal(#filters_of(empty[2]), 0)
      local values = params.values({ params = translated.params }, { p1 = "burner-inserter" })
      assert_equal(params.apply_sets(empty[1], translated.bindings[1].sets, values).settings.recipe, "burner-inserter")
      local filled = filters_of(params.apply_sets(empty[2], translated.bindings[2].sets, values))
      assert_equal(filled[1].name .. filled[1].count .. filled[2].name .. filled[2].count, "iron-plate200iron-gear-wheel200")
      -- (a recipe with one ingredient leaves the second slot empty)
      values = params.values({ params = translated.params }, { p1 = "pipe" })
      assert_equal(#filters_of(params.apply_sets(empty[2], translated.bindings[2].sets, values)), 1)
    end)
  end)

  check("plain parameters: a slot emptied and filled again keeps its amount and its place", function()
    local raw = cell("parameter-0", "parameter-1", "iron-ore", 30)
    local translated = plain.translate({ MALL[1], { type = "id", id = "parameter-1", name = "Extra" } }, raw)
    local empty = plain.emptied(translated, raw)
    assert_equal(#filters_of(empty[2]), 1)
    local filled = filters_of(params.apply_sets(empty[2], translated.bindings[2].sets, { p2 = "coal" }))
    assert_equal(filled[1].name, "coal")
    assert_equal(filled[1].count, 30)
    assert_equal(filled[2].name, "iron-ore")
  end)

  check("plain parameters: what was built gives the values", function()
    with_facts(function()
      local translated = plain.translate(MALL, cell("parameter-0", "parameter-1", "parameter-2", 200))
      plain.settle(translated, cell("burner-inserter", "iron-plate", "iron-gear-wheel", 70))
      assert_equal(translated.params[1].default, "burner-inserter")
      assert_equal(translated.params[2].formula, "ingredient(Product, 1)")
      assert_equal(translated.params[4].default, 70)
      assert_equal(#translated.notes, 0)
    end)
  end)

  check("plain parameters: one the game worked out otherwise holds what it built, and is noted", function()
    with_facts(function()
      local translated = plain.translate(MALL, cell("parameter-0", "parameter-1", "parameter-2", 200))
      plain.settle(translated, cell("burner-inserter", "copper-plate", "iron-gear-wheel", 200))
      assert_equal(translated.params[2].formula, nil)
      assert_equal(translated.params[2].default, "copper-plate")
      assert_equal(translated.params[3].formula, "ingredient(Product, 2)")
      assert_equal(table.concat(translated.notes, ","), "First")
    end)
  end)

  check("plain parameters: a number that stands only in a formula is found from what it came to", function()
    local list = { { type = "number", number = "2", name = "Stacks", variable = "n" }, { type = "number", number = "200", name = "Amount", formula = "n*50" } }
    local translated = plain.translate(list, cell("pipe", "iron-plate", nil, 200))
    assert_equal(translated.params[2].formula, "Stacks*50")
    plain.settle(translated, cell("pipe", "iron-plate", nil, 350))
    assert_equal(translated.params[1].default, 7)
    assert_equal(translated.params[2].formula, "Stacks*50")
  end)

  check("plain parameters: two requests the game put together stay as it built them", function()
    with_facts(function()
      local list = { MALL[1], MALL[2], { type = "id", id = "parameter-2", name = "Item", ["item-ingredient-of"] = "parameter-0" } }
      local translated = plain.translate(list, cell("parameter-0", "parameter-1", "parameter-2", 6))
      local built = cell("pipe", "iron-plate", nil, 12)
      local values = plain.settle(translated, built)
      assert_equal(#filters_of(params.apply_sets(built[2], translated.bindings[2].sets, values)), 1)
    end)
  end)

  check("plain parameters: a number is what most of its places hold, not a sum the game made", function()
    local list = { { type = "number", number = "200", name = "Amount" } }
    local raw, built = cell("pipe", "iron-plate", nil, 200), cell("pipe", "iron-plate", nil, 13)
    for number = 3, 4 do
      raw[number] = cell("pipe", "coal", nil, 200)[2]
      built[number] = cell("pipe", "coal", nil, 7)[2]
    end
    local translated = plain.translate(list, raw)
    plain.settle(translated, built)
    assert_equal(translated.params[1].default, 7)
    assert_equal(#translated.bindings[2].sets, 0)
    assert_equal(#translated.bindings[3].sets, 1)
  end)

  check("plain parameters: a formula with a fraction is cut off as the game does", function()
    local list = { { type = "number", number = "5", name = "x", variable = "x" }, { type = "number", number = "200", name = "Amount", formula = "x*2.5" } }
    local translated = plain.translate(list, cell("pipe", "iron-plate", nil, 200))
    plain.settle(translated, cell("pipe", "iron-plate", nil, 17))
    assert_equal(translated.params[2].formula, "floor(x*2.5)")
    assert_equal(translated.params[1].default, 7)
  end)

  check("plain parameters: the game's formulas in ours", function()
    local function numbered(n)
      return n == 0 and { recipe = "Product", item = "Product_item" } or nil
    end
    assert_equal(plain.formula("max(x, 2)*p0_i2 + 1e2", { x = "Count" }, numbered), "max(Count, 2)*ingredient_amount(Product, 2) + 100")
    assert_equal(plain.formula("p0_t/p0_s-p0_r", {}, numbered), "crafting_time(Product)/stack_size(Product_item)-rocket_capacity(Product_item)")
    assert_equal(plain.formula("p1_t", {}, numbered), nil)
    assert_equal(plain.formula("y+1", {}, numbered), nil)
    assert_equal(params.evaluate("log2(8)+sign(-3)", {}), 2)
  end)

  check("plain parameters: a recipe that is also a filter, and a signal alone", function()
    local raw = { state("assembling-machine-2", 1.5, 1.5, 0, { recipe = "parameter-0" }),
      state("inserter", 3.5, 1.5, 0, { filters = { { index = 1, name = "parameter-0" } } }),
      state("constant-combinator", 5.5, 1.5, 0, { control_behavior = { sections = { sections = { { index = 1, filters = { slot(1, "parameter-1", 1) } } } } } }) }
    local translated = plain.translate({ MALL[1], { type = "id", id = "parameter-1", name = "Signal" } }, raw)
    assert_equal(translated.params[2].formula, "item_product(Product, 1)")
    assert_equal(translated.bindings[2].sets[1].param, "p2")
    assert_equal(translated.params[3].type, "signal")
    raw[3].settings.control_behavior.sections.sections[1].filters[1].name = "water"
    raw[3].settings.control_behavior.sections.sections[1].filters[1].type = "fluid"
    plain.settle(translated, { [3] = raw[3] })
    assert_equal(translated.params[3].default, "fluid/water")
  end)

  check("plain parameters: the built parts are matched to a blueprint placed turned, flipped or in part", function()
    local raw = { state("inserter", 0.5, 0.5), state("inserter", 3.5, 0.5), state("iron-chest", 0.5, 2.5) }
    local function placed(turn)
      local built = {}
      for index, part in ipairs(raw) do
        local x, y = turn(part.position.x, part.position.y)
        built["e" .. index] = state(part.name, x + 20, y + 10)
      end
      return built
    end
    for _, case in ipairs({ { 0, function(x, y) return x, y end }, { 1, function(x, y) return -y, x end },
      { 2, function(x, y) return -x, -y end }, { 0, function(x, y) return -x, y end, true } }) do
      local match = plain.match(raw, placed(case[2]), case[1], case[3])
      assert_equal(match[1] .. match[2] .. match[3], "e1e2e3")
    end
    local partly = placed(function(x, y) return x, y end)
    partly.e2 = nil
    local match = plain.match(raw, partly, 0)
    assert_equal(match[3], "e3")
    assert_equal(match[2], nil)
  end)
end
