-- The folders designs are kept in. A design's group is its folder path ("Smelting/Iron"); a folder exists as long as a
-- design is in it or below it, or it was made on its own (those are remembered in storage.lb.folders).
local folders = {}

-- "Smelting / Iron/" -> { "Smelting", "Iron" }
function folders.split(path)
  local parts = {}
  for name in (path or ""):gmatch("[^/]+") do
    name = name:match("^%s*(.-)%s*$")
    if name ~= "" then
      parts[#parts + 1] = name
    end
  end
  return parts
end

function folders.join(parts, count)
  return table.concat(parts, "/", 1, count or #parts)
end

function folders.clean(path)
  return folders.join(folders.split(path))
end

-- The folder of a design, written the one way.
function folders.of(definition)
  return folders.clean(definition and definition.group)
end

local function remembered()
  storage.lb.folders = storage.lb.folders or {}
  return storage.lb.folders
end

-- Makes a folder that holds nothing yet.
function folders.add(path)
  path = folders.clean(path)
  if path ~= "" then
    remembered()[path] = true
  end
  return path
end

-- The folders directly inside `path`, by name: { name, path, count (designs in it and below it), empty }.
function folders.children(path, definitions)
  path = folders.clean(path)
  local depth = #folders.split(path)
  local found, order = {}, {}
  local function note(full, counts)
    local parts = folders.split(full)
    if #parts <= depth or folders.join(parts, depth) ~= path then
      return
    end
    local child = folders.join(parts, depth + 1)
    local entry = found[child]
    if not entry then
      entry = { name = parts[depth + 1], path = child, count = 0 }
      found[child] = entry
      order[#order + 1] = entry
    end
    if counts then
      entry.count = entry.count + 1
    end
  end
  for _, definition in pairs(definitions) do
    note(folders.of(definition), true)
  end
  for full in pairs(remembered()) do
    note(full, false)
  end
  table.sort(order, function(a, b)
    return a.name:lower() < b.name:lower()
  end)
  for _, entry in ipairs(order) do
    entry.empty = entry.count == 0
  end
  return order
end

-- Takes away a remembered folder (and the remembered ones below it) that holds no design.
function folders.remove_empty(path, definitions)
  path = folders.clean(path)
  local prefix = path .. "/"
  for _, definition in pairs(definitions) do
    local own = folders.of(definition)
    if own == path or own:sub(1, #prefix) == prefix then
      return false
    end
  end
  for full in pairs(remembered()) do
    if full == path or full:sub(1, #prefix) == prefix then
      remembered()[full] = nil
    end
  end
  for full in pairs(folders.all_meta()) do
    if full == path or full:sub(1, #prefix) == prefix then
      folders.all_meta()[full] = nil
    end
  end
  return true
end

-- What a folder carries besides its name, as a blueprint book does: a description and up to four icons ({ type, name }).
function folders.all_meta()
  storage.lb.folder_meta = storage.lb.folder_meta or {}
  return storage.lb.folder_meta
end

function folders.meta(path)
  return folders.all_meta()[folders.clean(path)] or { description = "", icons = {} }
end

function folders.set_meta(path, description, icons)
  path = folders.clean(path)
  if path == "" then
    return
  end
  if (description or "") == "" and #(icons or {}) == 0 then
    folders.all_meta()[path] = nil
  else
    folders.all_meta()[path] = { description = description or "", icons = icons or {} }
  end
end

-- Moves what folders carry along with a folder renamed or moved (and the ones below it).
function folders.rename_meta(from, to)
  local changes = {}
  for full in pairs(folders.all_meta()) do
    local moved = folders.moved(full, from, to)
    if moved then
      changes[full] = moved
    end
  end
  for full, moved in pairs(changes) do
    folders.all_meta()[moved] = folders.all_meta()[full]
    if moved ~= full then
      folders.all_meta()[full] = nil
    end
  end
end

-- The folder path a path becomes when the folder `from` is renamed to `to` (a path inside it keeps its tail); nil when the path is not in it.
function folders.moved(path, from, to)
  path, from = folders.clean(path), folders.clean(from)
  local prefix = from .. "/"
  if path == from then
    return folders.clean(to)
  elseif path:sub(1, #prefix) == prefix then
    return folders.clean(to .. "/" .. path:sub(#prefix + 1))
  end
  return nil
end

-- Renames (or moves) a folder among the remembered empty folders. The designs in it are the caller's to move.
function folders.rename_remembered(from, to)
  local changes = {}
  for full in pairs(remembered()) do
    local moved = folders.moved(full, from, to)
    if moved then
      changes[full] = moved
    end
  end
  for full, moved in pairs(changes) do
    remembered()[full] = nil
    remembered()[moved] = true
  end
end

return folders
