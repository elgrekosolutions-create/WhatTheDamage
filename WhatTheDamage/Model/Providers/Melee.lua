-- Provider: auto-attacks from hostile mobs on the player — the NEXT SWING of each attacking mob.
-- No combat log, so swings can't be seen. Per-hit size comes from C_DamageMeter learning
-- (Source/DamageMeter.lua) or a prior. In instance combat mob names are secret, so the
-- zone+classification key is what usually matches there.
local _, ns = ...

local SWING = 2.0
local CASTER_GRACE = 6 -- a mob that cast within this many seconds is casting, not meleeing

local plates = {} -- reused: nameplate tokens in a stable order (pairs order shuffles segments)

--- Is mob `unit` meleeing `victim` (player or a pet)?
local function attacks(unit, victim)
    local S = ns.Secret
    local toVictim = S.Bool(UnitIsUnit(unit .. "target", victim))
    if toVictim ~= nil then return toVictim end
    local threat = S.Num(UnitThreatSituation(victim, unit))
    if threat ~= nil then return threat >= 2 end
    if victim ~= "player" then return false end
    -- nothing readable: optional assumption (good solo/tanking, overestimates in groups)
    local inCombat = S.Bool(UnitAffectingCombat(unit))
    return ns.db.assumeMobsAttackMe and inCombat ~= false and InCombatLockdown()
end

ns.Estimator:Register({
    name = "melee",
    Collect = function(_, unit, ctx, out)
        local isPet = ns.Units:IsPet(unit)
        if (unit ~= "player" and not isPet) or not ns.Show("enemies", "autos") then return end
        local casting = ns.Casts:Active()
        wipe(plates)
        for np in pairs(ns.Units:Nameplates()) do plates[#plates + 1] = np end
        table.sort(plates)
        for _, np in ipairs(plates) do
            local since = ns.Casts:SinceLastCast(np)
            local caster = casting[np] or (since and since < CASTER_GRACE)
            local src = not caster and ns.Units:IsEnemySource(np) and attacks(np, unit) and ns.Units:Describe(np)
            -- enemy players with learned data: their next hit comes from Providers/Players (not mob melee)
            if src and src.isPlayer and ns.Show("enemies", "casts") and ns.PlayerHits
                and ns.PlayerHits:Next("enemy", ns.Util.FullName(np) or src.name, src.class, src.level) then
                src = nil
            end
            if src then
                local keys = {
                    src.name and ("melee:name:" .. src.name),
                    ns.Samples:ZoneMeleeKey(src.classification),
                }
                local prior = ns.Priors:Estimate("melee", src.level, src.classification)
                local perHit, conf = ns.Samples:ExpectedFirst(keys, prior)
                local _, e = ns.Samples:FirstWithData(keys)
                -- player only: a pet's armor can't be read, so pets get the value as learned on players
                if e and not isPet then perHit = perHit * ns.Mitigation:DefenseAdjust(e, src.level) end
                -- the NEXT auto-attack; rate assumes the default swing (real speed is secret in combat)
                local hit = perHit * ctx.factor
                local r, g, b, a = ns.Colors:ForMelee()
                ns.Estimator:Segment(out, hit, conf, "melee", src.name or "Melee", r, g, b, a, nil, hit / SWING)
            end
        end
    end,
})
