-- Which designs a player sees in a game with several players.
--
-- A design a player makes is theirs and private: only they see it in their lists, in their blueprint library and in what they export. A design is
-- shared when a player shares it, and when it is placed (a placement belongs to the force and anyone may work on it, so the design it is made of,
-- and every design inside it, is the force's from then on). Anyone can edit a shared design, one at a time (see lab.open_begin). A design that has no
-- owner (made before this, or by a script) is shared. With one player in the game nothing is hidden.
--
-- Plain data in storage: { owner = { [design id] = player index }, shared = { [design id] = true } }. This module needs nothing else of the mod, so
-- that the library and the placements can use it.
local sharing = {}

local function root()
  storage.lb.sharing = storage.lb.sharing or { owner = {}, shared = {} }
  return storage.lb.sharing
end

local function definitions()
  return storage.lb.definitions or {}
end

-- Whether designs are told apart at all: only when more than one player has been in the game.
function sharing.enforced()
  if storage.lb.test_enforce == true then
    return true
  end
  -- (a game.players is a custom table: counted by hand)
  local count = 0
  for _ in pairs(game.players) do
    count = count + 1
    if count > 1 then
      return true
    end
  end
  return false
end

-- A design a player made: it is theirs, and private.
function sharing.claim(definition_id, player)
  if player and player.valid and definitions()[definition_id] then
    local data = root()
    data.owner[definition_id] = player.index
    data.shared[definition_id] = nil
  end
end

-- The same for a player index (a player who is not here: the tests give a design to a second player this way).
function sharing.claim_index(definition_id, player_index)
  if definitions()[definition_id] then
    local data = root()
    data.owner[definition_id] = player_index
    data.shared[definition_id] = nil
  end
end

function sharing.owner(definition_id)
  return root().owner[definition_id]
end

-- The name of the player a design belongs to.
function sharing.owner_name(definition_id)
  local owner = root().owner[definition_id]
  local player = owner and game.get_player(owner)
  return player and player.name or "?"
end

function sharing.is_shared(definition_id)
  local data = root()
  return data.owner[definition_id] == nil or data.shared[definition_id] == true
end

-- The designs a design is made of: those inside it, and those a parameter of it may put in the place of one (and itself).
function sharing.closure(definition_id)
  local seen, order = {}, {}
  local function add(id)
    local definition = definitions()[id]
    if definition and not seen[id] then
      seen[id] = true
      order[#order + 1] = id
      for _, link in pairs(definition.children or {}) do
        add(link.definition)
      end
      for _, param in ipairs(definition.params or {}) do
        if param.type == "design" then
          if param.default then
            add(param.default)
          end
          for _, option in ipairs(param.options or {}) do
            add(option)
          end
        end
      end
    end
  end
  add(definition_id)
  return order
end

-- Whether a player sees a design (a stored design, or its id).
function sharing.visible(definition, player)
  if not sharing.enforced() then
    return true
  end
  local id = type(definition) == "table" and definition.id or definition
  return sharing.is_shared(id) or (player ~= nil and root().owner[id] == player.index)
end

-- The designs a player sees, as they are stored (for looking at, not for changing).
function sharing.visible_definitions(player)
  local result = {}
  for id, definition in pairs(definitions()) do
    if sharing.visible(definition, player) then
      result[id] = definition
    end
  end
  return result
end

-- The designs everyone sees.
function sharing.shared_definitions()
  local result = {}
  for id, definition in pairs(definitions()) do
    if not sharing.enforced() or sharing.is_shared(id) then
      result[id] = definition
    end
  end
  return result
end

-- Makes a design, and every design it is made of, shared. Returns how many were not shared before.
function sharing.share(definition_id)
  local data = root()
  local changed = 0
  for _, id in ipairs(sharing.closure(definition_id)) do
    if data.owner[id] ~= nil and not data.shared[id] then
      data.shared[id] = true
      changed = changed + 1
    end
  end
  if changed > 0 then
    storage.lb.blueprints_dirty = true
  end
  return changed
end

-- Makes a design private again. Not while a shared design is made of it, or while it is placed (`placed` tells how many placements there are of
-- it; the placements belong to the force). Returns true, or false and the reason.
function sharing.unshare(definition_id, placed)
  local data = root()
  if data.owner[definition_id] == nil then
    return false, "reason-no-owner"
  end
  if (placed or 0) > 0 then
    return false, "reason-shared-placed"
  end
  for id in pairs(definitions()) do
    if id ~= definition_id and sharing.is_shared(id) then
      for _, inside in ipairs(sharing.closure(id)) do
        if inside == definition_id then
          return false, "reason-shared-inside"
        end
      end
    end
  end
  data.shared[definition_id] = nil
  storage.lb.blueprints_dirty = true
  return true
end

-- The designs of a player who was removed from the game (their name and everything of theirs is gone) belong to nobody, which is to say they are
-- shared: nobody could otherwise ever see them again.
function sharing.release_owner(player_index)
  local data = root()
  for id, owner in pairs(data.owner) do
    if owner == player_index then
      data.owner[id] = nil
      data.shared[id] = nil
    end
  end
  storage.lb.blueprints_dirty = true
end

-- A design that is deleted is nobody's.
function sharing.forget(definition_id)
  local data = root()
  data.owner[definition_id] = nil
  data.shared[definition_id] = nil
end

return sharing
