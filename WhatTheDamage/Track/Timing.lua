-- Timing: how long after OUR cast its result reaches the client, measured instead of guessed.
-- Every "wait for the result of our cast" window in the addon asks here (`Timing:Window(kind)`).
--
-- Anchor: our UNIT_SPELLCAST_SUCCEEDED. For instants it fires in the same frame as SENT (log 12-07: 0 ms), i.e.
-- client-side: the debuff and the hit/miss report come back about one round trip later (ping x 1.5 prior).
-- (SENT -> SUCCEEDED is measured too.)
--
-- Kinds (seconds after our SUCCEEDED, instant melee-range spells only):
--   melee:aura    first UNIT_AURA addition on the target (Garrote's debuff)
--   melee:result  first UNIT_COMBAT on the target (our hit / miss / dodge; may be an auto swing: noise)
--   sent:success  UNIT_SPELLCAST_SENT -> SUCCEEDED (round trip, compared with GetNetStats)
-- Window = current ping + the WORST delay measured, capped at 1.5x the median (user 12-07), once MIN_SAMPLES exist; before that a prior
-- of 200 ms (user 12-07; ping + 50% was too short for hit reports). Measured values are saved (WhatTheDamageDB.timing) and a
-- summary per fight goes to the log ("timing" lines) so the numbers can be checked against real logs.
local _, ns = ...

local Timing = {}
ns.Timing = Timing

local KEEP = 40             -- measurements kept per kind
local MIN_SAMPLES = 5
local MAX_DELAY = 1.5       -- anything later is not the cast's result
local MAX_WINDOW = 1.0
local EARLY = 0.3          -- a ranged result may come this much before the expected landing (flight jitter)
local MIN_WINDOW = 0.05     -- never shorter, measured or not (user 12-07)
local PRIOR_WINDOW = 0.2   -- before 5 measurements (user 12-07; log 12-07: hit reports came 110-160 ms after SUCCEEDED)

local flying = nil        -- our last spell with a real flight: { t, flight, id, name } (launch vs impact)
local spellPending = nil  -- last ranged/hitscan spell of ours: { landAt, id }
local pending = nil         -- last instant melee cast: { t, id, aura, result }
local sentT = nil
local fightNew = {}         -- kind -> measurements this fight (log summary)

local function store()
    local db = ns.store
    if not db then return nil end
    db.timing = db.timing or {}
    return db.timing
end

--- Instant melee-range spell of ours (Garrote, Sinister Strike, Rend): no cast time, range <= 5 yd.
-- melee-range spells report maxRange 0 or 5 (log 12-07: requiring > 0 missed Garrote, so no melee timing was
-- measured and its DoT was cancelled by the next swing miss). The values are logged once per spell to check.
local meleeLogged = {}
function Timing:IsMeleeSpell(id)
    local info = id and C_Spell and C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(id)
    if not info then return false end
    local r = ns.Secret.Num(info.maxRange)
    local ct = ns.Secret.Num(info.castTime) or 0
    -- harmful only: self buffs (Stealth, Slice and Dice) have range 0 too
    local harmful = C_Spell.IsSpellHarmful and ns.Secret.Bool(C_Spell.IsSpellHarmful(id))
    local melee = r ~= nil and r <= 5 and ct == 0 and harmful ~= false
    if not meleeLogged[id] then
        meleeLogged[id] = true
        ns.Log:Info("timing", "spell", id, ns.Secret.Str(info.name) or "?", "maxRange=" .. tostring(r),
            "castTime=" .. tostring(ct), "melee=" .. tostring(melee))
    end
    return melee
end

--- Record one measured delay for `kind`.
function Timing:Note(kind, delay)
    if not delay or delay < 0 or delay > MAX_DELAY then return end
    local s = store()
    if not s then return end
    local e = s[kind] or { r = {}, i = 0 }
    s[kind] = e
    e.i = e.i % KEEP + 1
    e.r[e.i] = delay
    local f = fightNew[kind] or {}
    fightNew[kind] = f
    f[#f + 1] = delay
end

local function sorted(kind)
    local s = store()
    local e = s and s[kind]
    if not e then return {} end
    local t = {}
    for _, v in pairs(e.r) do t[#t + 1] = v end
    table.sort(t)
    return t
end

local function pct(t, p)
    if #t == 0 then return nil end
    return t[math.max(1, math.min(#t, math.ceil(#t * p)))]
end

--- Typical delay (median) for `kind`, or nil before MIN_SAMPLES.
function Timing:Expected(kind)
    local t = sorted(kind)
    if #t < MIN_SAMPLES then return nil end
    return pct(t, 0.5)
end

--- How long to wait for a result of `kind`: ping + the worst measured delay, else the 200 ms prior.
function Timing:Window(kind)
    local t = sorted(kind)
    local w
    if #t >= MIN_SAMPLES then
        -- worst case, capped at 1.5x the typical (median) delay: one stray late reading (an auto swing) can't
        -- stretch the window (user 12-07)
        -- typical = median of the LATE readings only: most results arrive by the expected time and are stored
        -- as 0, which made the median 0 and pinned the window at its 50 ms floor (log 12-08: worst 445 ms)
        local late = {}
        for _, v in ipairs(t) do if v > 0 then late[#late + 1] = v end end
        local typical = #late > 0 and pct(late, 0.5) or 0
        w = ns.Util.Latency() + math.min(t[#t], 1.5 * typical)
    else
        w = PRIOR_WINDOW
    end
    return math.max(MIN_WINDOW, math.min(MAX_WINDOW, w)), #t
end

------------------------------------------------------------------ measuring

ns:On("UNIT_SPELLCAST_SENT", function(unit)
    if unit == "player" then sentT = GetTime() end
end)

ns:On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellID)
    if unit ~= "player" then return end
    local now = GetTime()
    if sentT and now - sentT <= MAX_DELAY then Timing:Note("sent:success", now - sentT) end
    sentT = nil
    local id = ns.Secret.Num(spellID)
    if id and Timing:IsMeleeSpell(id) and UnitExists("target") then
        -- a DoT-only spell (Garrote) has no hit report of its own: the first target UNIT_COMBAT after it is an
        -- auto swing (log 12-07: 424 ms), so it is not a "melee:result" measurement
        local parts = ns.Priors:OwnSpellParts(id)
        local direct = not parts or (parts.direct or 0) > 0 or ns.Priors:IsWeaponBased(id)
        pending = { t = now, id = id, result = not direct or nil }
    end
end)

local function auraAdded(info)
    if type(info) ~= "table" or ns.Secret.Is(info) then return true end
    local a = info.addedAuras
    if ns.Secret.Is(a) or a ~= nil then return true end
    return ns.Secret.Bool(info.isFullUpdate) == true
end
Timing.AuraAdded = auraAdded

ns:On("UNIT_AURA", function(unit, info)
    if unit ~= "target" or not pending or pending.aura then return end
    if not auraAdded(info) then return end
    pending.aura = true
    Timing:Note("melee:aura", GetTime() - pending.t)
end)

ns:On("UNIT_COMBAT", function(unit)
    if unit ~= "target" or not pending or pending.result then return end
    pending.result = true
    Timing:Note("melee:result", GetTime() - pending.t)
end)

ns:On("PLAYER_TARGET_CHANGED", function() pending, spellPending, flying = nil, nil, nil end)

------------------------------------------------------------------ ranged spells: flight + reply

--- Expected flight (s) of our cast `rec` to its target: 0 for melee and hitscan spells (Data/SpellSpeed),
--- else the learned flight for its distance band (Casts:TravelOf), else 0 (unknown: reply window only).
function Timing:Flight(rec)
    local id = rec and rec.spellID
    if not id or self:IsMeleeSpell(id) then return 0 end
    if ns.SpellSpeed and ns.SpellSpeed.hitscan[id] then return 0 end
    return ns.Casts:TravelOf(id, rec.band) or 0
end

--- Kind of reply window for our spell `id` ("melee:result" / "spell:result").
function Timing:ResultKind(id) return self:IsMeleeSpell(id) and "melee:result" or "spell:result" end

-- "spell:result" = target UNIT_COMBAT after our ranged/hitscan spell's EXPECTED LANDING (flight taken out), so
-- flight and server reply are measured apart. Only spells with a direct hit (a DoT-only spell's first report
-- is someone else's); a report earlier than the landing (flight overestimated) counts as 0.
ns:On("ID_CAST_LANDED", function(rec)
    if rec.unit ~= "player" or not rec.spellID or rec.targetsTarget ~= true then return end
    local id = rec.spellID
    if Timing:IsMeleeSpell(id) then return end
    local harmful = C_Spell and C_Spell.IsSpellHarmful and ns.Secret.Bool(C_Spell.IsSpellHarmful(id))
    if harmful ~= true then return end
    local parts = ns.Priors:OwnSpellParts(id)
    if not parts or (parts.direct or 0) <= 0 then return end
    local flight = Timing:Flight(rec)
    spellPending = { landAt = GetTime() + flight, id = id }
    if flight >= 0.4 then flying = { t = GetTime(), flight = flight, id = id, name = rec.name } end
end)

-- QUESTION (user 12-07): the hit roll happens when the cast completes; does the MISS/RESIST report reach us then,
-- or when the projectile lands? Every avoid report on the target while one of our real flights is in the air is
-- logged against both anchors. Reports near "cast end" = at launch; near "landing" = at impact.
local AVOID = { MISS = true, RESIST = true, IMMUNE = true, EVADE = true, DODGE = true, PARRY = true, REFLECT = true }
ns:On("UNIT_COMBAT", function(unit, action)
    if unit ~= "target" or not flying then return end
    local now = GetTime()
    if now - flying.t > flying.flight + MAX_DELAY then flying = nil return end
    action = ns.Secret.Str(action)
    if not action or not AVOID[action] then return end
    ns.Log:Info("timing", string.format("avoid %s while %s flies: cast end +%.0fms, expected landing %+.0fms (flight %.0fms)",
        action, flying.name or tostring(flying.id), (now - flying.t) * 1000, (now - flying.t - flying.flight) * 1000,
        flying.flight * 1000))
end)

ns:On("UNIT_COMBAT", function(unit)
    if unit ~= "target" or not spellPending then return end
    local p = spellPending
    local d = GetTime() - p.landAt
    if d < -EARLY then return end -- before its landing: someone else's attack, keep waiting
    spellPending = nil
    Timing:Note("spell:result", math.max(0, d))
end)

------------------------------------------------------------------ log (for checking against real logs)

local function fmt(kind)
    local t = sorted(kind)
    local ms = {}
    for i, v in ipairs(fightNew[kind] or {}) do ms[i] = string.format("%.0f", v * 1000) end
    local med = t[1] and string.format("%.0fms", pct(t, 0.5) * 1000) or "-"
    local p95 = t[1] and string.format("%.0fms", pct(t, 0.95) * 1000) or "-"
    return string.format("%s fight=%d [%s] saved n=%d median=%s p95=%s window=%.0fms", kind, #ms,
        table.concat(ms, " "), #t, med, p95, Timing:Window(kind) * 1000)
end

ns:On("PLAYER_REGEN_ENABLED", function()
    if next(fightNew) == nil then return end
    ns.Util.Queue(function()
        ns.Log:Info("timing", string.format("latency=%.0fms (GetNetStats)", ns.Util.Latency() * 1000))
        for _, kind in ipairs({ "sent:success", "melee:aura", "melee:result", "spell:result" }) do
            if fightNew[kind] then ns.Log:Info("timing", fmt(kind)) end
        end
        wipe(fightNew)
    end)
end)

-- tests
function Timing:_Reset() pending, sentT, spellPending = nil, nil, nil; wipe(fightNew); local s = store(); if s then wipe(s) end end
