-- An item of a quality, as one name in the figures: "iron-plate" for a normal one, "iron-plate@rare" for a rare one. The figures of the flow keep
-- items of different qualities apart (a machine set to make rare gears takes rare plates only, a filter can let only legendary ones through), so
-- each quality is an item of its own there; this turns the key back into its name and quality, and into the icon that shows both.
local item_key = {}

local SEPARATOR = "@"

-- The key of an item of a quality (a quality's name, a prototype, or nil for normal).
function item_key.of(name, quality)
  quality = item_key.quality_name(quality)
  if not quality or quality == "normal" then
    return name
  end
  return name .. SEPARATOR .. quality
end

-- The name of a quality given as a name, a prototype (the game's, userdata) or a table with a name; nil for none.
function item_key.quality_name(quality)
  if quality == nil or type(quality) == "string" then
    return quality
  end
  local ok, name = pcall(function() return quality.name end)
  return ok and name or nil
end

-- The item's name and its quality (nil for normal) of a key.
function item_key.split(key)
  if type(key) ~= "string" then
    return key, nil
  end
  local name, quality = key:match("^(.+)" .. SEPARATOR .. "([^" .. SEPARATOR .. "]+)$")
  if name and prototypes.quality[quality] then
    return name, quality
  end
  return key, nil
end

function item_key.name(key)
  return (item_key.split(key))
end

-- The rich text icon of an item (with its quality) or fluid: "[item=iron-plate,quality=rare]".
function item_key.icon(key)
  local name, quality = item_key.split(key)
  if name == "lb-heat" then
    -- (the heat of reactors, see flow_graph.HEAT: the heat pipe's icon)
    return "[item=heat-pipe]"
  end
  local kind = prototypes.fluid[name] and "fluid" or "item"
  return "[" .. kind .. "=" .. name .. (quality and (",quality=" .. quality) or "") .. "]"
end

-- The same for a kind given apart ("item", "fluid"), as the figures of a design keep them: { type, name }.
function item_key.rich(kind, key)
  local name, quality = item_key.split(key)
  return "[" .. kind .. "=" .. name .. (quality and (",quality=" .. quality) or "") .. "]"
end

-- The sprite of an item of a quality ("item/iron-plate" for "item", "iron-plate@rare", or for the path "item/iron-plate@rare"): a sprite has no
-- quality, so the item's own. An item or fluid the game no longer has (its mod was removed) has no sprite, and a GUI element given its path stops
-- the game: a question mark stands in for it.
item_key.UNKNOWN_SPRITE = "utility/questionmark"

function item_key.sprite(kind, key)
  if key == nil then
    kind, key = tostring(kind):match("^([^/]+)/(.+)$")
    if not kind then
      return nil
    end
  end
  local path = kind .. "/" .. item_key.name(key)
  local ok, valid = pcall(function() return helpers.is_valid_sprite_path(path) end)
  if ok and not valid then
    return item_key.UNKNOWN_SPRITE
  end
  return path
end

-- The name of an item of a quality to show: "Iron plate" and its quality after it ("Iron plate (Rare)").
function item_key.localised(kind, key)
  local name, quality = item_key.split(key)
  local prototype = prototypes[kind] and prototypes[kind][name]
  local text = prototype and prototype.localised_name or name
  if quality and prototypes.quality[quality] then
    return { "", text, " (", prototypes.quality[quality].localised_name, ")" }
  end
  return text
end

-- The ID of an item of a quality for an element's tooltip (elem_tooltip): the item with its quality, a fluid as it is.
function item_key.elem(kind, key)
  local name, quality = item_key.split(key)
  if kind == "item" and quality then
    return { type = "item-with-quality", name = name, quality = quality }
  end
  return { type = kind, name = name }
end

-- The prototype of the item or fluid of a key (nil for neither).
function item_key.prototype(key)
  local name = item_key.split(key)
  return prototypes.item[name] or prototypes.fluid[name]
end

-- The qualities a machine with this chance of better quality (0.1: 10%, as the game's `effects.quality`) gives its products of a quality, as
-- { { quality, share } }: one tier better at the chance, and each tier after that a tenth as often as the one before (measured in 2.1: 4 quality
-- modules 3, 1200 gears: 89% normal, 9.75% uncommon, 0.9% rare, 0.1% epic; the same for a recycler), never past the best one the force has.
function item_key.spread(quality, chance, force)
  quality = item_key.quality_name(quality) or "normal"
  chance = math.max(0, math.min(1, chance or 0))
  local current = prototypes.quality[quality]
  if chance <= 0 or not current then
    return { { quality, 1 } }
  end
  local function unlocked(prototype)
    if not force then
      return true
    end
    local ok, open = pcall(function() return force.is_quality_unlocked(prototype) end)
    return not ok or open ~= false
  end
  local result = { { quality, 1 - chance } }
  local left = chance
  local next_one = current.next
  while next_one and unlocked(next_one) and left > 1e-9 do
    local further = next_one.next and unlocked(next_one.next)
    local here = further and left * 0.9 or left
    result[#result + 1] = { next_one.name, here }
    left = left - here
    next_one = further and next_one.next or nil
  end
  if left > 1e-9 then
    -- (no better quality to go to: the chance stays with the last one)
    result[#result][2] = result[#result][2] + left
  end
  return result
end

return item_key
