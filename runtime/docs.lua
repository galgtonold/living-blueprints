-- The mod's pages for Informatron (the in-game help; optional). Informatron asks every mod with this interface for a
-- menu and for the content of its pages. The texts are in the locale file, in the section named like the mod:
-- menu_<page>, title_<page> and page_<page>_<key>.
local help_scenes = require("runtime.help_scenes")

local docs = {}

-- The pages and the texts on each, in order. A key that starts with "heading" is shown as a heading, one that starts with "image_" as the picture
-- "lb-help-<name>" (see data.lua).
local PAGES = {
    ["living-blueprints"] = {
      "lead", "text_what", "scene_copies", "text_conflict", "text_inside",
      "heading_start", "text_start_1", "text_start_2", "text_start_3", "keys_living-blueprints",
    },
    designs = {
      "lead", "heading_map", "text_map", "keys_designs", "heading_empty", "text_empty",
      "heading_blueprint", "text_blueprint", "image_adopt", "text_paste",
    },
    library = {
      "lead", "heading_find", "text_find", "heading_library", "text_library", "keys_library",
      "heading_import", "text_import", "text_import_again",
      "heading_players", "text_private", "text_together", "text_save",
      "heading_carried", "text_carried", "text_trains",
    },
    editor = {
      "lead", "text_open", "text_panel", "keys_editor",
      "heading_items", "text_items", "text_modules",
      "heading_inside", "text_inside", "text_inside_edit", "text_repeat", "text_overlap",
      "heading_nav", "text_nav",
    },
    testparts = {
      "lead", "text_stay", "heading_wire", "text_wire", "text_wire_2",
      "heading_belt", "text_belt", "keys_testparts", "text_drain", "text_rate",
      "heading_chest", "text_chest", "text_pipe",
    },
    rates = {
      "lead", "image_numbers", "text_panel", "text_belts", "text_units", "text_counted", "text_power",
      "heading_why", "text_status", "text_report", "text_research", "keys_rates",
    },
    placements = {
      "lead", "heading_map", "image_placements", "text_box", "text_buttons",
      "heading_updates", "text_updates", "text_inside", "text_ground",
      "heading_conflicts", "scene_conflict", "text_conflicts", "image_conflict-map", "text_conflict_map", "image_conflict-merge",
      "text_conflict_merge", "text_keep", "text_checks",
    },
    parameters = {
      "lead", "text_what", "scene_parameters",
      "heading_example", "text_example", "image_params-list", "text_example_list", "image_params-values", "text_example_values",
      "image_params-map", "text_example_map",
      "heading_make", "text_make", "text_numbers",
      "heading_bind", "text_bind", "text_unbind", "text_editor",
      "heading_use", "text_use", "text_apply", "heading_inside", "text_inside",
    },
    production = {
      "lead", "image_production", "text_tab", "text_planned",
      "heading_deps", "text_deps", "text_orange",
    },
    settings = {
      "lead", "heading_player", "text_where", "table_settings-player", "heading_map", "text_map_where", "table_settings-map",
    },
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

-- The pages in the order of the menu, for the mod's own help window (see runtime/gui_help.lua): { page, indent }.
docs.ORDER = {
  { page = "living-blueprints" }, { page = "designs" }, { page = "library" }, { page = "editor" }, { page = "testparts", indent = true },
  { page = "rates", indent = true }, { page = "placements" }, { page = "parameters" }, { page = "production" }, { page = "settings" },
}

function docs.has_page(page_name)
  return PAGES[page_name] ~= nil
end

-- The key bindings shown on a page (an entry "keys_<page>"): the control, and the line that says what it does (page_<page>_<row>).
local KEYS = {
    ["living-blueprints"] = {
      { control = "lb-toggle-window", row = "keyrow_1" },
      { control = "lb-selection-hotkey", row = "keyrow_2" },
    },
    designs = {
      { control = "lb-selection-hotkey", row = "keyrow_1" },
    },
    library = {
      { control = "toggle-blueprint-library", row = "keyrow_1" },
    },
    editor = {
      { control = "lb-picker-key", row = "keyrow_1" },
      { control = "lb-hotkey-wire", row = "keyrow_2" },
      { control = "lb-hotkey-status", row = "keyrow_3" },
      { control = "lb-hotkey-research", row = "keyrow_4" },
      { control = "lb-hotkey-clear", row = "keyrow_5" },
      { control = "lb-nav-back", row = "keyrow_6" },
      { control = "lb-nav-forward", row = "keyrow_7" },
    },
    testparts = {
      { control = "open-gui", row = "keyrow_1" },
      { control = "rotate", row = "keyrow_2" },
    },
    rates = {
      { control = "lb-hotkey-status", row = "keyrow_1" },
      { control = "lb-hotkey-research", row = "keyrow_2" },
    },
  }

-- The tables of settings on a page (an entry "table_<name>"): each row the setting's name as the game's settings window shows it, and what it does
-- (page_<page>_row_<setting>).
local TABLES = {
  ["settings-player"] = { "lb-adopt-blueprints", "lb-confirm-untrack", "lb-ask-before-saving", "lb-ask-before-discarding", "lb-ask-params", "lb-chart-for-blueprints" },
  ["settings-map"] = { "lb-flow-units-per-tick", "lb-flow-max-belts", "lb-lab-unit-seconds" },
}

-- The texts, pictures, key tables and live scenes of a page, added to `element`. With `width`, the texts wrap at it (Informatron wraps them itself);
-- with `player`, a scene is shown live (the mod's help window), without, it is left out (Informatron, which cannot show one).
--   lead: the page's first line, bold; heading_<x>: a heading; image_<name>: the picture "lb-help-<name>"; scene_<name>: a live scene (see
--   runtime/help_scenes.lua); keys_<page>: a table of the page's key bindings; anything else: a paragraph.
function docs.content(page_name, element, width, player)
  local function text(key)
    local label = element.add({ type = "label", caption = { "living-blueprints.page_" .. page_name .. "_" .. key } })
    if width then
      label.style.single_line = false
      label.style.maximal_width = width
    end
    return label
  end
  for _, key in ipairs(PAGES[page_name] or {}) do
    if key:sub(1, 6) == "image_" then
      -- (in a flow of its own: Informatron makes every element of the page squashable, and a squashed picture was drawn nothing wide, a blank
      -- space where it belongs)
      local holder = element.add({ type = "flow", direction = "horizontal" })
      local picture = holder.add({ type = "sprite", sprite = "lb-help-" .. key:sub(7) })
      picture.style.horizontally_squashable = false
      picture.style.top_margin = 4
      picture.style.bottom_margin = 4
    elseif key:sub(1, 6) == "scene_" then
      local where, spec = nil, nil
      if player then
        where, spec = help_scenes.watch(player, key:sub(7))
      end
      if where then
        local frame = element.add({ type = "frame", style = "deep_frame_in_shallow_frame" })
        -- (as wide as the page lets it be, up to 900: the view and its zoom grow together, so what it shows stays the same)
        local factor = math.min(width or spec.width, 900) / spec.width
        local camera = frame.add({ type = "camera", position = spec.camera, surface_index = where.index, zoom = spec.zoom * factor })
        camera.style.width = math.floor(spec.width * factor)
        camera.style.height = math.floor(spec.height * factor)
      end
    elseif key:sub(1, 5) == "keys_" then
      local rows = KEYS[key:sub(6)] or {}
      local grid = element.add({ type = "table", column_count = 2 })
      grid.style.horizontal_spacing = 16
      grid.style.vertical_spacing = 4
      grid.style.top_margin = 4
      for _, row in ipairs(rows) do
        local binding = grid.add({ type = "label", caption = { "living-blueprints.control_" .. row.control } })
        binding.style.font = "default-bold"
        binding.style.font_color = { r = 1, g = 0.9, b = 0.6 }
        local what = grid.add({ type = "label", caption = { "living-blueprints.page_" .. page_name .. "_" .. row.row } })
        what.style.single_line = false
        what.style.maximal_width = width and (width - 220) or 400
      end
    elseif key:sub(1, 6) == "table_" then
      local grid = element.add({ type = "table", column_count = 2, style = "bordered_table" })
      grid.style.horizontal_spacing = 16
      grid.style.vertical_spacing = 6
      grid.style.top_margin = 4
      for _, setting in ipairs(TABLES[key:sub(7)] or {}) do
        -- (both columns of a fixed width: every table of the page is as wide as the others)
        local name = grid.add({ type = "label", caption = { "mod-setting-name." .. setting } })
        name.style.font = "default-bold"
        name.style.single_line = false
        name.style.width = 280
        local what = grid.add({ type = "label", caption = { "living-blueprints.page_" .. page_name .. "_row_" .. setting } })
        what.style.single_line = false
        what.style.width = math.min(width and (width - 320) or 420, 560)
      end
    elseif key == "lead" then
      local label = text(key)
      label.style.font = "default-semibold"
      label.style.bottom_margin = 4
    elseif key:sub(1, 7) == "heading" then
      local label = text(key)
      -- Informatron's own headings use a style it defines; the game's bold caption is always there.
      label.style = "caption_label"
      label.style.top_margin = 8
    else
      text(key)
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
