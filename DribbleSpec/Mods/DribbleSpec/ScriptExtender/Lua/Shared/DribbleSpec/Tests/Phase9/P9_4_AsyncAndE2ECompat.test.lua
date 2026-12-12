local DribbleSpec = _G.DribbleSpec or Ext.Require("Shared/DribbleSpec/init.lua")
local RunnerHarness = Ext.Require("Shared/DribbleSpec/Tests/Support/RunnerHarness.lua")
local Assertions = Ext.Require("Shared/DribbleSpec/Tests/Support/Assertions.lua")

DribbleSpec.describe(
    "DribbleSpec Phase9 P9.4 async and E2E compatibility",
    { tags = { "unit", "phase9", "property" } },
    function()
        DribbleSpec.test("rejects nextTick, waitUntil, and waitForEvent synchronously and restores doubles", function()
            local target = {
                ping = function()
                    return "orig"
                end,
            }
            local predicateCalled = false

            local run = RunnerHarness.Run(function(d)
                d.describe("forbidden waits", function()
                    d.property("rejects nextTick", { runs = 5 }, function(ctx)
                        ctx.stub(target, "ping", function()
                            return "stub"
                        end)
                        ctx.nextTick()
                    end)
                    d.property("rejects waitUntil even when predicate would be true", { runs = 5 }, function(ctx)
                        ctx.stub(target, "ping", function()
                            return "stub"
                        end)
                        ctx.waitUntil(function()
                            predicateCalled = true
                            return true
                        end, { timeoutTicks = 1 })
                    end)
                    d.property("rejects waitForEvent", { runs = 5 }, function(ctx)
                        ctx.stub(target, "ping", function()
                            return "stub"
                        end)
                        ctx.waitForEvent("FakeEvent", { timeoutTicks = 1 })
                    end)
                end)
            end)

            Assertions.Equals(run.status, "failed", "forbidden waits failed")
            Assertions.Equals(run.summary.failed, 3, "all three waits failed")
            Assertions.Equals(predicateCalled, false, "waitUntil rejected before predicate evaluation")
            Assertions.Equals(target.ping(), "orig", "doubles restored after forbidden wait")
            for i = 1, 3 do
                Assertions.Contains(run.suites[1].tests[i].error.message, "D.test", "points user to D.test")
            end
        end)

        DribbleSpec.test("omits fixture spawning from property case context", function()
            local hasFixture = nil
            local run = RunnerHarness.Run(function(d)
                d.describe("no fixture", function()
                    d.property("check fixture", { runs = 1 }, function(ctx)
                        hasFixture = ctx.fixture ~= nil
                    end)
                end)
            end)

            Assertions.Equals(run.status, "passed", "passed")
            Assertions.Equals(hasFixture, false, "ctx.fixture is nil in property case")
        end)

        DribbleSpec.test("mixed suite with waiting test, waiting hooks, and property finishes in order", function()
            local order = {}
            local completedCount = 0

            local run = RunnerHarness.Run(function(d)
                d.describe("mixed async suite", function()
                    d.beforeEach(function(ctx)
                        ctx.nextTick()
                        table.insert(order, "before:" .. ctx.meta.testName)
                    end)
                    d.afterEach(function(ctx)
                        ctx.nextTick()
                        table.insert(order, "after:" .. ctx.meta.testName)
                    end)
                    d.test("waiting test", function(ctx)
                        ctx.nextTick()
                        table.insert(order, "body:waiting test")
                    end)
                    d.property("sync property", { runs = 5 }, function(ctx)
                        local n = ctx.draw(DribbleSpec.gen.int(0, 10))
                        ctx.expect(n >= 0).toBe(true)
                    end)
                end)
            end, {
                onComplete = function()
                    completedCount = completedCount + 1
                end,
            })

            Assertions.Equals(run.status, "passed", "mixed suite passed")
            Assertions.Equals(run.summary.total, 2, "two tests in mixed suite")
            Assertions.Equals(completedCount, 1, "one final completion")
            Assertions.Equals(
                table.concat(order, ","),
                "before:waiting test,body:waiting test,after:waiting test,before:sync property,after:sync property",
                "execution order preserved"
            )
        end)
    end
)
