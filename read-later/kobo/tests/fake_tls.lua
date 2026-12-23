--[[
The certificate side of a fake LuaSec connection, for fake_https.lua.
FakeTls.add(conn, script,
on) gives conn sni, dohandshake, getpeerverification and
getpeercertificate, played from `script`:
  handshake_error   what dohandshake fails with
  verified          false: getpeerverification fails with verify_errors,
                    or with default_error at depth 0
  no_verification   conn gets no getpeerverification
  dns, ip           the certificate's subject alternative names
  fingerprint       the certificate's SHA-256, in hex
`on` hears what the client does: on.sni(name), on.handshake(ok).
]]

local FakeTls = {}

function FakeTls.add(conn, script, on)
    function conn:sni(name)
        on.sni(name)
    end
    function conn:dohandshake()
        local ok = not script.handshake_error
        if on.handshake then
            on.handshake(ok)
        end
        if not ok then
            return nil, script.handshake_error
        end
        return true
    end
    if not script.no_verification then
        function conn:getpeerverification()
            if script.verified == false then
                return false, script.verify_errors or { [0] = { script.default_error } }
            end
            return true
        end
    end
    function conn:getpeercertificate()
        return {
            digest = function() return script.fingerprint or ("00"):rep(32) end,
            extensions = function()
                return { ["2.5.29.17"] = { dNSName = script.dns, iPAddress = script.ip } }
            end,
        }
    end
    return conn
end

return FakeTls
