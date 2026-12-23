local T = require("helper")
local Tls = require("readlater.tls")

local FP = ("ab"):rep(32)

T.case("fingerprints are compared as 64 lowercase hex characters", function()
    local colons = FP:upper():gsub("(..)", "%1:"):sub(1, -2)
    T.eq(Tls.normalize_fingerprint(colons), FP)
    T.eq(Tls.normalize_fingerprint("abcd"), nil)
    T.eq(Tls.normalize_fingerprint(""), nil)
    T.eq(Tls.normalize_fingerprint(nil), nil)
end)

T.case("the peer fingerprint is the certificate's sha256 digest, lowercased", function()
    local asked
    local conn = {
        getpeercertificate = function()
            return { digest = function(__, alg) asked = alg; return FP:upper() end }
        end,
    }
    T.eq(Tls.peer_fingerprint(conn), FP)
    T.eq(asked, "sha256")
    local none = { getpeercertificate = function() return nil end }
    local fp, err = Tls.peer_fingerprint(none)
    T.eq(fp, nil)
    T.truthy(err)
end)

T.case("close shuts the socket down before LuaSec's close", function()
    local order = {}
    local tcp = { fd = -1 }
    function tcp:getfd() return self.fd end
    function tcp:setfd(fd) order[#order + 1] = "setfd " .. fd; self.fd = fd end
    function tcp:shutdown(how) order[#order + 1] = "shutdown " .. how .. " on " .. self.fd end
    local conn = {}
    function conn:getfd() return 7 end
    function conn:close() order[#order + 1] = "close" end
    Tls.close(conn, tcp)
    T.same(order, { "setfd 7", "shutdown both on 7", "setfd -1", "close" })
end)

T.case("a host name is looked up, an IP address is used as it is", function()
    local lookups = 0
    local sock = { dns = { toip = function(name)
        lookups = lookups + 1
        if name == "hub.lan" then return "10.0.0.2" end
        return nil, "host not found"
    end } }
    T.eq(Tls.resolve(sock, "10.0.0.9"), "10.0.0.9")
    T.eq(Tls.resolve(sock, "fe80::1"), "fe80::1")
    T.eq(lookups, 0)
    T.eq(Tls.resolve(sock, "hub.lan"), "10.0.0.2")
    T.eq(lookups, 1)
    local ip, err = Tls.resolve(sock, "nowhere.lan")
    T.eq(ip, nil)
    T.eq(err, "host not found")
    T.eq(Tls.resolve(sock, ""), nil)
end)

T.case("a KOReader without LuaSec gets nil and the load error, not a crash", function()
    local saved_loaded, saved_preload = package.loaded.ssl, package.preload.ssl
    package.loaded.ssl = nil
    package.preload.ssl = function() error("module 'ssl' not found") end
    local ssl, err = Tls.load_ssl()
    package.loaded.ssl, package.preload.ssl = saved_loaded, saved_preload
    T.eq(ssl, nil)
    T.truthy(tostring(err):find("not found", 1, true))
end)

T.case("soft socket errors keep the connection", function()
    T.falsy(Tls.is_fatal(nil))
    T.falsy(Tls.is_fatal("wantread"))
    T.falsy(Tls.is_fatal("wantwrite"))
    T.falsy(Tls.is_fatal("timeout"))
    T.truthy(Tls.is_fatal("closed"))
    T.truthy(Tls.is_fatal("Socket is not connected"))
end)
