"""What a basic inserter really moves with each hand size: chest to belt (one inserter drops on a belt, four take off at the end) and belt to chest
(eight put on, one takes off). Items a second, measured by running the editing area fast."""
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
        game.call("create_definition", "hands")
        game.call("lab_open_player", "hands")
        time.sleep(3)
        o = game.call("lab_origin", "hands")
        ox, oy = o["x"], o["y"]

        def lua(code):
            return game.run("local s=game.surfaces['linked-blueprints-lab'] local f=game.players[1].force " + code).strip()

        def put(name, x, y, direction=0, item=None):
            code = f"local e=s.create_entity{{name='{name}', position={{x={ox + x},y={oy + y}}}, force=f, direction={direction}}} "
            if item:
                code += f"e.set_infinity_container_filter(1, {{name='{item}', count=100, mode='at-least'}}) "
            lua(code)

        north, east = 0, 4
        # chest to belt: one inserter drops, four take away at the end into chests
        for x in range(30, 61):
            put("transport-belt", x + 0.5, 60.5, east)
        put("infinity-chest", 31.5, 58.5, item="iron-plate")
        put("inserter", 31.5, 59.5, north)
        for x in (56.5, 57.5, 58.5, 59.5):
            put("inserter", x, 61.5, north)
            put("iron-chest", x, 62.5)
        # belt to chest: eight put on, one takes off
        for x in range(30, 61):
            put("transport-belt", x + 0.5, 80.5, east)
        for x in range(31, 39):
            put("infinity-chest", x + 0.5, 78.5, item="iron-plate")
            put("inserter", x + 0.5, 79.5, north)
        put("inserter", 50.5, 81.5, north)
        put("iron-chest", 50.5, 82.5)

        def chain(points):
            previous = None
            for x, y in points:
                lua(f"local e=s.create_entity{{name='medium-electric-pole', position={{x={ox + x},y={oy + y}}}, force=f}} "
                    + (f"local p=s.find_entities_filtered{{name='medium-electric-pole', position={{x={ox + previous[0]},y={oy + previous[1]}}}, radius=0.4}}[1] "
                       "e.get_wire_connector(defines.wire_connector_id.pole_copper, true).connect_to(p.get_wire_connector(defines.wire_connector_id.pole_copper, true))" if previous else ""))
                previous = (x, y)

        chain([(33.5, 59.5), (40.5, 59.5), (47.5, 59.5), (54.5, 59.5), (60.5, 62.5)])
        chain([(32.5, 76.5), (39.5, 76.5), (46.5, 76.5), (52.5, 81.5)])
        # a cable machine fed from an infinity chest, its output inserter putting cables on a belt that four inserters empty into chests
        for x in range(30, 61):
            put("transport-belt", x + 0.5, 100.5, east)
        put("infinity-chest", 32.5, 97.5, item="copper-plate")
        put("inserter", 33.5, 97.5, 12)
        lua(f"local e=s.create_entity{{name='assembling-machine-2', position={{x={ox + 35.5},y={oy + 97.5}}}, force=f}} e.set_recipe('copper-cable')")
        put("inserter", 35.5, 99.5, north)
        for x in (56.5, 57.5, 58.5, 59.5):
            put("inserter", x, 101.5, north)
            put("iron-chest", x, 102.5)
        chain([(33.5, 99.5), (40.5, 99.5), (47.5, 99.5), (54.5, 99.5), (60.5, 102.5)])
        # chest to chest, and machine to chest
        put("infinity-chest", 31.5, 118.5, item="iron-plate")
        put("inserter", 31.5, 119.5, 0)
        put("iron-chest", 31.5, 120.5)
        put("infinity-chest", 40.5, 117.5, item="copper-plate")
        put("inserter", 41.5, 117.5, 12)
        lua(f"local e=s.create_entity{{name='assembling-machine-2', position={{x={ox + 43.5},y={oy + 117.5}}}, force=f}} e.set_recipe('copper-cable')")
        put("inserter", 43.5, 119.5, 0)
        put("iron-chest", 43.5, 120.5)
        chain([(33.5, 119.5), (40.5, 119.5), (47.5, 119.5)])
        for x, y in ((36.5, 62.5), (34.5, 73.5), (38.5, 95.5), (36.5, 121.5)):
            lua(f"local e=s.create_entity{{name='electric-energy-interface', position={{x={ox + x},y={oy + y}}}, force=f}} e.electric_buffer_size=1e10 e.power_production=1e8 e.power_usage=0")
        time.sleep(4)

        def counted_at(y, x, item):
            return int(lua(f"rcon.print(s.find_entities_filtered{{name='iron-chest', position={{x={ox + x},y={oy + y}}}, radius=0.4}}[1].get_item_count('{item}'))"))

        def counted_item(y_chest, xs, item):
            total = 0
            for x in xs:
                total += int(lua(f"rcon.print(s.find_entities_filtered{{name='iron-chest', position={{x={ox + x},y={oy + y_chest}}}, radius=0.4}}[1].get_item_count('{item}'))"))
            return total

        def counted(y_chest, xs):
            total = 0
            for x in xs:
                total += int(lua(f"rcon.print(s.find_entities_filtered{{name='iron-chest', position={{x={ox + x},y={oy + y_chest}}}, radius=0.4}}[1].get_item_count('iron-plate'))"))
            return total

        game.run("game.speed = 10")
        for bonus in range(0, 8):
            game.run(f"game.players[1].force.inserter_stack_size_bonus = {bonus}")
            time.sleep(2)
            chest0, mc0 = counted_at(120.5, 31.5, 'iron-plate'), counted_at(120.5, 43.5, 'copper-cable')
            cables0 = counted_item(102.5, (56.5, 57.5, 58.5, 59.5), 'copper-cable')
            drop0, pick0, tick0 = counted(62.5, (56.5, 57.5, 58.5, 59.5)), counted(82.5, (50.5,)), int(game.run("rcon.print(game.tick)").strip())
            time.sleep(12)
            cables1 = counted_item(102.5, (56.5, 57.5, 58.5, 59.5), 'copper-cable')
            drop1, pick1, tick1 = counted(62.5, (56.5, 57.5, 58.5, 59.5)), counted(82.5, (50.5,)), int(game.run("rcon.print(game.tick)").strip())
            seconds = (tick1 - tick0) / 60
            machine = (cables1 - cables0) / seconds
            chest = (counted_at(120.5, 31.5, 'iron-plate') - chest0) / seconds
            machine_chest = (counted_at(120.5, 43.5, 'copper-cable') - mc0) / seconds
            print("hand", 1 + bonus, "drop on belt", round((drop1 - drop0) / seconds, 2), "take from belt", round((pick1 - pick0) / seconds, 2), "machine to belt", round(machine, 2), "chest to chest", round(chest, 2), "machine to chest", round(machine_chest, 2))
        game.run("game.speed = 1")
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
