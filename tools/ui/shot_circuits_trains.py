"""The game's windows that look most like what the mod does, filled with something sensible: the circuit condition of an inserter
(wired to a constant combinator), the decider and arithmetic combinators with conditions, the trains list and a train with its schedule.
Each is taken plain and with the game's GUI inspector (Ctrl+F5, posted to the test client's window only).

Output: .itest/ui/raw/<name>.png, docs/ui/shots/vanilla/<name>.jpg and <name>-inspector.jpg
Usage: python tools/ui/shot_circuits_trains.py [name ...]
"""
import ctypes
import ctypes.wintypes as wt
import os
import pathlib
import sys
import time

os.environ.setdefault("LB_INSTANCE", "t")  # its own game, never the sample game
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent))
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402
import probe_debug as dbg  # noqa: E402
import shot_vanilla as sv  # noqa: E402

X, Y = 560.0, 30.0

SETUP_WIRES = f"""
local s, f = p.surface, p.force
local ins = s.create_entity{{name='inserter', position={{x={X}+3.5, y={Y}+0.5}}, force=f}}
local cc = s.create_entity{{name='constant-combinator', position={{x={X}+6.5, y={Y}+0.5}}, force=f}}
local lamp = s.create_entity{{name='small-lamp', position={{x={X}+3.5, y={Y}+3.5}}, force=f}}
ins.get_wire_connector(defines.wire_connector_id.circuit_red, true).connect_to(cc.get_wire_connector(defines.wire_connector_id.circuit_red, true))
lamp.get_wire_connector(defines.wire_connector_id.circuit_red, true).connect_to(cc.get_wire_connector(defines.wire_connector_id.circuit_red, true))
local section = cc.get_or_create_control_behavior().add_section()
section.set_slot(1, {{value = {{type='item', name='iron-plate', quality='normal', comparator='='}}, min = 50}})
section.set_slot(2, {{value = {{type='item', name='copper-plate', quality='normal', comparator='='}}, min = 20}})
local cb = ins.get_or_create_control_behavior()
cb.circuit_enable_disable = true
cb.circuit_condition = {{first_signal = {{type='item', name='iron-plate'}}, comparator = '<', constant = 100}}
local lcb = lamp.get_or_create_control_behavior()
lcb.circuit_enable_disable = true
lcb.circuit_condition = {{first_signal = {{type='item', name='copper-plate'}}, comparator = '>', second_signal = {{type='item', name='iron-plate'}}}}
"""

SETUP_COMBINATORS = f"""
local s, f = p.surface, p.force
local d = s.create_entity{{name='decider-combinator', position={{x={X}+3.5, y={Y}+0.5}}, force=f, direction=defines.direction.east}}
local a = s.create_entity{{name='arithmetic-combinator', position={{x={X}+3.5, y={Y}+4.5}}, force=f, direction=defines.direction.east}}
d.get_or_create_control_behavior().parameters = {{
  conditions = {{{{first_signal = {{type='item', name='iron-plate'}}, comparator = '>', constant = 100}},
                {{first_signal = {{type='item', name='copper-plate'}}, comparator = '<', second_signal = {{type='item', name='iron-plate'}}, compare_type = 'or'}}}},
  outputs = {{{{signal = {{type='virtual', name='signal-A'}}, copy_count_from_input = false, constant = 1}}}}}}
a.get_or_create_control_behavior().parameters = {{
  first_signal = {{type='item', name='iron-plate'}}, operation = '*', second_constant = 2, output_signal = {{type='item', name='copper-plate'}}}}
"""


def trains_setup():
    rails = "\n".join(f"s.create_entity{{name='straight-rail', position={{x={X}+{i * 2}, y={Y}+12}}, direction=defines.direction.east, force=f}}"
                      for i in range(0, 14))
    return f"""
local s, f = p.surface, p.force
{rails}
local a = s.create_entity{{name='train-stop', position={{x={X}+3, y={Y}+14}}, direction=defines.direction.east, force=f}}
local b = s.create_entity{{name='train-stop', position={{x={X}+23, y={Y}+14}}, direction=defines.direction.east, force=f}}
if a then a.backer_name = 'Iron mine' end
if b then b.backer_name = 'Smelter' end
local loco = s.create_entity{{name='locomotive', position={{x={X}+9, y={Y}+12}}, direction=defines.direction.east, force=f}}
local wagon = s.create_entity{{name='cargo-wagon', position={{x={X}+15, y={Y}+12}}, direction=defines.direction.east, force=f}}
loco.insert{{name='coal', count=50}}
loco.train.schedule = {{current = 1, records = {{
  {{station = 'Iron mine', wait_conditions = {{{{type = 'full', compare_type = 'and'}}, {{type = 'time', compare_type = 'or', ticks = 1800}}}}}},
  {{station = 'Smelter', wait_conditions = {{{{type = 'empty', compare_type = 'and'}}, {{type = 'inactivity', compare_type = 'or', ticks = 300}}}}}}}}}}
loco.train.manual_mode = false
rcon.print((a and 'stop A ' or 'no stop A ') .. (b and 'stop B' or 'no stop B'))
"""


TARGETS = {
    "circuit-condition-inserter": (SETUP_WIRES, "p.opened = ins"),
    "circuit-condition-lamp": (SETUP_WIRES, "p.opened = lamp"),
    "constant-combinator-filled": (SETUP_WIRES, "p.opened = cc"),
    "decider-filled": (SETUP_COMBINATORS, "p.opened = d"),
    "arithmetic-filled": (SETUP_COMBINATORS, "p.opened = a"),
    "trains-list": (trains_setup(), "p.opened = defines.gui_type.trains"),
    "train-schedule": (trains_setup(), "p.opened = loco"),
}


def take(game, name, hwnd):
    setup, show = TARGETS[name]
    game.run("local p = game.players[1] p.opened = nil for _, e in pairs(p.surface.find_entities_filtered{area={{%s, %s}, {%s, %s}}, "
             "type={'inserter','constant-combinator','lamp','decider-combinator','arithmetic-combinator','straight-rail','train-stop',"
             "'locomotive','cargo-wagon'}}) do e.destroy() end" % (X - 15, Y - 15, X + 40, Y + 30))
    game.wait_ticks(10)
    answer = game.run("local p = game.players[1] local ok, err = pcall(function() %s %s end) rcon.print(ok and 'ok' or tostring(err))"
                      % (setup, show)).strip()
    if not answer.endswith("ok"):
        print(f"  {name}: {answer[:300]}")
        return False
    game.wait_ticks(60)
    for suffix in ("", "-inspector"):
        if suffix:
            dbg.chord(hwnd, dbg.VK_F5)
            game.wait_ticks(20)
        game.run('game.take_screenshot{player=1, path="ui/%s%s.png", show_gui=true, force_render=true}' % (name, suffix))
        game.wait_ticks(15)
    dbg.chord(hwnd, dbg.VK_F5)
    return True


def main(argv) -> int:
    names = argv or list(TARGETS)
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        time.sleep(3)
        game.call("ensure_character")
        game.call("clear_area", X - 20, Y - 20, X + 45, Y + 35)
        game.run("local p = game.players[1] p.teleport({x=%s, y=%s}) p.force.research_all_technologies()" % (X, Y))
        game.wait_ticks(60)
        hwnd = dbg.window_of(int(pt.CLIENT_PID.read_text()))[0][0]
        taken = [name for name in names if take(game, name, hwnd)]
        game.run("game.players[1].opened = nil")
        files = []
        for name in taken:
            files += [name, name + "-inspector"]
        sv.OUT_NAMES = files
        print("taken:", sv.collect(files))
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
