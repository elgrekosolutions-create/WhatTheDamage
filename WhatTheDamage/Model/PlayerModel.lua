-- PlayerModel: what we believe about another player (ally or enemy), and where each belief comes from.
-- Everything we observe feeds it; every estimate for that player (EnemyPower) reads from it.
--
--   spec     detected tree (Units:SpecOf: a talent spell of that tree seen cast) -> default talent build
--   talents  talent effects (generated blocks in Classes/<Class>.lua): talents that change single spells ("Cone of Cold +35%", "Frost
--            spells +100% crit bonus"). Unknown builds: the detected tree's damage talents, full rank, in
--            level order, while talent points (level - 9) last. UNCONFIRMED (real builds vary).
--   gear     Track/Inspect (out of combat, CanInspect): spell power / healing / attack power / weapon dps
--            summed from their equipped items. Replaces the class + level guess as the prior.
--   power    learned on top (Samples): sp:plr / sp:ally from counted casts (EnemyPower:Learn/LearnAlly) and
--            from whole-fight totals (time budget below).
--
-- Time budget (allies only: their meter DamageDone is everything they did; an enemy's total is only what
-- hit US): casts_i = total_i / perCast_i(SP), each taking at least its cast interval (GCD 1.5 s, cast time,
-- cooldown). Players cast most of a fight, so the SP at which those casts fill BUSY of it is their spell
-- power. Area spells (target count unknown), autos and abilities without a model are left out.
local _, ns = ...

local PM = {}
ns.PlayerModel = PM

-- share of a fight a player spends casting (GCDs / cast bars, autos and wands not counted). Backtest on our own
-- logs (tools/sim/backtest.lua, 147 fights, 12-04): mage median 0.73, warlock 0.34 (DoTs + wand), paladin 0.18,
-- hunter 0.20 (autos do the work). Others UNCONFIRMED.
PM.BUSY = 0.5
PM.BUSY_CLASS = {} -- PROFILE.busy in Classes/<Class>.lua
PM.CRIT = 0.05         -- assumed crit chance for crit-damage talents: base, levelling gear adds ~none (user 12-04)
local MIN_SECS = 10
local SP_MAX = 1500

--- Talent tree indexes from a spec token: "r3" -> {3 = 1}, "rh1-3"/"r1-3" -> {1 = 2/3, 3 = 1/3},
--- "nFrost" (signature spell) -> that tree by name.
local function treesOf(token, class)
    if not token then return nil end
    local n = token:match("^n(.+)$")
    if n then
        for i, t in ipairs(ns.TalentTrees and ns.TalentTrees[class or ""] or {}) do
            if t.name:gsub("%W", "") == n then return { [i] = 1 } end
        end
        return nil
    end
    local r = token:match("^r(%d+)$")
    if r then return { [tonumber(r)] = 1 } end
    local a, b = token:match("^rh?(%d+)%-(%d+)$")
    if a then return { [tonumber(a)] = 2 / 3, [tonumber(b)] = 1 / 3 } end
    return nil
end
PM.TreesOf = treesOf

--- Default build for a class + spec token at a level: { { def, rank, tree } } of TalentMods entries.
local function defaultBuild(class, token, level)
    local trees = treesOf(token, class)
    if not (class and trees and level) then return nil end
    local out = {}
    for tree, share in pairs(trees) do
        local points = math.floor(math.max(0, level - 9) * share)
        local list = {}
        for _, def in ipairs(ns.TalentMods and ns.TalentMods[class] or {}) do
            if def.tree == tree and def.level <= level then list[#list + 1] = def end
        end
        table.sort(list, function(x, y) return x.level < y.level end)
        for _, def in ipairs(list) do
            local rank = math.min(def.max, points)
            if rank <= 0 then break end
            points = points - rank
            out[#out + 1] = { def = def, rank = rank, tree = tree }
        end
    end
    return out
end
-- static data (TalentMods): built once per class + spec + level (ns.Util.Memo)
PM.DefaultBuild = select(1, ns.Util.Memo(function(_, class, token, level) return defaultBuild(class, token, level) end,
    1e9, function(_, class, token, level) return class and token and level and (class .. token .. level) or nil end))

local function me() return ns.Util.FullName("player") end

--- Talent build of a player: { { def, rank, tree } }, how ("talents" read from the client | "assumed" for the spec).
--- Our own characters: the ranks read from their talent nodes (chars[name].talents, saved out of combat); others
--- (or nothing read): the default build of the detected spec.
function PM:Build(name, class, level)
    local c = name and ns.store and ns.store.chars and ns.store.chars[name]
    if c and c.talents and class then
        local out = {}
        for _, def in ipairs(ns.TalentMods and ns.TalentMods[class] or {}) do
            local r = def.node and c.talents[def.node]
            if r and r > 0 then out[#out + 1] = { def = def, rank = math.min(r, def.max), tree = def.tree } end
        end
        return out, "talents"
    end
    local token = name and ((name == me() and ns.Spec:Token()) or ns.Units:SpecOf(name))
    return self:DefaultBuild(class, token, level), "assumed"
end

--- Reads our talent ranks (out of combat; C_Traits node ranks, UNCONFIRMED on Forever) into chars[me].talents.
function PM:ReadOwnTalents()
    if InCombatLockdown() or not (ns.store and ns.store.chars) then return end
    local _, class = UnitClass("player")
    class = ns.Secret.Str(class)
    local name = me()
    if not (class and name and ns.Exceptions) then return end
    -- every node of the class (class modules ask for any talent by name: Classes:Talent)
    local ranks, any = {}, false
    for _, tree in ipairs(ns.TalentTrees and ns.TalentTrees[class] or {}) do
        for _, node in ipairs(tree.nodes) do
            local r = ns.Exceptions.NodeRank(node)
            if r then ranks[node] = r; any = true end
        end
    end
    if not any then return end
    ns.store.chars[name] = ns.store.chars[name] or {}
    ns.store.chars[name].talents = ranks
    PM.ClearCaches()
end

-- Base primary stats at level 60: PROFILE.base60 in Classes/<Class>.lua. Level 1 = 20 each, linear between.
PM.BASE60 = {}
PM.STATS = { "str", "agi", "sta", "int", "spi" }
PM.STAT_NAMES = { str = "Strength", agi = "Agility", sta = "Stamina", int = "Intellect", spi = "Spirit" }

function PM.BaseStat(class, level, k)
    local b = PM.BASE60[class or ""]
    local lv = math.max(1, math.min(60, level or 60))
    return 20 + ((b and b[k] or 60) - 20) * (lv - 1) / 59
end

--- Primary stats: { [k] = { value, base, gear, pct, talents = { "Arcane Mind 5/5" }, sheet } }. Our own characters:
--- the character sheet (talents included). Others: (class base + item stats) x (1 + talent %).
local function stats(_, name, class, level)
    local gear = PM:Gear(name)
    local pct, from = {}, {}
    for _, b in ipairs(PM:Build(name, class, level) or {}) do
        for _, m in ipairs(b.def.mods) do
            if m.k == "stat" then
                pct[m.stat] = (pct[m.stat] or 0) + m.pct * b.rank / b.def.max
                from[m.stat] = from[m.stat] or {}
                table.insert(from[m.stat], string.format("%s %d/%d", b.def.talent, b.rank, b.def.max))
            end
        end
    end
    local out = {}
    for _, k in ipairs(PM.STATS) do
        local sheet = gear and gear.sheet and gear.sheet[k]
        if sheet then
            out[k] = { value = sheet, sheet = true, pct = pct[k] or 0, talents = from[k] }
        else
            local base, g = PM.BaseStat(class, level, k), gear and gear[k]
            out[k] = { value = (base + (g or 0)) * (1 + (pct[k] or 0) / 100), base = base, gear = g, pct = pct[k] or 0,
                talents = from[k] }
        end
    end
    return out
end
local statsMemo, clearStats = ns.Util.Memo(stats, 5, function(_, name, class, level)
    return name and class and (name .. class .. tostring(level)) or nil end)
PM.Stats = statsMemo

--- What talents add to spell power, healing and attack power: { sp, heal, ap, rows = { talent, rank, max, power,
--- amount, from, pct, cond } }. Derived from the stats above (or the level).
local function talentPower(_, name, class, level)
    local t = { sp = 0, heal = 0, ap = 0, rows = {} }
    local st
    for _, b in ipairs(PM:Build(name, class, level) or {}) do
        for _, m in ipairs(b.def.mods) do
            if m.k == "power" then
                st = st or PM:Stats(name, class, level)
                local f = b.rank / b.def.max
                local of = m.from == "level" and (level or 60) or (st[m.from] and st[m.from].value or 0)
                local amount = of * m.pct * f / 100
                t[m.power] = t[m.power] + amount
                t.rows[#t.rows + 1] = { talent = b.def.talent, rank = b.rank, max = b.def.max, power = m.power,
                    amount = amount, from = m.from, pct = m.pct * f, cond = m.cond }
            end
        end
    end
    return t
end
local powerMemo, clearPower = ns.Util.Memo(talentPower, 5, function(_, name, class, level)
    return name and class and (name .. class .. tostring(level)) or nil end)
PM.TalentPower = powerMemo

--- Seconds talents add to spell `sname` for this player, and the talents ({ "Nature's Splendor 1/1" }).
function PM:DurationBonus(sname, name, class, level)
    local sec, from = 0, nil
    if not sname then return 0 end
    for _, b in ipairs(self:Build(name, class, level) or {}) do
        for _, m in ipairs(b.def.mods) do
            if m.k == "dur" then
                for _, n in ipairs(m.spells) do
                    if n == sname then
                        sec = sec + m.sec * b.rank / b.def.max
                        from = from or {}
                        from[#from + 1] = string.format("%s %d/%d", b.def.talent, b.rank, b.def.max)
                    end
                end
            end
        end
    end
    return sec, from
end

-- our own spells (Priors hook): talents read from the client, else assumed for our spec
local ownDuration, clearOwnDur = ns.Util.Memo(function(id)
    local _, class = UnitClass("player")
    local level = ns.Secret.Num(UnitLevel("player"))
    return (PM:DurationBonus(ns.Util.SpellName(id), me(), ns.Secret.Str(class), level))
end, 5)
ns.Priors.DurationBonus = ownDuration

function PM.ClearCaches() clearStats(); clearPower(); clearOwnDur() end

for _, ev in ipairs({ "ID_LOGIN", "PLAYER_TALENT_UPDATE", "ID_SPEC_CHANGED", "PLAYER_REGEN_ENABLED" }) do
    ns:On(ev, function() ns.Util.Later("pm:talents", function() PM:ReadOwnTalents() end) end)
end

local function spellName(id)
    local n = ns.Util.SpellName(id)
    if n then return n end
    local r = ns.EnemyPower:Rank(id)
    if r then return r.family end
    local info = C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(id)
    return info and ns.Secret.Str(info.name)
end

local function isInstant(id)
    local info = C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(id)
    return info and type(info.castTime) == "number" and info.castTime == 0
end

--- Does talent mod `m` apply to spell `id` (name, school) of `class`?
local function applies(m, id, name, school, class)
    if m.all then return true end
    if m.instant then return isInstant(id) end
    if m.schools then
        for _, s in ipairs(m.schools) do if s == school then return true end end
        return false
    end
    for _, n in ipairs(m.spells or {}) do
        if n == name then return true end
        -- "Destruction spells", "Seals": a tree name or a family prefix
        local trees = ns.TalentTrees and ns.TalentTrees[class] or {}
        for i, t in ipairs(trees) do
            if t.name == n and ns.SpellTrees and ns.SpellTrees[class] and ns.SpellTrees[class][name] == i then return true end
        end
        if n:sub(-1) == "s" and name and name:find("^" .. n:sub(1, -2)) then return true end
    end
    return false
end

--- Talent multipliers for one spell of a player: direct, periodic, applied { {talent, rank, max, effect} }.
--- src = { name, class, level } (spec from Units:SpecOf). 1, 1 when the spec is unknown.
function PM:TalentMult(spellID, src)
    local class = src and (src.class or ns.EnemyPower:ClassOf(spellID))
    local build = src and src.name and self:Build(src.name, class, src.level)
    if not build or #build == 0 then return 1, 1, nil end
    local name, school = spellName(spellID), ns.Priors:SchoolOf(spellID)
    local r = ns.EnemyPower:Rank(spellID)
    local weapon = r and (r.kind == "w" or r.kind == "f")
    local heal = r and r.kind == "h"
    local md, mo, applied = 1, 1, {}
    for _, b in ipairs(build) do
        for _, m in ipairs(b.def.mods) do
            local f = b.rank / b.def.max
            local kindOk = (m.k == "heal") == (heal == true) or m.k == "periodic" or m.k == "dur"
            if kindOk and m.spells and applies(m, spellID, name, school, class) or (kindOk and not m.spells and m.pct
                and m.k ~= "stat" and m.k ~= "power" and applies(m, spellID, name, school, class)) then
                local d, o = 1, 1
                if m.k == "dur" then
                    -- longer DoT, same ticks: periodic part x (base + extra) / base (base = the rank's tooltip length)
                    local p = ns.Priors.ParseDescription(spellID)
                    local base = p and (p.baseOver or p.over)
                    if base and base > 0 then o = (base + m.sec * f) / base end
                elseif m.k == "dmg" or m.k == "heal" then d = 1 + m.pct * f / 100; o = d
                elseif m.k == "periodic" then o = 1 + m.pct * f / 100
                elseif m.k == "crit" then d = 1 + (m.pct * f / 100) * (weapon and 1 or 0.5)
                elseif m.k == "critbonus" then d = 1 + PM.CRIT * 0.5 * m.pct * f / 100 end
                if d ~= 1 or o ~= 1 then
                    md, mo = md * d, mo * o
                    applied[#applied + 1] = { talent = b.def.talent, rank = b.rank, max = b.def.max, k = m.k, pct = (m.pct or 0) * f,
                        sec = m.sec and m.sec * f }
                end
            end
        end
    end
    return md, mo, applied
end

--- One multiplier for a spell's total (direct share `share`).
function PM:TalentTotal(spellID, src, share)
    local md, mo = self:TalentMult(spellID, src)
    share = share or 1
    return md * share + mo * (1 - share)
end

--- Has this player a talent profile (spec known)? Then the class-wide "done" modifier is not used on top.
function PM:HasProfile(src)
    local token = src and src.name and ns.Units:SpecOf(src.name)
    local p = src and src.name and (ns.Units:Player(src.name) or ns.Units:Ally(src.name))
    return treesOf(token, src.class or (p and p.class)) ~= nil
end

--- Gear from an inspect: { sp, heal, ap, mhdps, rdps, ilvl, items, t } or nil.
function PM:Gear(name)
    local p = name and (ns.Units:Ally(name) or ns.Units:Player(name))
    if p and p.gear then return p.gear end
    local c = name and ns.store.chars and ns.store.chars[name] -- our own characters (Inspect readMine)
    return c and c.gear
end

--- Crit chance estimate (for later use): melee and spell %. Vanilla-style: levelling gear barely adds crit, so it is
--- base (~5%) + their assumed talents up to 60; past 60 it depends on gear (not modelled yet). (user 12-04)
--- melee, spell, source
function PM:Crit(name, class, level)
    local lv = level or 60
    local melee, spell = 5, 5
    local build = self:Build(name, class, lv)
    local any = false
    for _, b in ipairs(build or {}) do
        for _, m in ipairs(b.def.mods) do
            if m.k == "crit" and m.all then
                local v = m.pct * b.rank / b.def.max
                melee, spell = melee + v, spell + v
                any = true
            end
        end
    end
    return melee, spell, any and "estimate + talents" or "estimate"
end

---------------------------------------------------------------- time budget (allies)
local noted = {}  -- [name] = { secs, [id] = total }
local pending = false

function PM:NoteFight(name, spellID, total, secs)
    if not (name and spellID and total and total > 0 and secs and secs >= MIN_SECS) then return end
    local n = noted[name] or { secs = secs, ab = {} }
    noted[name] = n
    n.secs = math.max(n.secs, secs)
    n.ab[spellID] = (n.ab[spellID] or 0) + total
    if not pending then
        pending = true
        ns.Util.Queue(function() pending = false; PM:SolveNoted() end)
    end
end

--- Seconds of casting a fight's totals need at spell power `sp`; and the share of the counted damage that
--- depends on spell power (nothing to solve when ~none does).
local function busyAt(ab, src, sp)
    local t, spDmg, all = 0, 0, 0
    for id, total in pairs(ab) do
        local s = { name = src.name, class = src.class, level = src.level, sp = sp }
        local per = ns.EnemyPower:Raw(id, s)
        if per and per > 0 then
            t = t + total / per * ns.EnemyPower.CastTime(id)
            all = all + total
            local r = ns.EnemyPower:Rank(id)
            if r and r.kind == "s" and (r.direct + r.over) >= 0.05 then spDmg = spDmg + total end
        end
    end
    return t, all > 0 and spDmg / all or 0
end

--- Spell power at which `ab` (spell id -> total) fills BUSY of `secs`, or nil (+ why).
function PM:SolveBudget(ab, src, secs)
    local use = {}
    for id, total in pairs(ab) do
        local r = ns.EnemyPower:Rank(id)
        if id ~= 6603 and not ns.Priors.RANGED_AUTO[id] and not ns.Priors:IsArea(id) and not (r and r.kind == "h") then
            use[id] = total
        end
    end
    local target = secs * (PM.BUSY_CLASS[src.class or ""] or PM.BUSY)
    local tLow, share = busyAt(use, src, 0)
    if share < 0.5 then return nil, "most damage doesn't scale with spell power" end
    if tLow <= target then return nil, "idle: even with no spell power the casts fit (lower bound only)" end
    local tHigh = busyAt(use, src, SP_MAX)
    if tHigh > target then return nil, "too many casts even at max spell power (area/cleave or missing data)" end
    local lo, hi = 0, SP_MAX
    for _ = 1, 30 do
        local mid = (lo + hi) / 2
        if busyAt(use, src, mid) > target then lo = mid else hi = mid end
    end
    return (lo + hi) / 2
end

function PM:SolveNoted()
    for name, n in pairs(noted) do
        local a = ns.Units:Ally(name)
        if a and a.class then
            local src = { name = name, class = a.class, level = a.level }
            local sp, why = self:SolveBudget(n.ab, src, n.secs)
            if sp then
                ns.Samples:Add("sp:ally:" .. name, math.floor(sp + 0.5) + 1, 1,
                    { name = "Spell power", kind = "sp", srcName = name, level = a.level, from = "budget" })
                a.spFrom = a.spFrom or {}
                a.spFrom.budget = (a.spFrom.budget or 0) + 1
            end
            ns.Log:Info("learn", "spellpower budget", name, string.format("fight=%.0fs", n.secs),
                sp and ("sp=" .. math.floor(sp + 0.5)) or ("skipped: " .. tostring(why)))
        end
    end
    wipe(noted)
end


---------------------------------------------------------------- Inspector "Player model" page
-- Laid out like the game's character stats pane: sections of label / value rows, a value raised by talents in
-- green, the details of each value in its hover tooltip. Facts only (user 12-04: no math explanations).
local GREEN, GREY, WHITE = { 0.1, 1, 0.1 }, { 0.6, 0.6, 0.6 }, { 1, 1, 1 }

local function fmtAge(t)
    local mins = t and math.floor((time() - t) / 60) or 0
    return mins < 60 and (mins .. " min ago") or mins < 2880 and (math.floor(mins / 60) .. " h ago")
        or (math.floor(mins / 1440) .. " days ago")
end

local MOD_LABEL = { dmg = "damage", heal = "healing", periodic = "periodic", crit = "crit chance", critbonus = "crit damage" }
local POWER_LABEL = { sp = "spell power", heal = "healing", ap = "attack power" }
local FROM_LABEL = { int = "Intellect", spi = "Spirit", level = "level" }

--- What one talent does for this player, short ("Cone of Cold +35% damage", "+64 spell power").
local function talentEffect(b, st, level)
    local fx = {}
    local f = b.rank / b.def.max
    for _, m in ipairs(b.def.mods) do
        if m.k == "dur" then
            fx[#fx + 1] = string.format("%s +%g s", table.concat(m.spells, ", "), m.sec * f)
        elseif m.k == "stat" then
            fx[#fx + 1] = string.format("%s +%d%%", PM.STAT_NAMES[m.stat], math.floor(m.pct * f + 0.5))
        elseif m.k == "power" then
            local of = m.from == "level" and (level or 60) or (st[m.from] and st[m.from].value or 0)
            fx[#fx + 1] = string.format("+%d %s%s", math.floor(of * m.pct * f / 100 + 0.5), POWER_LABEL[m.power],
                m.cond == "form" and " (forms)" or m.cond == "pet" and " (demon out)" or "")
        else
            local what = m.spells and table.concat(m.spells, ", ") or m.schools and (table.concat(m.schools, "/") .. " spells")
                or m.instant and "instant spells" or "all spells"
            fx[#fx + 1] = string.format("%s +%d%% %s", what, math.floor(m.pct * f + 0.5), MOD_LABEL[m.k] or m.k)
        end
    end
    return table.concat(fx, "; ")
end

--- The page: { { title, col = 1 | 2 | "full", rows = { { label, value, color, tip = { lines } } } } }.
function PM:Page(name, class, level, kind)
    local secs = {}
    local function section(title, col)
        local s = { title = title, col = col, rows = {} }
        secs[#secs + 1] = s
        return s
    end
    local function row(s, label, value, color, tip)
        s.rows[#s.rows + 1] = { label = label, value = value, color = color or WHITE, tip = tip }
    end
    local mine = name and ns.store.chars and ns.store.chars[name] ~= nil
    local gear = self:Gear(name)
    local st = self:Stats(name, class, level)
    local tp = self:TalentPower(name, class, level) or { sp = 0, heal = 0, ap = 0, rows = {} }
    local usesSP = (ns.EnemyPower.ROLE_SP[class or ""] or 0.5) > 0
    local usesAP = (ns.EnemyPower.ROLE_AP[class or ""] or 0.8) >= 0.5
    local function talentTip(kindKey)
        local t = {}
        for _, r in ipairs(tp.rows) do
            if r.power == kindKey then
                t[#t + 1] = string.format("%s %d/%d: +%d (%d%% of %s)", r.talent, r.rank, r.max, math.floor(r.amount + 0.5),
                    math.floor(r.pct + 0.5), FROM_LABEL[r.from] or r.from)
            end
        end
        return t
    end

    -- spec
    local spec = section("Spec", "full")
    local build, how = self:Build(name, class, level)
    if mine then
        local token = name == me() and ns.Spec:Token() or nil
        row(spec, "Spec", token and ns.Spec:Label(token, class) or "Not detected yet", token and WHITE or GREY)
    else
        local token, conf, specFrom = ns.Units:SpecOf(name)
        row(spec, "Spec", token and ns.Spec:LabelConf(token, class, conf) or "Not detected yet", token and WHITE or GREY,
            token and { specFrom == "usage" and "From the abilities they use" or "A talent of this tree seen cast" } or nil)
    end
    row(spec, "Talents", how == "talents" and "Read from the game" or (build and #build > 0 and "Assumed for the spec") or "None known",
        (build and #build > 0) and WHITE or GREY)

    -- attributes
    local attr = section("Attributes", 1)
    for _, k in ipairs(PM.STATS) do
        local s = st[k]
        local tip = {}
        if s.sheet then tip[#tip + 1] = "Character sheet"
        else
            tip[#tip + 1] = string.format("Base %d (estimate for the class and level)", math.floor(s.base + 0.5))
            tip[#tip + 1] = s.gear and string.format("Items +%d", s.gear) or "Items: not inspected"
        end
        for _, t in ipairs(s.talents or {}) do tip[#tip + 1] = t end
        row(attr, PM.STAT_NAMES[k], tostring(math.floor(s.value + 0.5)), s.pct > 0 and GREEN or WHITE, tip)
    end

    -- spell
    local mc, sc, cFrom = self:Crit(name, class, level)
    if usesSP then
        local sp = section("Spell", 1)
        local v = ns.EnemyPower:SpellPower(name, class, level)
        local key = (kind == "ally" or ns.Units:Ally(name)) and ("sp:ally:" .. name) or ("sp:plr:" .. ns.Units:PlayerKey(name))
        local e = ns.store.samples[key]
        local from = (e and e.n > 0) and string.format("Learned from %d fight%s", e.n, e.n == 1 and "" or "s")
            or (gear and gear.sp and "Items + talents") or "Estimate for the class and level"
        local tip = { from }
        for _, t in ipairs(talentTip("sp")) do tip[#tip + 1] = t end
        row(sp, "Spell power", tostring(math.floor(v + 0.5)), tp.sp > 0 and GREEN or WHITE, tip)
        if gear and gear.heal and (gear.heal > 0 or tp.heal > 0) then
            row(sp, "Healing", tostring(math.floor(gear.heal + tp.heal + 0.5)), tp.heal > 0 and GREEN or WHITE, talentTip("heal"))
        end
        row(sp, "Crit", string.format("%.0f%%", sc), WHITE, { cFrom })
    end

    -- melee / ranged
    if usesAP then
        local ml = section("Melee", 2)
        local ap, apFrom = ns.EnemyPower:AttackPower(name, class, level)
        local tip = { apFrom == "learned" and "From their melee hits" or apFrom == "gear" and "Items + talents"
            or "Estimate for the class and level" }
        for _, t in ipairs(talentTip("ap")) do tip[#tip + 1] = t end
        row(ml, "Attack power", tostring(math.floor(ap + 0.5)), (tp.ap > 0 and apFrom ~= "learned") and GREEN or WHITE, tip)
        local hit, learned = ns.EnemyPower:WeaponHit(name, class, level)
        row(ml, "Weapon hit", tostring(math.floor((hit or 0) + 0.5)), WHITE,
            { learned and "Learned" or (gear and gear.mhdps and "Items") or "Estimate" })
        row(ml, "Crit", string.format("%.0f%%", mc), WHITE, { cFrom })
        if class == "HUNTER" then
            local rg = section("Ranged", 2)
            row(rg, "Ranged weapon hit", tostring(math.floor((ns.EnemyPower:WeaponHit(name, class, level, true) or 0) + 0.5)),
                WHITE, { gear and gear.rdps and "Items" or "Estimate" })
        end
    end

    -- gear: item values, talents' share as a green +N (like the game shows bonuses)
    local g = section("Gear", 2)
    if gear then
        local function plus(n) return n >= 0.5 and string.format(" |cff20ff20+%d|r", math.floor(n + 0.5)) or "" end
        if usesSP then
            row(g, "Spell power", (gear.sp or 0) .. plus(tp.sp), WHITE, talentTip("sp"))
            row(g, "Healing", (gear.heal or 0) .. plus(tp.heal), WHITE, talentTip("heal"))
        end
        if usesAP or (gear.ap or 0) > 0 then row(g, "Attack power", (gear.ap or 0) .. plus(tp.ap), WHITE, talentTip("ap")) end
        if gear.mhdps then row(g, "Weapon dps", string.format("%.1f", gear.mhdps)) end
        if gear.rdps then row(g, "Ranged dps", string.format("%.1f", gear.rdps)) end
        row(g, "Item level", tostring(gear.ilvl or 0), WHITE, { string.format("%d items", gear.items or 0) })
        row(g, mine and "Read" or "Inspected", fmtAge(gear.t), GREY)
    else
        row(g, "Items", "Not inspected", GREY, { "Groupmates, your target and mouseover are inspected out of combat." })
    end

    -- talents
    local tal = section(how == "talents" and "Talents" or "Talents (assumed for the spec)", "full")
    if build and #build > 0 then
        for _, b in ipairs(build) do
            row(tal, string.format("%s %d/%d", b.def.talent, b.rank, b.def.max), talentEffect(b, st, level))
        end
    else
        row(tal, "None", "", GREY)
    end
    return secs
end

--- Flat text lines { text, r, g, b } of the page (tests, plain views).
function PM:Describe(name, class, level, kind)
    local L = {}
    for _, s in ipairs(self:Page(name, class, level, kind)) do
        L[#L + 1] = { s.title, 1, 0.82, 0 }
        for _, r in ipairs(s.rows) do
            L[#L + 1] = { "  " .. r.label .. (r.value ~= "" and (" " .. r.value) or ""), r.color[1], r.color[2], r.color[3] }
        end
    end
    return L
end
