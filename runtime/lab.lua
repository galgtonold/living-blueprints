-- The editing area ("lab"), split by area: runtime/lab_shared.lua holds what the rest use; each module below
-- adds its functions to the one `lab` table.
local shared = require("runtime.lab_shared")
require("runtime.lab_ground")
require("runtime.lab_outline")
require("runtime.lab_session")
require("runtime.lab_open")
require("runtime.lab_commit")
require("runtime.lab_area")
require("runtime.lab_repeat")
require("runtime.lab_build")
require("runtime.lab_links")
require("runtime.lab_params")
require("runtime.lab_flow")
require("runtime.lab_naming")
require("runtime.lab_power")

return shared.lab
