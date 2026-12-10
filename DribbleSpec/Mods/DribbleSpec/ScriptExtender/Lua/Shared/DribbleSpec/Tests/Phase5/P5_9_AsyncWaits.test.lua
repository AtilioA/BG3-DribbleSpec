local DribbleSpec = _G.DribbleSpec or Ext.Require("Shared/DribbleSpec/init.lua")
local Assertions = Ext.Require("Shared/DribbleSpec/Tests/Support/Assertions.lua")
local RunnerHarness = Ext.Require("Shared/DribbleSpec/Tests/Support/RunnerHarness.lua")

--- Counts real game ticks until the test ends.
---@param ctx table
---@return fun(): integer
local function tickCounter(ctx)
    local ticks = 0
    local id = Ext.Events.Tick:Subscribe(function()
        ticks = ticks + 1
    end)
    ctx.sandbox:TrackRestore(function()
        Ext.Events.Tick:Unsubscribe(id)
    end)
    return function()
        return ticks
    end
end

DribbleSpec.describe("DribbleSpec Phase5 P5.9 async waits", { tags = { "unit", "phase5", "runtime" } }, function()
    DribbleSpec.test("ctx.nextTick lets one real tick pass", function(ctx)
        local ticks = tickCounter(ctx)
        local before = ticks()
        ctx.nextTick()
        Assertions.Equals(ticks() - before, 1, "ticks after one nextTick")
    end)

    DribbleSpec.test("ctx.waitUntil returns at tick N for a predicate that turns true after N real ticks", function(ctx)
        local ticks = tickCounter(ctx)
        local start = ticks()
        local ok, elapsed = ctx.waitUntil(function()
            return ticks() - start >= 3
        end, { timeoutTicks = 10 })
        Assertions.Equals(ok, true, "waitUntil result")
        Assertions.Equals(elapsed, 3, "elapsed ticks")
        Assertions.Equals(ticks() - start, 3, "real ticks")
    end)

    DribbleSpec.test("beforeEach, afterEach, and test bodies can wait; afterEach failure rules hold", function(ctx)
        local ticks = tickCounter(ctx)
        local start = ticks()
        local secondRan = false

        local run = RunnerHarness.Run(function(dsl)
            dsl.describe("waiting hooks suite", function()
                local afterEachCalls = 0
                dsl.beforeEach(function(inner)
                    inner.nextTick()
                end)
                dsl.afterEach(function(inner)
                    inner.nextTick()
                    afterEachCalls = afterEachCalls + 1
                    if afterEachCalls == 1 then error("p5.9 afterEach failure after a wait") end
                end)
                dsl.test("first", function(inner)
                    inner.nextTick()
                end)
                dsl.test("second", function()
                    secondRan = true
                end)
            end)
        end)

        Assertions.Equals(ticks() - start, 5, "ticks waited by hooks and bodies")
        Assertions.Equals(secondRan, true, "second test ran")
        Assertions.Equals(run.suites[1].tests[1].status, "failed", "first test status")
        Assertions.Contains(run.suites[1].tests[1].error.message, "p5.9 afterEach failure", "first test error")
        Assertions.Equals(run.suites[1].tests[2].status, "passed", "second test status")
    end)

    DribbleSpec.test("a wait from an engine callback raises a clear error", function(ctx)
        local callbackError
        Ext.OnNextTick(function()
            -- The expected wait-outside-the-run error.
            local ok, err = pcall(ctx.nextTick)
            callbackError = tostring(err)
            if ok then
                callbackError = "no error"
            end
        end)
        ctx.waitUntil(function()
            return callbackError ~= nil
        end, { timeoutTicks = 5 })
        Assertions.Contains(callbackError, "test body or hook", "engine callback error")

        local ok, err = coroutine.wrap(function()
            -- The expected wait-outside-the-run error.
            return pcall(ctx.nextTick)
        end)()
        Assertions.Equals(ok, false, "other coroutine refused")
        Assertions.Contains(tostring(err), "test body or hook", "other coroutine error")
    end)

    DribbleSpec.test("a wait in a run with disallowWait fails the test at once", function(ctx)
        local ticks = tickCounter(ctx)
        local start = ticks()
        local run = RunnerHarness.Run(function(dsl)
            dsl.describe("disallowed waits", function()
                dsl.test("waits", function(inner)
                    inner.nextTick()
                end)
            end)
        end, { disallowWait = "p5.9 reason" })
        Assertions.Equals(ticks() - start, 0, "no tick passed")
        Assertions.Equals(run.status, "failed", "run status")
        Assertions.Contains(run.suites[1].tests[1].error.message, "cannot wait for game ticks: p5.9 reason", "message")
    end)

    DribbleSpec.test("a run started outside the active run is refused", function()
        local ok, err = coroutine.wrap(function()
            -- The expected run-already-active error.
            return pcall(RunnerHarness.Run, function() end)
        end)()
        Assertions.Equals(ok, false, "second run refused")
        Assertions.Contains(tostring(err), "already active", "refusal message")
    end)
end)
