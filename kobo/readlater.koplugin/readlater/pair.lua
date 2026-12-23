--[[
Pairing with the reading server on the owner's computer, and finding that
computer on the network at home. The way of kobo-draw (pairing.lua and
discovery.lua there), over HTTPS requests.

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

Sockets, the HTTPS client, random bytes and the HMAC come in as arguments, so
the tests run this under plain luajit. Nothing here shows or logs the code
or the secret.
]]

local Tls = require("readlater.tls")

local Pair = {}

-- The port of the reading server, for HTTPS and for finding it.
Pair.PORT = 7323
-- Where the call goes: everybody on this network.
Pair.TARGETS = { "255.255.255.255" }
-- Seconds a search listens, and when the call goes out in it: Wi-Fi loses
-- datagrams, so it is sent three times.
Pair.LISTEN = 2
Pair.SENDS = { 0, 0.5, 1 }
Pair.MAX_ANSWER = 512
Pair.MAX_FOUND = 16
-- Seconds one request of pairing may take, and bytes of its answer.
Pair.DEADLINE = 15
Pair.MAX_BYTES = 4096
-- Crockford's base32 alphabet: no I, L, O or U.
Pair.ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

-- n bytes from the system's random source, or nil and why.
function Pair.random_bytes(n)
    local f, err = io.open("/dev/urandom", "rb")
    if not f then
        return nil, err
    end
    local data = f:read(n)
    f:close()
    if type(data) ~= "string" or #data ~= n then
        return nil, "short read from the random source"
    end
    return data
end

local function to_hex(bytes)
    return (bytes:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

-- The code for 10 random bytes: 16 characters of 5 bits each.
function Pair.code_from_bytes(bytes)
    local out = {}
    local acc, bits = 0, 0
    for i = 1, #bytes do
        acc = acc * 256 + bytes:byte(i)
        bits = bits + 8
        while bits >= 5 do
            bits = bits - 5
            local index = math.floor(acc / 2 ^ bits) % 32
            out[#out + 1] = Pair.ALPHABET:sub(index + 1, index + 1)
        end
        acc = acc % 2 ^ bits
    end
    return table.concat(out)
end

-- The code in four groups of four, as it is shown.
function Pair.group(code)
    return (code:gsub("(....)", "%1 "):gsub(" $", ""))
end

-- HMAC-SHA256 from KOReader's sha2 module: hmac(key, message), in hex.
function Pair.koreader_hmac()
    local sha2 = require("ffi/sha2")
    return function(key, message)
        return sha2.hmac(sha2.sha256, key, message)
    end
end

-- What one side proves: role is device or server.
function Pair.proof(hmac, role, s)
    return hmac(s.code, "obsidian-reader pair " .. role .. "\n" .. s.fingerprint
        .. "\n" .. s.nonce .. "\n" .. s.server_nonce):lower()
end

-- "192.168.1.20", "192.168.1.20:7323", "mac.local", with or without
-- https:// in front, as the base of the server. nil for anything else.
function Pair.base_of(text)
    if type(text) ~= "string" then
        return nil
    end
    local host, port = text:gsub("^%s+", ""):gsub("%s+$", ""):gsub("^[hH][tT][tT][pP][sS]://", ""):gsub("/$", ""):match("^([%w%.%-]+):?(%d*)$")
    if not host or (port ~= "" and (tonumber(port) < 1 or tonumber(port) > 65535)) then
        return nil
    end
    return "https://" .. host:lower() .. ":" .. (port ~= "" and tonumber(port) or Pair.PORT)
end

--[[
Calls out and listens for LISTEN seconds. net is { socket }; opts.random(n)
gives random bytes, opts.codec decodes JSON. Returns the reading servers that
answered, each { base, fingerprint, name, open }, at most MAX_FOUND; an empty
list when the network does not allow it.
]]
function Pair.find(net, opts)
    opts = opts or {}
    local socket = net.socket
    local codec = opts.codec or require("readlater.jsoncodec")
    local udp = socket.udp and socket.udp()
    local found = {}
    if not udp then
        return found
    end
    local nonce = to_hex((opts.random or Pair.random_bytes)(8) or tostring(os.time()):rep(8):sub(1, 8))
    local request = string.format('{"t":"reading_find","n":"%s"}', nonce)
    pcall(udp.setsockname, udp, "*", 0)
    pcall(udp.setoption, udp, "broadcast", true)
    udp:settimeout(0.1)
    local clock = socket.gettime or os.time
    local started, sent, seen = clock(), 0, {}
    while clock() - started < Pair.LISTEN and #found < Pair.MAX_FOUND do
        if Pair.SENDS[sent + 1] and clock() - started >= Pair.SENDS[sent + 1] then
            sent = sent + 1
            for _, target in ipairs(Pair.TARGETS) do
                pcall(udp.sendto, udp, request, target, Pair.PORT)
            end
        end
        local data, ip = udp:receivefrom(Pair.MAX_ANSWER)
        local answer = type(data) == "string" and type(ip) == "string" and Tls.is_ip(ip) and codec.decode(data)
        if type(answer) == "table" and answer.t == "reading_server" and answer.n == nonce and not seen[ip] then
            local fingerprint = Tls.normalize_fingerprint(answer.fp)
            if fingerprint == answer.fp then
                seen[ip] = true
                found[#found + 1] = {
                    base = "https://" .. ip .. ":" .. Pair.PORT,
                    fingerprint = fingerprint,
                    name = type(answer.name) == "string" and answer.name:gsub("[%c]", ""):sub(1, 64) or "",
                    open = answer.pair == true,
                }
            end
        end
    end
    pcall(udp.close, udp)
    return found
end

-- Where the computer with this certificate is now, as a base, or nil.
function Pair.relocate(net, pin, opts)
    for _, server in ipairs(Pair.find(net, opts)) do
        if server.fingerprint == pin then
            return server.base
        end
    end
    return nil
end

local function post(s, path, body, pin)
    local target = s.base:match("^https://(.*)$")
    local r = s.https.request{
        net = s.net,
        method = "POST",
        url = s.base .. path,
        headers = { ["Content-Type"] = "application/json" },
        accept = "application/json",
        body = s.codec.encode(body),
        allow = function(t) return t.host .. ":" .. t.port == target end,
        max_bytes = Pair.MAX_BYTES,
        deadline = Pair.DEADLINE,
        pin = pin,
    }
    local answer = s.codec.decode(r.body or "")
    return r, type(answer) == "table" and answer or {}
end

--[[
Step 1 and 2. opts: https, net, base (Pair.base_of), name (what the computer
shows for this device), hmac, random, codec. Returns the session, whose
`code` is to be shown, or nil, the reason and the error: closed (pairing is
not open on the computer), busy (another device is pairing), unreachable,
bad_reply, or no_random.
]]
function Pair.start(opts)
    local random = opts.random or Pair.random_bytes
    local code, nonce = random(10), random(16)
    if not (code and nonce) then
        return nil, "no_random", "the device gives no random numbers"
    end
    local s = {
        https = opts.https or require("readlater.https"),
        net = opts.net,
        codec = opts.codec or require("readlater.jsoncodec"),
        hmac = opts.hmac or Pair.koreader_hmac(),
        base = opts.base,
        code = Pair.code_from_bytes(code),
        nonce = to_hex(nonce),
    }
    -- Any certificate: this request holds no secret, and what comes after
    -- goes to the one seen here.
    local r, answer = post(s, "/pair", { name = opts.name or "Kobo", nonce = s.nonce }, true)
    if not r.ok then
        if r.kind == "status" and r.status == 403 then
            return nil, answer.reason == "busy" and "busy" or "closed", r.error
        end
        return nil, r.kind == "status" and "bad_reply" or "unreachable", r.error
    end
    s.fingerprint = r.fingerprint
    s.server_nonce = answer.nonce
    if not (s.fingerprint and type(s.server_nonce) == "string" and s.server_nonce:match("^%x+$") and #s.server_nonce == 32) then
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
    local r, answer = post(s, "/pair/result", { nonce = s.nonce, proof = Pair.proof(s.hmac, "device", s) }, s.fingerprint)
    if r.ok and r.status == 202 then
        return "waiting"
    elseif not r.ok then
        local refused = r.kind == "status" and r.status == 403
        local reason = refused and (answer.reason == "unknown" and "closed" or answer.reason)
            or (r.kind == "status" and "bad_reply" or "unreachable")
        return { ok = false, reason = reason or "closed", error = r.error }
    end
    if type(answer.proof) ~= "string" or answer.proof:lower() ~= Pair.proof(s.hmac, "server", s) then
        return { ok = false, reason = "mismatch" }
    end
    if type(answer.secret) ~= "string" or not answer.secret:match("^%x+$") or #answer.secret ~= 64 then
        return { ok = false, reason = "bad_reply" }
    end
    return {
        ok = true,
        secret = answer.secret,
        fingerprint = s.fingerprint,
        base = s.base,
        name = type(answer.name) == "string" and answer.name:gsub("%c", ""):sub(1, 64) or "",
    }
end

return Pair
