-- Paladin: seals and Judgement (Classes/Classes.lua hooks). Everything paladin-specific lives here.
--
-- Seals: extra damage on every melee hit (autos and weapon strikes). Which seal is up = our own "Seal of ..."
--   cast (30 s), or a player buff scan out of combat (after /reload). Learned per seal name from the meter
--   (`myseal:<name>` = seal damage per melee hit); prior = a plain tooltip number (Fury).
-- Judgement: unleashes the active seal on the target (reference/forever/spells.tsv, seal tooltips
--   "Unleashing this Seal's energy ..."). It doesn't consume the seal. What it does depends on the seal:
--   Righteousness / Fury / Command: instant Holy damage ("cause 36 to 38 Holy damage"). The meter lists it as
--     "Judgement of <X>" (Righteousness: 20280), never as the Judgement cast (20271), so it is learned per
--     seal: `myjudge:<seal name>` = meter total / our Judgement casts made with that seal.
--   Crusader: the target takes "up to N" more Holy damage from each Holy hit for 40 s; our melee strikes
--     refresh it. Added to our Holy damage on that target (seal procs, Holy Strike's bonus, Judgement damage).
--   Justice / Light / Wisdom: no damage.
-- Target auras are unreadable in combat, so the judgement is tracked from our own casts. Only one judgement
-- per paladin is active at a time.
local _, ns = ...

local P = {}
ns.Paladin = P

local JUDGE_NAMES = { ["Judgement"] = true, ["Swift Judgement"] = true }
local CRUSADER_TIME, SEAL_TIME = 40, 30
-- judgements that stay on the target (a new one replaces the old); the others are instant damage
local LASTING = { ["Seal of Justice"] = true, ["Seal of Light"] = true, ["Seal of Wisdom"] = true }
-- seals whose Holy damage lands on EVERY melee hit (Command only procs sometimes)
P.EVERY_HIT_SEALS = { ["Seal of Righteousness"] = true, ["Seal of Fury"] = true }

local seal = { name = nil, id = nil, untilT = 0 }
local crusader = { untilT = 0, bonus = 0, guid = nil }
local judgeCasts = {}       -- seal name -> Judgement casts this fight
local crusaderHits = 0      -- melee hits this fight while the Crusader judgement was on our target

local function now() return GetTime() end
local function spellName(id) return ns.Util.SpellName(id) end
local function setSeal(name, id, untilT) seal.name, seal.id, seal.untilT = name, id, untilT end

local function desc(id)
    return id and C_Spell and C_Spell.GetSpellDescription and ns.Secret.Str(C_Spell.GetSpellDescription(id))
end

local function targetGUID() return ns.Secret.Str(UnitGUID("target")) end

--- The text after "Unleashing this Seal's energy" in a seal's tooltip (its Judgement effect), commas removed.
local function judgeText(sealID)
    local text = desc(sealID)
    if not text then return nil end
    text = text:gsub(",", "")
    return text:match("Unleashing this Seal's energy(.*)")
end

------------------------------------------------------------------ seals

--- Active seal (name, spellID) or nil.
function P:Seal()
    if seal.name and seal.untilT > now() then return seal.name, seal.id end
end

--- Seal damage added to one melee hit on `unit` (0 without a damaging seal), with our Judgement of the
--- Crusader's Holy bonus on every-hit seals. amount, conf
function P:SealPerHit(unit)
    local name, id = self:Seal()
    if not name then return 0, 0 end
    local bonus = self.EVERY_HIT_SEALS[name] and self:HolyBonus(unit or "target") or 0
    local mean, n = ns.Samples:Mean("myseal:" .. name, ns.db.sampleWindow)
    if mean and n > 0 then return mean + bonus, n / (n + 1) end
    local text = desc(id)
    local flat = text and tonumber(text:match("melee attacks? to deal an additional (%d+)"))
    return flat and flat + bonus or 0, 0
end

local function scanSeal()
    if InCombatLockdown() or not (C_UnitAuras and C_UnitAuras.GetAuraDataByIndex) then return end
    for i = 1, 40 do
        local ok, a = pcall(C_UnitAuras.GetAuraDataByIndex, "player", i, "HELPFUL")
        if not ok or not a then break end
        local name = ns.Secret.Str(a.name)
        if name and name:find("^Seal of") then
            local exp = ns.Secret.Num(a.expirationTime)
            setSeal(name, ns.Secret.Num(a.spellId), exp and exp > 0 and exp or now() + SEAL_TIME)
            return
        end
    end
    setSeal(nil, nil, 0)
end

------------------------------------------------------------------ judgement

function P:IsJudgement(id)
    local n = spellName(id)
    return n ~= nil and JUDGE_NAMES[n] == true
end

--- Extra Holy damage per Holy hit on `unit` from our Judgement of the Crusader (0 if none).
function P:HolyBonus(unit)
    if crusader.untilT <= now() or unit ~= "target" then return 0 end
    local g = targetGUID()
    if crusader.guid and g and g ~= crusader.guid then return 0 end
    return crusader.bonus
end

--- Our spell deals Holy damage (seal procs, Holy Strike's "as Holy damage" part, Judgement damage)?
function P:IsHoly(id)
    if self:IsJudgement(id) then return true end
    local text = desc(id)
    return text ~= nil and text:find("Holy damage") ~= nil
end

--- Expected damage of a Judgement cast now (active seal): learned per seal, else the seal's tooltip.
--- amount, conf; 0, 0 for seals whose judgement does no damage.
function P:Estimate(unit)
    local sname, sealID = self:Seal()
    if not sname then return 0, 0 end
    local amount, conf = 0, 0
    local mean, n = ns.Samples:Mean("myjudge:" .. sname, ns.db.sampleWindow)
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

--- This fight: Judgement casts made with `seal`, and melee hits made under our Crusader judgement (+bonus each).
function P:FightJudgements(s) return judgeCasts[s] or 0 end
function P:FightCrusaderHits() return crusaderHits, crusader.bonus end

--- Meter spell name "Judgement of Righteousness" -> "Seal of Righteousness" (nil if not a judgement).
function P.SealOfMeterName(name)
    local x = name and name:match("^Judgement of (.+)$")
    return x and ("Seal of " .. x) or nil
end

------------------------------------------------------------------ class hooks (Classes/Classes.lua)

function P:CastEstimate(rec, unit)
    if rec.spellID and self:IsJudgement(rec.spellID) then return self:Estimate(unit) end
end

function P:MeleeBonus(unit) return self:SealPerHit(unit) end

function P:SpellBonus(id, unit)
    return self:IsHoly(id) and self:HolyBonus(unit) or 0 -- Holy Strike's Holy share under Crusader
end

--- A melee hit of ours landed (auto swing or weapon strike): refreshes the Crusader judgement.
function P:OnMeleeHit()
    if crusader.untilT > now() then
        crusader.untilT = now() + CRUSADER_TIME
        if InCombatLockdown() then crusaderHits = crusaderHits + 1 end
    end
end

function P:Refresh() scanSeal() end

--- Meter DamageDone entries that are judgements or seal procs (no cast of that ID: the meter names them
--- "Judgement of X" / "Seal of X"). true = learned here, the generic own-spell learning skips them.
function P:LearnMeter(sname, id, amount)
    if not sname or ns.Casts:OwnCount(id) > 0 then return false end
    local judged = self.SealOfMeterName(sname)
    if judged then
        -- per Judgement cast made with that seal (we cast Judgement, 20271)
        local casts = self:FightJudgements(judged)
        if casts > 0 then
            ns.Samples:Add("myjudge:" .. judged, amount / casts, 1, { name = sname, kind = "mycast" })
            ns.Log:Info("learn", "myjudge:" .. judged, string.format("perCast=%.1f total=%d casts=%d", amount / casts, amount, casts))
        else
            ns.Log:Info("learn", "myjudge:" .. judged, "skipped: no Judgement cast with that seal counted", "total=" .. amount)
        end
        return true
    end
    if sname:find("^Seal of") then
        -- seal damage on our melee hits: per hit = total / (auto swings + weapon strikes)
        local swings, _, pvp = ns.Swing:FightSwings()
        local hits = swings + ns.Casts:OwnMeleeStrikes()
        -- without our Judgement of the Crusader's bonus (added back when it is up)
        local jHits, jBonus = self:FightCrusaderHits()
        local raw = amount
        if self.EVERY_HIT_SEALS[sname] then amount = math.max(0, amount - jHits * jBonus) end
        if amount <= 0 then
            -- (log 12-02: Seal of Fury total=0 after the bonus took all of it -> nothing learned, no row)
            ns.Log:Info("learn", "myseal:" .. sname, string.format("skipped: Crusader bonus (%d hits x %s) >= the seal's total %d",
                jHits, tostring(jBonus), raw))
            return true
        end
        if hits > 0 and not pvp then
            ns.Samples:Add("myseal:" .. sname, amount / hits, 1, { name = sname, kind = "mycast" })
            ns.Log:Info("learn", "myseal:" .. sname, string.format("perHit=%.1f total=%d hits=%d (swings %d)",
                amount / hits, amount, hits, swings))
        end
        return true
    end
    return false
end

ns.Classes:Define("PALADIN", P)

------------------------------------------------------------------ events

ns:On("PLAYER_REGEN_DISABLED", function()
    if ns.Util.combatResumed then return end -- same fight continues
    wipe(judgeCasts); crusaderHits = 0
end)
ns:On("PLAYER_DEAD", function() crusader.untilT = 0; setSeal(nil, nil, 0) end)

ns:On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellID)
    if unit ~= "player" then return end
    local id = ns.Secret.Num(spellID)
    if not id then return end
    local sname = spellName(id)
    if sname and sname:find("^Seal of") then setSeal(sname, id, now() + SEAL_TIME) end
    if P:IsJudgement(id) then
        local s, sealID = P:Seal()
        if not s then return end
        judgeCasts[s] = (judgeCasts[s] or 0) + 1
        if s == "Seal of the Crusader" then
            local t = judgeText(sealID)
            crusader.bonus = tonumber(t and t:match("Holy damage taken by up to (%d+)")) or crusader.bonus
            crusader.untilT, crusader.guid = now() + CRUSADER_TIME, targetGUID()
        elseif LASTING[s] then
            crusader.untilT = 0 -- one lasting judgement per paladin: a new one replaces it
        end
        if ns.db.devMode then ns.Log:Debug("judge", s, "crusader bonus", crusader.bonus) end
    elseif ns.Priors:IsWeaponBased(id) and not ns.Priors:IsRangedWeapon(id) then
        P:OnMeleeHit()
    end
end)

-- tests
function P:Reset()
    crusader.untilT, crusader.bonus, crusader.guid = 0, 0, nil
    wipe(judgeCasts); crusaderHits = 0
    setSeal(nil, nil, 0)
end
P._Reset = P.Reset
