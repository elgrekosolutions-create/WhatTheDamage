-- Provider: OUR next auto-attack on the target (Track/Swing.lua timers).
--   ranged: the next Auto Shot / wand Shoot until it fires; then the shot in flight is a cast record
--           (Providers/Casts) and this one shows the shot after it once that has landed.
--   melee:  the next swing = weapon hit, or the queued on-next-swing ability (Raptor Strike = bonus + weapon).
local _, ns = ...

local fake = { unit = "player", friendly = true }

local function inRange(id)
    if not (id and C_Spell and C_Spell.IsSpellInRange) then return nil end
    return ns.Secret.Bool(C_Spell.IsSpellInRange(id, "target"))
end

local function segment(out, amount, conf, label, id)
    if not amount or amount <= 0 then return end
    fake.spellID = id
    local r, g, b, a, icon = ns.Colors:ForCast(fake)
    local seg = ns.Estimator:Segment(out, amount, conf, "outgoing", label, r, g, b, a, icon)
    if seg then seg.col = "autos" end
    return seg
end

ns.Estimator:Register({
    name = "autos",
    Collect = function(_, unit, _, out)
        if unit ~= "target" then return end
        if not UnitExists("target") or ns.Secret.Bool(UnitCanAttack("player", "target")) == false then return end
        local S = ns.Swing
        -- ranged: not while the previous shot is still in the air (its own segment shows it)
        local due, _, id = S:NextRanged()
        if ns.Show("player", "autos") and due and inRange(id) ~= false and not ns.Casts:OwnInFlight(id) then
            local amount, conf = ns.OwnSpellEstimate(id, "target")
            local info = C_Spell.GetSpellInfo(id)
            segment(out, amount, conf, info and ns.Secret.Str(info.name) or "Auto Shot", id)
        end
        -- our pet's next hit (no swing timer for it: shown while it fights)
        if ns.Show("pet", "autos") and UnitExists("pet") and ns.Secret.Bool(UnitAffectingCombat("pet")) == true then
            local hit, n = ns.Samples:Mean("mypet:melee", ns.db.sampleWindow)
            -- class effects on the pet's hits (Hunter: Bestial Wrath +50%)
            hit = hit and hit * ns.Classes:PetBonus()
            if hit and n > 0 then segment(out, hit * ns.Mitigation:OwnHitFactor(6603, "target"), n / (n + 1), "Pet attack", 6603) end
        end
        if not ns.Show("player", "autos") then return end
        due = S:NextMelee()
        if due then
            local q, qname = S:Queued()
            if q then
                if inRange(q) ~= false then
                    local amount, conf = ns.OwnSpellEstimate(q, "target")
                    segment(out, amount, conf, qname, q)
                end
            elseif inRange(S:MeleeRangeSpell()) ~= false then
                local lvl = ns.Mitigation:VictimKind("target") == "npc" and ns.Secret.Num(UnitLevel("target")) or nil
                local hit, conf = ns.Priors:OwnWeaponHit(false, lvl)
                if hit then
                    hit = hit * ns.Mitigation:OwnHitFactor(6603, "target") + ns.Classes:MeleeBonus("target")
                    segment(out, hit, math.max(conf or 0, 0.3), "Auto Attack", 6603)
                end
            end
        end
        -- dual wield: the off-hand swings on its own timer (user 12-07: rogues, warriors, hunters, shamans)
        if S:NextOff() and inRange(S:MeleeRangeSpell()) ~= false then
            local lvl = ns.Mitigation:VictimKind("target") == "npc" and ns.Secret.Num(UnitLevel("target")) or nil
            local hit, conf = ns.Priors:OffHandHit(lvl)
            if hit then
                hit = hit * ns.Mitigation:OwnHitFactor(6603, "target") + ns.Classes:MeleeBonus("target")
                segment(out, hit, math.max(conf or 0, 0.3), "Off-hand", 6603)
            end
        end
    end,
})
