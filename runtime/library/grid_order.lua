-- Where each blueprint lies in the icon view of its folder, as in the game's own blueprint library: a slot of its own that a player puts it in,
-- with empty slots between where they left them. Kept for everyone (the library is one for all players), per folder, as slot numbers counted
-- from 1 along the rows.
--
-- The hand: a blueprint taken from the icon view is in the player's hand and its slot shows a hand until it is put down (in an empty slot, on
-- another blueprint, which is then taken up in its place, or on a folder) or the hand is emptied.
local folders = require("runtime.library.folders")

local grid_order = {}

-- The columns of the icon view.
grid_order.COLUMNS = 8

local function orders()
  storage.lb.grid_order = storage.lb.grid_order or {}
  return storage.lb.grid_order
end

local function of_folder(folder)
  folder = folders.clean(folder)
  local all = orders()
  all[folder] = all[folder] or {}
  return all[folder]
end

-- The slots of a folder: slot -> id, for the entries ({ id, definition }) shown in it, in the order of `entries` (by name). An entry with no
-- slot yet gets the first free one; a remembered slot of a blueprint that is no longer in this folder (moved, deleted) is let go, unless
-- `keep(id)` says it is there but only hidden from this player (another player's private blueprint: its slot stays taken).
function grid_order.layout(folder, entries, keep)
  local slots_of = of_folder(folder)
  local by_slot, shown = {}, {}
  for _, entry in ipairs(entries) do
    shown[entry.id] = true
  end
  for id, slot in pairs(slots_of) do
    if not shown[id] and not (keep and keep(id)) then
      slots_of[id] = nil
    end
  end
  -- (two at one slot, after a save made from older code or a move by another player: the one first by name keeps it)
  for _, entry in ipairs(entries) do
    local slot = slots_of[entry.id]
    if slot and by_slot[slot] then
      slots_of[entry.id] = nil
    elseif slot then
      by_slot[slot] = entry.id
    end
  end
  local taken = {}
  for id, slot in pairs(slots_of) do
    taken[slot] = id
  end
  local free = 1
  for _, entry in ipairs(entries) do
    if not slots_of[entry.id] then
      while taken[free] do
        free = free + 1
      end
      slots_of[entry.id], taken[free], by_slot[free] = free, entry.id, entry.id
    end
  end
  local last = 0
  for slot in pairs(taken) do
    last = math.max(last, slot)
  end
  return by_slot, last, taken
end

-- How many slots the view shows: whole rows up to the last one taken, and always the slot after it (a row more when the last slot of a row is
-- taken: somewhere to put one more, as the game's library has).
function grid_order.slot_count(last)
  local columns = grid_order.COLUMNS
  return math.max(1, math.ceil((last + 1) / columns)) * columns
end

-- The key of a folder among the slots of the folder it is in (a blueprint's key is its id).
function grid_order.folder_key(name)
  return "folder:" .. name
end

function grid_order.slot_of(folder, id)
  return of_folder(folder)[id]
end

-- Puts a blueprint at a slot of a folder (it leaves its slot in any other folder). The one that was there goes to the slot it came from, or,
-- coming from another folder, to the first free slot when the view is drawn next; its id is returned.
function grid_order.place(folder, id, slot)
  local slots_of = of_folder(folder)
  local before = slots_of[id]
  local there
  for other, at in pairs(slots_of) do
    if at == slot and other ~= id then
      there = other
    end
  end
  for path, list in pairs(orders()) do
    if path ~= folders.clean(folder) then
      list[id] = nil
    end
  end
  slots_of[id] = slot
  if there then
    slots_of[there] = before
  end
  return there
end

-- Lets go of a blueprint's slot in a folder (it was moved to another folder: there it gets the first free one).
function grid_order.forget(folder, id)
  of_folder(folder)[id] = nil
end

-- The player's hand while a blueprint or folder taken from the icon view is held: { key, folder = the folder it lies in, id = the blueprint's id
-- or path = the folder's path }.
local function hands()
  storage.lb.grid_hand = storage.lb.grid_hand or {}
  return storage.lb.grid_hand
end

function grid_order.set_hand(player, hand)
  if hand then
    hand.folder = folders.clean(hand.folder)
  end
  hands()[player.index] = hand
end

local function holds(player, hand)
  local cursor = player.cursor_stack
  if not (cursor and cursor.valid_for_read) then
    return false
  end
  return (hand.id and cursor.name == "blueprint") or (hand.path and cursor.name == "blueprint-book") or false
end

-- What is in the player's hand, while it still is. (`swapped`: the game has just swapped it with the slot clicked, see control.lua's
-- on_gui_inventory_action, so the hand holds what was in the slot: what was taken up before is still the one put down.)
function grid_order.hand(player, swapped)
  local hand = hands()[player.index]
  if not hand then
    return nil
  end
  local cursor = player.cursor_stack
  if swapped then
    return cursor and cursor.valid_for_read and (cursor.name == "blueprint" or cursor.name == "blueprint-book") and hand or nil
  end
  -- (a blueprint given by the mod is held only in the hand, put away it is gone: one that is not such a blueprint was put down)
  if not (holds(player, hand) and (hand.path or player.cursor_stack_temporary)) then
    return nil
  end
  return hand
end

-- After a change of what the hand holds: whether a blueprint or folder of the icon view was in it and is put away (the hand empty, or something
-- else taken). Then it is forgotten. (A hand that holds another blueprint may be the game's swap of a click on a slot: kept for that click.)
function grid_order.hand_put_away(player)
  local hand = hands()[player.index]
  if not hand then
    return false
  end
  local cursor = player.cursor_stack
  if cursor and cursor.valid_for_read and (cursor.name == "blueprint" or cursor.name == "blueprint-book") then
    -- (not redrawn now: the click on a slot that the game's swap is part of comes after this, and needs the slot it clicked)
    return false
  end
  hands()[player.index] = nil
  return true
end

-- A folder renamed or moved (`from` to `to`): the slots inside it and below it go with it, and its own slot in the folder it was in is let go
-- unless it stays there.
function grid_order.folder_moved(from, to)
  from, to = folders.clean(from), folders.clean(to)
  local all = orders()
  local moved = {}
  for path, list in pairs(all) do
    local now = folders.moved(path, from, to)
    if now and now ~= path then
      moved[#moved + 1] = { path, now, list }
    end
  end
  for _, entry in ipairs(moved) do
    all[entry[1]] = nil
    all[entry[2]] = entry[3]
  end
  local from_steps, to_steps = folders.split(from), folders.split(to)
  local from_parent, to_parent = folders.join(from_steps, #from_steps - 1), folders.join(to_steps, #to_steps - 1)
  local old_key, new_key = grid_order.folder_key(from_steps[#from_steps] or ""), grid_order.folder_key(to_steps[#to_steps] or "")
  local list = all[folders.clean(from_parent)]
  local slot = list and list[old_key]
  if list then
    list[old_key] = nil
  end
  if slot and folders.clean(from_parent) == folders.clean(to_parent) then
    list[new_key] = slot
  end
end

return grid_order
