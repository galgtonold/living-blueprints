-- Deterministic serialisation of plain Lua values.
-- Two states are considered equal when their canonical strings are equal.
local canonical = {}

-- (writes into `out` with a count kept by hand, and looks at a table's keys once: this runs for every part of a design at every sync)
local format = string.format

local function serialise(value, out, n)
  local kind = type(value)
  if kind == "nil" then
    n = n + 1
    out[n] = "nil"
  elseif kind == "boolean" then
    n = n + 1
    out[n] = value and "true" or "false"
  elseif kind == "number" then
    n = n + 1
    -- (twelve digits: a count of a million and one differs from a million, and a position far out keeps its half tile; the noise of arithmetic,
    -- 2.4999999999999996 for 2.5, does not count)
    out[n] = format("%.12g", value)
  elseif kind == "string" then
    n = n + 1
    out[n] = format("%q", value)
  elseif kind == "table" then
    local count = 0
    local all_text = true
    local keys = {}
    for key in pairs(value) do
      count = count + 1
      keys[count] = key
      all_text = all_text and type(key) == "string"
    end
    local sequence = #value
    if sequence == count then
      n = n + 1
      out[n] = "["
      for i = 1, sequence do
        n = serialise(value[i], out, n)
        n = n + 1
        out[n] = ","
      end
      n = n + 1
      out[n] = "]"
    else
      if all_text then
        table.sort(keys) -- (the same order as by tostring, without the closure and a text made for each comparison)
      else
        table.sort(keys, function(a, b)
          return tostring(a) < tostring(b)
        end)
      end
      n = n + 1
      out[n] = "{"
      for _, key in ipairs(keys) do
        n = n + 1
        out[n] = tostring(key) .. "="
        n = serialise(value[key], out, n)
        n = n + 1
        out[n] = ","
      end
      n = n + 1
      out[n] = "}"
    end
  else
    error("cannot canonicalise value of type " .. kind)
  end
  return n
end

function canonical.of(value)
  local out = {}
  serialise(value, out, 0)
  return table.concat(out)
end

return canonical
