-- Attribution: "a cast landed and HP changed -> that was the hit". Turns HP deltas into samples.
-- Works only while the unit's health is readable (see Track/Health.lua warnings in the log).
-- Known noise: simultaneous heals shrink the delta, several hits in one frame merge together.
local _, ns = ...

local pendingCasts = {}  -- landed casts aimed at (or maybe at) the player awaiting an HP drop

local function metaFor(rec, kind)
    return {
        name = rec.name, icon = rec.icon, kind = kind,
        srcName = rec.src and rec.src.name, level = rec.src and rec.src.level,
    }
end

ns:On("ID_CAST_LANDED", function(rec)
    if rec.friendly or rec.targetsPlayer == false then return end
    local key = ns.Samples:Key("spell", rec.spellID, rec.src)
    if not key then return end
    rec.key = key
    pendingCasts[#pendingCasts + 1] = rec
    -- if no HP loss follows within the window, count it as landed-without-damage
    C_Timer.After(ns.db.attributionWindow + 0.1, function()
        if not rec.consumed and rec.targetsPlayer == true then
            local hp = ns.Health:Get("player")
            if hp and hp.readable then
                ns.Samples:AddNoDamage(key)
                ns.Log:Debug("attrib", "no damage after", rec.name, key)
            end
        end
        for i = #pendingCasts, 1, -1 do
            if pendingCasts[i] == rec then table.remove(pendingCasts, i) end
        end
    end)
end)

local function pickCast(t)
    local window = ns.db.attributionWindow
    local best
    for _, rec in ipairs(pendingCasts) do
        if not rec.consumed and rec.landedT >= t - window and rec.landedT <= t + 0.05 then
            -- prefer casts known to target us, then the most recent
            if not best
                or (rec.targetsPlayer == true and best.targetsPlayer ~= true)
                or (rec.targetsPlayer == best.targetsPlayer and rec.landedT > best.landedT) then
                best = rec
            end
        end
    end
    return best
end

ns:On("ID_HEALTH_DELTA", function(unit, loss, cur, max, t)
    if unit ~= "player" then return end -- generalize later: per-unit pending lists
    local factor = ns.Mitigation:Factor(unit)

    local rec = pickCast(t)
    if rec then
        rec.consumed = true
        ns.Samples:Add(rec.key, loss, factor, metaFor(rec, "spell"))
        ns.Log:Info("hit", rec.name or "?", "spell=" .. tostring(rec.spellID), "src=" .. tostring(rec.src.name),
            "npc=" .. tostring(rec.src.npcID), "loss=" .. loss, "hp=" .. cur .. "/" .. tostring(max),
            "->me=" .. tostring(rec.targetsPlayer), "key=" .. rec.key)
        return
    end

    local dots = ns.Auras:Dots(unit)
    if #dots == 1 and dots[1].spellId then
        local d = dots[1]
        local key = ns.Samples:Key("dot", d.spellId)
        ns.Samples:Add(key, loss, factor, { name = d.name, icon = d.icon, kind = "dot" })
        ns.Log:Info("tick", d.name or "?", "spell=" .. d.spellId, "loss=" .. loss,
            "points=" .. ns.Secret.Describe(d.points and d.points[1]), "key=" .. key)
        return
    end

    -- melee / unknown: attribute to current target if it's an NPC attacking us
    local src = UnitExists("target") and ns.Units:Describe("target")
    local tgtIsMe = ns.Secret.Bool(UnitIsUnit("targettarget", "player"))
    if src and src.npcID and tgtIsMe and #dots == 0 then
        local key = ns.Samples:Key("melee", nil, src)
        ns.Samples:Add(key, loss, factor, { name = "Melee", kind = "melee", srcName = src.name, level = src.level })
        ns.Log:Info("melee?", src.name, "npc=" .. src.npcID, "loss=" .. loss, "key=" .. key)
        return
    end

    ns.Log:Debug("attrib", "unattributed loss", loss, "dots=" .. #dots)
end)
