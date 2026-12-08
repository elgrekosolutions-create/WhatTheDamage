-- Shared by the generators in tools/spec: writes a generated block into WhatTheDamage/Classes/<Class>.lua between
--   -- BEGIN GENERATED <name> ...
--   -- END GENERATED <name>
-- (replaced on every run; the first run puts it just before the file's ns.Classes:Define line).
local M = {}

function M.writeBlock(cls, name, source, body)
    local path = "WhatTheDamage/Classes/" .. cls .. ".lua"
    local f = assert(io.open(path, "rb"))
    local text = f:read("*a")
    f:close()
    local nl = text:find("\r\n") and "\r\n" or "\n"
    local begin = "-- BEGIN GENERATED " .. name .. " (" .. source .. " from reference/forever, don't hand-edit)"
    local finish = "-- END GENERATED " .. name
    local block = begin .. nl .. "-- luacheck: push ignore 631" .. nl .. body:gsub("\n", nl) .. nl
        .. "-- luacheck: pop" .. nl .. finish
    local s = text:find("-- BEGIN GENERATED " .. name, 1, true)
    if s then
        local _, e = text:find(finish, s, true)
        assert(e, path .. ": BEGIN without END for " .. name)
        text = text:sub(1, s - 1) .. block .. text:sub(e + 1)
    else
        local d = assert(text:find("ns.Classes:Define(", 1, true), path .. ": no ns.Classes:Define line")
        text = text:sub(1, d - 1) .. block .. nl .. nl .. text:sub(d)
    end
    local w = assert(io.open(path, "wb"))
    w:write(text)
    w:close()
end

return M
