-- Provider: auto-attacks from hostile mobs on the player — the NEXT SWING of each attacking mob.
-- No combat log, so swings can't be seen. Per-hit size comes from C_DamageMeter learning
-- (Source/DamageMeter.lua) or a prior. In instance combat mob names are secret, so the
-- zone+classification key is what usually matches there.
local _, ns = ...

local SWING = 2.0
local CASTER_GRACE = 6 -- a mob that cast within this many seconds is casting, not meleeing

local function attacksMe(unit)
    local S = ns.Secret
    local toMe = S.Bool(UnitIsUnit(unit .. "target", "player"))
    if toMe ~= nil then return toMe end
    local threat = S.Num(UnitThreatSituation("player", unit))
    if threat ~= nil then return threat >= 2 end
    -- nothing readable: optional assumption (good solo/tanking, overestimates in groups)
    local inCombat = S.Bool(UnitAffectingCombat(unit))
    return ns.db.assumeMobsAttackMe and inCombat ~= false and InCombatLockdown()
end

ns.Estimator:Register({
    name = "melee",
    Collect = function(_, unit, ctx, out)
        if unit ~= "player" or not ns.db.includeMelee then return end
        local casting = ns.Casts:Active()
        for np in pairs(ns.Units:Nameplates()) do
            local since = ns.Casts:SinceLastCast(np)
            local caster = casting[np] or (since and since < CASTER_GRACE)
            if not caster and ns.Units:IsEnemySource(np) and attacksMe(np) then
                local src = ns.Units:Describe(np)
                local keys = {
                    src.name and ("melee:name:" .. src.name),
                    ns.Samples:ZoneMeleeKey(src.classification),
                }
                local prior = ns.Priors:Estimate("melee", src.level, src.classification)
                local perHit, conf = ns.Samples:ExpectedFirst(keys, prior)
                -- the NEXT auto-attack; rate assumes the default swing (real speed is secret in combat)
                local hit = perHit * ctx.factor
                local r, g, b, a = ns.Colors:ForMelee()
                ns.Estimator:Segment(out, hit, conf, "melee", src.name or "Melee", r, g, b, a, nil, hit / SWING)
            end
        end
    end,
})
