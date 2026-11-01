"""Modules and foundations: what the editing area and a placement do with parts that need more than the part.

- A machine with modules is built in the editing area with its modules in it, and a change of modules in the
  design reaches the placed machine (as a request, the way a blueprint pasted over it asks for them).
- A part that would be built on water gets the design's landfill under it as tile ghosts.

Usage: python tools/foundation_test.py
"""
import sys

import integration_test as t
import player_test as pt

ORIGIN = 300


def modules_in(game, x, y, surface="nauvis"):
    return game.run("local e = game.surfaces['%s'].find_entities_filtered{name='assembling-machine-2', position={x=%s,y=%s}, radius=1}[1] "
                    "local m = e and e.get_module_inventory() "
                    "rcon.print(m and (m.get_item_count('speed-module') .. '/' .. m.get_item_count('efficiency-module')) or 'none')"
                    % (surface, x, y)).strip()


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        game.run("game.surfaces.nauvis.request_to_generate_chunks({x=%d,y=%d}, 3) game.surfaces.nauvis.force_generate_chunk_requests()"
                 % (ORIGIN, ORIGIN))

        # ---- modules
        game.call("clear_area", ORIGIN - 5, ORIGIN - 5, ORIGIN + 60, ORIGIN + 40)
        def machine(x, module):
            game.run("local e = game.surfaces.nauvis.create_entity{name='assembling-machine-2', position={x=%s,y=%s}, force='player'} "
                     "e.set_recipe('iron-gear-wheel') e.get_module_inventory().insert{name='%s', count=2}" % (x, ORIGIN + 4.5, module))
        machine(ORIGIN + 4.5, "speed-module")
        first = game.call("create_design", "Module machine", ORIGIN + 3, ORIGIN + 3, ORIGIN + 8, ORIGIN + 8)["id"]
        element = game.call("definition", first)["elements"][0]
        t.check("a captured machine keeps its modules", bool(element["settings"].get("items")), element)

        game.run("game.players[1].teleport({x=%d,y=%d})" % (ORIGIN + 30, ORIGIN + 20))
        opened = game.call("lab_open_player", first)
        t.check("the module machine opens in the editing area", opened.get("ok") is True, opened)
        origin = game.call("lab_origin", first)
        found = modules_in(game, origin["x"] + element["x"], origin["y"] + element["y"], "linked-blueprints-lab")
        t.check("a part with modules is built with its modules in the editing area", found == "2/0", found)
        game.call("lab_commit_player")

        # A second design with other modules, to change the first one's.
        game.call("clear_area", ORIGIN + 20, ORIGIN - 5, ORIGIN + 60, ORIGIN + 40)
        machine(ORIGIN + 24.5, "efficiency-module")
        second = game.call("create_design", "Efficient machine", ORIGIN + 23, ORIGIN + 3, ORIGIN + 28, ORIGIN + 8)["id"]
        other = game.call("definition", second)["elements"][0]

        game.call("clear_area", ORIGIN + 20, ORIGIN - 5, ORIGIN + 60, ORIGIN + 40)
        instance = game.call("track", first, ORIGIN + 3, ORIGIN + 3, 0)["instance"]
        t.check("the placement is in order", game.call("sync_instance", instance)["conflicts"] == [])
        game.call("edit_definition", first, {"op": "replace", "element_id": element["id"], "name": other["name"],
                                             "x": element["x"], "y": element["y"], "direction": element["direction"],
                                             "settings": other["settings"]})
        plan = game.call("sync_instance", instance)
        game.wait_ticks(60)
        proxies = game.run("rcon.print(#game.surfaces.nauvis.find_entities_filtered{type='item-request-proxy', "
                           "area={{%d,%d},{%d,%d}}})" % (ORIGIN, ORIGIN, ORIGIN + 20, ORIGIN + 20)).strip()
        changed = modules_in(game, ORIGIN + 4.5, ORIGIN + 4.5)
        t.check("changing the modules in the design reaches the placed machine",
                changed == "0/2" or proxies != "0", (plan["actions"], plan["conflicts"], proxies, changed))

        # ---- foundation on water
        area = (ORIGIN + 100, ORIGIN, ORIGIN + 110, ORIGIN + 10)
        def tiles(name):
            game.run("local t = {} for x = %d, %d do for y = %d, %d do t[#t+1] = {name='%s', position={x=x,y=y}} end end "
                     "game.surfaces.nauvis.set_tiles(t)" % (area[0], area[2] - 1, area[1], area[3] - 1, name))
        game.call("clear_area", *area)
        tiles("landfill")
        game.call("place", "transport-belt", area[0] + 4.5, area[1] + 4.5, 0)
        pier = game.call("create_design", "Pier", *area)["id"]
        tile_count = game.call("tile_counts", pier)["stored"]
        t.check("the landfill under a design is part of it", tile_count >= 100, tile_count)
        game.call("clear_area", *area)
        tiles("water")
        pier_instance = game.call("track", pier, area[0], area[1], 0)["instance"]
        # The design gains a part over the water: it is built there, on the foundation the design lays.
        game.call("edit_definition", pier, {"op": "add", "element_id": "added", "name": "transport-belt",
                                            "x": 7.5, "y": 4.5, "direction": 0, "settings": {}})
        plan = game.call("sync_instance", pier_instance)
        ghosts = game.run("rcon.print(#game.surfaces.nauvis.find_entities_filtered{type='tile-ghost', area={{%d,%d},{%d,%d}}})"
                          % (area[0], area[1], area[2], area[3])).strip()
        belt = game.run("rcon.print(#game.surfaces.nauvis.find_entities_filtered{ghost_name='transport-belt', type='entity-ghost', "
                        "area={{%d,%d},{%d,%d}}})" % (area[0], area[1], area[2], area[3])).strip()
        t.check("a part over water gets the design's landfill as a foundation", ghosts != "0" and belt == "1",
                (ghosts, belt, plan["conflicts"]))

        # ---- tiles the design gains reach its placements
        tile_spot = (area[0] + 14, area[1] + 14)
        rcon.command("/c __linked-blueprints__ local d = storage.lb.definitions['%s'] "
                     "d.tiles[#d.tiles + 1] = {name = 'stone-path', x = 14, y = 14}" % pier)
        game.call("sync_instance", pier_instance)
        concrete_ghost = game.run("local n = 0 for _, e in pairs(game.surfaces.nauvis.find_entities_filtered{type='tile-ghost', "
                                  "position={x=%s, y=%s}, radius=0.5}) do if e.ghost_name == 'stone-path' then n = n + 1 end end rcon.print(n)"
                                  % (tile_spot[0] + 0.5, tile_spot[1] + 0.5)).strip()
        t.check("a tile the design gained is laid at its placement", concrete_ghost == "1", concrete_ghost)
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)

    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
