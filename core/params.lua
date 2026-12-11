-- Parameters of a design: values a placement chooses (or the design's defaults), that change what the placement is made
-- of. No Factorio API calls (the runtime plugs in what it knows about prototypes through `params.known`).
--
-- A definition holds
--   params   = list of { id, name, type, default, ... }          what can be chosen
--   bindings = { [element_id] = { sets = {{path, param}}, when = {{param, op, value}} } }
--                                                                where a value is used, and when a part exists
-- and a link to a child design may hold
--   params        = { [child param id] = { param = <parent param id> } or { value = <constant> } }
--   when          = list of conditions: the link exists only while they all hold
--   design_param  = parent param id of type "design": which design the link places
--   loop.count_param = parent param id of type "number": how many copies a loop of links has
-- An instance holds `params`: the values that differ from the defaults.
--
-- Types: recipe, item, fluid, entity (swaps a part for another of its kind), quality, number, boolean, choice (one of
-- `options`), design (one of the designs listed in `options`, or any when none are listed).
local params = {}

local unpack = table.unpack or unpack

params.TYPES = { "recipe", "item", "fluid", "entity", "quality", "number", "boolean", "choice", "design" }

local NAME_TYPES = { recipe = true, item = true, fluid = true, entity = true, quality = true }
params.NAME_TYPES = NAME_TYPES

-- The runtime replaces this with a check against the game's prototypes: known(type, name, param, definitions) says
-- whether `name` is a valid value. By default everything is.
params.known = function()
  return true
end

-- ---------------------------------------------------------------------------------------------------------------------
-- Expressions: arithmetic, comparisons, and, or, not, parentheses and min, max, floor, ceil, round, abs, sqrt, if(c, a, b).
-- Names are other parameters; "text" is a string. A comparison gives a boolean (1 and 0 in arithmetic).

local function tokenize(text)
  local tokens, index, length = {}, 1, #text
  while index <= length do
    local char = text:sub(index, index)
    if char:match("%s") then
      index = index + 1
    elseif char:match("%d") or (char == "." and text:sub(index + 1, index + 1):match("%d")) then
      local number = text:match("^%d*%.?%d+", index) or text:match("^%d+", index)
      tokens[#tokens + 1] = { kind = "number", value = tonumber(number) }
      index = index + #number
    elseif char:match("[%a_]") then
      local word = text:match("^[%w_]+", index)
      tokens[#tokens + 1] = { kind = "word", value = word }
      index = index + #word
    elseif char == '"' then
      local close = text:find('"', index + 1, true)
      if not close then
        return nil, "open-text"
      end
      tokens[#tokens + 1] = { kind = "string", value = text:sub(index + 1, close - 1) }
      index = close + 1
    else
      local two = text:sub(index, index + 1)
      if two == "==" or two == "~=" or two == "!=" or two == "<=" or two == ">=" then
        tokens[#tokens + 1] = { kind = "op", value = two == "!=" and "~=" or two }
        index = index + 2
      elseif char:match("[%+%-%*/%%%^%(%),<>]") then
        tokens[#tokens + 1] = { kind = "op", value = char }
        index = index + 1
      else
        return nil, "unexpected|" .. char
      end
    end
  end
  return tokens
end

local FUNCTIONS = {
  min = math.min, max = math.max, floor = math.floor, ceil = math.ceil, abs = math.abs, sqrt = math.sqrt,
  round = function(x) return math.floor(x + 0.5) end,
}

-- What a formula knows of the game's recipes and items, plugged in by the runtime (see runtime/library/library.lua), as the game's own blueprint
-- parameters do ("ingredient of", "product of", the stack size, rocket capacity and crafting time of a parameter):
--   recipe(name)     -> { ingredients = {{ type, name, amount }}, products = {{ type, name, amount }}, time = seconds } or nil
--   item(name)       -> { stack_size, rocket_capacity } or nil
--   recipe_of(name)  -> the recipe an item or fluid is made by when it is named instead of a recipe (the game's: the one of the same name)
-- Without them (outside the game) the functions that need them say so ("no-facts").
params.facts = nil

local function facts()
  if not params.facts then
    error("no-facts")
  end
  return params.facts
end

-- The recipe a value names: a recipe, or an item or fluid by the recipe that makes it.
local function recipe_of(value)
  if type(value) ~= "string" or value == "" then
    error("not-text")
  end
  local known = facts()
  local recipe = known.recipe(value)
  if not recipe and known.recipe_of then
    local name = known.recipe_of(value)
    recipe = name and known.recipe(name)
  end
  if not recipe then
    error("no-recipe|" .. value)
  end
  return recipe
end

-- The nth of a recipe's ingredients or products (of one kind, "item" or "fluid", when given), counted from 1.
local function nth(value, index, list_name, kind)
  local recipe = recipe_of(value)
  local wanted = tonumber(index) or 1
  local count = 0
  for _, entry in ipairs(recipe[list_name] or {}) do
    if kind == nil or entry.type == kind then
      count = count + 1
      if count == wanted then
        return entry
      end
    end
  end
  error((list_name == "ingredients" and "no-ingredient|" or "no-product|") .. tostring(math.floor(wanted)))
end

-- Functions of names (they take text and give text, or a number about what the text names).
local NAME_FUNCTIONS = {
  ingredient = function(r, n) return nth(r, n, "ingredients").name end,
  item_ingredient = function(r, n) return nth(r, n, "ingredients", "item").name end,
  fluid_ingredient = function(r, n) return nth(r, n, "ingredients", "fluid").name end,
  product = function(r, n) return nth(r, n, "products").name end,
  item_product = function(r, n) return nth(r, n, "products", "item").name end,
  fluid_product = function(r, n) return nth(r, n, "products", "fluid").name end,
  ingredient_amount = function(r, n) return nth(r, n, "ingredients").amount end,
  product_amount = function(r, n) return nth(r, n, "products").amount end,
  crafting_time = function(r) return recipe_of(r).time end,
  stack_size = function(i)
    local item = type(i) == "string" and facts().item(i)
    if not item then
      error("no-item|" .. tostring(i))
    end
    return item.stack_size
  end,
  rocket_capacity = function(i)
    local item = type(i) == "string" and facts().item(i)
    if not item then
      error("no-item|" .. tostring(i))
    end
    return item.rocket_capacity
  end,
}
params.NAME_FUNCTIONS = NAME_FUNCTIONS

local function number_of(value)
  if type(value) == "number" then
    return value
  elseif value == true then
    return 1
  elseif value == false then
    return 0
  end
  error("not-number")
end

-- Why a formula has no value, as a code and what it names: "unknown|count" -> "unknown", "count". The codes: open-text (a " that is not closed),
-- unexpected (a character or word where it does not belong), not-number, empty, end (the formula stops too soon), paren (a missing ")"),
-- unknown-function, unknown (a name no parameter has), zero (a division by zero), not-text (a name was wanted), no-facts, no-recipe, no-item,
-- no-ingredient, no-product (a recipe with fewer than that). The locale has a text for each (lb.formula-<code>).
function params.reason_parts(reason)
  local code, detail = tostring(reason or ""):match("^([%w%-]+)|(.*)$")
  return code or tostring(reason or ""), detail or ""
end

-- Evaluates an expression. `vars` maps names to values. Returns the value, or nil and a reason (see params.reason_parts).
function params.evaluate(text, vars)
  local tokens, problem = tokenize(text or "")
  if not tokens then
    return nil, problem
  end
  if #tokens == 0 then
    return nil, "empty"
  end
  local position = 1
  local function peek()
    return tokens[position]
  end
  local function take()
    position = position + 1
    return tokens[position - 1]
  end
  local function accept(kind, value)
    local token = peek()
    if token and token.kind == kind and (value == nil or token.value == value) then
      position = position + 1
      return token
    end
    return nil
  end
  local parse_or

  local function primary()
    local token = take()
    if not token then
      error("end")
    end
    if token.kind == "number" or token.kind == "string" then
      return token.value
    elseif token.kind == "word" then
      if token.value == "true" then
        return true
      elseif token.value == "false" then
        return false
      end
      if accept("op", "(") then
        local args = {}
        local failures = {}
        if not accept("op", ")") then
          repeat
            -- A branch of if() that is not taken may fail (a division by zero it guards against) without failing the call.
            local lazy = token.value == "if" and #args >= 1
            if lazy then
              local start = position
              local ok, value = pcall(parse_or)
              if ok then
                args[#args + 1] = value
              else
                position = start
                local depth = 0
                while tokens[position] and not (depth == 0 and tokens[position].kind == "op"
                    and (tokens[position].value == "," or tokens[position].value == ")")) do
                  if tokens[position].kind == "op" and tokens[position].value == "(" then
                    depth = depth + 1
                  elseif tokens[position].kind == "op" and tokens[position].value == ")" then
                    depth = depth - 1
                  end
                  position = position + 1
                end
                args[#args + 1] = false
                failures[#args] = value
              end
            else
              args[#args + 1] = parse_or()
            end
          until not accept("op", ",")
          if not accept("op", ")") then
            error("paren")
          end
        end
        if token.value == "if" then
          local branch = (args[1] and args[1] ~= 0) and 2 or 3
          if failures[branch] then
            error(failures[branch], 0)
          end
          return args[branch]
        end
        if NAME_FUNCTIONS[token.value] then
          return NAME_FUNCTIONS[token.value](unpack(args))
        end
        local fn = FUNCTIONS[token.value]
        if not fn then
          error("unknown-function|" .. token.value)
        end
        local numbers = {}
        for i, argument in ipairs(args) do
          numbers[i] = number_of(argument)
        end
        return fn(unpack(numbers))
      end
      local value = vars and vars[token.value]
      if value == nil then
        error("unknown|" .. token.value)
      end
      return value
    elseif token.kind == "op" and token.value == "(" then
      local value = parse_or()
      if not accept("op", ")") then
        error("paren")
      end
      return value
    end
    error("unexpected|" .. tostring(token.value))
  end

  local function unary()
    if accept("op", "-") then
      return -number_of(unary())
    elseif accept("word", "not") then
      local value = unary()
      return not (value and value ~= 0)
    end
    local base = primary()
    if accept("op", "^") then
      return number_of(base) ^ number_of(unary())
    end
    return base
  end

  local function product()
    local value = unary()
    while true do
      if accept("op", "*") then
        value = number_of(value) * number_of(unary())
      elseif accept("op", "/") then
        local divisor = number_of(unary())
        if divisor == 0 then
          error("zero")
        end
        value = number_of(value) / divisor
      elseif accept("op", "%") then
        local divisor = number_of(unary())
        if divisor == 0 then
          error("zero")
        end
        value = number_of(value) % divisor
      else
        return value
      end
    end
  end

  local function sum()
    local value = product()
    while true do
      if accept("op", "+") then
        value = number_of(value) + number_of(product())
      elseif accept("op", "-") then
        value = number_of(value) - number_of(product())
      else
        return value
      end
    end
  end

  local function comparison()
    local value = sum()
    local token = peek()
    if token and token.kind == "op" and (token.value == "==" or token.value == "~=" or token.value == "<"
        or token.value == ">" or token.value == "<=" or token.value == ">=") then
      take()
      local other = sum()
      local op = token.value
      if op == "==" or op == "~=" then
        local same = value == other
        if type(value) ~= type(other) and type(value) ~= "string" and type(other) ~= "string" then
          same = number_of(value) == number_of(other)
        end
        return op == "==" and same or (op == "~=" and not same)
      end
      local a, b = number_of(value), number_of(other)
      if op == "<" then return a < b elseif op == ">" then return a > b elseif op == "<=" then return a <= b end
      return a >= b
    end
    return value
  end

  local function conjunction()
    local value = comparison()
    while accept("word", "and") do
      local other = comparison()
      value = (value and value ~= 0) and (other and other ~= 0) and true or false
    end
    return value
  end

  parse_or = function()
    local value = conjunction()
    while accept("word", "or") do
      local other = conjunction()
      value = ((value and value ~= 0) or (other and other ~= 0)) and true or false
    end
    return value
  end

  local ok, result = pcall(function()
    local value = parse_or()
    if peek() then
      error("unexpected|" .. tostring(peek().value))
    end
    return value
  end)
  if not ok then
    return nil, (tostring(result):gsub("^.-:%d+: ", ""))
  end
  return result
end

-- ---------------------------------------------------------------------------------------------------------------------
-- Parameters and their values

-- A name usable in formulas: letters, digits and underscores, not starting with a digit.
local RESERVED = { ["and"] = true, ["or"] = true, ["not"] = true, ["if"] = true, ["true"] = true, ["false"] = true,
  min = true, max = true, floor = true, ceil = true, round = true, abs = true, sqrt = true }
for name in pairs(NAME_FUNCTIONS) do
  RESERVED[name] = true
end

function params.clean_name(text)
  local cleaned = tostring(text or ""):gsub("[^%w_]", "_"):gsub("^(%d)", "_%1")
  if cleaned == "" then
    cleaned = "value"
  end
  -- A word the formulas use themselves cannot name a parameter.
  if RESERVED[cleaned] then
    cleaned = cleaned .. "_"
  end
  return cleaned
end

function params.find(definition, param_id)
  for _, param in ipairs(definition and definition.params or {}) do
    if param.id == param_id then
      return param
    end
  end
  return nil
end

-- A value of the parameter's own type, or the default when `value` does not suit it.
function params.coerce(param, value, definitions)
  local kind = param.type
  if kind == "number" then
    local number = tonumber(value)
    -- (not a number, or not a finite one: a formula giving 10^999, a value typed as 1e400)
    if number == nil or number ~= number or number == math.huge or number == -math.huge then
      number = tonumber(param.default) or 0
      if number ~= number or number == math.huge or number == -math.huge then
        number = 0
      end
    end
    if param.min and number < param.min then
      number = param.min
    end
    if param.max and number > param.max then
      number = param.max
    end
    if param.integer then
      number = math.floor(number + 0.5)
    end
    return number
  elseif kind == "boolean" then
    if value == nil then
      return param.default and true or false
    end
    return value ~= false and value ~= 0 and value ~= "" and value ~= "false"
  elseif kind == "choice" then
    for _, option in ipairs(param.options or {}) do
      if option == value then
        return value
      end
    end
    -- A default that is not among the options (they were edited) is the first option.
    for _, option in ipairs(param.options or {}) do
      if option == param.default then
        return param.default
      end
    end
    return (param.options or {})[1]
  elseif kind == "design" then
    if type(value) == "string" and (definitions == nil or definitions[value] ~= nil) then
      if not param.options or #param.options == 0 then
        return value
      end
      for _, option in ipairs(param.options) do
        if option == value then
          return value
        end
      end
    end
    return param.default
  elseif NAME_TYPES[kind] then
    if type(value) == "string" and value ~= "" and params.known(kind, value, param, definitions) then
      return value
    end
    return param.default
  end
  return value
end

-- A parameter whose value is worked out (from a formula, or from rules) and not chosen.
function params.derived(param)
  return param ~= nil and ((param.formula ~= nil and param.formula ~= "") or (param.rules ~= nil and #param.rules > 0))
end

-- The values by name that go with a table of values made by params.values (for the amounts of a filled request list, see params.fill_filters).
local NAMES = setmetatable({}, { __mode = "k" })

-- The values of a definition's parameters: the defaults, `overrides` (by parameter id) where they differ, and the
-- derived ones worked out after them. A derived parameter is worked out from the others; its rules (conditions on other parameters,
-- the first rule that holds gives the value, else the default) or its formula. Derived parameters may use one another in any order.
-- Returns { [id] = value }, and the same by name for formulas.
function params.values(definition, overrides, definitions)
  local values, by_name = {}, {}
  local list = definition and definition.params or {}
  local derived = {}
  for _, param in ipairs(list) do
    if params.derived(param) then
      derived[#derived + 1] = param
      local value = params.coerce(param, param.default, definitions)
      values[param.id] = value
      by_name[param.name or param.id] = value
    end
  end
  -- (the ones that are chosen first: the derived ones read them)
  for _, param in ipairs(list) do
    if not params.derived(param) then
      local chosen = overrides and overrides[param.id]
      if chosen == nil then
        chosen = param.default
      end
      local value = params.coerce(param, chosen, definitions)
      values[param.id] = value
      by_name[param.name or param.id] = value
    end
  end
  -- (one pass for each derived one at most settles a chain of them; a cycle stops there with what it had)
  for _ = 1, #derived do
    local changed = false
    for _, param in ipairs(derived) do
      local value
      if param.rules and #param.rules > 0 then
        value = params.coerce(param, param.default, definitions)
        for _, rule in ipairs(param.rules) do
          if params.all_hold(rule.when, values) then
            value = params.coerce(param, rule.value, definitions)
            break
          end
        end
      else
        local result = params.evaluate(param.formula, by_name)
        value = params.coerce(param, result ~= nil and result or param.default, definitions)
      end
      if value ~= values[param.id] then
        changed = true
        values[param.id] = value
        by_name[param.name or param.id] = value
      end
    end
    if not changed then
      break
    end
  end
  NAMES[values] = by_name
  return values, by_name
end

-- The overrides that still mean something for the definition (a parameter that is gone, or a value equal to the default,
-- is dropped), as a new table.
function params.sanitize(definition, overrides, definitions)
  local kept = {}
  for _, param in ipairs(definition and definition.params or {}) do
    local chosen = overrides and overrides[param.id]
    if chosen ~= nil and not params.derived(param) then
      local value = params.coerce(param, chosen, definitions)
      if value ~= params.coerce(param, param.default, definitions) then
        kept[param.id] = value
      end
    end
  end
  return kept
end

-- ---------------------------------------------------------------------------------------------------------------------
-- Conditions and bindings

local function truthy(value)
  return value ~= nil and value ~= false and value ~= 0 and value ~= ""
end

-- Whether one condition { param, op, value } holds. A condition on a parameter that no longer exists holds.
function params.holds(condition, values)
  local value = values[condition.param]
  if value == nil then
    return true
  end
  local op = condition.op or "=="
  local wanted = condition.value
  if op == "truthy" then
    return truthy(value)
  elseif op == "falsy" then
    return not truthy(value)
  elseif op == "==" or op == "~=" then
    local same
    if type(value) == "number" or type(wanted) == "number" then
      same = tonumber(value) == tonumber(wanted)
    else
      same = value == wanted
    end
    if op == "==" then
      return same
    end
    return not same
  end
  local a, b = tonumber(value), tonumber(wanted)
  if a == nil or b == nil then
    return true
  end
  if op == "<" then return a < b elseif op == ">" then return a > b elseif op == "<=" then return a <= b end
  return a >= b
end

-- Whether a list of conditions holds. Each after the first is joined to the one before by "and" (the default) or "or" (`join = "or"`), and "and"
-- binds closer, as in the game's decider combinators: A and B or C is (A and B) or C. An empty list holds.
function params.all_hold(conditions, values)
  local group = true
  for index, condition in ipairs(conditions or {}) do
    if index > 1 and condition.join == "or" then
      if group then
        return true
      end
      group = true
    end
    group = group and params.holds(condition, values)
  end
  return group
end

local function copy(value)
  if type(value) ~= "table" then
    return value
  end
  local result = {}
  for key, item in pairs(value) do
    result[key] = copy(item)
  end
  return result
end

local function segments_of(path)
  local list = {}
  for segment in tostring(path):gmatch("[^%.]+") do
    list[#list + 1] = tonumber(segment) or segment
  end
  return list
end

-- The value at a path of an element state ("name", "quality", "settings.recipe", "settings.filters.1.name"), or nil.
function params.read_path(state, path)
  local current = state
  for _, segment in ipairs(segments_of(path)) do
    if type(current) ~= "table" then
      return nil
    end
    current = current[segment]
  end
  return current
end

-- A request list filled from a recipe parameter (a requester chest of a mall that asks for what the chosen recipe needs): the binding's path is
-- FILL_PATH, its `fill` says from what ("ingredients" or "products"; only items can be requested) and its `count` how many of each, a formula of
-- `amount` (how many one craft takes or gives), `stack` (the item's stack size) and the other parameters by name.
params.FILL_PATH = "settings.request_filters"
params.FILL_COUNT = "amount * 5"

-- The filters of a request list for a recipe, or nil when the recipe is not known (outside the game, or no such recipe). `template` is a filter
-- of the list as it was: its quality, comparison and planet are kept.
function params.fill_filters(recipe_name, kind, count_formula, names, template)
  local known = params.facts
  local recipe = known and type(recipe_name) == "string" and known.recipe(recipe_name)
  if not recipe then
    return nil
  end
  template = template or {}
  local filters, seen = {}, {}
  for _, entry in ipairs(recipe[kind == "products" and "products" or "ingredients"] or {}) do
    if entry.type == "item" and not seen[entry.name] then
      seen[entry.name] = true
      local item = known.item(entry.name)
      local scope = setmetatable({ amount = entry.amount, stack = item and item.stack_size or 1 }, { __index = names or {} })
      local count = tonumber((params.evaluate(count_formula or params.FILL_COUNT, scope)))
      if count == nil or count ~= count or count == math.huge then
        count = entry.amount
      end
      filters[#filters + 1] = { index = #filters + 1, name = entry.name, quality = template.quality or "normal",
        comparator = template.comparator or "=", count = math.max(1, math.ceil(count - 1e-9)), import_from = template.import_from }
    end
  end
  return filters
end

-- Puts a filled request list into a copy of the settings (`settings` is changed): its first section holds the recipe's items, the others stay.
local function fill_requests(settings, binding, value, names)
  local requests = type(settings.request_filters) == "table" and settings.request_filters or {}
  local sections = type(requests.sections) == "table" and requests.sections or {}
  local section
  for number, existing in ipairs(sections) do
    if (existing.index or number) == 1 then
      section = existing
    end
  end
  local filters = params.fill_filters(value, binding.fill, binding.count, names, section and section.filters and section.filters[1])
  if not filters then
    return
  end
  if not section then
    section = { index = 1 }
    table.insert(sections, 1, section)
  end
  section.filters = #filters > 0 and filters or nil
  requests.sections = sections
  settings.request_filters = requests
end

-- A copy of the state with the bound values put in. A path that does not lead to something in the state is skipped.
function params.apply_sets(state, sets, values)
  if not sets or #sets == 0 then
    return state
  end
  local result = {
    name = state.name, quality = state.quality, direction = state.direction,
    position = state.position, settings = state.settings,
  }
  local copied = false
  for _, binding in ipairs(sets) do
    local value = values[binding.param]
    -- (a part that takes the one of its kind that goes with the value: an underground or a splitter bound to a belt parameter. With none for that
    -- value it stays as it is.)
    if value ~= nil and type(binding.map) == "table" then
      value = binding.map[value]
    end
    if value ~= nil and binding.fill then
      if not copied then
        result.settings = copy(state.settings) or {}
        copied = true
      end
      fill_requests(result.settings, binding, value, NAMES[values])
    elseif value ~= nil then
      local segments = segments_of(binding.path)
      if segments[1] == "settings" and not copied then
        result.settings = copy(state.settings)
        copied = true
      end
      local holder = result
      for index = 1, #segments - 1 do
        holder = type(holder) == "table" and holder[segments[index]] or nil
      end
      local last = segments[#segments]
      -- (a quality that is not written down is normal, and is put in: a building or recipe of normal quality has none)
      if type(holder) == "table" and (holder[last] ~= nil or last == "quality" or last == "recipe_quality") then
        holder[last] = value
      end
    end
  end
  return result
end

-- Whether a definition has any parameters.
function params.has(definition)
  return definition ~= nil and definition.params ~= nil and #definition.params > 0
end

return params
