-- Druid (Classes/Classes.lua hooks).
--   Feral finishers (Ferocious Bite: combo-point rows + "each extra point of energy into N additional damage"):
--     Classes/Finishers.lua, like the rogue's (`myfin:<id>`).
--   Swiftmend: "heals a target with your active Rejuvenation or Regrowth for an amount equal to the full duration of
--     the periodic effect": its heal = that HoT's whole tooltip total (Nature's Splendor included). The tooltip says
--     "consumed spell", but on Forever the HoT stays (user 12-08, in game): nothing is removed. With both up, the one
--     running out first is used (UNCONFIRMED); the learned myheal: corrects the amount.
local _, ns = ...

local D = setmetatable({}, { __index = ns.Finishers })
ns.Druid = D

-- What we assume about any player of this class (enemies, allies, us) when nothing better is known.
-- Base stats are Classic, race-averaged, UNCONFIRMED on Forever.
D.PROFILE = {
    armor = "leather",           -- armor type (enemy player armor by group)
    spellPower = 0.8,         -- share of a pure caster's gear spell power their gear carries (0 = none)
    attackPower = 0.8,        -- share of a melee class's attack power
    base60 = { str = 60, agi = 65, sta = 70, int = 110, spi = 115 },
    -- deep talents only one tree gets (spec detection): { spec, role, spell names... }
    signature = {
        { "Restoration", "healer", "Swiftmend", "Tree of Life" }, { "Balance", "caster", "Moonkin Form" },
        { "Feral", "melee", "Leader of the Pack", "Mangle (Cat)", "Mangle (Bear)", "Mangle" },
    },
}
-- talents whose spells this module handles (checked against the talent trees below by the tests)
D.TALENTS = { "Swiftmend" }

local SWIFTMEND_HOTS = { Rejuvenation = true, Regrowth = true }

local function isSwiftmend(id) return ns.Util.SpellName(id) == "Swiftmend" end

--- Our Rejuvenation / Regrowth on `unit` that Swiftmend heals from, or nil.
function D:SwiftmendHot(unit)
    local best
    for _, h in ipairs(ns.OwnHots:On(unit)) do
        if SWIFTMEND_HOTS[h.name or ns.Util.SpellName(h.spellID) or ""] and (not best or h.expires < best.expires) then best = h end
    end
    return best
end

function D:HealEstimate(id, unit)
    if not isSwiftmend(id) then return nil end
    local h = self:SwiftmendHot(unit)
    if not h then return 0 end -- no Rejuvenation/Regrowth of ours there: Swiftmend can't be cast
    local total = ns.Priors:OwnHot(h.spellID) or 0
    local learned, conf = ns.Samples:Expected("myheal:" .. id, total)
    return math.max(total, learned or 0), conf
end

------------------------------------------------------------------ Bloom (talent effect: Model/Exceptions.lua runs it)
-- Bloom (druid Restoration talent, spell 1328621, node 104918): "When your Rejuvenation or Regrowth spell
-- expires due to its duration, the target is instantly healed for an amount equal to 100% of your Spirit.
-- If either spell expires due to being dispelled, ... 50% of your Spirit instead." (Wowhead Forever data,
-- reference/forever/classes/Druid.md). Drawn as a green segment after the HoT's own; we can't foresee
-- dispels, so the full 100% is shown.

local HOTS = { Rejuvenation = true, Regrowth = true } -- by name: every rank has its own spell ID

ns.Exceptions:Define({
    id = "bloom", name = "Bloom", class = "DRUID",
    node = 104918, maxRank = 1, tree = "Restoration", level = 20,
    spells = { 1328621, "Bloom" },
    Collect = function(_, unit, _, out)
        if not ns.Show("player", "hots") then return end
        local spirit = ns.Exceptions:Stat("spirit", function() return UnitStat("player", 5) end)
        if not spirit or spirit <= 0 then return end
        local c = ns.db.colors.hot
        for _, h in ipairs(ns.OwnHots:On(unit)) do
            local base = h.name and (h.name:gsub("%s*%(.*$", "")) -- "Rejuvenation (Rank 3)" -> "Rejuvenation"
            if not h.shield and base and HOTS[base] then
                local seg = ns.Estimator:Segment(out, spirit, 0.5, "hot", "Bloom (" .. base .. ")",
                    math.min(1, c.r + 0.3), math.min(1, c.g + 0.1), math.min(1, c.b + 0.3), c.a)
                if seg then seg.heal = true end
            end
        end
    end,
})

-- BEGIN GENERATED talent trees (tools/spec/talenttrees.lua from reference/forever, don't hand-edit)
-- luacheck: push ignore 631
-- Talent trees in the game's order: { name, role, nodes = { nodeID... }, talents = { [name] = { node, max,
--   level } } }. Classes:Talent(name) reads our rank from these.
ns.Classes:SetData("DRUID", "talentTrees", {
    { name = "Balance", role = "damage", nodes = { 104923, 104924, 104925, 104931, 104927, 104929, 104926, 104928, 104930, 104932, 104933, 110844, 104934, 104935, 104936, 104937 }, talents = {
        ["Improved Wrath"] = { node = 104923, max = 5, level = 10 },
        ["Genesis"] = { node = 104924, max = 5, level = 10 },
        ["Moonglow"] = { node = 104925, max = 3, level = 15 },
        ["Improved Moonfire"] = { node = 104931, max = 2, level = 15 },
        ["Nature's Majesty"] = { node = 104927, max = 2, level = 15 },
        ["Nature's Reach"] = { node = 104929, max = 2, level = 15 },
        ["Improved Entangling Roots"] = { node = 104926, max = 3, level = 20 },
        ["Nature's Splendor"] = { node = 104928, max = 1, level = 20 },
        ["Insect Swarm"] = { node = 104930, max = 1, level = 25 },
        ["Vengeance"] = { node = 104932, max = 5, level = 25 },
        ["Improved Starfire"] = { node = 104933, max = 5, level = 25 },
        ["Overgrowth"] = { node = 110844, max = 2, level = 30 },
        ["Nature's Grace"] = { node = 104934, max = 1, level = 30 },
        ["Eclipse"] = { node = 104935, max = 3, level = 30 },
        ["Moonfury"] = { node = 104936, max = 5, level = 35 },
        ["Moonkin Form"] = { node = 104937, max = 1, level = 40 },
    } },
    { name = "Feral", role = "damage", nodes = { 104938, 104939, 104943, 104940, 104941, 104942, 104945, 104948, 104944, 104946, 104952, 104949, 104951, 104947, 104955, 104950, 104953, 104954, 104956, 113563 }, talents = {
        ["Ferocity"] = { node = 104938, max = 5, level = 10 },
        ["Furor"] = { node = 104939, max = 5, level = 10 },
        ["Feral Swiftness"] = { node = 104943, max = 2, level = 15 },
        ["Feral Instinct"] = { node = 104940, max = 3, level = 15 },
        ["Brutal Impact"] = { node = 104941, max = 2, level = 15 },
        ["Thick Hide"] = { node = 104942, max = 3, level = 15 },
        ["Shredding Attacks"] = { node = 104945, max = 3, level = 20 },
        ["Savage Fury"] = { node = 104948, max = 2, level = 20 },
        ["Feral Charge"] = { node = 104944, max = 1, level = 20 },
        ["Sharpened Claws"] = { node = 104946, max = 2, level = 20 },
        ["Predatory Strikes"] = { node = 104952, max = 3, level = 25 },
        ["Lacerate"] = { node = 104949, max = 1, level = 25 },
        ["Predatory Discipline"] = { node = 104951, max = 1, level = 25 },
        ["Blood Frenzy"] = { node = 104947, max = 2, level = 25 },
        ["Leader of the Pack"] = { node = 104955, max = 1, level = 30 },
        ["Natural Instinct"] = { node = 104950, max = 2, level = 30 },
        ["Rend and Tear"] = { node = 104953, max = 5, level = 35 },
        ["Natural Reaction"] = { node = 104954, max = 5, level = 35 },
        ["Primal Bite"] = { node = 104956, max = 1, level = 40 },
        ["Shifting Power"] = { node = 113563, max = 1, level = 40 },
    } },
    { name = "Restoration", role = "healer", nodes = { 104957, 104958, 104922, 104920, 104919, 104917, 104916, 104918, 104915, 104914, 104912, 104921, 104911, 104909, 104913, 104910 }, talents = {
        ["Nature's Focus"] = { node = 104957, max = 5, level = 10 },
        ["Heart of the Wild"] = { node = 104958, max = 5, level = 10 },
        ["Naturalist"] = { node = 104922, max = 5, level = 15 },
        ["Reflection"] = { node = 104920, max = 3, level = 15 },
        ["Natural Shapeshifter"] = { node = 104919, max = 3, level = 15 },
        ["Subtlety"] = { node = 104917, max = 3, level = 20 },
        ["Gift of Nature"] = { node = 104916, max = 5, level = 20 },
        ["Bloom"] = { node = 104918, max = 1, level = 20 },
        ["Tranquil Spirit"] = { node = 104915, max = 5, level = 25 },
        ["Improved Rejuvenation"] = { node = 104914, max = 3, level = 25 },
        ["Swiftmend"] = { node = 104912, max = 1, level = 25 },
        ["Nature's Swiftness"] = { node = 104921, max = 1, level = 30 },
        ["Living Spirit"] = { node = 104911, max = 3, level = 30 },
        ["Improved Tranquility"] = { node = 104909, max = 2, level = 30 },
        ["Improved Regrowth"] = { node = 104913, max = 5, level = 35 },
        ["Wild Growth"] = { node = 104910, max = 1, level = 40 },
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
ns.Classes:SetData("DRUID", "talentMods", {
    { talent = "Genesis", node = 104924, tree = 1, level = 10, max = 5, mods = { { k = "periodic", pct = 10, all = true } } },
    { talent = "Improved Moonfire", node = 104931, tree = 1, level = 15, max = 2, mods = { { k = "dmg", pct = 10, spells = { "Moonfire" } }, { k = "crit", pct = 10, spells = { "Moonfire" } } } },
    { talent = "Nature's Majesty", node = 104927, tree = 1, level = 15, max = 2, mods = { { k = "crit", pct = 4, all = true } } },
    { talent = "Improved Entangling Roots", node = 104926, tree = 1, level = 20, max = 3, mods = { { k = "dmg", pct = 75, spells = { "Entangling Roots" } } } },
    { talent = "Nature's Splendor", node = 104928, tree = 1, level = 20, max = 1, mods = { { k = "dur", sec = 3, spells = { "Moonfire", "Rejuvenation" } }, { k = "dur", sec = 6, spells = { "Regrowth" } }, { k = "dur", sec = 2, spells = { "Insect Swarm" } } } },
    { talent = "Vengeance", node = 104932, tree = 1, level = 25, max = 5, mods = { { k = "critbonus", pct = 100, schools = { "Arcane", "Nature" } } } },
    { talent = "Moonfury", node = 104936, tree = 1, level = 35, max = 5, mods = { { k = "dmg", pct = 10, schools = { "Arcane", "Nature" } } } },
    { talent = "Feral Instinct", node = 104940, tree = 2, level = 15, max = 3, mods = { { k = "dmg", pct = 30, spells = { "Swipe" } } } },
    { talent = "Brutal Impact", node = 104941, tree = 2, level = 15, max = 2, mods = { { k = "dur", sec = 1, spells = { "Bash", "Pounce" } } } },
    { talent = "Savage Fury", node = 104948, tree = 2, level = 20, max = 2, mods = { { k = "dmg", pct = 10, spells = { "Claw", "Rake", "Shred", "Maul", "Swipe" } } } },
    { talent = "Predatory Strikes", node = 104952, tree = 2, level = 25, max = 3, mods = { { k = "power", power = "ap", from = "level", pct = 150, cond = "form" } } },
    { talent = "Natural Instinct", node = 104950, tree = 2, level = 30, max = 2, mods = { { k = "power", power = "heal", from = "int", pct = 25 } } },
    { talent = "Heart of the Wild", node = 104958, tree = 3, level = 10, max = 5, mods = { { k = "stat", stat = "int", pct = 10 } } },
    { talent = "Naturalist", node = 104922, tree = 3, level = 15, max = 5, mods = { { k = "dmg", pct = 10, all = true } } },
    { talent = "Gift of Nature", node = 104916, tree = 3, level = 20, max = 5, mods = { { k = "heal", pct = 10, all = true } } },
    { talent = "Improved Rejuvenation", node = 104914, tree = 3, level = 25, max = 3, mods = { { k = "heal", pct = 15, spells = { "Rejuvenation" } } } },
    { talent = "Living Spirit", node = 104911, tree = 3, level = 30, max = 3, mods = { { k = "stat", stat = "spi", pct = 15 } } },
    { talent = "Improved Regrowth", node = 104913, tree = 3, level = 35, max = 5, mods = { { k = "crit", pct = 50, spells = { "Regrowth" } } } },
})
-- luacheck: pop
-- END GENERATED talent effects

ns.Classes:Define("DRUID", D)
