-- Explorer: browse everything the addon has learned (WhatTheDamageDB.samples).
-- Left: categories. Top: search box. Middle: sortable table (Blizzard ScrollBox, no library).
-- Bottom: details of the selected row (recent values, context). Reads stored data only, so it is
-- safe in and out of combat (nothing here is a secret value).
local _, ns = ...

local Explorer = {}
ns.Explorer = Explorer

-- category -> key patterns. First match wins; "other" catches the rest.
local CATS = {
    { id = "mine",   label = "My spells",      match = { "^my:" } },
    { id = "heals",  label = "My heals",       match = { "^myheal:" } },
    { id = "ticks",  label = "My ticks",       match = { "^tick:" } },
    { id = "myextra", label = "My seals/weapon", match = { "^myseal:", "^myjudge:", "^mypet:", "^myweap", "^mychanfull:", "^myarea:" } },
    { id = "players", label = "Enemy players", player = true },
    { id = "allies", label = "Allied players", match = { "^ally", "^sp:ally:" } },
    { id = "power",  label = "Enemy power", match = { "^sp:", "^mod:", "^cls:" } },
    { id = "armor",  label = "Armor groups",   match = { "^armor:grp:" } },
    { id = "melee",  label = "Mob melee",      match = { "^melee:name:", "^melee:npc:" }, mob = true },
    { id = "casts",  label = "Mob spells",     match = { "^npc:", "^cast:name:", "^rate:name:", "^spell:" }, mob = true },
    { id = "dots",   label = "DoTs on me",     match = { "^dot:" } },
    { id = "zones",  label = "Per zone",       match = { "^melee:zone:", "^cast:zone:" } },
    { id = "all",    label = "Everything",     match = { "" } },
}

Explorer.CATS = CATS
local COLS = {
    { id = "name",  label = "Ability",  width = 180 },
    { id = "group", label = "Source",   width = 130 },
    { id = "spec",  label = "Spec",     width = 120 },
    { id = "mean",  label = "Learned",  width = 65, num = true },
    { id = "used",  label = "Predicts", width = 65, num = true },
    { id = "direct", label = "Instant", width = 60, num = true },
    { id = "over",  label = "Over time", width = 70, num = true },
    { id = "min",   label = "Low",      width = 55, num = true },
    { id = "max",   label = "High",     width = 55, num = true },
    { id = "n",     label = "Samples",  width = 60, num = true },
    { id = "age",   label = "Last seen", width = 80, num = true },
}

local spellName = ns.Util.SpellName

local className = ns.Util.ClassName

--- Turn a sample key into display parts: ability name, group label, class token (for colour).
local describeBase
--- describe() plus the spec the data was learned in (own keys "...@<token>", enemy player keys
--- "plr:Name@<token>:id"), as a readable label for the Spec column ("" when not known).
local function describe(key, e)
    local base, spec = key:match("^([^@]*)@([^:]+)$")
    if base then
        local name, group, class = describeBase(base, e)
        return name, group, class, ns.Spec:Label(spec, class)
    end
    local name, group, class = describeBase(key, e)
    local who, pspec = tostring(group):match("^(.-)@(.+)$")
    if who then
        local p = ns.Units:Player(who)
        return name, who, class, ns.Spec:Label(pspec, class or (p and p.class))
    end
    return name, group, class, ""
end

describeBase = function(key, e)
    local p = { strsplit(":", key) }
    local kind = p[1]
    local ALLY_SUFFIX = { ally = " (dmg/s)", allyheal = " (heal/s)", allycast = "", allyhealcast = " (heal)",
        allyfight = " (per fight)", allyhealfight = " (heal per fight)" }
    if ALLY_SUFFIX[kind] then
        local id = p[#p]
        local who = key:match("^%a+:(.+):%d+$")
        local a = ns.Units:Ally(who)
        return (e.name or spellName(id) or ("spell " .. id)) .. ALLY_SUFFIX[kind], who, a and a.class
    elseif kind == "sp" and p[2] == "ally" then
        local who = key:match("^sp:ally:(.+)$")
        local a = ns.Units:Ally(who)
        return "Spell power (learned)", who, a and a.class
    elseif kind == "tick" then
        return (e.name or spellName(p[2]) or ("spell " .. p[2])) .. " (per tick)", e.char or "(older data)", e.charClass
    elseif kind == "myseal" then
        return (e.name or p[2]) .. " (per melee hit)", e.char or "(older data)", e.charClass
    elseif kind == "myjudge" then
        return e.name or ("Judgement (" .. tostring(p[2]) .. ")"), e.char or "(older data)", e.charClass
    elseif kind == "mypet" then
        return "Pet attack (per hit)", e.char or "(older data)", e.charClass
    elseif kind == "myweappct" or kind == "myweapeff" or kind == "myweapmob" then
        local band = tonumber(p[3])
        local wname = p[2] == "wand" and "Wand" or p[2] == "ranged" and "Ranged" or "Melee"
        if kind == "myweapeff" then
            return wname .. " weapon hit (% of expected after armor)", e.char or "(older data)", e.charClass
        elseif kind == "myweapmob" then
            return wname .. " weapon hit vs " .. tostring(e.mob or p[3]) .. " (% of sheet)", e.char or "(older data)", e.charClass
        end
        return wname .. " weapon hit (% of sheet"
            .. (band and (", mobs " .. band .. "-" .. (band + 4)) or "") .. ")", e.char or "(older data)", e.charClass
    elseif kind == "myweap" then
        return (p[2] == "ranged" and "Ranged" or "Melee") .. " weapon hit (older data)", e.char or "(older data)", e.charClass
    elseif kind == "mychanfull" or kind == "mychan" then
        local what = kind == "mychan" and " (per sec channeled)" or " (whole channel)"
        return (e.name or spellName(p[2]) or ("spell " .. p[2])) .. what, e.char or "(older data)", e.charClass
    elseif kind == "myarea" then
        return (e.name or spellName(p[2]) or ("spell " .. p[2])) .. " (per cast, all targets)", e.char or "(older data)", e.charClass
    elseif kind == "myratio" or kind == "myratiow" then
        return (e.name or spellName(p[2]) or ("spell " .. p[2])) .. " (% of tooltip)", e.char or "(older data)", e.charClass
    elseif kind == "my" or kind == "myheal" then
        return e.name or spellName(p[2]) or ("spell " .. p[2]), e.char or "(older data)", e.charClass
    elseif kind == "cls" then
        return e.name or spellName(p[3]) or ("spell " .. tostring(p[3])), className(p[2]), p[2]
    elseif kind == "plr" or kind == "plrfight" then
        local who = ns.Units:Player(p[2])
        return (e.name or spellName(p[3]) or ("spell " .. tostring(p[3]))) .. (kind == "plr" and " (per cast)" or " (per fight)"),
            p[2], who and who.class
    elseif kind == "npc" then
        return e.name or spellName(p[3]) or ("spell " .. tostring(p[3])), e.src or ("npc " .. p[2])
    elseif kind == "spell" or kind == "dot" then
        return e.name or spellName(p[2]) or ("spell " .. tostring(p[2])), e.src or "Unknown source"
    elseif kind == "melee" and p[2] == "zone" then
        return "Melee per hit (" .. tostring(p[4]) .. ")", p[3]
    elseif kind == "cast" and p[2] == "zone" then
        return "Enemy cast (" .. tostring(p[4] or "all") .. ")", p[3]
    elseif kind == "melee" then
        return "Melee per hit", e.src or p[3]
    elseif kind == "cast" then
        return "Enemy cast per hit", e.src or p[3]
    elseif kind == "rate" then
        -- source = the plain name, like that mob's / player's other rows (one entry in the Source filter)
        local key3 = key:match("^rate:name:(.+):%d+$") or p[3]
        return ((e.name and e.name ~= key3 and e.name) or spellName(p[#p]) or ("spell " .. tostring(p[#p]))) .. " (per sec)",
            e.src or key3
    elseif kind == "sp" and p[2] == "plr" then
        local who = ns.Units:Player(p[3])
        return "Spell power (learned)", p[3], who and who.class
    elseif kind == "mod" then
        local lv = "level " .. tostring(p[4]) .. "-" .. tostring((tonumber(p[4]) or 0) + 4)
        return (p[2] == "done" and "Damage they do to me, % of estimate (" or "My spells on them, % of on mobs (") .. lv .. ")",
            className(p[3]), p[3]
    elseif kind == "armor" then
        return "Physical vs " .. tostring(p[3]) .. " (% of mob)", e.char or "Armor group", e.charClass
    end
    return e.name or key, e.src or kind
end

--- Source name of a key that stores one, for matching against known enemy players.
local function sourceName(key)
    return key:match("^plr:(.+):%d+$") or key:match("^plrfight:(.+):%d+$")
        or key:match("^melee:name:(.+)$") or key:match("^cast:name:(.+)$")
        or key:match("^rate:name:(.+):%d+$")
end

local function inCat(key, cat)
    local who = sourceName(key)
    local isPlayer = who ~= nil and ns.Units:Player(who) ~= nil
    if cat.player then return isPlayer end
    -- mob categories: an enemy player's melee/casts belong under Enemy players only
    -- (allies too: a duel / world PvP fight against someone later grouped with, log 12-06 Moqoro)
    if cat.mob and who and (isPlayer or ns.Units:Ally(who)) then return false end
    for _, pat in ipairs(cat.match) do
        if key:find(pat) then return true end
    end
end
Explorer.InCat = inCat

--- Low/high over the same recent window the average uses (ns.db.sampleWindow, newest first), so
--- old values from a lower level or older gear drop out of all three. Returns lo, hi, count.
local function recent(e)
    local size = #e.ring
    local count = math.min(e.n, size, ns.db.sampleWindow or size)
    local lo, hi
    for i = 0, count - 1 do
        local v = e.ring[((e.idx - 1 - i) % size) + 1]
        if v then
            if not lo or v < lo then lo = v end
            if not hi or v > hi then hi = v end
        end
    end
    return lo, hi, count
end

--- Instant and over-time parts of one of our casts (tooltip shares; the meter gives one total
--- per spell, so the split is the tooltip's). nil, nil for anything that is not a hybrid spell.
local function split(key, mean)
    local kind, id = key:match("^(my%a*):(%d+)")  -- also "my:707@r1" (spec keys)
    id = tonumber(id)
    if not id or not mean then return nil, nil end
    local share
    if kind == "myheal" then
        -- direct-only heal (no HoT part in the tooltip): all instant
        share = ns.Priors:OwnHot(id) and (1 - ns.Priors:HotShare(id)) or 1
    else
        local parts = ns.Priors:OwnSpellParts(id)
        if not (parts and parts.dot) then return nil, nil end
        share = ns.Priors:DirectShare(id)
    end
    if share >= 1 then return mean, nil end
    if share <= 0 then return nil, mean end
    return mean * share, mean * (1 - share)
end
Explorer.Split = split

--- Rows for one category, filtered by search text, class token and source name. Pure data (tested by the sim).
-- unfiltered rows per category, reused until the learned data changes (Samples.gen) or 10 s pass (people
-- stores, ages). Inspector rebuilt them 5-6 times per refresh: 100 ms hitches (perf log 12-07 12:47).
local rowsCache = {}
local ROWS_TTL = 10
--- What the cached UI lists depend on: learned data (Samples.gen) and the people stores (players, allies,
--- characters: added to without a sample). Counting them is cheap next to rebuilding the rows.
function Explorer.DataSig()
    local n = 0
    local st = ns.store or {}
    for _, t in ipairs({ st.players or {}, st.allies or {}, st.chars or {} }) do for _ in pairs(t) do n = n + 1 end end
    return ns.Samples.gen .. ":" .. n
end
function Explorer:Rows(catId, search, classFilter, sourceFilter)
    if (search == nil or search == "") and not classFilter and not sourceFilter and catId then
        local c = rowsCache[catId]
        local t = GetTime()
        local sig = Explorer.DataSig()
        if c and c.sig == sig and t - c.t < ROWS_TTL then return c.rows end
        local rows = self:RowsUncached(catId)
        rowsCache[catId] = { rows = rows, sig = sig, t = t }
        return rows
    end
    return self:RowsUncached(catId, search, classFilter, sourceFilter)
end

function Explorer:RowsUncached(catId, search, classFilter, sourceFilter)
    local cat
    for _, c in ipairs(CATS) do if c.id == catId then cat = c end end
    cat = cat or CATS[1]
    search = search and search ~= "" and search:lower() or nil
    local rows, now = {}, time()
    -- enemy players whose class was secret when seen: the class of any spell they hit us with
    local spellClass = {}
    if cat.player then
        for key in pairs(ns.store.samples) do
            local who = sourceName(key)
            local sid = who and not spellClass[who] and tonumber(key:match(":(%d+)$"))
            if sid then spellClass[who] = ns.EnemyPower:ClassOf(sid) end
        end
    end
    for key, e in pairs(ns.store.samples) do
        if e.n and e.n > 0 and inCat(key, cat) then
            local name, group, class, spec = describe(key, e)
            if not class and cat.player then
                local who = ns.Units:Player(sourceName(key))
                class = who and who.class
                class = class or spellClass[sourceName(key)]
            end
            local hay = (tostring(name) .. " " .. tostring(group) .. " " .. spec .. " " .. key):lower()
            if (not search or hay:find(search, 1, true)) and (not classFilter or class == classFilter)
                and (not sourceFilter or tostring(group) == sourceFilter) then
                local mean = ns.Samples:Mean(key, ns.db.sampleWindow)
                local learned, floor = mean, nil
                local healID = tonumber(key:match("^myheal:(%d+)$"))
                if healID and mean then
                    -- meter healing excludes overhealing: the tooltip (with our spell power) is the floor
                    local hot = ns.Priors:OwnHot(healID)
                    floor = hot and hot / ns.Priors:HotShare(healID)
                    -- (kept as "used": the prediction; "mean" stays what the meter really reported)
                end
                local predicts
                -- per-cast rows only: a per-second row next to a per-cast prediction read as a mistake
                local allyWho, allyID = key:match("^allycast:(.+):(%d+)$")
                if allyWho then
                    -- one cast from their tooltip + spell power (learned from counted casts, else gear guess)
                    predicts = ns.EnemyPower:AllyEstimate(tonumber(allyID), allyWho)
                end
                local lo, hi, used = recent(e)
                local direct, over = split(key, mean)
                rows[#rows + 1] = {
                    learned = learned, floor = floor,
                    used = predicts or ((floor and mean and floor > mean) and floor
                        or ((key:find("^ally:") or key:find("^allyheal:") or key:find("^ally%a*fight:")) and -1 or mean or 0)),
                    key = key, e = e, name = tostring(name), group = tostring(group), class = class, spec = spec,
                    mean = mean or 0, min = lo or 0, max = hi or 0, n = used, total = e.n, direct = direct or -1, over = over or -1,
                    age = e.lastSeen and (now - e.lastSeen) or math.huge,
                }
            end
        end
    end
    return rows
end

--- Average per class over every cls: key (each spell weighted equally). For the "Enemy players" header.
function Explorer:ClassSummary()
    local sum = {}
    for key, e in pairs(ns.store.samples) do
        local cls = key:match("^cls:([^:]+):")
        if cls and e.n > 0 then
            local mean = ns.Samples:Mean(key, ns.db.sampleWindow)
            local s = sum[cls] or { spells = 0, total = 0, n = 0 }
            s.spells, s.total, s.n = s.spells + 1, s.total + (mean or 0), s.n + e.n
            sum[cls] = s
        end
    end
    return sum
end

local function ageText(sec)
    if sec == math.huge then return "-" end
    if sec < 3600 then return math.floor(sec / 60) .. "m" end
    if sec < 86400 then return math.floor(sec / 3600) .. "h" end
    return math.floor(sec / 86400) .. "d"
end

local function fmt(v) return v >= 10000 and string.format("%.1fk", v / 1000) or tostring(math.floor(v + 0.5)) end

---------------------------------------------------------------- frame

function Explorer:Build()
    if self.frame then return self.frame end
    local W = ns.Widgets
    ns.db.explorer = ns.db.explorer or { point = "CENTER", x = 0, y = 0 }
    local f = CreateFrame("Frame", "WhatTheDamageExplorer", UIParent, "BasicFrameTemplateWithInset")
    f:SetSize(1186, 560)
    f:SetFrameStrata("DIALOG")
    f:SetToplevel(true) -- clicking it brings it above the log window
    -- the window opened or clicked last is drawn on top (both are DIALOG strata)
    f:HookScript("OnShow", f.Raise)
    f:HookScript("OnMouseDown", f.Raise)
    -- solid backdrop: the template's inset is see-through, which made the rows hard to read
    local bg = f:CreateTexture(nil, "BACKGROUND", nil, -8)
    bg:SetPoint("TOPLEFT", 4, -24); bg:SetPoint("BOTTOMRIGHT", -4, 4)
    bg:SetColorTexture(0.05, 0.05, 0.07, 0.96)
    W.Movable(f, ns.db.explorer)
    f.TitleText:SetText("WhatTheDamage? — Learned data")
    tinsert(UISpecialFrames, f:GetName())
    self.frame = f
    self.cat, self.sortCol, self.sortDesc = "mine", "age", false -- most recently seen first

    -- categories
    self.catButtons = {}
    for i, c in ipairs(CATS) do
        local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        b:SetSize(120, 24)
        b:SetPoint("TOPLEFT", 12, -34 - (i - 1) * 27)
        b:SetText(c.label)
        b:SetScript("OnClick", function()
            Explorer.cat, Explorer.selected, Explorer.classFilter, Explorer.sourceFilter = c.id, nil, nil, nil
            Explorer.page = 1
            Explorer:Refresh()
        end)
        b.catId = c.id
        self.catButtons[#self.catButtons + 1] = b
    end
    f:HookScript("OnShow", function() Explorer:LayoutCats() end)

    -- search
    local search = CreateFrame("EditBox", nil, f, "SearchBoxTemplate")
    search:SetSize(220, 20)
    search:SetPoint("TOPLEFT", 148, -34)
    -- debounced: each refresh scans every learned key, not something to do per keystroke
    search:HookScript("OnTextChanged", function(eb)
        local token = {}
        Explorer.searchToken = token
        C_Timer.After(0.3, function()
            if Explorer.searchToken ~= token then return end
            Explorer.search, Explorer.page = eb:GetText(), 1
            Explorer:Refresh()
        end)
    end)
    -- filters: class and source (player / character / mob), built from the current category's rows
    local function dropdown(width, label, field, anchor)
        local dd = CreateFrame("DropdownButton", nil, f, "WowStyle1DropdownTemplate")
        dd:SetWidth(width)
        dd:SetPoint("LEFT", anchor, "RIGHT", 14, 0)
        dd:SetDefaultText(label .. ": all")
        dd:SetupMenu(function(_, root)
            root:CreateRadio(label .. ": all", function() return Explorer[field] == nil end,
                function() Explorer[field], Explorer.page = nil, 1; Explorer:Refresh() end)
            local seen, list = {}, {}
            for _, r in ipairs(Explorer:BaseRows()) do
                local v = field == "classFilter" and r.class or r.group
                if v and not seen[v] then seen[v] = true; list[#list + 1] = v end
            end
            table.sort(list)
            for _, v in ipairs(list) do
                local text = field == "classFilter" and className(v) or v
                root:CreateRadio(text, function() return Explorer[field] == v end,
                    function() Explorer[field], Explorer.page = v, 1; Explorer:Refresh() end)
            end
        end)
        return dd
    end
    self.classDD = dropdown(150, "Class", "classFilter", search)
    self.sourceDD = dropdown(190, "Source", "sourceFilter", self.classDD)
    self.count = W.Label(f, "", "GameFontDisableSmall")
    -- pages: the scroll box only draws visible rows, but sorting and handing over 20k rows still costs
    local function pager(text, delta)
        local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        b:SetSize(26, 22); b:SetText(text)
        b:SetScript("OnClick", function() Explorer.page = (Explorer.page or 1) + delta; Explorer:Refresh() end)
        return b
    end
    self.prevPage = pager("<", -1)
    self.prevPage:SetPoint("LEFT", self.sourceDD, "RIGHT", 12, 0)
    self.nextPage = pager(">", 1)
    self.nextPage:SetPoint("LEFT", self.prevPage, "RIGHT", 2, 0)
    self.count:SetPoint("LEFT", self.nextPage, "RIGHT", 8, 0)
    self.summary = W.Label(f, "", "GameFontHighlightSmall")
    self.summary:SetPoint("TOPLEFT", 148, -58)
    self.summary:SetWidth(1016); self.summary:SetJustifyH("LEFT")

    -- column headers (click to sort)
    local x = 148
    for _, col in ipairs(COLS) do
        local h = CreateFrame("Button", nil, f)
        h:SetSize(col.width, 18)
        h:SetPoint("TOPLEFT", x, -76)
        local t = W.Label(h, col.label, "GameFontNormalSmall")
        t:SetAllPoints(); t:SetJustifyH(col.num and "RIGHT" or "LEFT")
        h:SetScript("OnClick", function()
            if Explorer.sortCol == col.id then Explorer.sortDesc = not Explorer.sortDesc
            else Explorer.sortCol, Explorer.sortDesc = col.id, col.num and true or false end
            Explorer.page = 1
            Explorer:Refresh()
        end)
        x = x + col.width + 6
    end

    -- table
    local tableBg = f:CreateTexture(nil, "BACKGROUND", nil, -7)
    tableBg:SetPoint("TOPLEFT", 142, -94); tableBg:SetPoint("BOTTOMRIGHT", -28, 128)
    tableBg:SetColorTexture(0, 0, 0, 0.6)
    local box = CreateFrame("Frame", nil, f, "WowScrollBoxList")
    box:SetPoint("TOPLEFT", 144, -96)
    box:SetPoint("BOTTOMRIGHT", -30, 130)
    local bar = CreateFrame("EventFrame", nil, f, "MinimalScrollBar")
    bar:SetPoint("TOPLEFT", box, "TOPRIGHT", 6, 0)
    bar:SetPoint("BOTTOMLEFT", box, "BOTTOMRIGHT", 6, 0)
    local view = CreateScrollBoxListLinearView()
    view:SetElementExtent(18)
    view:SetElementInitializer("Button", function(row, data) Explorer:InitRow(row, data) end)
    ScrollUtil.InitScrollBoxListWithScrollBar(box, bar, view)
    self.box = box

    -- details
    local d = W.Label(f, "Click a row for details.", "GameFontHighlightSmall")
    d:SetPoint("TOPLEFT", box, "BOTTOMLEFT", 4, -10)
    d:SetPoint("RIGHT", f, "RIGHT", -16, 0)
    d:SetJustifyH("LEFT"); d:SetJustifyV("TOP"); d:SetHeight(110)
    self.detail = d

    local opt = W.Button(f, "Options", 80, function() ns.Options:Open() end)
    opt:SetPoint("BOTTOMLEFT", 12, 10)
    if ns.db.devMode then
        local log = W.Button(f, "Log", 80, function() ns.LogWindow:Toggle() end)
        log:SetPoint("BOTTOMLEFT", 12, 36)
    end
    f:Hide()
    return f
end

function Explorer:InitRow(row, data)
    if not row.cells then
        row.cells = {}
        local x = 4
        for i, col in ipairs(COLS) do
            local fs = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
            fs:SetPoint("LEFT", x, 0); fs:SetWidth(col.width)
            fs:SetJustifyH(col.num and "RIGHT" or "LEFT"); fs:SetWordWrap(false)
            row.cells[i] = fs
            x = x + col.width + 6
        end
        row.bg = row:CreateTexture(nil, "BACKGROUND"); row.bg:SetAllPoints()
        row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
        row:SetScript("OnClick", function(btn) Explorer.selected = btn.data.key; Explorer:ShowDetail(btn.data); Explorer:Paint() end)
    end
    row.data = data
    local c = row.cells
    c[1]:SetText(data.name)
    c[2]:SetText(data.group)
    local cc = data.class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[data.class]
    if cc then c[2]:SetTextColor(cc.r, cc.g, cc.b) else c[2]:SetTextColor(0.8, 0.8, 0.8) end
    c[3]:SetText(data.spec); c[3]:SetTextColor(0.55, 0.8, 1)
    c[4]:SetText(fmt(data.mean))
    c[5]:SetText(data.used >= 0 and fmt(data.used) or "")
    -- prediction above what was learned (tooltip floor for overhealed heals): highlight
    if data.used > data.mean + 0.5 and not data.key:find("^ally") then c[5]:SetTextColor(0.4, 1, 0.4) else c[5]:SetTextColor(1, 1, 1) end
    c[6]:SetText(data.direct >= 0 and fmt(data.direct) or "")
    c[7]:SetText(data.over >= 0 and fmt(data.over) or "")
    c[8]:SetText(fmt(data.min)); c[9]:SetText(fmt(data.max))
    c[10]:SetText(data.e.seeded and (data.n .. "*") or tostring(data.n))
    c[11]:SetText(ageText(data.age))
    -- striped rows, selected row brighter
    local stripe = (data.index or 0) % 2 == 0 and 0.06 or 0.0
    row.bg:SetColorTexture(1, 1, 1, data.key == self.selected and 0.18 or stripe)
end

function Explorer:Paint()
    if self.box then self.box:ForEachFrame(function(row) if row.data then Explorer:InitRow(row, row.data) end end) end
end

--- Where an entry's values come from (own / starter / other players).
local function origin(e)
    local who = {}
    for name in pairs(e.peers or {}) do who[#who + 1] = name end
    table.sort(who)
    local shared = #who > 0 and ("shared by " .. table.concat(who, ", ")) or nil
    if e.seeded then return "  |  * starter data shipped with the addon" end
    if e.shared and not e.own then return "  |  " .. (shared or "shared") .. " (none of your own yet)" end
    if shared then return "  |  yours, " .. shared .. " blended in (less weight, fades as yours grows)" end
    return ""
end

function Explorer:ShowDetail(r)
    self.detail:SetText(self:DetailText(r))
end

--- Detail text for one row (recent values, context, origin). Also used by the Inspector.
function Explorer:DetailText(r)
    local e, vals = r.e, {}
    for i = 0, r.n - 1 do
        local j = ((e.idx - 1 - i) % #e.ring) + 1
        vals[#vals + 1] = e.ring[j]
    end
    local ctx = {}
    for _, f in ipairs({ "level", "plevel", "zone", "classification", "school", "armor", "resist", "form" }) do
        if e[f] ~= nil then ctx[#ctx + 1] = f .. "=" .. tostring(e[f]) end
    end
    local parts = ""
    if r.direct >= 0 and r.over >= 0 then
        parts = string.format("  |  instant %s + over time %s (split by the tooltip; the meter gives one total)",
            fmt(r.direct), fmt(r.over))
    end
    if r.floor and r.learned and r.floor > r.learned then
        parts = parts .. string.format("\nMeter average %s is effective healing only (overhealing is not reported); "
            .. "predicting the tooltip value %s (green) instead.", fmt(r.learned), fmt(r.floor))
    end
    local hits = parts .. ((e.noDamage or 0) > 0 and string.format("  |  hit chance %d%%", 100 * ns.Samples:HitChance(r.key)) or "")
    return (string.format("|cffffd100%s|r  —  %s   |cff888888(%s)|r\n"
        .. "Average, low and high over the last %d of %d samples%s%s\nUsed, newest first (average %s): %s\n%s",
        r.name, r.group .. (r.spec ~= "" and (", " .. r.spec) or ""), r.key, r.n, r.total, hits, origin(e),
        fmt(r.mean), table.concat(vals, ", "), #ctx > 0 and ("Learned at: " .. table.concat(ctx, "  ")) or ""))
end
Explorer.Fmt, Explorer.AgeText = fmt, ageText

local PAGE = 200
Explorer.PAGE = PAGE

--- This category's rows for the current search, before the class/source filters. Cached: the
--- dropdowns and every page/sort/filter click reuse it. Rebuilt when the category or search
--- changes, the window reopens, or the cache is a few seconds old (new data learned meanwhile).
function Explorer:BaseRows()
    local now = GetTime()
    local c = self.cache
    if not c or c.cat ~= self.cat or c.search ~= self.search or now - c.t > 5 then
        c = { cat = self.cat, search = self.search, t = now, rows = self:Rows(self.cat, self.search) }
        self.cache = c
    end
    return c.rows
end

--- One page of sorted rows. Returns shown, page (clamped), pages, count text. Pure (tested by the sim).
function Explorer:Page(rows, page)
    local pages = math.max(1, math.ceil(#rows / PAGE))
    page = math.max(1, math.min(page or 1, pages))
    local shown = {}
    for i = (page - 1) * PAGE + 1, math.min(#rows, page * PAGE) do
        rows[i].index = i
        shown[#shown + 1] = rows[i]
    end
    local text = pages > 1 and string.format("%d-%d of %d entries", (page - 1) * PAGE + 1,
        math.min(#rows, page * PAGE), #rows) or (#rows .. " entries")
    return shown, page, pages, text
end

--- Categories that hold at least one entry (one scan of the samples). Pure data (tested by the sim).
function Explorer:NonEmptyCats()
    local has, left = {}, #CATS
    for key, e in pairs(ns.store.samples) do
        if e.n and e.n > 0 then
            for _, c in ipairs(CATS) do
                if not has[c.id] and inCat(key, c) then has[c.id] = true; left = left - 1 end
            end
            if left == 0 then break end
        end
    end
    has.mine, has.all = true, true -- always offered (the default page / the catch-all)
    return has
end

--- Hide empty categories and stack the rest (on open: data only grows while the window is shut).
function Explorer:LayoutCats()
    local has, y = self:NonEmptyCats(), 0
    for _, b in ipairs(self.catButtons or {}) do
        b:SetShown(has[b.catId] == true)
        if has[b.catId] then
            b:ClearAllPoints()
            b:SetPoint("TOPLEFT", 12, -34 - y * 27)
            y = y + 1
        end
    end
    if not has[self.cat] then self.cat = "mine" end
end

function Explorer:Refresh()
    local f = self.frame
    if not f or not f:IsShown() then return end
    for _, b in ipairs(self.catButtons) do
        if b.catId == self.cat then b:LockHighlight() else b:UnlockHighlight() end
    end
    local rows = {}
    for _, r in ipairs(self:BaseRows()) do
        if (not self.classFilter or r.class == self.classFilter)
            and (not self.sourceFilter or r.group == self.sourceFilter) then rows[#rows + 1] = r end
    end
    if self.classDD then self.classDD:GenerateMenu(); self.sourceDD:GenerateMenu() end
    local col, desc = self.sortCol, self.sortDesc
    table.sort(rows, function(a, b)
        if a[col] == b[col] then return a.key < b.key end
        if desc then return a[col] > b[col] end
        return a[col] < b[col]
    end)
    local shown, page, pages, text = self:Page(rows, self.page)
    self.page = page
    self.box:SetDataProvider(CreateDataProvider(shown), ScrollBoxConstants.RetainScrollPosition)
    self.prevPage:SetEnabled(page > 1); self.nextPage:SetEnabled(page < pages)
    self.count:SetText(text)

    local s = ""
    if self.cat == "players" then
        local known = 0
        for _ in pairs(ns.store.players or {}) do known = known + 1 end
        s = known .. " enemy players seen. Spells are per cast when their casts on you could be counted, "
            .. "otherwise per fight; melee is per hit. "
            .. "Players are remembered by name (the damage meter only gives names; GUIDs are hidden in combat)."
    elseif self.cat == "class" then
        local parts = {}
        for cls, v in pairs(self:ClassSummary()) do
            local cc = RAID_CLASS_COLORS and RAID_CLASS_COLORS[cls]
            local name = cc and string.format("|c%s%s|r", cc.colorStr, className(cls)) or className(cls)
            parts[#parts + 1] = string.format("%s %s avg/spell (%d spells, %d hits)", name, fmt(v.total / v.spells), v.spells, v.n)
        end
        table.sort(parts)
        s = #parts > 0 and table.concat(parts, "   ") or "No enemy class data yet."
    elseif self.cat == "allies" then
        local known = 0
        for _ in pairs(ns.store.allies or {}) do known = known + 1 end
        s = known .. " allied players seen. (dmg/s) = per second of our fights. Rows without it are per cast "
            .. "(their casts counted). Predicts = one cast: tooltip + their spell power (solved from counted casts, "
            .. "else a gear guess for their class and level)."
    elseif self.cat == "heals" then
        s = "Learned = Blizzard's meter per cast, which leaves out overhealing. Predicts = what the bar shows: the tooltip "
            .. "(with your spell power) when the meter is lower (green). Out-of-combat HoT ticks refine it (My ticks). "
            .. "Direct heals are listed for reference; only HoTs are drawn on the bars."
    elseif self.cat == "armor" then
        s = "Your physical damage against each armor group, as a percentage of your damage against mobs (dev switch pvpArmor)."
    end
    self.summary:SetText(s)
end

function Explorer:Toggle()
    local f = self:Build()
    if f:IsShown() then f:Hide() else self.cache = nil; f:Show(); self:Refresh() end
end
