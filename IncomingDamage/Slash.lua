-- Slash commands + login bootstrap (fires ID_LOGIN once UI-safe).
local _, ns = ...

ns:On("PLAYER_LOGIN", function()
    ns:Fire("ID_LOGIN")
    ns.Log:Info("core", "ready — /idmg for commands")
end)

local commands = {
    log = function() ns.LogWindow:Toggle() end,
    options = function() ns.Options:Open() end,
    probe = function() ns.Probe:Run("manual") end,
    samples = function() ns.Samples:Dump() end,
    meter = function() ns.DamageMeter.Read() end,
    reset = function() ns.Samples:Reset() end,
    perf = function() ns.Perf:Report("manual", 20) end,
    debug = function()
        ns.Config:Set({ "debug" }, not ns.db.debug)
        print("IncomingDamage debug:", ns.db.debug)
    end,
}

SLASH_INCOMINGDAMAGE1 = "/idmg"
SlashCmdList.INCOMINGDAMAGE = function(msg)
    local cmd = (msg or ""):lower():match("^(%S+)") or "log"
    local fn = commands[cmd]
    if fn then
        fn()
    else
        print("|cffff6060/idmg|r log | options | probe | samples | meter | perf | reset | debug")
    end
end
