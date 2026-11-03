# Words

One word for one thing, in every window, tooltip, message and help page. `python tools/glossary_test.py` checks the discouraged words in the texts.

| Say | Not | Means |
|---|---|---|
| design | blueprint (for ours), master | the stored thing that placements follow. "Blueprint" is the game's item and string |
| placement | instance, copy (of a design in the world) | one place where a design stands in the world and is tracked |
| editing area | lab, editor | the separate surface where a design is edited |
| design inside | sub-design, child design | a design placed inside another one (the link, not the design itself) |
| parameter | variable, setting | something a placement can choose: a recipe, an item, a count, a building |
| bind | link (for parts and parameters), attach | make a part follow a parameter |
| value | argument | what a placement gives a parameter |
| conflict | error, mismatch (for the merge) | a part that was changed in the world and in the design |
| test part | helper, debug part | a part that only exists in the editing area to try a design out |

"Copy" stays for the action ("Duplicate" makes a copy of a design) and for the repeated copies of a design inside.
