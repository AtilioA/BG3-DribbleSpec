-- Coverage loader: while a coverage run is active, `Ext.Utils.Include` loads the target mod's files from their instrumented copies.
-- The flag `DribbleSpecCoverage/active.json` ({ runId }) turns it on; without the flag Install changes nothing.
local Loader = {}

Loader.FLAG = "DribbleSpecCoverage/active.json"

---@class CoverageLoaderDeps
---@field utils table the global `Ext.Utils`; Install replaces its `Include`
---@field readUser fun(path: string): string|nil reads under the SE user folder
---@field readData fun(path: string): string|nil reads under the game Data root
---@field parse fun(text: string): table JSON parser
---@field directoryOf fun(mod: string): string|nil the mod's directory, nil if not loaded
---@field logError fun(message: string)
---@field traceback fun(message: any): string

---@class CoverageLoaderState
---@field runId string
---@field plan table
---@field loaded table<integer, true> indexes of the files loaded from their instrumented copy
---@field errors string[] files that loaded unmeasured, with the reason

---@param data string
---@return string
local function fnv1a32(data)
    local h = 2166136261
    data = data:gsub("\r\n", "\n")
    for i = 1, #data do
        h = ((h ~ data:byte(i)) * 16777619) & 0xFFFFFFFF
    end
    return string.format("%08x", h)
end

--- Name BG3SE gives a mod script chunk: the directory without its GUID suffix, then the file path.
---@param directory string
---@param path string
---@return string
local function scriptName(directory, path)
    if #directory > 37 then
        directory = directory:sub(1, #directory - 37)
    end
    return directory .. "/" .. path
end

---@param deps CoverageLoaderDeps
---@return CoverageLoaderState|nil state nil when no coverage run is active
function Loader.Install(deps)
    local flagText = deps.readUser(Loader.FLAG)
    if flagText == nil then
        return nil
    end
    local runId = deps.parse(flagText).runId
    local planPath = string.format("DribbleSpecCoverage/%s/plan.json", runId)
    local planText = deps.readUser(planPath)
    if planText == nil then
        deps.logError("[DribbleSpec] coverage flag is set, but " .. planPath .. " is missing; coverage is off")
        return nil
    end
    local plan = deps.parse(planText)
    local byPath = {}
    for _, file in ipairs(plan.files) do
        byPath[file.path] = file
    end
    local state = { runId = runId, plan = plan, loaded = {}, errors = {} }
    local include = deps.utils.Include
    local loadString = deps.utils.LoadString
    -- Native Include sets the globals to `env` while the file runs, so a nested Include without env gets it too.
    local envs, depth = {}, 0

    ---@return function|nil chunk, string|nil name
    local function instrumented(mod, path)
        local file = mod ~= nil and byPath[(path:gsub("\\", "/"))]
        if not file or deps.directoryOf(mod) ~= plan.modDirectory then
            return nil
        end
        local deployed = deps.readData(string.format("Mods/%s/ScriptExtender/Lua/%s", plan.modDirectory, file.path))
        if deployed == nil or fnv1a32(deployed) ~= file.sourceHash then
            table.insert(state.errors, "deployed source differs from repo: " .. file.path)
            return nil
        end
        local text = deps.readUser(string.format("DribbleSpecCoverage/%s/%d.lua", runId, file.index))
        if text == nil then
            table.insert(state.errors, "cannot read the instrumented copy of " .. file.path)
            return nil
        end
        return file, scriptName(plan.modDirectory, file.path), text
    end

    local function run(mod, path, env)
        local file, name, text = instrumented(mod, path)
        if file == nil then
            if env == nil then
                return include(mod, path)
            end
            return include(mod, path, env)
        end
        local chunk, err
        if env == nil then
            chunk, err = loadString(text)
        else
            chunk, err = loadString(text, env)
        end
        -- Like native Include: a parse or run error is logged, and the call returns nothing.
        if chunk == nil then
            deps.logError(string.format("Failed to parse script: %s: %s", name, tostring(err)))
            return
        end
        state.loaded[file.index] = true
        local results = table.pack(xpcall(chunk, deps.traceback))
        if not results[1] then
            deps.logError(string.format("Failed to execute script: %s: %s", name, tostring(results[2])))
            return
        end
        return table.unpack(results, 2, results.n)
    end

    deps.utils.Include = function(mod, path, env)
        if env == nil then
            env = envs[depth]
        end
        depth = depth + 1
        envs[depth] = env
        local results = table.pack(pcall(run, mod, path, env))
        envs[depth] = nil
        depth = depth - 1
        if not results[1] then
            error(results[2], 0)
        end
        return table.unpack(results, 2, results.n)
    end
    return state
end

return Loader
