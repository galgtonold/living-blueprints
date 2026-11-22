-- The mod's windows, split by area: runtime/gui_shared.lua holds what they all use; each module below
-- adds its functions to the one `gui` table.
local shared = require("runtime.gui_shared")
require("runtime.gui_tabs")
require("runtime.gui_production")
require("runtime.gui_build")
require("runtime.gui_banner")
require("runtime.gui_dialogs")
require("runtime.gui_picker")
require("runtime.gui_panel")
require("runtime.gui_edit")
require("runtime.gui_merge_part")
require("runtime.gui_click")
require("runtime.gui_session")
require("runtime.gui_supply")
require("runtime.gui_research")
require("runtime.gui_dashboard")
require("runtime.gui_params")
require("runtime.gui_help")

return shared.gui
