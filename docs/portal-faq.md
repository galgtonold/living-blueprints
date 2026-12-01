<!-- Draft of the mod portal FAQ tab. -->

## Do I need Space Age?

No. The mod needs only the base game of Factorio 2.1. Space Age, Quality and Elevated Rails are supported when you have them.

## Can I add it to a game I already play?

Yes, at any time. Nothing you built before is linked, but pressing `Alt + B` and dragging over it makes a blueprint, and that area becomes
its first placement.

## How do I get started?

Press `Alt + B` (or the button in the shortcut bar) and drag over something you have built. It opens in the editor: name it and press
**Save changes**. Then open the window with `Ctrl + Shift + B`, take the blueprint from the list and place it. Change it in the editor, and
every placement follows.

## What is the difference to the game's own blueprints?

A plain blueprint is a stamp: once placed, each copy is on its own. The mod's blueprints stay linked to every placement. With the setting
"Link every plain blueprint I place" (on by default), placing a plain blueprint or a blueprint from a book makes it one of the mod's
blueprints, linked from then on. Copy and paste never does.

## Do my placements change on their own when I edit a blueprint?

Only when you press **Save changes** in the editor. New parts then arrive as ghosts for your robots (or you) to build; nothing is taken from
your inventory, and a replaced part waits until the old one is removed. A part you changed by hand in a placement is not overwritten: it
becomes a conflict, and you choose in the Placements tab.

## How do I delete a blueprint, or stop a placement following it?

The X on a placement's box on the map (or in the Placements tab) stops tracking it; its buildings stay. A blueprint is deleted with the red
trash button in its editor panel, once no placement and no other blueprint uses it. Both can be undone with `Ctrl + Z` and redone with `Ctrl + Y`.

## Are drills and beacons counted in the production numbers?

In the editor, yes: the numbers at belt ends and each machine's status come from the layout itself, drills and beacons included. The
Production tab's totals over all placements are worked out from recipes and modules, and leave drills and beacons out.

## Does it cost UPS?

Placements cost nothing while they are in order; those with conflicts are checked every 30 seconds. The production numbers are worked out
only for a blueprint open in the editor, spread over many ticks (the map setting "work per tick", 1500 by default, about 3 ms on a fast
computer). Setting "largest blueprint, in belts" to 0 turns them off.

## Does it work in multiplayer?

Yes. Your blueprints are private until you share them (the green button), or until you place one. Shared blueprints can be edited by
several players at once, and you can follow another player in the editor.


## Which mods were tested?

Checked entity by entity: each one placed, made into a blueprint, its production worked out, opened and saved in the editor, and placed again.

- **Space Exploration** with AAI Industry, AAI Containers, AAI Signal Transmission, Shield Projector, Equipment Gantry and Robot Attrition.
  Space and spaceship blueprints open in the editor on their own floor.
- **Pyanodon** (its blueprints were also used to check the production numbers against the game).
- **Krastorio 2**, **Bob's** and **Angel's**.
- **Factorissimo 3**, **AAI Loaders**, **Miniloader Redux**, **Cargo Ships**, **Cargo Bays and Unloaders**.
- The Space Age planets **Maraxsis**, **Cerys** and **Moshine**.

Run alongside without trouble: Bottleneck Lite, Rate Calculator, Helmod, FNEI, Task List, Milestones, AutoDeconstruct, Far Reach and
Logistic Request Helper.

## The editor says a loop jams. Why?

A loop topped up faster than it loses its items (a catalyst loop with an unlimited maker) fills up and stops in the game too. The editor
shows it so you can fix it before you build it.

## What does /lb-before-removal do?

It takes the editor's surface and everything else the mod made for itself out of the save. Your buildings stay as they are.
