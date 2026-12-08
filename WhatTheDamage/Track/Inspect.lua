-- Inspect: other players' gear, read out of combat with the client's inspect (like clicking "Inspect").
-- Their equipped items' stats are summed into players/allies[name].gear = { sp, heal, ap, str, agi, sta, int, spi, mhdps, rdps, ilvl,
-- items, t }, which PlayerModel uses as the starting point for their spell power / healing / weapon hit.
-- Who: groupmates, our target and mouseover, when CanInspect says yes (in range, not hostile - enemy players
-- can't be inspected). One request at a time, every few seconds, each person at most every 30 minutes.
-- Works on Forever: UNCONFIRMED (logged as "inspect" lines).
local _, ns = ...

local Inspect = {}
ns.Inspect = Inspect

local REFRESH = 30 * 60
local GAP = 3
local SLOTS = { 1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18 } -- not shirt (4) / tabard (19)
local queue, queued = {}, {}
-- primary stats (PlayerModel: talents like "spell damage = 60% of your Intellect" need them)
local PRIMARY = { ITEM_MOD_STRENGTH_SHORT = "str", ITEM_MOD_AGILITY_SHORT = "agi", ITEM_MOD_STAMINA_SHORT = "sta",
    ITEM_MOD_INTELLECT_SHORT = "int", ITEM_MOD_SPIRIT_SHORT = "spi" }
local busy -- { unit, guid, name, t }
local lastAsk = 0

local function recordOf(name, unit)
    local S = ns.Secret
    local p = ns.Units:Ally(name) or ns.Units:Player(name)
    if p then return p end
    if S.Bool(UnitIsPlayer(unit)) and S.Bool(UnitCanAttack("player", unit)) == false then
        local _, class = UnitClass(unit)
        ns.store.allies[name] = { class = S.Str(class), level = S.Num(UnitLevel(unit)), seen = time() }
        return ns.store.allies[name]
    end
end

function Inspect:Want(unit)
    if not unit or not UnitExists(unit) or InCombatLockdown() then return end
    local S = ns.Secret
    if S.Bool(UnitIsPlayer(unit)) ~= true or S.Bool(UnitIsUnit(unit, "player")) ~= false then return end
    if S.Bool(UnitCanAttack("player", unit)) ~= false then return end -- enemy players can't be inspected
    local name = ns.Util.FullName(unit)
    if not name or queued[name] then return end
    local p = ns.Units:Ally(name) or ns.Units:Player(name)
    if p and p.gear and p.gear.t and time() - p.gear.t < REFRESH then return end
    queued[name] = true
    queue[#queue + 1] = { unit = unit, name = name }
end

--- Equip-effect text of one item ("Increases damage and healing done by magical spells and effects by up to 12").
local function tooltipStats(link, acc)
    if not (C_TooltipInfo and C_TooltipInfo.GetHyperlink) then return end
    local ok, data = pcall(C_TooltipInfo.GetHyperlink, link)
    if not ok or type(data) ~= "table" or type(data.lines) ~= "table" then return end
    local sp, heal, ap = 0, 0, 0
    for _, l in ipairs(data.lines) do
        local t = ns.Secret.Str(l.leftText)
        if t then
            local n = tonumber(t:match("damage and healing done by magical spells and effects by up to (%d+)"))
            if n then sp, heal = sp + n, heal + n end
            n = tonumber(t:match("healing done by spells and effects by up to (%d+)"))
            if n then heal = heal + n end
            n = tonumber(t:match("damage done by %a+ spells and effects by up to (%d+)"))
            if n then sp = sp + n end
            n = tonumber(t:match("%+(%d+) Spell Power") or t:match("spell power by (%d+)"))
            if n then sp, heal = sp + n, heal + n end
            n = tonumber(t:match("%+(%d+) Attack Power") or t:match("[Aa]ttack [Pp]ower by (%d+)"))
            if n then ap = ap + n end
        end
    end
    acc.tsp, acc.theal, acc.tap = acc.tsp + sp, acc.theal + heal, acc.tap + ap
end

-- One item's stats into acc. Tooltip and item-info reads on items the client hasn't cached are slow, so
-- items are read in an ns.Util.Async task within a frame budget, never all at once (user 12-07: a lag spike on each inspect).
local function readItem(link, slot, acc)
    local getStats = (C_Item and C_Item.GetItemStats) or GetItemStats
    acc.items = acc.items + 1
    local ok, stats = pcall(getStats, link)
    if ok and type(stats) == "table" then
        for k, v in pairs(stats) do
            v = tonumber(v) or 0
            if k:find("SPELL_POWER") or k:find("SPELL_DAMAGE") then acc.sp = acc.sp + v end
            if k:find("SPELL_POWER") or k:find("HEALING") then acc.heal = acc.heal + v end
            if k:find("ATTACK_POWER") then acc.ap = acc.ap + v end
            local st = PRIMARY[k]
            if st then acc[st] = (acc[st] or 0) + v end
            if k == "ITEM_MOD_DAMAGE_PER_SECOND_SHORT" then
                if slot == 16 then acc.mhdps = v elseif slot == 18 then acc.rdps = v end
            end
        end
    end
    tooltipStats(link, acc)
    local lv = C_Item and C_Item.GetDetailedItemLevelInfo and C_Item.GetDetailedItemLevelInfo(link)
    acc.ilvl = acc.ilvl + (tonumber(lv) or 0)
end

--- Reads `unit`'s gear over several frames; done(gear) gets the result (nil = no items). The links are
--- taken now (cheap, and the inspect data may be cleared right after); the items are read later.
local function read(unit, done)
    local links = {}
    for _, slot in ipairs(SLOTS) do
        local link = ns.Secret.Str(GetInventoryItemLink(unit, slot))
        if link then links[#links + 1] = { link = link, slot = slot } end
    end
    if #links == 0 then done(nil); return end
    local acc = { sp = 0, heal = 0, ap = 0, tsp = 0, theal = 0, tap = 0, items = 0, ilvl = 0 }
    ns.Util.Async(function()
        for _, it in ipairs(links) do
            readItem(it.link, it.slot, acc)
            ns.Util.Yield() -- frame budget used up: continue next frame
        end
        if acc.items == 0 then done(nil); return end
        -- the stat table and the equip-effect text can both carry the same bonus: take the larger, never the sum
        done({ sp = math.max(acc.sp, acc.tsp), heal = math.max(acc.heal, acc.theal), ap = math.max(acc.ap, acc.tap),
            str = acc.str or 0, agi = acc.agi or 0, sta = acc.sta or 0, int = acc.int or 0, spi = acc.spi or 0,
            mhdps = acc.mhdps, rdps = acc.rdps, ilvl = math.floor(acc.ilvl / acc.items + 0.5), items = acc.items,
            t = time() })
    end)
end

local function step()
    if InCombatLockdown() then return end
    local now = GetTime()
    if busy and now - busy.t > 5 then busy = nil end -- no answer: give up on that one
    if busy or now - lastAsk < GAP or #queue == 0 then return end
    local job = table.remove(queue, 1)
    queued[job.name] = nil
    local unit = job.unit
    if not UnitExists(unit) or ns.Util.FullName(unit) ~= job.name then return end
    if not (CanInspect and NotifyInspect) or not CanInspect(unit) then return end
    if CheckInteractDistance and CheckInteractDistance(unit, 1) == false then return end
    busy = { unit = unit, name = job.name, guid = ns.Secret.Str(UnitGUID(unit)), t = now }
    lastAsk = now
    NotifyInspect(unit)
end

ns:On("INSPECT_READY", function(guid)
    if not busy or (guid and busy.guid and ns.Secret.Str(guid) ~= busy.guid) then return end
    local job = busy
    busy = nil
    local ok, err = pcall(read, job.unit, function(gear)
        if not gear then
            ns.Log:Info("learn", "inspect", job.name, "no items readable")
            return
        end
        local p = recordOf(job.name, job.unit)
        if p then p.gear = gear end
        ns.Log:Info("learn", "inspect", job.name, "items=" .. gear.items, "sp=" .. gear.sp, "heal=" .. gear.heal,
            "ap=" .. gear.ap, "mhdps=" .. tostring(gear.mhdps), "ilvl=" .. gear.ilvl)
    end)
    -- the player's own Inspect window may be using the data
    if ClearInspectPlayer and not (InspectFrame and InspectFrame:IsShown()) then ClearInspectPlayer() end
    if not ok then ns.Log:Warn("inspect", job.name, "read failed:", tostring(err)) end
end)

--- Our own gear, same reading as for others: chars[me].gear (My characters tab, player model). Out of combat,
--- at login and when equipment changes.
local function readMine()
    if InCombatLockdown() then return end
    local me = ns.Util.FullName("player")
    local chars = ns.store and ns.store.chars
    if not me or not chars then return end
    pcall(read, "player", function(gear)
        if not gear then return end
        -- our character sheet's stats (talent % already in them): PlayerModel shows these for us, not an estimate
        if UnitStat then
            local sheet = {}
            for i, k in ipairs({ "str", "agi", "sta", "int", "spi" }) do sheet[k] = ns.Secret.Num(select(2, UnitStat("player", i))) end
            if sheet.int then gear.sheet = sheet end
        end
        chars[me] = chars[me] or {}
        local old = chars[me].gear
        chars[me].gear = gear
        if not old or old.sp ~= gear.sp or old.heal ~= gear.heal or old.ap ~= gear.ap or old.ilvl ~= gear.ilvl
            or old.int ~= gear.int then
            ns.Log:Info("learn", "own gear", me, "items=" .. gear.items, "sp=" .. gear.sp, "heal=" .. gear.heal,
                "ap=" .. gear.ap, "mhdps=" .. tostring(gear.mhdps), "rdps=" .. tostring(gear.rdps), "ilvl=" .. gear.ilvl)
        end
    end)
end
local mineDue
local function wantMine()
    if mineDue then return end
    mineDue = true
    C_Timer.After(2, function() mineDue = nil; readMine() end) -- item links settle after the change
end
-- gear swapped in combat can't be read then: remember it, read once combat ends (not after every fight)
local mineDirty = false
ns:On("PLAYER_EQUIPMENT_CHANGED", function()
    if InCombatLockdown() then mineDirty = true else wantMine() end
end)

local function wantGroup()
    local n = GetNumGroupMembers and GetNumGroupMembers() or 0
    local prefix = IsInRaid() and "raid" or "party"
    for i = 1, (IsInRaid() and n or math.min(4, n)) do Inspect:Want(prefix .. i) end
end

ns:On("ID_LOGIN", function()
    ns.Util.Ticker("inspect", 1, step)
    wantGroup()
    wantMine()
end)
ns:On("GROUP_ROSTER_UPDATE", wantGroup)
ns:On("PLAYER_REGEN_ENABLED", function()
    ns.Util.Later("inspect:group", wantGroup)
    if mineDirty then mineDirty = false; wantMine() end -- own gear: only when it changed (perf log 12-07)
end)
ns:On("PLAYER_TARGET_CHANGED", function() Inspect:Want("target") end)
ns:On("UPDATE_MOUSEOVER_UNIT", function() Inspect:Want("mouseover") end)
