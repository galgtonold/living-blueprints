"""Real designs that went wrong (tools/fixtures/), opened, wired up and read back.

circuit_belt_loop: the circuit machines at the end of the line cannot put their circuits on a lane that is full, so the cable machines that feed them
directly cannot get rid of their cables. The cause is the full lane of circuits, for every machine that is held back, not "waits for copper cables".
circuit_splitter_output: the same with a splitter; what could arrive at the end of the output belt is never more than all the machines make.
stack_inserter_gears: stack inserters stack the belt they put onto, and the belts after it, also from the side.
gear_side_load: a lane filled where another belt side-loads onto it is named there, not at the end of the belt.
gear_side_load_singles: single items side-loaded onto a lane of stacks take a slot each.

Usage: python tools/tests/fixture_test.py [step ...]   (or python tools/run_all.py fixture_test:gleba_eggs)
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import contextlib
import sys

import integration_test as t
import belt_limit_test as bl
import player_test as pt

FIXTURES = (_paths.TOOLS / "fixtures")


def load(game, name):
    # (the design the import made, by its id: the list is in the order of the names, which a design without one takes from what it makes)
    design = game.call("import_text", (FIXTURES / name).read_text().strip())["ids"][-1]
    game.call("lab_open_player", design)
    # (the first figures of the design as it opened, then wired up and its figures again: in ticks, not in fixed seconds, which took 15 a design)
    t.wait_until(lambda: bl.figured(game), 30)
    game.call("wire_run")
    game.wait_ticks(120)
    game.call("flow_refresh_now")
    # (until the figures are worked out: done a slice a tick, they take longer on a large design than a fixed wait)
    t.wait_until(lambda: game.last_flow_report().get("machines") and not (game.last_flow_report().get("debug") or {}).get("job"), 180)
    game.wait_ticks(60)
    t.wait_until(lambda: game.last_flow_report().get("machines") and not (game.last_flow_report().get("debug") or {}).get("job"), 180)
    return design


# The research the designs were seen in (a game that has everything): the figures change a lot with it, a design that is held back with a hand
# of 3 works with one of 0 and the other way round. Each step sets what it needs and puts the game's own back afterwards, so the steps run in any
# order and on any game (run_all hands them out in bundles, see run_all.STEP_SUITES).
SEEN = {"inserter": 3, "stack_inserter": 11, "belt_stack": 3}


@contextlib.contextmanager
def research(game, levels=None):
    snapshot = game.call("research_snapshot")
    try:
        if levels:
            game.call("research_set", levels)
        yield snapshot
    finally:
        game.call("research_restore", snapshot)



def circuits(game):
    """Circuit and gear designs: a full lane of circuits, a splitter, stacked and side-loaded gears, a belt of cable between inserters."""
    with research(game, SEEN):
        load(game, "circuit_belt_loop.txt")
        machines = game.last_flow_report().get("machines", [])
        held = [m for m in machines if m["max"] > 0 and m["crafts"] < m["max"] * 0.95]
        t.check("some machines are held back in the faulty design", len(held) >= 3, len(held))
        circuits = [m for m in held if m["recipe"] == "electronic-circuit"]
        t.check("every circuit machine that is held back is told its output lane is full of circuits",
                circuits and all((m.get("diagnosis") or {}).get("kind") == "lane_full" and m["diagnosis"]["root"] == ["electronic-circuit"] for m in circuits), circuits)
        cables = [m for m in held if m["recipe"] == "copper-cable" and m["crafts"] < m["max"] * 0.5]
        # (held up further on, or their own belt full of the circuits: both name the circuits)
        t.check("the cable machines that cannot deliver are held up by the circuits, not by their own cables",
                cables and all((m.get("diagnosis") or {}).get("kind") in ("consumer_blocked", "lane_full") and m["diagnosis"]["root"] == ["electronic-circuit"]
                               for m in cables), cables)
        t.check("no machine of it is blamed on waiting for cables alone",
                not any((m.get("diagnosis") or {}).get("kind") is None and (m.get("limited_by") or "").startswith("input:copper-cable") for m in held), held)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        load(game, "circuit_splitter_output.txt")
        ends = game.last_flow_report().get("ends", [])
        circuit_ends = [e for e in ends if "electronic-circuit" in e.get("arriving", "") or "electronic-circuit" in e.get("up_to", "")]
        t.check("the end of the output belt shows what is made, and no more than the machines make at most",
                circuit_ends and "10/s" in circuit_ends[0]["up_to"] and "10/s" in circuit_ends[0]["arriving"], circuit_ends)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # Legendary stack inserters that put the gears of a fast machine onto a turbo belt in stacks of four, some onto its side: the belt carries
        # the 110 a second the game makes (counted at one gear a slot, the machine was held to 54 % by a full lane).
        load(game, "stack_inserter_gears.txt")
        summary = game.call("lab_flow_summary")
        gears = [m for m in summary.get("machines", []) if m["recipe"] == "iron-gear-wheel"]
        t.check("a gear machine whose stack inserters stack the output belt runs at full speed",
                gears and gears[0]["max"] > 50 and gears[0]["crafts"] >= gears[0]["max"] * 0.99, gears)
        gear_ends = [e for e in summary.get("ends", []) if "iron-gear-wheel" in (e.get("arriving") or "")]
        t.check("and its belt brings the 110 gears a second to the end", gear_ends and "110.2/s" in gear_ends[0]["arriving"], gear_ends)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # Two gear machines whose belts of stacked gears meet, the second's put onto the side of the first's: the lane they share fills up there,
        # and the second machine points at that place, where the belts meet (it pointed at the end of the belt, full all the way from there).
        load(game, "gear_side_load.txt")
        machines = game.call("lab_flow_summary").get("machines", [])
        first = [m for m in machines if m["crafts"] >= m["max"] * 0.99]
        held = [m for m in machines if m["crafts"] < m["max"] * 0.7]
        places = game.call("lab_machine_places", [m["x"] for m in held], [m["y"] for m in held]) if held else []
        t.check("of two gear machines that side-load stacked gears, the second is held back to about 59 %",
                len(first) == 1 and len(held) == 1 and 0.55 < held[0]["crafts"] / held[0]["max"] < 0.63, machines)
        t.check("and points where its belt joins the first's, not at the end of the belt",
                first and held and places and places[0] and places[0][0]["x"] == first[0]["x"] - 3 and places[0][0]["y"] == held[0]["y"] - 11,
                (machines, places))
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # The same with the second machine's gears put on one at a time (normal bulk inserters): side-loaded onto the lane of stacks, a gear takes
        # a slot of its own, and the slots the stacks leave hold 16 a second: 8 crafts, as in the game (counted in items, it was taken to make 30).
        load(game, "gear_side_load_singles.txt")
        machines = game.call("lab_flow_summary").get("machines", [])
        held = [m for m in machines if m["crafts"] < m["max"] * 0.7]
        places = game.call("lab_machine_places", [m["x"] for m in held], [m["y"] for m in held]) if held else []
        t.check("single gears side-loaded onto a lane of stacks get only the slots the stacks leave: about 8 crafts a second",
                len(held) == 1 and 7.5 < held[0]["crafts"] < 8.8 and (held[0].get("diagnosis") or {}).get("kind") == "lane_full", machines)
        t.check("and that machine points where its belt joins, too",
                held and places and places[0] and places[0][0]["y"] == held[0]["y"] - 11, (machines, places))
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # A circuit machine held back by its belt of cable, at a tile where inserters put cable on and take it off: the status names that belt and
        # the line goes to it (the lane between those inserters had no tile, and the status read "[entity=nil] full").
        load(game, "cable_belt_between_inserters.txt")
        machines = game.call("lab_flow_summary").get("machines", [])
        belts = [m["diagnosis"] for m in machines if (m.get("diagnosis") or {}).get("kind") == "belt"]
        t.check("a machine held back by its belt of cable names the belt and where it is",
                belts and all(d.get("belt") == "transport-belt" and d.get("at") for d in belts), machines)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")


def circuits_own_research(game):
    """Circuit designs seen with the game's own research: belt ends, cable inserters, a full lane, wiring up undone."""
    with research(game, None):
        # What could still arrive at the end of a belt that splits to several rows of machines is what the supply brings less what all of them
        # take: 7.5 a second of circuits and of plastic on their lanes, 18 machines that take 3 of each, so 4.5 at every end (each row's end
        # counted as if the others took nothing came to 6.5, and the end past the splitters to the whole 7.5).
        load(game, "red_circuit_loop.txt")
        ends = game.call("lab_flow_summary").get("ends", [])
        circuit_ends = [e for e in ends if "electronic-circuit" in (e.get("up_to") or "")]
        t.check("every end of the circuit and plastic belt could get at most what the machines leave: 4.5 a second",
                len(circuit_ends) >= 3 and all("[item=electronic-circuit] 4.5/s" in e["up_to"] and "[item=plastic-bar] 4.5/s" in e["up_to"] for e in circuit_ends),
                circuit_ends)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # Cable machines that hand their cable straight to circuit machines: the inserters between them are what is too slow (they swing as fast as
        # they can), on both sides, and the lines go to them, not to the cable machines.
        load(game, "cable_inserters.txt")
        machines = game.call("lab_flow_summary").get("machines", [])
        circuits = [m for m in machines if m["recipe"] == "electronic-circuit"]
        cables = [m for m in machines if m["recipe"] == "copper-cable"]
        t.check("circuit machines fed cable straight from the cable machines are held up by those inserters",
                circuits and all(m.get("cause_kind") == "inserter" and m.get("cause_item") == "copper-cable" for m in circuits), circuits)
        t.check("and the cable machines by their inserters that hand the cable over, not by a full belt",
                cables and all(m.get("cause_kind") == "inserter_out" for m in cables), cables)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # A row of circuit machines whose output belt fills up at the last of them: that machine, and the cable machine held up by it, point at the
        # belt where the circuits are put on, not at a machine.
        load(game, "circuit_full_lane.txt")
        machines = game.call("lab_flow_summary").get("machines", [])
        last = [m for m in machines if m["recipe"] == "electronic-circuit" and m["crafts"] < m["max"] * 0.9]
        places = game.call("lab_machine_places", [m["x"] for m in last], [m["y"] for m in last]) if last else []
        t.check("the circuit machine whose output belt is full points at the belt, where it puts the circuits on",
                last and places and all(abs(p["y"] - m["y"]) >= 1.5 and abs(p["x"] - m["x"]) < 1.5 for m, ps in zip(last, places) for p in ps),
                (last, places))
        # Wiring up from the top bar is in the game's undo queue: what it added goes again.
        design = game.call("import_text", (FIXTURES / "circuit_belt_loop.txt").read_text().strip())["ids"][-1]
        game.call("lab_open_player", design)
        t.wait_until(lambda: bl.figured(game), 30)

        def count():
            # (the editing area is all that is on that surface while one design is open)
            return int(game.run("rcon.print(game.surfaces['living-blueprints-lab'].count_entities_filtered{force='lb-editor'})").strip())

        # (the design came with its inputs: they are taken out, so that there is something to add)
        game.run("for _, e in pairs(game.surfaces['living-blueprints-lab'].find_entities_filtered{name='lb-supply'}) do e.destroy() end")
        before = count()
        game.call("gui_click", "lb-wire")
        game.wait_ticks(60)
        wired = count()
        t.check("wiring up adds inputs and outputs", wired > before, (before, wired))
        game.call("undo_queue_apply")
        t.check("what Ctrl+Z does with it takes them away again", count() == before, (before, wired, count()))
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")


def robot_frames_and_acid(game):
    """A robot frame row's supplies and pipes, and the editing area's permission group; an acid plant piped to a battery plant."""
    with research(game, None):
        # ---- a robot frame row copied from the editing area: its supplies and infinity pipes come in set as they were
        design = game.call("import_text", (FIXTURES / "robot_frames.txt").read_text().strip())["ids"][-1]
        game.call("lab_open_player", design)
        game.wait_ticks(120)

        def group():
            return game.run("local p = game.players[1] rcon.print(p.permission_group and p.permission_group.name or '-') "
                            "rcon.print(tostring(p.permission_group == nil or p.permission_group.allows_action(defines.input_action.open_character_gui)))").split()

        t.wait_until(lambda: group()[0].startswith("lb-editing-area"), 120)
        t.check("in the editing area the game may not open the character's window (E is the picker's)", group()[1] == "false", group())
        supplies = game.call("lab_flow_summary").get("supplies", [])
        t.check("the imported supplies keep their items", any("steel-plate" in (s.get("right") or []) for s in supplies), supplies)
        fluids = game.run("local n = {} for _, e in pairs(game.surfaces['living-blueprints-lab'].find_entities_filtered{name='lb-infinity-pipe-h'}) do "
                          "local f = e.get_infinity_pipe_filter() n[#n+1] = f and f.name or '-' end table.sort(n) rcon.print(table.concat(n, ' '))").strip()
        t.check("and the infinity pipes their fluids", fluids == "lubricant sulfuric-acid", fluids)
        # Wired up afresh: the circuits on the one belt that reaches every machine wanting them, on the side the batteries are not side-loaded onto;
        # the lower belt only steel.
        game.run("for _, e in pairs(game.surfaces['living-blueprints-lab'].find_entities_filtered{name='lb-supply'}) do e.destroy() end")
        game.call("wire_run")
        game.wait_ticks(60)
        game.call("flow_refresh_now")
        t.wait_until(lambda: game.last_flow_report().get("machines") and not (game.last_flow_report().get("debug") or {}).get("job"), 300)
        game.wait_ticks(30)
        supplies = game.call("lab_flow_summary").get("supplies", [])
        circuits = [s for s in supplies if "electronic-circuit" in (s.get("left") or []) + (s.get("right") or [])]
        steel = [s for s in supplies if "steel-plate" in (s.get("left") or []) + (s.get("right") or [])]
        t.check("each item on as few belts as reach its machines: the circuits on one belt, on one side only",
                len(circuits) == 1 and len((circuits[0].get("left") or []) + (circuits[0].get("right") or [])) == 1, supplies)
        t.check("and the lower belt brings steel alone", len(steel) == 1 and set((steel[0].get("left") or []) + (steel[0].get("right") or [])) == {"steel-plate"},
                supplies)
        frames = [m for m in game.last_flow_report().get("machines", []) if m["recipe"] == "flying-robot-frame"]
        t.check("so the batteries get on, and both frame makers work", len(frames) == 2 and all(m["crafts"] >= m["max"] * 0.95 for m in frames), frames)
        # A frame maker without the inserter that takes its frames out: that is what it is told, not that it waits for batteries.
        o = game.call("lab_origin", design)
        game.run("for _, e in pairs(game.surfaces['living-blueprints-lab'].find_entities_filtered{name='inserter', position={%s, %s}, radius=0.3}) do e.destroy() end"
                 % (o["x"] + 23.5, o["y"] + 7.5))
        game.call("flow_refresh_now")
        t.wait_until(lambda: game.last_flow_report().get("debug") and not game.last_flow_report()["debug"].get("job"), 300)
        game.wait_ticks(30)
        stopped = [m for m in game.last_flow_report().get("machines", []) if m["recipe"] == "flying-robot-frame" and m["crafts"] < m["max"] * 0.5]
        t.check("a frame maker with nothing to take its frames out is told so",
                len(stopped) == 1 and (stopped[0].get("diagnosis") or {}).get("kind") == "no_output", stopped)
        # Taken away, its figure goes at once (not dimmed until the new figures are in).
        def marks_at(x, y):
            return int(game.rcon.command("/sc __living-blueprints__ local open = storage.lb.lab.open[1] local n = 0 "
                                         "for i, owner in pairs(open.flow_mark_owner or {}) do local m = open.flow_marks[i] "
                                         "if m and m.valid and math.abs(owner.x - %s) < 1 and math.abs(owner.y - %s) < 1 then n = n + 1 end end "
                                         "rcon.print(tostring(n))" % (x, y)).strip() or "0")
        sx, sy = stopped[0]["x"], stopped[0]["y"]
        # (the machine status is drawn when it is switched on)
        if game.rcon.command("/sc __living-blueprints__ rcon.print(tostring(storage.lb.efficiency_view and storage.lb.efficiency_view[1] or false))").strip() != "true":
            game.call("gui_click", "lb-efficiency")
        t.wait_until(lambda: marks_at(sx, sy) > 0, 300)
        had = marks_at(sx, sy)
        game.run("local s = game.surfaces['living-blueprints-lab'] local m = s.find_entities_filtered{name='assembling-machine-2', position={%s, %s}, radius=0.5}[1] "
                 "game.players[1].mine_entity(m, true)" % (sx, sy))
        t.check("a machine taken away loses its figure at once", had > 0 and marks_at(sx, sy) == 0, (had, marks_at(sx, sy)))
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")
        t.wait_until(lambda: not group()[0].startswith("lb-editing-area"), 120)
        t.check("out of the editing area the player is back in their own group, and E opens the character's window again", group()[1] == "true", group())

        # ---- an acid plant piped to a battery plant, its water pipe ending under a belt: water is brought at a free side of that pipe, and no acid
        # (the acid plant makes it)
        design = game.call("import_text", (FIXTURES / "acid_battery.txt").read_text().strip())["ids"][-1]
        game.call("lab_open_player", design)
        game.wait_ticks(120)
        wired = game.call("wire_run")
        fluids = game.run("local n = {} for _, e in pairs(game.surfaces['living-blueprints-lab'].find_entities_filtered{name={'lb-infinity-pipe-h','lb-infinity-pipe'}}) do "
                          "local f = e.get_infinity_pipe_filter() n[#n+1] = f and f.name or '-' end table.sort(n) rcon.print(table.concat(n, ' '))").strip()
        t.check("wiring up brings the acid plant its water, at a free side of its open pipe", "water" in fluids.split()
                and not any("water" in str(reason) for reason in wired["skipped"]), (fluids, wired["skipped"]))
        t.check("and no acid for the battery plant, which the acid plant makes", "sulfuric-acid" not in fluids.split()
                and not any("sulfuric" in str(reason) for reason in wired["skipped"]), (fluids, wired["skipped"]))
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")


def purple_science_and_rails(game):
    """Purple science held back by furnaces; rail makers held back by their output inserters (no hand bonus)."""
    with research(game, None):
        # ---- purple science with one furnace maker for twelve science makers: the science names the furnaces, not the rails it also waits for; the
        # rail makers, which make more than is used, are told they do as much as is used, not that their belt ends in a dead end
        load(game, "purple_science_furnaces.txt")
        machines = game.last_flow_report().get("machines", [])
        waiting = [m for m in machines if m["recipe"] == "production-science-pack" and m["crafts"] < m["max"] * 0.95]
        t.check("science makers that wait name the electric furnaces", waiting and all((m.get("diagnosis") or {}).get("item") == "electric-furnace"
                for m in waiting), waiting)
        # (and so does the line shown under them: the solver's own limit of some of them is the rails, which the furnaces hold back further on)
        shown = [m for m in game.call("lab_flow_summary").get("machines", []) if m.get("recipe") == "production-science-pack"
                 and len(m.get("lines") or []) > 1 and m["lines"][1] != "lb.flow-as-used"]
        t.check("and the line under them shows the furnaces, not the rails", shown and all(
            "electric-furnace" in m["lines"][1] and "item=rail" not in m["lines"][1] for m in shown), [m.get("lines") for m in shown])
        # (and the production report's root cause too: it once followed the rails to their idle makers and blamed the science makers themselves)
        causes = [m for m in game.call("lab_causes", "fixture_purple.lua").get("machines", [])
                  if m.get("recipe") == "production-science-pack" and m.get("cause_kind")]
        t.check("and the report's root cause is too few electric furnaces", causes and all(
            m["cause_kind"] == "short" and m.get("cause_item") == "electric-furnace" for m in causes), causes)
        rails = [m for m in machines if m["recipe"] == "rail" and m["crafts"] < m["max"] * 0.95]
        t.check("and the rail makers do as much as is used", rails and all((m.get("diagnosis") or {}).get("kind") == "demand" for m in rails), rails)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")

        # ---- two rail makers fed iron sticks straight from one stick maker, each with its rails taken out by inserters slower than it makes them:
        # the rail makers are held back by those inserters (the solving says they wait for sticks, but the stick maker cannot get rid of its
        # sticks), and the stick maker by the rail makers, not by its sticks (with no hand bonus, as the game it was seen in)
        game.call("research_set", {"inserter": 0, "stack_inserter": 0, "belt_stack": 0})
        load(game, "rails_one_inserter.txt")
        machines = game.last_flow_report().get("machines", [])
        rails = [m for m in machines if m["recipe"] == "rail"]
        sticks = [m for m in machines if m["recipe"] == "iron-stick"]
        t.check("the rail makers are held back by the inserters that take their rails out", rails and all(
            (m.get("diagnosis") or {}).get("kind") == "inserter" and m["diagnosis"].get("out") and m["diagnosis"].get("item") == "rail"
            for m in rails), rails)
        t.check("the stick maker by the rail makers, not by its own sticks", sticks and all(
            (m.get("diagnosis") or {}).get("kind") == "consumer_blocked" and m["diagnosis"].get("root") == ["rail"] for m in sticks), sticks)
        causes = game.call("root_causes", machines)
        t.check("the report's biggest problem is the rail inserters", causes and causes[0]["kind"] == "inserter_out"
                and causes[0]["item"] == "rail", causes)
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")


def gleba_bacteria(game):
    """Copper bacteria past three furnaces on Gleba: what the furnaces smelt and wait for, and where the bacteria spoil."""
    with research(game, SEEN):
        # ---- copper bacteria (Gleba) past three furnaces on a long snake of belt, a filter splitter taking the spoilage off to a nutrients machine:
        # the furnaces are told they smelt copper ore, the bacteria spoil into it on the way, and how many more bacteria machines it would take
        # to keep the furnaces busy is a handful (it read 8000115: the spoil point's own speed counted as what was lacked)
        # (not wired up: a drain at the end of the snake would take the bacteria away before they spoil)
        design = game.call("import_text", (FIXTURES / "copper_bacteria_furnaces.txt").read_text().strip())["ids"][-1]
        game.call("lab_open_player", design)
        t.wait_until(lambda: bl.figured(game), 30)
        game.call("lab_set_surface", "gleba")
        # (opened where it is built for Nauvis first, which cannot keep the recipe: set again where it can)
        game.run("local e = game.surfaces['living-blueprints-lab'].find_entities_filtered{name = 'assembling-machine-3'}[1] if e then e.set_recipe('copper-bacteria') end")
        game.call("flow_refresh_now")
        game.wait_ticks(60)
        t.wait_until(lambda: game.last_flow_report().get("machines") and not (game.last_flow_report().get("debug") or {}).get("job"), 180)
        report = game.last_flow_report()
        machines = report.get("machines", [])
        furnaces = [m for m in machines if m["name"] == "electric-furnace"]
        t.check("the three furnaces are told they smelt copper ore", len(furnaces) == 3 and all(m.get("recipe") == "copper-plate" for m in furnaces),
                [(m["name"], m.get("recipe")) for m in machines])
        t.check("and smelt what the bacteria machine makes", abs(sum(m["crafts"] for m in furnaces)
                - sum(m["crafts"] for m in machines if m.get("recipe") == "copper-bacteria") * 0.1) < 0.01, machines)
        # (the bacteria machine runs at a quarter of its speed, held back by its own mash inserter: the furnaces wait for bacteria that its inserter
        # holds back, not for more bacteria machines; where more makers are named, a handful - it read 8000115 once)
        said = [m.get("diagnosis") or {} for m in furnaces]
        t.check("and they wait for bacteria, held back by the mash inserter of the bacteria machine, or for a handful more bacteria machines",
                all((d.get("kind") == "supplier_blocked" and d.get("item") == "copper-bacteria" and d.get("root") == ["yumako-mash"])
                    or (d.get("kind") == "short" and isinstance(d.get("more"), int) and 1 <= d["more"] <= 50) for d in said), said)
        # (the bacteria spoil over a stretch, in many places: the editor labels it once, the other places a dot)
        points = [p for p in report.get("spoiling") or [] if p.get("item") == "copper-bacteria"]
        labels = [m for m in game.call("flow_marks")["texts"] if "lb.flow-spoils-into" in m and "copper-bacteria" in m]
        print(f"   {len(points)} places where bacteria spoil, {len(labels)} labels")
        t.check("where the bacteria spoil is labelled once, not at each of its places", len(labels) == 1, (len(points), labels))
        game.call("gui_click", "lb-discard")
        game.call("gui_click", "lb-do-discard")


# ---- biochambers (Gleba), which burn nutrients: nutrients spoil, so one that nothing brings them to is not fuelled by hand and does
# not run (it read 100 %); one that gets them back from what it makes runs, as if filled once; eggs handed over on the ground go round
# the egg biochamber's loop; and eggs a supply belt holds that are taken faster than they hatch never hatch (they were said to)
def biochambers(game, fixture, others="pentapod-egg"):
    design = game.call("import_text", (FIXTURES / fixture).read_text().strip())["ids"][-1]
    game.call("lab_open_player", design)
    t.wait_until(lambda: bl.figured(game), 30)
    game.call("lab_set_surface", "gleba")
    # (opened where it is built for Nauvis first, which cannot keep the recipes: set again where they can be, the west one nutrients)
    game.run("local list = game.surfaces['living-blueprints-lab'].find_entities_filtered{name = 'biochamber'} "
             "table.sort(list, function(a, b) return a.position.x < b.position.x end) "
             "for i, e in ipairs(list) do e.set_recipe(i == 1 and 'nutrients-from-yumako-mash' or '%s') end" % others)
    # (until the figures of the recipes just set are in, not stale: within half a second of the last job a change is only marked, and the
    # job begins later, so a wait for "no job" alone took the figures of before - under a busy machine the eggs in the chest hatched at 0/s. Not "has machines": the chest of eggs has none, and the wait ran out each time)
    game.call("flow_refresh_now")

    def fresh():
        report = game.last_flow_report()
        debug = report.get("debug") or {}
        return debug.get("done") and not debug.get("job") and not debug.get("stale") and report

    report = t.wait_until(fresh, 300)
    t.check(f"the figures of {fixture} with its recipes set are worked out", bool(report),
            report or (str(game.call("flow_last_report"))[:300], game.call("lab_state"), game.rcon.command(
                "/sc __living-blueprints__ local l = storage.lb.lab local o = l.open[1] rcon.print(serpent.line({open = o and {id = o.definition_id, "
                "origin = o.origin} or false, next_slot = l.next_slot, ready = l.ground_ready_slot, surface = game.players[1].surface.name}, {nocode = true}))").strip()))
    return report or game.last_flow_report()

def by_recipe(report, recipe):
    return [m for m in report.get("machines", []) if m.get("recipe") == recipe]

def done(game):
    game.call("gui_click", "lb-discard")
    game.call("gui_click", "lb-do-discard")


def gleba_nutrients(game):
    """Biochambers burning nutrients: none brought, mash spoiling inside, nutrients fed back, eggs handed over on the ground."""
    with research(game, SEEN):
        # (the words for the mouse are kept while the machine status is switched on: switched on here, not left to a part run before this one
        # in the same game, as the parts now run on their own too)
        if game.rcon.command("/sc __living-blueprints__ rcon.print(tostring(storage.lb.efficiency_view and storage.lb.efficiency_view[1] or false))").strip() != "true":
            game.call("gui_click", "lb-efficiency")
        report = biochambers(game, "biochamber_no_nutrients.txt")
        made = by_recipe(report, "nutrients-from-yumako-mash")
        t.check("a biochamber that nothing brings nutrients to does not run", len(made) == 1 and made[0]["crafts"] == 0, made)
        why = game.rcon.command("/sc __living-blueprints__ local open = storage.lb.lab.open[1] local out = {} "
                                "for _, w in pairs(open.flow_why or {}) do out[#out + 1] = serpent.line(w.text) end rcon.print(table.concat(out, ' | '))").strip()
        t.check("and over it the mouse is told in words that its fuel is missing", "lb.flow-why-no-fuel" in why and "nutrients" in why, why)
        shown = game.rcon.command("/sc __living-blueprints__ local p = game.players[1] "
                                  "p.selected = p.surface.find_entities_filtered{name = 'biochamber'}[1] "
                                  "remote.call('living-blueprints', 'flow_hover') "
                                  "rcon.print(tostring(p.gui.screen['lb-flow-why'] ~= nil))").strip()
        t.check("which shows under the machine while the mouse is over it", shown == "true", shown)
        done(game)
        report = biochambers(game, "biochamber_mash_spoils_inside.txt")
        inside = [p for p in report.get("spoiling") or [] if p.get("item") == "yumako-mash" and not p.get("at_end")]
        rate = sum(p.get("rate") or 0 for p in inside)
        print(f"   mash spoiling inside the stopped biochamber: {rate:.4f}/s")
        # (measured: its inserter keeps 8 mash in it, two crafts; they spoil together every 3 minutes, its output inserter takes the spoilage and
        # 8 more are put in: 0.044 a second, as long as the belt past it brings mash)
        t.check("the mash a stopped biochamber holds spoils in it and is put in again, 8 every 3 minutes", 0.035 < rate < 0.055, inside)
        done(game)
        report = biochambers(game, "biochamber_nutrient_loop.txt")
        made = by_recipe(report, "nutrients-from-yumako-mash")
        t.check("one that gets its nutrients back from what it makes runs, as if filled once", len(made) == 1 and made[0]["crafts"] > 0, made)
        done(game)
        report = biochambers(game, "biochamber_egg_loop.txt")
        eggs = by_recipe(report, "pentapod-egg")
        t.check("eggs put down on the ground and picked up again go round the egg biochamber's loop", len(eggs) == 1 and eggs[0]["crafts"] > 0, eggs)
        done(game)


def gleba_eggs(game):
    """Eggs and nutrients that spoil: eggs on a supply belt and in a full chest, nutrients on a ring, a biochamber feeding its own fuel back."""
    with research(game, SEEN):
        report = biochambers(game, "biochamber_egg_supply.txt")
        hatching = [p for p in report.get("spoiling") or [] if p.get("hatches")]
        rate = sum(p.get("rate") or 0 for p in hatching)
        print(f"   eggs hatching at the supply belt's end: {rate:.4f}/s")
        # (an inserter takes the eggs nearest it, those just come: the ones ahead of them on the last tile stand for good, measured three of four
        # with a small hand, and hatch one after another - but only those, not all the belt holds, which it takes faster than they hatch)
        t.check("eggs a small-handed inserter never reaches at the front of the belt hatch, the others are taken in time",
                0.001 < rate < 0.008, hatching)
        done(game)
        report = biochambers(game, "spoil/chest_eggs.txt")
        inside = [p for p in report.get("spoiling") or [] if p.get("hatches") and not p.get("at_end")]
        rate = sum(p.get("rate") or 0 for p in inside)
        print(f"   eggs hatching in a full chest: {rate:.3f}/s")
        # (a chest is filled and emptied at one slot: the other 31 stacks of 20 stand, hatch and are filled again, 620 over 15 minutes;
        # measured over whole hours, about 0.6 a second)
        t.check("the eggs standing in a full chest hatch, all its slots but the one they go through", 0.5 < rate < 0.8, inside)
        done(game)
        report = biochambers(game, "spoil/nutrient_ring.txt", "nutrients-from-yumako-mash")
        ring = [p for p in report.get("spoiling") or [] if p.get("item") == "nutrients" and not p.get("at_end") and not p.get("in_machine")]
        rate = sum(p.get("rate") or 0 for p in ring)
        print(f"   nutrients spoiling on a ring four biochambers burn from: {rate:.3f}/s")
        # (they go round until a chamber takes them or they spoil. Set up as tools/flow/spoil_validation.py does, the game spoiled 0.354 a second over
        # an hour, the figures 0.36; as this test sets it up the figures read 0.28)
        t.check("nutrients going round a ring of belt spoil on it, as many as are not burnt in time", 0.22 < rate < 0.45, report.get("spoiling"))
        done(game)
        report = biochambers(game, "biochamber_nutrient_inserter.txt")
        kinds = {m.get("recipe"): (m.get("diagnosis") or {}) for m in report.get("machines", [])}
        maker, eggs = kinds.get("nutrients-from-yumako-mash", {}), kinds.get("pentapod-egg", {})
        t.check("a nutrients biochamber that feeds its own fuel back is held back by its output inserter, not by nutrients",
                maker.get("kind") == "inserter" and maker.get("out"), maker)
        t.check("and the egg biochamber that waits for its nutrients is pointed at that same inserter",
                eggs.get("kind") == "inserter" and eggs.get("theirs") and eggs.get("at") == maker.get("at"), eggs)
        done(game)


STEPS = [circuits, circuits_own_research, robot_frames_and_acid, purple_science_and_rails, gleba_bacteria, gleba_nutrients, gleba_eggs]
# (every step opens designs in the editing area: all need the joined player)
PLAYER_STEPS = {step.__name__ for step in STEPS}


def main() -> int:
    with pt.joined_game() as game:
        game.call("ensure_character")
        pt.run_steps(game, STEPS)
    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
