--[[
TLS with the server's certificate checked for real: against the authorities
for servers on the internet (wrap), and against the one kept at pairing for
the reading server on the owner's computer (wrap_pinned).

LuaSec verifies the chain against the CA bundle KOReader uses, and since
LuaSec's wrap does not check names, the host name is then matched against
the certificate's subject alternative names here. Both happen right after
the handshake, before the caller sends anything.

LuaSocket and LuaSec come in as a `net` table { socket, ssl }, so tests can
pass fakes.
]]

local Tls = require("readlater.tls")

local VerifiedTls = {}

-- Where KOReader keeps its CA bundle (relative to its folder, which is the
-- working directory), then where Linux systems keep theirs. Used when this
-- LuaSec cannot say which bundle it uses.
VerifiedTls.CA_PATHS = {
    "data/ca-bundle.crt",
    "/etc/ssl/certs/ca-certificates.crt",
    "/etc/pki/tls/certs/ca-bundle.crt",
    "/etc/ssl/cert.pem",
}

-- Settings for ssl.wrap: as KOReader's own https, plus lsec_continue so
-- that a certificate problem is reported in words after the handshake
-- instead of as a bare handshake failure. The result of the check is read
-- right after the handshake and nothing is sent unless it passed.
VerifiedTls.PARAMS = {
    mode = "client",
    protocol = "any",
    verify = "peer",
    verifyext = { "lsec_continue" },
    options = { "all", "no_sslv2", "no_sslv3", "no_tlsv1" },
}

-- The CA bundle to verify against: the one KOReader's LuaSec found, else
-- the first of CA_PATHS that exists. nil when there is none.
function VerifiedTls.find_cafile(ssl, exists)
    if ssl and type(ssl.get_system_ca) == "function" then
        local ok, path = pcall(ssl.get_system_ca)
        if ok and type(path) == "string" and path ~= "" then
            return path
        end
    end
    exists = exists or function(path)
        local f = io.open(path, "rb")
        if f then
            f:close()
            return true
        end
        return false
    end
    for _, path in ipairs(VerifiedTls.CA_PATHS) do
        if exists(path) then
            return path
        end
    end
    return nil
end

-- True when a certificate name (from the subject alternative names)
-- covers the host. A wildcard stands for exactly one whole label, only as
-- the first label, and only above at least two more labels: *.example.com
-- covers mail.example.com, not example.com nor a.b.example.com.
function VerifiedTls.name_matches(host, name)
    if type(host) ~= "string" or type(name) ~= "string" then
        return false
    end
    host = host:lower():gsub("%.$", "")
    name = name:lower():gsub("%.$", "")
    if host == "" or name == "" then
        return false
    end
    if name:sub(1, 2) == "*." then
        local rest = name:sub(3)
        if not rest:find(".", 1, true) or rest:find("*", 1, true) then
            return false
        end
        local first, host_rest = host:match("^([^%.]+)%.(.+)$")
        return first ~= nil and host_rest == rest
    end
    if name:find("*", 1, true) then
        return false
    end
    return host == name
end

-- True when the certificate's subject alternative names cover the host:
-- a DNS name for a host name, an IP address for an IP address.
function VerifiedTls.host_matches(host, dns_names, ip_names)
    if Tls.is_ip(host) then
        for _, ip in ipairs(ip_names or {}) do
            if tostring(ip):lower() == host:lower() then
                return true
            end
        end
        return false
    end
    for _, name in ipairs(dns_names or {}) do
        if VerifiedTls.name_matches(host, name) then
            return true
        end
    end
    return false
end

-- The names a LuaSec certificate carries in its subject alternative names.
local function cert_names(cert)
    local ok, ext = pcall(function() return cert:extensions() end)
    local san = ok and type(ext) == "table" and ext["2.5.29.17"] or nil
    if type(san) ~= "table" then
        return {}, {}
    end
    return san.dNSName or {}, san.iPAddress or {}
end

-- The first error text of LuaSec's getpeerverification result.
local function verification_text(errs)
    if type(errs) == "string" then
        return errs
    end
    if type(errs) == "table" then
        for depth = 0, 10 do
            local list = errs[depth]
            if type(list) == "table" and list[1] then
                return tostring(list[1])
            elseif type(list) == "string" then
                return list
            end
        end
        for _, list in pairs(errs) do
            if type(list) == "table" and list[1] then
                return tostring(list[1])
            end
        end
    end
    return "certificate not trusted"
end

--[[
Turns a connected TCP socket into a checked TLS connection to `host`:
the handshake (with SNI for a host name), the chain verified against
`cafile`, then the host name against the certificate. Every socket step
waits at most `timeout` seconds.

Returns the LuaSec connection, or nil, a failure kind (tls, cert,
hostname or timeout), the error text and the LuaSec connection when one
was made, for the caller to close. After ssl.wrap the TLS connection owns
the socket.
]]
function VerifiedTls.wrap(net, tcp, host, cafile, timeout)
    if tcp.setoption then
        tcp:setoption("tcp-nodelay", true)
    end
    local params = {}
    for k, v in pairs(VerifiedTls.PARAMS) do
        params[k] = v
    end
    params.cafile = cafile
    local conn, werr = net.ssl.wrap(tcp, params)
    if not conn then
        return nil, "tls", tostring(werr)
    end
    if not Tls.is_ip(host) and conn.sni then
        conn:sni(host)
    end
    conn:settimeout(timeout)
    local ok, herr = conn:dohandshake()
    if not ok then
        local text = tostring(herr)
        local kind = "tls"
        if text:find("certificate", 1, true) then
            kind = "cert"
        elseif not Tls.is_fatal(herr) then
            kind = "timeout"
        end
        return nil, kind, text, conn
    end
    if type(conn.getpeerverification) ~= "function" then
        return nil, "cert", "this LuaSec cannot report the certificate check", conn
    end
    local verified, errs = conn:getpeerverification()
    if not verified then
        return nil, "cert", verification_text(errs), conn
    end
    local cert = conn:getpeercertificate()
    if not cert then
        return nil, "cert", "the server sent no certificate", conn
    end
    local dns, ips = cert_names(cert)
    if not VerifiedTls.host_matches(host, dns, ips) then
        return nil, "hostname", "certificate is for " .. (#dns > 0 and table.concat(dns, ", ") or "another name"), conn
    end
    return conn
end

--[[
The same for a server that has a certificate of its own, which the device
kept when it was paired (pair.lua): no authority signs it, so the check is
that it is that very certificate, by its SHA-256. `pin` is that fingerprint,
or true for the first request of pairing, which takes any certificate and
tells which one it saw. Returns the connection and the fingerprint, or nil,
the kind, the error and the connection made so far, as wrap does. Nothing is
sent before this returns.
]]
function VerifiedTls.wrap_pinned(net, tcp, pin, timeout)
    if tcp.setoption then
        tcp:setoption("tcp-nodelay", true)
    end
    local conn, werr = net.ssl.wrap(tcp, Tls.PARAMS)
    if not conn then
        return nil, "tls", tostring(werr)
    end
    conn:settimeout(timeout)
    local ok, herr = conn:dohandshake()
    if not ok then
        return nil, Tls.is_fatal(herr) and "tls" or "timeout", tostring(herr), conn
    end
    local fingerprint, ferr = Tls.peer_fingerprint(conn)
    if not fingerprint then
        return nil, "cert", tostring(ferr), conn
    end
    if pin ~= true and fingerprint ~= pin then
        return nil, "cert", "this is not the computer this e-reader is paired with", conn
    end
    return conn, fingerprint
end

return VerifiedTls
