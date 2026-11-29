-- Priors: fallback damage estimates used before enough samples exist.
-- PLACEHOLDER NUMBERS. Tune them from exported samples (see design/02-architecture.md).
local _, ns = ...

local Priors = {}
ns.Priors = Priors

local classificationMult = {
    normal = 1.0, trivial = 0.5, minus = 0.5,
    rare = 1.3, elite = 1.6, rareelite = 1.8, worldboss = 3.0,
}

local kindMult = {
    melee = 1.0,
    spell = 1.4,
    dot = 0.35,   -- per tick
}

Priors.DEFAULT_TICK_INTERVAL = 3

--- Specific spell overrides: [spellID] = { amount = n, tick = seconds }
Priors.spells = {}

function Priors:Estimate(kind, level, classification, spellID)
    local override = spellID and self.spells[spellID]
    if override and override.amount then return override.amount end
    level = level and level > 0 and level or UnitLevel("player") or 1
    -- calibrated on Stockade (lvl 23 elites hit for ~65-75): ~2.5 per level for melee
    local base = math.max(5, level * 2.5)
    return base * (classificationMult[classification or "normal"] or 1) * (kindMult[kind] or 1)
end

-- Own spells: parse the tooltip text into a direct part and a DoT part, e.g.
--   Starfire:     "Causes 89 to 105 Arcane damage to the target."             -> direct 97
--   Insect Swarm: "... causing 108 Nature damage over 12 sec."                  -> dot 108 / 12s
--   Moonfire:     "Burns the enemy for 25 to 31 Arcane damage and then an additional
--                  52 Arcane damage over 12 sec."                               -> direct 28, dot 52 / 12s
-- Cached per spellID; cleared when spells/gear change (tooltip numbers scale).
local descCache = {}

local function parseDescription(spellID)
    if not spellID or not (C_Spell and C_Spell.GetSpellDescription) then return nil end
    local cached = descCache[spellID]
    if cached ~= nil then return cached or nil end
    local text = ns.Secret.Str(C_Spell.GetSpellDescription(spellID))
    local result = false
    if text and text ~= "" then
        text = text:gsub(",", "")
        local dotAmt, over = text:match("(%d+)%s+[%a ]-damage over (%d+%.?%d*) sec")
        local lo, hi = text:match("(%d+)%s+to%s+(%d+)")
        local direct = lo and (tonumber(lo) + tonumber(hi)) / 2 or nil
        if not direct and not dotAmt then direct = tonumber(text:match("(%d+)%s+%a*%s*damage")) end
        -- heals: "Heals the target for 32 over 12 sec." / "Heals ... for 93 to 107 and another 98 over 21 sec."
        local isHeal = text:find("[Hh]eal") ~= nil and not dotAmt
        local hotAmt, hotOver
        if isHeal then hotAmt, hotOver = text:match("(%d+)%s+[%a ]-over (%d+%.?%d*) sec") end
        -- shields: "Draws on the soul ... absorbing 48 damage. Lasts 30 sec."
        local shieldAmt = text:match("[Aa]bsorb%a*%s+(%d+)%s+[%a ]-damage")
        local shieldOver = shieldAmt and text:match("[Ll]asts (%d+%.?%d*) sec")
        if direct or dotAmt or hotAmt or shieldAmt then
            result = { direct = direct, dot = tonumber(dotAmt), over = tonumber(over),
                heal = isHeal, hot = tonumber(hotAmt), hotOver = tonumber(hotOver),
                shield = tonumber(shieldAmt), shieldOver = tonumber(shieldOver) }
        end
    end
    descCache[spellID] = result
    return result or nil
end
Priors.ParseDescription = parseDescription -- exposed for tests

ns:On("SPELLS_CHANGED", function() wipe(descCache) end)
ns:On("PLAYER_EQUIPMENT_CHANGED", function() wipe(descCache) end)

--- { direct, dot, over } from our spell's tooltip, or nil.
function Priors:OwnSpellParts(spellID)
    return parseDescription(spellID)
end

--- Fraction of a cast's total damage that is the direct hit (rest is the DoT). 1 if unknown.
function Priors:DirectShare(spellID)
    local d = parseDescription(spellID)
    if not d then return 1 end
    local direct, dot = d.direct or 0, d.dot or 0
    if direct + dot <= 0 then return 1 end
    return direct / (direct + dot)
end

--- Total damage of one cast of our spell (direct + dot) from the tooltip.
function Priors:ForOwnSpell(spellID)
    local d = parseDescription(spellID)
    if not d then return nil end
    local total = (d.direct or 0) + (d.dot or 0)
    return total > 0 and total or nil
end

function Priors:ForOwnDotTick(spellID, duration)
    local d = parseDescription(spellID)
    if not (d and d.dot) then return nil end
    local total = duration or d.over or 0
    if total <= 0 then return nil end
    return d.dot / math.max(1, math.floor(total / self:TickInterval(spellID)))
end

--- HoT part of our heal: total healing and duration from the tooltip, or nil.
function Priors:OwnHot(spellID)
    local d = parseDescription(spellID)
    if d and d.heal and d.hot and d.hotOver then return d.hot, d.hotOver end
end

--- Our absorb shield: amount and duration from the tooltip, or nil.
function Priors:OwnShield(spellID)
    local d = parseDescription(spellID)
    if d and d.shield and d.shieldOver then return d.shield, d.shieldOver end
end

--- Fraction of a heal cast's total healing that is the HoT part (rest is the direct heal).
function Priors:HotShare(spellID)
    local d = parseDescription(spellID)
    if not (d and d.heal and d.hot) then return 1 end
    return d.hot / ((d.direct or 0) + d.hot)
end

function Priors:TickInterval(spellID)
    local o = spellID and self.spells[spellID]
    return (o and o.tick) or self.DEFAULT_TICK_INTERVAL
end
