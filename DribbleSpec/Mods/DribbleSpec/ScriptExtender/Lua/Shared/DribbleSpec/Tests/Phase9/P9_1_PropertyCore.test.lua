local DribbleSpec = _G.DribbleSpec or Ext.Require("Shared/DribbleSpec/init.lua")
local RunnerHarness = Ext.Require("Shared/DribbleSpec/Tests/Support/RunnerHarness.lua")
local Assertions = Ext.Require("Shared/DribbleSpec/Tests/Support/Assertions.lua")

DribbleSpec.describe("DribbleSpec Phase9 P9.1 property core", { tags = { "unit", "phase9", "property" } }, function()
    DribbleSpec.test("runs 100 successful cases as one result and one hook pair", function()
        local beforeCount = 0
        local afterCount = 0
        local caseCount = 0

        local run = RunnerHarness.Run(function(d)
            d.describe("prop suite", function()
                d.beforeEach(function()
                    beforeCount = beforeCount + 1
                end)
                d.afterEach(function()
                    afterCount = afterCount + 1
                end)
                d.property("clamping is idempotent", function(ctx)
                    caseCount = caseCount + 1
                    local x = ctx.draw(DribbleSpec.gen.int(-200, 200), "x")
                    local function clamp(v)
                        return math.max(0, math.min(100, v))
                    end
                    ctx.expect(clamp(clamp(x))).toBe(clamp(x))
                end)
            end)
        end)

        Assertions.Equals(run.status, "passed", "run status")
        Assertions.Equals(run.summary.total, 1, "one test result")
        Assertions.Equals(run.summary.passed, 1, "one passed result")
        Assertions.Equals(beforeCount, 1, "beforeEach called once")
        Assertions.Equals(afterCount, 1, "afterEach called once")
        Assertions.Equals(caseCount, 100, "default 100 runs executed")
    end)

    DribbleSpec.test(
        "supports property.skip, property.only, tags, name filter, failFast, and quiet counting",
        function()
            local executed = {}

            local onlyRun = RunnerHarness.Run(function(d)
                d.describe("focus suite", function()
                    d.property("unfocused", { runs = 5 }, function()
                        table.insert(executed, "unfocused")
                    end)
                    d.property.only("focused", { runs = 5 }, function()
                        table.insert(executed, "focused")
                    end)
                    d.property.skip("skipped", { runs = 5 }, function()
                        table.insert(executed, "skipped")
                    end)
                end)
            end)

            Assertions.Equals(onlyRun.summary.total, 3, "three entries")
            Assertions.Equals(onlyRun.summary.passed, 1, "only focused passed")
            Assertions.Equals(onlyRun.summary.skipped, 2, "two skipped")
            Assertions.Equals(#executed, 5, "focused ran 5 times")

            local failFastRun = RunnerHarness.Run(function(d)
                d.describe("ff suite", { tags = { "ff" } }, function()
                    d.property("first fails", { runs = 10 }, function()
                        error("boom")
                    end)
                    d.property("second skipped by failFast", { runs = 10 }, function()
                        table.insert(executed, "second")
                    end)
                end)
                d.describe("other suite", { tags = { "ff" } }, function()
                    d.property("filtered out by namePattern", { runs = 10 }, function()
                        table.insert(executed, "other")
                    end)
                end)
            end, { failFast = true, tags = { "ff" }, namePattern = "ff suite" })

            Assertions.Equals(failFastRun.status, "failed", "failFast run failed")
            Assertions.Equals(failFastRun.summary.total, 1, "stopped after first failure")
            Assertions.Equals(failFastRun.summary.failed, 1, "one failed")
        end
    )

    DribbleSpec.test("same name and seed reproduce draws even when filtered or reordered", function()
        local firstDraws = {}
        local secondDraws = {}

        RunnerHarness.Run(function(d)
            d.describe("det suite", function()
                d.property("other", { runs = 10 }, function(ctx)
                    ctx.draw(DribbleSpec.gen.int(0, 1000))
                end)
                d.property("target", { runs = 15 }, function(ctx)
                    table.insert(firstDraws, ctx.draw(DribbleSpec.gen.int(-1000, 1000), "n"))
                end)
            end)
        end)

        RunnerHarness.Run(function(d)
            d.describe("det suite", function()
                d.property("other", { runs = 10 }, function()
                    error("should be filtered out by namePattern")
                end)
                d.property("target", { runs = 15 }, function(ctx)
                    table.insert(secondDraws, ctx.draw(DribbleSpec.gen.int(-1000, 1000), "n"))
                end)
            end)
        end, { namePattern = "target" })

        Assertions.Equals(#firstDraws, 15, "first draw count")
        Assertions.Equals(#secondDraws, 15, "second draw count")
        for i = 1, 15 do
            Assertions.Equals(firstDraws[i], secondDraws[i], "draw " .. tostring(i))
        end
    end)

    DribbleSpec.test("supports explicit seed 0 and rejects invalid options before executing cases", function()
        local ran = 0
        local seedZeroA = {}
        local seedZeroB = {}

        RunnerHarness.Run(function(d)
            d.describe("seed zero A", function()
                d.property("p1", { runs = 5, seed = 0 }, function(ctx)
                    table.insert(seedZeroA, ctx.draw(DribbleSpec.gen.int(0, 100000)))
                end)
            end)
        end)

        RunnerHarness.Run(function(d)
            d.describe("seed zero B", function()
                d.property("p2", { runs = 5, seed = 0 }, function(ctx)
                    table.insert(seedZeroB, ctx.draw(DribbleSpec.gen.int(0, 100000)))
                end)
            end)
        end)

        for i = 1, 5 do
            Assertions.Equals(seedZeroA[i], seedZeroB[i], "explicit seed 0 pins effective seed")
        end

        local invalidRun = RunnerHarness.Run(function(d)
            d.describe("invalid opts", function()
                d.property("zero runs", { runs = 0 }, function()
                    ran = ran + 1
                end)
                d.property("negative seed", { seed = -1 }, function()
                    ran = ran + 1
                end)
                d.property("overflow seed", { seed = 0x80000000 }, function()
                    ran = ran + 1
                end)
            end)
        end)

        Assertions.Equals(ran, 0, "no cases executed on invalid options")
        Assertions.Equals(invalidRun.summary.failed, 3, "all three invalid properties failed")
    end)

    DribbleSpec.test("emits reproduction details and snapshotted draws on first failure", function()
        local run = RunnerHarness.Run(function(d)
            d.describe("fail report", function()
                d.property("fails on attempt", { runs = 20, seed = 42 }, function(ctx)
                    local tbl = ctx.draw(DribbleSpec.gen.constant({ a = 1 }), "input")
                    local n = ctx.draw(DribbleSpec.gen.int(1, 10))
                    tbl.a = 999
                    if n >= 1 then ctx.expect(n).toBe(-1) end
                end)
            end)
        end)

        Assertions.Equals(run.status, "failed", "run failed")
        local msg = run.suites[1].tests[1].error.message
        Assertions.Contains(msg, "seed=42", "effective seed in report")
        Assertions.Contains(msg, "attempt=1", "1-based attempt in report")
        Assertions.Contains(msg, "accepted=0", "accepted count in report")
        Assertions.Contains(msg, "discarded=0", "discarded count in report")
        Assertions.Contains(msg, "input={a=1}", "snapshotted draw before mutation")
        Assertions.Contains(msg, "#2=", "unlabeled draw numbered")
    end)

    DribbleSpec.test("pins SplitMix64 PRNG sequence and FNV-1a seed derivation", function()
        local Random = Ext.Require("Shared/DribbleSpec/Property/Random.lua")
        local seed = Random.DeriveSeed(0, "suite::prop")
        Assertions.Equals(seed >= 0 and seed <= 0x7fffffff, true, "31-bit nonnegative seed")
        Assertions.Equals(Random.DeriveSeed(0, "suite::prop"), seed, "deterministic derivation")

        local rngA = Random.Create(0)
        local rngB = Random.Create(0)
        local seq = { rngA:NextU64(), rngA:NextU64(), rngA:NextU64() }
        Assertions.Equals(seq[1], rngB:NextU64(), "repeatable u64 #1")
        Assertions.Equals(seq[2], rngB:NextU64(), "repeatable u64 #2")
        Assertions.Equals(seq[3], rngB:NextU64(), "repeatable u64 #3")
    end)

    DribbleSpec.test("rejects non-finite and out-of-range float integers across property validators", function()
        local Random = Ext.Require("Shared/DribbleSpec/Property/Random.lua")
        local Source = Ext.Require("Shared/DribbleSpec/Property/Source.lua")

        local badValues = { math.huge, -math.huge, 0 / 0, 1e20 }
        local rng = Random.Create(1)
        local src = Source.FromRng(rng)
        for _, bad in ipairs(badValues) do
            -- Expected validation error for non-finite or out-of-range float bound.
            Assertions.Equals(pcall(rng.NextInt, rng, bad), false, "Rng:NextInt rejects " .. tostring(bad))
            -- Expected validation error for non-finite or out-of-range float bound.
            Assertions.Equals(pcall(src.Choice, src, bad), false, "Source:Choice rejects " .. tostring(bad))
        end

        local invalidRun = RunnerHarness.Run(function(d)
            d.describe("non-finite property options", function()
                d.property("huge runs", { runs = math.huge }, function() end)
                d.property("out of range runs", { runs = 1e20 }, function() end)
                d.property("huge maxShrinks", { maxShrinks = math.huge }, function() end)
                d.property("out of range maxShrinks", { maxShrinks = 1e20 }, function() end)
            end)
        end)
        Assertions.Equals(invalidRun.summary.failed, 4, "all four non-finite/out-of-range option properties failed")
    end)
end)
