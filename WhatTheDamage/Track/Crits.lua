-- Crits: which target crits were OURS. The UNIT_COMBAT flag "CRITICAL" on the target is readable in combat
-- (saved log 12-09: 272 WOUND CRITICAL lines in combat), the amount is secret. A crit is ours when:
--   * Track/Swing counted that same target hit as our auto swing (main or off hand) -> "melee", 6603
--   * else one of our own damaging casts was due to land then: cast end + measured flight (Timing:Flight), within
--     the measured result window (Timing "melee:result" / "spell:result", 0.3 s early allowed) -> its kind, spell ID
-- Fires ID_OWN_CRIT(kind, spellID, hand). Class modules turn them into effects (Ignite, Deep Wounds: OnCrit hook).
-- Other people's crits at the same moment can be taken for ours (no source on UNIT_COMBAT): UNCONFIRMED rate.
local _, ns = ...

local Crits = {}
ns.Crits = Crits

local EARLY, KEEP = 0.3, 4
local landing = {} -- { id, at, melee } our casts on the target, newest last

ns:On("ID_CAST_LANDED", function(rec)
    if rec.unit ~= "player" or not rec.spellID or rec.targetsTarget ~= true then return end
    local id = rec.spellID
    local melee = ns.Timing:IsMeleeSpell(id)
    if not melee and not ((ns.Priors:ForOwnSpell(id) or 0) > 0 and ns.Priors:DirectShare(id) > 0) then return end
    local now = GetTime()
    landing[#landing + 1] = { id = id, at = now + ns.Timing:Flight(rec), melee = melee }
    while landing[1] and landing[1].at < now - KEEP do table.remove(landing, 1) end
end)

--- Our cast due to land now (consumed: one landing = one result). id, melee
local function dueCast(now)
    local best, bestDev
    for i, l in ipairs(landing) do
        local win = ns.Timing:Window(l.melee and "melee:result" or "spell:result")
        local dev = now - l.at
        if dev >= -EARLY and dev <= win and (not bestDev or math.abs(dev) < bestDev) then best, bestDev = i, math.abs(dev) end
    end
    if not best then return nil end
    local l = table.remove(landing, best)
    return l.id, l.melee
end

--- A target UNIT_COMBAT WOUND flagged CRITICAL. `hand` = the swing Track/Swing matched it to (nil = not a swing).
function Crits:Target(hand)
    local now = GetTime()
    local kind, id
    if hand then
        kind, id = "melee", 6603
    else
        local cid, melee = dueCast(now)
        if not cid then return end
        kind, id = melee and "melee" or "spell", cid
    end
    ns.Log:Debug("crit", "own crit", kind, id, hand or "")
    ns:Fire("ID_OWN_CRIT", kind, id, hand)
end

function Crits:_Reset() wipe(landing) end
