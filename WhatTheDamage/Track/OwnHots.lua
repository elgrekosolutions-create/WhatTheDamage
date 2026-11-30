-- OwnHots: our heal-over-time effects, tracked from OUR CASTS (aura reads are refused in combat)
-- and remembered by the RECIPIENT'S GUID, so they can be drawn on every bar showing that player:
-- player frame, target frame, party/raid frames, friendly nameplates.
--
-- Recipient: UNIT_SPELLCAST_SENT names the cast's target (covers mouseover / click-casting); we
-- resolve that name to a group member's GUID. Fallbacks: friendly target -> friendly mouseover -> us.
-- HoTs can't miss; a dispel/purge can't be seen, so a dispelled HoT stays until its timer ends.
-- Refresh = restart (classic-style). Death of the recipient clears it when drawn.
local _, ns = ...

local OwnHots = {}
ns.OwnHots = OwnHots

-- [guid .. ":" .. spellID] = { spellID, name, icon, applied, expires, over, interval, guid, token }
local hots = {}
local lastSent -- { name, t } from UNIT_SPELLCAST_SENT
local SENT_WINDOW = 3 -- s between SENT and SUCCEEDED (cast time is on top, handled by START)

local GROUP_TOKENS = { "player", "target", "focus", "mouseover" }
for i = 1, 4 do GROUP_TOKENS[#GROUP_TOKENS + 1] = "party" .. i end
for i = 1, 40 do GROUP_TOKENS[#GROUP_TOKENS + 1] = "raid" .. i end

local function baseName(n)
    return n and (n:match("^([^%-]+)") or n)
end

--- Find a unit token + GUID for a player name among group/target/focus/mouseover.
local function resolveName(name)
    local S = ns.Secret
    name = baseName(name)
    if not name then return nil end
    for _, tok in ipairs(GROUP_TOKENS) do
        if UnitExists(tok) then
            local n = baseName(S.Str(UnitName(tok)))
            if n == name then return S.Str(UnitGUID(tok)), tok end
        end
    end
end

local function friendly(tok)
    local S = ns.Secret
    return UnitExists(tok) and S.Bool(UnitIsFriend("player", tok)) == true
end

local function recipient()
    local S = ns.Secret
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
    local total, over = ns.Priors:OwnHot(rec.spellID)
    local shield
    if not total then
        -- our absorb shield: tracked the same way; used-up amount can't be seen -> full until it expires
        total, over = ns.Priors:OwnShield(rec.spellID)
        shield = total
    end
    if not total then return end
    local guid, tok = recipient()
    lastSent = nil
    local applied = GetTime() + ns.Util.Latency()
    -- no readable GUID: remember the token (only reliable until it changes meaning)
    local who = guid or ("token:" .. tostring(tok))
    hots[who .. ":" .. rec.spellID] = {
        spellID = rec.spellID, name = rec.name, icon = rec.icon, guid = guid, token = tok, shield = shield,
        applied = applied, expires = applied + over, over = over, interval = ns.Priors:TickInterval(rec.spellID),
    }
    ns.Log:Debug("ownhot", "applied", rec.name, rec.spellID, "on", tostring(tok), tostring(guid), "for", over)
end)

-- token-only HoTs on "target" lose their meaning when the target changes
ns:On("PLAYER_TARGET_CHANGED", function()
    for key, h in pairs(hots) do
        if not h.guid and h.token == "target" then hots[key] = nil end
    end
end)

local function prune(now)
    for key, h in pairs(hots) do
        if h.expires <= now then hots[key] = nil end
    end
end

--- Active own HoTs on whoever `unit` currently is.
-- stable order (see OwnDots): oldest first, then spell ID
local function byApplied(a, b)
    if a.applied ~= b.applied then return a.applied < b.applied end
    return (a.spellID or 0) < (b.spellID or 0)
end

function OwnHots:On(unit)
    local out = {}
    if not UnitExists(unit) or ns.Secret.Bool(UnitIsDeadOrGhost(unit)) then return out end
    local now = GetTime()
    prune(now)
    local guid = ns.Secret.Str(UnitGUID(unit))
    for _, h in pairs(hots) do
        if (guid and h.guid == guid) or (not h.guid and h.token == unit) then out[#out + 1] = h end
    end
    table.sort(out, byApplied)
    return out
end

--- Does `unit` have any of our HoTs? (cheap check used to decide which nameplates get an overlay)
function OwnHots:Has(unit)
    if next(hots) == nil then return false end
    local guid = ns.Secret.Str(UnitGUID(unit))
    if not guid then return false end
    local now = GetTime()
    for _, h in pairs(hots) do
        if h.guid == guid and h.expires > now then return true end
    end
    return false
end
