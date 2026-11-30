-- EnemyPower: damage of an enemy player's ability without detailed info, for every class.
--   spell:   (base of the rank + caster spell power x coefficient) x class "done" modifier
--   weapon:  (their weapon hit x % from the tooltip, or weapon hit + the tooltip's flat bonus) x modifier
-- base = the rank's tooltip minus OUR spell power (Forever tooltips include the reader's spell power).
-- Ranks, learn levels, coefficients: Data/SpellRanks.lua (generated from the Forever client tables).
--
-- Spell power by level (gear guess). Forever puts spell power on most caster gear and cut base damage
-- to make room, so Classic's "+0 until raids" is wrong. No published source gives totals by level; the
-- curve below is anchored on Forever weapon data (best-in-slot levelling main hand + off hand for a
-- mage: ~+8 at 10, ~+45 at 20, ~+50 at 30, ~+60-75 at 40, ~+80 at 50, +112 at 60; timesaver.gg) times
-- 1.5 for the other slots (healing gear also gives 1/3 as damage). Then scaled by class role.
-- When we are the same class at about the same level, our OWN spell power is real data: blended in.
--
-- Learned (all stored as whole numbers):
--   sp:plr:<name>             that player's effective spell power + 1 (from per-cast damage we took)
--   mod:done:<CLASS>:<band>   % of predicted that a class at this level band really does to us:
--                             talents, buffs, crits, gear above/below the curve
--   mod:taken:<CLASS>:<band>  % of our usual (mob) per cast that our NON-physical spells do to that class
--                             (their defensive talents, resistances); physical goes by armor groups
local _, ns = ...

local EP = {}
ns.EnemyPower = EP

local SCHOOL_INDEX = { Holy = 2, Fire = 3, Nature = 4, Frost = 5, Shadow = 6, Arcane = 7 }
local SP_MAX = 1500
local BAND = 5

-- { level, total spell power } for a pure caster in typical levelling gear (see header). Unconfirmed.
local SP_CURVE = { { 1, 0 }, { 10, 12 }, { 20, 65 }, { 30, 80 }, { 40, 105 }, { 50, 125 }, { 60, 170 } }
-- share of that a class's typical gear carries
local ROLE = { MAGE = 1, WARLOCK = 1, PRIEST = 1, DRUID = 0.8, SHAMAN = 0.8, PALADIN = 0.5,
    HUNTER = 0.1, WARRIOR = 0, ROGUE = 0, DEATHKNIGHT = 0 }
-- weapon hit of a player vs a mob of the same level (players carry better weapons + attack power)
local WEAPON_MULT = { WARRIOR = 1.6, ROGUE = 1.3, PALADIN = 1.5, SHAMAN = 1.4, HUNTER = 1.2, DRUID = 1.1 }

local function ranks() return ns.SpellRanks or { byId = {}, families = {} } end
local function band(level) return math.floor((level or 60) / BAND) * BAND end
EP.Band = band

--- { level, family, direct, over, ticks, kind } for a ranked ability, or nil.
function EP:Rank(spellID)
    local r = spellID and ranks().byId[spellID]
    if not r then return nil end
    return { level = r[1], family = r[2], direct = r[3] or 0, over = r[4] or 0, ticks = r[5], kind = r[6] or "s" }
end

--- Class of an ability family, or nil.
function EP:ClassOf(spellID)
    local r = self:Rank(spellID)
    local fam = r and ranks().families[r.family]
    return fam and fam.class
end

--- Highest rank of `family` a character of `level` can have learned (downranking can't be seen).
function EP:RankFor(family, level)
    local fam = ranks().families[family]
    if not fam then return nil end
    local best
    for _, id in ipairs(fam) do
        local r = ranks().byId[id]
        if r and r[1] <= (level or 60) then best = id end
    end
    return best
end

local function curve(level)
    level = math.max(1, math.min(60, level or 60))
    for i = 2, #SP_CURVE do
        local a, b = SP_CURVE[i - 1], SP_CURVE[i]
        if level <= b[1] then return a[2] + (b[2] - a[2]) * (level - a[1]) / (b[1] - a[1]) end
    end
    return SP_CURVE[#SP_CURVE][2]
end

local function mySpellPower()
    if not GetSpellBonusDamage then return nil end
    local best
    for _, idx in pairs(SCHOOL_INDEX) do
        local v = ns.Secret.Num(GetSpellBonusDamage(idx))
        if v and (not best or v > best) then best = v end
    end
    return best
end

--- Gear guess for a class at a level (no learned data).
function EP:PriorSP(level, class)
    local sp = curve(level) * (ROLE[class or "MAGE"] or 0.7)
    local _, myClass = UnitClass("player")
    local myLevel = ns.Secret.Num(UnitLevel("player"))
    if class and ns.Secret.Str(myClass) == class and myLevel and level and math.abs(myLevel - level) <= 3 then
        local mine = mySpellPower()
        if mine then sp = (sp + mine) / 2 end
    end
    return sp
end

--- Spell power of a caster. Returns value, source ("player" | "guess").
function EP:SpellPower(name, class, level)
    local prior = self:PriorSP(level, class)
    -- this spec's value once learned, else the player's older (pre-spec) value
    for _, k in ipairs(name and { ns.Units:PlayerKey(name), name } or {}) do
        local e = ns.store.samples["sp:plr:" .. k]
        if e and e.n > 0 then return ns.Samples:Expected("sp:plr:" .. k, prior + 1) - 1, "player" end
    end
    return prior, "guess"
end

--- Class "done" modifier at a level band (1 = as predicted).
function EP:DoneMod(class, level)
    if not class then return 1 end
    return ns.Samples:Expected("mod:done:" .. class .. ":" .. band(level), 100) / 100
end

--- Multiplier for OUR non-physical spells on an enemy player of `class` at `level` (1 = like on mobs).
function EP:TakenMod(class, level)
    if not class then return 1 end
    return ns.Samples:Expected("mod:taken:" .. class .. ":" .. band(level), 100) / 100
end

--- Their weapon hit: learned melee per hit for this player, else the level estimate x class multiplier.
function EP:WeaponHit(name, class, level)
    local e = name and ns.store.samples["melee:name:" .. name]
    if e and e.n > 0 then return (ns.Samples:Mean("melee:name:" .. name, ns.db.sampleWindow)), true end
    return ns.Priors:Estimate("melee", level, "normal") * (WEAPON_MULT[class] or 1), false
end

local function weaponPct(spellID)
    local text = ns.Priors:DescriptionText(spellID)
    local pct = text and text:match("(%d+)%%")
    return pct and tonumber(pct)
end

--- Base (no spell power) of a spell rank: tooltip minus our own spell power's share. direct, over | nil.
function EP:Base(spellID)
    local r = self:Rank(spellID)
    local parts = r and ns.Priors:OwnSpellParts(spellID)
    if not parts then return nil end
    local school = ns.Priors:SchoolOf(spellID)
    local idx = school and SCHOOL_INDEX[school]
    local mine = idx and GetSpellBonusDamage and ns.Secret.Num(GetSpellBonusDamage(idx)) or 0
    return math.max(0, (parts.direct or 0) - mine * r.direct), math.max(0, (parts.dot or 0) - mine * r.over)
end

--- Unmodified prediction of one cast by `src` ({ name, class, level }), before our defenses.
--- Returns total, directShare, usedPlayerData; nil when unknown (not a ranked ability / heal / no tooltip).
function EP:Raw(spellID, src)
    local r = self:Rank(spellID)
    if not r or r.kind == "h" then return nil end
    local name, class, level = src and src.name, src and src.class, src and src.level
    if r.kind == "w" or r.kind == "f" then
        local hit, learned = self:WeaponHit(name, class, level)
        local total
        if r.kind == "w" then
            local pct = weaponPct(spellID)
            if not pct then return nil end
            total = hit * pct / 100
        else
            total = hit + (ns.Priors:ForOwnSpell(spellID) or 0)
        end
        return total, 1, learned
    end
    local bd, bo = self:Base(spellID)
    if not bd then return nil end
    local sp, from = self:SpellPower(name, class, level)
    local direct, over = bd + sp * r.direct, bo + sp * r.over
    local total = direct + over
    if total <= 0 then return nil end
    return total, direct / total, from == "player"
end

--- Prediction with the class modifier (skipped when the player's own data already holds it).
function EP:Estimate(spellID, src)
    local total, share, own = self:Raw(spellID, src)
    if not total then return nil end
    if not own then total = total * self:DoneMod(src and src.class or self:ClassOf(spellID), src and src.level) end
    return total, share
end

--- Learn from one observed per-cast amount we took (after our defenses: `defense` = their factor).
function EP:Learn(name, class, level, spellID, perCast, defense)
    local r = self:Rank(spellID)
    if not r or r.kind == "h" or not perCast or perCast <= 0 then return nil end
    class = class or self:ClassOf(spellID)
    local raw = perCast / ((defense and defense > 0) and defense or 1)
    -- class modifier: observed vs what the gear guess predicts (no player data), in percent
    local guessSrc = { class = class, level = level }
    local predicted = self:Raw(spellID, guessSrc)
    if class and predicted and predicted > 0 then
        local pct = math.max(1, math.min(500, 100 * raw / predicted))
        ns.Samples:Add("mod:done:" .. class .. ":" .. band(level), pct, 1,
            { name = "Damage done modifier", kind = "mod", level = level })
    end
    -- the player's own effective spell power
    local coef = r.direct + r.over
    if r.kind == "s" and name and coef >= 0.05 then
        local bd, bo = self:Base(spellID)
        if bd then
            local sp = math.min(SP_MAX, math.max(0, (raw - bd - bo) / coef))
            ns.Samples:Add("sp:plr:" .. ns.Units:PlayerKey(name), sp + 1, 1,
                { name = "Spell power", kind = "sp", srcName = name, level = level })
            ns.Log:Info("learn", "spellpower", name, tostring(class), "lvl=" .. tostring(level), "spell=" .. spellID,
                "perCast=" .. math.floor(perCast + 0.5), "sp=" .. math.floor(sp + 0.5),
                "mod=" .. (predicted and string.format("%.2f", raw / predicted) or "?"))
            return sp
        end
    end
end

--- Learn how much OUR non-physical spell did to an enemy player class vs our usual per cast.
function EP:LearnTaken(class, level, ratio)
    if not class or not ratio or ratio <= 0 then return end
    ns.Samples:Add("mod:taken:" .. class .. ":" .. band(level), math.max(1, math.min(500, 100 * ratio)), 1,
        { name = "Damage taken modifier", kind = "mod", level = level })
end
