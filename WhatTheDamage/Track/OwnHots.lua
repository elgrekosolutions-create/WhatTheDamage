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
    if rec.destKnown and (rec.destGUID or rec.destTok) then
        -- pinned to "target" without a GUID: only while that is still our target
        if not rec.destGUID and rec.destTok == "target" and rec.targetChanged then return nil, nil end
        return rec.destGUID, rec.destTok
    end
    -- a friendly target at cast start beats self-cast decided now (a hostile target by landing = "auto self-cast")
    if not rec.startFriendTok and ns.Casts.SelfCast(nil) then return S.Str(UnitGUID("player")), "player" end
    if lastSent and GetTime() - lastSent.t <= SENT_WINDOW and lastSent.name then
        local guid, tok = resolveName(lastSent.name)
        if guid or tok then return guid, tok end
    end
    -- pinned at cast start: the friendly target then (a switch before landing must not move the heal)
    if rec.startFriendTok then
        if rec.startFriendGUID then return rec.startFriendGUID, rec.startFriendTok end
        -- GUID secret: only while that is still our target
        if not rec.targetChanged then return nil, "target" end
        return nil, nil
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

--- Party heals (Wild Growth: "Heals the target and their party", user 12-13: only the target got it): the tooltip
--- says so. Memoized per spell ID.
local partyHeal = ns.Util.Memo(function(id)
    local text = ns.Priors:DescriptionText(id)
    return type(text) == "string" and text:find("and their party") ~= nil
end, 3600)

--- The recipient's party: in a raid (battlegrounds too) its subgroup, else player + party1-4. Members out of our
--- range (UnitInRange readable false) are left out; the "within N yards of the target" check can't be done.
local members = {}
local function partyOf(tok)
    wipe(members)
    local S = ns.Secret
    local function add(u)
        if UnitExists(u) and S.Bool(UnitIsDeadOrGhost(u)) ~= true and (u == "player" or S.Bool(UnitInRange(u)) ~= false) then
            members[#members + 1] = u
        end
    end
    if IsInRaid() then
        local idx = tok and S.Num(UnitInRaid(tok)) or S.Num(UnitInRaid("player"))
        local sub = idx and select(3, GetRaidRosterInfo(idx)) -- UnitInRaid is 1-based (raidN)
        sub = S.Num(sub)
        if not sub then return members end
        for i = 1, 40 do
            local _, _, g = GetRaidRosterInfo(i)
            if S.Num(g) == sub then add("raid" .. i) end
        end
    else
        add("player")
        for i = 1, 4 do add("party" .. i) end
    end
    return members
end

local function applyHot(rec, guid, tok, shield, over)
    local applied = GetTime() + ns.Util.Latency()
    -- no readable GUID: remember the token (only reliable until it changes meaning)
    local who = guid or ("token:" .. tostring(tok))
    store:Set(who .. ":" .. rec.spellID, {
        key = who .. ":" .. rec.spellID, spellID = rec.spellID, name = rec.name, icon = rec.icon, guid = guid, token = tok, shield = shield,
        applied = applied, expires = applied + over, over = over, interval = ns.Priors:TickInterval(rec.spellID),
    })
    ns.Log:Debug("ownhot", "applied", rec.name, rec.spellID, "on", tostring(tok), tostring(guid), "for", over)
    ns:Fire("ID_OWN_AURA_APPLIED", ns.OwnHots, who .. ":" .. rec.spellID, rec.spellID, tok, guid)
end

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
    if not guid and not tok then return end -- its friendly target can't be found any more (secret GUID, switched)
    applyHot(rec, guid, tok, shield, over)
    if not partyHeal(rec.spellID) then return end
    local n = 0
    for _, u in ipairs(partyOf(tok)) do
        local g = ns.Secret.Str(UnitGUID(u))
        -- the target itself is already done (same GUID; without GUIDs the token can't be compared, so it may repeat
        -- under another token: drawn once per bar anyway, since a bar shows one unit)
        if not (g and g == guid) and u ~= tok then applyHot(rec, g, u, shield, over); n = n + 1 end
    end
    ns.Log:Info("ownhot", rec.name, "party heal: also on", n, "group members")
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
