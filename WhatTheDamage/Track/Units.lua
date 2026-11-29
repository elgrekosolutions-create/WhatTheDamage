-- Units: which unit tokens are "watched" (get a prediction bar) and which are damage sources.
local _, ns = ...

local Units = {}
ns.Units = Units

Units.IMPLEMENTED = { player = true, target = true, party = true, raid = true, nameplates = true }

function Units:GroupOf(unit)
    if unit == "player" then return "player" end
    if unit == "target" then return "target" end
    if unit == "focus" then return "focus" end
    if unit:find("^party%d") then return "party" end
    if unit:find("^raid%d") then return "raid" end
    if unit:find("^nameplate%d") then return "nameplates" end
end

function Units:IsWatched(unit)
    if not ns.db or not ns.db.enabled or not unit then return false end
    local g = self:GroupOf(unit)
    return g and ns.db.units[g] and self.IMPLEMENTED[g] or false
end

--- Enemy casters. "target"/"focus" only when they have no nameplate (else we'd count casts twice).
function Units:IsEnemySource(unit)
    if not unit then return false end
    if unit == "target" or unit == "focus" then
        if C_NamePlate and C_NamePlate.GetNamePlateForUnit and C_NamePlate.GetNamePlateForUnit(unit) then
            return false
        end
    elseif not (unit:find("^nameplate%d") or unit:find("^boss%d")) then
        return false
    end
    local hostile = ns.Secret.Bool(UnitCanAttack("player", unit))
    return hostile ~= false
end

--- Us and group members (outgoing damage onto our target).
function Units:IsFriendlySource(unit)
    if not unit then return false end
    return unit == "player" or unit == "pet" or unit:find("^party%d") ~= nil or unit:find("^raid%d") ~= nil
end

--- Visible nameplate unit tokens (set).
local nameplates = {}
ns:On("NAME_PLATE_UNIT_ADDED", function(unit) nameplates[unit] = true end)
ns:On("NAME_PLATE_UNIT_REMOVED", function(unit) nameplates[unit] = nil end)
function Units:Nameplates()
    return nameplates
end

--- Static info about a unit; every field may be nil if secret.
function Units:Describe(unit)
    local S = ns.Secret
    local guid = S.Str(UnitGUID(unit))
    local _, class = UnitClass(unit)
    return {
        guid = guid,
        npcID = ns.Util.NpcIdFromGUID(guid),
        name = S.Str(UnitName(unit)),
        level = S.Num(UnitLevel(unit)),
        classification = S.Str(UnitClassification(unit)),
        isPlayer = S.Bool(UnitIsPlayer(unit)),
        class = S.Str(class),
    }
end
