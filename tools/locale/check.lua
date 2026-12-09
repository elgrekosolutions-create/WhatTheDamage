-- Checks Data/SpellText.lua against the English parser: every rendered English tooltip in
-- reference/forever/spells.tsv must give the same parts read by number order (SpellText:Parse) as read by
-- words (Priors.ParseText). Also reads a few real German tooltips. Usage: tools\bin\lua5.1.exe tools\locale\check.lua
local print = print
package.path = "tools/sim/?.lua;" .. package.path
local M = require("wowmock")
M.unit("player", { name = "Me", guid = "Player-1-0001", level = 60, health = 5000, max = 5000, isPlayer = true, class = "MAGE" })
local ns = M.loadAddon("WhatTheDamage", "WhatTheDamage")
M.boot("WhatTheDamage")
local T, Priors = ns.SpellText, ns.Priors

local NUMERIC = { "direct", "dot", "over", "every", "hot", "hotOver", "shield", "shieldOver", "weaponMult" }
local bad, same, unread, shown = 0, 0, 0, 0
local f = io.open("reference/forever/spells.tsv")
if not f then print("locale check skipped: no reference/forever/spells.tsv"); return end
for line in f:lines() do
    local id, text = line:match("^(%d+)\t[^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t?(.*)$")
    id = tonumber(id)
    local effect = id and (text:match("Requires level %d+ (.*)$") or text)
    if effect and ns.SpellTextData[id] then
        effect = effect:gsub("^Requires [%a ]-Weapon ", "")
        local a = Priors.ParseText(effect:gsub(",", ""))
        local b = T:Parse(id, effect, "enUS")
        if a and not b then unread = unread + 1
        elseif a and b then
            local diff
            for _, k in ipairs(NUMERIC) do
                local x, y = a[k], b[k]
                if (x == nil) ~= (y == nil) or (x and math.abs(x - y) > 0.51) then diff = k; break end
            end
            if diff then
                bad = bad + 1
                if shown < 15 then
                    shown = shown + 1
                    print(("DIFF %d %s: words %s, numbers %s | %s"):format(id, diff, tostring(a[diff]), tostring(b[diff]), effect:sub(1, 110)))
                end
            else same = same + 1 end
        end
    end
end
f:close()
print(("locale check: %d same, %d different, %d not readable by number order (count of numbers differs)"):format(same, bad, unread))

-- real German tooltip (Immolate: amount, then duration, then DoT) and number formats
local de = T:Parse(348, "Verbrennt den Gegner und fügt ihm 25 Feuerschaden sowie im Verlauf von 15 Sek. insgesamt 1.040 zusätzlichen Feuerschaden zu.", "deDE")
assert(de and de.direct == 25 and de.dot == 1040 and de.over == 15, "German Immolate")
local n = T.Numbers("1.234,5 und 2,5 Sek.", "deDE")
assert(n[1] == 1234.5 and n[2] == 2.5, "German number format")
n = T.Numbers("1,234.5 and 2.5 sec", "enUS")
assert(n[1] == 1234.5 and n[2] == 2.5, "English number format")
-- rebuilt English text: a German seal tooltip read by the English seal reader
local seal = "Erfüllt den Paladin 30 Sek. lang mit göttlichem Zorn, wodurch Nahkampfangriffe zusätzlich 19 Heiligschaden verursachen. Solange ein Schild ausgerüstet ist, gewährt jeder Angriff außerdem einen Absorptionsschild in Höhe von 20% des verursachten Heiligschadens. Es kann immer nur ein Siegel auf dem Paladin aktiv sein. Wird die Energie dieses Siegels entfesselt, erleidet ein Gegner 33 bis 35 Heiligschaden. Hält 10 Sek. lang an."
local en = T:English(20163, seal, "deDE")
print("locale check: German Seal of Fury rebuilt: " .. tostring(en and en:sub(1, 120)))
assert(en and en:find("additional 19 Holy damage") and en:find("inflicts 33 to 35"), "German seal rebuilt in English")
print("locale check: German samples ok")
-- known: the English parser misreads decimals ("57.6 damage" as 6, Power Word: Shield, Flametongue, Ferocious
-- Bite rows); the number order reads them right. More than these = a real mismatch.
os.exit(bad <= 15 and 0 or 1)
