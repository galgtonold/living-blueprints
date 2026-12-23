"""Factorissimo: its factory buildings in a blueprint, and blueprints placed inside a factory building.

- A blueprint taken of a factory building with machines inside builds the machines inside again where it is placed (Factorissimo copies
  them from the factory the blueprint's tag names).
- A blueprint placed on the floor inside a factory building is built there, and tracked as a placement like anywhere else.

Runs in instance t9 with `.itest/mods-misc` (Factorissimo among them), a client joined. Not part of run_all (another set of mods).

Usage: python tools/tests/factorissimo_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import os
import sys

os.environ.setdefault("LB_INSTANCE", "t9")
os.environ.setdefault("LB_MODS", "mods-misc")

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402


def lua(game, code, mod=False):
    """Runs `code` (which sets `out`) and gives back `out` as JSON (with `mod`, in this mod's own Lua state)."""
    text = game.rcon.command("/sc " + ("__living-blueprints__ " if mod else "") + "local out = nil " + code + " rcon.print(helpers.table_to_json({ v = out }))").strip()
    try:
        value = json.loads(text)
        return value.get("v") if isinstance(value, dict) else None
    except ValueError:
        raise RuntimeError(text)


def factory_at(game, x, y):
    """The factory whose building stands at (x, y) on Nauvis: {id, surface, x, y} of its inside, or None."""
    return lua(game, "local b = game.surfaces.nauvis.find_entities_filtered{position = {%s, %s}, radius = 1, name = 'factory-1'}[1] "
                     "local f = b and remote.call('factorissimo', 'get_factory_by_building', b) "
                     "if f then out = {id = f.id, surface = f.inside_surface.name, x = f.inside_x, y = f.inside_y} end" % (x, y))


def inside(game, factory):
    """The names of what stands inside the factory (not Factorissimo's own parts), sorted."""
    return lua(game, "local s = game.surfaces[%s] out = {} for _, e in pairs(s.find_entities_filtered{area = {{%s, %s}, {%s, %s}}}) do "
                     "local n = e.type == 'entity-ghost' and ('ghost:' .. e.ghost_name) or e.name "
                     "if not n:find('factory') and e.type ~= 'character' then out[#out + 1] = n end end table.sort(out)"
               % (json.dumps(factory["surface"]), factory["x"] - 14, factory["y"] - 14, factory["x"] + 14, factory["y"] + 14)) or []


def build_factory(game, x, y):
    lua(game, "game.surfaces.nauvis.create_entity{name = 'factory-1', position = {%s, %s}, force = 'player', raise_built = true}" % (x, y))
    return t.wait_until(lambda: factory_at(game, x, y), 10)


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        game.call("reset_all")
        game.call("clear_area", 0, 0, 120, 60)

        # ---- a blueprint of a factory building with a machine inside
        source = build_factory(game, 20.5, 20.5)
        t.check("a factory building is built, with its inside", bool(source), source)
        lua(game, "local s = game.surfaces[%s] "
                  "s.create_entity{name = 'assembling-machine-1', position = {%s, %s}, force = 'player', raise_built = true, recipe = 'iron-gear-wheel'} "
                  "s.create_entity{name = 'wooden-chest', position = {%s, %s}, force = 'player', raise_built = true}"
            % (json.dumps(source["surface"]), source["x"] - 3.5, source["y"] - 3.5, source["x"] + 2.5, source["y"] + 2.5))
        t.check("with a machine and a chest inside", inside(game, source) == ["assembling-machine-1", "wooden-chest"], inside(game, source))
        # A port joined by a chest outside and one inside (w1: outside at -4.5, -2.5 from the building, inside at -15.5, -9.5 from the floor's
        # middle), set to move items inwards every 180 ticks (its settings, which Factorissimo keeps by port and kind).
        lua(game, "game.surfaces.nauvis.create_entity{name = 'iron-chest', position = {16, 18}, force = 'player', raise_built = true} "
                  "game.surfaces[%s].create_entity{name = 'iron-chest', position = {%s, %s}, force = 'player', raise_built = true}"
            % (json.dumps(source["surface"]), source["x"] - 15.5, source["y"] - 9.5))
        # (Factorissimo's storage is read and set in its own Lua state)
        fs = lambda code: game.rcon.command("/sc __factorissimo-2-notnotmelon__ local out = nil " + code + " rcon.print(helpers.table_to_json({ v = out }))")
        port = lambda fid: (lambda v: v.get("v") if isinstance(v, dict) else None)(json.loads(fs(
            "local f = storage.factories[%d] local s = f and f.connection_settings and f.connection_settings.w1 "
            "out = s and s.chest and {mode = s.chest.mode, delay = s.chest.delay} or nil" % fid).strip() or "{}"))
        joined = t.wait_until(lambda: port(source["id"]), 10)
        fs("local s = storage.factories[%d].connection_settings.w1.chest s.mode = 1 s.delay = 180" % source["id"])
        t.check("the port between the chests is joined, and set inwards every 180 ticks", port(source["id"]) == {"mode": 1, "delay": 180},
                (joined, port(source["id"])))
        game.call("capture", "fsfactory", 10, 10, 31, 31)
        game.run("game.players[1].teleport({x=60, y=5})")
        game.call("give", "fsfactory")
        game.call("place_from_cursor", 70.5, 20.5, 0)
        placed = t.wait_until(lambda: factory_at(game, 70.5, 20.5) or lua(game, "out = #game.surfaces.nauvis.find_entities_filtered{area = {{55, 5}, {90, 40}}, ghost_name = 'factory-1'}"), 10)
        lua(game, "for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{area = {{55, 5}, {90, 40}}, type = 'entity-ghost'}) do g.revive{raise_revive = true} end")
        copy = t.wait_until(lambda: factory_at(game, 70.5, 20.5), 10)
        t.check("placed, the blueprint builds a factory building", bool(copy), (placed, copy))
        if copy:
            got = t.wait_until(lambda: inside(game, copy) or None, 15)
            t.check("and the machine and the chest inside it", got and {"assembling-machine-1", "wooden-chest"} <= {n.replace("ghost:", "") for n in got},
                    got)
            t.check("and its port keeps its settings: inwards, every 180 ticks", t.wait_until(lambda: port(copy["id"]) == {"mode": 1, "delay": 180}, 10),
                    port(copy["id"]))
        placement = t.wait_until(lambda: [i for i in game.call("instances") if i["definition"] == "fsfactory"], 6)
        t.check("the placed factory building is a placement with nothing in conflict (Factorissimo's own parts around it are not taken for others)",
                placement and len(placement) == 1 and game.call("instance", placement[0]["id"])["conflicts"] == [],
                placement and game.call("instance", placement[0]["id"]))
        # The production report counts what is inside: the machine makes gears from plates (at its full speed, one gear a second).
        report = game.call("production")
        gears = sum(rate for key, rate in (report.get("produced") or {}).items() if "iron-gear-wheel" in key)
        plates = sum(rate for key, rate in (report.get("consumed") or {}).items() if "iron-plate" in key)
        t.check("the production report counts the machine inside the factory: gears made, plates used",
                abs(gears - 1.0) < 0.05 and abs(plates - 2.0) < 0.1 and report.get("machines", 0) >= 1, report)
        game.run("game.players[1].clear_cursor()")

        # ---- opened in the editor: its factory building has what is inside, and saving keeps it
        t.check("the blueprint opens in the editor", game.call("lab_open_player", "fsfactory").get("ok") is True)
        def lab_factory():
            return lua(game, "local s = game.surfaces['living-blueprints-lab'] "
                             "local b = s.find_entities_filtered{name = 'factory-1'}[1] "
                             "local f = b and remote.call('factorissimo', 'get_factory_by_building', b) "
                             "if f then out = {id = f.id, surface = f.inside_surface.name, x = f.inside_x, y = f.inside_y} end")
        in_lab = t.wait_until(lab_factory, 10)
        t.check("its factory building stands in the editor with a floor of its own", bool(in_lab), in_lab)
        if in_lab:
            got = t.wait_until(lambda: inside(game, in_lab) or None, 10)
            t.check("with the machine and the chest inside", got and {"assembling-machine-1", "wooden-chest"} <= {n.replace("ghost:", "") for n in got},
                    got)
        saved = game.call("lab_commit_player")
        t.check("saved", "error" not in saved, saved)
        game.run("game.players[1].teleport({x=60, y=5}, 'nauvis')")
        game.call("give", "fsfactory")
        game.call("place_from_cursor", 70.5, 40.5, 0)
        lua(game, "for _, g in pairs(game.surfaces.nauvis.find_entities_filtered{area = {{55, 25}, {90, 60}}, type = 'entity-ghost'}) do g.revive{raise_revive = true} end")
        again = t.wait_until(lambda: factory_at(game, 70.5, 40.5), 10)
        got = again and t.wait_until(lambda: inside(game, again) or None, 15)
        def gears_made():
            report = game.call("production")
            return sum(rate for key, rate in (report.get("produced") or {}).items() if "iron-gear-wheel" in key)
        t.check("saved from the editor, the report still counts what is inside (both placements)",
                bool(t.wait_until(lambda: abs(gears_made() - 2.0) < 0.1, 6)), game.call("production"))
        t.check("saved from the editor, it still builds what is inside", got and {"assembling-machine-1", "wooden-chest"} <= {n.replace("ghost:", "") for n in got},
                got)
        game.run("game.players[1].clear_cursor()")

        # ---- a blueprint placed inside a factory building
        game.call("clear_area", 0, 40, 30, 60)
        game.call("place", "wooden-chest", 2.5, 42.5, 0)
        game.call("place", "transport-belt", 3.5, 42.5, 4)
        game.call("capture", "fschest", 0, 40, 8, 46)
        lua(game, "game.players[1].teleport({%s, %s}, %s)" % (source["x"], source["y"] + 4, json.dumps(source["surface"])))
        game.call("give", "fschest")
        before = len(game.call("instances"))
        result = game.call("place_from_cursor", source["x"] - 6.5, source["y"] + 6.5, 0)
        made = t.wait_until(lambda: len(game.call("instances")) > before, 6)
        t.check("a blueprint placed inside a factory building is built there", "wooden-chest" in [n.replace("ghost:", "") for n in inside(game, source)],
                (result, inside(game, source)))
        t.check("and tracked as a placement", bool(made), game.call("instances"))
        game.run("game.players[1].clear_cursor()")

        # ---- a larger one, and one that reaches over the factory's wall
        lua(game, "game.players[1].teleport({x = 10, y = 50}, 'nauvis')")
        game.call("clear_area", 0, 40, 30, 60)
        for i in range(8):
            game.call("place", "transport-belt", 1.5 + i, 52.5, 4)
        game.call("place", "assembling-machine-1", 4.5, 55.5, 0, "iron-gear-wheel")
        game.call("place", "small-electric-pole", 0.5, 54.5, 0)
        game.call("place", "inserter", 4.5, 53.5, 0)
        game.call("capture", "fsline", 0, 50, 10, 58)
        def wipe():
            # (the placements of earlier pastes here are let go of too: a paste where one stood is that one again)
            for instance in game.call("instances"):
                if instance["definition"] in ("fsline", "fschest"):
                    game.call("drop_instance", instance["id"])
            lua(game, "local s = game.surfaces[%s] for _, e in pairs(s.find_entities_filtered{area = {{%s, %s}, {%s, %s}}}) do "
                      "if not e.name:find('factory') and not e.name:find('^lb%%-') and e.type ~= 'character' then e.destroy() end end"
                % (json.dumps(source["surface"]), source["x"] - 14, source["y"] - 14, source["x"] + 14, source["y"] + 14))
        wipe()
        for label, x, y in (("in the middle", source["x"] - 2, source["y"] - 6), ("over the wall", source["x"] + 10, source["y"] - 6)):
            wipe()
            lua(game, "game.players[1].teleport({%s, %s}, %s)" % (source["x"], source["y"] + 4, json.dumps(source["surface"])))
            game.call("give", "fsline")
            before = len(game.call("instances"))
            result = game.call("place_from_cursor", x, y, 0)
            game.wait_ticks(90)
            got = [n.replace("ghost:", "") for n in inside(game, source) if not n.startswith("lb-")]
            # (over the wall, the belt that would stand on it is left out, as the game leaves out what cannot stand)
            t.check("a larger blueprint placed %s is built" % label, got.count("transport-belt") >= (8 if label == "in the middle" else 7)
                    and "assembling-machine-1" in got, (result, got))
            t.check("and tracked (%s)" % label, len(game.call("instances")) > before, [i["definition"] for i in game.call("instances")])
            game.run("game.players[1].clear_cursor()")
            lua(game, "local s = game.surfaces[%s] for _, e in pairs(s.find_entities_filtered{area = {{%s, %s}, {%s, %s}}}) do "
                      "if not e.name:find('factory') and e.type ~= 'character' then e.destroy() end end"
                % (json.dumps(source["surface"]), source["x"] - 14, source["y"] - 14, source["x"] + 14, source["y"] + 14))
        # ---- with grid snapping, plain and absolute
        for label, snap in (("snapped to a grid", {"x": 10, "y": 8}), ("snapped absolutely", {"x": 10, "y": 8, "absolute": True, "rx": 0, "ry": 0})):
            wipe()
            game.call("snap_set", "fsline", snap)
            lua(game, "game.players[1].teleport({%s, %s}, %s)" % (source["x"], source["y"] + 4, json.dumps(source["surface"])))
            game.call("give", "fsline")
            before = len(game.call("instances"))
            result = game.call("place_from_cursor", source["x"] - 2, source["y"] - 6, 0)
            game.wait_ticks(90)
            got = [n.replace("ghost:", "") for n in inside(game, source) if not n.startswith("lb-")]
            t.check("%s, it is built inside" % label, got.count("transport-belt") >= 8, (result, got))
            t.check("and tracked (%s)" % label, len(game.call("instances")) > before, [i["definition"] for i in game.call("instances")])
            game.run("game.players[1].clear_cursor()")
        # ---- through the remote view (the character stays outside)
        wipe()
        lua(game, "game.players[1].teleport({x = 10, y = 50}, 'nauvis')")
        game.call("snap_set", "fsline", False)
        game.call("give", "fsline")
        lua(game, "game.players[1].set_controller{type = defines.controllers.remote, surface = %s, position = {%s, %s}}"
            % (json.dumps(source["surface"]), source["x"], source["y"]))
        before = len(game.call("instances"))
        result = game.call("place_from_cursor", source["x"] + 3, source["y"] + 5, 0)
        game.wait_ticks(90)
        got = [n.replace("ghost:", "") for n in inside(game, source) if not n.startswith("lb-")]
        t.check("through the remote view, it is built inside", got.count("transport-belt") >= 8,
                (result, got, lua(game, "out = {game.players[1].surface.name, game.players[1].controller_type}")))
        t.check("and tracked (remote view)", len(game.call("instances")) > before, [i["definition"] for i in game.call("instances")])
        lua(game, "game.players[1].clear_cursor() game.players[1].exit_remote_view()")
    finally:
        rcon.close()
        t.stop_server()
        pt.stop_client()
    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
