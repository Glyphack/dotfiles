-- KOReader's JSON module is C. This one writes a Lua table and reads it back.

local json = {}

function json.encode(v)
    if type(v) ~= "table" then
        return type(v) == "string" and string.format("%q", v) or tostring(v)
    end
    local out = {}
    for k, x in pairs(v) do out[#out + 1] = "[" .. json.encode(k) .. "]=" .. json.encode(x) end
    return "{" .. table.concat(out, ",") .. "}"
end

function json.decode(text)
    local read, err = loadstring("return " .. text)
    if not read then return nil, err end
    return read()
end

function json.array(t) return t or {} end
json.object = json.array

return json
