-- Casts: active and recently-landed casts from any tracked source (enemies AND friendlies).
-- rec = { unit, friendly, spellID, name, icon, startT, endT, channel, targetsPlayer, targetsTarget, src }
-- Fires ID_CAST_LANDED(rec) when a tracked cast succeeds.
local _, ns = ...

local Casts = {}
ns.Casts = Casts

local active = {}   -- [unit] = rec
-- Casts that finished but whose damage hasn't landed yet (projectile travel). Keeping them for
-- ns.db.travelTime stops the bar from flickering empty between "cast done" and "HP drops".
local inflight = {}
-- Last time each enemy unit cast anything: casters stand still between casts and don't melee
-- (until they run out of mana), so the melee provider skips recent casters.
local lastCast = {}  -- [unit] = GetTime()
local recent = {}   -- landed recs (last few seconds)
local RECENT_KEEP = 3

-- Our own landed casts since the current fight began (spell IDs of our casts are readable).
-- Used with C_DamageMeter DamageDone totals: damage per cast = total / casts.
local ownLanded = {}
local OPENER_GRACE = 1.5 -- the opener lands just before PLAYER_REGEN_DISABLED

-- Enemy casts that landed on us this fight (spell IDs are secret in combat, but we can count).
-- Meter DamageTaken spell totals / these counts = damage per enemy cast.
local enemyLanded = {}  -- { name = casterName|nil, class = classification|nil, t }

local function relation(unit, friendly)
    local S = ns.Secret
    if unit == "player" then
        -- our own cast: assume it goes to a hostile target
        local hostile = S.Bool(UnitCanAttack("player", "target"))
        return false, (UnitExists("target") and hostile) and true or false
    end
    local toMe = S.Bool(UnitIsUnit(unit .. "target", "player"))
    local toTarget = friendly and S.Bool(UnitIsUnit(unit .. "target", "target")) or nil
    return toMe, toTarget
end

local function tracked(unit)
    return ns.Units:IsEnemySource(unit) or ns.Units:IsFriendlySource(unit)
end

local function spellInfo(rec)
    if rec.spellID and not rec.name and C_Spell and C_Spell.GetSpellInfo then
        local info = C_Spell.GetSpellInfo(rec.spellID)
        if info then rec.name, rec.icon = info.name, info.iconID end
    end
end

local function newRec(unit)
    local friendly = ns.Units:IsFriendlySource(unit)
    local rec = { unit = unit, friendly = friendly, src = ns.Units:Describe(unit) }
    rec.targetsPlayer, rec.targetsTarget = relation(unit, friendly)
    -- who it's aimed at, for pets and other non-player bars (in-flight casts outlive the unit token)
    rec.targetGUID = ns.Secret.Str(UnitGUID(unit .. "target"))
    return rec
end

local function begin(unit, channel)
    if not tracked(unit) then return end
    local S = ns.Secret
    local ok, name, _, icon, startMs, endMs, _, _, _, spellID
    if channel then
        ok, name, _, icon, startMs, endMs, _, _, spellID = S.Call(UnitChannelInfo, unit)
    else
        ok, name, _, icon, startMs, endMs, _, _, _, spellID = S.Call(UnitCastingInfo, unit)
    end
    if not ok then return end
    local rec = newRec(unit)
    rec.spellID, rec.name, rec.icon = S.Num(spellID), S.Str(name), S.Num(icon)
    rec.startT = (S.Num(startMs) or GetTime() * 1000) / 1000
    rec.endT = S.Num(endMs) and S.Num(endMs) / 1000 or nil
    rec.channel = channel
    spellInfo(rec)
    active[unit] = rec
    if not rec.friendly then lastCast[unit] = GetTime() end
    if unit == "player" and ns.db.devMode then
        -- why does/doesn't our cast show on the target? (log19: Immolate/Corruption/Wrath never did)
        local P = ns.Priors
        local learned = rec.spellID and ns.store.samples["my:" .. rec.spellID]
        local harmful = rec.spellID and C_Spell.IsSpellHarmful and ns.Secret.Bool(C_Spell.IsSpellHarmful(rec.spellID))
        ns.Log:Info("cast", "own start", rec.name, rec.spellID, channel and "channel" or "cast",
            "dur=" .. (rec.endT and string.format("%.1f", rec.endT - rec.startT) or "?"),
            "toTarget=" .. tostring(rec.targetsTarget), "harmful=" .. tostring(harmful),
            "tooltip=" .. tostring(rec.spellID and P:ForOwnSpell(rec.spellID)),
            "learned=" .. tostring(learned and learned.n or 0),
            "text=" .. tostring(rec.spellID and P:DescriptionText(rec.spellID)))
    end
    ns.Log:Debug("cast", "start", unit, rec.name, rec.spellID, "->me=" .. tostring(rec.targetsPlayer),
        "->target=" .. tostring(rec.targetsTarget), "src=" .. tostring(rec.src.name))
end

local function finish(unit, landed, eventSpellID)
    local rec = active[unit]
    if not rec then
        -- instant casts never had a START
        if not landed or not tracked(unit) then return end
        rec = newRec(unit)
        rec.spellID, rec.startT, rec.instant = ns.Secret.Num(eventSpellID), GetTime(), true
        spellInfo(rec)
    end
    active[unit] = nil
    if not rec.friendly then lastCast[unit] = GetTime() end
    if not landed then return end
    rec.landedT = GetTime()
    -- Keep it on the bar until the victim's next UNIT_HEALTH (= the hit; the event fires even
    -- though the value is secret), capped by travelTime. Spells learned to hit instantly skip this.
    local cap = ns.db and ns.db.travelTime or 0
    local learned = rec.spellID and ns.store and ns.store.travel[rec.spellID]
    local instant = learned and learned.n >= 3 and learned.avg < 0.08
    if cap > 0 and not instant then
        rec.flightUntil = rec.landedT + cap
        rec.victim = rec.friendly and "target" or "player"
        inflight[#inflight + 1] = rec
    end
    if unit == "player" and rec.spellID then
        local onTarget = rec.targetsTarget == true
        local vsClass, vsLevel
        if onTarget then vsClass, vsLevel = ns.Mitigation:VictimClass("target") end
        ownLanded[#ownLanded + 1] = { id = rec.spellID, name = rec.name, t = rec.landedT,
            vs = onTarget and ns.Mitigation:VictimKind("target") or "?", vsClass = vsClass or "?", vsLevel = vsLevel }
    elseif not rec.friendly and Casts:TargetsMe(rec) then
        enemyLanded[#enemyLanded + 1] = { name = rec.src.name, class = rec.src.classification, t = rec.landedT,
            id = rec.spellID }
    end
    recent[#recent + 1] = rec
    while #recent > 0 and recent[1].landedT < rec.landedT - RECENT_KEEP do table.remove(recent, 1) end
    ns.Log:Debug("cast", "landed", unit, rec.name, rec.spellID, "->me=" .. tostring(rec.targetsPlayer))
    ns:Fire("ID_CAST_LANDED", rec)
end

ns:On("UNIT_SPELLCAST_START", function(unit) begin(unit, false) end)
ns:On("UNIT_SPELLCAST_CHANNEL_START", function(unit) begin(unit, true) end)
ns:On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellID) finish(unit, true, spellID) end)
ns:On("UNIT_SPELLCAST_STOP", function(unit) if active[unit] and not active[unit].channel then active[unit] = nil end end)
ns:On("UNIT_SPELLCAST_FAILED", function(unit) finish(unit, false) end)
ns:On("UNIT_SPELLCAST_INTERRUPTED", function(unit) finish(unit, false) end)
ns:On("UNIT_SPELLCAST_CHANNEL_STOP", function(unit) finish(unit, false) end)
ns:On("NAME_PLATE_UNIT_REMOVED", function(unit) active[unit] = nil; lastCast[unit] = nil end)

--- Seconds since `unit` last cast (nil if never this session / plate recycled).
function Casts:SinceLastCast(unit)
    local t = lastCast[unit]
    return t and (GetTime() - t) or nil
end
ns:On("PLAYER_TARGET_CHANGED", function()
    -- our cast/ally relations to "target" changed: recompute
    for unit, rec in pairs(active) do rec.targetsPlayer, rec.targetsTarget = relation(unit, rec.friendly) end
end)

--- Drop casts whose STOP/SUCCEEDED we never saw (unit died, went out of range, token reused).
local STALE_GRACE = 0.5
local MAX_UNTIMED = 10
local function prune()
    local now = GetTime()
    for unit, rec in pairs(active) do
        local dead = ns.Secret.Bool(UnitIsDeadOrGhost(unit))
        if not UnitExists(unit) or dead
            or (rec.endT and now > rec.endT + STALE_GRACE)
            or (not rec.endT and now > rec.startT + MAX_UNTIMED) then
            active[unit] = nil
        end
    end
end

--- True while `rec` is still being cast (not yet finished / in flight).
function Casts:IsCasting(rec)
    return rec ~= nil and active[rec.unit] == rec
end

function Casts:Active()
    prune()
    return active
end

--- The victim's health changed: in-flight casts aimed at it have hit. Remove them this frame and
--- learn the spell's travel delay (running average) so instant-hit spells skip in-flight next time.
local function onHealth(unit)
    if #inflight == 0 then return end
    local now = GetTime()
    for i = #inflight, 1, -1 do
        local rec = inflight[i]
        if rec.victim == unit then
            table.remove(inflight, i)
            if rec.spellID and rec.friendly then
                local t = ns.store.travel[rec.spellID] or { n = 0, avg = 0 }
                local delay = now - rec.landedT
                t.avg = (t.avg * t.n + delay) / (t.n + 1)
                t.n = math.min(t.n + 1, 20)
                ns.store.travel[rec.spellID] = t
                ns.Log:Debug("cast", "hit", rec.name, string.format("delay=%.2fs", delay))
            end
        end
    end
end
ns:On("UNIT_HEALTH", onHealth)

--- A miss/resist/immune was reported on `victim`: its in-flight casts did no damage.
function Casts:DropInFlight(victim)
    for i = #inflight, 1, -1 do
        if inflight[i].victim == victim then table.remove(inflight, i) end
    end
end

--- Iterate casts still to land: in progress (active) + in flight. for _, rec in Casts:Pending()
function Casts:Pending()
    prune()
    local now = GetTime()
    for i = #inflight, 1, -1 do
        if inflight[i].flightUntil <= now then table.remove(inflight, i) end
    end
    local unit, idx = nil, 0
    return function()
        if idx == 0 then
            local rec
            unit, rec = next(active, unit)
            if rec then return unit, rec end
            idx = 1
        end
        local rec = inflight[idx]
        if rec then
            idx = idx + 1
            return rec.unit, rec
        end
    end
end

local function keepRecent(list)
    local keepAfter = GetTime() - OPENER_GRACE
    local kept = {}
    for _, c in ipairs(list) do if c.t >= keepAfter then kept[#kept + 1] = c end end
    return kept
end

ns:On("PLAYER_REGEN_DISABLED", function()
    ownLanded = keepRecent(ownLanded)
    enemyLanded = keepRecent(enemyLanded)
end)

--- Is this (enemy) cast aimed at us? Target is often secret in combat: fall back to threat.
function Casts:TargetsMe(rec)
    if rec.friendly then return false end
    local S = ns.Secret
    -- In progress: ask LIVE every time. At the pull the caster's target can still be unset/secret
    -- and we have no threat yet, so the answer at cast START is often wrong for the first cast.
    -- (In-flight recs keep their last answer: their unit token may already belong to another mob.)
    if active[rec.unit] == rec and UnitExists(rec.unit) then
        local live = S.Bool(UnitIsUnit(rec.unit .. "target", "player"))
        if live ~= nil then rec.targetsPlayer = live end
    end
    if rec.targetsPlayer ~= nil then return rec.targetsPlayer end
    local threat = S.Num(UnitThreatSituation("player", rec.unit))
    if threat ~= nil then return threat >= 2 end
    -- nothing readable: solo, a hostile mob casting is casting at us; in a group we can't tell
    local grouped = IsInGroup and S.Bool(IsInGroup())
    return grouped == false
end

--- Is this enemy cast aimed at `unit` (a pet, ...)? Live while casting, else the target seen at start.
function Casts:TargetsUnit(rec, unit)
    if rec.friendly then return false end
    if unit == "player" then return self:TargetsMe(rec) end
    local S = ns.Secret
    if active[rec.unit] == rec and UnitExists(rec.unit) then
        local live = S.Bool(UnitIsUnit(rec.unit .. "target", unit))
        if live ~= nil then return live end
    end
    local guid = S.Str(UnitGUID(unit))
    return guid ~= nil and rec.targetGUID == guid
end

--- Enemy casts landed on us this fight: total, and counts by caster name (when names were readable).
function Casts:EnemyCounts()
    local byName = {}
    for _, c in ipairs(enemyLanded) do
        if c.name then byName[c.name] = (byName[c.name] or 0) + 1 end
    end
    return #enemyLanded, byName
end

--- Casts of `spellID` by enemy `name` that landed on us this fight, or nil when unknowable.
--- Exact when the spell ID was readable on every cast of theirs. When some IDs were secret, it is
--- still exact if `onlySpell` (the meter shows this was the only spell they hit us with).
function Casts:EnemySpellCasts(name, spellID, onlySpell)
    local n, unknown = 0, 0
    for _, c in ipairs(enemyLanded) do
        if c.name == name then
            if c.id == spellID then n = n + 1 elseif not c.id then unknown = unknown + 1 end
        end
    end
    if unknown == 0 then return n > 0 and n or nil end
    if onlySpell then return n + unknown end
    return nil
end

--- How many times we landed `spellID` this fight.
function Casts:OwnCount(spellID)
    local n = 0
    for _, c in ipairs(ownLanded) do if c.id == spellID then n = n + 1 end end
    return n
end

--- Enemy player class (and level) all of this fight's `spellID` casts hit, or nil when mixed / unknown / mobs.
function Casts:OwnVictimClass(spellID)
    local v, lvl
    for _, c in ipairs(ownLanded) do
        if c.id == spellID then
            if c.vsClass == "?" or (v and v ~= c.vsClass) then return nil end
            v, lvl = c.vsClass, c.vsLevel or lvl
        end
    end
    return v, lvl
end

--- What all of this fight's `spellID` casts hit: an enemy player class ("WARRIOR"), "npc",
--- or nil when mixed / unknown (the meter can't split the total by target then).
function Casts:OwnVictims(spellID)
    local v
    for _, c in ipairs(ownLanded) do
        if c.id == spellID then
            if c.vs == "?" or (v and v ~= c.vs) then return nil end
            v = c.vs
        end
    end
    return v
end

--- Did we land a DIFFERENT spell ID with the same name (another rank) this fight?
function Casts:OwnOtherRanks(spellID, name)
    for _, c in ipairs(ownLanded) do
        if c.id ~= spellID and c.name == name then return true end
    end
    return false
end

function Casts:ResetOwnCounts()
    wipe(ownLanded)
    wipe(enemyLanded)
end

function Casts:RecentBefore(t, window)
    local out = {}
    for i = #recent, 1, -1 do
        local r = recent[i]
        if r.landedT <= t + 0.05 and r.landedT >= t - window then out[#out + 1] = r end
    end
    return out
end
