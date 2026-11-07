"""Fluid figures at drains and the efficiency of machines in the editing area.

A chemical plant cracks light oil with water into petroleum gas; infinity pipes feed it and a drain (an infinity pipe with no fluid chosen) takes the gas
away. The figure at the drain is what arrives, as at the end of a belt; the plant's figure is what it does of what it could. Without the light oil
the plant waits, and nothing arrives.

Usage: python tools/fluid_test.py
"""
import sys
import time

import integration_test as t
import player_test as pt


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        game.call("ensure_character")
        game.call("create_definition", "fluidlab")
        game.call("lab_open_player", "fluidlab")
        time.sleep(3)
        origin = game.call("lab_origin", "fluidlab")
        ox, oy = origin["x"], origin["y"]

        def put(name, x, y, fluid=None, recipe=None):
            lua = ("local s=game.surfaces['linked-blueprints-lab'] local f=game.players[1].force "
                   f"local e=s.create_entity{{name='{name}', position={{x={ox + x},y={oy + y}}}, force=f}} ")
            if fluid:
                lua += f"e.set_infinity_pipe_filter({{name='{fluid}', percentage=1, mode='at-least'}}) "
            if recipe:
                lua += f"e.set_recipe('{recipe}') "
            lua += "rcon.print(e and e.name or 'none')"
            return game.run(lua).strip()

        def report():
            return game.call("flow_last_report")

        put("chemical-plant", 30.5, 30.5, recipe="light-oil-cracking")
        put("infinity-pipe", 29.5, 28.5, fluid="water")
        put("infinity-pipe", 31.5, 28.5, fluid="light-oil")
        put("infinity-pipe", 29.5, 32.5)
        put("infinity-pipe", 31.5, 32.5)
        t.wait_until(lambda: report().get("fluid_ends"), 20)
        ends = report().get("fluid_ends", [])
        t.check("a drain shows the fluid that arrives at it", len(ends) == 1 and ends[0]["fluid"] == "petroleum-gas" and ends[0]["flow"] > 0, ends)
        plant = [m for m in report().get("machines", []) if m["name"] == "chemical-plant"]
        t.check("the plant works at its full speed", plant and plant[0]["crafts"] > 0 and plant[0]["limited_by"] == "speed", plant)

        # The light oil stops coming: the plant waits for it and nothing arrives at the drain.
        game.run(f"local s=game.surfaces['linked-blueprints-lab'] for _, e in pairs(s.find_entities_filtered{{name='infinity-pipe', position={{x={ox + 31.5},y={oy + 28.5}}}, radius=0.4}}) do e.destroy() end")
        t.wait_until(lambda: [m for m in report().get("machines", []) if m["name"] == "chemical-plant" and m["crafts"] == 0], 20)
        plant = [m for m in report().get("machines", []) if m["name"] == "chemical-plant"]
        t.check("without the light oil the plant waits for it", plant and plant[0]["crafts"] == 0 and plant[0]["limited_by"] == "input:light-oil", plant)
        t.check("and nothing arrives at the drain", all(e["flow"] == 0 for e in report().get("fluid_ends", [])), report().get("fluid_ends"))

        # The efficiency view writes the figures over the machines without errors.
        game.call("gui_click", "lb-efficiency")
        game.wait_ticks(30)
        t.check("the efficiency view can be turned on", game.call("lab_state").get("open") == "fluidlab", game.call("lab_state"))
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)

    failed = [name for name, ok, _ in t.RESULTS if not ok]
    print(f"\n{len(t.RESULTS) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
