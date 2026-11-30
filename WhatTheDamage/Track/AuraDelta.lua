-- AuraDelta: notice our HoTs/DoTs disappearing early (cancel, dispel, purge) while full aura
-- reads are refused (combat). UNIT_AURA's updateInfo lists addedAuras / removedAuraInstanceIDs.
-- If the instance IDs are readable: when one of our HoTs/DoTs lands, the aura the client adds on
-- that unit right after is ours -> remember its instance ID. When that ID is later in
-- removedAuraInstanceIDs before the effect's timer ends, the effect is gone: drop the prediction.
-- Whether Forever hides these fields is unconfirmed: the first payload is logged for checking.
local _, ns = ...

local BIND_WINDOW = 1.5 -- s between our cast landing and the client adding the aura
local pending = {}      -- { owner, key, spellID, token, guid, t }
local bound = {}        -- [auraInstanceID] = { owner, key, guid }
local logged = false

ns:On("ID_OWN_AURA_APPLIED", function(owner, key, spellID, token, guid)
    pending[#pending + 1] = { owner = owner, key = key, spellID = spellID, token = token, guid = guid, t = GetTime() }
end)

local function matches(p, unit, guid)
    if p.guid then return p.guid == guid end
    return p.token == unit
end

local function logPayload(unit, info)
    if logged then return end
    logged = true
    local S = ns.Secret
    local a = info.addedAuras and info.addedAuras[1]
    local r = info.removedAuraInstanceIDs and info.removedAuraInstanceIDs[1]
    ns.Log:Info("auradelta", "UNIT_AURA payload on", unit, "combat=", tostring(InCombatLockdown()),
        "full=", tostring(S.Bool(info.isFullUpdate)),
        "added id readable=", tostring(a and S.Num(a.auraInstanceID) ~= nil),
        "added spell readable=", tostring(a and S.Num(a.spellId) ~= nil),
        "removed id readable=", tostring(r and S.Num(r) ~= nil))
end

local function onAura(unit, info)
    if type(info) ~= "table" or ns.Secret.Is(info) then return end
    if (info.addedAuras or info.removedAuraInstanceIDs) and InCombatLockdown() then logPayload(unit, info) end
    local S = ns.Secret
    local now = GetTime()
    local guid = S.Str(UnitGUID(unit))
    -- bind newly added auras to our pending applications
    if info.addedAuras and #pending > 0 then
        local added = info.addedAuras
        for i = #pending, 1, -1 do
            local p = pending[i]
            if now - p.t > BIND_WINDOW then
                table.remove(pending, i)
            elseif matches(p, unit, guid) then
                local pick
                for _, a in ipairs(added) do
                    local sid = S.Num(a.spellId)
                    if sid == p.spellID then pick = a break end
                end
                -- spell ID hidden: only a lone added aura can safely be called ours
                if not pick and #added == 1 and S.Num(added[1].spellId) == nil then pick = added[1] end
                local id = pick and S.Num(pick.auraInstanceID)
                if id then
                    bound[id] = { owner = p.owner, key = p.key, guid = guid }
                    table.remove(pending, i)
                end
            end
        end
    end
    local removed = info.removedAuraInstanceIDs
    if removed then
        for _, rid in ipairs(removed) do
            local id = S.Num(rid)
            local b = id and bound[id]
            if b then
                bound[id] = nil
                -- unit token now shows someone else -> the ID belongs to them; ignore
                if not b.guid or b.guid == guid then b.owner:Remove(b.key, "aura removed") end
            end
        end
    end
    if S.Bool(info.isFullUpdate) == true then
        -- IDs are reassigned on a full update; old bindings for this unit are meaningless
        for id, b in pairs(bound) do
            if b.guid and b.guid == guid then bound[id] = nil end
        end
    end
end

ns:On("UNIT_AURA", onAura)

-- bindings for effects whose timer ended naturally would pile up: prune with the timers
ns:On("PLAYER_REGEN_ENABLED", function() wipe(pending); wipe(bound) end)
