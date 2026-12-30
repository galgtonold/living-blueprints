# Living Blueprints: guide

## The idea
A **Living Blueprint** is a blueprint that stays linked to the places where it was built (**placements**). Fix a blueprint once and
every placement follows; where you changed a placement by hand, the difference is flagged as a **conflict** and you decide.

## Getting started
1. Press `Ctrl + Alt + B` (or the button in the shortcut bar) and drag over something you have built. It opens in the editor: name it and
   press **Save changes**. The area you took it from is its first placement.
2. Open the window with `Ctrl + Shift + B`, take the blueprint from the list and place it.
3. From now on, change it in the editor and every placement follows.

The mod's window opens with `Ctrl + Shift + B` or the button at the top left of the screen. It works in the base game; Space Age,
Quality and Elevated Rails are optional.

## Words used

- **Blueprint:** one of the mod's blueprints, kept in its own library. The game's own blueprints are called **plain blueprints**.
- **Placement:** a place on the map where a blueprint was built. It stays linked: it follows every change of its blueprint.
- **Editor:** where you change a blueprint: a checkered floor with the blueprint's parts, where items are free and everything is researched.
- **Conflict:** a part of a placement you changed by hand where the blueprint changed it too. You choose which one stays.
- **Test parts / inputs and outputs:** belts that supply or drain, infinity pipes and power, used only in the editor to work out the
  numbers. They are never placed.
- **Blueprint inside:** a blueprint placed inside another one. Change it and every blueprint that holds it follows.
- **Parameter:** a value each placement chooses for itself (a recipe, an item, a quality, a belt tier, a number). The parts that use it
  are bound to it in the editor.

## Making a blueprint
- **From the map:** press `Ctrl + Alt + B`, or take the selection tool from the shortcut bar or the window's Blueprints tab, and drag over
  buildings. The blueprint opens in the editor straight away, named after what it makes; rename it with the pen. A name you type is kept.
- **From scratch:** the "+" in the Blueprints tab starts an empty blueprint.
- **By placing a plain blueprint:** one of the game's own blueprints becomes a Living Blueprint when you place it (setting
  "Link every plain blueprint I place"). Copy and paste of loose buildings never does. The game's own **parameters** come along: what you
  chose when placing it becomes the default, and placing it again with other choices adds a placement with those values. Imported, the
  parameters that stand for no item yet start empty.

## The editor
Open a blueprint with its pencil (window, map box or panel). You stand on a checkered floor with the blueprint's own parts;
the orange box is its area. Everything is researched there and items are free.

- **Items:** press E, click the slot and choose an item (the game's own chooser): it is in your hand as a ghost. Placing a module or item ghost
  on a machine or chest inserts the real thing; a right click on a module takes it out.
- **Blueprints inside:** place another blueprint to put it inside this one (shown as a plan with a box and a name),
  or select parts with the tool to turn them into a new blueprint inside. A blueprint inside's X unlinks it (its buildings become
  this blueprint's own). Its pencil edits it: unsaved changes can be saved first, and finishing returns to the parent
  (the panel shows the trail above the name).
- **Test parts** (top bar): infinity chest (pick items in the panel next to its window; "Takes in" makes it a sink),
  infinity pipe, electric and heat interfaces, and **Input** and **Output** for a belt. Both are the same
  blue belt tile, the supply: point at it and press the key that opens an object's window (F) to choose the item for
  each lane (up to three that take turns). A lane with nothing chosen takes away what comes in, so the tile at a belt's
  end is a drain. The infinity pipe has such a window too: choose a fluid, or none to drain all fluid. Both turn with
  R. They stay with the blueprint and are not part of it when it is placed. **Add inputs and outputs** places them: a supply behind each
  belt machines take from, a drain beyond each belt they put onto, and infinity pipes at open ends of pipe lines.
- **Item picker:** E opens it and E closes it again; it lists the items like the game's own chooser. A quick bar
  slot with an item nobody has also puts it in your hand as a ghost.
- **Repeat:** the plus next to a blueprint inside in the panel repeats it: how many in all, which way, how much room.
- **Add inputs and outputs** (top bar): places an input where machines take from a belt nothing feeds (set to what they need),
  an output where machines fill a belt, and infinity pipes on open fluid connections.
- **Panel:** name, icons, description, snap to grid (as in the blueprint dialog), components, and **Production**.

### Production in the editor
What the blueprint takes in and puts out, from every machine's recipe, speed and modules (what one machine makes and
another uses cancels out). Shown per second, or per minute or hour with the buttons; what is made too slowly to read there is shown in the unit it reads in ("5.0/h"). "Peak power" is the electric draw of all parts with their modules.
Blueprints inside, mining drills (on the ore under them) and beacons (in the machines they reach) count; machines with no recipe set don't.

## Production and dependencies
The **Production** tab adds up every placement: what all machines make and use together per second, minute or hour,
the balance (shortfalls first), machines, the most power, and placements with conflicts. Drills count with the ore under each
placement, and beacons in the machines they reach. The book button of a blueprint
shows what it contains, what contains it, which blueprints make what it needs and which use what it makes.

## Managing blueprints
The Blueprints tab searches by name or folder, sorts (name, most placed, biggest) and keeps blueprints in folders (Move...
in the editor panel); the copy button makes a copy. Export shows a blueprint string and puts a book in your hand to drop in the
blueprint library ("My blueprints" is kept by the game between saves and over Steam; a script cannot add to it).
Import makes a Living Blueprint of every blueprint in a string, in a book, or in the item in your hand ("Import what's in my
hand": a book taken from your blueprint library, say), with its snapping, tiles, circuit wires, parameters and the
blueprints inside it. Every blueprint has a uuid that an export carries, so importing again is safe: a blueprint that is here
already (same uuid) with the same content is left alone ("up to date"); one with other content is a conflict, and the
window asks for each of them what to do: **Replace** (the blueprint here becomes the one that comes in, and what is placed
from it is brought up to date), **Keep both** (the one that comes in is a blueprint of its own) or **Leave out**. Nothing is
changed until all conflicts are decided. Names, icons and folders are not compared (a blueprint always has icons). Replace keeps the parts' ids where a part is the same, so what is placed from the blueprint is changed in place, not taken down and built again. A blueprint the mod keeps in your hand or library as a blueprint is that blueprint: importing it does nothing.

## Several players
In a game with more than one player a blueprint is **private** to the player who made it until they share it with the button
next to the copy button in the editor panel (a green button: shared). Sharing a blueprint shares the blueprints inside it,
too. A placement belongs to everyone, so placing a blueprint (or making one from the world) shares it, and a placed blueprint
cannot be made private again; neither can a blueprint a shared blueprint is made of. Anyone can edit a shared blueprint, and
several players can edit it **together**: a player who opens a blueprint that someone else has open joins its working copy, in the same
editor, and the panel names who else is in it. What one builds is there for the others at once, and so are changes to the name,
description and icons. Everyone moves freely: each player has their own trail of blueprints, and opening a blueprint inside takes only that player
there. **Close** ends your editing of the blueprint and goes back up. Any way out of a blueprint with unsaved changes asks first (what the
changes are about is said): Save and go, or go without saving; with others in the blueprint the changes then stay in the working copy they keep
(and can save), alone they are thrown away. Back and forward buttons at the top right of the panel (and the back and forward buttons of a mouse; they can be rebound in the controls)
go along the blueprints you have been in, like a browser. Opening a blueprint that is not inside the open one starts a line of editing of its own,
it is not added to the trail. In an edit with others, a frame in each player's colour with their name shows where the others are looking.
**Save** stores the blueprint as it stands, with everything everyone built, and takes the saver up; the others go on with a working copy
that is the saved blueprint now. A blueprint that is saved updates at once where it is shown inside a blueprint someone else is editing. The
✕ at the top right of the panel closes the editor and all the blueprints on the way. A name in the line of players in the panel can be clicked to **follow** that
player: you go wherever they go (into blueprints inside, back up, out of the editor) until you click the name again or go somewhere yourself.
What a player had undone or could still undo (Ctrl+Z) in the working copy does not carry over when another player's save builds it again. A player who leaves the game just leaves the edit. What a player imports is theirs and private. Private blueprints are not in the other
players' lists, exports, or blueprint library; the library everyone shares ("game blueprints") holds shared blueprints only.
With one player nothing is hidden.

What a blueprint carries: recipes, modules, filters, stack sizes, splitter priorities, requests, circuit conditions and
wires, train stop names, fuel. Trains (locomotives and wagons with fuel and schedule) come with a blueprint in the hand, in the editor and in a string export, but a placement never compares or rebuilds them, so a moving train is never a conflict. The contents of chests, turrets and roboports are not part of a blueprint.

## Parameters
A blueprint can let each placement **choose** some of what it is made of: a recipe, an item or fluid, a quality, a belt
tier (any building swapped for another of its kind), a number, an option that switches parts on or off, one of several
choices, or which blueprint to place. Vanilla blueprint parameters do part of this once, when a blueprint is placed. Here the values
stay on the placement, so they can be changed later, and the placement follows at once, like any other change to a blueprint:
parts are replaced, added or ordered removed, and what you changed by hand where the change goes is a conflict.

**Making them** (the editor panel: the Parameters button next to the name opens the parameters window; add a parameter with the button of its kind):
- Add a parameter of a type and give it a short name. Numbers have limits, whole numbers, and an optional **formula**
  worked out from the other parameters by name (`count * 2`, `if(fast, 4, 2)`; + - * / % ^, comparisons, and, or,
  not, min, max, floor, ceil, round, abs, sqrt, log2, sign).
- Items, fluids and recipes can be worked out by a formula too. **Depends on** offers what the game's own blueprint
  parameters do: item or fluid **ingredient of** / **product of** another parameter, the nth one
  (`item_ingredient(recipe, 2)`); a recipe can be named, or an item by the recipe that makes it. Formulas also know
  `ingredient(r, n)`, `product(r, n)`, `ingredient_amount(r, n)`, `product_amount(r, n)`, `crafting_time(r)`,
  `stack_size(item)` and `rocket_capacity(item)`, and nest: `stack_size(item_ingredient(recipe, 1))`.
  The editor shows what the blueprint builds: parts set by a parameter hold its value now, worked-out ones included, and
  the window says what each formula comes to. Changing a bound part by hand (a machine's recipe in its window, say) sets
  its parameter, and the parts that depend on it follow; a part set by a formula is put back.
- **A part's parameters:** open a part in the editor and a panel beside its window lists its settings (recipe, each
  request slot's item and amount, filters, numbers), what each holds now and the parameter that sets it; pick one to
  bind it, also for an empty request slot. On a requester or buffer chest, "Ask for the ingredients of" a recipe
  parameter gives each slot an item `item_ingredient(recipe, n)` and an amount `ingredient_amount(recipe, item) * 5`,
  both in the list to change; a slot whose ingredient the recipe lacks stays empty. A parameter's "Used by" names the
  settings it sets.
- **Bind parts:** the button gives you the binding tool. Draw a box over parts: a recipe parameter binds the machines
  in it; an item or fluid parameter the filters and requests that name its value, a belt tier the belts, a yes/no or
  choice parameter makes the parts exist only when it says so. Hold Shift while dragging to unbind parts. Bound
  parts carry a small label. The default of a parameter is what the bound parts hold; the blueprint always opens showing
  everything in it, whatever the options say.
- **Blueprints inside this one** (in the same window): a blueprint inside can be there only under a condition, a loop of copies
  can take its **count** from a number parameter (more copies than were laid out go on along the same step), a
  blueprint inside can be **which blueprint** a parameter names, and each parameter of the blueprint inside can take its value from one
  of this blueprint's parameters, so choices pass down through any depth.

**Choosing values:** when a blueprint with parameters is placed, a window asks for the values (setting "Ask for the
parameters..."). Afterwards the button next to the pencil on the map and in the placement list opens it again. Changes
are applied as you make them; "Apply to all placements" gives every other placement of the blueprint the values you chose here, "Back to defaults" undoes them.
Blueprint strings of a blueprint carry its parameters; the Production tab and the editor panel use each placement's own values.

Good to know: parts that exist only under a condition are all shown in the editor, so two alternatives cannot lie
on the same tiles (make them blueprints and choose with a blueprint parameter instead). A part bound to a parameter keeps its
binding as long as it stays that part: swapping it for another building by hand drops the binding (change a building
parameter's value instead). A copy of a placement made by blueprint comes back with the blueprint's defaults. Vanilla's own
parameter placeholders in imported blueprints are not converted.

## Placements and conflicts
- The map shows a box and name for every placement (green: in order, amber: conflicts or waiting). The pencil edits
  its blueprint, the X stops tracking it (the buildings stay). Buttons give way to anything else under the cursor.
- Saving a blueprint inside asks first if it would put parts on top of the parts of a blueprint that contains it.
- A changed blueprint reaches placements automatically: new parts are ghosts, settings and turns apply in place, replaced
  parts wait for the old one to be removed.
- A part you changed yourself is a conflict. In the Placements tab: use the blueprint's version or keep yours, for one part,
  for all, or side by side in **Merge**. Where the ground is missing (water), the blueprint's landfill is laid as foundation.
- Placements with conflicts are checked again every 30 seconds, and a build, removal, turn or pasted setting checks
  the placements around it.

## Settings
Per player:
- Link every plain blueprint I place (on by default).
- Ask for parameter values when placing a blueprint that has parameters (on).
- Ask before I stop tracking a placement (off).
- Chart the map around me while I hold a blueprint (on).

For the whole game:
- Production numbers: largest blueprint, in belts (20000; 0 turns production numbers off).
- Production numbers: work per tick (1500, about 3 ms on a fast computer).
- Labs: seconds of a research unit (30).

## Help in the game
The **?** in the title bar of each window opens its help: a window with every page of the guide, with pictures and live scenes.
