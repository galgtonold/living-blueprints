-- The parameters of the design being edited (see core/params.lua): the list of them, which parts use which, and what a
-- child design gets from them. All of it is held in the editing session and written with the design when it is saved.
--
-- A part is bound to a parameter by drawing a box over it with the binding tool (see data.lua): a recipe parameter binds
-- the recipes of the machines in the box, an item parameter the filters and requests that name its value, a belt tier
-- the belts, and so on; a yes/no parameter or a choice makes the parts in the box exist only under a condition.
local shared = require("runtime.lab.shared")
local perf = require("runtime.base.perf")
local library, world, lab, state_root, surface = shared.library, shared.world, shared.lab, shared.state_root, shared.surface
local params = require("core.params")
local instances_module = require("runtime.placements.instances")
local canonical = require("core.canonical")

local BIND_TOOL = "lb-bind-tool"
lab.BIND_TOOL = BIND_TOOL

-- Where in a part's settings each kind of parameter can sit: the names of the field that holds the value.
local LEAF_KEYS = {
  item = { name = true },
  fluid = { name = true },
  signal = { name = true },
  quality = { quality = true },
  number = { count = true, constant = true, first_constant = true, second_constant = true, value = true },
}

local copy = lab.copy_value

local open_of = shared.open_of

-- What the parameters window shows for this edit (which parameter or design inside it is open): a new edit starts at the list.
function lab.session_ui(player)
  local open = open_of(player)
  if not open then
    return {}
  end
  open.ui = open.ui or {}
  return open.ui
end

-- The parameters being edited, as a list (a copy is not made: they are changed in place).
function lab.params(player)
  local open = open_of(player)
  if not (open and open.meta) then
    return {}
  end
  open.meta.params = open.meta.params or {}
  return open.meta.params
end

-- Whether a bound part follows a parameter: a value of it set by the parameter, or a condition on it.
local function follows(bound, id)
  for _, set in ipairs(bound.sets or {}) do
    if set.param == id then
      return true
    end
  end
  for _, condition in ipairs(bound.when or {}) do
    if condition.param == id then
      return true
    end
  end
  return false
end

-- A bound part lets go of a parameter (its settings and its conditions). Returns whether it is bound to nothing now.
local function strip(bound, id)
  local sets, whens = {}, {}
  for _, set in ipairs(bound.sets or {}) do
    if set.param ~= id then
      sets[#sets + 1] = set
    end
  end
  for _, condition in ipairs(bound.when or {}) do
    if condition.param ~= id then
      whens[#whens + 1] = condition
    end
  end
  bound.sets, bound.when = sets, whens
  return #sets == 0 and #whens == 0
end

local function find(list, id)
  for index, param in ipairs(list) do
    if param.id == id then
      return param, index
    end
  end
  return nil
end

local function unique_name(list, wanted)
  local base = params.clean_name(wanted)
  local taken = {}
  for _, param in ipairs(list) do
    taken[param.name] = true
  end
  local name, number = base, 1
  while taken[name] do
    number = number + 1
    name = base .. number
  end
  return name
end

-- A parameter of a kind, with what it starts as. Returns it.
function lab.add_param(player, kind, wanted_name)
  local open = open_of(player)
  if not open then
    return nil
  end
  local list = lab.params(player)
  -- Ids are never used twice in a design: a parameter that was removed leaves no use of its id behind to attach to a new one.
  local number = open.meta.param_counter or 0
  for _, param in ipairs(list) do
    number = math.max(number, tonumber(string.match(param.id, "^p(%d+)$")) or 0)
  end
  open.meta.param_counter = number + 1
  local param = { id = "p" .. (number + 1), type = kind, name = unique_name(list, wanted_name or kind) }
  lab.param_starts(param, kind)
  if kind == "design" then
    -- The first design that can stand in the place of one inside this one.
    local definitions = library.read_all()
    local names = {}
    for id, definition in pairs(definitions) do
      if id ~= open.definition and not shared.sync.depends_on(definitions, id, open.definition) then
        names[#names + 1] = { id = id, name = definition.name }
      end
    end
    table.sort(names, function(a, b)
      if a.name ~= b.name then return a.name < b.name end
      return a.id < b.id
    end)
    param.default = names[1] and names[1].id or nil
  end
  list[#list + 1] = param
  return param
end

-- How many parts use a parameter (a value in them, or a condition on them).
function lab.param_uses(player, id)
  local open = open_of(player)
  local sets, whens = 0, 0
  for _, bound in pairs(open and open.bound or {}) do
    if bound.entity.valid then
      for _, set in ipairs(bound.sets or {}) do
        if set.param == id then
          sets = sets + 1
        end
      end
      for _, condition in ipairs(bound.when or {}) do
        if condition.param == id then
          whens = whens + 1
        end
      end
    end
  end
  return sets, whens
end

-- The parts that follow a parameter, by building, as { { name, count } } with the most first (what the parameters window shows of them).
function lab.param_parts(player, id)
  local open = open_of(player)
  local counts = {}
  for _, bound in pairs(open and open.bound or {}) do
    local entity = bound.entity
    if entity.valid then
      if follows(bound, id) then
        local name = entity.type == "entity-ghost" and entity.ghost_name or entity.name
        counts[name] = (counts[name] or 0) + 1
      end
    end
  end
  local parts = {}
  for name, count in pairs(counts) do
    parts[#parts + 1] = { name = name, count = count }
  end
  table.sort(parts, function(a, b)
    if a.count ~= b.count then return a.count > b.count end
    return a.name < b.name
  end)
  return parts
end

-- How many designs inside this one use a parameter (a condition, a count, a design choice, or a value it passes down).
function lab.param_link_uses(player, id)
  local count = 0
  local seen = {}
  for _, link in ipairs(lab.link_fields_all(player)) do
    local data = link.data
    local used = data.design_param == id or (link.ref.pending and link.loop and link.loop.count_param == id)
      or (not link.ref.pending and data.count_param == id)
      or (link.ref.pending and link.loop and link.loop.grid and link.loop.grid.rows_param == id)
      or (not link.ref.pending and data.rows_param == id)
    for _, condition in ipairs(data.when or {}) do
      used = used or condition.param == id
    end
    for _, binding in pairs(data.params or {}) do
      used = used or binding.param == id
    end
    -- (A loop is one design inside, whatever its copies.)
    local key = link.loop and ("loop" .. tostring(link.loop.id)) or tostring(link.ref.link or ("p" .. tostring(link.ref.pending)))
    if used and not seen[key] then
      seen[key] = true
      count = count + 1
    end
  end
  return count
end

-- Changes one field of a parameter: name, default, min, max, integer, formula, options, entity_type. Returns whether the
-- change was taken (a default of a parameter whose parts hold the value cannot be changed here, see below).
function lab.update_param(player, id, key, value, keep_formulas)
  local open = open_of(player)
  local param = open and find(lab.params(player), id)
  if not param then
    return false
  end
  if key == "name" then
    local list, others = lab.params(player), {}
    for _, other in ipairs(list) do
      if other ~= param then
        others[#others + 1] = other
      end
    end
    local old = param.name
    param.name = unique_name(others, value)
    lab.refresh_markers(player)
    -- A formula that used the old name follows the new one.
    for _, other in ipairs(keep_formulas and {} or list) do
      if other.formula and old ~= param.name then
        other.formula = other.formula:gsub("%f[%w_]" .. old:gsub("%p", "%%%0") .. "%f[^%w_]", param.name)
      end
    end
  elseif key == "options" then
    local options = {}
    for option in tostring(value or ""):gmatch("[^,]+") do
      option = option:match("^%s*(.-)%s*$")
      if option ~= "" then
        options[#options + 1] = option
      end
    end
    local before = param.options or {}
    param.options = options
    -- Options renamed one for one carry the conditions that name them (a typo mended must not hide parts).
    if #before == #options then
      local renamed = {}
      for index, old in ipairs(before) do
        if old ~= options[index] then
          renamed[old] = options[index]
        end
      end
      if next(renamed) ~= nil then
        local function rename(conditions)
          for _, condition in ipairs(conditions or {}) do
            if condition.param == id and renamed[condition.value] then
              condition.value = renamed[condition.value]
            end
          end
        end
        for _, bound in pairs(open.bound or {}) do
          rename(bound.when)
        end
        for _, link in ipairs(lab.link_fields_all(player)) do
          rename(link.data.when)
        end
        for _, other in ipairs(lab.params(player)) do
          for _, rule in ipairs(other.rules or {}) do
            rename(rule.when)
            -- (and what a rule of this parameter itself gives)
            if other.id == id and renamed[rule.value] then
              rule.value = renamed[rule.value]
            end
          end
        end
        if renamed[param.default] then
          param.default = renamed[param.default]
        end
        -- (and, once the edit is saved, what placements chose and what designs placing this one hand it: kept with the edit, see
        -- lab.apply_option_renames, as an edit thrown away renames nothing)
        open.option_renames = open.option_renames or {}
        -- (one step for all of this change, from the map as it was: names swapped or shifted - "a, b" to "b, a" - each go where this change
        -- sends them; changed one by one, the second rename caught the first and both ended on one option. A name renamed in an earlier change
        -- of this edit goes on from where that one sent it.)
        local kept = open.option_renames[id] or {}
        local merged = {}
        for first, now in pairs(kept) do
          merged[first] = renamed[now] or now
        end
        for old, new in pairs(renamed) do
          if merged[old] == nil then
            local earlier = false
            for _, now in pairs(kept) do
              if now == old then
                earlier = true
              end
            end
            -- (a name that is itself an earlier rename's result is carried above; only a name the placements may hold is added)
            if not earlier then
              merged[old] = new
            end
          end
        end
        open.option_renames[id] = merged
      end
    end
  elseif key == "default" and param.type == "entity" then
    -- Parts bound to a building parameter are swapped for the new default; with none bound, the parameter takes the kind
    -- and size of the new one.
    local prototype = value and prototypes.entity[value]
    if not prototype or value:sub(1, 3) == "lb-" then
      return false
    end
    if lab.param_uses(player, id) > 0 then
      lab.swap_bound_buildings(player, param, value)
    else
      param.entity_type, param.options = prototype.type, nil
    end
    param.default = value
  elseif key == "default" and param.type == "quality" then
    -- The parts bound to a quality take the new one: a building is put back at it (with what it was set to), a recipe or a filter is set to it.
    if value and lab.param_uses(player, id) > 0 then
      lab.requalify_bound(player, param, value)
    end
    param.default = value
  elseif key == "default" then
    param.default = value
    local sets = lab.param_uses(player, id)
    -- A recipe held by the machines is put on all of them, so what is shown is what the design makes.
    if sets > 0 and param.type == "recipe" and value then
      for _, bound in pairs(open.bound or {}) do
        for _, set in ipairs(bound.sets or {}) do
          if set.param == id and bound.entity.valid and bound.entity.set_recipe then
            pcall(bound.entity.set_recipe, value)
          end
        end
      end
    end
  elseif key == "min" or key == "max" then
    param[key] = tonumber(value)
  elseif key == "integer" then
    param.integer = value and true or nil
  elseif key == "formula" then
    param.formula = (value and value ~= "") and value or nil
  else
    param[key] = value
  end
  if key == "default" or key == "formula" or key == "min" or key == "max" or key == "integer" then
    lab.show_values(player)
  end
  return true
end

-- The recipes a recipe parameter offers are those every machine bound to it can make: worked out again from what is bound
-- now (nothing bound, no limit).
function lab.refresh_categories(player)
  local open = open_of(player)
  if not open then
    return
  end
  for _, param in ipairs(lab.params(player)) do
    if param.type == "recipe" then
      local common
      for _, bound in pairs(open.bound or {}) do
        local uses = false
        for _, set in ipairs(bound.sets or {}) do
          uses = uses or set.param == param.id
        end
        local categories = uses and bound.entity.valid and bound.entity.prototype.crafting_categories
        if categories then
          if not common then
            common = {}
            for category in pairs(categories) do
              common[category] = true
            end
          else
            for category in pairs(common) do
              if not categories[category] then
                common[category] = nil
              end
            end
          end
        end
      end
      if common then
        local list = {}
        for category in pairs(common) do
          list[#list + 1] = category
        end
        table.sort(list)
        param.categories = list
      else
        param.categories = nil
      end
    else
      param.categories = nil
    end
  end
end

-- The parts of an edit bound to a parameter let go of it: its settings and its conditions; a part with none left is bound to nothing.
local function unbind(open, id)
  for key, bound in pairs(open and open.bound or {}) do
    if strip(bound, id) then
      open.bound[key] = nil
    end
  end
end

-- What a new parameter of a kind starts with: a number 1 (whole, at least 1), a switch off, a choice of "a" or "b".
function lab.param_starts(param, kind)
  if kind == "number" then
    param.default, param.min, param.integer = 1, 1, true
  elseif kind == "boolean" then
    param.default = false
  elseif kind == "choice" then
    param.options, param.default = { "a", "b" }, "a"
  end
end

-- Lets go of every part bound to a parameter (the parameter stays).
function lab.release_param(player, id)
  local open = open_of(player)
  unbind(open, id)
  if open then
    lab.refresh_categories(player)
    lab.refresh_markers(player)
  end
end

-- A parameter renamed while its name is being typed: the formulas follow when the typing is done (a word half typed must not
-- be written into them). The old name is kept in the session until then.
function lab.note_rename(player, id, old)
  local open = open_of(player)
  if open and open.meta then
    open.meta.renaming = open.meta.renaming or {}
    if open.meta.renaming[id] == nil then
      open.meta.renaming[id] = old
    end
  end
end

-- Carries every pending rename into the formulas in one pass (so two parameters that swap names do not undo each other).
function lab.apply_renames_to(open)
  local pending = open and open.meta and open.meta.renaming
  if not pending then
    return
  end
  open.meta.renaming = nil
  local map = {}
  for _, param in ipairs(open.meta.params or {}) do
    local old = pending[param.id]
    if old and old ~= param.name then
      map[old] = param.name
    end
  end
  if next(map) == nil then
    return
  end
  for _, param in ipairs(open.meta.params or {}) do
    if param.formula then
      param.formula = param.formula:gsub("%f[%w_][%a_][%w_]*", function(word)
        return map[word]
      end)
    end
  end
end

function lab.apply_renames(player)
  lab.apply_renames_to(open_of(player))
end

-- A parameter of a design inside, made available here: the one of the same name and kind that is already here, or else a new
-- one with the same settings. Returns it.
function lab.forward_param(player, child_param)
  for _, param in ipairs(lab.params(player)) do
    if param.name == child_param.name and param.type == child_param.type
        and (param.type ~= "entity" or not child_param.entity_type or not param.entity_type
          or param.entity_type == child_param.entity_type) then
      return param
    end
  end
  local param = lab.add_param(player, child_param.type, child_param.name)
  for _, key in ipairs({ "default", "min", "max", "integer", "entity_type", "options", "categories" }) do
    param[key] = copy(child_param[key])
  end
  return param
end

-- Takes a parameter out, and every use of it.
function lab.remove_param(player, id)
  local open = open_of(player)
  local list = lab.params(player)
  local param, index = find(list, id)
  if not param then
    return false
  end
  table.remove(list, index)
  unbind(open, id)
  lab.clear_param_links(player, id)
  lab.refresh_markers(player)
  return true
end

-- Takes every use of a parameter out of the designs inside this one (their conditions, loop counts, design choices and
-- the values they take from it), and out of the rules of the other parameters (a rule that was based on it goes).
function lab.clear_param_links(player, id)
  for _, other in ipairs(lab.params(player)) do
    if other.rules then
      local kept = {}
      for _, rule in ipairs(other.rules) do
        local uses = false
        for _, condition in ipairs(rule.when or {}) do
          uses = uses or condition.param == id
        end
        if not uses then
          kept[#kept + 1] = rule
        end
      end
      other.rules = #kept > 0 and kept or nil
    end
  end
  for _, link in ipairs(lab.link_fields_all(player)) do
    local data = link.data
    for child_param, binding in pairs(data.params or {}) do
      if binding.param == id then
        data.params[child_param] = nil
      end
    end
    local kept = {}
    for _, condition in ipairs(data.when or {}) do
      if condition.param ~= id then
        kept[#kept + 1] = condition
      end
    end
    data.when = kept
    if data.design_param == id then
      data.design_param = nil
    end
    if data.count_param == id then
      data.count_param = nil
    end
    -- (A waiting link keeps its count parameter in its loop.)
    if link.loop and link.loop.count_param == id then
      link.loop.count_param = nil
    end
    if data.rows_param == id then
      data.rows_param = nil
    end
    if link.loop and link.loop.grid and link.loop.grid.rows_param == id then
      link.loop.grid.rows_param = nil
    end
  end
end

-- What a building in the world is, as a part's state (see world.capture), or nil.
local function state_of(entity)
  local box = entity.bounding_box
  for _, entry in ipairs(world.capture(entity.surface, entity.force, { { box.left_top.x + 0.01, box.left_top.y + 0.01 },
      { box.right_bottom.x - 0.01, box.right_bottom.y - 0.01 } }, true)) do
    if entry.world == entity then
      return entry.state
    end
  end
  return nil
end

-- Whether a part holds what a binding puts in (`have`: what is at its path now). A slot named by its index ("#n") that is empty holds nothing:
-- right for an ingredient the recipe does not have, and for its amount.
local function holds(set, have, wanted)
  if have == nil then
    -- (a setting the part does not have takes no value, but a request slot or a signal not set yet is made: see params.apply_sets)
    local made = params.slot_path(set.path) or tostring(set.path):match("signal%.name$") ~= nil
    return not made or wanted == "" or type(wanted) ~= "string"
  end
  return have == wanted
end

-- What the edit's parameters are now: the chosen ones' values (their defaults) and what the worked-out ones come to. { [id] = value }.
function lab.current_values(open)
  return params.values({ params = open and open.meta and open.meta.params or {} }, {})
end

-- The editing area shows what the blueprint builds: each part bound to a parameter holds its value now (a recipe, a filter, a request, a number),
-- the worked-out ones' included, as a placement would. (Buildings and qualities are swapped when their parameter changes: see
-- lab.swap_bound_buildings, lab.requalify_bound.) Only the parts of parameters whose value changed since the last time are looked at (each
-- is read from the world, which takes a while in a large blueprint), all of them with `all`, or the one part `only`. Returns how many were changed.
function lab.show_values(player, all, only)
  local open = open_of(player)
  if not (open and open.meta) then
    return 0
  end
  local values = lab.current_values(open)
  local shown = (not all) and open.shown_values or {}
  local moved = {}
  for id, value in pairs(values) do
    if shown[id] ~= value then
      moved[id] = true
    end
  end
  open.shown_values = values
  local changed = 0
  for unit, bound in pairs(open.bound or {}) do
    local entity = bound.entity
    if entity and entity.valid and (only == nil or only == unit) then
      local sets = {}
      for _, set in ipairs(bound.sets or {}) do
        if set.path ~= "name" and set.path ~= "quality" and values[set.param] ~= nil and (moved[set.param] or only ~= nil) then
          sets[#sets + 1] = set
        end
      end
      local state = #sets > 0 and state_of(entity) or nil
      if state then
        local differs = false
        for _, set in ipairs(sets) do
          local have = params.read_set(state, set)
          -- (a machine that has no recipe yet, of a plain blueprint imported with its parameters, gets the one chosen now)
          differs = differs or not holds(set, have, values[set.param])
            or (have == nil and set.path == "settings.recipe" and values[set.param] ~= "")
        end
        if differs then
          state = params.apply_sets(state, sets, values)
          state.position = entity.position
          world.apply_settings(entity.surface, entity.force, nil, nil, state)
          changed = changed + 1
        end
      end
    end
  end
  -- (and the repeats counted by a parameter: as many copies as it comes to now)
  if lab.follow_loop_counts and lab.follow_loop_counts(player, values) > 0 then
    lab.refresh_children(player)
    if lab.children_listener then
      lab.children_listener(player)
    end
  end
  if lab.values_listener then
    lab.values_listener(player)
  end
  return changed
end

-- A part in an editing area was changed by hand (its window closed, settings pasted on it). Where it is bound, what it holds now is the value of
-- its parameter: a recipe set on one machine is the recipe parameter's, and the other parts follow (an ingredient worked out from it, too). A
-- worked-out value cannot be set by hand: the part is given it back, and the player is told. Returns the player editing it, if it is bound.
function lab.part_changed(entity)
  if not (entity and entity.valid and entity.unit_number) then
    return false
  end
  for index, open in pairs(state_root().open or {}) do
    local bound = open.bound and open.bound[entity.unit_number]
    local player = game.get_player(index)
    if bound and player and player.valid and open_of(player) == open and open.meta then
      local list = open.meta.params or {}
      local state = state_of(entity)
      local kept = false
      for _, set in ipairs(state and bound.sets or {}) do
        local param = find(list, set.param)
        if param and set.path ~= "name" and set.path ~= "quality" then
          local have = params.read_set(state, set)
          local now = lab.current_values(open)[param.id]
          if not holds(set, have, now) then
            if params.derived(param) then
              kept = true
            elseif have ~= nil and params.coerce(param, have) == have then
              lab.update_param(player, param.id, "default", have)
            end
          end
        end
      end
      lab.show_values(player)
      -- (the part itself, whatever changed: a worked-out value set by hand is put back)
      lab.show_values(player, false, entity.unit_number)
      if kept then
        player.create_local_flying_text({ text = { "lb.pm-derived-kept" }, position = entity.position })
      end
      open.dirty = true
      return player
    end
  end
  return nil
end

-- The bound parts put in the place of others (`replaced`: { unit = the old one's number, bound, entity = the new one }) are kept by the new
-- one's number.
local function rekey(open, replaced)
  for _, item in ipairs(replaced) do
    open.bound[item.unit] = nil
    item.bound.entity = item.entity
    open.bound[item.entity.unit_number] = item.bound
  end
end

-- Puts the building `target` in the place of `old` (same kind and size, so it fits; an underground or loader keeps its way: in or out). Returns
-- the new building, or nil.
local function replace_building(player, old, target)
  local way
  pcall(function()
    way = old.type == "underground-belt" and old.belt_to_ground_type or ((old.type == "loader" or old.type == "loader-1x1") and old.loader_type) or nil
  end)
  local created = old.surface.create_entity({ name = target, position = old.position, direction = old.direction,
    force = old.force, quality = old.quality, fast_replace = true, player = player, spill = false,
    create_build_effect_smoke = false, type = way })
  if created and old.valid then
    old.destroy()
  end
  return created
end

-- Puts the quality `value` on the parts bound to a quality parameter: at each place it is bound (the building, its recipe, a filter).
function lab.requalify_bound(player, param, value)
  local open = open_of(player)
  local moved = {}
  for unit, bound in pairs(open and open.bound or {}) do
    local paths = {}
    for _, set in ipairs(bound.sets or {}) do
      if set.param == param.id then
        paths[#paths + 1] = set.path
      end
    end
    local entity = bound.entity
    if #paths > 0 and entity and entity.valid then
      local state = state_of(entity)
      local building, settings_changed = false, false
      if state then
        local sets = {}
        for _, path in ipairs(paths) do
          sets[#sets + 1] = { param = param.id, path = path }
          if path == "quality" then
            building = true
          else
            settings_changed = true
          end
        end
        state = params.apply_sets(state, sets, { [param.id] = value })
      end
      if building and entity.quality.name ~= value then
        -- (a building of another quality is another building: put in its place, with its settings after)
        local created = entity.surface.create_entity({ name = entity.name, position = entity.position, direction = entity.direction,
          force = entity.force, quality = value, fast_replace = true, player = player, spill = false, create_build_effect_smoke = false })
        if created then
          if entity.valid then
            entity.destroy()
          end
          moved[#moved + 1] = { unit = unit, bound = bound, entity = created }
          entity = created
          settings_changed = state ~= nil
        end
      end
      if settings_changed and state and entity.valid then
        state.position = entity.position
        world.apply_settings(entity.surface, entity.force, nil, nil, state)
      end
    end
  end
  rekey(open, moved)
  lab.refresh_markers(player)
end

-- Puts another building in the place of each part bound to a building parameter (same kind and size, so it fits).
function lab.swap_bound_buildings(player, param, name)
  local open = open_of(player)
  local swapped = {}
  for unit, bound in pairs(open and open.bound or {}) do
    local follows = false
    -- (an underground, splitter or loader becomes the one of the chosen belt's tier)
    local target = name
    for _, set in ipairs(bound.sets or {}) do
      if set.param == param.id and set.path == "name" then
        follows = true
        if set.map then
          target = set.map[name]
        end
      end
    end
    local old = bound.entity
    if follows and target and old.valid and old.name ~= target then
      local created = replace_building(player, old, target)
      if created then
        swapped[#swapped + 1] = { unit = unit, bound = bound, entity = created }
      end
    end
  end
  rekey(open, swapped)
  lab.refresh_markers(player)
end

-- ---------------------------------------------------------------------------------------------------------------------
-- Binding parts

-- The belt family: a building parameter of belts takes the undergrounds, splitters and loaders along, each as the one of the same tier as the belt
-- chosen (the belt's own underground; the splitter or loader of the same speed). A part of the family keeps, with its binding, which of its kind
-- goes with each belt (`map`, see params.apply_sets), so the design needs no prototypes to be expanded.
local BELT_FAMILY = { ["underground-belt"] = true, splitter = true, ["lane-splitter"] = true, loader = true, ["loader-1x1"] = true }

local function belt_param(param)
  local reference = param.default and prototypes.entity[param.default]
  return param.type == "entity" and (param.entity_type == "transport-belt" or (reference ~= nil and reference.type == "transport-belt"))
end

-- For a part of the family, which part of its kind goes with each belt: { [belt name] = part name }.
local function tier_map(part_name)
  local part = prototypes.entity[part_name]
  local map = {}
  if not (part and BELT_FAMILY[part.type]) then
    return map
  end
  local others = prototypes.get_entity_filtered({ { filter = "type", type = part.type } })
  for belt_name, belt in pairs(prototypes.get_entity_filtered({ { filter = "type", type = "transport-belt" } })) do
    local target
    if part.type == "underground-belt" and belt.related_underground_belt then
      target = belt.related_underground_belt.name
    else
      for other_name, other in pairs(others) do
        if not target and other.belt_speed == belt.belt_speed and other.tile_width == part.tile_width and other.tile_height == part.tile_height then
          target = other_name
        end
      end
      -- (the part's own, when it is of that speed: not another of the same speed)
      if part.belt_speed == belt.belt_speed then
        target = part_name
      end
    end
    if target then
      map[belt_name] = target
    end
  end
  return map
end

-- The belt a part of the family goes with (the one of its tier), for a parameter that gets its first value from it.
local function belt_of(part_name)
  for belt_name, name in pairs(tier_map(part_name)) do
    if name == part_name then
      return belt_name
    end
  end
  return nil
end

-- Every place in a part's state where the parameter's value stands: { path, ... }.
local function matching_paths(element_state, param)
  local found = {}
  local kind = param.type
  if kind == "entity" then
    local prototype = prototypes.entity[element_state.name]
    local reference = param.default and prototypes.entity[param.default]
    if prototype and (param.default == nil or element_state.name == param.default
        or (reference and prototype.type == reference.type and prototype.tile_width == reference.tile_width
          and prototype.tile_height == reference.tile_height)
        or (BELT_FAMILY[prototype.type] and belt_param(param) and tier_map(element_state.name)[param.default] ~= nil)) then
      found[1] = "name"
    end
    return found
  end
  if kind == "recipe" then
    local prototype = prototypes.entity[element_state.name]
    -- Any machine that can make the recipe the parameter starts as takes it (it is put in the machine when bound); with
    -- no recipe yet, the machine's own gives it.
    local categories = prototype and prototype.crafting_categories
    if not categories then
      return found
    end
    local reference = param.default and prototypes.recipe[param.default]
    if reference then
      for _, category in ipairs(reference.categories or {}) do
        if categories[category] then
          found[1] = "settings.recipe"
        end
      end
    elseif element_state.settings and element_state.settings.recipe ~= nil then
      found[1] = "settings.recipe"
    end
    return found
  end
  if kind == "quality" then
    -- What a quality parameter sets (param.target): the building's own quality, the quality of the recipe it makes, or the qualities its filters
    -- name; all three when none is chosen. A building of normal quality has none written down: it counts as normal (an inserter could not be
    -- bound before, as the machines of better quality could).
    -- Any quality is taken, as a building parameter takes any building of its kind: binding then puts the parameter's quality on it (see
    -- lab.bind_area). (Only those of the parameter's quality were taken before: a parameter that got its value from a part of better quality
    -- then passed over every part of normal quality without a word.)
    local target = param.target
    if target == nil or target == "building" then
      found[#found + 1] = "quality"
    end
    local settings = element_state.settings
    if (target == nil or target == "recipe") and settings and settings.recipe ~= nil then
      found[#found + 1] = "settings.recipe_quality"
    end
    if target == "building" or target == "recipe" then
      table.sort(found)
      return found
    end
  end
  local keys = LEAF_KEYS[kind]
  if not keys then
    return found
  end
  local function fits(value, holder)
    if kind == "signal" then
      return true
    elseif kind == "item" then
      return prototypes.item[value] ~= nil and (holder.type == nil or holder.type == "item")
    elseif kind == "fluid" then
      return prototypes.fluid[value] ~= nil and (holder.type == nil or holder.type == "fluid")
    end
    return true
  end
  local function walk(value, path)
    if type(value) ~= "table" then
      return
    end
    for key, item in pairs(value) do
      local sub = path .. "." .. tostring(key)
      if type(item) == "table" then
        walk(item, sub)
      elseif kind == "signal" and key == "name" and type(item) == "string" and sub:find("control_behavior", 1, true) then
        -- (a signal parameter takes a signal of any kind: the one it starts as, or any)
        local signal = (value.type or "item") .. "/" .. item
        if param.default == nil or signal == param.default then
          found[#found + 1] = sub
        end
      elseif kind ~= "signal" and keys[key] and (param.default == nil or item == param.default)
          and (type(item) == (kind == "number" and "number" or "string")) and fits(item, value) then
        found[#found + 1] = sub
      end
    end
  end
  walk(element_state.settings or {}, "settings")
  -- (a slot by its own number, not by where it is in the list: see params.stable_path)
  for index, path in ipairs(found) do
    found[index] = params.stable_path(element_state, path)
  end
  table.sort(found)
  return found
end

local function bound_entry(open, entity)
  open.bound = open.bound or {}
  local entry = open.bound[entity.unit_number]
  if not entry then
    entry = { entity = entity, sets = {}, when = {} }
    open.bound[entity.unit_number] = entry
  end
  return entry
end

-- Arms the binding tool for a parameter and puts it in the player's hand. `condition` is the condition a yes/no or choice
-- parameter puts on the parts: { op, value }.
function lab.arm_binding(player, id, condition)
  local open = open_of(player)
  local param = open and find(lab.params(player), id)
  if not param then
    return false
  end
  storage.lb.binding = storage.lb.binding or {}
  storage.lb.binding[player.index] = { param = id, condition = condition, tick = game.tick }
  if player.valid then
    lab.hold_tool(player, BIND_TOOL)
  end
  return true
end

function lab.armed_binding(player)
  return storage.lb.binding and storage.lb.binding[player.index]
end

-- Binds (or, with `release`, unbinds) the parts in an area to the armed parameter. Returns how many parts were bound or
-- released, and how many had nothing the parameter could be put in.
function lab.bind_area(player, area, release)
  local open = open_of(player)
  local armed = lab.armed_binding(player)
  local param = open and armed and find(lab.params(player), armed.param)
  if not param then
    return 0, 0, {}
  end
  local done, skipped, chests = 0, 0, {}
  for _, entry in ipairs(world.capture(surface(), player.force, area, true)) do
    local entity = entry.world
    if entity and entity.valid and entity.type ~= "entity-ghost" and not lab.is_child_part(open, entity)
        and not shared.TEST_SET[entry.state.name] then
      local bound = open.bound and open.bound[entity.unit_number]
      if release then
        if bound then
          if strip(bound, param.id) then
            open.bound[entity.unit_number] = nil
          end
          done = done + 1
        end
      elseif param.type == "boolean" or param.type == "choice" then
        local condition = armed.condition or {}
        local entry_bound = bound_entry(open, entity)
        local kept = {}
        for _, existing in ipairs(entry_bound.when) do
          if existing.param ~= param.id then
            kept[#kept + 1] = existing
          end
        end
        kept[#kept + 1] = { param = param.id, op = condition.op or (param.type == "boolean" and "truthy" or "=="),
          value = condition.value }
        entry_bound.when = kept
        done = done + 1
      elseif param.type == "design" then
        skipped = skipped + 1
      else
        local paths = matching_paths(entry.state, param)
        -- (a parameter that gets its first value from an underground or a splitter is a belt parameter: it takes the belt of that tier)
        local family = prototypes.entity[entry.state.name]
        if param.default == nil and #paths > 0 and param.type == "entity" and family and BELT_FAMILY[family.type] and belt_of(entry.state.name) then
          param.default, param.entity_type = belt_of(entry.state.name), "transport-belt"
        end
        if param.default == nil and #paths > 0 then
          -- (a part of normal quality has none written down: the parameter starts as normal, not as nothing)
          param.default = params.read_set(entry.state, { path = paths[1], kind = param.type }) or (param.type == "quality" and "normal" or nil)
          -- A building parameter swaps buildings of this kind and size only.
          if param.type == "entity" and prototypes.entity[param.default] then
            param.entity_type = prototypes.entity[param.default].type
          end
        end
        -- A machine with another recipe than the parameter's gets the parameter's, so what is shown is what is made.
        if #paths > 0 and param.type == "recipe" and param.default then
          pcall(entity.set_recipe, param.default)
          local now = entity.get_recipe and entity.get_recipe()
          if not (now and now.name == param.default) then
            paths = {}
          end
        end
        -- A building other than the parameter's (of the same kind and size) becomes the parameter's: what is saved holds the parameter's value,
        -- and a part that does not is taken for one changed by hand and let go of on Save (see lab.collect_bindings).
        if #paths > 0 and param.type == "entity" and param.default then
          local target = family and BELT_FAMILY[family.type] and belt_param(param) and tier_map(entry.state.name)[param.default] or param.default
          if entity.name ~= target then
            local unit = entity.unit_number
            local created = replace_building(player, entity, target)
            if created then
              -- (what it was bound to before goes with it)
              if bound then
                open.bound[unit] = nil
                bound.entity = created
                open.bound[created.unit_number] = bound
              end
              entity = created
            else
              paths = {}
            end
          end
        end
        if #paths == 0 and param.type == "recipe" and lab.is_requester(entity) then
          -- (a requester chest makes no recipe: it can ask for its ingredients, through parameters of their own, which the player is offered; see
          -- lab.add_ingredient_params)
          chests[#chests + 1] = entity.unit_number
        elseif #paths == 0 then
          skipped = skipped + 1
        else
          local entry_bound = bound_entry(open, entity)
          for _, path in ipairs(paths) do
            local present = false
            for _, set in ipairs(entry_bound.sets) do
              present = present or (set.path == path and set.param == param.id)
            end
            if not present then
              local set = { path = path, param = param.id, kind = param.type }
              -- (an underground, splitter or loader bound to a belt parameter: which of its kind goes with each belt)
              if path == "name" and family and BELT_FAMILY[family.type] and belt_param(param) then
                set.map = tier_map(entry.state.name)
              end
              entry_bound.sets[#entry_bound.sets + 1] = set
            end
          end
          done = done + 1
        end
      end
    end
  end
  -- The parts bound to a quality take the parameter's: what is saved holds its value, as for a building or a recipe.
  if param.type == "quality" and param.default and done > 0 and not release then
    lab.requalify_bound(player, param, param.default)
  end
  lab.refresh_categories(player)
  lab.refresh_markers(player)
  -- (a part just bound to a worked-out parameter holds what it comes to)
  if done > 0 and not release then
    lab.show_values(player, true)
  end
  lab.highlight_param(player, param.id)
  return done, skipped, chests
end

-- A requester or buffer chest: what a recipe parameter offers ingredient parameters for (see lab.add_ingredient_params).
function lab.is_requester(entity)
  return entity ~= nil and entity.valid and entity.type == "logistic-container"
    and (entity.prototype.logistic_mode == "requester" or entity.prototype.logistic_mode == "buffer")
end

-- How many request slots a requester chest of a mall gets for a recipe parameter: enough for most recipes; one with more ingredients gets more.
local INGREDIENT_SLOTS = 4

-- The request slots of requester chests (`units`) asking for what a recipe parameter's recipe needs, as the game's own parameters do it: for
-- each slot an item parameter "item ingredient n of the recipe" and a number parameter for how many (ingredient_amount(recipe, item) * 5), both
-- in the list where the player sees and changes them. Parameters made before for the same recipe parameter are used again (a second chest asks
-- for the same). A slot whose ingredient the recipe does not have stays empty. Returns how many slots each chest got.
function lab.add_ingredient_params(player, id, units)
  local open = open_of(player)
  local list = lab.params(player)
  local recipe_param = open and find(list, id)
  if not (recipe_param and recipe_param.type == "recipe") then
    return 0
  end
  local slots = INGREDIENT_SLOTS
  local recipe = type(recipe_param.default) == "string" and prototypes.recipe[recipe_param.default]
  if recipe then
    local items = 0
    for _, ingredient in ipairs(recipe.ingredients) do
      items = items + (ingredient.type == "item" and 1 or 0)
    end
    slots = math.max(slots, items)
  end
  local base = recipe_param.name or recipe_param.id
  local pairs_made = {}
  for number = 1, slots do
    local item_formula = "item_ingredient(" .. base .. ", " .. number .. ")"
    local item
    -- (one made before, by what it is or by its name: its formula may have been changed since)
    for _, param in ipairs(list) do
      if param.type == "item" and param.formula == item_formula then
        item = item or param
      end
    end
    for _, param in ipairs(item and {} or list) do
      if param.type == "item" and param.name == base .. "_item" .. number then
        item = item or param
      end
    end
    if not item then
      item = lab.add_param(player, "item", base .. "_item" .. number)
      item.formula = item_formula
    end
    local amount_call = "ingredient_amount(" .. base .. ", " .. item.name .. ")"
    local count
    for _, param in ipairs(list) do
      if param.type == "number" and type(param.formula) == "string" and param.formula:find(amount_call, 1, true) then
        count = count or param
      end
    end
    for _, param in ipairs(count and {} or list) do
      if param.type == "number" and param.name == base .. "_count" .. number then
        count = count or param
      end
    end
    if not count then
      count = lab.add_param(player, "number", base .. "_count" .. number)
      count.formula, count.min = amount_call .. " * 5", 0
    end
    pairs_made[number] = { item = item, count = count }
  end
  -- (the chests by their numbers: those of the editing area)
  local wanted_units = {}
  for _, unit in ipairs(units or {}) do
    wanted_units[unit] = true
  end
  local chests = {}
  for _, entity in ipairs(surface().find_entities_filtered({ type = "logistic-container" })) do
    if wanted_units[entity.unit_number] then
      chests[#chests + 1] = entity
    end
  end
  for _, entity in ipairs(chests) do
    if lab.is_requester(entity) then
      local entry_bound = bound_entry(open, entity)
      -- (bindings of the first section's slots by where they stood in the list give way: the slots are the ingredients' now)
      local kept = {}
      for _, set in ipairs(entry_bound.sets) do
        if not tostring(set.path):find("^settings%.request_filters%.sections%.1%.filters%.") then
          kept[#kept + 1] = set
        end
      end
      entry_bound.sets = kept
      for number, made in ipairs(pairs_made) do
        local slot = "settings.request_filters.sections.#1.filters.#" .. number
        for _, wanted in ipairs({ { path = slot .. ".name", param = made.item.id }, { path = slot .. ".count", param = made.count.id } }) do
          local present = false
          for index, set in ipairs(entry_bound.sets) do
            if set.path == wanted.path then
              -- (the slot was bound to something else: it is the ingredient's now)
              entry_bound.sets[index] = wanted
              present = true
            end
          end
          if not present then
            entry_bound.sets[#entry_bound.sets + 1] = wanted
          end
        end
      end
    end
  end
  open.dirty = true
  lab.refresh_categories(player)
  lab.refresh_markers(player)
  lab.show_values(player, true)
  return slots
end

-- ---------------------------------------------------------------------------------------------------------------------
-- The settings of one part and what each is bound to (the panel beside a part's own window in the editor, see gui.open_part_params)

-- What a setting is, in a few words: "Recipe", "Request slot 2: item", "Condition 1: left signal", "Signal 3: amount" (from a path of an element
-- state, see params.read_path).
local LABEL_WORDS = { first_signal = "lb.ps-w-left", second_signal = "lb.ps-w-right", constant = "lb.ps-w-number",
  first_constant = "lb.ps-w-left-number", second_constant = "lb.ps-w-right-number", output_signal = "lb.ps-w-output-signal",
  signal = "lb.ps-w-signal", count = "lb.ps-w-amount", circuit_condition = "lb.ps-w-circuit", logistic_condition = "lb.ps-w-logistic",
  stack_control_input_signal = "lb.ps-w-stack-signal", recipe = "lb.ps-recipe" }
local LABEL_LISTS = { conditions = "lb.ps-w-condition", outputs = "lb.ps-w-output", else_outputs = "lb.ps-w-else-output", sections = "lb.ps-w-section" }
function lab.setting_label(path)
  path = tostring(path)
  local section, slot, leaf = path:match("^settings%.request_filters%.sections%.#?(%d+)%.filters%.#?(%d+)%.(%w+)$")
  local what = leaf == "name" and { "lb.ps-item" } or { "lb.ps-amount" }
  if slot then
    if section == "1" then
      return { "lb.ps-request-slot", slot, what }
    end
    return { "lb.ps-section-slot", section, slot, what }
  end
  local segments = {}
  for segment in path:gmatch("[^%.]+") do
    segments[#segments + 1] = segment
  end
  local circuit = path:find("control_behavior", 1, true) ~= nil
  local words = {}
  local index = 1
  while index <= #segments do
    local segment = segments[index]
    local number = segments[index + 1] and tonumber((segments[index + 1]:gsub("^#", "")))
    if segment == "filters" and number then
      words[#words + 1] = { circuit and "lb.ps-w-slot" or "lb.ps-w-filter", number }
      index = index + 2
    elseif LABEL_LISTS[segment] and number then
      -- (the first section of a combinator is the only one, mostly: not named)
      if not (segment == "sections" and number == 1) then
        words[#words + 1] = { LABEL_LISTS[segment], number }
      end
      index = index + 2
    else
      if LABEL_WORDS[segment] then
        words[#words + 1] = { LABEL_WORDS[segment] }
      end
      index = index + 1
    end
  end
  if #words == 0 then
    return { "", (path:gsub("^settings%.", ""):gsub("[%._]", " ")) }
  end
  local label = { "", words[1] }
  for position = 2, #words do
    label[#label + 1] = position == 2 and ": " or " "
    label[#label + 1] = words[position]
  end
  return label
end

-- The kind of parameter a setting takes: "recipe", "item", "fluid" or "number".
local function setting_kind(path, holder)
  if path == "settings.recipe" or (holder and holder.type == "recipe") then
    return "recipe"
  end
  local last = tostring(path):match("([^%.]+)$")
  if last == "name" then
    return (holder and holder.type == "fluid") and "fluid" or "item"
  end
  return "number"
end

-- The settings of a part that a parameter can set, in order: its recipe, its request slots (as many as it has, four at least, an empty one too:
-- see params.slot_path), its filters and numbers, and whatever is bound already. Each { path, kind, label, value (what it holds now), param (the
-- id of the parameter it is bound to, or nil) }.
function lab.part_settings(player, entity)
  local open = open_of(player)
  if not (open and entity and entity.valid and entity.unit_number) then
    return {}
  end
  local state = state_of(entity) or { settings = {} }
  local bound = open.bound and open.bound[entity.unit_number]
  local bound_to = {}
  for _, set in ipairs(bound and bound.sets or {}) do
    -- (a slot bound by where it was in the list is bound by its own number from now on: see params.stable_path)
    set.path = params.stable_path(state, set.path)
    bound_to[set.path] = set
  end
  local rows, seen = {}, {}
  -- (`signal`: a signal of a circuit setting, which a signal parameter can set too, of any kind)
  local function add(path, kind, signal)
    if seen[path] then
      return
    end
    seen[path] = true
    local set = bound_to[path]
    local read_kind = set and set.kind or kind
    rows[#rows + 1] = { path = path, kind = kind, signal = signal, label = lab.setting_label(path), param = set and set.param,
      value = params.read_set(state, { path = path, kind = read_kind }), read_kind = read_kind }
  end
  if entity.type == "assembling-machine" then
    add("settings.recipe", "recipe")
  end
  if lab.is_requester(entity) then
    -- (the first section's slots by their index: what a mall chest asks for)
    local last = 0
    local sections = state.settings and state.settings.request_filters and state.settings.request_filters.sections or {}
    for _, section in ipairs(sections) do
      if (section.index or 1) == 1 then
        for _, filter in ipairs(section.filters or {}) do
          last = math.max(last, filter.index or 0)
        end
      end
    end
    for path in pairs(bound_to) do
      local slot = tostring(path):match("^settings%.request_filters%.sections%.#1%.filters%.#(%d+)%.")
      last = math.max(last, tonumber(slot) or 0)
    end
    -- (four at least, and always one more after the last one used or bound, to add one)
    local highest = math.max(4, last + 1)
    for slot = 1, highest do
      local base = "settings.request_filters.sections.#1.filters.#" .. slot
      add(base .. ".name", "item")
      add(base .. ".count", "number")
    end
  end
  -- (the other settings that hold an item, a fluid or a number: filters, a combinator's constants)
  local function walk(value, path)
    if type(value) ~= "table" then
      return
    end
    local keys = {}
    for key in pairs(value) do
      keys[#keys + 1] = key
    end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    for _, key in ipairs(keys) do
      local item = value[key]
      local sub = params.stable_path(state, path .. "." .. tostring(key))
      if type(item) == "table" then
        if not (lab.is_requester(entity) and sub == "settings.request_filters") then
          walk(item, sub)
        end
      elseif key == "name" and type(item) == "string" then
        -- (a signal or filter by its type: an item (none written), a fluid, a recipe; any of them, and a virtual signal, by a signal parameter)
        local circuit = sub:find("control_behavior", 1, true) ~= nil
        local kind = (value.type == nil or value.type == "item") and prototypes.item[item] and "item"
          or (value.type == nil or value.type == "fluid") and prototypes.fluid[item] and "fluid"
          or value.type == "recipe" and prototypes.recipe[item] and "recipe" or (circuit and "signal") or nil
        if kind then
          add(sub, kind, circuit)
        end
      elseif LEAF_KEYS.number[key] and type(item) == "number" then
        add(sub, "number")
      end
    end
    -- What is not written down because it is empty or 0: a condition's signals and constant, a signal's amount. (A parameter can set them.)
    if path:find("control_behavior", 1, true) then
      if value.comparator ~= nil then
        if value.first_signal == nil then
          add(path .. ".first_signal.name", "item", true)
        end
        if value.second_signal == nil and value.constant == nil then
          add(path .. ".constant", "number")
        end
      end
      if value.operation ~= nil then
        if value.first_signal == nil and value.first_constant == nil then
          add(path .. ".first_constant", "number")
        end
        if value.second_signal == nil and value.second_constant == nil then
          add(path .. ".second_constant", "number")
        end
      end
      if value.name ~= nil and value.count == nil and (value.comparator ~= nil or value.quality ~= nil) and path:find("filters", 1, true) then
        add(path .. ".count", "number")
      end
    end
  end
  walk(state.settings or {}, "settings")
  for _, set in ipairs(bound and bound.sets or {}) do
    if set.path ~= "name" and set.path ~= "quality" then
      local kind = set.kind == "signal" and "signal" or setting_kind(set.path)
      add(set.path, kind, set.path:match("signal%.name$") ~= nil or set.kind == "signal")
    end
  end
  return rows
end

-- Binds one setting of a part to a parameter, or lets it go (`id` nil). A parameter with no value yet takes the one the part holds. The part
-- then holds the parameter's value (a worked-out one's result). Returns true when it changed.
function lab.set_part_binding(player, entity, path, id)
  local open = open_of(player)
  if not (open and entity and entity.valid and entity.unit_number) then
    return false
  end
  local param = id and find(lab.params(player), id)
  if id and not param then
    return false
  end
  local entry = bound_entry(open, entity)
  local kept = {}
  for _, set in ipairs(entry.sets) do
    if set.path ~= path then
      kept[#kept + 1] = set
    end
  end
  entry.sets = kept
  if param then
    -- (with its kind: a signal not set yet is made of it, see params.apply_sets)
    entry.sets[#entry.sets + 1] = { path = path, param = param.id, kind = param.type }
    if param.default == nil and not params.derived(param) then
      local state = state_of(entity)
      local have = state and params.read_set(state, { path = path, kind = param.type })
      if have ~= nil and have ~= "" then
        param.default = have
      end
    end
  end
  if #entry.sets == 0 and #(entry.when or {}) == 0 then
    open.bound[entity.unit_number] = nil
  end
  open.dirty = true
  lab.refresh_categories(player)
  lab.refresh_markers(player)
  if param then
    lab.show_values(player, false, entity.unit_number)
  end
  return true
end

-- Which settings of which parts a parameter sets, for its "Used by": { { name = the part's name, label = the setting, count } }, the same
-- setting of the same kind of part counted together.
function lab.param_settings(player, id)
  local open = open_of(player)
  local found, by_key = {}, {}
  for _, bound in pairs(open and open.bound or {}) do
    local entity = bound.entity
    if entity and entity.valid then
      local name = entity.type == "entity-ghost" and entity.ghost_name or entity.name
      for _, set in ipairs(bound.sets or {}) do
        if set.param == id then
          local key = name .. "|" .. set.path
          if by_key[key] then
            by_key[key].count = by_key[key].count + 1
          else
            by_key[key] = { name = name, path = set.path, count = 1 }
            found[#found + 1] = by_key[key]
          end
        end
      end
    end
  end
  table.sort(found, function(a, b)
    if a.name ~= b.name then return a.name < b.name end
    return a.path < b.path
  end)
  for _, entry in ipairs(found) do
    entry.label = (entry.path == "name") and { "lb.ps-building" } or (entry.path == "quality") and { "lb.ps-quality" }
      or lab.setting_label(entry.path)
  end
  return found
end

-- What a part holds, as text (to see whether it changed while its window is open, see gui.watch_part).
function lab.part_state_text(entity)
  local state = state_of(entity)
  return state and helpers.table_to_json(state.settings or {}) or ""
end

-- What the edit's parameters are now (see lab.current_values), for the player editing.
function lab.values_now(player)
  return lab.current_values(open_of(player))
end

-- ---------------------------------------------------------------------------------------------------------------------
-- Markers on the bound parts

-- The names of a part's parameters in a few words, for its label: a run of numbered ones as one (recipe_item1-4), and past three the rest
-- counted ("+5"). (Eight parameters of a mall chest made a label across the whole editing area.)
function lab.short_names(names)
  local groups, order = {}, {}
  for _, name in ipairs(names) do
    local stem, number = tostring(name):match("^(.-)(%d+)$")
    number = tonumber(number)
    local key = (stem and stem ~= "" and number) and ("#" .. stem) or ("=" .. name)
    if not groups[key] then
      groups[key] = { stem = stem, name = name, numbers = {} }
      order[#order + 1] = groups[key]
    end
    if number then
      table.insert(groups[key].numbers, number)
    end
  end
  local parts = {}
  for _, group in ipairs(order) do
    local numbers = group.numbers
    table.sort(numbers)
    if #numbers > 1 and numbers[#numbers] - numbers[1] == #numbers - 1 then
      parts[#parts + 1] = group.stem .. numbers[1] .. "-" .. numbers[#numbers]
    elseif #numbers > 1 then
      parts[#parts + 1] = group.stem .. table.concat(numbers, ",")
    else
      parts[#parts + 1] = group.name
    end
  end
  if #parts > 3 then
    parts = { parts[1], parts[2], "+" .. (#parts - 2) }
  end
  return table.concat(parts, ", ")
end

local function names_of(open, bound)
  local list = {}
  local names = {}
  for _, param in ipairs(open.meta.params or {}) do
    names[param.id] = param.name
  end
  for _, set in ipairs(bound.sets or {}) do
    local name = names[set.param]
    if name and not list[name] then
      list[name] = true
      list[#list + 1] = name
    end
  end
  for _, condition in ipairs(bound.when or {}) do
    local name = names[condition.param]
    if name then
      list[#list + 1] = "?" .. name
    end
  end
  return list
end

-- A frame around each part bound to a parameter, for as long as the parameter is being looked at.
function lab.clear_highlights(player)
  local open = open_of(player)
  lab.destroy_all(open and open.highlights)
  if open then
    open.highlights = {}
  end
end

function lab.highlight_param(player, id)
  lab.clear_highlights(player)
  local open = open_of(player)
  if not open then
    return 0
  end
  local count = 0
  for _, bound in pairs(open.bound or {}) do
    local entity = bound.entity
    if follows(bound, id) and entity.valid then
      local box, position = entity.selection_box, entity.position
      open.highlights[#open.highlights + 1] = rendering.draw_rectangle({
        color = { r = 1, g = 0.85, b = 0.1 }, width = 3, filled = false, surface = entity.surface, forces = { shared.EDITOR_FORCE },
        left_top = { entity = entity, offset = { box.left_top.x - position.x, box.left_top.y - position.y } },
        right_bottom = { entity = entity, offset = { box.right_bottom.x - position.x, box.right_bottom.y - position.y } },
      })
      count = count + 1
    end
  end
  return count
end

-- Colours of the parameters' markers, one for each set of parameters a part follows (the first set gets the first colour...).
local MARKER_COLORS = {
  { r = 0.30, g = 0.75, b = 1.00 }, { r = 1.00, g = 0.62, b = 0.20 }, { r = 0.45, g = 0.90, b = 0.35 }, { r = 0.95, g = 0.40, b = 0.85 },
  { r = 1.00, g = 0.90, b = 0.25 }, { r = 0.60, g = 0.55, b = 1.00 }, { r = 0.25, g = 0.90, b = 0.80 }, { r = 1.00, g = 0.40, b = 0.40 },
}
local MARKER_FILL = 0.38

-- The parts bound to parameters are tinted, a colour for each set of parameters they follow, and parts of one set that touch form a group named
-- once, above it: a column of belts bound to one parameter has one name, not one on each belt.
function lab.refresh_markers(player)
  local open = open_of(player)
  if not open then
    return
  end
  lab.destroy_all(open.markers)
  open.markers = {}
  -- The parts by what they follow, the sets in the order of the parameters.
  local sets, set_order = {}, {}
  local order_of = {}
  for index, param in ipairs(open.meta.params or {}) do
    order_of[param.name] = index
  end
  local entries = {}
  for key, bound in pairs(open.bound or {}) do
    if not bound.entity.valid then
      open.bound[key] = nil
    else
      local names = names_of(open, bound)
      if #names > 0 then
        local text = lab.short_names(names)
        if not sets[text] then
          local first = order_of[(names[1]:gsub("^%?", ""))] or 999
          sets[text] = { text = text, first = first }
          set_order[#set_order + 1] = sets[text]
        end
        entries[#entries + 1] = { entity = bound.entity, set = sets[text] }
      end
    end
  end
  table.sort(set_order, function(a, b)
    if a.first ~= b.first then
      return a.first < b.first
    end
    return a.text < b.text
  end)
  for index, set in ipairs(set_order) do
    set.color = MARKER_COLORS[(index - 1) % #MARKER_COLORS + 1]
  end
  table.sort(entries, function(a, b)
    return a.entity.unit_number < b.entity.unit_number
  end)
  -- Groups: parts of one set whose tiles touch (side by side, not corner to corner).
  local parent = {}
  local function find(index)
    while parent[index] ~= index do
      parent[index] = parent[parent[index]]
      index = parent[index]
    end
    return index
  end
  local at = {} -- "x,y" -> entry index
  for index, entry in ipairs(entries) do
    parent[index] = index
    local box = entry.entity.bounding_box
    entry.box = box
    entry.tiles = {}
    for x = math.floor(box.left_top.x + 0.01), math.ceil(box.right_bottom.x - 0.01) - 1 do
      for y = math.floor(box.left_top.y + 0.01), math.ceil(box.right_bottom.y - 0.01) - 1 do
        entry.tiles[#entry.tiles + 1] = { x, y }
        at[x .. "," .. y] = index
      end
    end
  end
  for index, entry in ipairs(entries) do
    for _, tile in ipairs(entry.tiles) do
      for _, step in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
        local other = at[(tile[1] + step[1]) .. "," .. (tile[2] + step[2])]
        if other and entries[other].set == entry.set then
          parent[find(other)] = find(index)
        end
      end
    end
  end
  local groups, group_order = {}, {}
  for index, entry in ipairs(entries) do
    local color, entity = entry.set.color, entry.entity
    local position, box = entity.position, entity.selection_box
    open.markers[#open.markers + 1] = rendering.draw_rectangle({
      color = { r = color.r * MARKER_FILL, g = color.g * MARKER_FILL, b = color.b * MARKER_FILL, a = MARKER_FILL }, filled = true,
      surface = entity.surface, forces = { shared.EDITOR_FORCE },
      left_top = { entity = entity, offset = { box.left_top.x - position.x, box.left_top.y - position.y } },
      right_bottom = { entity = entity, offset = { box.right_bottom.x - position.x, box.right_bottom.y - position.y } },
    })
    local root = find(index)
    local group = groups[root]
    if not group then
      group = { entry = entry, left = math.huge, right = -math.huge, top = math.huge }
      groups[root] = group
      group_order[#group_order + 1] = group
    end
    group.left = math.min(group.left, entry.box.left_top.x)
    group.right = math.max(group.right, entry.box.right_bottom.x)
    -- (the name goes over the topmost part, so it stays on a part of the group and goes with it)
    if entry.box.left_top.y < group.top then
      group.top = entry.box.left_top.y
      group.entry = entry
    end
  end
  for _, group in ipairs(group_order) do
    local entity, color = group.entry.entity, group.entry.set.color
    local x = (group.left + group.right) / 2
    open.markers[#open.markers + 1] = rendering.draw_text({
      text = group.entry.set.text, surface = entity.surface,
      target = { entity = entity, offset = { x - entity.position.x, group.top - 0.75 - entity.position.y } },
      color = color, scale = 1, alignment = "center", vertical_alignment = "middle", forces = { shared.EDITOR_FORCE },
    })
  end
end

-- What the markers show, for the tests: the names drawn and the tinted parts.
function lab.marker_summary(player)
  local open = open_of(player)
  local texts, tinted = {}, 0
  for _, object in ipairs(open and open.markers or {}) do
    if object.valid then
      if object.type == "text" then
        texts[#texts + 1] = object.text
      elseif object.type == "rectangle" then
        tinted = tinted + 1
      end
    end
  end
  table.sort(texts)
  return { texts = texts, tinted = tinted }
end

-- ---------------------------------------------------------------------------------------------------------------------
-- Opening and saving

-- Binds the parts that came back from the design (by element id) to what the design says about them.
function lab.restore_bindings(open, restored, definition)
  open.bound = {}
  for _, part in ipairs(restored) do
    local saved = definition.bindings and definition.bindings[part.element]
    if saved and part.entity and part.entity.valid and part.entity.unit_number then
      open.bound[part.entity.unit_number] = { entity = part.entity, sets = copy(saved.sets or {}), when = copy(saved.when or {}) }
    end
  end
end

-- ---------------------------------------------------------------------------------------------------------------------
-- Taking things back (the undo bar, the game's Ctrl+Z)

-- Where a bound part stands and what kind of building it is: kept with its binding, as the place of a building that is gone cannot be read any more.
local function note_spot(bound, entity)
  local position = entity.position
  bound.spot = { x = position.x, y = position.y, type = entity.type }
end

-- A building is about to be put in the editing area (by hand, from a blueprint, or by the upgrade planner, see control.lua): every bound part
-- that stands is noted as standing now. One of them that is gone when the new building is there was replaced by it in this very tick (a
-- fast-replace, an upgrade), not mined some time before.
function lab.note_bound_standing()
  local tick, noted = game.tick, {}
  for _, open in pairs(state_root().open or {}) do
    if not noted[open] then
      noted[open] = true
      for _, bound in pairs(open.bound or {}) do
        if bound.entity.valid then
          note_spot(bound, bound.entity)
          bound.spot.standing = tick
        end
      end
    end
  end
end

-- Whether what a part was bound to (`set`) still applies to the building that took its place: its own quality always does; a building
-- parameter if the new building is of the parameter's kind (an underground or splitter of a belt parameter: of the kind it was); a setting
-- (a recipe, a filter, a signal) if the new building holds one at that place, which a fast-replace carries over where the building can take it.
local function set_fits(open, set, entity, spot, state)
  if set.path == "quality" then
    return true
  end
  if set.path == "name" then
    local param = find(open.meta and open.meta.params or {}, set.param)
    local kind = (not set.map) and param and param.entity_type or spot.type
    return entity.type == kind
  end
  -- (a request slot by its index goes with any requester chest: an empty one is made when it gets something)
  return state ~= nil and (params.read_set(state, set) ~= nil or (params.slot_path(set.path) and lab.is_requester(entity)))
end

-- A building was built in the editing area where a bound part stood that was replaced by it in the same tick (a fast-replace of an
-- assembling machine 2 by a 3, the upgrade planner, a blueprint pasted over it): the new building is a new entity, and the bindings were kept by
-- the old one's number, so they were lost without a word and the placements went on making the old recipe. They go over to the new building
-- where they still apply; those that do not are let go of, said at once and counted as let go when the blueprint is saved. Returns the players
-- to tell, with how many were let go: { { player_index, count } }.
function lab.carry_bindings(entity)
  local told = {}
  if not (entity and entity.valid and entity.unit_number and entity.type ~= "entity-ghost" and entity.surface.name == lab.surface_name()) then
    return told
  end
  local tick, position, seen = game.tick, entity.position, {}
  for index, open in pairs(state_root().open or {}) do
    if not seen[open] then
      seen[open] = true
      local carried, dropped = false, 0
      if open.bound and not open.bound[entity.unit_number] then
        for key, bound in pairs(open.bound) do
          local spot = bound.spot
          if not bound.entity.valid and spot and (spot.gone == tick or spot.standing == tick)
              and math.abs(spot.x - position.x) < 0.3 and math.abs(spot.y - position.y) < 0.3 then
            open.bound[key] = nil
            local state = state_of(entity)
            local sets = {}
            for _, set in ipairs(bound.sets or {}) do
              if set_fits(open, set, entity, spot, state) then
                sets[#sets + 1] = set
              else
                dropped = dropped + 1
              end
            end
            bound.sets = sets
            if #sets > 0 or #(bound.when or {}) > 0 then
              bound.entity = entity
              note_spot(bound, entity)
              open.bound[entity.unit_number] = bound
            end
            carried = true
            break
          end
        end
      end
      if carried then
        open.dirty = true
        -- (counted with those a save lets go of, see lab.collect_bindings)
        open.replace_released = (open.replace_released or 0) + dropped
        local player = game.get_player(index)
        if player and player.valid then
          lab.refresh_categories(player)
          lab.refresh_markers(player)
        end
        if dropped > 0 then
          for other, other_open in pairs(state_root().open) do
            if other_open == open then
              told[#told + 1] = { other, dropped }
            end
          end
        end
      end
    end
  end
  return told
end

-- A part bound to parameters is removed: what it was bound to is remembered with its place, so that the game's undo, which builds the part again
-- as a new building, binds it again (see lab.rebind_after_undo).
function lab.note_removed_binding(entity)
  if not (entity and entity.valid and entity.unit_number and entity.surface.name == lab.surface_name()) then
    return
  end
  local noted = {}
  for _, open in pairs(state_root().open or {}) do
    local bound = not noted[open] and open.bound and open.bound[entity.unit_number]
    noted[open] = true
    -- (where it stood and that it went in this tick: a building put there in the same tick took its place, see lab.carry_bindings)
    if bound then
      note_spot(bound, entity)
      bound.spot.gone = game.tick
    end
    if bound and open.origin and (#(bound.sets or {}) > 0 or #(bound.when or {}) > 0) then
      open.removed_bound = open.removed_bound or {}
      open.removed_bound[#open.removed_bound + 1] = { name = entity.name, x = entity.position.x - open.origin.x, y = entity.position.y - open.origin.y,
        sets = copy(bound.sets or {}), when = copy(bound.when or {}) }
      -- (the last few: what the undo can reach)
      if #open.removed_bound > 60 then
        table.remove(open.removed_bound, 1)
      end
    end
  end
end

-- The game built a removed part again (`target` is what its undo says: name and position): it is bound to what it was bound to. Returns whether it was.
function lab.rebind_after_undo(player, target)
  local open = open_of(player)
  local stash = open and open.removed_bound
  if not (stash and open.origin and target and target.position and target.name) then
    return false
  end
  local rx, ry = target.position.x - open.origin.x, target.position.y - open.origin.y
  for index = #stash, 1, -1 do
    local saved = stash[index]
    if saved.name == target.name and math.abs(saved.x - rx) < 0.3 and math.abs(saved.y - ry) < 0.3 then
      for _, found in ipairs(surface().find_entities_filtered({ position = target.position, radius = 0.3, name = target.name })) do
        if found.valid and found.unit_number then
          open.bound = open.bound or {}
          open.bound[found.unit_number] = { entity = found, sets = copy(saved.sets), when = copy(saved.when) }
          table.remove(stash, index)
          open.dirty = true
          lab.refresh_categories(player)
          lab.refresh_markers(player)
          return true
        end
      end
    end
  end
  return false
end

-- Everything the parameters hold in this edit, as it is now (the list, what is bound, what the designs inside take from them), to be put back by
-- lab.restore_params.
function lab.snapshot_params(player)
  local open = open_of(player)
  if not (open and open.meta) then
    return nil
  end
  local bound = {}
  for _, entry in pairs(open.bound or {}) do
    bound[#bound + 1] = { entity = entry.entity, sets = copy(entry.sets or {}), when = copy(entry.when or {}) }
  end
  local links = {}
  for _, link in ipairs(lab.link_fields_all(player)) do
    local data = link.data
    links[#links + 1] = { ref = copy(link.ref), params = copy(data.params or {}), when = copy(data.when or {}), design_param = data.design_param,
      count_param = data.count_param, rows_param = data.rows_param,
      loop_count = link.loop and link.loop.count_param, loop_rows = link.loop and link.loop.grid and link.loop.grid.rows_param }
  end
  return { definition = open.definition, params = copy(open.meta.params or {}), bound = bound, links = links }
end

function lab.restore_params(player, snapshot)
  local open = open_of(player)
  if not (open and open.meta and snapshot and open.definition == snapshot.definition) then
    return false
  end
  open.meta.params = copy(snapshot.params)
  open.bound = {}
  for _, entry in ipairs(snapshot.bound) do
    if entry.entity and entry.entity.valid and entry.entity.unit_number then
      open.bound[entry.entity.unit_number] = { entity = entry.entity, sets = copy(entry.sets), when = copy(entry.when) }
    end
  end
  for _, saved in ipairs(snapshot.links) do
    local link = lab.link_fields(player, saved.ref)
    if link then
      local data = link.data
      data.params, data.when, data.design_param = copy(saved.params), copy(saved.when), saved.design_param
      data.count_param, data.rows_param = saved.count_param, saved.rows_param
      if link.loop then
        link.loop.count_param = saved.loop_count
        if link.loop.grid then
          link.loop.grid.rows_param = saved.loop_rows
        end
      end
    end
  end
  open.dirty = true
  lab.refresh_categories(player)
  lab.refresh_markers(player)
  lab.show_values(player, true)
  return true
end

-- A summary of the parameters and what is bound, to tell whether anything changed since the edit began.
function lab.params_key(open)
  local list = {}
  for _, bound in pairs(open.bound or {}) do
    if bound.entity.valid then
      local position = bound.entity.position
      list[#list + 1] = { x = position.x - open.origin.x, y = position.y - open.origin.y, name = bound.entity.name,
        sets = bound.sets, when = bound.when }
    end
  end
  table.sort(list, function(a, b)
    if a.x ~= b.x then return a.x < b.x end
    return a.y < b.y
  end)
  -- Only the links whose fields differ from what is saved count (the window reads them all, which changes nothing).
  local definition = library.read(open.definition)
  local edited = {}
  for link_id, edit in pairs(open.link_edits or {}) do
    local link = definition and definition.children[link_id]
    local saved = { params = link and link.params or {}, when = link and link.when or {}, design_param = link and link.design_param,
      count_param = link and link.loop and link.loop.count_param,
      rows_param = link and link.loop and link.loop.grid and link.loop.grid.rows_param }
    if canonical.of(edit) ~= canonical.of(saved) then
      edited[link_id] = edit
    end
  end
  return canonical.of({ params = open.meta and open.meta.params or {}, bound = list, links = edited, ask = open.meta and open.meta.ask_params })
end

-- The bindings of the parts that are being saved, by their element ids: `ids` maps a captured entry to its element id.
-- A part that no longer holds what its parameter says is let go of (the player changed it by hand): returns the
-- bindings and the number of parts let go.
function lab.collect_bindings(open, entries, ids, definition_params)
  -- (and those let go of when the part was replaced by a building they do not fit, see lab.carry_bindings)
  local bindings, released = {}, open.replace_released or 0
  local known = {}
  for _, param in ipairs(definition_params or {}) do
    known[param.id] = param
  end
  -- (a part holds what its parameter is now: a worked-out one's result, not the value it started with)
  local now = params.values({ params = definition_params or {} }, {})
  for _, entry in ipairs(entries) do
    local element_id = ids[entry]
    local bound = element_id and entry.world and entry.world.valid and open.bound and open.bound[entry.world.unit_number]
    if bound then
      local sets, whens = {}, {}
      for _, set in ipairs(bound.sets or {}) do
        local param = known[set.param]
        if param then
          local have = params.read_set(entry.state, set)
          -- (an underground or splitter of a belt parameter holds the one of its kind that goes with the value)
          local wanted = now[param.id]
          if wanted == nil then
            wanted = param.default
          end
          if set.map and wanted ~= nil then
            wanted = set.map[wanted]
          end
          if wanted == nil or holds(set, have, wanted) or (type(have) == "number" and tonumber(wanted) == have) then
            sets[#sets + 1] = copy(set)
          else
            released = released + 1
          end
        end
      end
      for _, condition in ipairs(bound.when or {}) do
        if known[condition.param] then
          whens[#whens + 1] = copy(condition)
        end
      end
      if #sets > 0 or #whens > 0 then
        bindings[element_id] = { sets = #sets > 0 and sets or nil, when = #whens > 0 and whens or nil }
      end
    end
  end
  return bindings, released
end

-- ---------------------------------------------------------------------------------------------------------------------
-- What a child design gets from the parameters: its links' fields (params, when, design_param, loop count)

-- The fields of a link that the parameters use, held in the session for a saved link (written on Save) and in the link
-- itself for one still waiting. `ref` is { link = id } or { pending = id }.
function lab.link_fields(player, ref)
  local open = open_of(player)
  if not open then
    return nil
  end
  if ref.pending then
    for _, link in ipairs(open.links or {}) do
      if link.id == ref.pending then
        link.params = link.params or {}
        link.when = link.when or {}
        return { data = link, loop = link.loop, definition = link.definition, ref = ref, key = "p:" .. link.id,
          position = link.position, rotation = link.rotation, mirror = link.mirror or nil }
      end
    end
    return nil
  end
  local definition = library.read(open.definition)
  local link = definition and definition.children[ref.link]
  if not link or (open.removed and open.removed[ref.link]) then
    return nil
  end
  open.link_edits = open.link_edits or {}
  local edit = open.link_edits[ref.link]
  if not edit then
    edit = { params = copy(link.params or {}), when = copy(link.when or {}), design_param = link.design_param,
      count_param = link.loop and link.loop.count_param, rows_param = link.loop and link.loop.grid and link.loop.grid.rows_param }
    open.link_edits[ref.link] = edit
  end
  -- (cut and pasted in this edit: where and how turned it was pasted, see lab.adopt_pasted_child)
  local moved = open.link_moves and open.link_moves[ref.link]
  return { data = edit, loop = moved and moved.loop or link.loop, definition = link.definition, ref = ref, key = "s:" .. ref.link,
    position = moved or link.position, rotation = moved and moved.rotation or link.rotation,
    mirror = (moved and moved.mirror ~= nil) and (moved.mirror or nil) or (link.mirror or nil) }
end

-- Every link of the design being edited (saved and waiting) with its fields.
function lab.link_fields_all(player)
  local list = {}
  local open = open_of(player)
  if not open then
    return list
  end
  for _, entry in ipairs(lab.live_children(player)) do
    list[#list + 1] = lab.link_fields(player, { link = entry.id })
  end
  for _, link in ipairs(lab.pending_links(player)) do
    list[#list + 1] = lab.link_fields(player, { pending = link.id })
  end
  return list
end

-- ---------------------------------------------------------------------------------------------------------------------
-- Designs inside, drawn with the values they are given

-- The values this design's parameters give to a design inside, as the child's own parameter values: { [id] = value }.
function lab.link_overrides(player, data)
  local open = open_of(player)
  if not open then
    return {}
  end
  local values = params.values({ params = open.meta.params }, nil, library.read_all())
  return shared.expand.link_overrides({ params = data.params }, values)
end

local function overrides_key(overrides)
  local names = {}
  for id in pairs(overrides) do
    names[#names + 1] = id
  end
  table.sort(names)
  local parts = {}
  for _, id in ipairs(names) do
    parts[#parts + 1] = id .. "=" .. tostring(overrides[id])
  end
  return table.concat(parts, ";")
end

lab.child_values_key = overrides_key

-- What the parts of each design inside were drawn with, to tell when they must be drawn again.
function lab.remember_child_values(player)
  local open = open_of(player)
  if not open then
    return
  end
  open.child_values = {}
  for _, fields in ipairs(lab.link_fields_all(player)) do
    open.child_values[fields.key] = overrides_key(lab.link_overrides(player, fields.data))
  end
end

-- The designs inside stand in the editing area as the values this design's parameters give them: a parameter changed, or
-- passed on differently, is seen on them at once.
function lab.refresh_children(player)
  local open = open_of(player)
  if not (open and open.child_values) then
    return 0
  end
  local drawn = 0
  for _, fields in ipairs(lab.link_fields_all(player)) do
    local overrides = lab.link_overrides(player, fields.data)
    local key = overrides_key(overrides)
    if open.child_values[fields.key] ~= key and fields.position then
      open.child_values[fields.key] = key
      lab.remove_child_parts(open, fields.key)
      lab.draw_child_plan(player, fields.definition, { x = open.origin.x + fields.position.x, y = open.origin.y + fields.position.y },
        fields.rotation or 0, fields.key, overrides, fields.data and fields.data.part_overrides, fields.mirror)
      drawn = drawn + 1
    end
  end
  return drawn
end

-- The parts of a design are drawn again in an edit that has it inside (saved links and those waiting to be saved alike), as the design is now.
-- `player` is one who is in the edit, standing in the editing area.
function lab.redraw_inside(open, player, definition_id)
  local definitions = shared.library.peek_all()
  for _, fields in ipairs(lab.link_fields_all(player)) do
    if fields.position and (fields.definition == definition_id or shared.sync.depends_on(definitions, fields.definition, definition_id)) then
      lab.remove_child_parts(open, fields.key)
      lab.draw_child_plan(player, fields.definition, { x = open.origin.x + fields.position.x, y = open.origin.y + fields.position.y },
        fields.rotation or 0, fields.key, lab.link_overrides(player, fields.data), fields.data and fields.data.part_overrides, fields.mirror)
    end
  end
end

-- A design was saved: in the edits of the designs that contain it, its parts are drawn again as they are now. Edits of the design itself are not
-- touched. The parts are built where the player stands, so an edit whose players are all looking elsewhere (the map, another surface) waits until
-- one of them is back (see lab.update_outlines).
function lab.refresh_containers(definition_id)
  local done = {}
  for _, open in pairs(state_root().open or {}) do
    if not done[open] and open.definition ~= definition_id then
      done[open] = true
      local drawer
      for _, index in ipairs(lab.participants(open.definition)) do
        local player = game.get_player(index)
        if player and player.valid and player.surface.name == lab.surface_name() then
          drawer = drawer or player
        end
      end
      if drawer then
        lab.redraw_inside(open, drawer, definition_id)
      else
        open.stale_inside = open.stale_inside or {}
        open.stale_inside[definition_id] = true
      end
    end
  end
end

-- Writes what the session holds about saved links into the design (called by the commit).
function lab.apply_link_edits(open, definition)
  for link_id, edit in pairs(open.link_edits or {}) do
    local link = definition.children[link_id]
    if link then
      if open.link_moves and open.link_moves[link_id] then
        link.position = { x = open.link_moves[link_id].x, y = open.link_moves[link_id].y }
      end
      link.params = next(edit.params or {}) ~= nil and copy(edit.params) or nil
      link.when = edit.when and #edit.when > 0 and copy(edit.when) or nil
      link.design_param = edit.design_param
      if link.loop then
        link.loop = copy(link.loop)
        link.loop.count_param = edit.count_param
        if link.loop.grid then
          link.loop.grid.rows_param = edit.rows_param
        end
      end
    end
  end
end

-- After an edit is saved: the choice options it renamed one for one are renamed in what the placements of the design chose and in the values the
-- designs placing it hand it (renamed only in the design, a placement's choice named an option that was gone, and it went back to the default).
function lab.apply_option_renames(definition_id, renames)
  if not renames or next(renames) == nil then
    return
  end
  for _, instance in pairs(instances_module.all()) do
    if instance.definition == definition_id and instance.params then
      for param_id, map in pairs(renames) do
        local chosen = instance.params[param_id]
        if chosen ~= nil and map[chosen] ~= nil then
          instance.params[param_id] = map[chosen]
        end
      end
    end
  end
  for other_id, other in pairs(library.peek_all()) do
    local changed = false
    for _, link in pairs(other.children or {}) do
      if link.definition == definition_id then
        for param_id, map in pairs(renames) do
          local given = link.params and link.params[param_id]
          if type(given) == "table" and given.value ~= nil and map[given.value] ~= nil then
            changed = true
          elseif given ~= nil and type(given) ~= "table" and map[given] ~= nil then
            changed = true
          end
        end
      end
    end
    -- (a design that is open in an edit right now is left as it is: that edit holds its own copy of the values it hands on and writes them back
    -- when it is saved)
    if changed and (lab.is_open(other_id) or (lab.container_open and lab.container_open(other_id))) then
      changed = false
    end
    if changed then
      local stored = library.read(other_id)
      for _, link in pairs(stored.children or {}) do
        if link.definition == definition_id then
          for param_id, map in pairs(renames) do
            local given = link.params and link.params[param_id]
            if type(given) == "table" and given.value ~= nil and map[given.value] ~= nil then
              given.value = map[given.value]
            elseif given ~= nil and type(given) ~= "table" and map[given] ~= nil then
              link.params[param_id] = map[given]
            end
          end
        end
      end
      stored.version = (stored.version or 1) + 1
      library.write(stored)
      -- (its placements hand on the renamed value from now on)
      perf.try("placements of a renamed value", shared.sync.definition_changed, other_id)
    end
  end
end
