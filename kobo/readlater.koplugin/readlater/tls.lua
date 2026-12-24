--[[
TLS with the server checked before anything is sent: a server on the internet
against the authorities and its name, the reading server on the owner's
computer by its very certificate, kept at pairing (pair.lua).
]]

local ssl = require("ssl")

local Tls = {}

-- Errors that leave a socket usable: no data or no room right now.
local SOFT = { timeout = true, wantread = true, wantwrite = true }

-- The failure kind of a socket error.
function Tls.io_kind(err)
    return SOFT[err] and "timeout" or "lost"
end

local function is_ip(host)
    return host:match("^%d+%.%d+%.%d+%.%d+$") ~= nil
end

-- LuaSec does not check names. A wildcard stands for one label, the first,
-- above at least two more.
local function name_matches(host, name)
    host, name = host:lower(), name:lower()
    local rest = name:match("^%*(%.[^%.]+%..+)$")
    return host == name or rest ~= nil and host:match("^[^%.]+(%..+)$") == rest
end

-- What the certificate of a server on the internet has against it, as failure
-- kind and text, or nil.
local function check(conn, cert, host)
    local verified, errors = conn:getpeerverification()
    if not verified then
        local _, first = next(type(errors) == "table" and errors or {})
        return "cert", tostring(type(first) == "table" and first[1] or first or "certificate not trusted")
    end
    local names = cert:extensions()["2.5.29.17"] or {}
    names = names[is_ip(host) and "iPAddress" or "dNSName"] or {}
    for _, name in ipairs(names) do
        if name_matches(host, name) then
            return nil
        end
    end
    return "hostname", "certificate is for " .. (names[1] and table.concat(names, ", ") or "another name")
end

--[[
Turns a connected TCP socket into a checked TLS connection to `host`. Every
step waits at most `timeout` seconds. pin: the fingerprint of the one
certificate to accept, whatever name or address it has; true takes any, for
the first request of pairing. cafile: instead of KOReader's own authorities.
Returns the connection and, with a pin, the fingerprint it saw; or nil, the
failure kind, the error, and the connection when there is one to close.
]]
function Tls.wrap(tcp, host, timeout, pin, cafile)
    tcp:setoption("tcp-nodelay", true)
    local conn, err = ssl.wrap(tcp, pin and {
        mode = "client", protocol = "any", verify = "none", options = { "all", "no_sslv2", "no_sslv3" },
    } or {
        mode = "client", protocol = "any", verify = "peer",
        -- So that what is wrong with a certificate is told after the
        -- handshake, in words.
        verifyext = { "lsec_continue" },
        options = { "all", "no_sslv2", "no_sslv3", "no_tlsv1" },
        cafile = cafile or "data/ca-bundle.crt",
    })
    if not conn then
        return nil, "tls", tostring(err)
    end
    if not pin and not is_ip(host) then
        conn:sni(host)
    end
    conn:settimeout(timeout)
    local ok, handshake_err = conn:dohandshake()
    if not ok then
        return nil, SOFT[handshake_err] and "timeout" or "tls", tostring(handshake_err), conn
    end
    local cert = conn:getpeercertificate()
    if not cert then
        return nil, "cert", "the server sent no certificate", conn
    elseif pin then
        local fingerprint = cert:digest("sha256"):lower()
        if pin ~= true and fingerprint ~= pin then
            return nil, "cert", "this is not the computer this e-reader is paired with", conn
        end
        return conn, fingerprint
    end
    local kind, wrong = check(conn, cert, host)
    if kind then
        return nil, kind, wrong, conn
    end
    return conn
end

-- Closes a TLS connection and the socket it was made from, without waiting.
-- LuaSec's close writes to the socket, which hangs while the send buffer is
-- full on a dead link. Shutting the socket down first makes that fail at once.
function Tls.close(conn, tcp)
    local fd = tcp:getfd()
    tcp:setfd(conn:getfd())
    pcall(tcp.shutdown, tcp, "both")
    tcp:setfd(fd)
    conn:close()
end

return Tls
