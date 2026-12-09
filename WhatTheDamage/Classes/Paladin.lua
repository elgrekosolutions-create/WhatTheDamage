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

-- What we assume about any player of this class (enemies, allies, us) when nothing better is known.
-- Base stats are Classic, race-averaged, UNCONFIRMED on Forever.
P.PROFILE = {
    armor = "plate",           -- armor type (enemy player armor by group)
    spellPower = 0.5,         -- share of a pure caster's gear spell power their gear carries (0 = none)
    attackPower = 0.9,        -- share of a melee class's attack power
    busy = 0.18,               -- share of a fight spent casting (tools/sim/backtest.lua, 12-04)
    base60 = { str = 105, agi = 65, sta = 100, int = 70, spi = 75 },
    -- deep talents only one tree gets (spec detection): { spec, role, spell names... }
    signature = {
        { "Holy", "healer", "Holy Shock" }, { "Protection", "tank", "Holy Shield", "Avenger's Shield" },
        { "Retribution", "melee", "Repentance", "Crusader Strike", "Seal of Command" },
    },
}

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
local sealHits = {}         -- seal name -> our melee hits this fight while that seal was up (log 12-09: a mid-fight
                            -- seal switch divided each seal's total over every hit of the fight)

local function now() return GetTime() end
local function spellName(id) return ns.Util.EnName(id) end
local function setSeal(name, id, untilT) seal.name, seal.id, seal.untilT = name, id, untilT end

local function desc(id)
    return ns.Priors:DescriptionText(id)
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
        local sid = ns.Secret.Num(a.spellId)
        local name = (sid and ns.Util.EnName(sid)) or ns.Secret.Str(a.name)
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
    local s = InCombatLockdown() and self:Seal()
    if s then sealHits[s] = (sealHits[s] or 0) + 1 end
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
        local hits = sealHits[sname] or 0
        if hits <= 0 then hits = swings + ns.Casts:OwnMeleeStrikes() end -- seal not seen (cast before /reload)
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

-- BEGIN GENERATED talent trees (tools/spec/talenttrees.lua from reference/forever, don't hand-edit)
-- luacheck: push ignore 631
-- Talent trees in the game's order: { name, role, nodes = { nodeID... }, talents = { [name] = { node, max,
--   level } } }. Classes:Talent(name) reads our rank from these.
ns.Classes:SetData("PALADIN", "talentTrees", {
    { name = "Holy", role = "healer", nodes = { 105335, 113630, 105333, 110871, 105334, 105327, 105325, 105329, 105704, 105324, 110873, 105330, 110872, 105323, 113631, 105321, 105320 }, talents = {
        ["Spiritual Focus"] = { node = 105335, max = 5, level = 10 },
        ["Divine Strength"] = { node = 113630, max = 5, level = 10 },
        ["Healing Light"] = { node = 105333, max = 3, level = 15 },
        ["Reverence"] = { node = 110871, max = 2, level = 15 },
        ["Improved Seals"] = { node = 105334, max = 5, level = 15 },
        ["Purifying Power"] = { node = 105327, max = 2, level = 15 },
        ["Divine Favor"] = { node = 105325, max = 1, level = 20 },
        ["Illumination"] = { node = 105329, max = 5, level = 20 },
        ["Holy Conduit"] = { node = 105704, max = 2, level = 20 },
        ["Divine Precision"] = { node = 105324, max = 2, level = 25 },
        ["Infusion of Light"] = { node = 110873, max = 2, level = 25 },
        ["Oath of Light"] = { node = 105330, max = 1, level = 25 },
        ["Consecrated Ground"] = { node = 110872, max = 2, level = 30 },
        ["Holy Shock"] = { node = 105323, max = 1, level = 30 },
        ["Boundless Light"] = { node = 113631, max = 2, level = 30 },
        ["Holy Power"] = { node = 105321, max = 5, level = 35 },
        ["Light's Vigil"] = { node = 105320, max = 1, level = 40 },
    } },
    { name = "Protection", role = "tank", nodes = { 105332, 105626, 105638, 105637, 105632, 105625, 105633, 110874, 105630, 110878, 105634, 105636, 105639, 105628, 105627, 110879, 110875 }, talents = {
        ["Divine Intellect"] = { node = 105332, max = 5, level = 10 },
        ["Redoubt"] = { node = 105626, max = 5, level = 10 },
        ["Precision"] = { node = 105638, max = 3, level = 15 },
        ["Guardian's Favor"] = { node = 105637, max = 2, level = 15 },
        ["Sacred Duty"] = { node = 105632, max = 2, level = 15 },
        ["Templar's Bulwark"] = { node = 105625, max = 1, level = 20 },
        ["Improved Hammer of Justice"] = { node = 105633, max = 3, level = 20 },
        ["Shield Specialization"] = { node = 110874, max = 2, level = 20 },
        ["Toughness"] = { node = 105630, max = 5, level = 20 },
        ["Swift Judgement"] = { node = 110878, max = 1, level = 25 },
        ["Improved Righteous Fury"] = { node = 105634, max = 3, level = 25 },
        ["Anticipation"] = { node = 105636, max = 5, level = 25 },
        ["Stoicism"] = { node = 105639, max = 2, level = 30 },
        ["Holy Shield"] = { node = 105628, max = 1, level = 30 },
        ["Reckoning"] = { node = 105627, max = 5, level = 30 },
        ["Iron Creed"] = { node = 110879, max = 3, level = 35 },
        ["Shieldsworn"] = { node = 110875, max = 1, level = 40 },
    } },
    { name = "Retribution", role = "damage", nodes = { 105707, 105706, 105705, 105703, 105701, 105702, 105331, 105696, 105699, 105698, 105700, 105697, 113629, 105694, 105693, 110882, 105692 }, talents = {
        ["Deflection"] = { node = 105707, max = 5, level = 10 },
        ["Benediction"] = { node = 105706, max = 5, level = 10 },
        ["Improved Judgement"] = { node = 105705, max = 2, level = 15 },
        ["Conviction"] = { node = 105703, max = 3, level = 15 },
        ["Sanctified Judgement"] = { node = 105701, max = 3, level = 15 },
        ["Vindication"] = { node = 105702, max = 3, level = 20 },
        ["Unyielding Faith"] = { node = 105331, max = 2, level = 20 },
        ["Seal of Command"] = { node = 105696, max = 1, level = 20 },
        ["Pursuit of Justice"] = { node = 105699, max = 2, level = 20 },
        ["Eye for an Eye"] = { node = 105698, max = 2, level = 25 },
        ["Sacred Arbiter"] = { node = 105700, max = 1, level = 25 },
        ["Two-Handed Weapon Specialization"] = { node = 105697, max = 3, level = 25 },
        ["Turn Evil"] = { node = 113629, max = 2, level = 30 },
        ["Repentance"] = { node = 105694, max = 1, level = 30 },
        ["Vengeance"] = { node = 105693, max = 3, level = 30 },
        ["Champion of the Light"] = { node = 110882, max = 5, level = 35 },
        ["Unsealed Wrath"] = { node = 105692, max = 1, level = 40 },
    } },
})
-- luacheck: pop
-- END GENERATED talent trees

-- BEGIN GENERATED talent effects (tools/spec/talentmods.lua from reference/forever, don't hand-edit)
-- luacheck: push ignore 631
-- Talent effects (what PlayerModel applies for this class): { talent, node, tree (talent tree order), level, max,
--   mods = { { k = dmg|crit|heal|periodic|critbonus, pct (at max rank), spells = {names} | schools | all | instant }
--   | { k = dur, sec, spells } | { k = stat, stat, pct } | { k = power, power = sp|heal|ap, from = int|spi|level, pct,
--   cond = form|pet } } }
ns.Classes:SetData("PALADIN", "talentMods", {
    { talent = "Divine Strength", node = 113630, tree = 1, level = 10, max = 5, mods = { { k = "stat", stat = "str", pct = 10 } } },
    { talent = "Healing Light", node = 105333, tree = 1, level = 15, max = 3, mods = { { k = "heal", pct = 12, spells = { "Holy Light", "Flash of Light", "Holy Shock" } } } },
    { talent = "Improved Seals", node = 105334, tree = 1, level = 15, max = 5, mods = { { k = "dmg", pct = 15, spells = { "Seals", "Judgements" } } } },
    { talent = "Divine Intellect", node = 105332, tree = 2, level = 10, max = 5, mods = { { k = "stat", stat = "int", pct = 10 } } },
    { talent = "Sacred Arbiter", node = 105700, tree = 3, level = 25, max = 1, mods = { { k = "dmg", pct = 20, spells = { "Holy Strike" } } } },
    { talent = "Champion of the Light", node = 110882, tree = 3, level = 35, max = 5, mods = { { k = "power", power = "sp", from = "int", pct = 60 } } },
})
-- luacheck: pop
-- END GENERATED talent effects

ns.Classes:Define("PALADIN", P)

------------------------------------------------------------------ events

ns:On("PLAYER_REGEN_DISABLED", function()
    if ns.Util.combatResumed then return end -- same fight continues
    wipe(judgeCasts); wipe(sealHits); crusaderHits = 0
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
    wipe(judgeCasts); wipe(sealHits); crusaderHits = 0
    setSeal(nil, nil, 0)
end
P._Reset = P.Reset
