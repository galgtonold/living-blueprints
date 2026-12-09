# GUI design language

How the mod's windows are built so that they look and behave like the game's. The rules come from what Wube itself writes in Lua (the
scenarios and libraries shipped with the game: `data/base/script/pvp/pvp.lua`, `wave-defense`, `team-production`, `supply`, `sandbox-gui.lua`,
`data/core/lualib/mod-gui.lua`, `story.lua`, the campaigns) and from the game's style definitions (`data/core/prototypes/style.lua`; a readable
catalog of it: `python tools/media/style_catalog.py`, written to `.itest/style-catalog.md`, `--find NAME` to look one up). Wube's own Lua windows are
simpler than the engine's built-in ones (the entity windows, the blueprint library), so where a rule is missing there the style names of the
built-in windows decide (`blueprint_record_slot_button`, `subheader_frame`...), and for the few windows that must match a built-in one exactly a
screenshot with the game's style view (Ctrl+F6) is the reference.

The second half lists where the mod departs from the rules today.

## Rules

### Windows

1. **A window is a frame with three layers**: the window frame (default `frame` style), one *inside* frame for the content, and an optional button
   row below it. Nothing but the title bar, the inside frame(s) and the button row is a direct child of the window frame.
2. **Title bar**: a horizontal flow with a `frame_title` label, an empty-widget `draggable_space_header` (horizontally stretchable, height 24,
   `drag_target` = the window) and, where the window can be closed from its title, `frame_action_button`s with `utility/close` (24 px). Both the
   title label and the filler are drag targets. Spacing 8 between them. A window that cannot be moved still uses `draggable_space_header` (the look),
   without `drag_target`. A window with no buttons in its title may use the frame's own `caption` instead (Wube does both).
3. **Content frame**: `inside_shallow_frame` (light) for text, tables and forms; `inside_deep_frame` (dark) for interactive or graphic content:
   tabs, slot grids, a list of buttons, a minimap or camera. A form that is just text and fields: `inside_shallow_frame_with_padding` (12).
   Pictures inside a light frame sit in `deep_frame_in_shallow_frame`. Several columns: a horizontal flow (spacing 12) of inside frames.
4. **Subheader**: `subheader_frame` is the first child of the inside frame, always `horizontally_stretchable = true`. Its title is a
   `subheader_caption_label`, a plain fact a `subheader_label`; tool buttons and drop-downs follow, right-aligned with a stretchable filler; several
   facts are separated by a vertical `line`. A footer row of tool buttons is a `subfooter_frame` at the bottom of the inside frame.
5. **Button row**: a `dialog_buttons_horizontal_flow` directly in the window frame, below the inside frame: a `back_button`/`dialog_button` on the
   left (Cancel, Close, Back), a `draggable_space` filler (horizontally and vertically stretchable, `drag_target` = the window), the `confirm_button`
   on the right (`red_confirm_button` when it destroys something). Extra controls sit between the filler and the confirm button. A window either has
   this row or a close button in its title bar; a window whose only action is "close" uses the title bar's.
6. **Placement**: screen windows are `auto_center` (`force_auto_center()` after content changes). Not positioned by hand from estimated sizes. Sizes
   that depend on the screen are divided by `display_scale`.
3a. **Each frame on the background it is drawn for**: the inset frames differ only in their border, which is drawn for what is around them. On a
   window's grey: `inside_shallow_frame` (light), `inside_deep_frame` (dark). On light (a tab's content, a shallow frame): `shallow_frame_in_shallow_frame`
   (light), `deep_frame_in_shallow_frame` / `deep_frame_in_tabbed_pane` (dark). There is no light inset frame for dark: light boxes on dark are
   *raised*, `shallow_frame`. A frame on the wrong background leaves a seam round it. No text stands on dark itself: only on a subheader, on a raised
   row, or in a list box (`list_box_item`). The same holds for slots: `slot_button` on dark, `slot_button_in_shallow_frame` on light; and for icons
   on buttons: a light button (`tool_button`, `mini_button`) carries black icons (`utility/close_black`, `utility/backward_arrow_black`), a dark one
   (`frame_action_button`) white ones.
3b. **Lists of rows** (Wube's wave defense upgrades): a dark frame, a `subheader_frame`, a `scroll_pane_under_subheader`, and each row a raised
   `shallow_frame` holding its text and buttons (`shared.list_frame`, `shared.list_row`, `shared.list_note` for an empty list). **Tables of text**
   (Wube's team production): a light frame, a `subheader_frame`, and the table on the light under it (`shared.light_frame`).
7. **Scroll panes**: `scroll_pane_in_shallow_frame` inside a light frame, `scroll_pane_under_subheader` directly under a subheader, `deep_slots_scroll_pane`
   for slot grids; the height is capped in code (a fixed value or a share of the screen over `display_scale`).

### Contents

8. **Tables of data**: `bordered_table` with `margin = 4` inside the inside frame; a first row of headers (`bold_label`, a tooltip on each where
   the meaning is not obvious); numbers right-aligned with `column_alignments`. A box with a heading inside a body is a `bordered_frame` (its title
   is drawn by the style) or a one-column `bordered_table` whose first child is a `caption_label`.
9. **"Caption: value" and settings rows**: a 2-column table, `column_alignments[2] = "right"`, the label `horizontally_stretchable`; the caption from
   the locale with `{"colon"}`. A read-only view shows a label where the editable one shows a control.
10. **Slots**: `slot_button` in a `slot_button_deep_frame`/`filter_slot_table` (dark), `slot_button_in_shallow_frame` on a light frame,
    `transparent_slot` for a display-only item with a number, `red_slot`/`green_slot`/`yellow_slot` for state. Slot size 40.
11. **Buttons**: `tool_button` (28) for icon actions, `tool_button_red` for destructive ones, `tool_button_green` for confirm-like ones;
    `frame_action_button` (24) only in title bars; text buttons are default `button`. Every icon-only button has a tooltip. Icon and text together:
    a `sprite` (`small_text_image`, 20) and a label, not rich text in a button caption.
12. **Text fields**: numbers in `slider_value_textfield` (`numeric`, `allow_decimal`/`allow_negative` set); an invalid value switches the style to
    `invalid_value_textfield` (and re-applies the code's own overrides, which a style change resets).
13. **Fillers and gaps**: right alignment with a stretchable `empty-widget`; no fixed-size empty widgets as gaps (use the flow's spacing).
    Spacings are 0 (packed slots), 4, 8 (the default between controls) and 12 (between panels); paddings 4 (a table in a frame), 8 (the side of a
    subheader item), 12 (a padded content frame). Other values need a reason.

### Text

14. **Label styles by role**: window title `frame_title`; subheader title `subheader_caption_label`; a heading inside the content `caption_label`
    (`semibold_caption_label` for a smaller one); emphasis `bold_label` (`semibold_label`); body `label`; secondary text `grey_label`; counts on
    slots `count_label`.
15. **Colours are styles, not numbers**: `grey_label` (secondary), `orange_label`/`bold_orange_label` (warning), `red_label`/`bold_red_label`
    (error), `green_label`/`bold_green_label` (fine), `info_label` (a hint, light blue), `caption_label` (beige headings). These are exactly the
    game's palette (TONE in gui/shared.lua repeats them: warn = orange_label, error = red_label, ok = green_label, muted = grey_label). Set
    `font_color` only for a value that has no style (a team or quality colour), never on buttons.
16. **Wording**: everything from the locale; sentence case ("Save changes", not "Save Changes"); tooltips are full sentences with a full stop;
    shared game keys where they exist (`gui.close`, `gui.cancel`, `gui.confirm`...). Rich text in captions only for icons of the game's own things
    (`[item=...]`), not for colours or fonts where a label style does it.
17. **States**: a disabled control is `enabled = false`, not greyed by hand; a read-only value is a label.

## Done

- Colours (rule 15): every colour of the GUI is the game's palette (`shared.TONE`, now with `caption` and `info`; `shared.tone_text` for rich
  text); one scale for how well something does (`shared.percent_tone`, 90/50) and the game's bar colours (`shared.BAR`, `shared.share_bar`).
  The design tooltips name their facts in semibold, as the game's tooltips do, instead of grey. The map info is built as a game tooltip
  (`tooltip_title_frame_light` with `tooltip_heading_label`, `tooltip_label`, `tooltip_heading_label_category`).
- Spacing (rule 13): section headings 8 above; table spacings 12/8 (forms), 12/4 (data), 4/4 (the designs grid), 8/4 (map cells); content 12 in
  from the frame everywhere (`inside_shallow_frame_with_padding` where it was set by hand; the dashboard no longer stacks 24).
- Single windows: the edit-design panel has the title bar of every window (spacing 8, a `draggable_space_header` strip without a drag target,
  as it cannot move) and its sections are bordered frames whose title the style draws; the dashboard's progress bar is at the top of its content;
  the confirm and merge-part dialogs are centred by the game once filled (`force_auto_center`; merge-part keeps where it was moved to); the
  parameters editor and the placement values window close by their title bar only (the values window's "Back to defaults" is an action in its
  content); the folder and design pickers have one size (`shared.PICKER_WIDTH`, `shared.PICKER_LIST_HEIGHT`).
- Names in lists are `bold_label` (designs, folders, placements; the "Placements here" panel shows the design's icon as the tab does); every close
  button in a title bar is black when hovered.

- Backgrounds (rule 3a/3b): the lists of the main window (designs, placements) and the "Placements here" window are rows raised on the dark
  under the subheader, as the game's, no longer inset light boxes on it (seams round each); their notes too. The production tab is a table on light
  under its subheader, with slots for light and its design list a list box. The dashboard's tabs hold their lists on their own light content. The
  stop-tracking and close buttons on light buttons have black icons.
- The designs tab: the icon view on light (its names under the slots with a gap of 4), the list's icons in the slot the game puts on light; list rows
  closer together (padding 4, 2 apart).
- The production tab is one table of all items (power, fluids and items alike) whose headings sort it (the game's arrows), at first by how much is
  missing (the length of the bar); a click on an item opens its page.

## Where the mod departs from the rules

Found by reading every window (November 2026); `file:line` as of then. Worst first: those that are seen most and are most unlike the game.

### Seen everywhere

- **Colours by hand** (rule 15): about 20 literal colours besides TONE, for the same meanings: greys 0.55, 0.62, 0.65, 0.7, 0.75, 0.78, 0.8, 0.85,
  0.9 for "secondary"; six greens, six yellows/oranges, four reds; four different good/medium/bad thresholds (banner:632 90/50, dashboard:132 95/50,
  dashboard:197 90/60, dashboard:43 0.95/0.5) and params:1187. `[color=0.62,...]` rich text in captions (tabs:57-138, :415, :482) and
  `[font=...]`/`[color=...]` in 16 locale lines. TONE itself is right (it is the game's palette) but is set as `font_color` instead of using the
  label styles.
- **Paddings and spacings** (rule 13): content insets of 8, 12, 12+12 and the style's own for the same purpose; heading top margins of 4, 6, 8 and 12
  in different files; table spacings 12/8, 16/8, 14/6, 16/4, 8/2, 12/4, 10/2, 5/5; fixed-size empty widgets as gaps (banner:116 w12,
  merge_part:364 h12, dashboard:346 w150).
- **Name labels**: `bold_label` for designs and folders (tabs:371/423) but `caption_label` for placements and production cards (tabs:649, panel:235,
  production:234).
- **Close buttons** (rule 2/11): the shared title bar's close sets no `*_black` hover sprites while the banner's does; production's closes are
  `mini_button_aligned_to_text_vertically_when_centered`; the undo bar has a `frame_action_button` outside a title bar; the placements tab uses a
  `tool_button` with the close sprite for "stop tracking" (should be its own icon or `tool_button_red`).

### Single windows

- **Edit design panel (lb-banner)**: its own title bar (no spacing, a plain empty-widget instead of `draggable_space_header`); disabled look faked with
  greys 0.9/0.55 (banner:276) instead of `enabled = false`; sections are `bordered_frame` plus a `caption_label` added by hand (the style draws the
  title itself: use `caption` on the bordered frame); the Snap section's labels are greyed by hand.
- **Dashboard (lb-dashboard)**: a progress bar between the title bar and the body (rule 1); `inside_deep_frame` → `inside_shallow_frame` (padding 0) →
  scroll (12) → `invisible_frame` (12): 24 px of inset stacked; `heading_2_label` overridden to heading-1 with a hand colour; tables in style
  `table` with `caption_label` headers.
- **Main window, Designs tab**: breadcrumbs in an extra `inside_shallow_frame` (padding 4) inside the list; the list is a `naked_scroll_pane` (rule 7:
  `scroll_pane_in_shallow_frame`); "›" and "└" typed as text.
- **Production tab**: column headers in muted `default-small-semibold` (elsewhere `caption_label`, rule 8: `bold_label`); design cards made of
  `list_box_item` buttons with a hand-computed height; progress bars of 6 px with hand colours.
- **Map info (lb-map-info)**: headings from plain labels with `default-large-bold` and `default-semibold` plus grey 0.62 (rule 14); positioned by hand.
- **Supply window**: always says "working" with the working sprite (supply:27); content padding 12 set by hand on a flow instead of
  `inside_shallow_frame_with_padding`.
- **Parameters editor (lb-params)**: its own footer with only a confirm "Close" (rule 5: a close button in the title bar); default scroll pane;
  "< Back" and "+ Add parameter" with typed glyphs.
- **Placement values (lb-pp)**: "Back to defaults" in the back-button slot and "Close" as the green confirm button (rule 5: "Close" is the back
  button; resetting is an action, not a confirmation).
- **Hand-positioned windows** (rule 6): confirm (estimated height 150), merge-part, bind strip, progress, map info. The toolbar and the "away" bar are
  fine (they imitate the shortcut bar, which the game positions too).
- **Folder picker and design picker** (dialogs:323, params:89): near copies with different widths (420/440) and list heights (240/300), one with and
  one without a footer.
- **Windows with neither a footer nor a close in the title** where they need one: none (all have the title bar close); the research, tree, picker and
  dashboard windows rightly have no footer.
- **Dead code**: `lb_plain_frame` (data.lua:451) is defined and never used; `lb-capture` and `lb-ma-panel` are only looked up, never built.

### What is already right

The shared title bar (`frame_title`, `draggable_space_header` as drag target, `frame_action_button` close), the shared footer
(`dialog_buttons_horizontal_flow`, `back_button`, `draggable_space`, `confirm_button`), `subheader_frame` with `subheader_caption_label` in the lists,
slot buttons in `slot_button_deep_frame`, the item picker (built like the game's filter picker), sentence case and localised text throughout, and the
palette itself (TONE).
