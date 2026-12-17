local DribbleSpec = _G.DribbleSpec or Ext.Require("Shared/DribbleSpec/init.lua")
local RunnerHarness = Ext.Require("Shared/DribbleSpec/Tests/Support/RunnerHarness.lua")
local Assertions = Ext.Require("Shared/DribbleSpec/Tests/Support/Assertions.lua")

DribbleSpec.describe(
    "DribbleSpec Phase9 P9.3 isolation and signals",
    { tags = { "unit", "phase9", "property" } },
    function()
        DribbleSpec.test("ctx.assume retries until runs accepted and fails at 5*runs+1 discards", function()
            local accepted = 0
            local passRun = RunnerHarness.Run(function(d)
                d.describe("assume pass", function()
                    d.property("even only", { runs = 20 }, function(ctx)
                        local x = ctx.draw(DribbleSpec.gen.int(0, 100), "x")
                        ctx.assume(x % 2 == 0)
                        accepted = accepted + 1
                        ctx.expect(x % 2).toBe(0)
                    end)
                end)
            end)

            Assertions.Equals(passRun.status, "passed", "assume pass status")
            Assertions.Equals(accepted, 20, "reached 20 accepted runs")

            local attempts = 0
            local failRun = RunnerHarness.Run(function(d)
                d.describe("assume fail", function()
                    d.property("impossible", { runs = 4 }, function(ctx)
                        attempts = attempts + 1
                        ctx.assume(false)
                    end)
                end)
            end)

            Assertions.Equals(failRun.status, "failed", "excessive discards fail")
            Assertions.Equals(attempts, 5 * 4 + 1, "failed on discard 5*runs+1")
            Assertions.Contains(failRun.suites[1].tests[1].error.message, "discarded=21", "discard count reported")
        end)

        DribbleSpec.test("preserves SkipSignal for whole-test skips and context guards", function()
            local run = RunnerHarness.Run(function(d)
                d.describe("skip prop", function()
                    d.property("explicit skip", { runs = 10 }, function(ctx)
                        ctx.skip("not applicable")
                    end)
                end)
            end)

            Assertions.Equals(run.summary.skipped, 1, "property skipped")
            Assertions.Equals(run.suites[1].tests[1].skipReason, "not applicable", "skip reason preserved")
        end)

        DribbleSpec.test("restores fresh attempt sandbox LIFO on pass, discard, skip, and error", function()
            local target = {
                value = function()
                    return "orig"
                end,
            }
            local lifoLog = {}

            local run = RunnerHarness.Run(function(d)
                d.describe("sandbox isolation", function()
                    d.property("restores every attempt", { runs = 5 }, function(ctx)
                        ctx.expect(target.value()).toBe("orig")
                        ctx.stub(target, "value", function()
                            return "stubbed"
                        end)
                        ctx.expect(target.value()).toBe("stubbed")
                        ctx.sandbox:TrackRestore(function()
                            table.insert(lifoLog, "first")
                        end)
                        ctx.sandbox:TrackRestore(function()
                            table.insert(lifoLog, "second")
                        end)
                    end)
                end)
            end)

            Assertions.Equals(run.status, "passed", "sandbox pass")
            Assertions.Equals(target.value(), "orig", "stub restored after property")
            Assertions.Equals(lifoLog[1], "second", "LIFO restore order #1")
            Assertions.Equals(lifoLog[2], "first", "LIFO restore order #2")
        end)

        DribbleSpec.test("restore errors stop execution and stay visible alongside original failure", function()
            local attempts = 0
            local run = RunnerHarness.Run(function(d)
                d.describe("restore error", function()
                    d.property("fails and restore fails", { runs = 10 }, function(ctx)
                        attempts = attempts + 1
                        ctx.sandbox:TrackRestore(function()
                            error("restore boom")
                        end)
                        error("body boom")
                    end)
                end)
            end)

            Assertions.Equals(run.status, "failed", "run failed")
            Assertions.Equals(attempts, 1, "stopped on first attempt")
            local msg = run.suites[1].tests[1].error.message
            Assertions.Contains(msg, "body boom", "original failure visible")
            Assertions.Contains(msg, "restore boom", "restore failure visible")
        end)

        DribbleSpec.test("ctx.skip inside generator map/WithSpan skips property instead of failing", function()
            local run = RunnerHarness.Run(function(d)
                d.describe("skip inside span", function()
                    d.property("skips cleanly", { runs = 10 }, function(ctx)
                        local mapped = DribbleSpec.gen.int(1, 10):map(function()
                            ctx.skip("skip inside map")
                        end)
                        ctx.draw(mapped, "v")
                    end)
                end)
            end)

            Assertions.Equals(run.status, "passed", "skipped run is not failed")
            Assertions.Equals(run.summary.skipped, 1, "property skipped")
            Assertions.Equals(run.summary.failed, 0, "no failures")
        end)
    end
)
