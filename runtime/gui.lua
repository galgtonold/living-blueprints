-- The mod's windows, split by area: runtime/gui/shared.lua holds what they all use; each module below
-- adds its functions to the one `gui` table.
local shared = require("runtime.gui.shared")
require("runtime.gui.tabs")
require("runtime.gui.production")
require("runtime.gui.build")
require("runtime.gui.banner")
require("runtime.gui.dialogs")
require("runtime.gui.picker")
require("runtime.gui.panel")
require("runtime.gui.edit")
require("runtime.gui.merge_part")
require("runtime.gui.click")
require("runtime.gui.session")
require("runtime.gui.supply")
require("runtime.gui.research")
require("runtime.gui.dashboard")
require("runtime.gui.params")
require("runtime.gui.help")
require("runtime.gui.copies")
require("runtime.gui.versions")

return shared.gui
