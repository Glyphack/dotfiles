local bit = require("bit")
local http = require("socket.http")
local json = require("rapidjson")
local ltn12 = require("ltn12")
local sha2 = require("ffi/sha2")
local socket = require("socket")
local ssl = require("ssl")
local time = require("ui/time")

local Highlights = require("readlater.highlights")
local Library = require("readlater.library")

local Server = {}
Server.__index = Server

Server.PORT = 7323
local MAX_ANSWER = 64 * 1024 * 1024
local STEP = 20
local NEAR = 2

-- The clock may be set meanwhile.
function Server.now()
    return time.to_number(time.boottime_or_monotonic())
end

-- LuaSec does not look at names.
local function is_for(cert, host)
    local wildcard = host:gsub("^[^.]+", "*")
    for _, name in ipairs((cert:extensions()["2.5.29.17"] or {}).dNSName or {}) do
        name = name:lower()
        if name == host:lower() or name == wildcard:lower() then
            return true
        end
    end
end

-- pin is the fingerprint of the one certificate to accept, or true for any (the first
-- request of pairing). Without it the authorities and the host name decide.
local function checked_tls(pin, ends_at, seen)
    local connection = { conn = socket.tcp4() }
    local function wait(most)
        local left = ends_at - Server.now()
        connection.conn:settimeout(math.max(0, math.min(most, left)))
        return left > 0
    end
    function connection:settimeout()
        return true
    end
    function connection:connect(host, port)
        wait(pin and NEAR or STEP)
        local ok, err = self.conn:connect(host, port)
        if not ok then
            return nil, err
        end
        self.conn:setoption("tcp-nodelay", true)
        self.conn = ssl.wrap(self.conn, {
            mode = "client", protocol = "any", options = { "all", "no_sslv2", "no_sslv3", "no_tlsv1", pin and "no_tlsv1_1" },
            verify = pin and "none" or "peer", cafile = not pin and "data/ca-bundle.crt" or nil,
        })
        if not pin then
            self.conn:sni(host)
        end
        wait(STEP)
        ok, err = self.conn:dohandshake()
        if not ok then
            return nil, err
        end
        local cert = self.conn:getpeercertificate()
        seen.fingerprint = cert:digest("sha256"):lower()
        if pin == true or pin == seen.fingerprint or not pin and is_for(cert, host) then
            return true
        end
        seen.is_stranger = true
        return nil, "another certificate"
    end
    function connection:send(...)
        if not wait(STEP) then
            return nil, "timeout"
        end
        return self.conn:send(...)
    end
    function connection:receive(...)
        if not wait(STEP) then
            return nil, "timeout"
        end
        return self.conn:receive(...)
    end
    function connection:close()
        return self.conn:close()
    end
    return connection
end

-- No redirects with a pin, so the secret never goes anywhere else.
function Server.request(opts)
    local answer, parts, size = {}, {}, 0
    local ends_at = Server.now() + opts.seconds
    local headers = opts.headers or {}
    headers["content-length"] = opts.body and #opts.body
    local _, status, got = http.request{
        method = opts.method,
        url = opts.url,
        headers = headers,
        source = opts.body and ltn12.source.string(opts.body),
        sink = function(chunk)
            size = size + #(chunk or "")
            if size > opts.max_bytes then
                return nil, "the answer is too large"
            end
            parts[#parts + 1] = chunk
            return true
        end,
        redirect = not opts.pin,
        create = function() return checked_tls(opts.pin, ends_at, answer) end,
    }
    if got then
        answer.status, answer.headers, answer.body = status, got, table.concat(parts)
    else
        -- The client says 408 itself when nothing comes.
        answer.error = status == 408 and "timeout" or tostring(status)
    end
    return answer
end

function Server.picture(url, max_bytes)
    local ok, r = pcall(Server.request, { url = url, max_bytes = max_bytes, seconds = 30 })
    return ok and r.status == 200 and r.body or nil
end

function Server.new(seconds)
    return setmetatable({ ends_at = seconds and Server.now() + seconds }, Server)
end

function Server:ask(method, path, body, etag)
    self.asked = self.asked or Server.computer()
    local computer = self.asked
    local r = Server.request{
        method = method,
        url = computer.base .. path,
        headers = { authorization = "Bearer " .. computer.secret, ["if-none-match"] = etag,
            ["content-type"] = body and "application/json" },
        body = body and json.encode(body),
        max_bytes = MAX_ANSWER,
        seconds = self.ends_at and self.ends_at - Server.now() or 60,
        pin = computer.pin,
    }
    if r.status == 200 or r.status == 304 then
        return r
    elseif not r.status then
        return nil, { kind = r.is_stranger and "cert" or "unreachable", error = r.error }
    elseif r.status == 401 then
        return nil, { kind = "secret", error = computer.name }
    end
    local said = r.body:sub(1, 300)
    if r.status == 400 then
        return nil, { kind = "rejected", error = said }
    end
    return nil, { kind = "status", error = "HTTP " .. r.status .. " " .. said }
end

local function kept_inbox()
    local file = io.open(Library.path("api-inbox"), "rb")
    if file then
        local etag, body = file:read("*l", "*a")
        file:close()
        return etag, body
    end
end

local function keep_inbox(etag, body)
    local path = Library.path("api-inbox")
    local file = io.open(path .. ".tmp", "wb")
    if file then
        local written = file:write(etag, "\n", body)
        if file:close() and written then
            os.rename(path .. ".tmp", path)
        end
    end
end

function Server:inbox()
    local etag, body = kept_inbox()
    local r, failure = self:ask("GET", "/inbox", nil, etag)
    if not r then
        return nil, failure
    end
    local is_kept = r.status == 304
    local doc, err = json.decode(is_kept and body or r.body)
    if type(doc) ~= "table" or not doc.articles then
        os.remove(Library.path("api-inbox"))
        return nil, { kind = "bad_reply", error = tostring(err) }
    end
    if not is_kept then
        keep_inbox(r.headers.etag, r.body)
    end
    for _, article in ipairs(doc.articles) do
        article.id = article.url
        for _, h in ipairs(article.highlights) do
            h.id = Server.highlight_id(article.id, h.text, h.context)
        end
    end
    return doc.articles
end

function Server.message(kind, article, body, at)
    return { kind = kind, article = article, body = body, at = os.date("!%Y-%m-%dT%H:%M:%SZ", at) }
end

function Server:post(messages)
    local r, failure = self:ask("POST", "/messages", messages)
    return r ~= nil, failure
end

-- FNV-1a: a name for a text, no secret.
function Server.hash(text)
    local h = 0xcbf29ce484222325ULL
    for i = 1, #text do
        h = bit.bxor(h, text:byte(i)) * 0x100000001b3ULL
    end
    return bit.tohex(h)
end

function Server.highlight_id(article, text, context)
    return Server.hash(table.concat({ article, Highlights.normalize(text), Highlights.normalize(context) }, "\0"))
end

Server.TARGETS = { "255.255.255.255" }
-- Wi-Fi loses datagrams, so the call goes out three times.
local LISTEN = 2
local SENDS = { 0, 0.5, 1 }

local function random_bytes(n)
    local file = assert(io.open("/dev/urandom", "rb"))
    local data = file:read(n)
    file:close()
    return data
end

-- Anyone on the network can answer, so this is only a hint: the certificate decides.
function Server.find(good)
    local udp = socket.udp4()
    udp:setsockname("*", 0)
    udp:setoption("broadcast", true)
    udp:settimeout(0.1)
    local nonce = sha2.bin_to_hex(random_bytes(8))
    local found, others = nil, false
    local started, sent = Server.now(), 0
    while not found and Server.now() - started < LISTEN do
        if SENDS[sent + 1] and Server.now() - started >= SENDS[sent + 1] then
            sent = sent + 1
            for _, target in ipairs(Server.TARGETS) do
                udp:sendto(string.format('{"t":"reading_find","n":"%s"}', nonce), target, Server.PORT)
            end
        end
        local data, ip = udp:receivefrom(512)
        local answer = data and json.decode(data)
        if type(answer) == "table" and answer.t == "reading_server" and answer.n == nonce then
            answer = { base = "https://" .. ip .. ":" .. Server.PORT, fingerprint = answer.fp, open = answer.pair }
            found = good(answer) and answer
            others = true
        end
    end
    udp:close()
    return found, others
end

-- Some networks drop the call: then the one that answered last, where it was.
function Server.computer()
    local settings = Library.settings()
    local computers = settings:get("computers")
    local computer
    local found = Server.find(function(answer)
        for _, paired in ipairs(computers) do
            if paired.pin == answer.fingerprint then
                computer = paired
                return true
            end
        end
    end)
    if found and (computer ~= computers[1] or computer.base ~= found.base) then
        computer.base = found.base
        settings:replace_computer(computer.pin, computer)
    end
    return computer or computers[1]
end

-- Crockford's base32: no I, L, O or U.
local ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

function Server.base_of(text)
    local host, port = text:gsub("^%s*[hH][tT][tT][pP][sS]://", ""):match("^%s*([%w%.%-]+):?(%d*)/?%s*$")
    return host and "https://" .. host:lower() .. ":" .. (tonumber(port) or Server.PORT)
end

local function post_pair(base, path, body, pin)
    local r = Server.request{
        method = "POST",
        url = base .. path,
        headers = { ["content-type"] = "application/json" },
        body = json.encode(body),
        max_bytes = 4096,
        seconds = 15,
        pin = pin,
    }
    local answer = json.decode(r.body or "")
    return r, type(answer) == "table" and answer or {}
end

function Server.start_pairing(base, name)
    local session = {
        base = base,
        nonce = sha2.bin_to_hex(random_bytes(16)),
        code = random_bytes(16):gsub(".", function(c)
            local i = c:byte() % 32 + 1
            return ALPHABET:sub(i, i)
        end),
    }
    -- Any certificate: this request holds no secret, and what follows goes to the one seen
    -- here.
    local r, answer = post_pair(base, "/pair", { name = name, nonce = session.nonce }, true)
    if r.status ~= 200 then
        return nil, r.status == 403 and "closed" or r.error or "HTTP " .. r.status
    end
    session.fingerprint, session.server_nonce = r.fingerprint, tostring(answer.nonce)
    return session
end

-- Covers the certificate this device saw. Somebody in between has another one, so it never
-- fits, and the code itself is never sent.
local function proof(role, session)
    return sha2.hmac(sha2.sha256, session.code, "read-later pair " .. role .. "\n" .. session.fingerprint
        .. "\n" .. session.nonce .. "\n" .. session.server_nonce):lower()
end

function Server.poll_pairing(session)
    local r, answer = post_pair(session.base, "/pair/result",
        { nonce = session.nonce, proof = proof("kobo", session) }, session.fingerprint)
    if r.status == 202 then
        return "waiting"
    elseif r.status ~= 200 then
        return nil, r.status == 403 and "closed" or r.error or "HTTP " .. r.status
    elseif answer.proof ~= proof("server", session) then
        return nil, "mismatch"
    end
    return { name = answer.name, pin = session.fingerprint, secret = answer.secret, base = session.base }
end

return Server
