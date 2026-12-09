-- Warlock (Classes/Classes.lua hooks).
--   Conflagrate: "Ignites a target that is already afflicted by your Immolate spell ... consuming your Immolate
--     effect": once it lands our Immolate on that target stops ticking, so its remaining ticks are no longer drawn.
--     Shadow and Flame (Destruction, level 35): "Conflagrate has a 100% chance not to consume Immolate" -> kept.
--   Bane of Agony's growing ticks: Priors:TickWeight (generic, any "builds up" DoT).
-- Talents that only change numbers (% damage, crit, stats, durations): the generated talent-effects block below,
-- applied by PlayerModel.
local _, ns = ...

local L = {}
ns.Warlock = L

-- What we assume about any player of this class (enemies, allies, us) when nothing better is known.
-- Base stats are Classic, race-averaged, UNCONFIRMED on Forever.
L.PROFILE = {
    armor = "cloth",           -- armor type (enemy player armor by group)
    spellPower = 1,         -- share of a pure caster's gear spell power their gear carries (0 = none)
    attackPower = 0.15,        -- share of a melee class's attack power
    busy = 0.34,               -- share of a fight spent casting (tools/sim/backtest.lua, 12-04)
    base60 = { str = 45, agi = 50, sta = 65, int = 110, spi = 115 },
    -- deep talents only one tree gets (spec detection): { spec, role, spell names... }
    signature = {
        { "Affliction", "caster", "Siphon Life", "Unstable Affliction" },
        { "Demonology", "caster", "Soul Link", "Summon Felguard" }, { "Destruction", "caster", "Conflagrate", "Shadowfury" },
    },
}

-- talents this module reads (Classes:Talent; checked against the talent trees below by the tests)
L.TALENTS = { "Conflagrate", "Shadow and Flame", "Wrack" }

-- spell that consumes -> our DoT it consumes (names: Forever has several ranks of each)
L.CONSUMES = { Conflagrate = "Immolate" }

--- Chance (0..1) that Conflagrate leaves Immolate on: Shadow and Flame ("100% chance not to consume", per rank).
function L:KeepsImmolate()
    local rank = ns.Classes:Talent("Shadow and Flame")
    local _, _, t = ns.Classes.FindTalent("WARLOCK", "Shadow and Flame")
    return rank > 0 and rank / (t and t.max or 1) or 0
end

-- Wrack (Affliction channel, 6 s): while we channel it, our Corruption, Siphon Life and Bane of Agony on that target
-- tick 100% faster without getting shorter, so every tick slot inside the channel deals two ticks (Wowhead /
-- Mobalytics Forever guides 12-09; spells.tsv's "+10% damage taken" text is OUTDATED, user 12-09). Drawn as more
-- damage left on those DoTs (DotBonus); their tick times on the bar are not halved. Wrack's own damage: generic.
local WRACK_SPEED, WRACK_SECS = 2, 6
local WRACKED = { Corruption = true, ["Siphon Life"] = true, ["Bane of Agony"] = true, ["Curse of Agony"] = true }
local wrack -- { guid, plate, untilT }

-- channels never reach OnCastLanded (Track/Casts handles their ticks): start on our channel start
ns:On("UNIT_SPELLCAST_CHANNEL_START", function(unit, _, spellID)
    if unit ~= "player" or ns.Util.SpellName(ns.Secret.Num(spellID)) ~= "Wrack" then return end
    wrack = { guid = ns.Secret.Str(UnitGUID("target")), plate = ns.Units:PlateOf("target"), untilT = GetTime() + WRACK_SECS }
end)

ns:On("UNIT_SPELLCAST_CHANNEL_STOP", function(unit)
    if unit == "player" and wrack then wrack.untilT = math.min(wrack.untilT, GetTime()) end
end)

local function wrackOn(d)
    if not wrack or wrack.untilT <= GetTime() then return false end
    if wrack.guid and d.guid then return wrack.guid == d.guid end
    return wrack.plate ~= nil and wrack.plate == d.plate
end

function L:DotBonus(d, ticksLeft)
    if not ticksLeft or ticksLeft <= 0 or not WRACKED[ns.Util.SpellName(d.spellID) or ""] or not wrackOn(d) then return 1 end
    local total = math.max(1, math.floor(d.over / d.interval))
    local inside = 0
    for k = total - ticksLeft + 1, total do
        if d.applied + k * d.interval <= wrack.untilT then inside = inside + 1 end
    end
    return 1 + (WRACK_SPEED - 1) * inside / ticksLeft
end

-- Shadow and Flame (Destruction, client 12-09): "Hitting an enemy with Conflagrate increases all Shadow damage you
-- deal by 4% (per rank) for 20 sec, and hitting an enemy with Shadowburn increases all Fire damage you deal by 4% for
-- 20 sec." Started when our cast lands (a miss still starts it: rare, UNCONFIRMED). Whether the game's tooltips
-- already include the buff is UNCONFIRMED (if they do, this counts it twice: check myratio learning).
local SNF_PER_RANK, SNF_SECS = 0.04, 20
local snf = { Shadow = 0, Fire = 0 } -- buff end time per school

function L:SpellMult(id)
    local school = ns.Priors:SchoolOf(id)
    if not (school and snf[school] and snf[school] > GetTime()) then return 1 end
    return 1 + SNF_PER_RANK * ns.Classes:Talent("Shadow and Flame")
end

function L:OnCastLanded(rec)
    local cname = ns.Util.SpellName(rec.spellID)
    if (cname == "Conflagrate" or cname == "Shadowburn") and ns.Classes:Talent("Shadow and Flame") > 0 then
        snf[cname == "Conflagrate" and "Shadow" or "Fire"] = GetTime() + SNF_SECS
    end
    local eats = L.CONSUMES[ns.Util.SpellName(rec.spellID) or ""]
    if not eats then return end
    -- a chance below 100% can't be predicted either way: keep the DoT unless it is surely consumed
    if self:KeepsImmolate() > 0 then return end
    ns.Classes:Consume(ns.OwnDots, rec.destTok or "target", function(name) return name == eats end,
        "consumed by " .. tostring(rec.name))
end

-- BEGIN GENERATED talent trees (tools/spec/talenttrees.lua from reference/forever, don't hand-edit)
-- luacheck: push ignore 631
-- Talent trees in the game's order: { name, role, nodes = { nodeID... }, talents = { [name] = { node, max,
--   level } } }. Classes:Talent(name) reads our rank from these.
ns.Classes:SetData("WARLOCK", "talentTrees", {
    { name = "Affliction", role = "damage", nodes = { 105921, 105925, 105924, 105923, 105922, 105920, 105919, 105918, 105916, 105917, 110876, 105914, 105913, 105912, 105911, 105910, 105909 }, talents = {
        ["Improved Life Tap"] = { node = 105921, max = 2, level = 10 },
        ["Suppression"] = { node = 105925, max = 5, level = 10 },
        ["Improved Corruption"] = { node = 105924, max = 5, level = 10 },
        ["Grim Reach"] = { node = 105923, max = 2, level = 15 },
        ["Soul Harvest"] = { node = 105922, max = 2, level = 15 },
        ["Improved Drains"] = { node = 105920, max = 3, level = 15 },
        ["Improved Bane of Agony"] = { node = 105919, max = 2, level = 20 },
        ["Fel Concentration"] = { node = 105918, max = 3, level = 20 },
        ["Amplify Curse"] = { node = 105916, max = 1, level = 20 },
        ["Pandemic"] = { node = 105917, max = 3, level = 20 },
        ["Malevolence"] = { node = 110876, max = 5, level = 25 },
        ["Nightfall"] = { node = 105914, max = 2, level = 25 },
        ["Curse of Exhaustion"] = { node = 105913, max = 1, level = 25 },
        ["Siphon Life"] = { node = 105912, max = 1, level = 30 },
        ["Soul Siphon"] = { node = 105911, max = 3, level = 30 },
        ["Shadow Mastery"] = { node = 105910, max = 5, level = 35 },
        ["Wrack"] = { node = 105909, max = 1, level = 40 },
    } },
    { name = "Demonology", role = "damage", nodes = { 105905, 105908, 105907, 105906, 105902, 105904, 105903, 105899, 105901, 105900, 105898, 105897, 105895, 105896, 105894, 105892, 105893, 105891, 105890 }, talents = {
        ["Improved Health Funnel"] = { node = 105905, max = 2, level = 10 },
        ["Improved Imp"] = { node = 105908, max = 3, level = 10 },
        ["Demonic Embrace"] = { node = 105907, max = 5, level = 10 },
        ["Unholy Power"] = { node = 105906, max = 5, level = 10 },
        ["Demonic Aegis"] = { node = 105902, max = 2, level = 15 },
        ["Improved Voidwalker"] = { node = 105904, max = 3, level = 15 },
        ["Fel Vitality"] = { node = 105903, max = 3, level = 15 },
        ["Demonic Energies"] = { node = 105899, max = 2, level = 15 },
        ["Improved Sayaad"] = { node = 105901, max = 3, level = 20 },
        ["Demonic Sacrifice"] = { node = 105900, max = 1, level = 20 },
        ["Master Summoner"] = { node = 105898, max = 2, level = 20 },
        ["Decimation"] = { node = 105897, max = 2, level = 25 },
        ["Fel Domination"] = { node = 105895, max = 1, level = 25 },
        ["Demonic Brand"] = { node = 105896, max = 3, level = 25 },
        ["Improved Felhunter"] = { node = 105894, max = 3, level = 30 },
        ["Soul Link"] = { node = 105892, max = 1, level = 30 },
        ["Demonic Knowledge"] = { node = 105893, max = 3, level = 30 },
        ["Master Demonologist"] = { node = 105891, max = 5, level = 35 },
        ["Demonic Pact"] = { node = 105890, max = 1, level = 40 },
    } },
    { name = "Destruction", role = "damage", nodes = { 105881, 105889, 105888, 105885, 105887, 105886, 105883, 105884, 105882, 105879, 105880, 105878, 105876, 105877, 105875, 105874 }, talents = {
        ["Destructive Reach"] = { node = 105881, max = 2, level = 10 },
        ["Improved Shadow Bolt"] = { node = 105889, max = 5, level = 10 },
        ["Bane"] = { node = 105888, max = 5, level = 10 },
        ["Molten Skin"] = { node = 105885, max = 5, level = 15 },
        ["Cataclysm"] = { node = 105887, max = 3, level = 15 },
        ["Aftermath"] = { node = 105886, max = 5, level = 15 },
        ["Ruin"] = { node = 105883, max = 5, level = 20 },
        ["Shadowburn"] = { node = 105884, max = 1, level = 20 },
        ["Intensity"] = { node = 105882, max = 3, level = 25 },
        ["Agonizing Flames"] = { node = 105879, max = 3, level = 25 },
        ["Conflagrate"] = { node = 105880, max = 1, level = 25 },
        ["Pyroclasm"] = { node = 105878, max = 2, level = 30 },
        ["Bane of Havoc"] = { node = 105876, max = 1, level = 30 },
        ["Fire and Brimstone"] = { node = 105877, max = 3, level = 30 },
        ["Shadow and Flame"] = { node = 105875, max = 5, level = 35 },
        ["Incinerate"] = { node = 105874, max = 1, level = 40 },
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
ns.Classes:SetData("WARLOCK", "talentMods", {
    { talent = "Improved Corruption", node = 105924, tree = 1, level = 10, max = 5, mods = { { k = "dmg", pct = 10, spells = { "Corruption" } } } },
    { talent = "Improved Drains", node = 105920, tree = 1, level = 15, max = 3, mods = { { k = "dmg", pct = 20, spells = { "Drain Life", "Drain Soul", "Drain Mana" } } } },
    { talent = "Improved Bane of Agony", node = 105919, tree = 1, level = 20, max = 2, mods = { { k = "dmg", pct = 10, spells = { "Bane of Agony" } } } },
    { talent = "Pandemic", node = 105917, tree = 1, level = 20, max = 3, mods = { { k = "critbonus", pct = 100, spells = { "Corruption", "Bane of Agony", "Bane of Doom", "Drain Soul", "Drain Life", "Siphon Life", "Wrack" } } } },
    { talent = "Malevolence", node = 110876, tree = 1, level = 25, max = 5, mods = { { k = "crit", pct = 5, schools = { "Shadow" } } } },
    { talent = "Shadow Mastery", node = 105910, tree = 1, level = 35, max = 5, mods = { { k = "dmg", pct = 10, schools = { "Shadow" } } } },
    { talent = "Improved Imp", node = 105908, tree = 2, level = 10, max = 3, mods = { { k = "dmg", pct = 30, spells = { "Imp's Firebolt" } } } },
    { talent = "Demonic Embrace", node = 105907, tree = 2, level = 10, max = 5, mods = { { k = "stat", stat = "sta", pct = 15 } } },
    { talent = "Improved Sayaad", node = 105901, tree = 2, level = 20, max = 3, mods = { { k = "heal", pct = 30, spells = { "Succubus'", "Incubus' Lash of Pain", "Soothing Kiss" } } } },
    { talent = "Demonic Sacrifice", node = 105900, tree = 2, level = 20, max = 1, mods = { { k = "dmg", pct = 15, schools = { "Shadow" } }, { k = "dmg", pct = 15, schools = { "Fire" } } } },
    { talent = "Demonic Knowledge", node = 105893, tree = 2, level = 30, max = 3, mods = { { k = "power", power = "sp", from = "level", pct = 100, cond = "pet" } } },
    { talent = "Ruin", node = 105883, tree = 3, level = 20, max = 5, mods = { { k = "critbonus", pct = 100, spells = { "Destruction" } } } },
    { talent = "Agonizing Flames", node = 105879, tree = 3, level = 25, max = 3, mods = { { k = "crit", pct = 10, spells = { "Searing Pain" } } } },
    { talent = "Fire and Brimstone", node = 105877, tree = 3, level = 30, max = 3, mods = { { k = "crit", pct = 25, spells = { "Conflagrate" } } } },
})
-- luacheck: pop
-- END GENERATED talent effects

ns.Classes:Define("WARLOCK", L)
