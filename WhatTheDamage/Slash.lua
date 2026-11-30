-- Slash commands + login bootstrap (fires ID_LOGIN once UI-safe).
local _, ns = ...

ns:On("PLAYER_LOGIN", function()
    ns:Fire("ID_LOGIN")
    ns.Log:Info("core", "ready — /wtd for commands")
end)

local commands = {
    log = function() ns.LogWindow:Toggle() end,
    data = function() ns.Explorer:Toggle() end,
    options = function() ns.Options:Open() end,
    probe = function() ns.Probe:Run("manual") end,
    samples = function() ns.Samples:Dump() end,
    meter = function() ns.DamageMeter.Read() end,
    reset = function() ns.Samples:Reset() end,
    perf = function() ns.Perf:Report("manual", 20) end,
    debug = function()
        ns.Config:Set({ "debug" }, not ns.db.debug)
        print("WhatTheDamage debug:", ns.db.debug)
    end,
}

SLASH_WHATTHEDAMAGE1 = "/wtd"
SLASH_WHATTHEDAMAGE2 = "/idmg" -- old name, kept for muscle memory
SlashCmdList.WHATTHEDAMAGE = function(msg)
    local cmd = (msg or ""):lower():match("^(%S+)") or "data"
    local fn = commands[cmd]
    if fn then
        fn()
    else
        print("|cffff6060/wtd|r data | log | options | probe | samples | meter | perf | reset | debug")
    end
end
