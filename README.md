# Living Blueprints

Blueprints that stay linked to every copy you place, with what each one produces worked out
before you build it. Change a blueprint
once: copies update automatically, and where you have changed a copy yourself, you are
asked to decide.

Target: Factorio 2.1 (Space Age installed). `tools/build.py` also packages a 2.0
variant from the same sources, which has not been run.

## How it works

- **Blueprint**: a Living Blueprint, kept in the mod's library with a name. Blueprints can contain
  other blueprints. The game's own, unlinked kind is called a plain blueprint.
- **Placement**: a copy of a blueprint placed in the world. Placements are tracked from the
  moment they are placed; earlier builds are not.
- **Editing a blueprint**: "Edit blueprint" opens it on a separate area laid with lab tiles, so it reads
  as a blueprint, not the map. Build normally there; the orange box spans what is placed.
  Placing another blueprint there adds it inside (applied when you save).
  "Save changes" stores the blueprint and updates its placements; "Discard changes" discards
  your edits.
- **Conflict**: a placement you changed where the blueprint also changed. You choose
  "Keep mine" or "Use blueprint". Where a part is blocked, the first is called "Skip this change".

## Using it

| Action | How |
|---|---|
| Open the window | The Living Blueprints button in the top bar |
| Make a blueprint | Get the Living Blueprints tool, drag over your buildings, and name the blueprint |
| Adopt a blueprint | Place any plain blueprint with two or more parts and it becomes a Living Blueprint with a placement and a map box. Turn this off with the per-player setting "Link every plain blueprint I place" |
| Take a blueprint in hand | Blueprints tab, click it. Copies of it you already hold (in your inventory, a book or the blueprint library) follow it when the blueprint changes |
| Copy and paste | Ctrl+C and Ctrl+V of loose buildings never makes a blueprint; only placing a blueprint does |
| Edit a blueprint | Blueprints tab, Edit blueprint |
| Add a blueprint inside another | While editing the parent, place another blueprint, or any plain blueprint (it becomes a new Living Blueprint), then Save changes |
| Name, icons, description, grid | The panel at the left while editing a blueprint (pen next to the name, four icon slots, description, snap to grid). Saved with Save changes, and carried by the blueprint in your hand; changes made in Factorio's own blueprint dialog come back too |
| Open or remove a child while editing | Its pencil and X in the panel's Contains list |
| Plan with any item | In the editing area, E opens an item picker (search, then click): the item is in your hand as a ghost. Everything is researched there |
| Modules and items | A module or item ghost placed on a machine or chest becomes the real contents at once |
| Test parts | Infinity chest (pick items in the panel next to its window; "Takes in" makes it a sink), infinity pipe, power and heat interfaces, a supply (a blue belt tile: an item for each lane, or a drain), and one fast loader that stacks; kept with the blueprint, left out when placed |
| Rates | The panel lists what the blueprint needs and makes per minute, from every machine's recipe, speed and modules |
| Split a blueprint | Select parts in the editing area with the tool: they become a new blueprint inside of the one being edited |
| Edit a blueprint inside | Its pencil in the panel; unsaved changes can be saved first, and finishing returns to the parent (the panel shows the trail) |
| Repeat a blueprint inside | The plus next to it in the panel: how many, which way, how much room |
| Wire up | Top bar: inputs and outputs placed where a blueprint is open to the outside, set to what the machines need |
| Production | A tab adding up every placement: items made and used, balance, machines, power, conflicts |
| Dependencies | The book button of a blueprint: what it contains, what contains it, who makes what it needs |
| Manage blueprints | Search, sort, groups, copies, and export/import as blueprint strings or a book for the library |
| Circuit wires | Kept with a blueprint, in its blueprint and in placements |
| Remove a part | Edit blueprint, remove the part from the editing area, then Save changes (it is deconstructed in every placement) |
| Remove a blueprint inside | Blueprints tab, Remove next to it |
| Delete a blueprint | Blueprints tab, Delete (not while placements or other blueprints use it) |
| Inspect a placement | Select it with the Living Blueprints tool |
| Stop tracking a placement | Its X button next to the name on the map or in the world (empty hand), the placement panel, or the Placements tab |
| Show map boxes | Placements tab, checkbox (each player chooses for themselves) |

Chat commands `/lb-list`, `/lb-status`, `/lb-sync`, `/lb-resolve`, `/lb-give` and `/lb-overlay`
work for every player, but they print internal ids or English text, so the window is the
normal way to use blueprints. Commands
`/lb-capture`, `/lb-track`, `/lb-link`, `/lb-unlink`, `/lb-commit` and `/lb-open` are for
administrators only and bypass the window's rules.

## Layout

| Path | Purpose |
|---|---|
| `core/` | Pure Lua, no game API: canonical signatures, nesting expansion, three-way diff |
| `runtime/` | Factorio side: storage, world capture, sync, editing area, tracking, nesting, window, map, tool |
| `control.lua` | Entry point: events, console commands, window and tool events |
| `data.lua`, `locale/` | The selection tool, its shortcut, and all text |
| `tests/` | Unit tests for `core/` (run through lupa, outside the game) |
| `tools/` | Integration tests against a headless server, a windowed-client harness, the packager |

## Running the tests

The full guide, including driving the game with a real mouse in Windows Sandbox, is in
[tools/TESTING.md](tools/TESTING.md).

```bash
python tests/run_core_tests.py
python tools/run_all.py
python tools/screenshots.py
python tools/build.py
```

`run_all.py` runs every game test in one session: one headless server and one joined client,
so the game starts once instead of once per suite. Each suite can also still be run on its own
(`python tools/ux_test.py`, and so on), which starts its own game.

Prerequisites: `pip install lupa`, and the Steam install of Factorio at the path in
`tools/integration_test.py`. Tests use their own write-data folder in `.itest/`, so
they do not touch a Factorio session you have open. The player tests start a windowed
client that joins the headless server; every game test needs the test-only probe
mod in `.itest/mods`, which is not shipped. That harness mod also switches on the test
interface; a player's game never loads it.

## Verified

- Headless (`integration_test.py`, 30 checks): capture, sync, conflicts, replacements,
  editing area edit and save (including a save with no changes), nesting, link and
  unlink, cycle refusal.
- Real joined player (`player_test.py`, 22; `nested_player_test.py`, 4; `ux_test.py`, 13;
  `dropped_items_test.py`, 6; `resave_test.py`, 5; `reach_test.py`, 5; `hand_ghost_test.py`, 5; `empty_design_test.py`, 4): placement tracking, editing area commit, nested placement,
  pending child links, discard, rename, stop tracking, the tool's handlers, and Save and
  Cancel from camera mode (Go to placement).
- Window through a joined player (`gui_test.py`, 14): decisions, blocked decisions.

## Not verified

- The tool used with a real mouse. Its handlers are tested directly.
- Factorio 2.0 (the package is built, never run).
- The map view (M) has not been captured.
- Rotated placements of parts that cannot turn: the rule is in place, but no in-game test
  covers it yet.

## Known limits

- **Circuit and power wiring is not part of a blueprint.** Wires between parts are not
  saved or synchronised, and power poles are not wired up when a blueprint is placed.
- **Flipped (mirrored) placements** are not matched, so they are not tracked.
- **Buildings that cannot be picked up** (no free inventory space, or no character) are
  removed from the editing area, and their items are dropped at the spot you came from, where
  you can pick them up. Items on transport belts and in inserter hands are not collected, and
  the building's quality is not kept.
- **Save and Cancel work while you look around with Go to placement.** Doing so returns you to
  your character first, then closes the editing area. Checked with a joined player in the
  test harness; not yet played by hand.
- **Leaving the game during an edit discards it.** Unsaved changes are lost, and the items
  placed in the editing area go back to the player when they leave.
- **Building is limited to the lab tiles.** The editing area is laid with lab tiles, and that is
  where a blueprint can be built. The orange box spans what is placed, and a blueprint larger than 120
  tiles cannot be captured.
- Replacements remove the old part first and build the new one as soon as it is gone;
  this is checked every second. Without construction robots, the player removes the old
  part themselves.
- The chat commands print in English, and the default name "Blueprint N" of a new blueprint
  is English.
- The editing banner sits at a fixed spot just below the top bar, on the left. Its position is
  not measured against other mods' interface, so it can still overlap them.
- **Long lists jump back to the top when the window refreshes.** Factorio has no way to read a
  scroll position, so a refresh cannot keep it.
- Ghosts do not consume materials; the mod places them, but nothing checks inventory.
- Placements can only be tracked from the moment the mod is installed.

A longer guide for players is in [docs/GUIDE.md](docs/GUIDE.md).
