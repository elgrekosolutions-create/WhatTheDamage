-- OwnDots: our DoTs on the target, tracked from OUR CASTS instead of auras.
-- Aura reads are refused in combat everywhere ("Auras cannot be accessed when secret while
-- tainted"), but our own UNIT_SPELLCAST_SUCCEEDED spell IDs are readable. When a spell whose
-- tooltip says "... damage over N sec" lands on our hostile target, we start an N-second timer.
local _, ns = ...

local OwnDots = {}
ns.OwnDots = OwnDots

-- [key] = { spellID, name, icon, expires, guid }, key = "<mob GUID>:<spellID>".
-- Per mob, so DoTs on the mob you just left survive a target change (and show on its nameplate).
-- Mob GUID unreadable (secret, e.g. instance combat): tied to the mob's NAMEPLATE FRAME instead (frames
-- compare fine), key "plate:<frame>:<spellID>"; dropped when that plate goes away (it gets reused).
-- Neither: key "?:<spellID>", bound to the current target and dropped on target change.

local function keyOf(guid, spellID, plate)
    return (guid or (plate and ("plate:" .. tostring(plate))) or "?") .. ":" .. spellID
end

local function targetGUID()
    return ns.Secret.Str(UnitGUID("target"))
end

--- Is DoT `d` on `unit`? By GUID when both are readable, else by nameplate frame, else (no mob tie at
--- all) only on the target.
local function isOn(d, unit, guid)
    if d.guid then
        if guid then return d.guid == guid end
        -- this unit's GUID is secret: fall through to the plate
    end
    if d.plate then
        local p = ns.Units:PlateOf(unit)
        if unit == "target" and not p then return false end
        return p ~= nil and p == d.plate
    end
    return not d.guid and unit == "target"
end

-- the shared own-effect store (Track/OwnEffects); `dots` = its table, for the DoT-only logic below
local store = ns.OwnEffects.New("owndot", isOn)
local dots = store.items

ns:On("ID_CAST_LANDED", function(rec)
    if rec.unit ~= "player" or not rec.spellID then return end
    -- on whoever the cast went to (mouseover / focus DoTs too), else our target
    if not rec.destGUID and not rec.destPlate and rec.targetsTarget ~= true then return end
    local parts = ns.Priors:OwnSpellParts(rec.spellID)
    -- class quirks: a finisher DoT's amount and length depend on the combo points spent (Classes/Rogue)
    local cTotal, cOver = ns.Classes:Call("DotParts", rec.spellID)
    if cTotal then parts = { dot = cTotal, over = cOver } end
    if not (parts and parts.dot and parts.over) then return end
    local applied = GetTime() + ns.Util.Latency()
    -- Early reapplication (classic-style): the DoT restarts with full duration and a new tick
    -- timer; the old application's unticked damage is lost. Keep the old one in `prev` so a
    -- resisted recast restores it instead of wiping a DoT that is still ticking.
    -- (a cast pinned to a plate keeps it even if the target changed meanwhile)
    local guid = rec.destGUID or (not rec.destPlate and targetGUID()) or nil
    local plate = rec.destPlate or (rec.targetsTarget and ns.Units:PlateOf("target")) or nil
    local key = keyOf(guid, rec.spellID, plate)
    local old = dots[key]
    if old and old.expires <= GetTime() then old = nil end
    if old then old.prev = nil end -- only one level of history
    dots[key] = {
        key = key,
        spellID = rec.spellID, name = rec.name, icon = rec.icon, origin = "mine",
        castT = GetTime(), applied = applied, applied0 = applied, expires = applied + parts.over,
        over = parts.over, total = cTotal, melee = ns.Timing:IsMeleeSpell(rec.spellID),
        landAt = GetTime() + ns.Timing:Flight(rec), resultKind = ns.Timing:ResultKind(rec.spellID),
        interval = ns.Priors:TickInterval(rec.spellID), guid = guid, plate = plate,
        prev = old,
    }
    if old then ns.Log:Debug("owndot", "refreshed", rec.name, string.format("%.1fs early", old.expires - GetTime())) end
    ns.Log:Debug("owndot", "applied", rec.name, rec.spellID, "for", parts.over)
    ns:Fire("ID_OWN_AURA_APPLIED", ns.OwnDots, key, rec.spellID, "target", guid)
end)

ns:On("PLAYER_TARGET_CHANGED", function()
    -- DoTs on a known mob stay (they keep ticking there); ones we couldn't tie to a mob can't follow it
    for key, d in pairs(dots) do
        if not d.guid and not d.plate then dots[key] = nil end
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
-- Silence detection: target health is secret, but UNIT_HEALTH still FIRES. Each of our ticks moves
-- the target's HP, so a due tick with no health event around it didn't happen. MISSES_TO_DROP
-- silent ticks in a row -> the DoT is gone (dispel, purge, immune). Busy targets never look
-- silent, so this only catches it when nobody else is hitting at that instant: false drops need
-- nothing at all to change the HP twice in a row exactly when a tick was due.
local WITNESS_WINDOW = 0.2
local MISSES_TO_DROP = 2
ns:On("UNIT_HEALTH", function(unit)
    if unit ~= "target" then return end
    local now = GetTime()
    local tguid = targetGUID()
    local match, matchDelta, matches = nil, nil, 0
    for _, d in pairs(dots) do
        if isOn(d, "target", tguid) then
        local k = math.floor((now - d.applied) / d.interval + 0.5)
        if k >= 1 and now < d.expires + SYNC_WINDOW then
            local delta = now - (d.applied + k * d.interval)
            if math.abs(delta) <= SYNC_WINDOW then
                matches = matches + 1
                match, matchDelta = d, delta
            end
        end
        end
    end
    -- tick witness: any health change near a predicted tick counts as "that tick happened"
    for _, d in pairs(dots) do
        if isOn(d, "target", tguid) then
            local k = math.floor((now - d.applied) / d.interval + 0.5)
            if k >= 1 and math.abs(now - (d.applied + k * d.interval)) <= WITNESS_WINDOW then
                d.hits = d.hits or {}
                d.hits[k] = true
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

-- Melee DoTs (Garrote, Rend): our auto-attack swings in the same moment, so a MISS can't be timed apart from
-- the DoT's own. The target's aura list is secret in combat (log 12-07), but UNIT_AURA still fires with an
-- addition: an aura added on that unit within the measured delay (Track/Timing "melee:aura") = the DoT landed,
-- misses around it were the swing. A miss with no addition yet: decided when that window ends.
local function auraWait() return (ns.Timing:Window("melee:aura")) end
local auraAdded = ns.Timing.AuraAdded

ns:On("UNIT_AURA", function(unit, info)
    if unit ~= "target" and not unit:find("^nameplate%d") then return end
    if not auraAdded(info) then return end
    local now = GetTime()
    local tguid = unit == "target" and targetGUID() or nil
    for _, d in pairs(dots) do
        if d.melee and not d.auraSeen and now - d.castT <= auraWait() and isOn(d, unit, tguid) then
            d.auraSeen = true
            ns.Log:Debug("owndot", "aura added on", unit, "->", d.name, "landed")
        end
    end
end)

--- A cast of ours missed / was resisted / target immune: that DoT never got applied.
--- `key` comes from Recent().
function OwnDots:Cancel(key, decided)
    local d = dots[key]
    if not d then return end
    if d.melee and not decided then
        if d.auraSeen then
            ns.Log:Info("owndot", "miss ignored: aura added after", d.name, "(our swing missed)")
            return
        end
        -- wait for the aura: a swing miss can come before the client adds the debuff
        if d.missWait then return end
        d.missWait = true
        local wait = math.max(0, d.castT + auraWait() - GetTime())
        C_Timer.After(wait, function()
            if dots[key] ~= d then return end
            d.missWait = nil
            if d.auraSeen then
                ns.Log:Info("owndot", "miss ignored: aura added after", d.name, "(our swing missed)")
            else
                OwnDots:Cancel(key, true)
            end
        end)
        return
    end
    -- ground effects (Consecration) can't miss as a whole: a miss next to the cast was another attack
    if ns.Priors:IsArea(d.spellID) then return end
    -- a resisted REFRESH: the previous application is still ticking -> restore it
    local prev = d.prev
    if prev and prev.expires > GetTime() then
        dots[key] = prev
        ns.Log:Info("owndot", "refresh missed, previous application kept", d.name, d.spellID)
    else
        dots[key] = nil
        ns.Log:Info("owndot", "cancelled (miss)", d.name, d.spellID)
    end
end

local function checkSilence()
    if not ns.db.dotSilence or next(dots) == nil then return end
    local now = GetTime()
    local tguid = targetGUID()
    local alive = UnitExists("target") and not ns.Secret.Bool(UnitIsDeadOrGhost("target"))
    for key, d in pairs(dots) do
        local due = math.floor((now - WITNESS_WINDOW - d.applied) / d.interval)
        if due > (d.checkedK or 0) then
            -- only judge ticks we could have seen: the DoT's mob is our live target
            local watching = alive and (d.guid ~= nil or d.plate ~= nil) and isOn(d, "target", tguid)
            for k = (d.checkedK or 0) + 1, due do
                if d.applied + k * d.interval > d.expires + 0.01 then break end
                if not watching then
                    d.silent = 0
                elseif d.hits and d.hits[k] then
                    d.silent = 0
                else
                    d.silent = (d.silent or 0) + 1
                end
            end
            d.checkedK = due
            if (d.silent or 0) >= MISSES_TO_DROP then
                OwnDots:Remove(key, "no health change at " .. MISSES_TO_DROP .. " ticks")
            end
        end
    end
end
ns:On("ID_LOGIN", function() ns.Util.Ticker("owndots:silence", 0.1, checkSilence) end)

--- A DoT a talent puts on our target without a cast of its own (Ignite, Deep Wounds, Lacerating Strikes):
--- `total` damage over `over` s, a tick every `interval` s. roll = true: an active one keeps its unticked damage
--- and restarts with the sum (Classic Ignite style), else the new one replaces it.
function OwnDots:AddEffect(spellID, name, total, over, interval, roll)
    if not (total and total > 0 and over and over > 0) or not UnitExists("target") then return end
    local guid = targetGUID()
    local plate = ns.Units:PlateOf("target")
    local key = keyOf(guid, spellID, plate)
    local now = GetTime()
    local old = dots[key]
    if roll and old and old.expires > now and old.total then
        local n = math.max(1, math.floor(old.over / old.interval))
        total = total + old.total * ns.Util.RemainingTicks(old.applied, old.interval, n, now) / n
    end
    local icon = C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(spellID) or nil
    dots[key] = {
        key = key, spellID = spellID, name = name, icon = icon, origin = "mine", effect = true,
        castT = now, applied = now, applied0 = now, expires = now + over, over = over, total = total,
        interval = interval or 3, landAt = now, guid = guid, plate = plate,
    }
    ns.Log:Debug("owndot", "effect", name, string.format("%.0f over %ds", total, over))
    return dots[key]
end

--- Our DoT was removed early (seen by AuraDelta: dispel / purge / death of the effect).
function OwnDots:Remove(key, why) store:Remove(key, why) end

--- Most recently cast own DoT within `window` seconds (to match a miss report to it).
--- Physical DoT (Rend, Garrote): can be dodged/parried/blocked. `key` comes from Recent().
function OwnDots:IsPhysical(key)
    local d = dots[key]
    return d ~= nil and ns.Priors:SchoolOf(d.spellID) == "Physical"
end

-- A miss report belongs to our DoT when it comes between the cast and its expected landing (flight, learned per
-- distance: Track/Timing:Flight) + the measured server reply window (Timing "melee:result" / "spell:result").
-- Replaces one fixed 0.8 s for every spell (too long point blank, too short for long flights; user 12-07).
function OwnDots:Recent()
    local best
    local now = GetTime()
    for key, d in pairs(dots) do
        local untilT = (d.landAt or d.castT) + ns.Timing:Window(d.resultKind or "spell:result")
        if now >= d.castT and now <= untilT and (not best or d.castT > dots[best].castT) then best = key end
    end
    return best
end

--- Active own DoTs on `unit` (target or a nameplate), oldest first. A dead unit's DoTs are over.
function OwnDots:On(unit) return store:On(unit, true) end

function OwnDots:OnTarget() return self:On("target") end

--- Does `unit` have any of our DoTs? (decides which enemy nameplates get an overlay)
function OwnDots:Has(unit) return store:Has(unit, function(d) return d.guid ~= nil or d.plate ~= nil end) end

-- a plate that went away gets reused for another mob: DoTs tied only to it can't be found again
ns:On("NAME_PLATE_UNIT_REMOVED", function()
    C_Timer.After(0, function()
        local live = {}
        for np in pairs(ns.Units:Nameplates()) do
            local p = ns.Units:PlateOf(np)
            if p then live[p] = true end
        end
        for key, d in pairs(dots) do
            if d.plate and not d.guid and not live[d.plate] then dots[key] = nil end
        end
    end)
end)
