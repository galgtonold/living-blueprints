-- Recipes for the flow model's loop tests (tools/flow/loop_validation.py). Our own items, so that no large mod (Pyanodon) has to be loaded:
--   lb-planks: a log and a saw give wood, and the saw back 99 times in 100 (as in Pyanodon's wood processing);
--   lb-planks-90: the same with the saw back 9 times in 10;
--   lb-saw: a saw from iron plates, to top the saws up;
--   lb-ore-up-1 / lb-ore-up-2: ore made a grade better, with grade 1 given back (as in Pyanodon's ore processing).
local function item(name, icon, order)
  return { type = "item", name = name, icon = icon, icon_size = 64, subgroup = "intermediate-product", order = "z[lb-test]-" .. order,
           stack_size = 100 }
end

local function recipe(name, time, ingredients, results, main)
  return { type = "recipe", name = name, categories = { "crafting" }, energy_required = time, enabled = true, ingredients = ingredients,
           results = results, main_product = main, allow_productivity = false }
end

data:extend({
  item("lb-log", "__base__/graphics/icons/wood.png", "a"),
  item("lb-saw", "__base__/graphics/icons/iron-gear-wheel.png", "b"),
  item("lb-ore-1", "__base__/graphics/icons/stone.png", "c"),
  item("lb-ore-2", "__base__/graphics/icons/iron-ore.png", "d"),
  item("lb-ore-3", "__base__/graphics/icons/copper-ore.png", "e"),
  recipe("lb-planks", 1,
    { { type = "item", name = "lb-log", amount = 1 }, { type = "item", name = "lb-saw", amount = 1 } },
    { { type = "item", name = "wood", amount = 4 },
      { type = "item", name = "lb-saw", amount = 1, independent_probability = 0.99, ignored_by_stats = 1, ignored_by_productivity = 1 } }, "wood"),
  recipe("lb-planks-90", 1,
    { { type = "item", name = "lb-log", amount = 1 }, { type = "item", name = "lb-saw", amount = 1 } },
    { { type = "item", name = "wood", amount = 4 },
      { type = "item", name = "lb-saw", amount = 1, independent_probability = 0.9, ignored_by_stats = 1, ignored_by_productivity = 1 } }, "wood"),
  recipe("lb-saw", 5, { { type = "item", name = "iron-plate", amount = 2 } }, { { type = "item", name = "lb-saw", amount = 1 } }, "lb-saw"),
  recipe("lb-ore-up-1", 2, { { type = "item", name = "lb-ore-1", amount = 4 } },
    { { type = "item", name = "lb-ore-2", amount = 2 }, { type = "item", name = "lb-ore-1", amount = 1 } }, "lb-ore-2"),
  recipe("lb-ore-up-2", 2, { { type = "item", name = "lb-ore-2", amount = 3 } },
    { { type = "item", name = "lb-ore-3", amount = 1 }, { type = "item", name = "lb-ore-1", amount = 1 } }, "lb-ore-3"),
})
