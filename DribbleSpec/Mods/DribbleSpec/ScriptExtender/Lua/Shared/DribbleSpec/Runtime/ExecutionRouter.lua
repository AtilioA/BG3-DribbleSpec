local ExecutionRouter = {}

---@class DribbleSpecExecutionRouterDeps
---@field isClient fun(): boolean
---@field requestServerRun fun(options: table, onReply: fun(response: table|nil))
---@field runLocal fun(options: table): table calls options.onComplete(run) when the run ends
---@field renderRun fun(runResult: table)
---@field buildPendingRun fun(options: table): table
---@field printLine fun(message: string)
---@field printWarning fun(message: string)

---@param options table
---@param deps DribbleSpecExecutionRouterDeps
---@return table
function ExecutionRouter.Run(options, deps)
    local targetContext = tostring(options.context or "any")
    if targetContext == "server" and deps.isClient() then
        deps.requestServerRun(options, function(response)
            if type(response) == "table" and type(response.runResult) == "table" then
                deps.renderRun(response.runResult)
                return
            end

            deps.printWarning("[DribbleSpec] Invalid server run response.")
        end)

        deps.printLine("[DribbleSpec] Requested server-context run from client; awaiting server response...")
        return deps.buildPendingRun(options)
    end

    -- The run renders on completion, which is after this call when tests wait for game ticks.
    local runOptions = {}
    for key, value in pairs(options) do
        runOptions[key] = value
    end
    runOptions.onComplete = function(run)
        deps.renderRun(run)
        if type(options.onComplete) == "function" then
            options.onComplete(run)
        end
    end
    local runResult = deps.runLocal(runOptions)
    if runResult.status == "pending" then
        deps.printLine("[DribbleSpec] Tests are waiting for game ticks; the summary prints when the last test ends.")
    end
    return runResult
end

return ExecutionRouter
