"""Pictures of the game's own windows, as many as a script can open (LuaPlayer.opened and friends), taken by the game itself in the
test instance's windowed client. No mouse or keyboard is used.

Output: .itest/ui/raw/<name>.png (full size) and docs/ui/shots/vanilla/<name>.jpg (half size)
Usage: python tools/ui/shot_vanilla.py [name ...]      (without names: every target)
"""
import os
import pathlib
import sys
import time

os.environ.setdefault("LB_INSTANCE", "t")  # its own game, never the sample game
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent))

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402
from PIL import Image  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
RAW = ROOT / ".itest" / "ui" / "raw"
SHOTS = ROOT / "docs" / "ui" / "shots" / "vanilla"
OUT = t.ITEST / f"client-data{t.SUFFIX}" / "script-output" / "ui"
SPOT = (560.5, 30.5)

GUI = lambda name: f"p.admin = true p.opened = defines.gui_type.{name}"
ENTITY = lambda name, extra="": (
    f"local e = p.surface.create_entity{{name='{name}', position={{x={SPOT[0] + 3}, y={SPOT[1]}}}, force=p.force}} {extra} p.opened = e")
ITEM = lambda name, extra="": f"p.cursor_stack.set_stack{{name='{name}'}} {extra} p.opened = p.cursor_stack"
BLUEPRINT_PARTS = ("p.cursor_stack.set_blueprint_entities{{entity_number=1, name='assembling-machine-2', position={x=1.5, y=1.5}, recipe='iron-gear-wheel'}, "
                   "{entity_number=2, name='inserter', position={x=3.5, y=1.5}}, {entity_number=3, name='transport-belt', position={x=4.5, y=1.5}}}")

TARGETS = {
    "production": GUI("production"),
    "trains": GUI("trains"),
    "bonus": GUI("bonus"),
    "achievements": GUI("achievement"),
    "permissions": GUI("permissions"),
    "player-management": GUI("player_management"),
    "tutorials": GUI("tutorials"),
    "blueprint-library": GUI("blueprint_library"),
    "character": GUI("controller"),
    "assembling-machine": ENTITY("assembling-machine-2", "e.set_recipe('iron-gear-wheel')"),
    "chest": ENTITY("iron-chest"),
    "inserter": ENTITY("inserter"),
    "belt": ENTITY("transport-belt"),
    "splitter": ENTITY("splitter"),
    "constant-combinator": ENTITY("constant-combinator"),
    "arithmetic-combinator": ENTITY("arithmetic-combinator"),
    "decider-combinator": ENTITY("decider-combinator"),
    "lamp": ENTITY("small-lamp"),
    "furnace": ENTITY("steel-furnace"),
    "boiler": ENTITY("boiler"),
    "lab": ENTITY("lab"),
    "roboport": ENTITY("roboport"),
    "train-stop": ENTITY("train-stop"),
    "radar": ENTITY("radar"),
    "storage-tank": ENTITY("storage-tank"),
    "pump": ENTITY("pump"),
    "gun-turret": ENTITY("gun-turret"),
    "mining-drill": ENTITY("electric-mining-drill"),
    "blueprint": ITEM("blueprint", BLUEPRINT_PARTS),
    "blueprint-book": ITEM("blueprint-book"),
    "deconstruction-planner": ITEM("deconstruction-planner"),
    "upgrade-planner": ITEM("upgrade-planner"),
    "technology": "p.open_technology_gui()",
}


def shoot(game, name, lua):
    game.run("local p = game.players[1] p.opened = nil p.cursor_stack.clear() p.close_map() "
             "for _, e in pairs(p.surface.find_entities_filtered{area={{%s, %s}, {%s, %s}}, name={'iron-chest','inserter','transport-belt',"
             "'splitter','constant-combinator','arithmetic-combinator','decider-combinator','small-lamp','steel-furnace','boiler','lab',"
             "'roboport','train-stop','radar','storage-tank','pump','gun-turret','electric-mining-drill','assembling-machine-2'}} do e.destroy() end"
             % (SPOT[0] - 12, SPOT[1] - 12, SPOT[0] + 12, SPOT[1] + 12))
    game.wait_ticks(15)
    result = game.run("local p = game.players[1] local ok, err = pcall(function() %s end) rcon.print(ok and 'ok' or tostring(err))" % lua).strip()
    if result != "ok":
        print(f"  {name}: could not open ({result[:120]})")
        return False
    game.wait_ticks(30)
    game.run('game.take_screenshot{player=1, path="ui/%s.png", show_gui=true, force_render=true}' % name)
    game.wait_ticks(10)
    return True


def collect(names):
    RAW.mkdir(parents=True, exist_ok=True)
    SHOTS.mkdir(parents=True, exist_ok=True)
    done = []
    for name in names:
        source = OUT / f"{name}.png"
        for _ in range(40):
            if source.exists():
                break
            time.sleep(0.25)
        if not source.exists():
            continue
        (RAW / source.name).write_bytes(source.read_bytes())
        image = Image.open(source).convert("RGB")
        image.resize((image.width // 2, image.height // 2), Image.LANCZOS).save(SHOTS / f"{name}.jpg", quality=88)
        done.append(name)
    return done


def main(argv) -> int:
    names = argv or list(TARGETS)
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        time.sleep(3)
        game.call("ensure_character")
        game.call("clear_area", SPOT[0] - 20, SPOT[1] - 20, SPOT[0] + 20, SPOT[1] + 20)
        game.run("game.players[1].teleport({x=%s, y=%s})" % SPOT)
        game.run("game.players[1].force.research_all_technologies()")
        game.wait_ticks(60)
        taken = [name for name in names if shoot(game, name, TARGETS[name])]
        game.run("game.players[1].opened = nil")
        print("taken:", collect(taken))
        print("missing:", [name for name in names if name not in taken])
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
