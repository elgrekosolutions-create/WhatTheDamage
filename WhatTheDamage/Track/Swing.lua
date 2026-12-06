-- Swing: OUR auto-attack timers (melee swing, Auto Shot / wand Shoot), from concrete events + weapon speed.
-- No combat log, so:
--   ranged: every shot is its own UNIT_SPELLCAST_SUCCEEDED (exact); next = last shot + ranged weapon speed
--           (UnitRangedDamage, cached while readable). Only while auto-repeat is on (START/STOP_AUTOREPEAT_SPELL).
--   melee:  auto-attack on/off = PLAYER_ENTER/LEAVE_COMBAT. A swing is seen as an on-next-swing ability's
--           SUCCEEDED (Raptor Strike, Heroic Strike: fires AT the swing, exact) or a UNIT_COMBAT on the target
--           close to the expected time (anyone's hit can fire it, so only near the timer; the first swing
--           right after auto-attack starts). Next = last swing + main-hand speed (UnitAttackSpeed, cached).
-- Melee overdue / opening swing unseen (walking up): shown as due now until the next target hit resyncs it.
local _, ns = ...

local Swing = {}
ns.Swing = Swing

local MELEE_SYNC = 0.35   -- s: a target UNIT_COMBAT this close to the expected swing is our swing
local OVERDUE = 0.4       -- s past due without seeing it: stop showing until the next one is seen

-- on-next-swing abilities by name (ranks share the name; IDs differ per rank)
Swing.NEXT_SWING_NAMES = { ["Raptor Strike"] = true, ["Heroic Strike"] = true, ["Cleave"] = true, ["Maul"] = true }

local melee = { on = false, last = nil, onT = nil }
local ranged = { on = false, last = nil, id = nil }
local speedCache = {}

local function now() return GetTime() end

--- Main-hand swing speed (s), cached per form while readable (cat/bear swing at their own speed).
function Swing:MeleeSpeed()
    local key = "melee:" .. ns.Mitigation:Form()
    local saved = WhatTheDamageCharDB and WhatTheDamageCharDB.swingSpeed
    if WhatTheDamageCharDB and not saved then saved = {}; WhatTheDamageCharDB.swingSpeed = saved end
    if UnitAttackSpeed then
        local s = ns.Secret.Num((UnitAttackSpeed("player")))
        if s and s > 0 then speedCache[key] = s; if saved then saved[key] = s end end
    end
    if not speedCache[key] and saved then speedCache[key] = saved[key] end
    return speedCache[key]
end

--- Our pet's attack speed (s), cached while readable.
function Swing:PetSpeed()
    if UnitAttackSpeed and UnitExists("pet") then
        local s = ns.Secret.Num((UnitAttackSpeed("pet")))
        if s and s > 0 then speedCache.pet = s end
    end
    return speedCache.pet or (UnitExists("pet") and 2.0 or nil)
end

--- Ranged weapon speed (s), cached while readable.
function Swing:RangedSpeed()
    if UnitRangedDamage then
        local s = ns.Secret.Num((UnitRangedDamage("player")))
        if s and s > 0 then speedCache.ranged = s end
    end
    return speedCache.ranged
end

local function spellName(id)
    local info = id and C_Spell and C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(id)
    return info and ns.Secret.Str(info.name)
end

--- A melee-range spell of ours to range-check auto-attack with (an on-next-swing one we know).
function Swing:MeleeRangeSpell()
    if not (C_Spell and C_Spell.GetSpellInfo) then return nil end
    for name in pairs(self.NEXT_SWING_NAMES) do
        local info = C_Spell.GetSpellInfo(name)
        local id = info and ns.Secret.Num(info.spellID)
        if id then return id end
    end
end

function Swing:IsNextSwing(id)
    local n = spellName(id)
    return n ~= nil and self.NEXT_SWING_NAMES[n] == true
end

--- The on-next-swing ability queued right now (spellID, name) or nil.
function Swing:Queued()
    if not (C_Spell and C_Spell.GetSpellInfo) then return nil end
    local isCurrent = C_Spell.IsCurrentSpell
    if not isCurrent then return nil end
    for name in pairs(self.NEXT_SWING_NAMES) do
        local info = C_Spell.GetSpellInfo(name)
        local id = info and ns.Secret.Num(info.spellID)
        if id and ns.Secret.Bool(isCurrent(id)) == true then return id, name end
    end
end

-- Paladin seals: extra damage on every melee hit (autos and weapon strikes). Which seal is up = our own
-- "Seal of ..." cast (30 s), or a player buff scan out of combat (after /reload). Learned per seal name
-- from the meter (`myseal:<name>` = seal damage per melee hit); prior = a plain tooltip number (Fury).
local seal = { name = nil, id = nil, untilT = 0 }
local function setSeal(name, id, untilT) seal.name, seal.id, seal.untilT = name, id, untilT end

--- Active seal (name, spellID) or nil.
function Swing:Seal()
    if seal.name and seal.untilT > now() then return seal.name, seal.id end
end

-- seals whose Holy damage lands on EVERY melee hit (Command only procs sometimes)
Swing.EVERY_HIT_SEALS = { ["Seal of Righteousness"] = true, ["Seal of Fury"] = true }

--- Seal damage added to one melee hit on `unit` (0 without a damaging seal), with our Judgement of the
--- Crusader's Holy bonus on every-hit seals. amount, conf
function Swing:SealPerHit(unit)
    local name, id = self:Seal()
    if not name then return 0, 0 end
    local bonus = self.EVERY_HIT_SEALS[name] and ns.Judgement:HolyBonus(unit or "target") or 0
    local mean, n = ns.Samples:Mean("myseal:" .. name, ns.db.sampleWindow)
    if mean and n > 0 then return mean + bonus, n / (n + 1) end
    local text = id and C_Spell.GetSpellDescription and ns.Secret.Str(C_Spell.GetSpellDescription(id))
    local flat = text and tonumber(text:match("melee attacks? to deal an additional (%d+)"))
    return flat and flat + bonus or 0, 0
end

local function scanSeal()
    if InCombatLockdown() or not (C_UnitAuras and C_UnitAuras.GetAuraDataByIndex) then return end
    for i = 1, 40 do
        local ok, a = pcall(C_UnitAuras.GetAuraDataByIndex, "player", i, "HELPFUL")
        if not ok or not a then break end
        local name = ns.Secret.Str(a.name)
        if name and name:find("^Seal of") then
            local exp = ns.Secret.Num(a.expirationTime)
            setSeal(name, ns.Secret.Num(a.spellId), exp and exp > 0 and exp or now() + 30)
            return
        end
    end
    setSeal(nil, nil, 0)
end
ns:On("PLAYER_DEAD", function() setSeal(nil, nil, 0) end)

local fightSwings, levelSum, levelN, pvp = 0, 0, 0, false
ns:On("PLAYER_REGEN_DISABLED", function()
    if ns.Util.combatResumed then return end -- same fight continues
    fightSwings, levelSum, levelN, pvp = 0, 0, 0, false
end)
--- This fight's auto swings counted, the average mob level swung at, and whether a player was hit.
function Swing:FightSwings()
    return fightSwings, levelN > 0 and math.floor(levelSum / levelN + 0.5) or nil, pvp
end

local function sawSwing(t, auto)
    melee.last = t
    if auto and ns.Judgement then ns.Judgement:OnMeleeHit() end
    if auto and InCombatLockdown() then
        fightSwings = fightSwings + 1
        local kind = ns.Mitigation:VictimKind("target")
        if kind ~= "npc" and kind ~= "?" then pvp = true end
        local lvl = ns.Secret.Num(UnitLevel("target"))
        if lvl and lvl > 0 then levelSum, levelN = levelSum + lvl, levelN + 1 end
    end
    if ns.db.devMode then ns.Log:Debug("swing", "melee swing", string.format("%.2f", t)) end
end

ns:On("PLAYER_ENTER_COMBAT", function() melee.on, melee.onT = true, now() end)
ns:On("PLAYER_LEAVE_COMBAT", function() melee.on, melee.last = false, nil end)
ns:On("START_AUTOREPEAT_SPELL", function() ranged.on = true end)
ns:On("STOP_AUTOREPEAT_SPELL", function() ranged.on, ranged.last = false, nil end)
-- weapon speed / damage are secret in combat: read them whenever they may be readable
local function refresh()
    Swing:MeleeSpeed(); Swing:RangedSpeed(); Swing:PetSpeed()
    ns.Priors:OwnWeaponHit(false); ns.Priors:OwnWeaponHit(true)
    scanSeal()
end
ns:On("PLAYER_REGEN_ENABLED", refresh)
ns:On("ID_READY", refresh)
-- shifting resets the swing timer: the next target hit soon after is the new form's first swing
ns:On("UPDATE_SHAPESHIFT_FORM", function()
    if melee.on then melee.last, melee.onT = nil, now() end
    C_Timer.After(0.3, function() if not InCombatLockdown() then refresh() else Swing:MeleeSpeed() end end)
end)
ns:On("PLAYER_EQUIPMENT_CHANGED", function() if not InCombatLockdown() then refresh() end end)

ns:On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellID)
    if unit ~= "player" then return end
    local id = ns.Secret.Num(spellID)
    if not id then return end
    local sname = spellName(id)
    if sname and sname:find("^Seal of") then setSeal(sname, id, now() + 30) end
    if ns.Priors.RANGED_AUTO[id] then
        ranged.last, ranged.id, ranged.on = now(), id, true
    elseif Swing:IsNextSwing(id) then
        sawSwing(now())
    end
end)

--- UNIT_COMBAT on the target (action readable, may be from anyone): resync the melee timer.
function Swing:TargetCombat(action)
    if not melee.on or not action then return end
    local t = now()
    if not melee.last then
        -- opening swing (auto-attack started from afar: the first hit once we reach the mob)
        sawSwing(t, true)
        return
    end
    local sp = self:MeleeSpeed()
    if not sp then return end
    local due = melee.last + sp
    if t - melee.last < 0.5 * sp then return end -- just swung (2nd event of the same swing, someone else)
    if math.abs(t - due) <= MELEE_SYNC or t > due + OVERDUE then sawSwing(t, true) end
end

--- Next melee swing: due time, speed; nil while auto-attack is off or the timer is unknown/overdue.
--- Right after auto-attack starts (before the opening swing is seen): due now.
function Swing:NextMelee()
    if not melee.on then return nil end
    local sp = self:MeleeSpeed()
    if not sp then return nil end
    local t = now()
    -- opening swing not seen yet (walking up) or a swing went unseen: due now, until the next hit resyncs
    if not melee.last then return t, sp end
    local due = melee.last + sp
    if t > due + OVERDUE then return t, sp end
    return due, sp
end

--- Next ranged auto: due time, speed, spellID; nil while auto-repeat is off or the timer is overdue.
function Swing:NextRanged()
    if not ranged.on or not ranged.last then return nil end
    local sp = self:RangedSpeed()
    if not sp then return nil end
    local due = ranged.last + sp
    if now() > due + OVERDUE then return nil end
    return due, sp, ranged.id
end

-- tests
function Swing:_Reset()
    melee.on, melee.last, melee.onT = false, nil, nil
    ranged.on, ranged.last, ranged.id = false, nil, nil
    wipe(speedCache)
    setSeal(nil, nil, 0)
end
