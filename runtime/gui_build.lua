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
  frame.style.width = 700
  if location then
    frame.location = location
  end
  title_bar(frame, { "lb.title" })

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
  -- Only the tab that is showing is filled (the window is built again after every change, and building all three each time was most of the
  -- cost in a big modpack); another tab is filled when it is first switched to (gui.fill_tab).
  local builders = { designs_tab, placements_tab, production_tab }
  local contents = { designs_content, placements_content, production_content }
  for index, content in ipairs(contents) do
    if index == tabs.selected_tab_index or storage.lb.all_tabs then
      builders[index](content, player)
    end
  end

  open_window(player, frame)
  shortcut_state(player, true)
end

-- Fills the tab the player has just switched to, if it was left empty when the window was built.
function gui.fill_tab(player, index)
  local frame = player.gui.screen[FRAME]
  local tabs = frame and frame.valid and shared.find_named(frame, "lb-tabs")[1]
  local entry = tabs and tabs.tabs[index]
  local content = entry and entry.content
  if content and content.valid and #content.children == 0 then
    local builders = { designs_tab, placements_tab, production_tab }
    builders[index](content, player)
  end
end
