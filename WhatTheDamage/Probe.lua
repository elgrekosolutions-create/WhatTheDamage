-- Probe: records which APIs return secret values in the current context.
-- Results go to the log and to WhatTheDamageDB.probes so Claude can read them from SavedVariables.
local _, ns = ...

local Probe = {}
ns.Probe = Probe

local function context()
    local inInstance, instanceType = IsInInstance()
    return string.format("combat=%s instance=%s/%s encounter=%s zone=%s",
        tostring(InCombatLockdown()), tostring(inInstance), tostring(instanceType),
        tostring(Probe.inEncounter or false), tostring(GetRealZoneText()))
end

local function aura(unit, filter)
    if not (C_UnitAuras and C_UnitAuras.GetAuraDataByIndex) then return "no C_UnitAuras" end
    if ns.Auras:Refused() then return "skipped (client refused aura reads this combat)" end
    local ok, a = pcall(C_UnitAuras.GetAuraDataByIndex, unit, 1, filter)
    if not ok then return "ERR " .. tostring(a) end
    if not a then return "(none)" end
    local D = ns.Secret.Describe
    return string.format("spellId=%s name=%s dur=%s exp=%s src=%s points=%s",
        D(a.spellId), D(a.name), D(a.duration), D(a.expirationTime), D(a.sourceUnit),
        ns.Secret.Is(a.points) and "<secret>" or (a.points and D(a.points[1]) or "nil"))
end

function Probe:Run(reason)
    local R = ns.Secret.DescribeReturns
    local lines = {}
    local function add(label, value) lines[#lines + 1] = label .. ": " .. value end

    add("addon", "v" .. ns.version .. " build " .. tostring(ns.build))
    add("context", context())
    add("UnitIsUnit nameplate1target player", R(UnitIsUnit, "nameplate1target", "player"))
    add("UnitThreatSituation player nameplate1", R(UnitThreatSituation, "player", "nameplate1"))
    add("UnitAffectingCombat nameplate1", R(UnitAffectingCombat, "nameplate1"))
    add("UnitName nameplate1", R(UnitName, "nameplate1"))
    add("UnitGUID nameplate1", R(UnitGUID, "nameplate1"))
    add("UnitAttackSpeed nameplate1", R(UnitAttackSpeed, "nameplate1"))
    add("issecretvalue exists", tostring(ns.Secret.supported))
    add("UnitHealth player", R(UnitHealth, "player"))
    add("UnitHealthMax player", R(UnitHealthMax, "player"))
    add("UnitHealth target", R(UnitHealth, "target"))
    add("UnitHealthMax target", R(UnitHealthMax, "target"))
    add("UnitHealth party1", R(UnitHealth, "party1"))
    add("UnitName target", R(UnitName, "target"))
    add("UnitGUID target", R(UnitGUID, "target"))
    add("UnitLevel target", R(UnitLevel, "target"))
    add("UnitClassification target", R(UnitClassification, "target"))
    add("UnitIsUnit targettarget player", R(UnitIsUnit, "targettarget", "player"))
    add("UnitThreatSituation player target", R(UnitThreatSituation, "player", "target"))
    add("UnitCastingInfo target", R(UnitCastingInfo, "target"))
    add("UnitChannelInfo target", R(UnitChannelInfo, "target"))
    add("UnitArmor player", R(UnitArmor, "player"))
    -- form/stance + defensive stats: can we read them in combat? (cached per form if not)
    add("GetShapeshiftFormID", R(GetShapeshiftFormID))
    add("GetShapeshiftForm", R(GetShapeshiftForm))
    add("C_Item.IsEquippedItemType Shields", R(C_Item and C_Item.IsEquippedItemType, "Shields"))
    add("GetShapeshiftFormInfo current", R(GetShapeshiftFormInfo, GetShapeshiftForm and GetShapeshiftForm() or 0))
    add("GetNumShapeshiftForms", R(GetNumShapeshiftForms))
    for school, index in pairs(ns.Mitigation.RESIST_INDEX) do
        add("UnitResistance player " .. school, R(UnitResistance, "player", index))
    end
    add("GetDodgeChance", R(GetDodgeChance))
    add("GetParryChance", R(GetParryChance))
    add("GetBlockChance", R(GetBlockChance))
    add("GetShieldBlock", R(GetShieldBlock))
    add("UnitDefense player", R(UnitDefense or function() end, "player"))
    add("UnitClass party1", R(UnitClass, "party1"))
    add("UnitArmor party1", R(UnitArmor, "party1"))
    add("GetInventoryItemID party1 offhand", R(GetInventoryItemID, "party1", 17))
    add("UnitGetIncomingHeals player", R(UnitGetIncomingHeals, "player"))
    add("UnitGetTotalAbsorbs player", R(UnitGetTotalAbsorbs, "player"))
    add("aura player HARMFUL", aura("player", "HARMFUL"))
    add("aura player HELPFUL", aura("player", "HELPFUL"))
    add("aura target HARMFUL", aura("target", "HARMFUL"))
    add("aura party1 HARMFUL", aura("party1", "HARMFUL"))
    add("aura nameplate1 HARMFUL", aura("nameplate1", "HARMFUL"))
    add("C_DamageMeter", tostring(C_DamageMeter ~= nil))
    -- NOTE: never RegisterEvent("COMBAT_LOG_EVENT_UNFILTERED") to test it: on Forever that call is
    -- ADDON_ACTION_FORBIDDEN (popup "blocked from an action only available to the Blizzard UI").

    ns.Log:Info("probe", "---- probe (" .. tostring(reason) .. ") ----")
    for _, l in ipairs(lines) do ns.Log:Info("probe", l) end

    local probes = ns.store.probes
    probes[#probes + 1] = { t = time(), reason = reason, version = ns.version, build = ns.build, lines = lines }
    while #probes > 40 do table.remove(probes, 1) end
end

local function auto(reason, delay)
    local function wanted() return ns.db and ns.db.devMode and ns.db.autoProbe end
    if not wanted() then return end
    -- re-check when it fires: dev mode may have been switched off meanwhile
    C_Timer.After(delay or 1, function() if wanted() then Probe:Run(reason) end end)
end

ns:On("PLAYER_REGEN_DISABLED", function() auto("combat start", 1.5) end)
-- form/stance changes: is the form readable, and what armor/avoidance does it have (out of combat)?
local lastLoggedForm
ns:On("UPDATE_SHAPESHIFT_FORM", function()
    if not (ns.db and ns.db.devMode) then return end
    C_Timer.After(0.3, function()
        local R = ns.Secret.DescribeReturns
        local form = ns.Mitigation:Form()
        if form == lastLoggedForm then return end -- the event fires 3-4 times per shift (log15)
        lastLoggedForm = form
        local c = ns.Mitigation:FormStats() or {}
        ns.Log:Info("probe", "form changed: index=" .. R(GetShapeshiftForm), "spell=" .. tostring(form),
            "combat=" .. tostring(InCombatLockdown()), "armor now=" .. R(UnitArmor, "player"),
            "cached armor=" .. tostring(c.armor), "dodge=" .. tostring(c.dodge))
    end)
end)
ns:On("ENCOUNTER_START", function(_, name) Probe.inEncounter = true; auto("encounter " .. tostring(name), 2) end)
ns:On("ENCOUNTER_END", function() Probe.inEncounter = false end)
ns:On("PLAYER_ENTERING_WORLD", function(isLogin, isReload)
    if isLogin or isReload then auto("login", 3) end
end)
