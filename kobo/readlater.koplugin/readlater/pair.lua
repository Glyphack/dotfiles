--[[
Pairing with the reading server on the owner's computer, over HTTPS
requests, and finding that computer on the network at home.

Pairing. The owner runs `pair` on the computer, which opens pairing there for
three minutes, and taps Pair here.
  1. POST /pair { name, nonce } to whatever certificate answers; the device
     keeps its fingerprint. Answer: { nonce, seconds }.
  2. The device makes a code of 80 random bits and shows it. The owner types
     it on the computer.
  3. POST /pair/result { nonce, proof }, to that certificate only, again and
     again while the answer is 202. The proof is an HMAC-SHA256 keyed with
     the code over the certificate's fingerprint and both nonces. The
     computer can only check it with the code the owner typed, and its own
     certificate: for somebody in between, who shows another certificate, it
     never fits, and the code itself is never sent.
  4. The answer 200 { proof, secret, name } carries the computer's proof of
     the same, which is checked before the secret is kept. From then on the
     device sends that secret with every request, and only to that
     certificate (https.lua, opts.pin).

Finding. The device calls out one small UDP datagram on the network; a
reading server answers with its certificate's fingerprint, its name and
whether pairing is open. The address is where the answer came from. Anyone
on the network can send such an answer, so it is only a hint: the
certificate decides, on the connection that follows.

  request  {"t":"reading_find","n":"<16 hex characters>"}
  answer   {"t":"reading_server","n":"<the same>","fp":"<64 hex>","name":"...","pair":false}

Nothing here shows or logs the code or the secret.
]]

local Https = require("readlater.https")
local codec = require("readlater.jsoncodec")
local sha2 = require("ffi/sha2")
local Text = require("readlater.text")
local socket = require("socket")

local Pair = {}

-- The port of the reading server, for HTTPS and for finding it.
Pair.PORT = 7323
-- Where the call goes: everybody on this network.
Pair.TARGETS = { "255.255.255.255" }
-- Seconds a search listens, and when the call goes out in it: Wi-Fi loses
-- datagrams, so it is sent three times.
Pair.LISTEN = 2
Pair.SENDS = { 0, 0.5, 1 }
-- Crockford's base32 alphabet: no I, L, O or U.
local ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

-- n bytes from the system's random source.
local function random_bytes(n)
    local f = assert(io.open("/dev/urandom", "rb"))
    local data = f:read(n)
    f:close()
    assert(#data == n, "short read from the random source")
    return data
end

-- The code: 16 characters of 5 random bits each.
local function new_code()
    return (random_bytes(16):gsub(".", function(c)
        local i = c:byte() % 32 + 1
        return ALPHABET:sub(i, i)
    end))
end

-- The code in four groups of four, as it is shown.
function Pair.group(code)
    return (code:gsub("(....)", "%1 "):gsub(" $", ""))
end

-- What one side proves: role is device or server.
local function proof(role, s)
    return sha2.hmac(sha2.sha256, s.code, "obsidian-reader pair " .. role .. "\n" .. s.fingerprint
        .. "\n" .. s.nonce .. "\n" .. s.server_nonce):lower()
end

-- "192.168.1.20", "192.168.1.20:7323", "mac.local", with or without
-- https:// in front, as the base of the server. nil for anything else.
function Pair.base_of(text)
    local host, port = Text.trim(text):gsub("^[hH][tT][tT][pP][sS]://", ""):match("^([%w%.%-]+):?(%d*)/?$")
    return host and "https://" .. host:lower() .. ":" .. (tonumber(port) or Pair.PORT)
end

-- Calls out and listens for LISTEN seconds. Returns the reading servers that
-- answered, each { base, fingerprint, open }.
function Pair.find()
    local udp = socket.udp()
    local found, seen = {}, {}
    local nonce = sha2.bin_to_hex(random_bytes(8))
    udp:setsockname("*", 0)
    udp:setoption("broadcast", true)
    udp:settimeout(0.1)
    local started, sent = socket.gettime(), 0
    while socket.gettime() - started < Pair.LISTEN do
        if Pair.SENDS[sent + 1] and socket.gettime() - started >= Pair.SENDS[sent + 1] then
            sent = sent + 1
            for _, target in ipairs(Pair.TARGETS) do
                udp:sendto(string.format('{"t":"reading_find","n":"%s"}', nonce), target, Pair.PORT)
            end
        end
        local data, ip = udp:receivefrom(512)
        local answer = data and codec.decode(data)
        if type(answer) == "table" and answer.t == "reading_server" and answer.n == nonce and not seen[ip] then
            seen[ip] = true
            found[#found + 1] = { base = "https://" .. ip .. ":" .. Pair.PORT, fingerprint = answer.fp, open = answer.pair == true }
        end
    end
    udp:close()
    return found
end

-- Where the computer with this certificate is now, as a base, or nil.
function Pair.relocate(pin)
    for _, server in ipairs(Pair.find()) do
        if server.fingerprint == pin then
            return server.base
        end
    end
end

local function post(base, path, body, pin)
    local r = Https.request{
        method = "POST",
        url = base .. path,
        headers = { ["Content-Type"] = "application/json", Accept = "application/json" },
        body = codec.encode(body),
        max_bytes = 4096,
        deadline = 15,
        pin = pin,
    }
    local answer = codec.decode(r.body or "")
    return r, type(answer) == "table" and answer or {}
end

--[[
Step 1 and 2, with the computer at base (Pair.base_of); name is what it shows
for this device. Returns the session, whose `code` is to be shown, or nil, the
reason and the error: closed (pairing is not open on the computer), busy
(another device is pairing), unreachable or bad_reply.
]]
function Pair.start(base, name)
    local s = { base = base, code = new_code(), nonce = sha2.bin_to_hex(random_bytes(16)) }
    -- Any certificate: this request holds no secret, and what comes after
    -- goes to the one seen here.
    local r, answer = post(base, "/pair", { name = name, nonce = s.nonce }, true)
    if r.status == 403 then
        return nil, answer.reason == "busy" and "busy" or "closed"
    elseif not r.ok then
        return nil, r.status and "bad_reply" or "unreachable", r.error
    end
    s.fingerprint, s.server_nonce = r.fingerprint, tostring(answer.nonce)
    if not s.server_nonce:match("^%x+$") then
        return nil, "bad_reply", "the computer sent an answer the plugin does not understand"
    end
    s.seconds = tonumber(answer.seconds) or 180
    return s
end

--[[
Step 3 and 4, once. Returns "waiting" while the owner has not typed the code,
or { ok = true, secret, fingerprint, base, name }, or { ok = false, reason,
error }: wrong_code, declined, closed, unreachable, bad_reply, or mismatch
(the computer did not prove that it knows the code: it is not kept).
]]
function Pair.poll(s)
    local r, answer = post(s.base, "/pair/result", { nonce = s.nonce, proof = proof("device", s) }, s.fingerprint)
    local function no(reason)
        return { ok = false, reason = reason, error = r.error }
    end
    if r.status == 202 then
        return "waiting"
    elseif r.status == 403 then
        return no(answer.reason ~= "unknown" and answer.reason or "closed")
    elseif not r.ok then
        return no(r.status and "bad_reply" or "unreachable")
    elseif tostring(answer.proof):lower() ~= proof("server", s) then
        return no("mismatch")
    elseif not tostring(answer.secret):match("^" .. ("%x"):rep(64) .. "$") then
        return no("bad_reply")
    end
    return { ok = true, secret = answer.secret, fingerprint = s.fingerprint, base = s.base,
        name = type(answer.name) == "string" and answer.name:gsub("%c", ""):sub(1, 64) or "" }
end

return Pair
