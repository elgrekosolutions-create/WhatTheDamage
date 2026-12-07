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
local off = { last = nil } -- off-hand timer (dual wield: rogue, warrior, hunter, shaman; user 12-07)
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

--- Off-hand swing speed (s) when dual wielding, else nil. Cached per form while readable (false = no off-hand).
function Swing:OffSpeed()
    local key = "off:" .. ns.Mitigation:Form()
    local saved = WhatTheDamageCharDB and WhatTheDamageCharDB.swingSpeed
    if UnitAttackSpeed then
        local main, o = UnitAttackSpeed("player")
        if ns.Secret.Num(main) then -- readable: the off-hand answer counts (nil = no off-hand weapon)
            local s = ns.Secret.Num(o)
            speedCache[key] = (s and s > 0) and s or false
            if saved then saved[key] = speedCache[key] end
        end
    end
    if speedCache[key] == nil and saved then speedCache[key] = saved[key] end
    return speedCache[key] or nil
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

local function spellName(id) return ns.Util.SpellName(id) end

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

local fightSwings, fightOff, levelSum, levelN, pvp = 0, 0, 0, 0, false
ns:On("PLAYER_REGEN_DISABLED", function()
    if ns.Util.combatResumed then return end -- same fight continues
    fightSwings, fightOff, levelSum, levelN, pvp = 0, 0, 0, 0, false
end)
--- This fight's auto swings counted (both hands), the average mob level swung at, whether a player was hit,
--- and how many of the swings were off-hand ones.
function Swing:FightSwings()
    return fightSwings, levelN > 0 and math.floor(levelSum / levelN + 0.5) or nil, pvp, fightOff
end

local function sawSwing(t, auto, hand)
    if hand == "off" then off.last = t else melee.last = t end
    if auto then ns:Fire("ID_MELEE_HIT") end -- class modules listen (Paladin: Crusader judgement)
    if auto and InCombatLockdown() then
        fightSwings = fightSwings + 1
        if hand == "off" then fightOff = fightOff + 1 end
        local kind = ns.Mitigation:VictimKind("target")
        if kind ~= "npc" and kind ~= "?" then pvp = true end
        local lvl = ns.Secret.Num(UnitLevel("target"))
        if lvl and lvl > 0 then levelSum, levelN = levelSum + lvl, levelN + 1 end
    end
    if ns.db.devMode then ns.Log:Debug("swing", hand == "off" and "off-hand swing" or "melee swing", string.format("%.2f", t)) end
end

ns:On("PLAYER_ENTER_COMBAT", function() melee.on, melee.onT = true, now() end)
ns:On("PLAYER_LEAVE_COMBAT", function() melee.on, melee.last, off.last = false, nil, nil end)
ns:On("START_AUTOREPEAT_SPELL", function() ranged.on = true end)
ns:On("STOP_AUTOREPEAT_SPELL", function() ranged.on, ranged.last = false, nil end)
-- weapon speed / damage are secret in combat: read them whenever they may be readable
local function refresh()
    Swing:MeleeSpeed(); Swing:OffSpeed(); Swing:RangedSpeed(); Swing:PetSpeed(); ns.Priors:OffHandHit(nil)
    ns.Priors:OwnWeaponHit(false); ns.Priors:OwnWeaponHit(true)
    ns:Fire("ID_STATE_READABLE") -- class modules re-read their state (Paladin: active seal)
end
ns:On("PLAYER_REGEN_ENABLED", function() ns.Util.Later("swing", refresh) end)
ns:On("ID_READY", refresh)
-- shifting resets the swing timer: the next target hit soon after is the new form's first swing
ns:On("UPDATE_SHAPESHIFT_FORM", function()
    if melee.on then melee.last, melee.onT, off.last = nil, now(), nil end
    C_Timer.After(0.3, function() if not InCombatLockdown() then refresh() else Swing:MeleeSpeed() end end)
end)
ns:On("PLAYER_EQUIPMENT_CHANGED", function() if not InCombatLockdown() then refresh() end end)

ns:On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellID)
    if unit ~= "player" then return end
    local id = ns.Secret.Num(spellID)
    if not id then return end
    if ns.Priors.RANGED_AUTO[id] then
        ranged.last, ranged.id, ranged.on = now(), id, true
    elseif Swing:IsNextSwing(id) then
        sawSwing(now())
    end
end)

--- UNIT_COMBAT on the target (action readable, may be from anyone): resync the melee timers. Dual wield:
--- the hit goes to the hand whose expected swing it is closest to.
local function deviation(last, sp, t)
    if not (last and sp) then return nil end
    if t - last < 0.5 * sp then return nil end -- this hand just swung (2nd event of that swing / someone else)
    return math.abs(t - (last + sp)), t > last + sp + OVERDUE
end
function Swing:TargetCombat(action)
    if not melee.on or not action then return end
    local t = now()
    local osp = self:OffSpeed()
    if not melee.last then
        -- opening swing (auto-attack started from afar: the first hit once we reach the mob)
        sawSwing(t, true, "main")
        return
    end
    local sp = self:MeleeSpeed()
    if not sp then return end
    if osp and not off.last then
        -- the off-hand's first swing: the first hit that isn't the main hand's
        local dm = deviation(melee.last, sp, t)
        if not dm or dm > MELEE_SYNC then sawSwing(t, true, "off") end
        return
    end
    local dm, overM = deviation(melee.last, sp, t)
    local dof, overO = deviation(off.last, osp, t)
    local best, bestDev
    if dm and dm <= MELEE_SYNC then best, bestDev = "main", dm end
    if dof and dof <= MELEE_SYNC and (not bestDev or dof < bestDev) then best = "off" end
    if not best then best = overM and "main" or overO and "off" or nil end
    if best then sawSwing(t, true, best) end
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

--- Next off-hand swing (dual wield): due time, speed; nil without an off-hand weapon or auto-attack off.
function Swing:NextOff()
    if not melee.on then return nil end
    local sp = self:OffSpeed()
    if not sp then return nil end
    local t = now()
    if not off.last then return t, sp end
    local due = off.last + sp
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
    off.last = nil
    ranged.on, ranged.last, ranged.id = false, nil, nil
    wipe(speedCache)
end
