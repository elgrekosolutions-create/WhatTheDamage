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
-- Consecration ticks every second (user, 12-03: the 3 s default made the bar drop in 2 big steps)
for _, id in ipairs({ 26573, 20116, 20922, 20923, 20924 }) do Priors.spells[id] = { tick = 1 } end

--- Melee per hit BEFORE the player's armor, from the curve fitted on shared data (Seed.meleeCurve):
--- [classification] = { perLevel = x, n = samples }. nil when not enough data for that classification.
function Priors:FittedMelee(level, classification)
    local curve = ns.Seed and ns.Seed.meleeCurve
    local c = curve and (curve[classification or "normal"])
    if not c or (c.n or 0) < 5 then return nil end
    return math.max(1, level * c.perLevel)
end

function Priors:Estimate(kind, level, classification, spellID)
    local override = spellID and self.spells[spellID]
    if override and override.amount then return override.amount end
    level = level and level > 0 and level or UnitLevel("player") or 1
    if kind == "melee" then
        local fitted = self:FittedMelee(level, classification)
        if fitted then
            local armor = ns.Mitigation and ns.db and ns.db.armorModel and ns.Mitigation:PlayerArmor()
            return fitted * (1 - (armor and ns.Mitigation:ArmorDR(armor, level) or 0))
        end
    end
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

local SCHOOLS = { Physical = true, Fire = true, Nature = true, Frost = true, Shadow = true, Arcane = true, Holy = true }
--- Damage school from tooltip text. "89 to 105 Arcane damage" -> Arcane. Weapon-based abilities name no school
--- ("increases ranged damage by 70", "weapon damage plus 45", "Multi-Shot ... additional 40 damage") and are
--- physical: hunter shots, Mortal Strike, Sinister Strike. Arcane Shot / Serpent Sting name their school.
function Priors.ParseSchool(text)
    if not text then return nil end
    local school = text:match("%d+%s+(%a+)%s+damage")
    if school and SCHOOLS[school] then return school end
    if text:find("[Rr]anged damage") or text:find("[Ww]eapon damage") or text:find("[Mm]elee damage")
        or text:find("[Aa]ttack [Pp]ower") or text:find("[Nn]ormal damage") or text:find("%d+%s+damage") then
        return "Physical"
    end
end

--- English tooltip text -> the parsed parts (nil if nothing found). Pure: tools/locale/build.lua runs it on
--- every English template to learn which number means what, for the other client languages (Data/SpellText).
function Priors.ParseText(text)
    local result
    if text and text ~= "" then
        text = text:gsub(",", "")
        -- seals: the per-hit effect only. "Unleashing this Seal's energy inflicts 32 to 34 ..." is the
        -- Judgement (Track/Judgement reads it), not the seal's hit: Seal of Fury 6 was read as 33.
        text = text:match("^(.-)%s*Unleashing this Seal's energy") or text
        local dotAmt, over = text:match("(%d+)%s+[%a ]-damage over (%d+%.?%d*) sec")
        -- "Heals the target of 370 damage over 15 sec." (Renew): a HoT worded like a DoT
        -- "Heals 144 damage over 6 sec." (bandages, First Aid; log 12-07: read as a DoT, no heal drawn)
        local healOf = text:find("[Hh]eals? [%a ]-of %d+ damage") ~= nil or text:find("[Hh]eals? %d+ damage") ~= nil
        if healOf then dotAmt, over = nil, nil end
        -- Consecration: "16 Holy damage over 8 sec ... The first 4 enemies ... take an additional 32 damage over
        -- 8 sec" = 48 per target (read as 16 before 12-03, so real hits were rejected as 5-12x the tooltip)
        if dotAmt then
            local extra, over2 = text:match("[Tt]he first %d+ enemies[%a ]- additional (%d+)%s+[%a ]-damage over (%d+%.?%d*) sec")
            if extra and tonumber(over2) == tonumber(over) then dotAmt = tostring(tonumber(dotAmt) + tonumber(extra)) end
        end
        local lo, hi = text:match("(%d+)%s+to%s+(%d+)")
        local direct = lo and (tonumber(lo) + tonumber(hi)) / 2 or nil
        if not direct then
            -- single-number direct part: "Burns the enemy for 25 Fire damage and then an additional
            -- 40 Fire damage over 15 sec." (Immolate). With a DoT, the first number must not be the DoT's.
            local first = tonumber(text:match("(%d+)%s+%a*%s*damage"))
            if first and (not dotAmt or (first ~= tonumber(dotAmt) and not text:match("^[^%d]*" .. first .. "%s+[%a ]-damage over"))) then
                direct = first
            end
        end
        -- heals: "Heals the target for 32 over 12 sec." / "Heals ... for 93 to 107 and another 98 over 21 sec."
        local isHeal = text:find("[Hh]eal") ~= nil and not dotAmt and not text:find("[Tt]ransfers %d+ health")
        local hotAmt, hotOver
        if isHeal then hotAmt, hotOver = text:match("(%d+)%s+[%a ]-over (%d+%.?%d*) sec") end
        -- "Heals 144 damage over 6 sec.": that number is the HoT, not also a direct heal
        if hotAmt and not lo and direct == tonumber(hotAmt) then direct = nil end
        -- shields: "Draws on the soul ... absorbing 48 damage. Lasts 30 sec."
        local shieldAmt = text:match("[Aa]bsorb%a*%s+(%d+)%s+[%a ]-damage")
        local shieldOver = shieldAmt and text:match("[Ll]asts (%d+%.?%d*) sec")
        -- drains: "Transfers 11 health every 1 second from the target to the caster." (Drain Life):
        -- each tick damages the target and heals us by the same amount
        local drainAmt = text:match("[Tt]ransfers (%d+) health every")
        if drainAmt and not direct then direct = tonumber(drainAmt) end
        local school = ns.Priors.ParseSchool(text) or (drainAmt and "Shadow" or nil)
        if direct or dotAmt or hotAmt or shieldAmt or school then
            -- weapon-based: the number is a bonus on top of a weapon hit ("increases ranged damage by 70")
            -- ("increased by your Attack Power" is NOT a weapon hit: Garrote, Rupture, Eviscerate, Rip; user 12-07)
            local weapon = text:find("[Rr]anged damage") or text:find("[Ww]eapon damage") or text:find("[Mm]elee damage")
                or text:find("[Nn]ormal damage")
            if weapon and not direct then
                direct = tonumber(text:match("by (%d+)") or text:match("plus (%d+)") or text:match("additional (%d+)"))
            end
            -- repeated damage: "92 Arcane damage each second for 2.5 sec" (Arcane Missiles), "every 2 sec"
            local every = (text:find("each second") or text:find("every second") or text:find("per second")) and 1
                or tonumber(text:match("every (%d+%.?%d*) sec"))
            -- "causes 29% weapon damage plus an additional 15 to 20 as Holy damage" (Holy Strike)
            local wpct = weapon and tonumber(text:match("(%d+)%%%s+weapon damage"))
            local wsch = wpct and text:match("as (%u%a+) damage") or nil
            result = { school = wsch or school, weaponBased = weapon ~= nil, direct = direct,
                weaponMult = wpct and wpct / 100 or nil,
                -- Holy Strike's weapon share is Holy too (in game 12-03): no armor on any of it
                wschool = wsch,
                ranged = weapon ~= nil and text:find("[Rr]anged") ~= nil,
                every = every, dot = tonumber(dotAmt), over = tonumber(over), drain = drainAmt ~= nil,
                -- Bane/Curse of Agony: "dealt slowly at first, and builds up" (ticks grow, dungeon 12-08)
                ramp = text:find("slowly at first") ~= nil or text:find("builds up") ~= nil,
                heal = isHeal, hot = tonumber(hotAmt), hotOver = tonumber(hotOver),
                shield = tonumber(shieldAmt), shieldOver = tonumber(shieldOver),
                area = Priors.AreaText(text), reactive = Priors.ReactiveText(text),
                chanFor = tonumber(text:match("for (%d+%.?%d*) sec")), lasts = tonumber(text:match("[Ll]asts (%d+%.?%d*) sec")) }
        end
    end
    return result
end

local function parseDescriptionRaw(spellID)
    if not spellID or not (C_Spell and C_Spell.GetSpellDescription) then return nil end
    -- Tooltips move with buffs and mana (Arcane Blast stacks, "% of max mana" bonuses), so a parse
    -- is only reused for a second (log22: Arcane Wrath stayed at its first value all session).
    local text = ns.Secret.Str(C_Spell.GetSpellDescription(spellID))
    local result
    if text and text ~= "" then
        -- other client languages: the numbers in order, mapped by the generated table (no words read)
        if ns.SpellText and ns.SpellText:Active() then
            result = ns.SpellText:Parse(spellID, text)
            if not result then
                local en = ns.SpellText:English(spellID, text)
                result = en and Priors.ParseText(en:gsub(",", "")) or nil
            end
        else result = Priors.ParseText(text) end
    end
    -- our talents that lengthen this DoT/HoT (Nature's Splendor, Blood Splatter...): extended amount and length,
    -- base ones kept for EnemyPower:Base and the tick interval
    local bonus = result and Priors.DurationBonus and Priors.DurationBonus(spellID)
    if bonus and bonus > 0 then
        if result.dot and result.over and result.over > 0 then
            result.dot, result.over, result.baseDot, result.baseOver = Priors.Extend(spellID, result.dot, result.over, bonus)
        end
        if result.hot and result.hotOver and result.hotOver > 0 then
            result.hot, result.hotOver, result.baseHot, result.baseHotOver = Priors.Extend(spellID, result.hot, result.hotOver, bonus)
        end
    end
    if not text or text == "" then
        -- NPC spells often have no description until the client loads their data: ask for it and
        -- don't cache the miss, so the next lookup (next fight) retries (log17: Fireball school unknown)
        if C_Spell.RequestLoadSpellData then pcall(C_Spell.RequestLoadSpellData, spellID) end
        return nil, true
    end
    return result or nil
end
-- cached for a second (ns.Util.Memo); cleared when spells or gear change
local parseDescription, clearDesc = ns.Util.Memo(parseDescriptionRaw, 1)
Priors.ParseDescription = parseDescription -- exposed for tests

ns:On("SPELLS_CHANGED", function() clearDesc() end)
ns:On("PLAYER_EQUIPMENT_CHANGED", function() clearDesc() end)

--- { direct, dot, over } from our spell's tooltip, or nil.
function Priors:OwnSpellParts(spellID)
    return parseDescription(spellID)
end

--- True when the tooltip number is a bonus on top of a weapon hit (hunter shots, Heroic Strike...).
-- Ranged auto-attacks: each shot is its own UNIT_SPELLCAST_SUCCEEDED, the tooltip has no number,
-- the hit is the ranged weapon's (wand / bow / gun / thrown). Shoot (wand) 5019, Auto Shot 75,
-- Shoot (bow/gun/crossbow) 3018, Throw 2764.
Priors.RANGED_AUTO = { [5019] = true, [75] = true, [3018] = true, [2764] = true }
-- wand Shoot: magic damage (the wand's school), no armor; learned apart from bows/guns/thrown (user 12-07)
Priors.WAND = { [5019] = true }
function Priors:IsWand(spellID) return self.WAND[spellID] == true end

--- Share of the weapon hit a weapon-based spell does (Holy Strike "29% weapon damage" = 0.29; else 1).
function Priors:WeaponMult(spellID)
    if self.RANGED_AUTO[spellID] then return 1 end
    local d = parseDescription(spellID)
    return d and d.weaponMult or 1
end

--- School of a weapon-based spell's weapon part: "Holy" for Holy Strike ("29% weapon damage plus ... as Holy
--- damage"), else "Physical".
function Priors:WeaponSchool(spellID)
    if self.WAND[spellID] then return "Magic" end
    if self.RANGED_AUTO[spellID] then return "Physical" end
    local d = parseDescription(spellID)
    local w = d and d.wschool
    return (w and w ~= "Physical") and w or "Physical"
end

function Priors:IsWeaponBased(spellID)
    if self.RANGED_AUTO[spellID] then return true end
    local d = parseDescription(spellID)
    return d and d.weaponBased or false
end

-- Spell school bitmask (Enum.Damageclass / SpellSchool) -> name, for data sources that give a mask.
local MASK = { [1] = "Physical", [2] = "Holy", [4] = "Fire", [8] = "Nature", [16] = "Frost", [32] = "Shadow", [64] = "Arcane" }
function Priors.SchoolFromMask(mask)
    return mask and MASK[mask] or (mask and mask > 0 and "mixed") or nil
end

--- Damage school of a spell from its tooltip ("Fire", "Physical", ...), or nil.
function Priors:SchoolOf(spellID)
    local d = parseDescription(spellID)
    return d and d.school
end

--- Raw tooltip text (diagnostics).
--- True for area spells (Flamestrike, Arcane Explosion, Blizzard...): the meter's total is the sum over
--- every enemy hit, so total / casts is not what one target takes.
function Priors:IsArea(spellID)
    if ns.SpellText and ns.SpellText:Active() then local d = parseDescription(spellID); return d and d.area or false end
    return Priors.AreaText(self:DescriptionText(spellID))
end
function Priors.AreaText(t)
    if not t then return false end
    t = t:lower()
    return (t:find("all enemies") or t:find("enemies within") or t:find("nearby enemies")
        or t:find("enemies in") or t:find("in a cone") or t:find("enemies in front")
        or t:find("enemies who enter") or t:find("target area") or t:find("in an area")) and true or false -- Consecration, Hurricane
end

--- True for spells that damage or heal in reaction to something, many times per cast (Thorns "damage to
--- attackers when hit", Lightning Shield, Fire Shield, Retribution Aura, Holy Shield, Earth Shield): the
--- meter's total / casts is dozens of procs, never one hit (Thorns learned 417 per cast on a 17 tooltip).
function Priors:IsReactive(spellID)
    if ns.SpellText and ns.SpellText:Active() then local d = parseDescription(spellID); return d and d.reactive or false end
    return Priors.ReactiveText(self:DescriptionText(spellID))
end
function Priors.ReactiveText(t)
    if not t then return false end
    t = t:lower()
    -- ("strikes a " with the space: Hammer of Wrath "a hammer that strikes an enemy" is a normal spell)
    for _, pat in ipairs({ "attacker", "when hit", "strikes a ", "strikes the caster", "hits the caster",
        "against the caster", "is struck", "when struck", "when blocked", "takes damage" }) do
        if t:find(pat, 1, true) then return true end
    end
    return false
end

--- Most one cast of our spell can plausibly do, as a multiple of its tooltip (which already holds our spell
--- power and the whole DoT/HoT): crits, buffs and debuffs stay well under it (log22: Arcane Wrath ~1.5x).
Priors.MAX_TOOLTIP_RATIO = 4

--- Tooltip total of one cast (direct + over time), or nil.
function Priors:TooltipTotal(spellID)
    local d = parseDescription(spellID)
    if not d then return nil end
    local t = (d.direct or 0) + (d.dot or 0) + (d.hot or 0) + (d.shield or 0)
    return t > 0 and t or nil
end

function Priors:DescriptionText(spellID)
    local text = spellID and C_Spell and C_Spell.GetSpellDescription and ns.Secret.Str(C_Spell.GetSpellDescription(spellID))
    -- other client languages: the English text with the live numbers (nil when it can't be rebuilt)
    if text and ns.SpellText and ns.SpellText:Active() then return ns.SpellText:English(spellID, text) end
    return text
end

--- Average tooltip damage of the spells a mob (by name) was seen casting; nil if none known.
--- Used when the cast's spell ID is secret. Data: WhatTheDamageDB.npcSpells[name][spellID] = amount.
function Priors:ForNpcByName(name)
    local known = name and ns.store and ns.store.npcSpells[name]
    if not known then return nil end
    local sum, n = 0, 0
    for _, amount in pairs(known) do sum = sum + amount; n = n + 1 end
    return n > 0 and sum / n or nil
end

--- Fraction of a cast's total damage that is the direct hit (rest is the DoT). 1 if unknown.
function Priors:DirectShare(spellID)
    local d = parseDescription(spellID)
    if not d then return 1 end
    local direct, dot = d.direct or 0, d.dot or 0
    if direct + dot <= 0 then return 1 end
    return direct / (direct + dot)
end

-- Channel time of each rank with no proc, in seconds (one missile per second). Classic values,
-- UNCONFIRMED for Forever: a proc (Arcane Missiles) halves the channel and fires twice as often,
-- so the cast still does every missile (log22: 2.5s casts dealt 5 x the tooltip's 92).
-- The longest channel seen per ID (WhatTheDamageDB.channelBase) wins over this table.
Priors.CHANNEL_BASE = {
    [5143] = 3, [5144] = 4, [5145] = 5, [8416] = 5, [8417] = 5, [10211] = 5, [10212] = 5, [25345] = 5,
}

--- Unhastened channel time of our spell `spellID`: table, longest seen, tooltip "for X sec" (max of them).
function Priors:ChannelBase(spellID)
    local d = parseDescription(spellID)
    local tip = d and (d.chanFor or (d.drain and d.lasts))
    local seen = ns.store and ns.store.channelBase and ns.store.channelBase[spellID]
    local base = math.max(self.CHANNEL_BASE[spellID] or 0, seen or 0, tip or 0, d and d.over or 0)
    return base > 0 and base or nil
end

--- Damage of one whole cast of our channel from its tooltip, or nil: per hit x hits of the unhastened
--- channel ("92 each second" x 5s), or the "X over Y sec" total.
function Priors:ChannelFull(spellID)
    local d = parseDescription(spellID)
    if not d then return nil end
    if d.dot then return d.dot end
    local base = self:ChannelBase(spellID)
    if d.every and d.direct and base then return d.direct * math.floor(base / d.every + 0.5) end
end

--- Hits in one whole cast of our channel (5 missiles for a 5s rank, procced or not), or nil.
function Priors:ChannelHits(spellID)
    local d = parseDescription(spellID)
    local base = self:ChannelBase(spellID)
    if not base then return nil end
    local every = (d and d.every) or (d and d.dot and self:TickInterval(spellID)) or 1
    return math.max(1, math.floor(base / every + 0.5))
end

--- Drain channel (Drain Life): its damage ticks heal the caster too.
function Priors:IsDrain(spellID)
    local d = parseDescription(spellID)
    return d ~= nil and d.drain == true
end

--- Damage per second of our channel from its tooltip, or nil.
function Priors:ChannelRate(spellID)
    local d = parseDescription(spellID)
    if not d then return nil end
    if d.every and d.direct then return d.direct / d.every end
    if d.dot and d.over and d.over > 0 then return d.dot / d.over end
end

--- Total damage of one cast of our spell (direct + dot) from the tooltip.
function Priors:ForOwnSpell(spellID)
    local d = parseDescription(spellID)
    if not d then return nil end
    if d.drain then return self:ChannelFull(spellID) end -- per tick in the text, per cast here
    local total = (d.direct or 0) + (d.dot or 0)
    return total > 0 and total or nil
end

-- our weapon's average hit (Aimed Shot = ranged hit + bonus). Out of combat readable; in combat it
-- may be secret -> the last readable value. { ranged = avg, melee = avg }
local weaponCache = {}
--- Level band of a mob for weapon learning: its armor grows with level (5-level bands).
function Priors.WeaponBand(level)
    return level and level > 0 and math.floor(level / 5) * 5 or nil
end

--- The character-sheet weapon hit (before target armor), cached while readable.
function Priors:SheetWeaponHit(ranged)
    self:OwnWeaponHit(ranged, nil, true)
    return weaponCache[ranged and "ranged" or ("melee:" .. ns.Mitigation:Form())]
end

--- Our weapon hit on a mob of `level`: sheet x the % of the sheet our real hits did (meter) on mobs of that
--- level band (their armor, glancing, misses), else on any mob. Unlearned: the sheet (no armor). hit, conf
function Priors:OwnWeaponHit(ranged, level, sheetOnly, magic, wand)
    local hit, conf = self:OwnWeaponHitPhys(ranged, level, sheetOnly, wand)
    -- a magic weapon share (Holy Strike) ignores the mob's armor: take the armor part back out
    -- (wands: learned and predicted without armor already)
    if magic and not wand and hit and not sheetOnly and level and ns.db.armorModel then
        local f = ns.Mitigation:MobArmorFactor(level)
        if f > 0 then hit = math.min(hit / f, (self:SheetWeaponHit(ranged) or hit / f)) end
    end
    return hit, conf
end

Priors.WEAPON_MOB_MIN = 2 -- fights on one mob name before its own weapon % replaces the level band's

function Priors:OwnWeaponHitPhys(ranged, level, sheetOnly, wand)
    local S, lo, hi = ns.Secret, nil, nil
    if ranged and UnitRangedDamage then
        local _, a, b = UnitRangedDamage("player")
        lo, hi = S.Num(a), S.Num(b)
    elseif not ranged and UnitDamage then
        local a, b = UnitDamage("player")
        lo, hi = S.Num(a), S.Num(b)
    end
    local key = ranged and "ranged" or "melee"
    -- the melee sheet changes with the form (cat/bear paws): cached per form, saved per character
    local ck = ranged and key or ("melee:" .. ns.Mitigation:Form())
    local saved = WhatTheDamageCharDB and WhatTheDamageCharDB.weaponSheet
    if WhatTheDamageCharDB and not saved then saved = {}; WhatTheDamageCharDB.weaponSheet = saved end
    if lo and hi and hi > 0 then
        weaponCache[ck] = (lo + hi) / 2
        if saved then saved[ck] = weaponCache[ck] end
    elseif not weaponCache[ck] and saved then weaponCache[ck] = saved[ck] end
    if sheetOnly then return weaponCache[ck] end
    local sheet = weaponCache[ck]
    if not sheet then return nil, 0 end
    -- wands: magic, no armor, their own data (a wand's ~100% made a rogue's thrown weapon skip armor)
    if wand then key = "wand" end
    local factor = (not wand and level) and ns.Mitigation:MobArmorFactor(level) or 1
    local band = self.WeaponBand(level)
    local mean, n
    -- this mob's own armor (learned per name once it has 2 fights): our target only
    if not wand and level and ns.Mitigation:VictimKind("target") == "npc" then
        local mob = ns.Secret.Str(UnitName("target"))
        local mm, mn = nil, 0
        if mob then mm, mn = ns.Samples:Mean("myweapmob:" .. key .. ":" .. mob, ns.db.sampleWindow) end
        if mm and mn >= self.WEAPON_MOB_MIN then mean, n = mm, mn end
    end
    if not mean and band then mean, n = ns.Samples:Mean("myweappct:" .. key .. ":" .. band, ns.db.sampleWindow) end
    if not mean and level then
        -- no data at this mob level: what real hits did RELATIVE to the armor curve at the levels they were
        -- learned at, x this level's armor (user 12-07: a hunter's hits on level 0-4 mobs, 107% of the sheet,
        -- were used as is on level 30 mobs and the rogue's thrown weapon skipped armor)
        local eff, en = ns.Samples:Mean("myweapeff:" .. key, ns.db.sampleWindow)
        if eff then mean, n = eff * factor, en end
    end
    if not mean and not level then mean, n = ns.Samples:Mean("myweappct:" .. key, ns.db.sampleWindow) end
    -- prior: the sheet after an estimated mob armor for this level (enemy players: OwnHitFactor on top,
    -- relative to a mob); learned real hits replace it
    local prior = 100 * factor
    if mean and n > 0 then
        local pct = (n * mean + prior) / (n + 1) -- one sample's weight of the prior
        return sheet * pct / 100, n / (n + 1)
    end
    return sheet * prior / 100, 0
end

--- Off-hand weapon hit on a mob of `level` (dual wield): the off-hand sheet (UnitDamage 3rd/4th, cached per
--- form, saved per character) x what the main hand learned against armor (same mobs, same armor).
local offCache = {}
function Priors:OffHandHit(level)
    local key = "off:" .. ns.Mitigation:Form()
    local saved = WhatTheDamageCharDB and WhatTheDamageCharDB.weaponSheet
    if UnitDamage then
        local _, _, lo, hi = UnitDamage("player")
        lo, hi = ns.Secret.Num(lo), ns.Secret.Num(hi)
        if lo and hi and hi > 0 then
            offCache[key] = (lo + hi) / 2
            if saved then saved[key] = offCache[key] end
        end
    end
    if not offCache[key] and saved then offCache[key] = saved[key] end
    local offSheet, mainSheet = offCache[key], self:SheetWeaponHit(false)
    if not (offSheet and mainSheet and mainSheet > 0) then return nil, 0 end
    -- only the main hand gains from attack power (user 12-07): the off-hand is the smaller hit
    offSheet = math.min(offSheet, mainSheet)
    local main, conf = self:OwnWeaponHit(false, level)
    if not main then return nil, 0 end
    return main * offSheet / mainSheet, conf
end
function Priors:SheetOffHand()
    self:OffHandHit(nil)
    local o, m = offCache["off:" .. ns.Mitigation:Form()], self:SheetWeaponHit(false)
    return (o and m) and math.min(o, m) or o
end

--- Weapon-based spell using the ranged weapon (Auto Shot, Aimed Shot) rather than the melee one?
function Priors:IsRangedWeapon(spellID)
    if self.RANGED_AUTO[spellID] then return true end
    local d = parseDescription(spellID)
    return d and d.ranged or false
end

--- OUR spell's expected hit from its tooltip: like ForOwnSpell, but weapon-based abilities ("increases
--- ranged damage by 40": Aimed Shot, Heroic Strike) add our own weapon hit to the bonus. nil = unknown.
function Priors:ForMySpell(spellID)
    if self.RANGED_AUTO[spellID] then return self:OwnWeaponHit(true, nil, nil, nil, self:IsWand(spellID)) end -- wand/ammo: weapon hit only
    local total = self:ForOwnSpell(spellID)
    local d = parseDescription(spellID)
    if d and d.weaponBased then
        local w = self:OwnWeaponHit(d.ranged)
        if w then total = (total or 0) + w * (d.weaponMult or 1) end
    end
    return total
end

--- Key that our learned "% of tooltip" is kept under. Weapon-based spells use their own key: older
--- ratios there were measured against the bonus alone (~10x too high against bonus + weapon).
function Priors:RatioKey(spellID)
    return (self:IsWeaponBased(spellID) and "myratiow:" or "myratio:") .. spellID
end

--- Tooltip parts of a DoT spell: { direct, dot, over, name } or nil.
function Priors:DotParts(spellID)
    local d = parseDescription(spellID)
    if not d then return nil end
    local info = C_Spell.GetSpellInfo(spellID)
    return { direct = d.direct, dot = d.dot, over = d.over, name = info and ns.Secret.Str(info.name) }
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

--- Direct heal of a spell ("Heals ... for 93 to 107"), from the tooltip, or nil. Mob heals: no spell power.
function Priors:DirectHeal(spellID)
    local d = parseDescription(spellID)
    if d and d.heal and d.direct and d.direct > 0 then return d.direct end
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

--- Seconds between ticks: override, else tooltip duration / SpellRanks tick count (Agony: 24 s / 12 = 2 s,
--- was the 3 s default), else the default. A talent-lengthened DoT keeps its tick rate (more ticks).
function Priors:TickInterval(spellID)
    local o = spellID and self.spells[spellID]
    if o and o.tick then return o.tick end
    local r = spellID and ns.SpellRanks and ns.SpellRanks.byId[spellID]
    if r and r[5] and r[5] > 0 then
        local d = parseDescription(spellID)
        local over = d and (d.baseOver or d.over)
        if over and over > 0 then return over / r[5] end
    end
    return self.DEFAULT_TICK_INTERVAL
end

-- Hook (Model/PlayerModel): seconds our talents add to our spell `spellID` (nil/0 = none).
Priors.DurationBonus = nil

--- A DoT/HoT of `amount` over `over` s that talents lengthen by `bonus` s (same ticks, more of them):
--- full amount, full length, base amount, base length. The tooltip may already show the talent: when the base
--- tick count (SpellRanks) only gives a whole 1-3 s tick with the bonus taken off, it does; else it is the base.
function Priors.Extend(spellID, amount, over, bonus)
    local r = spellID and ns.SpellRanks and ns.SpellRanks.byId[spellID]
    local ticks = r and r[5]
    local function clean(x) return x >= 0.95 and x <= 3.05 and math.abs(x * 2 - math.floor(x * 2 + 0.5)) < 0.05 end
    if ticks and ticks > 0 and over > bonus and not clean(over / ticks) and clean((over - bonus) / ticks) then
        return amount, over, amount * (over - bonus) / over, over - bonus
    end
    return amount * (over + bonus) / over, over + bonus, amount, over
end

-- THE tick shape of every DoT (one place: aura DoTs, our own DoTs, per-cast learning). Flat = 1 per tick.
-- Ramping ("dealt slowly at first, and builds up": Agony) = Classic shape, UNCONFIRMED on Forever:
-- first third of the ticks 0.5x the average, middle third 1x, last third 1.5x.
function Priors:IsRamping(spellID)
    local d = parseDescription(spellID)
    return d and d.ramp or false
end

--- Tick k of n of `spellID` as a multiple of its average tick.
function Priors:TickWeight(spellID, k, n)
    if not self:IsRamping(spellID) then return 1 end
    if k <= n / 3 then return 0.5 elseif k <= 2 * n / 3 then return 1 end
    return 1.5
end

--- Share (0..1) of the whole DoT still to come when the last `ticksLeft` of its `n` ticks are left.
function Priors:RemainingShare(spellID, ticksLeft, n)
    if n <= 0 or ticksLeft <= 0 then return 0 end
    if ticksLeft >= n then return 1 end
    if not self:IsRamping(spellID) then return ticksLeft / n end
    local left = 0
    for k = n - ticksLeft + 1, n do left = left + self:TickWeight(spellID, k, n) end
    return left / n
end
