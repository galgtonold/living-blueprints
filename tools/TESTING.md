# Testing the mod

There are four layers, from fast to realistic. Use the lightest one that answers the question.

| Layer | Command | What it checks |
|---|---|---|
| Unit tests | `python tests/run_core_tests.py` (also in every full `run_all.py`, or with `--texts`) | Under a second, no game: `core/` (diff, expand, flow solver, params), the runtime modules that need no game (`tests/test_runtime.lua`), and what `runtime/flow/flow_graph.lua` reads from a stand-in world (`tests/test_flow_world.lua` on `tests/fake_world.lua`: belts, supplies, splitters, inserters, machines) |
| Game tests | `python tools/run_all.py` | One headless server and one joined client; the whole mod through its test interface |
| Play game | `python tools/play_game.py` | A Space Age game for long playtesting in one persistent save (`.itest/play/play.zip`): no enemies, resources at their maximum, instance `g`. `--stop` saves and stops, `--save` saves, `--new` starts a fresh world |
| Sample game | `python tools/demo_game.py` | A windowed game to play by hand, with two tracked copies of a design. The built world is saved to `.itest/fixtures/` and loaded next time (about 30 s instead of 70 s); `--rebuild` builds it again, `--sandbox` also copies it to `tools/sandbox/saves/sample.zip` |
| Real input | `python tools/sandbox.py ...` | The game in Windows Sandbox, driven with a real mouse and keyboard |

Prerequisites: `pip install lupa pillow`, the Steam install of Factorio (path in
`tools/tests/integration_test.py`). Everything the tests write goes to `.itest/` (git-ignored).

## Unit tests on a stand-in world

A figure that depends only on what stands where (a belt's lanes, a splitter's share, an inserter feeding a machine, why a machine stops) is
tested fastest on `tests/fake_world.lua`: build the parts with `world:supply`, `belt_run`, `splitter`, `inserter`, `machine`, then
`world:solve()` runs the real `flow_graph.solve` over them. Add a case to `tests/test_flow_world.lua` before reaching for a game suite.
The stand-in has only what the reading has needed so far: a field it lacks reads as nil, or for a new kind of entity is added beside the
others (prototypes in `make_prototypes`). What depends on the game itself (when events fire, what it lets be built, what it does to a
blueprint) still needs the game tests.

## Game tests (`run_all.py`)

- Only what was changed: `LB_ONLY=run_snap,run_rules python tools/run_all.py params_test` runs just those parts of `params_test` (each part makes its own
  designs, so a new check goes into its own `run_*` part and is tested alone). `gui_test` has parts too (`LB_ONLY=run_conflicts python tools/run_all.py
  gui_test`, the names are in its `PARTS`): each sets up the example cell and opens the window when it runs alone. `ux_test` is not split yet.
- A failed check prints, under its line, how the player's view stood (`view: {render_mode, controller, windows, top, refresh_held, ...}`, see
  `api.view_state`): look there first. Many failures of the game view and the map are decided by it (on the map, or in the remote view, a click
  goes to the map's buttons).
- Find the cause before changing code: one run with a probe of the state at the failing step, not a fix per run. The mod's storage from the
  running test game: `python tools/peek.py dragged.1` (keys below `storage.lb`, joined by dots), `python tools/peek.py --view`; in a test
  `game.peek("top.1")` and `game.view_state()`. For anything else, `/c __living-blueprints__ ...` runs in the mod (see the rcon quirks below).
- Runs every suite in one session; each suite also runs alone (`python tools/tests/ux_test.py`).
- A suite's frame comes from the harness: `with pt.joined_game() as game:` (a server of the instance with the client joined, closed
  afterwards; `run_all.py` keeps its shared ones), checks with `t.check(...)`, and `return t.summary()` at the end. Shared helpers live there
  too (`game.add_part`, `game.last_flow_report`, `pt.stop_client`); the Lua of the offline flow tools comes from `tools/lib/lua_bridge.py`.
- Long suites are made of steps that run alone (`STEPS` in the suite, run by `player_test.run_steps`, listed in `run_all.STEP_SUITES`):
  `python tools/run_all.py fixture_test:gleba_eggs` runs one in about 20 s plus the game's start. A suite stops within seconds when its
  client drops (`integration_test.client_gone`, under run_all), and an opening or save of the editing area that is refused is printed where it
  happens (`   note: lab_open_player(...) was refused: ...`). Each full run records the checks that failed in `.itest/check_history.json`
  (the last 10 runs), and every run marks a failure NEW or known against it.
- For a change, run the tests made for it (its own checks, the suites or parts that exercise it, a probe); the full set runs before a release:
  `python tools/run_all.py ux_test gui_test` (named suites), `python tools/run_all.py --changed`
  (the suites covering the files changed since the last fully green run, via the `AFFECTS` table in
  `run_all.py`; a file not in the table runs everything), `--list` shows the table.
  A full green run moves the baseline. Per-suite times of the last run are in `.itest/timings.json`, and each suite's slowest
  stretches between checks in `.itest/steps.json` (`--profile` prints them).
- Several games at once: with more than one suite, `run_all.py` spreads them over four games (instances `t`, `t2`, `t3`, `t4`, each a
  server and a client, kept running between runs like `t`). They take their work from one queue (`.itest/queue.json`, `run_all.Queue`):
  a game takes the next unit when it is free, the longest first by `.itest/timings.json`, so a game that starts late simply does less.
  A unit is a suite, or a few steps of a suite made of steps (`STEP_SUITES`: flow_test, freshness_test; module-level `STEPS`, run by
  `player_test.run_steps`, bundled to about 40 s, e.g. `flow_test:loop+mining_1`; run one by hand the same way, `run_all.py flow_test:loop`).
  A unit during which the client was dropped ("wasn't fast enough to keep up", under load) is put back for another game, its checks not
  counted, and that game starts its client again, and the unit runs again at game speed 8 at most (`GENTLE_SPEED`); the summary lists what
  was run again. The steps that need no player (all but a suite's `PLAYER_STEPS`) go to three servers with no client (`HEADLESS_RUNNERS`
  h1 to h3, `LB_HEADLESS=1`, started new each run): each tick is run once instead of twice there, so they take about half as long
  (freshness_test's bacteria_spread 108 s instead of 233 to 302), and there is no client to lose. The games with a client take the
  longest of those steps last, only once their own are done. A new step of flow_test or freshness_test that opens the editing area,
  a window or reads the map must go into its suite's `PLAYER_STEPS`. Each game's lines are printed marked `[t2]` and kept in `.itest/run-t2.log`. A full run takes about 5 to 7
  minutes instead of about 18. `--jobs=1` runs everything on `t` as before. The clients load light graphics (`LB_CLIENT_LEAN`, see
  `player_test.LEAN_GRAPHICS`: about 2.7 GB each instead of 5 to 8) and start one at a time with enough memory free
  (`run_all.client_start_turn`): started at once with the default graphics, four clients used up the computer's memory and none
  finished loading.
- The params_test parts timed by the clock ("... ticks take more than 10 ms", `run_all.QUIET_PARTS`) do not run beside the other games:
  a fifth game (`t5`, full graphics, started new each run) waits for the others to finish, runs them alone and is shut down. They
  still depend on what else the computer is doing (with other programs busy they failed for the code of the last green run too), so
  they are `t.timed_check`s: one not met is a WARN, listed at the end of the run, not a failure. A new check timed by the clock uses
  `t.timed_check` too. Before taking a warning for a slowdown, run the part alone on a new game for both the old and the new code
  (`LB_INSTANCE=t5 LB_ONLY=run_slow_design python tools/run_all.py --jobs=1 --fresh --stop params_test`).

- The game stays up between runs, so a run without code changes starts at once. In tests wait for a state with
  `t.wait_until(...)`, and for a check that something did *not* change use `game.wait_ticks(90)` (game ticks, 60 per
  second), never `time.sleep`. Wait for the state that comes, not for one that may not: after opening a design wait for its
  first figures (`belt_limit_test.figured`), not for machines, which a design whose furnaces have no recipe yet does not have
  (that wait ran out its 30 seconds every time).
- Speed: `game.wait_ticks` of 300 ticks or more runs the game at speed 32 (about 750 ticks a second with the client joined,
  the most it reaches); `run_all.py` runs the suites in `FIGURE_SUITES` at speed 16, and `params_test.figures_for` does so
  while it waits for figures. A tick does the same at any speed, so figures and measurements do not change; what is timed by
  the clock (the stutter checks) or watches a state that passes (a background job's stage) stays at speed 1.
- A new game starts without the crash-site cutscene.
- The test interface (`remote.call("living-blueprints", ...)`, see `runtime/api.lua`) feeds the same
  events real input would, for example `place_from_cursor` also raises the pre-build step.
  It cannot press real keys or click real buttons, so Escape, hotkeys, hovering and dragging need the sandbox.
- Rcon quirks: a plain `/c` cannot see mod storage, use `/c __living-blueprints__ ...`; a failing
  `rcon.print` prints nothing; some map spots refuse ghosts, so tests use spots known to work.

## Round trips (`roundtrip_test.py`)

Builds many kinds of buildings with their settings (modules, filters, wires, train stops, turrets with ammo,
roboports with robots, requests, fuel...), captures a design, and builds it again from its blueprint and part by
part, then compares what stands there. Run one case with `python tools/tests/roundtrip_test.py "chests"`. Parts that need
the ground (mining drills) are left out; the cases set plain grass first so water cannot refuse a part.

## Pictures from the game

The probe mod in `.itest/mods` saves screenshots only after `/lb-probe on` (at most five minutes,
into `.itest/client-data/script-output/lb-probe/`) and is cleared at the start of each run, so the
folder does not grow. `python tools/media/screenshots.py` runs a tour and writes `screenshots/`.
The `tools/shot_*.py` scripts each take the pictures of one window or page (the main window, help, research, report, production numbers,
the import window, fluid figures, a larger interface scale; `tools/ui/` holds the ones for the UI comparison in `docs/ui/`), and
`python tools/media/scene_frames.py` puts the help page's moving scenes on contact sheets, one frame a second. `python tools/flow/make_scenarios.py`
builds the risky layouts of `tools/scenarios/` for the diagnosis in the game and saves them as blueprint strings.

## Gallery and video for the mod portal (`showcase.py`)

`python tools/media/showcase.py gallery` takes the portal's pictures (about 20 minutes) and `python tools/media/showcase.py video` records the showcase
video (`docs/video/showcase.mp4`, about a minute and three quarters, needs ffmpeg; about 30 minutes), the same way every time. What needs no game
is a step of its own, to be redone without it: `annotate` makes the gallery (`docs/images/gallery/`, 1920x1080, with at most a callout or two
each, the fix as before and after, and `00-overview.png`, the three-panel overview that is also the page's hero) from the pictures as the game
took them (`screenshots/gallery-raw/`, with `meta.json`: the places the callouts point at); `compose` puts the video together again from its
recorded frames and what the recording noted (`story.json` beside the frames: captions, mouse, frames left out); `clips` cuts the web copy
(`docs/video/showcase-web.mp4`, 1280 wide) and the portal's clips (`docs/video/clips/*.mp4`: H.264, no sound, 1280 wide, at most 15 s) from the
video by its timeline (`docs/video/showcase-timeline.json`: which caption starts at which frame; the clips' spans are CLIP_SPANS).
They are played on a real base: a fresh copy of the megabase save of `tools/tests/megabase.py` (`.itest/data-m/saves/lb-megabase-715-placements.zip`,
made by `megabase.py setup`; base game and Elevated Rails) on instance `v` (own ports, client window 2560x1440, own mods folder
`.itest/mods-v-mega`). The megabase's author is removed before the client joins, so the joined player is player 1 for the test interface.
`prepare` sorts the library into folders, takes out the copper cable rows (they lie inside the advanced circuit rows and were counted twice),
leaves the base's electric power out of the production totals (its power plants are in no blueprint; a player leaves it out with the checkbox on its page), and slows the base's robots to a mid-game speed so their work can be seen. The story's blueprint is one of its own, not the megabase's (whose
rows share beacons, so their placements' boxes overlap): on the empty block west of the gear district it builds "Gear row" (three
fast assemblers with a speed module each, a slow belt of plates in, a fast one of gears out, no beacons) and places it four times in a column,
fed by full fast belts that come from far off the picture and take the gears far off, with a roboport below. Two things hold it back, one after
the other: the last machine's plain inserter (the three use 14.3 plates a second, which the slow belt brings: the inserter is the trouble), and,
once that is a bulk inserter, the slow belt (they would use 18, it brings 15). For the gallery's conflict one copy has that inserter swapped by
hand for a fast one. Beside it, two parametric blueprints: an electronic circuit line (furnaces, cable and circuit assemblers as repeated cells,
each a blueprint inside it; one slider for the circuit assemblers, formulas for the rest, and a machine parameter it hands to its cable and
circuit cells; fed from belts that reach far to the west, by a small feeding script of the scene, not test parts; a roboport beside it), and a
belt balancer whose two sliders pick one of 18 balancers from the community's Belt Balancers Book (in the flow corpus) by rules, left as plans
(the gallery builds it at 4 to 8 and draws its belts out). The story: the column of copies, what a copy makes (a click on its name), its
blueprint opened from the pencil, "Add inputs and outputs", the figure at the end of the belt, the machine status, the two fixes once in the
editor (a bulk inserter, then a fast belt dragged over the slow one), Save and its question, the plans on every copy and the robots, the line's
cells as blueprints inside it, its parameters in the editor, its slider and machine in the world, the balancer's rules in the editor and four
sizes picked by its sliders, and the Production tab; then an end card.
The scenes are played as a player would (the window's buttons, the editor, Save changes and its question); the game takes the pictures
itself, each with its own position and zoom (a zoom set on the player by a script doesn't reach the client's screen), with alt mode on in the
video, and an invisible widget over the screen keeps the resting mouse from showing a tooltip. The pictures have no mouse: each click is noted
with its place on the screen (a button's by two pictures of the windows at an empty spot of the map, the button greyed in one; a place on the
map from the view) and a mouse pointer that moves to it is drawn on afterwards, with a ring where it clicks. The video's frames are a picture
every other tick (game speed 0.3 so the client keeps up; faster with fewer pictures for the robots' time-lapses), the camera glides with eased
zooms, each caption stays for some seconds, and the captions, the mouse and the end card (the title on drifting blueprint paper) are drawn
with PIL, the windows as Factorio's in the game's own font (Lilittium, from the game's `data/core/fonts`); ffmpeg joins them. The instance
plays a copy of the mod as of the last commit, taken at start: a game of the repository's own files breaks with a script mismatch when they
are edited while it starts, or plays half-done work (commit what the pictures should show first). `python tools/media/showcase.py world` sets the
scene up and leaves it running to look at; `stop` ends it.

## Real input in Windows Sandbox

Use this when something depends on real mouse or keyboard input: Escape, hotkeys, the shortcut bar,
clicks on the map, the look of a window, anything a test cannot press.

### One-time setup

1. Turn the feature on (administrator PowerShell), then restart:
   `Enable-WindowsOptionalFeature -Online -FeatureName "Containers-DisposableClientVM" -All`
2. Check `wsb --help` works in a normal terminal.

### Every time

Keep the sandbox running between tasks (booting takes about a minute); `launch` starts one only when none
is usable. Stop it only when asked.

```bash
python tools/build.py                 # package the current code (dist/2.1)
python tools/sandbox.py ensure        # starts the sandbox only if none is usable (launch does this too)
python tools/sandbox.py launch        # copies the mod in and starts the game
python tools/sandbox.py key "{TAB}"   # dismiss the welcome tip (a second Tab closes the map if it opened)
python tools/sandbox.py shot NAME     # screenshot -> .itest/sandbox-out/NAME.png (2032x1111)
python tools/sandbox.py click-ref NAME  # click a stored reference picture, no coordinates needed (see below)
python tools/sandbox.py click X Y     # also: move X Y, drag X1 Y1 X2 Y2, scroll X Y N, key "<SendKeys text>"
python tools/sandbox.py log           # copies the game log to .itest/sandbox-out/game.log
python tools/sandbox.py stop          # shuts the sandbox down
```

`key` takes Windows SendKeys text: `{ESC}`, `{TAB}`, `^+b` is Ctrl+Shift+B, `q`, `m`.
Coordinates are pixels of the 2032x1111 screenshot. Read the screenshot, then click.

### Clicking by name

Factorio does not report where the child elements of a window are drawn, so buttons are found by picture:
`python tools/sandbox.py ref NAME X1 Y1 X2 Y2 [SHOT]` stores a crop of a screenshot as
`tools/sandbox/refs/NAME.png`; `find NAME` prints where it is on screen now (score 1.0 is exact, below 0.9
counts as not found); `click-ref NAME` clicks its centre; `wait-ref NAME 15` waits until it appears.
`refs` lists the stored ones (`editor-save`, `editor-discard`, `editor-name-pen`, `editor-items-switch`).
Make a reference from a button's face only, with no text that changes, and add one when you need a new
button. A change of look (theme, resolution other than 2032x1111) means new references.

### Loading a world

`tools/sandbox/saves/sample.zip` is the world `launch` loads (it is copied over `C:\fdata\game.zip`
inside the sandbox). To refresh it from the host game: `python tools/demo_game.py --sandbox`. The sandbox has no Space Age, so the first load shows a
"Migrated content" dialog: click Confirm. To get a brand new game instead, delete `C:\fdata\game.zip`
in the sandbox (`wsb exec`) and move `sample.zip` aside before `launch`.

### How it works

`wsb start` boots a sandbox with three shared folders: the Factorio install (read only, as `C:\factorio`),
`tools/sandbox/` (scripts, as `C:\scripts`) and `.itest/sandbox-out/` (as `C:\out`). `wsb exec` runs
`tools/sandbox/ctl.ps1` inside the logged-in session; it sets the Steam app id so the Steam build starts
without Steam, keeps the game's data on the sandbox's own disk (`C:\fdata`, the shared folder cannot
hold the game's lock file) and does the clicking and screenshots.

### Pitfalls

- The sandbox screen size is not fixed (2032x1111 in one session, 1006x677 in the next): take a screenshot first and
  read its size before using coordinates. `launch` sizes the game window to the screen, but a tall dialog (the
  "Migrated content" confirmation) can still end below the screen; click into the game window first, so keys reach it
  and not the Windows start menu.

- The sandbox has no Space Age: a part of the game that exists on the host (the turbo loader) may not exist there.
  A crash found only in the sandbox is such a case; guard with `prototypes.entity[name]`.
- Never type text with `key` unless a text field is focused (check with a screenshot first): letters are hotkeys
  (m opens the map, e the picker).

- Keep the "Windows Sandbox" window open and not minimized. A minimized session stops the game drawing,
  so every screenshot is identical. It can sit behind other windows.
- Never kill sandbox processes. Orphaned virtual machines stay behind and block clean starts. Use
  `python tools/sandbox.py stop`, or close the window normally.
- The cursor often holds an item or blueprint, which turns a click into a build. Press `q` first.
- An autosave overlay ("Saving map") swallows the first click after it; wait a moment and click again.
- Clicks on things drawn by the mod only count with an empty hand in the normal view.
- The console opens with `^` on a German layout. Typing a long command by SendKeys triggers hotkeys
  if the console is not open yet, so use the test interface from the host instead.
- The sandbox disk is thrown away when the sandbox stops; only `.itest/sandbox-out/` survives.

## Housekeeping

`.itest/` can grow. The probe only runs on request now and is cleared at the start of a run. If the
folder is large, `.itest/client-data/script-output/` and `.itest/sandbox-out/` are safe to delete.
Do not delete `.itest/client-data/player-data.json` casually: it holds the Factorio login used by the
test client and must never be committed or shared.

## Wiring up against real blueprints (corpus test)
`python tools/tests/corpus_test.py [--only=16,22]` imports every blueprint string in `.itest/bp_corpus/*.txt` (plain text
files, not part of the project; for example the strings of a public GitHub collection), opens each one in the editing
area, waits a few ticks (inserters find their targets a tick after being built), wires it up twice and closes it. It
writes `.itest/corpus_report.json` and prints a summary: errors, designs that could not open, designs where a second run
added more, and the most common reasons things were not wired. A design of more than 3000 parts is skipped (opening it
stops the server long enough for the client to be dropped). The client is started again when the server drops it.

## Loops in the game (test-only recipes)
`python tools/flow/loop_validation.py [--match TEXT] [--remeasure]` checks the flow model on loops with machines in them: a catalyst that comes
back short of whole (a saw back 99 or 90 times in 100) and ore grades whose byproduct goes back. Its recipes come from a test-only mod,
`tools/test_mod/lb-test-recipes`, loaded only in instance r (`.itest/mods-r`, made when missing), so no large mod is needed. The scenes are
laid out in the script, saved as blueprints to `.itest/loop_blueprints`, and run through `flow_validation.py` with an hour of game time
each (about ten minutes for all of them; measurements are cached). Offline, `python tools/flow/settle_cases.py` checks the same kinds of graphs
against a linear-programming answer in seconds.

## Saves across versions, and errors in play
`python tools/tests/save_safety_test.py` loads every save in `tools/fixtures/saves` (one made with each release, and one of an older commit before
the first) with the mod as it is now - designs, placements, a change reaching them, the editing area - and then the game without the mod, after
`/lb-before-removal`: it loads, and nothing of the mod is left. Each step is a server of its own (no client). **At each release** add its save:
`python tools/tests/save_safety_test.py --make <mods folder with that release> release-<version>`.

The tests run strict (`api.strict`, set when the harness starts a server): an error in a handler of the mod stops them. In play the guard in
`runtime/base/perf.lua` catches it, logs it with its traceback and tells the players once an hour; `guard_test` (in `run_all.py`) checks that.

## Performance on a megabase
`python tools/tests/megabase.py download | setup | profile | bench` measures the mod on Klonan's "4k trains Megagrid" (10k SPM, base game and
Elevated Rails, 3.5 million entities; 127 MB from factoriobench.com, kept in `.itest/megabase`): `setup` makes 26 designs of its repeating rows
of machines and tracks all 715 rows as their placements, `profile` lists the mod's handlers by their worst tick, `bench` runs the game's own
benchmark without the mod, with it and no designs, and with the placements. Instance m, no client. Three mods folders, each a `mod-list.json`
with base and Elevated Rails on and Space Age, Quality and Recycler off: `.itest/mods-mega` (this mod and lb-screenshot-probe, as junctions:
the test interface for `setup` and `profile`), `.itest/mods-mega-play` (this mod alone) and `.itest/mods-mega-bare` (this mod off).

## Other mods (compatibility smoke test)
`python tools/tests/compat_test.py MODS_DIR` puts every buildable entity of the mods in that folder through the mod's main paths (placed, captured,
figures, editor, a placement built from ghosts) and lists what fails, by mod. The folder holds the mods (hard links of the zips in the
game's own mods folder do), this mod and lb-screenshot-probe as junctions, and a `mod-list.json`. `.itest/mods-se`: Space Exploration with its
dependencies and the quality-of-life mods; `.itest/mods-p`: Pyanodon; `.itest/mods-k2`: Krastorio 2; `.itest/mods-bobangel`: Bob's and
Angel's; `.itest/mods-misc`: Factorissimo 3, AAI Loaders, Miniloader Redux, Cargo Ships; `.itest/mods-planets`: Maraxsis, Cerys, Moshine
with Space Age. The zips came from the mod portal (signed in, checked against its sha1) and are kept in `.itest/mod-downloads`. Water spots
get landfill, a planet's building gets its planet's surface conditions on nauvis for its turn, and the cell grows with the building.
What still can't stand anywhere on nauvis (a sea pump at the shore, Maraxsis's trench duct) is listed as a test limit.

`python tools/tests/mod_parts_test.py` checks other mods' parts that are made whole by hidden parts their mod adds when it hears they were
built (Miniloader Redux's loader, AAI Loaders' tank of lubricant): in the editing area they get them too, items pass, and saving leaves the
blueprint as it was; lane-filter loaders in the figures against the game; and a miniloader's lane filter mode kept by a design and given back to the
editing area and a placement (instance t9 with `.itest/mods-misc`, a client joined, about 3 minutes).

`python tools/tests/fluid_fuel_test.py` checks parts that burn a fluid (an energy source of type "fluid", as Diesel Machines' are), made by a
small test mod of our own, `tools/fixtures/mods/lb-fluid-fuel-test`: Wire up feeds their fuel box, the fuel reaches them and they run (instance f
with `.itest/mods-fuel`, which it makes the first time from junctions, a client joined, about 2 minutes).

`python tools/tests/bob_inserters_test.py` checks Bob's Adjustable Inserters (an inserter's own pickup and drop spots in the figures, the
blueprint, turned placements, the editor and Bob's own event), in instance c with `.itest/mods-bobins`, which it makes from the zips the first time.
`python tools/flow/inserter_belts.py` measures what each inserter moves from a full belt into a chest and from a chest onto a belt, on every belt
speed, with items in stacks of 1 to 4 and normal and legendary (instance t through `lab_session`, about 25 minutes) into `tools/flow/inserter_belts.json`;
`python tools/flow/gen_inserter_belt_speed_rates.py` turns that into `runtime/flow/inserter_belt_speed_rates.lua`, which `flow_graph.inserter_rate`
reads for an inserter at a belt (the older `inserter_matrix.py` table, measured beside a yellow belt, is left for chest to chest).

`python tools/flow/inserter_geometry.py` measures what each inserter moves for every pickup and drop spot within three tiles (chest to chest, a hand
of one, about 10 minutes) into `tools/flow/inserter_geometry.json`, which the swing model of `runtime/flow/flow_graph.lua` (`swing_ticks`) is checked against.
`python tools/flow/inserter_geometry_belts.py` does the same with a belt at one end (taking from a full belt, or dropping on one), for hands 1, 2, 3, 5,
8 and 12 (headless on instance c with Bob's mods, about an hour) into `tools/flow/inserter_geometry_belts.json`; `python tools/flow/gen_inserter_belt_rates.py`
turns it into `runtime/flow/inserter_belt_rates.lua`, the rates the figures use for a moved inserter at a belt.
`python tools/flow/inserter_lane_share.py` measures how a basic or long-handed inserter takes from a belt whose near lane brings only some items
and whose far lane is full (it loses time going between them) into `tools/flow/inserter_lane_share.json` and `runtime/flow/inserter_lane_mix.lua`.
`python tools/flow/inserter_drop_crowd.py` measures what an inserter puts on a lane that already carries items (`tools/flow/inserter_drop_crowd.json`;
not used by the figures yet).

## The test instance is separate from the sample game

`python tools/run_all.py` sets `LB_INSTANCE=t`: its own server and client (config `*-t.ini`, data in `.itest/data-t` and
`.itest/client-data-t`, RCON 27016, game port 34198, `server-t.pid`, `gui-t.pid`, `keep-t.json`). A sample game started with
`tools/demo_game.py` (main instance) keeps running while tests run; never `taskkill` factorio.exe by name. The client login is
copied once into `client-data-t` (it stays on this machine).

## How long a value change takes

`python tools/tests/perf_params.py` imports `tools/data/formula_example.txt` (a design with repeated sub designs and formulas), places it and
times changes of its parameters in its own test instance. Use it to see whether `sync.instance` (matching, planning) got slower.

## Pictures of a window without any input

`python tools/media/shot_params.py` opens the parameters windows through the test interface in the test instance's windowed client and
the probe mod saves pictures with the interface shown (`screenshots/params-*.png`). No mouse or keyboard is used, so it cannot
interfere with what you are doing; prefer it to the sandbox whenever only the look of a window is in question. The sandbox is for
real input only (see above): its window on your desktop receives your own keys and mouse while it has focus, and the game inside
reacts to them, so leave it alone while a sandbox run is going.

## Performance on very large designs, and multiplayer

`LB_INSTANCE=p FLOW_SOURCE=py_blueprints python tools/tests/perf_large.py --parts 25000` tiles a Pyanodon blueprint into a design of about that many
parts, imports it, opens it in the editing area, wires it up, saves it and places it in the world, with every handler of the mod timed
(`runtime/base/perf.lua`; it is off in play). It prints the worst times; a single time of more than a few milliseconds in a tick handler, or seconds
for a one-off call, is a finding. (Instance p has no client: the editing player is a stand-in, so the flow figures, which need a player, are not
exercised there; use the default instance for that.)

`python tools/tests/perf_scale.py` (not part of `run_all.py`, about 12 minutes on instance t with a client) measures how the mod scales in a whole base:
a library of 200 designs in a deep folder tree, a design of 5000 parts, a design nested six levels deep (64 copies of a leaf), a design whose child is
repeated by a parameter, and about 100 placements (the first put down from the hand, the rest registered and built), all built as a standing base;
then parameter changes, the main window, opening and saving each kind of design in the editor, an export and import of the whole library, and
saving and loading the game. Each action is timed in the game; between them the game idles with every handler timed, and the mod's cost per tick
is added up (`runtime/base/perf.lua` logs the tick of each handler): the mean is the steady loss of UPS, the worst tick and the count of ticks over 4 ms
are the stutters. Results go to `.itest/perf_scale.json`; to compare two versions, run it once against a worktree of the older one (a
`.itest/mods-t` folder with a junction to it takes the place of `.itest/mods` for instance t) and compare the two files.

`python tools/tests/simulation_test.py` (not part of `run_all.py`: the scene takes over the scenario's tick handler) runs the tips-and-tricks simulation `simulations/linked-copies.lua` in a test game, with its camera, cursor and test player stood in for, and checks the scene: three copies, the chest added to the blueprint planned and built in every copy, taken out again, and the loop. How it looks can only be seen in the game's Tips and tricks window.

`python tools/tests/versions_test.py` (part of `run_all.py`) checks the earlier versions of a blueprint (`runtime/library/versions.lua`): a save keeps
one, a save without changes and a rename do not, unchanged parts are shared, a restore rebuilds the editor and the placement follows, a restore is
undone by the next older one, at most twenty a blueprint, the budget drops those of deleted blueprints first, and a version holding a deleted
blueprint is refused. What versions cost was measured with `.itest/probe/versions_cost.py` (2026-12-23, a design of 10000 parts): keeping a version
adds about 35 ms to a save's write, which takes about 1 s for that design anyway; twenty versions of ten changed parts each add 24 kB to the save,
the whole budget (50000 parts of their own) at most about 270 kB.

`python tools/tests/exchange_test.py` (part of `run_all.py`) imports designs again: up to date, new, and the three decisions of a conflict, with a
placement of the design that is replaced; `tests/test_fingerprint.lua` (in `python tests/run_core_tests.py`) checks the content comparison itself.

`python tools/tests/real_click_test.py` (not part of `run_all.py`) moves the mouse and clicks, with the operating system's input, on the Import button of the
exchange window of the test client (found by its process id, so another Factorio window is never touched) and checks that the click went through the
game's own click event to the import; it then deletes a design and presses a real Ctrl+Z (keybd_event) to check that the game's undo queue brings it
back. It is the real-input check that runs on the host itself (it takes the host's mouse for a moment); for longer real-input sessions use
the sandbox, which runs Factorio here (checked 2026-12-01: it draws through the Microsoft Remote Display Adapter; an early attempt on
2026-11-08 failed with "Failed to enumerate adapter output").

With no monitor attached (the PC used remotely), every windowed client fails the same way ("Failed to enumerate adapter output", "no
player joined the server"): DirectX finds no output. `LB_CLIENT_OPENGL=1` starts the test client and the play game with `--force-opengl`, which draws
all the same (checked 2026-12-27: quality_test green that way).

`python tools/tests/mp_share_test.py` (not part of `run_all.py`: two windowed games) joins two players, with names of their own, to one server and
drives both over rcon (the `mp_*` functions of the test interface take the player's index): private and shared designs, sharing with the designs
inside, placements that are the force's, editing together (joining a working copy, Close by one and by the last, moving freely through sub-designs and the trail, "close all", Save while another player stays, following another player, back and forward through the history, the frames of the other players' views, a question before leaving a design with unsaved changes also when others are in it, a name changed in one panel shown in the other, a player who leaves the game while two edit), a player who leaves while editing alone, a player who comes back, importing from a book in
the hand, and at the end that nobody was dropped for a desync (the logs of the server and both clients). **The second client needs a game that is
not the Steam build**: the Steam build takes the player's name from Steam, so a second window is refused ("UserWithThatNameAlreadyInGame").
A standalone copy (installed from the factorio.com installer into `C:/Users/Philipp/factorio-standalone`, next to the Steam one, which is untouched) is the default second client; `LB_FACTORIO_B` names another `factorio.exe`. It ran green on 2026-11-08 (67 checks, no desync in the logs).

`python tools/tests/mp_test.py` saves the game while the flow figures are being worked out and lets them finish twice from that save: in the game that
goes on and in a game loaded from it, which has lost what lives only in memory, as the game of a player who joins late has. They must end on the
same tick, after the same number of slices, with the same figures. It starts its own servers, so it does not run inside `run_all.py`.
