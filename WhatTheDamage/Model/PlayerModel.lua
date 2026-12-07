-- PlayerModel: what we believe about another player (ally or enemy), and where each belief comes from.
-- Everything we observe feeds it; every estimate for that player (EnemyPower) reads from it.
--
--   spec     detected tree (Units:SpecOf: a talent spell of that tree seen cast) -> default talent build
--   talents  Data/TalentMods (generated): talents that change single spells ("Cone of Cold +35%", "Frost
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
PM.BUSY_CLASS = { MAGE = 0.73, WARLOCK = 0.34, PALADIN = 0.18, HUNTER = 0.20 }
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
    local token = src and src.name and ns.Units:SpecOf(src.name)
    local build = self:DefaultBuild(class, token, src and src.level)
    if not build or #build == 0 then return 1, 1, nil end
    local name, school = spellName(spellID), ns.Priors:SchoolOf(spellID)
    local r = ns.EnemyPower:Rank(spellID)
    local weapon = r and (r.kind == "w" or r.kind == "f")
    local heal = r and r.kind == "h"
    local md, mo, applied = 1, 1, {}
    for _, b in ipairs(build) do
        for _, m in ipairs(b.def.mods) do
            local f = b.rank / b.def.max
            local kindOk = (m.k == "heal") == (heal == true) or m.k == "periodic"
            if kindOk and applies(m, spellID, name, school, class) then
                local d, o = 1, 1
                if m.k == "dmg" or m.k == "heal" then d = 1 + m.pct * f / 100; o = d
                elseif m.k == "periodic" then o = 1 + m.pct * f / 100
                elseif m.k == "crit" then d = 1 + (m.pct * f / 100) * (weapon and 1 or 0.5)
                elseif m.k == "critbonus" then d = 1 + PM.CRIT * 0.5 * m.pct * f / 100 end
                if d ~= 1 or o ~= 1 then
                    md, mo = md * d, mo * o
                    applied[#applied + 1] = { talent = b.def.talent, rank = b.rank, max = b.def.max, k = m.k, pct = m.pct * f }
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
    local token = name and ns.Units:SpecOf(name)
    for _, b in ipairs(self:DefaultBuild(class, token, lv) or {}) do
        for _, m in ipairs(b.def.mods) do
            if m.k == "crit" and m.all then
                local v = m.pct * b.rank / b.def.max
                melee, spell = melee + v, spell + v
            end
        end
    end
    return melee, spell, token and "estimate + talents" or "estimate"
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
--- Lines { text, r, g, b }: spec, assumed talents, gear, power. Facts only (user 12-04: no math explanations in
--- the addon; the ability tooltips are the only detailed view).
function PM:Describe(name, class, level, kind)
    local L = {}
    local function add(t, r, g, b) L[#L + 1] = { t, r or 1, g or 1, b or 1 } end
    local function head(t) add(t, 1, 0.82, 0) end
    local grey = 0.6
    local token, conf, specFrom = ns.Units:SpecOf(name)
    head("Spec")
    local c = token and 1 or grey
    add("  " .. (token and (ns.Spec:LabelConf(token, class, conf)
        .. (specFrom == "usage" and ", from the abilities they use" or ", talent seen")) or "Not detected yet"), c, c, c)
    add(" ")
    head("Talents (assumed for the spec)")
    local build = self:DefaultBuild(class, token, level)
    if build and #build > 0 then
        for _, b in ipairs(build) do
            local fx = {}
            for _, m in ipairs(b.def.mods) do
                local what = m.spells and table.concat(m.spells, ", ") or m.schools and (table.concat(m.schools, "/") .. " spells")
                    or m.instant and "instant spells" or "all spells"
                local label = ({ dmg = "damage", heal = "healing", periodic = "periodic", crit = "crit chance",
                    critbonus = "crit damage" })[m.k] or m.k
                fx[#fx + 1] = string.format("%s +%d%% %s", what, math.floor(m.pct * b.rank / b.def.max + 0.5), label)
            end
            add(string.format("  %s %d/%d: %s", b.def.talent, b.rank, b.def.max, table.concat(fx, "; ")))
        end
    else
        add("  None", grey, grey, grey)
    end
    add(" ")
    head("Gear")
    local gear = self:Gear(name)
    if gear then
        local mins = gear.t and math.floor((time() - gear.t) / 60) or 0
        add(string.format("  Spell power %d, healing %d, attack power %d%s  (%d items, inspected %s ago)",
            gear.sp or 0, gear.heal or 0, gear.ap or 0, gear.mhdps and string.format(", weapon %.1f dps", gear.mhdps) or "",
            gear.items or 0, mins < 60 and (mins .. " min") or (math.floor(mins / 60) .. " h")))
    else
        add("  Not inspected", grey, grey, grey)
    end
    add(" ")
    head("Power used")
    local usesSP = (ns.EnemyPower.ROLE_SP[class or ""] or 0.5) > 0
    local usesAP = (ns.EnemyPower.ROLE_AP[class or ""] or 0.8) >= 0.5
    if usesSP then
        local sp = ns.EnemyPower:SpellPower(name, class, level)
        local key = (kind == "ally" or ns.Units:Ally(name)) and ("sp:ally:" .. name) or ("sp:plr:" .. ns.Units:PlayerKey(name))
        local e = ns.store.samples[key]
        local from = (e and e.n > 0) and string.format("learned, %d fight%s", e.n, e.n == 1 and "" or "s")
            or (gear and gear.sp and "gear") or "estimate"
        add(string.format("  Spell power %d  (%s)", math.floor(sp + 0.5), from))
    end
    if usesAP then
        local ap, apFrom = ns.EnemyPower:AttackPower(name, class, level)
        add(string.format("  Attack power %d  (%s)", math.floor(ap + 0.5), apFrom))
        local hit, learned = ns.EnemyPower:WeaponHit(name, class, level)
        add(string.format("  Melee weapon hit %d  (%s)", math.floor((hit or 0) + 0.5), learned and "learned" or
            (gear and gear.mhdps and "gear" or "estimate")))
        if class == "HUNTER" then
            add(string.format("  Ranged weapon hit %d  (%s)", math.floor((ns.EnemyPower:WeaponHit(name, class, level, true) or 0) + 0.5),
                gear and gear.rdps and "gear" or "estimate"))
        end
    end
    local mc, sc, cFrom = self:Crit(name, class, level)
    if usesSP and usesAP then
        add(string.format("  Crit %.0f%% melee, %.0f%% spell  (%s)", mc, sc, cFrom))
    else
        add(string.format("  Crit %.0f%%  (%s)", usesSP and sc or mc, cFrom))
    end
    return L
end
