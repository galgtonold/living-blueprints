"""Loops in the game against the flow model: designs with a catalyst that comes back short of whole (a saw back 99 or 90 times in 100, as in
Pyanodon's wood processing) and ore grades whose byproduct goes back to the start, built from the recipes of a test-only mod
(tools/test_mod/lb-test-recipes) in an instance of their own (LB_INSTANCE=r, mods in .itest/mods-r) - no large mod has to be loaded.

Each scene is laid out here, built in the game, saved as a blueprint string to .itest/loop_blueprints, and then run through
tools/flow/flow_validation.py like any other blueprint: fed at its inputs, drained at its exits, run for an hour of game time (--long: loops
fill or run dry slowly), and what the model says held against what the game did.

Usage: python tools/flow/loop_validation.py [--match TEXT] [--remeasure] [--models]
The .itest/mods-r folder holds junctions to the mod, to .itest/mods/lb-screenshot-probe_0.1.0 and to tools/test_mod/lb-test-recipes, and the
mod-list of .itest/mods with lb-test-recipes added; made when missing.
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import json
import os
import pathlib
import subprocess
import sys

os.environ["LB_INSTANCE"] = os.environ.get("LB_INSTANCE", "r")
os.environ.setdefault("LB_HEADLESS", "1")
os.environ["FLOW_SOURCE"] = "loop_blueprints"
os.environ.setdefault("FLOW_LONG_WARM", "216000")

ROOT = _paths.ROOT
ITEST = ROOT / ".itest"
SOURCE = ITEST / "loop_blueprints"


def ensure_mods() -> None:
    """The mods folder of the instance: the mod, the screenshot probe and the test recipes, as junctions; the main mod-list with the recipes."""
    folder = ITEST / "mods-r"
    folder.mkdir(parents=True, exist_ok=True)
    links = {"living-blueprints_0.1.0": ROOT, "lb-screenshot-probe_0.1.0": ITEST / "mods" / "lb-screenshot-probe_0.1.0",
             "lb-test-recipes_0.1.0": ROOT / "tools" / "test_mod" / "lb-test-recipes"}
    for name, target in links.items():
        if not (folder / name).exists():
            subprocess.run(["powershell", "-NoProfile", "-Command",
                            f"New-Item -ItemType Junction -Path '{folder / name}' -Target '{target}' | Out-Null"], check=True)
    listed = json.loads((ITEST / "mods" / "mod-list.json").read_text(encoding="utf-8"))
    if not any(mod["name"] == "lb-test-recipes" for mod in listed["mods"]):
        listed["mods"].append({"name": "lb-test-recipes", "enabled": True})
    (folder / "mod-list.json").write_text(json.dumps(listed, indent=2), encoding="utf-8")
    settings = ITEST / "mods" / "mod-settings.dat"
    if settings.exists() and not (folder / "mod-settings.dat").exists():
        (folder / "mod-settings.dat").write_bytes(settings.read_bytes())


# A scene: belts (x, y, direction, kind), machines (x, y, recipe: the centre tile of a 3x3 assembler), inserters (x, y, from, to, filter or None,
# kind), blockers (x, y: a chest that ends a belt without taking from it). Tiles are whole numbers; directions "north"/"east"/"south"/"west".
def belt_run(xs, y, direction):
    return [(x, y, direction) for x in xs]


def loop_belt(left, right, top, bottom):
    """A closed belt round a rectangle, clockwise: east along the top, south down the right side, west along the bottom, north up the left."""
    belts = [(x, top, "east") for x in range(left, right)]
    belts += [(right, y, "south") for y in range(top, bottom)]
    belts += [(x, bottom, "west") for x in range(right, left, -1)]
    belts += [(left, y, "north") for y in range(bottom, top, -1)]
    return belts


def saw_scene(saw_makers=1, recipe="lb-planks", saws_away=False):
    """Wood makers (planks from a log and a saw, the saw back 99 times in 100) and saw makers in a row. Below them a closed belt the saws go
    round on (saw makers first), below that the input belt (logs on one lane, iron plates on the other) that long inserters reach over the
    loop. Above, the wood belt to the exit. Filter inserters put the saws back onto the loop and the wood onto the wood belt; `saws_away`: the
    saws go onto the wood belt instead, out of the design."""
    machines, inserters = [], []
    centres = [2 + 4 * i for i in range(saw_makers + 3)]
    for number, cx in enumerate(centres):
        if number < saw_makers:
            machines.append((cx, 3, "lb-saw"))
            inserters.append((cx, 5, (cx, 7), (cx, 3), None, "long-handed-inserter"))      # iron plates in
            inserters.append((cx + 1, 5, (cx + 1, 3), (cx + 1, 6), None, "inserter"))       # saws onto the loop
        else:
            machines.append((cx, 3, recipe))
            inserters.append((cx - 1, 5, (cx - 1, 6), (cx - 1, 3), None, "inserter"))       # saws in from the loop
            inserters.append((cx, 5, (cx, 7), (cx, 3), None, "long-handed-inserter"))       # logs in
            if saws_away:
                inserters.append((cx + 1, 1, (cx + 1, 3), (cx + 1, 0), "lb-saw", "inserter"))   # saws out of the design
            else:
                inserters.append((cx + 1, 5, (cx + 1, 3), (cx + 1, 6), "lb-saw", "inserter"))   # saws back onto the loop
            inserters.append((cx - 1, 1, (cx - 1, 3), (cx - 1, 0), "wood", "inserter"))     # wood out
    right = centres[-1] + 3
    belts = loop_belt(-1, right + 1, 6, 9)
    belts += belt_run(range(1, right), 7, "east")         # logs and iron plates, on to an exit
    belts += belt_run(range(0, right + 1), 0, "east")      # wood, to an exit
    return {"belts": belts, "machines": machines, "inserters": inserters, "blockers": []}


def grades_scene():
    """Ore made two grades better: two machines make grade 2 from grade 1 and give some grade 1 back, two make grade 3 from grade 2 and give
    grade 1 back. Grade 1 goes round a closed belt below the machines, topped up from outside by a side-load; what is given back goes onto it.
    Grade 2 and grade 3 go onto the belt above, to the exit (grade 2 the last machines do not take leaves with grade 3)."""
    machines, inserters = [], []
    for number, cx in enumerate([2, 6, 10, 14]):
        if number < 2:
            machines.append((cx, 3, "lb-ore-up-1"))
            inserters.append((cx - 1, 5, (cx - 1, 6), (cx - 1, 3), None, "inserter"))       # grade 1 in from the loop
            inserters.append((cx + 1, 5, (cx + 1, 3), (cx + 1, 6), "lb-ore-1", "inserter"))  # grade 1 back
            inserters.append((cx + 1, 1, (cx + 1, 3), (cx + 1, 0), "lb-ore-2", "inserter"))  # grade 2 up to the belt above
        else:
            machines.append((cx, 3, "lb-ore-up-2"))
            inserters.append((cx - 1, 1, (cx - 1, 0), (cx - 1, 3), None, "inserter"))       # grade 2 in
            inserters.append((cx + 1, 1, (cx + 1, 3), (cx + 1, 0), "lb-ore-3", "inserter"))  # grade 3 out
            inserters.append((cx + 1, 5, (cx + 1, 3), (cx + 1, 6), "lb-ore-1", "inserter"))  # grade 1 back
    belts = loop_belt(-1, 17, 6, 8)
    belts.append((-2, 7, "east"))                          # grade 1 from outside, side-loaded onto the loop
    belts += belt_run(range(0, 18), 0, "east")
    # (a chest before the start of the grade 2 belt: otherwise the start looks like an input, the machines after it taking from it, and is fed)
    return {"belts": belts, "machines": machines, "inserters": inserters, "blockers": [(-1, 0)]}


SCENES = {
    "saw-1-maker": ("Saw back 99 in 100, one saw maker", saw_scene(1)),
    "saw-0-makers": ("Saw back 99 in 100, no saw maker", saw_scene(0)),
    "saw-away": ("Saw sent out of the design, one saw maker", saw_scene(1, saws_away=True)),
    "saw-90-2-makers": ("Saw back 90 in 100, two saw makers", saw_scene(2, recipe="lb-planks-90")),
    "grades": ("Ore grades, grade 1 back onto its loop", dict(grades_scene(), externals=["lb-ore-1"])),
}

BUILD = r"""
local spec = %s
local ox, oy = %d, %d
local surface = game.surfaces.nauvis
local force = game.forces.player
for _, e in pairs(surface.find_entities_filtered({ area = { { ox - 10, oy - 10 }, { ox + 40, oy + 20 } } })) do
  if e.valid and e.type ~= 'character' then e.destroy() end
end
local function at(x, y) return { x = ox + x + 0.5, y = oy + y + 0.5 } end
for _, b in ipairs(spec.belts) do
  surface.create_entity({ name = 'transport-belt', position = at(b[1], b[2]), direction = defines.direction[b[3]], force = force })
end
for _, m in ipairs(spec.machines) do
  local e = surface.create_entity({ name = 'assembling-machine-2', position = at(m[1], m[2]), force = force })
  e.set_recipe(m[3])
end
local bad = {}
-- (what stands at a spot, other than an inserter: the belt or machine an inserter is to take from or put on)
local function thing_at(position)
  for _, e in pairs(surface.find_entities_filtered({ position = position })) do
    if e.type ~= 'inserter' then return e end
  end
end
for _, i in ipairs(spec.inserters) do
  local from, to = at(i[3][1], i[3][2]), at(i[4][1], i[4][2])
  local placed
  for _, d in ipairs({ 'north', 'east', 'south', 'west' }) do
    local e = surface.create_entity({ name = i[6], position = at(i[1], i[2]), direction = defines.direction[d], force = force })
    local p, q = e.pickup_position, e.drop_position
    if thing_at(p) and thing_at(p) == thing_at(from) and thing_at(q) and thing_at(q) == thing_at(to) then
      placed = e
      break
    end
    e.destroy()
  end
  if not placed then
    bad[#bad + 1] = i[1] .. ',' .. i[2]
  elseif i[5] then
    placed.use_filters = true
    placed.set_filter(1, { name = i[5] })
  end
end
for _, c in ipairs(spec.blockers) do
  surface.create_entity({ name = 'wooden-chest', position = at(c[1], c[2]), force = force })
end
local inventory = game.create_inventory(1)
inventory.insert({ name = 'blueprint' })
local blueprint = inventory[1]
blueprint.create_blueprint({ surface = surface, force = force, area = { { ox - 5, oy - 5 }, { ox + 35, oy + 15 } } })
blueprint.label = spec.label
local text = blueprint.export_stack()
inventory.destroy()
rcon.print(#bad > 0 and ('BAD ' .. table.concat(bad, ' ')) or text)
"""


def make_blueprints(game) -> None:
    import integration_test as t
    SOURCE.mkdir(parents=True, exist_ok=True)
    index = {}
    for number, (key, (title, scene)) in enumerate(SCENES.items()):
        spec = {k: v for k, v in dict(scene, label=title).items() if k != "externals"}
        text = game.run(BUILD % (t.lua_value(spec), 200, 200 + 30 * number)).strip()
        if text.startswith("BAD"):
            raise SystemExit(f"{key}: inserters that could not be turned to their belt and machine at {text[4:]}")
        (SOURCE / f"{key}.txt").write_text(text)
        index[key] = {"title": title, "favourites": 0, "externals": scene.get("externals", [])}
    (SOURCE / "index.json").write_text(json.dumps(index, indent=2))


def main() -> int:
    ensure_mods()
    import lab_session
    import flow_validation
    game = lab_session.open_game()
    try:
        make_blueprints(game)
    finally:
        lab_session.release(game)
    argv = [a for a in sys.argv[1:]]
    sys.argv = [sys.argv[0], "--long", "--limit", "50"] + argv
    return flow_validation.main()


if __name__ == "__main__":
    sys.exit(main())
