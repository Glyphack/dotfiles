--[[
Cobble on the owner's computers, as the device sees it: requests, pairing, and
finding which of the computers is on the network.

  GET /inbox       every article in the Inbox with its text and its highlights.
                   Its ETag is sent back the next time, and while it is the same
                   the answer is only a 304
  POST /messages   what the owner did on the device, a list of messages. One
                   that Cobble refuses (400) does not stop the others, and doing
                   one twice changes nothing

An article's id is its address. A highlight has none in Obsidian:
Server.highlight_id makes one.

Always TLS, with the certificate checked before anything is sent: the one of a
computer against its fingerprint, kept at pairing, any other against the
authorities and its name. The secret from pairing goes into the Authorization
header and nowhere else.

A request blocks the screen: the caller shows a message first.
]]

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

-- The port of Cobble, for HTTPS and for finding it.
Server.PORT = 7323
-- Largest answer read: the Inbox with every text.
local MAX_ANSWER = 64 * 1024 * 1024
-- Seconds one step on a socket may wait, and the connection to a computer:
-- that one is on the network at home and answers at once or is not there.
local STEP = 20
local NEAR = 2

-- Seconds since the device started: its clock may be set meanwhile.
function Server.now()
    return time.to_number(time.boottime_or_monotonic())
end

-- Requests.

-- Whether a certificate is for this host. LuaSec does not look at names.
local function is_for(cert, host)
    local wildcard = host:gsub("^[^.]+", "*")
    for _, name in ipairs((cert:extensions()["2.5.29.17"] or {}).dNSName or {}) do
        name = name:lower()
        if name == host:lower() or name == wildcard:lower() then
            return true
        end
    end
end

--[[
What LuaSocket's HTTP client connects with. pin is the fingerprint of the one
certificate to accept, or true for any (the first request of pairing); nil for
a server on the internet. Everything has to be done at ends_at. seen gets the
`fingerprint`, and `is_stranger` when it is not the one wanted.
]]
local function checked_tls(pin, ends_at, seen)
    local connection = { conn = socket.tcp4() }
    -- Sets how long the next step may wait. False when the time is up.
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

--[[
Sends a request. opts: method, url, headers and body as usual, max_bytes of the
answer, seconds for everything, and pin (checked_tls). A redirect is followed
only without a pin, so a secret never goes where the caller did not say.
Returns { status, headers, body, fingerprint }, or { error, is_stranger }
without an answer.
]]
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

-- The bytes of a picture, from whatever address an article names, or nil.
function Server.picture(url, max_bytes)
    local ok, r = pcall(Server.request, { url = url, max_bytes = max_bytes, seconds = 30 })
    return ok and r.status == 200 and r.body or nil
end

-- What the engine asks of the computer that is there.

-- seconds: for everything together, else each request may take a minute.
function Server.new(seconds)
    return setmetatable({ ends_at = seconds and Server.now() + seconds }, Server)
end

--[[
One request. Returns the answer when it is good, else nil and { kind, error }:
  secret       the computer does not know this device; error is its name
  cert         the one that answers is not the paired one
  rejected     it refused what was sent; error is what it said
  status       any other bad answer
  unreachable  none
]]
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

-- The last Inbox as it came, kept in a file after its ETag, so that it is not
-- downloaded again while it is the same.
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

--[[
The articles in the Inbox, or nil and a failure as of ask, also of kind
bad_reply. Each { id, title, author, site, note, progress, progress_at, html,
highlights }, a highlight being { id, text, context, note }.
]]
function Server:inbox()
    local etag, body = kept_inbox()
    local r, failure = self:ask("GET", "/inbox", nil, etag)
    if not r then
        return nil, failure
    end
    local is_kept = r.status == 304
    local doc, err = json.decode(is_kept and body or r.body)
    if type(doc) ~= "table" or not doc.articles then
        -- Without a damaged file the whole answer comes the next time.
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

-- One thing the owner did, at a time in seconds, now when it is not given.
function Server.message(kind, article, body, at)
    return { kind = kind, article = article, body = body, at = os.date("!%Y-%m-%dT%H:%M:%SZ", at) }
end

-- Sends messages in one request. Returns true, or nil and a failure as of ask.
function Server:post(messages)
    local r, failure = self:ask("POST", "/messages", messages)
    return r ~= nil, failure
end

-- 64 bits of FNV-1a as 16 hex digits: a name for a text, no secret.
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

--[[
Finding. The device calls out a small UDP datagram on the network, and Cobble
answers with its certificate's fingerprint and whether pairing is open. Anyone
on the network can send such an answer, so it is only a hint: the certificate
decides, on the connection that follows.

  request  {"t":"reading_find","n":"<16 hex characters>"}
  answer   {"t":"reading_server","n":"<the same>","fp":"<64 hex>","pair":false}
]]

-- Where the call goes: everybody on this network.
Server.TARGETS = { "255.255.255.255" }
-- Seconds a search listens, and when the call goes out in it: Wi-Fi loses
-- datagrams, so it is sent three times.
local LISTEN = 2
local SENDS = { 0, 0.5, 1 }

-- n bytes from the system's random source.
local function random_bytes(n)
    local file = assert(io.open("/dev/urandom", "rb"))
    local data = file:read(n)
    file:close()
    return data
end

-- Listens until good(answer) is true for a computer's answer { base,
-- fingerprint, open }. Returns that answer, or nil and whether another computer
-- answered.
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

-- The paired computer to talk to: the first that answers, else the one that
-- answered last, where it was then. Some networks drop the call.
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

--[[
Pairing, once with each computer. The owner runs `cobble pair` on the computer,
which opens pairing there for three minutes, and taps Pair here.
  1. POST /pair { name, nonce } to whatever certificate answers; the device
     keeps its fingerprint. Answer: { nonce }.
  2. The device makes a code of 80 random bits and shows it. The owner types
     it on the computer.
  3. POST /pair/result { nonce, proof }, to that certificate only, again and
     again while the answer is 202. The proof is an HMAC-SHA256 keyed with
     the code over the certificate's fingerprint and both nonces. The
     computer can only check it with the code the owner typed, and its own
     certificate: for somebody in between, who shows another certificate, it
     never fits, and the code itself is never sent.
  4. The answer 200 { proof, secret, name } carries the computer's proof of
     the same, which is checked before the secret is kept.
]]

-- Crockford's base32 alphabet: no I, L, O or U.
local ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

-- "192.168.1.20", "192.168.1.20:7323", "mac.local", with or without
-- https:// in front, as the base of the server. nil for anything else.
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

-- Step 1 and 2, with the computer at base; name is what it shows for this
-- device. Returns the session, whose `code` is to be shown, or nil and the
-- reason: "closed" (pairing is not open there) or what went wrong.
function Server.start_pairing(base, name)
    local session = {
        base = base,
        nonce = sha2.bin_to_hex(random_bytes(16)),
        code = random_bytes(16):gsub(".", function(c)
            local i = c:byte() % 32 + 1
            return ALPHABET:sub(i, i)
        end),
    }
    -- Any certificate: this request holds no secret, and what comes after
    -- goes to the one seen here.
    local r, answer = post_pair(base, "/pair", { name = name, nonce = session.nonce }, true)
    if r.status ~= 200 then
        return nil, r.status == 403 and "closed" or r.error or "HTTP " .. r.status
    end
    session.fingerprint, session.server_nonce = r.fingerprint, tostring(answer.nonce)
    return session
end

-- What one side proves: role is kobo or server.
local function proof(role, session)
    return sha2.hmac(sha2.sha256, session.code, "read-later pair " .. role .. "\n" .. session.fingerprint
        .. "\n" .. session.nonce .. "\n" .. session.server_nonce):lower()
end

-- Step 3 and 4, once. Returns "waiting" while the owner has not typed the code,
-- the computer as the settings keep it, or nil and the reason: "closed",
-- "mismatch" (it did not prove that it knows the code) or what went wrong.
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
