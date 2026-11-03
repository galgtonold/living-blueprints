# How Factorio's own windows are built

What can and cannot be known. The game's own windows (inventory, entity windows, production, blueprint...) are drawn by the
engine, not by Lua, so there is no widget tree to read for them. What the game does expose, and what this folder collects:

| Source | What it gives | Where |
|---|---|---|
| `data/core/prototypes/style.lua` | every named GUI style: its type, parent and properties (585 styles) | [factorio-styles.md](factorio-styles.md), [factorio-styles.json](factorio-styles.json) (`python tools/ui/extract_styles.py`) |
| Windows the game builds from Lua (`base/script/pvp/pvp.lua`, `base/script/sandbox/sandbox-gui.lua`, `core/lualib/mod-gui.lua`, `crash-site.lua`) | the nesting and the styles Wube itself uses when it builds a window with the mod API | quoted below |
| Pictures taken by the game itself | how each window looks, in the real client | [shots/vanilla/](shots/vanilla/) (`python tools/ui/shot_vanilla.py`) |

Not reachable from a script, so not captured here: the pause menu, options, mod settings, save and load, new game, confirmation
questions, the pop-up that picks a signal or item, and the blueprint window's parameters panel. They need real mouse input
(see the end of [comparison.md](comparison.md)).

## The game's own inspector

Ctrl+F5 ("Toggle GUI debug") draws a red rectangle around every element of every window, so the nesting and the sizes can be read off a
picture ([plain](shots/vanilla-debug/blueprint-plain.jpg), [with the inspector](shots/vanilla-debug/blueprint-gui-debug.jpg), the blueprint
window). Ctrl+F6 is "Toggle GUI style view". These are engine inputs with no Lua call behind them, but a key posted to the test client's
own window switches them on without touching the desktop's keyboard (`python tools/ui/probe_debug.py`). The rectangles come out; the names and
styles that the inspector shows on hover did not appear when the mouse was moved the same way (a posted mouse move is not enough for the
game's tooltip), so names still come from the style catalog and from matching sizes.

### What the inspector shows on hover (read in the sandbox)

With Ctrl+F5 and Ctrl+F6 both on, resting the pointer on an element shows a panel with its **engine class** (`agui::Label`, `agui::TextField`,
`agui::HorizontalFlow`, `DragPaneWidget<agui::VerticalFlow,0,1>`...), its position and size (`relative`, `size`, `content_size`, `clip_size`,
squash sizes), its **children with their classes and sizes**, and a second panel with the **style name, the properties the style sets and the chain it
derives from**. That is the widget tree and the style of each element, one hover at a time. It needs a real pointer, so it was done with the
mouse in the Windows Sandbox (`python tools/ui/sandbox_hover.py NAME X Y ...`); a pointer posted to a window or moved on a desktop of its own is
not enough. It shows for every kind of element, buttons, drop-downs, slots and check boxes included. (An earlier version of this note said it did not: the pictures were
cropped to the right of the pointer, and near the right edge of the screen the panel opens to the *left* of it, so it was cut off. The tool now crops both ways.
Taking the blueprint out of the hand, so the pointer carries nothing, was done at the same time; whether a held item also suppresses the panel was not tested on its own.)
Buttons and slots show the long chain of a style, so the picture needs to be tall.

What the parametrisation window's controls are, from their hovers ([checkbox](shots/vanilla-debug/hover-checkbox.jpg), [drop-down](shots/vanilla-debug/hover-dropdown.jpg),
[slot](shots/vanilla-debug/hover-valueslot.jpg), [confirm](shots/vanilla-debug/hover-confirm.jpg)):

| Control | Class and size | Style (derived from) |
|---|---|---|
| "Parameter" check box | `agui::CheckBox`, 85 x 20 | `checkbox` (text padding 8, click sound, disabled font colour 0.5) |
| "Independent" drop-down | `agui::DropDown`, 145 x 28 | `train_schedule_circuit_condition_comparator_dropdown` (height 28, paddings 4 / 0) < `circuit_condition_comparator_dropdown` < `dropdown` (min width 116, min height 28) |
| Value slot | `ChooseButton<IDWithQuality<ID>>`, 28 x 28 | `train_schedule_item_select_button` (28 x 28, padding -3) < `dark_rounded_button` < `button` |
| Confirm check mark | a button | derived from `green_button` (green confirm sound) |

The window **reuses the train schedule's and the circuit condition's styles** for its slot and drop-down. The game has one set of row widgets (a 28 px slot, a 28 px
drop-down) that every condition-like window shares, which is the set a mod should reuse for its own condition rows.

Read this way, the **Blueprint parametrisation** window ([plain](shots/vanilla/blueprint-parametrisation.jpg),
[inspector](shots/vanilla/blueprint-parametrisation-inspector.jpg), hovers in [shots/vanilla-debug](shots/vanilla-debug/)):

```
frame (a second window, opened over the blueprint window, which stays)
├─ title row: label "Blueprint parametrisation"   style frame_title (heading-1, gold, bottom padding 3, top margin -3), drag space, close X
├─ label "Parameters are evaluated top to bottom. (i)"   style subheader_label (left padding 8), a dark strip, with an info mark
├─ DragPaneWidget<VerticalFlow>   style padded_vertical_flow (padding 4, vertical spacing 4)     ← the list of parameter rows, 799 x 164
│  ├─ row  HorizontalFlow  style blueprint_parameter_frame ← player_input_horizontal_flow (min height 28, centred, spacing 8)
│  │   └─ Table (one row, 775 x 36): "Name:" label, TextField (style textbox, 200 x 28), "Value:" label, slot,
│  │       check box "Parameter", drop-down "Independent", a drag handle at the right end of the row
│  ├─ a full-width row that holds a **warning** ("Impossible to create selection button for the combination of usages.")  ← inline, between the rows it concerns
│  └─ row for a number: Name, Value (a number field), "Parameter", "Variable: (i) [count]", check box "Formula: (i)" + field, drag handle
└─ a footer strip with one green check-mark button at the right (confirm; no cancel: the X closes)
```

What it shows about habits: rows are one line of labelled controls ("Label: control"); a row's problem is written as a line **between rows**, in the list;
the window is a pop-up over its parent, applied with a check mark; every term with a concept behind it has a blue info mark ("i") with the explanation
in its tooltip; and there is no per-row "Edit" page.

## Anatomy of a window

All of it is the same recipe. The numbers are from the style file (generic `padding` replaces the sides inherited from the parent).

```
frame  (style "frame": padding top 4, others 8; direction vertical; auto_center = true or a saved location)
├─ flow, horizontal  (style "frame_header_flow": spacing 8, bottom padding 4)           ← the title row
│  ├─ label          style "frame_title"  (font heading-1, colour 255,230,192)       drag_target = frame
│  ├─ empty-widget   style "draggable_space_header"  (stretches, height 24)          drag_target = frame
│  ├─ sprite-button  style "frame_action_button"  (24 x 24; search, pin, ...)
│  └─ sprite-button  style "frame_action_button"  sprite "utility/close"
├─ frame  style "inside_shallow_frame_with_padding"  (padding 12, stretches horizontally)   ← the content
│  └─ flow/table/...  the window's own widgets
├─ frame  style "subfooter_frame"  (optional: height 36, a strip below the content)
└─ flow, horizontal  style "dialog_buttons_horizontal_flow"  (top padding 8, spacing 8)   ← the footer
   ├─ button  style "back_button"      (dialog button, 32 high, min 112 wide, arrow on the left)
   ├─ empty-widget style "draggable_space"  (stretches; drag_target = frame)
   └─ button  style "confirm_button"   (green; "red_confirm_button" for what destroys something)
```

Wube's own Lua version of the title row is in `pvp.lua` (the team picker, line ~1525): a plain `flow` with spacing 8, the title label
with `drag_target`, a stretching `draggable_space_header` with height 24, and a `frame_action_button` with `utility/close`.
The footer is the same `dialog_buttons_horizontal_flow` with a `draggable_space` between the buttons. `sandbox-gui.lua` is the simplest
window: `screen.add{type="frame", caption=...}` with one `inside_shallow_frame_with_padding` inside it, a vertical flow in the
`two_module_spacing_vertical_flow` style (spacing 8), a `bold_label`, and a `player_input_horizontal_flow` (spacing 8) of buttons. It also
sets `player.opened = window` (so Escape and the controller close it) and listens to `on_gui_closed`.

### Content frames: which one for what

| Style | Looks | Used for |
|---|---|---|
| `inside_shallow_frame_with_padding` | lighter panel, padding 12 | a dialog's content (forms, text) |
| `inside_shallow_frame` | lighter panel, no padding | a panel that holds a `subheader_frame` and a scroll list |
| `inside_deep_frame` | dark recessed panel, no padding | tabbed content (production, trains), lists |
| `deep_frame_in_shallow_frame` | dark recessed panel inside a light one | a preview, a slot grid |
| `slot_button_deep_frame` | recessed frame for slot grids | a row or grid of `slot_button`s |
| `subheader_frame` | strip, height 36, content vertically centred | name + tool buttons above a list (item windows) |
| `entity_frame` / `inventory_frame` | the two halves of an entity window | entity windows: left the character's inventory, right the entity |
| `bordered_frame`, `bordered_table` | lines between rows | lists of equal rows |

### Widgets and their usual style

| Widget | Style(s) | Size and spacing |
|---|---|---|
| Action in a title row | `frame_action_button` | 24 x 24 |
| Icon button in a row or strip | `tool_button` (`tool_button_green` / `_red` / `_blue` for the state) | 28 x 28, padding 2 |
| Text button | `button` | min 108 x 28; dialog buttons min 112, height 32 |
| Slot | `slot_button` in `slot_button_deep_frame`, `filter_slot_table` for a grid | 40 x 40, no spacing |
| Heading in a window | `caption_label` (bold, gold) / `subheader_caption_label` (heading-2, gold) | |
| Secondary text | `grey_label` (0.5 grey) | |
| States | `green_label`, `orange_label`, `red_label`, `info_label` | |
| Tabs | `tabbed_pane` + `tab`, inside an `inside_deep_frame` | tab min 84 wide |
| Flows | `horizontal_flow` / `vertical_flow` (spacing 4), `frame_header_flow` / `player_input_horizontal_flow` (8), `two_module_spacing_vertical_flow` (8), `packed_horizontal_flow` (0) | |
| Table | `table` (spacing 4), `bordered_table` | |

The spacing scale in the style file is 0, 2, 4, 8, 12 and 16 (paddings: 0, 2, 4, 8, 12, with a few single-pixel fixes for graphics).

### Extending a game window from a mod

Mod panels that belong to a game window use `player.gui.relative` with an `anchor` (a `relative_gui_type`, a position, optional entity
names), as this mod does for the infinity chest. Mod buttons that belong in the top left go through `core/lualib/mod-gui.lua`
(`slot_window_frame` > `mod_gui_inside_deep_frame` > `mod_gui_button`, 40 x 40).

## The windows closest to what the mod does

Filled with sensible content (`python tools/ui/shot_circuits_trains.py`), each plain and with the inspector. They matter because they are the
game's own answer to the same problems as ours: conditions, ordered lists of things with settings, and panels that extend a window.

| Window | Pictures | What to take from it |
|---|---|---|
| Circuit condition (inserter) | [plain](shots/vanilla/circuit-condition-inserter.jpg), [inspector](shots/vanilla/circuit-condition-inserter-inspector.jpg) | A **panel anchored to the right of the entity window** ("Circuit connection"), made of titled sections ("Input", "Output"), each with a header strip (title at the left; wire toggles R / G at the right). A condition is one row: a checkbox ("Enable if"), then **signal slot, a narrow comparator drop-down, a value or a second signal slot**. Further options are plain checkboxes under it ("Set filters", "Set hand size"), with their own signal slot when needed. Greyed rows stay visible while off |
| Circuit condition (lamp) | [plain](shots/vanilla/circuit-condition-lamp.jpg) | The same panel, with the condition comparing two signals; the status line says "Disabled by control behavior" in the entity window: the *reason* for a state is named where the state is shown |
| Decider and arithmetic combinator | [decider](shots/vanilla/decider-filled.jpg), [inspector](shots/vanilla/decider-filled-inspector.jpg), [arithmetic](shots/vanilla/arithmetic-filled.jpg) | Two columns, Conditions and Outputs. Several conditions are stacked rows; the joiner between rows is a small **AND / OR toggle button**, not a drop-down. "+ Add condition" and "+ Add output" are flat full-width buttons under the rows. Input and output signals listed below in slot grids |
| Constant combinator | [filled](shots/vanilla/constant-combinator-filled.jpg) | A list of **sections**: each a row with an enable checkbox, a name field with a pen, a red delete tool button, then a slot row; "Add section" is a flat full-width button under the list |
| Train schedule | [schedule](shots/vanilla/train-schedule.jpg), [inspector](shots/vanilla/train-schedule-inspector.jpg) | A list of **stations**, each a block: an enable checkbox, the name, then its **wait conditions as rows** with the same AND / OR joiner button and a "+ Add wait condition" flat button *inside the block*; below the list "+ Add station" and "+ Add interrupt" as full-width flat buttons. Tabs ("Schedule", "Fuel") over the list |
| Train overview | [list](shots/vanilla/trains-list.jpg) | Tabs (Trains / Stations / Groups); a list at the left, a card for the selected item (a small map picture and its status) at the right |

## The windows, as the game shows them

Half-size pictures from the real client (`shots/vanilla/<name>.jpg`; full size in `.itest/ui/raw`, not kept). What is visible in each:

| Window | Picture | Structure to take from it |
|---|---|---|
| Blueprint (item with content) | [blueprint](shots/vanilla/blueprint.jpg) | Title; a subheader with the name and pen at the left, tool buttons at the right; left column: Icon (4 slots), Description, Snap to grid (checkbox + fields), Components; right: a deep preview frame; green confirm button at the bottom right |
| Blueprint book | [blueprint-book](shots/vanilla/blueprint-book.jpg) | Entity-window layout: the character's inventory at the left, the item's panel at the right |
| Blueprint library | [blueprint-library](shots/vanilla/blueprint-library.jpg) | Two columns: inventory (left), tabs "My blueprints" / "Game blueprints" over a slot grid with record buttons (right) |
| Deconstruction / upgrade planner | [deconstruction-planner](shots/vanilla/deconstruction-planner.jpg), [upgrade-planner](shots/vanilla/upgrade-planner.jpg) | Same two columns; the right side has a subheader (name, pen, copy / export / red delete), then tabs and a slot grid |
| Entity windows | [assembling-machine](shots/vanilla/assembling-machine.jpg), [chest](shots/vanilla/chest.jpg), [inserter](shots/vanilla/inserter.jpg), [furnace](shots/vanilla/furnace.jpg), [boiler](shots/vanilla/boiler.jpg), [lab](shots/vanilla/lab.jpg), [roboport](shots/vanilla/roboport.jpg), [gun-turret](shots/vanilla/gun-turret.jpg), [mining-drill](shots/vanilla/mining-drill.jpg), [train-stop](shots/vanilla/train-stop.jpg), [pump](shots/vanilla/pump.jpg), [radar](shots/vanilla/radar.jpg), [storage-tank](shots/vanilla/storage-tank.jpg), [belt](shots/vanilla/belt.jpg), [lamp](shots/vanilla/lamp.jpg) | Title row with search / pin / close; a status line (coloured dot + text); an entity preview in a deep frame; the entity's own controls below; most also show the character's inventory at the left |
| Combinators | [constant](shots/vanilla/constant-combinator.jpg), [arithmetic](shots/vanilla/arithmetic-combinator.jpg), [decider](shots/vanilla/decider-combinator.jpg) | One narrow column; sections separated by subheaders; "Add description" at the foot |
| Production | [production](shots/vanilla/production.jpg) | Tabbed window; time-range buttons across the top; two panels (production / consumption) each with a subheader, a graph and a list |
| Trains | [trains](shots/vanilla/trains.jpg) | Tabbed window with a list at the left and the selected item at the right |
| Technology | [technology](shots/vanilla/technology.jpg) | Full-screen: research queue and list at the left, the tree at the right |
| Character | [character](shots/vanilla/character.jpg) | Three columns: inventory, logistics, crafting |
| Bonuses, achievements | [bonus](shots/vanilla/bonus.jpg), [achievements](shots/vanilla/achievements.jpg) | Card grid; list of rows with an icon and two text lines |
| Permissions, player management | [permissions](shots/vanilla/permissions.jpg), [player-management](shots/vanilla/player-management.jpg) | Tool buttons in a header strip over lists / a table |

Without a window in this build: the splitter and the tutorials button (nothing opens).
