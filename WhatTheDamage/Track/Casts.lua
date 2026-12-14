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

-- last UNIT_SPELLCAST_SENT of ours: { name = cast target's name (nil if secret/none), t }
local ownSent
local SENT_WINDOW = 3

local function relation(unit, friendly, rec)
    local S = ns.Secret
    if unit == "player" then
        -- our own cast: where SENT said it goes (mouseover / focus / self-cast), else our hostile target
        if rec and rec.destKnown then
            local tguid = S.Str(UnitGUID("target"))
            if rec.destGUID and tguid then return false, rec.destGUID == tguid end
            -- GUIDs secret (instance combat): the target's nameplate frame tells whether it's the same mob
            local tplate = rec.destPlate and ns.Units:PlateOf("target")
            if tplate then return false, tplate == rec.destPlate end
            -- GUIDs unreadable: still "target" only until the target changes (pinned at start)
            return false, (rec.destTok == "target" and not rec.targetChanged) and true or false
        end
        local hostile = S.Bool(UnitCanAttack("player", "target"))
        -- a heal/buff never lands on a hostile target: with alt self-cast or auto self-cast and a mob
        -- targeted, SENT's name can be unreadable (log 12-06: Regrowth drawn on the enemy plate)
        local harmful = rec and rec.spellID and C_Spell.IsSpellHarmful and S.Bool(C_Spell.IsSpellHarmful(rec.spellID))
        if harmful == false then return false, (UnitExists("target") and hostile == false) and true or false end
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

--- Our cast's destination from the last SENT: sets rec.destTok / destGUID / destKnown and targetGUID.
--- Unknown (no name / secret / not found and can't rule out the target) -> old rule: our hostile target.
local function ownDest(rec)
    local s = ownSent
    local tok, guid
    local S = ns.Secret
    -- the friendly target when the cast started: where a heal with an unresolved destination goes (OwnHots), so a
    -- target switch before it lands doesn't move it (user 12-13: Regrowth showed on the next target)
    if UnitExists("target") and S.Bool(UnitCanAssist("player", "target")) == true then
        rec.startFriendTok, rec.startFriendGUID = "target", S.Str(UnitGUID("target"))
        rec.startFriendPlate = ns.Units:PlateOf("target")
    end
    local fresh = s and GetTime() - s.t <= SENT_WINDOW
    local harmful = rec.spellID and C_Spell.IsSpellHarmful and S.Bool(C_Spell.IsSpellHarmful(rec.spellID))
    if harmful == false and Casts.SelfCast(fresh and s or nil) then
        -- the player's self-cast key was held (their binding: Alt by default), or auto self-cast with nobody
        -- healable targeted: it lands on us, whatever SENT's (often unreadable) name says (user 12-06)
        tok, guid = "player", S.Str(UnitGUID("player"))
    elseif fresh and s.name then
        tok, guid = ns.Units:ResolveName(s.name)
    else
        -- no readable cast target (names are secret in instance combat): it went to our target as it is
        -- NOW, so pin that; a target switch mid-cast must not move it (log 20:59 Stockade, Starfire)
        -- Only when the spell fits the target (harmful -> hostile, helpful -> friendly); else the old
        -- fallbacks decide (a heal with a hostile target goes to us / the mouseover).
        if not UnitExists("target") then return end
        local hostile = S.Bool(UnitCanAttack("player", "target"))
        if hostile == nil or (harmful == false) == hostile then return end
        tok, guid = "target", S.Str(UnitGUID("target"))
    end
    if tok then
        rec.destTok, rec.destGUID, rec.destKnown = tok, guid, true
        rec.destPlate = ns.Units:PlateOf(tok) -- the mob's plate frame: comparable even when GUIDs are secret
    elseif guid == true then
        -- named someone we can't see as a unit, and it's not our target: draw it nowhere
        rec.destTok, rec.destGUID, rec.destKnown = nil, nil, true
    end
    if rec.destKnown then
        rec.targetGUID = rec.destGUID
        rec.targetsPlayer, rec.targetsTarget = relation("player", true, rec)
    else
        -- unknown destination: the fallback now knows the spell (newRec ran before spellID was set)
        rec.targetsPlayer, rec.targetsTarget = relation("player", true, rec)
    end
end
Casts.OwnDest = ownDest

--- Does a helpful cast right now go to us? The self-cast modifier held (the player's own binding, read from
--- their settings via IsModifiedClick: Alt by default, changeable or off), or the "Auto Self Cast" option
--- with no target we can assist (friendly NPCs usually can't be healed). `sent` = the cast's SENT record
--- (its modifier state at the key press; instants reach ownDest a frame later).
function Casts.SelfCast(sent)
    local S = ns.Secret
    if sent and sent.selfKey ~= nil then
        if sent.selfKey then return true end
    elseif IsModifiedClick and S.Bool(IsModifiedClick("SELFCAST")) then
        return true
    end
    local auto = GetCVarBool and GetCVarBool("autoSelfCast")
    if auto then
        local assist = UnitExists("target") and S.Bool(UnitCanAssist("player", "target"))
        if not assist then return true end
    end
    return false
end

ns:On("UNIT_SPELLCAST_SENT", function(unit, target)
    if unit ~= "player" then return end
    local name = ns.Secret.Str(target)
    local selfKey = IsModifiedClick and ns.Secret.Bool(IsModifiedClick("SELFCAST"))
    ownSent = { name = (name and name ~= "") and name or nil, t = GetTime(), selfKey = selfKey == true }
end)

local function newRec(unit)
    local friendly = ns.Units:IsFriendlySource(unit)
    local rec = { unit = unit, friendly = friendly, src = ns.Units:Describe(unit) }
    rec.targetsPlayer, rec.targetsTarget = relation(unit, friendly)
    -- who it's aimed at, for pets and other non-player bars (in-flight casts outlive the unit token)
    rec.targetGUID = ns.Secret.Str(UnitGUID(unit .. "target"))
    return rec
end

local function begin(unit, channel, castGUID)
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
    rec.startDur = rec.endT and (rec.endT - rec.startT) or nil
    rec.castGUID = ns.Secret.Str(castGUID)
    if unit == "player" then ownDest(rec) end
    spellInfo(rec)
    active[unit] = rec
    if not rec.friendly then lastCast[unit] = GetTime() end
    if unit == "player" and ns.db.devMode then
        -- why does/doesn't our cast show on the target? (log19: Immolate/Corruption/Wrath never did)
        local P = ns.Priors
        local learned = rec.spellID and ns.Samples:Get((channel and "mychanfull:" or "my:") .. rec.spellID)
        local harmful = rec.spellID and C_Spell.IsSpellHarmful and ns.Secret.Bool(C_Spell.IsSpellHarmful(rec.spellID))
        ns.Log:Info("cast", "own start", rec.name, rec.spellID, channel and "channel" or "cast",
            "dur=" .. (rec.endT and string.format("%.1f", rec.endT - rec.startT) or "?"),
            "toTarget=" .. tostring(rec.targetsTarget), "harmful=" .. tostring(harmful),
            "dest=" .. (rec.destKnown and tostring(rec.destTok) or "?") .. (rec.destGUID and "+guid" or ""),
            "tooltip=" .. tostring(rec.spellID and P:ForMySpell(rec.spellID)),
            "learned=" .. tostring(learned and learned.n or 0),
            "text=" .. tostring(rec.spellID and P:DescriptionText(rec.spellID)))
    end
    ns.Log:Debug("cast", "start", unit, rec.name, rec.spellID, "->me=" .. tostring(rec.targetsPlayer),
        "->target=" .. tostring(rec.targetsTarget), "src=" .. tostring(rec.src.name))
end

-- Channels whose hits are a different spell (Arcane Missiles 8416 fires missiles 8419, each with
-- its own SUCCEEDED). [childID] = channelID, saved so the first cast of a session knows it too.
-- ownChannel[channelID] = { ticks, secs } this fight: the meter lists the child ID, so we learn
-- damage per second of channeling (durations differ: 2.5s and 5s casts of the same ID, log22).
local ownChannel = {}
local CHILD_LATE = 1.5 -- a missile still flying when the channel ends
local lastChannel -- { id, name, t, rec } of our last ended channel
-- Missiles fired, waiting for the target's next UNIT_HEALTH: learns their flight time (travel[childID]).
local missiles = {}
-- Ended channels whose last missiles are still flying (kept on the bar until tailUntil).
local tails = {}
-- HITSCAN = no travel time: the hit lands the moment the cast ends (Immolate, Corruption, Moonfire, melee).
-- Not about cast time: hitscan spells may have a cast bar. "instant" stays reserved for 0 cast time
-- (rec.instant = a cast with no START event). Data/SpellSpeed.lua lists them as `hitscan[id]` (user 12-07).
local SAME_FRAME_SLACK = 0.25 -- a missile this close to its expected landing shares a cast's health change
local NEAR_MIN_FLIGHT = 0.04 -- s: shortest believable bolt flight at point blank (measured 0.06+, log 12-09)
local ownHitscan = {} -- our harmful hitscan spells on the target (hit at cast end): { t, name }

-- does our spell deal damage at all? Counterspell / Polymorph / Fear are harmful but change no health:
-- claiming a target health change for them stole Arcane Wrath's landing (log 12-08)
local function dealsDamage(id)
    local d = ns.Priors:DescriptionText(id)
    if not d or d == "" then return true end -- unknown: keep the old behaviour
    return d:find("[Dd]amage") ~= nil
end
local function noteHitscan(rec)
    if not dealsDamage(rec.spellID) then return end
    ownHitscan[#ownHitscan + 1] = { t = rec.landedT, name = rec.name }
    if #ownHitscan > 8 then table.remove(ownHitscan, 1) end
end
local HITSCAN_WINDOW = 0.3

local function channelChild(childID, parentID)
    local map = ns.store and ns.store.channelChild
    if map then
        if parentID then map[childID] = parentID end
        return map[childID]
    end
end

local function noteChannel(parentID)
    local c = ownChannel[parentID]
    if not c then c = { ticks = 0, secs = 0, casts = 0 }; ownChannel[parentID] = c end
    return c
end

local function countOwnLanded(rec)
    local onTarget = rec.targetsTarget == true
    local vsClass, vsLevel
    if onTarget then vsClass, vsLevel = ns.Mitigation:VictimClass("target") end
    ownLanded[#ownLanded + 1] = { id = rec.spellID, name = rec.name, t = GetTime(),
        victim = rec.destGUID or rec.destPlate, -- who it hit (GUID, or plate frame when GUIDs are secret)
        vs = onTarget and ns.Mitigation:VictimKind("target") or "?", vsClass = vsClass or "?", vsLevel = vsLevel,
        tip = ns.Priors:ForMySpell(rec.spellID),
        mobLevel = onTarget and ns.Mitigation:VictimKind("target") == "npc" and ns.Secret.Num(UnitLevel("target")) or nil,
        mobName = onTarget and ns.Mitigation:VictimKind("target") == "npc" and ns.Secret.Str(UnitName("target")) or nil }
end

local fightEndT
ns:On("PLAYER_REGEN_ENABLED", function() fightEndT = GetTime() end)
ns:On("PLAYER_REGEN_DISABLED", function() fightEndT = nil end)

--- Share of their full damage (direct + every DoT tick) our `spellID` casts had time to do this fight:
--- a DoT stops when the mob dies or it's recast, so the meter's per cast is low (Agony loses its big late ticks).
--- 1 for non-DoTs. Ticks run from each cast to the next cast of it or the end of combat.
function Casts:OwnDotCoverage(spellID)
    local P = ns.Priors
    local d = P.DotParts and P:DotParts(spellID)
    if not (d and d.dot and d.over and d.over > 0) then return 1 end
    local interval = P:TickInterval(spellID)
    local total = math.max(1, math.floor(d.over / interval))
    local direct = d.direct or 0
    local endT = fightEndT or GetTime()
    local casts = {}
    for _, c in ipairs(ownLanded) do if c.id == spellID then casts[#casts + 1] = c end end
    if #casts == 0 then return 1 end
    local full, got = 0, 0
    -- a later cast cuts an earlier one short only when it went on the SAME known target (log 12-13 BG: Moonfire /
    -- Insect Swarm spread over several players were counted as refreshes -> 39% "done", per cast x2.5)
    for i, c in ipairs(casts) do
        local t, stop = c.t, endT
        for j = i + 1, #casts do
            if c.victim ~= nil and casts[j].victim == c.victim then stop = math.min(casts[j].t, endT); break end
        end
        local k = math.max(0, math.min(total, math.floor((stop - t) / interval + 0.05)))
        full = full + direct + d.dot
        got = got + direct + d.dot * (1 - P:RemainingShare(spellID, total - k, total))
    end
    return full > 0 and got / full or 1
end

--- Average level of the mobs our `spellID` casts hit this fight (nil: none known, or players among them).
--- The mob name every landed cast of `spellID` this fight hit (nil if unknown or several names).
function Casts:OwnVictimName(spellID)
    local name
    for _, c in ipairs(ownLanded) do
        if c.id == spellID then
            if not c.mobName or (name and name ~= c.mobName) then return nil end
            name = c.mobName
        end
    end
    return name
end

function Casts:OwnVictimLevel(spellID)
    local sum, n = 0, 0
    for _, c in ipairs(ownLanded) do
        if c.id == spellID then
            if not c.mobLevel then return nil end
            sum, n = sum + c.mobLevel, n + 1
        end
    end
    return n > 0 and math.floor(sum / n + 0.5) or nil
end

--- Our channel: SUCCEEDED with its own ID counts the cast, with another ID it is one hit (a missile).
--- Returns true when handled (the channel stays active until CHANNEL_STOP).
local function ownChannelEvent(rec, landed, eventSpellID)
    if landed then
        if eventSpellID and eventSpellID ~= rec.spellID then
            channelChild(eventSpellID, rec.spellID)
            noteChannel(rec.spellID).ticks = noteChannel(rec.spellID).ticks + 1
            rec.ticks = (rec.ticks or 0) + 1
            rec.fired = rec.fired or {}
            rec.fired[#rec.fired + 1] = GetTime()
            rec.childID = eventSpellID
            missiles[#missiles + 1] = { id = eventSpellID, t = GetTime(), name = rec.name, band = ns.Range:Band(), rec = rec }
        elseif not rec.counted then
            rec.counted = true
            countOwnLanded(rec)
        end
        return true
    end
    -- channel ended (or was cancelled): count it if any of it happened
    active[rec.unit] = nil
    local now = GetTime()
    local secs = math.max(0, math.min(now, rec.endT or now) - rec.startT)
    local dur = rec.startDur or (rec.endT and (rec.endT - rec.startT)) or 0 -- length at start (pushback cuts endT)
    if dur > 0 and ns.store and ns.store.channelBase then
        -- longest unproc'd channel per ID = the rank's base time
        local base = ns.store.channelBase
        if dur > (base[rec.spellID] or 0) + 0.05 then base[rec.spellID] = math.floor(dur * 10 + 0.5) / 10 end
    end
    if secs > 0.2 then
        local c = noteChannel(rec.spellID)
        c.secs = c.secs + secs
        -- share of the whole cast that happened (a procced 2.5s cast still does all 5 missiles)
        c.casts = c.casts + (dur > 0 and math.min(1, secs / dur) or 1)
        if not rec.counted then rec.counted = true; countOwnLanded(rec) end
    end
    lastChannel = { id = rec.spellID, name = rec.name, t = now, rec = rec }
    -- missiles still flying: keep the channel on the bar until the last one should have landed
    local fly = Casts:MissileFlight(rec)
    if fly and fly > 0 then
        rec.tailUntil = now + fly + 0.1
        tails[#tails + 1] = rec
    end
    return true
end

local function finish(unit, landed, eventSpellID)
    local rec = active[unit]
    if unit == "player" and rec and rec.channel and rec.spellID then
        ownChannelEvent(rec, landed, ns.Secret.Num(eventSpellID))
        return
    end
    if unit == "player" and not rec and landed then
        -- a channel's hit arriving after the channel ended: not a cast of its own
        local id = ns.Secret.Num(eventSpellID)
        local parent = id and channelChild(id)
        if parent and lastChannel and lastChannel.id == parent and GetTime() - lastChannel.t < CHILD_LATE then
            noteChannel(parent).ticks = noteChannel(parent).ticks + 1
            local lr = lastChannel.rec
            if lr then
                lr.ticks = (lr.ticks or 0) + 1
                lr.fired = lr.fired or {}
                lr.fired[#lr.fired + 1] = GetTime()
            end
            missiles[#missiles + 1] = { id = id, t = GetTime(), name = lastChannel.name, band = ns.Range:Band(), rec = lr }
            return
        end
    end
    if not rec then
        -- instant casts never had a START
        if not landed or not tracked(unit) then return end
        rec = newRec(unit)
        rec.spellID, rec.startT, rec.instant = ns.Secret.Num(eventSpellID), GetTime(), true
        if unit == "player" then ownDest(rec) end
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
    local nextSwing = unit == "player" and rec.spellID and ns.Swing:IsNextSwing(rec.spellID)
    local hitscan = learned and learned.n >= 3 and learned.avg < 0.08 and not nextSwing
    -- the client's own data (Data/SpellSpeed.lua): no projectile = hits on cast, whatever was learned (the hit's
    -- health change often never reaches us, and a later one taught Moonfire a fake 0.5-1.5 s flight, log 12-06);
    -- a real projectile is never hitscan (a learned ~0 flight was someone else's hit)
    local SS = ns.SpellSpeed
    if rec.spellID and SS then
        if SS.hitscan[rec.spellID] and not nextSwing then hitscan = true
        elseif SS.speed[rec.spellID] then hitscan = false end
    end
    -- our own non-damage casts (Blink, Food) never "hit" anything: don't wait for one (log23)
    local waits = true
    if unit == "player" then
        local harmful = rec.spellID and C_Spell.IsSpellHarmful and ns.Secret.Bool(C_Spell.IsSpellHarmful(rec.spellID))
        waits = harmful ~= false and rec.targetsTarget == true
        -- melee abilities don't fly: an on-next-swing one (Raptor Strike) fires AT the swing, after its hit
        -- is already on the bar (log 12-01 05:02 learned a 0.00s "flight"); other melee ones hit now
        local info = waits and rec.spellID and C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(rec.spellID)
        local maxRange = info and ns.Secret.Num(info.maxRange)
        if waits and (nextSwing or (maxRange and maxRange <= 5)) then
            waits = false
            if not ns.Swing:IsNextSwing(rec.spellID) then noteHitscan(rec) end
        end
        if waits and harmful then
            ns.Range:Note(rec.spellID)
            rec.band = ns.Range:Band()
        end
    end
    if unit == "player" and hitscan and waits then noteHitscan(rec) end
    if cap > 0 and not hitscan and waits then
        rec.flightUntil = rec.landedT + cap
        rec.victim = rec.friendly and "target" or "player"
        inflight[#inflight + 1] = rec
    end
    if unit == "player" and rec.spellID then
        countOwnLanded(rec)
    elseif not rec.friendly and Casts:TargetsMe(rec) then
        enemyLanded[#enemyLanded + 1] = { name = rec.src.name, class = rec.src.classification, t = rec.landedT,
            id = rec.spellID }
    end
    recent[#recent + 1] = rec
    while #recent > 0 and recent[1].landedT < rec.landedT - RECENT_KEEP do table.remove(recent, 1) end
    ns.Log:Debug("cast", "landed", unit, rec.name, rec.spellID, "->me=" .. tostring(rec.targetsPlayer))
    ns:Fire("ID_CAST_LANDED", rec)
end

ns:On("UNIT_SPELLCAST_START", function(unit, guid) begin(unit, false, guid) end)
ns:On("UNIT_SPELLCAST_CHANNEL_START", function(unit, guid) begin(unit, true, guid) end)
ns:On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellID) finish(unit, true, spellID) end)
ns:On("UNIT_SPELLCAST_STOP", function(unit) if active[unit] and not active[unit].channel then active[unit] = nil end end)
-- Pushback: a hit while casting delays the end (DELAYED); a hit while channeling cuts the channel
-- short (CHANNEL_UPDATE). Re-read the new end time; the channel prediction drops the lost hits.
local function pushback(unit, channel)
    local rec = active[unit]
    if not rec or (rec.channel or false) ~= channel then return end
    local S = ns.Secret
    local ok, endMs, _
    if channel then
        ok, _, _, _, _, endMs = S.Call(UnitChannelInfo, unit)
    else
        ok, _, _, _, _, endMs = S.Call(UnitCastingInfo, unit)
    end
    endMs = ok and S.Num(endMs)
    if not endMs then return end
    local old = rec.endT
    rec.endT = endMs / 1000
    rec.pushbacks = (rec.pushbacks or 0) + 1
    if unit == "player" and ns.db.devMode and old and math.abs(rec.endT - old) > 0.01 then
        ns.Log:Info("cast", "pushback", rec.name, channel and "channel" or "cast",
            string.format("end %+.2fs", rec.endT - old), "#" .. rec.pushbacks)
    end
end
ns:On("UNIT_SPELLCAST_DELAYED", function(unit) pushback(unit, false) end)
ns:On("UNIT_SPELLCAST_CHANNEL_UPDATE", function(unit) pushback(unit, true) end)

-- FAILED/INTERRUPTED also fire for a key pressed DURING a cast ("another action is in progress"):
-- only end the cast they belong to. A channel ends with CHANNEL_STOP, never with FAILED.
-- The spell ID is compared too: with an unreadable castGUID a queued Moonfire's FAILED ended a Starfire
-- 0.5 s before it landed (log 12-09, UNCONFIRMED that this was the cause: see the devMode line).
local function failedIsOurs(unit, guid, isFailed, spellID)
    local rec = active[unit]
    if not rec then return false end
    if rec.channel and isFailed then return false end
    guid = ns.Secret.Str(guid)
    if rec.castGUID and guid and guid ~= "" and rec.castGUID ~= "" and guid ~= rec.castGUID then return false end
    spellID = ns.Secret.Num(spellID)
    if spellID and rec.spellID and spellID ~= rec.spellID then return false end
    return true
end
local function endedBy(kind, unit, guid, spellID)
    local rec = active[unit]
    if unit == "player" and ns.db.devMode and rec then
        ns.Log:Info("cast", "own", rec.name, "ended by", kind, "spell=" .. tostring(ns.Secret.Num(spellID)),
            "guid " .. (ns.Secret.Str(guid) and "readable" or "secret/nil"),
            "ourGuid " .. (rec.castGUID and "readable" or "secret/nil"),
            rec.endT and string.format("%.2fs before its end", rec.endT - GetTime()) or "")
    end
    finish(unit, false)
end
ns:On("UNIT_SPELLCAST_FAILED", function(unit, guid, spellID)
    if failedIsOurs(unit, guid, true, spellID) then endedBy("FAILED", unit, guid, spellID) end
end)
ns:On("UNIT_SPELLCAST_INTERRUPTED", function(unit, guid, spellID)
    if failedIsOurs(unit, guid, false, spellID) then endedBy("INTERRUPTED", unit, guid, spellID) end
end)
ns:On("UNIT_SPELLCAST_CHANNEL_STOP", function(unit) finish(unit, false) end)
ns:On("NAME_PLATE_UNIT_REMOVED", function(unit) active[unit] = nil; lastCast[unit] = nil end)

--- Seconds since `unit` last cast (nil if never this session / plate recycled).
function Casts:SinceLastCast(unit)
    local t = lastCast[unit]
    return t and (GetTime() - t) or nil
end
ns:On("PLAYER_TARGET_CHANGED", function()
    -- our cast/ally relations to "target" changed: recompute
    for unit, rec in pairs(active) do
        if unit == "player" then rec.targetChanged = true end
        rec.targetsPlayer, rec.targetsTarget = relation(unit, rec.friendly, rec)
    end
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

-- Flight model per spell: delay = startup + distance / speed. Startup (latency, server tick, launch)
-- is fixed and speed never changes, so both are fitted (least squares) over the distance bands that
-- have data, each band giving its median delay at the band's middle distance. A band only says
-- "within N yd" (melee and 19 yd are both "20"), so the fit is rough, but it lets a band with no data
-- yet borrow from the others. Starting speeds by name: Classic numbers, UNCONFIRMED for Forever.
local SPEED_PRIOR = {
    ["Fireball"] = 24, ["Frostbolt"] = 28, ["Shadow Bolt"] = 20, ["Wrath"] = 20,
    ["Arcane Missiles"] = 20, ["Starfire"] = 24, ["Searing Pain"] = 24, ["Pyroblast"] = 24,
}
local DEFAULT_SPEED = 30
local BAND_RING = 15
local BAND_MIN_N = 3       -- delays in a band before its own median is used
local OUTLIER_MIN_N = 5    -- delays in a band before outliers are rejected
local OUTLIER_ABS = 0.2    -- s: a delay this far off the band median (and 50% off) is a missed/late update

local median = ns.Util.Median

local function priorSpeed(spellID)
    local name = spellID and C_Spell and C_Spell.GetSpellName and ns.Secret.Str(C_Spell.GetSpellName(spellID))
    return name and SPEED_PRIOR[name] or DEFAULT_SPEED
end

--- Refit startup + speed for `id` from its bands' medians. Stored as store.speed[id] = { c, v, bands }.
local function refit(id)
    local per = ns.store.travelBand[id]
    local xs, ys = {}, {}
    for band, b in pairs(per or {}) do
        local d = ns.Range:Mid(band)
        if d and b.med and b.r and #b.r >= BAND_MIN_N then xs[#xs + 1], ys[#ys + 1] = d, b.med end
    end
    local v, c = priorSpeed(id), nil
    local n = #xs
    if n >= 2 then
        local mx, my = 0, 0
        for i = 1, n do mx, my = mx + xs[i], my + ys[i] end
        mx, my = mx / n, my / n
        local sxx, sxy = 0, 0
        for i = 1, n do sxx, sxy = sxx + (xs[i] - mx) ^ 2, sxy + (xs[i] - mx) * (ys[i] - my) end
        local slope = sxx > 0 and sxy / sxx or 0
        if slope > 0.005 then v = math.min(150, 1 / slope) end -- flat/negative slope: keep the prior speed
        c = my - mx / v
    elseif n == 1 then
        c = ys[1] - xs[1] / v
    end
    if c then
        c = math.max(0, math.min(0.8, c))
        ns.store.speed[id] = { c = c, v = v, bands = n }
    end
end

--- Projectile speed (yd/s) and startup delay (s) of our spell: fitted, else prior speed + latency.
function Casts:SpeedOf(spellID)
    local sp = spellID and ns.store and ns.store.speed and ns.store.speed[spellID]
    if sp and sp.c then return sp.v, sp.c end
    return priorSpeed(spellID), ns.Util.Latency()
end

--- Flight time (s) of our spell `spellID` at distance `band`: the band's own median once it has a few
--- delays, else startup + distance / speed, else the spell's overall average. nil when nothing is known.
function Casts:TravelOf(spellID, band)
    if not (spellID and ns.store) then return nil end
    local per = band and ns.store.travelBand[spellID]
    local b = per and per[band]
    local bias = ns.db and ns.db.flightBias or 0
    if b and b.r and #b.r >= BAND_MIN_N and b.med then return math.max(0, b.med + bias) end
    local t = ns.store.travel[spellID]
    if t and t.n >= 3 and t.avg < 0.08 then return math.max(0, t.avg + bias) end -- instant hit
    local dist = band and ns.Range:Mid(band)
    -- not enough flights learned here: the client's projectile speed (Data/SpellSpeed.lua) at that distance
    local known = ns.SpellSpeed and ns.SpellSpeed.speed[spellID]
    if dist and known and not (t and t.n >= 3) then return math.max(0, dist / known + bias) end
    if dist then
        local v, c = Casts:SpeedOf(spellID)
        if v and v > 0 then return math.max(0, c + dist / v + bias) end
    end
    return t and t.n > 0 and math.max(0, t.avg + bias) or nil
end

--- True while our ended channel `rec` still has missiles in the air.
function Casts:IsTail(rec)
    return rec ~= nil and rec.tailUntil ~= nil and rec.tailUntil > GetTime()
end

--- True while `rec` is still being cast (not yet finished / in flight).
function Casts:IsCasting(rec)
    return rec ~= nil and active[rec.unit] == rec
end

--- Anything being cast or in flight (cheap: the overlay asks every tick to pick its redraw rate).
function Casts:Busy()
    return next(active) ~= nil or #inflight > 0
end

function Casts:Active()
    prune()
    return active
end

--- The victim's health changed: in-flight casts aimed at it have hit. Remove them this frame and
--- learn the spell's travel delay (running average) so instant-hit spells skip in-flight next time.
-- Flight time depends on distance: learned per distance band (Range:Band at cast end) as well as
-- overall per spell (the fallback when the band is unknown or has no data yet).
local function avgInto(t, delay)
    t.avg = (t.avg * t.n + delay) / (t.n + 1)
    t.n = math.min(t.n + 1, 20)
    return t
end
local function learnTravel(id, name, delay, band)
    local bt
    if band then
        local per = ns.store.travelBand[id] or {}
        ns.store.travelBand[id] = per
        bt = per[band] or { n = 0, avg = 0 }
        per[band] = bt
        bt.r = bt.r or {} -- old saves: only the running average, which backlogged delays polluted
        -- only LATE outliers (a missed hit credited to the next one); a band spans e.g. 0-20 yd = 0.1-1.1s
        -- of flight, so shorter/longer real flights within it are kept (log 12-01: 0.5s all rejected)
        if bt.med and #bt.r >= OUTLIER_MIN_N and delay > math.max(bt.med * 2.5, bt.med + 1.2, OUTLIER_ABS) then
            if ns.db.devMode then
                ns.Log:Info("travel", name or "?", id, string.format("delay=%.2fs band=%s outlier (median %.2fs), ignored",
                    delay, tostring(band), bt.med))
            end
            return
        end
        table.insert(bt.r, delay)
        if #bt.r > BAND_RING then table.remove(bt.r, 1) end
        bt.med = median(bt.r)
        avgInto(bt, delay)
        refit(id)
    end
    local t = avgInto(ns.store.travel[id] or { n = 0, avg = 0 }, delay)
    ns.store.travel[id] = t
    if ns.db.devMode then
        local sp = ns.store.speed[id]
        ns.Log:Info("travel", name or "?", id, string.format("delay=%.2fs", delay), "band=" .. tostring(band),
            bt and string.format("bandMed=%.2fs n=%d", bt.med, #bt.r) or string.format("avg=%.2fs n=%d", t.avg, t.n),
            sp and sp.c and string.format("fit: start=%.2fs speed=%.0fyd/s bands=%d", sp.c, sp.v, sp.bands) or "")
    end
end

local MISSILE_MAX = 2.5 -- a missile not followed by a health change within this is dropped
-- UNIT_HEALTH fires for ANY damage (party hits, DoT ticks, autos): a health change is taken as our
-- missile's hit only when it fits the channel's own pattern.
-- how much sooner a missile may land than the last one (mob running at us): at least MOVE_DRIFT, more
-- the longer between missiles (5s channel = 1 missile/s: flights 1.37 -> 1.15 -> 0.69s, log 12-01 04:44)
local MOVE_DRIFT, MOVE_DRIFT_PER_S = 0.35, 0.8
local MIN_FLIGHT = 0.05
-- Hard bounds from flight = startup + distance / speed, learned from the extremes of this missile's own
-- flights (no distance API, the coarse bands can't give the speed): shortest = point blank (startup),
-- longest = about max range. Latest possible = max range + a blink/run of BLINK_YD (missiles home in).
local EXT_RING, EXT_MIN_N, BLINK_YD, EXT_CAP = 40, 8, 20, 4.0
local function noteFlight(id, delay)
    local e = ns.store.flightExt[id] or { r = {} }
    ns.store.flightExt[id] = e
    e.r[#e.r + 1] = delay
    if #e.r > EXT_RING then table.remove(e.r, 1) end
end
--- Earliest / latest plausible flight of missile `id` fired by channel `parentID`.
function Casts:FlightBounds(id, parentID)
    local e = id and ns.store and ns.store.flightExt[id]
    if not e or #e.r < EXT_MIN_N then return MIN_FLIGHT, MISSILE_MAX end
    local lo, hi = math.huge, 0
    for _, d in ipairs(e.r) do lo, hi = math.min(lo, d), math.max(hi, d) end
    local info = parentID and C_Spell and C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(parentID)
    local maxRange = info and ns.Secret.Num(info.maxRange) or 30
    if maxRange <= 5 then maxRange = 30 end
    local perYd = math.max(hi - lo, 0.3) / maxRange -- s per yard (floor: few far casts seen yet)
    -- earliest: wide margin. Rejecting a real hit shifts every later one by a missile (log 12-01 04:51:
    -- 0.17s point-blank hit refused at a 0.22s bound, the rest of the channel ran one missile late)
    return math.max(MIN_FLIGHT, lo - 0.2), math.min(EXT_CAP, hi + BLINK_YD * perYd + 0.2)
end
local function boundsOf(m)
    return Casts:FlightBounds(m.id, channelChild(m.id))
end

--- No group and no pet: every hit on our target is ours (other players tagging it aside).
function Casts.Alone()
    local S = ns.Secret
    return IsInGroup ~= nil and S.Bool(IsInGroup()) == false and not (UnitExists and S.Bool(UnitExists("pet")))
end

--- Is a health change at `now` plausibly missile `m` landing? (else: someone else's damage)
local function plausibleHit(m, now)
    local age, r = now - m.t, m.rec
    local lower = boundsOf(m)
    if age < lower then return false, string.format("sooner than point blank (%.2fs)", lower) end
    if not r then return true end
    -- landed no earlier than this channel's measured flight allows (minus the mob closing in)
    local interval = r.fired and #r.fired >= 2 and (r.fired[#r.fired] - r.fired[1]) / (#r.fired - 1) or 0.5
    if r.flyObs and age < math.max(lower, r.flyObs - math.max(MOVE_DRIFT, interval * MOVE_DRIFT_PER_S)) then
        return false, "earlier than this channel's flight"
    end
    -- missiles land about as far apart as they were fired (spacing shrinks a bit if the mob closes in)
    -- ...unless we are alone (no group, no pet) and this missile is already overdue: a lag spike delays one
    -- hit and the next lands right behind it (log 12-09 solo: hits at 0.83s and 0.49s, 0.1s apart, the 2nd
    -- refused -> a phantom 5th missile drawn). In a group the same timing is usually someone else's hit.
    if r.lastHitT and now - r.lastHitT < interval * 0.4 then
        local usual = Casts:TravelOf(m.id, m.band)
        if not (Casts.Alone() and usual and age > usual + interval * 0.4) then
            return false, "too close after the previous hit"
        end
    end
    return true
end

local function onHealth(unit)
    local now = GetTime()
    if unit == "target" and #missiles > 0 then
        -- the oldest missile in the air has hit
        -- drop missiles whose hit we missed: older than the cap, or (when a newer one is waiting) older
        -- than twice their expected flight. Otherwise each later hit is credited to the missile before it (log 12:47).
        while missiles[1] do
            local m, age = missiles[1], now - missiles[1].t
            -- a hit that fits the next missile's expected flight better than this one's: this one's hit
            -- was missed (log 13:10: every missile of a channel matched one too early, ~0.5s late)
            -- only this channel's MEASURED flight: a band's average can be far off (0-20 yd held
            -- 0.1s and 1.1s flights, log 12-01 04:34), and the first missile then got dropped
            local exp = missiles[2] and m.rec and m.rec.flyObs
            local nextAge = missiles[2] and now - missiles[2].t
            local _, upper = boundsOf(m) -- past max range + a blink: its hit was missed
            if age > upper or (exp and exp > 0 and age > exp + 0.15
                    and math.abs(nextAge - exp) < math.abs(age - exp) and plausibleHit(missiles[2], now)) then
                table.remove(missiles, 1)
                local r = m.rec -- its hit was missed: it landed about when expected (keeps hitTimes in order)
                if r then
                    r.hitTimes = r.hitTimes or {}
                    r.hitTimes[#r.hitTimes + 1] = math.min(now, m.t + (r.flyObs or age))
                end
                if ns.db.devMode then
                    ns.Log:Info("travel", m.name or "?", m.id, string.format("stale missile dropped age=%.2fs", age))
                end
            else
                break
            end
        end
    end
    -- ONE health change = ONE of our hits: a missile, our instant (Fire Blast) or our projectile in
    -- flight (Arcane Wrath), whichever fits its expected timing best. Before, a change was credited to a
    -- missile AND an in-flight cast, and instant-learned spells weren't tracked, so their hit became a missile.
    local best, bestDev, bestKind
    local function offer(kind, obj, dev)
        if not bestDev or dev < bestDev then best, bestDev, bestKind = obj, dev, kind end
    end
    local m = unit == "target" and missiles[1]
    if m then
        local ok, why = plausibleHit(m, now)
        if ok then
            local exp = (m.rec and m.rec.flyObs) or Casts:TravelOf(m.id, m.band) or 0.5
            offer("missile", m, math.abs(now - m.t - exp))
        elseif ns.db.devMode then
            ns.Log:Info("travel", m.name or "?", m.id, string.format("health change at age=%.2fs not ours: %s",
                now - m.t, why))
        end
    end
    if unit == "target" then
        while ownHitscan[1] and now - ownHitscan[1].t > HITSCAN_WINDOW do table.remove(ownHitscan, 1) end
        if ownHitscan[1] then offer("hitscan", ownHitscan[1], now - ownHitscan[1].t) end
        for _, rec in ipairs(inflight) do
            if rec.unit == "player" and rec.victim == unit and not rec.hitT then
                local learnedExp = Casts:TravelOf(rec.spellID, rec.band)
                local exp = learnedExp or 0.5
                -- far too early for its flight: someone else's hit right as ours left (log 12-01 05:31:
                -- Auto Shot learned 0.00s at 35 yd)
                -- (only with a known distance band: without one a spell may really have become instant)
                -- ...but within 10 yd a bolt lands almost at once: the 0-20 yd band's 0.78 s average refused
                -- 0.06-0.13 s hits of Arcane Wrath on mobs in melee (log 12-09), the bolt stayed drawn until the cap
                local tooEarly = rec.band and learnedExp and learnedExp >= 0.2 and now - rec.landedT < learnedExp * 0.4
                -- ...but not in the SAME instant the cast ended (log 12-14 12:36:40: a pet/DoT health change at
                -- +0.00 s took a Shadow Bolt within 10 yd, its segment dropped before the bolt hit). The real
                -- point-blank landings measured 0.06 s and more.
                if tooEarly and ns.Range:Near(unit) and now - rec.landedT >= NEAR_MIN_FLIGHT then
                    tooEarly = false
                    if ns.db.devMode then
                        ns.Log:Info("travel", rec.name or "?", rec.spellID,
                            string.format("hit at %.2fs taken: target within 10 yd", now - rec.landedT))
                    end
                end
                if not tooEarly then
                    offer("cast", rec, math.abs(now - rec.landedT - exp))
                end
            end
        end
    end
    -- two of our hits in the same frame make ONE health change (log 12-08: Arcane Wrath and the first missile
    -- landed together; the missile queue then ran one hit behind and learned ~1.4 s flights). When a cast or
    -- instant takes this change and the oldest missile was due now too, it landed in it: count it, learn nothing.
    if (bestKind == "cast" or bestKind == "hitscan") and m and plausibleHit(m, now) then
        local exp = (m.rec and m.rec.flyObs) or Casts:TravelOf(m.id, m.band) or 0.5
        if math.abs(now - m.t - exp) <= SAME_FRAME_SLACK then
            table.remove(missiles, 1)
            local r = m.rec
            if r then
                r.hitsSeen = (r.hitsSeen or 0) + 1
                r.hitTimes = r.hitTimes or {}
                r.hitTimes[#r.hitTimes + 1] = now
                r.lastHitT = now
            end
            if ns.db.devMode then
                ns.Log:Info("hit", "same health change also lands", m.name or "?", string.format("age=%.2fs", now - m.t))
            end
        end
    end
    -- the same for our bolt in flight when a missile / instant takes the change and the bolt is due or overdue
    -- (log 12-09: Arcane Blast and Arcane Wrath landed together, one health change, Wrath stayed until the cap)
    local alsoBolt
    if unit == "target" and (bestKind == "missile" or bestKind == "hitscan") then
        for _, rec in ipairs(inflight) do
            if rec.unit == "player" and rec.victim == unit and not rec.hitT then
                local exp = Casts:TravelOf(rec.spellID, rec.band) or 0.5
                if now - rec.landedT >= exp - SAME_FRAME_SLACK then
                    alsoBolt = rec
                    if ns.db.devMode then
                        ns.Log:Info("hit", "same health change also lands", rec.name or "?",
                            string.format("age=%.2fs", now - rec.landedT))
                    end
                    break
                end
            end
        end
    end
    if bestKind == "missile" then
        table.remove(missiles, 1)
        local delay = now - m.t
        local r = m.rec
        if r then
            -- hits seen drive the segment; flight = the LATEST hit's (the mob moves mid-channel)
            r.hitsSeen = (r.hitsSeen or 0) + 1
            r.hitTimes = r.hitTimes or {}
            r.hitTimes[#r.hitTimes + 1] = now
            r.flyObs = delay
            r.lastHitT = now
            noteFlight(m.id, delay)
            if r.tailUntil then r.tailUntil = math.max(r.tailUntil, (r.fired and r.fired[#r.fired] or now) + r.flyObs + 0.1) end
        end
        learnTravel(m.id, m.name, delay, m.band)
    elseif bestKind == "hitscan" then
        table.remove(ownHitscan, 1)
        if ns.db.devMode and m then
            ns.Log:Info("travel", "health change credited to our", best.name or "?", "not a missile")
        end
    end
    -- someone else's damage (allies, DoTs, regen): pinned segments must re-snapshot HP, or the chain
    -- (and a hardcast segment queued behind it) lags at the old HP edge (user 12-06)
    if unit == "target" and not bestKind then ns:Fire("ID_FOREIGN_HEALTH", unit) end
    if unit == "target" and ns.db.devMode and (#inflight > 0 or bestKind) then
        -- which of our hits a target health change went to (user 12-07: bar ran ahead with Shadow Bolt in
        -- flight while Drain Soul channelled)
        local age = bestKind == "cast" and best.landedT and (now - best.landedT) or (bestKind == "missile" and m and now - m.t)
        ns.Log:Info("hit", "target health ->", bestKind or "foreign (re-snapshot)",
            best and best.name or "", age and string.format("age=%.2fs", age) or "", "inflight=" .. #inflight)
    end
    if #inflight == 0 then return end
    for i = #inflight, 1, -1 do
        local rec = inflight[i]
        -- our own casts on the target: only the one chosen above; others (allies, enemies at us): any change
        local mine = unit == "target" and rec.unit == "player"
        if rec.victim == unit and not rec.hitT and (not mine or (bestKind == "cast" and best == rec)
                or rec == alsoBolt) then
            -- hit seen: learn the delay now, but keep the segment hitLinger longer so the HP bar moves first
            local linger = ns.db.hitLinger or 0
            rec.hitT = now
            if linger > 0 then
                rec.flightUntil = math.min(rec.flightUntil, now + linger)
            else
                table.remove(inflight, i)
            end
            if rec.spellID and rec.friendly and rec ~= alsoBolt then learnTravel(rec.spellID, rec.name, now - rec.landedT, rec.band) end
        end
    end
end
local lastTargetHealth = 0
ns:On("UNIT_HEALTH", function(unit)
    if unit == "target" then lastTargetHealth = GetTime() end
    onHealth(unit)
end)

-- A target hit report (UNIT_COMBAT WOUND) with no health change: two hits in one server update give one
-- UNIT_HEALTH (log 12-09: Arcane Blast then Arcane Wrath 0.15-0.25 s apart, only the first changed health).
-- Solo only: in a group the report is as likely a groupmate's. UNIT_COMBAT comes first in the frame, so wait.
local WOUND_WAIT = 0.05
ns:On("UNIT_COMBAT", function(unit, action)
    if unit ~= "target" or ns.Secret.Str(action) ~= "WOUND" then return end
    if #inflight == 0 and #missiles == 0 then return end
    local t = GetTime()
    C_Timer.After(WOUND_WAIT, function()
        if lastTargetHealth >= t - 0.001 or not Casts.Alone() then return end
        if ns.db.devMode then ns.Log:Info("hit", "target hit report without a health change: counted as one") end
        lastTargetHealth = GetTime()
        onHealth("target")
    end)
end)

--- Is a shot of our spell `spellID` in the air (cast, not yet hit)?
function Casts:OwnInFlight(spellID)
    for _, r in ipairs(inflight) do
        -- (also while a seen hit lingers: the HP bar hasn't moved yet)
        if r.unit == "player" and r.spellID == spellID and r.flightUntil > GetTime() then return true end
    end
    return false
end

--- A miss/resist/immune was reported on `victim`: its in-flight casts did no damage.
function Casts:DropInFlight(victim)
    for i = #inflight, 1, -1 do
        if inflight[i].victim == victim then table.remove(inflight, i) end
    end
end

--- Flight time of our channel's missiles: measured on this channel once a missile hit, else learned.
function Casts:MissileFlight(rec)
    if rec.flyObs then return rec.flyObs end
    return rec.childID and self:TravelOf(rec.childID, ns.Range:Band())
end

--- Iterate casts still to land: in progress (active) + in flight. for _, rec in Casts:Pending()
--- Is one of our casts (casting or in flight) on its way to `unit`? (nameplate overlays for
--- mouseover / focus casts at mobs that aren't our target)
function Casts:OwnHeadingTo(unit)
    local guid = ns.Secret.Str(UnitGUID(unit)) -- (secret in instance combat: plate frames match instead)
    local function heading(r)
        if r.unit ~= "player" or not r.destKnown then return false end
        if not ((guid and r.destGUID == guid) or ns.Units:PlateIsDest(unit, r)) then return false end
        -- heals at friendly plates are HoT business (OwnHots), not damage
        local harmful = r.spellID and C_Spell.IsSpellHarmful and ns.Secret.Bool(C_Spell.IsSpellHarmful(r.spellID))
        return harmful ~= false
    end
    if active.player and heading(active.player) then return true end
    for _, r in ipairs(inflight) do
        if heading(r) then return true end
    end
    return false
end

function Casts:Pending()
    prune()
    local now = GetTime()
    for i = #inflight, 1, -1 do
        local r = inflight[i]
        if r.flightUntil <= now then
            table.remove(inflight, i)
            if r.unit == "player" and ns.db.devMode and not r.hitT then
                ns.Log:Info("travel", r.name or "?", r.spellID, "no hit seen within the cap (UNIT_HEALTH on target missing?)")
            end
        end
    end
    for i = #tails, 1, -1 do
        local r = tails[i]
        -- missiles still unaccounted for (mob ran away: they fly longer): keep up to MISSILE_MAX
        local nHit = #(r.hitTimes or {})
        local _, upper = Casts:FlightBounds(r.childID, r.spellID)
        local flying = r.fired and nHit > 0 and nHit < #r.fired and now < r.fired[#r.fired] + upper
        if r.tailUntil <= now and not flying then table.remove(tails, i) end
    end
    local unit, idx, tidx = nil, 0, 0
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
        tidx = tidx + 1
        rec = tails[tidx]
        if rec then return rec.unit, rec end
    end
end

local function keepRecent(list)
    local keepAfter = GetTime() - OPENER_GRACE
    local kept = {}
    for _, c in ipairs(list) do if c.t >= keepAfter then kept[#kept + 1] = c end end
    return kept
end

ns:On("PLAYER_REGEN_DISABLED", function()
    if ns.Util.combatResumed then return end -- same fight continues: keep its casts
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

--- The spell ID we CAST for a meter entry the meter lists under another ID with the same name (Consecration:
--- cast 26573, meter 1280345, log 12-03), and how many of it landed this fight; nil when none.
function Casts:OwnCastIdByName(name)
    if not name then return nil end
    local best, n = nil, 0
    for _, c in ipairs(ownLanded) do
        if c.name == name then
            if best and best ~= c.id then return nil end -- several ranks: can't tell which the total is
            best, n = c.id, n + 1
        end
    end
    return best, n
end

--- Melee weapon strikes we landed this fight (Holy Strike, Raptor Strike...): seals proc on them too.
function Casts:OwnMeleeStrikes()
    local n = 0
    for _, c in ipairs(ownLanded) do
        if c.id and ns.Priors:IsWeaponBased(c.id) and not ns.Priors:IsRangedWeapon(c.id) then n = n + 1 end
    end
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

--- The channel (our spell ID) whose hits are `childID`, or nil.
function Casts:ChannelOf(childID)
    return channelChild(childID)
end

--- Is `channelID` known to hit with another spell ID?
function Casts:HasChild(channelID)
    for _, p in pairs(ns.store and ns.store.channelChild or {}) do
        if p == channelID then return true end
    end
    return false
end

--- { ticks, secs, casts } of our channel (casts = whole casts' worth channeled) `spellID` this fight, or nil.
function Casts:OwnChannel(spellID)
    return ownChannel[spellID]
end

--- Average tooltip damage of this fight's landed casts of `spellID` (what the tooltip said when cast).
function Casts:OwnTooltipAvg(spellID)
    local sum, n = 0, 0
    for _, c in ipairs(ownLanded) do
        if c.id == spellID and c.tip then sum, n = sum + c.tip, n + 1 end
    end
    return n > 0 and sum / n or nil
end

function Casts:ResetOwnCounts()
    wipe(missiles)
    wipe(ownChannel)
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

Casts._learnTravel = learnTravel -- for the offline sim
