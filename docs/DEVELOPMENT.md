# Living Blueprints: for developers

The mod's internal name is `living-blueprints` (folders, the remote interface, saves); players see Living Blueprints. What the mod is for, and
what it does, is in the [README](../README.md); how to use it, in the [guide](GUIDE.md). Words and voice: [ui/glossary.md](ui/glossary.md),
[ui/writing.md](ui/writing.md).

Target: Factorio 2.1 (Space Age installed). `tools/build.py` also packages a 2.0 variant from the same sources, which has not been run.

## Chat commands

Chat commands `/lb-list`, `/lb-status`, `/lb-sync`, `/lb-resolve`, `/lb-give` and `/lb-overlay`
work for every player, but they print internal ids or English text, so the window is the
normal way to use blueprints. Commands
`/lb-capture`, `/lb-track`, `/lb-link`, `/lb-unlink`, `/lb-commit` and `/lb-open` are for
administrators only and bypass the window's rules.

## Layout

| Path | Purpose |
|---|---|
| `core/` | Pure Lua, no game API: canonical signatures, nesting expansion, three-way diff |
| `runtime/gui.lua`, `runtime/gui/` | The window and everything drawn for the player: tabs, dialogs, the help pages and scenes, the buttons in the world |
| `runtime/lab.lua`, `runtime/lab/` | The editing area: opening, building, saving, outlines, links to blueprints inside, its figures |
| `runtime/flow/` | The figures: the flow graph read from the world, rates, causes, what all placements make, the measured inserter tables |
| `runtime/placements/` | Blueprints placed in the world: tracking, sync, the map overlay, adopting, nesting, parameters, undo, alerts |
| `runtime/library/` | The blueprints themselves: storage, folders, the book, import and export, sharing |
| `runtime/parts/` | The mod's own parts in the editing area: supplies, wiring them up, infinity chests |
| `runtime/base/` | Shared helpers: element states, formatting, words, item keys, sliced jobs, timing |
| `runtime/api.lua`, `commands.lua`, `simulation.lua` | The remote interface for the tests, console commands, the tips-and-tricks simulations |
| `control.lua` | Entry point: events, console commands, window and tool events |
| `data.lua`, `locale/` | The selection tool, its shortcut, and all text |
| `tests/` | Unit tests for `core/` (run through lupa, outside the game) |
| `tools/` | The commands used every day: `build.py`, `run_all.py`, `play_game.py`, `demo_game.py`, `mp_play.py`, `sandbox.py`, `lab_session.py`, `peek.py`, `release_smoke.py` |
| `tools/tests/` | The suites (`*_test.py`) against a game, their harness (`integration_test.py`, `player_test.py`) and the performance measurements |
| `tools/flow/` | The figures against the game: calibration, offline solving, the diagnosis bench, the inserter measurements and their data |
| `tools/media/` | Screenshots, the gallery and showcase, scene contact sheets, the logo |
| `tools/lib/` | Shared helpers: rcon, the Lua bridge (lupa), finding pictures in the sandbox |
| `tools/fixtures/`, `scenarios/`, `data/`, `sandbox/`, `ui/`, ... | Data the tools read |

Every folder of `tools/` has the same `_paths.py`: imported first, it puts `tools/` and its folders on the path, so a tool imports
another by its name (`import integration_test as t`) wherever either lies, and `_paths.TOOLS` / `_paths.ROOT` name the folders.

## Running the tests

The full guide, including driving the game with a real mouse in Windows Sandbox, is in
[tools/TESTING.md](../tools/TESTING.md).

```bash
python tests/run_core_tests.py
python tools/run_all.py
python tools/media/screenshots.py
python tools/build.py
```

`run_all.py` runs every game test in one session: one headless server and one joined client,
so the game starts once instead of once per suite. Each suite can also still be run on its own
(`python tools/tests/ux_test.py`, and so on), which starts its own game.

Prerequisites: `pip install lupa`, and the Steam install of Factorio at the path in
`tools/tests/integration_test.py`. Tests use their own write-data folder in `.itest/`, so
they do not touch a Factorio session you have open. The player tests start a windowed
client that joins the headless server; every game test needs the test-only probe
mod in `.itest/mods`, which is not shipped. That harness mod also switches on the test
interface; a player's game never loads it.

## Verified

- Headless (`sync_test.py`, 30 checks): capture, sync, conflicts, replacements,
  editor edit and save (including a save with no changes), nesting, link and
  unlink, cycle refusal.
- Real joined player (`player_test.py`, 22; `nested_player_test.py`, 4; `ux_test.py`, 13;
  `dropped_items_test.py`, 6; `resave_test.py`, 5; `reach_test.py`, 5; `hand_ghost_test.py`, 5; `empty_design_test.py`, 4): placement tracking, editor commit, nested placement,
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

(Collected over time; some may be out of date. Circuit wires and flipped placements, once listed here, are handled now.)

- **Buildings that cannot be picked up** (no free inventory space, or no character) are
  removed from the editor, and their items are dropped at the spot you came from, where
  you can pick them up. Items on transport belts and in inserter hands are not collected, and
  the building's quality is not kept.
- **Save and Cancel work while you look around with Go to placement.** Doing so returns you to
  your character first, then closes the editor. Checked with a joined player in the
  test harness; not yet played by hand.
- **Leaving the game during an edit discards it.** Unsaved changes are lost, and the items
  placed in the editor go back to the player when they leave.
- **Building is limited to the lab tiles.** The editor is laid with lab tiles, and that is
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
