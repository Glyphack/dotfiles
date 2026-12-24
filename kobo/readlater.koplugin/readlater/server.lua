--[[
The server between the device and Obsidian. It has two requests, the same on
the computer and behind the API:

  GET /inbox       every article in the Inbox with its text and its
                   highlights, and `waiting`: the articles with messages that
                   are not in Obsidian yet. Its ETag is sent back the next
                   time, and while it is the same the answer is only a 304
  POST /messages   what the owner did on the device, a list of messages

So a waiting article can be older than what the device already sent. The
engine then sends but takes nothing. With the computer nothing ever waits.

An article's id is its address. A highlight has none on the server:
Server.highlight_id makes one from the article, the passage and the sentence
around it, so it is the same each time.

update and delete need `about`, what the message must say besides the change:
for a highlight { article, text, context, was }, for an article { was,
read_at }. was is the note the device last knew: Obsidian replaces a note, or
removes a highlight, only when its file still has that one.

Every call is one HTTPS request through the injected client (https.lua), so
tests pass a fake. Results are { ok = true, ... } or { ok = false, kind,
error, status }. The kinds this module adds to the transport kinds of the
client:
  token         no token set, not paired, or the server answered 401 or 403
  rejected      the server refused what was sent: 4xx (error says what it
                said, shortened). It concerns that message, not the
                connection
  status        any other answer that is not 2xx. Also 404, when the address
                is another server's, and 429
  bad_reply     a 2xx answer that is not what is expected
  bad_request   the body given cannot be written as JSON (a bug)

Requests go only to the host and port of `base`. The access token is a
secret: it goes into the Authorization header and nowhere else, and is cut
out of every error text this module returns.
]]

local Placement = require("readlater.placement")
local bit = require("bit")

local Server = {}
Server.__index = Server

-- What the server takes in one request (the API's limit is 1.9 MB; some room
-- is left).
Server.MAX_BYTES = 1800000
-- Largest answer read: the Inbox with every text.
Server.MAX_ANSWER = 16 * 1024 * 1024
-- Characters of the server's error text kept in an error.
Server.ERROR_CHARS = 300
-- The failures after which a paired computer is looked for on the network:
-- nothing answers at its address, or another computer does.
Server.MOVED = { connect = true, timeout = true, resolve = true, cert = true, tls = true }

local function failure(kind, fields)
    fields = fields or {}
    fields.ok = false
    fields.kind = kind
    return fields
end

-- `value` with every JSON null removed at any depth. Tables are changed in
-- place.
local function strip_nulls(value, null)
    for k, v in pairs(value) do
        if v == null then
            value[k] = nil
        elseif type(v) == "table" then
            strip_nulls(v, null)
        end
    end
    return value
end

-- Splits `base` (https://host or https://host:port) into host and port.
-- nil and why for anything else. settings.lua checks api_base with it.
function Server.parse_base(base)
    if type(base) ~= "string" then
        return nil, "no base URL"
    end
    local host, port = base:match("^[hH][tT][tT][pP][sS]://([%w%.%-]+):?(%d*)/?$")
    if not host then
        return nil, "the base URL is not https://host[:port]"
    end
    port = port == "" and 443 or tonumber(port)
    if port < 1 or port > 65535 then
        return nil, "bad port in the base URL"
    end
    return host:lower(), port
end

--[[
opts:
  side      an entry of sides.lua
  net       { socket, ssl } for the client
  token     function returning the access token
  base      the address, https://host[:port]
  pin       for a paired side: function returning the fingerprint of the
            certificate of the computer the device is paired with
  relocate  optional, for a paired side: function(pin) returning the new base
            when the computer is found at another address, or nil
  kept      optional: the file that keeps the last Inbox, so that it is not
            downloaded again while it is the same
  deadline  passed to every request
  cafile    certificate file for the client (only the bench)
  https     the HTTPS client (https.lua when not given)
  time      the device's clock (os.time when not given)
Returns the server, or nil and why when base is not an https URL.
]]
function Server.new(opts)
    local host, port = Server.parse_base(opts.base)
    if not host then
        return nil, port
    end
    return setmetatable({
        https = opts.https or require("readlater.https"),
        codec = require("readlater.jsoncodec"),
        time = opts.time or os.time,
        side = opts.side,
        net = opts.net,
        token = opts.token,
        base = opts.base:gsub("/$", ""),
        host = host,
        port = port,
        pin = opts.pin,
        relocate = opts.relocate,
        deadline = opts.deadline,
        kept = opts.kept,
        cafile = opts.cafile,
        -- The messages ahead() sent, for the calls that come after it.
        taken = {},
    }, Server)
end

-- True for the host and port of base only. The client asks it for every
-- URL, redirects included.
function Server:allow(target)
    return target.host == self.host and target.port == self.port
end

-- `text` shortened to ERROR_CHARS on one line, with the token cut out.
function Server:clean(text, token)
    text = tostring(text or ""):gsub("%s+", " ")
    if token and token ~= "" then
        local at = text:find(token, 1, true)
        while at do
            text = text:sub(1, at - 1) .. "[token]" .. text:sub(at + #token)
            at = text:find(token, 1, true)
        end
    end
    if #text > Server.ERROR_CHARS then
        text = text:sub(1, Server.ERROR_CHARS) .. "..."
    end
    return text
end

--[[
One request: method, path, a body table sent as JSON, and the ETag of an
answer the caller still has. Returns the client's result for a 2xx answer,
else a failure of this module's kinds (status 304 when that ETag is right).
]]
function Server:request(method, path, body, etag)
    local token = self.token()
    if type(token) ~= "string" or token == "" then
        return failure("token", { error = "no access token is set" })
    end
    -- A paired side talks to the certificate it was paired with and to no
    -- other: without one nothing is sent, and there is no way around it.
    local pin
    if self.side.paired then
        pin = self.pin and self.pin()
        if type(pin) ~= "string" or pin == "" then
            return failure("token", { error = "this e-reader is not paired with a computer" })
        end
    end
    local headers = { ["Authorization"] = "Bearer " .. token, ["If-None-Match"] = etag }
    local data
    if body ~= nil then
        local ok, encoded = pcall(self.codec.encode, body)
        if not ok then
            return failure("bad_request", { error = self:clean(encoded, token) })
        end
        data = encoded
        headers["Content-Type"] = "application/json"
    end
    local function ask()
        return self.https.request({
            net = self.net,
            method = method,
            url = self.base .. path,
            headers = headers,
            accept = "application/json",
            body = data,
            allow = function(target) return self:allow(target) end,
            max_bytes = Server.MAX_ANSWER,
            deadline = self.deadline,
            cafile = self.cafile,
            pin = pin,
        })
    end
    local r = ask()
    if not r.ok and pin and self.relocate and not self.relocated and Server.MOVED[r.kind] then
        -- The computer may have another address now. It is looked for once;
        -- the certificate decides whether it is the one.
        self.relocated = true
        local base = self.relocate(pin)
        local host, port = Server.parse_base(base)
        if host and base ~= self.base then
            self.base, self.host, self.port = base, host, port
            r = ask()
        end
    end
    local status = r.status
    if r.ok then
        return r
    elseif r.kind ~= "status" then
        return failure(r.kind, { error = self:clean(r.error or r.kind, token) })
    elseif status == 401 or status == 403 then
        return failure("token", { status = status, error = "the access token was not accepted" })
    elseif status == 404 then
        -- No answer of such a server: the address is another one's.
        return failure("status", { status = status, error = "HTTP 404, is the address right?" })
    elseif status >= 400 and status < 500 and status ~= 429 then
        return failure("rejected", { status = status, error = self:clean(r.body, token) })
    end
    local said = self:clean(r.body, token)
    return failure("status", { status = status, error = "HTTP " .. status .. (said ~= "" and (" " .. said) or "") })
end

-- 64 bits of FNV-1a as 16 hex digits: a name for a text, no secret.
function Server.hash(text)
    local h = 0xcbf29ce484222325ULL
    for i = 1, #text do
        h = bit.bxor(h, text:byte(i)) * 0x100000001b3ULL
    end
    return bit.tohex(h)
end

function Server.highlight_id(article, text, context)
    return Server.hash(table.concat({ article, Placement.normalize(text), Placement.normalize(context) }, "\0"))
end

-- Reading.

-- The highlights of an article of the server.
local function highlights(a)
    local out = {}
    for _, h in ipairs(type(a.highlights) == "table" and a.highlights or {}) do
        if type(h) == "table" and type(h.text) == "string" and h.text ~= "" then
            local context = type(h.context) == "string" and h.context or ""
            out[#out + 1] = {
                id = Server.highlight_id(a.url, h.text, context),
                text = h.text, context = context, note = type(h.note) == "string" and h.note or "",
            }
        end
    end
    return out
end

-- An article of the server as the engine takes it.
local function article(a, waiting)
    local function text(v)
        return type(v) == "string" and v ~= "" and v or nil
    end
    return {
        id = a.url, title = text(a.title), author = text(a.author), site_name = text(a.site),
        note = text(a.note) or "", progress = tonumber(a.progress) or 0, progress_at = text(a.progress_at),
        html = text(a.html) or "", waiting = waiting,
        -- What the device already sent may be missing in one that waits.
        highlights = waiting and {} or highlights(a),
    }
end

-- The Inbox kept in the file of opts.kept: its ETag on the first line, then the
-- answer as it came. nil when there is none.
local function read_kept(path)
    local f = path and io.open(path, "rb")
    if not f then
        return nil
    end
    local etag, body = f:read("*l", "*a")
    f:close()
    -- It becomes a header, so nothing else than what an ETag looks like.
    if etag and etag:match('^W?/?"%w+"$') then
        return etag, body
    end
end

-- When it cannot be written the Inbox is downloaded again next time.
local function keep(path, etag, body)
    local tmp = path .. ".tmp"
    local f = io.open(tmp, "wb")
    if not f then
        return
    end
    local written = f:write(etag, "\n", body)
    if f:close() and written then
        os.rename(tmp, path)
    else
        os.remove(tmp)
    end
end

--[[
The Inbox: { ok = true, articles }, each { id, title, author, site_name, note,
progress, progress_at, html, waiting, highlights }, a highlight being { id,
text, context, note }.
]]
function Server:inbox()
    local etag, body = read_kept(self.kept)
    local r = self:request("GET", "/inbox", nil, etag)
    local same = etag and r.status == 304
    if not r.ok and not same then
        return r
    end
    if not same then
        body = r.body or ""
    end
    local doc, err = self.codec.decode(body)
    if same and not (type(doc) == "table" and type(doc.articles) == "table" and type(doc.waiting) == "table") then
        -- The file is damaged: without it the whole answer comes.
        os.remove(self.kept)
        self.kept = nil
        return self:inbox()
    end
    if type(doc) ~= "table" then
        return failure("bad_reply", { status = r.status, error = "the answer is not JSON: " .. tostring(err) })
    end
    strip_nulls(doc, self.codec.null)
    if type(doc.articles) ~= "table" or type(doc.waiting) ~= "table" then
        return failure("bad_reply", { status = r.status, error = "the server's answer has no inbox" })
    end
    if self.kept and not same and r.headers.etag then
        keep(self.kept, r.headers.etag, body)
    end
    local waiting, articles = {}, {}
    for _, url in ipairs(doc.waiting) do
        waiting[url] = true
    end
    for _, a in ipairs(doc.articles) do
        if type(a) == "table" and type(a.url) == "string" and a.url ~= "" then
            articles[#articles + 1] = article(a, waiting[a.url] == true)
        end
    end
    return { ok = true, articles = articles }
end

-- Whether the server answers and takes the token.
function Server:check_token()
    local r = self:inbox()
    return r.ok and { ok = true } or r
end

-- Sending.

-- An ISO time in UTC, now when `seconds` is not known.
function Server:iso(seconds)
    return os.date("!%Y-%m-%dT%H:%M:%SZ", seconds or self.time())
end

function Server:message(kind, article, body, at)
    return { kind = kind, article = article, body = body, at = self:iso(at) }
end

-- What makes a message the same as another one, apart from its time.
local function key(message)
    local parts = {}
    for name, value in pairs(message.body) do
        parts[#parts + 1] = name .. "\0" .. tostring(value)
    end
    table.sort(parts)
    return table.concat({ message.kind, message.article, unpack(parts) }, "\0\0")
end

-- The messages in lists the server takes in one request.
function Server:batches(messages)
    local out, bytes = {}, 0
    for _, message in ipairs(messages) do
        local size = #self.codec.encode(message) + 1
        local last = out[#out]
        if not last or bytes + size > Server.MAX_BYTES then
            last, bytes = {}, 0
            out[#out + 1] = last
        end
        last[#last + 1] = message
        bytes = bytes + size
    end
    return out
end

-- Sends the messages, except those ahead() sent already. `early` marks
-- them as sent for the calls that come after it.
function Server:post(messages, early)
    local left = {}
    for _, message in ipairs(messages) do
        local k = key(message)
        if self.taken[k] then
            -- Still ahead of its call when it is only listed again.
            self.taken[k] = early
        else
            left[#left + 1] = message
        end
    end
    for _, batch in ipairs(self:batches(left)) do
        local r = self:request("POST", "/messages", self.codec.array(batch))
        if not r.ok then
            return r
        end
        for _, message in ipairs(early and batch or {}) do
            self.taken[key(message)] = true
        end
    end
    return { ok = true }
end

-- The messages of each sending function, by its name and with its
-- arguments.
local MESSAGES = {}

function MESSAGES:create_highlight(h)
    return { self:message("highlight", h.article, { text = h.text, context = h.context or "", note = h.note, was = "" }) }
end

function MESSAGES:update(id, fields, about)
    if about.article then
        return { self:message("highlight", about.article,
            { text = about.text, context = about.context or "", note = fields.note, was = about.was or "" }) }
    end
    local out = {}
    if fields.note then
        out[#out + 1] = self:message("article_note", id, { text = fields.note, was = about.was or "" })
    end
    if fields.progress then
        out[#out + 1] = self:message("progress", id, { value = fields.progress }, about.read_at)
    end
    -- Last: Obsidian moves the article after it wrote the rest.
    if fields.location then
        out[#out + 1] = self:message("move", id, { to = fields.location })
    end
    return out
end

function MESSAGES:delete(_, about)
    return { self:message("unhighlight", about.article,
        { text = about.text, context = about.context or "", was = about.was or "" }) }
end

function MESSAGES:save_url(url)
    return { self:message("save_link", "", { url = url }) }
end

function Server:create_highlight(h)
    local r = self:post(MESSAGES.create_highlight(self, h))
    if r.ok then
        r.id = Server.highlight_id(h.article, h.text, h.context)
    end
    return r
end

function Server:update(id, fields, about)
    return self:post(MESSAGES.update(self, id, fields, about))
end

function Server:delete(id, about)
    return self:post(MESSAGES.delete(self, id, about))
end

function Server:save_url(url)
    local r = self:post(MESSAGES.save_url(self, url))
    if r.ok then
        r.id = url
    end
    return r
end

--[[
Sends what several calls would send, in as few requests as the server
allows: calls is a list of { function name, its arguments... }. The calls
are then made as always, each finds its message sent and answers at once.
When this fails the ones that did not go are not marked, so each of those
sends for itself and one the server refuses does not hold back the others.
]]
function Server:ahead(calls)
    local messages = {}
    for _, call in ipairs(calls) do
        for _, message in ipairs(MESSAGES[call[1]](self, unpack(call, 2, 4))) do
            messages[#messages + 1] = message
        end
    end
    return self:post(messages, true)
end

-- A highlight of one of the owner's own books (books.lua makes the body),
-- and a list of them from batches().
function Server:book_message(body)
    return self:message("book_highlight", "", body)
end

function Server:book_highlights(batch)
    return self:post(batch)
end

return Server
