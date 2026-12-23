--[[
Obsidian through the reading server on the owner's computer: the pinned
certificate (https.lua, api.lua), pairing and finding the computer
(pair.lua), and its screens (pair_ui.lua, menu.lua), against the scripted
server of tests/fake_https.lua. Each case tries what must not work.
]]

local T = require("helper")
local FakeHttps = require("fake_https")
local KO = require("fake_koreader")
local Https = require("readlater.https")
local Server = require("readlater.server")
local Pair = require("readlater.pair")
local Settings = require("readlater.settings")
local Sides = require("readlater.sides")
local codec = require("readlater.jsoncodec")

local Menu, PairUI = KO.load("menu", "pair_ui")
local UIManager = KO.UIManager

local MINE = ("ab"):rep(32)
local OTHER = ("cd"):rep(32)
local SECRET = ("5e"):rep(32)
local IP = "192.168.1.20"
local BASE = "https://" .. IP .. ":7323"

-- Not a real HMAC: enough to tell whether both sides signed the same.
local function hmac(key, message)
    return ("h(" .. key .. "|" .. message .. ")"):lower()
end
local function random(n)
    return ("\7"):rep(n)
end
local CODE = Pair.code_from_bytes(random(10))

--[[
The computer: one host by its address, with a certificate that no
authority signed. `typed` is the code the owner types there (nil: not yet).
]]
local function computer(opts)
    opts = opts or {}
    local c = { typed = opts.typed, open = opts.open ~= false, fingerprint = opts.fingerprint or MINE }
    local function proof(role, code, nonce)
        return hmac(code, "obsidian-reader pair " .. role .. "\n" .. c.fingerprint .. "\n" .. nonce .. "\n" .. ("9"):rep(32))
    end
    local host = { ip = IP, fingerprint = c.fingerprint, verified = false, routes = {
        ["POST /pair"] = function()
            if not c.open then
                return { status = 403, body = '{"reason":"' .. (opts.reason or "closed") .. '"}' }
            end
            return { body = codec.encode{ nonce = ("9"):rep(32), seconds = 180 } }
        end,
        ["POST /pair/result"] = function(req)
            local body = codec.decode(req.body)
            c.proofs = (c.proofs or 0) + 1
            if not c.typed then
                return { status = 202, body = '{"waiting":true}' }
            elseif body.proof ~= proof("device", c.typed, body.nonce) then
                return { status = 403, body = '{"reason":"wrong_code"}' }
            end
            return { body = codec.encode{ proof = opts.bad_proof or proof("server", c.typed, body.nonce), secret = SECRET, name = "Desk" } }
        end,
        ["GET /inbox"] = function(req)
            if req.headers.authorization ~= "Bearer " .. SECRET then
                return { status = 401, body = "{}" }
            end
            return { body = '{"waiting":[],"articles":[]}' }
        end,
    } }
    c.host = host
    c.web = FakeHttps.new{ hosts = { [IP] = host } }
    return c
end

local function start(c, base)
    return Pair.start{ https = Https, net = c.web.net, base = base or BASE, hmac = hmac, random = random, name = "Kobo" }
end

local function get(web, pin, url)
    return Https.request{ net = web.net, url = url or (BASE .. "/inbox"), headers = { Authorization = "Bearer " .. SECRET },
        allow = function() return true end, max_bytes = 1000, pin = pin, cafile = "ca" }
end

T.case("a pinned request: that certificate and no other, and nothing is sent before it is checked", function()
    local c = computer()
    local r = get(c.web, MINE)
    T.truthy(r.ok, r.error)
    T.eq(r.fingerprint, MINE)
    T.eq(c.web.connections[1].params.verify, "none", "no authority is asked: the certificate itself is the check")
    T.eq(c.web.connections[1].timeouts[1], Https.NEAR_TIMEOUT, "a computer at home answers at once or is not there")
    r = get(c.web, OTHER)
    T.eq(r.kind, "cert")
    T.eq(c.web.connections[2].received, 0, "not a byte went to the other certificate")
    T.eq(#c.web.requests, 1)
    T.eq(get(c.web, "abc").kind, "bug")
    T.eq(get(c.web, MINE:upper()).kind, "bug", "a pin is given as it is stored")
    T.eq(get(c.web, nil).kind, "cert", "without a pin the authorities are asked, and they do not know it")
    T.eq(#c.web.requests, 1)
end)

T.case("a pinned request: plain http is refused, and a redirect is not followed", function()
    local c = computer()
    T.eq(get(c.web, MINE, "http://" .. IP .. ":7323/inbox").kind, "refused")
    T.eq(#c.web.connections, 0)
    c.host.routes["GET /inbox"] = { status = 302, headers = { Location = "https://elsewhere.example/inbox" } }
    T.eq(get(c.web, MINE).kind, "redirects")
    T.eq(#c.web.requests, 1)
end)

local function api(c, opts)
    opts = opts or {}
    return Server.new{ side = Sides.computer, net = c.web.net, https = Https, base = opts.base or BASE,
        token = function() return SECRET end, pin = function() return opts.pin end, relocate = opts.relocate }
end

T.case("the paired side: without the certificate of pairing nothing is asked", function()
    local c = computer()
    local r = api(c):check_token()
    T.eq(r.kind, "token")
    T.eq(#c.web.connections, 0)
    T.truthy(api(c, { pin = MINE }):check_token().ok)
    r = api(c, { pin = OTHER }):check_token()
    T.eq(r.kind, "cert")
    T.eq(c.web.connections[#c.web.connections].received, 0)
end)

T.case("the computer has another address: looked for once, and only its certificate counts", function()
    local c = computer()
    local asked = {}
    local function relocate(to)
        return function(pin)
            asked[#asked + 1] = pin
            return to
        end
    end
    local a = api(c, { pin = MINE, base = "https://192.168.1.99:7323", relocate = relocate(BASE) })
    T.truthy(a:check_token().ok)
    T.same(asked, { MINE })
    T.eq(a.base, BASE)
    -- Nothing found, or the same address again: the first failure stands.
    asked = {}
    T.eq(api(c, { pin = MINE, base = "https://192.168.1.99:7323", relocate = relocate(nil) }):check_token().kind, "connect")
    T.eq(api(c, { pin = OTHER, relocate = relocate(BASE) }):check_token().kind, "cert")
    T.eq(#asked, 2)
    -- An answer that names somebody else's computer: the certificate there is not the one.
    asked = {}
    a = api(c, { pin = OTHER, base = "https://192.168.1.99:7323", relocate = relocate(BASE) })
    T.eq(a:check_token().kind, "cert")
    T.eq(#asked, 1, "not again and again")
    for _, conn in ipairs(c.web.connections) do
        T.truthy(conn.received == 0 or conn.params and conn.host == IP)
    end
    -- A refusal by the right computer is no reason to look elsewhere.
    asked = {}
    c.host.routes["GET /inbox"] = { status = 401, body = "{}" }
    T.eq(api(c, { pin = MINE, relocate = relocate(BASE) }):check_token().kind, "token")
    T.eq(#asked, 0)
end)

T.case("the code: 80 bits as sixteen characters, shown in fours", function()
    T.eq(Pair.code_from_bytes(("\0"):rep(10)), ("0"):rep(16))
    T.eq(Pair.code_from_bytes(("\255"):rep(10)), ("Z"):rep(16))
    T.eq(Pair.code_from_bytes("\8\66\16\132\33\8\66\16\132\33"), ("1"):rep(16))
    T.eq(Pair.group("0123456789ABCDEF"), "0123 4567 89AB CDEF")
    local a, b = Pair.code_from_bytes(Pair.random_bytes(10)), Pair.code_from_bytes(Pair.random_bytes(10))
    T.truthy(a ~= b and #a == 16 and not a:find("[^0-9A-HJKMNP-TV-Z]"))
end)

T.case("an address as it is typed", function()
    T.eq(Pair.base_of("192.168.1.20"), "https://192.168.1.20:7323")
    T.eq(Pair.base_of(" 192.168.1.20:8000 "), "https://192.168.1.20:8000")
    T.eq(Pair.base_of("https://Desk.local:7323/"), "https://desk.local:7323")
    for _, bad in ipairs{ "", "http://192.168.1.20", "a b", "192.168.1.20:0", "192.168.1.20:70000", "x/y", "user@host" } do
        T.eq(Pair.base_of(bad), nil, bad)
    end
end)

T.case("pairing: the code is typed on the computer, and the secret comes back", function()
    local c = computer()
    local s = assert(start(c))
    T.eq(s.code, CODE)
    T.eq(s.fingerprint, MINE)
    T.eq(Pair.poll(s), "waiting")
    c.typed = CODE
    local r = Pair.poll(s)
    T.same(r, { ok = true, secret = SECRET, fingerprint = MINE, base = BASE, name = "Desk" })
    for _, req in ipairs(c.web.requests) do
        T.falsy(req.raw:find(CODE, 1, true), "the code is never sent")
        T.eq(req.headers.authorization, nil)
    end
end)

T.case("pairing: what is refused", function()
    local s, reason = start(computer{ open = false })
    T.eq(s, nil)
    T.eq(reason, "closed")
    T.eq(select(2, start(computer{ open = false, reason = "busy" })), "busy")
    T.eq(select(2, start(computer(), "https://192.168.1.77:7323")), "unreachable")
    local c = computer{ typed = "ZZZZZZZZZZZZZZZZ" }
    T.eq(Pair.poll(assert(start(c))).reason, "wrong_code")
    T.eq(select(2, Pair.start{ https = Https, net = c.web.net, base = BASE, hmac = hmac, random = function() return nil end }), "no_random")
    T.eq(#c.web.requests, 2)
end)

T.case("pairing: somebody in between cannot get the secret, nor give one", function()
    -- The certificate changes after the first request: the proof goes nowhere.
    local c = computer{ typed = CODE }
    local s = assert(start(c))
    c.host.fingerprint = OTHER
    local r = Pair.poll(s)
    T.eq(r.ok, false)
    T.eq(r.reason, "unreachable")
    T.eq(c.proofs, nil, "the proof was not sent to the other certificate")
    -- The one in between answers the whole exchange, without the code.
    c = computer{ typed = CODE, bad_proof = hmac("0000000000000000", "anything") }
    r = Pair.poll(assert(start(c)))
    T.same(r, { ok = false, reason = "mismatch" })
end)

-- A UDP socket that answers a call with what `answers(request)` returns:
-- a list of { data, ip }.
local function network(answers)
    local net = { sent = {}, clock = 0 }
    net.socket = {
        gettime = function() return net.clock end,
        udp = function()
            local queue = {}
            return {
                setsockname = function() return 1 end,
                setoption = function(_, name, value) net.option = name .. "=" .. tostring(value) return 1 end,
                settimeout = function() end,
                sendto = function(_, data, ip, port)
                    net.sent[#net.sent + 1] = { data = data, ip = ip, port = port }
                    for _, a in ipairs(#net.sent == 1 and answers(data) or {}) do
                        queue[#queue + 1] = a
                    end
                    return 1
                end,
                receivefrom = function()
                    net.clock = net.clock + 0.1
                    local a = table.remove(queue, 1)
                    if not a then
                        return nil, "timeout"
                    end
                    return a[1], a[2], 7323
                end,
                close = function() net.closed = true end,
            }
        end,
    }
    return net
end

T.case("finding the computer: who answers, from where, and nothing that is made up", function()
    local net = network(function(request)
        local n = codec.decode(request).n
        local function answer(fields)
            local a = { t = "reading_server", n = n, fp = MINE, name = "Desk", pair = true }
            for k, v in pairs(fields or {}) do a[k] = v end
            return codec.encode(a)
        end
        return {
            { answer(), "192.168.1.20" },
            { answer{ name = "again" }, "192.168.1.20" },
            { answer{ n = ("0"):rep(16) }, "192.168.1.30" },
            { answer{ fp = "short" }, "192.168.1.31" },
            { answer{ t = "other" }, "192.168.1.32" },
            { "not json", "192.168.1.33" },
            { answer{ fp = OTHER, pair = false, name = "Evil\27[2J\nName" }, "192.168.1.40" },
            { answer(), "not an address" },
        }
    end)
    local found = Pair.find(net, { random = random })
    T.same(found, {
        { base = "https://192.168.1.20:7323", fingerprint = MINE, name = "Desk", open = true },
        { base = "https://192.168.1.40:7323", fingerprint = OTHER, name = "Evil[2JName", open = false },
    })
    T.eq(#net.sent, 3, "called three times, Wi-Fi loses some")
    T.same({ net.sent[1].ip, net.sent[1].port, net.option }, { "255.255.255.255", 7323, "broadcast=true" })
    T.truthy(net.sent[1].data:match('^{"t":"reading_find","n":"%x+"}$'))
    T.truthy(net.closed)
    T.eq(Pair.relocate(net, MINE, { random = random }), nil, "the call was answered once, above")
    local again = network(function(request)
        local n = codec.decode(request).n
        return { { codec.encode{ t = "reading_server", n = n, fp = OTHER, name = "", pair = false }, "192.168.1.50" },
            { codec.encode{ t = "reading_server", n = n, fp = MINE, name = "", pair = false }, "192.168.1.60" } }
    end)
    T.eq(Pair.relocate(again, MINE, { random = random }), "https://192.168.1.60:7323")
    T.eq(Pair.relocate(network(function() return {} end), MINE, { random = random }), nil)
    T.same(Pair.find({ socket = {} }), {}, "no UDP on this device: nothing is found, nothing breaks")
end)

-- The screens

local function plugin(c)
    KO.reset()
    local settings = Settings.new(KO.settings_store({ side = "api" }), "/mnt/onboard")
    local p = { shared = {
        settings = settings, home = "/mnt/onboard", net = c.web.net, https = Https,
        fs = { mode = function() return nil end },
        wifi = function(_, fn) fn() end,
    } }
    return p, settings
end
local function texts(items)
    local out = {}
    for i, item in ipairs(items) do
        out[i] = item.text or item.text_func()
    end
    return out
end
local function all_text()
    local out = {}
    for _, w in ipairs(KO.shown) do
        out[#out + 1] = (w.text or "") .. (w.title or "") .. (w.description or "")
    end
    return table.concat(out, "\n")
end

T.case("the computer side keeps its own settings, and can ask only when it is paired", function()
    local p, settings = plugin(computer())
    assert(settings:set("side", "computer"))
    T.eq(settings:has_token(), false)
    T.same(texts(Menu.settings(p)), { "Pair with your computer", "Check the connection", "Sync when the device goes to sleep",
        "Last sync: never", "Sync with: Computer", "Address of the server: not set" })
    T.eq(settings:get("folder"), "/mnt/onboard/Read later")
    assert(settings:set("token", SECRET))
    assert(settings:set("api_base", BASE))
    T.eq(settings:has_token(), false, "a secret without the certificate is of no use")
    T.eq(settings:set("pin", "nonsense"), nil)
    assert(settings:set("pin", MINE))
    T.eq(settings:has_token(), true)
    T.eq(texts(Menu.settings(p))[1], "Pair with your computer: paired")
    -- The other side knows nothing of it.
    T.eq(settings:get("token", Sides.api), "")
    T.eq(settings:get("pin", Sides.api), nil)
    assert(settings:set("side", "api"))
    T.eq(texts(Menu.settings(p))[1], "Access token: not set")
end)

T.case("Pair: the code shows, and when it is typed the side is set up and chosen", function()
    package.loaded["ffi/sha2"] = { sha256 = "sha256", hmac = function(_, key, message) return hmac(key, message) end }
    local c = computer()
    local p, settings = plugin(c)
    local shown, result
    local real = Pair.random_bytes
    Pair.random_bytes = random
    local stop = PairUI.begin(p, BASE, function(code) shown = code end, function(r) result = r end)
    Pair.random_bytes = real
    T.eq(shown, Pair.group(CODE))
    KO.run(5)
    T.eq(result, nil)
    T.truthy(c.proofs >= 2, "it asks again while the owner types")
    T.eq(settings:get("side"), "api")
    c.typed = CODE
    KO.run(5)
    T.truthy(result.ok)
    T.eq(settings:get("side"), "computer")
    T.eq(settings:get("api_base"), BASE)
    T.eq(settings:get("pin"), MINE)
    T.eq(settings:has_token(), true)
    T.falsy((table.concat(texts(Menu.settings(p)), "\n") .. all_text()):find(SECRET, 1, true), "the secret is not shown")
    local asked = c.proofs
    KO.run(10)
    T.eq(c.proofs, asked, "and then it is quiet")
    T.truthy(stop)
    -- Refused: nothing is stored.
    c = computer{ typed = "ZZZZZZZZZZZZZZZZ" }
    p, settings = plugin(c)
    Pair.random_bytes = random
    PairUI.begin(p, BASE, function() end, function(r) result = r end)
    Pair.random_bytes = real
    KO.run(5)
    T.eq(result.reason, "wrong_code")
    T.eq(settings:get("side"), "api")
    T.eq(settings:get("token", Sides.computer), "")
    T.truthy(PairUI.failure_text("wrong_code"):find("not the one shown here", 1, true))
    package.loaded["ffi/sha2"] = nil
end)

T.case("Pair, cancelled: it stops asking", function()
    package.loaded["ffi/sha2"] = { sha256 = "sha256", hmac = function(_, key, message) return hmac(key, message) end }
    local c = computer()
    local p, settings = plugin(c)
    local result
    local stop = PairUI.begin(p, BASE, function() end, function(r) result = r end)
    KO.run(3)
    stop()
    local asked = c.proofs
    c.typed = CODE
    KO.run(20)
    T.eq(c.proofs, asked)
    T.eq(result, nil)
    T.eq(settings:get("token", Sides.computer), "")
    package.loaded["ffi/sha2"] = nil
end)
