# Living Blueprints (Factorio 2.1 mod; internal name living-blueprints)

## Testing: do only what is needed
Full guide: `tools/TESTING.md`. The short version:

- For a change, pick and run only the tests made for it: new or existing checks of what the change does, the parts of suites that
  exercise it (`python tools/run_all.py ux_test gui_test`), or a short probe. Not the whole set, and not by habit.
  The full set (`python tools/run_all.py`) runs before a release, with time to fix what it finds; check the machine's load first
  (`--jobs=2` while the play game runs). Per-suite times: `.itest/timings.json`.
- Rebuild with `python tools/build.py`, then leave the sample game running (`python tools/demo_game.py`,
  about 30 s from the saved world; `--rebuild` if the sample changed).
- In tests wait for state with `t.wait_until(...)`; for "nothing changed" checks use `game.wait_ticks(90)`. Never `time.sleep`.
- Real mouse/keyboard checks: Windows Sandbox (`tools/sandbox.py`). Keep the sandbox running between tasks
  (`ensure`), click by stored reference picture (`click-ref NAME`, `ref` to add one), never by guessed pixels.
- rcon: `rcon.print` takes strings only (numbers make it print nothing); use `tostring`.
- Never print, share or commit `.itest/client-data/player-data.json` (Factorio login).

## Conventions
- Player-facing texts call the mod's blueprints "blueprints" (the game's unlinked ones "plain blueprints"), never "designs":
  see `docs/ui/glossary.md`; `tools/tests/glossary_test.py` checks the locale. Code and comments may still say design.
- Use `python tools/build.py` after code changes; the mod packages land in `dist/`.
- GUI element names must be unique within a parent.
- Code lives in folders by area: `runtime/gui/`, `lab/`, `flow/`, `placements/`, `library/`, `parts/`, `base/`; tools in `tools/tests/`,
  `flow/`, `media/`, `lib/`, with the everyday commands left in `tools/` (table in `docs/DEVELOPMENT.md`). A new tool starts with
  `import _paths` (copy `tools/_paths.py` into a new folder).
- `runtime/gui.lua` and `runtime/lab.lua` are thin hubs: the code lives in `runtime/gui/*.lua` and `runtime/lab/*.lua`.
  `shared.lua` in each holds what the others use (a top-level local of one module is imported by the later ones through
  `shared`); each module adds its functions to the one `gui` / `lab` table. Add new code to the module for its area.
- The project is a local Git repository (branch `main`). `.itest/` (test world and the Factorio login), `dist/`, `screenshots/` and copies of the built mod are ignored; never add `.itest/client-data/player-data.json`.
