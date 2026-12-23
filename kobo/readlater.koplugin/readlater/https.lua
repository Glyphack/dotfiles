--[[
A small HTTPS client: GET and POST with headers and a body for the server
(server.lua), pairing (pair.lua) and the pictures of articles.

Only https URLs are fetched, over TLS with the certificate chain and the
host name checked before the request is sent (verified_tls.lua). There is
no plain HTTP and no way to turn the checks off. The one server without a
chain, the reading server on the owner's computer, is checked by the
certificate itself, kept at pairing (opts.pin). A GET follows redirects
only to URLs the caller's allow() accepts, at most MAX_REDIRECTS hops;
any other method fails on a redirect, so a request with a body or a
token is never sent on somewhere the caller did not name. Every socket
step waits at most TIMEOUT seconds, the whole request with its redirects
at most `deadline` seconds, and a body larger than max_bytes is refused
(before reading when the server announces its size, else as soon as it
passes the limit).

Any 2xx answer is a success. Any other final answer is a failure of kind
status that carries the answer's headers and the start of its body
(ERROR_BODY_BYTES at most): the server explains there what it refused.

The method, header names and header values are checked before anything
is sent: a control character in any of them (a CR or LF would start a
new header line) is refused as a bug. The headers this client writes
itself (Host, Content-Length and the rest of REQUEST_HEADERS) cannot be
given again.

Blocking: the caller shows a message first. LuaSocket and LuaSec come in
as a `net` table { socket, ssl }, so tests can pass fakes.

The same client as kobo-draw's https_get.lua, with methods,
headers and bodies added.
]]

local Tls = require("readlater.tls")
local VerifiedTls = require("readlater.verified_tls")

local Https = {}

-- Seconds any one socket step may wait.
Https.TIMEOUT = 20
-- Seconds the connection to a pinned server may take.
Https.NEAR_TIMEOUT = 4
-- Bytes read at a time.
Https.BLOCK = 16384
-- Redirects followed at most.
Https.MAX_REDIRECTS = 5
-- Header lines and the length of a status or header line taken at most.
Https.MAX_HEADERS = 100
Https.MAX_LINE = 8192
-- Bytes of the body of a failed answer kept for the caller.
Https.ERROR_BODY_BYTES = 64 * 1024
-- A generic name: nothing about the device or its owner is sent.
Https.USER_AGENT = "koreader-read-later"

-- The methods a request may use.
Https.METHODS = { GET = true, POST = true }

-- The headers this client writes itself, lowercased; opts.headers may
-- not hold them (Accept comes from opts.accept).
Https.REQUEST_HEADERS = {
    host = true,
    ["user-agent"] = true,
    accept = true,
    ["accept-encoding"] = true,
    connection = true,
    ["content-length"] = true,
    ["transfer-encoding"] = true,
}

local REDIRECTS = { [301] = true, [302] = true, [303] = true, [307] = true, [308] = true }
-- Answers that never have a body, whatever their headers say.
local NO_BODY = { [204] = true, [205] = true, [304] = true }

-- A failure: the fields with ok = false and the kind.
local function failure(kind, fields)
    fields = fields or {}
    fields.ok = false
    fields.kind = kind
    return fields
end

--[[
Splits an https URL into { host, port, path }. Returns nil and the reason
for anything else: another scheme (plain http included), a user name in
it, spaces or control characters, no host.
]]
function Https.parse_url(url)
    if type(url) ~= "string" or url == "" then
        return nil, "no URL"
    end
    if url:find("[%c%s]") then
        return nil, "the URL has spaces or control characters"
    end
    local scheme, rest = url:match("^(%a[%w+.%-]*)://(.*)$")
    if not scheme then
        return nil, "not a full URL"
    end
    if scheme:lower() ~= "https" then
        return nil, scheme:lower() .. " is not https"
    end
    local authority, path = rest:match("^([^/?#]*)(.*)$")
    path = path:gsub("#.*$", "")
    if authority:find("@", 1, true) then
        return nil, "the URL has a user name"
    end
    local host, port = authority, nil
    local h, p = authority:match("^(.*):(%d*)$")
    if h then
        host, port = h, tonumber(p)
        if not port or port < 1 or port > 65535 then
            return nil, "bad port"
        end
    end
    if host == "" or not host:match("^[%w%.%-]+$") then
        return nil, "bad host"
    end
    if path == "" then
        path = "/"
    elseif path:sub(1, 1) == "?" then
        path = "/" .. path
    end
    return { host = host:lower(), port = port or 443, path = path }
end

-- The URL a Location header points to: an absolute URL as it is, one
-- that starts with / on the same host. nil for anything else.
function Https.resolve_location(base, location)
    if type(location) ~= "string" or location == "" then
        return nil
    end
    if location:match("^%a[%w+.%-]*://") then
        return location
    end
    if location:sub(1, 2) == "//" then
        return "https:" .. location
    end
    if location:sub(1, 1) == "/" then
        local port = base.port ~= 443 and (":" .. base.port) or ""
        return "https://" .. base.host .. port .. location
    end
    return nil
end

--[[
The extra header lines of opts.headers, sorted by name, or nil and why:
a name that is not an HTTP token, a value with a control character, a
header this client writes itself, or one given twice in other case.
]]
local function header_lines(headers)
    if headers == nil then
        return {}
    end
    if type(headers) ~= "table" then
        return nil, "headers is not a table"
    end
    local names, seen = {}, {}
    for name, value in pairs(headers) do
        if type(name) ~= "string" or not name:match("^[%w!#$%%&'*+.^_`|~-]+$") then
            return nil, "a header name that is not one: " .. string.format("%q", tostring(name))
        end
        local lower = name:lower()
        if Https.REQUEST_HEADERS[lower] then
            return nil, "the header " .. name .. " is written by the client"
        end
        if seen[lower] then
            return nil, "the header " .. name .. " is given twice"
        end
        seen[lower] = true
        if type(value) ~= "string" and type(value) ~= "number" then
            return nil, "the header " .. name .. " has no text value"
        end
        if tostring(value):find("%c") then
            return nil, "the header " .. name .. " has a control character"
        end
        names[#names + 1] = name
    end
    table.sort(names)
    local lines = {}
    for i, name in ipairs(names) do
        lines[i] = name .. ": " .. tostring(headers[name])
    end
    return lines
end

--[[
One request on one connection: connect, check TLS, send, read the status
and the headers, then the body when asked. Fails by raising a failure.
]]
local Request = {}
Request.__index = Request

-- Raised inside a request when the body of a failed answer reached
-- ERROR_BODY_BYTES: the rest is not read.
local FULL = {}

-- Raises a failure of `kind` with the error text, the URL and the fields
-- in `extra`.
function Request:fail(kind, err, extra)
    extra = extra or {}
    extra.error = err
    extra.url = self.url
    error(failure(kind, extra), 0)
end

function Request:check_deadline()
    if self.deadline_at and self.clock() > self.deadline_at then
        self:fail("timeout", "took longer than " .. self.deadline .. " seconds")
    end
end

function Request:connect()
    local socket = self.net.socket
    local ip, rerr = Tls.resolve(socket, self.target.host)
    if not ip then
        self:fail("resolve", tostring(rerr))
    end
    self:check_deadline()
    local tcp, terr = socket.tcp()
    if not tcp then
        self:fail("connect", tostring(terr))
    end
    self.tcp = tcp
    -- A pinned server is on the network at home: it answers at once or it
    -- is not there.
    tcp:settimeout(self.pin and Https.NEAR_TIMEOUT or Https.TIMEOUT)
    local ok, err = tcp:connect(ip, self.target.port)
    tcp:settimeout(Https.TIMEOUT)
    if not ok then
        self:fail(err == "timeout" and "timeout" or "connect", tostring(err))
    end
    local conn, kind, werr, made
    if self.pin then
        conn, kind, werr, made = VerifiedTls.wrap_pinned(self.net, tcp, self.pin, Https.TIMEOUT)
        self.fingerprint = conn and kind
    else
        conn, kind, werr, made = VerifiedTls.wrap(self.net, tcp, self.target.host, self.cafile, Https.TIMEOUT)
    end
    self.conn = conn or made
    if not conn then
        self:fail(kind, werr)
    end
end

function Request:close()
    local conn, tcp = self.conn, self.tcp
    self.conn, self.tcp = nil, nil
    if conn then
        Tls.close(conn, tcp)
    elseif tcp then
        pcall(tcp.close, tcp)
    end
end

function Request:send_request()
    local t = self.target
    local host = t.port ~= 443 and (t.host .. ":" .. t.port) or t.host
    local lines = {
        self.method .. " " .. t.path .. " HTTP/1.1",
        "Host: " .. host,
        "User-Agent: " .. Https.USER_AGENT,
        "Accept: " .. (self.accept or "*/*"),
        "Accept-Encoding: identity",
        "Connection: close",
    }
    for _, line in ipairs(self.extra_lines) do
        lines[#lines + 1] = line
    end
    -- A GET without a body says nothing about one; every other request
    -- says its length, also 0, as servers expect for POST.
    if self.body or self.method ~= "GET" then
        lines[#lines + 1] = "Content-Length: " .. #(self.body or "")
    end
    local data = table.concat(lines, "\r\n") .. "\r\n\r\n" .. (self.body or "")
    local ok, err = self.conn:send(data)
    if not ok then
        self:fail(Tls.io_kind(err), tostring(err))
    end
end

function Request:line()
    local line, err = self.conn:receive("*l")
    if not line then
        self:fail(Tls.io_kind(err), tostring(err))
    end
    if #line > Https.MAX_LINE then
        self:fail("bad_reply", "a line of the answer is too long")
    end
    self:check_deadline()
    return (line:gsub("\r$", ""))
end

-- Reads the status line and the headers. Interim 1xx answers are
-- skipped.
function Request:read_head()
    for _ = 1, 5 do
        local status_line = self:line()
        local code = status_line:match("^HTTP/1%.[01] (%d%d%d)")
        if not code then
            self:fail("bad_reply", "not an HTTP answer")
        end
        local headers = {}
        for i = 1, Https.MAX_HEADERS + 1 do
            local line = self:line()
            if line == "" then
                break
            end
            if i > Https.MAX_HEADERS then
                self:fail("bad_reply", "too many header lines")
            end
            local name, value = line:match("^([^:%s]+):%s*(.-)%s*$")
            if not name then
                self:fail("bad_reply", "a header line is not one")
            end
            name = name:lower()
            headers[name] = headers[name] and (headers[name] .. ", " .. value) or value
        end
        code = tonumber(code)
        if code >= 200 then
            return code, headers
        end
    end
    self:fail("bad_reply", "no final answer")
end

-- Hands a piece of the body on, counting it against the limit. For the
-- body of a failed answer (self.truncate) the limit cuts it short
-- instead of failing.
function Request:take(chunk)
    if self.truncate and self.bytes + #chunk > self.max_bytes then
        self.parts[#self.parts + 1] = chunk:sub(1, self.max_bytes - self.bytes)
        self.bytes = self.max_bytes
        error(FULL, 0)
    end
    self.bytes = self.bytes + #chunk
    if self.bytes > self.max_bytes then
        self:fail("too_large", "more than " .. self.max_bytes .. " bytes", { limit = self.max_bytes })
    end
    self.parts[#self.parts + 1] = chunk
    self:check_deadline()
end

-- Reads and takes n bytes, or with n nil everything until the server
-- closes the connection.
function Request:read(n)
    local left = n
    while not left or left > 0 do
        local data, err, partial = self.conn:receive(left and math.min(left, Https.BLOCK) or Https.BLOCK)
        local got = data or partial
        if got and #got > 0 then
            left = left and left - #got
            self:take(got)
        end
        if not data then
            if err ~= "closed" then
                self:fail(Tls.io_kind(err), tostring(err))
            elseif left then
                self:fail("lost", "the connection closed " .. left .. " bytes early")
            end
            return
        end
    end
end

function Request:read_chunked()
    while true do
        local size_line = self:line()
        local hex = size_line:match("^(%x+)%s*;?.*$")
        local size = hex and #hex <= 8 and tonumber(hex, 16)
        if not size then
            self:fail("bad_reply", "bad chunk size")
        end
        if size == 0 then
            -- Trailer lines, up to the empty one.
            for _ = 1, Https.MAX_HEADERS do
                if self:line() == "" then
                    return
                end
            end
            self:fail("bad_reply", "too many trailer lines")
        end
        self:read(size)
        if self:line() ~= "" then
            self:fail("bad_reply", "a chunk does not end where it should")
        end
    end
end

function Request:read_body(headers)
    local te = headers["transfer-encoding"]
    if te and te:lower():find("chunked", 1, true) then
        self:read_chunked()
        return
    end
    local length = headers["content-length"]
    if length then
        local n = length:match("^%d+$") and tonumber(length)
        if not n then
            self:fail("bad_reply", "bad content length")
        end
        if n > self.max_bytes and not self.truncate then
            self:fail("too_large", n .. " bytes, more than " .. self.max_bytes, { size = n, limit = self.max_bytes })
        end
    end
    self:read(tonumber(length))
end

-- Reads the body of a failed answer, at most ERROR_BODY_BYTES, into
-- self.parts. Reading it is best effort: whatever went wrong on the way,
-- the answer's status is what the caller hears, with the body read so
-- far.
function Request:read_error_body(headers)
    self.truncate = true
    self.max_bytes = Https.ERROR_BODY_BYTES
    local ok, err = pcall(self.read_body, self, headers)
    if not ok and err ~= FULL and not (type(err) == "table" and err.kind) then
        error(err, 0)
    end
end

-- Runs one request. Returns status and headers, having read the body of
-- a 2xx answer (as asked) and of a failed one (into self.parts); a
-- redirect's body is not read.
function Request:run()
    self:connect()
    self:send_request()
    local status, headers = self:read_head()
    if NO_BODY[status] or REDIRECTS[status] then
        return status, headers
    end
    if status >= 200 and status < 300 then
        self:read_body(headers)
    else
        self:read_error_body(headers)
    end
    return status, headers
end

--[[
Sends a request. opts:
  net        { socket, ssl }
  method     GET (default) or POST
  url        an https URL
  headers    extra request headers { name = value }, for example
             Authorization and Content-Type
  body       the request body, a string, sent with its Content-Length
  allow(target)  true when the URL, as parse_url splits it, may be
             fetched, else false and the reason; asked for the first URL
             and, for a GET, every redirect (required)
  max_bytes  the largest body of a 2xx answer taken (required)
  accept     the Accept header (default */*)
  cafile     CA bundle (default VerifiedTls.find_cafile)
  pin        for a server with a certificate of its own (the reading server
             on the owner's computer): the SHA-256 of that certificate, 64
             hex characters. The request goes to that certificate and to no
             other, whatever name or address it has, and no authority is
             asked. true takes any certificate, for the first request of
             pairing only, which sends no secret. The result says which one
             it was (fingerprint). A redirect is not followed.
  deadline   seconds for everything, redirects included (default none)
Returns { ok = true, status (any 2xx), headers, body (""
for 204), url (the last one) }, or { ok = false, kind, error, url,
status, headers, body }. kind is one of no_tls, no_ca, refused (allow()
said no or the URL is not https), redirects (too many, without a usable
Location, or a redirect of a request other than GET), resolve, connect,
timeout, tls, cert, hostname, lost, bad_reply, too_large, status
(a final answer other than 2xx; status, headers and body, at most
ERROR_BODY_BYTES of it, say which), or bug for an error in this code or a
bad call: without allow or max_bytes, another method, a header or a body
that cannot be sent.
]]
function Https.request(opts)
    if not (opts.allow and opts.max_bytes) then
        return failure("bug", { error = "Https.request needs allow and max_bytes", url = opts.url })
    end
    local method = opts.method or "GET"
    if not Https.METHODS[method] then
        return failure("bug", { error = "the method " .. string.format("%q", tostring(method)) .. " is not one this client sends", url = opts.url })
    end
    local extra_lines, herr = header_lines(opts.headers)
    if not extra_lines then
        return failure("bug", { error = herr, url = opts.url })
    end
    if opts.body ~= nil and type(opts.body) ~= "string" then
        return failure("bug", { error = "the body is not a string", url = opts.url })
    end
    if opts.accept ~= nil and (type(opts.accept) ~= "string" or opts.accept:find("%c")) then
        return failure("bug", { error = "the Accept header has a control character", url = opts.url })
    end
    local net = opts.net
    if not (net and net.socket and net.ssl and net.ssl.wrap) then
        return failure("no_tls")
    end
    local pin = opts.pin
    if pin ~= nil and pin ~= true and Tls.normalize_fingerprint(pin) ~= pin then
        return failure("bug", { error = "the pin is not a certificate fingerprint", url = opts.url })
    end
    local cafile = not pin and (opts.cafile or VerifiedTls.find_cafile(net.ssl))
    if not pin and not cafile then
        return failure("no_ca")
    end
    local clock = net.socket.gettime or os.time
    local deadline_at = opts.deadline and (clock() + opts.deadline) or nil
    local url = opts.url
    local hops = 0
    while true do
        local target, why = Https.parse_url(url)
        if not target then
            return failure("refused", { error = why, url = url })
        end
        local allowed, reason = opts.allow(target)
        if not allowed then
            return failure("refused", { error = reason or "not allowed", url = url })
        end
        local req = setmetatable({
            net = net,
            url = url,
            target = target,
            method = method,
            extra_lines = extra_lines,
            body = opts.body,
            cafile = cafile,
            pin = pin,
            deadline = opts.deadline,
            deadline_at = deadline_at,
            clock = clock,
            accept = opts.accept,
            max_bytes = opts.max_bytes,
            bytes = 0,
            parts = {},
        }, Request)
        local ok, status, headers = pcall(req.run, req)
        req:close()
        if not ok then
            local err = status
            if type(err) == "table" and err.kind then
                return err
            end
            return failure("bug", { error = tostring(err), url = url })
        end
        if REDIRECTS[status] then
            if method ~= "GET" or pin then
                return failure("redirects", { error = "a redirect of a " .. method .. " is not followed",
                    url = url, status = status, headers = headers })
            end
            local next_url = Https.resolve_location(target, headers.location)
            if not next_url then
                return failure("redirects", { error = "a redirect without a usable Location", url = url, status = status })
            end
            hops = hops + 1
            if hops > Https.MAX_REDIRECTS then
                return failure("redirects", { error = "more than " .. Https.MAX_REDIRECTS .. " redirects", url = url, status = status })
            end
            url = next_url
        elseif status < 200 or status >= 300 then
            return failure("status", { error = "HTTP " .. status, status = status, headers = headers,
                body = table.concat(req.parts), url = url })
        else
            return {
                ok = true,
                status = status,
                headers = headers,
                body = table.concat(req.parts),
                url = url,
                fingerprint = req.fingerprint,
            }
        end
    end
end

return Https
