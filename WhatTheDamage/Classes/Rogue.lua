-- Rogue (Classes/Classes.lua hooks). Combo-point finishers (Eviscerate, Rupture) are shared with druids:
-- Classes/Finishers.lua (`myfin:<id>`); the Rogue module passes its hooks on to it and adds Death Mark.
local _, ns = ...

local R = setmetatable({}, { __index = ns.Finishers }) -- R:IsFinisher, R:Points, R:Expected... (Finishers)
ns.Rogue = R

-- What we assume about any player of this class (enemies, allies, us) when nothing better is known.
-- Base stats are Classic, race-averaged, UNCONFIRMED on Forever.
R.PROFILE = {
    armor = "leather",           -- armor type (enemy player armor by group)
    spellPower = 0,         -- share of a pure caster's gear spell power their gear carries (0 = none)
    attackPower = 1,        -- share of a melee class's attack power
    base60 = { str = 85, agi = 130, sta = 75, int = 35, spi = 50 },
    -- deep talents only one tree gets (spec detection): { spec, role, spell names... }
    signature = {
        { "Assassination", "melee", "Cold Blood", "Mutilate" }, { "Combat", "melee", "Adrenaline Rush", "Blade Flurry" },
        { "Subtlety", "melee", "Preparation", "Premeditation", "Shadowstep" },
    },
}
-- talents this module reads or whose spells it handles (checked against the talent trees below by the tests)
R.TALENTS = { "Death Mark" }
R.ParseRows = ns.Finishers.ParseRows -- tests
------------------------------------------------------------------ Death Mark
-- Death Mark (Subtlety talent, cast 1316709): a finisher that marks the target. For 6 s a share of OUR damage to
-- it is stored (tooltip row per point: "12% stored", Garrote and Rupture at twice that), then dealt at once, up
-- to a cap ("... damage cap": grows with attack power and crit). Drawn on the marked target as one hit: what is
-- stored so far + what our DoTs on it add before it bursts, capped. Learned `mydm` = the meter's total as % of
-- what we predicted for this fight's marks. Rendered tooltip format UNCONFIRMED (fallback: the reference formula).
R.DM_ID = 1316709
local DM_SECS = 6
local mark            -- { t, ends, cp, guid, plate, stored, pct, cap }
local dmPredicted = 0 -- this fight: summed predicted bursts

function R:IsDeathMark(id) return id == R.DM_ID or (id ~= nil and ns.Util.SpellName(id) == "Death Mark") end

--- Stored % and damage cap for `cp` points: tooltip row, else the reference formula with our AP and crit.
function R:DeathMarkRow(id, cp)
    local text = ns.Finishers.Desc(id)
    text = text and text:gsub(",", "")
    if text then
        local s = text:find(cp .. "%s*points?%s*:")
        local seg = s and text:sub(s):match("^%d+%s*points?%s*:%s*([^:]+)")
        local pct, cap = seg and seg:match("(%d+)%%%s*stored"), seg and seg:match("(%d+)%s+damage cap")
        if pct and cap then return tonumber(pct), tonumber(cap) end
    end
    local ap = ns.Exceptions:Stat("ap", function()
        if not UnitAttackPower then return nil end
        local b, p, n = UnitAttackPower("player")
        b, p, n = ns.Secret.Num(b), ns.Secret.Num(p), ns.Secret.Num(n)
        return b and (b + (p or 0) + (n or 0))
    end) or 0
    local crit = ns.Exceptions:Stat("critMelee", function() return GetCritChance and GetCritChance() end) or 5
    return 12 * cp, (63 + 102 * cp + 0.04 * cp * ap) * (1 + crit / 100)
end

local function markOn(unit)
    if not mark or GetTime() > mark.ends or unit ~= "target" then return false end
    local guid = ns.Secret.Str(UnitGUID("target"))
    if mark.guid and guid then return mark.guid == guid end
    if mark.plate then return ns.Units:PlateOf("target") == mark.plate end
    return true
end

local function store(amount)
    if mark and amount and amount > 0 then mark.stored = mark.stored + amount * mark.pct / 100 end
end

--- What the mark will burst for (stored + our DoTs' share still to come, capped, x learned ratio), or nil.
function R:DeathMarkBurst(unit)
    if not markOn(unit) then return nil end
    local now, add = GetTime(), 0
    for _, d in ipairs(ns.OwnDots:On(unit)) do
        local total = d.total or (ns.Priors:DotParts(d.spellID) or {}).dot
        if total and d.over and d.over > 0 then
            local from, to = math.max(now, d.applied or now), math.min(mark.ends, d.expires or now)
            -- a rogue's own DoTs are Garrote and Rupture: stored at twice the rate
            if to > from then add = add + total * (to - from) / d.over * mark.pct * 2 / 100 end
        end
    end
    local pct = ns.Samples:Expected("mydm", 100)
    return math.min(mark.cap, mark.stored + add) * pct / 100, mark.ends - now
end

function R:Collect(unit, _, out)
    if not ns.Show("player", "casts") then return end
    local amount = self:DeathMarkBurst(unit)
    if amount then
        local c = ns.db.colors.myDot
        ns.Estimator:Segment(out, amount, 0.4, "cast", "Death Mark", c.r, c.g, c.b, c.a)
    end
end

function R:OnMeleeHit()
    if not markOn("target") then return end
    local lvl = ns.Mitigation:VictimKind("target") == "npc" and ns.Secret.Num(UnitLevel("target")) or nil
    local hit = ns.Priors:OwnWeaponHit(false, lvl)
    if hit then store(hit * ns.Mitigation:OwnHitFactor(6603, "target")) end
end

local function onCast(id)
    if R:IsDeathMark(id) then
        local cp = R:Points()
        if cp <= 0 then return end
        local pct, cap = R:DeathMarkRow(id, cp)
        if mark and mark.ends > GetTime() then dmPredicted = dmPredicted + math.min(mark.cap, mark.stored) end
        mark = { t = GetTime(), ends = GetTime() + DM_SECS, cp = cp, pct = pct, cap = cap, stored = 0,
            guid = ns.Secret.Str(UnitGUID("target")), plate = ns.Units:PlateOf("target") }
        ns.Log:Info("cast", "death mark", "points", cp, string.format("stored %d%% cap %d", pct, cap))
        C_Timer.After(DM_SECS, function()
            local m = mark
            if m and m.ends <= GetTime() + 0.05 then
                local burst = math.min(m.cap, m.stored)
                dmPredicted = dmPredicted + burst
                ns.Log:Info("cast", "death mark burst", string.format("predicted %d (stored %d, cap %d)", burst, m.stored, m.cap))
                mark = nil
            end
        end)
        return
    end
    if not markOn("target") then return end
    -- a direct hit of ours on the marked target (DoTs: counted as they tick, DeathMarkBurst)
    local parts = ns.Priors:OwnSpellParts(id)
    if R:IsFinisher(id) then
        local amount, over = R:Expected(id)
        if not over then store(amount and amount * ns.Mitigation:OwnHitFactor(id, "target")) end
    elseif not (parts and parts.dot) then
        store((ns.OwnSpellEstimate(id, "target")))
    end
end
R._OnCast = onCast -- tests

--- The meter's Death Mark total: learned as % of what we predicted for this fight's marks.
local function learnDeathMark(sname, amount)
    if dmPredicted <= 0 then
        ns.Log:Info("learn", "mydm", sname or "?", "skipped: no mark predicted", "total=" .. amount)
        return true
    end
    local pct = amount / dmPredicted * 100
    if pct < ns.Finishers.MIN_RATIO or pct > ns.Finishers.MAX_RATIO then
        ns.Log:Warn("learn", "mydm", string.format("rejected %.0f%% of predicted", pct))
        return true
    end
    ns.Samples:Add("mydm", pct, 1, { name = sname, kind = "mycast" })
    ns.Log:Info("learn", "mydm", string.format("%.0f%% of predicted total=%d predicted=%.0f", pct, amount, dmPredicted))
    return true
end

function R:LearnMeter(sname, id, amount)
    if self:IsDeathMark(id) or sname == "Death Mark" then return learnDeathMark(sname, amount) end
    return ns.Finishers.LearnMeter(self, sname, id, amount)
end

local function isRogue()
    local _, class = UnitClass("player")
    return ns.Secret.Str(class) == "ROGUE"
end

ns:On("PLAYER_REGEN_DISABLED", function()
    if ns.Util.combatResumed then return end
    dmPredicted = 0
end)

ns:On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellID)
    if unit ~= "player" or not isRogue() then return end
    local id = ns.Secret.Num(spellID)
    if id then onCast(id) end
end)

-- tests
function R:Reset() ns.Finishers:Reset(); mark = nil; dmPredicted = 0 end
R._Reset = R.Reset

-- BEGIN GENERATED talent trees (tools/spec/talenttrees.lua from reference/forever, don't hand-edit)
-- luacheck: push ignore 631
-- Talent trees in the game's order: { name, role, nodes = { nodeID... }, talents = { [name] = { node, max,
--   level } } }. Classes:Talent(name) reads our rank from these.
ns.Classes:SetData("ROGUE", "talentTrees", {
    { name = "Assassination", role = "damage", nodes = { 105742, 105723, 105722, 105721, 105717, 105739, 105720, 105718, 105716, 105714, 105715, 105713, 113633, 105712, 105711, 105710, 105709 }, talents = {
        ["Improved Gouge"] = { node = 105742, max = 3, level = 10 },
        ["Remorseless Attacks"] = { node = 105723, max = 2, level = 10 },
        ["Malice"] = { node = 105722, max = 5, level = 10 },
        ["Ruthlessness"] = { node = 105721, max = 3, level = 15 },
        ["Improved Expose Armor"] = { node = 105717, max = 2, level = 15 },
        ["Improved Slice and Dice"] = { node = 105739, max = 3, level = 15 },
        ["Vigor"] = { node = 105720, max = 2, level = 20 },
        ["Blood Splatter"] = { node = 105718, max = 1, level = 20 },
        ["Lethality"] = { node = 105716, max = 2, level = 20 },
        ["Vile Poisons"] = { node = 105714, max = 5, level = 25 },
        ["Cold Blood"] = { node = 105715, max = 1, level = 25 },
        ["Improved Poisons"] = { node = 105713, max = 5, level = 25 },
        ["Relentless Strikes"] = { node = 113633, max = 5, level = 30 },
        ["Venom"] = { node = 105712, max = 1, level = 30 },
        ["Improved Kidney Shot"] = { node = 105711, max = 2, level = 30 },
        ["Seal Fate"] = { node = 105710, max = 3, level = 35 },
        ["Mutilate"] = { node = 105709, max = 1, level = 40 },
    } },
    { name = "Combat", role = "damage", nodes = { 105708, 105741, 113398, 105719, 105738, 105737, 105732, 105736, 105735, 105759, 105733, 108100, 105726, 105730, 113635, 105728, 105727, 105740, 105724 }, talents = {
        ["Coup de Grace"] = { node = 105708, max = 3, level = 10 },
        ["Efficient Strikes"] = { node = 105741, max = 2, level = 10 },
        ["Lightning Reflexes"] = { node = 113398, max = 5, level = 10 },
        ["Puncturing Wounds"] = { node = 105719, max = 3, level = 15 },
        ["Deflection"] = { node = 105738, max = 3, level = 15 },
        ["Precision"] = { node = 105737, max = 3, level = 15 },
        ["Improved Sprint"] = { node = 105732, max = 2, level = 15 },
        ["Endurance"] = { node = 105736, max = 2, level = 20 },
        ["Riposte"] = { node = 105735, max = 1, level = 20 },
        ["Composure"] = { node = 105759, max = 2, level = 20 },
        ["Improved Kick"] = { node = 105733, max = 2, level = 25 },
        ["Flawless Execution"] = { node = 108100, max = 1, level = 25 },
        ["Weapon Expertise"] = { node = 105726, max = 2, level = 25 },
        ["Aggression"] = { node = 105730, max = 3, level = 25 },
        ["Dual Wield Specialization"] = { node = 113635, max = 2, level = 30 },
        ["Blade Flurry"] = { node = 105728, max = 1, level = 30 },
        ["Hack and Slash"] = { node = 105727, max = 5, level = 30 },
        ["Flash of Steel"] = { node = 105740, max = 5, level = 35 },
        ["Adrenaline Rush"] = { node = 105724, max = 1, level = 40 },
    } },
    { name = "Subtlety", role = "damage", nodes = { 105751, 105761, 105760, 105745, 105756, 105749, 105757, 105755, 105743, 105752, 105753, 105754, 110867, 105747, 105746, 105748, 105750, 110866 }, talents = {
        ["Setup"] = { node = 105751, max = 3, level = 10 },
        ["Master of Deception"] = { node = 105761, max = 3, level = 10 },
        ["Opportunity"] = { node = 105760, max = 5, level = 10 },
        ["Dirty Deeds"] = { node = 105745, max = 2, level = 15 },
        ["Camouflage"] = { node = 105756, max = 3, level = 15 },
        ["Improved Ambush"] = { node = 105749, max = 3, level = 15 },
        ["Dirty Tricks"] = { node = 105757, max = 2, level = 15 },
        ["Initiative"] = { node = 105755, max = 3, level = 20 },
        ["Premeditation"] = { node = 105743, max = 1, level = 20 },
        ["Serrated Blades"] = { node = 105752, max = 3, level = 20 },
        ["Elusiveness"] = { node = 105753, max = 2, level = 25 },
        ["Ghostly Strike"] = { node = 105754, max = 1, level = 25 },
        ["Quick Getaway"] = { node = 110867, max = 2, level = 25 },
        ["Heightened Senses"] = { node = 105747, max = 2, level = 30 },
        ["Preparation"] = { node = 105746, max = 1, level = 30 },
        ["Hemorrhage"] = { node = 105748, max = 1, level = 30 },
        ["Boot Knife"] = { node = 105750, max = 5, level = 35 },
        ["Death Mark"] = { node = 110866, max = 1, level = 40 },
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
ns.Classes:SetData("ROGUE", "talentMods", {
    { talent = "Malice", node = 105722, tree = 1, level = 10, max = 5, mods = { { k = "crit", pct = 5, all = true } } },
    { talent = "Blood Splatter", node = 105718, tree = 1, level = 20, max = 1, mods = { { k = "dur", sec = 6, spells = { "Rupture" } }, { k = "dur", sec = 9, spells = { "Garrote" } } } },
    { talent = "Lethality", node = 105716, tree = 1, level = 20, max = 2, mods = { { k = "critbonus", pct = 20, spells = { "Sinister Strike", "Gouge", "Backstab", "Mutilate", "Ghostly Strike", "Hemorrhage" } } } },
    { talent = "Coup de Grace", node = 105708, tree = 2, level = 10, max = 3, mods = { { k = "dmg", pct = 20, spells = { "Eviscerate" } }, { k = "dmg", pct = 20, spells = { "Death Mark" } } } },
    { talent = "Puncturing Wounds", node = 105719, tree = 2, level = 15, max = 3, mods = { { k = "crit", pct = 30, spells = { "Backstab" } } } },
    { talent = "Aggression", node = 105730, tree = 2, level = 25, max = 3, mods = { { k = "dmg", pct = 15, spells = { "Sinister Strike", "Eviscerate" } } } },
    { talent = "Hack and Slash", node = 105727, tree = 2, level = 30, max = 5, mods = { { k = "crit", pct = 5, all = true } } },
    { talent = "Opportunity", node = 105760, tree = 3, level = 10, max = 5, mods = { { k = "dmg", pct = 20, spells = { "Backstab", "Garrote", "Ambush", "Mutilate" } } } },
    { talent = "Improved Ambush", node = 105749, tree = 3, level = 15, max = 3, mods = { { k = "crit", pct = 45, spells = { "Ambush" } } } },
    { talent = "Serrated Blades", node = 105752, tree = 3, level = 20, max = 3, mods = { { k = "dmg", pct = 30, spells = { "Rupture" } } } },
})
-- luacheck: pop
-- END GENERATED talent effects

ns.Classes:Define("ROGUE", R)