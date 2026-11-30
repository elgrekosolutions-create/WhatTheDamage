-- Spec: which specialization the player is in, so learned own values (my:, myheal:, tick:...) are kept
-- per spec (a healer and a dps set of the same character do very different numbers), and so exceptions
-- (Model/Exceptions.lua) can switch on from what this character knows or casts that others don't.
--
-- Detection, best first (re-run on talent/spec events):
--   1. spec API (GetSpecialization + GetSpecializationInfo) when Forever provides it
--   2. talent tree with the most points (GetTalentTabInfo)
--   3. signature spells: a deep talent of one tree known (IsPlayerSpell) or seen cast
-- All of this is UNCONFIRMED on Forever; the log says which path won ("spec: ...").
local _, ns = ...

local Spec = {}
ns.Spec = Spec

-- deep talents that only one tree gets (Classic names). [class] = { { spec, role, names... } }
local SIGNATURE = {
    DRUID = { { "Restoration", "healer", "Swiftmend", "Tree of Life" }, { "Balance", "caster", "Moonkin Form" },
        { "Feral", "melee", "Leader of the Pack", "Mangle (Cat)", "Mangle (Bear)", "Mangle" } },
    MAGE = { { "Fire", "caster", "Combustion", "Blast Wave", "Dragon's Breath" },
        { "Frost", "caster", "Ice Barrier", "Cold Snap", "Summon Water Elemental" },
        { "Arcane", "caster", "Arcane Power", "Presence of Mind" } },
    PRIEST = { { "Shadow", "caster", "Shadowform", "Vampiric Embrace" },
        { "Discipline", "healer", "Power Infusion", "Pain Suppression" },
        { "Holy", "healer", "Circle of Healing", "Spirit of Redemption" } },
    PALADIN = { { "Holy", "healer", "Holy Shock" }, { "Protection", "tank", "Holy Shield", "Avenger's Shield" },
        { "Retribution", "melee", "Repentance", "Crusader Strike", "Seal of Command" } },
    SHAMAN = { { "Restoration", "healer", "Mana Tide Totem", "Earth Shield" },
        { "Elemental", "caster", "Elemental Mastery", "Totem of Wrath" }, { "Enhancement", "melee", "Stormstrike", "Shamanistic Rage" } },
    WARLOCK = { { "Affliction", "caster", "Siphon Life", "Unstable Affliction" },
        { "Demonology", "caster", "Soul Link", "Summon Felguard" }, { "Destruction", "caster", "Conflagrate", "Shadowfury" } },
    WARRIOR = { { "Arms", "melee", "Mortal Strike" }, { "Fury", "melee", "Bloodthirst" },
        { "Protection", "tank", "Shield Slam", "Devastate" } },
    ROGUE = { { "Assassination", "melee", "Cold Blood", "Mutilate" }, { "Combat", "melee", "Adrenaline Rush", "Blade Flurry" },
        { "Subtlety", "melee", "Preparation", "Premeditation", "Shadowstep" } },
    HUNTER = { { "Beast Mastery", "ranged", "Bestial Wrath" }, { "Marksmanship", "ranged", "Trueshot Aura" },
        { "Survival", "ranged", "Wyvern Sting" } },
}
Spec.SIGNATURE = SIGNATURE

local cur = { token = nil, name = nil, role = nil, via = nil }
Spec.seen = {} -- [spellID] = true and [lower name] = true: spells we cast this session

local function class()
    local _, c = UnitClass("player")
    return ns.Secret.Str(c)
end

--- Is `nameOrID` a spell this character has (spellbook/talent) or was seen casting?
--- true / false (readable: not known) / nil (can't tell: API missing or the answer is secret, e.g. in combat)
function Spec:Has(nameOrID)
    if type(nameOrID) == "number" then
        if self.seen[nameOrID] then return true end
        if not IsPlayerSpell then return nil end
        return ns.Secret.Bool(IsPlayerSpell(nameOrID))
    end
    local lname = nameOrID:lower()
    if self.seen[lname] then return true end
    -- by-name lookup: only returns spells the client knows; guarded, some clients reject names
    local ok, info = pcall(function() return C_Spell and C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(nameOrID) end)
    if not ok then return nil end
    if type(info) ~= "table" then return false end
    local id = ns.Secret.Num(info.spellID)
    if not id or not IsPlayerSpell then return nil end
    return ns.Secret.Bool(IsPlayerSpell(id))
end

local function fromApi()
    local get = (C_SpecializationInfo and C_SpecializationInfo.GetSpecialization) or GetSpecialization
    local info = (C_SpecializationInfo and C_SpecializationInfo.GetSpecializationInfo) or GetSpecializationInfo
    if not get or not info then return end
    local ok, idx = pcall(get)
    idx = ok and ns.Secret.Num(idx)
    if not idx or idx <= 0 then return end
    local ok2, id, name, _, _, role = pcall(info, idx)
    id = ok2 and ns.Secret.Num(id)
    if not id or id <= 0 then return end
    local r = ns.Secret.Str(role)
    name = ns.Secret.Str(name)
    -- Forever's spec API gives ONE spec per class, named like the class ("Mage" 1482, log 2026-11-30):
    -- says nothing about the talent tree -> ignore it and let talents / signature spells decide
    local className = ns.Secret.Str(UnitClass("player"))
    if not name or name == className then return end
    return "s" .. id, name, r and r:lower(), "api"
end

local function fromTalents()
    if not GetNumTalentTabs or not GetTalentTabInfo then return end
    local ok, n = pcall(GetNumTalentTabs)
    if not ok or not n or n <= 0 then return end
    local best, bestPts, bestName = nil, 0, nil
    for i = 1, n do
        -- Classic returns name, icon, pointsSpent; later clients id, name, desc, icon, pointsSpent: take
        -- the first number after the name-like fields
        local r = { pcall(GetTalentTabInfo, i) }
        if r[1] then
            local name, pts
            for j = 2, #r do
                local v = r[j]
                if type(v) == "string" and not name and not v:find("/", 1, true) and not v:find("\\", 1, true) then name = v end
                if type(v) == "number" and j > 2 and v < 100 and not pts and name then pts = v end
            end
            if pts and pts > bestPts then best, bestPts, bestName = i, pts, name end
        end
    end
    if best then return "t" .. best, bestName, nil, "talents" end
end

local function fromSignature()
    for _, s in ipairs(SIGNATURE[class() or ""] or {}) do
        for i = 3, #s do
            if Spec:Has(s[i]) == true then return "n" .. s[1]:gsub("%W", ""), s[1], s[2], "spell " .. s[i] end
        end
    end
end

local function roleFor(name)
    for _, s in ipairs(SIGNATURE[class() or ""] or {}) do
        if s[1] == name then return s[2] end
    end
end

function Spec:Detect()
    local token, name, role, via = fromApi()
    if not token then token, name, role, via = fromTalents() end
    if not token then token, name, role, via = fromSignature() end
    role = role or roleFor(name)
    -- nothing readable (in combat the answers can be secret): keep what we had, else the last spec this
    -- character was seen in (saved out of combat)
    local saved = WhatTheDamageCharDB and WhatTheDamageCharDB.spec
    -- in combat the answers can be secret or partial (log: api spec unreadable -> signature -> back):
    -- never switch spec mid-fight, only fill it in when unknown
    if cur.token and InCombatLockdown() then return cur.token end
    if not token then
        if cur.token then return cur.token end
        if saved then token, name, role, via = saved.token, saved.name, saved.role, "saved (" .. tostring(saved.via) .. ")" end
    elseif WhatTheDamageCharDB and not InCombatLockdown() then
        WhatTheDamageCharDB.spec = { token = token, name = name, role = role, via = via }
    end
    if token ~= cur.token then
        local old = cur.name
        cur.token, cur.name, cur.role, cur.via = token, name, role, via
        ns.Log:Info("spec", "spec: " .. tostring(name) .. " (" .. tostring(token) .. ", " .. tostring(role) ..
            ") via " .. tostring(via) .. (old and (" was " .. old) or ""))
        ns:Fire("ID_SPEC_CHANGED", token, name, role)
    end
    return token
end

--- Short key suffix for the current spec ("s105", "t3", "nRestoration"), nil when unknown.
function Spec:Token() return cur.token end
function Spec:Name() return cur.name end
function Spec:Role() return cur.role end

local function redetect() if ns.store then Spec:Detect() end end
ns:On("PLAYER_ENTERING_WORLD", redetect)
for _, ev in ipairs({ "PLAYER_TALENT_UPDATE", "ACTIVE_TALENT_GROUP_CHANGED", "PLAYER_SPECIALIZATION_CHANGED",
    "CHARACTER_POINTS_CHANGED", "TRAIT_CONFIG_UPDATED", "PLAYER_REGEN_ENABLED", "SPELLS_CHANGED", "LEARNED_SPELL_IN_TAB" }) do
    ns:On(ev, redetect)
end

-- a spell we cast that we hadn't seen: may reveal the spec or switch an exception on
ns:On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellID)
    if unit ~= "player" then return end
    local id = ns.Secret.Num(spellID)
    if not id or Spec.seen[id] then return end
    Spec.seen[id] = true
    local name = C_Spell and C_Spell.GetSpellName and ns.Secret.Str(C_Spell.GetSpellName(id))
    if name then Spec.seen[name:lower()] = true end
    if not cur.token or cur.via and cur.via:find("^spell") then Spec:Detect() end
    ns:Fire("ID_SPELL_FIRST_SEEN", id, name)
end)
