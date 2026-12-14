-- Provider: auto-attacks from hostile mobs on the player — the NEXT SWING of each attacking mob.
-- No combat log, so swings can't be seen. Per-hit size comes from C_DamageMeter learning
-- (Source/DamageMeter.lua) or a prior. In instance combat mob names are secret, so the
-- zone+classification key is what usually matches there.
local _, ns = ...

local SWING = 2.0

-- Caster mobs (user 12-09; Deadmines log: a Defias Evoker casting every ~10 s from range showed melee between its
-- casts). A mob that HARDCASTS (cast bar or channel: UNIT_SPELLCAST_START) is a caster for the rest of the fight:
-- its melee shows only while it is within 10 yd of us (CheckInteractDistance; unreadable = assumed at range), and
-- never while it casts or for half a swing after (a hardcast restarts the swing timer). Instant casts change nothing.
local hardcaster, castStop = {}, {} -- [nameplate token] = true / last cast end time
local function isPlate(unit) return type(unit) == "string" and unit:find("^nameplate") ~= nil end
for _, ev in ipairs({ "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_CHANNEL_START" }) do
    ns:On(ev, function(unit) if isPlate(unit) then hardcaster[unit], castStop[unit] = true, nil end end)
end
for _, ev in ipairs({ "UNIT_SPELLCAST_STOP", "UNIT_SPELLCAST_CHANNEL_STOP", "UNIT_SPELLCAST_INTERRUPTED" }) do
    ns:On(ev, function(unit) if isPlate(unit) then castStop[unit] = GetTime() end end)
end
-- a cast bar's end even if STOP doesn't come (instants: only when a hardcast was running)
ns:On("UNIT_SPELLCAST_SUCCEEDED", function(unit)
    if isPlate(unit) and hardcaster[unit] and not castStop[unit] then castStop[unit] = GetTime() end
end)
ns:On("NAME_PLATE_UNIT_REMOVED", function(unit) hardcaster[unit], castStop[unit] = nil, nil end)
ns:On("PLAYER_REGEN_ENABLED", function() wipe(hardcaster); wipe(castStop) end)

local function near(unit) return ns.Range:Near(unit) end

-- Hold (log 12-13 BG, druid): an attacker's next swing blinked on/off every ~0.3 s on our bar as its target/plate
-- read flipped. Once seen attacking, a unit keeps its row for HOLD s unless it is dead or gone.
local HOLD = 1.0
local lastAttack = {} -- [victim][unit token] = time last seen attacking
ns:On("PLAYER_REGEN_ENABLED", function() for _, m in pairs(lastAttack) do wipe(m) end end)
local function attacksHeld(unit, victim, attacking)
    local m = lastAttack[victim]
    if not m then m = {}; lastAttack[victim] = m end
    if attacking then m[unit] = GetTime(); return true end
    local t = m[unit]
    if not t then return false end
    if GetTime() - t > HOLD or ns.Secret.Bool(UnitIsDeadOrGhost(unit)) == true then m[unit] = nil; return false end
    return true
end

--- Is mob `unit` busy casting rather than swinging (now)?
local function casterBusy(unit, casting)
    if casting[unit] then return true end
    if not hardcaster[unit] then return false end
    local stop = castStop[unit]
    if stop and GetTime() - stop < SWING / 2 then return true end
    return near(unit) ~= true
end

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
        for _, np in ipairs(ns.Units:AttackerUnits()) do
            local caster = casterBusy(np, casting)
            local src = not caster and ns.Units:IsEnemySource(np) and attacksHeld(np, unit, attacks(np, unit)) and ns.Units:Describe(np)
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
