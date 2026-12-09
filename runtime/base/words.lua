-- Player-visible words that are put together in code: every word comes from the locale (locale/en/locale.cfg); here are the tables of keys
-- several modules share and the helpers for texts made of several pieces.
local words = {}

-- The words for why a part of a placement is in conflict, by the conflict's code (see core/diff.lua): one table for the window and the commands.
words.CONFLICT = {
  blocked = "lb.reason-blocked",
  changed_both = "lb.reason-changed-both",
  master_removed = "lb.reason-master-removed",
  world_removed = "lb.reason-world-removed",
  could_not_build = "lb.reason-could-not",
  different_entity = "lb.reason-else",
  replaced = "lb.reason-replaced",
}

-- What the player did to a part in conflict (the conflict's `change`, see diff.change_of), as the merge window says it beside what stands there.
-- ("other", another building, needs no word: the window names the building.)
words.CHANGE = {
  turned = "lb.merge-change-turned",
  settings = "lb.merge-change-settings",
  ["turned-settings"] = "lb.merge-change-turned-settings",
}

-- The reason of a part the blueprint put another one in place of, by what the player did to it.
local REPLACED = {
  turned = "lb.reason-replaced-turned",
  settings = "lb.reason-replaced-settings",
  ["turned-settings"] = "lb.reason-replaced-turned-settings",
}

-- The localised reason of a conflict, without what the window adds (the blocking building's picture, what the ground lacks).
function words.conflict(item)
  if item and item.code == "replaced" and REPLACED[item.change] then
    return { REPLACED[item.change] }
  end
  return { words.CONFLICT[item and item.code] or "lb.reason-else" }
end

-- A localised text of several pieces (strings, numbers, localised texts), `separator` between them. The game takes at most 20 parameters in
-- one, so longer lists are nested. An empty list is "".
function words.join(pieces, separator)
  local flat = {}
  for index, piece in ipairs(pieces) do
    if index > 1 and separator then
      flat[#flat + 1] = separator
    end
    flat[#flat + 1] = piece
  end
  if #flat == 0 then
    return ""
  end
  if #flat == 1 then
    return flat[1]
  end
  while #flat > 19 do
    local nested = {}
    for start = 1, #flat, 19 do
      local chunk = { "" }
      for index = start, math.min(start + 18, #flat) do
        chunk[#chunk + 1] = flat[index]
      end
      nested[#nested + 1] = chunk
    end
    flat = nested
  end
  local text = { "" }
  for _, piece in ipairs(flat) do
    text[#text + 1] = piece
  end
  return text
end

-- A localised text as one plain string that stays the same as long as the text does, for comparing and as part of a key; also what the test
-- harness reads. A key is written as its name, its parameters after it in brackets: "62%  [item=gear] lb.flow-stuck".
function words.flat(text)
  if type(text) ~= "table" then
    return tostring(text == nil and "" or text)
  end
  local parts = {}
  for index = 2, #text do
    parts[#parts + 1] = words.flat(text[index])
  end
  if text[1] == "" then
    return table.concat(parts)
  end
  return tostring(text[1]) .. (#parts > 0 and ("(" .. table.concat(parts, ",") .. ")") or "")
end

-- Names the mod gives, kept as plain text (a blueprint's name is its item's label, and two may not share one): made from a pattern of the locale
-- in the language of the first player whose game translated it (asked when they join, see words.ask_names), else from the English one here.
-- "__1__" in a pattern stands for what is put in.
words.NAMES = {
  blueprint = { key = "lb.name-blueprint", english = "Blueprint __1__", args = 1 },
  imported = { key = "lb.name-imported", english = "Imported blueprint", args = 0 },
  copy = { key = "lb.name-copy", english = "__1__ copy", args = 1 },
  two = { key = "lb.name-two", english = "__1__ and __2__", args = 2 },
  more = { key = "lb.name-more", english = "__1__ and __2__ more", args = 2 },
  parts = { key = "lb.name-parts", english = "Parts", args = 0 },
  nuclear = { key = "lb.name-nuclear", english = "Nuclear power", args = 0 },
  steam = { key = "lb.name-steam", english = "Steam power", args = 0 },
  power = { key = "lb.name-power", english = "Power", args = 0 },
  research = { key = "lb.name-research", english = "Research", args = 0 },
}

function words.name(kind, ...)
  local pattern = storage and storage.lb and storage.lb.name_patterns and storage.lb.name_patterns[kind] or words.NAMES[kind].english
  local values = { ... }
  return (pattern:gsub("__(%d+)__", function(index)
    return tostring(values[tonumber(index)] or "")
  end))
end

-- Asks a player's game for the patterns not known yet (the answer comes as on_string_translated, see words.translated).
function words.ask_names(player)
  if not (player and player.valid and player.connected and storage.lb) then
    return
  end
  storage.lb.name_patterns = storage.lb.name_patterns or {}
  storage.lb.name_asked = storage.lb.name_asked or {}
  for kind, name in pairs(words.NAMES) do
    if not storage.lb.name_patterns[kind] then
      local text = { name.key }
      for index = 1, name.args do
        text[#text + 1] = "__" .. index .. "__"
      end
      local id = player.request_translation(text)
      if id then
        storage.lb.name_asked[id] = kind
      end
    end
  end
end

-- An answer to words.ask_names: the pattern is kept. Whether it was one (the "Parts" folders then change: the library's epoch moves on).
function words.translated(event)
  local kind = storage.lb and storage.lb.name_asked and storage.lb.name_asked[event.id]
  if not kind then
    return false
  end
  storage.lb.name_asked[event.id] = nil
  if event.translated and (event.result or "") ~= "" and words.NAMES[kind] then
    storage.lb.name_patterns[kind] = event.result
    if kind == "parts" then
      storage.lb.library_epoch = (storage.lb.library_epoch or 0) + 1
    end
  end
  return true
end

return words
