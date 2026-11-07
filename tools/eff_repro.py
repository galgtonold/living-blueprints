"""A blueprint opened in the editing area, with a hand size bonus, wired up: what the flow figures say of its machines.
Usage: python tools/eff_repro.py <file with the blueprint string> [bonus]"""
import sys
import time

import integration_test as t
import player_test as pt


def main() -> int:
    text = open(sys.argv[1]).read().strip()
    bonus = int(sys.argv[2]) if len(sys.argv) > 2 else 0
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        game.call("import_text", text)
        design = game.call("designs_overview")[0]["id"]
        game.call("lab_open_player", design)
        time.sleep(4)
        game.run(f"game.players[1].force.inserter_stack_size_bonus = {bonus}")

        def report():
            r = game.call("flow_last_report")
            return r if isinstance(r, dict) else {}

        def show(label):
            rep = report()
            print(label, rep.get("failed"), rep.get("debug"), [(m["recipe"], m["crafts"], m["max"], m["limited_by"]) for m in rep.get("machines", [])])

        print("wire", game.call("wire_run"))
        time.sleep(10)
        print("refresh", game.call("flow_refresh_now"))
        show("after wiring")
        # the real thing: let the lab run for a while at a high game speed and count what the machines finished
        game.run("game.speed = 10")
        lua_read = ("local s=game.surfaces['linked-blueprints-lab'] local out={} for _,e in pairs(s.find_entities_filtered{type='assembling-machine'}) do "
                    "out[#out+1]=e.get_recipe().name..':'..e.products_finished end rcon.print(table.concat(out,','))")
        before = game.run(lua_read).strip()
        tick0 = int(game.run("rcon.print(game.tick)").strip())
        time.sleep(25)
        after = game.run(lua_read).strip()
        tick1 = int(game.run("rcon.print(game.tick)").strip())
        seconds = (tick1 - tick0) / 60
        b0 = dict()
        for item in before.split(","):
            pass
        pairs0 = [x.split(":") for x in before.split(",")]
        pairs1 = [x.split(":") for x in after.split(",")]
        print("game seconds", round(seconds), "real crafts a second:", [(a[0], round((int(b[1]) - int(a[1])) / seconds, 3)) for a, b in zip(pairs0, pairs1)])
        game.run("game.speed = 1")
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
