-- HubApi: requests to the hub's /api routes on this Mac. Each request
-- carries the local token as Authorization: Bearer.

local import = ...
local JsonReader = import("json")
local Util = import("util")

local HubApi = {}
HubApi.__index = HubApi

local BODY_LIMIT = 200

-- base is the hub's HTTP address. token is a
-- LocalToken.
function HubApi.new(base, token)
    return setmetatable({ base = base, token = token }, HubApi)
end

-- A path segment with every character outside letters, digits and -._~
-- percent-encoded.
function HubApi.escape(segment)
    return (tostring(segment):gsub("[^%w%-%._~]", function(c) return string.format("%%%02X", c:byte()) end))
end

-- Plain words for a request that did not succeed. Code 0 means the request
-- was not sent because the token could not be read, and body holds the
-- reason. A negative code means the hub did not answer.
function HubApi.failure(code, body)
    if code == 0 then return tostring(body) end
    if type(code) ~= "number" or code < 0 then return "the hub did not answer (" .. tostring(body) .. ")" end
    if code == 401 then return "the hub refused the local token" end
    local text = tostring(body or ""):sub(1, BODY_LIMIT)
    if text == "" then return "the hub answered " .. code end
    return "the hub answered " .. code .. ": " .. text
end

-- Sends a request. callback(code, body) gets the HTTP status and body, or
-- code 0 and the reason when the token cannot be read or the hub's address
-- is not known. The callback always runs later, never inside this call.
function HubApi:request(method, path, body, contentType, callback)
    local headers, err = nil, "the hub's address is not known"
    if self.base then headers, err = self.token:headers(contentType and { ["Content-Type"] = contentType } or nil) end
    if not headers then
        hs.timer.doAfter(0, function() callback(0, err) end)
        return
    end
    hs.http.doAsyncRequest(self.base .. path, method, body, headers, callback, "ignoreLocalCache")
end

function HubApi:get(path, callback)
    self:request("GET", path, nil, nil, callback)
end

function HubApi:post(path, body, contentType, callback)
    self:request("POST", path, body, contentType, callback)
end

function HubApi:delete(path, callback)
    self:request("DELETE", path, nil, nil, callback)
end

-- Asks for the paired tablets. callback gets the list, each entry
-- { id, name, added, connected } with added in unix seconds, or nil and the
-- reason.
function HubApi:tablets(callback)
    self:get("/api/tablets", function(code, body)
        if code ~= 200 then
            callback(nil, HubApi.failure(code, body))
            return
        end
        local list = JsonReader.decode(body or "")
        if type(list) ~= "table" then
            callback(nil, "the hub sent a tablet list that does not parse")
            return
        end
        callback(list)
    end)
end

-- Makes the hub forget a tablet and close its connections. callback gets
-- true, or false and the reason.
function HubApi:forgetTablet(id, callback)
    self:delete("/api/tablets/" .. HubApi.escape(id), function(code, body)
        if Util.isSuccess(code) then
            callback(true)
            return
        end
        if code == 404 then
            callback(false, "the hub does not know that tablet")
            return
        end
        callback(false, HubApi.failure(code, body))
    end)
end

-- Opens pairing on the hub for a few minutes, so a tablet may ask to pair.
-- callback gets the seconds it stays open, or nil and the reason.
function HubApi:armPairing(callback)
    self:post("/api/pair/arm", "", nil, function(code, body)
        if code == 200 then
            local answer = JsonReader.decode(body or "")
            callback(type(answer) == "table" and tonumber(answer.seconds) or 0)
            return
        end
        if code == 409 then
            local answer = JsonReader.decode(body or "")
            if type(answer) == "table" and type(answer.error) == "string" then
                callback(nil, answer.error)
                return
            end
        end
        callback(nil, HubApi.failure(code, body))
    end)
end

local function backgroundPath(noteId)
    return "/api/notes/" .. HubApi.escape(noteId) .. "/background"
end

-- Sends PNG data as a note's background. callback gets the status and body.
function HubApi:setBackground(noteId, data, callback)
    self:post(backgroundPath(noteId), data, "image/png", callback)
end

-- Removes a note's background. callback gets the status and body.
function HubApi:clearBackground(noteId, callback)
    self:delete(backgroundPath(noteId), callback)
end

return HubApi
