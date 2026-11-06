local shared = require("runtime.gui_shared")
local production, gui, FRAME, open_window, shortcut_state, destroy = shared.production, shared.gui, shared.FRAME, shared.open_window, shared.shortcut_state, shared.destroy
local title_bar, designs_tab, placements_tab, production_tab = shared.title_bar, shared.designs_tab, shared.placements_tab, shared.production_tab

-- Main window with its tabs. Rebuilt after every change; keeps the tab the player was on.
function gui.build(player)
  -- A rebuild keeps the window where the player dragged it; otherwise it is centred.
  local location = storage.lb.placed and storage.lb.placed[player.index]
  destroy(player, FRAME)
  local frame = player.gui.screen.add({ type = "frame", name = FRAME, direction = "vertical" })
  frame.auto_center = location == nil
  -- A fixed width, so a conflict row or a long name cannot widen the window and move Close.
  frame.style.width = 840
  if location then
    frame.location = location
  end
  -- (the search of the designs is in the title bar, as the game's windows have theirs)
  local view = storage.lb.design_view and storage.lb.design_view[player.index] or {}
  title_bar(frame, { "lb.title" }, "lb-design-search", view.text)

  -- As the game's own tabbed windows (production, trains) are built: the tabs sit in an inside deep frame.
  local deep = frame.add({ type = "frame", style = "inside_deep_frame", direction = "vertical" })
  local tabs = deep.add({ type = "tabbed-pane", name = "lb-tabs" })
  tabs.style.horizontally_stretchable = true
  local designs_content = tabs.add({ type = "flow", direction = "vertical" })
  local placements_content = tabs.add({ type = "flow", direction = "vertical" })
  local production_content = tabs.add({ type = "flow", direction = "vertical" })
  tabs.add_tab(tabs.add({ type = "tab", caption = { "lb.tab-designs" } }), designs_content)
  tabs.add_tab(tabs.add({ type = "tab", caption = { "lb.tab-placements" } }), placements_content)
  tabs.add_tab(tabs.add({ type = "tab", caption = { "lb.tab-production" } }), production_content)
  tabs.selected_tab_index = (storage.lb.tabs and storage.lb.tabs[player.index]) or 1
  designs_tab(designs_content, player)
  placements_tab(placements_content, player)
  production_tab(production_content, player)

  open_window(player, frame)
  shortcut_state(player, true)
end

