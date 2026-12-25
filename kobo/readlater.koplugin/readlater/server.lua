--[[
read-later on one of the owner's computers, as the device sees it. It reads and
writes the notes of the Obsidian vault at once and has two requests:

  GET /inbox       every article in the Inbox with its text and its
                   highlights. Its ETag is sent back the next time, and while
                   it is the same the answer is only a 304
  POST /messages   what the owner did on the device, a list of messages

An article's id is its address. A highlight has none on the server:
Server.highlight_id makes one from the article, the passage and the sentence
around it, so it is the same each time.

A change needs `about`, what the message must say besides it: for a highlight
{ article, text, context, was }, for an article { was, read_at }. was is the
note the device last knew: a note is replaced, or a highlight removed, only
when the file still has that one.

Every call is one HTTPS request through the injected client (https.lua), so
tests pass a fake. Results are { ok = true, ... } or { ok = false, kind,
error, status }. The kinds this module adds to the transport kinds of the
client:
  secret        the server does not know this device
  rejected      the server refused what was sent: 4xx (error says what it
                said, shortened). It concerns that message, not the
                connection
  status        any other answer that is not 2xx. Also 404, when the address
                is another server's, and 429
  bad_reply     a 2xx answer that is not what is expected

The secret from pairing goes into the Authorization header and nowhere else,
and only to the certificate it came from.
]]

local Text = require("readlater.text")
local json = require("rapidjson")
local bit = require("bit")

local Server = {}
Server.__index = Server

-- Largest answer read: the Inbox with every text.
Server.MAX_ANSWER = 64 * 1024 * 1024
-- Characters of the server's error text kept in an error.
Server.ERROR_CHARS = 300

local function failure(kind, err, status)
    return { ok = false, kind = kind, error = err, status = status }
end

--[[
opts:
  find      function() returning the computer to talk to (Pair.computer). It
            is asked once, at the first request
  kept      optional: the file that keeps the last Inbox, so that it is not
            downloaded again while it is the same
  deadline  function() returning the seconds the next request may take
  https     the HTTPS client (https.lua when not given)
]]
function Server.new(opts)
    opts.https = opts.https or require("readlater.https")
    -- The messages ahead() sent, for the calls that come after it.
    opts.taken = {}
    return setmetatable(opts, Server)
end

-- `text` shortened on one line.
local function clean(text)
    text = (text or ""):gsub("%s+", " ")
    return #text > Server.ERROR_CHARS and text:sub(1, Server.ERROR_CHARS) .. "..." or text
end

--[[
One request: method, path, a body table sent as JSON, and the ETag of an
answer the caller still has. Returns the client's result for a 2xx answer,
else a failure of this module's kinds (status 304 when that ETag is right).
]]
function Server:request(method, path, body, etag)
    self.computer = self.computer or self.find()
    local computer = self.computer
    local r = self.https.request{
        method = method,
        url = computer.base .. path,
        headers = { Authorization = "Bearer " .. computer.secret, Accept = "application/json", ["If-None-Match"] = etag,
            ["Content-Type"] = body and "application/json" },
        body = body and json.encode(body),
        max_bytes = Server.MAX_ANSWER,
        deadline = self.deadline(),
        pin = computer.pin,
    }
    local status = r.status
    if r.ok then
        return r
    elseif r.kind ~= "status" then
        return failure(r.kind, r.error)
    elseif status == 401 then
        return failure("secret", computer.name, status)
    elseif status == 404 then
        -- No answer of such a server: the address is another one's.
        return failure("status", "HTTP 404, is the address right?", status)
    elseif status >= 400 and status < 500 and status ~= 429 then
        return failure("rejected", clean(r.body), status)
    end
    return failure("status", "HTTP " .. status .. " " .. clean(r.body), status)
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
local function article(a)
    local function text(v)
        return type(v) == "string" and v ~= "" and v or nil
    end
    local highlights = {}
    for i, h in ipairs(a.highlights) do
        highlights[i] = { id = Server.highlight_id(a.url, h.text, text(h.context)), text = h.text,
            context = text(h.context) or "", note = text(h.note) or "" }
    end
    return {
        id = a.url, title = text(a.title), author = text(a.author), site_name = text(a.site),
        note = text(a.note) or "", progress = tonumber(a.progress) or 0, progress_at = text(a.progress_at),
        html = text(a.html) or "", highlights = highlights,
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
progress, progress_at, html, highlights }, a highlight being { id, text,
context, note }.
]]
function Server:inbox()
    local etag, body = read_kept(self.kept)
    local r = self:request("GET", "/inbox", nil, etag)
    local same = etag and r.status == 304
    if not r.ok and not same then
        return r
    end
    body = same and body or r.body
    local doc, err = json.decode(body)
    if type(doc) ~= "table" or type(doc.articles) ~= "table" then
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
    local articles = {}
    for i, a in ipairs(doc.articles) do
        articles[i] = article(a)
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

-- Sends the messages in one request, except those ahead() sent already. `early`
-- marks them as sent for the calls that come after it.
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
    local r = left[1] and self:request("POST", "/messages", json.array(left)) or { ok = true }
    for _, m in ipairs(early and r.ok and left or {}) do
        self.taken[key(m)] = true
    end
    return r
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
Sends what several calls say in one request. The calls are then sent as always,
each finds its message gone and answers at once. When this fails none is marked,
so each sends for itself and one the server refuses does not hold back the others.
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

-- A highlight of one of the owner's own books (books.lua makes the body), for
-- post().
function Server.book_message(body)
    return message("book_highlight", "", body)
end

return Server
