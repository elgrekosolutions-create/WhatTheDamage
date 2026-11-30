-- Share: send learned data to one player, the party/raid, the guild or a custom chat channel, and merge
-- what other players send us.
--   wire:  LibSerialize -> LibDeflate (compress + addon-channel encoding) -> AceComm (chunks, throttling)
--   sent:  data WE learned (not starter data, not data others sent us), newest RING_SENT values per key.
--          Our own spells/heals/ticks/armor groups are skipped: they depend on our gear (as in the seed).
--   merge: never replaces anything. Each sender's values are kept per key (e.peers[sender], newest copy
--          per sender, at most MAX_PEERS senders) next to our own ring. Samples:ComputeMean blends them:
--          our own data first, theirs weighted down by age and faded out as our own data fills the window.
-- Nothing is sent or decoded in combat: sending refuses, received data waits until combat ends.
-- Everything received is validated (types, sizes, key prefixes) before it is merged.
local _, ns = ...

local Share = {}
ns.Share = Share

local PREFIX = "WTD1"
local PROTO = 1
local RING_SENT = 10
local MAX_KEYS = 8000
local MAX_BYTES = 2000000 -- encoded size we are willing to decode
local MAX_PENDING = 4
local MAX_PEERS = 5 -- senders kept per key (the oldest copy is dropped)

local OWN = { "^my", "^tick:", "^armor:grp:" }
-- meta fields that travel with a sample and their allowed types
local META = { name = "string", src = "string", kind = "string", icon = "any", level = "number",
    classification = "string", zone = "string", plevel = "number", armor = "number", school = "string",
    resist = "number", form = "number" }

local function shareableKey(key)
    if type(key) ~= "string" or #key == 0 or #key > 160 or key:find("|", 1, true) then return false end
    for _, pat in ipairs(OWN) do if key:find(pat) then return false end end
    return key:find("^[%a]+:") ~= nil
end
Share.ShareableKey = shareableKey

local function cleanString(s, max)
    if type(s) ~= "string" then return nil end
    s = s:gsub("|", "")
    return #s > 0 and s:sub(1, max or 80) or nil
end

local function cleanNumber(v, lo, hi)
    if type(v) ~= "number" or v ~= v then return nil end
    if v < (lo or -1e7) or v > (hi or 1e7) then return nil end
    return v
end

--- Did we learn this entry ourselves? (old entries carry no flag: not seeded/shared means ours)
local function isOwn(e) return e.own or (not e.seeded and not e.shared) end
Share.IsOwn = isOwn

--- Newest `n` values of an entry, oldest first.
local function recent(e, n)
    local RING = ns.Samples.RING
    local count = math.min(e.n, RING, n)
    local vals = {}
    for i = count - 1, 0, -1 do vals[#vals + 1] = e.ring[((e.idx - 1 - i) % RING) + 1] end
    return vals
end

---------------------------------------------------------------- build / encode

--- Payload table of everything we can share. Returns payload, key count.
function Share:Build()
    local samples, count = {}, 0
    for key, e in pairs(ns.store.samples) do
        if count < MAX_KEYS and e.n and e.n > 0 and isOwn(e) and shareableKey(key) then
            local s = { r = recent(e, RING_SENT), t = e.lastSeen }
            for field in pairs(META) do s[field] = e[field] end
            samples[key] = s
            count = count + 1
        end
    end
    local travel = {}
    for id, t in pairs(ns.store.travel or {}) do
        if type(id) == "number" and type(t) == "table" then travel[id] = { n = t.n, avg = t.avg } end
    end
    return { v = PROTO, ver = ns.version, samples = samples, npcSpells = ns.store.npcSpells or {},
        travel = travel, damaging = ns.store.damaging or {} }, count
end

local function libs()
    local LS = LibStub
    return LS and LS("LibSerialize", true), LS and LS("LibDeflate", true), LS and LS("AceComm-3.0", true)
end

function Share:Encode(payload)
    local ser, deflate = libs()
    local packed = ser:Serialize(payload)
    return deflate:EncodeForWoWAddonChannel(deflate:CompressDeflate(packed, { level = 9 }))
end

--- Payload table from a received message, or nil, reason.
function Share:Decode(msg)
    local ser, deflate = libs()
    if type(msg) ~= "string" or #msg > MAX_BYTES then return nil, "too large" end
    local compressed = deflate:DecodeForWoWAddonChannel(msg)
    local packed = compressed and deflate:DecompressDeflate(compressed)
    if not packed then return nil, "corrupt" end
    local ok, t = ser:Deserialize(packed)
    if not ok or type(t) ~= "table" then return nil, "corrupt" end
    if t.v ~= PROTO then return nil, "protocol " .. tostring(t.v) .. " (update the addon)" end
    return t
end

---------------------------------------------------------------- merge

local function cleanSample(s)
    if type(s) ~= "table" or type(s.r) ~= "table" then return nil end
    local ring = {}
    for i = 1, math.min(#s.r, RING_SENT) do
        local v = cleanNumber(s.r[i], 1, 1e6)
        if not v then return nil end
        ring[#ring + 1] = math.floor(v + 0.5)
    end
    if #ring == 0 then return nil end
    local meta = {}
    for field, kind in pairs(META) do
        local v = s[field]
        if kind == "string" then v = cleanString(v)
        elseif kind == "number" then v = cleanNumber(v)
        else v = (type(v) == "number" and cleanNumber(v)) or cleanString(v, 200) end
        meta[field] = v
    end
    return { r = ring, t = cleanNumber(s.t, 0, 4e9) }, meta
end

--- Entries that hold no data of our own show the peers' values (newest first) in their ring, so
--- counts, low/high and "has data" checks work as for any other entry.
local function rebuildRing(e)
    local list = {}
    for _, p in pairs(e.peers) do list[#list + 1] = p end
    table.sort(list, function(a, b) return (a.t or 0) < (b.t or 0) end)
    local ring = {}
    for _, p in ipairs(list) do for _, v in ipairs(p.r) do ring[#ring + 1] = v end end
    while #ring > ns.Samples.RING do table.remove(ring, 1) end
    e.ring, e.n, e.idx, e.median = ring, #ring, #ring, nil
end

local function dropOldestPeer(peers)
    local count, oldest, oldT = 0, nil, math.huge
    for who, p in pairs(peers) do
        count = count + 1
        if (p.t or 0) < oldT then oldest, oldT = who, p.t or 0 end
    end
    if count > MAX_PEERS then peers[oldest] = nil end
end

--- Merge a decoded payload. Returns added (new keys), updated (new values from this sender), kept.
function Share:Merge(t, sender)
    local store = ns.store
    local from = cleanString(sender, 60) or "?"
    local added, updated, kept = 0, 0, 0
    local seen = 0
    for key, s in pairs(type(t.samples) == "table" and t.samples or {}) do
        seen = seen + 1
        if seen > MAX_KEYS then break end
        local peer, meta = nil, nil
        if shareableKey(key) then peer, meta = cleanSample(s) end
        if peer then
            local e = store.samples[key]
            local isNew = not e
            if isNew then
                e = { n = 0, ring = {}, idx = 0, landed = 0, noDamage = 0, shared = true }
                store.samples[key] = e
            end
            local prev = e.peers and e.peers[from]
            if prev and (prev.t or 0) >= (peer.t or 0) then
                kept = kept + 1
            else
                local own = isOwn(e) and e.n > 0
                e.peers = e.peers or {}
                -- starter data only: keep it as a (low weight) peer, the entry becomes shared
                if not own and e.seeded and e.n > 0 then
                    e.peers[ns.Samples.STARTER] = { r = { unpack(e.ring, 1, math.min(e.n, ns.Samples.RING)) } }
                    e.seeded = nil
                end
                e.peers[from] = peer
                dropOldestPeer(e.peers)
                for field, v in pairs(meta) do if e[field] == nil then e[field] = v end end
                if not own then
                    e.shared, e.from = true, from
                    rebuildRing(e)
                end
                if isNew then added = added + 1 else updated = updated + 1 end
            end
        end
    end
    -- small tables: only fill what we don't know
    local n = 0
    for name, spells in pairs(type(t.npcSpells) == "table" and t.npcSpells or {}) do
        n = n + 1
        if n > MAX_KEYS then break end
        name = cleanString(name)
        if name and type(spells) == "table" then
            local known = store.npcSpells[name] or {}
            for id, amount in pairs(spells) do
                if type(id) == "number" and cleanNumber(amount, 1, 1e6) and not known[id] then known[id] = amount end
            end
            if next(known) then store.npcSpells[name] = known end
        end
    end
    for id, tr in pairs(type(t.travel) == "table" and t.travel or {}) do
        if type(id) == "number" and type(tr) == "table" and not store.travel[id]
            and cleanNumber(tr.n, 1, 1e6) and cleanNumber(tr.avg, 0, 10) then
            store.travel[id] = { n = tr.n, avg = tr.avg }
        end
    end
    for id, v in pairs(type(t.damaging) == "table" and t.damaging or {}) do
        if type(id) == "number" and v == true then store.damaging[id] = true end
    end
    ns.Samples:ClearCache()
    return added, updated, kept
end

---------------------------------------------------------------- send

local function say(...) print("|cff66ccffWhatTheDamage:|r", ...) end
Share.Say = say

--- Resolve a user-facing target ("group", "party", "raid", "guild", "whisper", "channel") to a
--- distribution + target for SendAddonMessage. Returns dist, target, label | nil, reason.
function Share:Resolve(kind, target)
    kind = (kind or ""):lower()
    local instance = LE_PARTY_CATEGORY_INSTANCE and IsInGroup(LE_PARTY_CATEGORY_INSTANCE)
        and not IsInGroup(LE_PARTY_CATEGORY_HOME)
    if kind == "group" then kind = IsInRaid() and "raid" or "party" end
    if kind == "party" or kind == "raid" then
        if kind == "raid" and not IsInRaid() then return nil, "you are not in a raid" end
        if not IsInGroup() then return nil, "you are not in a group" end
        if instance then return "INSTANCE_CHAT", nil, kind end
        return kind:upper(), nil, kind
    elseif kind == "guild" then
        if not IsInGuild() then return nil, "you are not in a guild" end
        return "GUILD", nil, "guild"
    elseif kind == "whisper" then
        target = target and target:gsub("^%s+", ""):gsub("%s+$", "")
        if not target or target == "" then return nil, "no player name" end
        return "WHISPER", target, target
    elseif kind == "channel" then
        target = target and target:gsub("^%s+", ""):gsub("%s+$", "")
        if not target or target == "" then return nil, "no channel name" end
        local id = GetChannelName(target)
        if not id or id == 0 then return nil, "you have not joined channel \"" .. target .. "\"" end
        return "CHANNEL", id, "channel " .. target
    end
    return nil, "unknown target \"" .. kind .. "\" (group, party, raid, guild, whisper <name>, channel <name>)"
end

--- Send our data. Returns true, or nil, reason (also printed).
function Share:Send(kind, target)
    local _, _, comm = libs()
    local function fail(why) say("not shared: " .. why); return nil, why end
    if not comm then return fail("AceComm not loaded") end
    if InCombatLockdown() then return fail("you are in combat") end
    if self.sending then return fail("still sending to " .. self.sending.label) end
    local dist, to, label = self:Resolve(kind, target)
    if not dist then return fail(to) end
    local payload, count = self:Build()
    if count == 0 then return fail("nothing learned yet") end
    local msg = self:Encode(payload)
    local job = { label = label, bytes = #msg, keys = count, nextPct = 25 }
    self.sending = job
    say(string.format("sharing %d entries (%.1f KB) with %s...", count, #msg / 1024, label))
    ns.Log:Info("share", "send", dist, tostring(to), "keys=" .. count, "bytes=" .. #msg)
    self:SendCommMessage(PREFIX, msg, dist, to, "BULK", function(_, sent, total)
        local pct = total > 0 and math.floor(100 * sent / total) or 100
        if sent >= total then
            self.sending = nil
            say("shared with " .. label .. ".")
            ns.Log:Info("share", "sent", label)
        elseif pct >= job.nextPct then
            job.nextPct = job.nextPct + 25
            ns.Log:Info("share", "progress", label, pct .. "%")
        end
    end)
    return true
end

---------------------------------------------------------------- receive

local ACCEPT = { WHISPER = "whisper", PARTY = "group", RAID = "group", INSTANCE_CHAT = "group",
    GUILD = "guild", CHANNEL = "channel" }
local pending = {}

local function isMe(sender)
    local me = ns.Secret.Str(UnitName("player"))
    local short = Ambiguate and Ambiguate(sender, "none") or sender
    return me and (short == me or sender == me)
end

function Share:Receive(msg, dist, sender)
    local cfg = ns.db.share
    local acc = ACCEPT[dist]
    if not acc or not cfg.accept[acc] or not sender or isMe(sender) then return end
    if InCombatLockdown() then
        if #pending < MAX_PENDING then pending[#pending + 1] = { msg, dist, sender } end
        return
    end
    local t, why = self:Decode(msg)
    if not t then
        ns.Log:Warn("share", "ignored data from", sender, why)
        return
    end
    local added, updated, kept = self:Merge(t, sender)
    ns.Log:Info("share", "received", sender, dist, "v" .. tostring(t.ver),
        "added=" .. added, "updated=" .. updated, "kept=" .. kept)
    say(string.format("received data from %s (%s): %d new, %d updated (blended with yours), %d unchanged.",
        sender, acc, added, updated, kept))
    ns:Fire("ID_SHARE_RECEIVED", sender, added, updated)
end

ns:On("PLAYER_REGEN_ENABLED", function()
    if #pending == 0 then return end
    local list = pending
    pending = {}
    for _, p in ipairs(list) do
        ns.Util.Queue(function() Share:Receive(p[1], p[2], p[3]) end)
    end
end)

ns:On("ID_LOGIN", function()
    local _, _, comm = libs()
    if not comm then
        ns.Log:Warn("share", "AceComm not loaded, sharing unavailable")
        return
    end
    comm:Embed(Share)
    Share:RegisterComm(PREFIX, function(_, msg, dist, sender)
        local ok, err = pcall(Share.Receive, Share, msg, dist, sender)
        if not ok then ns.Log:Error("share", err) end
    end)
end)
