-- The parameters of a plain blueprint (the game's own: "Blueprint parametrisation") as parameters of a design. No Factorio API calls.
--
-- The game keeps them in the blueprint's text, not in the API (see runtime/library/plain_blueprint.lua, which reads them):
--   { type = "id", id = "parameter-0", name = "Product" }          the name stands in the parts wherever the player's choice goes
--   { type = "id", id = "parameter-1", ["ingredient-of"] = "parameter-0" }   ... and is worked out from another one
--   { type = "number", number = "200", name, variable = "n" }      every such number of the parts is the parameter
--   { type = "number", number = "50", formula = "n*2+p0_s" }       ... and is worked out
-- One of ours has a kind (a recipe, an item, a signal...) and names the places it is written to, so what each stands for is told by where it is
-- used. A game parameter used both as a recipe and as an item becomes two of ours: the recipe, and the item it makes.
local params = require("core.params")
local canonical = require("core.canonical")

local plain = {}

-- What a parameter is worked out from, and the function of our formulas that does the same.
local DEPENDENT = {
  ["ingredient-of"] = "ingredient", ["item-ingredient-of"] = "item_ingredient", ["fluid-ingredient-of"] = "fluid_ingredient",
  ["product-of"] = "product", ["item-product-of"] = "item_product", ["fluid-product-of"] = "fluid_product",
}

-- The numbers of a part's settings that the game takes for a number parameter.
local NUMBER_KEYS = { count = true, constant = true, first_constant = true, second_constant = true, override_stack_size = true }

local function scalar(value)
  local kind = type(value)
  return kind == "string" or kind == "number" or kind == "boolean"
end

-- A name that stands for nothing by itself (the game's ten stand-ins), unlike a real item made a parameter.
function plain.is_stand_in(id)
  return type(id) == "string" and id:match("^parameter%-%d+$") ~= nil
end

local function parent_of(entry)
  for key, name in pairs(DEPENDENT) do
    if type(entry[key]) == "string" then
      return entry[key], name
    end
  end
  return nil
end

-- Every place of the parts where an id or a number stands: by_id[name] and by_number[value] = list of { key, path, class, base, signal }.
local function places(states)
  local by_id, by_number = {}, {}
  local function add(map, value, place)
    map[value] = map[value] or {}
    table.insert(map[value], place)
  end
  local keys = {}
  for key in pairs(states) do
    keys[#keys + 1] = key
  end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  for _, key in ipairs(keys) do
    local state = states[key]
    local function walk(value, path)
      local names = {}
      for name in pairs(value) do
        names[#names + 1] = name
      end
      table.sort(names, function(a, b) return tostring(a) < tostring(b) end)
      for _, name in ipairs(names) do
        local item, sub = value[name], path .. "." .. tostring(name)
        if type(item) == "table" then
          walk(item, sub)
        elseif type(item) == "string" and (name == "name" or sub == "settings.recipe") then
          local place = { key = key, path = params.stable_path(state, sub) }
          if sub == "settings.recipe" then
            place.class = "recipe"
          elseif sub:find("control_behavior", 1, true) then
            place.class, place.signal = "signal", (value.type or "item") .. "/" .. item
          else
            place.class = value.type == "fluid" and "fluid" or ((value.type == nil or value.type == "item") and "item" or "other")
          end
          if name == "name" and params.slot_path(place.path) then
            -- (what else the slot says, for when it is made again: it is gone while the parameter has no value)
            for other, held in pairs(value) do
              if other ~= "name" and other ~= "index" and other ~= "type" and scalar(held) then
                place.base = place.base or {}
                place.base[other] = held
              end
            end
          end
          add(by_id, item, place)
        elseif type(item) == "number" and NUMBER_KEYS[name] then
          add(by_number, item, { key = key, path = params.stable_path(state, sub), class = "number" })
        end
      end
    end
    add(by_id, state.name, { key = key, path = "name", class = "entity" })
    walk(state.settings or {}, "settings")
  end
  return by_id, by_number
end

-- The game's formula in ours. `variables`: the names of numbers above it; `numbered(n)`: our parameter for the game's pN_... (what is worked out
-- from "parameter-N", wherever that stands in the list), as { recipe =
-- text naming it where a recipe is wanted, item = where an item is }. Returns the text, or nil when something in it has no counterpart.
function plain.formula(text, variables, numbered)
  local out, index = {}, 1
  text = tostring(text or "")
  while index <= #text do
    local rest = text:sub(index)
    local space = rest:match("^%s+")
    local hex = rest:match("^0[xX]%x+")
    local number = hex or rest:match("^%d+%.?%d*[eE][%-%+]?%d+") or rest:match("^%.%d+[eE][%-%+]?%d+") or rest:match("^%d+%.?%d*") or rest:match("^%.%d+")
    local word = rest:match("^[%a_][%w_]*")
    if space then
      out[#out + 1] = space
      index = index + #space
    elseif number then
      local value = tonumber(number)
      if not value then
        return nil
      end
      out[#out + 1] = (string.format("%.10f", value):gsub("0+$", ""):gsub("%.$", ""))
      index = index + #number
    elseif word then
      local place, what = word:match("^p(%d+)_(.+)$")
      if variables[word] then
        out[#out + 1] = variables[word]
      elseif place then
        local source = numbered(tonumber(place))
        local nth = what:match("^i(%d+)$")
        if not source then
          return nil
        elseif what == "t" then
          out[#out + 1] = "crafting_time(" .. source.recipe .. ")"
        elseif what == "s" then
          out[#out + 1] = "stack_size(" .. source.item .. ")"
        elseif what == "r" then
          out[#out + 1] = "rocket_capacity(" .. source.item .. ")"
        elseif nth then
          out[#out + 1] = "ingredient_amount(" .. source.recipe .. ", " .. nth .. ")"
        else
          return nil
        end
      elseif (word == "abs" or word == "max" or word == "min" or word == "log2" or word == "sign") and rest:match("^%w+%s*%(") then
        out[#out + 1] = word
      else
        return nil
      end
      index = index + #word
    else
      local char = rest:sub(1, 1)
      if not char:match("[%+%-%*/%^%(%),]") then
        return nil
      end
      out[#out + 1] = char
      index = index + 1
    end
  end
  return table.concat(out)
end

-- The parameters and what they set. `states`: { [key] = element state } as the blueprint has them, stand-ins and all. Returns nil when there are
-- none, else { params = list, bindings = { [key] = { sets } }, notes = { names of those that are not worked out as in the game } }.
function plain.translate(parameters, states)
  local by_id, by_number = places(states)
  local list, bindings, notes = {}, {}, {}
  local taken, variables = {}, {}
  -- What others are worked out from: such a one has to be a recipe or an item, not a signal.
  local wanted_by_others = {}
  local entries = {}
  for _, entry in ipairs(type(parameters) == "table" and parameters or {}) do
    if type(entry) == "table" and not entry["not-parametrised"] then
      entries[#entries + 1] = entry
      local parent = parent_of(entry)
      if parent then
        wanted_by_others[parent] = true
      end
      for number in tostring(entry.formula or ""):gmatch("p(%d+)_") do
        wanted_by_others["parameter-" .. number] = true
      end
    end
  end
  local function named(wanted)
    local base = params.clean_name(wanted)
    if not base:find("%w") then
      base = "parameter"
    end
    local name, number = base, 1
    while taken[name] do
      number = number + 1
      name = base .. number
    end
    taken[name] = true
    return name
  end
  local function add(kind, name, fields)
    local param = { id = "p" .. (#list + 1), type = kind, name = named(name) }
    for key, value in pairs(fields or {}) do
      param[key] = value
    end
    list[#list + 1] = param
    return param
  end
  local function bind(place, param, kind)
    bindings[place.key] = bindings[place.key] or { sets = {} }
    local sets = bindings[place.key].sets
    local set = { path = place.path, param = param.id, kind = kind or param.type, base = place.base }
    -- (a slot's name goes before its amount: it is the name that makes a slot that is not there)
    table.insert(sets, param.type == "number" and #sets + 1 or 1, set)
  end
  local sources, counted = {}, {}
  for _, entry in ipairs(entries) do
    if entry.type == "id" and type(entry.id) == "string" and not sources[entry.id] then
      local used, uses = {}, by_id[entry.id] or {}
      for _, place in ipairs(uses) do
        used[place.class] = true
      end
      local name = entry.name and entry.name ~= "" and entry.name or entry.id
      local parent_id, call = parent_of(entry)
      local parent, formula = parent_id and sources[parent_id], nil
      if parent_id then
        -- (the first one that asks for an ingredient gets the first, the next the second...)
        local key = parent_id .. "|" .. call
        counted[key] = (counted[key] or 0) + 1
        if parent then
          formula = call .. "(" .. parent.recipe .. ", " .. counted[key] .. ")"
        end
      end
      local worked_out = parent_id ~= nil
      local kind
      if used.recipe and not worked_out then
        kind = "recipe"
      elseif used.entity and not (used.item or used.signal or used.fluid) then
        kind = "entity"
      elseif used.signal and not (used.item or used.fluid or used.recipe) and not worked_out and not wanted_by_others[entry.id] then
        kind = "signal"
      elseif (used.fluid and not used.item) or (call or ""):find("^fluid") then
        kind = "fluid"
      else
        kind = "item"
      end
      local default = nil
      if not plain.is_stand_in(entry.id) then
        default = entry.id
        if kind == "signal" then
          default = uses[1].signal
        end
      end
      local param = add(kind, name, { default = default, formula = formula })
      if parent_id and not formula then
        notes[#notes + 1] = param.name
      end
      local source = { param = param, recipe = param.name, item = param.name }
      local made
      if kind == "recipe" then
        source.item = "item_product(" .. param.name .. ", 1)"
        if used.item or used.signal or used.fluid then
          local fluid = used.fluid and not used.item
          made = add(fluid and "fluid" or "item", name .. (fluid and "_fluid" or "_item"),
            { default = default, formula = (fluid and "fluid" or "item") .. "_product(" .. param.name .. ", 1)" })
          source.item = made.name
        end
      end
      sources[entry.id] = source
      for _, place in ipairs(uses) do
        if place.class == kind then
          bind(place, param)
        elseif place.class == "signal" and (kind == "item" or kind == "fluid" or made) then
          bind(place, made or param)
        elseif made and place.class == made.type then
          bind(place, made)
        elseif place.class == "recipe" and kind == "item" then
          bind(place, param, "recipe")
        end
      end
    elseif entry.type == "number" and tonumber(entry.number) then
      local value = tonumber(entry.number)
      local worked_out = entry.formula ~= nil and entry.formula ~= "" and entry.dependent ~= false
      local formula = worked_out and plain.formula(entry.formula, variables, function(n)
        return sources["parameter-" .. n]
      end) or nil
      -- (the game writes whole numbers into the parts, cut off: 17.5 is 17)
      if formula and by_number[value] and (formula:find("[/%.%^]") or formula:find("crafting_time") or formula:find("log2")) then
        formula = "floor(" .. formula .. ")"
      end
      local param = add("number", entry.name and entry.name ~= "" and entry.name or entry.variable or "number", { default = value, formula = formula })
      if worked_out and not formula then
        notes[#notes + 1] = param.name
      end
      if type(entry.variable) == "string" and entry.variable ~= "" then
        variables[entry.variable] = param.name
      end
      for _, place in ipairs(by_number[value] or {}) do
        if not place.bound then
          place.bound = true
          bind(place, param)
        end
      end
    end
  end
  if #list == 0 then
    return nil
  end
  return { params = list, bindings = bindings, notes = notes }
end

-- The parts as they are while the parameters have no value: the stand-ins are taken out (a recipe is none, a slot is empty). `states` as given to
-- translate; returns new states.
function plain.emptied(translated, states)
  local values = params.values({ params = translated.params })
  for _, param in ipairs(translated.params) do
    if values[param.id] == nil then
      values[param.id] = ""
    end
  end
  local result = {}
  for key, state in pairs(states) do
    local sets = {}
    for _, set in ipairs(translated.bindings[key] and translated.bindings[key].sets or {}) do
      -- (a building is always one)
      if not (set.path == "name" and values[set.param] == "") then
        sets[#sets + 1] = set
      end
    end
    result[key] = params.apply_sets(state, sets, values)
  end
  return result
end

local function same(a, b)
  if type(a) == "number" and type(b) == "number" then
    return math.abs(a - b) < 1e-6
  end
  return a == b
end

-- What a slot says besides its name, as the game has built it (it adds where a request is imported from), for the slots of a part.
local function take_bases(state, sets)
  local import_from
  for _, set in ipairs(sets) do
    if set.base then
      local slot = params.read_path(state, (set.path:gsub("%.name$", "")))
      if type(slot) == "table" then
        set.base = {}
        for key, held in pairs(slot) do
          if key ~= "name" and key ~= "index" and key ~= "type" and scalar(held) then
            set.base[key] = held
          end
        end
        import_from = import_from or slot.import_from
      end
    end
  end
  for _, set in ipairs(sets) do
    if set.base and set.base.import_from == nil then
      set.base.import_from = import_from
    end
  end
end

-- Makes what was built the parameters' values: `built` = { [key] = element state } of the parts as they stand, with the player's choices in them.
-- One that is worked out, but not to what the game made of it, is no longer worked out: it holds the game's value (and is noted). A number that
-- stands in no part, only in formulas, is found from what they came to. Changes `translated` and returns the values, { [id] = value }.
function plain.settle(translated, built)
  -- (what most of its places hold: two requests for one item are put together by the game, and hold the sum)
  local seen, counts = {}, {}
  local keys = {}
  for key in pairs(translated.bindings) do
    keys[#keys + 1] = key
  end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  for _, key in ipairs(keys) do
    local binding, state = translated.bindings[key], built[key]
    for _, set in ipairs(state and binding.sets or {}) do
      local value = params.read_set(state, set)
      if value ~= nil then
        local held = counts[set.param] or {}
        counts[set.param] = held
        held[value] = (held[value] or 0) + 1
        if seen[set.param] == nil or held[value] > held[seen[set.param]] then
          seen[set.param] = value
        end
      end
    end
  end
  local definition = { params = translated.params }
  for _, param in ipairs(translated.params) do
    if seen[param.id] ~= nil and not param.formula then
      param.default = seen[param.id]
    end
  end
  local function wrong(values)
    local count = 0
    for _, param in ipairs(translated.params) do
      if param.formula and seen[param.id] ~= nil and not same(values[param.id], seen[param.id]) then
        count = count + 1
      end
    end
    return count
  end
  -- (a hidden number: tried on a line through two values, which finds it for the usual n*50)
  for _, hidden in ipairs(translated.params) do
    if hidden.type == "number" and not hidden.formula and seen[hidden.id] == nil then
      local start = hidden.default
      local best, fewest = start, wrong(params.values(definition))
      if fewest > 0 then
        local first = params.values(definition)
        hidden.default = start + 1
        local second = params.values(definition)
        for _, param in ipairs(translated.params) do
          local goal, a, b = seen[param.id], first[param.id], second[param.id]
          if param.formula and type(goal) == "number" and type(a) == "number" and type(b) == "number" and a ~= b then
            local found = start + (goal - a) / (b - a)
            for _, candidate in ipairs({ math.floor(found + 0.5), found }) do
              hidden.default = candidate
              local left = wrong(params.values(definition))
              if left < fewest then
                best, fewest = candidate, left
              end
            end
          end
        end
        hidden.default = best
      end
    end
  end
  -- (one at a time, from the top: what is worked out from one that was wrong may be right once that one holds its value)
  for _, param in ipairs(translated.params) do
    if param.formula and seen[param.id] ~= nil and not same(params.values(definition)[param.id], seen[param.id]) then
      param.formula = nil
      param.default = seen[param.id]
      translated.notes[#translated.notes + 1] = param.name
    end
  end
  local values = params.values(definition)
  for _, param in ipairs(translated.params) do
    if param.formula and values[param.id] ~= "" then
      param.default = values[param.id]
    end
  end
  -- What the parameters make of the parts has to be what stands there: a place where it is not (the game puts two requests for one item together)
  -- is let go of.
  for key, binding in pairs(translated.bindings) do
    local state = built[key]
    if state then
      local as_built, kept = canonical.of(state), {}
      take_bases(state, binding.sets)
      if canonical.of(params.apply_sets(state, binding.sets, values)) ~= as_built then
        for _, set in ipairs(binding.sets) do
          if canonical.of(params.apply_sets(state, { set }, values)) == as_built then
            kept[#kept + 1] = set
          end
        end
        binding.sets = kept
      end
    end
  end
  return values
end

-- Which part of the blueprint each built part is: a blueprint may be placed turned and flipped, and some of its parts may not have been built. Both
-- are { [key] = element state }. `turns` quarter turns and the flips are tried first, then the others. Returns { [blueprint key] = built key }.
function plain.match(states, built, turns, flip_x, flip_y)
  local spots, anything = {}, {}
  for key, state in pairs(built) do
    anything[string.format("%.2f,%.2f", state.position.x, state.position.y)] = key
    spots[string.format("%s@%.2f,%.2f", state.name, state.position.x, state.position.y)] = key
  end
  local keys = {}
  for key in pairs(states) do
    keys[#keys + 1] = key
  end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  local best, best_count = {}, 0
  local function attempt(quarter, mirror_x, mirror_y)
    local function turned(position)
      local x, y = mirror_x and -position.x or position.x, mirror_y and -position.y or position.y
      for _ = 1, quarter do
        x, y = -y, x
      end
      return x, y
    end
    local tried = {}
    for sample = 1, math.min(#keys, 8) do
      local state = states[keys[sample]]
      local x, y = turned(state.position)
      for _, other in pairs(built) do
        if other.name == state.name then
          local dx, dy = other.position.x - x, other.position.y - y
          local offset = string.format("%.2f,%.2f", dx, dy)
          if not tried[offset] then
            tried[offset] = true
            local found, count = {}, 0
            for _, key in ipairs(keys) do
              local px, py = turned(states[key].position)
              local hit = spots[string.format("%s@%.2f,%.2f", states[key].name, px + dx, py + dy)]
              if hit then
                found[key], count = hit, count + 1
              else
                -- (another building at its place: the building itself is a parameter)
                found[key] = anything[string.format("%.2f,%.2f", px + dx, py + dy)]
              end
            end
            if count > best_count then
              best, best_count = found, count
            end
            if best_count == #keys then
              return true
            end
          end
        end
      end
    end
    return best_count == #keys
  end
  if attempt((turns or 0) % 4, flip_x, flip_y) then
    return best
  end
  for quarter = 0, 3 do
    if attempt(quarter, false, false) or attempt(quarter, true, false) then
      return best
    end
  end
  return best
end

return plain
