-- Units: which unit tokens are "watched" (get a prediction bar) and which are damage sources.
local _, ns = ...

local Units = {}
ns.Units = Units

Units.IMPLEMENTED = { player = true, target = true, party = true, raid = true, nameplates = true, pets = true }

function Units:GroupOf(unit)
    if unit == "player" then return "player" end
    if unit == "target" then return "target" end
    if unit == "focus" then return "focus" end
    if unit == "pet" or unit:find("^partypet%d") or unit:find("^raidpet%d") then return "pets" end
    if unit:find("^party%d") then return "party" end
    if unit:find("^raid%d") then return "raid" end
    if unit:find("^nameplate%d") then return "nameplates" end
end

--- Grid row (ns.Show) of a unit as a damage/healing SOURCE: player, pet, party, raid, allies, enemies.
function Units:SourceRow(unit)
    if not unit then return "enemies" end
    if unit == "player" then return "player" end
    if unit == "pet" then return "pet" end
    if unit:find("^party%d") or unit:find("^partypet%d") then return "party" end
    if unit:find("^raid%d") or unit:find("^raidpet%d") then return "raid" end
    local S = ns.Secret
    if UnitExists(unit) and S.Bool(UnitCanAttack("player", unit)) == false then
        if S.Bool(UnitIsUnit(unit, "player")) == true then return "player" end
        if S.Bool(UnitInRaid and UnitInRaid(unit)) and IsInRaid() then return "raid" end
        if UnitInParty and S.Bool(UnitInParty(unit)) == true then return "party" end
        return "allies"
    end
    return "enemies"
end

function Units:IsWatched(unit)
    if not ns.db or not ns.db.enabled or not unit then return false end
    local g = self:GroupOf(unit)
    return g and ns.db.units[g] and self.IMPLEMENTED[g] or false
end

--- Enemy casters. "target"/"focus" only when they have no nameplate (else we'd count casts twice).
function Units:IsEnemySource(unit)
    if not unit then return false end
    if unit == "target" or unit == "focus" then
        if C_NamePlate and C_NamePlate.GetNamePlateForUnit and C_NamePlate.GetNamePlateForUnit(unit) then
            return false
        end
    elseif not (unit:find("^nameplate%d") or unit:find("^boss%d")) then
        return false
    end
    local hostile = ns.Secret.Bool(UnitCanAttack("player", unit))
    return hostile ~= false
end

--- Us and group members (outgoing damage onto our target).
function Units:IsFriendlySource(unit)
    if not unit then return false end
    return unit == "player" or unit == "pet" or unit:find("^party%d") ~= nil or unit:find("^raid%d") ~= nil
end

--- Visible nameplate unit tokens (set).
local nameplates = {}

-- Mob context by name: the damage meter only reports names, so remember level/classification
-- whenever a nameplate shows them readably. Session-only, capped.
local seen, seenCount, SEEN_MAX = {}, 0, 500
local function remember(unit)
    local S = ns.Secret
    local name, level = S.Str(UnitName(unit)), S.Num(UnitLevel(unit))
    if not name or not level or level <= 0 then return end
    if not seen[name] then
        if seenCount >= SEEN_MAX then wipe(seen); seenCount = 0 end
        seenCount = seenCount + 1
    end
    seen[name] = { level = level, classification = S.Str(UnitClassification(unit)) }
end
--- { level, classification } last seen for a mob name, or nil.
function Units:Seen(name) return name and seen[name] end

-- Enemy players we have seen, by name (the damage meter reports sources by name only).
-- Saved account-wide (WhatTheDamageDB.players) so per-player data keeps its class and level.
-- GUID is stored too: it is the stable ID, but it is secret in combat and the meter never gives it.
local PLAYERS_MAX = 2000
local playerCount -- counted once, then kept up to date (Prune may lower it: recounted next session)
local allyCount
--- Find or create the saved entry for `key` in store `which` ("players" = enemies, "allies").
local function playerEntry(which, key)
    local store = ns.store[which] or {}
    ns.store[which] = store
    local p = store[key]
    if p then return p end
    local count = which == "players" and playerCount or allyCount
    if not count then
        count = 0
        for _ in pairs(store) do count = count + 1 end
    end
    if count >= PLAYERS_MAX then
        -- full: drop the longest-unseen tenth in one go (not one scan per new player in a battleground)
        local list = {}
        for k, v in pairs(store) do list[#list + 1] = { k, v.seen or 0 } end
        table.sort(list, function(a, b) return a[2] < b[2] end)
        for i = 1, math.floor(PLAYERS_MAX / 10) do store[list[i][1]] = nil end
        count = count - math.floor(PLAYERS_MAX / 10)
    end
    count = count + 1
    if which == "players" then playerCount = count else allyCount = count end
    p = {}
    store[key] = p
    return p
end

--- Placeholder name the client gives a unit whose name isn't loaded yet (UNKNOWNOBJECT, "Unknown").
function Units.IsUnknownName(name)
    return name ~= nil and (name == "Unknown" or name == (UNKNOWNOBJECT or "Unknown") or name == UNKNOWN)
end

local function inGroup(unit)
    local S = ns.Secret
    return S.Bool(UnitInParty and UnitInParty(unit)) or S.Bool(UnitInRaid and UnitInRaid(unit) ~= nil) or false
end

local function rememberPlayer(unit)
    local S = ns.Secret
    if not UnitExists(unit) or not S.Bool(UnitIsPlayer(unit)) or S.Bool(UnitIsUnit(unit, "player")) then return end
    local hostile = S.Bool(UnitCanAttack("player", unit))
    if hostile == nil then return end
    -- a groupmate is an ally even while attackable (log 12-03: party member saved as an enemy player)
    if hostile and inGroup(unit) then hostile = false end
    -- mind controlled / charmed (ours or an enemy's), or same faction (duel, MC): attackable for now, but
    -- not an enemy player (user 12-08: allies saved as enemy players while mind controlled). Not noted at all.
    if hostile then
        local charmed = UnitIsCharmed and S.Bool(UnitIsCharmed(unit))
        local theirs = UnitFactionGroup and S.Str((UnitFactionGroup(unit)))
        local ours = UnitFactionGroup and S.Str((UnitFactionGroup("player")))
        if charmed or (theirs and ours and theirs == ours) then return end
    end
    local name, realm = UnitName(unit)
    name, realm = S.Str(name), S.Str(realm)
    if not name or Units.IsUnknownName(name) then return end
    local key = (realm and realm ~= "") and (name .. "-" .. realm) or name
    -- in our group now: not an enemy player (an old entry without learned data goes)
    if not hostile and inGroup(unit) and ns.store.players and ns.store.players[key] and not Units.HasPlayerData(key) then
        ns.store.players[key] = nil
    end
    -- us (UnitIsUnit is secret in battlegrounds, so it didn't catch it): never our own ally
    if key == ns.Util.FullName("player") or (name == S.Str(UnitName("player")) and not realm) then return end
    local which = hostile and "players" or "allies"
    local p = playerEntry(which, key)
    local _, class = UnitClass(unit)
    p.class = S.Str(class) or p.class
    local level = S.Num(UnitLevel(unit))
    if level and level > 0 then p.level = level end
    p.guid = S.Str(UnitGUID(unit)) or p.guid
    p.seen = time()
    if not hostile then
        -- friends / guild (Inspector filters); unreadable = keep what we knew
        local friend = p.guid and C_FriendList and C_FriendList.IsFriend and S.Bool(C_FriendList.IsFriend(p.guid))
        if friend ~= nil then p.friend = friend or nil end
        local guild = UnitIsInMyGuild and S.Bool(UnitIsInMyGuild(unit))
        if guild ~= nil then p.guild = guild or nil end
    end
end

--- The nameplate frame showing `unit`, or nil. Unlike GUIDs and UnitIsUnit (secret in instance combat,
--- log 20:59 Stockade), plate frames can always be compared: they identify a mob while its plate is up.
function Units:PlateOf(unit)
    if not (unit and C_NamePlate and C_NamePlate.GetNamePlateForUnit) then return nil end
    local ok, plate = pcall(C_NamePlate.GetNamePlateForUnit, unit)
    return ok and plate or nil
end

--- Is the nameplate unit `np` the same mob as the cast's destination? true / false
function Units:PlateIsDest(np, rec)
    local plate = self:PlateOf(np)
    if not plate then return false end
    if rec.destPlate then return plate == rec.destPlate end
    return rec.destGUID ~= nil and ns.Secret.Str(UnitGUID(np)) == rec.destGUID
end

--- Is the nameplate unit `np` our target? true / false / nil (np has no plate)
function Units:PlateIsTarget(np)
    local plate = self:PlateOf(np)
    if not plate then return nil end
    return plate == self:PlateOf("target") -- target without a plate -> it isn't this one
end

-- Where our cast goes: UNIT_SPELLCAST_SENT names the cast's target (mouseover, focus, @player macros,
-- click-casting). Matched to a unit token, best guess first (mobs share names: target wins).
local NAME_TOKENS = { "target", "mouseover", "focus", "player", "pet" }
for i = 1, 4 do NAME_TOKENS[#NAME_TOKENS + 1] = "party" .. i end
for i = 1, 40 do NAME_TOKENS[#NAME_TOKENS + 1] = "raid" .. i end
for i = 1, 40 do NAME_TOKENS[#NAME_TOKENS + 1] = "nameplate" .. i end

local baseName = ns.Util.BaseName

--- token, guid for a unit named `name`, or nil. Second return when nil: true if the target's name was
--- readable and is NOT `name` (the cast definitely went elsewhere), false if we can't tell.
function Units:ResolveName(name)
    local S = ns.Secret
    name = baseName(name)
    if not name or name == "" then return nil, false end
    -- Forever writes players as "Name Surname" (the surname is the realm part, log 12-13 BG: Regrowth on a groupmate
    -- resolved to nobody and followed the next target). Only players have that form; mobs keep their full name.
    local first = name:match("^([^ ]+) [^ ]+$")
    local targetDiffers = false
    for _, tok in ipairs(NAME_TOKENS) do
        if UnitExists(tok) then
            local n = baseName(S.Str(UnitName(tok)))
            if n == name or (first and n == first and S.Bool(UnitIsPlayer(tok)) == true) then
                return tok, S.Str(UnitGUID(tok))
            end
            if tok == "target" and n then targetDiffers = true end
        end
    end
    return nil, targetDiffers
end

local function lookup(store, name)
    if not store or not name then return nil end
    name = name:gsub("@.*$", "") -- per-spec key part ("Name@nFire")
    -- the damage meter writes "Name Surname" (Forever: realm = surname), we save "Name-Surname" (log 12-02 WSG)
    return store[name] or store[(name:gsub(" ", "-", 1))] or store[(name:match("^([^%- ]+)[%- ]"))]
end

--- Saved info { class, level, guid, seen } for an enemy player name ("Name", "Name-Realm" or the
--- meter's "Name Realm"), or nil.
function Units:Player(name) return lookup(ns.store.players, name) end

--- Saved info { class, level, guid, seen } for an allied player (party/raid/battleground/friendly plates).
function Units:Ally(name) return lookup(ns.store.allies, name) end

--- An enemy player the meter reported (combatSpellDetails: isMob=false, unitClassFilename) whose
--- nameplate we never read (battlegrounds: hit from out of sight). Saved without a level. Returns the entry.
function Units:NotePlayerFromMeter(name, class)
    if not name or name == "" or not class or self:Ally(name) then return self:Player(name) end
    local p = self:Player(name) or playerEntry("players", (name:gsub(" ", "-", 1)))
    p.class = p.class or class
    p.seen = time()
    return p
end

--- Spec token last detected for an enemy player ("nFire"), or nil.
function Units:PlayerSpec(name)
    local p = self:Player(name)
    return p and p.spec
end

--- Name part of an enemy player's learned keys: "Name@<spec>" once their spec is known, so data
--- learned in a new spec is kept apart from the old one. Reads fall back to the plain name.
--- Spec of any person (enemy player or ally): token, confidence 0-100, source ("talent" | "usage"), or nil.
--- Usage specs are assumptions from the abilities they fight with (Spec:NoteUsage).
function Units:SpecOf(name)
    local p = name and (self:Player(name) or self:Ally(name))
    if not (p and p.spec) then return nil end
    return p.spec, p.specConf or ns.Spec.CONF_TALENT, p.specFrom or "talent"
end

function Units:PlayerKey(name)
    local s = name and self:PlayerSpec(name)
    return s and (name .. "@" .. s) or name
end

-- enemy player spec: a signature spell (Spec.SIGNATURE, deep talent of one tree) seen cast with a
-- readable spell ID (mostly out of combat). A new spec only changes where new data is written.
local function enemySpec(unit, spellID)
    if not unit or unit == "player" or not ns.store or not ns.Spec then return end
    local S = ns.Secret
    local id = S.Num(spellID)
    if not id or not S.Bool(UnitIsPlayer(unit)) then return end
    local hostile = S.Bool(UnitCanAttack("player", unit))
    if hostile == nil then return end
    local name, realm = UnitName(unit)
    name, realm = S.Str(name), S.Str(realm)
    if not name then return end
    -- groupmates / friendly players too (allies store): their spec picks their default talents (PlayerModel)
    local full = (realm and realm ~= "") and (name .. "-" .. realm) or name
    local p = hostile and Units:Player(full) or (not hostile and Units:Ally(full))
    if not p or not p.class then return end
    local sname = ns.Util.EnName(id) -- English: the signature lists are English names
    local tok = sname and ns.Spec:TokenForSpell(p.class, sname)
    if tok and tok ~= p.spec then
        ns.Log:Info("spec", "enemy spec:", name, p.class, tostring(p.spec), "->", tok, "(" .. sname .. ")")
        p.spec, p.specFrom, p.specConf = tok, nil, nil -- a talent beats play style (Spec:NoteUsage)
    end
end
ns:On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellID) enemySpec(unit, spellID) end)

ns:On("PLAYER_TARGET_CHANGED", function() rememberPlayer("target") end)
-- our characters: class and level (the My characters tab), saved at login and on level-up
local function rememberMe()
    local me = ns.Util.FullName("player")
    if not me then return end
    local chars = ns.store.chars or {}
    ns.store.chars = chars
    local _, class = UnitClass("player")
    local c = chars[me] or {}
    c.class = ns.Secret.Str(class) or c.class
    c.level = ns.Secret.Num(UnitLevel("player")) or c.level
    c.seen = time()
    -- current spec + how many spec slots (dual spec): with one, data from an older spec is just older data
    c.spec = ns.Spec and ns.Spec:Token() or c.spec
    local groups = GetNumSpecGroups and ns.Secret.Num(GetNumSpecGroups())
    c.specGroups = groups or c.specGroups or 1
    chars[me] = c
end
ns:On("ID_LOGIN", rememberMe)
ns:On("ID_SPEC_CHANGED", rememberMe)
ns:On("PLAYER_LEVEL_UP", function() C_Timer.After(1, rememberMe) end)

-- we were saved as our own ally in battlegrounds (secret UnitIsUnit): drop that entry
ns:On("ID_LOGIN", function()
    -- (and our own characters saved as enemies: self-damage before the meter skipped it)
    local mine = { [ns.Util.FullName("player") or ""] = true, [ns.Secret.Str(UnitName("player")) or ""] = true }
    for _, e in pairs(ns.store.samples or {}) do if e.char then mine[e.char] = true end end
    for _, which in ipairs({ "allies", "players" }) do
        local list = ns.store[which]
        for k in pairs(mine) do if list and list[k] then list[k] = nil end end
    end
    -- damage "taken from" our own characters (self-damage learned as an enemy source): never real
    local names = {}
    for k in pairs(mine) do if k ~= "" then names[k] = true; names[(k:gsub("%-", " ", 1))] = true end end
    local dropped = 0
    for key in pairs(ns.store.samples or {}) do
        local who = key:match("^rate:name:(.+):%d+$") or key:match("^plrfight:(.+):%d+$")
            or key:match("^plr:(.+):%d+$") or key:match("^melee:name:(.+)$") or key:match("^cast:name:(.+)$")
        who = who and who:gsub("@.*$", "")
        if who and names[who] then ns.store.samples[key] = nil; dropped = dropped + 1 end
    end
    if dropped > 0 then ns.Log:Info("learn", "dropped " .. dropped .. " entries with our own character as the damage source") end
    -- names the client hadn't loaded ("Unknown") saved as people or damage sources (log 12-03)
    local unknown = 0
    for _, which in ipairs({ "allies", "players" }) do
        local list = ns.store[which] or {}
        for k in pairs(list) do if Units.IsUnknownName(k) then list[k] = nil; unknown = unknown + 1 end end
    end
    for key in pairs(ns.store.samples or {}) do
        local who = key:match("^rate:name:(.+):%d+$") or key:match("^melee:name:(.+)$") or key:match("^cast:name:(.+)$")
        if who and Units.IsUnknownName(who) then ns.store.samples[key] = nil; unknown = unknown + 1 end
    end
    -- groupmates (they have a meter standing) also saved as enemy players without any enemy data: allies only
    local withData = Units.PlayerDataNames()
    for k, a in pairs(ns.store.allies or {}) do
        -- (any ally, not only groupmates: a mind-controlled ally was saved as an enemy too, user 12-08)
        if ns.store.players and ns.store.players[k] and not Units.HasPlayerData(k, withData) then
            ns.store.players[k] = nil; unknown = unknown + 1
        end
    end
    if unknown > 0 then ns.Log:Info("learn", "dropped " .. unknown .. " unknown-name / groupmate-as-enemy entries") end
end)

--- Set of names with enemy data learned (one pass over the samples).
function Units.PlayerDataNames()
    local set = {}
    for k in pairs(ns.store.samples or {}) do
        local who = k:match("^plr:(.-)[:@]") or k:match("^plrfight:(.-)[:@]") or k:match("^rate:name:(.+):%d+$")
            or k:match("^melee:name:(.+)$") or k:match("^pow:plr:(.-)$") or k:match("^sp:plr:(.-)$")
        if who then set[(who:gsub("@.*$", ""))] = true end
    end
    return set
end

--- Any enemy data learned for player `key` ("Name-Surname")? `set` = Units.PlayerDataNames() when checking many.
function Units.HasPlayerData(key, set)
    set = set or Units.PlayerDataNames()
    return set[key] == true or set[(key:gsub("%-", " ", 1))] == true
end
-- allies: whole group on roster changes (battleground raids too), out of combat only (names may be secret)
local function rememberGroup()
    if InCombatLockdown() then return end
    local n = GetNumGroupMembers and GetNumGroupMembers() or 0
    local prefix = IsInRaid and IsInRaid() and "raid" or "party"
    for i = 1, n do rememberPlayer(prefix .. i) end
end
Units.RememberGroup = rememberGroup

-- Allied casts: UNIT_SPELLCAST_SUCCEEDED fires for party/raid members. Counted per name + spell when the
-- spell ID is readable (in instance combat it may be secret: UNCONFIRMED, logged as allyCasts unreadable=N),
-- so the meter's per-spell totals turn into per cast. Reset after each post-combat meter read.
local allyCasts, allyUnreadable = {}, 0
ns:On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellID)
    if not unit or not (unit:find("^party%d") or unit:find("^raid%d")) then return end
    local S = ns.Secret
    local id = S.Num(spellID)
    local name, realm = UnitName(unit)
    name, realm = S.Str(name), S.Str(realm)
    if not id or not name then allyUnreadable = allyUnreadable + 1; return end
    local full = (realm and realm ~= "") and (name .. "-" .. realm) or name
    local t = allyCasts[full] or {}
    allyCasts[full] = t
    t[id] = (t[id] or 0) + 1
end)
--- Casts of `spellID` by ally `full` ("Name-Surname") since the last reset, or 0.
function Units:AllyCasts(full, spellID) return allyCasts[full] and allyCasts[full][spellID] or 0 end
--- Clears the counts; returns how many ally casts had no readable spell ID / name.
function Units:ResetAllyCasts()
    local u = allyUnreadable
    allyCasts, allyUnreadable = {}, 0
    return u
end
ns:On("GROUP_ROSTER_UPDATE", rememberGroup)
ns:On("PLAYER_REGEN_ENABLED", function() ns.Util.Later("units:group", rememberGroup) end)
ns:On("NAME_PLATE_UNIT_ADDED", function(unit) nameplates[unit] = true; remember(unit); rememberPlayer(unit) end)
ns:On("NAME_PLATE_UNIT_REMOVED", function(unit) nameplates[unit] = nil end)
function Units:Nameplates()
    return nameplates
end

--- Hostile units that can hit us, in a stable order (reused table): every nameplate, plus target and focus
--- while they have no plate (log 12-10: a plate leaving the screen for 0.2-1.5 s took its attacker's next hit
--- off our bar with it).
local sources, PLATELESS = {}, { "target", "focus" }
function Units:AttackerUnits()
    wipe(sources)
    for np in pairs(nameplates) do sources[#sources + 1] = np end
    table.sort(sources)
    for _, u in ipairs(PLATELESS) do
        if UnitExists(u) and not self:PlateOf(u) and not (u == "focus" and ns.Secret.Bool(UnitIsUnit("focus", "target")) == true) then
            sources[#sources + 1] = u
        end
    end
    return sources
end

--- Pet units (ours, party members', raid members'): they get the full incoming-damage prediction.
function Units:IsPet(unit)
    return unit ~= nil and self:GroupOf(unit) == "pets"
end

--- Static info about a unit; every field may be nil if secret.
function Units:Describe(unit)
    local S = ns.Secret
    local guid = S.Str(UnitGUID(unit))
    local _, class = UnitClass(unit)
    return {
        guid = guid,
        npcID = ns.Util.NpcIdFromGUID(guid),
        name = S.Str(UnitName(unit)),
        level = S.Num(UnitLevel(unit)),
        classification = S.Str(UnitClassification(unit)),
        isPlayer = S.Bool(UnitIsPlayer(unit)),
        class = S.Str(class),
    }
end
