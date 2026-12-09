-- Connection: a websocket that reconnects every few seconds after a close
-- or a failure until it is closed. The local token is read from its file
-- before every connect and goes out as the first frame. heard is true once
-- the hub sent something on the current socket. problem is the last
-- problem logged, so a retry every few seconds logs it only once.

local import = ...
local Util = import("util")

local RECONNECT_SECONDS = 2

local Connection = {}
Connection.__index = Connection

-- opts: url, token (a LocalToken), onMessage(text) and onStatus(status).
function Connection.new(opts)
    return setmetatable({ url = opts.url, token = opts.token, onMessage = opts.onMessage, onStatus = opts.onStatus,
        ws = nil, retry = nil, stopped = false, status = "disconnected", heard = false, problem = nil }, Connection)
end

-- Logs a problem unless it is the one logged last.
function Connection:report(problem)
    if problem == self.problem then return end
    self.problem = problem
    Util.log(problem)
end

function Connection:setStatus(status)
    if self.status == status then return end
    self.status = status
    self.onStatus(status)
end

-- Reads the local token and connects. Without a token it tries again
-- after the usual pause.
function Connection:open()
    if self.stopped then return end
    self.retry = nil
    local token, err = self.token:read()
    if not token then
        self:report(err .. ". The hub writes it on its first start and kobodraw-hub token prints it."
            .. " Trying again every " .. RECONNECT_SECONDS .. " seconds.")
        self:scheduleRetry()
        return
    end
    self:setStatus("connecting")
    self.heard = false
    local ws
    ws = hs.websocket.new(self.url, function(kind, message)
        if ws ~= self.ws then return end
        self:handle(kind, message, token)
    end)
    self.ws = ws
end

-- Handles one websocket event. The auth frame with token goes out first on
-- open, before anything else is sent. A socket the hub closes before it
-- sent anything most likely carried a token the hub does not use.
function Connection:handle(kind, message, token)
    if kind == "received" then
        self.heard = true
        self.problem = nil
        self.onMessage(message)
        return
    end
    if kind == "open" then
        self.ws:send(hs.json.encode({ t = "auth", token = token }), false)
        self:setStatus("connected")
        return
    end
    if kind ~= "closed" and kind ~= "fail" then return end
    if self.status == "connected" and not self.heard then
        self:report("the hub closed the connection before sending anything. The local token in "
            .. self.token:path() .. " may not be the one the hub uses.")
    end
    self.ws = nil
    self:setStatus("disconnected")
    self:scheduleRetry()
end

function Connection:scheduleRetry()
    if self.stopped or self.retry then return end
    self.retry = hs.timer.doAfter(RECONNECT_SECONDS, function() self:open() end)
end

-- Sends a message table as JSON. Returns false when not connected.
function Connection:send(message)
    if not self.ws or self.status ~= "connected" then return false end
    self.ws:send(hs.json.encode(message), false)
    return true
end

function Connection:close()
    self.stopped = true
    if self.retry then self.retry:stop() end
    self.retry = nil
    local ws = self.ws
    self.ws = nil
    if ws then ws:close() end
    self:setStatus("disconnected")
end

return Connection
