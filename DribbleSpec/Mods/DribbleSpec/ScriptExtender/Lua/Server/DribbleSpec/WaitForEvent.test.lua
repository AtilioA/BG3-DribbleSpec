local DribbleSpec = _G.DribbleSpec or Ext.Require("Shared/DribbleSpec/init.lua")
local Assertions = Ext.Require("Shared/DribbleSpec/Tests/Support/Assertions.lua")
local RunnerHarness = Ext.Require("Shared/DribbleSpec/Tests/Support/RunnerHarness.lua")

-- OBJ_Potion_Healing
local POTION_TEMPLATE = "d47006e9-8a51-453d-b200-9e0d42e9bbab"

--- Adds one healing potion to the host on the next tick, after the wait has started; teardown removes it.
---@param ctx table
local function addPotionNextTick(ctx)
    local host = Osi.GetHostCharacter()
    Ext.OnNextTick(function()
        Osi.TemplateAddTo(POTION_TEMPLATE, host, 1, 0)
    end)
    ctx.sandbox:TrackRestore(function()
        Osi.TemplateRemoveFrom(POTION_TEMPLATE, host, 1)
    end)
end

---@param fn function
---@return string
local function captureError(fn)
    -- The expected validation or timeout error.
    local ok, err = pcall(fn)
    Assertions.Equals(ok, false, "call should raise")
    return tostring(err)
end

DribbleSpec.describe("DribbleSpec Phase5 P5.10 waitForEvent (server)", { tags = { "phase5", "runtime" } }, function()
    DribbleSpec.test("returns the arguments of the matching AddedTo event", function(ctx)
        addPotionNextTick(ctx)
        local item, holder = ctx.waitForEvent("AddedTo", { timeoutTicks = 30 })
        Assertions.Contains(Osi.GetTemplate(item), POTION_TEMPLATE, "added item template")
        Assertions.Contains(holder, string.sub(Osi.GetHostCharacter(), -36), "inventory holder")
    end)

    DribbleSpec.test("match filters events, and a wait ignores events from before it started", function(ctx)
        addPotionNextTick(ctx)
        ctx.waitForEvent("AddedTo", { timeoutTicks = 30 })

        local err = captureError(function()
            ctx.waitForEvent("AddedTo", { timeoutTicks = 3 })
        end)
        Assertions.Contains(err, "AddedTo", "timeout names the event")
        Assertions.Contains(err, "3 ticks", "timeout names the bound")

        local calls = 0
        addPotionNextTick(ctx)
        ctx.nextTick()
        addPotionNextTick(ctx)
        ctx.waitForEvent("AddedTo", {
            timeoutTicks = 30,
            match = function()
                calls = calls + 1
                return calls >= 2
            end,
        })
        Assertions.Equals(calls, 2, "match calls")
    end)

    DribbleSpec.test("resumes after an earlier listener of the event has run", function(ctx)
        local earlierRan = false
        local id = Ext.Osiris.RegisterListener("AddedTo", 3, "after", function()
            earlierRan = true
        end)
        ctx.sandbox:TrackRestore(function()
            Ext.Osiris.UnregisterListener(id)
        end)

        addPotionNextTick(ctx)
        ctx.waitForEvent("AddedTo", { timeoutTicks = 30 })
        Assertions.Equals(earlierRan, true, "earlier listener ran")
    end)

    DribbleSpec.test("removes the listener after success, timeout, a throwing match, and a failed test", function(ctx)
        local successCalls, timeoutCalls, throwCalls = 0, 0, 0

        addPotionNextTick(ctx)
        ctx.waitForEvent("AddedTo", {
            timeoutTicks = 30,
            match = function()
                successCalls = successCalls + 1
                return true
            end,
        })

        local run = RunnerHarness.Run(function(dsl)
            dsl.describe("failing waits", function()
                dsl.test("times out", function(inner)
                    inner.waitForEvent("AddedTo", {
                        timeoutTicks = 2,
                        match = function()
                            timeoutCalls = timeoutCalls + 1
                            return false
                        end,
                    })
                end)
                dsl.test("match throws", function(inner)
                    addPotionNextTick(ctx)
                    inner.waitForEvent("AddedTo", {
                        timeoutTicks = 30,
                        match = function()
                            throwCalls = throwCalls + 1
                            error("p5.10 match boom")
                        end,
                    })
                end)
            end)
        end)
        Assertions.Equals(run.summary.failed, 2, "failed inner tests")
        Assertions.Contains(run.suites[1].tests[2].error.message, "p5.10 match boom", "match error message")

        local throwCallsAfterRun = throwCalls
        addPotionNextTick(ctx)
        ctx.waitForEvent("AddedTo", { timeoutTicks = 30 })
        ctx.nextTick()
        Assertions.Equals(successCalls, 1, "success listener calls")
        Assertions.Equals(timeoutCalls, 0, "timeout listener calls")
        Assertions.Equals(throwCalls, throwCallsAfterRun, "throwing listener calls")
    end)

    DribbleSpec.test("a match that throws after an accepted event does not fail the wait", function(ctx)
        local host = Osi.GetHostCharacter()
        Ext.OnNextTick(function()
            Osi.TemplateAddTo(POTION_TEMPLATE, host, 1, 0)
            Osi.TemplateAddTo(POTION_TEMPLATE, host, 1, 0)
        end)
        ctx.sandbox:TrackRestore(function()
            Osi.TemplateRemoveFrom(POTION_TEMPLATE, host, 2)
        end)
        local calls = 0
        local item = ctx.waitForEvent("AddedTo", {
            timeoutTicks = 30,
            match = function()
                calls = calls + 1
                if calls > 1 then error("p5.10 late match boom") end
                return true
            end,
        })
        Assertions.Equals(type(item), "string", "first accepted event returned")
    end)

    DribbleSpec.test("accepts events with arity 0", function(ctx)
        -- The expected timeout: SavegameLoaded has no arguments and does not fire during the test.
        local ok, err = pcall(ctx.waitForEvent, "SavegameLoaded", { timeoutTicks = 1 })
        Assertions.Equals(ok, false, "wait times out")
        Assertions.Contains(tostring(err), "timed out", "arity 0 inferred")
    end)

    DribbleSpec.test("an arity the story does not have raises a clear error", function(ctx)
        local err = captureError(function()
            ctx.waitForEvent("AddedTo", { arity = 2, timeoutTicks = 3 })
        end)
        Assertions.Contains(err, "not in story arities: 3", "wrong arity message")
    end)

    DribbleSpec.test("an unknown event raises a clear error", function(ctx)
        local err = captureError(function()
            ctx.waitForEvent("NoSuchDribbleEvent", { timeoutTicks = 3 })
        end)
        Assertions.Contains(err, "cannot infer arity", "unknown event message")
    end)
end)
