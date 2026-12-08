-- Priest (Classes/Classes.lua hooks).
--   Shadow Word: Death: "If your target is not killed by Shadow Word: Death, you take backlash damage equal to 30%
--     of your maximum health": drawn on OUR bar as incoming damage while the cast is on its way, and while we hover
--     the spell (we can't know whether the target dies from it). Max health is secret in combat: the last readable.
--   Shields (Power Word: Shield), HoTs (Renew), Mind Flay and Penance: generic (Priors, OwnHots, channels).
local _, ns = ...

local P = {}
ns.Priest = P

-- What we assume about any player of this class (enemies, allies, us) when nothing better is known.
-- Base stats are Classic, race-averaged, UNCONFIRMED on Forever.
P.PROFILE = {
    armor = "cloth",           -- armor type (enemy player armor by group)
    spellPower = 1,         -- share of a pure caster's gear spell power their gear carries (0 = none)
    attackPower = 0.15,        -- share of a melee class's attack power
    base60 = { str = 40, agi = 45, sta = 50, int = 120, spi = 125 },
    -- deep talents only one tree gets (spec detection): { spec, role, spell names... }
    signature = {
        { "Shadow", "caster", "Shadowform", "Vampiric Embrace" },
        { "Discipline", "healer", "Power Infusion", "Pain Suppression" },
        { "Holy", "healer", "Circle of Healing", "Spirit of Redemption" },
    },
}

local maxHealth

local function backlashPct(id)
    local text = id and C_Spell and C_Spell.GetSpellDescription and ns.Secret.Str(C_Spell.GetSpellDescription(id))
    return text and tonumber(text:match("backlash damage equal to (%d+)%% of your maximum health"))
end

local function myMaxHealth()
    local v = ns.Secret.Num(UnitHealthMax("player"))
    if v and v > 0 then maxHealth = v end
    return maxHealth
end

--- Backlash of our spell `id` on us (0 when it has none).
function P:Backlash(id)
    local pct = backlashPct(id)
    local hp = pct and myMaxHealth()
    return hp and hp * pct / 100 or 0
end

function P:Collect(unit, _, out)
    if unit ~= "player" then return end
    local id
    for _, rec in ns.Casts:Pending() do
        if rec.unit == "player" and rec.spellID and backlashPct(rec.spellID) then id = rec.spellID end
    end
    local hovered = not id and ns.AbilityTooltip and ns.AbilityTooltip:Hovered()
    if hovered and backlashPct(hovered) then id = hovered end
    local amount = id and self:Backlash(id) or 0
    if amount > 0 then
        local c = ns.db.colors.npc
        local seg = ns.Estimator:Segment(out, amount, 0.6, "cast", (ns.Util.SpellName(id) or "") .. " backlash", c.r, c.g, c.b, c.a)
        if seg and hovered then seg.preview = true end
    end
end

function P:Refresh() myMaxHealth() end

-- BEGIN GENERATED talent trees (tools/spec/talenttrees.lua from reference/forever, don't hand-edit)
-- luacheck: push ignore 631
-- Talent trees in the game's order: { name, role, nodes = { nodeID... }, talents = { [name] = { node, max,
--   level } } }. Classes:Talent(name) reads our rank from these.
ns.Classes:SetData("PRIEST", "talentTrees", {
    { name = "Discipline", role = "healer", nodes = { 110853, 105850, 105849, 105848, 110852, 105837, 105845, 105842, 105844, 105846, 105843, 105841, 105838, 105839, 105834, 105835, 105840, 105836 }, talents = {
        ["Power in Light"] = { node = 110853, max = 5, level = 10 },
        ["Wand Specialization"] = { node = 105850, max = 2, level = 10 },
        ["Twin Disciplines"] = { node = 105849, max = 5, level = 10 },
        ["Silent Resolve"] = { node = 105848, max = 3, level = 15 },
        ["Holy Precision"] = { node = 110852, max = 3, level = 15 },
        ["Mental Strength"] = { node = 105837, max = 5, level = 15 },
        ["Martyrdom"] = { node = 105845, max = 2, level = 15 },
        ["Mental Agility"] = { node = 105842, max = 3, level = 20 },
        ["Inner Focus"] = { node = 105844, max = 1, level = 20 },
        ["Improved Power Word: Shield"] = { node = 105846, max = 3, level = 20 },
        ["Meditation"] = { node = 105843, max = 3, level = 20 },
        ["Improved Inner Fire"] = { node = 105841, max = 3, level = 25 },
        ["Improved Mana Burn"] = { node = 105838, max = 2, level = 25 },
        ["Soul Warding"] = { node = 105839, max = 1, level = 25 },
        ["Penance"] = { node = 105834, max = 1, level = 30 },
        ["Renewed Hope"] = { node = 105835, max = 5, level = 30 },
        ["Divine Aegis"] = { node = 105840, max = 3, level = 35 },
        ["Power Infusion"] = { node = 105836, max = 1, level = 40 },
    } },
    { name = "Holy", role = "healer", nodes = { 105867, 105866, 110855, 105864, 105863, 105862, 105861, 105860, 105859, 105858, 105857, 105856, 105855, 105854, 105853, 105852, 105851 }, talents = {
        ["Twilight Focus"] = { node = 105867, max = 3, level = 10 },
        ["Improved Renew"] = { node = 105866, max = 3, level = 10 },
        ["Holy Specialization"] = { node = 110855, max = 5, level = 10 },
        ["Spell Warding"] = { node = 105864, max = 5, level = 15 },
        ["Divine Fury"] = { node = 105863, max = 5, level = 15 },
        ["Holy Nova"] = { node = 105862, max = 1, level = 20 },
        ["Blessed Recovery"] = { node = 105861, max = 3, level = 20 },
        ["Inspiration"] = { node = 105860, max = 3, level = 20 },
        ["Holy Reach"] = { node = 105859, max = 2, level = 25 },
        ["Improved Healing"] = { node = 105858, max = 3, level = 25 },
        ["Searing Light"] = { node = 105857, max = 2, level = 25 },
        ["Holy Binding"] = { node = 105856, max = 1, level = 25 },
        ["Litany of Light"] = { node = 105855, max = 2, level = 30 },
        ["Spirit of Redemption"] = { node = 105854, max = 1, level = 30 },
        ["Spiritual Guidance"] = { node = 105853, max = 5, level = 30 },
        ["Spiritual Healing"] = { node = 105852, max = 3, level = 35 },
        ["Prayer of Mending"] = { node = 105851, max = 1, level = 40 },
    } },
    { name = "Shadow", role = "damage", nodes = { 110851, 105832, 105833, 105831, 105830, 105829, 105828, 105826, 105825, 105823, 105820, 105821, 105824, 105819, 110854, 105818, 105817 }, talents = {
        ["Shadow Focus"] = { node = 110851, max = 5, level = 10 },
        ["Blackout"] = { node = 105832, max = 5, level = 10 },
        ["Spirit Tap"] = { node = 105833, max = 5, level = 10 },
        ["Improved Mind Blast"] = { node = 105831, max = 5, level = 15 },
        ["Improved Shadow Word: Pain"] = { node = 105830, max = 2, level = 15 },
        ["Shadow Reach"] = { node = 105829, max = 2, level = 15 },
        ["Improved Psychic Scream"] = { node = 105828, max = 2, level = 20 },
        ["Mind Flay"] = { node = 105826, max = 1, level = 20 },
        ["Improved Mind Flay"] = { node = 105825, max = 2, level = 20 },
        ["Dark Inspiration"] = { node = 105823, max = 5, level = 25 },
        ["Vampiric Embrace"] = { node = 105820, max = 1, level = 25 },
        ["Shadow Weaving"] = { node = 105821, max = 3, level = 25 },
        ["Silence"] = { node = 105824, max = 1, level = 30 },
        ["Devouring Contagion"] = { node = 105819, max = 2, level = 30 },
        ["Early Demise"] = { node = 110854, max = 2, level = 35 },
        ["Darkness"] = { node = 105818, max = 5, level = 35 },
        ["Shadowform"] = { node = 105817, max = 1, level = 40 },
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
ns.Classes:SetData("PRIEST", "talentMods", {
    { talent = "Twin Disciplines", node = 105849, tree = 1, level = 10, max = 5, mods = { { k = "dmg", pct = 5, instant = true }, { k = "heal", pct = 5, instant = true } } },
    { talent = "Mental Strength", node = 105837, tree = 1, level = 15, max = 5, mods = { { k = "stat", stat = "int", pct = 10 } } },
    { talent = "Improved Renew", node = 105866, tree = 2, level = 10, max = 3, mods = { { k = "heal", pct = 15, spells = { "Renew" } } } },
    { talent = "Holy Specialization", node = 110855, tree = 2, level = 10, max = 5, mods = { { k = "crit", pct = 5, schools = { "Holy" } } } },
    { talent = "Searing Light", node = 105857, tree = 2, level = 25, max = 2, mods = { { k = "dmg", pct = 5, schools = { "Holy" } } } },
    { talent = "Spiritual Guidance", node = 105853, tree = 2, level = 30, max = 5, mods = { { k = "power", power = "heal", from = "spi", pct = 25 }, { k = "power", power = "sp", from = "spi", pct = 8 } } },
    { talent = "Spiritual Healing", node = 105852, tree = 2, level = 35, max = 3, mods = { { k = "heal", pct = 10, all = true } } },
    { talent = "Improved Shadow Word: Pain", node = 105830, tree = 3, level = 15, max = 2, mods = { { k = "dur", sec = 6, spells = { "Shadow Word: Pain" } } } },
    { talent = "Darkness", node = 105818, tree = 3, level = 35, max = 5, mods = { { k = "dmg", pct = 10, schools = { "Shadow" } } } },
    { talent = "Shadowform", node = 105817, tree = 3, level = 40, max = 1, mods = { { k = "critbonus", pct = 100, schools = { "Shadow" } }, { k = "dmg", pct = 10, schools = { "Shadow" } } } },
})
-- luacheck: pop
-- END GENERATED talent effects

ns.Classes:Define("PRIEST", P)
