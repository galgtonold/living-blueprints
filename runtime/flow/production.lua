-- What all the placements together take in and give out. Each placement is a block: what its design takes from its supplies and gives to its
-- drains, as the editor worked it out (see lab_flow.flow_summary; a placement with values of its own has the figures of those, see flow/variants.lua).
-- A design the editor has no figures of yet counts at full speed: what its machines make more of than they use, and the other way round
-- (see rates.of_elements). What one placement gives out and another takes in is made and used inside the factory.
local library = require("runtime.library.library")
local instances = require("runtime.placements.instances")
local expand = require("core.expand")
local canonical = require("core.canonical")
local rates = require("runtime.flow.rates")
local flow_graph = require("runtime.flow.flow_graph")
local variants = require("runtime.flow.variants")
local item_key = require("runtime.base.item_key")
local compat = require("runtime.parts.compat")
local world = require("runtime.placements.world")

local production = {}

-- What a design takes in and gives out each second, from the editor's figures: what passes through (coal on the belt the plates leave by) is
-- netted out. A fluid an infinity pipe gives, of which the figures say no amount, is taken in at an unknown rate.
local function flows_of_summary(summary)
  local produced, consumed, unknown = {}, {}, {}
  local made = {}
  for _, entry in ipairs(summary.makes or {}) do
    local key = entry.type .. "/" .. entry.name
    made[key] = (made[key] or 0) + entry.rate
  end
  for _, entry in ipairs(summary.takes or {}) do
    local key = entry.type .. "/" .. entry.name
    local net = entry.rate - (made[key] or 0)
    if entry.rate == 0 then
      unknown[key] = true
      consumed[key] = consumed[key] or 0
    elseif net > 0 then
      consumed[key] = (consumed[key] or 0) + net
    end
    made[key] = math.max(0, (made[key] or 0) - entry.rate)
  end
  for key, rate in pairs(made) do
    if rate > 1e-6 then
      produced[key] = rate
    end
  end
  return produced, consumed, unknown
end

-- The same at full speed, from the machines of the design: net per item.
local function flows_of_figures(figures)
  local produced, consumed = {}, {}
  local keys = {}
  for key in pairs(figures.produced) do
    keys[key] = true
  end
  for key in pairs(figures.consumed) do
    keys[key] = true
  end
  for key in pairs(keys) do
    local net = (figures.produced[key] or 0) - (figures.consumed[key] or 0)
    if net > 1e-6 then
      produced[key] = net
    elseif net < -1e-6 then
      consumed[key] = -net
    end
  end
  return produced, consumed, {}
end

-- What a placement really works on, where its design leaves that to the world: the ore under its drills, and what its furnaces smelt (a furnace's
-- recipe comes from what it is given). The design's figures were worked out with what the editor had (iron ore under the drills, say); a placement
-- on copper gives copper. `production.translation(instance, flows)` says how to read the design's figures (its flows, see production.totals) for this placement: { [item key] =
-- { key = the item it is here, factor = how much of it for one of the design's } }, and a few words for it (`label`), or nil when nothing differs.
-- Read from the world each time (the GUI is part of the game's state: a cache kept outside of it could differ between players).
local MINER_TYPES = { ["mining-drill"] = true }
local LOOKED_AT = 12 -- (drills and furnaces a placement is looked at for: enough to tell what most of them do)

local resource_of_item -- item name -> resource prototype that gives it
local function resources_by_item()
  if not resource_of_item then
    resource_of_item = {}
    for _, prototype in pairs(prototypes.get_entity_filtered({ { filter = "type", type = "resource" } })) do
      local mineable = prototype.mineable_properties
      local product = mineable and mineable.products and mineable.products[1]
      if product and not resource_of_item[product.name] then
        resource_of_item[product.name] = prototype
      end
    end
  end
  return resource_of_item
end

local function key_of(entry)
  return (entry.type or "item") .. "/" .. entry.name
end

-- The most common of a list of names (nil for none; ties go to the name first in order, so every player reads the same).
local function most_common(names)
  local count, best, best_count = {}, nil, 0
  for _, name in ipairs(names) do
    count[name] = (count[name] or 0) + 1
  end
  local sorted = {}
  for name in pairs(count) do
    sorted[#sorted + 1] = name
  end
  table.sort(sorted)
  for _, name in ipairs(sorted) do
    if count[name] > best_count then
      best, best_count = name, count[name]
    end
  end
  return best
end

-- The items of the design's flows (taken in and given out): name -> { type, name }.
local function flow_items(flows)
  local items = {}
  for _, list in ipairs({ flows.produced or {}, flows.consumed or {} }) do
    for key in pairs(list) do
      local type_name, name = key:match("^(%w+)/(.+)$")
      if name then
        items[name] = { type = type_name, name = name }
      end
    end
  end
  return items
end

-- The categories of a recipe ("smelting"): a recipe of Factorio 2.1 has a list of them, an older one a single one.
local function categories_of(recipe)
  local found = {}
  local ok, one = pcall(function() return recipe.category end)
  if ok and type(one) == "string" then
    found[one] = true
  end
  local ok_list, list = pcall(function() return recipe.categories end)
  if ok_list and type(list) == "table" then
    for key, value in pairs(list) do
      if type(value) == "string" then
        found[value] = true
      elseif type(key) == "string" and value then
        found[key] = true
      end
    end
  end
  return found
end

-- The recipes that share a category with this one (what a furnace that smelts it could smelt instead), sorted. Worked out once for each: the
-- prototypes do not change while the game runs.
local same_kind_of = {}
local function same_kind(recipe_name)
  local known = same_kind_of[recipe_name]
  if known then
    return known
  end
  local wanted = categories_of(prototypes.recipe[recipe_name])
  known = {}
  for name, recipe in pairs(prototypes.recipe) do
    for category in pairs(categories_of(recipe)) do
      if wanted[category] then
        known[#known + 1] = name
        break
      end
    end
  end
  table.sort(known)
  same_kind_of[recipe_name] = known
  return known
end

function production.translation(instance, flows)
  local surface = game.surfaces[instance.surface_index]
  if not (surface and instance.base) then
    return nil
  end
  local drills, furnaces = {}, {}
  local ids = {}
  for element_id in pairs(instance.base) do
    ids[#ids + 1] = element_id
  end
  table.sort(ids)
  for _, element_id in ipairs(ids) do
    local state = instance.base[element_id]
    local prototype = prototypes.entity[state.name]
    if prototype and MINER_TYPES[prototype.type] and #drills < LOOKED_AT then
      -- (built or a ghost: the ore is read under it either way)
      local radius = math.max(0.4, (prototype.mining_drill_radius or 1) - 0.1)
      local ores = surface.find_entities_filtered({ type = "resource", area = { { state.position.x - radius, state.position.y - radius },
        { state.position.x + radius, state.position.y + radius } } })
      local names = {}
      for _, ore in pairs(ores) do
        if ore.name ~= "lb-floor-ore" then
          names[#names + 1] = ore.name
        end
      end
      local ore = most_common(names)
      if ore then
        drills[#drills + 1] = ore
      end
    elseif prototype and prototype.type == "furnace" and not (prototype.crafting_categories or {})["recycling"] and #furnaces < LOOKED_AT then
      -- (a recycler is a furnace to the game too, but what it takes apart says nothing of what the design's furnaces smelt)
      local found = surface.find_entities_filtered({ name = state.name, position = state.position, limit = 1 })[1]
      if found then
        local ok, recipe = pcall(function()
          local current = found.get_recipe()
          if current then
            return current.name
          end
          local previous = found.previous_recipe
          return previous and (previous.name and (type(previous.name) == "table" and previous.name.name or previous.name)) or nil
        end)
        if ok and recipe and prototypes.recipe[recipe] then
          furnaces[#furnaces + 1] = recipe
        end
      end
    end
  end
  if #drills == 0 and #furnaces == 0 then
    return nil
  end
  local items = flow_items(flows)
  local map, words = {}, {}
  local function put(from, to, factor)
    if from ~= to and not map[from] then
      map[from] = { key = to, factor = factor }
    end
  end
  -- Drills: the one ore of the design's figures that a resource gives, against the ore most of the placement's drills stand on.
  local world_ore = most_common(drills)
  if world_ore then
    local by_item = resources_by_item()
    local design_ores = {}
    for name, entry in pairs(items) do
      if by_item[name] and entry.type ~= "fluid" then
        design_ores[#design_ores + 1] = name
      end
    end
    table.sort(design_ores)
    local world = prototypes.entity[world_ore]
    local product = world and world.mineable_properties.products and world.mineable_properties.products[1]
    if #design_ores == 1 and product and product.name ~= design_ores[1] then
      local design = by_item[design_ores[1]]
      -- (an ore that takes longer to mine gives less)
      local factor = (design.mineable_properties.mining_time or 1) / (world.mineable_properties.mining_time or 1)
      put("item/" .. design_ores[1], key_of(product), factor)
      words[#words + 1] = "[item=" .. product.name .. "]"
    end
  end
  -- Furnaces: the one smelting recipe of the design's figures (its product among them), against the recipe most of the placement's furnaces have.
  local world_recipe = most_common(furnaces)
  if world_recipe then
    local design_recipe
    local candidates = {}
    for _, name in ipairs(same_kind(world_recipe)) do
      local recipe = prototypes.recipe[name]
      if recipe.products[1] and items[recipe.products[1].name] then
        candidates[#candidates + 1] = name
      end
    end
    if #candidates == 1 then
      design_recipe = candidates[1]
    end
    if design_recipe and design_recipe ~= world_recipe then
      local design, world = prototypes.recipe[design_recipe], prototypes.recipe[world_recipe]
      local function per_second(recipe, list, index)
        local entry = recipe[list][index]
        if not entry then
          return nil
        end
        local per = list == "products" and flow_graph.product_amount(entry) or entry.amount
        return per / math.max(recipe.energy, 1e-6)
      end
      for _, list in ipairs({ "products", "ingredients" }) do
        for index = 1, math.min(#design[list], #world[list]) do
          local from, to = design[list][index], world[list][index]
          local rate_from, rate_to = per_second(design, list, index), per_second(world, list, index)
          if rate_from and rate_to and rate_from > 0 then
            put(key_of(from), key_of(to), rate_to / rate_from)
          end
        end
      end
      words[#words + 1] = "[recipe=" .. world_recipe .. "]"
    end
  end
  if not next(map) then
    return nil
  end
  return { map = map, label = table.concat(words, " ") }
end

-- How much of the design's figures a placement does, read through its translation: an input that would need more than the design's supplies can put
-- on its belts (`caps`, items a second, see lab_flow.flow_summary) is held to that, and the rest with it. Furnaces that smelt stone need two for a
-- brick, so on the belt that brought 15 iron ore a second they get 15 stone and make 7.5 bricks, not 30 stone and 15 bricks. 1 when nothing is held.
function production.cap_scale(consumed, translation, caps)
  local scale = 1
  for key, rate in pairs(translation and caps and consumed or {}) do
    local to = translation.map[key]
    local cap = caps[key]
    if to and cap and rate * to.factor > cap then
      scale = math.min(scale, cap / (rate * to.factor))
    end
  end
  return scale
end

-- The flows of a design read for a placement through its translation, held to what its belts carry (see production.cap_scale).
function production.translate_flows(flows, translation, caps)
  if not translation then
    return flows
  end
  local scale = production.cap_scale(flows.consumed, translation, caps)
  local function each(list)
    local out = {}
    for key, rate in pairs(list) do
      local to = translation.map[key]
      local target = to and to.key or key
      out[target] = (out[target] or 0) + rate * (to and to.factor or 1) * scale
    end
    return out
  end
  local unknown = {}
  for key in pairs(flows.unknown or {}) do
    local to = translation.map[key]
    unknown[to and to.key or key] = true
  end
  return { produced = each(flows.produced), consumed = each(flows.consumed), unknown = unknown }
end

-- Totals over every placement: what all of them give out (produced) and take in (consumed) per item or fluid per second, the items taken in at an
-- unknown rate, machines, the most electric power (watts), the placements with conflicts, and one entry per placed design (a placement with its own
-- values is an entry of its own): { key, id, name, count, figures (its machines), flows = { produced, consumed, unknown }, source = "editor" or
-- "full" }.
-- The machines of a design at full speed (what it would make and use, its machines and power), kept from one look to the next until the library or the
-- research changes: working them out again for every design took most of the time the production tab took to build. (Kept outside the save: worked
-- out again the same way where it is missing, so every player sees the same.)
local kept_figures = { version = nil, by_key = {} }
local function figures_of(definitions, instance, base_key)
  local force_name = instance.force or "player"
  -- (kept by the designs it is made of, see library.reach_stamp: a change of another design does not work out every design again; and dropped
  -- when the research changes, or when many were kept)
  local version = tostring(storage.lb.research_epoch or 0)
  if kept_figures.version ~= version or (kept_figures.count or 0) > 1000 then
    kept_figures = { version = version, by_key = {}, count = 0 }
  end
  local key = base_key .. "|" .. force_name .. "|" .. library.reach_stamp(instance.definition, instance.params)
  local figures = kept_figures.by_key[key]
  if not figures then
    local ok, elements = pcall(expand.local_elements, definitions, instance.definition, instance.params)
    -- (Factorissimo: what is inside its factory buildings counts too, at full speed - see compat.inside_elements. Kept apart as well, to be added
    -- to the editor's figures, which do not have it)
    local inside = ok and compat.inside_elements(elements, function(element_id)
      return world.element_tags(instance.definition, element_id)
    end) or nil
    if inside then
      local all = {}
      for id, part in pairs(elements) do
        all[id] = part
      end
      for id, part in pairs(inside) do
        all[id] = part
      end
      elements = all
    end
    figures = ok and rates.of_elements(elements, game.forces[force_name]) or { produced = {}, consumed = {}, machines = 0, power = 0, parts = {} }
    figures.inside = inside and rates.of_elements(inside, game.forces[force_name]) or nil
    kept_figures.by_key[key] = figures
    kept_figures.count = (kept_figures.count or 0) + 1
  end
  return figures
end

-- The surfaces placements stand on, the most placements first: { index, name, count }. (Only the ones of the force's own: the editing area and
-- the mod's own surfaces have none.)
function production.surfaces()
  local counts = {}
  for _, instance in ipairs(instances.sorted()) do
    if instance.surface_index then
      counts[instance.surface_index] = (counts[instance.surface_index] or 0) + 1
    end
  end
  local list = {}
  for index, count in pairs(counts) do
    local surface = game.surfaces[index]
    if surface and surface.valid then
      list[#list + 1] = { index = index, name = surface.name, count = count }
    end
  end
  table.sort(list, function(a, b)
    if a.count ~= b.count then
      return a.count > b.count
    end
    return a.index < b.index
  end)
  return list
end

-- What production.translation says of a placement, kept for a while: it looks at the world under the placement's drills and in its furnaces, up to
-- two dozen searches each, and the Production tab adds every placement up again each time it is drawn. Kept in the save (the tab is built the
-- same way on every machine of a game), and dropped for placements that are gone.
local TRANSLATION_TICKS = 600
local function cached_translation(instance, flows, base_key)
  storage.lb.translations = storage.lb.translations or {}
  local cache = storage.lb.translations
  local kept = cache[instance.id]
  if kept and kept.key == base_key and game.tick - kept.tick < TRANSLATION_TICKS then
    return kept.value or nil
  end
  local value = production.translation(instance, flows)
  cache[instance.id] = { key = base_key, tick = game.tick, value = value or false }
  return value
end

-- `surface_index`: only the placements on that surface (a planet, a space platform); nil, all of them.
function production.totals(surface_index)
  -- (what was kept of placements that are gone goes: see cached_translation)
  for id in pairs(storage.lb.translations or {}) do
    if not instances.get(id) then
      storage.lb.translations[id] = nil
    end
  end
  -- (the stored designs, not copies: only read here)
  local definitions = library.peek_all()
  local per_design = {}
  local result = { produced = {}, consumed = {}, unknown = {}, machines = 0, power = 0, power_made = 0, placements = 0, conflicts = 0, designs = {} }
  for _, instance in ipairs(instances.sorted()) do
    local definition = definitions[instance.definition]
    if definition and (surface_index == nil or instance.surface_index == surface_index) then
      local summary, kind = variants.summary_for(instance)
      -- (values of its own whose figures are not in yet, or could not be worked out: the design's figures are for other machines than the ones
      -- counted here, so its values' machines at full speed stand in for them, marked as such, until their own figures are in)
      if kind == "defaults" and instance.params and next(instance.params) then
        summary = nil
      end
      local measured = summary and (#(summary.takes or {}) + #(summary.makes or {})) > 0
      -- A placement with its own parameter values is a design of its own for the figures.
      local base_key = instance.definition .. (instance.params and canonical.of(instance.params) or "") .. (measured and "|editor" or "|full")
      local design = per_design[base_key]
      if not design then
        local figures = figures_of(definitions, instance, base_key)
        local produced, consumed, unknown
        if measured then
          produced, consumed, unknown = flows_of_summary(summary)
          -- (what is inside factory buildings, which the editor does not run: at full speed, on top)
          local inside = figures.inside
          if inside then
            local more_made, more_used = flows_of_figures(inside)
            for key, rate in pairs(more_made) do
              produced[key] = (produced[key] or 0) + rate
            end
            for key, rate in pairs(more_used) do
              consumed[key] = (consumed[key] or 0) + rate
            end
            -- (netted: plates the rest makes and the inside uses are made less, not made and used)
            for key, made in pairs(produced) do
              local used = consumed[key]
              if used then
                local net = made - used
                produced[key] = net > 1e-6 and net or nil
                consumed[key] = net < -1e-6 and -net or nil
              end
            end
          end
        else
          produced, consumed, unknown = flows_of_figures(figures)
        end
        design = { figures = figures, flows = { produced = produced, consumed = consumed, unknown = unknown }, source = measured and "editor" or "full",
          -- (electric power, watts: what the editor worked out it uses and makes, else its machines at full speed and nothing made)
          power_used = measured and ((summary.uses or 0) + (figures.inside and figures.inside.power or 0)) or figures.power or 0, power_made = summary and summary.power_made or nil,
          caps = measured and summary.caps or nil }
        per_design[base_key] = design
      end
      -- (and one whose drills stand on another ore, or whose furnaces smelt something else, than the design was worked out with: see
      -- production.translation)
      local translation = cached_translation(instance, design.flows, base_key)
      local key = base_key .. (translation and ("|" .. translation.label) or "")
      local entry = per_design[key .. "|entry"]
      if not entry then
        entry = { key = key, id = instance.definition, name = definition.name, count = 0, figures = design.figures,
          flows = production.translate_flows(design.flows, translation, design.caps), source = design.source, label = translation and translation.label or nil,
          power_used = design.power_used, power_made = 0, made_total = 0 }
        per_design[key .. "|entry"] = entry
        result.designs[#result.designs + 1] = entry
      end
      -- (power made: what the editor worked out, else what its generators and solar panels make where this placement stands - a design never
      -- opened in the editor made nothing at all, a field of solar panels counted only its roboport's use)
      local made = design.power_made
      if made == nil then
        made = rates.power_made(design.figures.parts, game.surfaces[instance.surface_index])
      end
      entry.made_total = entry.made_total + made
      entry.count = entry.count + 1
      result.placements = result.placements + 1
      if #instance.conflicts > 0 then
        result.conflicts = result.conflicts + 1
      end
    end
  end
  for _, entry in ipairs(result.designs) do
    entry.power_made = entry.count > 0 and entry.made_total / entry.count or 0
    entry.made_total = nil
    for key, rate in pairs(entry.flows.produced) do
      result.produced[key] = (result.produced[key] or 0) + rate * entry.count
    end
    for key, rate in pairs(entry.flows.consumed) do
      result.consumed[key] = (result.consumed[key] or 0) + rate * entry.count
    end
    for key in pairs(entry.flows.unknown) do
      result.unknown[key] = true
    end
    result.machines = result.machines + entry.figures.machines * entry.count
    result.power = result.power + (entry.power_used or entry.figures.power) * entry.count
    result.power_made = result.power_made + (entry.power_made or 0) * entry.count
  end
  table.sort(result.designs, function(a, b)
    -- (two entries of one design, with other values or on another ore, keep their order from one rebuild to the next)
    if a.name ~= b.name then
      return a.name < b.name
    end
    return a.key < b.key
  end)
  return result
end

-- Whether a key of the figures ("item/iron-plate@rare", "fluid/water") names an item or fluid the game has: figures kept from before a mod was
-- removed name ones it no longer has, which have no name or icon to show.
local function known_key(key)
  local type_name, name = key:match("^(%w+)/(.+)$")
  if name == flow_graph.HEAT then
    -- (the heat of reactors: the mod's own, see flow_graph.HEAT)
    return true
  elseif type_name == "item" then
    return prototypes.item[item_key.name(name)] ~= nil
  elseif type_name == "fluid" then
    return prototypes.fluid[name] ~= nil
  end
  return false
end
production.known_key = known_key

-- What the players set for an item of the production, the same for everyone (the factory is shared): left out of it (an item the placements do
-- not see to, which shows nowhere then), and how much of it is used outside the designs too (a mall, research by hand), a second.
local function settings()
  storage.lb.prod_settings = storage.lb.prod_settings or {}
  return storage.lb.prod_settings
end

function production.setting(key)
  return settings()[key] or {}
end

local function change(key, field, value)
  local all = settings()
  local entry = all[key] or {}
  entry[field] = value
  all[key] = next(entry) and entry or nil
end

function production.set_excluded(key, excluded)
  change(key, "excluded", excluded or nil)
end

-- (a second; nothing or 0: none)
function production.set_extra(key, rate)
  change(key, "extra", rate and rate > 0 and rate or nil)
end

-- The rows with what the players set: the use outside the designs added to what is used, the items left out marked (`excluded`). An item used
-- outside that no placement makes or uses gets a row of its own.
function production.with_settings(rows)
  local seen = {}
  for _, row in ipairs(rows) do
    seen[row.key] = row
  end
  for key, entry in pairs(settings()) do
    local row = seen[key]
    if not row and entry.extra then
      local type_name, name = key:match("^(%w+)/(.+)$")
      if type_name and known_key(key) then
        row = { key = key, type = type_name, name = name, produced = 0, consumed = 0, balance = 0 }
        rows[#rows + 1] = row
      end
    end
    if row then
      if entry.extra then
        row.extra = entry.extra
        row.consumed = row.consumed + entry.extra
        row.balance = row.produced - row.consumed
      end
      row.excluded = entry.excluded or nil
    end
  end
  return rows
end

-- What was kept of items and fluids the game no longer has (a mod that made them was removed): the editor's figures of the designs and of
-- placements with values of their own lose their entries of them, and the players' settings of them go. Called when the game's mods change.
function production.prune_missing()
  if not storage.lb then
    return
  end
  local function known_entry(entry)
    return type(entry) ~= "table" or not (entry.type == "item" or entry.type == "fluid") or known_key(entry.type .. "/" .. tostring(entry.name))
  end
  -- (in place: the list is the one kept in the save)
  local function prune_list(list)
    if type(list) ~= "table" then
      return
    end
    local kept = {}
    for _, entry in ipairs(list) do
      if known_entry(entry) then
        kept[#kept + 1] = entry
      end
    end
    for index = #list, 1, -1 do
      list[index] = nil
    end
    for index, entry in ipairs(kept) do
      list[index] = entry
    end
  end
  local function is_unknown_key(key)
    return type(key) == "string" and key:match("^%w+/") ~= nil and not known_key(key)
  end
  local function prune_summary(summary)
    if type(summary) ~= "table" then
      return
    end
    prune_list(summary.takes)
    prune_list(summary.makes)
    for _, drain in ipairs(type(summary.drains) == "table" and summary.drains or {}) do
      prune_list(drain.items)
    end
    if type(summary.ranked) == "table" then
      local kept = {}
      for _, key in ipairs(summary.ranked) do
        if not is_unknown_key(key) then
          kept[#kept + 1] = key
        end
      end
      summary.ranked = kept
    end
    if type(summary.caps) == "table" then
      for key in pairs(summary.caps) do
        if is_unknown_key(key) then
          summary.caps[key] = nil
        end
      end
    end
  end
  for _, summary in pairs(storage.lb.summaries or {}) do
    prune_summary(summary)
  end
  for _, summary in pairs(storage.lb.variants and storage.lb.variants.results or {}) do
    prune_summary(summary)
  end
  for key in pairs(storage.lb.prod_settings or {}) do
    if is_unknown_key(key) or type(key) ~= "string" then
      storage.lb.prod_settings[key] = nil
    end
  end
  -- (what production.translation read of the placements is read again: it may name a recipe or ore that went with the mod)
  storage.lb.translations = nil
end

-- The items as rows {key, type, name, produced, consumed, balance, unknown}, the largest shortfall first. (An item or fluid the game no longer
-- has is left out: see known_key.)
function production.rows(totals)
  local keys = {}
  for key in pairs(totals.produced) do
    keys[key] = true
  end
  for key in pairs(totals.consumed) do
    keys[key] = true
  end
  for key in pairs(keys) do
    keys[key] = known_key(key) or nil
  end
  local rows = {}
  for key in pairs(keys) do
    local type_name, name = key:match("^(%w+)/(.+)$")
    local made, used = totals.produced[key] or 0, totals.consumed[key] or 0
    rows[#rows + 1] = { key = key, type = type_name, name = name, produced = made, consumed = used, balance = made - used,
      unknown = totals.unknown and totals.unknown[key] or nil }
  end
  table.sort(rows, function(a, b)
    if a.balance ~= b.balance then
      return a.balance < b.balance
    end
    return a.key < b.key
  end)
  return rows
end

-- What a design makes, the most first: { { type, name, rate }, ... }, from the figures the editor worked out when it was last saved, else from its
-- machines at full speed (`elements`, the design's parts when given). What it makes and uses up itself is netted out. Names a design without a
-- name of its own and gives it its icons (see library.auto_meta).
function production.outputs_of(definition_id, elements)
  local summaries = storage.lb.summaries
  local produced
  if summaries and summaries[definition_id] then
    produced = flows_of_summary(summaries[definition_id])
  end
  -- (figures that name nothing it makes, as for a design whose outputs had no drain when it was saved: its machines at full speed)
  if not (produced and next(produced)) then
    if not elements then
      local ok, expanded = pcall(expand.local_elements, library.peek_all(), definition_id)
      elements = ok and expanded or {}
    end
    produced = flows_of_figures(rates.of_elements(elements, game.forces.player))
  end
  local list = {}
  for key, rate in pairs(produced) do
    local kind, name = key:match("^([^/]+)/(.+)$")
    if kind and rate > 1e-9 and (kind == "item" or kind == "fluid") then
      list[#list + 1] = { type = kind, name = name, rate = rate }
    end
  end
  -- (the furthest along the design's chain first, as the figures ranked them when it was edited: see lab.name_from_figures; then the most)
  local rank = {}
  for index, key in ipairs(summaries and summaries[definition_id] and summaries[definition_id].ranked or {}) do
    rank[key] = index
  end
  if not next(rank) then
    -- (not edited since: by the recipes of its machines, how many steps of its own lead up to each item; a space science design was named
    -- after the iron ore its crushers give off)
    if not elements then
      local ok, expanded = pcall(expand.local_elements, library.peek_all(), definition_id)
      elements = ok and expanded or {}
    end
    local makers = {}
    for _, element in pairs(elements) do
      local recipe = element.settings and element.settings.recipe and prototypes.recipe[element.settings.recipe]
      for _, product in ipairs(recipe and recipe.products or {}) do
        makers[product.name] = makers[product.name] or {}
        table.insert(makers[product.name], recipe)
      end
    end
    local depth, visiting = {}, {}
    local function depth_of(name)
      if depth[name] then
        return depth[name]
      end
      if visiting[name] or not makers[name] then
        return 0
      end
      visiting[name] = true
      local best = 0
      for _, recipe in ipairs(makers[name]) do
        local before = 0
        for _, ingredient in ipairs(recipe.ingredients) do
          if ingredient.name ~= name and makers[ingredient.name] then
            before = math.max(before, depth_of(ingredient.name))
          end
        end
        best = math.max(best, before + 1)
      end
      visiting[name] = nil
      depth[name] = best
      return best
    end
    local ordered = {}
    for _, entry in ipairs(list) do
      ordered[#ordered + 1] = entry
    end
    table.sort(ordered, function(a, b)
      local da, db = depth_of(a.name), depth_of(b.name)
      if da ~= db then
        return da > db
      end
      if math.abs(a.rate - b.rate) > 1e-9 then
        return a.rate > b.rate
      end
      return a.name < b.name
    end)
    for index, entry in ipairs(ordered) do
      rank[entry.type .. "/" .. entry.name] = index
      entry.depth = depth_of(entry.name)
    end
  end
  table.sort(list, function(a, b)
    local ra, rb = rank[a.type .. "/" .. a.name] or math.huge, rank[b.type .. "/" .. b.name] or math.huge
    if ra ~= rb then
      return ra < rb
    end
    if math.abs(a.rate - b.rate) > 1e-9 then
      return a.rate > b.rate
    end
    return a.name < b.name
  end)
  return list
end
library.outputs_hook = production.outputs_of

return production
