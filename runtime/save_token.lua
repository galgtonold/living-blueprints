-- A token of this save, written into the tags of every blueprint the mod makes. The ids of designs ("d3") are counted per save, but the
-- player's own blueprint library is shared by all their saves: a blueprint from another save carries another token, and is left alone
-- (never overwritten with this save's "d3", never taken for a placement of it).
local save_token = {}

function save_token.get()
  if not storage.lb.save_token then
    storage.lb.save_token = string.format("%x-%x", game.tick, math.random(1, 2147483647))
  end
  return storage.lb.save_token
end

-- Whether a blueprint's tags come from another save. (Tags without a token were made before tokens existed: taken as this save's.)
function save_token.foreign(tags)
  return tags ~= nil and tags.lb_save ~= nil and tags.lb_save ~= save_token.get()
end

return save_token
