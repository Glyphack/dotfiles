--[[
What the TLS connections share: loading LuaSec, the fingerprint of a
certificate, the kinds of socket errors, looking up a name and closing. The
checks of certificates are in verified_tls.lua.

LuaSocket and LuaSec come in as a `net` table { socket, ssl }, so tests can
pass fakes.
]]

local Tls = {}

-- Settings for ssl.wrap for a server with a certificate of its own. verify is
-- none because the certificate is checked by its fingerprint after the
-- handshake (VerifiedTls.wrap_pinned).
Tls.PARAMS = {
    mode = "client",
    protocol = "any",
    verify = "none",
    options = { "all", "no_sslv2", "no_sslv3" },
}

-- Loads LuaSec. Returns the module, or nil and the load error when this
-- KOReader build has none.
function Tls.load_ssl()
    local ok, mod = pcall(require, "ssl")
    if ok and type(mod) == "table" and type(mod.wrap) == "function" then
        return mod
    end
    return nil, ok and "ssl has no wrap function" or tostring(mod)
end

-- Errors that leave a socket usable: no data or no room right now.
local SOFT_ERRORS = { timeout = true, wantread = true, wantwrite = true }

-- True when a LuaSocket or LuaSec error means the connection is gone.
function Tls.is_fatal(err)
    return err ~= nil and not SOFT_ERRORS[err]
end

-- The failure kind of a socket error: lost when the connection is gone,
-- else timeout.
function Tls.io_kind(err)
    return Tls.is_fatal(err) and "lost" or "timeout"
end

-- A fingerprint as 64 lowercase hex characters, or nil when the text is
-- not one. Colons and upper case are accepted.
function Tls.normalize_fingerprint(text)
    if type(text) ~= "string" then
        return nil
    end
    local fp = (text:lower():gsub("[^0-9a-f]", ""))
    if #fp ~= 64 then
        return nil
    end
    return fp
end

-- SHA-256 fingerprint of the certificate the peer sent: the digest of its
-- DER form as 64 lowercase hex characters. Returns nil and an error when
-- there is none.
function Tls.peer_fingerprint(conn)
    local cert, err = conn:getpeercertificate()
    if not cert then
        return nil, err or "no certificate"
    end
    local hex, derr = cert:digest("sha256")
    if not hex then
        return nil, derr or "no certificate digest"
    end
    local fp = Tls.normalize_fingerprint(hex)
    if not fp then
        return nil, "unexpected certificate digest " .. tostring(hex)
    end
    return fp
end

-- True when the host is written as an IPv4 or IPv6 address.
function Tls.is_ip(host)
    return host:match("^%d+%.%d+%.%d+%.%d+$") ~= nil or host:find(":", 1, true) ~= nil
end

-- Turns a host name into an IP address. Blocks while a name is looked up;
-- an IP address comes back at once. Returns nil and an error when the name
-- is unknown.
function Tls.resolve(socket, host)
    if type(host) ~= "string" or host == "" then
        return nil, "no address"
    end
    if Tls.is_ip(host) then
        return host
    end
    local dns = socket.dns
    if not (dns and dns.toip) then
        return nil, "no resolver"
    end
    local ip, err = dns.toip(host)
    if not ip then
        return nil, err or "host not found"
    end
    return ip
end

-- Closes a TLS connection and the plain socket `tcp` it was made from,
-- without waiting. LuaSec's close writes a close_notify on a blocking socket,
-- which hangs while the send buffer is full on a dead link. Shutting the
-- socket down first makes that write fail at once.
function Tls.close(conn, tcp)
    if tcp and tcp.setfd and tcp.getfd and tcp.shutdown and conn.getfd then
        local invalid = tcp:getfd()
        tcp:setfd(conn:getfd())
        pcall(tcp.shutdown, tcp, "both")
        tcp:setfd(invalid)
    end
    conn:close()
end

return Tls
