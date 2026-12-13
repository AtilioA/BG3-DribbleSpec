local DribbleSpec = _G.DribbleSpec or Ext.Require("Shared/DribbleSpec/init.lua")
local RunnerHarness = Ext.Require("Shared/DribbleSpec/Tests/Support/RunnerHarness.lua")
local Assertions = Ext.Require("Shared/DribbleSpec/Tests/Support/Assertions.lua")
local Options = Ext.Require("Shared/DribbleSpec/Runner/Options.lua")
local ConsoleIO = Ext.Require("Shared/DribbleSpec/Internal/ConsoleIO.lua")
local ConsoleReporter = Ext.Require("Shared/DribbleSpec/Reporters/ConsoleReporter.lua")
local ServerRunChannel = Ext.Require("Shared/DribbleSpec/Runtime/ServerRunChannel.lua")
local ExecutionRouter = Ext.Require("Shared/DribbleSpec/Runtime/ExecutionRouter.lua")

---@param fn function
---@param label string
local function assertThrows(fn, label)
    -- Expects invalid option input to raise an error.
    local ok = pcall(fn)
    Assertions.Equals(ok, false, label .. " should throw")
end

DribbleSpec.describe(
    "DribbleSpec Phase9 P9.7 CLI and mutation controls",
    { tags = { "unit", "phase9", "property" } },
    function()
        DribbleSpec.test("parses and normalizes valid --seed, --runs, and propertyShrink options", function()
            local parsedZero = Options.ParseArgs({ "--seed", "0", "--runs", "1" })
            Assertions.Equals(parsedZero.seed, 0, "seed 0 preserved")
            Assertions.Equals(parsedZero.runs, 1, "runs 1 preserved")
            Assertions.Equals(parsedZero.propertyShrink, true, "propertyShrink default true")

            local parsedMax = Options.ParseArgs({ "--seed", "2147483647", "--runs", "25" })
            Assertions.Equals(parsedMax.seed, 2147483647, "max 31-bit seed")
            Assertions.Equals(parsedMax.runs, 25, "runs 25")

            local parsedRandom = Options.ParseArgs({ "--seed", "random" })
            Assertions.Equals(parsedRandom.seed, "random", "random seed token")

            local prog = Options.Normalize({ seed = 0, runs = 10, propertyShrink = false })
            Assertions.Equals(prog.seed, 0, "programmatic seed 0")
            Assertions.Equals(prog.runs, 10, "programmatic runs 10")
            Assertions.Equals(prog.propertyShrink, false, "explicit propertyShrink false preserved")

            local normalizedTwice =
                Options.Normalize(Options.Normalize({ seed = 42, runs = 5, propertyShrink = false }))
            Assertions.Equals(normalizedTwice.seed, 42, "seed stable across normalization")
            Assertions.Equals(normalizedTwice.runs, 5, "runs stable across normalization")
            Assertions.Equals(normalizedTwice.propertyShrink, false, "propertyShrink stable across normalization")
        end)

        DribbleSpec.test(
            "rejects missing, fractional, negative, out-of-range, or malformed seed/runs/propertyShrink",
            function()
                local badArgs = {
                    { { "--seed" }, "missing --seed" },
                    { { "--seed", "" }, "empty --seed" },
                    { { "--seed", "-1" }, "negative --seed" },
                    { { "--seed", "1.5" }, "fractional --seed" },
                    { { "--seed", "2147483648" }, "out-of-range --seed" },
                    { { "--seed", "abc" }, "malformed --seed" },
                    { { "--runs" }, "missing --runs" },
                    { { "--runs", "0" }, "zero --runs" },
                    { { "--runs", "-5" }, "negative --runs" },
                    { { "--runs", "2.5" }, "fractional --runs" },
                    { { "--runs", "abc" }, "malformed --runs" },
                }
                for _, entry in ipairs(badArgs) do
                    assertThrows(function()
                        Options.ParseArgs(entry[1])
                    end, entry[2])
                end

                local badOpts = {
                    { { seed = -1 }, "negative programmatic seed" },
                    { { seed = 1.5 }, "fractional programmatic seed" },
                    { { seed = 2147483648 }, "out-of-range programmatic seed" },
                    { { seed = "nope" }, "invalid programmatic seed string" },
                    { { seed = true }, "boolean programmatic seed" },
                    { { runs = 0 }, "zero programmatic runs" },
                    { { runs = -2 }, "negative programmatic runs" },
                    { { runs = 1.5 }, "fractional programmatic runs" },
                    { { runs = "10" }, "string programmatic runs" },
                    { { propertyShrink = "false" }, "non-boolean propertyShrink" },
                }
                for _, entry in ipairs(badOpts) do
                    assertThrows(function()
                        Options.Normalize(entry[1])
                    end, entry[2])
                end
            end
        )

        DribbleSpec.test("applies run-level runs precedence without changing ordinary test counts", function()
            local propCases = 0
            local ordinaryCases = 0

            local run = RunnerHarness.Run(function(d)
                d.describe("precedence suite", function()
                    d.test("ordinary test", function()
                        ordinaryCases = ordinaryCases + 1
                    end)
                    d.property("prop with own runs", { runs = 20 }, function(ctx)
                        propCases = propCases + 1
                        ctx.draw(DribbleSpec.gen.int(0, 10), "x")
                    end)
                end)
            end, { runs = 7 })

            Assertions.Equals(run.status, "passed", "run passed")
            Assertions.Equals(ordinaryCases, 1, "ordinary test ran once")
            Assertions.Equals(propCases, 7, "run-level runs overrides property-level runs")
        end)

        DribbleSpec.test("pinned property seed produces identical draws under different run bases", function()
            local function collectDraws(runSeed)
                local draws = {}
                RunnerHarness.Run(function(d)
                    d.describe("pinned suite", function()
                        d.property("pinned prop", { seed = 1337, runs = 5 }, function(ctx)
                            table.insert(draws, ctx.draw(DribbleSpec.gen.int(0, 10000), "x"))
                        end)
                    end)
                end, { seed = runSeed })
                return table.concat(draws, ",")
            end

            local a = collectDraws(0)
            local b = collectDraws(42)
            local c = collectDraws(99999)
            Assertions.Equals(a, b, "base 0 vs 42")
            Assertions.Equals(a, c, "base 0 vs 99999")
        end)

        DribbleSpec.test(
            "resolves random base once, reports numeric base on success, and replays deterministically",
            function()
                local firstDraws = {}
                local run = RunnerHarness.Run(function(d)
                    d.describe("random suite", function()
                        d.property("draws values", { runs = 6 }, function(ctx)
                            table.insert(firstDraws, ctx.draw(DribbleSpec.gen.int(0, 100000), "x"))
                        end)
                    end)
                end, { seed = "random" })

                Assertions.Equals(run.status, "passed", "random run passed")
                Assertions.Equals(type(run.options.seed), "number", "resolved to numeric seed")
                Assertions.Equals(run.options.seed >= 0 and run.options.seed <= 0x7fffffff, true, "31-bit seed range")

                local output = table.concat(ConsoleReporter.BuildLines(run), "\n")
                local seedMatches = 0
                for _ in string.gmatch(output, "Seed:") do
                    seedMatches = seedMatches + 1
                end
                Assertions.Equals(seedMatches, 1, "numeric base printed once on success")
                Assertions.Contains(output, tostring(run.options.seed), "printed seed matches resolved base")

                local replayDraws = {}
                RunnerHarness.Run(function(d)
                    d.describe("random suite", function()
                        d.property("draws values", { runs = 6 }, function(ctx)
                            table.insert(replayDraws, ctx.draw(DribbleSpec.gen.int(0, 100000), "x"))
                        end)
                    end)
                end, { seed = run.options.seed })

                Assertions.Equals(
                    table.concat(replayDraws, ","),
                    table.concat(firstDraws, ","),
                    "numeric replay matches"
                )
            end
        )

        DribbleSpec.test(
            "exposes resolved property controls via ctx.runOptions without exposing mutable internals",
            function()
                local seenTestOpts = nil
                local seenPropOpts = {}

                local run = RunnerHarness.Run(function(d)
                    d.describe("ctx runOptions suite", function()
                        d.test("mutates its own runOptions snapshot", function(ctx)
                            seenTestOpts = {
                                seed = ctx.runOptions.seed,
                                runs = ctx.runOptions.runs,
                                propertyShrink = ctx.runOptions.propertyShrink,
                                hasOnComplete = ctx.runOptions.onComplete ~= nil,
                                hasDisallowWait = ctx.runOptions.disallowWait ~= nil,
                            }
                            ctx.runOptions.seed = 999999
                            ctx.runOptions.runs = 1
                            ctx.runOptions.propertyShrink = true
                        end)
                        d.property("sees unmutated resolved controls", { runs = 2 }, function(ctx)
                            table.insert(seenPropOpts, {
                                seed = ctx.runOptions.seed,
                                runs = ctx.runOptions.runs,
                                propertyShrink = ctx.runOptions.propertyShrink,
                            })
                            ctx.runOptions.seed = 888888
                        end)
                    end)
                end, { seed = 77, runs = 3, propertyShrink = false, onComplete = function() end })

                Assertions.Equals(run.status, "passed", "run passed")
                Assertions.Equals(seenTestOpts.seed, 77, "test sees seed 77")
                Assertions.Equals(seenTestOpts.runs, 3, "test sees runs 3")
                Assertions.Equals(seenTestOpts.propertyShrink, false, "test sees propertyShrink false")
                Assertions.Equals(seenTestOpts.hasOnComplete, false, "onComplete not exposed")
                Assertions.Equals(seenTestOpts.hasDisallowWait, false, "disallowWait not exposed")
                Assertions.Equals(#seenPropOpts, 3, "property ran 3 times")
                Assertions.Equals(seenPropOpts[1].seed, 77, "attempt 1 sees seed 77")
                Assertions.Equals(seenPropOpts[2].seed, 77, "attempt 2 unaffected by attempt 1 mutation")
                Assertions.Equals(seenPropOpts[2].propertyShrink, false, "attempt 2 sees propertyShrink false")
            end
        )

        DribbleSpec.test("help topics and overview cover --seed and --runs aligned with parsing", function()
            local parsedSeedHelp = Options.ParseArgs({ "--help", "seed" })
            Assertions.Equals(parsedSeedHelp.help, true, "help flag")
            Assertions.Equals(parsedSeedHelp.helpTopic, "seed", "seed topic")

            local parsedRunsHelp = Options.ParseArgs({ "--help", "--runs" })
            Assertions.Equals(parsedRunsHelp.help, true, "help flag")
            Assertions.Equals(parsedRunsHelp.helpTopic, "runs", "runs topic")

            local overviewLines = {}
            ConsoleIO.PrintHelp(function(line)
                table.insert(overviewLines, line)
            end)
            local overview = table.concat(overviewLines, "\n")
            Assertions.Contains(overview, "--seed", "overview mentions --seed")
            Assertions.Contains(overview, "--runs", "overview mentions --runs")

            local seedLines = {}
            ConsoleIO.PrintHelp(function(line)
                table.insert(seedLines, line)
            end, "seed")
            local seedHelp = table.concat(seedLines, "\n")
            Assertions.Contains(seedHelp, "Topic: seed", "seed topic heading")
            Assertions.Contains(seedHelp, "random", "seed topic mentions random")

            local runsLines = {}
            ConsoleIO.PrintHelp(function(line)
                table.insert(runsLines, line)
            end, "runs")
            local runsHelp = table.concat(runsLines, "\n")
            Assertions.Contains(runsHelp, "Topic: runs", "runs topic heading")
            Assertions.Contains(runsHelp, "--runs", "runs topic mentions --runs")
        end)

        DribbleSpec.test("ServerRunChannel forwards only serializable controls and keeps disallowWait", function()
            local sentPayload = nil
            local capturedHandler = nil
            local serverSeenOptions = nil
            local previousFlag = rawget(_G, "__DRIBBLESPEC_SERVER_RUN_HANDLER_REGISTERED")
            rawset(_G, "__DRIBBLESPEC_SERVER_RUN_HANDLER_REGISTERED", nil)

            local channel = ServerRunChannel.Create({
                moduleUUID = ModuleUUID,
                options = Options,
                runLocal = function(opts)
                    serverSeenOptions = opts
                    return { status = "passed", options = opts }
                end,
                printWarning = function() end,
                isServer = function()
                    return true
                end,
                createChannel = function()
                    return {
                        RequestToServer = function(_, payload, reply)
                            sentPayload = payload
                            reply(capturedHandler(payload, nil))
                        end,
                        SetRequestHandler = function(_, handler)
                            capturedHandler = handler
                        end,
                    }
                end,
            }, "DribbleSpec_RunServer_P9_7")

            channel.RegisterServerRunHandler()
            local replyResult = nil
            channel.RequestServerRun({
                context = "server",
                seed = 123,
                runs = 15,
                maxShrinks = 0,
                propertyShrink = false,
                ownerModuleUUID = "owner-uuid-1",
                onComplete = function() end,
            }, function(resp)
                replyResult = resp
            end)
            rawset(_G, "__DRIBBLESPEC_SERVER_RUN_HANDLER_REGISTERED", previousFlag)

            Assertions.Equals(sentPayload.options.seed, 123, "seed forwarded")
            Assertions.Equals(sentPayload.options.runs, 15, "runs forwarded")
            Assertions.Equals(sentPayload.options.maxShrinks, 0, "maxShrinks=0 forwarded")
            Assertions.Equals(sentPayload.options.propertyShrink, false, "propertyShrink forwarded")
            Assertions.Equals(sentPayload.options.ownerModuleUUID, "owner-uuid-1", "owner forwarded")
            Assertions.Equals(sentPayload.options.onComplete, nil, "non-serializable onComplete stripped")
            Assertions.Equals(serverSeenOptions.context, "server", "server context enforced")
            Assertions.Equals(serverSeenOptions.seed, 123, "server received seed")
            Assertions.Equals(serverSeenOptions.runs, 15, "server received runs")
            Assertions.Equals(serverSeenOptions.maxShrinks, 0, "server received maxShrinks=0")
            Assertions.Equals(serverSeenOptions.propertyShrink, false, "server received propertyShrink")
            Assertions.Contains(serverSeenOptions.disallowWait, "server console", "disallowWait preserved")
            Assertions.Equals(replyResult.runResult.status, "passed", "final server response returned")
        end)

        DribbleSpec.test("Options.ResolveSeed and Options.Normalize do not mutate caller options table", function()
            local callerOpts = { seed = "random", maxShrinks = 0 }
            local clock = {
                NowMs = function()
                    return 123456
                end,
            }
            local first = Options.ResolveSeed(Options.Normalize(callerOpts), clock)
            local second = Options.ResolveSeed(Options.Normalize(callerOpts), clock)

            Assertions.Equals(callerOpts.seed, "random", "caller options.seed preserved")
            Assertions.Equals(type(first.seed), "number", "first resolved to integer seed")
            Assertions.Equals(type(second.seed), "number", "second resolved to integer seed")
            Assertions.Equals(first.seed ~= second.seed, true, "successive random resolutions differ")
            Assertions.Equals(first.maxShrinks, 0, "maxShrinks=0 preserved")
            -- Expected validation error for negative maxShrinks.
            Assertions.Equals(pcall(Options.Normalize, { maxShrinks = -1 }), false, "negative maxShrinks rejected")
            -- Expected validation error for non-finite maxShrinks.
            Assertions.Equals(pcall(Options.Normalize, { maxShrinks = math.huge }), false, "huge maxShrinks rejected")
        end)

        DribbleSpec.test("ExecutionRouter local completion renders once and invokes original onComplete", function()
            local events = {}
            local passedOpts = nil
            ExecutionRouter.Run({
                context = "any",
                seed = 55,
                runs = 4,
                propertyShrink = false,
                onComplete = function(r)
                    table.insert(events, "caller:" .. tostring(r.status))
                end,
            }, {
                isClient = function()
                    return false
                end,
                requestServerRun = function() end,
                runLocal = function(opts)
                    passedOpts = opts
                    local run = { status = "passed" }
                    opts.onComplete(run)
                    return run
                end,
                renderRun = function(r)
                    table.insert(events, "render:" .. tostring(r.status))
                end,
                buildPendingRun = function()
                    return {}
                end,
                printLine = function() end,
                printWarning = function() end,
            })

            Assertions.Equals(passedOpts.seed, 55, "seed preserved")
            Assertions.Equals(passedOpts.runs, 4, "runs preserved")
            Assertions.Equals(passedOpts.propertyShrink, false, "propertyShrink preserved")
            Assertions.Equals(
                table.concat(events, ","),
                "render:passed,caller:passed",
                "renders once then calls onComplete"
            )
        end)
    end
)
