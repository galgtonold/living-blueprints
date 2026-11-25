# Living Blueprints

**Blueprints that stay linked to every copy you place, and tell you what they produce before you build them.**

You fix a smelting column, a circuit block or a rocket-part line once, and every copy of it in your base follows. Before you build a
copy, you already know what it makes, what it needs, and whether it runs at full speed.

A mod for Factorio 2.1, with Space Age and Quality supported.

![The Production tab adding up every placement of the base](docs/images/production.png)

## Why

In the base game a blueprint is a stamp: once it is placed, the copies are on their own. Improve the design, and you walk the base fixing every
copy by hand. You also only find out how much a design really makes once it runs, starved or backed up.

Living Blueprints makes the blueprint the one place where a design lives:

- **Change it once, and every placement follows.** New parts arrive as ghosts, settings change in place, and replaced buildings are upgraded.
  If you changed a copy by hand, you decide whether to keep your change or take the blueprint's.
- **See its production before you build.** The editor calculates what a blueprint makes and uses per second, minute or hour: belt by belt,
  machine by machine, with what holds each machine back.
- **See your whole factory.** The Production tab adds up every placement: what is made and used, the balance with the biggest shortfall
  first, machines and power, for one planet or platform or all of them.

![A blueprint in the editor, with the production numbers at its belt ends](docs/images/editor.png)

## What you can do

**Linked placements**
- Make a blueprint from buildings you have, from scratch, or by placing one of the game's own blueprints: it becomes linked.
- Every placement shows a box on the map, green when it is up to date and amber when something needs your attention.
- Conflicts are listed with the part and the reason, with a side-by-side view; keep yours or take the blueprint's, for one part or all.

**The editor**
- Build and try out a blueprint on its own floor, with everything researched and items free.
- Test parts feed and drain it: belt inputs and outputs, infinity chests and pipes, power and heat. **Add inputs and outputs** places them
  where the blueprint is open to the outside.
- Production numbers at every belt end, a machine status that shows what holds each machine back, and a panel with what the blueprint
  takes and makes, and its peak power.

**Blueprints inside blueprints**
- Put a blueprint inside another one: a module fixed in one place, used everywhere. Repeat it in a row or a grid.
- A change reaches every blueprint that contains it, at any depth.

**Parameters**
- Let each placement choose: a recipe, an item or fluid, a quality, a belt tier, a number, an option that switches parts on or off, or which
  blueprint to place inside. Numbers can be formulas of other parameters.
- Values stay on the placement: change them later and the placement follows.

**Your library**
- Folders, search, sorting, icons and descriptions, and a dependency view: what makes what a blueprint needs, and what uses what it makes.
- Export and import as blueprint strings or books. Importing again is safe: what is already here is recognised, and you decide about versions
  that differ.
- Copies you hold or keep in your blueprint library stay up to date with the blueprint.

**Multiplayer**
- Blueprints are private until shared. Shared ones can be edited together, live, with each player free to move between blueprints.

**Space**
- Space platform blueprints: the editor takes the platform's conditions, asteroid collectors get the chunks their filters ask for, and the hub
  sits where the game puts it.

## Getting started

1. Open the window with its button in the shortcut bar, or **Ctrl+Shift+B**.
2. Take the selection tool from the **Blueprints** tab and drag over something you have built. It opens in the editor: name it and press
   **Save changes**. The area you took it from is its first placement.
3. Take the blueprint in your hand from the list and place it. From now on, change it in the editor and every placement follows.

The full guide is in [docs/GUIDE.md](docs/GUIDE.md). In the game, the help pages are there with the optional
[Informatron](https://mods.factorio.com/mod/informatron) mod (press I).

## Good to know

- Placements are tracked from the moment they are placed with the mod; buildings placed before it are not.
- New parts are placed as ghosts: robots or you build them as usual, and nothing is taken from your inventory.
- The texts of the chat commands are English only.

## For developers

How the code is laid out, how to run the tests and what has been verified: [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) and
[tools/TESTING.md](tools/TESTING.md).
