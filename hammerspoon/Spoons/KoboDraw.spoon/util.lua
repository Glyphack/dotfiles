-- Small helpers shared by the kobodraw files.

local Util = {}

function Util.log(...)
    print("kobodraw:", ...)
end

-- A new table with the entries of base, overridden by those of extra.
function Util.merged(base, extra)
    local out = {}
    for k, v in pairs(base) do out[k] = v end
    for k, v in pairs(extra or {}) do out[k] = v end
    return out
end

-- An hs.drawing color from a color table or a hex string. Anything else is black.
function Util.toColor(value)
    if type(value) == "table" then return value end
    if type(value) == "string" then return { hex = value, alpha = 1 } end
    return { hex = "#000000", alpha = 1 }
end

-- Appends the items of a list to the end of another.
function Util.append(list, items)
    local n = #list
    for i, item in ipairs(items) do list[n + i] = item end
end

-- The HTTP scheme with :// and the host:port of a WebSocket address, or nil
-- when it is not one.
local function httpParts(wsUrl)
    local scheme, hostPort = (wsUrl or ""):match("^(wss?)://([^/]+)")
    if not hostPort then return nil end
    return scheme == "wss" and "https://" or "http://", hostPort
end

-- The hub's HTTP base, like http://127.0.0.1:8787, from its WebSocket address.
function Util.httpBase(wsUrl)
    local scheme, hostPort = httpParts(wsUrl)
    if not hostPort then return "http://127.0.0.1:8787" end
    return scheme .. hostPort
end

-- The hub's live page base, like http://localhost:8787, from its WebSocket
-- address. It always uses localhost, so the page keeps one origin and the
-- token it saved there.
function Util.liveBase(wsUrl)
    local scheme, hostPort = httpParts(wsUrl)
    if not hostPort then return "http://localhost:8787" end
    local base = scheme .. "localhost"
    local port = hostPort:match(":(%d+)$")
    if not port then return base end
    return base .. ":" .. port
end

-- True for an HTTP status code from 200 to 299.
function Util.isSuccess(code)
    return type(code) == "number" and code >= 200 and code < 300
end

-- Brings Hammerspoon to the front so a dialog gets the keyboard, runs fn,
-- then gives the front back to the app that had it. Returns what fn
-- returns.
function Util.inFront(fn)
    local previous = hs.application.frontmostApplication()
    hs.focus()
    local results = table.pack(fn())
    if previous then previous:activate() end
    return table.unpack(results, 1, results.n)
end

-- A string from the network made safe to show: control characters become
-- spaces, the ends are trimmed and it is cut to limit characters. nil when
-- value is not a string or nothing is left.
function Util.cleanText(value, limit)
    if type(value) ~= "string" then return nil end
    local text = value:gsub("%c", " "):match("^%s*(.-)%s*$")
    if text == "" then return nil end
    local length = utf8.len(text)
    if not limit or (length or #text) <= limit then return text end
    if not length then return text:sub(1, limit) end
    return text:sub(1, utf8.offset(text, limit + 1) - 1)
end

return Util
