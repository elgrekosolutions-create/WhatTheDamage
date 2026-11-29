-- Modifiers: auras that change damage taken.
-- [spellID] = { pct = <multiplier delta>, school = <bitmask or nil for all>, perStack = bool }
-- pct = -0.2 means 20% less damage taken. Fill this in as we learn real spell IDs on Forever.
local _, ns = ...

ns.SCHOOL = {
    physical = 0x1, holy = 0x2, fire = 0x4, nature = 0x8,
    frost = 0x10, shadow = 0x20, arcane = 0x40, all = 0x7F,
}

ns.Modifiers = {
    -- examples, verify IDs in game before trusting them:
    -- [871]  = { pct = -0.40 },                       -- Shield Wall
    -- [1490] = { pct =  0.10, school = 0x7E },        -- Curse of the Elements (magic)
}
