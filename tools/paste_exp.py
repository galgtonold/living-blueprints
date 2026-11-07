import sys, time, collections
import integration_test as t
import player_test as pt
text = open(sys.argv[1]).read().strip()
rcon = t.start_server(); game = t.Game(rcon)
try:
    pt.start_client(); pt.wait_for_player(game)
    game.call("ensure_character"); game.call("create_definition", "host"); game.call("lab_open_player", "host"); time.sleep(3)
    o = game.call("lab_origin", "host"); x, y = o["x"] + 30, o["y"] + 30
    game.run(f"game.players[1].teleport({{x={x}, y={y}}}, 'linked-blueprints-lab')")
    game.run(f"local s=game.players[1].cursor_stack s.set_stack('blueprint') s.import_stack([[{text}]])")
    def ghosts(mode, pos_x):
        r = game.run(f"local p=game.players[1] local g=p.cursor_stack.build_blueprint{{surface=p.surface, force=p.force, position={{x={pos_x},y={y}}}, direction=0, build_mode=defines.build_mode.{mode}}} local c={{}} for _,e in pairs(g) do local n=e.ghost_name or e.name c[n]=(c[n] or 0)+1 end rcon.print(serpent.line(c))")
        print(mode, pos_x, r.strip())
    ghosts("normal", x)
    ghosts("forced", x + 80)
    ghosts("superforced", x + 160)
    print("can build from cursor:", game.run(f"rcon.print(tostring(game.players[1].can_build_from_cursor{{position={{x={x+240},y={y}}}}}))").strip())
    print("build_from_cursor:", game.run(f"rcon.print(tostring(game.players[1].build_from_cursor{{position={{x={x+240},y={y}}}}}))").strip())
    print(collections.Counter(e["name"] for e in game.call("lab_entities", "host")))
finally:
    rcon.close(); t.stop_server()
    pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
