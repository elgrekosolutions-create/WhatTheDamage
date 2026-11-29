-- One-time: merge learned data from the old IncomingDamage.lua into WhatTheDamage.lua.
-- For samples/damaging/travel, takes the old entry when the key is missing or the old one has more samples (n).
-- Run with the game CLOSED: tools\bin\lua5.1.exe tools\migrate\merge-old-sv.lua "<WTF\Account\X\SavedVariables>"
local dir = assert(arg[1], "pass the SavedVariables folder")
dofile(dir .. "/IncomingDamage.lua"); dofile(dir .. "/WhatTheDamage.lua")
local o, n = IncomingDamageDB, WhatTheDamageDB
local changed = 0
for _, t in ipairs { "samples", "damaging", "travel" } do
    n[t] = n[t] or {}
    for k, v in pairs(o[t] or {}) do
        local w = n[t][k]
        if w == nil or (type(v) == "table" and type(w) == "table" and (v.n or 0) > (w.n or 0)) then
            n[t][k] = v; changed = changed + 1
        end
    end
end
local function ser(v, ind)
    local tv = type(v)
    if tv == "string" then return string.format("%q", v) end
    if tv ~= "table" then return tostring(v) end
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b)
        if type(a) == type(b) then return a < b end
        return type(a) == "number"
    end)
    local out = { "{\n" }
    for _, k in ipairs(keys) do
        local ks = type(k) == "string" and string.format("[%q]", k) or "[" .. tostring(k) .. "]"
        out[#out + 1] = ind .. "\t" .. ks .. " = " .. ser(v[k], ind .. "\t") .. ",\n"
    end
    out[#out + 1] = ind .. "}"
    return table.concat(out)
end
local src = io.open(dir .. "/WhatTheDamage.lua", "rb"):read("*a")
io.open(dir .. "/WhatTheDamage.pre-merge.lua", "wb"):write(src)
io.open(dir .. "/WhatTheDamage.lua", "wb"):write("WhatTheDamageDB = " .. ser(n, "") .. "\n")
print("merged entries:", changed, "(backup: WhatTheDamage.pre-merge.lua)")
