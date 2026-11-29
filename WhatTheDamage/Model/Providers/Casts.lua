-- Provider: casts in progress that will land on `unit` — shown for the WHOLE cast
-- (the horizon doesn't apply: a cast in progress is going to land at its end).
--   player <- enemy casts aimed at us (or at whoever we're tanking)
--   target <- our own cast + allies' casts aimed at our target
local _, ns = ...

local function hits(rec, unit)
    if unit == "player" then return ns.Casts:TargetsMe(rec) end
    if unit == "target" then
        if not (rec.friendly and rec.targetsTarget == true) then return false end
        -- heals/buffs cast while a hostile is targeted are not damage
        if rec.spellID and C_Spell and C_Spell.IsSpellHarmful then
            local harmful = ns.Secret.Bool(C_Spell.IsSpellHarmful(rec.spellID))
            if harmful == false then return false end
        end
        return true
    end
    return false
end

--- amount, confidence for one cast
local function estimate(rec)
    if rec.unit == "player" and rec.spellID then
        -- learned per-cast total (meter DamageDone / our cast count), direct part only.
        -- No damage in the tooltip and nothing learned (Faerie Fire, Hibernate...) -> not damage.
        local tooltip = ns.Priors:ForOwnSpell(rec.spellID)
        local learned = ns.store.samples["my:" .. rec.spellID]
        if not tooltip and not (learned and learned.n > 0) then return 0, 0 end
        local perCast, conf = ns.Samples:Expected("my:" .. rec.spellID, tooltip or 0)
        return perCast * ns.Priors:DirectShare(rec.spellID), conf
    end
    -- Prior, best first:
    --  1. the tooltip of THIS spell ID: every rank has its own ID, so this is the exact rank cast
    --     (a downranked Frostbolt reads rank 1's numbers). Excludes the caster's spell power.
    --  2. a level-based guess: only if "showGuesses" is on (the rank is unknown, guesses mislead)
    local tooltipPrior = rec.spellID and ns.Priors:ForOwnSpell(rec.spellID)
    local prior = tooltipPrior
    if not prior and ns.db.showGuesses then
        prior = ns.Priors:Estimate("spell", rec.src.level, rec.friendly and "normal" or rec.src.classification, rec.spellID)
    end
    local keys
    if rec.friendly then
        keys = { ns.Samples:Key("spell", rec.spellID, rec.src, true) }
    else
        -- enemy: spell id/name are secret in combat; learned per caster name (open world) or per zone
        keys = {
            rec.spellID and ns.Samples:Key("spell", rec.spellID, rec.src),
            rec.src.name and ("cast:name:" .. rec.src.name),
            "cast:zone:" .. tostring(GetRealZoneText() or "?"),
        }
    end
    local amount, conf = ns.Samples:ExpectedFirst(keys, prior or 0)
    if conf == 0 and not prior then return 0, 0 end -- nothing learned, rank unknown: show nothing
    return amount * (rec.spellID and ns.Priors:DirectShare(rec.spellID) or 1), conf
end

ns.Estimator:Register({
    name = "casts",
    Collect = function(_, unit, ctx, out)
        for _, rec in ns.Casts:Pending() do
            if hits(rec, unit) then
                local amount, conf = estimate(rec)
                if unit == "player" then amount = amount * ctx.factor end
                local label = rec.name or (rec.friendly and "Cast" or "Enemy cast")
                local r, g, b, a, icon = ns.Colors:ForCast(rec)
                ns.Estimator:Segment(out, amount, conf, rec.friendly and "outgoing" or "cast", label, r, g, b, a, icon)
            end
        end
    end,
})
