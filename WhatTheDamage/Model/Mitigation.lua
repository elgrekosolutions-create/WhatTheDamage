-- Mitigation: multiplier on damage taken for a unit/school from tracked auras (+ armor later).
-- Samples are stored divided by this factor ("unmitigated"), predictions multiply it back.
local _, ns = ...

local Mitigation = {}
ns.Mitigation = Mitigation

local function applyList(list, school, factor)
    for _, a in ipairs(list) do
        local m = a.spellId and ns.Modifiers[a.spellId]
        if m and (not m.school or not school or bit.band(m.school, school) ~= 0) then
            local stacks = (m.perStack and a.applications and a.applications > 0) and a.applications or 1
            factor = factor * (1 + m.pct * stacks)
        end
    end
    return factor
end

function Mitigation:Factor(unit, school)
    local st = ns.Auras:Get(unit)
    local f = 1
    if st then
        f = applyList(st.helpful, school, f)
        f = applyList(st.harmful, school, f)
    end
    return math.max(0.05, f)
end

-- Armor: physical damage reduction against an attacker of a given level.
-- UNCONFIRMED for Forever: Classic-era formula (warcraft.wiki.gg / Classic sources). The meter learning
-- logs "armor check" lines so it can be validated in game; tune ARMOR_* here when it's confirmed.
local ARMOR_CAP = 0.75
function Mitigation:ArmorDR(armor, attackerLevel)
    if not armor or armor <= 0 then return 0 end
    attackerLevel = attackerLevel or 1
    local k
    if attackerLevel < 60 then
        k = 400 + 85 * attackerLevel
    else
        k = 467.5 * attackerLevel - 22167.5
    end
    return math.min(ARMOR_CAP, armor / (armor + k))
end

--- Current form / stance as its spell ID (0 = none): bear 5487, cat 768, travel 783 (log15).
--- The index from GetShapeshiftForm depends on which forms a character knows; the spell ID does not,
--- so samples and caches use the spell ID. Both are readable in combat.
function Mitigation:Form()
    local idx = ns.Secret.Num(GetShapeshiftForm and GetShapeshiftForm()) or 0
    if idx == 0 then return 0 end
    if not GetShapeshiftFormInfo then return idx end
    local ok, _, _, _, spellID = pcall(GetShapeshiftFormInfo, idx)
    return ok and ns.Secret.Num(spellID) or idx
end

--- Player's effective armor. Armor and avoidance are secret in combat (log13/14) but the form index
--- isn't, so values are cached per form while readable and looked up by the current form in combat
--- (bear form armor differs a lot from caster). Kept in WhatTheDamageCharDB.byForm across sessions.
local lastArmor
local function formCache()
    local char = WhatTheDamageCharDB
    if not char then return {} end
    char.byForm = char.byForm or {}
    return char.byForm
end
function Mitigation:PlayerArmor()
    local form = self:Form()
    local _, effective = UnitArmor("player")
    local v = ns.Secret.Num(effective)
    local cache = formCache()
    if v then
        lastArmor = v
        local c = cache[form] or {}
        cache[form] = c
        c.armor = v
        c.dodge = ns.Secret.Num(GetDodgeChance and GetDodgeChance()) or c.dodge
        c.parry = ns.Secret.Num(GetParryChance and GetParryChance()) or c.parry
        c.block = ns.Secret.Num(GetBlockChance and GetBlockChance()) or c.block
        c.resist = c.resist or {}
        if UnitResistance then
            for school, index in pairs(Mitigation.RESIST_INDEX) do
                local _, total = UnitResistance("player", index)
                c.resist[school] = ns.Secret.Num(total) or c.resist[school]
            end
        end
        return v
    end
    return (cache[form] and cache[form].armor) or lastArmor
end

--- Cached avoidance for the current form: { armor, dodge, parry, block } (percent) or nil.
function Mitigation:FormStats()
    return formCache()[self:Form()]
end

-- Magic resistance. UNCONFIRMED for Forever: Classic average mitigation = 0.75 * R / (5 * attacker level),
-- capped at 75%. Cached per form with armor (Fire/Nature/Frost/Shadow/Arcane), probed in game.
Mitigation.RESIST_INDEX = { Fire = 2, Nature = 3, Frost = 4, Shadow = 5, Arcane = 6 }
function Mitigation:ResistDR(resist, attackerLevel)
    if not resist or resist <= 0 then return 0 end
    return math.min(0.75, 0.75 * resist / (5 * math.max(1, attackerLevel or 1)))
end

--- Player's resistance to a magic school (cached for the current form; nil if never read).
function Mitigation:PlayerResist(school)
    self:PlayerArmor() -- refreshes the cache when readable
    local c = self:FormStats()
    return c and c.resist and c.resist[school]
end

--- What a sample learned at e.armor / e.resist against school e.school would be for the player now.
--- Physical -> armor (melee, and physical casts like hunter shots), one magic school -> resistance,
--- unknown / mixed -> unchanged.
function Mitigation:DefenseAdjust(e, attackerLevel)
    if not e or not ns.db.armorModel then return 1 end
    local school = e.school or (e.kind == "melee" and "Physical")
    local lvl = attackerLevel or e.level
    if school == "Physical" then return self:ArmorAdjust(e.armor, lvl) end
    if not (school and self.RESIST_INDEX[school] and e.resist) then return 1 end
    local now = self:PlayerResist(school)
    if not now then return 1 end
    return (1 - self:ResistDR(now, lvl)) / math.max(0.25, 1 - self:ResistDR(e.resist, lvl))
end

local function refresh() Mitigation:PlayerArmor() end
ns:On("PLAYER_REGEN_DISABLED", refresh)
ns:On("PLAYER_EQUIPMENT_CHANGED", refresh)
-- armor updates a moment after the shift
ns:On("UPDATE_SHAPESHIFT_FORM", function() C_Timer.After(0.3, refresh) end)

--- Multiplier to turn a melee hit learned at armor `learnedArmor` into one at the player's armor now.
--- Unknown learned armor (old samples, own data) -> 1: the sample already reflects the player's armor.
function Mitigation:ArmorAdjust(learnedArmor, attackerLevel)
    if not ns.db.armorModel or not learnedArmor then return 1 end
    local now = self:PlayerArmor()
    if not now then return 1 end
    local was = 1 - self:ArmorDR(learnedArmor, attackerLevel)
    return (1 - self:ArmorDR(now, attackerLevel)) / math.max(0.25, was)
end

-- Target armor for OUR physical hits on enemy players, in 5 groups: cloth, leather, mail, plate,
-- tank (bear-form druid = rage power, or plate class with a shield). Our "my:<id>" values are
-- learned mostly on mobs; prior = group armor vs a same-level mob's, through ArmorDR. All numbers
-- UNCONFIRMED for Forever (rough Classic level-60 gear, scaled by level). Learned per group
-- ("armor:grp:<group>" = observed per cast / usual per cast) from fights where every cast of that
-- spell hit players of one group. Bleeds/DoTs are not touched.
local GROUP_ARMOR_60 = { cloth = 1500, leather = 3000, mail = 4500, plate = 6500, tank = 9000 }
local CLASS_GROUP = {
    MAGE = "cloth", PRIEST = "cloth", WARLOCK = "cloth",
    ROGUE = "leather", DRUID = "leather",
    HUNTER = "mail", SHAMAN = "mail",
    WARRIOR = "plate", PALADIN = "plate", DEATHKNIGHT = "plate",
}
local MOB_ARMOR_PER_LEVEL = 60 -- ~3700 at 60-63
local SHIELD_SLOT = 17
local shieldByGUID = {} -- remembered while readable (off-hand items of other players)

local function hasShield(unit, guid)
    local id = ns.Secret.Num(GetInventoryItemID and GetInventoryItemID(unit, SHIELD_SLOT))
    if id and C_Item and C_Item.GetItemInventoryTypeByID then
        local inv = ns.Secret.Num(C_Item.GetItemInventoryTypeByID(id))
        local shield = Enum and Enum.InventoryType and Enum.InventoryType.IndexShieldType or 14
        if inv then
            if guid then shieldByGUID[guid] = (inv == shield) end
            return inv == shield
        end
    end
    return guid and shieldByGUID[guid] or false
end

--- "npc", one of the 5 groups, or "?" (not an enemy player / unreadable).
function Mitigation:VictimKind(unit)
    local S = ns.Secret
    if not UnitExists(unit) then return "?" end
    local isPlayer = S.Bool(UnitIsPlayer(unit))
    if isPlayer == false then return "npc" end
    if isPlayer ~= true or S.Bool(UnitCanAttack("player", unit)) ~= true then return "?" end
    local _, class = UnitClass(unit)
    class = S.Str(class)
    local group = class and CLASS_GROUP[class]
    if not group then return "?" end
    if class == "DRUID" then
        -- bear form uses rage (power type 1); readable when the power type isn't secret
        if S.Num(UnitPowerType(unit)) == 1 then return "tank" end
    elseif group == "plate" and hasShield(unit, S.Str(UnitGUID(unit))) then
        return "tank"
    end
    return group
end

--- Class and level of an enemy player unit (nil for mobs / unreadable).
function Mitigation:VictimClass(unit)
    local S = ns.Secret
    if not UnitExists(unit) or S.Bool(UnitIsPlayer(unit)) ~= true or S.Bool(UnitCanAttack("player", unit)) ~= true then
        return nil
    end
    local _, class = UnitClass(unit)
    local level = S.Num(UnitLevel(unit))
    return S.Str(class), (level and level > 0) and level or nil
end

--- Share of our physical damage left after a mob of `level`'s armor (prior: MOB_ARMOR_PER_LEVEL x level,
--- Classic formula, UNCONFIRMED for Forever). Learned weapon % per level band replaces it (Priors:OwnWeaponHit).
function Mitigation:MobArmorFactor(level)
    if not level or level <= 0 then return 1 end
    local myLevel = ns.Secret.Num(UnitLevel("player")) or level
    return 1 - self:ArmorDR(MOB_ARMOR_PER_LEVEL * level, myLevel)
end

--- Prior multiplier for our physical damage on armor group `group` relative to a mob, both at `level`.
function Mitigation:GroupArmorPrior(group, level, myLevel)
    local a60 = GROUP_ARMOR_60[group]
    if not a60 then return 1 end
    level = math.max(1, level or 60)
    local pl = 1 - self:ArmorDR(a60 * level / 60, myLevel)
    local mob = 1 - self:ArmorDR(MOB_ARMOR_PER_LEVEL * level, myLevel)
    return pl / math.max(0.25, mob)
end

--- Multiplier for our own `spellID` landing on `unit` (1 unless it lands on an enemy player).
function Mitigation:OwnHitFactor(spellID, unit)
    if not ns.db.pvpArmor then return 1 end
    if ns.Priors:SchoolOf(spellID) ~= "Physical" then
        -- magic: learned per enemy class and level band (their talents, resistances)
        local class, level = self:VictimClass(unit)
        return class and ns.EnemyPower:TakenMod(class, level) or 1
    end
    local kind = self:VictimKind(unit)
    if kind == "npc" or kind == "?" then return 1 end
    local myLevel = ns.Secret.Num(UnitLevel("player")) or 60
    local level = ns.Secret.Num(UnitLevel(unit))
    if not level or level <= 0 then level = myLevel end
    -- stored in percent (samples are whole numbers)
    return (ns.Samples:Expected("armor:grp:" .. kind, 100 * self:GroupArmorPrior(kind, level, myLevel))) / 100
end
