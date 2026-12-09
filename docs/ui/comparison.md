# Linked Blueprints against Factorio's own windows

Evidence: [factorio-ui.md](factorio-ui.md) (how the game's windows are built), [mod-summary.md](mod-summary.md) (how ours are built,
counted from the dumps in `docs/ui/mod/*.json`), pictures in [shots/vanilla/](shots/vanilla/) and [shots/mod/](shots/mod/).
Regenerate with `python tools/ui/shot_mod.py`, then `python tools/ui/compare.py`.

## What already agrees

Seen in the pictures and confirmed in the dumps; these should be kept.

- **The window recipe.** Our title row (`frame_title`, `draggable_space_header` at height 24, `frame_action_button` with `utility/close`), the content
  in `inside_shallow_frame_with_padding`, and the footer in `dialog_buttons_horizontal_flow` with `back_button` / green `confirm_button`
  are the same construction as the game's own Lua windows (`pvp.lua`) and look the same next to its dialogs
  ([merge](shots/mod/merge.jpg) beside [blueprint](shots/vanilla/blueprint.jpg)).
- **Escape and Back.** Windows are set as `player.opened` and kept in a stack, so Escape and E behave as in the game (the sandbox window in
  `sandbox-gui.lua` is the same idea).
- **Item-window layout.** The editing panel's name strip (`subheader_frame` with the name, a pen, tool buttons at the right) is the strip
  the game uses in the blueprint and planner windows. The picker follows the game's own group-tab + slot-grid pattern.
- **Native extension.** The infinity chest panel is a `relative` frame anchored to the game's window and looks native
  ([picture](shots/mod/infinity-chest.jpg)).
- **Shared vocabulary.** All 48 named styles we use exist in the game's style file; none is invented (`slot_button`, `tool_button`, `caption_label`, `bordered_frame`,
  `deep_frame_in_shallow_frame`, `filter_slot_table`, `list_box_item`, `switch`, `tabbed_pane`...).

## Where it differs, with the numbers

1. **Looks are set by hand more often than in the game's own Lua UI.** In `runtime/gui*.lua` 337 of 385 `add` calls are followed by a
   `.style.x = ...` (88%); in `pvp.lua` it is 160 of 235 (68%). In the finished windows 47% of the widgets carry an own size or spacing
   (264 of 551). Most are alignment and stretch: `horizontally_stretchable` 55, `vertical_align` 35, `horizontal_spacing` 34.
2. **A spacing scale of our own.** The game's styles use 0, 2, 4, 8, 12, 16. Ours use 6 (31 flows, 30 paddings), 10, 14, 1 and 2 as well:
   `horizontal_spacing` 4 ×21, 6 ×31, 8 ×42, 10 ×8, 12 ×3, 14 ×4, 16 ×11, 24 ×1; paddings 6 ×30, 8 ×14.
3. **Colours written as numbers.** Ten different literal colours in code for four meanings: three oranges (1,0.7,0.1 / 1,0.7,0.3 /
   1,0.6,0.2), two red-oranges (1,0.5,0.3 / 1,0.45,0.4), two greens (0.3,0.9,0.4 / 0.5,0.9,0.5) and several greys (0.5 to 0.75). The game
   has `orange_label`, `red_label`, `green_label`, `grey_label` and `info_label` for these. Our secondary text is 0.7 grey (73 places, through
   `muted`), the game's `grey_label` is 0.5.
4. **About eight window widths.** 400, 420, 440, 480, 500 / 520, 640, 700 / 706 as fixed `minimal_width` / `maximal_width`. The game's windows get their
   width from their content (ten 40 px slots + padding, two columns of the same width) and do not repeat a fixed number.
5. **Title label cannot drag.** The game's Lua windows set `drag_target` on the title label as well as on the stretching space; ours only on the space.
6. **Depth.** The editing panel is 8 levels deep with 86 widgets, the main window 9 levels with 102 (the game's windows cannot be
   measured the same way, as they are not built in Lua).
7. **Adding a row.** In the game a list grows through one wide flat button ("Add section", "+ Add condition", "+ Add output" in the
   combinators and logistics) that opens a picker. Our parameters window shows nine equal buttons in a 3 × 3 grid
   ([picture](shots/mod/params-list.jpg)), which is the heaviest block in the window and the only place a choice is made with a grid of text buttons.
8. **Where the editing controls live.** The game puts controls for an item in the item's own window (the blueprint window has icons,
   description, snap, components and, behind a button, parameters). Ours are in a locked panel at the top left of the screen (400 wide,
   full height) beside the editing area, which has no counterpart in the game; the nearest game idea is a `relative` panel next to a window.

## Suggestions, in the order I would do them

Each keeps the behaviour and changes only how a window is built. Effort is small (a helper or a style name), medium (a helper plus touching
many windows), large (a new structure).

| # | Change | Why | Effort |
|---|---|---|---|
| 1 | **Named colours.** Replace the ten literal colours by `orange_label` (warnings, "unsaved"), `red_label` (errors, mismatches), `green_label` (in sync, ok) and one grey. Decide once whether secondary text keeps 0.7 or follows the game's 0.5 | One meaning, one colour, and the same colours as the alert and entity-status text of the game | small: `muted` plus about 25 call sites |
| 2 | **Spacing scale 4 / 8 / 12.** Move 6 and 10 to 4 / 8 and 14 to 12; use the game's named flows instead of setting spacing: `frame_header_flow` (title row), `player_input_horizontal_flow` (button rows), `two_module_spacing_vertical_flow`, `packed_horizontal_flow`, plain `horizontal_flow` / `vertical_flow` for 4 | Fewer `.style` lines (the 48 spacing sets), and rows line up with the game's | medium: one pass over `gui_banner`, `gui_tabs`, `gui_params`, `gui_dialogs` |
| 3 | **Small builders for the repeated structures**: `row()`, `column()`, `filler()` (stretching empty widget), `section(heading)` with the game's styles, all in `gui/shared.lua`, so 55 `horizontally_stretchable` and 35 `vertical_align` lines turn into calls | Lowers the 88% hand-styling to what the game's own UI has, and makes the depth visible | medium |
| 4 | **Three window widths.** Narrow (about 440), medium (about 560), wide (about 700), or content-driven (`natural_width`) where a slot grid sets it. Put them in one table in `gui/shared.lua` | One width per kind of window, as the game has one per layout | small |
| 5 | **`drag_target` on the title label** in `title_bar` | Same as the game's | tiny |
| 6 | **Parameters window: one add button.** A single full-width "Add parameter" flat button (as "Add section") that shows the nine kinds as icon tabs in the picker's `filter_group_button_tab` style (an icon each, the name in the tooltip), or a signal-style picker. Keep the detail view as it is | Replaces the 3 × 3 grid with the game's own gesture and the picker we already have | small to medium |
| 7 | **A game-window extension where it fits.** When a design's blueprint is opened in the game's blueprint window, show a `relative` panel anchored to it with the design's name, folder, parameters and a button to edit it (the infinity chest panel is the model) | The editing entry point would be where the player already is, and the panel would look native | medium; needs `relative_gui_type` for the blueprint window checked in the game |
| 8 | **Shallower windows.** Cut the editing panel's nesting by one level per section (a section is `frame` > `flow` > `flow`; the game uses a labelled flow directly in the content frame), which also removes spacing sets | Fewer widgets, simpler theming | medium, after 2 and 3 |
| 9 | **A style guide in the code.** `docs/ui/` plus a `gui/shared.lua` header comment that says: build windows with these helpers, named styles before properties, scale 4/8/12, colours by name | So new windows start in harmony | small |

Not suggested: replacing our title bar by the game's `caption` frame (the game's windows that can be moved have a title row like ours), or
changing the picker, the tabs or the footer buttons, which already match.

## What our parameter windows could borrow, now that those windows are captured

The parameter editor does three things the game already has a window for.

| In the mod | The game's version | Concretely |
|---|---|---|
| A design inside is placed only under a condition ("Placed: when ..."), a part only under a condition | The circuit condition row and the combinator's condition list | One row: **parameter slot/name, comparator, value**, with the joiner as an AND / OR toggle button; "+ Add condition" as a flat full-width button. Today it is a drop-down listing every possible condition |
| A list of parameters, each with kind, default, uses, Edit and delete | Constant-combinator sections and the train schedule's stations | A block per parameter: enable checkbox (is it in use), the name with a pen, the kind as a small icon, a red delete tool button; the defaults and bindings inside the block (as wait conditions sit inside a station); "Add parameter" as one flat full-width button under the list |
| The values that a design inside takes from the parent | The condition panel anchored to the entity window | Show the passed values as rows in a panel next to the window of the design (a `relative` panel) instead of a detail page one level down |
| The binding tool and its "Used by N parts" | The inserter's "Enable if" with its wire toggles | A small header strip per section with toggles at the right (which colour wires, here which kinds of parts) |

## What I could not capture without real input

The comparison would be stronger with: the **blueprint window with its parameters panel** open (the game's own answer to what our
Parameters window does, in `blueprint_parameter_frame` rows), the **confirmation question** (ours: `lb-confirm`), the **pick a signal / item pop-up**
and the **pause menu and options**. None can be opened from a script. They can be reached with the Windows Sandbox, driven with a real
mouse; while a sandbox run is going the computer's own mouse and keyboard should be left alone, since the sandbox window shares them
(`tools/TESTING.md`). I have not run that pass yet.
