-- OwnHots: our heal-over-time effects, tracked from OUR CASTS (aura reads are refused in combat)
-- and remembered by the RECIPIENT'S GUID, so they can be drawn on every bar showing that player:
-- player frame, target frame, party/raid frames, friendly nameplates.
--
-- Recipient: UNIT_SPELLCAST_SENT names the cast's target (covers mouseover / click-casting); we
-- resolve that name to a group member's GUID. Fallbacks: friendly target -> friendly mouseover -> us.
-- HoTs can't miss. Early removal (cancel, dispel) is seen only where buffs are readable (see end of file).
-- Refresh = restart (classic-style). Death of the recipient clears it when drawn.
local _, ns = ...

local OwnHots = {}
ns.OwnHots = OwnHots

-- [guid .. ":" .. spellID] = { spellID, name, icon, applied, expires, over, interval, guid, token }
-- (Track/OwnEffects store: on a unit = same GUID, or the same token when the GUID was unreadable)
local store = ns.OwnEffects.New("ownhot", function(h, unit, guid)
    return (guid and h.guid == guid) or (not h.guid and h.token == unit)
end)
local lastSent -- { name, t } from UNIT_SPELLCAST_SENT
local SENT_WINDOW = 3 -- s between SENT and SUCCEEDED (cast time is on top, handled by START)

local function resolveName(name)
    local tok, guid = ns.Units:ResolveName(name)
    if tok then return guid, tok end
end

-- a unit our heal can land on: friendly NPCs usually can't be healed (the game self-casts instead, user 12-06)
local function friendly(tok)
    local S = ns.Secret
    return UnitExists(tok) and S.Bool(UnitCanAssist("player", tok)) == true
end

local function recipient(rec)
    local S = ns.Secret
    -- best: resolved when the cast STARTED (Track/Casts ownDest), so changing target mid-cast doesn't move it
    if rec.destKnown and (rec.destGUID or rec.destTok) then return rec.destGUID, rec.destTok end
    if ns.Casts.SelfCast(nil) then return S.Str(UnitGUID("player")), "player" end
    if lastSent and GetTime() - lastSent.t <= SENT_WINDOW and lastSent.name then
        local guid, tok = resolveName(lastSent.name)
        if guid or tok then return guid, tok end
    end
    for _, tok in ipairs({ "target", "mouseover" }) do
        if friendly(tok) then return S.Str(UnitGUID(tok)), tok end
    end
    return S.Str(UnitGUID("player")), "player"
end

ns:On("UNIT_SPELLCAST_SENT", function(unit, target)
    if unit ~= "player" then return end
    lastSent = { name = ns.Secret.Str(target), t = GetTime() }
end)

ns:On("ID_CAST_LANDED", function(rec)
    if rec.unit ~= "player" or not rec.spellID then return end
    -- channeled heals (bandages): drawn while channeling by Providers/Casts; they stop when the channel breaks
    if rec.channel then return end
    local total, over = ns.Priors:OwnHot(rec.spellID)
    local shield
    if not total then
        -- our absorb shield: tracked the same way; used-up amount can't be seen -> full until it expires
        total, over = ns.Priors:OwnShield(rec.spellID)
        shield = total
    end
    if not total then return end
    local guid, tok = recipient(rec)
    lastSent = nil
    local applied = GetTime() + ns.Util.Latency()
    -- no readable GUID: remember the token (only reliable until it changes meaning)
    local who = guid or ("token:" .. tostring(tok))
    store:Set(who .. ":" .. rec.spellID, {
        key = who .. ":" .. rec.spellID, spellID = rec.spellID, name = rec.name, icon = rec.icon, guid = guid, token = tok, shield = shield,
        applied = applied, expires = applied + over, over = over, interval = ns.Priors:TickInterval(rec.spellID),
    })
    ns.Log:Debug("ownhot", "applied", rec.name, rec.spellID, "on", tostring(tok), tostring(guid), "for", over)
    ns:Fire("ID_OWN_AURA_APPLIED", ns.OwnHots, who .. ":" .. rec.spellID, rec.spellID, tok, guid)
end)

-- token-only HoTs on "target" lose their meaning when the target changes
ns:On("PLAYER_TARGET_CHANGED", function()
    store:DropWhere(function(h) return not h.guid and h.token == "target" end)
end)

--- Active own HoTs on whoever `unit` currently is (oldest first).
function OwnHots:On(unit) return store:On(unit, false) end

--- Does `unit` have any of our HoTs? (cheap check used to decide which nameplates get an overlay)
function OwnHots:Has(unit) return store:Has(unit, function(h) return h.guid ~= nil end) end

-- Removed early (cancelled by right-click, dispelled, purged): when the unit's buffs are readable
-- (player/target/focus, mostly out of combat), drop our HoTs that are no longer among them.
local VERIFY_GRACE = 1 -- s after applying before the aura must be visible
ns:On("ID_AURAS_CHANGED", function(unit)
    if store:Empty() then return end
    local st = ns.Auras:Get(unit)
    if not st or st.blocked or not st.helpful then return end
    local present = {}
    for _, a in ipairs(st.helpful) do
        if not a.spellId and not a.name then return end -- secret entry: can't prove absence
        if a.spellId then present[a.spellId] = true end
        if a.name then present[a.name] = true end
    end
    local now = GetTime()
    local guid = ns.Secret.Str(UnitGUID(unit))
    store:DropWhere(function(h)
        return store.isOn(h, unit, guid) and now - h.applied > VERIFY_GRACE and not present[h.spellID]
            and not present[h.name or false]
    end)
end)

--- Our HoT was removed early (seen by AuraDelta: cancel / dispel).
function OwnHots:Remove(key, why) store:Remove(key, why) end
