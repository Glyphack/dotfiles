local T = require("helper")
local Server = require("readlater.server")
local Sides = require("readlater.sides")
local codec = require("readlater.jsoncodec")
local FakeServer = require("fake_server")

local TOKEN = FakeServer.TOKEN
local URL = "https://example.org/a b?x=1&y=é"
local OTHER = "https://example.org/other"

-- The requests themselves.

-- A fake HTTPS client: records every request and plays the scripted
-- answers in order. An answer is { status, body } (2xx is ok) or { kind,
-- error } for a transport failure.
local function new_server(answers, opts)
    opts = opts or {}
    local calls = {}
    local https = {}
    function https.request(req)
        calls[#calls + 1] = req
        -- The client writes these itself and refuses them in headers.
        for name in pairs(req.headers) do
            assert(not ({ host = true, accept = true, ["content-length"] = true, ["user-agent"] = true })[name:lower()],
                "header " .. name .. " is the client's")
        end
        local a = assert(table.remove(answers, 1), "no answer scripted for " .. req.method .. " " .. req.url)
        if a.kind then
            return { ok = false, kind = a.kind, error = a.error }
        end
        local ok = a.status >= 200 and a.status < 300
        return { ok = ok, kind = not ok and "status" or nil, status = a.status, headers = a.headers or {}, body = a.body or "" }
    end
    local server = assert(Server.new{
        side = opts.side or Sides.api, kept = opts.kept, https = https, net = "NET", base = opts.base or "https://api.example",
        token = opts.token or function() return TOKEN end,
        pin = opts.pin, relocate = opts.relocate, cafile = "/ca.pem", deadline = 30,
    })
    return server, calls
end

local EMPTY = { status = 200, body = '{"waiting":[],"articles":[]}' }

local function no_token_in(result)
    for k, v in pairs(result) do
        if type(v) == "string" then
            T.falsy(v:find(TOKEN, 1, true), "the token is in the result field " .. k)
        end
    end
end

T.case("check_token: GET /inbox with the token", function()
    local server, calls = new_server({ EMPTY })
    T.same(server:check_token(), { ok = true })
    local c = calls[1]
    T.eq(c.method, "GET")
    T.eq(c.url, "https://api.example/inbox")
    T.eq(c.headers["Authorization"], "Bearer " .. TOKEN)
    T.eq(c.accept, "application/json")
    T.eq(c.net, "NET")
    T.eq(c.cafile, "/ca.pem")
    T.eq(c.deadline, 30)
    T.eq(c.pin, nil)
    T.eq(c.body, nil)
    T.truthy(c.max_bytes > 0)
end)

T.case("messages go out as a JSON list", function()
    local server, calls = new_server({ { status = 200, body = "{}" } })
    T.truthy(server:save_url("https://example.org/x").ok)
    T.eq(calls[1].method, "POST")
    T.eq(calls[1].url, "https://api.example/messages")
    T.eq(calls[1].headers["Content-Type"], "application/json")
    local sent = codec.decode(calls[1].body)
    T.eq(#sent, 1)
    T.eq(sent[1].body.url, "https://example.org/x")
end)

T.case("no token set: kind token and nothing is sent", function()
    for _, tok in ipairs({ "", false }) do
        local server, calls = new_server({}, { token = function() return tok or nil end })
        T.eq(server:check_token().kind, "token")
        T.eq(#calls, 0)
    end
end)

T.case("the computer: every request is pinned, without a pin nothing is sent", function()
    local pin = "PIN"
    local server, calls = new_server({ EMPTY }, { side = Sides.computer, pin = function() return pin end })
    T.truthy(server:check_token().ok)
    T.eq(calls[1].pin, "PIN")
    for _, none in ipairs({ "", false }) do
        pin = none or nil
        T.eq(server:check_token().kind, "token")
    end
    T.eq(#calls, 1)
end)

T.case("the computer at another address is looked for once, and only when it cannot be reached", function()
    local asked = {}
    local function moved(pin)
        asked[#asked + 1] = pin
        return "https://10.0.0.9:7323"
    end
    local opts = { side = Sides.computer, pin = function() return "PIN" end, relocate = moved, base = "https://10.0.0.5:7323" }
    local server, calls = new_server({ { kind = "connect" }, EMPTY, { kind = "connect" } }, opts)
    T.truthy(server:check_token().ok)
    T.same(asked, { "PIN" })
    T.eq(calls[2].url, "https://10.0.0.9:7323/inbox")
    T.eq(calls[2].pin, "PIN")
    T.truthy(calls[2].allow({ host = "10.0.0.9", port = 7323 }))
    T.falsy(calls[2].allow({ host = "10.0.0.5", port = 7323 }))
    T.eq(server:check_token().kind, "connect")
    T.eq(#asked, 1)
    server = new_server({ { status = 401 } }, opts)
    T.eq(server:check_token().kind, "token")
    T.eq(#asked, 1)
end)

T.case("allow: only the host and port of base", function()
    local server, calls = new_server({ EMPTY }, { base = "https://localhost:8765/" })
    T.truthy(server:allow({ host = "localhost", port = 8765 }))
    T.falsy(server:allow({ host = "localhost", port = 443 }))
    T.falsy(server:allow({ host = "localhost.evil.test", port = 8765 }))
    server:check_token()
    T.eq(calls[1].url, "https://localhost:8765/inbox")
    -- The request hands the same rule to the client.
    T.truthy(calls[1].allow({ host = "localhost", port = 8765 }))
    T.falsy(calls[1].allow({ host = "evil.test", port = 8765 }))
end)

T.case("a base that is not https is refused", function()
    for _, base in ipairs({ "http://a.example", "a.example", "https://user@a.example", "https://a.example/api", "https://x:99999" }) do
        local server, err = Server.new{ side = Sides.api, base = base, token = function() return TOKEN end }
        T.eq(server, nil, base)
        T.truthy(err, base)
    end
end)

T.case("each status by its kind, on every call, and never the token", function()
    for status, kind in pairs({ [400] = "rejected", [401] = "token", [403] = "token", [404] = "status",
        [413] = "rejected", [422] = "rejected", [429] = "status", [500] = "status", [502] = "status" }) do
        local a = { status = status, body = "you sent " .. TOKEN .. " and " .. TOKEN }
        local server = new_server({ a, a })
        for _, r in ipairs({ server:inbox(), server:save_url("https://example.org/") }) do
            T.eq(r.ok, false)
            T.eq(r.kind, kind, tostring(status))
            T.eq(r.status, status)
            no_token_in(r)
        end
    end
end)

T.case("a refusal carries what the server said, shortened", function()
    local server = new_server({ { status = 400, body = "no such thing " .. ("x"):rep(1000) } })
    local r = server:save_url("https://example.org/")
    T.truthy(r.error:find("no such thing", 1, true))
    T.truthy(#r.error <= Server.ERROR_CHARS + 3)
end)

T.case("transport failures keep their kind, with the token cut out of the text", function()
    for _, kind in ipairs({ "resolve", "connect", "timeout", "tls", "cert", "hostname", "lost", "bad_reply", "too_large" }) do
        local server = new_server({ { kind = kind, error = "failed sending " .. TOKEN .. " oops" } })
        local r = server:inbox()
        T.eq(r.ok, false)
        T.eq(r.kind, kind)
        T.truthy(r.error:find("[token]", 1, true))
        no_token_in(r)
    end
end)

T.case("a 2xx that is not the inbox is bad_reply", function()
    for _, body in ipairs({ "<html>", '{"x":1}', '{"articles":[]}', '{"waiting":[]}', "" }) do
        T.eq(new_server({ { status = 200, body = body } }):inbox().kind, "bad_reply", body)
    end
end)

T.case("JSON nulls count as not there", function()
    local r = new_server({ { status = 200, body = '{"waiting":[],"articles":[{"url":"https://a.example/","title":null,"author":null,'
        .. '"site":null,"html":null,"note":null,"progress":null,"progress_at":null,"highlights":[{"text":"x","context":null,"note":null}]}]}' } }):inbox()
    T.same(r.articles, { { id = "https://a.example/", note = "", progress = 0, html = "", waiting = false,
        highlights = { { id = Server.highlight_id("https://a.example/", "x", ""), text = "x", context = "", note = "" } } } })
end)

-- What the engine asks of it.

local function fake()
    local s = FakeServer.new(Sides.api)
    s:put{ url = URL, title = "One", author = "", site = "example.org", html = "<p>x</p>", note = "n",
        progress = 0.25, progress_at = "2026-12-20T09:00:00Z",
        highlights = { { text = "x", context = "An x here.", note = "why" } } }
    s:put{ url = OTHER, title = "Two", author = "Ann", html = "<p>y</p>", note = "" }
    return s
end

local ABOUT = { article = URL, text = "x", context = "An x here.", was = "why" }

T.case("hash: FNV-1a with 64 bits", function()
    T.eq(Server.hash(""), "cbf29ce484222325")
    T.eq(Server.hash("a"), "af63dc4c8601ec8c")
    T.eq(Server.hash("foobar"), "85944171f73967e8")
end)

T.case("a highlight's id is made of article, passage and context, whatever their spaces", function()
    local id = Server.highlight_id(URL, "two words", "The two words here.")
    T.eq(#id, 16)
    T.eq(Server.highlight_id(URL, " two\n words", "The  two words here."), id)
    T.truthy(Server.highlight_id(OTHER, "two words", "The two words here.") ~= id)
    T.truthy(Server.highlight_id(URL, "two words", "Other two words here.") ~= id)
    T.eq(Server.highlight_id(URL, "two", nil), Server.highlight_id(URL, "two", ""))
end)

T.case("inbox: the articles with their text and highlights, in one request", function()
    local s = fake()
    local r = s.api:inbox()
    T.truthy(r.ok)
    T.eq(#r.articles, 2)
    T.same(r.articles[1], { id = URL, title = "One", site_name = "example.org", note = "n",
        progress = 0.25, progress_at = "2026-12-20T09:00:00Z", html = "<p>x</p>", waiting = false,
        highlights = { { id = Server.highlight_id(URL, "x", "An x here."), text = "x", context = "An x here.", note = "why" } } })
    T.eq(r.articles[2].author, "Ann")
    T.same(s.requests, { "GET /inbox" })
end)

T.case("inbox: kept in a file, and not downloaded again while it is the same", function()
    local kept = os.tmpname()
    os.remove(kept)
    local function full(tag, title)
        return { status = 200, headers = { etag = tag }, body = '{"waiting":[],"articles":[{"url":"u","title":"' .. title .. '"}]}' }
    end
    -- What the server was told, and the title that came out.
    local function ask(...)
        local server, calls = new_server({ ... }, { kept = kept })
        local r = server:inbox()
        local told = {}
        for i, c in ipairs(calls) do told[i] = c.headers["If-None-Match"] or "nothing" end
        return table.concat(told, " "), r.ok and r.articles[1].title or r.kind
    end
    local function both(told, title, ...)
        local a, b = ask(...)
        T.eq(a, told)
        T.eq(b, title)
    end
    local SAME = { status = 304 }
    both("nothing", "One", full('"a1"', "One"))
    both('"a1"', "One", SAME)
    both('"a1"', "Two", full('W/"b2"', "Two"))
    both('W/"b2"', "Two", SAME)
    both('W/"b2"', "timeout", { kind = "timeout" })
    both('W/"b2"', "bad_reply", { status = 200, headers = { etag = '"c3"' }, body = "oops" })
    both('W/"b2"', "Two", SAME)

    local function damage(text)
        local f = assert(io.open(kept, "wb"))
        f:write(text)
        f:close()
    end
    damage('"b2"\n{"waiting":[],"art')
    both('"b2" nothing', "Three", SAME, full('"d4"', "Three"))
    damage('"b2"\n[]')
    both('"b2" nothing', "Three", SAME, full('"d4"', "Three"))
    damage("\0\r\n{}")
    both("nothing", "Four", full('"e5"', "Four"))
    both('"e5"', "Five", { status = 200, body = full("", "Five").body })
    os.remove(kept)
    local server = new_server({ SAME })
    T.eq(server:inbox().kind, "status", "a 304 nobody asked for")
end)

T.case("inbox: a waiting article says so and shows no highlights", function()
    local s = fake()
    s.api:update(URL, { progress = 0.5 }, {})
    local a = s.api:inbox().articles
    T.eq(a[1].waiting, true)
    T.same(a[1].highlights, {})
    T.eq(a[2].waiting, false)
end)

T.case("what each call sends", function()
    local s = fake()
    local r = s.api:create_highlight{ article = URL, text = "x", note = "why", context = "An x here." }
    T.truthy(r.ok)
    T.eq(r.id, Server.highlight_id(URL, "x", "An x here."))
    T.truthy(s.api:update(r.id, { note = "new" }, ABOUT).ok)
    T.truthy(s.api:delete(r.id, ABOUT).ok)
    T.truthy(s.api:update(URL, { note = "text", progress = 0.5, location = "later" },
        { was = "n", read_at = 1700000000 }).ok)
    r = s.api:save_url("https://example.org/link")
    T.eq(r.id, "https://example.org/link")
    local now = "2027-01-15T08:00:00Z"
    T.same(s.messages, {
        { kind = "highlight", article = URL, at = now, body = { text = "x", context = "An x here.", note = "why", was = "" } },
        { kind = "highlight", article = URL, at = now, body = { text = "x", context = "An x here.", note = "new", was = "why" } },
        { kind = "unhighlight", article = URL, at = now, body = { text = "x", context = "An x here.", was = "why" } },
        { kind = "article_note", article = URL, at = now, body = { text = "text", was = "n" } },
        { kind = "progress", article = URL, at = "2023-11-14T22:13:20Z", body = { value = 0.5 } },
        { kind = "move", article = URL, at = now, body = { to = "later" } },
        { kind = "save_link", article = "", at = now, body = { url = "https://example.org/link" } },
    })
    T.eq(#s.requests, 5, "the parts of one update go together")
end)

T.case("ahead: several calls in one request, each is then answered without one, and only once", function()
    local s = fake()
    local h = { article = URL, text = "x", context = "", note = "" }
    T.truthy(s.api:ahead{ { "create_highlight", h }, { "update", "id", { note = "new" }, ABOUT },
        { "save_url", "https://example.org/link" } }.ok)
    T.eq(#s.requests, 1)
    T.eq(#s.messages, 3)
    T.truthy(s.api:create_highlight(h).ok)
    T.truthy(s.api:update("id", { note = "new" }, ABOUT).ok)
    T.eq(#s.requests, 1)
    T.truthy(s.api:create_highlight(h).ok)
    T.eq(#s.requests, 2, "the same one again is sent again")
    -- Refused together: each one sends for itself.
    s.fail = function(_, body) return #body > 1 and { status = 400 } or nil end
    T.eq(s.api:ahead{ { "create_highlight", h }, { "save_url", "https://example.org/2" } }.kind, "rejected")
    T.truthy(s.api:create_highlight(h).ok)
    T.eq(#s.messages, 5)
end)

T.case("batches: under the size the server takes", function()
    local s = fake()
    local list = {}
    for i = 1, 1201 do list[i] = s.api:book_message{ text = "t" .. i } end
    local sizes = {}
    for i, b in ipairs(s.api:batches(list)) do sizes[i] = #b end
    T.same(sizes, { 1201 })
    list = {}
    for i = 1, 5 do list[i] = s.api:book_message{ text = ("x"):rep(700000) } end
    sizes = {}
    for i, b in ipairs(s.api:batches(list)) do sizes[i] = #b end
    T.same(sizes, { 2, 2, 1 })
    T.same(s.api:batches({}), {})
end)
