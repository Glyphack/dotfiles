-- JSON encode and decode with KOReader's rapidjson.

local rapidjson = require("rapidjson")

local codec = { encode = rapidjson.encode, array = rapidjson.array, object = rapidjson.object }

-- Returns the decoded value, or nil and an error message for bad input.
function codec.decode(text)
    local ok, value, err = pcall(rapidjson.decode, text)
    if not ok then
        return nil, tostring(value)
    end
    return value, err
end

return codec
