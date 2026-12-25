--[[
Pairing with read-later on the owner's computers, over HTTPS requests, and
finding them on the network. Each computer is paired once. After that every
send and every sync asks the network which of them is there.

Pairing. The owner runs `read-later pair` on the computer, which opens
pairing there for three minutes, and taps Pair here.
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
     the same, which is checked before the secret is kept. From then on the
     device sends that secret with every request, and only to that
     certificate (https.lua, opts.pin).

Finding. The device calls out one small UDP datagram on the network;
read-later answers with its certificate's fingerprint and whether pairing is
open. The address is where the answer came from. Anyone
on the network can send such an answer, so it is only a hint: the
certificate decides, on the connection that follows.

  request  {"t":"reading_find","n":"<16 hex characters>"}
  answer   {"t":"reading_server","n":"<the same>","fp":"<64 hex>","pair":false}

Nothing here shows or logs the code or the secret.
]]

local Https = require("readlater.https")
local json = require("rapidjson")
local sha2 = require("ffi/sha2")
local Text = require("readlater.text")
local socket = require("socket")

local Pair = {}

-- The port of read-later, for HTTPS and for finding it.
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

-- What one side proves: role is kobo or server.
local function proof(role, s)
    return sha2.hmac(sha2.sha256, s.code, "read-later pair " .. role .. "\n" .. s.fingerprint
        .. "\n" .. s.nonce .. "\n" .. s.server_nonce):lower()
end

-- "192.168.1.20", "192.168.1.20:7323", "mac.local", with or without
-- https:// in front, as the base of the server. nil for anything else.
function Pair.base_of(text)
    local host, port = Text.trim(text):gsub("^[hH][tT][tT][pP][sS]://", ""):match("^([%w%.%-]+):?(%d*)/?$")
    return host and "https://" .. host:lower() .. ":" .. (tonumber(port) or Pair.PORT)
end

-- Calls out and listens until good(answer) is true for a computer's answer
-- { base, fingerprint, open }, at most LISTEN seconds. Returns that answer, or
-- nil and whether another computer answered.
function Pair.find(good)
    local udp = socket.udp4()
    local found, others = nil, false
    local nonce = sha2.bin_to_hex(random_bytes(8))
    udp:setsockname("*", 0)
    udp:setoption("broadcast", true)
    udp:settimeout(0.1)
    local started, sent = socket.gettime(), 0
    while not found and socket.gettime() - started < Pair.LISTEN do
        if Pair.SENDS[sent + 1] and socket.gettime() - started >= Pair.SENDS[sent + 1] then
            sent = sent + 1
            for _, target in ipairs(Pair.TARGETS) do
                udp:sendto(string.format('{"t":"reading_find","n":"%s"}', nonce), target, Pair.PORT)
            end
        end
        local data, ip = udp:receivefrom(512)
        local answer = data and json.decode(data)
        if type(answer) == "table" and answer.t == "reading_server" and answer.n == nonce then
            answer = { base = "https://" .. ip .. ":" .. Pair.PORT, fingerprint = answer.fp, open = answer.pair }
            found = good(answer) and answer
            others = true
        end
    end
    udp:close()
    return found, others
end

-- The paired computer to talk to: the first that answers, else the one that
-- answered last, where it was then. Some networks drop the call.
function Pair.computer(settings)
    local computers = settings:get("computers")
    local computer
    local found = Pair.find(function(answer)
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

local function post(base, path, body, pin)
    local r = Https.request{
        method = "POST",
        url = base .. path,
        headers = { ["Content-Type"] = "application/json", Accept = "application/json" },
        body = json.encode(body),
        max_bytes = 4096,
        deadline = 15,
        pin = pin,
    }
    local answer = json.decode(r.body or "")
    return r, type(answer) == "table" and answer or {}
end

--[[
Step 1 and 2, with the computer at base (Pair.base_of); name is what it shows
for this device. Returns the session, whose `code` is to be shown, or nil, the
reason and the error: closed (pairing is not open on the computer) or
unreachable.
]]
function Pair.start(base, name)
    local s = { base = base, code = new_code(), nonce = sha2.bin_to_hex(random_bytes(16)) }
    -- Any certificate: this request holds no secret, and what comes after
    -- goes to the one seen here.
    local r, answer = post(base, "/pair", { name = name, nonce = s.nonce }, true)
    if r.status == 403 then
        return nil, "closed"
    elseif not r.ok then
        return nil, "unreachable", r.error
    end
    s.fingerprint, s.server_nonce = r.fingerprint, tostring(answer.nonce)
    return s
end

--[[
Step 3 and 4, once. Returns "waiting" while the owner has not typed the code,
the computer as it is kept (settings.lua), or nil, the reason and the error:
closed, unreachable, or mismatch (the computer did not prove that it knows the
code: it is not kept).
]]
function Pair.poll(s)
    local r, answer = post(s.base, "/pair/result", { nonce = s.nonce, proof = proof("kobo", s) }, s.fingerprint)
    if r.status == 202 then
        return "waiting"
    elseif r.status == 403 then
        return nil, "closed"
    elseif not r.ok then
        return nil, "unreachable", r.error
    elseif answer.proof ~= proof("server", s) then
        return nil, "mismatch"
    end
    return { name = answer.name, pin = s.fingerprint, secret = answer.secret, base = s.base }
end

return Pair
