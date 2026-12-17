-- Coverage agent (`Mods.Dribbles.Coverage`): reports load-time lines and runs tests with line probes.
-- Each call returns "ok" or "error: <message>". Data goes to `DribbleSpecCoverage/<runId>/<context>/`.
local Runtime = Ext.Require("Shared/DribbleSpec/Coverage/Runtime.lua")
local Filter = Ext.Require("Shared/DribbleSpec/Runner/Filter.lua")

---@class CoverageAgentDeps
---@field registry DribbleSpecRegistry
---@field run fun(options: table): table runs tests and returns a DribbleSpec run result
---@field state CoverageLoaderState|nil the loader state; nil when no coverage run is active
---@field clock (fun(): number)|nil milliseconds; defaults to Ext.Timer.MonotonicTime

---@class CoverageAgent
---@field Runtime CoverageRuntime
---@field ResetCompleted boolean|nil
local Agent = {}

---@param runId string
---@param name string
---@return string
local function dataPath(runId, name)
    return string.format("DribbleSpecCoverage/%s/%s/%s", runId, Ext.IsServer() and "server" or "client", name)
end

---@param path string
---@param value table
local function appendLine(path, value)
    if not Ext.IO.AppendFile(path, Ext.Json.Stringify(value, { Beautify = false }) .. "\n") then
        error("cannot write " .. path, 0)
    end
end

---@param fn function
---@return string
local function guarded(fn)
    local ok, err = xpcall(fn, function(e) return tostring(e) end)
    if ok then
        return "ok"
    end
    -- The console transport breaks on non-ASCII result bytes.
    return "error: " .. err:gsub("[\128-\255]", function(c) return "\\" .. c:byte() end)
end

---@param registry DribbleSpecRegistry
---@param testFilter table|nil
---@param owner string
---@return string[]
local function resolveTests(registry, testFilter, owner)
    testFilter = testFilter or {}
    local filter = Filter.Create({ tags = testFilter.tags, namePattern = testFilter.name, ownerModuleUUID = owner })
    local ids = {}
    local function walk(suite, lineage)
        table.insert(lineage, suite)
        for _, test in ipairs(suite.tests) do
            if filter.ShouldIncludeTest(lineage, test) then
                table.insert(ids, test.fullName)
            end
        end
        for _, child in ipairs(suite.suites) do
            walk(child, lineage)
        end
        table.remove(lineage)
    end
    for _, suite in ipairs(registry:Snapshot().suites) do
        walk(suite, {})
    end
    return ids
end

---@param deps CoverageAgentDeps
---@return CoverageAgent
function Agent.Create(deps)
    local agent = { Runtime = Runtime }
    local clock = deps.clock or Ext.Timer.MonotonicTime

    local function active(runId)
        if deps.state == nil or deps.state.runId ~= runId then
            error("coverage is not active for run " .. tostring(runId) .. "; the host must set the flag and reset", 0)
        end
        return deps.state
    end

    --- Writes the test list and a `load` line with the lines that ran outside tests; fails if a file loaded unmeasured.
    ---@param runId string
    ---@return string
    function agent.Load(runId)
        return guarded(function()
            local state = active(runId)
            if #state.errors > 0 then
                error(table.concat(state.errors, "; "), 0)
            end
            local env = Mods[state.plan.modTable]
            if type(env) ~= "table" then
                error("mod table not loaded: " .. tostring(state.plan.modTable), 0)
            end
            local tests = resolveTests(deps.registry, state.plan.testFilter, env.ModuleUUID)
            if not Ext.IO.SaveFile(dataPath(runId, "tests.json"), Ext.Json.Stringify(tests, { Beautify = false })) then
                error("cannot write " .. dataPath(runId, "tests.json"), 0)
            end
            local files = {}
            for index in pairs(state.loaded) do
                table.insert(files, index)
            end
            table.sort(files)
            appendLine(dataPath(runId, "coverage.jsonl"), { test = "load", files = files, lines = Runtime.Take() })
        end)
    end

    --- Runs each test alone and writes its status and the lines it ran; failed tests count too.
    ---@param runId string
    ---@param testIds string[]
    ---@return string
    function agent.Run(runId, testIds)
        return guarded(function()
            local state = active(runId)
            local owner = Mods[state.plan.modTable].ModuleUUID
            for _, id in ipairs(testIds) do
                Runtime.Take()
                local started = clock()
                local run = deps.run({
                    ownerModuleUUID = owner,
                    testIds = { id },
                    disallowWait = "coverage runs read each result at once; they support only tests that do not wait",
                })
                local status = "not run"
                local function visit(suites)
                    for _, suite in ipairs(suites or {}) do
                        for _, test in ipairs(suite.tests or {}) do
                            if test.fullName == id then status = test.status end
                        end
                        visit(suite.suites)
                    end
                end
                visit(run.suites)
                appendLine(dataPath(runId, "coverage.jsonl"),
                    { test = id, status = status, durationMs = clock() - started, lines = Runtime.Take() })
            end
        end)
    end

    return agent
end

return Agent
