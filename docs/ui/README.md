# User interface: the game's windows and ours

| File | What |
|---|---|
| [factorio-ui.md](factorio-ui.md) | How the game's windows are built (anatomy, which frame and style for what), and a catalog of 31 of its windows with pictures |
| [factorio-styles.md](factorio-styles.md) / [.json](factorio-styles.json) | All 585 named GUI styles with parent and layout properties, read from the game's `style.lua` |
| [ux-patterns.md](ux-patterns.md) | How the game communicates errors, state and questions, and how the mod does; what to change |
| [interaction-and-plan.md](interaction-and-plan.md) | Windows, hand, Escape and apply habits of the game and the mod, and one ordered plan for all suggestions |
| [mod-summary.md](mod-summary.md) | How the mod's 15 windows are built, counted from their dumps |
| [mod/*.json](mod/) | Each mod window as a tree: type, name, style, text, size and spacing properties |
| [comparison.md](comparison.md) | The two side by side, and suggestions to bring ours closer |
| [shots/vanilla](shots/vanilla/), [shots/mod](shots/mod/) | Half-size pictures from the real client |

Made by (all in `tools/ui/`; none uses the mouse or keyboard, and all run in the separate test instance):

```bash
python tools/ui/extract_styles.py   # style catalog from the game's data
python tools/ui/shot_vanilla.py     # the game's own windows, opened by script
python tools/ui/shot_mod.py         # the mod's windows: a picture and a dump of each
python tools/ui/compare.py          # mod-summary.md
python tools/ui/shot_circuits_trains.py  # circuit conditions, combinators and trains, filled
python tools/ui/sandbox_hover.py NAME X Y ...   # the inspector's hover panel, read in the Windows Sandbox (needs the mouse)
```
