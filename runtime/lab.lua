-- The editing area ("lab"), split by area: runtime/lab/shared.lua holds what the rest use; each module below
-- adds its functions to the one `lab` table.
local shared = require("runtime.lab.shared")
require("runtime.lab.ground")
require("runtime.lab.outline")
require("runtime.lab.session")
require("runtime.lab.open")
require("runtime.lab.commit")
require("runtime.lab.area")
require("runtime.lab.repeat")
require("runtime.lab.build")
require("runtime.lab.links")
require("runtime.lab.params")
require("runtime.lab.flow")
require("runtime.lab.naming")
require("runtime.lab.power")

return shared.lab
