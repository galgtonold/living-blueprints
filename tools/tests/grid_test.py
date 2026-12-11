"""The icon view of the blueprints list works as the game's blueprint library: each blueprint has a slot of its own, a click takes it into the
hand and leaves a hand in its slot, a click puts it down in an empty slot, on another blueprint (swapped: that one is then in the hand), back
in its own slot, or in a folder; the rows are whole, with a row more when the last is full. See runtime/library/grid_order.lua.

Usage: python tools/tests/grid_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import sys

import integration_test as t
import player_test as pt

FOLDER = "Grid test"
LUA = "/sc __living-blueprints__ local g = package.loaded['__living-blueprints__/runtime/library/grid_order.lua'] "


def main() -> int:
    with pt.joined_game() as game:
        game.call("ensure_character")
        game.run("game.players[1].clear_cursor()")
        # Three blueprints of a chest each, in a folder of their own (named by the tick: a world kept from an earlier run has that run's in its folder).
        global FOLDER
        FOLDER = "Grid test " + game.rcon.command("/sc rcon.print(tostring(game.tick))").strip()
        ids = {}
        for index, name in enumerate(["Grid A", "Grid B", "Grid C"]):
            x = 900 + index * 4
            game.run("local s = game.surfaces.nauvis s.create_entity{name = 'wooden-chest', position = {%d.5, 900.5}, force = 'player'}" % x)
            ids[name] = game.call("create_design", name, x, 900, x + 1, 901)["id"]
            game.run("__living-blueprints__ package.loaded['__living-blueprints__/runtime/library/library.lua'].set_meta(%r, { group = %r })" % (ids[name], FOLDER))
        a, b, c = ids["Grid A"], ids["Grid B"], ids["Grid C"]

        def show(folder=FOLDER):
            game.run("__living-blueprints__ storage.lb.design_view = storage.lb.design_view or {} "
                     "storage.lb.design_view[1] = { mode = 'grid', folder = %r, text = '' } "
                     "package.loaded['__living-blueprints__/runtime/gui.lua'].build(game.players[1])" % folder)

        def names(prefix):
            return game.call("gui_names", "lb-frame", prefix)["names"]

        def slot(id, folder=FOLDER):
            return game.rcon.command(LUA + "rcon.print(tostring(g.slot_of(%r, %r)))" % (folder, id)).strip()

        def cursor():
            return game.rcon.command("/sc local c = game.players[1].cursor_stack "
                                     "rcon.print(c.valid_for_read and (c.label or c.name) or '')").strip()

        show()
        t.check("the icon view shows the three blueprints in the first slots, by name", [slot(a), slot(b), slot(c)] == ["1", "2", "3"],
                [slot(a), slot(b), slot(c)])
        t.check("and the rest of the row as empty slots", len(names("lb-grid-empty-")) == 5, names("lb-grid-empty-"))

        game.call("gui_click", "lb-slot-" + a, {"definition": a})
        t.check("a click takes a blueprint into the hand", cursor() == "Grid A", cursor())
        t.check("and its slot shows a hand", names("lb-grid-hand") == ["lb-grid-hand"] and "lb-slot-" + a not in names("lb-slot-"),
                [names("lb-grid-hand"), names("lb-slot-")])

        game.call("gui_click", "lb-grid-empty-6", {"slot": 6})
        t.check("a click on an empty slot puts it there", slot(a) == "6" and cursor() == "" and names("lb-grid-hand") == [],
                [slot(a), cursor(), names("lb-grid-hand")])
        t.check("and the slot it left is empty", "lb-grid-empty-1" in names("lb-grid-empty-"), names("lb-grid-empty-"))

        game.call("gui_click", "lb-slot-" + b, {"definition": b})
        # (a click on a blueprint's slot with one in the hand: the game itself first swaps the hand with the slot, so the hand holds the clicked
        # one, not the one taken up; then the mod hears of the click, see control.lua's on_gui_inventory_action)
        game.run("__living-blueprints__ local gui = package.loaded['__living-blueprints__/runtime/gui.lua'] local p = game.players[1] "
                 "p.cursor_stack.set_stack({ name = 'blueprint', count = 1 }) "
                 "gui.grid_swapped = true gui.click(p, { name = 'lb-slot-%s', tags = { definition = '%s' } }) gui.grid_swapped = nil" % (a, a))
        t.check("a click on another blueprint swaps them, and takes that one up", slot(b) == "6" and slot(a) == "2" and cursor() == "Grid A",
                [slot(a), slot(b), cursor()])
        t.check("its hand in the slot the other one left", names("lb-grid-hand") == ["lb-grid-hand"]
                and "lb-slot-" + b in names("lb-slot-"), [names("lb-grid-hand"), names("lb-slot-")])

        game.call("gui_click", "lb-grid-hand", {"slot": 2})
        t.check("a click on the hand puts it back", slot(a) == "2" and cursor() == "" and names("lb-grid-hand") == [],
                [slot(a), cursor(), names("lb-grid-hand")])

        game.call("gui_click", "lb-slot-" + c, {"definition": c})
        game.run("game.players[1].clear_cursor()")
        game.wait_ticks(2)
        t.check("emptying the hand (Q) shows the blueprint in its slot again", names("lb-grid-hand") == [] and "lb-slot-" + c in names("lb-slot-"),
                [names("lb-grid-hand"), names("lb-slot-")])

        counts = game.rcon.command(LUA + "rcon.print(g.slot_count(8) .. ' ' .. g.slot_count(7) .. ' ' .. g.slot_count(0))").strip()
        t.check("the last slot of a row taken gets a row more; a row with a gap does not; an empty folder shows one row", counts == "16 8 8", counts)

        # Into a folder: the book is clicked with the blueprint in the hand.
        game.run("__living-blueprints__ package.loaded['__living-blueprints__/runtime/library/folders.lua'].add(%r)" % (FOLDER + "/Inner"))
        show()
        t.check("a folder takes a slot like a blueprint, the first free one", slot("folder:Inner") == "1"
                and "lb-folder-go-Inner" in game.call("gui_names", "lb-frame", "lb-folder-go-")["names"], slot("folder:Inner"))
        game.call("gui_click", "lb-slot-" + c, {"definition": c})
        game.call("gui_click", "lb-folder-go-Inner", {"path": FOLDER + "/Inner"})
        t.check("a click on a folder moves the blueprint in the hand into it", game.call("definition", c)["group"] == FOLDER + "/Inner"
                and cursor() == "", [game.call("definition", c)["group"], cursor()])
        t.check("and its slot here is empty", "lb-slot-" + c not in names("lb-slot-"), names("lb-slot-"))

        # From another folder: taken up here, put down in an empty slot of the folder looked at then.
        game.call("gui_click", "lb-slot-" + b, {"definition": b})
        show(FOLDER + "/Inner")
        game.call("gui_click", "lb-grid-empty-4", {"slot": 4})
        t.check("a blueprint taken in one folder is put down in a slot of another", game.call("definition", b)["group"] == FOLDER + "/Inner"
                and slot(b, FOLDER + "/Inner") == "4" and slot(b) == "nil", [game.call("definition", b)["group"], slot(b, FOLDER + "/Inner")])

        # Folders are taken up and put down as blueprints are.
        show()
        inner = FOLDER + "/Inner"
        game.call("gui_click", "lb-folder-go-Inner", {"path": inner})
        t.check("a click takes a folder up (its book in the hand)", cursor() == "Inner" and names("lb-grid-hand") == ["lb-grid-hand"],
                [cursor(), names("lb-grid-hand")])
        game.call("gui_click", "lb-grid-empty-8", {"slot": 8})
        t.check("and puts it down in an empty slot", slot("folder:Inner") == "8" and cursor() == "", [slot("folder:Inner"), cursor()])
        t.check("with a row more, the last slot of the row being taken", "lb-grid-empty-16" in names("lb-grid-empty-"), names("lb-grid-empty-"))

        # A folder whose last blueprint is taken out stays.
        show(inner)
        game.call("gui_click", "lb-slot-" + b, {"definition": b})
        show()
        game.call("gui_click", "lb-grid-empty-7", {"slot": 7})
        show(inner)
        game.call("gui_click", "lb-slot-" + c, {"definition": c})
        show()
        game.call("gui_click", "lb-grid-empty-5", {"slot": 5})
        t.check("a folder emptied by taking its blueprints out stays, in its slot", slot("folder:Inner") == "8" and slot(b) == "7"
                and slot(c) == "5" and "lb-folder-go-Inner" in game.call("gui_names", "lb-frame", "lb-folder-go-")["names"],
                [slot("folder:Inner"), slot(b), slot(c), game.call("gui_names", "lb-frame", "lb-folder-go-")["names"]])

        # A folder put on another goes inside it.
        game.run("__living-blueprints__ package.loaded['__living-blueprints__/runtime/library/folders.lua'].add(%r)" % (FOLDER + "/Other"))
        show()
        game.call("gui_click", "lb-folder-go-Inner", {"path": inner})
        game.call("gui_click", "lb-folder-go-Other", {"path": FOLDER + "/Other"})
        folders_now = game.call("gui_names", "lb-frame", "lb-folder-go-")["names"]
        t.check("a folder put on another folder is moved inside it", "lb-folder-go-Inner" not in folders_now and "lb-folder-go-Other" in folders_now
                and cursor() == "", [folders_now, cursor()])
        show(FOLDER + "/Other")
        t.check("and is there", "lb-folder-go-Inner" in game.call("gui_names", "lb-frame", "lb-folder-go-")["names"],
                game.call("gui_names", "lb-frame", "lb-folder-go-")["names"])

        # The list view keeps its order by name, and a click there still only gives the blueprint.
        game.run("__living-blueprints__ storage.lb.design_view[1] = { mode = 'list', folder = %r, text = '' } "
                 "package.loaded['__living-blueprints__/runtime/gui.lua'].build(game.players[1])" % FOLDER)
        game.call("gui_click", "lb-slot-" + a, {"definition": a})
        t.check("in the list view a click gives the blueprint and moves nothing", cursor() == "Grid A" and slot(a) == "2", [cursor(), slot(a)])
        game.run("game.players[1].clear_cursor()")

    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
