"""Two real players in one game: private and shared designs, the edit lock, placements that belong to everyone, and no desync.

A headless server, a first client (the usual test client) and a second client with a name of its own join. The test drives both players over
rcon (the test interface takes the player's index) and looks, at the end and between the steps, that neither client was dropped for a desync
(a client whose game diverges from the server's is disconnected and says so in its log).

Not part of tools/run_all.py (two windowed games, slow): run it after changes to what is shared between players
(runtime/sharing.lua, runtime/exchange.lua, the edit lock in runtime/lab_open.lua, anything kept in storage per player).

Usage: python tools/mp_share_test.py
"""
import json
import os
import pathlib
import subprocess
import sys
import time

os.environ.setdefault("LB_INSTANCE", "t")  # its own game, never the sample game

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

SECOND_NAME = "lb-test-b"
# The second window must be a game that takes the name from player-data.json: the Steam build takes it from Steam, so a second window of it is
# refused as the same player. A standalone copy (factorio.com) is named in LB_FACTORIO_B.
DEFAULT_SECOND = pathlib.Path("C:/Users/Philipp/factorio-standalone/bin/x64/factorio.exe")
SECOND_FACTORIO = pathlib.Path(os.environ["LB_FACTORIO_B"]) if os.environ.get("LB_FACTORIO_B") else (DEFAULT_SECOND if DEFAULT_SECOND.exists() else None)
SECOND_CONFIG = t.ITEST / f"config-client-b{t.SUFFIX}.ini"
SECOND_DATA = t.ITEST / f"client-b-data{t.SUFFIX}"
SECOND_PID = t.ITEST / f"gui-b{t.SUFFIX}.pid"


def stop_second_client() -> None:
    script = ("Get-CimInstance Win32_Process -Filter \"Name='factorio.exe'\" | "
              "Where-Object { $_.CommandLine -like '*" + SECOND_CONFIG.name + "*' } | "
              "ForEach-Object { Stop-Process -Id $_.ProcessId -Force }")
    subprocess.run(["powershell", "-NoProfile", "-Command", script], capture_output=True)
    SECOND_PID.unlink(missing_ok=True)
    time.sleep(2)


def start_second_client() -> None:
    """A second game window with its own data folder and a name of its own (the server does not verify names)."""
    t.instance_config("config-client", "client-data")
    SECOND_DATA.mkdir(parents=True, exist_ok=True)
    base = (t.ITEST / f"config-client{t.SUFFIX}.ini").read_text(encoding="utf-8")
    text = base.replace(str(t.ITEST / f"client-data{t.SUFFIX}"), str(SECOND_DATA))
    SECOND_CONFIG.write_text(text, encoding="utf-8")
    login = SECOND_DATA / "player-data.json"
    if not login.exists():
        login.write_text(json.dumps({"service-username": SECOND_NAME}), encoding="utf-8")
    stop_second_client()
    env = dict(os.environ) if SECOND_FACTORIO else dict(os.environ, SteamAppId="427520", SteamGameId="427520")
    client = subprocess.Popen([str(SECOND_FACTORIO or t.FACTORIO), "--config", str(SECOND_CONFIG), "--mp-connect", f"127.0.0.1:{t.GAME_PORT}",
                               "--mod-directory", str(t.MODS)], env=env)
    SECOND_PID.write_text(str(client.pid))


def wait_for_players(game: "t.Game", count: int) -> None:
    for _ in range(120):
        text = game.rcon.command("/c rcon.print(#game.connected_players)").strip()
        if text == str(count):
            time.sleep(5)
            game.rcon.command("/c for _, p in pairs(game.connected_players) do pcall(p.exit_cutscene, p) end")
            return
        time.sleep(2)
    raise RuntimeError(f"{count} players did not join")


def players(game):
    return {p["name"]: p for p in game.call("mp_players")}


def desync_lines():
    """Lines about a desync in the logs of the server and both clients."""
    found = []
    logs = [t.ITEST / f"server{t.SUFFIX}.out", t.ITEST / f"client-data{t.SUFFIX}" / "factorio-current.log", SECOND_DATA / "factorio-current.log"]
    for log in logs:
        if log.exists():
            for line in log.read_text(encoding="utf-8", errors="replace").splitlines():
                lowered = line.lower()
                if "desync" in lowered or "mapdifference" in lowered or "map difference" in lowered:
                    found.append(f"{log.name}: {line.strip()}")
    return found


def build_world(game, ox, oy):
    game.call("clear_area", ox - 2, oy - 2, ox + 30, oy + 30)
    for i in range(3):
        game.call("place", "transport-belt", ox + 0.5 + i, oy + 0.5, 0)
    for i in range(3):
        game.call("place", "transport-belt", ox + 10.5 + i, oy + 0.5, 0)
    for i in range(2):
        game.call("place", "transport-belt", ox + 20.5 + i, oy + 0.5, 0)


def main() -> int:
    if not SECOND_FACTORIO or not SECOND_FACTORIO.exists():
        print("The second player needs a standalone Factorio (not the Steam build): set LB_FACTORIO_B to its factorio.exe. See tools/TESTING.md.")
        return 2
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        wait_ok = False
        try:
            pt.wait_for_player(game)
            wait_ok = True
        finally:
            pass
        start_second_client()
        wait_for_players(game, 2)
        found = players(game)
        t.check("two players are in the game", len(found) == 2 and all(p["connected"] for p in found.values()), found)
        first = next(p["index"] for p in found.values() if p["name"] != SECOND_NAME)
        second = found[SECOND_NAME]["index"]
        game.call("mp_ensure_character", first)
        game.call("mp_ensure_character", second)
        t.check("designs are told apart now that two players are in the game", game.call("mp_sharing", "none")["enforced"] is True)

        build_world(game, 400.0, 400.0)
        a = game.call("mp_create_design", first, "Alpha", 400, 400, 404, 402)["id"]
        b = game.call("mp_create_design", second, "Beta", 410, 400, 414, 402)["id"]
        c = game.call("mp_create_design", first, "Gamma", 420, 400, 424, 402)["id"]

        # --- private and shared
        t.check("a design is its maker's and private", game.call("mp_sharing", a) == {"owner": first, "shared": False, "enforced": True}, game.call("mp_sharing", a))
        t.check("the maker sees it", "Alpha" in game.call("mp_visible", first) and "Gamma" in game.call("mp_visible", first))
        t.check("the other player does not", "Alpha" not in game.call("mp_visible", second) and "Beta" in game.call("mp_visible", second), game.call("mp_visible", second))
        t.check("... nor in the list the window shows", "Alpha" not in " ".join(game.call("mp_list", second)), game.call("mp_list", second))

        game.call("mp_click", first, "lb-share", {"definition": a})
        t.check("sharing makes it visible to the other player", "Alpha" in game.call("mp_visible", second), game.call("mp_visible", second))
        t.check("... and shared", game.call("mp_sharing", a)["shared"] is True)
        game.call("mp_click", first, "lb-share", {"definition": a})
        t.check("it can be made private again", "Alpha" not in game.call("mp_visible", second) and game.call("mp_sharing", a)["shared"] is False)
        game.call("mp_click", second, "lb-share", {"definition": a})
        t.check("only its maker can share it: another player cannot", game.call("mp_sharing", a)["shared"] is False)
        # (a design with the designs inside: sharing it shares them)
        game.call("link", a, c, 10, 0, 0)
        game.call("mp_click", first, "lb-share", {"definition": a})
        t.check("sharing a design shares the designs inside it", game.call("mp_sharing", c)["shared"] is True and "Gamma" in game.call("mp_visible", second),
                game.call("mp_visible", second))
        game.call("mp_click", first, "lb-share", {"definition": c})
        t.check("a design inside a shared one stays shared", game.call("mp_sharing", c)["shared"] is True)

        # --- placements belong to everyone
        game.call("mp_track", second, b, 500, 500)
        t.check("a placed design is shared, whoever placed it", game.call("mp_sharing", b)["shared"] is True and "Beta" in game.call("mp_visible", first),
                game.call("mp_visible", first))
        game.call("mp_click", second, "lb-share", {"definition": b})
        t.check("a placed design cannot be made private", game.call("mp_sharing", b)["shared"] is True)

        # --- editing together: a second player who opens the design joins its working copy
        def who(index):
            return next(p for p in game.call("mp_players") if p["index"] == index)

        def nobody_editing():
            return all(p.get("editing") is None for p in game.call("mp_players"))

        parts_before = game.call("design_info", a)["parts"]
        opened = game.call("mp_open", first, a)
        t.check("a player opens a shared design", opened.get("ok") is True, opened)
        joined = game.call("mp_open", second, a)
        t.check("the other player who opens it joins the edit", joined.get("ok") is True, joined)
        state_first, state_second = game.call("mp_lab_state", first), game.call("mp_lab_state", second)
        t.check("both are in the same edit of the design", state_first["participants"] == sorted([first, second]) and state_second["definition"] == a, (state_first, state_second))
        t.check("both are on the editing force", who(second)["force"] == who(first)["force"] == "lb-editor", (who(first), who(second)))
        game.wait_ticks(30)
        t.check("each player has a frame of where the other is looking", game.call("mp_views", first)["views"] == 2, game.call("mp_views", first))
        built = game.call("mp_lab_build", second, "wooden-chest", 6.5, 6.5)
        t.check("the second player builds in the shared area", built.get("ok") is True, built)
        after = game.call("mp_lab_state", first)
        t.check("... and the first player sees it there", after["count"] == state_first["count"] + 1, (state_first, after))
        hidden = game.call("mp_create_design", first, "Hidden", 450, 400, 454, 402)["id"]
        game.call("mp_discard", first)
        game.call("mp_open", first, hidden)
        t.check("a private design is not joined by a player who cannot see it", game.call("mp_open", second, hidden).get("ok") is not True)
        game.call("mp_discard", first)
        game.call("mp_discard", second)

        # --- closing: the same for everyone; the working copy stays while anyone is in it, and the last one out throws it away
        game.call("mp_open", first, a)
        game.call("mp_open", second, a)
        game.call("mp_lab_build", second, "wooden-chest", 6.5, 6.5)
        built_count = game.call("mp_lab_state", first)["count"]
        game.call("mp_click", second, "lb-discard", {})
        t.check("closing with unsaved changes is asked about also when others are in the design", game.call("mp_follow_state", second)["confirm"] is True
                and who(second).get("editing") == a, game.call("mp_follow_state", second))
        game.call("mp_click", second, "lb-do-discard", {})
        t.check("the player who closes is out of the edit and on their own force", who(second).get("editing") is None and who(second)["force"] == "player", who(second))
        still = game.call("mp_lab_state", first)
        t.check("the other is still in it, with what was built", still["editing"] is True and still["participants"] == [first] and still["count"] == built_count, still)
        t.check("the design itself is not changed by that", game.call("design_info", a)["parts"] == parts_before)
        game.call("mp_click", first, "lb-discard", {})
        game.call("mp_click", first, "lb-do-discard", {})
        t.check("when the last one closes, nobody is editing and the design is as it was", nobody_editing() and game.call("design_info", a)["parts"] == parts_before)
        game.call("mp_open", first, a)
        t.check("... and the next edit starts from the stored design", game.call("mp_lab_state", first)["count"] == built_count - 1, game.call("mp_lab_state", first))
        game.call("mp_discard", first)

        # --- moving freely: a sub-design is opened by one player only; the other stays where they are
        game.call("mp_open", first, a)
        game.call("mp_open", second, a)
        game.call("mp_set_meta_name", first, "Alpha changed")
        game.call("mp_click", first, "lb-child-edit", {"definition": c})
        t.check("going to a sub-design with unsaved changes is asked about, also with others in the design",
                game.call("mp_follow_state", first)["confirm"] is True and game.call("mp_lab_state", first).get("definition") == a, game.call("mp_follow_state", first))
        game.call("mp_click", first, "lb-do-leave", {})
        apart_first, apart_second = game.call("mp_lab_state", first), game.call("mp_lab_state", second)
        t.check("one player opens a sub-design, the other stays in the parent",
                apart_first.get("definition") == c and apart_second.get("definition") == a and apart_second.get("participants") == [second], (apart_first, apart_second))
        c_parts = game.call("design_info", c)["parts"]
        game.call("mp_lab_build", first, "wooden-chest", 6.5, 6.5)
        game.call("mp_click", first, "lb-do-commit", {})
        t.check("saving the sub-design works while the other has the parent open", game.call("design_info", c)["parts"] == c_parts + 1, game.call("design_info", c))
        back = game.call("mp_lab_state", first)
        t.check("... and the saver is back in the parent, with the other", back.get("definition") == a and back.get("participants") == sorted([first, second]), back)
        game.call("mp_set_meta_name", first, "Alpha")
        game.call("mp_click", first, "lb-child-edit", {"definition": c})
        game.call("mp_click", first, "lb-crumb-1", {"depth": 1})
        t.check("the trail goes straight to the design that waits", game.call("mp_lab_state", first).get("definition") == a, game.call("mp_lab_state", first))
        game.call("mp_click", first, "lb-child-edit", {"definition": c})
        game.call("mp_click", first, "lb-exit-all", {})
        t.check("'close all' leaves every design", who(first).get("editing") is None, who(first))
        game.call("mp_discard", second)
        t.check("nobody is editing after that", nobody_editing(), game.call("mp_players"))
        parts_before = game.call("design_info", a)["parts"]

        cheat_before = (game.call("mp_cheat", first)["cheat"], game.call("mp_cheat", second)["cheat"])
        # --- saving while another player stays: the saver goes up, the other keeps the working copy, which is the saved design now
        game.call("mp_open", first, a)
        game.call("mp_open", second, a)
        game.call("mp_lab_build", first, "wooden-chest", 6.5, 6.5)
        game.call("mp_lab_build", second, "wooden-chest", 8.5, 6.5)
        before_save = game.call("mp_lab_state", first)["count"]
        game.call("mp_click", second, "lb-do-commit", {})
        t.check("the design has what both built", game.call("design_info", a)["parts"] == parts_before + 2, game.call("design_info", a))
        t.check("the saver is out of the edit", who(second).get("editing") is None and who(second)["force"] == "player", who(second))
        kept = game.call("mp_lab_state", first)
        t.check("the other is still editing, with the same parts there", kept["editing"] is True and kept["participants"] == [first] and kept["count"] == before_save, (kept, before_save))
        game.call("mp_lab_build", first, "wooden-chest", 10.5, 6.5)
        game.call("mp_click", first, "lb-do-commit", {})
        t.check("the other can go on and save it again", game.call("design_info", a)["parts"] == parts_before + 3, game.call("design_info", a))
        t.check("nobody is editing after that", nobody_editing(), game.call("mp_players"))
        t.check("both are back on their own force", all(p["force"] == "player" for p in game.call("mp_players")), game.call("mp_players"))
        t.check("... and have their cheat mode as it was (the player who stayed through the other's save too)",
                (game.call("mp_cheat", first)["cheat"], game.call("mp_cheat", second)["cheat"]) == cheat_before, (cheat_before, game.call("mp_cheat", first), game.call("mp_cheat", second)))

        # --- following: the second player goes wherever the first goes
        game.call("mp_open", first, a)
        game.call("mp_open", second, a)
        game.call("mp_click", second, "lb-follow-" + str(first), {"leader": first})
        game.call("mp_click", first, "lb-child-edit", {"definition": c})
        game.wait_ticks(90)
        followed = game.call("mp_lab_state", second)
        t.check("a player who follows goes into the sub-design the other opened", followed.get("definition") == c and followed.get("participants") == sorted([first, second]), followed)
        game.call("mp_click", first, "lb-discard", {})
        game.wait_ticks(90)
        up = game.call("mp_lab_state", second)
        t.check("... and back up when the other goes up", up.get("definition") == a and up.get("participants") == sorted([first, second]), up)
        game.call("mp_click", second, "lb-follow-" + str(first), {"leader": first})
        game.call("mp_click", first, "lb-child-edit", {"definition": c})
        game.wait_ticks(90)
        t.check("clicking the name again stops following: the second player stays", game.call("mp_lab_state", second).get("definition") == a, game.call("mp_lab_state", second))
        game.call("mp_click", first, "lb-discard", {})
        game.call("mp_click", second, "lb-follow-" + str(first), {"leader": first})
        game.call("mp_lab_build", second, "wooden-chest", 6.5, 6.5)
        game.call("mp_click", first, "lb-child-edit", {"definition": c})
        game.call("mp_click", first, "lb-do-leave", {})
        game.wait_ticks(90)
        t.check("a follower with changes that nobody else keeps is asked first and stays until they answer",
                game.call("mp_lab_state", second).get("definition") == a, game.call("mp_lab_state", second))
        game.call("mp_click", second, "lb-do-follow", {})
        t.check("answering 'discard and follow' takes them along", game.call("mp_lab_state", second).get("definition") == c, game.call("mp_lab_state", second))
        game.call("mp_click", first, "lb-exit-all", {})
        game.wait_ticks(90)
        t.check("when the player followed closes the editor, so does the follower", nobody_editing(), game.call("mp_players"))

        # --- a change of the name in one panel reaches the other
        game.call("mp_click", first, "lb-open-def", {"definition": a})
        game.call("mp_click", second, "lb-open-def", {"definition": a})
        t.check("(both panels are shown once they are in the edit)", game.call("mp_meta_name", first)["banner"] and game.call("mp_meta_name", second)["banner"],
                (game.call("mp_screen", first), game.call("mp_screen", second), game.call("mp_lab_state", first), game.call("mp_lab_state", second)))
        game.call("mp_set_meta_name", first, "Alpha renamed")
        game.wait_ticks(90)
        t.check("the name changed by one player is shown in the other's panel", game.call("mp_meta_name", second).get("name") == "Alpha renamed", game.call("mp_meta_name", second))
        game.call("mp_discard", second)
        game.call("mp_click", first, "lb-discard", {})
        game.call("mp_click", first, "lb-do-discard", {})

        # --- a player who leaves the game while editing together: the other goes on
        game.call("mp_open", first, a)
        game.call("mp_open", second, a)
        game.call("mp_lab_build", second, "wooden-chest", 10.5, 6.5)
        together = game.call("mp_lab_state", first)["count"]
        stop_second_client()
        t.wait_until(lambda: len(game.call("mp_players")) == 2 and not who(second)["connected"], 40)
        t.check("the second player has left", not who(second)["connected"], game.call("mp_players"))
        remaining = game.call("mp_lab_state", first)
        t.check("the first player is still editing, with what the other built", remaining["editing"] is True and remaining["count"] == together
                and remaining["participants"] == [first], remaining)
        game.call("mp_discard", first)

        # --- a player who leaves while editing alone frees the design
        start_second_client()
        wait_for_players(game, 2)
        game.call("mp_ensure_character", second)
        game.call("mp_open", second, a)
        stop_second_client()
        t.wait_until(lambda: len(game.call("mp_players")) == 2 and not who(second)["connected"], 40)
        t.check("the second player has left again", not who(second)["connected"], game.call("mp_players"))
        freed = game.call("mp_open", first, a)
        t.check("a design left open by a player who left can be opened by another", freed.get("ok") is True, freed)
        game.call("mp_discard", first)

        # --- the player comes back to the same state
        start_second_client()
        wait_for_players(game, 2)
        t.check("the player joins again", players(game)[SECOND_NAME]["connected"], players(game))
        t.check("... and sees the same designs as before", "Alpha" in game.call("mp_visible", second) and "Beta" in game.call("mp_visible", second))
        t.check("... with the force's placement", game.call("mp_instances_of", b)["count"] == 1)

        # --- importing: what comes in is the importer's and private
        game.call("place", "transport-belt", 430.5, 400.5, 0)
        delta = game.call("mp_create_design", first, "Delta", 430, 400, 434, 402)["id"]
        game.call("keep_export", [delta])
        game.call("remove_design", delta)
        brought = game.call("mp_import_kept", second, {})
        made = game.call("designs_named", "Delta")
        t.check("the second player imports a design", brought["new"] == 1 and len(made) == 1, brought)
        t.check("... it is theirs and private", game.call("mp_sharing", made[0]["id"])["owner"] == second and game.call("mp_sharing", made[0]["id"])["shared"] is False)
        t.check("... and the first player does not see it", "Delta" not in game.call("mp_visible", first) and "Delta" in game.call("mp_visible", second))
        again = game.call("mp_import_kept", second, {})
        t.check("importing it again is up to date for them", again["new"] == 0 and again["same"] == 1, again)
        other = game.call("mp_import_kept", first, {})
        t.check("the first player importing the same string gets a design of their own (the private one is not matched)", other["new"] == 1, other)

        # --- one player replaces a shared design that the other has open: refused, and allowed once it is closed
        game.call("place", "transport-belt", 440.5, 400.5, 0)
        shared_one = game.call("mp_create_design", first, "Contested", 440, 400, 444, 402)["id"]
        game.call("mp_click", first, "lb-share", {"definition": shared_one})
        game.call("keep_export", [shared_one])
        uuid = game.call("design_info", shared_one)["uuid"]
        game.call("edit_definition", shared_one, {"op": "add", "element_id": "c9", "name": "wooden-chest", "x": 2.5, "y": 0.5, "direction": 0, "settings": {}})
        game.call("mp_open", first, shared_one)
        refused = game.call("mp_import_kept", second, {"decisions": {uuid: "replace"}})
        t.check("a replace of a design the other player has open is refused", refused["replaced"] == 0 and refused["blocked"] == 1, refused)
        game.call("mp_discard", first)
        done = game.call("mp_import_kept", second, {"decisions": {uuid: "replace"}})
        t.check("... and goes through once it is closed", done["replaced"] == 1 and done["blocked"] == 0, done)
        t.check("the design is what came in", game.call("design_info", shared_one)["parts"] == 1, game.call("design_info", shared_one))

        # --- nothing diverged
        game.wait_ticks(300)
        t.check("both players are still connected", len([p for p in players(game).values() if p["connected"]]) == 2, players(game))
        t.check("neither log says anything about a desync", desync_lines() == [], desync_lines())
    finally:
        try:
            rcon.close()
        except Exception:
            pass
        t.stop_server()
        pt.stop_old_clients()
        stop_second_client()

    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
