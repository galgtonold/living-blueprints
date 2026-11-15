-- Names of designs and folders can hold icons, as the game's blueprints can: rich text tags like [item=iron-plate], put in with the icon button of
-- the name field. Where a name is drawn with a size of its own (the map, the editing area) its width is needed, and a name too long for its place is
-- shortened without cutting a tag in two.
local richname = {}

-- How wide an icon is drawn, in letters.
local ICON_WIDTH = 2

-- The pieces of a name: tags and single letters (a letter of more than one byte is one piece), each with its width in letters.
local function pieces(name)
  local list = {}
  local index = 1
  local text = tostring(name or "")
  while index <= #text do
    local tag = text:match("^%[[%w%-]+=[^%]]+%]", index)
    if tag then
      list[#list + 1] = { text = tag, width = ICON_WIDTH }
      index = index + #tag
    else
      local letter = text:match("^[%z\1-\127\194-\244][\128-\191]*", index) or text:sub(index, index)
      list[#list + 1] = { text = letter, width = 1 }
      index = index + #letter
    end
  end
  return list
end

-- The width of a name in letters (an icon counts as two).
function richname.width(name)
  local width = 0
  for _, piece in ipairs(pieces(name)) do
    width = width + piece.width
  end
  return width
end

-- The name, or as much of it as is `limit` letters wide with "…" after it.
function richname.shorten(name, limit)
  if richname.width(name) <= limit then
    return name
  end
  local kept, width = {}, 0
  for _, piece in ipairs(pieces(name)) do
    if width + piece.width > limit - 1 then
      break
    end
    kept[#kept + 1] = piece.text
    width = width + piece.width
  end
  -- (no space before the "…")
  return (table.concat(kept):gsub("%s+$", "")) .. "…"
end

return richname
