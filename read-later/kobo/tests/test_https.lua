local T = require("helper")
local Https = require("readlater.https")
local FakeHttps = require("fake_https")

local function any()
    return true
end

-- A request through the fake web; any https URL is allowed and 1 MB taken
-- unless opts say otherwise.
local function request(web, opts)
    opts.net = web.net
    opts.cafile = opts.cafile or "/test/ca.pem"
    opts.allow = opts.allow or any
    opts.max_bytes = opts.max_bytes or 1024 * 1024
    return Https.request(opts)
end

T.case("parse_url takes https URLs only, without user names or spaces", function()
    T.same(Https.parse_url("https://api.github.com/repos/a/b?x=1#frag"),
        { host = "api.github.com", port = 443, path = "/repos/a/b?x=1" })
    T.same(Https.parse_url("https://Example.COM:8443"), { host = "example.com", port = 8443, path = "/" })
    T.same(Https.parse_url("https://example.com?q"), { host = "example.com", port = 443, path = "/?q" })
    T.falsy(Https.parse_url("http://github.com/x"))
    T.falsy(Https.parse_url("ftp://github.com/x"))
    T.falsy(Https.parse_url("https://user@github.com/x"))
    T.falsy(Https.parse_url("https://github.com/a b"))
    T.falsy(Https.parse_url("https://github.com/a\r\nX-Evil: 1"))
    T.falsy(Https.parse_url("https:///x"))
    T.falsy(Https.parse_url("https://github.com:0/x"))
    T.falsy(Https.parse_url("https://[::1]/x"))
    T.falsy(Https.parse_url("/relative"))
    T.falsy(Https.parse_url(nil))
end)

T.case("resolve_location: absolute as it is, a path on the same host, nothing else", function()
    local base = { host = "github.com", port = 443 }
    T.eq(Https.resolve_location(base, "https://x.example/y"), "https://x.example/y")
    T.eq(Https.resolve_location(base, "/a/b"), "https://github.com/a/b")
    T.eq(Https.resolve_location({ host = "h", port = 8443 }, "/a"), "https://h:8443/a")
    T.eq(Https.resolve_location(base, "//cdn.example/a"), "https://cdn.example/a")
    T.eq(Https.resolve_location(base, "a/b"), nil)
    T.eq(Https.resolve_location(base, nil), nil)
end)

T.case("a GET sends a generic request over checked TLS and reads the body", function()
    local web = FakeHttps.new{ hosts = { ["api.github.com"] = { routes = {
        ["/x"] = { status = 200, body = "hello", headers = { ["Content-Type"] = "text/plain" } },
    } } } }
    local r = request(web, { url = "https://api.github.com/x", accept = "application/vnd.github+json" })
    T.truthy(r.ok, tostring(r.error))
    T.eq(r.body, "hello")
    T.eq(r.headers["content-type"], "text/plain")
    local req = web.requests[1]
    T.eq(req.method, "GET")
    T.eq(req.path, "/x")
    T.same(req.headers, {
        host = "api.github.com",
        ["user-agent"] = "koreader-read-later",
        accept = "application/vnd.github+json",
        ["accept-encoding"] = "identity",
        connection = "close",
    })
    local c = web.connections[1]
    T.eq(c.sni, "api.github.com")
    T.eq(c.port, 443)
    T.eq(c.params.verify, "peer")
    T.eq(c.params.cafile, "/test/ca.pem")
    T.truthy(c.closed, "the connection is closed")
end)

T.case("a chunked body and a body that ends when the connection closes", function()
    local body = string.rep("0123456789", 300)
    local web = FakeHttps.new{ hosts = { ["h.test"] = { routes = {
        ["/chunked"] = { body = body, chunked = 7 },
        ["/close"] = { body = body, no_length = true },
    } } } }
    local r = request(web, { url = "https://h.test/chunked" })
    T.truthy(r.ok, tostring(r.error))
    T.eq(r.body, body)
    r = request(web, { url = "https://h.test/close" })
    T.truthy(r.ok, tostring(r.error))
    T.eq(r.body, body)
end)

T.case("redirects are followed only where allow() says yes, at most MAX_REDIRECTS hops", function()
    local web = FakeHttps.new{ hosts = {
        ["github.com"] = { routes = {
            ["/a"] = { status = 302, headers = { Location = "https://cdn.test/file?sig=1" } },
            ["/rel"] = { status = 301, headers = { Location = "/a" } },
            ["/plain"] = { status = 302, headers = { Location = "http://cdn.test/file" } },
            ["/away"] = { status = 302, headers = { Location = "https://evil.test/file" } },
            ["/none"] = { status = 302 },
            ["/loop"] = { status = 302, headers = { Location = "https://github.com/loop" } },
        } },
        ["cdn.test"] = { routes = { ["/file?sig=1"] = { body = "data" } } },
        ["evil.test"] = { routes = { ["/file"] = { body = "evil" } } },
    } }
    local asked = {}
    local function allow(target)
        asked[#asked + 1] = target.host .. target.path
        if target.host == "evil.test" then
            return false, "evil.test is not GitHub"
        end
        return true
    end
    local r = request(web, { url = "https://github.com/a", allow = allow })
    T.truthy(r.ok, tostring(r.error))
    T.eq(r.body, "data")
    T.eq(r.url, "https://cdn.test/file?sig=1")
    T.same(asked, { "github.com/a", "cdn.test/file?sig=1" })

    r = request(web, { url = "https://github.com/rel", allow = allow })
    T.truthy(r.ok, tostring(r.error))
    T.eq(r.body, "data")

    local before = #web.connections
    r = request(web, { url = "https://github.com/plain", allow = allow })
    T.eq(r.kind, "refused")
    T.eq(r.error, "http is not https")
    T.eq(#web.connections, before + 1, "plain http was never connected to")

    r = request(web, { url = "https://github.com/away", allow = allow })
    T.eq(r.kind, "refused")
    T.eq(r.error, "evil.test is not GitHub")
    for _, c in ipairs(web.connections) do
        T.truthy(c.host ~= "evil.test", "the refused host was connected to")
    end

    r = request(web, { url = "https://github.com/none", allow = allow })
    T.eq(r.kind, "redirects")

    local count = #web.requests
    r = request(web, { url = "https://github.com/loop", allow = allow })
    T.eq(r.kind, "redirects")
    T.eq(r.error, "more than 5 redirects")
    T.eq(#web.requests - count, Https.MAX_REDIRECTS + 1, "the first request and five hops")
end)

T.case("the first URL goes through allow() too; without allow or max_bytes nothing is fetched", function()
    local web = FakeHttps.new{ hosts = { ["h.test"] = { routes = { ["/"] = { body = "x" } } } } }
    local r = request(web, { url = "https://h.test/", allow = function() return false, "no" end })
    T.eq(r.kind, "refused")
    T.eq(#web.connections, 0)
    r = Https.request({ net = web.net, url = "https://h.test/", cafile = "/test/ca.pem", max_bytes = 10 })
    T.eq(r.kind, "bug")
    T.eq(r.error, "Https.request needs allow and max_bytes")
    r = Https.request({ net = web.net, url = "https://h.test/", cafile = "/test/ca.pem", allow = any })
    T.eq(r.kind, "bug")
    T.eq(#web.connections, 0)
end)

T.case("the size cap: refused from Content-Length before reading, or once passed", function()
    local big = string.rep("x", 5000)
    local web = FakeHttps.new{ hosts = { ["h.test"] = { routes = {
        ["/len"] = { body = big },
        ["/chunked"] = { body = big, chunked = 1000 },
        ["/close"] = { body = big, no_length = true },
        ["/fits"] = { body = big },
    } } } }
    local r = request(web, { url = "https://h.test/len", max_bytes = 4999 })
    T.eq(r.kind, "too_large")
    T.eq(r.size, 5000)
    for _, path in ipairs({ "/chunked", "/close" }) do
        T.eq(request(web, { url = "https://h.test" .. path, max_bytes = 4999 }).kind, "too_large", path)
    end
    r = request(web, { url = "https://h.test/fits", max_bytes = 5000 })
    T.truthy(r.ok)
    T.eq(#r.body, 5000)
end)

T.case("a body cut short, a stalled server and the deadline fail plainly", function()
    local web = FakeHttps.new{ hosts = {
        ["h.test"] = { routes = {
            ["/cut"] = { body = string.rep("z", 3000), cut = 1000 },
            ["/cutchunk"] = { body = string.rep("z", 3000), chunked = 1000, cut = 1500 },
            ["/slow"] = { body = string.rep("z", 100000) },
        } },
        ["stall.test"] = { stall = true, routes = { ["/x"] = { body = string.rep("z", 3000), cut = 10 } } },
    } }
    local r = request(web, { url = "https://h.test/cut" })
    T.eq(r.kind, "lost")
    r = request(web, { url = "https://h.test/cutchunk" })
    T.eq(r.kind, "lost")
    r = request(web, { url = "https://stall.test/x" })
    T.eq(r.kind, "timeout")
    web.tick = 1
    r = request(web, { url = "https://h.test/slow", deadline = 5 })
    T.eq(r.kind, "timeout")
    T.eq(r.error, "took longer than 5 seconds")
end)

T.case("an answer other than 2xx comes back as status with its headers and body", function()
    local web = FakeHttps.new{ hosts = { ["h.test"] = { routes = {
        ["/limit"] = { status = 403, headers = { ["X-RateLimit-Remaining"] = "0" }, body = "{}" },
    } } } }
    local r = request(web, { url = "https://h.test/limit" })
    T.eq(r.kind, "status")
    T.eq(r.status, 403)
    T.eq(r.headers["x-ratelimit-remaining"], "0")
    T.eq(r.body, "{}")
    r = request(web, { url = "https://h.test/missing" })
    T.eq(r.status, 404)
    T.eq(r.body, "not found")
end)

T.case("an untrusted certificate or another name: refused before anything is sent", function()
    local web = FakeHttps.new{ hosts = {
        ["bad.test"] = { verified = false, routes = { ["/"] = { body = "x" } } },
        ["other.test"] = { san = { "*.elsewhere.test" }, routes = { ["/"] = { body = "x" } } },
        ["shake.test"] = { handshake_error = "certificate verify failed" },
    } }
    local r = request(web, { url = "https://bad.test/" })
    T.eq(r.kind, "cert")
    T.eq(r.error, "unable to get local issuer certificate")
    T.eq(web.connections[1].received, 0)
    T.truthy(web.connections[1].closed)
    r = request(web, { url = "https://other.test/" })
    T.eq(r.kind, "hostname")
    T.eq(web.connections[2].received, 0)
    r = request(web, { url = "https://shake.test/" })
    T.eq(r.kind, "cert")
    T.eq(#web.requests, 0)
end)

T.case("no LuaSec, no CA bundle, an unknown host and a refused connection", function()
    local web = FakeHttps.new{ hosts = { ["down.test"] = { connect_error = "connection refused" } } }
    local opts = { url = "https://down.test/", allow = any, max_bytes = 10 }
    opts.net = { socket = web.net.socket }
    T.eq(Https.request(opts).kind, "no_tls")
    local VerifiedTls = require("readlater.verified_tls")
    local saved = VerifiedTls.CA_PATHS
    VerifiedTls.CA_PATHS = { "/nonexistent/ca.pem" }
    opts.net = web.net
    local r = Https.request(opts)
    VerifiedTls.CA_PATHS = saved
    T.eq(r.kind, "no_ca")
    T.eq(#web.connections, 0)
    T.eq(request(web, { url = "https://nowhere.test/" }).kind, "resolve")
    T.eq(request(web, { url = "https://down.test/" }).kind, "connect")
end)

T.case("a reply that is not HTTP, a bad chunk and too many headers are bad_reply", function()
    local many = {}
    for i = 1, 120 do
        many["X-H" .. i] = "v"
    end
    local web = FakeHttps.new{ hosts = { ["h.test"] = { routes = {
        ["/junk"] = { raw = "SSH-2.0-OpenSSH\r\n\r\n" },
        ["/chunk"] = { raw = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\nabc\r\n0\r\n\r\n" },
        ["/headers"] = { headers = many, body = "x" },
        ["/length"] = { raw = "HTTP/1.1 200 OK\r\nContent-Length: -5\r\n\r\n" },
    } } } }
    for _, path in ipairs({ "/junk", "/chunk", "/headers", "/length" }) do
        T.eq(request(web, { url = "https://h.test" .. path }).kind, "bad_reply", path)
    end
end)

T.case("a POST sends its method, extra headers and the body with its length", function()
    local web = FakeHttps.new{ hosts = { ["api.test"] = { routes = {
        ["POST /messages/"] = { status = 201, body = '{"id":"h1"}' },
        ["POST /empty"] = { status = 204 },
    } } } }
    local body = '{"text":"a passage"}'
    local r = request(web, { method = "POST", url = "https://api.test/messages/", body = body,
        headers = { Authorization = "Bearer abc", ["Content-Type"] = "application/json" } })
    T.truthy(r.ok, tostring(r.error))
    T.eq(r.status, 201)
    T.eq(r.body, '{"id":"h1"}')
    local req = web.requests[1]
    T.eq(req.method, "POST")
    T.eq(req.path, "/messages/")
    T.eq(req.body, body)
    T.same(req.headers, {
        host = "api.test",
        ["user-agent"] = "koreader-read-later",
        accept = "*/*",
        ["accept-encoding"] = "identity",
        connection = "close",
        authorization = "Bearer abc",
        ["content-type"] = "application/json",
        ["content-length"] = tostring(#body),
    })
    T.same(req.header_lines, {
        "Host: api.test", "User-Agent: koreader-read-later", "Accept: */*", "Accept-Encoding: identity",
        "Connection: close", "Authorization: Bearer abc", "Content-Type: application/json",
        "Content-Length: " .. #body,
    }, "the extra headers come sorted, the length last")

    r = request(web, { method = "POST", url = "https://api.test/empty" })
    T.truthy(r.ok, tostring(r.error))
    T.eq(r.status, 204)
    T.eq(r.body, "", "a 204 has an empty body")
    T.eq(web.requests[2].headers["content-length"], "0", "a POST says its length, also 0")
end)

T.case("a GET without a body sends no Content-Length", function()
    local web = FakeHttps.new{ hosts = { ["h.test"] = { routes = { ["/x"] = { body = "x" } } } } }
    local r = request(web, { url = "https://h.test/x" })
    T.truthy(r.ok)
    T.eq(web.requests[1].method, "GET")
    T.eq(web.requests[1].headers["content-length"], nil)
end)

T.case("any 2xx is a success, with its body read", function()
    local web = FakeHttps.new{ hosts = { ["h.test"] = { routes = {
        ["/created"] = { status = 201, body = "made" },
        ["/accepted"] = { status = 202, body = "later", chunked = 2 },
        ["/reset"] = { status = 205, headers = { ["Content-Length"] = "10" } },
    } } } }
    local r = request(web, { method = "POST", url = "https://h.test/created", body = "x" })
    T.truthy(r.ok)
    T.eq(r.status, 201)
    T.eq(r.body, "made")
    r = request(web, { url = "https://h.test/accepted" })
    T.eq(r.status, 202)
    T.eq(r.body, "later")
    r = request(web, { url = "https://h.test/reset" })
    T.truthy(r.ok, tostring(r.error))
    T.eq(r.body, "", "a 205 has no body whatever its headers say")
end)

T.case("a failed answer carries its status, headers and body, the body cut at ERROR_BODY_BYTES", function()
    local big = string.rep("e", Https.ERROR_BODY_BYTES + 5000)
    local web = FakeHttps.new{ hosts = { ["api.test"] = { routes = {
        ["/bad"] = { status = 400, body = '{"detail":"passage not found"}' },
        ["/slow"] = { status = 429, headers = { ["Retry-After"] = "12" }, body = "" },
        ["/big"] = { status = 500, body = big },
        ["/bigchunked"] = { status = 500, body = big, chunked = 5000 },
        ["/bigclose"] = { status = 500, body = big, no_length = true },
        ["/cut"] = { status = 502, body = "half of it", cut = 4 },
        ["/notmod"] = { status = 304, headers = { ["Content-Length"] = "100" } },
    } } } }
    local r = request(web, { method = "POST", url = "https://api.test/bad", body = "{}" })
    T.falsy(r.ok)
    T.eq(r.kind, "status")
    T.eq(r.status, 400)
    T.eq(r.error, "HTTP 400")
    T.eq(r.body, '{"detail":"passage not found"}')
    T.eq(r.url, "https://api.test/bad")

    r = request(web, { url = "https://api.test/slow" })
    T.eq(r.kind, "status")
    T.eq(r.status, 429)
    T.eq(r.headers["retry-after"], "12")
    T.eq(r.body, "")

    for _, path in ipairs({ "/big", "/bigchunked", "/bigclose" }) do
        r = request(web, { url = "https://api.test" .. path, max_bytes = 10 })
        T.eq(r.kind, "status", path .. ": max_bytes is for 2xx bodies only")
        T.eq(r.status, 500, path)
        T.eq(#r.body, Https.ERROR_BODY_BYTES, path)
    end

    r = request(web, { url = "https://api.test/cut" })
    T.eq(r.kind, "status", "a body cut short still reports the status")
    T.eq(r.status, 502)
    T.eq(r.body, "half")

    r = request(web, { url = "https://api.test/notmod" })
    T.eq(r.kind, "status")
    T.eq(r.status, 304)
    T.eq(r.body, "", "a 304 has no body")
end)

T.case("only a GET follows a redirect; a POST fails as redirects without a second request", function()
    local web = FakeHttps.new{ hosts = {
        ["api.test"] = { routes = {
            ["/messages"] = { status = 301, headers = { Location = "https://api.test/messages/" } },
            ["/messages/"] = { status = 201, body = "made" },
            ["/temp"] = { status = 307, headers = { Location = "https://api.test/messages/" } },
        } },
    } }
    local r = request(web, { method = "POST", url = "https://api.test/messages", body = "{}",
        headers = { Authorization = "Bearer abc" } })
    T.eq(r.kind, "redirects")
    T.eq(r.status, 301)
    T.eq(r.error, "a redirect of a POST is not followed")
    T.eq(r.headers.location, "https://api.test/messages/")
    T.eq(#web.requests, 1, "not sent again")
    r = request(web, { method = "POST", url = "https://api.test/temp", body = "{}" })
    T.eq(r.kind, "redirects")
    T.eq(r.status, 307)
    r = request(web, { url = "https://api.test/messages" })
    T.truthy(r.ok, "a GET follows it")
    T.eq(r.url, "https://api.test/messages/")
end)

T.case("a method, header or body that cannot be sent is a bug, and nothing is connected", function()
    local web = FakeHttps.new{ hosts = { ["h.test"] = { routes = { ["/"] = { body = "x" } } } } }
    local bad = {
        { method = "PUT" },
        { method = "PATCH" },
        { method = "DELETE" },
        { method = "HEAD" },
        { method = "GET /evil HTTP/1.1\r\nX:" },
        { method = "get" },
        { headers = { ["X-Evil"] = "a\r\nInjected: 1" } },
        { headers = { ["X-Evil"] = "a\nInjected: 1" } },
        { headers = { ["X-Evil"] = "a\0b" } },
        { headers = { ["X-Evil\r\nInjected"] = "1" } },
        { headers = { ["X Evil"] = "1" } },
        { headers = { [""] = "1" } },
        { headers = { ["X-Table"] = {} } },
        { headers = { Host = "evil.test" } },
        { headers = { ["content-length"] = "0" } },
        { headers = { ["Transfer-Encoding"] = "chunked" } },
        { headers = { Accept = "text/html" } },
        { headers = { ["X-A"] = "1", ["x-a"] = "2" } },
        { headers = "Authorization: x" },
        { body = 42 },
        { accept = "a\r\nX: 1" },
    }
    for i, opts in ipairs(bad) do
        opts.url = "https://h.test/"
        local r = request(web, opts)
        T.eq(r.kind, "bug", "case " .. i)
        T.truthy(r.error, "case " .. i .. " says why")
    end
    T.eq(#web.connections, 0, "nothing was connected")
    local r = request(web, { url = "https://h.test/", headers = { ["X-Count"] = 3, ["X-Tab-Free"] = "a b" } })
    T.truthy(r.ok, tostring(r.error))
    T.eq(web.requests[1].headers["x-count"], "3")
end)

T.case("the fake web answers a host's queue in order before its routes", function()
    local web = FakeHttps.new{ hosts = { ["h.test"] = {
        queue = { { status = 429, headers = { ["Retry-After"] = "1" } }, function(req) return { status = 201, body = req.body } end },
        routes = { ["/x"] = { body = "route" } },
    } } }
    T.eq(request(web, { method = "POST", url = "https://h.test/x", body = "a" }).status, 429)
    T.eq(request(web, { method = "POST", url = "https://h.test/x", body = "b" }).body, "b")
    T.eq(request(web, { method = "POST", url = "https://h.test/x", body = "c" }).body, "route")
end)
