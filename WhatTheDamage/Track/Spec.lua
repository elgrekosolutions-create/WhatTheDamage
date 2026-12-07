-- Spec: which specialization the player is in, so learned own values (my:, myheal:, tick:...) are kept
-- per spec (a healer and a dps set of the same character do very different numbers), and so exceptions
-- (Model/Exceptions.lua) can switch on from what this character knows or casts that others don't.
--
-- Detection, best first (re-run on talent/spec events):
--   1. spec API (GetSpecialization + GetSpecializationInfo) when Forever provides it
--   2. talent tree with the most points (GetTalentTabInfo)
--   3. signature spells: a deep talent of one tree known (IsPlayerSpell) or seen cast
-- All of this is UNCONFIRMED on Forever; the log says which path won ("spec: ...").
local _, ns = ...

local Spec = {}
ns.Spec = Spec

-- deep talents that only one tree gets (Classic names). [class] = { { spec, role, names... } }
local SIGNATURE = {
    DRUID = { { "Restoration", "healer", "Swiftmend", "Tree of Life" }, { "Balance", "caster", "Moonkin Form" },
        { "Feral", "melee", "Leader of the Pack", "Mangle (Cat)", "Mangle (Bear)", "Mangle" } },
    MAGE = { { "Fire", "caster", "Combustion", "Blast Wave", "Dragon's Breath" },
        { "Frost", "caster", "Ice Barrier", "Cold Snap", "Summon Water Elemental" },
        { "Arcane", "caster", "Arcane Power", "Presence of Mind" } },
    PRIEST = { { "Shadow", "caster", "Shadowform", "Vampiric Embrace" },
        { "Discipline", "healer", "Power Infusion", "Pain Suppression" },
        { "Holy", "healer", "Circle of Healing", "Spirit of Redemption" } },
    PALADIN = { { "Holy", "healer", "Holy Shock" }, { "Protection", "tank", "Holy Shield", "Avenger's Shield" },
        { "Retribution", "melee", "Repentance", "Crusader Strike", "Seal of Command" } },
    SHAMAN = { { "Restoration", "healer", "Mana Tide Totem", "Earth Shield" },
        { "Elemental", "caster", "Elemental Mastery", "Totem of Wrath" }, { "Enhancement", "melee", "Stormstrike", "Shamanistic Rage" } },
    WARLOCK = { { "Affliction", "caster", "Siphon Life", "Unstable Affliction" },
        { "Demonology", "caster", "Soul Link", "Summon Felguard" }, { "Destruction", "caster", "Conflagrate", "Shadowfury" } },
    WARRIOR = { { "Arms", "melee", "Mortal Strike" }, { "Fury", "melee", "Bloodthirst" },
        { "Protection", "tank", "Shield Slam", "Devastate" } },
    ROGUE = { { "Assassination", "melee", "Cold Blood", "Mutilate" }, { "Combat", "melee", "Adrenaline Rush", "Blade Flurry" },
        { "Subtlety", "melee", "Preparation", "Premeditation", "Shadowstep" } },
    HUNTER = { { "Beast Mastery", "ranged", "Bestial Wrath" }, { "Marksmanship", "ranged", "Trueshot Aura" },
        { "Survival", "ranged", "Wyvern Sting" } },
}
Spec.SIGNATURE = SIGNATURE

local cur = { token = nil, name = nil, role = nil, via = nil }
Spec.seen = {} -- [spellID] = true and [lower name] = true: spells we cast this session

local function class()
    local _, c = UnitClass("player")
    return ns.Secret.Str(c)
end

--- Is `nameOrID` a spell this character has (spellbook/talent) or was seen casting?
--- true / false (readable: not known) / nil (can't tell: API missing or the answer is secret, e.g. in combat)
function Spec:Has(nameOrID)
    if type(nameOrID) == "number" then
        if self.seen[nameOrID] then return true end
        if not IsPlayerSpell then return nil end
        return ns.Secret.Bool(IsPlayerSpell(nameOrID))
    end
    local lname = nameOrID:lower()
    if self.seen[lname] then return true end
    -- by-name lookup: only returns spells the client knows; guarded, some clients reject names
    local ok, info = pcall(function() return C_Spell and C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(nameOrID) end)
    if not ok then return nil end
    if type(info) ~= "table" then return false end
    local id = ns.Secret.Num(info.spellID)
    if not id or not IsPlayerSpell then return nil end
    return ns.Secret.Bool(IsPlayerSpell(id))
end

local function fromApi()
    local get = (C_SpecializationInfo and C_SpecializationInfo.GetSpecialization) or GetSpecialization
    local info = (C_SpecializationInfo and C_SpecializationInfo.GetSpecializationInfo) or GetSpecializationInfo
    if not get or not info then return end
    local ok, idx = pcall(get)
    idx = ok and ns.Secret.Num(idx)
    if not idx or idx <= 0 then return end
    local ok2, id, name, _, _, role = pcall(info, idx)
    id = ok2 and ns.Secret.Num(id)
    if not id or id <= 0 then return end
    local r = ns.Secret.Str(role)
    name = ns.Secret.Str(name)
    -- Forever's spec API gives ONE spec per class, named like the class ("Mage" 1482, log 2026-11-30):
    -- says nothing about the talent tree -> ignore it and let talents / signature spells decide
    local className = ns.Secret.Str(UnitClass("player"))
    if not name or name == className then return end
    return "s" .. id, name, r and r:lower(), "api"
end

-- 2/3 rule shared by both talent paths: trees = { { i, pts, name, role }, ... } with pts > 0
local function pickTrees(trees, via)
    if #trees == 0 then return end
    table.sort(trees, function(a, b) return a.pts > b.pts end)
    local a, b = trees[1], trees[2]
    -- hybrid: the second tree has at least 2/3 of the top tree's points (and a real investment)
    if b and b.pts >= 5 and b.pts * 3 >= a.pts * 2 then
        if b.i < a.i then a, b = b, a end
        return "h" .. a.i .. "-" .. b.i, "Hybrid " .. a.name .. " / " .. b.name, nil, via
    end
    return "t" .. a.i, a.name, a.role, via
end

--- Points per tree from Forever's node talents (C_Traits), using Data/TalentTrees.lua.
--- Returns { { i, pts, name, role } } or nil when unreadable. UNCONFIRMED on Forever: logged by Detect.
function Spec:TreePoints()
    local list = ns.TalentTrees and ns.TalentTrees[class() or ""]
    if not list or not (C_ClassTalents and C_ClassTalents.GetActiveConfigID and C_Traits and C_Traits.GetNodeInfo) then return end
    local ok, cfg = pcall(C_ClassTalents.GetActiveConfigID)
    cfg = ok and ns.Secret.Num(cfg)
    if not cfg then return end
    local trees, any = {}, false
    for i, t in ipairs(list) do
        local pts = 0
        for _, node in ipairs(t.nodes) do
            local ok2, info = pcall(C_Traits.GetNodeInfo, cfg, node)
            if ok2 and type(info) == "table" then
                local r = ns.Secret.Num(info.activeRank or info.currentRank or info.ranksPurchased)
                if r then any = true; pts = pts + r end
            end
        end
        trees[#trees + 1] = { i = i, pts = pts, name = t.name, role = t.role == "damage" and nil or t.role }
    end
    return any and trees or nil
end

local function fromTraits()
    local all = Spec:TreePoints()
    if not all then return end
    local parts, trees = {}, {}
    for _, t in ipairs(all) do
        parts[#parts + 1] = t.name .. "=" .. t.pts
        if t.pts > 0 then trees[#trees + 1] = t end
    end
    local line = table.concat(parts, " ")
    if line ~= Spec.lastTreeLine then
        Spec.lastTreeLine = line
        ns.Log:Info("spec", "talent points: " .. line)
    end
    -- the reference's tree order is ours: "r" tokens so they never mix with talent-tab "t" tokens
    local token, name, role, via = pickTrees(trees, "talent nodes")
    if token then token = "r" .. token:sub(2) end
    return token, name, role, via
end

local function fromTalents()
    if not GetNumTalentTabs or not GetTalentTabInfo then return end
    local ok, n = pcall(GetNumTalentTabs)
    if not ok or not n or n <= 0 then return end
    local trees = {}
    for i = 1, n do
        -- Classic returns name, icon, pointsSpent; later clients id, name, desc, icon, pointsSpent: take
        -- the first number after the name-like fields
        local r = { pcall(GetTalentTabInfo, i) }
        if r[1] then
            local name, pts
            for j = 2, #r do
                local v = r[j]
                if type(v) == "string" and not name and not v:find("/", 1, true) and not v:find("\\", 1, true) then name = v end
                if type(v) == "number" and j > 2 and v < 100 and not pts and name then pts = v end
            end
            if pts and pts > 0 then trees[#trees + 1] = { i = i, pts = pts, name = name } end
        end
    end
    return pickTrees(trees, "talents")
end

local function fromSignature()
    for _, s in ipairs(SIGNATURE[class() or ""] or {}) do
        for i = 3, #s do
            if Spec:Has(s[i]) == true then return "n" .. s[1]:gsub("%W", ""), s[1], s[2], "spell " .. s[i] end
        end
    end
end

local function roleFor(name)
    for _, s in ipairs(SIGNATURE[class() or ""] or {}) do
        if s[1] == name then return s[2] end
    end
end

function Spec:Detect()
    local token, name, role, via = fromTraits()
    if not token then token, name, role, via = fromApi() end
    if not token then token, name, role, via = fromTalents() end
    if not token then token, name, role, via = fromSignature() end
    role = role or roleFor(name)
    -- nothing readable (in combat the answers can be secret): keep what we had, else the last spec this
    -- character was seen in (saved out of combat)
    local saved = WhatTheDamageCharDB and WhatTheDamageCharDB.spec
    -- in combat the answers can be secret or partial (log: api spec unreadable -> signature -> back):
    -- never switch spec mid-fight, only fill it in when unknown
    if cur.token and InCombatLockdown() then return cur.token end
    if not token then
        if cur.token then return cur.token end
        -- (a saved class-wide API spec, "s<id>" named like the class, came from before that was ignored)
        if saved and saved.token and saved.token:find("^s%d") then saved = nil end
        if saved then token, name, role, via = saved.token, saved.name, saved.role, "saved (" .. tostring(saved.via) .. ")" end
    elseif WhatTheDamageCharDB and not InCombatLockdown() then
        WhatTheDamageCharDB.spec = { token = token, name = name, role = role, via = via }
    end
    -- remember the readable name of this token for this class (the explorer's Spec column)
    if token and name and ns.store then
        ns.store.specNames = ns.store.specNames or {}
        ns.store.specNames[(class() or "?") .. ":" .. token] = name
    end
    if token ~= cur.token then
        local old = cur.name
        cur.token, cur.name, cur.role, cur.via = token, name, role, via
        ns.Log:Info("spec", "spec: " .. tostring(name) .. " (" .. tostring(token) .. ", " .. tostring(role) ..
            ") via " .. tostring(via) .. (old and (" was " .. old) or ""))
        ns:Fire("ID_SPEC_CHANGED", token, name, role)
    end
    return token
end

--- Short key suffix for the current spec ("s105", "t3", "nRestoration"), nil when unknown.
--- Spec token ("n<Spec>") whose signature list holds `spellName` for `class`, or nil.
function Spec:TokenForSpell(cls, spellName)
    local lname = spellName:lower()
    for _, s in ipairs(SIGNATURE[cls or ""] or {}) do
        for i = 3, #s do
            if s[i]:lower() == lname then return "n" .. s[1]:gsub("%W", "") end
        end
    end
    -- any other talent of the class (Forever talent trees, Data/SpellTrees TalentSpells): its tree, "r<n>"
    -- (the signature list first: players already split by "n<Spec>" keep their data)
    local tree = ns.TalentSpells and ns.TalentSpells[cls or ""] and ns.TalentSpells[cls][spellName]
    if tree then return "r" .. tree end
end

-- Play style: which tree's abilities another player's damage + healing comes from (meter, per fight). Baseline
-- abilities (Maul, Claw, Wrath) are no talents, so a levelling feral druid never showed a signature spell. Used only
-- while no talent/signature spell has set their spec. Per tree amounts fade x USAGE_FADE per fight.
-- Confidence (0-100) = the leading tree's share x min(1, (fights + 1) / (USAGE_FULL + 1)). An assumption is taken from
-- USAGE_MIN_CONF on (better a likely spec than none); talent spells seen = CONF_TALENT.
local USAGE_FADE, USAGE_FULL, USAGE_MIN_CONF = 0.8, 4, 35
Spec.CONF_TALENT, Spec.CONF_SIGNATURE_OWN = 95, 80
local AUTOS = { [6603] = true, [75] = true, [5019] = true, [3018] = true, [2764] = true }

--- One fight's per-spell amounts of `p` (allies/players record): { [spellID] = amount }. Sets p.spec when one
--- tree leads enough to assume it. Returns token, confidence or nil.
function Spec:NoteUsage(p, who, amounts)
    if not p or not p.class or (p.spec and p.specFrom ~= "usage") then return nil end
    local trees = ns.SpellTrees and ns.SpellTrees[p.class]
    if not trees then return nil end
    local fight, any = {}, false
    for id, amount in pairs(amounts) do
        local n = not AUTOS[id] and C_Spell and C_Spell.GetSpellName and ns.Secret.Str(C_Spell.GetSpellName(id))
        local tree = n and trees[n]
        if tree and amount > 0 then fight[tree] = (fight[tree] or 0) + amount; any = true end
    end
    if not any then return nil end
    local u = p.usage or {}
    for k, v in pairs(u) do if type(k) == "number" then u[k] = v * USAGE_FADE end end
    for tree, v in pairs(fight) do u[tree] = (u[tree] or 0) + v end
    u.fights = (u.fights or 0) + 1
    p.usage = u
    local sum, best, bestV = 0, nil, 0
    for k, v in pairs(u) do
        if type(k) == "number" then
            sum = sum + v
            if v > bestV then best, bestV = k, v end
        end
    end
    if sum <= 0 then return nil end
    local conf = math.floor(bestV / sum * 100 * math.min(1, (u.fights + 1) / (USAGE_FULL + 1)) + 0.5)
    if conf < USAGE_MIN_CONF then
        if p.specFrom == "usage" then p.specConf = conf end -- weaker evidence now: still assumed, less sure
        return nil
    end
    local tok = "r" .. best
    if tok ~= p.spec then
        ns.Log:Info("spec", "play style spec:", tostring(who), p.class, tostring(p.spec), "->", tok,
            string.format("(%d%% of damage+healing from that tree, %d fights, %d%% sure)", bestV / sum * 100, u.fights, conf))
    end
    p.spec, p.specFrom, p.specConf = tok, "usage", conf
    return tok, conf
end

--- Our own spec's confidence: read from the talent API / points = 100, a signature spell known = 80.
function Spec:Confidence()
    if not cur.token then return 0 end
    local via = tostring(cur.via)
    if via:find("spell") then return Spec.CONF_SIGNATURE_OWN end
    return 100
end

--- Label with its confidence: "Feral" when certain, "Feral (72% sure)" for an assumption.
function Spec:LabelConf(token, cls, conf)
    local l = self:Label(token, cls)
    if l ~= "" and conf and conf < 100 then l = l .. string.format(" (%d%% sure)", conf) end
    return l
end

--- Readable name of a spec token for the explorer: a talent tree ("Fire"), "Hybrid Fire / Frost",
--- or "" when unknown. Names come from detection (saved per class) or the signature lists.
function Spec:Label(token, cls)
    if not token then return "" end
    local saved = ns.store and ns.store.specNames and ns.store.specNames[(cls or "?") .. ":" .. token]
    if saved then return saved end
    local n = token:match("^n(.+)$")
    if n then
        for _, s in ipairs(SIGNATURE[cls or ""] or {}) do
            if s[1]:gsub("%W", "") == n then return s[1] end
        end
        return n
    end
    local t = token:match("^t(%d+)$")
    if t then return "Talent tree " .. t end -- tab order may differ from SIGNATURE order: no guessing
    local trees = ns.TalentTrees and ns.TalentTrees[cls or ""] or {}
    local r = token:match("^r(%d+)$")
    if r then return trees[tonumber(r)] and trees[tonumber(r)].name or ("Talent tree " .. r) end
    local ra, rb = token:match("^rh?(%d+)%-(%d+)$")
    if ra and trees[tonumber(ra)] and trees[tonumber(rb)] then
        return "Hybrid " .. trees[tonumber(ra)].name .. " / " .. trees[tonumber(rb)].name
    end
    -- class-wide API spec (Forever has one per class): learned before the tree was known
    if token:find("^s%d") then return "Not detected" end
    local a, b = token:match("^h(%d+)%-(%d+)$")
    if a then return "Hybrid (trees " .. a .. " + " .. b .. ")" end
    return token
end

--- Number shown for a spec token (talent tab / signature tree order, 1-3), or nil.
--- "t2" -> 2, "nFire" with class MAGE -> 1; API tokens ("s<id>") have no number.
function Spec:Index(token, cls)
    if not token then return nil end
    local t = token:match("^t(%d+)$")
    if t then return tonumber(t) end
    local n = token:match("^n(.+)$")
    if n then
        for i, s in ipairs(SIGNATURE[cls or ""] or {}) do
            if s[1]:gsub("%W", "") == n then return i end
        end
    end
end

function Spec:Token() return cur.token end
function Spec:Name() return cur.name end
function Spec:Role() return cur.role end

local function redetect() ns.Util.Later("spec", function() if ns.store then Spec:Detect() end end) end
ns:On("PLAYER_ENTERING_WORLD", redetect)
for _, ev in ipairs({ "PLAYER_TALENT_UPDATE", "ACTIVE_TALENT_GROUP_CHANGED", "PLAYER_SPECIALIZATION_CHANGED",
    "CHARACTER_POINTS_CHANGED", "TRAIT_CONFIG_UPDATED", "PLAYER_REGEN_ENABLED", "SPELLS_CHANGED" }) do -- no LEARNED_SPELL_IN_TAB here
    ns:On(ev, redetect)
end

-- a spell we cast that we hadn't seen: may reveal the spec or switch an exception on
ns:On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellID)
    if unit ~= "player" then return end
    local id = ns.Secret.Num(spellID)
    if not id or Spec.seen[id] then return end
    Spec.seen[id] = true
    local name = C_Spell and C_Spell.GetSpellName and ns.Secret.Str(C_Spell.GetSpellName(id))
    if name then Spec.seen[name:lower()] = true end
    if not cur.token or cur.via and cur.via:find("^spell") then Spec:Detect() end
    ns:Fire("ID_SPELL_FIRST_SEEN", id, name)
end)
