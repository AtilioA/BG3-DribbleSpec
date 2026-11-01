-- Before any later mod loads: with the coverage flag set, the global Ext.Utils.Include loads instrumented copies.
local coverageState = Ext.Require("Shared/DribbleSpec/Coverage/Loader.lua").Install({
    -- The mod env's Ext.Utils is a per-mod table over the global one; BG3SE's loaders call the global one.
    utils = getmetatable(Ext.Utils).__index,
    readUser = function(path) return Ext.IO.LoadFile(path) end,
    readData = function(path) return Ext.IO.LoadFile(path, "data") end,
    parse = Ext.Json.Parse,
    directoryOf = function(mod)
        local loaded = Ext.Mod.GetMod(mod)
        return loaded and loaded.Info.Directory
    end,
    logError = Ext.Utils.PrintError,
    traceback = debug.traceback,
})
Ext.Require("Shared/DribbleSpec/init.lua")
Coverage = Ext.Require("Shared/DribbleSpec/Coverage/Agent.lua").Create({
    registry = DribbleSpec.GetRegistry(),
    run = DribbleSpec.Run,
    state = coverageState,
})
Mutation = Ext.Require("Shared/DribbleSpec/Mutation/Agent.lua").Create({
    registry = DribbleSpec.GetRegistry(),
    run = DribbleSpec.Run,
})
-- BG3SE fires ResetCompleted once after a Lua reset, when all mods have loaded and session events have replayed; not on first load.
Ext.Events.ResetCompleted:Subscribe(function()
    Mutation.ResetCompleted = true
    Coverage.ResetCompleted = true
end)
local ok, err = pcall(function()
    Ext.Require("Shared/DribbleSpec/Tests/_Init.lua")
end)

if not ok then
    Ext.Utils.PrintWarning(string.format("[DribbleSpec] self-test preload skipped: %s", tostring(err)))
end

return DribbleSpec
