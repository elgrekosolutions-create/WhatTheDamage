-- Rogue: combo-point finishers (Classes/Classes.lua hooks). Everything rogue-specific lives here.
--
-- Finishers (Eviscerate, Rupture; tooltip "Finishing move ... 1 point : X-Y damage 2 points: ..."): what one cast
-- does depends on the combo points spent. The tooltip lists every point count; we read the row for the points
-- we have (or had when the finisher went off) and learn how far real casts land from it:
--   `myfin:<id>` = % of the tooltip row the meter's total was, summed over this fight's casts with their points.
-- Combo points: UnitPower(player, ComboPoints), else GetComboPoints. Points drop to 0 the moment a finisher
-- goes off, so the last count above 0 is kept for a second (the cast events may come after the drop).
-- Rupture (a DoT) gets its row's amount and duration through the DotParts hook (Track/OwnDots).
-- UNCONFIRMED in game: combo points readable in combat, the rendered tooltip format ("6-10" or "6 to 10").
local _, ns = ...

local R = {}
ns.Rogue = R

local KEEP_SPENT = 1.0     -- seconds the points before a finisher stay usable for it
local COMBO = 4            -- Enum.PowerType.ComboPoints
local MIN_RATIO, MAX_RATIO = 25, 400

local points, spent, spentT = 0, 0, -100
local fightCasts = {}      -- finisher id -> summed tooltip amount of this fight's casts (at their points)

local function desc(id)
    return id and C_Spell and C_Spell.GetSpellDescription and ns.Secret.Str(C_Spell.GetSpellDescription(id))
end

local function readPoints()
    local n
    if UnitPower then
        local pt = Enum and Enum.PowerType and Enum.PowerType.ComboPoints or COMBO
        n = ns.Secret.Num(UnitPower("player", pt))
    end
    if (not n or n == 0) and GetComboPoints then n = ns.Secret.Num(GetComboPoints("player", "target")) or n end
    return n
end

local function update()
    local n = readPoints()
    if not n then return end
    if n < points and points > 0 then spent, spentT = points, GetTime() end
    points = n
end

--- Combo points a finisher cast now uses: current, else the ones just spent (cast events after the drop).
function R:Points()
    update()
    if points > 0 then return points end
    if GetTime() - spentT <= KEEP_SPENT then return spent end
    return 0
end

--- Per-point rows of a finisher's tooltip: { [k] = { amount, over } } (over = DoT seconds), or nil.
local function parseRows(text)
    if not text or not text:find("[Cc]ombo [Pp]oint") then return nil end
    text = text:gsub(",", "")
    local rows, any = {}, false
    for k = 1, 5 do
        local s = text:find(k .. "%s*points?%s*:")
        if s then
            local e = text:find((k + 1) .. "%s*points?%s*:", s + 1) or (#text + 1)
            local seg = text:sub(s, e - 1):gsub("^%d+%s*points?%s*:", "")
            if not seg:find("%[") then -- unrendered formula (reference dump), not the game's text
                local amount, over
                local dot, secs = seg:match("(%d+)%s+[%a ]-damage over (%d+%.?%d*) sec")
                if dot then
                    amount, over = tonumber(dot), tonumber(secs)
                else
                    local lo, hi = seg:match("(%d+)%s*%-%s*(%d+)")
                    if not lo then lo, hi = seg:match("(%d+)%s+to%s+(%d+)") end
                    if lo then amount = (tonumber(lo) + tonumber(hi)) / 2
                    else amount = tonumber(seg:match("(%d+)%s+[%a ]-damage")) end
                end
                if amount and amount > 0 then rows[k] = { amount = amount, over = over }; any = true end
            end
        end
    end
    return any and rows or nil
end
local rowsOf = ns.Util.Memo(function(id) return parseRows(desc(id)) end, 1)
R.ParseRows = parseRows -- tests

--- True for a finisher with per-point damage rows.
function R:IsFinisher(id) return id ~= nil and rowsOf(id) ~= nil end

--- The tooltip row for `cp` points (nearest listed one): amount, over (DoT seconds or nil).
function R:Row(id, cp)
    local rows = rowsOf(id)
    if not rows then return nil end
    cp = math.max(1, math.min(5, cp or 1))
    for k = cp, 1, -1 do if rows[k] then return rows[k].amount, rows[k].over end end
    for k = cp + 1, 5 do if rows[k] then return rows[k].amount, rows[k].over end end
end

--- Learned % of the tooltip (100 unlearned), conf.
function R:Ratio(id)
    local mean, n = ns.Samples:Mean("myfin:" .. id, ns.db.sampleWindow)
    if mean and n > 0 then
        local k = 1 -- the tooltip is the base, the prior (100%) needs little weight
        return (n * mean + k * 100) / (n + k), n / (n + k)
    end
    return 100, 0
end

--- One cast of finisher `id` with `cp` points (now: our current points; 0 points reads as 1): total, over, conf.
function R:Expected(id, cp)
    local amount, over = self:Row(id, (cp and cp > 0) and cp or self:Points())
    if not amount then return nil end
    local pct, conf = self:Ratio(id)
    return amount * pct / 100, over, conf
end

------------------------------------------------------------------ class hooks (Classes/Classes.lua)

function R:CastEstimate(rec, unit)
    local id = rec.spellID
    if not self:IsFinisher(id) then return nil end
    local amount, over, conf = self:Expected(id, rec.cp)
    if not amount then return nil end
    if over then return 0, conf end -- a DoT finisher: OwnDots draws it once it lands
    if unit ~= "player" then amount = amount * ns.Mitigation:OwnHitFactor(id, unit) end
    return amount, conf
end

--- A finisher DoT just landed: its total and duration for the points used. total, over | nil
function R:DotParts(id)
    if not self:IsFinisher(id) then return nil end
    local amount, over = self:Expected(id)
    if amount and over then return amount, over end
end

--- The meter's total for a finisher, per cast at its points: learned as % of the tooltip rows.
function R:LearnMeter(sname, id, amount)
    if not self:IsFinisher(id) then return false end
    local tip = fightCasts[id]
    if not tip or tip <= 0 then
        ns.Log:Info("learn", "myfin:" .. id, sname or "?", "skipped: no cast with combo points counted", "total=" .. amount)
        return true
    end
    local pct = amount / tip * 100
    if pct < MIN_RATIO or pct > MAX_RATIO then
        ns.Log:Warn("learn", "myfin:" .. id, sname or "?", string.format("rejected %.0f%% of the tooltip", pct))
        return true
    end
    ns.Samples:Add("myfin:" .. id, pct, 1, { name = sname, kind = "mycast" })
    ns.Log:Info("learn", "myfin:" .. id, sname or "?", string.format("%.0f%% of tooltip total=%d tooltip=%.0f", pct, amount, tip))
    return true
end

------------------------------------------------------------------ events

local function isRogue()
    local _, class = UnitClass("player")
    return ns.Secret.Str(class) == "ROGUE"
end

ns:On("UNIT_POWER_UPDATE", function(unit) if unit == "player" and isRogue() then update() end end)
ns:On("PLAYER_TARGET_CHANGED", function() if isRogue() then update() end end)
ns:On("PLAYER_REGEN_DISABLED", function()
    if ns.Util.combatResumed then return end
    wipe(fightCasts)
end)

ns:On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellID)
    if unit ~= "player" or not isRogue() then return end
    local id = ns.Secret.Num(spellID)
    if not id or not R:IsFinisher(id) then return end
    local cp = R:Points()
    local amount = R:Row(id, cp)
    if amount and cp > 0 then fightCasts[id] = (fightCasts[id] or 0) + amount end
    if ns.db.devMode then ns.Log:Debug("rogue", "finisher", id, "points", cp, "tooltip", amount) end
    spentT = -100 -- used: the next finisher needs new points
end)

-- tests
function R:Reset() points, spent, spentT = 0, 0, -100; wipe(fightCasts) end
R._Reset = R.Reset

ns.Classes:Define("ROGUE", R)
