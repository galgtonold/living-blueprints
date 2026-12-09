-- What a design holds, as one text that is the same for the same content: two designs with an equal text are the same design, whatever
-- ids their parts and links have and wherever on the ground they lie. Used to tell, when a design that is already here is imported again,
-- whether the import brings anything new (see runtime/library/exchange.lua).
--
-- Not in it: the name (a design may be renamed), the folder it is kept in, the version, the icons (a blueprint always has some, taken from its parts when none were chosen,
-- so an exported design comes back with icons it did not have), the ids of parts and links (made again by every import), and where the design
-- lies on the ground (all positions are measured from the top left of what it holds). The designs it names (inside it, or as the choice of a
-- design parameter) are named by their uuid, which `uuid_of(id)` gives, so a design is judged by itself and not by what is inside the others.
local canonical = require("core.canonical")

local fingerprint = {}

local function round(number)
  return math.floor(number * 1000 + 0.5) / 1000
end

local function copy_without(table_in, skip)
  local copy = {}
  for key, value in pairs(table_in) do
    if not skip[key] then
      copy[key] = value
    end
  end
  return copy
end

local LINK_SKIP = { definition = true, position = true }

-- The corner every position of a design is measured from.
function fingerprint.origin(definition)
  local left, top = math.huge, math.huge
  local function reach(x, y)
    left, top = math.min(left, x), math.min(top, y)
  end
  for _, element in pairs(definition.elements or {}) do
    reach(element.position.x, element.position.y)
  end
  for _, tile in ipairs(definition.tiles or {}) do
    reach(tile.x, tile.y)
  end
  for _, link in pairs(definition.children or {}) do
    reach(link.position.x, link.position.y)
  end
  for _, part in ipairs(definition.tests or {}) do
    reach(part.x, part.y)
  end
  if left == math.huge then
    left, top = 0, 0
  end
  return left, top
end

-- What a part is told by: what it is and where it lies (from the origin of its design).
function fingerprint.key(element, left, top)
  return string.format("%s@%s,%s,%s", element.name, round(element.position.x - left), round(element.position.y - top), element.direction or 0)
end

-- What a link is told by: the design it holds and where it lies.
function fingerprint.link_key(link, left, top)
  return string.format("%s@%s,%s", tostring(link.definition), round(link.position.x - left), round(link.position.y - top))
end

function fingerprint.of(definition, uuid_of)
  local left, top = fingerprint.origin(definition)

  -- A part is told by what it is and where it lies; the wires and the parameters name parts by that.
  local keys, parts = {}, {}
  for id, element in pairs(definition.elements or {}) do
    local key = fingerprint.key(element, left, top)
    keys[id] = key
    parts[#parts + 1] = canonical.of({ key = key, quality = element.quality, settings = element.settings })
  end
  table.sort(parts)

  local wires = {}
  for _, wire in ipairs(definition.wires or {}) do
    local first, second = (keys[wire.a] or "?") .. ":" .. tostring(wire.ca), (keys[wire.b] or "?") .. ":" .. tostring(wire.cb)
    if first > second then
      first, second = second, first
    end
    wires[#wires + 1] = first .. "|" .. second
  end
  table.sort(wires)

  local tiles = {}
  for _, tile in ipairs(definition.tiles or {}) do
    tiles[#tiles + 1] = string.format("%s@%s,%s", tile.name, round(tile.x - left), round(tile.y - top))
  end
  table.sort(tiles)

  local links = {}
  for _, link in pairs(definition.children or {}) do
    local entry = copy_without(link, LINK_SKIP)
    entry.child = uuid_of(link.definition)
    entry.x, entry.y = round(link.position.x - left), round(link.position.y - top)
    links[#links + 1] = canonical.of(entry)
  end
  table.sort(links)

  local params = {}
  for index, param in ipairs(definition.params or {}) do
    local entry = copy_without(param, {})
    if param.type == "design" then
      entry.default = param.default and uuid_of(param.default) or nil
      if param.options then
        entry.options = {}
        for position, option in ipairs(param.options) do
          entry.options[position] = uuid_of(option)
        end
      end
    end
    params[index] = entry
  end

  -- (what is bound to a parameter, by the part it is bound to)
  local bindings = {}
  for id, binding in pairs(definition.bindings or {}) do
    bindings[#bindings + 1] = (keys[id] or "?") .. "=" .. canonical.of(binding)
  end
  table.sort(bindings)

  local tests = {}
  for _, part in ipairs(definition.tests or {}) do
    local entry = copy_without(part, {})
    entry.x, entry.y = round(part.x - left), round(part.y - top)
    tests[#tests + 1] = canonical.of(entry)
  end
  table.sort(tests)

  return canonical.of({
    parts = parts, wires = wires, tiles = tiles, links = links, params = params, bindings = bindings, tests = tests,
    trains = #(definition.trains or {}), snap = definition.snap or false,
    description = definition.description or "",
  })
end

return fingerprint
