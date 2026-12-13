local DribbleSpec = _G.DribbleSpec or Ext.Require("Shared/DribbleSpec/init.lua")
local RunnerHarness = Ext.Require("Shared/DribbleSpec/Tests/Support/RunnerHarness.lua")
local Assertions = Ext.Require("Shared/DribbleSpec/Tests/Support/Assertions.lua")

DribbleSpec.describe(
    "DribbleSpec Phase9 P9.6 shrinking and nondeterminism",
    { tags = { "unit", "phase9", "property" } },
    function()
        DribbleSpec.test("reduces x > 100 on a nonnegative range to 101", function()
            local firstX = nil
            local run = RunnerHarness.Run(function(d)
                d.describe("shrink int", function()
                    d.property("fails above 100", { runs = 50, seed = 7 }, function(ctx)
                        local x = ctx.draw(DribbleSpec.gen.int(0, 10000), "x")
                        if x > 100 then
                            if firstX == nil then firstX = x end
                            ctx.expect(x <= 100).toBe(true)
                        end
                    end)
                end)
            end)

            Assertions.Equals(run.status, "failed", "run failed")
            Assertions.Equals(firstX ~= nil and firstX > 101, true, "started with larger failure")
            local msg = run.suites[1].tests[1].error.message
            Assertions.Contains(msg, "seed=7", "effective seed reported")
            Assertions.Contains(msg, "x=" .. tostring(firstX), "original value reported")
            Assertions.Contains(msg, "x=101", "reduced value reported as 101")
            Assertions.Contains(msg, "shrinkAttempts=", "shrink attempts reported")
            Assertions.Contains(msg, "shrinkAccepted=", "shrink accepted reported")
        end)

        DribbleSpec.test("reduces a list containing 42 to {42}", function()
            local firstLen = nil
            local run = RunnerHarness.Run(function(d)
                d.describe("shrink list", function()
                    d.property("must not contain 42", { runs = 200, seed = 19 }, function(ctx)
                        local list = ctx.draw(
                            DribbleSpec.gen.array(DribbleSpec.gen.int(40, 44), { minLen = 0, maxLen = 10 }),
                            "items"
                        )
                        local has42 = false
                        for _, v in ipairs(list) do
                            if v == 42 then has42 = true end
                        end
                        if has42 then
                            if firstLen == nil then firstLen = #list end
                            ctx.expect(has42).toBe(false)
                        end
                    end)
                end)
            end)

            Assertions.Equals(run.status, "failed", "run failed")
            Assertions.Equals(firstLen ~= nil and firstLen >= 2, true, "started with list of length >= 2")
            local msg = run.suites[1].tests[1].error.message
            Assertions.Contains(msg, "items={[1]=42}", "reduced list to {42}")
        end)

        DribbleSpec.test("reduces a dependent pair to a valid smaller pair", function()
            local pairGen = DribbleSpec.gen.int(1, 50):flatMap(function(a)
                return DribbleSpec.gen.int(a, 100):map(function(b)
                    return { a = a, b = b }
                end)
            end)

            local firstPair = nil
            local run = RunnerHarness.Run(function(d)
                d.describe("shrink dependent pair", function()
                    d.property("difference below 5", { runs = 50, seed = 11 }, function(ctx)
                        local pair = ctx.draw(pairGen, "pair")
                        ctx.expect(pair.b >= pair.a).toBe(true)
                        if pair.b - pair.a >= 5 then
                            if firstPair == nil then firstPair = { a = pair.a, b = pair.b } end
                            ctx.expect(pair.b - pair.a < 5).toBe(true)
                        end
                    end)
                end)
            end)

            Assertions.Equals(run.status, "failed", "run failed")
            Assertions.Equals(firstPair ~= nil and (firstPair.a > 1 or firstPair.b > 6), true, "started larger")
            local msg = run.suites[1].tests[1].error.message
            Assertions.Contains(msg, "pair={a=1, b=6}", "reduced dependent pair to {a=1, b=6}")
        end)

        DribbleSpec.test("rejects different failing line, exhausted stream, changed bound, and discard", function()
            local firstX = nil
            local run = RunnerHarness.Run(function(d)
                d.describe("same site guard", function()
                    d.property("two expect sites", { runs = 20, seed = 3 }, function(ctx)
                        local x = ctx.draw(DribbleSpec.gen.int(0, 1000), "x")
                        if x == 0 then ctx.expect(x).toBe(999) end
                        if x >= 50 then
                            if firstX == nil then firstX = x end
                            ctx.expect(x).toBe(999)
                        end
                    end)
                end)
            end)

            Assertions.Equals(run.status, "failed", "run failed")
            Assertions.Equals(firstX ~= nil and firstX > 50, true, "started above 50")
            local msg = run.suites[1].tests[1].error.message
            Assertions.Contains(msg, "x=50", "shrunk to 50 without accepting x=0 from another line")

            local Source = Ext.Require("Shared/DribbleSpec/Property/Source.lua")
            local shortSrc = Source.FromChoices({ 3 })
            Assertions.Equals(shortSrc:Choice(10), 3, "first choice replayed")
            Assertions.Equals(shortSrc:Choice(10), 0, "exhausted replay reads zero")

            local badSrc = Source.FromChoices({ 9 })
            -- Expects out-of-range replay choice to raise a replay-rejection signal.
            local okBound, boundErr = pcall(function()
                badSrc:Choice(2)
            end)
            Assertions.Equals(okBound, false, "out-of-range choice rejected")
            Assertions.Equals(Source.IsReplayRejectSignal(boundErr), true, "marked as replay reject signal")

            local discardRun = RunnerHarness.Run(function(d)
                d.describe("discard guard", function()
                    d.property("discards below 10", { runs = 20, seed = 5 }, function(ctx)
                        local x = ctx.draw(DribbleSpec.gen.int(0, 100), "x")
                        ctx.assume(x >= 10)
                        ctx.expect(x < 10).toBe(true)
                    end)
                end)
            end)
            Assertions.Equals(discardRun.status, "failed", "discard guard run failed")
            Assertions.Contains(discardRun.suites[1].tests[1].error.message, "x=10", "did not accept discarded x < 10")
        end)

        DribbleSpec.test("enforces maxShrinks budget, cleanup per replay, and zero-replay mode", function()
            local calls = 0
            local restores = 0
            local budgetRun = RunnerHarness.Run(function(d)
                d.describe("budget", function()
                    d.property("bounded", { runs = 20, seed = 7, maxShrinks = 3 }, function(ctx)
                        calls = calls + 1
                        ctx.sandbox:TrackRestore(function()
                            restores = restores + 1
                        end)
                        local x = ctx.draw(DribbleSpec.gen.int(0, 10000), "x")
                        if x > 100 then ctx.expect(x <= 100).toBe(true) end
                    end)
                end)
            end)

            Assertions.Equals(budgetRun.status, "failed", "budget run failed")
            Assertions.Equals(restores, calls, "sandbox restored after every attempt and replay")
            Assertions.Contains(budgetRun.suites[1].tests[1].error.message, "shrinkAttempts=3", "honored maxShrinks=3")

            local zeroCalls = 0
            local zeroRun = RunnerHarness.Run(function(d)
                d.describe("zero shrink", function()
                    d.property("no replays", { runs = 10, seed = 7, maxShrinks = 0 }, function(ctx)
                        zeroCalls = zeroCalls + 1
                        local x = ctx.draw(DribbleSpec.gen.int(0, 10000), "x")
                        if x > 100 then ctx.expect(x <= 100).toBe(true) end
                    end)
                end)
            end)

            Assertions.Equals(zeroRun.status, "failed", "zero shrink run failed")
            Assertions.Equals(zeroCalls, 1, "maxShrinks=0 bypassed all replays including verification")

            local disabledCalls = 0
            local disabledRun = RunnerHarness.Run(function(d)
                d.describe("disabled shrink", function()
                    d.property("propertyShrink false", { runs = 10, seed = 7 }, function(ctx)
                        disabledCalls = disabledCalls + 1
                        local x = ctx.draw(DribbleSpec.gen.int(0, 10000), "x")
                        if x > 100 then ctx.expect(x <= 100).toBe(true) end
                    end)
                end)
            end, { propertyShrink = false })

            Assertions.Equals(disabledRun.status, "failed", "propertyShrink=false run failed")
            Assertions.Equals(disabledCalls, 1, "propertyShrink=false bypassed all replays including verification")
        end)

        DribbleSpec.test("suppresses speculative assertion events and preserves enclosing observer", function()
            local Expect = Ext.Require("Shared/DribbleSpec/Expect/Expect.lua")
            local outerEvents = {}
            local outerObserver = function(ev)
                table.insert(outerEvents, ev)
            end

            local run = RunnerHarness.Run(function(d)
                d.describe("verbose assertions", function()
                    d.property("shrinks cleanly", { runs = 10, seed = 7 }, function(ctx)
                        local x = ctx.draw(DribbleSpec.gen.int(0, 1000), "x")
                        if x > 10 then ctx.expect(x <= 10).toBe(true) end
                    end)
                end)
            end, { verbose = true })

            Assertions.Equals(run.status, "failed", "verbose run failed")
            local assertions = run.suites[1].tests[1].assertions or {}
            local failedEvents = 0
            for _, ev in ipairs(assertions) do
                if ev.status == "failed" then failedEvents = failedEvents + 1 end
            end
            Assertions.Equals(failedEvents, 1, "only the initial failing assertion is recorded in verbose events")

            Expect.SetAssertionObserver(outerObserver)
            local Property = Ext.Require("Shared/DribbleSpec/Property/Property.lua")
            -- Expects Property.Execute to raise a formatted failure report after shrinking.
            local ok = pcall(function()
                Property.Execute({
                    test = {
                        fullName = "observer-preserve",
                        metadata = { runs = 5, seed = 7 },
                        callback = function(ctx)
                            local x = ctx.draw(DribbleSpec.gen.int(0, 100), "x")
                            if x > 5 then ctx.expect(x <= 5).toBe(true) end
                        end,
                    },
                    options = {},
                    createAttemptContext = function()
                        local Sandbox = Ext.Require("Shared/DribbleSpec/Internal/Sandbox.lua")
                        return {
                            sandbox = Sandbox.Create(),
                            expect = Expect.Expect,
                        }
                    end,
                    withSuppressedAssertions = function(fn)
                        local prev = Expect.GetAssertionObserver()
                        Expect.SetAssertionObserver(nil)
                        -- Captures unexpected errors so the enclosing observer is restored before rethrowing.
                        local okInner, errInner = pcall(fn)
                        Expect.SetAssertionObserver(prev)
                        if not okInner then error(errInner, 0) end
                    end,
                })
            end)
            Assertions.Equals(ok, false, "property failed as expected")
            Assertions.Equals(Expect.GetAssertionObserver(), outerObserver, "enclosing observer preserved")
            Expect.SetAssertionObserver(nil)
        end)

        DribbleSpec.test("warns on nondeterminism and retains original evidence and failed status", function()
            local hitCount = 0
            local run = RunnerHarness.Run(function(d)
                d.describe("nondeterministic", function()
                    d.property("flaky once", { runs = 10, seed = 13 }, function(ctx)
                        local x = ctx.draw(DribbleSpec.gen.int(1, 500), "x")
                        hitCount = hitCount + 1
                        if hitCount == 1 then ctx.expect(x).toBe(-1) end
                    end)
                end)
            end)

            Assertions.Equals(run.status, "failed", "nondeterministic property still fails")
            local msg = run.suites[1].tests[1].error.message
            Assertions.Contains(msg, "nondeterminis", "nondeterminism warning present")
            Assertions.Contains(msg, "seed=13", "seed preserved")
            Assertions.Contains(msg, "attempt=1", "original attempt preserved")
            Assertions.Contains(msg, "Replay:", "replay hint preserved")
        end)

        DribbleSpec.test("flags nondeterminism when replay fails at same site with different error message", function()
            local calls = 0
            local run = RunnerHarness.Run(function(d)
                d.describe("nondeterministic message", function()
                    d.property("same site different error", { runs = 5, seed = 13, maxShrinks = 5 }, function(ctx)
                        ctx.draw(DribbleSpec.gen.int(1, 10), "x")
                        calls = calls + 1
                        error("dynamic failure #" .. tostring(calls))
                    end)
                end)
            end)

            Assertions.Equals(run.status, "failed", "property fails")
            local msg = run.suites[1].tests[1].error.message
            Assertions.Contains(msg, "nondeterminis", "nondeterminism warning present")
            Assertions.Contains(msg, "dynamic failure #1", "original error retained")
        end)
    end
)
