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


if __name__ == "__main__":
    sys.exit(main())
