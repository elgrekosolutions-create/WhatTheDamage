-- Generates the "talent trees" block of each WhatTheDamage/Classes/<Class>.lua (tree -> node IDs, and every
-- talent by name: node, max rank, level) from reference/forever/classes/*.md. Re-run after regenerating the
-- reference (client patch):
--   tools\bin\lua5.1.exe tools\spec\talenttrees.lua
local CF = dofile("tools/spec/classfile.lua")
local CLASSES = { "Druid", "Hunter", "Mage", "Paladin", "Priest", "Rogue", "Shaman", "Warlock", "Warrior" }
for _, cls in ipairs(CLASSES) do
    local f = assert(io.open("reference/forever/classes/" .. cls .. ".md"))
    local trees, cur = {}, nil
    for line in f:lines() do
        local name, role = line:match("^## (.-) talents %((%a+)%)")
        if name then cur = { name = name, role = role:lower(), nodes = {}, talents = {} }; trees[#trees + 1] = cur
        elseif line:match("^## ") then cur = nil
        elseif cur then
            for node in line:gmatch("%(node (%d+)%)") do cur.nodes[#cur.nodes + 1] = node end
            -- talent row: | pos | Name (node N) | max | spell | requires | level | text |
            local tname, node, max, level = line:match("^| %d+,%d+ | (.-) %(node (%d+)%) | (%d+) |[^|]*|[^|]*| (%d+) |")
            if tname then
                cur.talents[#cur.talents + 1] = string.format("        [%q] = { node = %s, max = %s, level = %s },", tname, node, max, level)
            end
        end
    end
    f:close()
    local out = { "-- Talent trees in the game's order: { name, role, nodes = { nodeID... }, talents = { [name] = { node, max,",
        "--   level } } }. Classes:Talent(name) reads our rank from these.",
        string.format("ns.Classes:SetData(%q, \"talentTrees\", {", cls:upper()) }
    for _, t in ipairs(trees) do
        out[#out + 1] = string.format('    { name = "%s", role = "%s", nodes = { %s }, talents = {', t.name, t.role,
            table.concat(t.nodes, ", "))
        for _, l in ipairs(t.talents) do out[#out + 1] = l end
        out[#out + 1] = "    } },"
    end
    out[#out + 1] = "})"
    CF.writeBlock(cls, "talent trees", "tools/spec/talenttrees.lua", table.concat(out, "\n"))
end
print("wrote the talent trees into WhatTheDamage/Classes/*.lua")
