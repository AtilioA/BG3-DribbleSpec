local DribbleSpec = _G.DribbleSpec or Ext.Require("Shared/DribbleSpec/init.lua")
local Assertions = Ext.Require("Shared/DribbleSpec/Tests/Support/Assertions.lua")

local ASYNC_SUITE_NAME = "p8.2 consumer async suite"
---@type string[]
local asyncCleanupPhases = {}

DribbleSpec.describe("DribbleSpec Phase8 P8.2 RegisterTestGlobals", { tags = { "unit", "phase8", "consumer" } },
    function()
        DribbleSpec.test("framework RegisterTestGlobals entrypoints are available", function()
            Assertions.Equals(type(rawget(_G, "RegisterTestGlobals")), "function", "global register function")
            Assertions.Equals(type(DribbleSpec.RegisterTestGlobals), "function", "DribbleSpec register function")
        end)

        DribbleSpec.test("RegisterTestGlobals adds public symbols into target namespace", function()
            local target = RegisterTestGlobals()

            Assertions.Equals(type(target.describe), "function", "describe exposed")
            Assertions.Equals(type(target.test), "table", "test exposed")
            Assertions.Equals(type(target.it), "table", "it exposed")
            Assertions.Equals(type(target.beforeAll), "function", "beforeAll exposed")
            Assertions.Equals(type(target.afterAll), "function", "afterAll exposed")
            Assertions.Equals(type(target.expect), "function", "expect exposed")
            Assertions.Equals(type(target.entityRef), "function", "entityRef exposed")
            Assertions.Equals(type(target.property), "table", "property exposed")
            Assertions.Equals(type(target.gen), "table", "gen exposed")
            Assertions.Equals(type(target.stateful), "function", "stateful exposed")
            Assertions.Equals(type(target.RegisterTestGlobals), "function", "RegisterTestGlobals exposed")
            Assertions.Equals(type(target.RunMine), "function", "RunMine exposed")
        end)

        DribbleSpec.test("RegisterTestGlobals returns fresh table snapshots", function()
            local first = RegisterTestGlobals()
            local second = RegisterTestGlobals()

            Assertions.Equals(first.describe == second.describe, false, "describe wrapper isolation")
            Assertions.Equals(first.test == second.test, false, "test wrapper isolation")
            Assertions.Equals(first == second, false, "separate export tables")
        end)

        DribbleSpec.test("RegisterTestGlobals options inject owner and global tags into describe/test/property", function()
            local originalDescribe = DribbleSpec.describe
            local originalTest = DribbleSpec.test
            local originalProperty = DribbleSpec.property
            local capturedDescribeMetadata = nil
            local capturedTestMetadata = nil
            local capturedPropertyMetadata = nil
            local capturedPropertySkipMetadata = nil
            local capturedPropertyOnlyMetadata = nil

            local ok, err = xpcall(function()
                DribbleSpec.describe = function(_, metadata)
                    capturedDescribeMetadata = metadata
                end

                DribbleSpec.test = setmetatable({
                    skip = function(_, metadata)
                        capturedTestMetadata = metadata
                    end,
                    only = function(_, metadata)
                        capturedTestMetadata = metadata
                    end,
                }, {
                    __call = function(_, _, metadata)
                        capturedTestMetadata = metadata
                    end,
                })

                DribbleSpec.property = setmetatable({
                    skip = function(_, metadata)
                        capturedPropertySkipMetadata = metadata
                    end,
                    only = function(_, metadata)
                        capturedPropertyOnlyMetadata = metadata
                    end,
                }, {
                    __call = function(_, _, metadata)
                        capturedPropertyMetadata = metadata
                    end,
                })

                local exports = RegisterTestGlobals({
                    ownerModuleUUID = "mod-owner-1",
                    globalTags = { "consumer", "smoke" },
                })

                exports.describe("wrapped suite", function()
                end)
                exports.test("wrapped test", function()
                end)
                exports.property("wrapped property", function()
                end)
                exports.property.skip("wrapped property skip", function()
                end)
                exports.property.only("wrapped property only", function()
                end)

                Assertions.Equals(capturedDescribeMetadata.ownerModuleUUID, "mod-owner-1", "describe owner metadata")
                Assertions.Equals(capturedTestMetadata.ownerModuleUUID, "mod-owner-1", "test owner metadata")
                Assertions.Equals(capturedPropertyMetadata.ownerModuleUUID, "mod-owner-1", "property owner metadata")
                Assertions.Equals(capturedPropertySkipMetadata.ownerModuleUUID, "mod-owner-1", "property.skip owner metadata")
                Assertions.Equals(capturedPropertyOnlyMetadata.ownerModuleUUID, "mod-owner-1", "property.only owner metadata")
                Assertions.Equals(type(capturedDescribeMetadata.tags), "table", "describe tags table")
                Assertions.Equals(type(capturedTestMetadata.tags), "table", "test tags table")
                Assertions.Equals(capturedDescribeMetadata.tags[1], "consumer", "describe first tag")
                Assertions.Equals(capturedDescribeMetadata.tags[2], "smoke", "describe second tag")
                Assertions.Equals(capturedTestMetadata.tags[1], "consumer", "test first tag")
                Assertions.Equals(capturedTestMetadata.tags[2], "smoke", "test second tag")
                Assertions.Equals(capturedPropertyMetadata.tags[1], "consumer", "property first tag")
                Assertions.Equals(capturedPropertyMetadata.tags[2], "smoke", "property second tag")
                Assertions.Equals(capturedPropertySkipMetadata.tags[1], "consumer", "property.skip first tag")
                Assertions.Equals(capturedPropertyOnlyMetadata.tags[1], "consumer", "property.only first tag")
            end, debug.traceback)

            DribbleSpec.describe = originalDescribe
            DribbleSpec.test = originalTest
            DribbleSpec.property = originalProperty

            if not ok then
                error(err)
            end
        end)

        DribbleSpec.test("RegisterTestGlobals exports RunMine with ownerModuleUUID option", function()
            local exports = RegisterTestGlobals({ ownerModuleUUID = "mod-owner-2" })
            local run = exports.RunMine()

            Assertions.Equals(type(exports.RunMine), "function", "RunMine export")
            Assertions.Equals(run.options.ownerModuleUUID, "mod-owner-2", "run owner option")
        end)

        DribbleSpec.test("beforeRun cleanup runs after the last test of a run that waits", function(ctx)
            -- consumerRunHooks keeps the first beforeRun per owner, so the closures read this file-level table.
            asyncCleanupPhases = {}
            local exports = RegisterTestGlobals({
                ownerModuleUUID = "mod-owner-async-cleanup",
                beforeRun = function()
                    return function()
                        table.insert(asyncCleanupPhases, "cleanup")
                    end
                end,
            })
            exports.describe(ASYNC_SUITE_NAME, function()
                exports.test("waits", function(inner)
                    inner.nextTick()
                    table.insert(asyncCleanupPhases, "test end")
                end)
            end)
            -- Remove the suite so later runs in this session do not select it.
            ctx.sandbox:TrackRestore(function()
                local roots = DribbleSpec.GetRegistry()._rootSuites
                for i = #roots, 1, -1 do
                    if roots[i].name == ASYNC_SUITE_NAME then
                        table.remove(roots, i)
                    end
                end
            end)

            exports.RunMine({
                onComplete = function()
                    table.insert(asyncCleanupPhases, "onComplete")
                end,
            })

            Assertions.Equals(table.concat(asyncCleanupPhases, ","), "test end,cleanup,onComplete", "phase order")
        end)

        DribbleSpec.test("a throwing beforeRun cleanup still delivers onComplete", function()
            local completed = nil
            local exports = RegisterTestGlobals({
                ownerModuleUUID = "mod-owner-throwing-cleanup",
                beforeRun = function()
                    return function()
                        error("p8.2 cleanup boom")
                    end
                end,
            })

            -- The expected cleanup error, raised after onComplete.
            local ok, err = pcall(exports.RunMine, {
                onComplete = function(run)
                    completed = run
                end,
            })

            Assertions.Equals(ok, false, "cleanup error raised")
            Assertions.Contains(tostring(err), "p8.2 cleanup boom", "cleanup error")
            Assertions.Equals(type(completed), "table", "onComplete called")
            Assertions.Contains(completed.warnings[#completed.warnings], "p8.2 cleanup boom", "cleanup warning")
        end)

        DribbleSpec.test("RegisterTestGlobals runs beforeRun cleanup around RunMine", function()
            local phases = {}
            local receivedOptions = nil
            local exports = RegisterTestGlobals({
                ownerModuleUUID = "mod-owner-before-run",
                beforeRun = function(options)
                    receivedOptions = options
                    table.insert(phases, "before")
                    return function()
                        table.insert(phases, "after")
                    end
                end,
            })

            exports.RunMine({ verbose = true })

            Assertions.Equals(receivedOptions.ownerModuleUUID, "mod-owner-before-run", "hook owner")
            Assertions.Equals(receivedOptions.verbose, true, "hook run options")
            Assertions.Equals(phases[1], "before", "beforeRun phase")
            Assertions.Equals(phases[2], "after", "cleanup phase")
        end)
    end)
