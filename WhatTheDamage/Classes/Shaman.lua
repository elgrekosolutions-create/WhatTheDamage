-- Shaman (Classes/Classes.lua hooks).
--   Weapon imbues work like paladin seals: extra damage on our melee hits (MeleeBonus, added to Auto Attack and to
--   weapon strikes).
--     Flametongue Weapon  "Each hit causes X to Y additional Fire damage"          prior = the tooltip average
--     Frostbrand Weapon   "Each hit has a chance of causing N additional Frost"    prior = N x 10% (chance UNCONFIRMED)
--     Windfury Weapon     "20% chance of granting you 2 extra attacks with N extra melee attack power"
--                         prior = 20% x 2 x (our weapon hit + N / 14 x swing time)
--     Rockbiter Weapon    attack power: already in the character sheet's weapon damage, nothing to add
--   Learned `myimbue:<imbue>` = the meter's "Flametongue/Frostbrand/Windfury ..." total / our melee swings this fight.
--   Active imbue: our cast of it (60 min, saved per character), dropped when the main hand shows no enchant out of
--   combat (GetWeaponEnchantInfo). Lightning Shield is reactive (never learned per cast: Priors:IsReactive).
local _, ns = ...

local S = {}
local noteBolt -- Lightning Overload (below)
ns.Shaman = S

-- What we assume about any player of this class (enemies, allies, us) when nothing better is known.
-- Base stats are Classic, race-averaged, UNCONFIRMED on Forever.
S.PROFILE = {
    armor = "mail",           -- armor type (enemy player armor by group)
    spellPower = 0.8,         -- share of a pure caster's gear spell power their gear carries (0 = none)
    attackPower = 0.9,        -- share of a melee class's attack power
    base60 = { str = 85, agi = 55, sta = 95, int = 90, spi = 100 },
    -- deep talents only one tree gets (spec detection): { spec, role, spell names... }
    signature = {
        { "Restoration", "healer", "Mana Tide Totem", "Earth Shield" },
        { "Elemental", "caster", "Elemental Mastery", "Totem of Wrath" }, { "Enhancement", "melee", "Stormstrike", "Shamanistic Rage" },
    },
}

local IMBUES = { Flametongue = true, Frostbrand = true, Windfury = true, Rockbiter = true }
local IMBUE_SECS = 3600
local FROSTBRAND_CHANCE = 0.1

local function imbueOf(name)
    local base = name and name:match("^(%a+) Weapon$")
    return base and IMBUES[base] and base or nil
end

local function state()
    WhatTheDamageCharDB.imbue = WhatTheDamageCharDB.imbue or {}
    return WhatTheDamageCharDB.imbue
end

--- Active imbue: base name ("Flametongue"), spell ID; or nil.
function S:Imbue()
    local st = state()
    if st.name and (st.untilT or 0) > time() then return st.name, st.id end
end

--- Tooltip estimate of one melee hit's extra damage from imbue `name` (spell `id`).
function S:Prior(name, id)
    local text = id and C_Spell and C_Spell.GetSpellDescription and ns.Secret.Str(C_Spell.GetSpellDescription(id))
    text = text and text:gsub(",", "")
    if not text then return 0 end
    if name == "Flametongue" then
        local lo, hi = text:match("(%d+) to (%d+) additional")
        return lo and (tonumber(lo) + tonumber(hi)) / 2 or 0
    elseif name == "Frostbrand" then
        return (tonumber(text:match("causing (%d+) additional")) or 0) * FROSTBRAND_CHANCE
    elseif name == "Windfury" then
        local chance = (tonumber(text:match("(%d+)%% chance")) or 20) / 100
        local extra = tonumber(text:match("extra attacks with (%d+) extra")) or 0
        local hit = ns.Priors:OwnWeaponHit(false) or 0
        local speed = ns.Swing:MeleeSpeed() or 2.5
        return chance * 2 * (hit + extra / 14 * speed)
    end
    return 0
end

--- Extra damage per melee hit from our imbue: amount, conf.
function S:MeleeBonus(unit)
    local name, id = self:Imbue()
    if not name or name == "Rockbiter" then return 0, 0 end
    local mean, n = ns.Samples:Mean("myimbue:" .. name, ns.db.sampleWindow)
    local amount, conf = self:Prior(name, id), 0
    if mean and n > 0 then amount, conf = mean, n / (n + 1) end
    if unit and unit ~= "player" then
        -- Windfury = extra weapon swings (armor); the others = magic of the imbue's school (no armor)
        amount = amount * ns.Mitigation:OwnHitFactor(name == "Windfury" and 6603 or id, unit)
    end
    return amount, conf
end

function S:OnCastLanded(rec)
    noteBolt(rec)
    local name = imbueOf(ns.Util.SpellName(rec.spellID))
    if not name then return end
    local st = state()
    st.name, st.id, st.untilT = name, rec.spellID, time() + IMBUE_SECS
    ns.Log:Info("cast", "imbue", name)
end

--- Out of combat: no enchant on the main hand = the imbue ran out or the weapon changed.
function S:Refresh()
    if InCombatLockdown() or not GetWeaponEnchantInfo then return end
    local has = ns.Secret.Bool(GetWeaponEnchantInfo())
    if has == false and state().name then
        ns.Log:Info("cast", "imbue", state().name, "gone (no main-hand enchant)")
        state().name = nil
    end
end

--- The meter lists imbue damage under the imbue's name ("Flametongue Attack", "Windfury Attack"): per melee swing.
function S:LearnMeter(sname, _, amount)
    local name = sname and sname:match("^(%a+)")
    if not (name and IMBUES[name] and name ~= "Rockbiter") then return false end
    local swings = ns.Swing:FightSwings()
    if not swings or swings < 3 then
        ns.Log:Info("learn", "myimbue:" .. name, "skipped: too few swings counted", "total=" .. amount)
        return true
    end
    ns.Samples:Add("myimbue:" .. name, amount / swings, 1, { name = sname, kind = "mycast" })
    ns.Log:Info("learn", "myimbue:" .. name, string.format("perHit=%.1f total=%d swings=%d", amount / swings, amount, swings))
    return true
end

------------------------------------------------------------------ Lightning Overload (Elemental)
-- "Gives your Lightning Bolt and Chain Lightning spells a 10% (per rank) chance to cast a second, similar spell on the
-- same target at no additional cost that causes half damage." A second, faded bar ("Overload 30%") = half the bolt,
-- drawn while the bolt is cast / flies. Once the bolt is due to land we watch the target for OVERLOAD_WAIT + the
-- measured result window: a second target hit (UNIT_COMBAT), or an instant SUCCEEDED of the same spell (the proc's
-- own cast, UNCONFIRMED whether Forever sends one) = it overloaded; none = the bar is deleted right then. Both
-- outcomes are logged ("overload seen / none") so the window and proc rate can be checked in game logs.

S.TALENTS = { "Lightning Overload" }

local OVERLOAD = { ["Lightning Bolt"] = true, ["Chain Lightning"] = true }
local OVERLOAD_PER_RANK, OVERLOAD_SHARE, OVERLOAD_WAIT, EARLY = 0.10, 0.5, 0.4, 0.3
local watches = {} -- bolts that landed: { id, name, land, untilT, hits }

local function overloadChance() return ns.Classes:Talent("Lightning Overload") * OVERLOAD_PER_RANK end

local function confirm(i, why)
    local w = table.remove(watches, i)
    ns.Log:Info("cast", "overload seen", w.name, why, string.format("%+.2fs after landing", GetTime() - w.land))
end

function S:OnTargetCombat(action, hand)
    if hand or not action then return end
    local now = GetTime()
    for i = #watches, 1, -1 do
        local w = watches[i]
        if now >= w.land - EARLY and now <= w.untilT then
            w.hits = w.hits + 1
            if w.hits >= 2 then confirm(i, "(second target hit)") end
            return
        end
    end
end

noteBolt = function(rec)
    local name = ns.Util.SpellName(rec.spellID)
    if not (name and OVERLOAD[name]) or overloadChance() <= 0 then return end
    -- an instant bolt of the same name while one is being watched = the proc's own cast
    if rec.instant then
        for i = #watches, 1, -1 do
            if watches[i].name == name then confirm(i, "(its own cast)"); return end
        end
        return
    end
    if rec.targetsTarget ~= true then return end
    local land = GetTime() + ns.Timing:Flight(rec)
    watches[#watches + 1] = { id = rec.spellID, name = name, land = land, hits = 0,
        untilT = land + OVERLOAD_WAIT + ns.Timing:Window("spell:result") }
end

local fake = { unit = "player", friendly = true }
local function overloadSeg(out, id, chance)
    local hit = ns.OwnSpellEstimate(id, "target")
    if not hit or hit <= 0 then return end
    fake.spellID = id
    local r, g, b, a, icon = ns.Colors:ForCast(fake)
    local seg = ns.Estimator:Segment(out, hit * OVERLOAD_SHARE, chance, "outgoing",
        string.format("Overload (%d%%)", chance * 100 + 0.5), r, g, b, a * 0.45, icon)
    if seg then seg.col = "casts" end
end

function S:Collect(unit, _, out)
    if unit ~= "target" or not ns.Show("player", "casts") then return end
    local chance = overloadChance()
    if chance <= 0 then return end
    local now = GetTime()
    for _, rec in ns.Casts:Pending() do
        if rec.unit == "player" and rec.spellID and rec.targetsTarget ~= false
            and OVERLOAD[ns.Util.SpellName(rec.spellID) or ""] and not rec.landedT then
            overloadSeg(out, rec.spellID, chance)
        end
    end
    for i = #watches, 1, -1 do
        local w = watches[i]
        if now > w.untilT then
            table.remove(watches, i)
            ns.Log:Info("cast", "overload none", w.name, "hits=" .. w.hits)
        else
            overloadSeg(out, w.id, chance)
        end
    end
end

ns:On("PLAYER_TARGET_CHANGED", function() wipe(watches) end)

function S:Reset() wipe(state()); wipe(watches) end

-- BEGIN GENERATED talent trees (tools/spec/talenttrees.lua from reference/forever, don't hand-edit)
-- luacheck: push ignore 631
-- Talent trees in the game's order: { name, role, nodes = { nodeID... }, talents = { [name] = { node, max,
--   level } } }. Classes:Talent(name) reads our rank from these.
ns.Classes:SetData("SHAMAN", "talentTrees", {
    { name = "Elemental", role = "damage", nodes = { 104773, 104772, 104769, 104767, 104771, 104770, 104768, 104765, 104764, 104763, 104762, 104761, 104760, 104759, 104766, 104758 }, talents = {
        ["Convection"] = { node = 104773, max = 5, level = 10 },
        ["Concussion"] = { node = 104772, max = 5, level = 10 },
        ["Elemental Devastation"] = { node = 104769, max = 3, level = 15 },
        ["Reverberation"] = { node = 104767, max = 5, level = 15 },
        ["Elemental Alacrity"] = { node = 104771, max = 3, level = 15 },
        ["Call of Flame"] = { node = 104770, max = 3, level = 15 },
        ["Elemental Focus"] = { node = 104768, max = 1, level = 20 },
        ["Elemental Warding"] = { node = 104765, max = 3, level = 20 },
        ["Trial by Fire"] = { node = 104764, max = 2, level = 25 },
        ["Eye of the Storm"] = { node = 104763, max = 3, level = 25 },
        ["Earthbound"] = { node = 104762, max = 1, level = 25 },
        ["Elemental Reach"] = { node = 104761, max = 2, level = 30 },
        ["Call of Thunder"] = { node = 104760, max = 1, level = 30 },
        ["Lightning Overload"] = { node = 104759, max = 3, level = 30 },
        ["Elemental Fury"] = { node = 104766, max = 5, level = 35 },
        ["Lightning Mastery"] = { node = 104758, max = 1, level = 40 },
    } },
    { name = "Enhancement", role = "damage", nodes = { 104757, 104753, 104756, 104754, 104755, 104751, 104750, 104749, 104748, 104746, 104747, 104743, 104752, 104745, 104744, 104742, 104741, 104740 }, talents = {
        ["Earth's Grasp"] = { node = 104757, max = 2, level = 10 },
        ["Thundering Strikes"] = { node = 104753, max = 5, level = 10 },
        ["Ancestral Knowledge"] = { node = 104756, max = 5, level = 10 },
        ["Guardian Totems"] = { node = 104754, max = 2, level = 15 },
        ["Mental Dexterity"] = { node = 104755, max = 3, level = 15 },
        ["Improved Lightning Shield"] = { node = 104751, max = 3, level = 15 },
        ["Elemental Weapons"] = { node = 104750, max = 3, level = 20 },
        ["Shamanistic Focus"] = { node = 104749, max = 1, level = 20 },
        ["Anticipation"] = { node = 104748, max = 3, level = 20 },
        ["Toughness"] = { node = 104746, max = 5, level = 25 },
        ["Flurry"] = { node = 104747, max = 5, level = 25 },
        ["Stormstrike"] = { node = 104743, max = 1, level = 25 },
        ["Improved Ghost Wolf"] = { node = 104752, max = 2, level = 25 },
        ["Spirit Weapons"] = { node = 104745, max = 1, level = 30 },
        ["Mental Quickness"] = { node = 104744, max = 2, level = 30 },
        ["Improved Stormstrike"] = { node = 104742, max = 2, level = 30 },
        ["Maelstrom Weapon"] = { node = 104741, max = 5, level = 35 },
        ["Rage of the Farseer"] = { node = 104740, max = 1, level = 40 },
    } },
    { name = "Restoration", role = "healer", nodes = { 104739, 104729, 104734, 104736, 104735, 104737, 104731, 104733, 104732, 104738, 104730, 104728, 104727, 104726, 104725, 104724 }, talents = {
        ["Improved Healing Wave"] = { node = 104739, max = 5, level = 10 },
        ["Tidal Focus"] = { node = 104729, max = 5, level = 10 },
        ["Mindfulness"] = { node = 104734, max = 3, level = 15 },
        ["Natural Grace"] = { node = 104736, max = 3, level = 15 },
        ["Totemic Focus"] = { node = 104735, max = 5, level = 15 },
        ["Improved Reincarnation"] = { node = 104737, max = 2, level = 15 },
        ["Ancestral Healing"] = { node = 104731, max = 3, level = 20 },
        ["Healing Focus"] = { node = 104733, max = 3, level = 20 },
        ["Water Shield"] = { node = 104732, max = 1, level = 20 },
        ["Tidal Mastery"] = { node = 104738, max = 5, level = 25 },
        ["Restorative Totems"] = { node = 104730, max = 5, level = 25 },
        ["Mana Tide Totem"] = { node = 104728, max = 1, level = 25 },
        ["Healing Way"] = { node = 104727, max = 3, level = 30 },
        ["Nature's Swiftness"] = { node = 104726, max = 1, level = 30 },
        ["Purification"] = { node = 104725, max = 5, level = 35 },
        ["Riptide"] = { node = 104724, max = 1, level = 40 },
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
ns.Classes:SetData("SHAMAN", "talentMods", {
    { talent = "Concussion", node = 104772, tree = 1, level = 10, max = 5, mods = { { k = "dmg", pct = 5, spells = { "Lightning Bolt", "Chain Lightning", "Earth Shock" } } } },
    { talent = "Call of Flame", node = 104770, tree = 1, level = 15, max = 3, mods = { { k = "dur", sec = 9, spells = { "Flame Shock" } } } },
    { talent = "Trial by Fire", node = 104764, tree = 1, level = 25, max = 2, mods = { { k = "dmg", pct = 20, spells = { "Fire Nova" } } } },
    { talent = "Call of Thunder", node = 104760, tree = 1, level = 30, max = 1, mods = { { k = "crit", pct = 5, spells = { "Lightning Bolt", "Chain Lightning" } } } },
    { talent = "Ancestral Knowledge", node = 104756, tree = 2, level = 10, max = 5, mods = { { k = "stat", stat = "int", pct = 10 } } },
    { talent = "Mental Dexterity", node = 104755, tree = 2, level = 15, max = 3, mods = { { k = "power", power = "ap", from = "int", pct = 100 } } },
    { talent = "Improved Lightning Shield", node = 104751, tree = 2, level = 15, max = 3, mods = { { k = "dmg", pct = 15, spells = { "Lightning Shield orbs" } } } },
    { talent = "Elemental Weapons", node = 104750, tree = 2, level = 20, max = 3, mods = { { k = "dmg", pct = 15, spells = { "Flametongue Weapon", "Frostbrand Weapon" } } } },
    { talent = "Toughness", node = 104746, tree = 2, level = 25, max = 5, mods = { { k = "stat", stat = "sta", pct = 10 } } },
    { talent = "Mental Quickness", node = 104744, tree = 2, level = 30, max = 2, mods = { { k = "power", power = "sp", from = "int", pct = 30 }, { k = "power", power = "heal", from = "int", pct = 30 } } },
    { talent = "Healing Way", node = 104727, tree = 3, level = 30, max = 3, mods = { { k = "heal", pct = 25, spells = { "Healing Wave" } } } },
    { talent = "Purification", node = 104725, tree = 3, level = 35, max = 5, mods = { { k = "heal", pct = 10, all = true } } },
})
-- luacheck: pop
-- END GENERATED talent effects

ns.Classes:Define("SHAMAN", S)
