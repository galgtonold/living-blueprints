-- A token of this save, written into the tags of every blueprint the mod makes. The ids of designs ("d3") are counted per save, but the
-- player's own blueprint library is shared by all their saves: a blueprint from another save carries another token, and is left alone
-- (never overwritten with this save's "d3", never taken for a placement of it).
local save_token = {}

-- (the map's seed in it: the game's random numbers run the same way in every new game, so two games asking at the same tick got the same token)
local function seed()
  local nauvis = game.surfaces.nauvis or game.surfaces[1]
  return nauvis and nauvis.map_gen_settings.seed or 0
end

function save_token.get()
  if not storage.lb.save_token then
    storage.lb.save_token = string.format("%x-%x-%x", seed(), game.tick, math.random(1, 2147483647))
  end
  return storage.lb.save_token
end

-- A new uuid for a design: told apart from every other design, of this save or another, and from a design of an older copy of this save that
-- was given the same id ("d10") after the save was loaded again.
function save_token.new_uuid()
  return string.format("%x-%x-%x-%x", seed(), game.tick, math.random(0, 2147483647), math.random(0, 2147483647))
end

-- Whether a blueprint's tags come from another save. (Tags without a token were made before tokens existed: taken as this save's.)
function save_token.foreign(tags)
  return tags ~= nil and tags.lb_save ~= nil and tags.lb_save ~= save_token.get()
end

return save_token
