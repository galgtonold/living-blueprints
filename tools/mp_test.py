"""Multiplayer safety of the sliced flow figures.

A player who joins a running multiplayer game gets the host's save and nothing else: what the mod keeps only in memory (the solver in progress)
is not there, and has to be made again from what the save holds, so that every machine reaches the same state on the same tick. This test saves
a game while the flow of the editing area is being worked out, and then lets the figures finish twice from that one state: in the game that
goes on, and in a game loaded from the save (which has lost everything that was only in memory, as a joining player's game has). They must end
on the same tick with the same figures.

Usage: python tools/mp_test.py
"""
import pathlib
import shutil
import sys

import flow_calibration as fc
import os

os.environ.setdefault("LB_INSTANCE", "t")  # its own game, never the sample game

import integration_test as t
import player_test as pt

BASE = (700.0, 1800.0)


def build(game):
    """A design with a belt of iron, a splitter and two drains, open in the editing area of the player."""
    ox, oy = BASE[0] + 100, BASE[1] + 100
    game.call("clear_area", ox - 5, oy - 5, ox + 40, oy + 40)
    game.call("place", "transport-belt", ox + 4.5, oy + 4.5, 0)
    design = game.call("create_design", "Multiplayer", ox + 4, oy + 4, ox + 8, oy + 8)["id"]
    assert game.call("lab_open_player", design).get("ok") is True
    origin = game.call("lab_origin", design)
    x, y = origin["x"] + 10, origin["y"] + 10
    game.run("local s = game.surfaces['linked-blueprints-lab'] local f = game.players[1].force "
             "for i = 1, 4 do s.create_entity{name = 'transport-belt', position = {x = %s + i, y = %s}, direction = defines.direction.east, force = f} end"
             % (x + 0.5, y + 0.5))
    game.call("supply_make", x + 0.5, y + 0.5, "east", ["iron-plate"], ["copper-plate"], 5, 3, "linked-blueprints-lab")
    game.call("supply_make", x + 5.5, y + 0.5, "east", [], [], 0, 0, "linked-blueprints-lab")
    t.wait_until(lambda: game.call("flow_marks")["texts"], 20)
    return design


def finish_state(game, saved_tick):
    """When the job ended (ticks after the save), how many slices it took, and the figures it drew."""
    done = t.wait_until(lambda: not game.call("flow_job")["active"] and game.call("flow_job").get("done_tick"), 60)
    info = game.call("flow_job")
    return {"ticks": (info.get("done_tick") or 0) - saved_tick, "slices": info.get("done_yields"), "texts": sorted(game.call("flow_marks")["texts"]),
            "finished": bool(done)}


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    saved = None
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        design = build(game)
        game.call("flow_set_units", 1)
        game.call("flow_keep_sessions", True)
        # (a change of the design that starts a new job, which is then worked out a unit a tick: many ticks)
        origin = game.call("lab_origin", design)
        game.run("game.surfaces['linked-blueprints-lab'].create_entity{name = 'transport-belt', position = {x = %s, y = %s}, direction = defines.direction.east, force = game.players[1].force}"
                 % (origin["x"] + 10.5 + 8, origin["y"] + 10.5))
        started = t.wait_until(lambda: game.call("flow_job")["active"] and game.call("flow_job")["yields"] >= 6, 15)
        t.check("a job is under way and has had some slices", started, str(game.call("flow_job")))
        before = t.SAVE.stat().st_mtime if t.SAVE.exists() else 0
        saved_tick = int(game.run("rcon.print(game.tick)").strip())
        saved_yields = game.call("flow_job")["yields"]
        print("before the save:", game.call("flow_debug"))
        auto = t.ITEST / f"data{t.SUFFIX}" / "saves" / "_autosave-mp-mid.zip"
        if auto.exists():
            auto.unlink()
        game.run('game.auto_save("mp-mid")')
        t.wait_until(lambda: auto.exists(), 60)
        t.wait_until(lambda: auto.exists() and auto.stat().st_size > 0, 30)
        save_path = t.ITEST / "mp-mid.zip"
        shutil.copyfile(auto, save_path)
        game.wait_ticks(2)
        # The state at the save is what both runs start from. (The game saves at the end of the tick it is asked in.)
        live = finish_state(game, saved_tick)
        t.check("the game that goes on finishes the figures", live["finished"] and live["slices"], str(live))
        t.check("the save was written", save_path.exists(), str(save_path))
        rcon.close()
        t.stop_server()
        pt.stop_old_clients()
        # The loaded game: nothing in memory but what the save holds.
        rcon = t.start_server(from_save=save_path)
        game = t.Game(rcon)
        print("loaded, before the player joins:", game.call("flow_debug"))
        pt.start_client()
        pt.wait_for_player(game)
        game.call("flow_set_units", 1)
        loaded_tick = int(game.run("rcon.print(game.tick)").strip())
        print("after loading:", game.call("flow_job"), "tick", loaded_tick, game.call("flow_debug"))
        for _ in range(6):
            game.wait_ticks(30)
            print("  ", game.call("flow_job"), game.run("rcon.print(game.tick)").strip(), game.call("flow_marks")["texts"])
        loaded = finish_state(game, saved_tick)
        t.check("the loaded game finishes the figures too", loaded["finished"] and loaded["slices"], str(loaded))
        t.check("on the same tick as the game it was saved from", loaded["ticks"] == live["ticks"], f"{loaded['ticks']} against {live['ticks']} (saved at {saved_tick}, yields {saved_yields}, loaded at {loaded_tick})")
        t.check("after the same number of slices", loaded["slices"] == live["slices"], f"{loaded['slices']} against {live['slices']}")
        t.check("with the same figures", loaded["texts"] == live["texts"], f"{loaded['texts']} against {live['texts']}")
    finally:
        try:
            rcon.close()
        except Exception:
            pass
        t.stop_server()
        pt.stop_old_clients()
    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


def make_big_design(game):
    """A design of 4020 belts, made in the world and not opened."""
    ox, oy = BASE[0] + 200, BASE[1] + 300
    game.call("clear_area", ox - 5, oy - 5, ox + 80, oy + 80)
    game.run("local s = game.surfaces.nauvis local f = game.forces.player for x = 0, 59 do for y = 0, 66 do "
             "s.create_entity{name = 'transport-belt', position = {x = %s + x + 0.5, y = %s + y + 0.5}, direction = defines.direction.east, force = f} end end"
             % (ox, oy))
    return game.call("create_design", "Many belts", ox, oy, ox + 60, oy + 67)["id"]


def save_game(game):
    """The game as it is now, in a file of its own."""
    auto = t.ITEST / f"data{t.SUFFIX}" / "saves" / "_autosave-mp-steps.zip"
    if auto.exists():
        auto.unlink()
    saved_tick = int(game.run("rcon.print(game.tick)").strip())
    game.run('game.auto_save("mp-steps")')
    t.wait_until(lambda: auto.exists() and auto.stat().st_size > 0, 60)
    path = t.ITEST / "mp-steps.zip"
    shutil.copyfile(auto, path)
    return path, saved_tick


def restart_from(path):
    t.stop_server()
    pt.stop_old_clients()
    rcon = t.start_server(from_save=path)
    game = t.Game(rcon)
    pt.start_client()
    pt.wait_for_player(game)
    return rcon, game


def steps_main() -> int:
    """An editing area being opened, then one being saved, are saved in the middle and finished in a loaded game."""
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        design = make_big_design(game)
        game.call("flow_keep_sessions", True)
        game.call("set_parts_per_step", 60)
        # --- opening
        game.call("lab_open_player_async", design)
        t.check("the opening reaches its making-real step", t.wait_until(lambda: game.call("lab_opening").get("stage") == 5 and (game.call("lab_opening").get("index") or 0) > 600, 30, 0.02),
                str(game.call("lab_opening")))
        path, saved_tick = save_game(game)

        def finished_open(g):
            return t.wait_until(lambda: g.call("lab_opening").get("open") and g.call("lab_opening"), 90, 0.1)
        live = finished_open(game)
        t.check("the game that goes on finishes opening", bool(live), str(live))
        rcon.close()
        rcon, game = restart_from(path)
        loaded = finished_open(game)
        t.check("a game loaded from the middle finishes opening too", bool(loaded), str(loaded))
        if live and loaded:
            t.check("on the same tick", loaded["opened_tick"] == live["opened_tick"], f"{loaded['opened_tick']} against {live['opened_tick']} (saved at {saved_tick})")
            t.check("with the same belts standing", loaded["belts"] == live["belts"] == 60 * 67, f"{loaded['belts']} against {live['belts']}")
        # --- saving (from the loaded game, where the editing area is open)
        game.call("flow_keep_sessions", True)
        game.call("set_parts_per_step", 60)
        game.call("lab_commit_player_async")
        t.check("the save reaches its clearing step", t.wait_until(lambda: game.call("lab_committing", design).get("stage") == 7, 60, 0.02),
                str(game.call("lab_committing", design)))
        path, saved_tick = save_game(game)

        def finished_save(g):
            return t.wait_until(lambda: not g.call("lab_committing", design).get("committing") and g.call("lab_committing", design), 90, 0.1)
        live = finished_save(game)
        t.check("the game that goes on finishes saving", bool(live) and not live["open"], str(live))
        rcon.close()
        rcon, game = restart_from(path)
        loaded = finished_save(game)
        t.check("a game loaded from the middle finishes saving too", bool(loaded) and not loaded["open"], str(loaded))
        if live and loaded:
            t.check("on the same tick", loaded["done_tick"] == live["done_tick"], f"{loaded['done_tick']} against {live['done_tick']} (saved at {saved_tick})")
            t.check("with the same design stored", loaded["elements"] == live["elements"] == 60 * 67, f"{loaded['elements']} against {live['elements']}")
    finally:
        try:
            rcon.close()
        except Exception:
            pass
        t.stop_server()
        pt.stop_old_clients()
    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    code = main()
    t.RESULTS.clear()
    sys.exit(code or steps_main())
