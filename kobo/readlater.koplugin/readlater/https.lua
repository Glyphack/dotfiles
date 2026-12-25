--[[
A small HTTPS client for the server (server.lua), pairing (pair.lua) and the
pictures of articles. Only https, and always with the server checked before
the request is sent (tls.lua). It blocks: the caller shows a message first.
]]

local Tls = require("readlater.tls")
local socket = require("socket")

local Https = {}

-- Seconds one socket step may wait, and the connection to a pinned server:
-- that one is on the network at home and answers at once or is not there.
Https.TIMEOUT = 20
Https.NEAR_TIMEOUT = 2
-- Bytes read at a time.
Https.BLOCK = 16384
Https.MAX_REDIRECTS = 5
Https.MAX_HEADERS = 100
-- Bytes of the body of a failed answer that are read: the server explains
-- there what it refused.
Https.ERROR_BODY_BYTES = 64 * 1024

local REDIRECTS = { [301] = true, [302] = true, [303] = true, [307] = true, [308] = true }
-- Answers that never have a body, whatever their headers say.
local NO_BODY = { [204] = true, [205] = true, [304] = true }

local function failure(kind, err)
    return { ok = false, kind = kind, error = tostring(err) }
end

-- Ends the request under way (Https.request catches it).
local function fail(kind, err)
    error(failure(kind, err), 0)
end

-- { host, port, path } of an https URL, or nil. One with a user name in it is
-- none.
local function parse_url(url)
    local authority, path = url:match("^[hH][tT][tT][pP][sS]://([^/?#]+)([^#]*)")
    local host, port = (authority or ""):match("^([%w%.%-]+):?(%d*)$")
    if not host or url:find("[%c%s]") then
        return nil
    end
    return { host = host:lower(), port = tonumber(port) or 443, path = path:sub(1, 1) == "/" and path or "/" .. path }
end

local function host_and_port(target)
    return target.port ~= 443 and target.host .. ":" .. target.port or target.host
end

-- One request on one connection. Whatever goes wrong ends it with fail().
local Connection = {}
Connection.__index = Connection

-- Seconds the next step may wait. Ends the request when its time is up.
function Connection:time_left()
    local left = self.deadline_at - socket.gettime()
    if left <= 0 then
        fail("timeout", "took too long")
    end
    return math.min(Https.TIMEOUT, left)
end

function Connection:open(target, pin)
    -- Not socket.dns.toip, which fails for an address that has no name.
    self.tcp = socket.tcp4()
    self.tcp:settimeout(math.min(pin and Https.NEAR_TIMEOUT or Https.TIMEOUT, self:time_left()))
    local ok, err = self.tcp:connect(target.host, target.port)
    if not ok then
        fail(err == "timeout" and "timeout" or "connect", err)
    end
    local conn, kind, why, made = Tls.wrap(self.tcp, target.host, self:time_left(), pin)
    self.conn = conn or made
    if not conn then
        fail(kind, why)
    end
    self.fingerprint = kind
end

function Connection:close()
    if self.conn then
        Tls.close(self.conn, self.tcp)
    elseif self.tcp then
        self.tcp:close()
    end
end

function Connection:send(target, opts)
    local headers = {
        Host = host_and_port(target),
        ["User-Agent"] = "koreader-read-later",
        Accept = "*/*",
        ["Accept-Encoding"] = "identity",
        Connection = "close",
        ["Content-Length"] = opts.body and #opts.body,
    }
    for name, value in pairs(opts.headers or {}) do
        headers[name] = value
    end
    local lines = { (opts.method or "GET") .. " " .. target.path .. " HTTP/1.1" }
    for name, value in pairs(headers) do
        lines[#lines + 1] = name .. ": " .. value
    end
    local ok, err = self.conn:send(table.concat(lines, "\r\n") .. "\r\n\r\n" .. (opts.body or ""))
    if not ok then
        fail(Tls.io_kind(err), err)
    end
end

function Connection:line()
    self.conn:settimeout(self:time_left())
    local line, err = self.conn:receive("*l")
    if not line then
        fail(Tls.io_kind(err), err)
    end
    return (line:gsub("\r$", ""))
end

-- The status and the headers, by their name in lower case.
function Connection:head()
    local status = tonumber(self:line():match("^HTTP/1%.[01] (%d%d%d)")) or fail("bad_reply", "not an HTTP answer")
    local headers = {}
    for _ = 1, Https.MAX_HEADERS do
        local line = self:line()
        if line == "" then
            return status, headers
        end
        local name, value = line:match("^([^:%s]+):%s*(.-)%s*$")
        if name then
            headers[name:lower()] = value
        end
    end
    fail("bad_reply", "too many header lines")
end

-- Reads n bytes of the body, or with n nil all until the server closes the
-- connection.
function Connection:read(n)
    while not n or n > 0 do
        self.conn:settimeout(self:time_left())
        local data, err, partial = self.conn:receive(math.min(n or Https.BLOCK, Https.BLOCK))
        local got = data or partial or ""
        n = n and n - #got
        self.bytes = self.bytes + #got
        if self.bytes > self.max_bytes then
            fail("too_large", "more than " .. self.max_bytes .. " bytes")
        end
        self.parts[#self.parts + 1] = got
        if not data then
            if err ~= "closed" or (n and n > 0) then
                fail(Tls.io_kind(err), err)
            end
            return
        end
    end
end

function Connection:body(headers)
    if (headers["transfer-encoding"] or ""):lower():find("chunked", 1, true) then
        while true do
            local size = tonumber(self:line():match("^%x+") or "", 16)
            if not size then
                fail("bad_reply", "bad chunk size")
            elseif size == 0 then
                return
            end
            self:read(size)
            self:line()
        end
    end
    local length = tonumber(headers["content-length"])
    if length and length > self.max_bytes then
        fail("too_large", length .. " bytes, more than " .. self.max_bytes)
    end
    self:read(length)
end

-- Sends the request and reads the answer, as Https.request returns it.
function Connection:exchange(target, opts)
    self:open(target, opts.pin)
    self:send(target, opts)
    local status, headers
    repeat -- An answer 1xx comes before the real one.
        status, headers = self:head()
    until status >= 200
    local ok = status < 300
    if ok and not NO_BODY[status] then
        self:body(headers)
    elseif not NO_BODY[status] and not REDIRECTS[status] then
        -- As much as there is: the status is what counts.
        self.max_bytes = Https.ERROR_BODY_BYTES
        pcall(self.body, self, headers)
    end
    return { ok = ok, kind = not ok and "status" or nil, error = not ok and "HTTP " .. status or nil,
        status = status, headers = headers, body = table.concat(self.parts), fingerprint = self.fingerprint }
end

--[[
Sends a request. opts:
  method     GET (default) or POST
  url        an https URL
  headers    extra request headers { name = value }
  body       the request body, a string
  max_bytes  the largest body taken
  follow     true to follow redirects, to any https URL. Without it a redirect
             is a failure, so a secret never goes where the caller did not say
  pin          as for Tls.wrap
  deadline   seconds for everything, redirects included
Returns { ok = true, status, headers, body, fingerprint } for an answer 2xx,
else { ok = false, kind, error }. kind is one of refused (not an https URL),
redirects, connect, timeout, tls, cert, hostname, lost, bad_reply,
too_large, bug, or status for any other answer, which then has the fields of a
good one too.
]]
function Https.request(opts)
    local deadline_at = socket.gettime() + opts.deadline
    local url = opts.url
    for _ = 0, Https.MAX_REDIRECTS do
        local target = parse_url(url)
        if not target then
            return failure("refused", "not an https address")
        end
        local connection = setmetatable({ deadline_at = deadline_at, max_bytes = opts.max_bytes, bytes = 0, parts = {} },
            Connection)
        local ok, answer = pcall(connection.exchange, connection, target, opts)
        pcall(connection.close, connection)
        if not ok then
            return type(answer) == "table" and answer or failure("bug", answer)
        elseif not REDIRECTS[answer.status] then
            return answer
        elseif not opts.follow then
            return failure("redirects", "a redirect is not followed")
        end
        -- A full address, or one on the same host.
        url = answer.headers.location or ""
        if url:match("^//") then
            url = "https:" .. url
        elseif url:match("^/") then
            url = "https://" .. host_and_port(target) .. url
        end
    end
    return failure("redirects", "too many redirects")
end

return Https
