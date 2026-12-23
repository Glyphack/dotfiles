--[[
JSON encode and decode with KOReader's rapidjson:
- codec.null encodes to JSON null.
- codec.object(t) encodes as a JSON object even when t is empty.
- codec.array(t) encodes as a JSON array even when t is empty.
]]

local rapidjson = require("rapidjson")

local OBJECT_MT = { __jsontype = "object" }
local ARRAY_MT = { __jsontype = "array" }

local codec = { null = rapidjson.null, encode = rapidjson.encode }

-- Returns the decoded value, or nil and an error message for bad input.
function codec.decode(text)
    local ok, value, err = pcall(rapidjson.decode, text)
    if not ok then
        return nil, tostring(value)
    end
    if value == nil then
        return nil, err or "invalid JSON"
    end
    return value
end

function codec.object(t)
    return setmetatable(t or {}, OBJECT_MT)
end

function codec.array(t)
    return setmetatable(t or {}, ARRAY_MT)
end

return codec
