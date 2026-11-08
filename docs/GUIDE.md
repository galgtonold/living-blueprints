# Linked Blueprints: guide

## The idea
A **design** is a blueprint that stays linked to the places where it was built (**placements**). Fix a design once and
every placement follows; where you changed a placement by hand, the difference is flagged as a **conflict** and you decide.

## Making a design
- **From the map:** take the selection tool (the button in the window's Designs tab), drag over buildings. The design
  opens in the editor straight away as "Design N"; rename it with the pen.
- **From scratch:** the "+" in the Designs tab starts an empty design.
- **By placing a blueprint:** a blueprint that is not a design becomes one when you place it (setting
  "Make a design of every blueprint I place"). Copy and paste of loose buildings never does.

## The editing area
Open a design with its pencil (window, map box or panel). You stand on a checkered floor with the design's own parts;
the orange box is its area. Everything is researched there and items are free.

- **Items:** press E, click the slot and choose an item (the game's own chooser): it is in your hand as a ghost. Placing a module or item ghost
  on a machine or chest inserts the real thing; a right click on a module takes it out.
- **Sub-designs:** place another design's blueprint to put it inside this one (shown as a plan with a box and a name),
  or select parts with the tool to turn them into a new sub-design. A sub-design's X unlinks it (its buildings become
  this design's own). Its pencil edits it: unsaved changes can be saved first, and finishing returns to the parent
  (the panel shows the trail above the name).
- **Test parts** (top bar): infinity chest (pick items in the panel next to its window; "Takes in" makes it a sink),
  infinity pipe, electric and heat interfaces, and **Input** and **Output** for a belt. Both are the same
  blue belt tile, the supply: point at it and press the key that opens an object's window (F) to choose the item for
  each lane (up to three that take turns). A lane with nothing chosen takes away what comes in, so the tile at a belt's
  end is a drain. The infinity pipe has such a window too: choose a fluid, or none to drain all fluid. Both turn with
  R. They stay with the design and are not part of it when it is placed. **Wire up** places them: a supply behind each
  belt machines take from, a drain beyond each belt they put onto, and infinity pipes at open ends of pipe lines.
- **Item picker:** E opens it and E closes it again; it lists the items like the game's own chooser. A quick bar
  slot with an item nobody has also puts it in your hand as a ghost.
- **Repeat:** the plus next to a sub-design in the panel repeats it: how many in all, which way, how much room.
- **Wire up** (top bar): places an input where machines take from a belt nothing feeds (set to what they need),
  an output where machines fill a belt, and infinity pipes on open fluid connections.
- **Panel:** name, icons, description, snap to grid (as in the blueprint dialog), components, and **Rates**.

### Rates
What the design takes in and puts out, from every machine's recipe, speed and modules (what one machine makes and
another uses cancels out). Choose /s, /min or /h. "Power at most" is the electric draw of all parts with their modules.
Machines with no recipe set, drills and beacons are not counted.

## Production and dependencies
The **Production** tab adds up every placement: what all machines make and use together per second, minute or hour,
the balance (shortfalls first), machines, the most power, and placements with conflicts. The book button of a design
shows what it contains, what contains it, which designs make what it needs and which use what it makes.

## Managing designs
The Designs tab searches by name or group, sorts (name, most placed, biggest) and groups designs (set in the rename
dialog); the copy button makes a copy. Export shows a blueprint string and puts a book in your hand to drop in the
blueprint library ("My blueprints" is kept by the game between saves and over Steam; a script cannot add to it).
Import makes a design of every blueprint in a string, in a book, or in the item in your hand ("Import what is in my
hand": a book taken from your blueprint library, say), with its snapping, tiles, circuit wires, parameters and the
designs inside it. Every design has a uuid that an export carries, so importing again is safe: a design that is here
already (same uuid) with the same content is left alone ("up to date"); one with other content is a conflict, and the
window asks for each of them what to do: **Replace** (the design here becomes the one that comes in, and what is placed
from it is brought up to date), **Keep both** (the one that comes in is a design of its own) or **Leave out**. Nothing is
changed until all conflicts are decided. Names, icons and folders are not compared (a blueprint always has icons). Replace keeps the parts' ids where a part is the same, so what is placed from the design is changed in place, not taken down and built again. A design the mod keeps in your hand or library as a blueprint is that design: importing it does nothing.

## Several players
In a game with more than one player a design is **private** to the player who made it until they share it with the button
next to the copy button in the editing panel (a green button: shared). Sharing a design shares the designs inside it,
too. A placement belongs to everyone, so placing a design (or making one from the world) shares it, and a placed design
cannot be made private again; neither can a design a shared design is made of. Anyone can edit a shared design, and
several players can edit it **together**: a player who opens a design that someone else has open joins its working copy, in the same
editing area, and the panel names who else is in it. What one builds is there for the others at once, and so are changes to the name,
description and icons. Everyone moves freely: each player has their own trail of designs, and opening a sub-design takes only that player
there. **Close** ends your editing of the design and goes back up. Any way out of a design with unsaved changes asks first (what the
changes are about is said): Save and go, or go without saving; with others in the design the changes then stay in the working copy they keep
(and can save), alone they are thrown away. Back and forward buttons at the top right of the panel (and the back and forward buttons of a mouse; they can be rebound in the controls)
go along the designs you have been in, like a browser. Opening a design that is not inside the open one starts a line of editing of its own,
it is not added to the trail. In an edit with others, a frame in each player's colour with their name shows where the others are looking.
**Save** stores the design as it stands, with everything everyone built, and takes the saver up; the others go on with a working copy
that is the saved design now. A design that is saved updates at once where it is shown inside a design someone else is editing. The
✕ at the top right of the panel closes the editor and all the designs on the way. A name in the line of players in the panel can be clicked to **follow** that
player: you go wherever they go (into sub-designs, back up, out of the editor) until you click the name again or go somewhere yourself.
What a player had undone or could still undo (Ctrl+Z) in the working copy does not carry over when another player's save builds it again. A player who leaves the game just leaves the edit. What a player imports is theirs and private. Private designs are not in the other
players' lists, exports, or blueprint library; the library everyone shares ("game blueprints") holds shared designs only.
With one player nothing is hidden.

What a design carries: recipes, modules, filters, stack sizes, splitter priorities, requests, circuit conditions and
wires, train stop names, fuel. Trains (locomotives and wagons with fuel and schedule) come with the design's blueprint, the editing area and string export, but a placement never compares or rebuilds them, so a moving train is never a conflict. The contents of chests, turrets and roboports are not part of a design.

## Parameters
A design can let each placement **choose** some of what it is made of: a recipe, an item or fluid, a quality, a belt
tier (any building swapped for another of its kind), a number, an option that switches parts on or off, one of several
choices, or which design to place. Vanilla blueprint parameters do part of this once, when a blueprint is placed. Here the values
stay on the placement, so they can be changed later, and the placement follows at once, like any other change to a design:
parts are replaced, added or ordered removed, and what you changed by hand where the change goes is a conflict.

**Making them** (the editing panel: the Parameters button next to the name opens the parameters window; add a parameter with the button of its kind):
- Add a parameter of a type and give it a short name. Numbers have limits, whole numbers, and an optional **formula**
  worked out from the other parameters by name (`count * 2`, `if(fast, 4, 2)`; + - * / % ^, comparisons, and, or,
  not, min, max, floor, ceil, round, abs, sqrt).
- **Bind parts:** the button gives you the binding tool. Draw a box over parts: a recipe parameter binds the machines
  in it, an item or fluid parameter the filters and requests that name its value, a belt tier the belts, a yes/no or
  choice parameter makes the parts exist only when it says so. Hold Shift while dragging to let go of parts. Bound
  parts carry a small label. The default of a parameter is what the bound parts hold; the design always opens showing
  everything in it, whatever the options say.
- **Designs inside this one** (in the same window): a sub-design can be there only under a condition, a loop of copies
  can take its **count** from a number parameter (more copies than were laid out go on along the same step), a
  sub-design can be **which design** a parameter names, and each parameter of the sub-design can take its value from one
  of this design's parameters, so choices pass down through any depth.

**Choosing values:** when a design with parameters is placed, a window asks for the values (setting "Ask for the
parameters..."). Afterwards the button next to the pencil on the map and in the placement list opens it again. Changes
are applied as you make them; "Apply to all placements" gives every other placement of the design the values you chose here, "Back to defaults" undoes them.
Blueprint strings of a design carry its parameters; the Production tab and Rates use each placement's own values.

Good to know: parts that exist only under a condition are all shown in the editing area, so two alternatives cannot lie
on the same tiles (make them designs and choose with a design parameter instead). A part bound to a parameter keeps its
binding as long as it stays that part: swapping it for another building by hand drops the binding (change a building
parameter's value instead). A copy of a placement made by blueprint comes back with the design's defaults. Vanilla's own
parameter placeholders in imported blueprints are not converted.

## Placements and conflicts
- The map shows a box and name for every placement (green: in order, amber: conflicts or waiting). The pencil edits
  its design, the X stops tracking it (the buildings stay). Buttons give way to anything else under the cursor.
- Saving a sub-design asks first if it would put parts on top of the parts of a design that contains it.
- A changed design reaches placements automatically: new parts are ghosts, settings and turns apply in place, replaced
  parts wait for the old one to be removed.
- A part you changed yourself is a conflict. In the Placements tab: use the design's version or keep yours, for one part,
  for all, or side by side in **Merge**. Where the ground is missing (water), the design's landfill is laid as foundation.
- Placements with conflicts are checked again every few seconds, and a build, removal, turn or pasted setting checks
  the placements around it.

## Settings
- Make a design of every blueprint I place (per player).
- Ask before I stop tracking a placement (per player).
- Ask for the parameters when a design that has them is placed (per player).

## Help in the game
With the Informatron mod installed (optional), press I: the guide is there as "Linked Blueprints".
