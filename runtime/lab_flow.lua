local shared = require("runtime.lab_shared")
local lab = shared.lab
local flow_graph = require("runtime.flow_graph")

local ARRIVING = { r = 1, g = 1, b = 1 }
local UP_TO = { r = 0.62, g = 0.62, b = 0.62 }
local DEAD_END = { r = 1, g = 0.6, b = 0.4 }

local function open_of(player)
  return shared.state_root().open[player.index]
end

local function number(rate)
  local text = string.format("%.1f", rate)
  return (text:gsub("%.0$", ""))
end

-- "[item=iron-plate] 2.5/s  [item=copper-plate] 3/s", the most plentiful item first, all lanes together.
local function line_of(left, right)
  local sum = {}
  for _, lane in ipairs({ left, right }) do
    for item, rate in pairs(lane) do
      sum[item] = (sum[item] or 0) + rate
    end
  end
  local names = {}
  for item in pairs(sum) do
    names[#names + 1] = item
  end
  table.sort(names, function(a, b)
    if sum[a] ~= sum[b] then
      return sum[a] > sum[b]
    end
    return a < b
  end)
  local parts = {}
  for _, item in ipairs(names) do
    parts[#parts + 1] = "[item=" .. item .. "] " .. number(sum[item]) .. "/s"
  end
  return table.concat(parts, "  ")
end

-- A short text that changes when something that matters to the figures changes without anything being built or removed: a belt turned, a
-- splitter's priority or filter, a recipe, a supply's items. Read a few times a second, so it stays cheap; past a few thousand parts only the
-- count of them is used.
local SIGNATURE_TYPES = {
  "transport-belt", "underground-belt", "splitter", "loader", "loader-1x1", "linked-belt", "inserter", "assembling-machine", "furnace",
}
local function signature(surface, area)
  local box = { { area.left_top.x, area.left_top.y }, { area.right_bottom.x, area.right_bottom.y } }
  local found = surface.find_entities_filtered({ area = box, type = SIGNATURE_TYPES })
  local supplies = surface.find_entities_filtered({ area = box, name = "lb-supply" })
  if #found + #supplies > 4000 then
    return tostring(#found + #supplies)
  end
  local parts = {}
  for _, entity in ipairs(found) do
    local type = entity.type
    local text = entity.direction
    if type == "splitter" then
      local ok, priority = pcall(function() return entity.splitter_output_priority .. entity.splitter_input_priority end)
      local filter = entity.splitter_filter
      text = text .. (ok and priority or "") .. (filter and filter.name or "")
    elseif type == "assembling-machine" or type == "furnace" then
      local recipe = entity.get_recipe and entity.get_recipe()
      text = text .. (recipe and recipe.name or "")
    elseif type == "inserter" then
      text = text .. tostring(entity.inserter_filter_mode)
    end
    parts[#parts + 1] = text
  end
  for _, entity in ipairs(supplies) do
    local settings = shared.supply.read(entity)
    local text = entity.direction
    for _, side in ipairs({ "left", "right" }) do
      for _, item in ipairs(settings[side]) do
        text = text .. item.name
      end
      text = text .. "/" .. tostring(settings.rate[side])
    end
    parts[#parts + 1] = text
  end
  return table.concat(parts, ",")
end

-- What each separate part of a design gave the last time, kept by what it is made of (not saved: it only saves work, the answer is the same
-- with or without it).
local solve_cache = {}

-- At the end of each belt in the editing area: what arrives (white), what could arrive at most if nothing else took any (grey), and when
-- the belt is a dead end, that nothing does. Redrawn only when the figures change.
function lab.refresh_flow(player)
  local open = open_of(player)
  local surface, area = lab.editing_area(player)
  if not (open and surface) then
    return
  end
  -- Worked out again at once when something was built, removed or set differently, and otherwise only now and then; after a figure that took
  -- many rounds to settle, only after a while, unless something changed (then after half a second at the earliest).
  local count = surface.count_entities_filtered({ area = { { area.left_top.x, area.left_top.y }, { area.right_bottom.x, area.right_bottom.y } } })
  local sign = signature(surface, area)
  local changed = count ~= open.flow_count or sign ~= open.flow_signature
  if changed then
    if game.tick < (open.flow_last or 0) + 30 then
      return
    end
  elseif game.tick < (open.flow_wait or 0) or game.tick < (open.flow_last or 0) + 1800 then
    return
  end
  open.flow_count, open.flow_signature, open.flow_last = count, sign, game.tick
  -- (a budget, so that a large or awkward design cannot hold the game up: it is then shown as roughly right)
  local ok, result = pcall(flow_graph.solve, surface, { { area.left_top.x, area.left_top.y }, { area.right_bottom.x, area.right_bottom.y } },
    { work = 80000, max_nodes = 1200, cache = solve_cache })
  if not ok or result.error then
    local reason = tostring(ok and result.error or result)
    if reason ~= open.flow_failed then
      log("linked-blueprints: flow failed: " .. reason)
    end
    open.flow_failed = reason
    result = { tiles = {}, ends = {} }
  end
  -- A figure that took many rounds to settle is not worth working out every second.
  open.flow_wait = game.tick + ((result.iterations or 0) > 60 and 3600 or 0)
  local labels = {}
  for _, tip in ipairs(result.ends) do
    local tile = result.tiles[tip.key]
    if tile then
      local arriving, up_to = line_of(tile.left.flow, tile.right.flow), line_of(tile.left.up_to, tile.right.up_to)
      -- (a figure the solver could not make consistent is marked as roughly right)
      if result.approximate and arriving ~= "" then
        arriving = "~ " .. arriving
      end
      if arriving ~= "" or up_to ~= "" then
        local forward = ({ [0] = { 0, -1 }, [4] = { 1, 0 }, [8] = { 0, 1 }, [12] = { -1, 0 } })[tip.direction % 16] or { 0, 0 }
        labels[#labels + 1] = { x = tip.x + forward[1] * 1.6, y = tip.y + forward[2] * 1.6, arriving = arriving, up_to = up_to }
      end
    end
  end
  local parts = {}
  for _, label in ipairs(labels) do
    parts[#parts + 1] = label.x .. "," .. label.y .. "," .. label.arriving .. "," .. label.up_to
  end
  local key = table.concat(parts, ";")
  if open.flow_key == key then
    return
  end
  open.flow_key = key
  for _, object in ipairs(open.flow_marks or {}) do
    if object.valid then
      object.destroy()
    end
  end
  open.flow_marks = {}
  for _, label in ipairs(labels) do
    local dead = label.arriving == ""
    local same = label.up_to == label.arriving
    open.flow_marks[#open.flow_marks + 1] = rendering.draw_text({
      text = dead and { "lb.flow-dead-end" } or label.arriving, surface = surface, target = { x = label.x, y = label.y - 0.35 },
      color = dead and DEAD_END or ARRIVING, scale = 0.9, alignment = "center", players = { player }, use_rich_text = true,
    })
    if not same and label.up_to ~= "" then
      open.flow_marks[#open.flow_marks + 1] = rendering.draw_text({
        text = { "lb.flow-up-to", label.up_to }, surface = surface, target = { x = label.x, y = label.y + 0.2 },
        color = UP_TO, scale = 0.75, alignment = "center", players = { player }, use_rich_text = true,
      })
    end
  end
end

-- Takes the figures down (when the editing area closes).
function lab.clear_flow(open)
  for _, object in ipairs(open and open.flow_marks or {}) do
    if object.valid then
      object.destroy()
    end
  end
  if open then
    open.flow_marks, open.flow_key = nil, nil
  end
end
