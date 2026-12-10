local DribbleSpec = _G.DribbleSpec or Ext.Require("Shared/DribbleSpec/init.lua")
local Assertions = Ext.Require("Shared/DribbleSpec/Tests/Support/Assertions.lua")

DribbleSpec.describe("DribbleSpec Phase5 P5.10 waitForEvent (client)", { tags = { "phase5", "runtime" } }, function()
    DribbleSpec.test("a client call raises a clear error", function(ctx)
        -- The expected server-only error.
        local ok, err = pcall(ctx.waitForEvent, "AddedTo", { arity = 3, timeoutTicks = 3 })
        Assertions.Equals(ok, false, "client call should raise")
        Assertions.Contains(tostring(err), "server", "client call message")
    end)
end)
