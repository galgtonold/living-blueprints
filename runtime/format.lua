-- How figures are written in the mod's windows and drawings, the same everywhere.
local format = {}

-- An amount a second (or a minute, or an hour): whole above a hundred, one decimal above one, and below one two significant digits, so
-- that a slow item says 0.033, not 0.0.
function format.rate(amount)
  if amount ~= amount or amount <= 0 then
    return "0"
  elseif amount >= 100 then
    return string.format("%d", math.floor(amount + 0.5))
  elseif amount >= 1 then
    return string.format("%.1f", amount)
  end
  local decimals = math.min(6, math.max(2, 1 - math.floor(math.log(amount, 10))))
  return string.format("%." .. decimals .. "f", amount)
end

-- A rate kept in the figures: hundredths above one tenth, and below that three significant digits, so that what a few quality modules make of a
-- legendary item (a ten-thousandth of a second) is not rounded away. Nil below a hundred-thousandth (nothing).
function format.kept(rate)
  if rate ~= rate or rate < 1e-5 then
    return nil
  elseif rate >= 0.1 then
    return math.floor(rate * 100 + 0.5) / 100
  end
  local scale = 10 ^ (2 - math.floor(math.log(rate, 10)))
  return math.floor(rate * scale + 0.5) / scale
end

return format
