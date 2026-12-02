-- Inspector: the main "learned data" window, laid out like a damage meter (Details).
-- Top: tabs (my characters / enemy players / allies / mobs), filters per tab.
-- Left: one coloured bar per source (class colour, mob type), level coloured by difficulty vs us.
-- Right: header + spec section picker, then the source's abilities in columns: average, predicted,
-- low, high, instant, over time, samples, last seen. Sections: damage, healing, predicted (spells we
-- haven't seen them use, from their class/level/gear), and on request per fight / per second totals.
-- Hover an ability for its breakdown (base + coefficient x power); hold Alt for the detailed view.
-- Reads stored data only (Explorer:Rows), so it is safe in and out of combat.
local _, ns = ...

local Inspector = {}
ns.Inspector = Inspector

local MODES = {
    { id = "me",      label = "My characters", cats = { "mine", "heals", "ticks" } },
    { id = "enemies", label = "Enemy players", cats = { "players" }, store = "players", people = true },
    { id = "allies",  label = "Allies",        cats = { "allies" },  store = "allies", people = true },
    { id = "mobs",    label = "Mobs",          cats = { "melee", "casts", "dots" } },
}
Inspector.MODES = MODES

local SCHOOL_COLOR = {
    Physical = { 0.78, 0.61, 0.43 }, Holy = { 1, 0.9, 0.5 }, Fire = { 1, 0.5, 0.15 }, Nature = { 0.3, 0.85, 0.3 },
    Frost = { 0.4, 0.75, 1 }, Shadow = { 0.6, 0.4, 0.85 }, Arcane = { 1, 0.5, 1 }, heal = { 0.25, 0.9, 0.45 },
}
local MOB_COLOR = { elite = { 1, 0.75, 0.2 }, rareelite = { 0.75, 0.75, 0.95 }, rare = { 0.75, 0.75, 0.95 },
    worldboss = { 1, 0.25, 0.25 }, normal = { 0.7, 0.35, 0.3 }, trivial = { 0.5, 0.5, 0.5 } }
local RECENCY = { { "Any time", nil }, { "Last 24 hours", 86400 }, { "Last 7 days", 7 * 86400 }, { "Last 30 days", 30 * 86400 } }
local LEVELS = { { "All levels", nil }, { "Near my level (±5)", "near" }, { "1-20", { 1, 20 } }, { "21-40", { 21, 40 } },
    { "41-60", { 41, 60 } } }

--- One display name per person: saved "Name-Surname", meter "Name Surname", spec part "Name@r1".
local function canon(name)
    name = tostring(name or "?"):gsub("@.*$", "")
    return (name:gsub("%-", " ", 1))
end
Inspector.Canon = canon

local function modeOf(id)
    for _, m in ipairs(MODES) do if m.id == id then return m end end
    return MODES[1]
end

local function spellID(r) return tonumber(r.key:match(":(%d+)$") or r.key:match(":(%d+)@")) end

--- "hit" (per hit / cast), "fight" (per whole fight) or "rate" (per second): only hits are damage numbers.
local function measure(r)
    if r.name:find("%(per fight%)") then return "fight" end
    if r.name:find("%(per sec%)") or r.name:find("%(dmg/s%)") or r.name:find("%(heal/s%)") then return "rate" end
    return "hit"
end
Inspector.MeasureOf = measure

local function isHeal(r)
    if r.heal ~= nil then return r.heal end
    if r.key:find("^myheal:") or r.key:find("^allyheal") then return true end
    local id = spellID(r)
    local rank = id and ns.EnemyPower:Rank(id)
    return rank ~= nil and rank.kind == "h"
end

local function schoolOf(r)
    if isHeal(r) then return "heal" end
    if r.e and r.e.school and SCHOOL_COLOR[r.e.school] then return r.e.school end
    local id = r.spellID or spellID(r)
    return id and ns.Priors:SchoolOf(id) or (r.name:find("^Melee") and "Physical") or nil
end

--- Ability name without measure suffix, for merging ranks ("Frostbolt", "Melee per hit").
local function baseName(r) return (r.name:gsub("%s*%b()$", "")) end

local function myLevel() return ns.Secret.Num(UnitLevel("player")) or 60 end

---------------------------------------------------------------- data (pure, tested by the sim)

--- Sources for a mode. `filt` = { search, class, level, seen, zone, mobType, social } (or a search string).
--- Each: { name, class, level, age, rows, top, topFight, topRate, noData, zones, types, saved, savedName }.
function Inspector:Sources(modeId, filt)
    local mode = modeOf(modeId)
    filt = type(filt) == "table" and filt or { search = filt }
    local search = filt.search and filt.search ~= "" and filt.search:lower() or nil
    local by, list = {}, {}
    local function get(name)
        local id = canon(name)
        local s = by[id]
        if not s then
            s = { name = id, rows = {}, top = 0, topFight = 0, topRate = 0, age = math.huge, zones = {}, types = {} }
            by[id] = s
            list[#list + 1] = s
        end
        return s
    end
    for _, cat in ipairs(mode.cats) do
        for _, r in ipairs(ns.Explorer:Rows(cat)) do
            local s = get(r.group)
            s.rows[#s.rows + 1] = r
            s.class = s.class or r.class
            s.level = s.level or r.e.level
            s.age = math.min(s.age, r.age)
            if r.e.zone then s.zones[r.e.zone] = true end
            if r.e.classification then s.types[r.e.classification] = true end
            local m = measure(r)
            if m == "fight" then s.topFight = math.max(s.topFight, r.mean)
            elseif m == "rate" then s.topRate = math.max(s.topRate, r.mean)
            else s.top = math.max(s.top, r.mean) end
        end
    end
    if mode.store then
        local now = time()
        for name, p in pairs(ns.store[mode.store] or {}) do
            local s = by[canon(name)]
            if not s then s = get(name); s.noData = true end
            s.class = s.class or p.class
            s.level = p.level or s.level
            if p.seen then s.age = math.min(s.age, now - p.seen) end
            s.saved, s.savedName = p, name
        end
    end
    if mode.id == "mobs" then
        for _, s in ipairs(list) do
            local seen = ns.Units:Seen(s.name)
            if seen then s.level = s.level or seen.level; s.types[seen.classification or "normal"] = true end
        end
    end
    local me = myLevel()
    local out = {}
    for _, s in ipairs(list) do
        local ok = not search or s.name:lower():find(search, 1, true)
        if ok and filt.class then ok = s.class == filt.class end
        if ok and filt.level then
            local lv = s.level
            if filt.level == "near" then ok = lv ~= nil and math.abs(lv - me) <= 5
            else ok = lv ~= nil and lv >= filt.level[1] and lv <= filt.level[2] end
        end
        if ok and filt.seen then ok = s.age <= filt.seen end
        if ok and filt.zone then ok = s.zones[filt.zone] == true end
        if ok and filt.mobType then ok = s.types[filt.mobType] == true end
        if ok and filt.social then ok = s.saved ~= nil and s.saved[filt.social] == true end
        if ok then out[#out + 1] = s end
    end
    if mode.id == "allies" then
        -- by match standing: newest match first, then best meter rank (damage or healing) in it
        local function key(s)
            local st = s.saved and s.saved.standing
            if not st then return nil end
            return st.t or 0, math.min(st.dmg or 99, st.heal or 99)
        end
        table.sort(out, function(a, b)
            local ta, ra = key(a)
            local tb, rb = key(b)
            if (ta ~= nil) ~= (tb ~= nil) then return ta ~= nil end
            if ta and ta ~= tb then
                local ma, mb = a.saved.standing.match, b.saved.standing.match
                if ma ~= mb then return ta > tb end
            end
            if ra and ra ~= rb then return ra < rb end
            if (a.noData or false) ~= (b.noData or false) then return not a.noData end
            return a.age < b.age
        end)
        return out
    end
    table.sort(out, function(a, b)
        if (a.noData or false) ~= (b.noData or false) then return not a.noData end
        if a.noData then return a.age < b.age end
        local ua, va = Inspector.Measure(a)
        local ub, vb = Inspector.Measure(b)
        if ua ~= ub then return ua < ub end
        if va ~= vb then return va > vb end
        return a.name < b.name
    end)
    return out
end

--- How a source is ranked: unit (1 per hit/cast, 2 per fight, 3 per second), value, suffix.
function Inspector.Measure(s)
    if s.top > 0 then return 1, s.top, "" end
    if s.topFight > 0 then return 2, s.topFight, " /fight" end
    return 3, s.topRate, " /s"
end

--- Spec sections of a source: { label, count, age } list, most recently seen first; "" = unknown.
function Inspector:Specs(s)
    local by, out = {}, {}
    for _, r in ipairs(s and s.rows or {}) do
        local label = r.spec or ""
        local x = by[label]
        if not x then x = { label = label, count = 0, age = math.huge }; by[label] = x; out[#out + 1] = x end
        x.count, x.age = x.count + 1, math.min(x.age, r.age)
    end
    table.sort(out, function(a, b) return a.age < b.age end)
    return out
end

local function predictSrc(s) return { name = s.savedName or s.name, class = s.class, level = s.level } end

--- Predicted rows: every ability of their class they could know at their level that we haven't seen.
local function predicted(mode, s, seenFamilies)
    local out = {}
    if not (mode.people and s.class and s.level) then return out end
    local EP = ns.EnemyPower
    for family, fam in pairs((ns.SpellRanks or {}).families or {}) do
        if fam.class == s.class and not seenFamilies[family] then
            local id = EP:RankFor(family, s.level)
            if id then
                local est, share
                if mode.id == "allies" then est = EP:AllyEstimate(id, s.savedName or s.name)
                else est, share = EP:Estimate(id, predictSrc(s)) end
                if est and est > 0 then
                    local rank = EP:Rank(id)
                    out[#out + 1] = { predicted = true, key = "pred:" .. id, name = family, mean = est, used = -1,
                        min = -1, max = -1, n = 0, total = 0, age = math.huge, spellID = id,
                        direct = (share and share < 0.99) and est * share or -1,
                        over = (share and share < 0.99) and est * (1 - share) or -1,
                        e = { level = rank and rank.level }, heal = rank ~= nil and rank.kind == "h" }
                end
            end
        end
    end
    return out
end

--- Ability list for a source and spec section (nil = all): items for the list, with section headers,
--- and how many total-only rows exist. Ranks of one ability are merged (newest shown, the others in its
--- tooltip). `opts.totals` adds the per fight / per second rows (hidden by default: not damage per hit).
function Inspector:Breakdown(s, spec, opts, mode)
    opts = opts or {}
    mode = mode or modeOf(self.mode)
    -- own data from before spec tracking is hidden once the spec's own exists
    local hasSpec = {}
    for _, r in ipairs(s and s.rows or {}) do
        local base = r.key:match("^(.-)@")
        if base then hasSpec[base] = true end
    end
    local groups, order, seenFamilies = {}, {}, {}
    for _, r in ipairs(s and s.rows or {}) do
        if not hasSpec[r.key] and (spec == nil or (r.spec or "") == spec) then
            local id = spellID(r)
            local rank = id and ns.EnemyPower:Rank(id)
            if rank then seenFamilies[rank.family] = true end
            local gk = measure(r) .. "|" .. (isHeal(r) and "h" or "d") .. "|" .. baseName(r)
            local g = groups[gk]
            if not g then g = { rows = {} }; groups[gk] = g; order[#order + 1] = gk end
            g.rows[#g.rows + 1] = r
        end
    end
    local dmg, heal, totals = {}, {}, {}
    -- enemy players with a learned factor (Calibrate: hits counted on us): their per-fight abilities
    -- become per cast = model x factor
    local scale = mode.id == "enemies" and s and ns.Calibrate:Scale(s.savedName or s.name)
    local calibrated = {}
    for _, gk in ipairs(order) do
        local g = groups[gk]
        table.sort(g.rows, function(a, b) return a.age < b.age end)
        local main = g.rows[1]
        main.others = #g.rows > 1 and { unpack(g.rows, 2) } or nil
        if measure(main) ~= "hit" then
            totals[#totals + 1] = main
            local id = spellID(main)
            if scale and id and not calibrated[id] and not isHeal(main) then
                local est, share = ns.EnemyPower:Estimate(id, predictSrc(s))
                if est and est > 0 then
                    calibrated[id] = true
                    dmg[#dmg + 1] = { calibrated = true, key = "cal:" .. id, name = baseName(main), mean = est, used = -1,
                        min = -1, max = -1, n = main.n, total = main.total, age = main.age, spellID = id, e = main.e,
                        direct = (share and share < 0.99) and est * share or -1,
                        over = (share and share < 0.99) and est * (1 - share) or -1,
                        perFight = main.mean, scale = scale }
                end
            end
        elseif isHeal(main) then heal[#heal + 1] = main
        else dmg[#dmg + 1] = main end
    end
    -- nothing per hit at all: show what we have (per fight) instead of an empty list
    if #dmg == 0 and #heal == 0 then opts = { totals = true } end
    local pred = predicted(mode, s or {}, seenFamilies)
    local function byMean(a, b) if a.mean ~= b.mean then return a.mean > b.mean end return a.name < b.name end
    local items = {}
    local function add(title, rows)
        if #rows == 0 then return end
        table.sort(rows, byMean)
        items[#items + 1] = { header = true, name = title, key = "hdr:" .. title, mean = 0 }
        for _, r in ipairs(rows) do items[#items + 1] = r end
    end
    add("Damage", dmg)
    add("Healing", heal)
    add("Predicted — not seen yet (from class, level and estimated gear)", pred)
    if opts.totals then add("Totals per fight / per second (their hits couldn't be counted)", totals) end
    return items, #totals
end

--- "Top 2 damage, top 5 healing of 10 in Warsong Gulch (12m ago)" for a meter standing, or nil.
function Inspector.StandingText(st)
    if not st then return nil end
    local parts = {}
    if st.dmg then parts[#parts + 1] = "top " .. st.dmg .. " damage" end
    if st.heal then parts[#parts + 1] = "top " .. st.heal .. " healing" end
    if #parts == 0 then return nil end
    return string.format("%s of %d in %s%s (%s ago)", table.concat(parts, ", "), st.n or 0, st.zone or "?",
        st.pvp and "" or " fight", ns.Explorer.AgeText(time() - (st.t or time())))
end

--- Short list tag: "#2 dmg", "#1 heal" (the better of the two), or nil.
local function standingTag(st)
    if not st or not (st.dmg or st.heal) then return nil end
    if st.heal and (not st.dmg or st.heal < st.dmg) then return "#" .. st.heal .. " heal" end
    return "#" .. st.dmg .. " dmg"
end

--- Header text for a source: who, class, level, type, social, last seen, power, data amount.
function Inspector:Header(mode, s)
    local age = ns.Explorer.AgeText
    local cc = s.class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[s.class]
    local nameText = cc and string.format("|cff%02x%02x%02x%s|r", cc.r * 255, cc.g * 255, cc.b * 255, s.name) or s.name
    local bits = {}
    if s.level then bits[#bits + 1] = "level " .. s.level end
    if s.class then bits[#bits + 1] = (LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[s.class]) or s.class end
    for t in pairs(s.types or {}) do if t ~= "normal" then bits[#bits + 1] = t end end
    if s.saved and s.saved.guild then bits[#bits + 1] = "guild" end
    if s.saved and s.saved.friend then bits[#bits + 1] = "friend" end
    bits[#bits + 1] = "seen " .. (s.age == math.huge and "-" or (age(s.age) .. " ago"))
    local line2 = {}
    local st = (s.saved and s.saved.standing) or (mode.id == "me" and s.name == canon(ns.Util.FullName("player"))
        and ns.store.myStanding) or nil
    local stText = Inspector.StandingText(st)
    if stText then line2[#line2 + 1] = "|cffffd100" .. stText .. "|r" end
    if mode.people and s.class then
        local sp, from = ns.EnemyPower:SpellPower(s.savedName or s.name, s.class, s.level)
        line2[#line2 + 1] = string.format("spell power ~%d (%s)", sp, from == "player" and "learned from their hits"
            or "estimated for class and level")
    end
    local samples = 0
    for _, r in ipairs(s.rows) do samples = samples + (r.total or 0) end
    line2[#line2 + 1] = samples .. " samples"
    if s.noData then line2[#line2 + 1] = "nothing learned yet: fight them (or with them) to fill this in" end
    return string.format("%s  |cffaaaaaa%s|r\n|cff888888%s|r", nameText, table.concat(bits, " · "), table.concat(line2, " · "))
end

--- Tooltip lines for an ability row: { {left, right|nil, r, g, b}, ... }. `detail` = the Alt view.
function Inspector:TooltipLines(r, mode, s, detail)
    local fmt, age = ns.Explorer.Fmt, ns.Explorer.AgeText
    local L = {}
    local function line(l, rt, cr, cg, cb) L[#L + 1] = { l, rt, cr or 1, cg or 1, cb or 1 } end
    local id = r.spellID or spellID(r)
    local EP = ns.EnemyPower
    local rank = id and EP:Rank(id)
    local school = schoolOf(r)
    local sc = SCHOOL_COLOR[school or ""] or { 1, 0.82, 0 }
    line(baseName(r), rank and ("learned at level " .. rank.level) or nil, sc[1], sc[2], sc[3])
    if r.calibrated then
        line("Per cast, calibrated", fmt(r.mean))
        line(string.format("= model x %.2f: their hits on you counted over fights", r.scale), nil, 0.6, 0.8, 1)
        line("Meter total per fight", fmt(r.perFight) .. " (" .. (r.total or 0) .. " fights)", 0.7, 0.7, 0.7)
    elseif r.predicted then
        line("Predicted: not seen yet", nil, 0.6, 0.6, 0.6)
        line("Expected per cast", fmt(r.mean))
    else
        line("Average", fmt(r.mean))
        if r.min >= 0 then line("Low - high", fmt(r.min) .. " - " .. fmt(r.max)) end
        if r.used and r.used >= 0 and math.abs(r.used - r.mean) >= 1 then line("Predicted now", fmt(r.used), 0.4, 1, 0.4) end
        line("Samples", tostring(r.total or r.n) .. ", seen " .. age(r.age) .. " ago", 0.7, 0.7, 0.7)
    end
    if r.direct and r.direct >= 0 and r.over and r.over >= 0 then
        line("Instant / over time", fmt(r.direct) .. " / " .. fmt(r.over))
    end
    if school and school ~= "heal" then line("School", school, 0.7, 0.7, 0.7) end
    -- how the number is made: base + coefficient x power, and what power that implies
    if rank and (rank.kind == "s" or rank.kind == "h") then
        local bd, bo = EP:Base(id)
        local coef = rank.direct + rank.over
        if bd and coef > 0 then
            local base = bd + bo
            local power = rank.kind == "h" and "healing power" or "spell power"
            line(" ")
            line(string.format("Base %s + %.2f x %s", fmt(base), coef, power), nil, 0.85, 0.85, 0.85)
            local typical
            if s and s.level then
                typical = EP:PriorSP(s.level, s.class) * (rank.kind == "h" and 1.4 or 1)
            end
            local implied = (r.mean - base) / coef
            if not r.predicted then
                if implied > 0 and implied <= 3 * (typical or 300) + 200 then
                    line(string.format("This average means ~%d %s", implied, power), nil, 0.85, 0.85, 0.85)
                elseif implied > 0 then
                    -- Thorns, area spells, procs: one "cast" in the meter is many hits
                    line("The average doesn't fit one hit (several hits or targets per cast)", nil, 0.85, 0.6, 0.4)
                end
            end
            if typical then
                line(string.format("Typical at level %d in levelling gear: ~%d", s.level, typical), nil, 0.6, 0.6, 0.6)
            end
        end
    elseif rank and (rank.kind == "w" or rank.kind == "f") then
        local w = EP:WeaponAbility(id, s and predictSrc(s) or nil)
        line(" ")
        if w then
            local what = w.ranged and "Ranged weapon hit" or "Weapon hit"
            if w.learned then
                line(what .. " (learned from their melee)", fmt(w.hit), 0.85, 0.85, 0.85)
            else
                line(what, fmt(w.hit), 0.85, 0.85, 0.85)
                line(string.format("  (%d weapon dps + %d attack power / 14) x %.1fs speed", w.dps, w.ap, w.speed),
                    nil, 0.6, 0.6, 0.6)
                line(string.format("  estimate for a level %d %s in levelling gear", w.level,
                    (s and s.class and LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[s.class]) or "player"),
                    nil, 0.6, 0.6, 0.6)
            end
            if w.pct then line("x " .. w.pct .. "% (tooltip)", fmt(w.total), 0.85, 0.85, 0.85)
            else line("+ bonus from the tooltip", "+" .. fmt(w.bonus), 0.85, 0.85, 0.85) end
            line("= per cast before armor", fmt(w.total), 1, 0.82, 0)
            line(mode and mode.id == "enemies" and "Your armor reduces it (Physical)" or "The target's armor reduces it (Physical)",
                nil, 0.6, 0.6, 0.6)
        else
            line("Weapon ability: weapon hit + tooltip bonus (tooltip unreadable)", nil, 0.85, 0.85, 0.85)
        end
    end
    if not detail then
        line(" ")
        line("Hold Alt for details", nil, 0.5, 0.5, 0.5)
        return L
    end
    -- Alt: recent values, other ranks, where it was learned, the raw key
    if not r.predicted and r.e and r.e.ring then
        line(" ")
        local vals = {}
        for i = 0, math.min(r.n, 12) - 1 do
            local j = ((r.e.idx - 1 - i) % #r.e.ring) + 1
            vals[#vals + 1] = fmt(r.e.ring[j])
        end
        line("Newest first: " .. table.concat(vals, ", "), nil, 0.8, 0.8, 0.8)
        for _, f in ipairs({ "zone", "level", "plevel", "classification", "armor", "resist" }) do
            if r.e[f] ~= nil then line(f, tostring(r.e[f]), 0.6, 0.6, 0.6) end
        end
    end
    for _, o in ipairs(r.others or {}) do
        line("Other rank / older data: " .. fmt(o.mean) .. " (" .. (o.total or o.n) .. " samples, " .. age(o.age) .. ")",
            nil, 0.6, 0.6, 0.6)
    end
    if mode and mode.people and s and s.class and id then
        local _, _, own = EP:Raw(id, predictSrc(s))
        line("Prediction uses " .. (own and "their learned spell power" or "the gear estimate for their level"), nil, 0.6, 0.6, 0.6)
    end
    line(r.key, nil, 0.4, 0.4, 0.4)
    return L
end

---------------------------------------------------------------- frame

local BAR_TEX = "Interface\\TargetingFrame\\UI-StatusBar"
local COLS = { -- right-aligned columns of the ability list, right to left
    { label = "Seen", w = 40 }, { label = "n", w = 36 }, { label = "Over time", w = 64 },
    { label = "Instant", w = 54 }, { label = "High", w = 50 }, { label = "Low", w = 50 },
    { label = "Predicted", w = 64 }, { label = "Average", w = 60 },
}

local function levelColor(level)
    if not level then return 0.6, 0.6, 0.6 end
    local fn = GetCreatureDifficultyColor or GetQuestDifficultyColor
    local c = fn and fn(level)
    if c then return c.r, c.g, c.b end
    return 1, 1, 1
end

local function sourceColor(mode, s, dim)
    local r, g, b
    if mode.id == "mobs" then
        local t = (s.types.worldboss and "worldboss") or (s.types.rareelite and "rareelite") or (s.types.rare and "rare")
            or (s.types.elite and "elite") or "normal"
        r, g, b = unpack(MOB_COLOR[t])
    else
        local cc = s.class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[s.class]
        r, g, b = 0.55, 0.55, 0.6
        if cc then r, g, b = cc.r, cc.g, cc.b end
    end
    local k = dim and 0.4 or 0.85
    if s.age > 30 * 86400 then k = k * 0.6 end -- long unseen: faded
    return r * k, g * k, b * k
end

local function newBar(row, height)
    row:SetHeight(height)
    row.bar = CreateFrame("StatusBar", nil, row)
    row.bar:SetPoint("TOPLEFT"); row.bar:SetPoint("BOTTOMRIGHT")
    row.bar:SetStatusBarTexture(BAR_TEX)
    row.bar:SetMinMaxValues(0, 1)
    row.bg = row:CreateTexture(nil, "BACKGROUND"); row.bg:SetAllPoints(); row.bg:SetColorTexture(1, 1, 1, 0.05)
    row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
end

local function list(parent, extent, init)
    local box = CreateFrame("Frame", nil, parent, "WowScrollBoxList")
    local bar = CreateFrame("EventFrame", nil, parent, "MinimalScrollBar")
    bar:SetPoint("TOPLEFT", box, "TOPRIGHT", 4, 0)
    bar:SetPoint("BOTTOMLEFT", box, "BOTTOMRIGHT", 4, 0)
    local view = CreateScrollBoxListLinearView()
    view:SetElementExtent(extent)
    view:SetElementInitializer("Button", init)
    ScrollUtil.InitScrollBoxListWithScrollBar(box, bar, view)
    return box
end

--- This tab's filter table (kept per tab while the window lives).
function Inspector:Filters()
    self.filt = self.filt or {}
    local f = self.filt[self.mode]
    if not f then f = {}; self.filt[self.mode] = f end
    f.search = self.search
    return f
end

--- A filter dropdown: `options` = function() -> { {label, value}, ... } (value nil = all).
function Inspector:Dropdown(parent, width, title, field, options)
    local dd = CreateFrame("DropdownButton", nil, parent, "WowStyle1DropdownTemplate")
    dd:SetWidth(width)
    dd:SetDefaultText(title)
    dd:SetupMenu(function(_, root)
        for _, o in ipairs(options()) do
            root:CreateRadio(o[1], function() return Inspector:Filters()[field] == o[2] end,
                function() Inspector:Filters()[field] = o[2]; Inspector.selected = nil; Inspector:Refresh() end)
        end
    end)
    return dd
end

local function sortedOptions(allLabel, set, label)
    local o = {}
    for v in pairs(set) do o[#o + 1] = { label and label(v) or v, v } end
    table.sort(o, function(a, b) return a[1] < b[1] end)
    table.insert(o, 1, { allLabel, nil })
    return o
end

function Inspector:Build()
    if self.frame then return self.frame end
    local W = ns.Widgets
    ns.db.inspector = ns.db.inspector or { point = "CENTER", x = 0, y = 0 }
    local pos = ns.db.inspector
    local f = CreateFrame("Frame", "WhatTheDamageInspector", UIParent, "BasicFrameTemplateWithInset")
    f:SetSize(pos.w or 1080, pos.h or 600)
    f:SetFrameStrata("DIALOG")
    f:SetToplevel(true)
    f:HookScript("OnShow", f.Raise)
    f:HookScript("OnMouseDown", f.Raise)
    local bg = f:CreateTexture(nil, "BACKGROUND", nil, -8)
    bg:SetPoint("TOPLEFT", 4, -24); bg:SetPoint("BOTTOMRIGHT", -4, 4)
    bg:SetColorTexture(0.05, 0.05, 0.07, 0.96)
    W.Movable(f, pos)
    f.TitleText:SetText("WhatTheDamage? — Inspector")
    tinsert(UISpecialFrames, f:GetName())
    self.frame = f
    self.mode = self.mode or "me"

    -- resizable (bottom-right grip); size saved with the position
    f:SetResizable(true)
    if f.SetResizeBounds then f:SetResizeBounds(900, 440, 1900, 1300) end
    local grip = CreateFrame("Button", nil, f)
    grip:SetSize(16, 16)
    grip:SetPoint("BOTTOMRIGHT", -4, 4)
    grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
    grip:SetScript("OnMouseDown", function() f:StartSizing("BOTTOMRIGHT") end)
    grip:SetScript("OnMouseUp", function()
        f:StopMovingOrSizing()
        pos.w, pos.h = f:GetWidth(), f:GetHeight()
        local point, _, _, x, y = f:GetPoint()
        pos.point, pos.x, pos.y = point, x, y
    end)

    -- row 1: tabs, search, buttons
    self.tabs = {}
    local prev
    for _, m in ipairs(MODES) do
        local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        b:SetSize(116, 22); b:SetText(m.label)
        if prev then b:SetPoint("LEFT", prev, "RIGHT", 4, 0) else b:SetPoint("TOPLEFT", 12, -30) end
        b:SetScript("OnClick", function()
            Inspector.mode, Inspector.selected, Inspector.spell, Inspector.spec = m.id, nil, nil, nil
            Inspector:Refresh()
        end)
        b.modeId = m.id
        self.tabs[#self.tabs + 1] = b
        prev = b
    end
    local search = CreateFrame("EditBox", nil, f, "SearchBoxTemplate")
    search:SetSize(170, 20)
    search:SetPoint("LEFT", prev, "RIGHT", 14, 0)
    search:HookScript("OnTextChanged", function(eb)
        local token = {}
        Inspector.searchToken = token
        C_Timer.After(0.3, function()
            if Inspector.searchToken ~= token then return end
            Inspector.search = eb:GetText()
            Inspector:Refresh()
        end)
    end)
    local raw = W.Button(f, "Raw data", 84, function() ns.Explorer:Toggle() end)
    raw:SetPoint("TOPRIGHT", -12, -30)
    local opt = W.Button(f, "Options", 74, function() ns.Options:Open() end)
    opt:SetPoint("RIGHT", raw, "LEFT", -4, 0)

    -- row 2: filters (which ones depends on the tab)
    local function className(c) return (LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[c]) or c end
    self.dd = {
        class = self:Dropdown(f, 130, "Class", "class", function()
            local set = {}
            for _, s in ipairs(Inspector:Sources(Inspector.mode)) do if s.class then set[s.class] = true end end
            return sortedOptions("All classes", set, className)
        end),
        level = self:Dropdown(f, 150, "Level", "level", function() return LEVELS end),
        seen = self:Dropdown(f, 130, "Seen", "seen", function() return RECENCY end),
        zone = self:Dropdown(f, 180, "Zone", "zone", function()
            local set = {}
            for _, s in ipairs(Inspector:Sources("mobs")) do for z in pairs(s.zones) do set[z] = true end end
            return sortedOptions("All zones", set)
        end),
        mobType = self:Dropdown(f, 120, "Type", "mobType", function()
            return { { "All types", nil }, { "Normal", "normal" }, { "Elite", "elite" }, { "Rare", "rare" },
                { "Rare elite", "rareelite" }, { "Boss", "worldboss" } } end),
        social = self:Dropdown(f, 120, "Who", "social", function()
            return { { "Everyone", nil }, { "Friends", "friend" }, { "Guild", "guild" } } end),
    }
    self.reset = W.Button(f, "Clear filters", 90, function()
        Inspector.filt[Inspector.mode] = {}
        Inspector:Refresh()
    end)

    -- left: sources
    self.leftTitle = W.Label(f, "", "GameFontNormalSmall")
    self.leftTitle:SetPoint("TOPLEFT", 14, -90)
    self.leftTitle:SetWidth(300); self.leftTitle:SetJustifyH("LEFT"); self.leftTitle:SetWordWrap(false)
    self.sourceBox = list(f, 20, function(row, s) Inspector:InitSource(row, s) end)
    self.sourceBox:SetPoint("TOPLEFT", 12, -106)
    self.sourceBox:SetPoint("BOTTOMLEFT", 12, 14)
    self.sourceBox:SetWidth(300)

    -- right: header, spec picker, totals toggle, column titles, abilities, detail
    local right = 336
    self.header = W.Label(f, "", "GameFontHighlight")
    self.header:SetPoint("TOPLEFT", right, -86)
    self.header:SetPoint("RIGHT", f, "RIGHT", -230, 0)
    self.header:SetJustifyH("LEFT"); self.header:SetJustifyV("TOP"); self.header:SetHeight(34)
    self.specDD = CreateFrame("DropdownButton", nil, f, "WowStyle1DropdownTemplate")
    self.specDD:SetWidth(200)
    self.specDD:SetPoint("TOPRIGHT", -16, -86)
    self.specDD:SetupMenu(function(_, root)
        root:CreateRadio("All specs", function() return Inspector.spec == nil end,
            function() Inspector.spec = nil; Inspector:Refresh() end)
        for _, x in ipairs(Inspector:Specs(Inspector.cur)) do
            local label = x.label ~= "" and x.label or "Spec unknown"
            root:CreateRadio(string.format("%s (%d)", label, x.count), function() return Inspector.spec == x.label end,
                function() Inspector.spec = x.label; Inspector:Refresh() end)
        end
    end)
    local cb = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
    cb:SetSize(22, 22)
    cb:SetPoint("TOPRIGHT", -16, -110)
    local cbText = W.Label(cb, "Totals per fight / second", "GameFontHighlightSmall")
    cbText:SetPoint("RIGHT", cb, "LEFT", -2, 0)
    cb:SetScript("OnClick", function(b) Inspector.showTotals = b:GetChecked() and true or false; Inspector:Refresh() end)
    cb:SetScript("OnEnter", function(b)
        GameTooltip:SetOwner(b, "ANCHOR_RIGHT")
        GameTooltip:SetText("Abilities whose hits couldn't be counted (their casts were hidden from us): the meter only "
            .. "gives a total per fight. Not a damage number per hit, so hidden unless you ask.", nil, nil, nil, nil, true)
        GameTooltip:Show()
    end)
    cb:SetScript("OnLeave", function() GameTooltip:Hide() end)
    self.totals = cb

    local colRow = CreateFrame("Frame", nil, f)
    colRow:SetPoint("TOPLEFT", right, -130)
    colRow:SetPoint("RIGHT", f, "RIGHT", -30, 0)
    colRow:SetHeight(16)
    local abil = W.Label(colRow, "Ability", "GameFontNormalSmall")
    abil:SetPoint("LEFT", 6, 0)
    local x = -6
    for _, c in ipairs(COLS) do
        local t = W.Label(colRow, c.label, "GameFontNormalSmall")
        t:SetPoint("RIGHT", x, 0); t:SetWidth(c.w); t:SetJustifyH("RIGHT")
        x = x - c.w - 4
    end
    self.spellBox = list(f, 20, function(row, r) Inspector:InitSpell(row, r) end)
    self.spellBox:SetPoint("TOPLEFT", right, -148)
    self.spellBox:SetPoint("BOTTOMRIGHT", -30, 92)
    self.detail = W.Label(f, "", "GameFontHighlightSmall")
    self.detail:SetPoint("TOPLEFT", self.spellBox, "BOTTOMLEFT", 2, -8)
    self.detail:SetPoint("BOTTOMRIGHT", -24, 10)
    self.detail:SetJustifyH("LEFT"); self.detail:SetJustifyV("TOP")

    -- Alt switches the hovered ability's tooltip between short and detailed
    f:RegisterEvent("MODIFIER_STATE_CHANGED")
    f:SetScript("OnEvent", function()
        if Inspector.hover and Inspector.hover:IsMouseOver() then Inspector:ShowTooltip(Inspector.hover) end
    end)
    f:Hide()
    return f
end

function Inspector:LayoutFilters()
    local want = { "class", "level", "seen" }
    if self.mode == "mobs" then want = { "level", "seen", "zone", "mobType" }
    elseif self.mode == "allies" then want = { "class", "level", "seen", "social" }
    elseif self.mode == "me" then want = {} end
    for _, dd in pairs(self.dd) do dd:Hide() end
    local prev
    for _, k in ipairs(want) do
        local dd = self.dd[k]
        dd:ClearAllPoints()
        if prev then dd:SetPoint("LEFT", prev, "RIGHT", 6, 0) else dd:SetPoint("TOPLEFT", 12, -58) end
        dd:Show()
        if dd.GenerateMenu then dd:GenerateMenu() end
        prev = dd
    end
    self.reset:ClearAllPoints()
    if prev then self.reset:SetPoint("LEFT", prev, "RIGHT", 8, 0); self.reset:Show() else self.reset:Hide() end
end

function Inspector:InitSource(row, s)
    if not row.bar then
        newBar(row, 20)
        row.lvl = row.bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.lvl:SetPoint("LEFT", 2, 0); row.lvl:SetWidth(22); row.lvl:SetJustifyH("RIGHT")
        row.left = row.bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.left:SetPoint("LEFT", 30, 0); row.left:SetJustifyH("LEFT"); row.left:SetWordWrap(false)
        row.right = row.bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.right:SetPoint("RIGHT", -6, 0); row.right:SetJustifyH("RIGHT")
        row.left:SetPoint("RIGHT", row.right, "LEFT", -6, 0)
        row:SetScript("OnClick", function(btn)
            Inspector.selected, Inspector.spell, Inspector.spec = btn.data.name, nil, nil
            Inspector:Refresh()
        end)
    end
    row.data = s
    local mode = modeOf(self.mode)
    local _, v, suffix = Inspector.Measure(s)
    row.bar:SetValue(0) -- no filled bars (they ran under the numbers): the name carries the colour
    row.lvl:SetText(s.level and tostring(s.level) or "??")
    row.lvl:SetTextColor(levelColor(s.level))
    row.left:SetText(s.name)
    if s.noData then row.left:SetTextColor(0.5, 0.5, 0.5)
    else row.left:SetTextColor(sourceColor(mode, s, false)) end
    local tag = mode.id == "allies" and standingTag(s.saved and s.saved.standing)
    if tag then row.right:SetText("|cffffd100" .. tag .. "|r")
    else row.right:SetText(s.noData and "|cff777777no data|r" or (ns.Explorer.Fmt(v) .. "|cff999999" .. suffix .. "|r")) end
    row.bg:SetColorTexture(1, 1, 1, s.name == self.selected and 0.15 or 0.04)
end

function Inspector:ShowTooltip(row)
    local r = row.data
    if not r or r.header then return end
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    for i, l in ipairs(self:TooltipLines(r, modeOf(self.mode), self.cur, IsAltKeyDown and IsAltKeyDown())) do
        if i == 1 then GameTooltip:SetText(l[1], l[3], l[4], l[5])
        elseif l[2] then GameTooltip:AddDoubleLine(l[1], l[2], l[3], l[4], l[5], 1, 1, 1)
        else GameTooltip:AddLine(l[1], l[3], l[4], l[5], true) end
    end
    GameTooltip:Show()
end

function Inspector:InitSpell(row, r)
    if not row.bar then
        newBar(row, 20)
        row.left = row.bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.left:SetPoint("LEFT", 6, 0); row.left:SetJustifyH("LEFT"); row.left:SetWordWrap(false)
        row.cells = {}
        local x = -6
        for i, c in ipairs(COLS) do
            local fs = row.bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            fs:SetPoint("RIGHT", x, 0); fs:SetWidth(c.w); fs:SetJustifyH("RIGHT"); fs:SetWordWrap(false)
            row.cells[i] = fs
            x = x - c.w - 4
        end
        row.left:SetPoint("RIGHT", row.cells[#COLS], "LEFT", -6, 0)
        row:SetScript("OnEnter", function(btn) Inspector.hover = btn; Inspector:ShowTooltip(btn) end)
        row:SetScript("OnLeave", function() Inspector.hover = nil; GameTooltip:Hide() end)
        row:SetScript("OnClick", function(btn)
            if btn.data.header or btn.data.predicted or btn.data.calibrated then return end
            Inspector.spell = btn.data.key
            Inspector.detail:SetText(ns.Explorer:DetailText(btn.data))
            Inspector.spellBox:ForEachFrame(function(fr) if fr.data then Inspector:InitSpell(fr, fr.data) end end)
        end)
    end
    row.data = r
    local fmt, age = ns.Explorer.Fmt, ns.Explorer.AgeText
    if r.header then
        row.bar:SetValue(0)
        row.left:SetText(r.name)
        row.left:SetTextColor(1, 0.82, 0)
        for _, c in ipairs(row.cells) do c:SetText("") end
        row.bg:SetColorTexture(1, 0.82, 0, 0.08)
        return
    end
    row.bar:SetValue(0) -- no filled bars: the ability name is coloured by school instead
    local sc = SCHOOL_COLOR[schoolOf(r) or ""] or { 0.85, 0.85, 0.85 }
    local name = baseName(r)
    -- in "All specs", tag rows from a spec other than the newest one
    local specs = self.spec == nil and self:Specs(self.cur) or nil
    if specs and #specs > 1 and (r.spec or "") ~= specs[1].label then
        name = name .. "  |cff888888" .. ((r.spec or "") ~= "" and r.spec or "spec unknown") .. "|r"
    end
    if r.others then name = name .. "  |cff888888+" .. #r.others .. "|r" end
    if r.calibrated then name = name .. "  |cff66aaffcalibrated|r" end
    row.left:SetText(name)
    if r.predicted then row.left:SetTextColor(sc[1] * 0.6, sc[2] * 0.6, sc[3] * 0.6)
    else row.left:SetTextColor(sc[1], sc[2], sc[3]) end
    local function num(v) return (v and v >= 0) and fmt(v) or "" end
    local pred = (not r.predicted and r.used and r.used >= 0 and math.abs(r.used - r.mean) >= 1) and r.used or nil
    local vals = {
        r.predicted and "" or age(r.age), r.predicted and "" or tostring(r.total or r.n), num(r.over), num(r.direct),
        -- (calibrated rows: low/high are -1, the average is model x factor)
        num(r.max), num(r.min), pred and ("|cff66ff66" .. fmt(pred) .. "|r") or "",
        r.predicted and ("|cffaaaaaa~" .. fmt(r.mean) .. "|r") or ("|cffffffff" .. fmt(r.mean) .. "|r"),
    }
    for i, c in ipairs(row.cells) do c:SetText(vals[i]) end
    row.bg:SetColorTexture(1, 1, 1, r.key == self.spell and 0.15 or 0.03)
end

function Inspector:Refresh()
    local f = self.frame
    if not f or not f:IsShown() then return end
    local mode = modeOf(self.mode)
    for _, b in ipairs(self.tabs) do
        if b.modeId == self.mode then b:LockHighlight() else b:UnlockHighlight() end
    end
    self:LayoutFilters()
    local sources = self:Sources(self.mode, self:Filters())
    local maxBy, withData = { 1, 1, 1 }, 0
    for _, s in ipairs(sources) do
        if not s.noData then
            withData = withData + 1
            local unit, v = Inspector.Measure(s)
            maxBy[unit] = math.max(maxBy[unit], v)
        end
    end
    self.maxBy = maxBy
    self.leftTitle:SetText(string.format("%d with data · %d listed  |cff888888%s|r", withData, #sources,
        self.mode == "allies" and "by meter standing, newest match first" or "biggest hit first"))
    local cur
    for _, s in ipairs(sources) do if s.name == self.selected then cur = s end end
    if not cur then cur = sources[1]; self.selected = cur and cur.name; self.spec = nil end
    self.cur = cur
    self.sourceBox:SetDataProvider(CreateDataProvider(sources), ScrollBoxConstants.RetainScrollPosition)
    local items, totals = self:Breakdown(cur, self.spec, { totals = self.showTotals }, mode)
    local maxHit = 1
    for _, r in ipairs(items) do if not r.header then maxHit = math.max(maxHit, r.mean) end end
    self.maxHit = maxHit
    self.header:SetText(cur and self:Header(mode, cur) or "Nobody matches these filters.")
    local specs = self:Specs(cur)
    self.specDD:SetShown(#specs > 0)
    if self.specDD.GenerateMenu then self.specDD:GenerateMenu() end
    self.specDD:SetDefaultText(self.spec and (self.spec ~= "" and self.spec or "Spec unknown") or ("All specs (" .. #specs .. ")"))
    self.totals:SetShown(totals > 0 or self.showTotals == true)
    self.totals:SetChecked(self.showTotals == true)
    self.spellBox:SetDataProvider(CreateDataProvider(items))
    if not self.spell then
        self.detail:SetText(#items > 0 and ("|cff888888Hover an ability to see how it's made up (hold Alt for details); "
            .. "click it to pin its recent values here. |cff66ff66Green|r = what the bars predict when it differs from "
            .. "the average. Grey rows are predicted from class, level and estimated gear.|r") or "")
    end
end

function Inspector:Toggle()
    local f = self:Build()
    if f:IsShown() then f:Hide() else f:Show(); self:Refresh() end
end

--- Open on one person or mob (from /wtd inspect <name>).
function Inspector:Open(name)
    local f = self:Build()
    if name and name ~= "" then
        local want = canon(name):lower()
        for _, m in ipairs(MODES) do
            for _, s in ipairs(self:Sources(m.id)) do
                if s.name:lower() == want or s.name:lower():sub(1, #want) == want then
                    self.mode, self.selected, self.spell, self.spec = m.id, s.name, nil, nil
                    f:Show(); self:Refresh()
                    return true
                end
            end
        end
    end
    f:Show(); self:Refresh()
    return false
end
