-- Misses: UNIT_COMBAT reports MISS / RESIST / IMMUNE / DODGE / ... for a unit. When one arrives
-- for our target right after our cast (or for us right after an enemy cast), that cast did no
-- damage: drop its in-flight segment and (for our DoTs) the DoT timer, on that frame.
-- Registered on its own frame at login (always on) so a client that forbids it can't
-- break the rest; payload fields may be secret in combat -> the first event is logged for checking.
local _, ns = ...

local MISS = {
    MISS = true, RESIST = true, IMMUNE = true, EVADE = true, DODGE = true, PARRY = true,
    DEFLECT = true, REFLECT = true, BLOCK = false, ABSORB = false,
}
local PHYSICAL_ONLY = { DODGE = true, PARRY = true, BLOCK = true, DEFLECT = true }
local loggedFirst = false

-- Hits landed on the player this fight (action is readable in combat, amount is not). The damage
-- meter has totals but no hit counts; with only melee in the fight, total / wounds = per hit.
local Misses = { fight = { wounds = 0, avoided = 0, unreadable = 0 } }
ns.Misses = Misses
ns:On("PLAYER_REGEN_DISABLED", function()
    if ns.Util.combatResumed then return end -- same fight continues
    local f = Misses.fight
    f.wounds, f.avoided, f.unreadable = 0, 0, 0
end)

local function onCombat(unit, action, flagText, amount)
    local S = ns.Secret
    if not loggedFirst then
        loggedFirst = true
        ns.Log:Info("misses", "UNIT_COMBAT seen:", unit, "action=", action, "flag=", flagText, "amount=", amount)
    end
    if unit == "target" and ns.db.devMode then
        -- crit check (Ignite): is flagText ("CRITICAL", "CRUSHING", "GLANCING") readable in combat?
        ns.Log:Info("crit", "UNIT_COMBAT target", "action=" .. S.Describe(action), "flag=" .. S.Describe(flagText),
            "amount=" .. S.Describe(amount), "combat=" .. tostring(InCombatLockdown()))
    end
    action = S.Str(action)
    if unit == "target" then
        -- the hand of ours this hit was (nil = not our swing); a readable CRITICAL -> Track/Crits (Ignite, Deep Wounds)
        local hand = ns.Swing and ns.Swing:TargetCombat(action)
        if action == "WOUND" and S.Str(flagText) == "CRITICAL" then ns.Crits:Target(hand) end
        ns:Fire("ID_TARGET_COMBAT", action, hand) -- class modules (Shaman: Overload's second hit)
    end
    if unit == "player" and InCombatLockdown() then
        local f = Misses.fight
        if not action then f.unreadable = f.unreadable + 1
        elseif action == "WOUND" then f.wounds = f.wounds + 1
        elseif MISS[action] then f.avoided = f.avoided + 1 end
    end
    if not action or not MISS[action] then return end
    -- a "RESIST" with damage is a partial resist, not a miss
    if action == "RESIST" and (S.Num(amount) or 0) > 0 then return end
    if unit == "target" then
        -- dodge/parry/block only happen to physical attacks: usually our pet's or a groupmate's melee
        -- (log 12-06: a pet parry cancelled our Immolate). Spells and their missiles can't be dodged.
        if PHYSICAL_ONLY[action] then
            local id = ns.OwnDots:Recent()
            if id and ns.OwnDots:IsPhysical(id) then ns.OwnDots:Cancel(id) end
            return
        end
        local id = ns.OwnDots:Recent()
        if id then ns.OwnDots:Cancel(id) end
        ns.Casts:DropInFlight("target")
    elseif unit == "player" then
        ns.Casts:DropInFlight("player")
    end
    ns.Log:Debug("misses", unit, action)
end

ns:On("ID_LOGIN", function()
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
