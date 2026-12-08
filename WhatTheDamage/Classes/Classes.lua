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
--   Refresh()                                      out of combat: re-read state (buffs) while readable
--   Reset()                                          tests
local _, ns = ...

local Classes = {}
ns.Classes = Classes

local defs = {}

function Classes:Define(class, mod) defs[class] = mod; mod.class = class end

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

-- tracking layer events (Track/Swing fires them; it doesn't know the class modules)
ns:On("ID_STATE_READABLE", function() Classes:Call("Refresh") end)
ns:On("ID_MELEE_HIT", function() Classes:Call("OnMeleeHit") end)
