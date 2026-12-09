# Words

One word for one thing, in every window, tooltip, message and help page. `python tools/tests/glossary_test.py` checks the discouraged words in the texts.

The mod is called **Living Blueprints** (its internal name stays `living-blueprints`). Its blueprints are blueprints: the same word as the game's,
since a player takes one from the library, holds it and places it as any other. Only where the game's own kind stands beside ours is it a
"plain blueprint".

| Say | Not | Means |
|---|---|---|
| blueprint | design, master | the stored thing that placements follow, which a player holds and places |
| plain blueprint | (unqualified "blueprint" next to ours) | the game's own blueprint, not linked: only where both are meant in one text (one is taken over, say) |
| placement | instance, copy (of a blueprint in the world) | one place where a blueprint stands in the world and is tracked |
| editor | editing area, lab | the separate surface where a blueprint is edited and tried out |
| production | figures, flow figures, rates (as a name) | what blueprints make and use: per blueprint in the editor (its panel, the numbers at the belt ends), over all placements in the Production tab |
| Add inputs and outputs | wire up, wiring | the editor's button that puts supplies and outputs where a blueprint is open to the outside |
| blueprint inside | sub-design, child design, design inside | a blueprint placed inside another one (the link, not the blueprint itself) |
| parameter | variable, setting | something a placement can choose: a recipe, an item, a count, a building |
| bind | link (for parts and parameters), attach | make a part follow a parameter |
| value | argument | what a placement gives a parameter |
| conflict | error, mismatch (for the merge) | a part that was changed in the world and in the blueprint |
| test part | helper, debug part | a part that only exists in the editor to try a blueprint out |

Rates are shown per second by default, as on belts; the editor panel and the Production tab let each player switch to per minute or per hour.
A rate too small to read in the chosen unit is shown in the unit it reads in, with that unit ("5.0/h").

"Copy" stays for the action ("Duplicate" makes a copy of a blueprint) and for the repeated copies of a blueprint inside.
