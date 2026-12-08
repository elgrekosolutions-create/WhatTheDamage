-- Exceptions: talents/procs that add an effect the normal providers don't know about (Bloom heals for
-- the caster's spirit when a HoT ends, Ignite puts a DoT on crits...). Each one lives in its class's file
-- (Classes/<Class>.lua) and calls Exceptions:Define{...}. A detector decides whether it applies to this
-- character; only active ones predict. One estimator provider ("exceptions") collects them all.
--
--   Exceptions:Define{
--     id = "bloom", name = "Bloom", class = "DRUID",      -- class: optional filter
--     spells = { "Bloom", 12345 },  -- detector: any of these known (spellbook/talent) or seen cast
--     tree = "Fire", level = 15,    -- estimate when nothing is readable: our spec is this tree, level >= this
--     node = 105794, maxRank = 5,   -- optional: talent node; Forever talents use ONE spell ID for every
--                                   -- rank (reference/forever), so the rank comes from the node (C_Traits)
--                                   -- and falls back to maxRank when the node can't be read
--     detect = function(def) return rank or nil end,     -- optional: custom detector (replaces the above)
--     Collect = function(def, unit, ctx, out, rank) end, -- add segments like a provider
--   }
--
-- Detectors re-run on login, talent/spec changes and the first time we cast any spell (ID_SPELL_FIRST_SEEN),
-- so a talent only seen when it procs/casts still switches its exception on. Override per exception:
-- ns.db.exceptions[id] = "on" | "off" (default "auto").
local _, ns = ...

local Exceptions = {}
ns.Exceptions = Exceptions

local defs = {}    -- in definition order
local active = {}  -- [id] = rank (number) for exceptions that apply now

function Exceptions:Define(def)
    assert(def.id and def.Collect, "exception needs id and Collect")
    defs[#defs + 1] = def
    return def
end

local function playerClass()
    local _, c = UnitClass("player")
    return ns.Secret.Str(c)
end

--- Points in talent node `node` (nil when the trait API isn't there / can't be read). UNCONFIRMED on Forever.
function Exceptions.NodeRank(node)
    if not (C_ClassTalents and C_ClassTalents.GetActiveConfigID and C_Traits and C_Traits.GetNodeInfo) then return nil end
    local ok, rank = pcall(function()
        local cfg = C_ClassTalents.GetActiveConfigID()
        local info = cfg and C_Traits.GetNodeInfo(cfg, node)
        return info and (info.activeRank or info.currentRank or info.ranksPurchased)
    end)
    return ok and ns.Secret.Num(rank) or nil
end

--- Talent assumed from level + spec when it can't be read: the def's tree is our spec and we're at
--- least the level its first point needs (def.tree / def.level from reference/forever/classes/*.md).
local function estimate(def)
    if not def.tree then return nil end
    local level = ns.Secret.Num(UnitLevel("player"))
    if ns.Spec:Name() == def.tree and level and level >= (def.level or 10) then
        return def.maxRank or 1, "estimate (" .. def.tree .. ", level " .. level .. ")"
    end
    return nil, "estimate: not " .. def.tree
end

--- rank or nil, how, definite (true when read from the client rather than assumed)
local function detect(def)
    if def.class and def.class ~= playerClass() then return nil, "other class", true end
    if def.detect then return def.detect(def) end
    local nodeRank = def.node and Exceptions.NodeRank(def.node)
    if nodeRank then
        if nodeRank > 0 then return nodeRank, "talent node", true end
        return nil, "talent node: 0 points", true
    end
    local unknown = false
    for _, s in ipairs(def.spells or {}) do
        local has = ns.Spec:Has(s)
        if has == true then return def.maxRank or 1, "spell " .. tostring(s), true end
        if has == nil then unknown = true end
    end
    if not unknown and def.spells then return nil, "not known", true end
    local rank, via = estimate(def)
    return rank, via, false
end

function Exceptions:Refresh(why)
    if not ns.store then return end
    for _, def in ipairs(defs) do
        local mode = ns.db.exceptions and ns.db.exceptions[def.id] or "auto"
        local rank, via
        if mode == "on" then rank, via = def.maxRank or 1, "forced on"
        elseif mode ~= "off" then
            -- talents can be hidden in combat: there, trust what was read out of combat (saved per character);
            -- read again after combat. Unreadable and nothing saved -> estimate from level + spec.
            local store = WhatTheDamageCharDB.exceptions or {}
            WhatTheDamageCharDB.exceptions = store
            local saved = store[def.id]
            local definite
            if InCombatLockdown() and saved then
                rank, via = saved.rank, "saved (" .. tostring(saved.via) .. ")"
            else
                rank, via, definite = detect(def)
                if definite then
                    store[def.id] = { rank = rank, via = via, t = time() }
                elseif saved then
                    rank, via = saved.rank, "saved (" .. tostring(saved.via) .. ")"
                end
            end
        end
        if rank ~= active[def.id] then
            active[def.id] = rank
            ns.Log:Info("exception", def.name or def.id, rank and ("active rank " .. rank) or "inactive",
                "via " .. tostring(via or mode), "(" .. tostring(why) .. ")")
        end
    end
end

function Exceptions:IsActive(id) return active[id] end

--- List for /wtd exceptions: { id, name, rank } for every defined exception.
function Exceptions:List()
    local out = {}
    for _, def in ipairs(defs) do out[#out + 1] = { id = def.id, name = def.name, rank = active[def.id], class = def.class } end
    return out
end

-- Stats are often secret in combat: remember the last readable value (per spec token, gear differs).
local statCache = {}
function Exceptions:Stat(name, read)
    local v = ns.Secret.Num(read())
    local k = name .. "@" .. tostring(ns.Spec:Token())
    if v then statCache[k] = v end
    return statCache[k]
end

for _, ev in ipairs({ "PLAYER_ENTERING_WORLD", "ID_SPEC_CHANGED", "SPELLS_CHANGED", "PLAYER_TALENT_UPDATE",
    "ID_SPELL_FIRST_SEEN", "ID_CONFIG_CHANGED", "PLAYER_REGEN_ENABLED" }) do
    ns:On(ev, function()
        -- a settings change applies at once; event bursts (login, combat end) run once, a frame later
        if ev == "ID_CONFIG_CHANGED" then Exceptions:Refresh(ev) return end
        ns.Util.Later("exceptions", function() Exceptions:Refresh(ev) end)
    end)
end

ns.Estimator:Register({
    name = "exceptions",
    Collect = function(_, unit, ctx, out)
        if not ns.db.devMode then return end -- unfinished (design/todo.md "Exceptions"): developer installs only
        for _, def in ipairs(defs) do
            local rank = active[def.id]
            if rank then def.Collect(def, unit, ctx, out, rank) end
        end
    end,
})
