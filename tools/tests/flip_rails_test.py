"""A flipped blueprint of track, signals and a train stop is one placement whose parts stand as the game flipped them.

A design holds a straight track with a rail signal, a chain signal and a train stop beside it, a curved track of both kinds, a half
diagonal and a diagonal straight track, a storage tank and an assembling machine. Its blueprint is placed flipped left to right and top
to bottom through the game's own flip (LuaPlayer::build_from_cursor with flip_horizontal / flip_vertical). Each time:

- the game's ghosts are taken as one placement, flipped, and none of them is taken away (a ghost whose direction the mod did not expect
  fell into a cluster of its own, and resolve_pending removed it);
- the placement is in order: a sync has nothing to build or take away and no conflict;
- after the sync every ghost stands as the game placed it (name, position, direction, mirrored or not).

What the game made of each part is printed, so a failure tells which direction the game gives (core/expand.lua, FLIP_TURN).
Not in run_all; standalone.

Usage: python tools/tests/flip_rails_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import sys

import integration_test as t
import player_test as pt

DESIGN = "fliprails"
# (where the design is built and captured; the flipped copies are placed further east)
X0, Y0 = 1000, 0
AREA = (X0 - 6, Y0 - 6, X0 + 44, Y0 + 16)
PLACES = (("left to right", True, False, X0 + 110.0), ("top to bottom", False, True, X0 + 190.0))
PLACE_Y = 41.0

# (No rail signals, chain signals or train stops: the game does not let a blueprint holding them be flipped at all, allows_flipping is false.)
# Builds a part at the nearest spot around (x, y) where the game lets it stand (track lies on a grid of two, signals at the track's
# joints): prints the parts that found no spot.
BUILD = """
local s = game.surfaces.nauvis local f = game.forces.player local d = defines.direction
local missing = {}
local offsets = {0, 0.5, -0.5, 1, -1, 1.5, -1.5, 2, -2, 2.5, -2.5}
local function put(name, x, y, direction, after)
  for _, dy in ipairs(offsets) do
    for _, dx in ipairs(offsets) do
      local p = {x + dx, y + dy}
      if s.can_place_entity{name=name, position=p, direction=direction, force=f} then
        local e = s.create_entity{name=name, position=p, direction=direction, force=f}
        if e then
          if after then after(e) end
          return e
        end
      end
    end
  end
  missing[#missing + 1] = name .. '@' .. x .. ',' .. y
end
local X, Y = %(x)s, %(y)s
local first = put('straight-rail', X + 1, Y + 1, d.north)
if first then
  for k = 1, 4 do s.create_entity{name='straight-rail', position={first.position.x, first.position.y + 2 * k}, direction=d.north, force=f} end
end
put('curved-rail-a', X + 10, Y + 4, d.north)
put('curved-rail-b', X + 17, Y + 4, d.northeast)
put('half-diagonal-rail', X + 24, Y + 4, d.north)
put('straight-rail', X + 30, Y + 4, d.northeast)
put('storage-tank', X + 36.5, Y + 2.5, d.north)
put('assembling-machine-2', X + 36.5, Y + 9.5, d.east, function(e) e.set_recipe('iron-gear-wheel') end)
rcon.print(table.concat(missing, ' '))
"""

GHOSTS = """
local list = {}
for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{area={{%s, %s}, {%s, %s}}, type='entity-ghost'}) do
  local ok, mirrored = pcall(function() return g.mirroring end)
  list[#list + 1] = string.format('%%s %%g,%%g d%%d%%s', g.ghost_name, g.position.x, g.position.y, g.direction, (ok and mirrored) and ' mirrored' or '')
end
table.sort(list)
rcon.print(helpers.table_to_json(list))
"""


def one_line(lua):
    """A console command is one line: the snippets above are sent with their lines joined (they hold no comments)."""
    return lua.replace("\n", " ")


def ghosts(game, at):
    text = game.run(one_line(GHOSTS % (at - 40, PLACE_Y - 25, at + 40, PLACE_Y + 25))).strip()
    return json.loads(text) if text.startswith("[") else []


def main() -> int:
    with pt.joined_game() as game:
        game.call("ensure_character")
        # (the map there made first, then grass laid over it: grass laid on ground not yet generated was water again once the game made it,
        # and the game built nothing of the flipped blueprint there)
        game.run("local s = game.surfaces.nauvis for x = %d, %d, 32 do for y = %d, %d, 32 do s.request_to_generate_chunks({x, y}, 0) end end "
                 "s.force_generate_chunk_requests()" % (X0 - 10, X0 + 272, Y0 - 10, Y0 + 112))
        game.run("local t = {} for x = %d, %d do for y = %d, %d do t[#t+1] = {name='grass-1', position={x, y}} end end "
                 "game.surfaces.nauvis.set_tiles(t)" % (X0 - 10, X0 + 240, Y0 - 10, Y0 + 80))
        game.call("clear_area", X0 - 10, Y0 - 10, X0 + 240, Y0 + 80)

        # (whether the game lets a blueprint with these parts be flipped at all)
        flippable = game.run("local o = {} for _, n in ipairs({'straight-rail', 'curved-rail-a', 'curved-rail-b', 'half-diagonal-rail', "
                             "'storage-tank', 'assembling-machine-2'}) do "
                             "o[#o+1] = n .. '=' .. tostring(prototypes.entity[n].allows_flipping) end rcon.print(table.concat(o, ' '))").strip()
        t.check("the game lets blueprints with track, tanks and machines be flipped", "false" not in flippable, flippable)

        missing = game.run(one_line(BUILD % {"x": X0, "y": Y0})).strip()
        t.check("every part of the design could be built", missing == "", missing)
        game.call("capture", DESIGN, *AREA)
        parts = game.call("definition", DESIGN)["elements"]
        names = sorted(p["name"] for p in parts)
        print("design: %d parts: %s" % (len(parts), ", ".join("%s d%s" % (p["name"], p["direction"]) for p in sorted(parts, key=lambda p: p["name"]))))
        t.check("the design holds the track, the curves, the tank and the machine",
                all(n in names for n in ("straight-rail", "curved-rail-a", "curved-rail-b",
                                         "half-diagonal-rail", "storage-tank", "assembling-machine-2")), names)
        game.call("clear_area", *AREA)

        mine = lambda: [i for i in game.call("instances") if i["definition"] == DESIGN]
        for label, horizontal, vertical, at in PLACES:
            game.run("local p = game.players[1] p.clear_cursor() p.get_main_inventory().clear() p.teleport({x=%s, y=%s}, game.surfaces.nauvis)"
                     % (at, PLACE_Y + 30))
            # (track, tanks and the machine researched: the game places no plans of buildings the force cannot make yet)
            game.run("local f = game.forces.player for _, name in ipairs({'rail', 'storage-tank', 'assembling-machine-2', 'rail-support'}) do "
                     "if f.recipes[name] then f.recipes[name].enabled = true end end")
            # (the ground where it is placed made first: an area of the map not yet generated takes no blueprint)
            game.run("local s = game.surfaces.nauvis s.request_to_generate_chunks({%s, %s}, 3) s.force_generate_chunk_requests()" % (at, PLACE_Y))
            given = game.call("give", DESIGN)
            print("in the hand:", given, game.run("local s = game.players[1].cursor_stack rcon.print(tostring(s.valid_for_read and s.is_blueprint_setup() and s.get_blueprint_entity_count()))").strip(),
                  game.run("rcon.print(tostring(game.players[1].can_build_from_cursor{position={%s, %s}, flip_horizontal=%s, flip_vertical=%s}))"
                           % (at, PLACE_Y, "true" if horizontal else "false", "true" if vertical else "false")).strip(),
                  game.run("rcon.print(tostring(game.players[1].can_build_from_cursor{position={%s, %s}}))" % (at, PLACE_Y)).strip())
            before = len(mine())
            built = game.call("place_from_cursor", at, PLACE_Y, 0, horizontal, vertical)
            game.run("game.players[1].clear_cursor()")
            # (what the game itself built, before the mod has looked at it)
            placed_by_game = ghosts(game, at)
            print("flipped %s, the game built: %s" % (label, "; ".join(placed_by_game)))
            t.check("flipped %s: the game builds every part as a ghost" % label, len(placed_by_game) == len(parts),
                    (built, len(placed_by_game), placed_by_game))

            placed = t.wait_until(lambda: len(mine()) > before, 30)
            # (the mod resolves what was placed every 30 ticks: a ghost it did not take as part of the placement is gone by then)
            game.wait_ticks(90)
            now = ghosts(game, at)
            t.check("flipped %s: one placement, no more" % label, placed and len(mine()) == before + 1, mine())
            instance = game.call("instance", mine()[-1]["id"]) if placed else {}
            t.check("flipped %s: the placement is flipped" % label, instance.get("mirror") is True, instance)
            t.check("flipped %s: no ghost was taken away" % label, now == placed_by_game,
                    {"gone": sorted(set(placed_by_game) - set(now)), "new": sorted(set(now) - set(placed_by_game))})

            plan = game.call("sync_instance", instance["id"]) if placed else {}
            t.check("flipped %s: in order, nothing to build or take away" % label,
                    placed and plan.get("actions") == [] and plan.get("conflicts") == [], plan)
            game.wait_ticks(30)
            after = ghosts(game, at)
            t.check("flipped %s: after a sync every part stands as the game placed it" % label, after == placed_by_game,
                    {"was": sorted(set(placed_by_game) - set(after)), "now": sorted(set(after) - set(placed_by_game))})
            conflicts = game.call("instance", instance["id"])["conflicts"] if placed else None
            t.check("flipped %s: no conflict" % label, conflicts == [], conflicts)
        game.call("clear_area", X0 - 10, Y0 - 10, X0 + 240, Y0 + 80)

    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
