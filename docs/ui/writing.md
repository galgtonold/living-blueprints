# How the mod talks to the player

The words themselves are in [glossary.md](glossary.md). This page is about the voice and about where a message goes.

## Voice

- **Plain English, short sentences.** Say what happens, then what to do. One idea per sentence; a tooltip is one to three sentences.
- **Second person, active:** "Place a blueprint to put it inside this one", not "A blueprint can be placed to be put inside".
- **Everyday words.** "Can't be undone", not "cannot be got back". "Take it in your hand", not "get its blueprint into the cursor".
- **No parentheses for asides** in tooltips and messages. If the aside matters, make it a sentence; if not, leave it out. Help pages may use them
  sparingly.
- **Numbers as numbers** ("3 inputs"), units as the game writes them ("/s", "/min", "/h", "MW").
- **Name the control** the way the player sees it: the button's caption in its own case, a key as `__CONTROL__name__`.
- **Captions:** buttons and titles in sentence case ("Add inputs and outputs", "Save changes"); a button says what it does, a verb first.
- **Tooltips:** first line bold with the name (and its key, grey); then what it does; then, if needed, one line on when to use it.
- **Refusals** say why and what helps, in one sentence: "Someone else is editing this blueprint." / "Empty your hand first."
- **No internal words:** element, instance, definition, link id, lab, master, design.

## Where a message goes

| Kind | Channel | Example |
|---|---|---|
| Something was refused, at the player's action | **Flying text** at the player, red, with the game's "cannot build" sound | "Empty your hand first." |
| Something was done that the player can see happen | **Flying text** at the cursor (or at the spot), white, a few words | "Blueprint saved", "Copy made", "Unlinked" |
| A result with numbers worth reading again, or a warning that must not be missed | **Chat**, with the "[Living Blueprints]" prefix, one or two sentences; orange for a warning, red for a failure | "Imported: 3 new, 1 replaced, 2 up to date." |
| Something that happened without the player acting (another player saved, shared, a placement went into conflict) | **Chat** (and an **alert** for conflicts) | "Anna saved the blueprint. The edit is over." |
| A choice that changes the world or throws work away | **Question dialog** | "Discard your changes?" |
| A choice that can be taken back | **Undo bar**, no question first | "Blueprint deleted. Undo" |
| What belongs to a window (a field that is wrong, the status of a job) | **In the window**, next to what it is about | "A blueprint with this name already exists." |
| Something new to the player, the first time it happens | **A short window, once**, with a way to turn it off | the first plain blueprint that is linked |

Chat stays for what the player may want to read again: a chat full of "Saved." pushes out what matters.

## The game's own words

Where a text names the game's interface ("Mod settings", "Per player", "Blueprint library") or one of its things (an infinity chest, a cargo
landing pad), it uses the game's words, as its English locale (`data/*/locale/en/*.cfg` in the Factorio install) has them. A button of ours is
quoted by its caption. `python tools/tests/game_terms_test.py` checks both (and `run_all.py` runs it with `glossary_test.py` after the game suites).
