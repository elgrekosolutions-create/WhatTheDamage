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
-- Character-sheet value (user 12-07: druid ~200 at 45 = pure caster ~250 with DRUID 0.8). The older ~120 at 40
-- came from item stats read on inspect, which read low (same druid: items 117, sheet 200). 50-60 extrapolated.
local SP_CURVE = { { 1, 0 }, { 10, 15 }, { 20, 70 }, { 30, 140 }, { 40, 215 }, { 45, 250 }, { 50, 285 }, { 60, 360 } }
-- healing gear carries ~40% more healing power than damage gear carries spell power (player data 2026-12-02)
local HEAL_MULT = 1.4
-- { level, attack power } of a melee class in levelling gear. Level 40 = ~350 (player data 2026-12-02);
-- the rest is scaled linearly from it. UNCONFIRMED.
local AP_CURVE = { { 1, 20 }, { 20, 170 }, { 40, 350 }, { 60, 560 } }
-- share of a melee class's attack power a class's gear carries: PROFILE.attackPower in Classes/<Class>.lua
local AP_ROLE = {}
-- levelling weapon: dps ~0.75 x level (Classic greens/blues), ~2.8 s average speed. UNCONFIRMED.
local WEAPON_DPS_PER_LEVEL, WEAPON_SPEED = 0.75, 2.8
-- a measured ally per cast this far from the model is a miscount (casts missed / cast twice), not data
local ALLY_SANE_LOW, ALLY_SANE_HIGH = 1 / 3, 3
-- share of that a class's typical gear carries
-- (PROFILE.spellPower in Classes/<Class>.lua; 0 = no spell power at all, user 12-04)
local ROLE = {}
EP.ROLE_SP, EP.ROLE_AP = ROLE, AP_ROLE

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

local function interp(points, level)
    level = math.max(1, math.min(60, level or 60))
    for i = 2, #points do
        local a, b = points[i - 1], points[i]
        if level <= b[1] then return a[2] + (b[2] - a[2]) * (level - a[1]) / (b[1] - a[1]) end
    end
    return points[#points][2]
end
local function curve(level) return interp(SP_CURVE, level) end

--- Attack power guess for a class at a level (gear + stats). For weapon hits.
function EP:PriorAP(level, class)
    return interp(AP_CURVE, level) * (AP_ROLE[class or "WARRIOR"] or 0.8)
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

-- spell power / healing / attack power their talents add to inspected gear (0 when the spec is unknown)
local function talentPower(name, class, level, kind)
    if not (ns.PlayerModel and name and class) then return 0 end
    local t = ns.PlayerModel:TalentPower(name, class, level)
    return t and t[kind] or 0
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

--- Spell power of a caster. Returns value, source ("player" learned | "gear" inspected | "guess").
function EP:SpellPower(name, class, level)
    local prior = self:PriorSP(level, class)
    -- inspected gear (Track/Inspect): their real spell power from items is the starting point
    local gear = ns.PlayerModel and ns.PlayerModel:Gear(name)
    local fallback = "guess"
    -- plus what their talents add on top of items ("spell damage = 60% of your Intellect": PlayerModel)
    if gear and gear.sp then prior, fallback = gear.sp + talentPower(name, class, level, "sp"), "gear" end
    -- an ally whose spell power we solved from our own count of their casts (DamageMeter learnAllies)
    if name and ns.Units:Ally(name) then
        local k = "sp:ally:" .. name
        local e = ns.store.samples[k]
        if e and e.n > 0 then return ns.Samples:Expected(k, prior + 1) - 1, "player" end
        return prior, fallback
    end
    -- this spec's value once learned, else the player's older (pre-spec) value
    for _, k in ipairs(name and { ns.Units:PlayerKey(name), name } or {}) do
        local e = ns.store.samples["sp:plr:" .. k]
        if e and e.n > 0 then return ns.Samples:Expected("sp:plr:" .. k, prior + 1) - 1, "player" end
    end
    return prior, fallback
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
--- Their weapon hit, with its parts: { hit, learned, dps, ap, speed, level }. Melee: their learned melee
--- per hit when we have it. Ranged (`ranged` true): always the estimate (their melee swings say nothing
--- about their bow). Estimate = (weapon dps by level + attack power / 14) x weapon speed.
function EP:WeaponParts(name, class, level, ranged)
    local lv = level or 60
    local t = { level = lv, dps = WEAPON_DPS_PER_LEVEL * lv, ap = self:PriorAP(lv, class), speed = WEAPON_SPEED }
    local gear = ns.PlayerModel and ns.PlayerModel:Gear(name)
    local gdps = gear and (ranged and gear.rdps or (not ranged and gear.mhdps))
    if gdps and gdps > 0 then t.dps, t.fromGear = gdps, true end
    -- inspected attack power from items, on top of half the level guess (their stats)
    if gear and gear.ap and gear.ap > 0 then
        t.ap, t.apFromGear = gear.ap + t.ap * 0.5 + talentPower(name, class, lv, "ap"), true
    end
    t.hit = (t.dps + t.ap / 14) * t.speed
    local e = not ranged and name and ns.store.samples["melee:name:" .. name]
    if e and e.n > 0 then
        t.learnedHit = ns.Samples:Mean("melee:name:" .. name, ns.db.sampleWindow)
        t.hit, t.learned = t.learnedHit, true
    end
    return t
end

--- Attack power of a player: from their learned melee hit (weapon dps + AP/14 over the swing), else their
--- inspected gear's attack power on top of half the level guess (stats), else the class + level guess.
--- value, source ("learned" | "gear" | "estimate")
function EP:AttackPower(name, class, level)
    local prior = self:PriorAP(level or 60, class)
    local t = self:WeaponParts(name, class, level)
    if t.learned and t.learnedHit then
        return math.max(0, (t.learnedHit / t.speed - t.dps) * 14), "learned"
    end
    if t.apFromGear then return t.ap, "gear" end
    return prior, "estimate"
end

function EP:WeaponHit(name, class, level, ranged)
    local t = self:WeaponParts(name, class, level, ranged)
    return t.hit, t.learned or false
end

--- Everything behind a weapon ability's estimate: weapon parts + { pct | bonus, total, ranged }, or nil.
function EP:WeaponAbility(spellID, src)
    local r = self:Rank(spellID)
    if not r or (r.kind ~= "w" and r.kind ~= "f") then return nil end
    local ranged = ns.Priors:IsRangedWeapon(spellID)
    local t = self:WeaponParts(src and src.name, src and src.class or self:ClassOf(spellID), src and src.level, ranged)
    t.ranged = ranged
    if r.kind == "w" then
        t.pct = self.WeaponPct(spellID)
        if not t.pct then return nil end
        t.total = t.hit * t.pct / 100
    else
        t.bonus = ns.Priors:ForOwnSpell(spellID) or 0
        t.total = t.hit + t.bonus
    end
    return t
end

--- The "N%" of a weapon-% ability's tooltip (Holy Strike 29%), or nil.
function EP.WeaponPct(spellID)
    local text = ns.Priors:DescriptionText(spellID)
    local pct = text and text:match("(%d+)%%")
    return pct and tonumber(pct)
end

--- Base (no spell power) of a spell rank: tooltip minus our own spell power's share. direct, over | nil.
function EP:Base(spellID)
    local r = self:Rank(spellID)
    local parts = r and ns.Priors:OwnSpellParts(spellID)
    if not parts then return nil end
    if r.kind == "h" then
        -- heals: the tooltip holds OUR healing power (not spell damage); over time = the HoT part
        -- (before: dot/spell damage only -> Rejuvenation showed "Base 0 + 0.80 x healing power")
        local mine = GetSpellBonusHealing and ns.Secret.Num(GetSpellBonusHealing()) or 0
        return math.max(0, (parts.direct or 0) - mine * r.direct), math.max(0, (parts.baseHot or parts.hot or 0) - mine * r.over)
    end
    local school = ns.Priors:SchoolOf(spellID)
    local idx = school and SCHOOL_INDEX[school]
    local mine = idx and GetSpellBonusDamage and ns.Secret.Num(GetSpellBonusDamage(idx)) or 0
    -- the BASE DoT (our own duration talents taken back out: their talents are PlayerModel's business)
    return math.max(0, (parts.direct or 0) - mine * r.direct), math.max(0, (parts.baseDot or parts.dot or 0) - mine * r.over)
end

--- Unmodified prediction of one cast by `src` ({ name, class, level }), before our defenses.
--- Returns total, directShare, usedPlayerData; nil when unknown (not a ranked ability / heal / no tooltip).
-- How our own casts of a spell (by name) compared with its tooltip: the myratio:/myratiow: samples of any rank,
-- weighted by count. Tooltips leave out attack power / crits (our hunter's Arcane Shot did 1.4-3x its "85",
-- Auto Shot ~1.1-1.5x the sheet). A full sample scan: done once, redone only out of combat after a fight
-- (a 30 s timer ran it mid-combat inside the bar redraw, log 12-06 spikes).
local ratioCache, ratioDirty = nil, true
-- after the meter read (5 s after combat) has learned the fight
ns:On("PLAYER_REGEN_ENABLED", function() C_Timer.After(8, function() ratioDirty = true end) end)
function EP:OwnTooltipRatio(spellID)
    if not ratioCache or (ratioDirty and not InCombatLockdown()) then
        ratioCache, ratioDirty = {}, false
        local acc = {}
        for k, e in pairs(ns.store.samples or {}) do
            if type(e) == "table" and e.name and (k:find("^myratio:") or k:find("^myratiow:")) then
                local m, n = ns.Samples:Mean(k, ns.db.sampleWindow)
                if m and n and n > 0 then
                    local a = acc[e.name] or { sum = 0, n = 0 }
                    a.sum, a.n = a.sum + m * n, a.n + n
                    acc[e.name] = a
                end
            end
        end
        for name, a in pairs(acc) do
            if a.n >= 3 then ratioCache[name] = math.max(0.5, math.min(3, a.sum / a.n / 100)) end
        end
    end
    local name = C_Spell.GetSpellName and C_Spell.GetSpellName(spellID)
    return name and ratioCache[name] or nil
end

--- No rank data (the generated table has no hunter shots: Arcane Shot, Serpent Sting...): the tooltip's numbers,
--- plus a weapon hit for weapon-based / auto shots. total, direct share, or nil.
local function rawFromTooltip(self, spellID, name, class, level)
    local P = ns.Priors
    if spellID == 6603 or P.RANGED_AUTO[spellID] then
        local hit = self:WeaponHit(name, class, level, spellID ~= 6603)
        return (hit and hit > 0) and hit or nil, 1
    end
    local d = P.ParseDescription(spellID)
    if not d or d.heal then return nil end
    local direct, over = d.direct or 0, d.dot or 0
    if d.weaponBased then
        local hit = self:WeaponHit(name, class, level, d.ranged)
        direct = direct + (hit or 0) * (d.weaponMult or 1)
    end
    local total = direct + over
    if total <= 0 then return nil end
    -- our own casts vs the tooltip, for plain direct hits only (autos: our ratio has mob armor in it;
    -- DoTs: ours are often cut short, so their ratio runs low)
    local ratio = (over == 0 and not d.weaponBased) and self:OwnTooltipRatio(spellID) or 1
    return total * ratio, direct / total
end

--- Shortest time between two casts of a spell: its cooldown, its cast time, the 1.5 s global cooldown
--- (ranged autos: 2 s, a fast gun). From the client's spell data, else the tooltip ("6 sec cooldown").
--- Time one cast takes from the caster: its cast time (channels: their length), at least the 1.5 s GCD.
--- Cooldowns are not time spent (PlayerModel time budget; tools/sim/backtest.lua measures the same).
function EP.CastTime(spellID)
    local cast = 0
    local info = C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(spellID)
    if info and type(info.castTime) == "number" then cast = info.castTime / 1000 end
    local text = ns.Priors:DescriptionText(spellID) or ""
    if cast == 0 then cast = tonumber(text:match("(%d+%.?%d*) sec cast")) or 0 end
    if cast == 0 and text:find("Channeled") then
        cast = tonumber(text:match("over (%d+%.?%d*) sec") or text:match("for (%d+%.?%d*) sec")) or 0
    end
    return math.max(1.5, cast)
end

function EP.CastInterval(spellID)
    if ns.Priors.RANGED_AUTO[spellID] then return 2 end
    if spellID == 6603 then return 1.5 end
    local cd, cast = 0, 0
    if GetSpellBaseCooldown then
        local ok, ms = pcall(GetSpellBaseCooldown, spellID)
        if ok and type(ms) == "number" then cd = ms / 1000 end
    end
    local info = C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(spellID)
    if info and type(info.castTime) == "number" then cast = info.castTime / 1000 end
    local text = ns.Priors:DescriptionText(spellID) or ""
    if cd == 0 then
        local sec, min = text:match("(%d+%.?%d*) sec cooldown"), text:match("(%d+%.?%d*) min cooldown")
        cd = tonumber(sec) or (tonumber(min) and tonumber(min) * 60) or 0
    end
    if cast == 0 then cast = tonumber(text:match("(%d+%.?%d*) sec cast")) or 0 end
    return math.max(1.5, cd, cast)
end

function EP:Raw(spellID, src)
    local r = self:Rank(spellID)
    local name, class, level = src and src.name, src and src.class, src and src.level
    if not r then
        local total, share = rawFromTooltip(self, spellID, name, class, level)
        if total and ns.PlayerModel and name then total = total * ns.PlayerModel:TalentTotal(spellID, src, share) end
        return total, share, false
    end
    if r.kind == "h" then return nil end
    -- talents of their spec (PlayerModel default build): per spell, direct and periodic apart
    local md, mo = 1, 1
    if ns.PlayerModel and name then md, mo = ns.PlayerModel:TalentMult(spellID, src) end
    if r.kind == "w" or r.kind == "f" then
        local t = self:WeaponAbility(spellID, { name = name, class = class, level = level })
        if not t then return nil end
        return t.total * md, 1, t.learned or false
    end
    local bd, bo = self:Base(spellID)
    if not bd then return nil end
    local sp, from = self:SpellPower(name, class, level)
    if src and src.sp then sp, from = src.sp, "override" end -- PlayerModel time budget tries values
    local direct, over = (bd + sp * r.direct) * md, (bo + sp * r.over) * mo
    local total = direct + over
    if total <= 0 then return nil end
    return total, direct / total, from == "player"
end

--- Prediction with the class modifier (skipped when the player's own data already holds it).
function EP:Estimate(spellID, src)
    local total, share, own = self:Raw(spellID, src)
    if not total then return nil end
    if not own and not (ns.PlayerModel and ns.PlayerModel:HasProfile(src)) then
        -- this player's learned factor (hits counted on us, Calibrate) beats the class-wide modifier
        local scale = src and src.name and ns.Calibrate and ns.Calibrate:Scale(src.name)
        total = total * (scale or self:DoneMod(src and src.class or self:ClassOf(spellID), src and src.level))
    end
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
            local tal = ns.PlayerModel and ns.PlayerModel:TalentTotal(spellID, { name = name, class = class, level = level },
                (bd + bo) > 0 and bd / (bd + bo) or 1) or 1
            local sp = math.min(SP_MAX, math.max(0, (raw / tal - bd - bo) / coef))
            ns.Samples:Add("sp:plr:" .. ns.Units:PlayerKey(name), sp + 1, 1,
                { name = "Spell power", kind = "sp", srcName = name, level = level })
            ns.Log:Info("learn", "spellpower", name, tostring(class), "lvl=" .. tostring(level), "spell=" .. spellID,
                "perCast=" .. math.floor(perCast + 0.5), "sp=" .. math.floor(sp + 0.5),
                "mod=" .. (predicted and string.format("%.2f", raw / predicted) or "?"))
            return sp
        end
    end
end

--- An ally's measured per cast against mobs (no player defenses: mobs barely resist) -> their effective
--- spell power (gear + talents + crits averaged in). Spell-power ranks only. Returns sp or nil.
function EP:LearnAlly(name, level, spellID, perCast)
    local r = self:Rank(spellID)
    if not r or r.kind ~= "s" or not name or not perCast or perCast <= 0 then return nil end
    local coef = r.direct + r.over
    if coef < 0.05 then return nil end
    local bd, bo = self:Base(spellID)
    if not bd then return nil end
    -- at most 3x the gear guess for their level (crits and talents stay well under that)
    local a = ns.Units:Ally(name)
    local cap = math.min(SP_MAX, 3 * self:PriorSP(level, a and a.class or self:ClassOf(spellID)) + 50)
    local tal = ns.PlayerModel and ns.PlayerModel:TalentTotal(spellID, { name = name, class = a and a.class, level = level },
        (bd + bo) > 0 and bd / (bd + bo) or 1) or 1
    local sp = math.min(cap, math.max(0, (perCast / tal - bd - bo) / coef))
    ns.Samples:Add("sp:ally:" .. name, sp + 1, 1, { name = "Spell power", kind = "sp", srcName = name, level = level })
    ns.Log:Info("learn", "ally spellpower", name, "lvl=" .. tostring(level), "spell=" .. spellID,
        "perCast=" .. math.floor(perCast + 0.5), "sp=" .. math.floor(sp + 0.5))
    return sp
end

--- One cast of `spellID` by ally `name`: tooltip base + their spell power (learned, else the gear guess for
--- their class/level) x coefficient, or their weapon hit for weapon abilities. No enemy class modifier.
function EP:AllyEstimate(spellID, name)
    local a = ns.Units:Ally(name)
    local src = { name = name, class = a and a.class or self:ClassOf(spellID), level = a and a.level }
    -- auto-attacks: one weapon hit (Auto Shot / Shoot / Throw = ranged, Attack = melee)
    if ns.Priors.RANGED_AUTO[spellID] then return (self:WeaponHit(name, src.class, src.level, true)) end
    if spellID == 6603 then return (self:WeaponHit(nil, src.class, src.level)) end
    local r = self:Rank(spellID)
    if r and r.kind == "h" then return self:HealEstimate(spellID, src) end
    return (self:Raw(spellID, src))
end

--- One heal by `src`: tooltip minus OUR healing power's share + their healing power (spell power guess
--- x HEAL_MULT, or their learned spell power x HEAL_MULT) x coefficient. nil when the tooltip has no number.
function EP:HealEstimate(spellID, src)
    local r = self:Rank(spellID)
    local parts = r and ns.Priors:OwnSpellParts(spellID)
    if not parts then return nil end
    local bd, bo = self:Base(spellID)
    local base = (bd or 0) + (bo or 0)
    if base <= 0 and (parts.shield or 0) > 0 then base = parts.shield end
    if base <= 0 then return nil end
    local coef = (r.direct or 0) + (r.over or 0)
    local sp = self:SpellPower(src and src.name, src and src.class, src and src.level)
    local hp = sp * HEAL_MULT
    local gear = ns.PlayerModel and ns.PlayerModel:Gear(src and src.name)
    if gear and gear.heal and gear.heal > 0 then hp = gear.heal + talentPower(src.name, src.class, src.level, "heal") end
    local tal = (ns.PlayerModel and src and src.name) and ns.PlayerModel:TalentMult(spellID, src) or 1
    return (base + hp * coef) * tal
end

--- Is a measured ally per cast believable? false when it is far from the model's estimate (a miscounted cast:
--- one SUCCEEDED we missed doubles the value). true when it fits or there is no estimate to judge by.
function EP:AllySane(spellID, name, perCast)
    local est = self:AllyEstimate(spellID, name)
    if not est or est <= 0 then return true, nil end
    local ratio = perCast / est
    return ratio >= ALLY_SANE_LOW and ratio <= ALLY_SANE_HIGH, est
end

--- Learn how much OUR non-physical spell did to an enemy player class vs our usual per cast.
function EP:LearnTaken(class, level, ratio)
    if not class or not ratio or ratio <= 0 then return end
    ns.Samples:Add("mod:taken:" .. class .. ":" .. band(level), math.max(1, math.min(500, 100 * ratio)), 1,
        { name = "Damage taken modifier", kind = "mod", level = level })
end
