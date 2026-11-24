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
-- legendary item (a ten-thousandth of a second, and far less of an item that scrap gives one time in a hundred) is not rounded away. Nil below
-- a hundred-millionth (nothing: what is left of the solver's sums).
function format.kept(rate)
  if rate ~= rate or rate < 1e-8 then
    return nil
  elseif rate >= 0.1 then
    return math.floor(rate * 100 + 0.5) / 100
  end
  local scale = 10 ^ (2 - math.floor(math.log(rate, 10)))
  return math.floor(rate * scale + 0.5) / scale
end

-- An amount a second as it reads best at a glance, two significant digits: "2.5/s" from one a second, "6.0/min" from one a minute, and below that
-- how long one takes, "every 11 h" (what quality modules make of a legendary item is a ten-thousandth of a second: 0.00010/s is hard to read).
-- A string, or a localised string for "every".
local function two(value)
  if value >= 10 then
    return string.format("%d", math.floor(value + 0.5))
  end
  return string.format("%.1f", value)
end
function format.readable(rate)
  if rate ~= rate or rate <= 0 then
    return "0"
  elseif rate >= 1 then
    return format.rate(rate) .. "/s"
  elseif rate >= 1 / 60 then
    return two(rate * 60) .. "/min"
  end
  local seconds = 1 / rate
  local span
  if seconds < 3600 then
    span = two(seconds / 60) .. " min"
  elseif seconds < 86400 * 2 then
    span = two(seconds / 3600) .. " h"
  else
    span = two(seconds / 86400) .. " d"
  end
  return { "lb.every", span }
end

-- An amount a second too small to read in the unit chosen (less than a tenth of one): in the largest unit in which it is one or more, with that unit
-- after it, "5.0/h" for a legendary item made every twelve minutes, "2.0/d" for one made twice a day.
function format.small(rate)
  if rate * 60 >= 1 then
    return two(rate * 60) .. "/min"
  elseif rate * 3600 >= 1 then
    return two(rate * 3600) .. "/h"
  end
  return two(rate * 86400) .. "/d"
end

-- An amount a second as a number in a unit (`factor`: 1 a second, 60 a minute, 3600 an hour), written by `write`; one too small to read there is
-- written in a larger unit, with that unit (see format.small).
function format.in_unit(rate, factor, write)
  local shown = rate * factor
  if shown > 0 and shown < 0.1 then
    return format.small(rate)
  end
  return write(shown)
end

-- Electric power, in the unit that suits it (W, kW, MW, GW).
function format.watts(value)
  if value >= 1e9 then
    return string.format("%.2f GW", value / 1e9)
  elseif value >= 1e6 then
    return string.format("%.2f MW", value / 1e6)
  elseif value >= 1e3 then
    return string.format("%.1f kW", value / 1e3)
  end
  return string.format("%d W", math.floor(value + 0.5))
end

return format
