# Living Blueprints

**Change a blueprint once, every copy follows. See what it makes before you build it.**

A mod for Factorio 2.1. Space Age is not required; it works with Space Age, Quality and Elevated Rails too.
[Mod portal](https://mods.factorio.com/mod/living-blueprints) · [Discord](https://discord.gg/gxBufGc9F9) · MIT licensed

![From a placement on the map to the editor's numbers to every copy updated](docs/images/gallery/00-overview.png)

## What it does

- **Linked placements.** Every copy you place stays linked to its blueprint. Change the blueprint and each copy gets the change as ghosts
  for your robots. Changed a copy by hand? Keep yours or take the blueprint's, part by part.
- **Production before you build.** The editor works out what a blueprint makes and uses at every belt end and for every machine, and shows
  what holds each machine back.
- **Blueprints inside blueprints, with parameters.** Nest and repeat blueprints; let each placement choose a recipe, item, quality, belt
  tier or number, with formulas between them.
- **Your whole factory.** The Production tab adds up every placement, biggest shortfall first.

## Getting started

1. Press `Ctrl + Alt + B` (or the button in the shortcut bar) and drag over something you have built. It opens in the editor: name it and
   press **Save changes**. The area you took it from is its first placement.
2. Open the window with `Ctrl + Shift + B`, take the blueprint from the list and place it.
3. From now on, change it in the editor and every placement follows.

The full player guide is [docs/GUIDE.md](docs/GUIDE.md); the words it uses are explained at its top.

## Bugs and ideas

Report bugs on the [mod portal's discussion tab](https://mods.factorio.com/mod/living-blueprints/discussion), in
[GitHub issues](../../issues) or on [Discord](https://discord.gg/gxBufGc9F9). Please attach the blueprint string (the blueprint's
**Export** button), what you did, and what you expected.

## Development

- Build: `python tools/build.py` (the mod zip lands in `dist/`).
- Tests: `python tools/run_all.py` runs every suite against a real Factorio; see [tools/TESTING.md](tools/TESTING.md).
- Code layout and the production model: [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) and [docs/flow-model.md](docs/flow-model.md).

## License

[MIT](LICENSE).
