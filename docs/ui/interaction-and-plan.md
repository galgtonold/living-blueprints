# Interaction habits, and the plan to bring the mod in line

[comparison.md](comparison.md) is about how windows look and are built, [ux-patterns.md](ux-patterns.md) about what the game says and when. This file
is about the rest of the experience: what is in the hand, what opens over what, what closes when, and what a click costs. It ends with one plan
that gathers every suggestion in the three files, in the order I would do it.

How sure each statement is: **Observed** = seen in a picture taken for this study; **Data** = read from the game's files; **Play** = from how the game
behaves (not checked in code, so worth a second look before relying on it).

## How the game behaves

| Topic | The game's habit | Basis |
|---|---|---|
| One main window | `player.opened` holds one thing. Opening an entity, a planner, the library or the map replaces what was open. E and Escape close it. A hotkey for a window that is open closes it (a toggle) | Play; the Lua API shape (one `opened`) is Data |
| A window from a window | A **pop-up on top of its parent**, parent still visible and unchanged: the parametrisation window opens over the blueprint window; the signal picker over whatever asked. Escape closes the top one only, and focus returns to the parent | Observed (parametrisation over the blueprint window) |
| Modal or not | Almost nothing blocks the game. Windows are non-modal and the world keeps running. Only questions block, and they are small | Play |
| The hand | Opening a window **from an item keeps the item in hand**, and the item's name and icon follow the pointer as a label (the blueprint's name at the pointer in the sandbox picture). Entity windows keep what is in hand so it can be dropped into slots. Putting the hand away is Q or a right click, and it never closes a window by itself | Observed (label at the pointer); Play for the rest |
| Tools | Planners and the selection tools are items in the hand. The world responds to a drag; the item keeps its own window for settings, which is opened by a click, not forced open by using the tool | Play |
| Apply | Entity and condition windows apply **live**, with no OK. Windows that build or save a thing have an explicit end: "Save blueprint", the green check in the parametrisation window | Observed |
| Cancel | A window that does not apply live has either an X that discards (parametrisation) or a back button (dialogs). There is no "close and ask whether to keep" | Observed / Play |
| Position | New windows centre; moving one is remembered only within the session; windows do not cover the world more than they must | Play |
| First use | Tips and tricks entries and the blue info marks carry the explanations; windows do not open on their own after a click elsewhere | Play; info marks Observed |

## How the mod behaves today

Read from `runtime/gui/shared.lua` (`open_window`), `gui/session.lua` (`restore_under`), `control.lua` (`on_gui_closed`), `gui/params.lua`, `gui/picker.lua`,
`gui/click.lua`, `lab/*.lua`.

- **A window stack of our own.** `open_window` pushes the previous window, sets `player.opened`, and `restore_under` hands Escape back to the one below. This is the
  game's pop-up-over-parent idea, done by hand. It also needs a "switching" flag and a one-tick "pending escape" for the editing panel, because the panel is a `screen`
  frame locked at the corner and the game closes it whenever another game window opens.
- **The editing panel is the HUD of the simulation world, a window that must never close**, and the game closes windows. Hence the special cases in `on_gui_closed` for the banner and the picker
  (hidden, not destroyed; the banner re-opened on the next tick). That is a lot of code for one concept.
- **The hand is used by our tools, and we manage it.** On entering the editing area the held item is saved and restored on leaving
  (`lab/open.lua`, `lab/session.lua`); the picker clears the cursor and puts the chosen item in; the selection tool and the binding tool replace the hand, and
  `msg-hand-full` is printed if the hand cannot be emptied.
- **The binding tool closes the parameters window.** Pressing "Bind parts" destroys the editor, arms the tool, and `on_player_cursor_stack_changed` brings the
  window back when the tool is put away (`check_binding_ended`). The player loses the list they were working from while they bind, and gets it back on a trigger they
  could not have known about.
- **The first values window opens by itself** after a placement of a design that has parameters (`lb-ask-params`), a window nobody asked for in that moment.
- **Six questions** are asked before actions (see ux-patterns.md); each is a small modal window that takes Escape.

## What to change

Each item names the habit it follows. Order is by value for effort; items 1 to 6 are mostly mechanical, 7 to 12 change how things behave, 13 and 14 are structural (15 was dropped).

**Looks and structure** (from comparison.md)

1. **Tokens in one place**: colours by name (`orange_label`, `red_label`, `green_label`, one grey), spacing 4 / 8 / 12, three window widths, `drag_target` on the title text.
2. **Use the game's flows and row styles** instead of per-element spacing: `frame_header_flow`, `player_input_horizontal_flow`, `padded_vertical_flow`, `two_module_spacing_vertical_flow`; for a labelled row, `blueprint_parameter_frame`. Builders `row()`, `column()`, `filler()`, `section()` in `gui/shared.lua`.
3. **A blue info mark with a tooltip** for every explanation that is now a muted line under a field (`pm-bind-hint`, `pm-allowed-*`, the repeat hints). The game puts the *why* behind the mark and keeps the row one line.

**Words and signals** (from ux-patterns.md)

4. **Disabled instead of refused**: Delete, Save and Apply grey out with the reason in the tooltip when the answer is known beforehand.
5. **Inline problems**: a red line between the rows it concerns (as the parametrisation window does) and `invalid_value_textfield` on a wrong entry; already begun for parameter names and mismatches, to be carried to design names, repeat counts, import.
6. **One channel per kind of message**: failure at a place = flying text + `cannot_build`; failure in a window = inline; success = silence (the window already shows it); the chat only for the one long explanation that cannot live in a tooltip.

**Behaviour** (from this file)

7. **Pop-ups over the parent, not replacements.** The parameters editor becomes a pop-up over the editing panel (parent visible, X discards, a green check applies), as the parametrisation window is. The values window of a placement the same over the main window. That makes `restore_under` the exception rather than the mechanism.
8. **Binding without losing the list.** While the binding tool is armed, keep the parameters window open but **collapsed to a narrow strip** at the edge ("Binding: count. Drag over parts. Q to finish. 3 parts"), or dock the list beside the editing panel. The strip, not a hidden trigger, tells the player how to come back. The yellow frames stay.
9. **A hand protocol.** One helper `with_hand(player, tool)` that: remembers the held item, puts the tool in, shows the tool's purpose where the game shows a held item's name (a label at the pointer or the cursor tooltip), and puts the old item back when the tool is put away or the window closes. Use it for the selection tool, the binding tool, the picker, and entering and leaving the editing area, so each does the same.
10. **Windows that were not asked for do not open.** Make the values window after placement opt-in per design (a switch in the design's metadata: "Ask for values when placed"), default off for designs with a single parameter, and say why in the first message.
11. **Escape means one thing.** Escape closes the top pop-up, then the main window, never the editing panel; and the question windows are replaced by undo where the action can be undone (ux-patterns.md), which removes most second-level windows.
12. **Apply semantics per window, written down.** Live (values window, picker choices, the parameter detail), explicit with a check (the parameters editor as a whole, the merge window), and none that mix the two; the footer button names the effect ("Apply merge", "Save changes") as the game's do.

**Structure** (larger)

13. **Reshape the parameters editor after the game's two windows.** Rows as the parametrisation window has them (`Name:` field, `Value:` slot, a checkbox, a kind drop-down, one line), conditions as the circuit-condition rows (signal slot, narrow comparator, value) with AND / OR joiners and a flat "+ Add condition" button, a design inside as a train-schedule station block with its conditions inside it, "Add parameter" as one flat full-width button, and the warning rows between rows. The detail pages go away for anything that fits on a line; what does not (formulas, allowed buildings) is an expandable part of the row.
14. **Anchor to the game's windows where the thing is the same.** A `relative` panel on the blueprint window for a blueprint that is a design (name, folder, parameters, Edit), so the editing entry point is where players already are.
15. ~~Make the editing panel a proper game-style window.~~ **Decided against.** The editing area is a separate surface, a simulation world with its own rules
    (unlimited items, test parts, no bots), and the panel is that world's HUD, not one of the game's windows. Keeping it a locked, always-present panel
    makes the line between the game and the simulation clear, and a window cannot hold a second running surface anyway. The special cases in
    `on_gui_closed` for it stay, but they are fenced in one place and named for what they are (the HUD of the editing area), and the panel's *content* still
    follows items 1 to 3 and 12.

**Friendliness, across all of it**

- **Every control has a tooltip with its effect and its hotkey**, in the game's tooltip form (title, description, key), and every term with a concept an info mark.
- **A first-use path**: a tips-and-tricks entry that makes a design from the start, because the game's own players expect new features to be explained there.
- **Undo for what the mod does**: Ctrl+Z after Save, Unlink, Stop tracking, Delete (a kept previous version for a few minutes), as the game does for platform deletion ("You will be able to undo this for 5 minutes").
- **The same words for the same things** in every window (design / blueprint, placement / copy, editing area / lab); a glossary page in the guide, and a check in the tests that no window uses two words for one thing.

## What I would do first

1 to 6 in one pass (a day of mechanical change, easy to verify with `shot_mod.py` before and after), then 8 and 9 because the binding flow is where players lose their place, then 7 and 13
together as the parameters redesign, then 14. 10 and 11 can ride along with whichever window is touched.

## Not yet checked

The signal picker pop-up, the confirmation questions and the pause menu, which `sandbox_hover.py` can now read; and the buttons and drop-downs of the parametrisation window,
whose styles the inspector's hover did not show (the game's own tooltips take over on them).

## Status

Done (tests: 527 game checks and 34 core checks pass; pictures in `docs/ui/shots/mod/`).

| # | What was done |
|---|---|
| 1 | Colours come from one table (`shared.TONE`: the game's orange / red / green / grey); 21 hand-written colours replaced. Spacing values 6, 10, 14, 24 moved to 8, 8, 12, 16 (21 places). The title text drags the window |
| 2 | The spacing scale is applied. The game's named flows are used in the new code (`player_input_horizontal_flow`, `packed_horizontal_flow`, `two_module_spacing_vertical_flow`); the old code still sets spacing by hand, and the `row()` / `column()` builders are not written yet |
| 3 | The hints in the parameters window (what the yellow frames mean, which buildings are allowed, the repeat note) are behind info marks |
| 4 | The Delete button was already disabled with its reason in the tooltip (the audit above was wrong about that). Save changes is now greyed out with the reason while the design's name is empty or taken |
| 5 | A wrong design name turns the field red (`invalid_value_textfield`) as it is typed, together with item 4 |
| 6 | Failures (hand full, could not place, bad import, name problems, save refused, delete blocked...) are a short red text over the character with the game's error sound; long ones also go to the chat. "Saved" and "Discarded" no longer flash |
| 8 | Binding no longer leaves the player without a trace: a strip at the top says which parameter, how many parts follow it so far, how to let go, and has a Done button; putting the tool away still brings the window back |
| 9 | One hand protocol (`lab.hold_tool` / `lab.release_tool`) for the selection tool and the binding tool: the held item is remembered and given back when the tool is put away |
| 14 | The game's blueprint window, opened on a design's blueprint, has a panel beside it (name, how often it is placed, parameters, Edit design) |
| (6, part) | "Add parameter" is one flat full-width button that shows the nine kinds as icons |

Not done yet, in the order I would take them: 13 and 7 (the parameters editor as a pop-up with rows after the game's, which is a rewrite of `gui/params.lua` and its 135 checks),
11 (undo instead of questions, which needs a kept previous version per action), 10 (the values window after a placement as an option), 12 (a written apply rule per window),
the first-use tips-and-tricks entry, the glossary check, and the remaining hand-set spacing and the builders of items 1 and 2. The picker and entering the editing area still manage the hand
their own way (item 9).

## When each window applies what it changes (item 12)

Three kinds, and a window is exactly one of them. The footer names the effect of the one button that ends it.

| Window | Kind | Ends with |
|---|---|---|
| Values of a placement (`lb-pp`) | **Live**: every change is made on the placement at once (sliders at most four times a second) | Close; "Reset" and "Apply to all placements" are separate buttons that say what they do |
| Picker (`lb-picker`) | **Live**: choosing puts the item in the hand | Escape or the X |
| Parameters editor (`lb-params`) | **Live** on the design being edited (kept in the editing session until Save changes): every field, row and condition | Close |
| Editing panel (`lb-banner`) | **Explicit**: nothing is written to the design until Save changes; Discard changes throws the session away | "Save changes" / "Discard changes" |
| Merge and the visual merge | **Explicit**: nothing is built until Apply merge | "Apply merge" / Cancel |
| Capture, Export / import | **Explicit**: the design is made or imported when the green button is pressed | the green button (Make design, Import) |
| Folder window | **Explicit** | "Move here" / Cancel |
| Repeat dialog | **Explicit** | "Apply" / Cancel |
| Questions | **Explicit** | the red or green confirm, named for the effect |

Rule when adding a window: if what the player does in it can be seen at once and taken back by doing the opposite, it is live and has only Close. If it makes something that was not there, it is explicit
and has a back button and a green button named for the effect. A window never mixes the two.

## Status, second part

Done since the first part: the builders `row()`, `column()` and `filler()` (22 hand-written fillers replaced); the values window after placing is a per-design option (default: only for a design with more than one parameter);
**undo instead of questions** for deleting a design, unlinking a design inside and stopping to track a placement (the game's own undo queue, Ctrl+Z; the question remains available as the old setting);
**parameter rows with their name and starting value in the line**, and **condition rows** (parameter, comparison, value, "+ Add condition", all must hold) for a design inside; a tips-and-tricks entry for a first design;
the glossary (`glossary.md`, with `tools/tests/glossary_test.py`) and the apply rules above.

Still open: the picker and entering the editing area keep the hand by their own code instead of `lab.hold_tool` (they work; they are not the same code); OR between conditions (the model only has AND, so the
interface does not offer it); the parameters editor is still one window with a detail page for what does not fit on a line (formula, range, allowed buildings, bound parts), which the game's own parametrisation window avoids by having
only one line per parameter, because it has no such details.
