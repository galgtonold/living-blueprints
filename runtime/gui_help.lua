-- The help window: the pages of the guide, the same ones Informatron shows (see runtime/docs.lua), there whether Informatron is installed or not.
-- The pages are listed on the left and the one chosen is shown on the right; the "?" of a window (see shared.title_bar) opens the page about it.
local shared = require("runtime.gui_shared")
local docs = require("runtime.docs")
local gui, open_window, destroy, title_bar = shared.gui, shared.open_window, shared.destroy, shared.title_bar

local HELP = "lb-help"
-- (as large as the game's own help windows: room for a picture or a scene beside the text, and little scrolling)
local TEXT_WIDTH = 820
local HEIGHT = 680

function gui.open_help(player, page)
  if not docs.has_page(page) then
    page = docs.ORDER[1].page
  end
  -- (where it stood, when it was open already: choosing another page builds it again in the same place)
  local before = player.gui.screen[HELP]
  local location = before and before.location
  destroy(player, HELP)
  local frame = player.gui.screen.add({ type = "frame", name = HELP, direction = "vertical", tags = { page = page } })
  title_bar(frame, { "lb.help-title" })
  open_window(player, frame)
  local body = frame.add({ type = "flow", direction = "horizontal" })
  body.style.horizontal_spacing = 12
  -- The pages, as the game lists the topics of its own help: a list box, which draws its own border (in a frame of its own it had two).
  local list = body.add({ type = "scroll-pane", style = "list_box_scroll_pane", vertical_scroll_policy = "auto", horizontal_scroll_policy = "never" })
  list.style.width = 260
  list.style.height = HEIGHT
  for _, entry in ipairs(docs.ORDER) do
    local button = list.add({ type = "button", name = "lb-help-page-" .. entry.page, caption = { "linked-blueprints.menu_" .. entry.page },
      style = "list_box_item", tags = { page = entry.page } })
    button.style.horizontally_stretchable = true
    button.style.left_padding = entry.indent and 24 or 8
    button.toggled = entry.page == page
  end
  -- The page: one frame, and in it a scroll pane made for a shallow frame (one border, not a scroll pane's own inside the frame's).
  local inner = body.add({ type = "frame", style = "inside_shallow_frame", direction = "vertical" })
  local pane = inner.add({ type = "scroll-pane", style = "scroll_pane_in_shallow_frame", vertical_scroll_policy = "auto",
    horizontal_scroll_policy = "never" })
  pane.style.width = TEXT_WIDTH + 40
  pane.style.height = HEIGHT
  local content = pane.add({ type = "flow", direction = "vertical" })
  content.style.padding = { 12, 16, 12, 16 }
  content.style.vertical_spacing = 6
  local title = content.add({ type = "label", caption = { "linked-blueprints.title_" .. page }, style = "heading_2_label" })
  title.style.bottom_margin = 4
  docs.content(page, content, TEXT_WIDTH, player)
  if location then
    frame.location = location
  else
    frame.force_auto_center()
  end
end

shared.HELP = HELP
