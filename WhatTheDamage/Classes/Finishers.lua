-- Finishers: abilities whose damage depends on a resource spent at the moment they go off. Shared by the class
-- modules that have them (Rogue, Druid: combo points; Druid, Warrior: extra energy / rage).
--   combo rows  "Finishing move ... 1 point : X-Y damage 2 points: ..." (Eviscerate, Rupture, Ferocious Bite):
--               the row for the points we have (or had when the finisher went off).
--   excess      "converting each extra point of rage into 15 additional damage" (Execute), "converts each extra
--               point of energy into 0.6 additional damage" (Ferocious Bite): + (resource - cost) x that number.
-- What real casts did is learned against it: `myfin:<id>` = % of the summed predictions of this fight's casts.
-- Resources drop the moment the finisher goes off and the cast events may come after the drop, so the last count
-- before a drop is kept for a second. UNCONFIRMED in game: resources readable in combat, rendered tooltip format.
local _, ns = ...

local F = {}
ns.Finishers = F

local KEEP_SPENT = 1.0
F.MIN_RATIO, F.MAX_RATIO = 25, 400
local POWER = { combo = 4, rage = 1, energy = 3 } -- Enum.PowerType
F.CLASSES = { ROGUE = true, DRUID = true, WARRIOR = true }

local cur, before, beforeT = {}, {}, {} -- [kind] = value now / value before the last drop / when
local fightCasts = {} -- finisher id -> summed prediction of this fight's casts

local function desc(id)
    return id and C_Spell and C_Spell.GetSpellDescription and ns.Secret.Str(C_Spell.GetSpellDescription(id))
end
F.Desc = desc

local function read(kind)
    local n
    if UnitPower then
        local pt = kind == "combo" and Enum and Enum.PowerType and Enum.PowerType.ComboPoints or POWER[kind]
        n = ns.Secret.Num(UnitPower("player", pt))
    end
    if kind == "combo" and (not n or n == 0) and GetComboPoints then n = ns.Secret.Num(GetComboPoints("player", "target")) or n end
    return n
end

local function update(kind)
    local n = read(kind)
    if not n then return end
    local old = cur[kind] or 0
    if n < old and old > 0 then before[kind], beforeT[kind] = old, GetTime() end
    cur[kind] = n
end

--- A resource now, else what it was just before it dropped (a finisher just spent it).
function F:Power(kind)
    update(kind)
    if (cur[kind] or 0) > 0 and kind == "combo" then return cur[kind] end
    if beforeT[kind] and GetTime() - beforeT[kind] <= KEEP_SPENT then return math.max(before[kind], cur[kind] or 0) end
    return cur[kind] or 0
end

function F:Points() return self:Power("combo") end

--- Per-point rows of a finisher's tooltip: { [k] = { amount, over } } (over = DoT seconds), or nil.
local function parseRows(text)
    -- Death Mark's rows are "12% stored, 170 damage cap": not a hit at cast (Classes/Rogue)
    if not text or not text:find("[Cc]ombo [Pp]oint") or text:find("stored") then return nil end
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
F.ParseRows = parseRows

--- "each extra point of <rage|energy> into N additional damage": kind, N.
local function parseExcess(text)
    if not text then return nil end
    local kind, n = text:match("each extra point of (%a+) into (%d+%.?%d*) additional damage")
    if kind and POWER[kind:lower()] then return kind:lower(), tonumber(n) end
end
F.ParseExcess = parseExcess

local info = ns.Util.Memo(function(id)
    local text = desc(id)
    local rows, kind, per = parseRows(text), parseExcess(text)
    if not rows and not kind then return nil end
    return { rows = rows, excess = kind, per = per }
end, 1)

function F:IsFinisher(id) return id ~= nil and info(id) ~= nil end

--- The tooltip row for `cp` points (nearest listed one): amount, over (DoT seconds or nil).
function F:Row(id, cp)
    local i = info(id)
    local rows = i and i.rows
    if not rows then return nil end
    cp = math.max(1, math.min(5, cp or 1))
    for k = cp, 1, -1 do if rows[k] then return rows[k].amount, rows[k].over end end
    for k = cp + 1, 5 do if rows[k] then return rows[k].amount, rows[k].over end end
end

local function cost(id, kind)
    local costs = C_Spell and C_Spell.GetSpellPowerCost and C_Spell.GetSpellPowerCost(id)
    for _, c in ipairs(type(costs) == "table" and costs or {}) do
        if c.type == POWER[kind] then return ns.Secret.Num(c.cost) or 0 end
    end
    return 0
end

--- Extra damage from resource above the cost (Execute, Ferocious Bite), 0 for others.
function F:Excess(id)
    local i = info(id)
    if not (i and i.excess) then return 0 end
    return math.max(0, self:Power(i.excess) - cost(id, i.excess)) * i.per
end

--- The tooltip prediction for one cast with `cp` points: amount, over.
function F:Tooltip(id, cp)
    local i = info(id)
    if not i then return nil end
    local amount, over
    if i.rows then amount, over = self:Row(id, (cp and cp > 0) and cp or self:Points())
    else amount = ns.Priors:ForOwnSpell(id) end
    if not amount then return nil end
    return amount + self:Excess(id), over
end

--- Learned % of the tooltip (100 unlearned), conf.
function F:Ratio(id)
    local mean, n = ns.Samples:Mean("myfin:" .. id, ns.db.sampleWindow)
    if mean and n > 0 then
        local k = 1 -- the tooltip is the base, the prior (100%) needs little weight
        return (n * mean + k * 100) / (n + k), n / (n + k)
    end
    return 100, 0
end

--- One cast of finisher `id` (with `cp` points, else our points now): total, over, conf.
function F:Expected(id, cp)
    local amount, over = self:Tooltip(id, cp)
    if not amount then return nil end
    local pct, conf = self:Ratio(id)
    return amount * pct / 100, over, conf
end

------------------------------------------------------------------ hooks the class modules pass on

function F:CastEstimate(rec, unit)
    local id = rec.spellID
    if not self:IsFinisher(id) then return nil end
    local amount, over, conf = self:Expected(id, rec.cp)
    if not amount then return nil end
    if over then return 0, conf end -- a DoT finisher: OwnDots draws it once it lands
    if unit ~= "player" then amount = amount * ns.Mitigation:OwnHitFactor(id, unit) end
    return amount, conf
end

--- A finisher DoT just landed: its total and duration for the points used; talents that lengthen it (Blood
--- Splatter: Rupture +6 s) add ticks (the rows list the base length). total, over | nil
function F:DotParts(id)
    if not self:IsFinisher(id) then return nil end
    local amount, over = self:Expected(id)
    if not (amount and over) then return nil end
    local bonus = ns.Priors.DurationBonus and ns.Priors.DurationBonus(id)
    if bonus and bonus > 0 then amount, over = ns.Priors.Extend(nil, amount, over, bonus) end
    return amount, over
end

--- The meter's total for a finisher, per cast at its points: learned as % of the predictions.
function F:LearnMeter(sname, id, amount)
    if not self:IsFinisher(id) then return false end
    local tip = fightCasts[id]
    if not tip or tip <= 0 then
        ns.Log:Info("learn", "myfin:" .. id, sname or "?", "skipped: no cast with its resource counted", "total=" .. amount)
        return true
    end
    local pct = amount / tip * 100
    if pct < F.MIN_RATIO or pct > F.MAX_RATIO then
        ns.Log:Warn("learn", "myfin:" .. id, sname or "?", string.format("rejected %.0f%% of the tooltip", pct))
        return true
    end
    ns.Samples:Add("myfin:" .. id, pct, 1, { name = sname, kind = "mycast" })
    ns.Log:Info("learn", "myfin:" .. id, sname or "?", string.format("%.0f%% of tooltip total=%d tooltip=%.0f", pct, amount, tip))
    return true
end

------------------------------------------------------------------ events

local function uses()
    local _, class = UnitClass("player")
    return F.CLASSES[ns.Secret.Str(class) or ""] == true
end

ns:On("UNIT_POWER_UPDATE", function(unit)
    if unit ~= "player" or not uses() then return end
    update("combo"); update("rage"); update("energy")
end)
ns:On("PLAYER_TARGET_CHANGED", function() if uses() then update("combo") end end)
ns:On("PLAYER_REGEN_DISABLED", function()
    if ns.Util.combatResumed then return end
    wipe(fightCasts)
end)

ns:On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellID)
    if unit ~= "player" or not uses() then return end
    local id = ns.Secret.Num(spellID)
    if not id or not F:IsFinisher(id) then return end
    local cp = F:Points()
    local amount = F:Tooltip(id, cp)
    if amount and (cp > 0 or not info(id).rows) then fightCasts[id] = (fightCasts[id] or 0) + amount end
    if ns.db.devMode then ns.Log:Debug("finisher", id, "points", cp, "tooltip", amount) end
    beforeT.combo = nil; beforeT.rage = nil; beforeT.energy = nil -- used: the next finisher needs new ones
end)

-- tests
function F:Reset() wipe(cur); wipe(before); wipe(beforeT); wipe(fightCasts) end
