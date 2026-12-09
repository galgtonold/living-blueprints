local shared = require("runtime.gui.shared")
local production, gui, FRAME, open_window, shortcut_state, destroy = shared.production, shared.gui, shared.FRAME, shared.open_window, shared.shortcut_state, shared.destroy
local title_bar, designs_tab, placements_tab, production_tab = shared.title_bar, shared.designs_tab, shared.placements_tab, shared.production_tab

-- Main window with its tabs. Rebuilt after a change; keeps the tab the player was on. With `candidate` the window is only built, under another name and
-- without being opened, to be compared with the one that is open (see gui.refresh_main).
local CANDIDATE = "lb-frame-candidate"
local BUILDERS = { designs_tab, placements_tab, production_tab }

-- The tabs of the open main window, and the one shown.
local function open_tabs(player)
  local frame = player.gui.screen[FRAME]
  local tabs = frame and shared.find_named(frame, "lb-tabs")[1]
  if not tabs then
    return nil
  end
  return tabs, tabs.selected_tab_index or 1
end

-- A tab chosen: built now if it was not yet.
function gui.fill_selected_tab(player)
  local tabs, index = open_tabs(player)
  local content = tabs and tabs.tabs[index] and tabs.tabs[index].content
  if content and #content.children == 0 then
    BUILDERS[index](content, player)
  end
end

-- One tab of the open main window built again (after a click in it), shown, the rest of the window left as it is.
function gui.rebuild_tab(player, index)
  storage.lb.tabs = storage.lb.tabs or {}
  storage.lb.tabs[player.index] = index
  local tabs = open_tabs(player)
  if not tabs then
    gui.build(player)
    return
  end
  tabs.selected_tab_index = index
  local content = tabs.tabs[index].content
  content.clear()
  BUILDERS[index](content, player)
end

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
  if location == nil and not candidate then
    -- (the game centres it a moment later, which it tells as a move: not one of the player's, see on_gui_location_changed in control.lua)
    storage.lb.centring = storage.lb.centring or {}
    storage.lb.centring[player.index] = true
  end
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
  -- Only the tab shown is built: the others are built when they are first chosen (see gui.fill_selected_tab). Building all three made opening the
  -- window, and every refresh of it, as slow as the slowest of them.
  BUILDERS[tabs.selected_tab_index](tabs.tabs[tabs.selected_tab_index].content, player)

  if candidate then
    return frame
  end
  open_window(player, frame)
  shortcut_state(player, true)
  return frame
end

-- What a window shows, as text: its elements with what they say and how they are set (not where the window stands or what it is called). Only the
-- properties an element of its type has are read: asking one for a property it lacks raises an error, and catching one for every element made the
-- comparison of a refresh cost more than building the tab.
local COMMON = { "tooltip", "visible", "enabled", "tags" }
local BY_TYPE = {
  button = { "caption", "toggled" }, ["sprite-button"] = { "sprite", "number", "toggled" }, label = { "caption" }, frame = { "caption" },
  tab = { "caption" }, checkbox = { "caption", "state" }, radiobutton = { "caption", "state" }, ["drop-down"] = { "items", "selected_index" },
  ["list-box"] = { "items", "selected_index" }, switch = { "switch_state" }, ["choose-elem-button"] = { "elem_value" }, sprite = { "sprite" },
  textfield = { "text" }, ["text-box"] = { "text" }, slider = { "slider_value" }, progressbar = { "value" },
}
local function dump(element, into)
  local entry = { element.type, (element.name ~= CANDIDATE and element.name ~= FRAME) and element.name or "" }
  local function read(key)
    local value = element[key]
    if key == "tags" and type(value) == "table" and value.window ~= nil then
      -- (the close button names its window)
      local copy = {}
      for name, item in pairs(value) do
        copy[name] = name == "window" and "window" or item
      end
      value = copy
    end
    entry[#entry + 1] = value == nil and false or value
  end
  for _, key in ipairs(COMMON) do
    read(key)
  end
  for _, key in ipairs(BY_TYPE[element.type] or {}) do
    read(key)
  end
  into[#into + 1] = entry
  for _, child in ipairs(element.children) do
    dump(child, into)
  end
  return into
end

gui.dump_window = dump

-- Builds the tab shown in the main window again when what it shows has changed, and leaves it alone when it has not (so that nothing is lost under the
-- player's hands: a drag, a scroll, a typed search, and no flicker either). The tabs not shown are emptied, to be built when chosen again.
function gui.refresh_main(player)
  local tabs, index = open_tabs(player)
  if not tabs then
    if player.gui.screen[FRAME] then
      gui.build(player)
    end
    return
  end
  for other, tab in ipairs(tabs.tabs) do
    if other ~= index then
      tab.content.clear()
    end
  end
  local content = tabs.tabs[index].content
  destroy(player, CANDIDATE)
  local holder = player.gui.screen.add({ type = "flow", name = CANDIDATE, direction = "vertical" })
  holder.visible = false
  BUILDERS[index](holder, player)
  local function children(element)
    local into = {}
    for _, child in ipairs(element.children) do
      dump(child, into)
    end
    return helpers.table_to_json(into)
  end
  local same = children(content) == children(holder)
  holder.destroy()
  if not same then
    content.clear()
    BUILDERS[index](content, player)
  end
end
