---@class DribbleSpecSandbox
---@field private _restorers function[]
local Sandbox = {}
Sandbox.__index = Sandbox

---@return DribbleSpecSandbox
function Sandbox.Create()
    return setmetatable({
        _restorers = {},
    }, Sandbox)
end

---@param restoreFn function
function Sandbox:TrackRestore(restoreFn)
    if type(restoreFn) ~= "function" then
        return
    end

    table.insert(self._restorers, 1, restoreFn)
end

--- Runs every tracked restore, last registered first; a throwing restore does not stop the others.
---@return string[] errors tracebacks of the restores that threw
function Sandbox:RestoreAll()
    local errors = {}
    for _, restoreFn in ipairs(self._restorers) do
        -- Any consumer restore error; it is returned so the runner fails the test.
        local ok, err = xpcall(restoreFn, debug.traceback)
        if not ok then
            table.insert(errors, err)
        end
    end

    self._restorers = {}
    return errors
end

return Sandbox
