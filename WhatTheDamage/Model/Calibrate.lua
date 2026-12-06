-- Calibrate: per-hit values for enemy players whose casts we can't count (battlegrounds).
-- After a fight we know, for damage taken by US only:
--   * the meter's total per source and ability (this fight's part, DamageMeter deltas)
--   * how many hits landed on us (UNIT_COMBAT WOUND count, Misses.fight)
--   * the model's per cast for each ability (EnemyPower: tooltip base + estimated power, after our
--     armor/resistance) and how many hits one cast makes (1 direct + its DoT ticks)
-- Casts_i = total_i / (k x model_i), hits_i = casts_i x hitsPerCast_i, and sum(hits) = wounds, so
--   k = sum(total_i x hitsPerCast_i / model_i) / (wounds - hits from sources we already know)
-- k = how much harder (k > 1) or softer this player hits than the model. Learned per player as
-- `pow:plr:<name>` (percent) from fights where they were the only unknown source; EnemyPower:Estimate
-- then scales every prediction for them by it. Sources already known (learned melee per hit, mobs with
-- learned values) count as fixed hits. Any source we can't predict -> the fight is skipped.
-- UNCONFIRMED: that every DoT tick fires its own UNIT_COMBAT WOUND (logged as `calib` lines to check).
local _, ns = ...

local Cal = {}
ns.Calibrate = Cal

local MELEE = 6603
Cal.MIN_WOUNDS = 3
Cal.K_MIN, Cal.K_MAX = 0.2, 5

--- Share of a hit that gets through our defenses (1 = all) for `school` from an attacker of `level`.
local function defense(school, level)
    local M = ns.Mitigation
    if not ns.db.armorModel then return 1 end
    if school == "Physical" then
        local a = M:PlayerArmor()
        return a and (1 - M:ArmorDR(a, level or 60)) or 1
    end
    if not (school and M.RESIST_INDEX[school]) then return 1 end
    local r = M:PlayerResist(school)
    return r and (1 - M:ResistDR(r, level or 60)) or 1
end
Cal.Defense = defense

--- Model per cast on us, hits per cast, fixed (true = learned, not scaled by k) for one ability of an
--- enemy player; nil when we can't predict it.
function Cal:Expect(name, p, id)
    local EP = ns.EnemyPower
    local class, level = p.class or EP:ClassOf(id), p.level
    if id == MELEE then
        local hit, learned = EP:WeaponHit(name, class, level)
        if learned then return hit, 1, true end -- learned melee per hit is already what we took
        return hit * defense("Physical", level), 1, false
    end
    if ns.Priors.RANGED_AUTO[id] then -- Auto Shot / Shoot / Throw: one ranged weapon hit
        return EP:WeaponHit(name, class, level, true) * defense("Physical", level), 1, false
    end
    local r = EP:Rank(id)
    if not r or r.kind == "h" then return nil end
    local total, share = EP:Raw(id, { name = name, class = class, level = level })
    if not total or total <= 0 then return nil end
    local school = (r.kind == "w" or r.kind == "f") and ns.Priors:WeaponSchool(id) or ns.Priors:SchoolOf(id)
    local hits = 0
    if share > 0.01 then hits = hits + 1 end
    if share < 0.99 then hits = hits + math.max(1, r.ticks or 1) end
    return total * defense(school, level), math.max(1, hits), false
end

--- Per hit of a mob/other source we already learned, or nil.
local function knownPerHit(name, id)
    if id == MELEE then
        local m = ns.Samples:Mean("melee:name:" .. name, ns.db.sampleWindow)
        if m then return m end
    end
    return ns.Samples:Mean("cast:name:" .. name, ns.db.sampleWindow)
end

--- Solve one fight. `fctx` = { wounds, unreadable, entries = { {name, id, amount, player}, ... } }.
--- Returns k, the variable player names, or nil + reason (also logged).
function Cal:Fight(fctx)
    local function skip(why)
        ns.Log:Info("calib", "skipped:", why)
        return nil, why
    end
    if not fctx or not fctx.entries or #fctx.entries == 0 then return nil, "no damage taken" end
    if (fctx.unreadable or 0) > 0 then return skip("hit count unreadable (" .. fctx.unreadable .. ")") end
    local W = fctx.wounds or 0
    local anyPlayer = false
    for _, en in ipairs(fctx.entries) do if en.player then anyPlayer = true end end
    if not anyPlayer then return nil, "no enemy players" end
    if W < self.MIN_WOUNDS then return skip("only " .. W .. " hits on us") end
    local fixedHits, sum, players, nPlayers = 0, 0, {}, 0
    for _, en in ipairs(fctx.entries) do
        if en.player then
            local p = ns.Units:Player(en.name) or {}
            local exp, hpc, fixed = self:Expect(en.name, p, en.id)
            if not exp or exp <= 0 then return skip("can't predict " .. en.name .. " spell " .. en.id) end
            if fixed then fixedHits = fixedHits + en.amount / exp
            else
                sum = sum + en.amount * hpc / exp
                if not players[en.name] then players[en.name] = true; nPlayers = nPlayers + 1 end
            end
        else
            local per
            if en.self then
                -- reflected spell of ours: one hit = what one cast of it does (our own learned per cast)
                per = ns.Samples:Mean(ns.Samples:ReadKey("my:" .. en.id), ns.db.sampleWindow)
            else
                per = knownPerHit(en.name, en.id)
            end
            if not per or per <= 0 then return skip("unknown source " .. en.name .. " " .. en.id) end
            fixedHits = fixedHits + en.amount / per
        end
    end
    local remaining = W - fixedHits
    if nPlayers == 0 then return skip("every player source already learned") end
    if remaining < 1 then return skip(string.format("known sources explain all %d hits (%.1f)", W, fixedHits)) end
    local k = sum / remaining
    local names = {}
    for n in pairs(players) do names[#names + 1] = n end
    table.sort(names)
    if k < self.K_MIN or k > self.K_MAX then
        return skip(string.format("factor %.2f out of range (hits %d, known %.1f, players %s)", k, W, fixedHits,
            table.concat(names, ", ")))
    end
    if nPlayers == 1 then
        local name = names[1]
        local p = ns.Units:Player(name)
        ns.Samples:Add("pow:plr:" .. ns.Units:PlayerKey(name), k * 100, 1,
            { name = "Power vs model", kind = "pow", srcName = name, level = p and p.level, player = true })
        ns.Log:Info("calib", name, string.format("factor %.2f (hits %d, known %.1f) learned", k, W, fixedHits))
    else
        -- several unknown players share one factor: logged, not learned (it can't be split between them)
        ns.Log:Info("calib", string.format("factor %.2f shared by %s (hits %d): not learned", k, table.concat(names, ", "), W))
    end
    return k, names
end

--- Learned factor for an enemy player (1 = as the model predicts), or nil.
function Cal:Scale(name)
    if not name then return nil end
    for _, key in ipairs({ "pow:plr:" .. ns.Units:PlayerKey(name), "pow:plr:" .. name }) do
        local m = ns.Samples:Mean(key, ns.db.sampleWindow)
        if m then return m / 100, key end
    end
    return nil
end
