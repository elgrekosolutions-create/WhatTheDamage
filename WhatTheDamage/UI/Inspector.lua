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
    { id = "me",      label = "My characters", cats = { "mine", "heals", "ticks", "myextra" } },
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
    if r.name:find("%% of sheet") then return "pct" end
    if r.name:find("per fight%)") then return "fight" end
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
-- same tab + filters, same data: reuse (one refresh asked for it 3-4 times: dropdowns, tab counts, list)
local sourcesCache = {}
local function filtKey(modeId, filt)
    if type(filt) ~= "table" then return tostring(modeId) .. "|" .. tostring(filt or "") end
    local parts = {}
    for k, v in pairs(filt) do
        if type(v) == "table" then v = table.concat(v, "-") end -- level range { lo, hi }
        parts[#parts + 1] = tostring(k) .. "=" .. tostring(v)
    end
    table.sort(parts)
    return tostring(modeId) .. "|" .. table.concat(parts, ",")
end
function Inspector:Sources(modeId, filt)
    local key = filtKey(modeId, filt)
    local c = sourcesCache[key]
    local t = GetTime()
    local sig = ns.Explorer.DataSig()
    if c and c.sig == sig and t - c.t < 10 then return c.list end
    local list = self:SourcesUncached(modeId, filt)
    sourcesCache[key] = { list = list, sig = sig, t = t }
    return list
end

function Inspector:SourcesUncached(modeId, filt)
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
    if mode.id == "me" then
        -- our characters' saved class and level (Units, from each character's login)
        local chars = {}
        for name, c in pairs(ns.store.chars or {}) do chars[canon(name)] = c end
        for _, s in ipairs(list) do
            local c = chars[s.name]
            if c then
                s.level, s.class = c.level or s.level, s.class or c.class
                -- one spec slot (no dual spec): only the current spec is "the" spec
                if c.spec and (c.specGroups or 1) < 2 then s.curSpec = ns.Spec:Label(c.spec, s.class) end
            end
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
            local _, rank = Inspector.StandingRole(st)
            return st.t or 0, rank or 99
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
    if mode.id == "me" then
        -- our characters: highest level first
        table.sort(out, function(a, b)
            local oa, ob = a.name:find("^%(") ~= nil, b.name:find("^%(") ~= nil -- "(older data)" last
            if oa ~= ob then return ob end
            if (a.level or 0) ~= (b.level or 0) then return (a.level or 0) > (b.level or 0) end
            return a.name < b.name
        end)
        return out
    end
    if mode.id == "enemies" then
        -- seen most recently first (by hour: one battleground stays together), then most damage done to us
        table.sort(out, function(a, b)
            if (a.noData or false) ~= (b.noData or false) then return not a.noData end
            local ha, hb = math.floor(a.age / 3600), math.floor(b.age / 3600)
            if ha ~= hb then return ha < hb end
            local oa, ob = Inspector.Output(a), Inspector.Output(b)
            if oa ~= ob then return oa > ob end
            return a.name < b.name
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

--- Total damage (or healing, whichever is bigger) a source did that we saw: per fight rows x fights, per hit
--- rows x hits. For ranking only.
function Inspector.Output(s)
    if s._out then return s._out end
    local d, h = 0, 0
    for _, r in ipairs(s.rows or {}) do
        local m = measure(r)
        local v = (m == "fight" or m == "hit") and (r.mean or 0) * (r.total or r.n or 1) or 0
        if isHeal(r) then h = h + v else d = d + v end
    end
    s._out = math.max(d, h)
    return s._out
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
    if s and s.curSpec then return out end -- one spec slot: nothing to pick
    for _, r in ipairs(s and s.rows or {}) do
        local label = r.spec or ""
        local x = by[label]
        if not x then x = { label = label, count = 0, age = math.huge }; by[label] = x; out[#out + 1] = x end
        x.count, x.age = x.count + 1, math.min(x.age, r.age)
    end
    table.sort(out, function(a, b) return a.age < b.age end)
    return out
end

local function rankLevel(r)
    local id = spellID(r)
    local rank = id and ns.EnemyPower:Rank(id)
    return rank and rank.level or 0
end

-- area channels that tick for many seconds: their per cast is big but spread out, so they sort low
local LONG_CHANNELS = { Blizzard = true, Hurricane = true, ["Rain of Fire"] = true, Volley = true,
    ["Rain of Arrows"] = true, Tranquility = true }
function Inspector.IsLongChannel(r)
    local id = r.spellID or spellID(r)
    local n = ((id and ns.Util.EnName(id)) or r.name or ""):gsub("%s*%b()$", "")
    if LONG_CHANNELS[n] then return true end
    local d = id and ns.Priors.ParseDescription(id)
    return d ~= nil and d.every ~= nil and (d.over or 0) >= 4 and ns.Priors:IsArea(id) == true
end

-- Generic rows other than melee / ranged / wand / weapon hit / pet leave the list after this long unseen
Inspector.GENERIC_KEEP = 7 * 86400

--- Always-kept Generic rows: auto-attacks, ranged autos (wand, Auto Shot, throw), melee per hit, weapon hit, pet.
function Inspector.GenericCore(r)
    local id = r.spellID or spellID(r)
    if id == 6603 or (id and ns.Priors.RANGED_AUTO[id]) or (r.e and r.e.pet) then return true end
    if r.key:find("^myweap") or r.key:find("^melee:") or r.key:find("^mypet:") then return true end
    return (r.name or ""):find("^Melee") ~= nil
end

--- Talent tree index (ns.TalentTrees order) an ability of `class` belongs to, or nil = generic.
function Inspector.TreeOf(class, r)
    local map = ns.SpellTrees and ns.SpellTrees[class or ""]
    if not map then return nil end
    local id = r.spellID or spellID(r)
    if id == 6603 or (id and ns.Priors.RANGED_AUTO[id]) or (r.e and r.e.pet) then return nil end
    -- English name (the map is English; other client languages show translated names)
    local n = ((id and ns.Util.EnName(id)) or r.name or ""):gsub("%s*%b()$", "")
    return map[n] or map[n:match("^(.-) of ") or ""]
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

--- A per hit row for an ability we only saw as a total (people only; nil = keep the row as it is).
--- Per fight: casts in a fight = total / model per hit, rounded (at least 1), so per hit = total / casts,
--- from the real totals ("~", full colour). Per second: the fight length is unknown, so the model's per
--- hit (faded, like a prediction). The original total stays in the tooltip (others).
function Inspector.PerHitRow(main, id, mode, s)
    if not (id and s and mode.people) then return nil end
    local EP = ns.EnemyPower
    local model = mode.id == "allies" and EP:AllyEstimate(id, s.savedName or s.name) or EP:Estimate(id, predictSrc(s))
    if not model or model <= 0 then return nil end
    -- casts in a fight = total / model hit, rounded, but never more than fit in the fight: the cooldown,
    -- cast time and global cooldown allow 1 + length / interval casts (worst case: cast on cooldown)
    local interval = EP.CastInterval(id)
    local function perHit(total, secs)
        if not total or total < 0 then return -1 end
        local casts = math.max(1, math.floor(total / model + 0.5))
        if secs and secs > 0 then casts = math.min(casts, 1 + math.floor(secs / interval)) end
        return total / casts
    end
    local row = { key = main.key, name = baseName(main), spellID = id, e = main.e, age = main.age, n = main.n,
        total = main.total, spec = main.spec, heal = isHeal(main), used = model, direct = -1, over = -1,
        others = { main }, fromTotal = measure(main) }
    if measure(main) == "fight" then
        -- every saved fight converted on its own; average / low / high of those (consistent with each other)
        local e, vals = main.e, {}
        if e and type(e.ring) == "table" and (e.n or 0) > 0 then
            for i = 0, math.min(e.n, #e.ring) - 1 do
                local j = ((e.idx - 1 - i) % #e.ring) + 1
                local v = e.ring[j]
                if type(v) == "number" and v > 0 then vals[#vals + 1] = perHit(v, e.secs and e.secs[j]) end
            end
        end
        if #vals == 0 then vals = { perHit(main.mean) } end
        local sum, lo, hi = 0, math.huge, -math.huge
        for _, v in ipairs(vals) do sum = sum + v; lo = math.min(lo, v); hi = math.max(hi, v) end
        row.mean, row.min, row.max, row.estimated = sum / #vals, lo, hi, true
    else
        row.mean, row.min, row.max, row.modelOnly = model, -1, -1, true
    end
    for _, o in ipairs(main.others or {}) do row.others[#row.others + 1] = o end
    return row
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
    local respec = {} -- rows from a spec this character no longer has (single spec slot)
    for _, r in ipairs(s and s.rows or {}) do
        if s.curSpec and not hasSpec[r.key] and r.spec and r.spec ~= "" and r.spec ~= s.curSpec then
            respec[#respec + 1] = r
        elseif not hasSpec[r.key] and (spec == nil or (r.spec or "") == spec) then
            local id = spellID(r)
            local rank = id and ns.EnemyPower:Rank(id)
            if rank then seenFamilies[rank.family] = true end
            -- (weapon % rows per mob level band are separate values, not ranks: keep each)
            -- every weapon-hit row (each mob level band, older data) = ONE row per melee / ranged
            local weap = r.key:match("^myweap%a*:(%a+)")
            local gk = weap and ("weap|" .. weap) or ((isHeal(r) and "h" or "d") .. "|" .. baseName(r))
            local g = groups[gk]
            if not g then g = { rows = {} }; groups[gk] = g; order[#order + 1] = gk end
            g.rows[#g.rows + 1] = r
        end
    end
    local dmg, heal, totals, pct, outdated = {}, {}, {}, {}, respec
    -- enemy players with a learned factor (Calibrate: hits counted on us): their per-fight abilities
    -- become per cast = model x factor
    local scale = mode.id == "enemies" and s and ns.Calibrate:Scale(s.savedName or s.name)
    local calibrated = {}
    for _, gk in ipairs(order) do
        local g = groups[gk]
        -- the best rank stays (highest rank level, then newest); older ranks / weapons go to their own section
        -- one row per ability: per hit beats per fight beats per second; then best rank, then newest
        local MP = { hit = 1, pct = 1, fight = 2, rate = 3 }
        table.sort(g.rows, function(a, b)
            local ma, mb = MP[measure(a)] or 4, MP[measure(b)] or 4
            if ma ~= mb then return ma < mb end
            local la, lb = rankLevel(a), rankLevel(b)
            if la ~= lb then return la > lb end
            return a.age < b.age
        end)
        local main = g.rows[1]
        if gk:find("^weap|") then
            -- weapon hit: the all-levels % first, then the newest band; the rest only in its tooltip
            local function wrank(r)
                if r.name:find("%(older data%)") then return 3 end
                return (r.key:find("^myweappct:%a+$") or r.key:find("^myweappct:%a+@")) and 1 or 2
            end
            table.sort(g.rows, function(a, b)
                local wa, wb = wrank(a), wrank(b)
                if wa ~= wb then return wa < wb end
                return a.age < b.age
            end)
            main = g.rows[1]
            main.others = #g.rows > 1 and { unpack(g.rows, 2) } or nil
        else
            -- the same ability measured another way (per fight / per second): in its tooltip only
            local others = {}
            for i = 2, #g.rows do
                local r = g.rows[i]
                if measure(r) ~= measure(main) then others[#others + 1] = r else outdated[#outdated + 1] = r end
            end
            main.others = #others > 0 and others or nil
        end
        if main.name:find("%(older data%)") and not gk:find("^weap|") then
            outdated[#outdated + 1] = main -- (only older-data rows: nothing for the main sections)
        elseif measure(main) == "pct" then
            pct[#pct + 1] = main
        elseif measure(main) ~= "hit" then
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
            -- seen as a total only (per fight / per second): shown in its normal section, unless the
            -- calibrated per cast above already stands for it
            if not calibrated[id or -1] then
                local row = Inspector.PerHitRow(main, id, mode, s)
                -- people: a /s or /fight number is no answer (goal = per cast). No model to convert it with
                -- (seal procs, meter effect IDs): not shown; Raw data still has it
                if not row and not mode.people then row = main end
                if row then
                    if isHeal(main) then heal[#heal + 1] = row else dmg[#dmg + 1] = row end
                end
            end
        elseif isHeal(main) then heal[#heal + 1] = main
        else dmg[#dmg + 1] = main end
    end
    local pred = predicted(mode, s or {}, seenFamilies)
    -- seen / calibrated first, predicted below; damage before heals; long area channels (Blizzard) below
    -- one-shot hits and whole DoTs; then the biggest number first
    local function order3(r)
        -- (totals-only rows: a per second / per fight number isn't comparable to a hit, so after the hits)
        return ((r.predicted or r.modelOnly) and 8 or 0) + (isHeal(r) and 4 or 0) + (measure(r) ~= "hit" and 2 or 0)
            + (Inspector.IsLongChannel(r) and 1 or 0)
    end
    local function byRank(a, b)
        local oa, ob = order3(a), order3(b)
        if oa ~= ob then return oa < ob end
        if a.mean ~= b.mean then return a.mean > b.mean end
        return a.name < b.name
    end
    local items = {}
    -- opts.collapsed(title) -> true hides that section's rows (the header stays, clickable)
    local function add(title, rows, keepOrder)
        if #rows == 0 then return end
        if not keepOrder then table.sort(rows, byRank) end
        local shut = opts.collapsed and opts.collapsed(title) or false
        items[#items + 1] = { header = true, name = title, key = "hdr:" .. title, mean = 0, collapsed = shut, count = #rows }
        if not shut then for _, r in ipairs(rows) do items[#items + 1] = r end end
    end
    local trees = s and s.class and ns.TalentTrees and ns.TalentTrees[s.class]
    if trees and opts.groupBy ~= "type" then
        -- Generic (autos, wands, weapon %, trinkets, procs, consumables), then one section per talent tree
        local generic, per = {}, {}
        for i = 1, #trees do per[i] = {} end
        local function place(r)
            local t = Inspector.TreeOf(s.class, r)
            if t and per[t] then per[t][#per[t] + 1] = r
            elseif Inspector.GenericCore(r) or r.predicted or (r.age or 0) <= Inspector.GENERIC_KEEP then
                generic[#generic + 1] = r
            end -- (potions, trinkets, procs not seen for a week drop out of the list)
        end
        for _, list in ipairs({ dmg, heal, pred }) do for _, r in ipairs(list) do place(r) end end
        table.sort(generic, byRank)
        table.sort(pct, function(a, b) return a.name < b.name end)
        for _, r in ipairs(pct) do generic[#generic + 1] = r end
        add("Generic: auto-attacks, wands, weapon hit, trinkets, procs, consumables", generic, true)
        for i, t in ipairs(trees) do add(t.name, per[i]) end
    else
        if opts.groupBy == "type" then -- predicted rows sit under seen ones inside Damage / Healing
            for _, r in ipairs(pred) do if isHeal(r) then heal[#heal + 1] = r else dmg[#dmg + 1] = r end end
            pred = {}
        end
        add("Damage", dmg)
        add("Healing", heal)
        add("Weapon hit, % of your character sheet's weapon damage (mob armor, glancing blows, misses)", pct)
        add("Predicted — not seen yet (from class, level and estimated gear)", pred)
    end
    add("Older ranks and weapons", outdated)
    return items, #totals
end

--- The ranking that matches what they did: "heal" when healing was at least half their output (damage
--- + healing), else "dmg"; rank in it (nil = not ranked). Old standings without totals: the better rank.
function Inspector.StandingRole(st)
    if not st then return nil end
    local d, h = st.dmgTotal, st.healTotal
    if d and h and d + h > 0 then
        if h / (d + h) >= 0.5 then return "heal", st.heal end
        return "dmg", st.dmg
    end
    if st.heal and (not st.dmg or st.heal < st.dmg) then return "heal", st.heal end
    return "dmg", st.dmg
end

--- "Top 2 healing of 10 in Warsong Gulch (12m ago)" for a meter standing, or nil. Only the ranking of their role.
function Inspector.StandingText(st)
    if not st then return nil end
    local role, rank = Inspector.StandingRole(st)
    if not rank then return nil end
    local parts = { "top " .. rank .. (role == "heal" and " healing" or " damage") }
    return string.format("%s of %d in %s%s (%s ago)", table.concat(parts, ", "), st.n or 0, st.zone or "?",
        st.pvp and "" or " fight", ns.Explorer.AgeText(time() - (st.t or time())))
end

--- Short list tag: "#2 dmg", "#1 heal" (the better of the two), or nil.
local function standingTag(st)
    local role, rank = Inspector.StandingRole(st)
    if not rank then return nil end
    return "#" .. rank .. (role == "heal" and " heal" or " dmg")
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
    local st = s.saved and s.saved.standing
    if mode.id == "me" then
        -- this character's own standing (saved per character since 1.7.1)
        st = nil
        for name, c in pairs(ns.store.chars or {}) do if canon(name) == s.name then st = c.standing end end
    end
    local stText = Inspector.StandingText(st)
    if stText then line2[#line2 + 1] = "|cffffd100" .. stText .. "|r" end
    if mode.people and s.class then
        local sp, from = ns.EnemyPower:SpellPower(s.savedName or s.name, s.class, s.level)
        line2[#line2 + 1] = string.format("spell power ~%d (%s)", sp, from == "player" and "learned from their hits"
            or from == "gear" and "their gear" or "estimated for class and level")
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
    if r.estimated then
        line("Per hit, from fight totals", "~" .. fmt(r.mean))
        line("Their casts can't be counted: each fight's total is split into", nil, 0.6, 0.8, 1)
        line("whole casts of the model's hit (" .. fmt(r.used) .. "), so 533 in a fight = 3 x 178.", nil, 0.6, 0.8, 1)
    elseif r.modelOnly then
        line("Per hit, model only", "~" .. fmt(r.mean), 0.7, 0.7, 0.7)
        line("Only seen as damage per second; one hit is the model's estimate.", nil, 0.6, 0.6, 0.6)
    end
    if r.calibrated then
        line("Per cast, calibrated", fmt(r.mean))
        line(string.format("= model x %.2f: their hits on you counted over fights", r.scale), nil, 0.6, 0.8, 1)
        line("Meter total per fight", fmt(r.perFight) .. " (" .. (r.total or 0) .. " fights)", 0.7, 0.7, 0.7)
    elseif r.predicted then
        line("Predicted: not seen yet", nil, 0.6, 0.6, 0.6)
        line(r.name:find("^Seal of") and "Expected per melee hit" or "Expected per cast", fmt(r.mean))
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
            local sp, from = EP:SpellPower(s and (s.savedName or s.name), s and s.class, s and s.level)
            if s and from ~= "guess" then
                local gear = rank.kind == "h" and ns.PlayerModel and ns.PlayerModel:Gear(s.savedName or s.name)
                local pw = rank.kind == "h" and ((gear and gear.heal and gear.heal > 0) and gear.heal or sp * 1.4) or sp
                line(string.format("Their %s: ~%d (%s)", power, pw, from == "gear" and "inspected gear" or "learned"),
                    nil, 0.85, 0.85, 0.85)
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
                if w.fromGear or w.apFromGear then
                    line("  from their inspected gear", nil, 0.6, 0.6, 0.6)
                else
                    line(string.format("  estimate for a level %d %s in levelling gear", w.level,
                        (s and s.class and LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[s.class]) or "player"),
                        nil, 0.6, 0.6, 0.6)
                end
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
        line("Also: " .. tostring(o.name) .. " = " .. fmt(o.mean) .. " (" .. (o.total or o.n) .. " samples, " .. age(o.age) .. ")",
            nil, 0.6, 0.6, 0.6)
    end
    if mode and mode.people and s and s.class and id then
        local _, _, own = EP:Raw(id, predictSrc(s))
        local _, from = EP:SpellPower(s.savedName or s.name, s.class, s.level)
        line("Prediction uses " .. (own and "their learned spell power" or from == "gear" and "their inspected gear"
            or "the gear estimate for their level"), nil, 0.6, 0.6, 0.6)
    end
    line(r.key, nil, 0.4, 0.4, 0.4)
    return L
end

---------------------------------------------------------------- frame

local BAR_TEX = "Interface\\TargetingFrame\\UI-StatusBar"
local COLS = { -- right-aligned columns of the ability list, right to left
    { label = "Seen", w = 40 }, { label = "Over time", w = 64 },
    { label = "Instant", w = 54 }, { label = "High", w = 72 }, { label = "Low", w = 72 },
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
    local className = ns.Util.ClassName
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
    self.header:SetPoint("RIGHT", f, "RIGHT", -240, 0) -- right column: group button, totals (spec picker: Refresh)
    self.header:SetJustifyH("LEFT"); self.header:SetJustifyV("TOP"); self.header:SetHeight(34)
    self.specDD = CreateFrame("DropdownButton", nil, f, "WowStyle1DropdownTemplate")
    self.specDD:SetWidth(190)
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
    -- section grouping: by talent tree (spec) or by what the ability does (damage / healing)
    local gb = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    gb:SetSize(200, 22)
    gb:SetPoint("TOPRIGHT", -16, -84)
    -- the spec picker (only for characters / players with more than one spec) sits left of the button
    self.specDD:SetPoint("RIGHT", gb, "LEFT", -10, 0)
    local function gbText() gb:SetText(Inspector:GroupBy() == "type" and "Group: damage / healing" or "Group: spec") end
    gbText()
    gb:SetScript("OnClick", function()
        Inspector:SetGroupBy(Inspector:GroupBy() == "type" and "spec" or "type"); gbText()
    end)
    gb:SetScript("OnEnter", function(b)
        GameTooltip:SetOwner(b, "ANCHOR_RIGHT")
        GameTooltip:SetText("Sections by talent tree (Generic + one per spec), or by what the ability does "
            .. "(Damage, Healing). Classes only; mobs are always by damage / healing.", 1, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    gb:SetScript("OnLeave", function() GameTooltip:Hide() end)
    self.groupBtn = gb
    cb:SetScript("OnClick", function(b) Inspector.showTotals = b:GetChecked() and true or false; Inspector:Refresh() end)
    cb:SetScript("OnEnter", function(b)
        GameTooltip:SetOwner(b, "ANCHOR_RIGHT")
        GameTooltip:SetText("Abilities whose hits couldn't be counted (their casts were hidden from us): the meter only "
            .. "gives a total per fight. Not a damage number per hit, so hidden unless you ask.", nil, nil, nil, nil, true)
        GameTooltip:Show()
    end)
    cb:SetScript("OnLeave", function() GameTooltip:Hide() end)
    self.totals = cb
    -- "Player model": what we believe about this player (spec, assumed talents, gear, power) and why
    local mb = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    mb:SetSize(200, 22)
    mb:SetPoint("TOPRIGHT", -16, -108)
    mb:SetScript("OnClick", function() Inspector.showModel = not Inspector.showModel; Inspector:Refresh() end)
    mb:SetScript("OnEnter", function(b)
        GameTooltip:SetOwner(b, "ANCHOR_RIGHT")
        GameTooltip:SetText("Stats, spec, gear and talents of this player.", 1, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    mb:SetScript("OnLeave", function() GameTooltip:Hide() end)
    self.modelBtn = mb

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
    self.colRow = colRow
    self.spellBox = list(f, 20, function(row, r) Inspector:InitSpell(row, r) end)
    self.spellBox:SetPoint("TOPLEFT", right, -148)
    self.spellBox:SetPoint("BOTTOMRIGHT", -30, 92)
    self.detail = W.Label(f, "", "GameFontHighlightSmall")
    self.detail:SetPoint("TOPLEFT", self.spellBox, "BOTTOMLEFT", 2, -8)
    self.detail:SetPoint("BOTTOMRIGHT", -24, 10)
    self.detail:SetJustifyH("LEFT"); self.detail:SetJustifyV("TOP")
    -- player model page (replaces the ability list while shown)
    local ms = CreateFrame("ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
    ms:SetPoint("TOPLEFT", right, -132)
    ms:SetPoint("BOTTOMRIGHT", -30, 14)
    local mc = CreateFrame("Frame", nil, ms)
    mc:SetSize(400, 10)
    ms:SetScrollChild(mc)
    ms:SetScript("OnSizeChanged", function(_, w)
        mc:SetWidth(w)
        if Inspector.modelPage and ms:IsShown() then Inspector:DrawModel() end
    end)
    ms:Hide()
    self.modelScroll, self.modelChild = ms, mc
    self.modelRows, self.modelHeads = {}, {}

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
    row.bar:SetValue(0) -- no filled bars (they ran under the numbers): the name carries the colour
    row.lvl:SetText(s.level and tostring(s.level) or "??")
    row.lvl:SetTextColor(levelColor(s.level))
    row.left:SetText(s.name)
    if s.noData then row.left:SetTextColor(0.5, 0.5, 0.5)
    else row.left:SetTextColor(sourceColor(mode, s, false)) end
    local tag = mode.id == "allies" and standingTag(s.saved and s.saved.standing)
    if tag then row.right:SetText("|cffffd100" .. tag .. "|r")
    else row.right:SetText(s.noData and "|cff777777no data|r" or "") end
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
            if btn.data.header then Inspector:ToggleSection(btn.data.name); return end
            if btn.data.predicted or btn.data.calibrated then return end
            Inspector.spell = btn.data.key
            Inspector.detail:SetText(ns.Explorer:DetailText(btn.data))
            Inspector.spellBox:ForEachFrame(function(fr) if fr.data then Inspector:InitSpell(fr, fr.data) end end)
        end)
    end
    row.data = r
    local fmt, age = ns.Explorer.Fmt, ns.Explorer.AgeText
    if r.header then
        row.bar:SetValue(0)
        row.left:SetText((r.collapsed and "[+] " or "[-] ") .. r.name
            .. (r.collapsed and ("  |cff888888(" .. (r.count or 0) .. ")|r") or ""))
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
    if r.calibrated then name = name .. "  |cff66aaffcalibrated|r" end
    if r.e and r.e.pet then name = name .. "  |cff888888(pet)|r" end
    row.left:SetText(name)
    if r.predicted or r.modelOnly then row.left:SetTextColor(sc[1] * 0.6, sc[2] * 0.6, sc[3] * 0.6)
    else row.left:SetTextColor(sc[1], sc[2], sc[3]) end
    local function num(v) return (v and v >= 0) and fmt(v) or "" end
    local pred = (not r.predicted and r.used and r.used >= 0 and math.abs(r.used - r.mean) >= 1) and r.used or nil
    -- per second / per fight rows: the unit on the number, and the model's per hit next to it
    local m = measure(r)
    local unit = m == "rate" and "/s" or (m == "fight" and "/fight" or "")
    if m ~= "hit" and not (r.e and r.e.pet) then
        local id = spellID(r)
        local mode = modeOf(self.mode)
        if id and self.cur and mode.people then
            pred = mode.id == "allies" and ns.EnemyPower:AllyEstimate(id, self.cur.savedName or self.cur.name)
                or ns.EnemyPower:Estimate(id, predictSrc(self.cur))
        end
    end
    local function withUnit(t) return (unit ~= "" and t ~= "") and (t .. "|cff888888" .. unit .. "|r") or t end
    local vals = {
        r.predicted and "" or age(r.age), num(r.over), num(r.direct),
        -- (calibrated rows: low/high are -1, the average is model x factor)
        -- (low / high carry the same unit as the average: a per fight range is not a hit range)
        withUnit(num(r.max)), withUnit(num(r.min)), pred and ("|cff66ff66" .. fmt(pred) .. "|r") or "",
        (r.predicted or r.modelOnly) and ("|cffaaaaaa~" .. fmt(r.mean) .. "|r")
            or r.estimated and ("|cffffffff~" .. fmt(r.mean) .. "|r")
            or ("|cffffffff" .. fmt(r.mean) .. "|r" .. (unit ~= "" and ("|cff888888" .. unit .. "|r") or "")),
    }
    for i, c in ipairs(row.cells) do c:SetText(vals[i]) end
    row.bg:SetColorTexture(1, 1, 1, r.key == self.spell and 0.15 or 0.03)
end

-- sections closed by default until the user opens them
Inspector.DEFAULT_COLLAPSED = { ["Older ranks and weapons"] = true }

--- Collapsed state of a section header (saved in db.inspector.collapsed; default from DEFAULT_COLLAPSED).
function Inspector:IsCollapsed(title)
    local saved = ns.db and ns.db.inspector and ns.db.inspector.collapsed
    local v = saved and saved[title]
    if v == nil then return self.DEFAULT_COLLAPSED[title] == true end
    return v
end

--- "spec" (talent tree sections, default) or "type" (damage / healing), saved in db.inspector.groupBy.
function Inspector:GroupBy()
    return ns.db and ns.db.inspector and ns.db.inspector.groupBy or "spec"
end

function Inspector:SetGroupBy(v)
    ns.db.inspector = ns.db.inspector or {}
    ns.db.inspector.groupBy = v
    self:Refresh()
end

function Inspector:ToggleSection(title)
    ns.db.inspector = ns.db.inspector or {}
    ns.db.inspector.collapsed = ns.db.inspector.collapsed or {}
    ns.db.inspector.collapsed[title] = not self:IsCollapsed(title)
    self:Refresh()
end

--- The player model page's text for source `s` (Model/PlayerModel:Describe, coloured).
function Inspector.ModelText(s, mode)
    local name = s.savedName or s.name
    local out = {}
    for _, l in ipairs(ns.PlayerModel:Describe(name, s.class, s.level, mode.id == "allies" and "ally" or "enemy")) do
        out[#out + 1] = string.format("|cff%02x%02x%02x%s|r", l[2] * 255, l[3] * 255, l[4] * 255, l[1])
    end
    return table.concat(out, "\n")
end

-- Player model page drawn like the game's character stats pane: a gold category title on a dark band, then
-- label / value rows on alternating stripes; details of a value in its tooltip.
local MODEL_ROW_H, MODEL_HEAD_H, MODEL_GAP = 16, 22, 16

local function atlasOr(tex, atlas, r, g, b, a)
    if tex.SetAtlas and C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(atlas) then
        tex:SetAtlas(atlas)
        tex:SetVertexColor(1, 1, 1, a)
    else
        tex:SetColorTexture(r, g, b, a)
    end
end

function Inspector:ModelHead(i)
    local h = self.modelHeads[i]
    if h then return h end
    h = CreateFrame("Frame", nil, self.modelChild)
    h.bg = h:CreateTexture(nil, "BACKGROUND")
    h.bg:SetAllPoints()
    atlasOr(h.bg, "UI-Character-Info-Title", 0, 0, 0, 0.6)
    h.text = h:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    h.text:SetPoint("CENTER", 0, 0)
    self.modelHeads[i] = h
    return h
end

function Inspector:ModelRow(i)
    local r = self.modelRows[i]
    if r then return r end
    r = CreateFrame("Button", nil, self.modelChild)
    r.bg = r:CreateTexture(nil, "BACKGROUND")
    r.bg:SetAllPoints()
    r.label = r:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    r.label:SetPoint("LEFT", 8, 0)
    r.label:SetJustifyH("LEFT")
    r.value = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r:SetScript("OnEnter", function(b)
        if not (b.tip and #b.tip > 0) then return end
        GameTooltip:SetOwner(b, "ANCHOR_RIGHT")
        GameTooltip:SetText(b.label:GetText() .. "  " .. (b.value:GetText() or ""), 1, 1, 1)
        for _, l in ipairs(b.tip) do GameTooltip:AddLine(l, 1, 0.82, 0, true) end
        GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    self.modelRows[i] = r
    return r
end

--- Lays out PlayerModel:Page sections: "full" ones across, column 1 / 2 ones side by side between them.
function Inspector:DrawModel(page)
    page = page or self.modelPage
    self.modelPage = page
    if not page then return end
    for _, r in ipairs(self.modelRows) do r:Hide() end
    for _, h in ipairs(self.modelHeads) do h:Hide() end
    local width = self.modelChild:GetWidth()
    if not width or width < 200 then width = 600 end
    local colW = (width - MODEL_GAP) / 2
    local nr, nh = 0, 0
    local function place(sec, x, w, top)
        nh = nh + 1
        local h = self:ModelHead(nh)
        h:ClearAllPoints()
        h:SetPoint("TOPLEFT", x, -top)
        h:SetSize(w, MODEL_HEAD_H)
        h.text:SetText(sec.title)
        h:Show()
        top = top + MODEL_HEAD_H + 2
        for k, row in ipairs(sec.rows) do
            nr = nr + 1
            local r = self:ModelRow(nr)
            r:ClearAllPoints()
            r:SetPoint("TOPLEFT", x, -top)
            r:SetSize(w, MODEL_ROW_H)
            atlasOr(r.bg, "UI-Character-Info-Line-Bounce", 1, 1, 1, k % 2 == 1 and 0.06 or 0)
            if k % 2 == 0 then r.bg:Hide() else r.bg:Show() end
            r.label:SetText(row.label)
            r.value:ClearAllPoints()
            if sec.col == "full" then
                -- long values (talent effects): left-aligned after a fixed label column
                r.value:SetPoint("LEFT", math.min(240, w * 0.4), 0)
                r.value:SetPoint("RIGHT", -8, 0)
                r.value:SetJustifyH("LEFT")
            else
                r.value:SetPoint("RIGHT", -8, 0)
                r.value:SetJustifyH("RIGHT")
            end
            r.value:SetText(row.value)
            r.value:SetTextColor(row.color[1], row.color[2], row.color[3])
            r.tip = row.tip
            r:Show()
            top = top + MODEL_ROW_H
        end
        return top + 10
    end
    local top, i = 4, 1
    while page[i] and page[i].col == "full" do top = place(page[i], 0, width, top); i = i + 1 end
    local t1, t2, rest = top, top, {}
    for j = i, #page do
        local s = page[j]
        if s.col == 1 then t1 = place(s, 0, colW, t1)
        elseif s.col == 2 then t2 = place(s, colW + MODEL_GAP, colW, t2)
        else rest[#rest + 1] = s end
    end
    top = math.max(t1, t2)
    for _, s in ipairs(rest) do top = place(s, 0, width, top) end
    self.modelChild:SetHeight(top + 10)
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
        self.mode == "allies" and "by meter standing, newest match first"
            or (self.mode == "me" and "highest level first")
            or (self.mode == "enemies" and "newest first, then most damage") or "biggest hit first"))
    local cur
    for _, s in ipairs(sources) do if s.name == self.selected then cur = s end end
    if not cur then cur = sources[1]; self.selected = cur and cur.name; self.spec = nil end
    self.cur = cur
    self.sourceBox:SetDataProvider(CreateDataProvider(sources), ScrollBoxConstants.RetainScrollPosition)
    local items = self:Breakdown(cur, self.spec, { totals = self.showTotals,
        collapsed = function(title) return Inspector:IsCollapsed(title) end, groupBy = self:GroupBy() }, mode)
    local maxHit = 1
    for _, r in ipairs(items) do if not r.header then maxHit = math.max(maxHit, r.mean) end end
    self.maxHit = maxHit
    self.header:SetText(cur and self:Header(mode, cur) or "Nobody matches these filters.")
    local specs = self:Specs(cur)
    self.specDD:SetShown(#specs > 0)
    -- keep the header text clear of the right-hand controls (wider while the spec picker shows)
    self.header:SetPoint("RIGHT", self.frame, "RIGHT", #specs > 0 and -450 or -240, 0)
    if self.specDD.GenerateMenu then self.specDD:GenerateMenu() end
    self.specDD:SetDefaultText(self.spec and (self.spec ~= "" and self.spec or "Spec unknown") or ("All specs (" .. #specs .. ")"))
    self.totals:SetShown(false) -- (totals rows are in the normal sections now)
    self.totals:SetChecked(self.showTotals == true)
    self.spellBox:SetDataProvider(CreateDataProvider(items))
    -- player model page: people only
    local canModel = mode.people and cur ~= nil and cur.class ~= nil
    self.modelBtn:SetShown(canModel)
    self.modelBtn:SetText(self.showModel and "Back to abilities" or "Stats and talents")
    local showModel = canModel and self.showModel
    self.modelScroll:SetShown(showModel and true or false)
    self.spellBox:SetShown(not showModel); self.colRow:SetShown(not showModel); self.detail:SetShown(not showModel)
    if showModel then
        self:DrawModel(ns.PlayerModel:Page(cur.savedName or cur.name, cur.class, cur.level,
            mode.id == "allies" and "ally" or "enemy"))
    end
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
