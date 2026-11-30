local DribbleSpec = _G.DribbleSpec or Ext.Require("Shared/DribbleSpec/init.lua")
local Assertions = Ext.Require("Shared/DribbleSpec/Tests/Support/Assertions.lua")
local RunnerHarness = Ext.Require("Shared/DribbleSpec/Tests/Support/RunnerHarness.lua")

DribbleSpec.describe("DribbleSpec Phase2 P2.1 name filtering", { tags = { "unit", "phase2", "filter" } }, function()
    DribbleSpec.test("matches fullName by plain substring, case-insensitive", function()
        local trace = {}

        local run = RunnerHarness.Run(function(dsl)
            dsl.describe("Alpha Suite", function()
                dsl.test("First Case", function()
                    table.insert(trace, "first")
                end)

                dsl.test("Second Needle", function()
                    table.insert(trace, "second")
                end)
            end)

            dsl.describe("Beta Suite", function()
                dsl.test("Never selected", function()
                    table.insert(trace, "beta")
                end)
            end)
        end, {
            namePattern = "sUiTe SeCoNd",
        })

        Assertions.Equals(run.status, "passed", "run status")
        Assertions.Equals(run.summary.passed, 1, "passed count")
        Assertions.Equals(run.summary.failed, 0, "failed count")
        Assertions.Equals(run.summary.skipped, 0, "skipped count")
        Assertions.Equals(run.summary.total, 1, "total count")

        Assertions.Equals(table.concat(trace, "|"), "second", "executed tests")
        Assertions.Equals(#run.suites, 1, "selected suite count")
        local suite = run.suites[1]
        Assertions.Equals(#suite.tests, 1, "selected tests count")
        Assertions.Equals(suite.tests[1].fullName, "Alpha Suite Second Needle", "selected fullName")
    end)

    DribbleSpec.test("fails the run with a message when no test is selected", function()
        local run = RunnerHarness.Run(function(dsl)
            dsl.describe("Alpha Suite", function()
                dsl.test("First Case", function() end)
            end)
        end, {
            namePattern = "no such test",
        })

        Assertions.Equals(run.status, "failed", "run status")
        Assertions.Equals(run.summary.total, 0, "total count")
        Assertions.Equals(#run.warnings, 1, "warning count")
        Assertions.Contains(run.warnings[1], "No tests selected", "warning text")
    end)

    DribbleSpec.test("rejoins a quoted name that the console split on spaces", function()
        local options = DribbleSpec._internal.parseOptions({ "mcm_d", "--name", '"LeftPane', "mod", 'menu"', "--fail-fast" })

        Assertions.Equals(options.namePattern, "LeftPane mod menu", "name pattern")
        Assertions.Equals(options.failFast, true, "option after the quoted value")
    end)

    DribbleSpec.test("rejoins a quoted tag and keeps a single-token quoted value", function()
        local options = DribbleSpec._internal.parseOptions({ "d", "--tag", "'slow", "path'", "--name", '"one"' })

        Assertions.Equals(options.tags[1], "slow path", "tag")
        Assertions.Equals(options.namePattern, "one", "name pattern")
    end)

    DribbleSpec.test("keeps later options after an unterminated quote", function()
        local options = DribbleSpec._internal.parseOptions({ "d", "--name", '"foo', "--fail-fast" })

        Assertions.Equals(options.namePattern, '"foo', "name pattern")
        Assertions.Equals(options.failFast, true, "option after the unterminated quote")
    end)
end)
