-- How figures are written in the mod's windows and drawings, the same everywhere.
local format = {}

-- An amount a second (or a minute, or an hour): whole above a hundred, one decimal above ten, two above one, and below one two significant digits, so
-- that a slow item says 0.033, not 0.0.
function format.rate(amount)
  if amount ~= amount or amount <= 0 then
    return "0"
  elseif amount >= 100 then
    return string.format("%d", math.floor(amount + 0.5))
  elseif amount >= 10 then
    return string.format("%.1f", amount)
  elseif amount >= 1 then
    return string.format("%.2f", amount)
  end
  local decimals = math.min(6, math.max(2, 1 - math.floor(math.log(amount, 10))))
  return string.format("%." .. decimals .. "f", amount)
end

return format
