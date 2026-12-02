-- Slash commands + login bootstrap (fires ID_LOGIN once UI-safe).
local _, ns = ...

ns:On("PLAYER_LOGIN", function()
    ns:Fire("ID_LOGIN")
    ns.Log:Info("core", "ready — /wtd for commands")
end)

local commands = {
    log = function() ns.LogWindow:Toggle() end,
    data = function() ns.Inspector:Toggle() end,
    raw = function() ns.Explorer:Toggle() end,
    inspect = function(rest)
        if not ns.Inspector:Open(rest) and rest and rest ~= "" then
            print("|cffff6060WhatTheDamage|r nobody called '" .. rest .. "' in the learned data")
        end
    end,
    options = function() ns.Options:Open() end,
    probe = function() ns.Probe:Run("manual") end,
    samples = function() ns.Samples:Dump() end,
    meter = function() ns.DamageMeter.Read() end,
    reset = function() ns.Samples:Reset() end,
    perf = function() ns.Perf:Report("manual", 20) end,
    exceptions = function()
        ns.Spec:Detect()
        ns.Exceptions:Refresh("manual")
        print("|cffff6060WhatTheDamage|r spec: " .. tostring(ns.Spec:Name()) .. " (" .. tostring(ns.Spec:Token()) ..
            ", " .. tostring(ns.Spec:Role()) .. ")")
        for _, e in ipairs(ns.Exceptions:List()) do
            print("  " .. tostring(e.name) .. " [" .. tostring(e.class or "any") .. "]: " ..
                (e.rank and ("active, rank " .. e.rank) or "inactive"))
        end
    end,
    share = function(rest)
        local kind, target = (rest or ""):match("^(%S*)%s*(.-)$")
        if kind == "" then
            print("|cffff6060/wtd share|r group | party | raid | guild | whisper <name> | channel <name>")
            return
        end
        ns.Share:Send(kind, target)
    end,
    debug = function()
        ns.Config:Set({ "debug" }, not ns.db.debug)
        print("WhatTheDamage debug:", ns.db.debug)
    end,
}

SLASH_WHATTHEDAMAGE1 = "/wtd"
SLASH_WHATTHEDAMAGE2 = "/idmg" -- old name, kept for muscle memory
SlashCmdList.WHATTHEDAMAGE = function(msg)
    local cmd, rest = (msg or ""):match("^(%S+)%s*(.-)$")
    cmd = cmd and cmd:lower() or "data"
    local fn = commands[cmd]
    if fn then
        fn(rest)
    else
        print("|cffff6060/wtd|r data | inspect <name> | raw | log | options | share | probe | samples | meter | perf"
            .. " | exceptions | reset | debug")
    end
end
