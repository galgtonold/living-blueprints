-- What other mods keep about their parts where a blueprint made by script does not see it, as the tags their own blueprint handler would give
-- (see world.capture: a design keeps the tags of other mods with its parts, state.foreign_tags, and puts them back on what it builds).
-- A mod writes them in on_player_setup_blueprint, which only a player's own blueprint raises; for the parts the mod reads out of the world, they
-- are made here from what stands there.
local compat = {}
local state = require("runtime.base.state")

-- Miniloader Redux: a miniloader is an inserter the player sees, with a hidden loader of the same name and a postfix under it that does the work
-- ("-l", "-turbo-l", "-turbo-lf-l": turbo mode, and its lane filter mode, one filter for each lane). The mode lives in the mod's own storage, and
-- comes back from its tag `ml_config` (scripts/config.lua, readConfigFromTag: keys left out are its defaults). Its direction and the tag that stops
-- it snapping to the belts beside it are left out: a design is turned and mirrored, and the mod finds the direction from the belts as it does
-- for a miniloader without a tag.
local MINILOADER_CONTROL = { "circuit_set_filters", "circuit_enable_disable", "circuit_condition", "connect_to_logistic_network", "logistic_condition" }
local function miniloader_tags(entity)
  if not (script.active_mods["miniloader-redux"] and entity.type == "inserter" and string.find(entity.name, "^hps__ml%-")) then
    return nil
  end
  local loader
  for _, found in pairs(entity.surface.find_entities_filtered({ type = "loader-1x1", position = entity.position, radius = 0.1 })) do
    if string.sub(found.name, 1, #entity.name + 1) == entity.name .. "-" then
      loader = found
    end
  end
  if not loader then
    return nil
  end
  local config = {
    turbo_mode = string.find(loader.name, "-turbo-", 1, true) ~= nil,
    lane_filter = string.find(loader.name, "-lf-", 1, true) ~= nil,
    filter_mode = loader.loader_filter_mode,
    filters = {},
  }
  for slot = 1, loader.filter_slot_count do
    local filter = loader.get_filter(slot)
    if filter then
      config.filters[slot] = filter
    end
  end
  local ok, control = pcall(entity.get_control_behavior)
  if ok and control then
    for _, key in ipairs(MINILOADER_CONTROL) do
      local fine, value = pcall(function() return control[key] end)
      if fine and value ~= nil then
        config[key] = value
      end
    end
    local fine, read = pcall(function() return control.circuit_read_hand_contents end)
    if fine then
      config.read_transfers = read
    end
  end
  if (entity.inserter_stack_size_override or 0) > 0 then
    config.stack_size = entity.inserter_stack_size_override
  end
  return { ml_config = config }
end

-- Factorissimo: a factory building has a floor of its own (another surface) with what was built inside. Factorissimo's own blueprints carry only
-- the factory's id (tag `id`), and copy what stands inside that factory when the building is placed; a factory picked up into an item is moved
-- out of the item instead (script/factory-buildings.lua, handle_factory_placed). A design is kept for long and placed many times, so it keeps
-- what is inside itself: a blueprint of the floor, as a string (tag FACTORY_CONTENTS), made as Factorissimo makes its copies
-- (script/blueprint.lua, copy_entity_ghosts: two anchors 60 tiles either side of the middle, pasted at the middle less one). It is pasted
-- inside once the building is built and Factorissimo has made its floor (see compat.factory_built and compat.tick). Its `id` is left out.
local FACTORY_CONTENTS = "lb-factory-contents"
compat.FACTORY_CONTENTS = FACTORY_CONTENTS
local FACTORY_REACH = 60
local FACTORY_DEPTH = 4

local function factorissimo()
  return script.active_mods["factorissimo-2-notnotmelon"] ~= nil and remote.interfaces["factorissimo"] ~= nil
end

local factory_names = {}
local function is_factory(name)
  local known = factory_names[name]
  if known == nil then
    local ok, has = pcall(remote.call, "factorissimo", "has_layout", name)
    known = ok and has == true
    factory_names[name] = known
  end
  return known
end

local function factory_of(entity)
  local ok, factory = pcall(remote.call, "factorissimo", "get_factory_by_building", entity)
  if ok and factory and factory.inside_surface and factory.inside_surface.valid and factory.inside_x and factory.inside_y then
    return factory
  end
  return nil
end

-- What stands inside the factory of `building`, as a blueprint string (factories inside it with what is inside them in turn), or nil when
-- nothing does.
local function factory_contents(building, depth)
  local factory = factory_of(building)
  if not factory then
    return nil
  end
  local surface, force = factory.inside_surface, building.force
  local x, y = factory.inside_x, factory.inside_y
  local ok_anchors, first, second = pcall(function()
    return surface.create_entity({ name = "factory-blueprint-anchor", position = { x - FACTORY_REACH, y - FACTORY_REACH }, force = force }),
      surface.create_entity({ name = "factory-blueprint-anchor", position = { x + FACTORY_REACH, y + FACTORY_REACH }, force = force })
  end)
  if not (ok_anchors and first and second) then
    return nil
  end
  local inventory = game.create_inventory(1)
  inventory.insert({ name = "blueprint", count = 1 })
  local stack = inventory[1]
  local text
  pcall(function()
    local mapping = stack.create_blueprint({ surface = surface, force = force, area = { first.position, second.position },
      always_include_tiles = true, include_trains = true, include_station_names = true })
    -- (more than the two anchors: something stands inside)
    local parts = 0
    -- The settings of the factory's ports (Factorissimo keeps them on the indicators inside, by port and kind, and gives them as the
    -- indicator's tags in a blueprint a player makes: its on_built takes them back from the ghost, as from ours)
    local indicators = {}
    for cid, indicator in pairs(factory.connection_indicators or {}) do
      if indicator.valid then
        indicators[indicator.unit_number] = cid
      end
    end
    for index, entity in pairs(mapping) do
      local cid = entity.valid and indicators[entity.unit_number]
      local ctype = cid and entity.name:match("^factory%-connection%-indicator%-(.-)%-")
      local settings = ctype and factory.connection_settings and factory.connection_settings[cid] and factory.connection_settings[cid][ctype]
      for key, value in pairs(type(settings) == "table" and settings or {}) do
        stack.set_blueprint_entity_tag(index, key, value)
      end
    end
    for index, entity in pairs(mapping) do
      if entity.valid and entity.name ~= "factory-blueprint-anchor" and not indicators[entity.unit_number] then
        parts = parts + 1
        if depth < FACTORY_DEPTH and is_factory(entity.name) then
          local inner = factory_contents(entity, depth + 1)
          if inner then
            stack.set_blueprint_entity_tag(index, FACTORY_CONTENTS, inner)
          end
        end
      end
    end
    if parts > 0 then
      text = stack.export_stack()
    end
  end)
  inventory.destroy()
  first.destroy()
  second.destroy()
  return text
end

local function factorissimo_tags(entity)
  if not (factorissimo() and is_factory(entity.name)) then
    return nil
  end
  local contents = factory_contents(entity, 1)
  return contents and { [FACTORY_CONTENTS] = contents } or nil
end

-- The tags another mod would give a part standing in the world in a player's blueprint, or nil.
function compat.tags_of(entity)
  if not (entity and entity.valid) or entity.type == "entity-ghost" then
    return nil
  end
  local ok, tags = pcall(miniloader_tags, entity)
  if ok and tags then
    return tags
  end
  ok, tags = pcall(factorissimo_tags, entity)
  return ok and tags or nil
end

-- What stands inside the factory buildings among `elements` (a design's parts, { [id] = state }), from what each keeps of its inside (`tags_of(id)`
-- gives a part's kept tags, see world.element_tags), factories inside those with theirs: { [id] = state }, for the production figures (the editing
-- area does not run what is inside a factory, so these count at full speed). Each factory's inside is put far away from the rest and from the
-- others, so a beacon inside reaches only what is inside with it. Factorissimo's own parts (its floor's pole, its anchors) are left out.
local inside_kept = { count = 0, by_text = {} }
local function decode(text)
  local found = inside_kept.by_text[text]
  if found then
    return found
  end
  found = {}
  local inventory = game.create_inventory(1)
  inventory.insert({ name = "blueprint", count = 1 })
  local stack = inventory[1]
  pcall(function()
    if stack.import_stack(text) == 0 then
      found = stack.get_blueprint_entities() or {}
    end
  end)
  inventory.destroy()
  if inside_kept.count > 200 then
    inside_kept = { count = 0, by_text = {} }
  end
  inside_kept.by_text[text] = found
  inside_kept.count = inside_kept.count + 1
  return found
end

function compat.inside_elements(elements, tags_of)
  local result, made = nil, 0
  local function add(prefix, text, depth)
    made = made + 1
    local shift = made * 100000
    for index, entity in ipairs(decode(text)) do
      if not string.find(entity.name, "^factory%-") then
        local part = state.from_blueprint_entity(entity)
        part.position = { x = part.position.x + shift, y = part.position.y }
        result = result or {}
        result[prefix .. "#" .. index] = part
        local inner = entity.tags and entity.tags[FACTORY_CONTENTS]
        if type(inner) == "string" and depth < FACTORY_DEPTH then
          add(prefix .. "#" .. index .. "/", inner, depth + 1)
        end
      end
    end
  end
  if not factorissimo() then
    return nil
  end
  for element_id, element_state in pairs(elements) do
    if is_factory(element_state.name) then
      local tags = tags_of(element_id)
      local text = tags and tags[FACTORY_CONTENTS]
      if type(text) == "string" then
        add("inside:" .. element_id, text, 1)
      end
    end
  end
  return result
end

-- A part built with the tags of its plan (`tags`): a factory building that has what was inside it with it has it put inside, once
-- Factorissimo has made its floor (it does so when it hears of the building, before or after this mod: see compat.tick).
function compat.factory_built(entity, tags)
  if not (tags and type(tags[FACTORY_CONTENTS]) == "string" and entity and entity.valid and entity.type ~= "entity-ghost") then
    return
  end
  if not (factorissimo() and is_factory(entity.name)) then
    return
  end
  storage.lb.factory_fills = storage.lb.factory_fills or {}
  table.insert(storage.lb.factory_fills, { entity = entity, contents = tags[FACTORY_CONTENTS], until_tick = game.tick + 600 })
end

-- Puts what was inside into the factories built since (see compat.factory_built), as Factorissimo pastes its copies (forced, as ghosts where
-- nobody builds them; told to the mods, so a factory inside gets its floor and what is inside it in turn). Into the fog of war too: the new floor
-- is not charted yet (Factorissimo waits four seconds for its hidden radar), and a build that skips the fog put nothing there.
function compat.tick()
  local list = storage.lb.factory_fills
  if not list then
    return
  end
  local left = {}
  for _, fill in ipairs(list) do
    local entity = fill.entity
    local factory = entity and entity.valid and factory_of(entity)
    if factory then
      local inventory = game.create_inventory(1)
      inventory.insert({ name = "blueprint", count = 1 })
      local stack = inventory[1]
      pcall(function()
        if stack.import_stack(fill.contents) == 0 then
          stack.build_blueprint({ surface = factory.inside_surface, force = entity.force,
            position = { factory.inside_x - 1, factory.inside_y - 1 }, build_mode = defines.build_mode.forced, skip_fog_of_war = false,
            raise_built = true })
        end
      end)
      inventory.destroy()
    elseif entity and entity.valid and game.tick < fill.until_tick then
      left[#left + 1] = fill
    end
  end
  storage.lb.factory_fills = #left > 0 and left or nil
end

return compat
