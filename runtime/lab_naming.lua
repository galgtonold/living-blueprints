-- The editing area: a design nobody has named yet ("Design 2") is named after what it makes, from its recipes as soon as it is changed and
-- from the figures once they say what really comes out (see lab_flow.lua). Adds its functions to the one `lab` table.
local shared = require("runtime.lab_shared")
local lab = shared.lab
local item_key = require("runtime.item_key")
local library = shared.library
local words = require("runtime.words")

-- What a design that makes no item or fluid does, as a name and its icon: power (by what makes it) or research. Nil when it is neither.
local function purpose_of(open, summary)
  local kinds = {}
  for _, machine in ipairs(open.flow_report and open.flow_report.machines or {}) do
    -- (a machine with a recipe makes something, though it only goes into a chest: such a design is named after that, not after the solar
    -- panels that power it; a gear cell with three solar panels was renamed "Power")
    if machine.recipe and prototypes.recipe[machine.recipe] then
      return nil
    end
    if (machine.crafts or 0) > 0 then
      kinds[machine.recipe or ""] = true
    end
  end
  if (summary.power_made or 0) > 0 then
    if kinds.reactor then
      return "nuclear", { type = "item", name = "nuclear-reactor" }
    elseif kinds.boiler or kinds["heat-exchanger"] or kinds.generator then
      return "steam", { type = "item", name = "steam-engine" }
    end
    return "power", { type = "item", name = "solar-panel" }
  end
  if kinds.research then
    return "research", { type = "item", name = "lab" }
  end
  return nil
end

-- The name (and icon) the edit made from what the design makes, kept for the design though the edit is left without saving: what it makes did not
-- change (left unchanged, or with only test parts added). A capture named "Blueprint 10" stayed so after Add inputs and outputs and Discard.
function lab.keep_auto_name(player)
  local open = shared.state_root().open[player.index]
  local meta = open and open.meta
  local definition = open and library.read(open.definition)
  if not (meta and definition and meta.auto_name and library.default_name(definition) and meta.name and meta.name ~= definition.name) then
    return
  end
  definition.name, definition.auto_name = meta.name, true
  if meta.auto_icons and meta.icons and (#(definition.icons or {}) == 0 or definition.auto_icons) then
    definition.icons, definition.auto_icons = meta.icons, true
  end
  library.write(definition)
end

-- A design that has no name of its own ("Design 2") is named after what it makes as soon as the figures say so, while it is edited: named only
-- when it was saved, the question on leaving asked to save "Design 2", which was then called "Low density structure" after all.
function lab.name_from_figures(player, open, summary)
  local definition = open.definition and library.peek(open.definition)
  local meta = open.meta
  -- (only while the name in the panel is still one nobody chose: the design's own default, or one made like this before)
  if not (definition and meta and library.default_name(definition)
      and (meta.name == definition.name or meta.auto_name or library.default_name({ name = meta.name }))) then
    return
  end
  -- How far along the chain of the design each item is made: what a machine makes is one step after the furthest of what it takes that the
  -- design makes itself (a science pack from intermediates from crushed asteroid chunks is three or four steps on; the iron ore the crushing
  -- gives off too is one). The design is named after the furthest: "Iron ore and 3 more" was the name of a space science design.
  local makers = {}
  for _, machine in ipairs(open.flow_report and open.flow_report.machines or {}) do
    if (machine.crafts or 0) > 0 then
      for key in pairs(machine.gives or {}) do
        local name = item_key.name(key)
        makers[name] = makers[name] or {}
        table.insert(makers[name], machine)
      end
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
    for _, machine in ipairs(makers[name]) do
      local before = 0
      for key in pairs(machine.takes or {}) do
        local input = item_key.name(key)
        if input ~= name and makers[input] then
          before = math.max(before, depth_of(input))
        end
      end
      best = math.max(best, before + 1)
    end
    visiting[name] = nil
    depth[name] = best
    return best
  end
  -- (by item, the qualities of one item together; the furthest along first, then the most)
  local rates, order = {}, {}
  for _, entry in ipairs(summary.makes or {}) do
    local name = item_key.name(entry.name)
    if (entry.type == "item" or entry.type == "fluid") and (entry.rate or 0) > 1e-9 then
      local key = entry.type .. "/" .. name
      if not rates[key] then
        order[#order + 1] = { type = entry.type, name = name }
      end
      rates[key] = (rates[key] or 0) + entry.rate
    end
  end
  for _, output in ipairs(order) do
    output.rate = rates[output.type .. "/" .. output.name]
  end
  for _, output in ipairs(order) do
    output.depth = depth_of(output.name)
  end
  table.sort(order, function(a, b)
    if a.depth ~= b.depth then
      return a.depth > b.depth
    end
    if math.abs(a.rate - b.rate) > 1e-9 then
      return a.rate > b.rate
    end
    return a.name < b.name
  end)
  -- (only the furthest along name it: what is given off on the way is no part of the name)
  local named = {}
  for _, output in ipairs(order) do
    if output.depth == order[1].depth then
      named[#named + 1] = output
    end
  end
  -- (kept with the figures, so the saved design is named and shown the same way: see production.outputs_of)
  summary.ranked = {}
  for _, output in ipairs(order) do
    summary.ranked[#summary.ranked + 1] = output.type .. "/" .. output.name
  end
  -- (and its icon is that item, unless icons were chosen for it)
  if #order > 0 and (#(meta.icons or {}) == 0 or meta.auto_icons) then
    local top = order[1]
    local icon = { { type = top.type, name = top.name } }
    if not (meta.icons and meta.icons[1] and meta.icons[1].name == top.name and #meta.icons == 1) then
      meta.icons, meta.auto_icons = icon, true
      if lab.renamed_listener then
        pcall(lab.renamed_listener, player)
      end
    end
  end
  local name = #named > 0 and library.name_from(named, open.definition)
  -- (a design that makes no item: named after its power or its research, and shown with what makes it)
  if not name and #order == 0 then
    local kind, icon = purpose_of(open, summary)
    if kind then
      local base = words.name(kind)
      name = (meta.name == base or definition.name == base) and base or library.unused_name(base)
      if (#(meta.icons or {}) == 0 or meta.auto_icons) and not (meta.icons and meta.icons[1] and meta.icons[1].name == icon.name) then
        meta.icons, meta.auto_icons = { icon }, true
      end
    end
  end
  if name and name ~= meta.name then
    -- (the edit's name: saving keeps it, see lab_commit.lua; leaving without saving leaves the design as it was)
    meta.name, meta.auto_name = name, true
    -- (the editing panel's title and the windows that show it: see gui_session.lua)
    if lab.renamed_listener then
      pcall(lab.renamed_listener, player)
    end
  end
end

-- A design that has no name of its own is named after what its machines make by their recipes, the furthest along its chain (see
-- production.outputs_of), as soon as it is changed: the figures, which name it better (what really comes out), take a while, and a save asked
-- before them was still about "Design 2". A name made from the figures is kept.
function lab.name_from_parts(player)
  local open = shared.state_root().open[player.index]
  local definition = open and open.definition and library.peek(open.definition)
  local meta = open and open.meta
  if not (definition and meta and not meta.auto_name and library.default_name(definition)
      and (meta.name == definition.name or library.default_name({ name = meta.name }))) then
    return
  end
  if not library.outputs_hook then
    return
  end
  local lab_surface, area = shared.surface(), shared.area_at(open.origin)
  local elements = {}
  for index, entry in ipairs(shared.capture_parts(lab_surface, player.force, area)) do
    elements["p" .. index] = entry.state
  end
  -- (by the recipes alone: a design id with no figures kept)
  local ok, outputs = pcall(library.outputs_hook, "lb-naming", elements)
  if not (ok and outputs and outputs[1]) then
    return
  end
  local name = library.name_from(outputs, open.definition)
  if name and name ~= meta.name then
    meta.name, meta.auto_name = name, true
    if #(meta.icons or {}) == 0 or meta.auto_icons then
      meta.icons, meta.auto_icons = { { type = outputs[1].type, name = outputs[1].name } }, true
    end
    if lab.renamed_listener then
      pcall(lab.renamed_listener, player)
    end
  end
end
