-- Warrior (Classes/Classes.lua hooks).
--   Execute: "causing 600 damage and converting each extra point of rage into 15 additional damage": the rage we
--     have above its cost counts (read just before the cast spent it). Classes/Finishers.lua, learned `myfin:<id>`.
--   Weapon strikes, on-next-swing abilities (Heroic Strike, Cleave) and stances: generic (Priors, Track/Swing).
local _, ns = ...

local W = setmetatable({}, { __index = ns.Finishers }) -- CastEstimate / LearnMeter: Execute
ns.Warrior = W

-- What we assume about any player of this class (enemies, allies, us) when nothing better is known.
-- Base stats are Classic, race-averaged, UNCONFIRMED on Forever.
W.PROFILE = {
    armor = "plate",           -- armor type (enemy player armor by group)
    spellPower = 0,         -- share of a pure caster's gear spell power their gear carries (0 = none)
    attackPower = 1,        -- share of a melee class's attack power
    base60 = { str = 120, agi = 80, sta = 110, int = 30, spi = 45 },
    -- deep talents only one tree gets (spec detection): { spec, role, spell names... }
    signature = {
        { "Arms", "melee", "Mortal Strike" }, { "Fury", "melee", "Bloodthirst" },
        { "Protection", "tank", "Shield Slam", "Devastate" },
    },
}

-- BEGIN GENERATED talent trees (tools/spec/talenttrees.lua from reference/forever, don't hand-edit)
-- luacheck: push ignore 631
-- Talent trees in the game's order: { name, role, nodes = { nodeID... }, talents = { [name] = { node, max,
--   level } } }. Classes:Talent(name) reads our rank from these.
ns.Classes:SetData("WARRIOR", "talentTrees", {
    { name = "Arms", role = "damage", nodes = { 105958, 105957, 105956, 105955, 105954, 105952, 105951, 105950, 105949, 105948, 105947, 110524, 105945, 105944, 110858, 105942, 105941 }, talents = {
        ["Improved Heroic Strike"] = { node = 105958, max = 3, level = 10 },
        ["Deflection"] = { node = 105957, max = 5, level = 10 },
        ["Improved Rend"] = { node = 105956, max = 3, level = 10 },
        ["Improved Charge"] = { node = 105955, max = 2, level = 15 },
        ["Improved Tactical Mastery"] = { node = 105954, max = 3, level = 15 },
        ["Improved Overpower"] = { node = 105952, max = 2, level = 15 },
        ["Anger Management"] = { node = 105951, max = 1, level = 20 },
        ["Deep Wounds"] = { node = 105950, max = 3, level = 20 },
        ["Spearing Strike"] = { node = 105949, max = 1, level = 25 },
        ["Two-Handed Weapon Specialization"] = { node = 105948, max = 3, level = 25 },
        ["Impale"] = { node = 105947, max = 2, level = 25 },
        ["Bloodthrill"] = { node = 110524, max = 2, level = 30 },
        ["Sweeping Strikes"] = { node = 105945, max = 1, level = 30 },
        ["Weaponmaster"] = { node = 105944, max = 5, level = 30 },
        ["Improved Slam"] = { node = 110858, max = 2, level = 35 },
        ["Improved Hamstring"] = { node = 105942, max = 3, level = 35 },
        ["Mortal Strike"] = { node = 105941, max = 1, level = 40 },
    } },
    { name = "Fury", role = "damage", nodes = { 105938, 105939, 110857, 105937, 105953, 105935, 105934, 105931, 105933, 113636, 105932, 105978, 105927, 113569, 105926, 105977, 105928, 105930 }, talents = {
        ["Booming Voice"] = { node = 105938, max = 5, level = 10 },
        ["Cruelty"] = { node = 105939, max = 5, level = 10 },
        ["Lingering Rage"] = { node = 110857, max = 5, level = 15 },
        ["Unbridled Wrath"] = { node = 105937, max = 5, level = 15 },
        ["Furious Precision"] = { node = 105953, max = 3, level = 20 },
        ["Piercing Howl"] = { node = 105935, max = 1, level = 20 },
        ["Blood Craze"] = { node = 105934, max = 3, level = 20 },
        ["Enrage"] = { node = 105931, max = 5, level = 20 },
        ["Dual Wield Specialization"] = { node = 105933, max = 5, level = 25 },
        ["Reckless Swings"] = { node = 113636, max = 1, level = 25 },
        ["Improved Execute"] = { node = 105932, max = 2, level = 25 },
        ["Improved Berserker Rage"] = { node = 105978, max = 2, level = 30 },
        ["Death Wish"] = { node = 105927, max = 1, level = 30 },
        ["Gore Drinker"] = { node = 113569, max = 2, level = 30 },
        ["Improved Intercept"] = { node = 105926, max = 2, level = 30 },
        ["Improved Whirlwind"] = { node = 105977, max = 2, level = 35 },
        ["Flurry"] = { node = 105928, max = 3, level = 35 },
        ["Bloodthirst"] = { node = 105930, max = 1, level = 40 },
    } },
    { name = "Protection", role = "tank", nodes = { 105974, 105976, 113570, 105975, 105969, 105972, 105970, 105971, 105967, 110856, 105968, 105966, 105963, 105964, 105965, 105961, 105962, 105959 }, talents = {
        ["Improved Bloodrage"] = { node = 105974, max = 2, level = 10 },
        ["Shield Specialization"] = { node = 105976, max = 5, level = 10 },
        ["Iron Will"] = { node = 113570, max = 5, level = 10 },
        ["Anticipation"] = { node = 105975, max = 5, level = 15 },
        ["Improved Revenge"] = { node = 105969, max = 3, level = 15 },
        ["Improved Thunder Clap"] = { node = 105972, max = 3, level = 15 },
        ["Last Stand"] = { node = 105970, max = 1, level = 20 },
        ["Master of Defense"] = { node = 105971, max = 2, level = 20 },
        ["Improved Disarm"] = { node = 105967, max = 3, level = 20 },
        ["Defiance"] = { node = 110856, max = 3, level = 20 },
        ["Improved Sunder Armor"] = { node = 105968, max = 3, level = 25 },
        ["Vanguard"] = { node = 105966, max = 1, level = 25 },
        ["Improved Shield Bash"] = { node = 105963, max = 2, level = 25 },
        ["Improved Shield Wall"] = { node = 105964, max = 2, level = 30 },
        ["Concussion Blow"] = { node = 105965, max = 1, level = 30 },
        ["Focused Rage"] = { node = 105961, max = 3, level = 30 },
        ["Bastion"] = { node = 105962, max = 5, level = 35 },
        ["Shield Slam"] = { node = 105959, max = 1, level = 40 },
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
ns.Classes:SetData("WARRIOR", "talentMods", {
    { talent = "Improved Rend", node = 105956, tree = 1, level = 10, max = 3, mods = { { k = "dmg", pct = 35, spells = { "Rend" } } } },
    { talent = "Improved Overpower", node = 105952, tree = 1, level = 15, max = 2, mods = { { k = "crit", pct = 50, spells = { "Overpower" } } } },
    { talent = "Weaponmaster", node = 105944, tree = 1, level = 30, max = 5, mods = { { k = "crit", pct = 5, all = true } } },
    { talent = "Booming Voice", node = 105938, tree = 2, level = 10, max = 5, mods = { { k = "heal", pct = 50, spells = { "Shouts" } } } },
    { talent = "Death Wish", node = 105927, tree = 2, level = 30, max = 1, mods = { { k = "dmg", pct = 20, schools = { "Physical" } } } },
    { talent = "Improved Revenge", node = 105969, tree = 3, level = 15, max = 3, mods = { { k = "dmg", pct = 60, spells = { "Revenge" } } } },
})
-- luacheck: pop
-- END GENERATED talent effects

ns.Classes:Define("WARRIOR", W)
