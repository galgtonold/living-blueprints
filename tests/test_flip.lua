-- Flipped placements: the direction the game gives each kind of part when a blueprint is flipped (left to right; top to bottom is that and a
-- half turn, see core/expand.lua). Rails are checked against a model of their pieces by the ends they lead out of, taken from the game's rail
-- pictures, not against the table in expand.
return function(check, assert_equal)
  local expand = require("core.expand")

  local function flipped(name, direction, quarter_turns)
    return expand.placed_direction({ name = name, direction = direction }, quarter_turns or 0, true)
  end
  local function turned(name, direction, quarter_turns)
    return expand.placed_direction({ name = name, direction = direction }, quarter_turns or 0, false)
  end

  -- The two ends of a track piece, as the sixteen directions in which the track leaves it (a straight track north: south and north). From the
  -- pictures: the curve "north" has its straight end below and bends to the north-north-west; "north-east" bends to the north-north-east;
  -- the short curve "north" leaves to the south-south-east and the north-west; the half diagonal "north" runs north-north-west.
  local ENDS_AT_NORTH = {
    ["curved-rail-a"] = { [0] = { 8, 15 }, [2] = { 8, 1 } },
    ["curved-rail-b"] = { [0] = { 7, 14 }, [2] = { 9, 2 } },
    ["half-diagonal-rail"] = { [0] = { 15, 7 }, [2] = { 1, 9 } },
    ["straight-rail"] = { [0] = { 0, 8 }, [2] = { 2, 10 } },
    ["legacy-curved-rail"] = { [0] = { 8, 15 }, [2] = { 8, 1 } },
  }
  local function ends(kind, direction)
    -- (the pieces facing east, south and west are those of north and north-east turned)
    local base = ENDS_AT_NORTH[kind][direction % 4]
    local turn = direction - direction % 4
    local list = { (base[1] + turn) % 16, (base[2] + turn) % 16 }
    table.sort(list)
    return list[1] .. "," .. list[2]
  end
  local function mirrored_ends(kind, direction, quarter_turns)
    local base = ENDS_AT_NORTH[kind][direction % 4]
    local turn = direction - direction % 4
    local list = {}
    for _, e in ipairs(base) do
      list[#list + 1] = ((16 - (e + turn)) + 4 * quarter_turns) % 16
    end
    table.sort(list)
    return list[1] .. "," .. list[2]
  end

  check("flip: every track piece of a flipped placement is the mirror image of its own, turned with the placement", function()
    for kind, count in pairs({ ["curved-rail-a"] = 16, ["curved-rail-b"] = 16, ["half-diagonal-rail"] = 8, ["straight-rail"] = 8,
      ["legacy-curved-rail"] = 16 }) do
      for direction = 0, count - 2, 2 do
        for quarter_turns = 0, 3 do
          local got = flipped(kind, direction, quarter_turns)
          assert_equal(got < count and got % 2 == 0, true, kind .. " " .. direction .. " is one of the directions the game reports")
          assert_equal(ends(kind, got), mirrored_ends(kind, direction, quarter_turns),
            kind .. " " .. direction .. " flipped and turned " .. quarter_turns)
        end
      end
    end
  end)

  check("flip: the curves pair up as the game's pictures show (north with north-east, east with north-west)", function()
    for _, kind in ipairs({ "curved-rail-a", "curved-rail-b", "elevated-curved-rail-a", "elevated-curved-rail-b", "legacy-curved-rail" }) do
      for from, to in pairs({ [0] = 2, [2] = 0, [4] = 14, [14] = 4, [6] = 12, [12] = 6, [8] = 10, [10] = 8 }) do
        assert_equal(flipped(kind, from), to, kind .. " " .. from .. " flipped left to right")
      end
      -- (top to bottom: the curve north, straight end below and bending left, becomes straight end above and bending left: south-west)
      assert_equal(flipped(kind, 0, 2), 10, kind .. " north flipped top to bottom")
    end
    for _, kind in ipairs({ "half-diagonal-rail", "elevated-half-diagonal-rail" }) do
      assert_equal(flipped(kind, 0), 2, kind)
      assert_equal(flipped(kind, 2), 0, kind)
      assert_equal(flipped(kind, 4), 6, kind)
      assert_equal(flipped(kind, 6), 4, kind)
      assert_equal(flipped(kind, 0, 2), 2, kind .. " top to bottom")
    end
  end)

  check("flip: straight tracks and rail pillars are reported in the first half of the directions, turned or flipped", function()
    for _, kind in ipairs({ "straight-rail", "elevated-straight-rail", "rail-support" }) do
      assert_equal(flipped(kind, 2), 6, kind .. " north-east flipped")
      assert_equal(flipped(kind, 0), 0, kind .. " north flipped")
      assert_equal(flipped(kind, 4, 2), 4, kind .. " east flipped top to bottom")
      assert_equal(turned(kind, 2, 2), 2, kind .. " north-east turned half round")
      assert_equal(turned(kind, 6, 1), 2, kind .. " south-east turned a quarter")
    end
    -- (the straight track of 1.1: along an axis either way is the same, its diagonal pieces are not)
    assert_equal(turned("legacy-straight-rail", 0, 2), 0)
    assert_equal(turned("legacy-straight-rail", 4, 2), 4)
    assert_equal(flipped("legacy-straight-rail", 2), 14)
    assert_equal(flipped("legacy-straight-rail", 6), 10)
  end)

  check("flip: a rail signal or train stop flipped stays on the right of the track, for the trains that come the other way", function()
    for _, kind in ipairs({ "rail-signal", "rail-chain-signal", "train-stop" }) do
      -- (for trains going north it stands east of the track; mirrored it stands west of it, where it is for trains going south)
      assert_equal(flipped(kind, 0), 8, kind .. " north")
      assert_equal(flipped(kind, 8), 0, kind .. " south")
      -- (for trains going east it stands south of the track, and still does when mirrored: for trains going east)
      assert_equal(flipped(kind, 4), 4, kind .. " east")
      assert_equal(flipped(kind, 12), 12, kind .. " west")
      -- (top to bottom: for trains going north, east of the track; mirrored it is still east, for trains going north)
      assert_equal(flipped(kind, 0, 2), 0, kind .. " north top to bottom")
      assert_equal(flipped(kind, 4, 2), 12, kind .. " east top to bottom")
    end
    -- (signals also stand by diagonal and half diagonal track: sixteen directions)
    assert_equal(flipped("rail-signal", 2), 6)
    assert_equal(flipped("rail-signal", 1), 7)
    assert_equal(flipped("rail-chain-signal", 15), 9)
  end)

  check("flip: flipping twice gives every kind of part back as it was", function()
    for _, kind in ipairs({ "rail-signal", "train-stop", "curved-rail-a", "curved-rail-b", "half-diagonal-rail", "straight-rail", "rail-ramp",
      "legacy-curved-rail", "legacy-straight-rail", "underground-belt", "inserter" }) do
      for direction = 0, 15 do
        local once = flipped(kind, direction)
        assert_equal(flipped(kind, once), turned(kind, direction), kind .. " " .. direction)
      end
    end
  end)

  check("flip: everything else faces the mirrored way (belts, undergrounds, ramps, inserters)", function()
    for _, kind in ipairs({ "transport-belt", "underground-belt", "loader", "inserter", "pump", "offshore-pump", "rail-ramp", "boiler" }) do
      assert_equal(flipped(kind, 4), 12, kind .. " east")
      assert_equal(flipped(kind, 0), 0, kind .. " north")
      assert_equal(flipped(kind, 4, 2), 4, kind .. " east top to bottom")
    end
  end)

  check("flip: a tank that tells two directions apart is turned a quarter by a flip (its pipes move to the other corners)", function()
    local count = expand.direction_count
    expand.direction_count = function(name)
      return name == "storage-tank" and 8 or count(name)
    end
    local ok, err = pcall(function()
      assert_equal(flipped("storage-tank", 0), 4)
      assert_equal(flipped("storage-tank", 4), 0)
      assert_equal(flipped("storage-tank", 0, 2), 4)
      assert_equal(turned("storage-tank", 4, 2), 4)
    end)
    expand.direction_count = count
    assert(ok, err)
  end)

  check("flip: a machine whose recipe needs none of its pipes faces north however its placement lies, as the game builds it", function()
    local ignores = expand.ignores_direction
    expand.ignores_direction = function(element_state)
      return element_state.name == "assembling-machine-2" and element_state.settings.recipe == "iron-gear-wheel"
    end
    local ok, err = pcall(function()
      local gears = { name = "assembling-machine-2", direction = 0, settings = { recipe = "iron-gear-wheel" } }
      local water = { name = "assembling-machine-2", direction = 0, settings = { recipe = "water-barrel" } }
      -- (top to bottom: flipped and turned half round; the game leaves the one making gear wheels north, and turns the other half round)
      assert_equal(expand.placed_direction(gears, 2, true), 0, "gears top to bottom")
      assert_equal(expand.placed_direction(gears, 1, false), 0, "gears turned")
      assert_equal(expand.placed_direction(water, 2, true), 8, "water barrels top to bottom")
    end)
    expand.ignores_direction = ignores
    assert(ok, err)
  end)

  check("flip: a flipped placement of track, signal and stop expands to the directions the game builds", function()
    local definitions = { yard = { id = "yard", name = "yard", version = 1, children = {}, elements = {
      track = { name = "straight-rail", quality = "normal", direction = 0, position = { x = 1, y = 1 }, settings = {} },
      signal = { name = "rail-signal", quality = "normal", direction = 0, position = { x = 2.5, y = 0.5 }, settings = {} },
      stop = { name = "train-stop", quality = "normal", direction = 0, position = { x = 3, y = 5 }, settings = { station = "A" } },
      curve = { name = "curved-rail-a", quality = "normal", direction = 0, position = { x = 2, y = 10 }, settings = {} },
    } } }
    local placed = expand.instance_elements(definitions, "yard", { position = { x = 100, y = 100 }, rotation = 0, mirror = true })
    assert_equal(placed.track.direction, 0)
    assert_equal(placed.signal.direction, 8)
    assert_equal(placed.signal.position.x, 97.5)
    assert_equal(placed.stop.direction, 8)
    assert_equal(placed.curve.direction, 2)
    assert_equal(placed.curve.position.x, 98)
    assert_equal(placed.stop.settings.station, "A")
    local upside = expand.instance_elements(definitions, "yard", { position = { x = 100, y = 100 }, rotation = 2, mirror = true })
    assert_equal(upside.track.direction, 0)
    assert_equal(upside.signal.direction, 0)
    assert_equal(upside.curve.direction, 10)
  end)

  check("turn and flip: an inserter's own pickup and drop spots (Bob's Adjustable Inserters) turn and flip with the placement", function()
    local definitions = { arm = { id = "arm", name = "arm", version = 1, children = {}, elements = {
      reach = { name = "inserter", quality = "normal", direction = 12, position = { x = 2.5, y = 1.5 },
        settings = { pickup_position = { -2, 0 }, drop_position = { 1.2, 0 } } },
      plain = { name = "inserter", quality = "normal", direction = 12, position = { x = 4.5, y = 1.5 }, settings = {} },
    } } }
    local function spots(transform)
      transform.position = { x = 0, y = 0 }
      local placed = expand.instance_elements(definitions, "arm", transform).reach.settings
      return placed.pickup_position[1] .. "," .. placed.pickup_position[2] .. " " .. placed.drop_position[1] .. "," .. placed.drop_position[2]
    end
    assert_equal(spots({ rotation = 0 }), "-2,0 1.2,0")
    -- (a quarter turn clockwise: west is north; as the game turns them when it builds the blueprint turned)
    assert_equal(spots({ rotation = 1 }), "0,-2 0,1.2")
    assert_equal(spots({ rotation = 2 }), "2,0 -1.2,0")
    assert_equal(spots({ rotation = 0, mirror = true }), "2,0 -1.2,0")
    assert_equal(definitions.arm.elements.reach.settings.pickup_position[1], -2)
    assert_equal(next(expand.instance_elements(definitions, "arm", { position = { x = 0, y = 0 }, rotation = 1 }).plain.settings), nil)
  end)

  check("flip: a design inside put in flipped stands as a flipped placement of it would, and flipped again in a flipped parent stands unflipped", function()
    local definitions = {
      cell = { id = "cell", name = "cell", version = 1, children = {}, elements = {
        arm = { name = "inserter", quality = "normal", direction = 4, position = { x = 1.5, y = 0.5 }, settings = {} },
        box = { name = "wooden-chest", quality = "normal", direction = 0, position = { x = 3.5, y = 2.5 }, settings = {} },
      } },
      row = { id = "row", name = "row", version = 1, elements = {}, children = {
        f = { definition = "cell", position = { x = 10, y = 4 }, rotation = 1, mirror = true },
      } },
    }
    local function spots(list, prefix)
      local out = {}
      for _, id in ipairs({ "arm", "box" }) do
        local part = list[(prefix or "") .. id]
        out[#out + 1] = id .. "@" .. part.position.x .. "," .. part.position.y .. " d" .. tostring(part.direction)
      end
      return table.concat(out, " ")
    end
    local inside = expand.local_elements(definitions, "row")
    local alone = expand.instance_elements(definitions, "cell", { position = { x = 10, y = 4 }, rotation = 1, mirror = true })
    assert_equal(spots(inside, "f/"), spots(alone), "a flipped link places its parts as a flipped placement does")
    -- (the parent placed flipped too: the two flips undo each other, and the link's turn goes the other way)
    local both = expand.instance_elements(definitions, "row", { position = { x = 0, y = 0 }, rotation = 0, mirror = true })
    local plain = expand.instance_elements(definitions, "cell", { position = { x = -10, y = 4 }, rotation = 3 })
    assert_equal(spots(both, "f/"), spots(plain), "a flipped link in a flipped parent stands unflipped")
  end)
end
