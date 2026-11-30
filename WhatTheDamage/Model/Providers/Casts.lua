-- Provider: casts in progress that will land on `unit` — shown for the WHOLE cast
-- (the horizon doesn't apply: a cast in progress is going to land at its end).
--   player <- enemy casts aimed at us (or at whoever we're tanking)
--   target <- our own cast + allies' casts aimed at our target
local _, ns = ...

local function hits(rec, unit)
    if unit == "player" then return ns.Casts:TargetsMe(rec) end
    if ns.Units:IsPet(unit) then return ns.Casts:TargetsUnit(rec, unit) end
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
local function estimate(rec, unit)
    if rec.unit == "player" and rec.spellID then
        -- learned per-cast total (meter DamageDone / our cast count), direct part only.
        -- No damage in the tooltip and nothing learned (Faerie Fire, Hibernate...) -> not damage.
        local tooltip = ns.Priors:ForOwnSpell(rec.spellID)
        local learned = ns.store.samples["my:" .. rec.spellID]
        if not tooltip and not (learned and learned.n > 0) then return 0, 0 end
        local perCast, conf = ns.Samples:Expected("my:" .. rec.spellID, tooltip or 0)
        if unit == "target" then perCast = perCast * ns.Mitigation:OwnHitFactor(rec.spellID, "target") end
        -- still casting: show everything this cast will do (direct + DoT; Corruption/Immolate have a cast
        -- time). Once it lands the DoT segment (OwnDots) takes over, so only the direct part stays in flight.
        if ns.Casts:IsCasting(rec) then return perCast, conf end
        return perCast * ns.Priors:DirectShare(rec.spellID), conf
    end
    -- Prior, best first:
    --  1. the tooltip of THIS spell ID: every rank has its own ID, so this is the exact rank cast
    --     (a downranked Frostbolt reads rank 1's numbers). Excludes the caster's spell power.
    --  2. a level-based guess: only if "showGuesses" is on (the rank is unknown, guesses mislead)
    local tooltipPrior = rec.spellID and ns.Priors:ForOwnSpell(rec.spellID)
    if tooltipPrior and not rec.friendly and ns.Priors:IsWeaponBased(rec.spellID) then
        -- "increases ranged damage by 70" is only the bonus: add an estimated weapon hit for this level
        tooltipPrior = tooltipPrior + ns.Priors:Estimate("melee", rec.src.level, rec.src.classification)
    end
    -- enemy player casting a known rank: base + their (estimated / learned) spell power x coefficient.
    -- Replaces the tooltip, which includes OUR spell power, not theirs.
    local enemyPlayer = not rec.friendly and rec.src and rec.src.isPlayer
    if enemyPlayer and rec.spellID then
        local who = ns.Units:Player(rec.src.name) or {}
        local total = ns.EnemyPower:Estimate(rec.spellID,
            { name = rec.src.name, class = rec.src.class or who.class, level = rec.src.level or who.level })
        if total then
            local school = ns.Priors:SchoolOf(rec.spellID)
            local level = rec.src.level or who.level
            tooltipPrior = total * ns.Mitigation:DefenseAdjust({ school = school, resist = 0, armor = 0 }, level)
        end
    end
    local name = rec.src and rec.src.name
    if not rec.friendly and name and not enemyPlayer then
        if tooltipPrior then
            -- remember what this mob casts, for when its spell IDs are secret (combat, instances)
            local known = ns.store.npcSpells[name]
            if not known then known = {}; ns.store.npcSpells[name] = known end
            known[rec.spellID] = math.floor(tooltipPrior + 0.5)
        elseif not rec.spellID then
            tooltipPrior = ns.Priors:ForNpcByName(name)
        end
    end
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
            enemyPlayer and rec.spellID and rec.src.name and ("plr:" .. rec.src.name .. ":" .. rec.spellID) or nil,
            rec.spellID and ns.Samples:Key("spell", rec.spellID, rec.src),
            rec.src.name and ("cast:name:" .. rec.src.name),
            "cast:zone:" .. tostring(GetRealZoneText() or "?"),
        }
    end
    local amount, conf = ns.Samples:ExpectedFirst(keys, prior or 0)
    if not rec.friendly then
        -- learned at someone else's armor/resistance (seed/shared data) -> the player's defenses now
        local _, e = ns.Samples:FirstWithData(keys)
        -- (player only: a pet's armor/resistance can't be read)
        if e and unit == "player" then amount = amount * ns.Mitigation:DefenseAdjust(e, rec.src and rec.src.level) end
    end
    if conf == 0 and not prior then return 0, 0 end -- nothing learned, rank unknown: show nothing
    return amount * (rec.spellID and ns.Priors:DirectShare(rec.spellID) or 1), conf
end

ns.Estimator:Register({
    name = "casts",
    Collect = function(_, unit, ctx, out)
        for _, rec in ns.Casts:Pending() do
            if hits(rec, unit) then
                local amount, conf = estimate(rec, unit)
                if unit == "player" or ns.Units:IsPet(unit) then amount = amount * ctx.factor end
                local label = rec.name or (rec.friendly and "Cast" or "Enemy cast")
                local r, g, b, a, icon = ns.Colors:ForCast(rec)
                ns.Estimator:Segment(out, amount, conf, rec.friendly and "outgoing" or "cast", label, r, g, b, a, icon)
            end
        end
    end,
})
