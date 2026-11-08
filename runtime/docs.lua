-- The mod's pages for Informatron (the in-game help; optional). Informatron asks every mod with this interface for a
-- menu and for the content of its pages. The texts are in the locale file, in the section named like the mod:
-- menu_<page>, title_<page> and page_<page>_<key>.
local docs = {}

-- The pages and the texts on each, in order. A key that starts with "heading" is shown as a heading.
local PAGES = {
  ["linked-blueprints"] = { "heading_what", "what_1", "what_2", "heading_start", "start_1" },
  designs = { "scratch", "heading_map", "map_1", "heading_empty", "empty_1", "heading_blueprint", "blueprint_1" },
  editor = { "heading_floor", "floor_1", "heading_items", "items_1", "items_2", "heading_sub", "sub_1", "sub_2",
    "heading_split", "split_1", "heading_repeat", "repeat_1", "heading_wire", "wire_1", "wire_2" },
  testparts = { "parts_1", "heading_chest", "chest_1", "heading_belt", "belt_1", "belt_2" },
  rates = { "rates_1", "rates_2", "heading_power", "power_1" },
  placements = { "heading_map", "map_1", "heading_updates", "updates_1", "heading_conflicts", "conflicts_1", "conflicts_2",
    "heading_sub", "sub_1", "heading_ground", "ground_1" },
  production = { "production_1", "heading_deps", "deps_1" },
  library = { "heading_find", "find_1", "heading_share", "share_1", "share_2", "share_3", "heading_players", "players_1", "players_2", "heading_carried", "carried_1", "carried_2" },
  parameters = { "parameters_1", "heading_make", "make_1", "make_2", "make_3", "heading_use", "use_1", "heading_inside", "inside_1" },
  settings = { "settings_1" },
}

function docs.menu()
  return {
    designs = 1,
    library = 1,
    editor = { testparts = 1, rates = 1 },
    placements = 1,
    parameters = 1,
    production = 1,
    settings = 1,
  }
end

function docs.content(page_name, element)
  for _, key in ipairs(PAGES[page_name] or {}) do
    local label = element.add({ type = "label", caption = { "linked-blueprints.page_" .. page_name .. "_" .. key } })
    if key:sub(1, 7) == "heading" then
      -- Informatron's own headings use a style it defines; the game's bold caption is always there.
      label.style = "caption_label"
      label.style.top_margin = 8
    end
  end
end

-- The functions Informatron calls; control.lua puts them on the mod's remote interface.
function docs.interface()
  return {
    informatron_menu = function()
      return docs.menu()
    end,
    informatron_page_content = function(data)
      docs.content(data.page_name, data.element)
    end,
  }
end

return docs
