"""Finding copies of a blueprint that stand in the world without being placements of it (runtime/placements/copies.lua, runtime/gui/copies.lua).

A small blueprint is built and copied around from a plain blueprint the game places: as it is, turned, flipped, as ghosts only, with a part
missing and a recipe changed, and one copy that is a placement already. The search is started with the editor's button; the window must list
the unlinked copies, and linking one must make it a placement that builds and removes nothing.

A windowed client joins the headless server, so the editor and the window are a real player's.
Usage: python tools/tests/copies_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import os
import sys

import integration_test as t
import player_test as pt

AREA = (695, 95, 960, 115)
# The design: two gear machines fed by inserters from a belt, a chest, a pole.
PARTS = [
    ("assembling-machine-2", 702.5, 102.5, 0, "iron-gear-wheel"),
    ("assembling-machine-2", 708.5, 102.5, 0, "iron-gear-wheel"),
    ("inserter", 702.5, 104.5, 0, None),
    ("inserter", 708.5, 104.5, 0, None),
    ("small-electric-pole", 705.5, 102.5, 0, None),
    ("wooden-chest", 705.5, 104.5, 0, None),
] + [("transport-belt", x + 0.5, 105.5, 4, None) for x in range(701, 711)]
SOURCE = (700, 100, 712, 107)

# Where the plain blueprint is placed: x, y, direction, flipped, revived (False: ghosts left as they are).
PASTES = {
    "as it is": (736, 104, 0, False, True),
    "turned": (766, 104, 4, False, True),
    "flipped": (796, 104, 0, True, True),
    "damaged": (826, 104, 0, False, True),
    "tracked": (856, 104, 0, False, True),
    "ghosts": (916, 104, 0, False, False),
}


def paste_all(game):
    """Places the plain blueprint of the source area at each paste spot (as a script, so the mod does not adopt it)."""
    lines = []
    for x, y, direction, flipped, revive in PASTES.values():
        lines.append("do local made = inv[1].build_blueprint{surface = s, force = 'player', position = {%g, %g}, direction = %d, "
                     "flip_horizontal = %s, build_mode = defines.build_mode.superforced, skip_fog_of_war = false} "
                     "%s n = n + #made end" % (x, y, direction, "true" if flipped else "false",
                                               "for _, g in pairs(made) do if g.valid then g.revive() end end" if revive else ""))
    out = game.run(
        "local s = game.surfaces.nauvis local inv = game.create_inventory(1) inv[1].set_stack('blueprint') "
        "inv[1].create_blueprint{surface = s, force = 'player', area = {{%g, %g}, {%g, %g}}} local n = 0 %s inv.destroy() rcon.print(tostring(n))"
        % (SOURCE[0], SOURCE[1], SOURCE[2], SOURCE[3], " ".join(lines)))
    return out.strip()


def count_in(game, x1, y1, x2, y2, ghosts=False):
    """The player force's buildings (or ghosts) in an area."""
    return int(game.run("local n = 0 for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{area = {{%g, %g}, {%g, %g}}, force = 'player'}) do "
                        "if (e.type == 'entity-ghost') == %s then n = n + 1 end end rcon.print(tostring(n))"
                        % (x1, y1, x2, y2, "true" if ghosts else "false")).strip())


def near(match, x, radius=14):
    return abs(match["x"] - x) <= radius


SCALE_AREA = (1000, 200, 1640, 560)


def scale(game, design):
    """How long a search takes in a large base: the blueprint pasted ~150 times and 2000 lone gear machines about (LB_COPIES_SCALE=1)."""
    import time
    x1, y1, x2, y2 = SCALE_AREA
    game.run("local s = game.surfaces.nauvis s.request_to_generate_chunks({%g, %g}, 14) s.force_generate_chunk_requests() "
             "for _, e in pairs(s.find_entities_filtered{area = {{%g, %g}, {%g, %g}}}) do if e.valid and e.type ~= 'character' then e.destroy() end end"
             % ((x1 + x2) / 2, (y1 + y2) / 2, x1, y1, x2, y2))
    game.run("local s = game.surfaces.nauvis local tiles = {} for x = %d, %d do for y = %d, %d do tiles[#tiles + 1] = {name = 'grass-1', "
             "position = {x, y}} end end s.set_tiles(tiles)" % (x1, x2, y1, y2))
    out = game.run(
        "local s = game.surfaces.nauvis local inv = game.create_inventory(1) inv[1].set_stack('blueprint') "
        "inv[1].create_blueprint{surface = s, force = 'player', area = {{%g, %g}, {%g, %g}}} local n = 0 "
        "for gx = 0, 14 do for gy = 0, 9 do local made = inv[1].build_blueprint{surface = s, force = 'player', position = {%g + gx * 20, %g + gy * 18}, "
        "direction = (gx %% 4) * 4, build_mode = defines.build_mode.superforced} for _, g in pairs(made) do if g.valid then g.revive() end end "
        "n = n + 1 end end inv.destroy() "
        "for i = 0, 1999 do local x = %g + 320 + (i %% 50) * 6 local y = %g + math.floor(i / 50) * 8 "
        "local m = s.create_entity{name = 'assembling-machine-2', position = {x + 0.5, y + 0.5}, force = 'player'} if m then m.set_recipe('iron-gear-wheel') end "
        "s.create_entity{name = 'inserter', position = {x + 0.5, y + 2.5}, force = 'player'} end rcon.print(tostring(n))"
        % (SOURCE + (x1 + 10, y1 + 10, x1, y1)))
    machines = game.run("rcon.print(tostring(game.surfaces.nauvis.count_entities_filtered{name = 'assembling-machine-2', force = 'player'}))").strip()
    started = time.perf_counter()
    found = game.call("copies_search", design)
    took = time.perf_counter() - started
    looks = max(1, found.get("looks", 0))
    in_scale = [m for m in found["matches"] if x1 <= m["x"] <= x2]
    print("  scale: %s pastes, %s gear machines in the world, %d places, %d looks, %.2f s in all, %.1f us a look, %d copies found there"
          % (out.strip(), machines, found["places"], looks, took, 1e6 * took / looks, len(in_scale)))
    t.check("in a large base every pasted copy is found", len(in_scale) == 150, len(in_scale))
    game.call("clear_area", *SCALE_AREA)


def main() -> int:
    with pt.joined_game() as game:
        game.call("ensure_character")
        game.run("game.players[1].teleport({x = 20, y = 20})")
        game.call("clear_area", *AREA)
        # (plain ground with nothing on it: trees or rocks would keep the pasted ghosts from being built)
        game.run("local s = game.surfaces.nauvis local a = {{%g, %g}, {%g, %g}} s.request_to_generate_chunks({%g, %g}, 6) "
                 "s.force_generate_chunk_requests() for _, e in pairs(s.find_entities_filtered{area = a, force = 'player', invert = true}) do "
                 "e.destroy() end local tiles = {} for x = a[1][1], a[2][1] do for y = a[1][2], a[2][2] do tiles[#tiles + 1] = "
                 "{name = 'grass-1', position = {x, y}} end end s.set_tiles(tiles)" % (AREA + ((AREA[0] + AREA[2]) / 2, (AREA[1] + AREA[3]) / 2)))
        for name, x, y, direction, recipe in PARTS:
            game.call("place", name, x, y, direction, recipe) if recipe else game.call("place", name, x, y, direction)
        design = game.call("create_design", "Gear pair", *SOURCE)["id"]
        built = paste_all(game)
        t.check("the plain blueprint is placed six times", built not in ("", "0"), built)

        # the damaged copy: an inserter gone, one machine making something else
        dx = PASTES["damaged"][0]
        game.run("local s = game.surfaces.nauvis local i = s.find_entities_filtered{area = {{%g, 95}, {%g, 115}}, name = 'inserter'} i[1].destroy() "
                 "local m = s.find_entities_filtered{area = {{%g, 95}, {%g, 115}}, name = 'assembling-machine-2'} m[1].set_recipe('copper-cable')"
                 % (dx - 14, dx + 14, dx - 14, dx + 14))

        # ---- the search as a whole, without the window
        found = game.call("copies_search", design)
        matches = found["matches"]
        print("  search: %d places looked at, %d ticks, %d copies" % (found["places"], found["ticks"], len(matches)))
        if os.environ.get("LB_COPIES_PROBE"):
            # (why a copy is missed: every place its parts suggest, scored whole, see copies.explain)
            for label in PASTES:
                x = PASTES[label][0]
                print("  ==", label, json.dumps(game.call("copies_explain", design, x - 14, 95, x + 14, 115), indent=1)[:3500])
        for label, (x, _, _, _, _) in list(PASTES.items()) + [("source", (706, 0, 0, 0, 0))]:
            got = [m for m in matches if near(m, x)]
            t.check("the copy %s is found once" % label, len(got) == 1, (label, got))
        exact = [m for m in matches if m["score"] > 0.999]
        t.check("the copies as they are, turned, flipped, as ghosts and the source are all fully alike", len(exact) == 6,
                [(m["x"], m["score"]) for m in matches])
        turned = [m for m in matches if near(m, PASTES["turned"][0])]
        flipped = [m for m in matches if near(m, PASTES["flipped"][0])]
        t.check("the turned copy is found turned", turned and turned[0]["rotation"] in (1, 3) and not turned[0]["mirror"], turned)
        t.check("the flipped copy is found flipped (or as the same shape turned half round)", flipped and (flipped[0]["mirror"]
                or flipped[0]["rotation"] == 2), flipped)
        damaged = [m for m in matches if near(m, dx)]
        t.check("the damaged copy scores less, with one part missing and one different",
                damaged and 0.8 <= damaged[0]["score"] < 0.99 and damaged[0]["missing"] == 1 and damaged[0]["different"] == 1, damaged)

        # ---- one copy is a placement already: it is not offered
        tracked = [m for m in matches if near(m, PASTES["tracked"][0])][0]
        game.call("track", design, tracked["x"], tracked["y"], tracked["rotation"])
        before = len(game.call("instances"))

        # ---- the editor's button, the window
        game.call("lab_open_player", design)
        # (the test's open leaves the panel to the caller, as editor_test does)
        game.call("rebuild_banner")
        t.check("the editor shows the find copies button", game.call("gui_count", "lb-banner", "lb-find-copies")["count"] == 1)
        game.call("gui_act", "lb-banner", "lb-find-copies", "click")
        t.check("the window opens when the search is done", t.wait_until(lambda: game.call("copies_listed").get("open"), 30),
                game.call("copies_listed"))
        listed = game.call("copies_listed")
        rows = listed["matches"]
        t.check("it lists the six unlinked copies, not the placement", len(rows) == 6 and not any(near(m, PASTES["tracked"][0]) for m in rows),
                rows)
        t.check("the best copies come first", rows == sorted(rows, key=lambda m: -m["score"]), [m["score"] for m in rows])
        t.check("the first copy is shown, framed on the map", listed["selected"] == 1 and listed["highlighted"], listed)
        t.check("with a camera", game.call("gui_count", "lb-copies", "lb-copies-view")["count"] == 1)

        # ---- linking the damaged copy: a placement, and nothing is built or removed there
        index = next(i for i, m in enumerate(rows, 1) if near(m, dx))
        game.call("gui_act", "lb-copies", "lb-copies-pick-%d" % index, "click")
        t.check("clicking a row shows that copy", game.call("copies_listed")["selected"] == index)
        standing, planned = count_in(game, dx - 14, 95, dx + 14, 115), count_in(game, dx - 14, 95, dx + 14, 115, ghosts=True)
        game.call("gui_act", "lb-copies", "lb-copies-link", "click")
        after = game.call("instances")
        t.check("linking makes it a placement", len(after) == before + 1, after)
        new = [i for i in after if i["definition"] == design and abs(i["anchor"]["x"] - dx) <= 14]
        t.check("of the blueprint, where the copy stands", len(new) == 1, after)
        if new:
            synced = game.call("sync_instance", new[0]["id"])
            game.wait_ticks(90)
            t.check("its check builds and removes nothing", standing > 10 and not synced.get("actions") and count_in(game, dx - 14, 95, dx + 14, 115) == standing
                    and count_in(game, dx - 14, 95, dx + 14, 115, ghosts=True) == planned, (synced, standing, planned))
        rows = game.call("copies_listed")["matches"]
        t.check("the linked copy leaves the list", len(rows) == 5 and not any(near(m, dx) for m in rows), rows)

        # ---- not a copy: off the list, nothing changes
        game.call("gui_act", "lb-copies", "lb-copies-skip", "click")
        t.check("a copy put aside leaves the list", len(game.call("copies_listed")["matches"]) == 4)
        t.check("and is not linked", len(game.call("instances")) == before + 1)

        # ---- closing: the window and the frame on the map go
        game.call("gui_act", "lb-copies", "lb-copies-close", "click")
        t.check("closing takes the window and its state away", not game.call("copies_listed").get("open")
                and game.call("gui_count", "lb-copies", "lb-copies-view")["window"] is False)

        # ---- a second search leaves out what is linked now
        again = game.call("copies_search", design)["matches"]
        t.check("a later search no longer offers the linked copies", len(again) == 5 and not any(near(m, dx) for m in again),
                [(m["x"], m["score"]) for m in again])

        if os.environ.get("LB_COPIES_SCALE"):
            scale(game, design)

        game.call("discard_player")
        game.rcon.command("/c __living-blueprints__ for id, i in pairs(storage.lb.instances) do if i.definition == '%s' then "
                          "storage.lb.instances[id] = nil end end" % design)
        game.call("clear_area", *AREA)
    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
