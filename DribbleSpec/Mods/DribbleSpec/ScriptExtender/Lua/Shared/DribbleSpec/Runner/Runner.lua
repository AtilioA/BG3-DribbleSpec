local ResultModel = Ext.Require("Shared/DribbleSpec/Core/ResultModel.lua")
local Sandbox = Ext.Require("Shared/DribbleSpec/Internal/Sandbox.lua")
local Filter = Ext.Require("Shared/DribbleSpec/Runner/Filter.lua")
local Options = Ext.Require("Shared/DribbleSpec/Runner/Options.lua")
local Expect = Ext.Require("Shared/DribbleSpec/Expect/Expect.lua")
local Format = Ext.Require("Shared/DribbleSpec/Expect/Format.lua")
local Doubles = Ext.Require("Shared/DribbleSpec/Doubles/Doubles.lua")
local RuntimeHelpers = Ext.Require("Shared/DribbleSpec/Runtime/Helpers.lua")
local SkipSignal = Ext.Require("Shared/DribbleSpec/Runtime/SkipSignal.lua")
local FixtureManager = Ext.Require("Shared/DribbleSpec/Fixtures/Manager.lua")
local EntityRef = Ext.Require("Shared/DribbleSpec/Entity/EntityRef.lua")
local Property = Ext.Require("Shared/DribbleSpec/Property/Property.lua")

local Runner = {}

--- The coroutine of the active run; waits yield it, and the runner resumes it from a next-tick callback.
---@type thread|nil
local activeCoroutine = nil

--- Waits one real game tick by yielding the active run coroutine.
local function yieldTick()
    if activeCoroutine == nil or coroutine.running() ~= activeCoroutine then
        error("DribbleSpec waits (ctx.nextTick, ctx.waitUntil, ctx.waitForEvent) must be called from a test body or hook, not from an engine callback or another coroutine", 0)
    end
    coroutine.yield()
end

---@param message string
---@param stack string|nil
---@return table
local function createErrorRecord(message, stack)
    return {
        message = tostring(message or "Unknown error"),
        stack = stack,
    }
end

---@param options table
---@return table
local function buildPublicRunOptions(options)
    local opts = options or {}
    local seed = 0
    if type(opts.seed) == "number" then
        seed = opts.seed
    end
    return {
        seed = seed,
        runs = opts.runs,
        propertyShrink = opts.propertyShrink ~= false,
    }
end

---@param suite table
---@param test table
---@param runContext string
---@param options table
---@return table
local function createContext(suite, test, runContext, options)
    local sandbox = Sandbox.Create()
    local tickDriver = yieldTick
    -- options.disallowWait names a caller that reads the result at once; a wait then fails the test.
    if type(options.disallowWait) == "string" then
        tickDriver = function()
            error("DribbleSpec: this run cannot wait for game ticks: " .. options.disallowWait, 0)
        end
    end
    local runtimeHelpers = RuntimeHelpers.Create({
        context = runContext,
        options = options,
        tickDriver = tickDriver,
    })
    local fixtureManager = FixtureManager.Create({
        sandbox = sandbox,
        context = runContext,
        options = options,
        suite = suite,
        test = test,
    })

    return {
        meta = {
            suiteName = suite and suite.fullName or nil,
            testName = test and test.name or nil,
            fullName = test and test.fullName or (suite and suite.fullName or nil),
        },
        runOptions = buildPublicRunOptions(options),
        sandbox = sandbox,
        expect = Expect.Expect,
        mockFn = function(impl)
            return Doubles.CreateMockFn(impl)
        end,
        spyOn = function(target, methodName)
            return Doubles.CreateSpyOn(sandbox, target, methodName)
        end,
        stub = function(target, methodName, impl)
            return Doubles.CreateStub(sandbox, target, methodName, impl)
        end,
        requireClient = runtimeHelpers.requireClient,
        requireServer = runtimeHelpers.requireServer,
        skip = SkipSignal.Throw,
        nextTick = runtimeHelpers.nextTick,
        waitUntil = runtimeHelpers.waitUntil,
        waitForEvent = runtimeHelpers.waitForEvent,
        fixture = fixtureManager:BuildApi(),
        entityRef = function(source)
            return EntityRef.Create(source)
        end,
    }
end

---@param helperName string
---@return function
local function rejectPropertyWait(helperName)
    return function()
        error(
            string.format(
                "ctx.%s is not allowed inside D.property; use D.test for asynchronous or waiting tests",
                helperName
            ),
            2
        )
    end
end

---@param suite table
---@param test table
---@param runContext string
---@param options table
---@return table
local function createPropertyAttemptContext(suite, test, runContext, options)
    local sandbox = Sandbox.Create()
    local runtimeHelpers = RuntimeHelpers.Create({
        context = runContext,
        options = options,
    })

    return {
        meta = {
            suiteName = suite and suite.fullName or nil,
            testName = test and test.name or nil,
            fullName = test and test.fullName or (suite and suite.fullName or nil),
        },
        runOptions = buildPublicRunOptions(options),
        sandbox = sandbox,
        expect = Expect.Expect,
        mockFn = function(impl)
            return Doubles.CreateMockFn(impl)
        end,
        spyOn = function(target, methodName)
            return Doubles.CreateSpyOn(sandbox, target, methodName)
        end,
        stub = function(target, methodName, impl)
            return Doubles.CreateStub(sandbox, target, methodName, impl)
        end,
        requireClient = runtimeHelpers.requireClient,
        requireServer = runtimeHelpers.requireServer,
        skip = SkipSignal.Throw,
        nextTick = rejectPropertyWait("nextTick"),
        waitUntil = rejectPropertyWait("waitUntil"),
        waitForEvent = rejectPropertyWait("waitForEvent"),
        entityRef = function(source)
            return EntityRef.Create(source)
        end,
    }
end

---@param err any
---@return any
local function tracebackOrSkip(err)
    if SkipSignal.Is(err) then
        return err
    end

    return debug.traceback(tostring(err), 2)
end

---@param assertionEvents table[]|nil
---@param phase string
---@return fun(event: table)|nil
local function createAssertionCollector(assertionEvents, phase)
    if type(assertionEvents) ~= "table" then
        return nil
    end

    return function(event)
        if type(event) ~= "table" then
            return
        end

        table.insert(assertionEvents, {
            phase = phase,
            matcher = tostring(event.matcher or "unknown"),
            status = tostring(event.status or "unknown"),
            actual = event.actual,
            expected = event.expected,
            error = event.error,
        })
    end
end

---@param callback function
---@param assertionCollector fun(event: table)|nil
---@return boolean, any
local function runWithAssertionObserver(callback, assertionCollector)
    if type(Expect.SetAssertionObserver) == "function" then
        Expect.SetAssertionObserver(assertionCollector)
    end

    local ok, err = xpcall(callback, tracebackOrSkip)

    if type(Expect.SetAssertionObserver) == "function" then
        Expect.SetAssertionObserver(nil)
    end

    return ok, err
end

---@param run table
---@param suiteResult table
---@param testResult table
local function pushTestResult(run, suiteResult, testResult)
    table.insert(suiteResult.tests, testResult)

    if testResult.status == "passed" then
        run.summary.passed = run.summary.passed + 1
    elseif testResult.status == "failed" then
        run.summary.failed = run.summary.failed + 1
    else
        run.summary.skipped = run.summary.skipped + 1
    end
end

---@param nowMs function
---@param test table
---@param status "passed"|"failed"|"skipped"
---@param errorRecord table|nil
---@param skipReason string|nil
---@return table
local function newTestResult(nowMs, test, status, errorRecord, skipReason)
    local started = nowMs()
    local finished = nowMs()
    return {
        name = test and test.name or "[hook]",
        fullName = test and test.fullName or "[hook]",
        status = status,
        tags = (test and test.metadata and test.metadata.tags) or {},
        startedAtMs = started,
        finishedAtMs = finished,
        durationMs = math.max(0, finished - started),
        error = errorRecord,
        skipReason = skipReason,
    }
end

---@param hook table
---@param context table
---@param phase string
---@param assertionEvents table[]|nil
---@return boolean, table|nil, string
local function runHook(hook, context, phase, assertionEvents)
    local ok, err = runWithAssertionObserver(function()
        hook.callback(context)
    end, createAssertionCollector(assertionEvents, phase))

    if ok then
        return true, nil, "passed"
    end

    if SkipSignal.Is(err) then
        return false, {
            skipReason = SkipSignal.Reason(err),
            skipped = true,
        }, "skipped"
    end

    return false, createErrorRecord(err, err), "failed"
end

---@param hooks table[]
---@param context table
---@param phase string
---@param assertionEvents table[]|nil
---@return boolean, table|nil, string
local function runHooks(hooks, context, phase, assertionEvents)
    for _, hook in ipairs(hooks or {}) do
        local ok, err, status = runHook(hook, context, phase, assertionEvents)
        if not ok then
            return false, err, status
        end
    end

    return true, nil, "passed"
end

---@param lineage table[]
---@return table[]
local function collectBeforeEachHooks(lineage)
    local hooks = {}
    for _, suite in ipairs(lineage) do
        for _, hook in ipairs(suite.hooks.beforeEach) do
            table.insert(hooks, hook)
        end
    end
    return hooks
end

---@param lineage table[]
---@return table[]
local function collectAfterEachHooks(lineage)
    local hooks = {}
    for i = #lineage, 1, -1 do
        local suite = lineage[i]
        for _, hook in ipairs(suite.hooks.afterEach) do
            table.insert(hooks, hook)
        end
    end
    return hooks
end

---@param suite table
---@return boolean
local function suiteHasOnly(suite)
    if suite.only == true then
        return true
    end

    for _, test in ipairs(suite.tests or {}) do
        if test.only == true then
            return true
        end
    end

    for _, child in ipairs(suite.suites or {}) do
        if suiteHasOnly(child) then
            return true
        end
    end

    return false
end

---@param suite table
---@param nowMs function
---@return table
local function newSuiteResult(suite, nowMs)
    return {
        name = suite.fullName or suite.name,
        tags = (suite.metadata and suite.metadata.tags) or {},
        startedAtMs = nowMs(),
        finishedAtMs = 0,
        durationMs = 0,
        tests = {},
        suites = {},
    }
end

---@return string
function Runner.DetectContext()
    if Ext.IsClient() then
        return "client"
    end

    if Ext.IsServer() then
        return "server"
    end

    return "unknown"
end

--- Runs the selected tests in one coroutine. A run whose tests never wait ends in this call.
--- A run that waits returns a run with status "pending" and finishes on later ticks;
--- `params.options.onComplete(run)` receives the final result in both cases.
---@param params table
---@return table
function Runner.Run(params)
    local registry = params.registry
    local options = params.options or {}
    local clock = params.clock
    options = Options.ResolveSeed(options, clock)
    local nowMs = (clock and clock.NowMs) and clock.NowMs or function() return 0 end
    local filter = Filter.Create(options)

    local snapshot = { suites = {} }
    if registry and type(registry.Snapshot) == "function" then
        snapshot = registry:Snapshot()
    end

    local hasOnly = snapshot.hasOnly == true and type(options.testIds) ~= "table"
    local stopRequested = false

    ---@param suite table
    ---@param lineage table[]
    ---@return integer
    local function countSelectedTests(suite, lineage)
        local currentLineage = {}
        for i = 1, #lineage do
            currentLineage[i] = lineage[i]
        end
        table.insert(currentLineage, suite)

        local count = 0
        for _, test in ipairs(suite.tests or {}) do
            if filter.ShouldIncludeTest(currentLineage, test) then
                count = count + 1
            end
        end

        for _, childSuite in ipairs(suite.suites or {}) do
            count = count + countSelectedTests(childSuite, currentLineage)
        end

        return count
    end

    local totalTestCount = 0
    for _, suite in ipairs(snapshot.suites or {}) do
        totalTestCount = totalTestCount + countSelectedTests(suite, {})
    end

    if Options.ShouldUseQuietMode(options, totalTestCount) then
        options.quiet = true
    end

    local run = ResultModel.NewRun(Runner.DetectContext(), options, nowMs())

    ---@param suite table
    ---@param lineage table[]
    ---@return boolean
    local function suiteHasSelectedTests(suite, lineage)
        local currentLineage = {}
        for i = 1, #lineage do
            currentLineage[i] = lineage[i]
        end
        table.insert(currentLineage, suite)

        for _, test in ipairs(suite.tests or {}) do
            if filter.ShouldIncludeTest(currentLineage, test) then
                return true
            end
        end

        for _, childSuite in ipairs(suite.suites or {}) do
            if suiteHasSelectedTests(childSuite, currentLineage) then
                return true
            end
        end

        return false
    end

    ---@param suite table
    ---@param lineage table[]
    ---@param parentSuiteResult table|nil
    ---@param inheritedSkipReason string|nil
    local function executeSuite(suite, lineage, parentSuiteResult, inheritedSkipReason)
        if stopRequested then
            return
        end

        if not suiteHasSelectedTests(suite, lineage) then
            return
        end

        local suiteResult = newSuiteResult(suite, nowMs)
        if parentSuiteResult then
            table.insert(parentSuiteResult.suites, suiteResult)
        else
            table.insert(run.suites, suiteResult)
        end

        local currentLineage = {}
        for i = 1, #lineage do
            currentLineage[i] = lineage[i]
        end
        table.insert(currentLineage, suite)

        local focusedSkipReason = nil
        if hasOnly and not suiteHasOnly(suite) and suite.only ~= true then
            focusedSkipReason = "Excluded by test.only focus"
        end

        local suiteSkipReason = inheritedSkipReason
        if not suiteSkipReason and suite.skip == true then
            suiteSkipReason = "Suite marked skip"
        end
        if not suiteSkipReason and focusedSkipReason then
            suiteSkipReason = focusedSkipReason
        end

        local setupFailureSkipReason = nil
        if not suiteSkipReason then
            local suiteContext = createContext(suite, nil, run.context, options)
            local beforeAllAssertions = options.verbose == true and {} or nil
            local okBeforeAll, beforeAllError = runHooks(suite.hooks.beforeAll, suiteContext, "beforeAll", beforeAllAssertions)
            local beforeAllRestoreErrors = suiteContext.sandbox:RestoreAll()
            if okBeforeAll and #beforeAllRestoreErrors > 0 then
                okBeforeAll = false
                beforeAllError = createErrorRecord("sandbox restore failed: " .. beforeAllRestoreErrors[1], beforeAllRestoreErrors[1])
            end
            if not okBeforeAll then
                if type(beforeAllError) == "table" and beforeAllError.skipped == true then
                    setupFailureSkipReason = beforeAllError.skipReason or "Skipped by runtime helper"
                else
                    local hookResult = newTestResult(nowMs, {
                        name = "[hook] beforeAll",
                        fullName = string.format("%s [hook] beforeAll", suite.fullName or suite.name),
                        metadata = {},
                    }, "failed", beforeAllError, nil)
                    if options.verbose == true and beforeAllAssertions and #beforeAllAssertions > 0 then
                        hookResult.assertions = beforeAllAssertions
                    end
                    pushTestResult(run, suiteResult, hookResult)
                    setupFailureSkipReason = "Suite beforeAll failed"
                    if options.failFast == true then
                        stopRequested = true
                    end
                end
            end
        end

        local effectiveSkipReason = suiteSkipReason or setupFailureSkipReason

        for _, test in ipairs(suite.tests or {}) do
            if stopRequested then
                break
            end

            if filter.ShouldIncludeTest(currentLineage, test) then
                local testSkipReason = effectiveSkipReason
                if not testSkipReason and test.skip == true then
                    testSkipReason = "Test marked skip"
                end
                if not testSkipReason and hasOnly and test.only ~= true and suite.only ~= true then
                    testSkipReason = "Excluded by test.only focus"
                end

                if testSkipReason then
                    local skippedResult = newTestResult(nowMs, test, "skipped", nil, testSkipReason)
                    pushTestResult(run, suiteResult, skippedResult)
                else
                    local testStart = nowMs()
                    local testContext = createContext(suite, test, run.context, options)
                    local testStatus = "passed"
                    local testError = nil
                    local testSkipReason = nil
                    local assertionEvents = options.verbose == true and {} or nil
                    local hookPhases = options.verbose == true and {} or nil

                    local okBeforeEach, beforeEachError, beforeEachStatus = runHooks(
                        collectBeforeEachHooks(currentLineage),
                        testContext,
                        "beforeEach",
                        assertionEvents)
                    if hookPhases then
                        hookPhases.beforeEach = beforeEachStatus
                    end
                    if not okBeforeEach then
                        if type(beforeEachError) == "table" and beforeEachError.skipped == true then
                            testStatus = "skipped"
                            testSkipReason = beforeEachError.skipReason or "Skipped by runtime helper"
                        else
                            testStatus = "failed"
                            testError = beforeEachError
                        end
                    end

                    if testStatus == "passed" then
                        local okTest, testErr = runWithAssertionObserver(function()
                            if test.metadata and test.metadata._isProperty == true then
                                Property.Execute({
                                    test = test,
                                    options = options,
                                    createAttemptContext = function()
                                        return createPropertyAttemptContext(suite, test, run.context, options)
                                    end,
                                    formatValue = Format.Value,
                                    isSkipSignal = SkipSignal.Is,
                                    withSuppressedAssertions = function(fn)
                                        local prev = Expect.GetAssertionObserver()
                                        Expect.SetAssertionObserver(nil)
                                        -- Captures unexpected replay errors so the enclosing assertion observer is always restored.
                                        local okInner, errInner = pcall(fn)
                                        Expect.SetAssertionObserver(prev)
                                        if not okInner then
                                            error(errInner, 0)
                                        end
                                    end,
                                })
                            else
                                test.callback(testContext)
                            end
                        end, createAssertionCollector(assertionEvents, "test"))
                        if not okTest then
                            if SkipSignal.Is(testErr) then
                                testStatus = "skipped"
                                testSkipReason = SkipSignal.Reason(testErr)
                            else
                                testStatus = "failed"
                                testError = createErrorRecord(testErr, testErr)
                            end
                        end
                    end

                    local okAfterEach, afterEachError, afterEachStatus = runHooks(
                        collectAfterEachHooks(currentLineage),
                        testContext,
                        "afterEach",
                        assertionEvents)
                    if hookPhases then
                        hookPhases.afterEach = afterEachStatus
                    end
                    if not okAfterEach and testStatus == "passed" then
                        if type(afterEachError) == "table" and afterEachError.skipped == true then
                            testStatus = "skipped"
                            testSkipReason = afterEachError.skipReason or "Skipped by runtime helper"
                        else
                            testStatus = "failed"
                            testError = afterEachError
                        end
                    end

                    local restoreErrors = testContext.sandbox:RestoreAll()
                    if #restoreErrors > 0 and testStatus == "passed" then
                        testStatus = "failed"
                        testError = createErrorRecord("sandbox restore failed: " .. restoreErrors[1], restoreErrors[1])
                    end

                    local testFinish = nowMs()
                    local result = {
                        name = test.name,
                        fullName = test.fullName,
                        status = testStatus,
                        tags = (test.metadata and test.metadata.tags) or {},
                        startedAtMs = testStart,
                        finishedAtMs = testFinish,
                        durationMs = math.max(0, testFinish - testStart),
                        error = testError,
                        skipReason = testSkipReason,
                        assertions = assertionEvents,
                        hookPhases = hookPhases,
                    }
                    pushTestResult(run, suiteResult, result)

                    if testStatus == "failed" and options.failFast == true then
                        stopRequested = true
                    end
                end
            end
        end

        for _, childSuite in ipairs(suite.suites or {}) do
            executeSuite(childSuite, currentLineage, suiteResult, effectiveSkipReason)
            if stopRequested then
                break
            end
        end

        if not stopRequested and not suiteSkipReason then
            local suiteContext = createContext(suite, nil, run.context, options)
            local afterAllAssertions = options.verbose == true and {} or nil
            local okAfterAll, afterAllError = runHooks(suite.hooks.afterAll, suiteContext, "afterAll", afterAllAssertions)
            local afterAllRestoreErrors = suiteContext.sandbox:RestoreAll()
            if okAfterAll and #afterAllRestoreErrors > 0 then
                okAfterAll = false
                afterAllError = createErrorRecord("sandbox restore failed: " .. afterAllRestoreErrors[1], afterAllRestoreErrors[1])
            end
            if not okAfterAll then
                if type(afterAllError) ~= "table" or afterAllError.skipped ~= true then
                    local hookResult = newTestResult(nowMs, {
                        name = "[hook] afterAll",
                        fullName = string.format("%s [hook] afterAll", suite.fullName or suite.name),
                        metadata = {},
                    }, "failed", afterAllError, nil)
                    if options.verbose == true and afterAllAssertions and #afterAllAssertions > 0 then
                        hookResult.assertions = afterAllAssertions
                    end
                    pushTestResult(run, suiteResult, hookResult)
                    if options.failFast == true then
                        stopRequested = true
                    end
                end
            end
        end

        suiteResult.finishedAtMs = nowMs()
        suiteResult.durationMs = math.max(0, suiteResult.finishedAtMs - suiteResult.startedAtMs)
    end

    local function executeRun()
        for _, suite in ipairs(snapshot.suites or {}) do
            executeSuite(suite, {}, nil, nil)
            if stopRequested then
                break
            end
        end

        ResultModel.Finalize(run, nowMs())
        if run.summary.total == 0 then
            run.status = "failed"
            ResultModel.AddWarning(run, "No tests selected; check --name, --tag, --context, and --mod-uuid, and that your test files load in this context.")
        end
    end

    local onComplete = options.onComplete

    -- A run started from inside the active run (a self-test) runs inline, so its waits yield the outer run.
    if activeCoroutine ~= nil then
        if coroutine.running() ~= activeCoroutine then
            error("DribbleSpec: a run is already active and waiting for game ticks; start a new run after its summary prints", 2)
        end
        executeRun()
        if onComplete then
            onComplete(run)
        end
        return run
    end

    local runCoroutine = coroutine.create(executeRun)
    activeCoroutine = runCoroutine

    --- Resumes the run until its next wait; returns true when the run has ended.
    ---@return boolean
    local function step()
        local ok, err = coroutine.resume(runCoroutine)
        if ok and coroutine.status(runCoroutine) == "suspended" then
            return false
        end

        activeCoroutine = nil
        if type(Expect.SetAssertionObserver) == "function" then
            Expect.SetAssertionObserver(nil)
        end
        if not ok then
            -- A runner error still completes the run, so onComplete callers (cleanup, rendering) run.
            local trace = debug.traceback(runCoroutine, tostring(err))
            ResultModel.Finalize(run, nowMs())
            run.status = "failed"
            ResultModel.AddWarning(run, "Run aborted by an internal error: " .. trace)
            if onComplete then
                onComplete(run)
            end
            error(trace, 0)
        end
        if onComplete then
            onComplete(run)
        end
        return true
    end

    if step() then
        return run
    end

    local function resumeOnTick()
        if not step() then
            Ext.OnNextTick(resumeOnTick)
        end
    end
    Ext.OnNextTick(resumeOnTick)

    run.status = "pending"
    return run
end

return Runner
