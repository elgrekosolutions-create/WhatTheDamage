-- Provider: casts in progress that will land on `unit` — shown for the WHOLE cast
-- (the horizon doesn't apply: a cast in progress is going to land at its end).
--   player <- enemy casts aimed at us (or at whoever we're tanking)
--   target <- our own cast + allies' casts aimed at our target
local _, ns = ...

local stamped = {}
local MISSED_HIT_GRACE = 0.5 -- once hits are seen: time-based landing only this long past the expected hit

local function harmfulOrUnknown(rec)
    if rec.spellID and C_Spell and C_Spell.IsSpellHarmful then
        return ns.Secret.Bool(C_Spell.IsSpellHarmful(rec.spellID)) ~= false
    end
    return true
end

local function hits(rec, unit)
    if unit == "player" then return ns.Casts:TargetsMe(rec) end
    if unit:find("^nameplate%d") then
        -- our cast at a mob that is NOT our target (mouseover / focus): on that mob's plate. The target's
        -- plate shows our target's casts through the plate:target overlay, so skip it here.
        if not (rec.unit == "player" and rec.destKnown) then return false end
        if ns.Units:PlateIsTarget(unit) ~= false then return false end
        if not ns.Units:PlateIsDest(unit, rec) then return false end
        return harmfulOrUnknown(rec)
    end
    if ns.Units:IsPet(unit) then return ns.Casts:TargetsUnit(rec, unit) end
    -- party/raid frames: enemy casts aimed at that groupmate
    if unit:find("^party%d$") or unit:find("^raid%d+$") then
        return ns.db.showEnemyPlayerHits and ns.Casts:TargetsUnit(rec, unit) or false
    end
    if unit == "target" then
        if not (rec.friendly and rec.targetsTarget == true) then return false end
        -- heals/buffs cast while a hostile is targeted are not damage
        return harmfulOrUnknown(rec)
    end
    return false
end

--- amount, confidence for one cast (+ for our channels: the part already fired and in the air)
local function estimate(rec, unit)
    if rec.unit == "player" and rec.spellID and ns.Judgement:IsJudgement(rec.spellID) then
        return ns.Judgement:Estimate(unit) -- depends on the active seal (Track/Judgement.lua)
    end
    if rec.unit == "player" and rec.spellID then
        -- learned per-cast total (meter DamageDone / our cast count), direct part only.
        -- No damage in the tooltip and nothing learned (Faerie Fire, Hibernate...) -> not damage.
        local tooltip = ns.Priors:ForMySpell(rec.spellID) -- weapon-based: bonus + our weapon hit
        local id = rec.spellID
        -- channel: one whole cast's damage (learned, else tooltip per hit x hits of the rank's base time),
        -- spread over THIS channel's length: a proc halves the time, not the damage. Shown: the part left.
        -- Not for channels learned per cast on their own ID (meter lists the channel itself).
        local chan = ns.Samples:Get("mychanfull:" .. id)
        local priorFull = rec.channel and ns.Priors:ChannelFull(id)
        local perCastLearned = ns.Samples:Get("my:" .. id)
        if rec.channel and (ns.Casts:IsCasting(rec) or ns.Casts:IsTail(rec)) and ((chan and chan.n > 0) or ns.Casts:HasChild(id)
            or (priorFull and not (perCastLearned and perCastLearned.n > 0))) then
            local full, conf = ns.Samples:Expected("mychanfull:" .. id, priorFull or 0)
            -- step down one hit at a time: hits left = whole-cast hits minus the hits seen (missile
            -- SUCCEEDED events) or due by now on this channel's (maybe procced) pace, whichever is more
            -- The pace comes from the channel's length at START; pushback (CHANNEL_UPDATE) only moves endT
            -- earlier, and the hits that no longer fit before the new end are lost.
            local dur = rec.startDur or (rec.endT and (rec.endT - rec.startT)) or 0
            local nHits = ns.Priors:ChannelHits(id)
            local amount, airAmount, spacer, airFade
            airAmount, spacer = 0, 0
            if nHits and dur > 0 then
                local interval = dur / nHits
                local fit = math.min(nHits, math.floor((rec.endT - rec.startT) / interval + 0.001))
                -- a hit counts when it LANDS: fired + the missile's learned flight time
                local fly = ns.Casts:MissileFlight(rec) or 0
                local now = GetTime()
                -- ONE landing time per fired missile, used for everything below (log 12-01 04:41: the spacer
                -- counted by time while the rest counted hits seen -> segments ran ahead of the HP bar):
                -- the hit seen (UNIT_HEALTH matched to it: follows a mob moving mid-channel), else by time
                -- (+grace once hits are being seen, they may just be late).
                local hitTimes = rec.hitTimes or {}
                local grace = #hitTimes > 0 and MISSED_HIT_GRACE or 0
                local landed, since = 0, ns.Overlay and ns.Overlay.lockSince[unit]
                local nAfter = 0
                for i, t in ipairs(rec.fired or {}) do
                    local at = hitTimes[i] or (t + fly + grace)
                    if at <= now then
                        landed = landed + 1
                        if since and at > since then nAfter = nAfter + 1 end
                    end
                end
                local due = math.floor((now - fly - grace - rec.startT) / interval + 0.001)
                local done = math.min(fit, math.max(landed, due))
                local left = fit - done
                -- missiles fired but still flying: their own segment, pinned like a projectile in flight
                local inAir = math.min(left, math.max(0, #(rec.fired or {}) - landed))
                if inAir > 0 then
                    -- fade the in-air segment over the oldest flying missile's flight
                    local t0 = rec.fired[landed + 1]
                    if t0 then airFade = { key = t0, start = t0, dur = math.max(0.05, fly) } end
                end
                -- missiles that landed after the overlay pinned its HP snapshot: that HP already dropped
                -- by them, so the pinned chain must move by as much (else it empties from the far side)
                if since then spacer = full * nAfter / nHits end
                amount = full * (left - inAir) / nHits
                airAmount = full * inAir / nHits
            else
                amount = dur > 0 and full * math.max(0, rec.endT - GetTime()) / dur or 0
            end
            if unit ~= "player" then
                local f = ns.Mitigation:OwnHitFactor(id, unit)
                amount, airAmount, spacer = amount * f, airAmount * f, spacer * f
            end
            return amount, conf, airAmount, spacer, airFade
        end
        -- area spells: what was learned is every target's damage summed (meter), so use the tooltip only
        local area = ns.Priors:IsArea(id)
        local learned = not area and ns.Samples:Get("my:" .. id)
        if not tooltip and not (learned and learned.n > 0) then return 0, 0 end
        if ns.Priors:IsWeaponBased(id) then
            -- bonus (0 for autos) + our weapon hit (learned, else the character sheet)
            local mobLevel = unit ~= "player" and ns.Mitigation:VictimKind(unit) == "npc" and ns.Secret.Num(UnitLevel(unit)) or nil
            local w, wconf = ns.Priors:OwnWeaponHit(ns.Priors:IsRangedWeapon(id), mobLevel, nil,
                ns.Priors:WeaponSchool(id) ~= "Physical")
            local bonus = ns.Priors.RANGED_AUTO[id] and 0 or (ns.Priors:ForOwnSpell(id) or 0)
            if w then
                local amt = bonus + w * ns.Priors:WeaponMult(id)
                if unit ~= "player" then amt = amt * ns.Mitigation:OwnHitFactor(id, unit) end
                if not ns.Priors:IsRangedWeapon(id) then
                    amt = amt + ns.Swing:SealPerHit(unit)
                    if ns.Judgement:IsHoly(id) then amt = amt + ns.Judgement:HolyBonus(unit) end -- Holy Strike
                end
                return amt, wconf or 0
            end
        end
        local perCast, conf = tooltip or 0, 0
        if not area then perCast, conf = ns.Samples:Expected("my:" .. id, tooltip or 0) end
        -- learned as % of the tooltip: follows buffs/mana and isn't held back by a wrong tooltip
        local ratio = tooltip and not area and ns.Samples:Get(ns.Priors:RatioKey(id))
        if ratio and ratio.n > 0 then
            local mean, n = ns.Samples:Mean(ns.Priors:RatioKey(id), ns.db.sampleWindow)
            if mean then
                local k = 1 -- the tooltip is the base here, so the prior (100%) needs little weight
                perCast = tooltip * ((n * mean + k * 100) / (n + k)) / 100
                conf = math.max(conf, n / (n + k))
            end
        end
        if unit ~= "player" then perCast = perCast * ns.Mitigation:OwnHitFactor(rec.spellID, unit) end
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
            if not stamped[name] then stamped[name] = true; ns.store.npcSeen[name] = time() end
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
            enemyPlayer and rec.spellID and rec.src.name and ("plr:" .. ns.Units:PlayerKey(rec.src.name) .. ":" .. rec.spellID) or nil,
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

--- Our spell's expected hit on `unit` (no cast record: on-next-swing abilities, the next Auto Shot).
function ns.OwnSpellEstimate(spellID, unit)
    return estimate({ unit = "player", spellID = spellID, friendly = true }, unit or "target")
end

ns.Estimator:Register({
    name = "casts",
    Collect = function(_, unit, ctx, out)
        for _, rec in ns.Casts:Pending() do
            if hits(rec, unit) and not (rec.unit == "player" and rec.friendly and not ns.db.showMyCasts) then
                local amount, conf, air, spacer, airFade = estimate(rec, unit)
                if unit == "player" or ns.Units:IsPet(unit) then amount = amount * ctx.factor end
                local label = rec.name or (rec.friendly and "Cast" or "Enemy cast")
                local r, g, b, a, icon = ns.Colors:ForCast(rec)
                local kind = rec.friendly and "outgoing" or "cast"
                -- in flight: the overlay pins it where HP was when it left, so other damage moving the HP
                -- edge doesn't slide it. Casts: once finished. Channels: each fired missile until it lands;
                -- the missiles still to fire keep following HP.
                if spacer and spacer > 0 and air and air > 0 then
                    local sp = ns.Estimator:Segment(out, spacer, conf, "spacer", label, 0, 0, 0, 0)
                    if sp then sp.spacer, sp.lock = true, true end
                end
                if air and air > 0 then
                    local aseg = ns.Estimator:Segment(out, air, conf, kind, label, r, g, b, a, icon)
                    if aseg then
                        aseg.lock = true
                        if airFade then aseg.fadeKey, aseg.fadeStart, aseg.fadeDur = airFade.key, airFade.start, airFade.dur end
                    end
                end
                local seg = ns.Estimator:Segment(out, amount, conf, kind, label, r, g, b, a, icon)
                if seg and not rec.channel then
                    seg.lock = not ns.Casts:IsCasting(rec)
                    if seg.lock then seg.pinKey = rec end
                    if seg.lock and rec.hitT then
                        -- hit seen: fade out completely over hitLinger (the segment drops when that ends),
                        -- so it is gone only after the HP bar has moved
                        rec.hitKey = rec.hitKey or {}
                        seg.fadeKey, seg.fadeStart = rec.hitKey, rec.hitT
                        seg.fadeDur, seg.fadeTo = math.max(0.05, ns.db.hitLinger or 0.05), 0
                    elseif seg.lock and rec.landedT then
                        -- in flight: dim a little over the expected flight (learned for this distance, else the cap)
                        local fly = ns.Casts:TravelOf(rec.spellID, rec.band) or ns.db.travelTime or 1
                        seg.fadeKey, seg.fadeStart, seg.fadeDur = rec, rec.landedT, math.max(0.05, fly)
                    end
                end
            end
        end
    end,
})
