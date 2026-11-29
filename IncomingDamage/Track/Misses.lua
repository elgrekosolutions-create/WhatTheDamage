-- Misses: UNIT_COMBAT reports MISS / RESIST / IMMUNE / DODGE / ... for a unit. When one arrives
-- for our target right after our cast (or for us right after an enemy cast), that cast did no
-- damage: drop its in-flight segment and (for our DoTs) the DoT timer, on that frame.
-- Registered on its own frame at login (option detectMisses) so a client that forbids it can't
-- break the rest; payload fields may be secret in combat -> the first event is logged for checking.
local _, ns = ...

local MISS = {
    MISS = true, RESIST = true, IMMUNE = true, EVADE = true, DODGE = true, PARRY = true,
    DEFLECT = true, REFLECT = true, BLOCK = false, ABSORB = false,
}
local MATCH_WINDOW = 0.8 -- s between our cast finishing and the miss report
local loggedFirst = false

local function onCombat(unit, action, flagText, amount)
    local S = ns.Secret
    if not loggedFirst then
        loggedFirst = true
        ns.Log:Info("misses", "UNIT_COMBAT seen:", unit, "action=", action, "flag=", flagText, "amount=", amount)
    end
    action = S.Str(action)
    if not action or not MISS[action] then return end
    -- a "RESIST" with damage is a partial resist, not a miss
    if action == "RESIST" and (S.Num(amount) or 0) > 0 then return end
    if unit == "target" then
        local id = ns.OwnDots:Recent(MATCH_WINDOW)
        if id then ns.OwnDots:Cancel(id) end
        ns.Casts:DropInFlight("target")
    elseif unit == "player" then
        ns.Casts:DropInFlight("player")
    end
    ns.Log:Debug("misses", unit, action)
end

ns:On("ID_LOGIN", function()
    if not ns.db.detectMisses then return end
    local f = CreateFrame("Frame")
    local ok, err = pcall(f.RegisterUnitEvent, f, "UNIT_COMBAT", "target", "player")
    if not ok then
        ns.Log:Warn("misses", "UNIT_COMBAT not available:", err)
        return
    end
    f:SetScript("OnEvent", function(_, _, ...)
        local t0 = ns.Perf.Clock()
        local okc, e = pcall(onCombat, ...)
        if not okc then ns.Log:ErrorOnce("misses", e) end
        ns.Perf:Add("event:UNIT_COMBAT", ns.Perf.Clock() - t0)
    end)
end)
