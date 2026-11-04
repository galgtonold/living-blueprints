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

-- At the end of each belt in the editing area: what arrives (white), what could arrive at most if nothing else took any (grey), and when
-- the belt is a dead end, that nothing does. Redrawn only when the figures change.
function lab.refresh_flow(player)
  local open = open_of(player)
  local surface, area = lab.editing_area(player)
  if not (open and surface) or game.tick < (open.flow_wait or 0) then
    return
  end
  -- Worked out again at once when something was built or removed, and otherwise only now and then (a rotated belt or a changed recipe).
  local count = surface.count_entities_filtered({ area = { { area.left_top.x, area.left_top.y }, { area.right_bottom.x, area.right_bottom.y } } })
  if count == open.flow_count and game.tick < (open.flow_last or 0) + 1800 then
    return
  end
  open.flow_count, open.flow_last = count, game.tick
  -- (a budget, so that a large or awkward design cannot hold the game up: it is then shown as roughly right)
  local ok, result = pcall(flow_graph.solve, surface, { { area.left_top.x, area.left_top.y }, { area.right_bottom.x, area.right_bottom.y } },
    { work = 80000, max_nodes = 1200 })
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
