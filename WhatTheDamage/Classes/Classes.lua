-- Classes: one module per class for its unique mechanics (Paladin: seals + Judgement), never one per spell.
-- Core code calls generic hooks; the module of the player's class answers them, classes without a module
-- answer nothing. Our own damage is what the hooks describe, so the player's class decides (other units'
-- class quirks: not modelled yet; `For(unit)` is the place to add them).
--
-- Hooks a class module may define (all optional):
--   CastEstimate(rec, unit) -> amount, conf | nil   our cast's damage on `unit`, replacing the generic estimate
--   MeleeBonus(unit)        -> amount, conf          extra damage on each of our melee hits (seal procs)
--   SpellBonus(id, unit)    -> amount                extra damage on our spell `id` hitting `unit`
--   OnMeleeHit()                                     one of our melee hits landed
--   LearnMeter(name, id, amount) -> true if handled  a post-fight meter DamageDone entry of ours
--   DotParts(id) -> total, over                      our DoT `id` just landed: its total + length (Rogue: combo points)
--   Collect(unit, ctx, out)                          draw class effects on `unit` like a provider (Rogue: Death Mark)
--   OnCastLanded(rec)                                our cast landed (Track/Casts ID_CAST_LANDED): consume effects...
--   HealEstimate(id, unit) -> amount, conf | nil     our heal `id` on `unit` when the tooltip can't say (Swiftmend)
--   OnCrit(kind, id, hand)                           one of our hits on the target crit (Track/Crits; kind melee|spell)
--   OnTargetCombat(action, hand)                     any target UNIT_COMBAT (hand = our swing it was, else nil)
--   DotBonus(d, ticksLeft) -> multiplier             our DoT `d`'s remaining ticks (Warlock: Wrack +10% Shadow)
--   SpellMult(id, unit) -> multiplier                our spell `id`'s damage now (Warlock: Shadow and Flame); also DoT ticks
--   PetBonus() -> multiplier                         our pet's hits now (Hunter: Bestial Wrath)
--   PetFightMult(fightSecs) -> multiplier            average pet multiplier over the last fight (pet learning)
--   Refresh()                                      out of combat: re-read state (buffs) while readable
--   Reset()                                          tests
local _, ns = ...

local Classes = {}
ns.Classes = Classes

local defs = {}

-- Everything known about a class lives in its file (user 12-08: one place to look):
--   mod.PROFILE (hand-written)  armor type, spell / attack power roles, time spent casting, base stats, the deep
--                               talents that give the spec away. Copied into the tables the model reads.
--   generated blocks            talent trees and talent effects (tools/spec/talenttrees.lua, talentmods.lua write
--                               them between "BEGIN/END GENERATED" lines) -> Classes:SetData.
ns.TalentTrees = ns.TalentTrees or {} -- [CLASS] = { { name, role, nodes, talents } }   (talent trees)
ns.TalentMods = ns.TalentMods or {}   -- [CLASS] = { { talent, node, tree, level, max, mods } } (talent effects)
local DATA_VIEWS = { talentTrees = ns.TalentTrees, talentMods = ns.TalentMods }

--- Generated per-class data (talent trees / talent effects), from the class's file.
function Classes:SetData(class, key, value)
    local view = DATA_VIEWS[key]
    assert(view, "unknown class data " .. tostring(key))
    view[class] = value
end

local function applyProfile(class, p)
    local EP, PM, Spec, Mit = ns.EnemyPower, ns.PlayerModel, ns.Spec, ns.Mitigation
    if p.spellPower then EP.ROLE_SP[class] = p.spellPower end
    if p.attackPower then EP.ROLE_AP[class] = p.attackPower end
    if p.armor then Mit.CLASS_GROUP[class] = p.armor end
    if p.busy then PM.BUSY_CLASS[class] = p.busy end
    if p.base60 then PM.BASE60[class] = p.base60 end
    if p.signature then Spec.SIGNATURE[class] = p.signature end
end

function Classes:Define(class, mod)
    defs[class] = mod
    mod.class = class
    if mod.PROFILE then applyProfile(class, mod.PROFILE) end
end

--- The module of `unit`'s class (only the player for now), or nil.
function Classes:For(unit)
    if unit and unit ~= "player" then return nil end
    local _, class = UnitClass("player")
    return defs[ns.Secret.Str(class) or ""]
end

--- Call hook `name` on the player's class module: its returns, or nil when the class has no such hook.
function Classes:Call(name, ...)
    local m = self:For("player")
    local fn = m and m[name]
    if fn then return fn(m, ...) end
end

function Classes:MeleeBonus(unit)
    local a, c = self:Call("MeleeBonus", unit)
    return a or 0, c or 0
end

function Classes:SpellBonus(id, unit) return self:Call("SpellBonus", id, unit) or 0 end

--- A class module by class token (tests, Explorer labels).
function Classes:Get(class) return defs[class] end

--- Where talent `name` of `class` sits: tree index, tree, { node, max, level } (the generated talent-tree block of each class file).
function Classes.FindTalent(class, name)
    for i, tree in ipairs(ns.TalentTrees and ns.TalentTrees[class or ""] or {}) do
        local t = tree.talents and tree.talents[name]
        if t then return i, tree, t end
    end
end

--- Our rank in talent `name` (0 = not taken), how ("talents" read from the game | "assumed" | "unknown talent").
--- Read ranks (chars[me].talents, saved out of combat by PlayerModel), else the live node, else assumed: full rank
--- when our detected spec is that tree and we have the level for it.
function Classes:Talent(name)
    local _, class = UnitClass("player")
    class = ns.Secret.Str(class)
    local _, tree, t = Classes.FindTalent(class, name)
    if not t then return 0, "unknown talent" end
    local me = ns.Util.FullName("player")
    local c = me and ns.store and ns.store.chars and ns.store.chars[me]
    local r
    if c and c.talents then r = c.talents[t.node] or 0 -- ranks were read: not listed = not taken
    else r = ns.Exceptions.NodeRank(t.node) end
    if r then return math.min(r, t.max), "talents" end
    local level = ns.Secret.Num(UnitLevel("player")) or 0
    if ns.Spec:Name() == tree.name and level >= t.level then return t.max, "assumed" end
    return 0, "assumed"
end

--- Do all talents a module lists in `mod.TALENTS` exist for its class? Missing names (tests, after a patch).
function Classes:CheckTalents()
    local missing = {}
    for class, mod in pairs(defs) do
        for _, name in ipairs(mod.TALENTS or {}) do
            if not Classes.FindTalent(class, name) then missing[#missing + 1] = class .. ": " .. name end
        end
    end
    return missing
end

--- Drops our own effects on `unit` from `tracker` (ns.OwnDots / ns.OwnHots) that `match(name, e)` picks: a spell
--- that consumes or replaces another (Conflagrate eats Immolate, one Sting per hunter, Swiftmend). Returns them.
function Classes:Consume(tracker, unit, match, why)
    local out = {}
    for _, e in ipairs(tracker:On(unit or "target")) do
        if e.key and match(e.name or ns.Util.SpellName(e.spellID), e) then
            tracker:Remove(e.key, why)
            out[#out + 1] = e
        end
    end
    return out
end

--- Which mob/player `unit` is, comparable across calls: GUID, else its nameplate frame (instance combat), else nil.
function Classes.UnitKey(unit)
    return ns.Secret.Str(UnitGUID(unit)) or (ns.Units:PlateOf(unit) and tostring(ns.Units:PlateOf(unit))) or nil
end

--- Our spell power for a school (cached while secret).
function Classes.SpellPower(school)
    local idx = ({ Holy = 2, Fire = 3, Nature = 4, Frost = 5, Shadow = 6, Arcane = 7 })[school or ""] or 7
    return ns.Exceptions:Stat("sp" .. idx, function() return GetSpellBonusDamage and GetSpellBonusDamage(idx) end) or 0
end

ns:On("ID_CAST_LANDED", function(rec)
    if rec.unit == "player" and rec.spellID then Classes:Call("OnCastLanded", rec) end
end)

-- tracking layer events (Track/Swing fires them; it doesn't know the class modules)
ns:On("ID_STATE_READABLE", function() Classes:Call("Refresh") end)
ns:On("ID_MELEE_HIT", function() Classes:Call("OnMeleeHit") end)
ns:On("ID_OWN_CRIT", function(kind, id, hand) Classes:Call("OnCrit", kind, id, hand) end)
ns:On("ID_TARGET_COMBAT", function(action, hand) Classes:Call("OnTargetCombat", action, hand) end)

function Classes:DotBonus(d, ticksLeft) return self:Call("DotBonus", d, ticksLeft) or 1 end
function Classes:SpellMult(id, unit) return self:Call("SpellMult", id, unit) or 1 end
function Classes:PetBonus() return self:Call("PetBonus") or 1 end

-- class effects drawn on bars (Rogue: Death Mark's burst)
ns.Estimator:Register({
    name = "class",
    Collect = function(_, unit, ctx, out) Classes:Call("Collect", unit, ctx, out) end,
})
