-- Auras: detailed buff/debuff tracker for watched units.
-- Each aura is copied field-by-field through Secret so the rest of the addon sees plain values.
-- Every harmful aura gets an `origin`: "mine" | "ally" | "enemy" | "unknown".
-- Fires ID_AURAS_CHANGED(unit).
local _, ns = ...

local Auras = {}
ns.Auras = Auras

local state = {}  -- [unit] = { harmful = {...}, helpful = {...}, t }

local function copy(a)
    local S = ns.Secret
    local points
    if a.points and not S.Is(a.points) then
        points = {}
        for i, p in ipairs(a.points) do points[i] = S.Num(p) end
    end
    return {
        auraInstanceID = S.Num(a.auraInstanceID),
        spellId = S.Num(a.spellId),
        name = S.Str(a.name),
        icon = S.Num(a.icon),
        duration = S.Num(a.duration),
        expirationTime = S.Num(a.expirationTime),
        applications = S.Num(a.applications),
        dispelName = S.Str(a.dispelName),
        sourceUnit = S.Str(a.sourceUnit),
        isFromPlayerOrPlayerPet = S.Bool(a.isFromPlayerOrPlayerPet),
        points = points,
    }
end

-- In instance combat Forever refuses aura reads from addons:
-- "Auras cannot be accessed when secret while tainted by 'WhatTheDamage'". Then we know nothing,
-- and show nothing new (only the player's already-known debuffs run out on their timers: blockedState).
local blockedLogged = {}

local function scan(unit, filter)
    local out = {}
    if not (C_UnitAuras and C_UnitAuras.GetAuraDataByIndex) then return out, false end
    for i = 1, 80 do
        local ok, a = pcall(C_UnitAuras.GetAuraDataByIndex, unit, i, filter)
        if not ok then
            local key = unit .. filter
            if not blockedLogged[key] then
                blockedLogged[key] = true
                ns.Log:Warn("auras", unit, filter, "unreadable:", a)
            end
            return {}, true
        end
        if not a then break end
        out[#out + 1] = copy(a)
    end
    return out, false
end

ns:On("PLAYER_REGEN_ENABLED", function() wipe(blockedLogged) end)

local function classify(a, mineIDs)
    local src = a.sourceUnit
    if src == "player" or src == "pet" or (a.auraInstanceID and mineIDs[a.auraInstanceID]) then return "mine" end
    if src and ns.Units:IsFriendlySource(src) then return "ally" end
    if a.isFromPlayerOrPlayerPet == true then return "ally" end
    if a.isFromPlayerOrPlayerPet == false then return "enemy" end
    return "unknown"
end

-- Once the client refuses aura reads (in combat, everywhere), every further attempt builds an
-- error + taint report: that made the game lag. Stop scanning until combat ends.
local refusedUntil = 0 -- GetTime() until which we don't try; math.huge = until combat ends
local EMPTY = { harmful = {}, helpful = {}, blocked = true }

local SCANNED = { player = true, target = true, focus = true } -- never all 40 raid members (UNIT_AURA spam)

-- Refused mid-fight: debuffs read before that keep running until their own expiration (a curse with
-- damage after 1 min vanished a few seconds in, 12-03; allies' DoTs on our target vanished, dungeon 12-08).
-- Dispels then go unseen. Target/focus: kept only while it is the same unit (a change or death drops it).
local function blockedState(unit)
    local prev = state[unit]
    if not prev or prev == EMPTY or not prev.harmful or #prev.harmful == 0 then return EMPTY end
    if unit ~= "player" and ns.Secret.Bool(UnitIsDeadOrGhost(unit)) == true then return EMPTY end
    if prev.kept then return prev end
    return { harmful = prev.harmful, helpful = {}, blocked = true, kept = true, t = prev.t }
end

local function rescan(unit)
    if not SCANNED[unit] or not ns.Units:IsWatched(unit) then return end
    if GetTime() < refusedUntil then
        state[unit] = blockedState(unit)
        return
    end
    if not UnitExists(unit) then
        state[unit] = nil
        ns:Fire("ID_AURAS_CHANGED", unit)
        return
    end
    local harmful, blocked = scan(unit, "HARMFUL")
    if blocked then
        refusedUntil = InCombatLockdown() and math.huge or (GetTime() + 5)
        state[unit] = blockedState(unit)
        ns:Fire("ID_AURAS_CHANGED", unit)
        return
    end
    -- "HARMFUL|PLAYER" = only ours; the most reliable way to recognise our own DoTs
    local mineIDs = {}
    for _, a in ipairs(scan(unit, "HARMFUL|PLAYER")) do
        if a.auraInstanceID then mineIDs[a.auraInstanceID] = true end
    end
    for _, a in ipairs(harmful) do a.origin = classify(a, mineIDs) end
    state[unit] = { harmful = harmful, helpful = (scan(unit, "HELPFUL")), blocked = blocked, t = GetTime() }
    ns:Fire("ID_AURAS_CHANGED", unit)
end

ns:On("UNIT_AURA", rescan)
ns:On("PLAYER_REGEN_ENABLED", function()
    refusedUntil = 0
    for _, unit in ipairs({ "player", "target", "focus" }) do rescan(unit) end
end)
-- UNIT_AURA is not guaranteed when a unit dies / goes out of range / aura data is secret:
-- rescan watched units periodically so stale DoTs can never stick on the bar.
ns:On("ID_LOGIN", function()
    ns.Util.Ticker("auras", 0.5, function()
        for _, unit in ipairs({ "player", "target", "focus" }) do
            if ns.Units:IsWatched(unit) then rescan(unit) end
        end
    end)
end)
-- A new target/focus must never inherit the previous unit's kept auras.
ns:On("PLAYER_TARGET_CHANGED", function() state.target = nil; rescan("target") end)
ns:On("PLAYER_FOCUS_CHANGED", function() state.focus = nil; rescan("focus") end)
ns:On("ID_READY", function() rescan("player") end)
ns:On("PLAYER_ENTERING_WORLD", function() rescan("player") end)

function Auras:Refused()
    return GetTime() < refusedUntil
end

function Auras:Get(unit)
    return state[unit]
end

--- DoTs on `unit`: timed harmful auras. On the player, our own (self-inflicted) ones are skipped.
function Auras:Dots(unit)
    local st = state[unit]
    local out = {}
    if not st then return out end
    local now = GetTime()
    for _, a in ipairs(st.harmful) do
        local expired = a.expirationTime and a.expirationTime > 0 and a.expirationTime <= now
        if a.duration and a.duration > 0 and not expired and not (unit == "player" and a.origin == "mine") then
            out[#out + 1] = a
        end
    end
    return out
end

function Auras:Signature(unit)
    local st = state[unit]
    if not st then return nil end
    local ids = {}
    for _, a in ipairs(st.helpful) do if a.spellId and ns.Modifiers[a.spellId] then ids[#ids + 1] = a.spellId end end
    for _, a in ipairs(st.harmful) do if a.spellId and ns.Modifiers[a.spellId] then ids[#ids + 1] = a.spellId end end
    return #ids > 0 and ids or nil
end
