local shared = require("runtime.gui_shared")
local production, gui, FRAME, open_window, shortcut_state, destroy = shared.production, shared.gui, shared.FRAME, shared.open_window, shared.shortcut_state, shared.destroy
local title_bar, designs_tab, placements_tab, production_tab = shared.title_bar, shared.designs_tab, shared.placements_tab, shared.production_tab

-- Main window with its tabs. Rebuilt after a change; keeps the tab the player was on. With `candidate` the window is only built, under another name and
-- without being opened, to be compared with the one that is open (see gui.refresh_main).
local CANDIDATE = "lb-frame-candidate"

function gui.build(player, candidate)
  -- A rebuild keeps the window where the player dragged it; otherwise it is centred.
  local location = storage.lb.placed and storage.lb.placed[player.index]
  if not candidate then
    destroy(player, FRAME)
  else
    destroy(player, CANDIDATE)
  end
  local frame = player.gui.screen.add({ type = "frame", name = candidate and CANDIDATE or FRAME, direction = "vertical" })
  frame.auto_center = location == nil
  -- A fixed width, so a conflict row or a long name cannot widen the window and move Close.
  frame.style.width = 840
  if location then
    frame.location = location
  end
  -- (the search of the designs is in the title bar, as the game's windows have theirs)
  local view = storage.lb.design_view and storage.lb.design_view[player.index] or {}
  title_bar(frame, { "lb.title" }, "lb-design-search", view.text)

  -- The tabs in a dark frame, their content with padding all round, and in it a dark frame with the list (see list_frame), whose rows and headings
  -- are light frames: no text stands on the dark itself.
  local deep = frame.add({ type = "frame", style = "inside_deep_frame", direction = "vertical" })
  local tabs = deep.add({ type = "tabbed-pane", name = "lb-tabs", style = "tabbed_pane_with_extra_padding" })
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

  if candidate then
    return frame
  end
  open_window(player, frame)
  shortcut_state(player, true)
  return frame
end

-- What a window shows, as text: its elements with what they say and how they are set (not where the window stands or what it is called).
local function dump(element, into)
  local entry = { element.type, (element.name ~= CANDIDATE and element.name ~= FRAME) and element.name or "" }
  for _, key in ipairs({ "caption", "tooltip", "visible", "enabled", "state", "selected_index", "switch_state", "elem_value", "sprite", "text",
      "slider_value", "items", "tags" }) do
    local ok, value = pcall(function()
      return element[key]
    end)
    if ok and value ~= nil then
      if key == "tags" and type(value) == "table" and value.window ~= nil then
        -- (the close button names its window)
        local copy = {}
        for name, item in pairs(value) do
          copy[name] = name == "window" and "window" or item
        end
        value = copy
      end
      entry[#entry + 1] = value
    else
      entry[#entry + 1] = false
    end
  end
  into[#into + 1] = entry
  for _, child in ipairs(element.children) do
    dump(child, into)
  end
  return into
end

gui.dump_window = dump

-- Builds the main window again when what it shows has changed, and leaves it alone when it has not (so that nothing is lost under the player's hands:
-- a drag, a scroll, a typed search, and no flicker either).
function gui.refresh_main(player)
  local open = player.gui.screen[FRAME]
  if not open then
    return
  end
  local candidate = gui.build(player, true)
  local same = false
  if candidate and candidate.valid then
    same = helpers.table_to_json(dump(open, {})) == helpers.table_to_json(dump(candidate, {}))
    candidate.destroy()
  end
  if not same then
    gui.build(player)
  end
end

