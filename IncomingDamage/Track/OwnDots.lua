-- OwnDots: our DoTs on the target, tracked from OUR CASTS instead of auras.
-- Aura reads are refused in combat everywhere ("Auras cannot be accessed when secret while
-- tainted"), but our own UNIT_SPELLCAST_SUCCEEDED spell IDs are readable. When a spell whose
-- tooltip says "... damage over N sec" lands on our hostile target, we start an N-second timer.
local _, ns = ...

local OwnDots = {}
ns.OwnDots = OwnDots

local dots = {}  -- [spellID] = { spellID, name, icon, expires, guid }

local function targetGUID()
    return ns.Secret.Str(UnitGUID("target"))
end

--- One-way latency in seconds: the aura is applied this long after our cast finishes client-side.
local function latency()
    if not GetNetStats then return 0.1 end
    local _, _, home, world = GetNetStats()
    local ms = math.max(ns.Secret.Num(home) or 0, ns.Secret.Num(world) or 0)
    return math.min(ms, 500) / 1000
end

ns:On("ID_CAST_LANDED", function(rec)
    if rec.unit ~= "player" or not rec.spellID or rec.targetsTarget ~= true then return end
    local parts = ns.Priors:OwnSpellParts(rec.spellID)
    if not (parts and parts.dot and parts.over) then return end
    local applied = GetTime() + latency()
    -- Early reapplication (classic-style): the DoT restarts with full duration and a new tick
    -- timer; the old application's unticked damage is lost. Keep the old one in `prev` so a
    -- resisted recast restores it instead of wiping a DoT that is still ticking.
    local old = dots[rec.spellID]
    if old and old.expires <= GetTime() then old = nil end
    if old then old.prev = nil end -- only one level of history
    dots[rec.spellID] = {
        spellID = rec.spellID, name = rec.name, icon = rec.icon, origin = "mine",
        castT = GetTime(), applied = applied, applied0 = applied, expires = applied + parts.over,
        over = parts.over, interval = ns.Priors:TickInterval(rec.spellID), guid = targetGUID(),
        prev = old,
    }
    if old then ns.Log:Debug("owndot", "refreshed", rec.name, string.format("%.1fs early", old.expires - GetTime())) end
    ns.Log:Debug("owndot", "applied", rec.name, rec.spellID, "for", parts.over)
end)

ns:On("PLAYER_TARGET_CHANGED", function()
    local guid = targetGUID()
    for id, d in pairs(dots) do
        -- keep only if we can prove it's the same mob (GUIDs readable and equal)
        if not (guid and d.guid and guid == d.guid) then dots[id] = nil end
    end
end)

--- Tick re-sync: a target health change within SYNC_WINDOW of a predicted tick IS that tick.
--- Shift the DoT's phase so later ticks line up with the real ones (the segment then drops on the
--- same frame the target's HP does). Other damage far from a tick time is ignored.
--- Tight on purpose: in PvP many DoTs (ours, allies', enemies') make the target's HP change
--- constantly, and each of those is a chance to mis-sync.
---   * only health changes within SYNC_WINDOW of one of our predicted ticks count
---   * if that window matches more than one of our DoTs, it's ambiguous -> no change
---   * each match moves the phase only SYNC_GAIN of the way (one stray hit can't yank it)
---   * total drift from the original schedule is capped at MAX_DRIFT
local SYNC_WINDOW = 0.25
local SYNC_GAIN = 0.5
local MAX_DRIFT = 0.4
ns:On("UNIT_HEALTH", function(unit)
    if unit ~= "target" then return end
    local now = GetTime()
    local match, matchDelta, matches = nil, nil, 0
    for _, d in pairs(dots) do
        local k = math.floor((now - d.applied) / d.interval + 0.5)
        if k >= 1 and now < d.expires + SYNC_WINDOW then
            local delta = now - (d.applied + k * d.interval)
            if math.abs(delta) <= SYNC_WINDOW then
                matches = matches + 1
                match, matchDelta = d, delta
            end
        end
    end
    if matches ~= 1 or matchDelta == 0 then return end
    local d = match
    local shift = matchDelta * SYNC_GAIN
    local drift = (d.applied + shift) - d.applied0
    if drift > MAX_DRIFT then shift = d.applied0 + MAX_DRIFT - d.applied end
    if drift < -MAX_DRIFT then shift = d.applied0 - MAX_DRIFT - d.applied end
    d.applied = d.applied + shift
    d.expires = d.expires + shift
end)

--- A cast of ours missed / was resisted / target immune: that DoT never got applied.
function OwnDots:Cancel(spellID)
    local d = dots[spellID]
    if not d then return end
    -- a resisted REFRESH: the previous application is still ticking -> restore it
    local prev = d.prev
    if prev and prev.expires > GetTime() then
        dots[spellID] = prev
        ns.Log:Info("owndot", "refresh missed, previous application kept", d.name, spellID)
    else
        dots[spellID] = nil
        ns.Log:Info("owndot", "cancelled (miss)", d.name, spellID)
    end
end

--- Most recently cast own DoT within `window` seconds (to match a miss report to it).
function OwnDots:Recent(window)
    local best
    local now = GetTime()
    for id, d in pairs(dots) do
        if now - d.castT <= window and (not best or d.castT > dots[best].castT) then best = id end
    end
    return best
end

--- Active own DoTs on the current target.
function OwnDots:OnTarget()
    local out = {}
    if not UnitExists("target") or ns.Secret.Bool(UnitIsDeadOrGhost("target")) then
        wipe(dots)
        return out
    end
    local now = GetTime()
    for id, d in pairs(dots) do
        if d.expires <= now then dots[id] = nil else out[#out + 1] = d end
    end
    return out
end
