local DribbleSpec = _G.DribbleSpec or Ext.Require("Shared/DribbleSpec/init.lua")
local RunnerHarness = Ext.Require("Shared/DribbleSpec/Tests/Support/RunnerHarness.lua")
local Assertions = Ext.Require("Shared/DribbleSpec/Tests/Support/Assertions.lua")

local function buildInvalidSpecs()
    return {
        { label = "non-table spec", spec = "bad" },
        {
            label = "missing setup",
            spec = { invariant = function() end, commands = { { name = "a", run = function() end } } },
        },
        {
            label = "missing invariant",
            spec = {
                setup = function()
                    return {}
                end,
                commands = { { name = "a", run = function() end } },
            },
        },
        {
            label = "empty commands",
            spec = {
                setup = function()
                    return {}
                end,
                invariant = function() end,
                commands = {},
            },
        },
        {
            label = "duplicate command names",
            spec = {
                setup = function()
                    return {}
                end,
                invariant = function() end,
                commands = {
                    { name = "dup", run = function() end },
                    { name = "dup", run = function() end },
                },
            },
        },
        {
            label = "invalid maxSteps",
            spec = {
                setup = function()
                    return {}
                end,
                invariant = function() end,
                maxSteps = 0,
                commands = { { name = "a", run = function() end } },
            },
        },
        {
            label = "invalid input generator",
            spec = {
                input = 123,
                setup = function()
                    return {}
                end,
                invariant = function() end,
                commands = { { name = "a", run = function() end } },
            },
        },
        {
            label = "invalid command args generator",
            spec = {
                setup = function()
                    return {}
                end,
                invariant = function() end,
                commands = { { name = "a", args = "not-gen", run = function() end } },
            },
        },
    }
end

DribbleSpec.describe(
    "DribbleSpec Phase9 P9.8 stateful command-sequence testing",
    { tags = { "unit", "phase9", "property", "stateful" } },
    function()
        DribbleSpec.test("stateful builder returns a callback and validates spec upfront", function()
            local validCallback = DribbleSpec.stateful({
                setup = function()
                    return { count = 0 }
                end,
                invariant = function() end,
                commands = {
                    {
                        name = "inc",
                        run = function(_, state)
                            state.count = state.count + 1
                        end,
                    },
                },
            })
            Assertions.Equals(type(validCallback), "function", "builder returns function")

            for _, case in ipairs(buildInvalidSpecs()) do
                -- Expects validation error for invalid stateful spec shapes.
                local ok = pcall(DribbleSpec.stateful, case.spec)
                Assertions.Equals(ok, false, "rejects " .. case.label)
            end
        end)

        DribbleSpec.test(
            "model checks initial state, transitions, ineligible args, no eligible, and maxSteps",
            function()
                local ineligibleArgsDrawn = 0
                local maxObservedSteps = 0
                local invariantChecks = 0

                local run = RunnerHarness.Run(function(d)
                    d.describe("stateful model", function()
                        d.property(
                            "valid model passes",
                            { runs = 25, seed = 42 },
                            d.stateful({
                                input = DribbleSpec.gen.int(0, 10),
                                maxSteps = 5,
                                setup = function(_, initial)
                                    return { created = false, value = initial, steps = 0 }
                                end,
                                invariant = function(ctx, state)
                                    invariantChecks = invariantChecks + 1
                                    ctx.expect(state.steps <= 5).toBe(true)
                                    if state.steps > maxObservedSteps then maxObservedSteps = state.steps end
                                end,
                                commands = {
                                    {
                                        name = "create",
                                        pre = function(state)
                                            return not state.created
                                        end,
                                        args = DribbleSpec.gen.int(1, 5),
                                        run = function(_, state, amount)
                                            state.created = true
                                            state.value = state.value + amount
                                            state.steps = state.steps + 1
                                        end,
                                    },
                                    {
                                        name = "change",
                                        pre = function(state)
                                            return state.created
                                        end,
                                        args = DribbleSpec.gen.int(1, 5):map(function(v)
                                            return v
                                        end),
                                        run = function(_, state, delta)
                                            state.value = state.value + delta
                                            state.steps = state.steps + 1
                                        end,
                                    },
                                    {
                                        name = "never_eligible",
                                        pre = function()
                                            return false
                                        end,
                                        args = DribbleSpec.gen.int(1, 3):map(function(v)
                                            ineligibleArgsDrawn = ineligibleArgsDrawn + 1
                                            return v
                                        end),
                                        run = function() end,
                                    },
                                },
                            })
                        )

                        d.property(
                            "stops cleanly when no commands are eligible",
                            { runs = 5, seed = 1 },
                            d.stateful({
                                setup = function()
                                    return { ok = true }
                                end,
                                invariant = function(ctx, state)
                                    ctx.expect(state.ok).toBe(true)
                                end,
                                commands = {
                                    {
                                        name = "blocked",
                                        pre = function()
                                            return false
                                        end,
                                        run = function()
                                            error("should never run")
                                        end,
                                    },
                                },
                            })
                        )
                    end)
                end)

                Assertions.Equals(run.status, "passed", "both stateful properties passed")
                Assertions.Equals(ineligibleArgsDrawn, 0, "ineligible command never draws args")
                Assertions.Equals(maxObservedSteps <= 5, true, "maxSteps respected")
                Assertions.Equals(invariantChecks >= 25, true, "invariant checked at least once per run")
            end
        )

        DribbleSpec.test("reports initial invariant failure with setup phase and input", function()
            local run = RunnerHarness.Run(function(d)
                d.describe("initial failure", function()
                    d.property(
                        "fails on setup invariant",
                        { runs = 10, seed = 9 },
                        d.stateful({
                            input = DribbleSpec.gen.int(5, 20),
                            setup = function(_, initial)
                                return { value = initial }
                            end,
                            invariant = function(ctx, state)
                                ctx.expect(state.value < 5).toBe(true)
                            end,
                            commands = {
                                { name = "noop", run = function() end },
                            },
                        })
                    )
                end)
            end)

            Assertions.Equals(run.status, "failed", "run failed")
            local msg = run.suites[1].tests[1].error.message
            Assertions.Contains(msg, "seed=9", "seed reported")
            Assertions.Contains(msg, "Phase: initial invariant", "initial phase reported")
            Assertions.Contains(msg, "Input:", "input reported")
        end)

        DribbleSpec.test("reports throwing command even when run never returns", function()
            local run = RunnerHarness.Run(function(d)
                d.describe("action failure", function()
                    d.property(
                        "boom command throws",
                        { runs = 30, seed = 13 },
                        d.stateful({
                            maxSteps = 10,
                            setup = function()
                                return { armed = true }
                            end,
                            invariant = function() end,
                            commands = {
                                {
                                    name = "boom",
                                    args = DribbleSpec.gen.int(10, 50),
                                    run = function(_, _, arg)
                                        error("kaboom:" .. tostring(arg))
                                    end,
                                },
                            },
                        })
                    )
                end)
            end)

            Assertions.Equals(run.status, "failed", "run failed")
            local msg = run.suites[1].tests[1].error.message
            Assertions.Contains(msg, "Phase: step 1 (boom)", "failing step phase reported")
            Assertions.Contains(msg, "1. boom(", "throwing command included in trace")
            Assertions.Contains(msg, "kaboom:", "original error reported")
        end)

        DribbleSpec.test("shrinks irrelevant steps and simplifies arguments deterministically", function()
            local function runTarget()
                return RunnerHarness.Run(function(d)
                    d.describe("shrink stateful", function()
                        d.property(
                            "needs create then add >= 10",
                            { runs = 100, seed = 123 },
                            d.stateful({
                                maxSteps = 20,
                                setup = function()
                                    return { created = false, total = 0 }
                                end,
                                invariant = function(ctx, state)
                                    ctx.expect(state.total < 10).toBe(true)
                                end,
                                commands = {
                                    {
                                        name = "noop",
                                        args = DribbleSpec.gen.int(1, 50),
                                        run = function() end,
                                    },
                                    {
                                        name = "create",
                                        pre = function(state)
                                            return not state.created
                                        end,
                                        run = function(_, state)
                                            state.created = true
                                        end,
                                    },
                                    {
                                        name = "add",
                                        pre = function(state)
                                            return state.created
                                        end,
                                        args = DribbleSpec.gen.int(1, 50),
                                        run = function(_, state, n)
                                            state.total = state.total + n
                                        end,
                                    },
                                },
                            })
                        )
                    end)
                end)
            end

            local runs = {}
            for i = 1, 2 do
                runs[i] = runTarget()
            end

            Assertions.Equals(runs[1].status, "failed", "run1 failed")
            local msg1 = runs[1].suites[1].tests[1].error.message
            local msg2 = runs[2].suites[1].tests[1].error.message
            Assertions.Equals(msg1, msg2, "replaying seed yields identical report")
            Assertions.Contains(msg1, "shrinkAttempts=", "shrink attempts reported")
            Assertions.Contains(msg1, "shrinkAccepted=", "shrink accepted reported")
            Assertions.Contains(msg1, "1. create", "shrunk trace starts with create")
            Assertions.Contains(msg1, "2. add(10)", "shrunk trace reduces add argument to 10")
            local traceStart = string.find(msg1, "Error: Stateful failure", 1, true)
            local shrunkTrace = msg1
            if traceStart ~= nil then shrunkTrace = string.sub(msg1, traceStart) end
            Assertions.Equals(string.find(shrunkTrace, "noop", 1, true) == nil, true, "irrelevant noop steps removed")
        end)

        DribbleSpec.test("isolates state and restores doubles per attempt, and rejects waits synchronously", function()
            local target = {
                ping = function()
                    return "orig"
                end,
            }
            local seenAttemptStates = {}

            local passRun = RunnerHarness.Run(function(d)
                d.describe("isolation", function()
                    d.property(
                        "fresh state and restored doubles",
                        { runs = 10, seed = 5 },
                        d.stateful({
                            maxSteps = 3,
                            setup = function(ctx)
                                Assertions.Equals(target.ping(), "orig", "double restored before setup")
                                ctx.stub(target, "ping", function()
                                    return "stubbed"
                                end)
                                local s = { id = #seenAttemptStates + 1 }
                                seenAttemptStates[#seenAttemptStates + 1] = s
                                return s
                            end,
                            invariant = function(ctx)
                                ctx.expect(target.ping()).toBe("stubbed")
                            end,
                            commands = {
                                { name = "noop", run = function() end },
                            },
                        })
                    )
                end)
            end)

            Assertions.Equals(passRun.status, "passed", "isolation property passed")
            Assertions.Equals(target.ping(), "orig", "double restored after property")
            Assertions.Equals(#seenAttemptStates, 10, "fresh setup per attempt")

            local waitPhases = {
                {
                    name = "setup",
                    spec = {
                        setup = function(ctx)
                            ctx.nextTick()
                            return {}
                        end,
                        invariant = function() end,
                        commands = { { name = "noop", run = function() end } },
                    },
                },
                {
                    name = "invariant",
                    spec = {
                        setup = function()
                            return {}
                        end,
                        invariant = function(ctx)
                            ctx.nextTick()
                        end,
                        commands = { { name = "noop", run = function() end } },
                    },
                },
                {
                    name = "action",
                    spec = {
                        maxSteps = 5,
                        setup = function()
                            return {}
                        end,
                        invariant = function() end,
                        commands = {
                            {
                                name = "wait_cmd",
                                run = function(ctx)
                                    ctx.waitUntil(function()
                                        return true
                                    end)
                                end,
                            },
                        },
                    },
                },
            }

            for _, wp in ipairs(waitPhases) do
                local waitRun = RunnerHarness.Run(function(d)
                    d.describe("wait reject " .. wp.name, function()
                        d.property(
                            "rejects wait in " .. wp.name,
                            { runs = 20, seed = 1, maxShrinks = 0 },
                            d.stateful(wp.spec)
                        )
                    end)
                end)
                Assertions.Equals(waitRun.status, "failed", "wait rejected in " .. wp.name)
                Assertions.Contains(
                    waitRun.suites[1].tests[1].error.message,
                    "D.test",
                    "wait error points to D.test in " .. wp.name
                )
            end
        end)

        DribbleSpec.test("rejects non-finite maxSteps and preserves command arguments in Draws", function()
            for _, bad in ipairs({ math.huge, -math.huge, 0 / 0, 1e20 }) do
                -- Expected validation error for non-finite/out-of-range maxSteps.
                local ok = pcall(DribbleSpec.stateful, {
                    maxSteps = bad,
                    setup = function()
                        return {}
                    end,
                    invariant = function() end,
                    commands = { { name = "noop", run = function() end } },
                })
                Assertions.Equals(ok, false, "stateful rejects maxSteps=" .. tostring(bad))
            end

            local run = RunnerHarness.Run(function(d)
                d.describe("stateful draws with args", function()
                    d.property(
                        "preserves args in Draws",
                        { runs = 30, seed = 5, maxShrinks = 20 },
                        d.stateful({
                            maxSteps = 5,
                            setup = function()
                                return { total = 0 }
                            end,
                            invariant = function(ctx, state)
                                ctx.expect(state.total <= 5).toBe(true)
                            end,
                            commands = {
                                {
                                    name = "add",
                                    args = DribbleSpec.gen.int(6, 10),
                                    run = function(_, state, amount)
                                        state.total = state.total + amount
                                    end,
                                },
                            },
                        })
                    )
                end)
            end)

            Assertions.Equals(run.status, "failed", "stateful property failed")
            local msg = run.suites[1].tests[1].error.message
            Assertions.Contains(msg, 'command="add"', "Draws includes command name")
            Assertions.Contains(msg, "args=", "Draws includes command args")
        end)
    end
)
