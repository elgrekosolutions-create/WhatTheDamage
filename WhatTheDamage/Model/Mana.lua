-- Mana: predicted mana gains (and the hovered spell's cost) for OUR mana bar (UI/Overlay "power:player").
--
-- Gains:
--   Regen effects that multiply our mana regeneration (tooltips, reference/forever/spells.tsv):
--     Evocation  "your mana regeneration is active and increased by 1500%" while channeling (8 s)
--     Innervate  "Increases the target's Mana regeneration by 400% ... Lasts 20 sec."
--   amount = what it ADDS: (our regen x (1 + %/100) - the regen we get anyway) x seconds left; regen = GetManaRegen
--   cached while readable and NOT while a boost runs (it reads boosted then: log 12-09, Innervate ~25x).
--   Evocation: our channel in progress (Casts). Innervate: our own cast on us (ID_CAST_LANDED), or seen on us by
--   an out-of-combat aura scan (another druid's; in combat auras are unreadable).
--   Hovered items / spells (UI/AbilityTooltip): mana potions and gems ("Restores 140 to 180 mana"), Life Tap
--   ("Converts 165 Health into 165 Mana"), Evocation / Innervate (their whole duration).
-- Cost: the hovered spell's mana cost (C_Spell.GetSpellPowerCost), drawn off the mana edge.
-- UNCONFIRMED in game: GetManaRegen / UnitPower readable in combat, the item and Life Tap tooltip wording.
local _, ns = ...

local Mana = {}
ns.Mana = Mana

local MANA = 0 -- Enum.PowerType.Mana
local regenCache = nil
local lastHover = nil -- last hover logged
local effects = {} -- name -> { untilT, mult } (Innervate)

local function desc(id)
    return ns.Priors:DescriptionText(id)
end

local castRegenCache
local boosted -- forward: the regen multiplier (Innervate, Evocation) on us now, 1 = none

--- Our mana regeneration per second while not casting, and while casting (last readable values).
--- While Innervate / Evocation runs, GetManaRegen may read the BOOSTED rate (retail includes buffs; Forever
--- UNCONFIRMED): then the rate read before the boost is kept (log 12-09: Innervate x5 on an already x5 rate = ~25x).
--- Never read before (rare): the live value. The live value during a boost is logged once to settle it.
local loggedBoost
function Mana:Regen()
    if GetManaRegen then
        local base, casting = GetManaRegen()
        base, casting = ns.Secret.Num(base), ns.Secret.Num(casting)
        local mult = boosted()
        if mult == 1 or not regenCache then
            if base and base > 0 then regenCache = base end
            if casting then castRegenCache = casting end
            loggedBoost = nil
        elseif base and not loggedBoost then
            loggedBoost = true
            ns.Log:Info("mana", string.format("regen during a x%.1f boost reads %.1f/s (before: %.1f/s) -> %s", mult, base,
                regenCache, math.abs(base - regenCache * mult) < math.abs(base - regenCache) and "buff included" or "not included"))
        end
    end
    if regenCache then return regenCache, castRegenCache or 0 end
    -- never readable yet (casting keeps it 0): Classic spirit regen, mana per 2 s tick = 13 + spirit / 4
    local spirit = UnitStat and ns.Secret.Num((UnitStat("player", 5)))
    return spirit and (13 + spirit / 4) / 2 or 0, 0
end

--- Mana per second a regen multiplier `mult` ADDS on top of what we'd regenerate anyway: base x mult minus the
--- normal rate (in combat: the while-casting rate, ~0 without talents; out of combat: the full base rate).
function Mana:ExtraRegen(mult)
    local base, casting = self:Regen()
    local normal = InCombatLockdown() and casting or base
    return math.max(0, base * mult - normal)
end

--- Regen multiplier effect of spell `id` from its tooltip: mult (1 + %/100), seconds | nil.
function Mana.RegenEffect(text)
    if not text or not text:find("[Mm]ana [Rr]egen") then return nil end
    text = text:gsub(",", "")
    -- only an INCREASE ("by N%"): Mage Armor's "allows 30% of your mana regeneration to continue while casting"
    -- is not one (log 12-08: read as +30% for 30 min, a permanent gain on the bar)
    local pct = tonumber(text:match("[Mm]ana [Rr]egen%a*[^%d%%]- by (%d+)%%") or text:match("increased by (%d+)%%"))
    if not pct then return nil end
    local secs = tonumber(text:match("Lasts (%d+%.?%d*) sec") or text:match("%((%d+%.?%d*) sec cast%)"))
    return 1 + pct / 100, secs
end

--- Mana one use of an item / spell gives from its text: "Restores 140 to 180 mana", "Converts 165 Health
--- into 165 Mana" (Life Tap). nil when none.
function Mana.ParseGain(text)
    if not text then return nil end
    text = text:gsub(",", "")
    local lo, hi = text:match("(%d+%.?%d*) to (%d+%.?%d*) [Mm]ana")
    if lo then return (tonumber(lo) + tonumber(hi)) / 2 end
    -- "Restores 1344.6 mana over 27 sec" (drinks), "Restores 2148 health and 4410 mana over 30 sec" (food+drink),
    -- "into 165 Mana" (Life Tap); never "mana regeneration"
    local n = tonumber(text:match("(%d+%.?%d*) [Mm]ana[^%a]") or text:match("(%d+%.?%d*) [Mm]ana$"))
    return n and math.floor(n) or nil
end

--- Mana cost of our spell `id` (0 when none / unreadable).
function Mana:Cost(id)
    local f = C_Spell and C_Spell.GetSpellPowerCost
    local costs = f and f(id)
    if type(costs) ~= "table" then return 0 end
    for _, c in ipairs(costs) do
        if ns.Secret.Num(c.type) == MANA then return ns.Secret.Num(c.cost) or 0 end
    end
    return 0
end

-- seconds of spell `id`: its description ("Lasts N sec", "over N sec"), else its full tooltip's
-- "N sec cast" / "Channeled" header (Evocation's description has no duration, log 12-08)
local function secsOf(id, text)
    local secs = text and tonumber(text:match("Lasts (%d+%.?%d*) sec") or text:match("over (%d+%.?%d*) sec"))
    if secs then return secs end
    -- cast time from the spell info (any client language)
    local info = C_Spell and C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(id)
    local ct = info and ns.Secret.Num(info.castTime)
    if ct and ct > 0 then return ct / 1000 end
    local get = C_TooltipInfo and C_TooltipInfo.GetSpellByID
    local data = get and get(id)
    for _, line in ipairs(type(data) == "table" and data.lines or {}) do
        for _, side in ipairs({ line.leftText, line.rightText }) do
            local t = ns.Secret.Str(side)
            local n = t and tonumber(t:match("(%d+%.?%d*) sec cast"))
            if n then return n end
        end
    end
    return nil
end

--- What hovering spell `id` would do to our mana: gain, cost.
-- the whole tooltip's text of spell `id` (C_TooltipInfo), for when the description says too little
local function tooltipText(id)
    local get = C_TooltipInfo and C_TooltipInfo.GetSpellByID
    local data = get and get(id)
    local parts = {}
    for _, line in ipairs(type(data) == "table" and data.lines or {}) do
        parts[#parts + 1] = ns.Secret.Str(line.leftText) or ""
        parts[#parts + 1] = ns.Secret.Str(line.rightText) or ""
    end
    return #parts > 0 and table.concat(parts, " ") or nil
end

function Mana:SpellPreview(id)
    local text = desc(id)
    local gain = Mana.ParseGain(text) or 0 -- description only: the full tooltip has the cost ("95 Mana")
    local mult, secs = Mana.RegenEffect(text)
    if not mult then
        local tip = tooltipText(id)
        mult, secs = Mana.RegenEffect(tip)
        secs = secs or (tip and tonumber(tip:match("(%d+%.?%d*) sec cast")))
    end
    secs = secs or (mult and secsOf(id, text))
    if mult and secs then gain = gain + self:ExtraRegen(mult) * secs end
    return gain, self:Cost(id)
end

------------------------------------------------------------------ active effects

-- our Evocation channel in progress: the regen it still gives
local function channelGain(out)
    for _, rec in ns.Casts:Pending() do
        if rec.unit == "player" and rec.channel and rec.spellID and ns.Casts:IsCasting(rec) then
            local mult = Mana.RegenEffect(desc(rec.spellID))
            local left = (rec.endT or 0) - GetTime()
            if mult and left > 0 then
                out[#out + 1] = { amount = Mana:ExtraRegen(mult) * left, gain = true, label = rec.name or "Channel" }
            end
        end
    end
end

ns:On("ID_CAST_LANDED", function(rec)
    if rec.unit ~= "player" or not rec.spellID or rec.channel then return end
    local mult, secs = Mana.RegenEffect(desc(rec.spellID))
    if not (mult and secs) then return end
    -- on us: self-cast, or no friendly target to receive it
    local onMe = rec.destTok == "player"
        or not (UnitExists("target") and ns.Secret.Bool(UnitCanAssist("player", "target")) == true)
    if onMe then
        local base, casting = Mana:Regen() -- read before the effect is stored: not divided by it yet
        effects[rec.name or rec.spellID] = { untilT = GetTime() + secs, mult = mult }
        ns.Log:Info("mana", "regen effect", tostring(rec.name), string.format("x%.1f for %ds: base %.1f/s, casting %.1f/s -> +%d mana",
            mult, secs, base, casting, math.floor(Mana:ExtraRegen(mult) * secs)))
    end
end)

-- drinking (mana over time from an item's spell, "Restores 1344.6 mana over 27 sec"): what is still to come;
-- ends early when its aura is gone (standing up; aura scan out of combat, drinking is out of combat)
ns:On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellID)
    spellID = ns.Secret.Num(spellID)
    if unit ~= "player" or not spellID then return end
    local text = desc(spellID)
    local secs = text and tonumber(text:match("over (%d+%.?%d*) sec"))
    local gain = secs and Mana.ParseGain(text)
    if gain and gain > 0 then
        local name = ns.Util.SpellName(spellID) or "Drink"
        effects[name] = { untilT = GetTime() + secs, total = gain, dur = secs, aura = name, startT = GetTime() }
    end
end)

-- out of combat: someone else's Innervate on us (aura reads work then)
local function scanAuras()
    if InCombatLockdown() or not (C_UnitAuras and C_UnitAuras.GetAuraDataByIndex) then return end
    local names = {}
    for i = 1, 40 do
        local ok, a = pcall(C_UnitAuras.GetAuraDataByIndex, "player", i, "HELPFUL")
        if not ok or not a then break end
        local id, exp = ns.Secret.Num(a.spellId), ns.Secret.Num(a.expirationTime)
        local an = ns.Secret.Str(a.name)
        if an then names[an] = true end
        local mult = id and Mana.RegenEffect(desc(id))
        if mult and exp and exp > GetTime() then
            effects[an or id] = { untilT = exp, mult = mult }
        end
    end
    for key, e in pairs(effects) do -- drink aura gone (stood up / interrupted)
        if e.aura and not names[e.aura] and GetTime() - e.startT > 0.5 then effects[key] = nil end
    end
end
ns:On("UNIT_AURA", function(unit) if unit == "player" then scanAuras() end end)
ns:On("PLAYER_DEAD", function() wipe(effects) end)

-- the regen multiplier running now (1 = none): Innervate (effects with mult) and/or our Evocation-like channel
boosted = function()
    local now, m = GetTime(), 1
    for _, e in pairs(effects) do if e.mult and e.untilT > now then m = m * e.mult end end
    for _, rec in ns.Casts:Pending() do
        if rec.unit == "player" and rec.channel and rec.spellID and ns.Casts:IsCasting(rec) then
            m = m * (Mana.RegenEffect(desc(rec.spellID)) or 1)
        end
    end
    return m
end

--- Predicted mana changes for the player: list of { amount, gain = true|nil, label, preview }.
function Mana:Predict()
    local out = {}
    if not (ns.db and ns.db.enabled and ns.db.manaPrediction) then return out end
    local now = GetTime()
    for name, e in pairs(effects) do
        local left = e.untilT - now
        if left <= 0 then
            effects[name] = nil
        else
            local amount = e.total and e.total * math.min(1, left / e.dur) or self:ExtraRegen(e.mult) * left
            out[#out + 1] = { amount = amount, gain = true, label = tostring(name) }
        end
    end
    channelGain(out)
    -- hovered spell / item (UI/AbilityTooltip)
    local Tip = ns.AbilityTooltip
    local h = Tip and Tip:HoverState()
    if h then
        local gain, cost, label = 0, 0, nil
        if h.item then
            gain, label = h.mana or 0, h.name
        elseif h.id then
            gain, cost = self:SpellPreview(h.id)
            label = ns.Util.SpellName(h.id)
        end
        local hkey = h.item or h.id
        if hkey ~= lastHover then
            lastHover = hkey
            ns.Log:Info("mana", "hover", tostring(label), "gain=" .. math.floor(gain), "cost=" .. math.floor(cost),
                "regen=" .. string.format("%.1f", self:Regen()),
                (h.id and gain <= 0) and ("desc=" .. tostring(desc(h.id)) .. " | tip=" .. tostring(tooltipText(h.id)))
                    or "")
        end
        if cost > 0 then out[#out + 1] = { amount = cost, label = label, preview = true } end
        if gain > 0 then out[#out + 1] = { amount = gain, gain = true, label = label, preview = true } end
    end
    for i = #out, 1, -1 do if out[i].amount <= 0 then table.remove(out, i) end end
    return out
end

--- Is the player's power mana right now (druid forms: no)?
function Mana:Uses()
    return ns.Secret.Num(UnitPowerType("player")) == MANA
end

-- tests
function Mana:_Reset() wipe(effects); regenCache, castRegenCache = nil, nil end
