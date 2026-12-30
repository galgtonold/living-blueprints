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

params.TYPES = { "recipe", "item", "fluid", "signal", "entity", "quality", "number", "boolean", "choice", "design" }

local NAME_TYPES = { recipe = true, item = true, fluid = true, signal = true, entity = true, quality = true }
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
  -- (the two the game's own blueprint formulas have besides)
  log2 = function(x) return math.log(x) / math.log(2) end,
  sign = function(x) return x > 0 and 1 or (x < 0 and -1 or 0) end,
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

-- The nth of a recipe's ingredients or products (of one kind, "item" or "fluid", when given), counted from 1. A recipe with fewer has nothing
-- there: the name is "" and the amount 0, as the game's own parameters leave the slot of a missing ingredient empty (a mall chest asks for
-- the four ingredients a recipe may have; one with two leaves the other two slots empty).
local NOTHING = { name = "", amount = 0 }
local function nth(value, index, list_name, kind)
  local recipe = recipe_of(value)
  local wanted = tonumber(index)
  if wanted == nil and type(index) == "string" then
    -- (an ingredient by its name: how many of it, the amount of the slot an "ingredient of" parameter fills)
    for _, entry in ipairs(index ~= "" and recipe[list_name] or {}) do
      if entry.name == index and (kind == nil or entry.type == kind) then
        return entry
      end
    end
    return NOTHING
  end
  wanted = wanted or 1
  local count = 0
  for _, entry in ipairs(recipe[list_name] or {}) do
    if kind == nil or entry.type == kind then
      count = count + 1
      if count == wanted then
        return entry
      end
    end
  end
  return NOTHING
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
    if i == "" then
      return 0
    end
    local item = type(i) == "string" and facts().item(i)
    if not item then
      error("no-item|" .. tostring(i))
    end
    return item.stack_size
  end,
  rocket_capacity = function(i)
    if i == "" then
      return 0
    end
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
-- unknown-function, unknown (a name no parameter has), zero (a division by zero), not-text (a name was wanted), no-facts, no-recipe, no-item.
-- The locale has a text for each (lb.formula-<code>).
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
  min = true, max = true, floor = true, ceil = true, round = true, abs = true, sqrt = true, log2 = true, sign = true }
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
        if result == "" and (param.type == "item" or param.type == "fluid") then
          -- (nothing: an ingredient a recipe does not have. The slot it is bound to is left empty, see params.apply_sets)
          value = ""
        else
          value = params.coerce(param, result ~= nil and result or param.default, definitions)
        end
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

-- The entry of a list whose `index` is n, for a segment "#n" (a slot of a request section: the game writes only the slots that hold something,
-- each with its index, so the third slot need not be the third entry). Returns the entry and where it is in the list.
local function slot_of(list, segment)
  local wanted = tonumber(segment:sub(2))
  for position, entry in ipairs(list) do
    if type(entry) == "table" and entry.index == wanted then
      return entry, position
    end
  end
  return nil
end

local function step(current, segment)
  if type(segment) == "string" and segment:sub(1, 1) == "#" then
    return (slot_of(current, segment))
  end
  return current[segment]
end

-- The value at a path of an element state ("name", "quality", "settings.recipe", "settings.filters.1.name",
-- "settings.request_filters.sections.#1.filters.#3.name" for the third slot of the first section), or nil.
function params.read_path(state, path)
  local current = state
  for _, segment in ipairs(segments_of(path)) do
    if type(current) ~= "table" then
      return nil
    end
    current = step(current, segment)
  end
  return current
end

-- Whether a path names a slot by its index ("#n"): a slot that is empty now is made when it gets something.
-- A signal parameter's value is its kind and name, as "item/iron-plate", "virtual/signal-A", "fluid/water" (the kinds of the game's signals:
-- item, fluid, virtual, recipe, entity, quality, space-location, asteroid-chunk). Returns the kind and the name, or nil.
function params.signal_parts(value)
  if type(value) ~= "string" then
    return nil
  end
  local kind, name = value:match("^([%w%-]+)/(.+)$")
  return kind, name
end

-- The numbers a signal's amount or a condition's constant are held in: one that is 0 is not written down (the game leaves it out).
local ZERO_LEAVES = { count = true, constant = true, first_constant = true, second_constant = true }
params.ZERO_LEAVES = ZERO_LEAVES

-- What a bound setting holds: the value at its path; for a signal parameter, the signal's kind and name ("virtual/signal-A"); an amount or
-- constant not written down is 0 (when what holds it is there).
function params.read_set(state, set)
  local path = set.path
  local value = params.read_path(state, path)
  if set.kind == "signal" and type(value) == "string" then
    local kind = params.read_path(state, (path:gsub("name$", "type")))
    return (kind or "item") .. "/" .. value
  end
  local last = path:match("([^%.]+)$")
  if value == nil and ZERO_LEAVES[last] then
    local parent = path:match("^(.*)%.[^%.]+$")
    local holder = parent and params.read_path(state, parent)
    if type(holder) == "table" and (last == "count" and holder.name or last ~= "count") then
      return 0
    end
  end
  return value
end

-- A path into a list of slots by where each is in the list ("sections.1.filters.1"), written by the slots' own numbers instead
-- ("sections.#1.filters.#3"): the game lists only the slots that are set, so the first in the list may be slot 3. A list entry with no number
-- of its own keeps its place.
function params.stable_path(state, path)
  if type(path) ~= "string" then
    return path
  end
  local current, out = state, {}
  for segment in path:gmatch("[^%.]+") do
    local position = tonumber(segment)
    local entry
    if type(current) == "table" then
      if segment:sub(1, 1) == "#" then
        entry = step(current, segment)
      else
        entry = current[position or segment]
      end
    end
    if position and type(entry) == "table" and type(entry.index) == "number" and current[1] ~= nil then
      out[#out + 1] = "#" .. entry.index
    else
      out[#out + 1] = segment
    end
    current = entry
  end
  return table.concat(out, ".")
end

function params.slot_path(path)
  return type(path) == "string" and path:find("#", 1, true) ~= nil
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
  local function last_of(path)
    return path:match("([^%.]+)$")
  end
  -- (slots made or emptied: one with no name left is taken out of its list at the end)
  local touched = {}
  for _, binding in ipairs(sets) do
    local value = values[binding.param]
    -- (a part that takes the one of its kind that goes with the value: an underground or a splitter bound to a belt parameter. With none for that
    -- value it stays as it is.)
    if value ~= nil and type(binding.map) == "table" then
      value = binding.map[value]
    end
    local signal_kind
    if value ~= nil then
      local segments = segments_of(binding.path)
      if segments[1] == "settings" and not copied then
        result.settings = copy(state.settings) or {}
        copied = true
      end
      -- (a request slot, or a signal that is not set yet, as in a condition left empty: made when the parameter writes it)
      local signal = binding.path:match("signal%.name$") ~= nil
      if binding.kind == "signal" and last_of(binding.path) == "name" then
        -- (a signal parameter: its name here, its kind beside it)
        local kind, name = params.signal_parts(value)
        value = name or ""
        signal_kind = kind
      end
      local making = params.slot_path(binding.path) or signal
      local holder, list = result, nil
      for index = 1, #segments - 1 do
        local segment = segments[index]
        local next_holder = type(holder) == "table" and step(holder, segment) or nil
        if next_holder == nil and making and type(holder) == "table" then
          -- (a slot that is empty now, or the list it is in: made, as the game writes it)
          if type(segment) == "string" and segment:sub(1, 1) == "#" then
            next_holder = { index = tonumber(segment:sub(2)) }
            if segments[index - 1] == "filters" then
              next_holder.quality, next_holder.comparator = "normal", "="
            end
            -- (what else the slot said when it was bound: the amount asked for, see core/plain_params.lua)
            if index == #segments - 1 then
              for key, held in pairs(type(binding.base) == "table" and binding.base or {}) do
                next_holder[key] = held
              end
            end
            -- (in the order of the slots, as the game lists them)
            local place = #holder + 1
            while place > 1 and type(holder[place - 1]) == "table" and (holder[place - 1].index or 0) > next_holder.index do
              place = place - 1
            end
            table.insert(holder, place, next_holder)
          else
            next_holder = {}
            holder[segment] = next_holder
          end
        end
        if type(segment) == "string" and segment:sub(1, 1) == "#" then
          list = holder
        end
        holder = next_holder
      end
      local last = segments[#segments]
      if type(holder) == "table" and value == "" and last == "name" then
        -- (nothing: an ingredient the recipe does not have. The slot is left empty)
        holder.name = nil
        if list then
          touched[#touched + 1] = { list = list, entry = holder }
        end
      -- (a quality that is not written down is normal, and is put in: a building or recipe of normal quality has none)
      -- (an amount or constant of 0 is not written down: it is put in, where what holds it is there)
      elseif type(holder) == "table" and value == "" and last == "recipe" then
        holder.recipe, holder.recipe_quality = nil, nil
      -- (a machine with no recipe yet takes the parameter's)
      elseif type(holder) == "table" and (holder[last] ~= nil or last == "recipe" or last == "quality" or last == "recipe_quality" or making or ZERO_LEAVES[last]) then
        holder[last] = value
        -- (a signal's kind goes with the parameter's: an item is written without one, as the game does)
        if last == "name" and binding.kind == "signal" then
          holder.type = signal_kind ~= "item" and signal_kind or nil
        elseif signal and last == "name" and binding.kind then
          holder.type = (binding.kind == "fluid" or binding.kind == "recipe") and binding.kind or nil
        end
        if making and list then
          touched[#touched + 1] = { list = list, entry = holder }
        end
      end
    end
  end
  for _, slot in ipairs(touched) do
    if slot.entry.name == nil then
      for position, entry in ipairs(slot.list) do
        if entry == slot.entry then
          table.remove(slot.list, position)
          break
        end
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
