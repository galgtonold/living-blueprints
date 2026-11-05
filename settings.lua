data:extend({
  {
    type = "int-setting",
    name = "lb-flow-units-per-tick",
    setting_type = "runtime-global",
    default_value = 300,
    minimum_value = 0,
    maximum_value = 100000,
    order = "d",
  },
  {
    type = "bool-setting",
    name = "lb-adopt-blueprints",
    setting_type = "runtime-per-user",
    default_value = true,
    order = "a",
  },
  {
    type = "bool-setting",
    name = "lb-ask-params",
    setting_type = "runtime-per-user",
    default_value = true,
    order = "c",
  },
  {
    type = "bool-setting",
    name = "lb-confirm-untrack",
    setting_type = "runtime-per-user",
    default_value = false,
    order = "b",
  },
})
