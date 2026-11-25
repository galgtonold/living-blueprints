<!-- Draft of the mod portal page (the "Information" tab). The portal shows Markdown; images go in the portal's gallery and are linked from it.
     The short description field (one line, shown in search results) is the first paragraph below the title.

     Gallery (docs/images/gallery, made by `python tools/showcase.py gallery` on a megabase), in this order, with these captions:
       01-placements.png           Every placement stays linked to its blueprint; click its name to see what it makes.
       02-fix-spreads.png          Fix the blueprint once: every placement gets the fix, and your robots build it.
       03-belt-ends.png            Add inputs and outputs with one click: every belt end tells you what comes out.
       04-machine-status.png       The machine status shows what holds each machine back: this one never gets plates.
       05-performance-report.png   The performance report: how fast it runs, and the biggest problems.
       06-conflict.png             Changed a placement by hand? Choose part by part what to keep.
       07-line-parameters.png      Parameters: one number chosen, the others follow by formula.
       08-line-scaled.png          One slider: the circuit line grows with furnaces, cable and circuit assemblers in their ratio.
       09-balancer.png             Two sliders, and the blueprint picks the balancer that fits.
       10-production.png           Your whole factory, added up from every placement.
       11-library.png              Your library: folders, icons, descriptions and search.
     Video: docs/video/showcase.mp4 (`python tools/showcase.py video`); the portal takes a YouTube link in the description. -->

# Living Blueprints

**Blueprints that stay linked to every placement, and tell you what they produce before you build them.**

Fix a smelting column, a circuit block or a rocket-part line once, and every placement in your base follows. Before you place one, you already
know what it makes, what it needs, and whether it will run at full speed.

For Factorio 2.1, with Space Age and Quality.

---

## Why

In the base game a blueprint is a stamp: once placed, what it built is on its own. Improve the design and you walk the base fixing every place
you built it by hand. And you only find out what a design really makes once it runs, starved or backed up.

Living Blueprints makes the blueprint the one place where a design lives.

## Features

### Change it once, every placement follows
- New parts arrive as ghosts, settings change in place, and buildings replaced in the blueprint are upgraded where they stand.
- Every placement has a box on the map: green when it is up to date, amber when something needs your attention.
- Changed a placement by hand? You decide, part by part or all at once, whether to keep your change or take the blueprint's, with a side-by-side
  view of both.

### See its production before you build it
- The editor works out what a blueprint makes and uses, per second, minute or hour: at every belt end, for every machine.
- Each machine shows what holds it back: a slow inserter, a full belt, too few machines making its ingredient, an ingredient nothing brings.
- The production shown is the long-run flow: what the build settles at after it has run for a while, not the first minute while chests fill.

### The editor
- Build and try out a blueprint on its own floor, with everything researched and items free.
- Test parts feed and drain it: belt inputs and outputs, infinity chests and pipes, power and heat. **Add inputs and outputs** places them
  where the blueprint is open to the outside.

### Blueprints inside blueprints
- Put a blueprint inside another: a module fixed in one place, used everywhere. Repeat it in a row or a grid.
- A change reaches every blueprint that contains it, at any depth.

### Parameters
- Let each placement choose: a recipe, an item or fluid, a quality, a belt tier, a number, an option that switches parts on or off, or which
  blueprint to place inside. Numbers can be formulas of other parameters.

### Your whole factory
- The **Production** tab adds up every placement: what is made and used, the balance with the biggest shortfall first, machines and power,
  for one planet or platform or all of them.

### Your library
- Folders, search, sorting, icons and descriptions, and a view of what a blueprint depends on and what depends on it.
- Export and import as blueprint strings or books; importing again is safe.

### Multiplayer and space
- Blueprints are private until shared; shared ones can be edited together, live.
- Space platform blueprints: the editor takes the platform's conditions, and asteroid collectors get the chunks their filters ask for.

## Getting started

1. Open the window with its button in the shortcut bar, or **Ctrl+Shift+B**.
2. Take the selection tool from the **Blueprints** tab and drag over something you have built. It opens in the editor: name it and press
   **Save changes**. The area you took it from is its first placement.
3. Take the blueprint from the list and place it. From now on, change it in the editor and every placement follows.

The **?** in the title bar of each window opens its help, and the tips and tricks show the main steps. With the optional
[Informatron](https://mods.factorio.com/mod/informatron) mod the help pages are there too (press **I**).

## Good to know

- Placements are tracked from the moment they are placed with the mod; buildings placed before it are not.
- New parts are placed as ghosts: robots or you build them as usual, and nothing is taken from your inventory.
- The production shown is a model of the long run. They agree with the game on the designs it was checked against (some 300 community
  blueprints, vanilla and Pyanodon), but some things are approximated:
  - logistic robots are counted as always there and instant (enough robots, in the long run);
  - several items sharing one side of a belt are worked out roughly;
  - trains and circuit conditions are not part of it.
- A loop topped up faster than it loses its items (a catalyst loop with an unlimited maker) jams in the game, and the editor says so.

## Removing the mod

Run **/lb-before-removal** (an administrator, with no blueprint being edited) and save: the editor's surface and what else the mod made for itself
are taken out of the save. Your buildings stay as they are; they are simply no longer linked.

## Compatibility

- Space Age, Quality and Elevated Rails.
- Checked entity by entity (placed, made into a blueprint, its production worked out, opened and saved in the editor, placed again):
  **Space Exploration** with AAI Industry, AAI Containers, AAI Signal Transmission, Shield Projector, Equipment Gantry and Robot Attrition;
  **Pyanodon**; **Krastorio 2**; **Bob's** and **Angel's**; **Factorissimo 3**, **AAI Loaders**, **Miniloader Redux**, **Cargo Ships**;
  the Space Age planets **Maraxsis**, **Cerys** and **Moshine**; and **Cargo Bays and Unloaders**. Space Exploration's space and spaceship
  blueprints open in the editor on their own floor.
- Run alongside without trouble: Bottleneck Lite, Rate Calculator, Helmod, FNEI, Task List, Milestones, AutoDeconstruct, Far Reach and
  Logistic Request Helper.
- The production shown was checked against the game on Pyanodon's blueprints.
- Mods that add their own machines, belts or inserters usually work: the mod reads what the game says about every entity.

## Reporting a problem

Please export the blueprint (the **Export** button of the blueprint, in the window or the editor's toolbar) and attach the string to your report, with what
you did and what you expected. Reports and ideas are welcome in the discussion tab.

## License

MIT.
