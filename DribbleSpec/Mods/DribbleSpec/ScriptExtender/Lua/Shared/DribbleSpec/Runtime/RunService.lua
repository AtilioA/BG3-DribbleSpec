local RunService = {}

---@class DribbleSpecRunServiceDeps
---@field registry table
---@field options table
---@field clock table
---@field runner table
---@field resultModel table

---@param snapshot table|nil
---@return boolean
local function hasRegisteredSuites(snapshot)
    if type(snapshot) ~= "table" then
        return false
    end

    local suites = snapshot.suites
    if type(suites) ~= "table" then
        return false
    end

    return #suites > 0
end

---@param deps DribbleSpecRunServiceDeps
---@return table
function RunService.Create(deps)
    local service = {}

    ---@param options table|nil
    ---@return table
    function service.Run(options)
        local normalized = deps.options.Normalize(options or {})
        local snapshot = nil
        if deps.registry and type(deps.registry.Snapshot) == "function" then
            snapshot = deps.registry:Snapshot()
        end

        local noSuites = not hasRegisteredSuites(snapshot)
        local runOptions = {}
        for key, value in pairs(normalized) do
            runOptions[key] = value
        end
        runOptions.onComplete = function(runResult)
            if noSuites then
                deps.resultModel.AddWarning(runResult,
                    "No tests registered; import your test files before running dribbles.")
            end
            if type(normalized.onComplete) == "function" then
                normalized.onComplete(runResult)
            end
        end

        local runResult = deps.runner.Run({
            registry = deps.registry,
            options = runOptions,
            clock = deps.clock,
        })

        return runResult
    end

    return service
end

return RunService
