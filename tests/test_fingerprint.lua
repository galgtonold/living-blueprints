-- The fingerprint of a design: the same content gives the same text whatever the ids and the place, other content another text.
return function(check, assert_equal)
  local fingerprint = require("core.fingerprint")
  local function uuid_of(id)
    return "uuid-" .. tostring(id)
  end

  local function design(shift, prefix)
    local a, b = prefix .. "1", prefix .. "2"
    return {
      id = prefix, name = "Name " .. prefix, version = 3 + shift,
      elements = {
        [a] = { name = "assembling-machine-2", quality = "normal", direction = 0, position = { x = 1.5 + shift, y = 2.5 + shift }, settings = { recipe = "iron-gear-wheel" } },
        [b] = { name = "inserter", quality = "normal", direction = 4, position = { x = 3.5 + shift, y = 2.5 + shift }, settings = {} },
      },
      wires = { { a = b, ca = 1, b = a, cb = 1 } },
      tiles = { { name = "concrete", x = 1 + shift, y = 5 + shift } },
      children = { [prefix .. "L"] = { definition = "child-" .. prefix, position = { x = 8 + shift, y = 2 + shift }, rotation = 0 } },
      params = { { id = "p1", type = "recipe", default = "iron-gear-wheel" } },
      bindings = { [a] = { sets = { "p1" } } },
      tests = { { x = 0 + shift, y = 9 + shift, name = "wooden-chest" } },
      description = "x", icons = {},
    }
  end
  local function uuids(id)
    return "same-child"
  end

  check("fingerprint: the same content with other ids, names and place is the same design", function()
    local first, second = design(0, "a"), design(10, "b")
    assert_equal(fingerprint.of(first, uuids), fingerprint.of(second, uuids))
  end)

  check("fingerprint: a changed setting, wire, tile or link makes another text", function()
    local base = fingerprint.of(design(0, "a"), uuids)
    local changed = design(0, "a")
    changed.elements.a1.settings.recipe = "copper-cable"
    assert_equal(fingerprint.of(changed, uuids) ~= base, true, "a setting")
    changed = design(0, "a")
    changed.wires = {}
    assert_equal(fingerprint.of(changed, uuids) ~= base, true, "a wire")
    changed = design(0, "a")
    changed.tiles = {}
    assert_equal(fingerprint.of(changed, uuids) ~= base, true, "a tile")
    changed = design(0, "a")
    changed.children.aL.rotation = 1
    assert_equal(fingerprint.of(changed, uuids) ~= base, true, "a link")
    changed = design(0, "a")
    changed.bindings = nil
    assert_equal(fingerprint.of(changed, uuids) ~= base, true, "a binding")
    changed = design(0, "a")
    changed.params[1].default = "copper-cable"
    assert_equal(fingerprint.of(changed, uuids) ~= base, true, "a parameter")
  end)

  check("fingerprint: a link names its design by uuid", function()
    local first, second = design(0, "a"), design(0, "b")
    assert_equal(fingerprint.of(first, uuid_of) ~= fingerprint.of(second, uuid_of), true)
    assert_equal(fingerprint.of(first, uuids), fingerprint.of(second, uuids))
  end)

  check("fingerprint: name and version do not count", function()
    local first, second = design(0, "a"), design(0, "a")
    second.name, second.version = "Other", 99
    assert_equal(fingerprint.of(first, uuids), fingerprint.of(second, uuids))
  end)
end
