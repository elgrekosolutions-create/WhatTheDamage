-- Judgement (paladin): unleashes the active seal on the target (reference/forever/spells.tsv, seal tooltips
-- "Unleashing this Seal's energy ..."). It doesn't consume the seal. What it does depends on the seal:
--   Righteousness / Fury / Command: instant Holy damage ("cause 36 to 38 Holy damage"). The meter lists it as
--     "Judgement of <X>" (Righteousness: 20280), never as the Judgement cast (20271), so it is learned here per
--     seal: `myjudge:<seal name>` = meter total / our Judgement casts made with that seal.
--   Crusader: the target takes "up to N" more Holy damage from each Holy hit for 40 s; our melee strikes
--     refresh it. Added to our Holy damage on that target (seal procs, Holy Strike's bonus, Judgement damage).
--   Justice / Light / Wisdom: no damage.
-- Target auras are unreadable in combat, so the judgement is tracked from our own casts. Only one judgement
-- per paladin is active at a time.
local _, ns = ...

local J = {}
ns.Judgement = J

local JUDGE_NAMES = { ["Judgement"] = true, ["Swift Judgement"] = true }
local CRUSADER_TIME = 40
-- judgements that stay on the target (a new one replaces the old); the others are instant damage
local LASTING = { ["Seal of Justice"] = true, ["Seal of Light"] = true, ["Seal of Wisdom"] = true }

local crusader = { untilT = 0, bonus = 0, guid = nil }
local judgeCasts = {}       -- seal name -> Judgement casts this fight
local crusaderHits = 0      -- melee hits this fight while the Crusader judgement was on our target

local function now() return GetTime() end

local function spellName(id)
    local info = id and C_Spell and C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(id)
    return info and ns.Secret.Str(info.name)
end

local function desc(id)
    return id and C_Spell and C_Spell.GetSpellDescription and ns.Secret.Str(C_Spell.GetSpellDescription(id))
end

function J:IsJudgement(id)
    local n = spellName(id)
    return n ~= nil and JUDGE_NAMES[n] == true
end

--- The text after "Unleashing this Seal's energy" in a seal's tooltip (its Judgement effect), commas removed.
local function judgeText(sealID)
    local text = desc(sealID)
    if not text then return nil end
    text = text:gsub(",", "")
    return text:match("Unleashing this Seal's energy(.*)")
end

local function targetGUID()
    local g = UnitGUID("target")
    return g and ns.Secret.Str(g) or nil
end

--- Extra Holy damage per Holy hit on `unit` from our Judgement of the Crusader (0 if none).
function J:HolyBonus(unit)
    if crusader.untilT <= now() or unit ~= "target" then return 0 end
    local g = targetGUID()
    if crusader.guid and g and g ~= crusader.guid then return 0 end
    return crusader.bonus
end

--- Our spell deals Holy damage (seal procs, Holy Strike's "as Holy damage" part, Judgement damage)?
function J:IsHoly(id)
    if self:IsJudgement(id) then return true end
    local text = desc(id)
    return text ~= nil and text:find("Holy damage") ~= nil
end

--- Expected damage of a Judgement cast now (active seal): learned per seal, else the seal's tooltip.
--- amount, conf; 0, 0 for seals whose judgement does no damage.
function J:Estimate(unit)
    local seal, sealID = ns.Swing:Seal()
    if not seal then return 0, 0 end
    local amount, conf = 0, 0
    local mean, n = ns.Samples:Mean("myjudge:" .. seal, ns.db.sampleWindow)
    if mean and n > 0 then
        amount, conf = mean, n / (n + 1)
    else
        local t = judgeText(sealID)
        local lo, hi
        if t then lo, hi = t:match("(%d+) to (%d+) Holy damage") end
        if lo then amount = (tonumber(lo) + tonumber(hi)) / 2 end
    end
    if amount <= 0 then return 0, 0 end
    return amount + self:HolyBonus(unit or "target"), conf
end

--- A melee hit of ours landed (auto swing or weapon strike): refreshes the Crusader judgement.
function J:OnMeleeHit()
    if crusader.untilT > now() then
        crusader.untilT = now() + CRUSADER_TIME
        if InCombatLockdown() then crusaderHits = crusaderHits + 1 end
    end
end

--- This fight: Judgement casts made with `seal`, and melee hits made under our Crusader judgement (+bonus each).
function J:FightJudgements(seal) return judgeCasts[seal] or 0 end
function J:FightCrusaderHits() return crusaderHits, crusader.bonus end

--- Meter spell name "Judgement of Righteousness" -> "Seal of Righteousness" (nil if not a judgement).
function J.SealOfMeterName(name)
    local x = name and name:match("^Judgement of (.+)$")
    return x and ("Seal of " .. x) or nil
end

ns:On("PLAYER_REGEN_DISABLED", function()
    if ns.Util.combatResumed then return end -- same fight continues
    wipe(judgeCasts); crusaderHits = 0
end)
ns:On("PLAYER_DEAD", function() crusader.untilT = 0 end)

ns:On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellID)
    if unit ~= "player" then return end
    local id = ns.Secret.Num(spellID)
    if not id then return end
    if J:IsJudgement(id) then
        local seal, sealID = ns.Swing:Seal()
        if not seal then return end
        judgeCasts[seal] = (judgeCasts[seal] or 0) + 1
        if seal == "Seal of the Crusader" then
            local t = judgeText(sealID)
            crusader.bonus = tonumber(t and t:match("Holy damage taken by up to (%d+)")) or crusader.bonus
            crusader.untilT, crusader.guid = now() + CRUSADER_TIME, targetGUID()
        elseif LASTING[seal] then
            crusader.untilT = 0 -- one lasting judgement per paladin: a new one replaces it
        end
        if ns.db.devMode then ns.Log:Debug("judge", seal, "crusader bonus", crusader.bonus) end
    elseif ns.Priors:IsWeaponBased(id) and not ns.Priors:IsRangedWeapon(id) then
        J:OnMeleeHit()
    end
end)

-- tests
function J:_Reset()
    crusader.untilT, crusader.bonus, crusader.guid = 0, 0, nil
    wipe(judgeCasts); crusaderHits = 0
end
