# How Factorio communicates, and how we do

Looks are the smaller part of fitting in. The game also has habits about *when* it speaks, *where*, and *how loudly*. This file
separates what is read from the game's data from what is known from playing, then audits the mod against it.

Sources. **Data** = read from the installed game (`core/locale/en/core.cfg`, `core/prototypes/*.lua`). **Play** = how the game behaves, from
experience and the pictures; not checked against code, since the engine's behaviour is not in the data.

## The game's patterns

| Situation | What the game does | Source |
|---|---|---|
| An action fails at a place (cannot build, in the way) | A short, specific reason at the cursor in red, a short error sound, and the ghost outline turns red. Nothing in the chat. Reasons are one clause: "Cannot build here", "Iron chest is in the way", "Cannot build on Water" | Data: the 34 `cant-build-reason` strings (none longer than a line); the `cannot_build` utility sound. Play: where it shows |
| A state that lasts (no power, no fuel, blocked) | A status line in the entity's window: a coloured dot and two or three words ("No power", "No fuel"); the same condition as an alert icon at the top right that pings the entity | Data: alert and status strings; Play: dot colours |
| A control that cannot be used now | The control is greyed out; its tooltip says why or what is needed | Play |
| A wrong entry in a text field | The field turns red (style `invalid_value_textfield`); the dialog's confirm button is disabled until it is valid | Data: the style exists; Play: behaviour |
| Something that cannot be undone | A question with a red confirm button, naming what is lost. The few cases are: delete a blueprint book, overwrite a file, delete a platform, quit with unsaved changes, regenerate the map, load a save whose mods changed, import a save | Data: the questions among the `confirm-*` and `are-you-sure` strings (about 15) |
| Something that can be undone | **No question.** The player undoes it (Ctrl+Z), and where a window can hide the change, it says how long the undo lasts: "You will be able to undo this action for 5 minutes" | Data: `confirm-deletion-with-undo` against `confirm-deletion-without-undo` |
| An action that worked | Usually silence: the thing is there. A click sound on buttons; a short message in the chat only for things the player could not otherwise see (research finished, a command's result) | Play; Data: `gui_click`, `console_message`, `new_objective` sounds |
| Long text | Never in a transient channel. Explanations go in tooltips and tips-and-tricks pages | Play |

One rule sits behind all of these: **the message appears where the player is looking, is proportionate to how long it must stay, and
interrupts only when something cannot be taken back.**

## What the mod does today

Counted from `locale/en/locale.cfg` and `runtime/`.

- **One channel for almost everything: the chat.** 48 `msg-*` strings go through `player.print`. Successes ("Design saved.", "Changes
  discarded.", "Stopped tracking that placement."), failures ("This design cannot be saved as it is...", "A design needs a name.", "A
  design named X already exists.", "That is not a blueprint string.") and long notices (the "nothing to wire up" message is about 60
  words) look the same in the same place, with no sound, and they scroll away.
- **Errors are not at the point of action, and the one flying text goes to successes.** `flash()` in `gui/shared.lua` shows a flying text
  over the character, but only for "Design saved" and "Changes discarded" (3 call sites): the reverse of the game, where the flying text
  is for what failed. There are no error sounds and no `invalid_value_textfield` anywhere in `runtime/`. Failures of a button in a window
  go to the chat, away from the button.
- **Preconditions are mostly answered before the click.** Delete on a design that is placed, open or contained is greyed out with the reason in its tooltip (the chat messages
  `msg-delete-*` are the fallback). Save with a taken or empty name was answered in the chat; it is now greyed with the reason (see interaction-and-plan.md, Status).
- **Six questions** (`ask(...)` in `gui/click.lua`, `gui/edit.lua`): delete a design, discard changes, save changes, save a child design
  first, stop tracking a placement, save over an overlap. Delete and discard follow the game's rule (nothing can bring the work back). The
  others are choices between two ways forward, not losses, and no undo is offered for them.
- **What lasts is shown well.** Conflicts are a red ring on the map, a custom alert at the top right, a status line in the placements
  list, and (new) a red line in the values window when a design inside cannot take a value. That matches the game's status + alert pair.
- **Inline validation has started**: a taken parameter name now says so under the field. A taken design name does not (chat).

## Where it differs and what to change

| Our case | Today | The game's way | Change |
|---|---|---|---|
| Name taken, name missing (design, parameter) | Chat on save | Field red + inline reason + confirm disabled | Use `invalid_value_textfield` plus a `red_label` under the field, as done for parameters; disable Save while invalid |
| Delete a design that is in use | Button greyed with the reason in the tooltip (already so) | Button greyed, tooltip says why | Done |
| Save refused ("cannot be saved as it is") | One chat line | Reason at the point of action | Show the reasons in the editing panel (a red list under the Save button), with the part highlighted in the area |
| Placing a design where it does not fit; repeat that does not fit; import of a bad string | Chat | Red text at the cursor + `cannot_build` sound | The existing `flash()` (flying text) at the position for the failure, plus `player.play_sound{path = "utility/cannot_build"}`; keep chat for the long explanation only |
| "Saved", "Discarded", "Unlinked", "Stopped tracking" | Flying text (saved, discarded) or chat | Silence, or a short flying text; undoable where possible | Drop the chat line for what the window already shows changing; for removals offer the game's undo window instead of asking first |
| Stop tracking, save over an overlap, save a child first | A question | No question for what can be undone | Make them undoable (keep the previous state for a few minutes) and remove the question; keep the red `confirm` for delete and discard |
| The wire-up result and "nothing to wire up" | 40 to 60 words in chat | A short result, details in a tooltip | One line ("Wired 3 inputs, 2 outputs") and the explanation in the button's tooltip or a window |
| Long tips in labels (`pm-bind-hint`, `pm-allowed-*`) | Muted label under a field | Tooltip behind the info mark | Move to the `[img=info]` tooltip pattern the mod already has (`info_icon` in `gui/shared.lua`) |

A short rule to put in the code's style note: *failure at a place: flying text + sound; failure in a window: inline, under the field, with
the control disabled; state that lasts: marker or alert; success: silence unless it is the only sign; question: only when nothing can bring it
back, and then with a red confirm that says what is lost.*

## Not yet checked

How the game shows errors *in the blueprint window's parameters panel* and in its confirm dialogs, and the exact wording and colours of
its error text, need the sandbox pass described at the end of [comparison.md](comparison.md).
