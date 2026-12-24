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

A change needs `about`, what the message must say besides it: for a highlight
{ article, text, context, was }, for an article { was, read_at }. was is the note the device last knew: Obsidian replaces a note, or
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

The access token is a
secret: it goes into the Authorization header and nowhere else, and is cut
out of every error text this module returns.
]]

local Text = require("readlater.text")
local codec = require("readlater.jsoncodec")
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

local function failure(kind, err, status)
    return { ok = false, kind = kind, error = err, status = status }
end

-- Whether `base` is an address the plugin can use: https://host[:port].
function Server.is_base(base)
    return (base or ""):match("^[hH][tT][tT][pP][sS]://[%w%.%-]+:?%d*/?$") ~= nil
end

--[[
opts:
  side      an entry of sides.lua
  token     the access token
  base      the address, https://host[:port]
  pin       for a paired side: the fingerprint of the certificate of the
            computer the device is paired with
  relocate  optional, for a paired side: function(pin) returning the new base
            when the computer is found at another address, or nil
  kept      optional: the file that keeps the last Inbox, so that it is not
            downloaded again while it is the same
  deadline  passed to every request
  cafile    certificate file for the client (only the bench)
  https     the HTTPS client (https.lua when not given)
]]
function Server.new(opts)
    opts.https = opts.https or require("readlater.https")
    -- The messages ahead() sent, for the calls that come after it.
    opts.taken = {}
    return setmetatable(opts, Server)
end

-- `text` shortened on one line, with the token cut out.
function Server:clean(text)
    text = (text or ""):gsub("%s+", " "):gsub((self.token:gsub("%p", "%%%0")), "[token]")
    return #text > Server.ERROR_CHARS and text:sub(1, Server.ERROR_CHARS) .. "..." or text
end

--[[
One request: method, path, a body table sent as JSON, and the ETag of an
answer the caller still has. Returns the client's result for a 2xx answer,
else a failure of this module's kinds (status 304 when that ETag is right).
]]
function Server:request(method, path, body, etag)
    if self.token == "" then
        return failure("token", "no access token is set")
    end
    -- A paired side talks to the certificate it was paired with and to no
    -- other: without one nothing is sent, and there is no way around it.
    if self.side.paired and not self.pin then
        return failure("token", "this e-reader is not paired with a computer")
    end
    local function ask()
        return self.https.request{
            method = method,
            url = self.base .. path,
            headers = { Authorization = "Bearer " .. self.token, Accept = "application/json", ["If-None-Match"] = etag,
                ["Content-Type"] = body and "application/json" },
            body = body and codec.encode(body),
            max_bytes = Server.MAX_ANSWER,
            deadline = self.deadline,
            cafile = self.cafile,
            pin = self.side.paired and self.pin or nil,
        }
    end
    local r = ask()
    if not r.ok and self.relocate and Server.MOVED[r.kind] then
        -- The computer may have another address now. It is looked for once;
        -- the certificate decides whether it is the one.
        local base = self.relocate(self.pin)
        self.relocate = nil
        if base and base ~= self.base then
            self.base = base
            r = ask()
        end
    end
    local status = r.status
    if r.ok then
        return r
    elseif r.kind ~= "status" then
        return failure(r.kind, r.error)
    elseif status == 401 or status == 403 then
        return failure("token", "the access token was not accepted", status)
    elseif status == 404 then
        -- No answer of such a server: the address is another one's.
        return failure("status", "HTTP 404, is the address right?", status)
    elseif status >= 400 and status < 500 and status ~= 429 then
        return failure("rejected", self:clean(r.body), status)
    end
    return failure("status", "HTTP " .. status .. " " .. self:clean(r.body), status)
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
    return Server.hash(table.concat({ article, Text.normalize(text), Text.normalize(context) }, "\0"))
end

-- Reading.

-- An article of the server as the engine takes it.
local function article(a, waiting)
    local function text(v)
        return type(v) == "string" and v ~= "" and v or nil
    end
    local highlights = {}
    -- What the device already sent may be missing in one that waits.
    for i, h in ipairs(waiting and {} or a.highlights) do
        highlights[i] = { id = Server.highlight_id(a.url, h.text, text(h.context)), text = h.text,
            context = text(h.context) or "", note = text(h.note) or "" }
    end
    return {
        id = a.url, title = text(a.title), author = text(a.author), site_name = text(a.site),
        note = text(a.note) or "", progress = tonumber(a.progress) or 0, progress_at = text(a.progress_at),
        html = text(a.html) or "", waiting = waiting, highlights = highlights,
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
    body = same and body or r.body
    local doc, err = codec.decode(body)
    if type(doc) ~= "table" or type(doc.articles) ~= "table" or type(doc.waiting) ~= "table" then
        if same then
            -- The file is damaged: without it the whole answer comes.
            os.remove(self.kept)
            self.kept = nil
            return self:inbox()
        end
        return failure("bad_reply", tostring(err or "the server's answer has no inbox"), r.status)
    end
    if self.kept and not same and r.headers.etag then
        -- When it cannot be written the Inbox is downloaded again next time.
        local tmp = self.kept .. ".tmp"
        local f = io.open(tmp, "wb")
        if f then
            local written = f:write(r.headers.etag, "\n", body)
            if f:close() and written then
                os.rename(tmp, self.kept)
            end
        end
    end
    local waiting, articles = {}, {}
    for _, url in ipairs(doc.waiting) do
        waiting[url] = true
    end
    for i, a in ipairs(doc.articles) do
        articles[i] = article(a, waiting[a.url] == true)
    end
    return { ok = true, articles = articles }
end

-- Sending.

-- An ISO time in UTC, now when `seconds` is not known.
function Server.iso(seconds)
    return os.date("!%Y-%m-%dT%H:%M:%SZ", seconds)
end

local function message(kind, article_id, body, at)
    return { kind = kind, article = article_id, body = body, at = Server.iso(at) }
end

-- What makes a message the same as another one, apart from its time.
local function key(m)
    local parts = {}
    for name, value in pairs(m.body) do
        parts[#parts + 1] = name .. "\0" .. tostring(value)
    end
    table.sort(parts)
    return table.concat({ m.kind, m.article, unpack(parts) }, "\0\0")
end

-- The messages in lists the server takes in one request.
function Server:batches(messages)
    local out, bytes = {}, 0
    for _, m in ipairs(messages) do
        local size = #codec.encode(m) + 1
        local last = out[#out]
        if not last or bytes + size > Server.MAX_BYTES then
            last, bytes = {}, 0
            out[#out + 1] = last
        end
        last[#last + 1] = m
        bytes = bytes + size
    end
    return out
end

-- Sends the messages, except those ahead() sent already. `early` marks
-- them as sent for the calls that come after it.
function Server:post(messages, early)
    local left = {}
    for _, m in ipairs(messages) do
        local k = key(m)
        if self.taken[k] then
            -- Still ahead of its call when it is only listed again.
            self.taken[k] = early
        else
            left[#left + 1] = m
        end
    end
    for _, batch in ipairs(self:batches(left)) do
        local r = self:request("POST", "/messages", codec.array(batch))
        if not r.ok then
            return r
        end
        for _, m in ipairs(early and batch or {}) do
            self.taken[key(m)] = true
        end
    end
    return { ok = true }
end

-- What the device can say, as lists of messages. A change of a highlight or an article
-- needs `about`, see the top.
local MESSAGES = {}

function MESSAGES.create_highlight(h)
    return { message("highlight", h.article, { text = h.text, context = h.context or "", note = h.note, was = "" }) }
end

function MESSAGES.update(id, fields, about)
    if about.article then
        return { message("highlight", about.article,
            { text = about.text, context = about.context or "", note = fields.note, was = about.was or "" }) }
    end
    local out = {}
    if fields.note then
        out[#out + 1] = message("article_note", id, { text = fields.note, was = about.was or "" })
    end
    if fields.progress then
        out[#out + 1] = message("progress", id, { value = fields.progress }, about.read_at)
    end
    -- Last: Obsidian moves the article after it wrote the rest.
    if fields.location then
        out[#out + 1] = message("move", id, { to = fields.location })
    end
    return out
end

function MESSAGES.delete(_, about)
    return { message("unhighlight", about.article,
        { text = about.text, context = about.context or "", was = about.was or "" }) }
end

function MESSAGES.save_url(url)
    return { message("save_link", "", { url = url }) }
end

-- Sends what one call says: { a name in MESSAGES, its arguments... }.
function Server:send(call)
    return self:post(MESSAGES[call[1]](unpack(call, 2, 4)))
end

--[[
Sends what several calls say, in as few requests as the server allows. The
calls are then sent as always, each finds its message gone and answers at once.
When this fails the ones that did not go are not marked, so each of those
sends for itself and one the server refuses does not hold back the others.
]]
function Server:ahead(calls)
    local messages = {}
    for _, call in ipairs(calls) do
        for _, m in ipairs(MESSAGES[call[1]](unpack(call, 2, 4))) do
            messages[#messages + 1] = m
        end
    end
    return self:post(messages, true)
end

-- A highlight of one of the owner's own books (books.lua makes the body). A
-- list of them from batches() goes with post().
function Server.book_message(body)
    return message("book_highlight", "", body)
end

return Server
