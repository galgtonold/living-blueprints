<!-- Draft of the mod portal page (the "Information" tab). The portal renders Markdown.

     Media
       * Clips: short MP4s (H.264, no sound, 5-15 s, a few MB each) hosted on Cloudflare R2 and embedded with image syntax,
         ![](https://<bucket>.r2.dev/<file>.mp4): the portal plays them inline, as on the AI Combinator page. Uploaded to the ai-combinator bucket under living-blueprints/ (wrangler r2 object put ai-combinator/living-blueprints/<file> --remote).
         Made from docs/video/showcase.mp4 scenes (`python tools/media/showcase.py video`), cut one per feature. A new version gets a new name
         (showcase-3.mp4, ...): the portal's page and browsers keep the old file under the old one.
       * Hero: living-blueprints/overview-4.png on R2 (docs/images/gallery/00-overview.png): what the mod is, four Factorio windows stacked (1200
         across: the portal page is narrow, not short): the figures of a build a calculator gets wrong, the fix made in the editor, every copy following (with what one makes), a line sized by one slider. Not in the gallery: it would show twice on the page.
       * living-blueprints/long-run-3.png on R2 (docs/images/long-run.png): that build with callouts, beside "Know what it really makes".
       * Gallery (docs/images/gallery, made by `python tools/media/showcase.py gallery` on a megabase), in this order, with these captions:
           01-placements.png           Every placement stays linked to its blueprint; click its name to see what it makes.
           02-fix-spreads.png          Before, the fix made once in the editor, and every copy after: your robots build it.
           03-belt-ends.png            Add inputs and outputs (test parts, only in the editor, never placed): every belt end tells you what comes out.
           04-machine-status.png       The machine status button shows what holds each machine back.
           05-performance-report.png   The performance report: how fast it runs, and the biggest problems.
           06-conflict.png             Changed a copy by hand, and the blueprint changes the same part? Choose part by part what to keep.
           07-library.png              Your library: folders, icons, descriptions and search.
           08-production.png           Your whole factory, added up from every placement.
           09-nested.png               Blueprints inside blueprints: cells repeated in a row, changed once for every line that holds them.
           10-line-parameters.png      Parameters: one number chosen, the others follow by formula.
           11-line-scaled.png          Each placement gets a window made from the blueprint's parameters: one slider scales the line.
           12-balancer.png             Two sliders, and the blueprint picks the balancer that fits.

     Summary field: set on the portal's edit page, its own field. info.json "description" is what the game's mod list shows: four sentences
     at most, the idea of the mod, not single features. -->

![Living Blueprints](https://pub-9645bce205344b639c5666a0559b5528.r2.dev/living-blueprints/overview-4.png)

**Blueprints you can open, change and test like a build. They stay linked to every placement and know what they will really make.**

Open a blueprint and change it as you would a build: move, add, upgrade, and try it with test inputs. Save, and every placement in your base
follows. The production you see is not a ratio from recipe times: it is what this exact layout settles at in the long run, with its belts,
inserters and splitters and what each machine actually gets. It matches the game on some 300 community blueprints.

For Factorio 2.1. Space Age is **not required**: it works in the base game, and with Space Age, Quality and Elevated Rails. Multiplayer ready.

![Showcase](https://pub-9645bce205344b639c5666a0559b5528.r2.dev/living-blueprints/showcase-3.mp4)

---

## Edit a blueprint like a build

In the base game a blueprint is a stamp: to change it you build it, change it and take it again, and each copy already placed stays as it was.
Here you open a blueprint in the editor, a floor of its own where items are free and everything is researched, and change it with the game's
own tools: place, remove, rotate, upgrade, copy and paste. Press **Save changes** and the blueprint is changed.

## Change it once, every placement follows

The blueprint is the one place your design lives. Save a change, and every placement gets it as ghosts for your robots, with settings and
upgrades applied where they stand.

- Every placement has a box on the map: green when up to date, amber when it needs your attention.
- Changed a copy by hand? Keep your change or take the blueprint's, part by part, side by side.

![Fix once, every copy follows](https://pub-9645bce205344b639c5666a0559b5528.r2.dev/living-blueprints/fix-spreads-3.mp4)

## Know what it really makes, before you build it

The editor works out what a blueprint makes and uses in the long run: at the end of every belt, for every machine, per second, minute or hour.
These are not ratios from recipe times, as a calculator gives them. They are what this layout settles at once it has run for a while: an
inserter too slow for its machine, a belt side that runs short, a splitter that sends too little one way all count.

![3.9 a second, not 6](https://pub-9645bce205344b639c5666a0559b5528.r2.dev/living-blueprints/long-run-3.png)

**Add inputs and outputs** feeds and drains it in one click, and each machine says what holds it back: a slow inserter, a full belt, an ingredient
nothing brings.

![Numbers at every belt end](https://pub-9645bce205344b639c5666a0559b5528.r2.dev/living-blueprints/belt-ends-3.mp4)

**Reading it:** the number at a belt end is what really comes out there, once the build has settled. Where a belt splits, "up to" beside it is
what would arrive if the other branch took nothing. A machine that does less than it could carries an icon saying why, and the
performance report names the cause, such as a machine that never gets plates because the ones before it take them all. Fix that, and the numbers update as you build.

## Blueprints inside blueprints, with parameters

Put a blueprint inside another, repeat it in a row or a grid, and a change reaches every blueprint that contains it. Parameters let each
placement choose a recipe, an item, a quality, a belt tier, a number or which blueprint to place inside; numbers can follow by formula.
One slider scales a whole line in its ratio.

![One slider scales the line](https://pub-9645bce205344b639c5666a0559b5528.r2.dev/living-blueprints/parameters-3.mp4)

## Also

- **Production tab:** your whole factory added up from every placement, biggest shortfall first, per planet or platform.
- **Library:** folders, search, icons, descriptions, and what depends on what. Export and import as strings or books.
- **Multiplayer:** blueprints are private until shared; shared ones are edited together, live.
- **Space:** platform blueprints open with the platform's conditions; asteroid collectors get the chunks they ask for.

## Compared to

- **The game's blueprints:** a placed blueprint is a one-time stamp. Here every copy stays linked, and the blueprint knows its own production.
- **Blueprint Sandboxes / Editor Extensions:** a place to build and test, but what you build there is not linked to your base, and you read
  the rates off by watching. Here the editor works them out for you and saving updates every copy.
- **Factory Planner / Helmod / Rate Calculator:** they plan ratios or add up what machines could do at full speed. Here the numbers come
  from the actual layout: belts, inserters, splitters and what each machine really gets.

## Getting started

1. Press `Ctrl + Alt + B` (or the button in the shortcut bar) and drag over something you have built. It opens in the editor: name it and
   press **Save changes**. The area you took it from is its first placement.
2. Open the window with `Ctrl + Shift + B`, take the blueprint from the list and place it.
3. From now on, change it in the editor and every placement follows.

The **?** in each window's title bar opens its help: every page of the guide, with pictures.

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

## Good to know

- Works in an existing save. What you built before is not linked, but `Ctrl + Alt + B` over it makes a blueprint, and that area becomes its first placement.
- New parts arrive as ghosts: robots or you build them, nothing is taken from your inventory.
- The production shown is the long run, what a build settles at after a while. It agrees with the game on some 300 community blueprints
  (vanilla and Pyanodon). Approximated: robots count as always there; several items sharing one side of a belt are worked out roughly;
  trains and circuit conditions are left out.

## Compatibility

Base game alone, or with Space Age, Quality and Elevated Rails (all optional). Tested entity by entity with **Space Exploration**, **Pyanodon**, **Krastorio 2**, **Bob's & Angel's**,
**Factorissimo 3**, **Maraxsis**, **Cerys**, **Moshine**, loaders and more (full list in the FAQ). Mods that add their own machines, belts or
inserters usually just work: the mod reads what the game says about each entity.

## Removing the mod

Run `/lb-before-removal` (as an administrator, with no blueprint open in the editor) and save. Your buildings stay; they are just no longer linked.

## Reporting a problem

Export the blueprint (its **Export** button) and attach the string to your report in the discussion tab, with what you did and what you expected.

Questions, ideas and blueprints to share: join the [Discord](https://discord.gg/gxBufGc9F9).
