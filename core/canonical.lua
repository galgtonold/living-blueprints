-- Deterministic serialisation of plain Lua values.
-- Two states are considered equal when their canonical strings are equal.
local canonical = {}

local function serialise(value, out)
  local kind = type(value)
  if kind == "nil" then
    out[#out + 1] = "nil"
  elseif kind == "boolean" then
    out[#out + 1] = value and "true" or "false"
  elseif kind == "number" then
    out[#out + 1] = string.format("%.6g", value)
  elseif kind == "string" then
    out[#out + 1] = string.format("%q", value)
  elseif kind == "table" then
    local count = 0
    for _ in pairs(value) do
      count = count + 1
    end
    local sequence = #value
    if sequence == count then
      out[#out + 1] = "["
      for i = 1, sequence do
        serialise(value[i], out)
        out[#out + 1] = ","
      end
      out[#out + 1] = "]"
    else
      local keys = {}
      local all_text = true
      for key in pairs(value) do
        keys[#keys + 1] = key
        all_text = all_text and type(key) == "string"
      end
      if all_text then
        table.sort(keys) -- (the same order as by tostring, without the closure and a text made for each comparison)
      else
        table.sort(keys, function(a, b)
          return tostring(a) < tostring(b)
        end)
      end
      out[#out + 1] = "{"
      for _, key in ipairs(keys) do
        out[#out + 1] = tostring(key) .. "="
        serialise(value[key], out)
        out[#out + 1] = ","
      end
      out[#out + 1] = "}"
    end
  else
    error("cannot canonicalise value of type " .. kind)
  end
end

function canonical.of(value)
  local out = {}
  serialise(value, out)
  return table.concat(out)
end

return canonical
