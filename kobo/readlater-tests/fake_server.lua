--[[
The server in memory, behind the request function of https.lua, for the tests
of the sync.

  local s = FakeServer.new()
  s.api                       a Server (server.lua) talking to it
  s:put{ url, title, html, note, highlights, progress, ... }
  s:drop(url)                 the article left the Inbox
  s.messages                  what it was sent; each is applied at once
  s.requests                  "GET /inbox" and so on
  s.lose = true               POST /messages is taken, but its answer is lost
  s.fail = function(what, body)  an answer { status, body } or a failure of
                              the transport { kind, error } instead, or nil
]]

local stubs = require("stubs")
local Server = require("readlater.server")
local json = require("rapidjson")

local FakeServer = {}
FakeServer.__index = FakeServer

FakeServer.SECRET = "made up for the tests"
FakeServer.BASE = "https://server.example"

function FakeServer.new()
    local s = setmetatable({ articles = {}, order = {}, messages = {}, requests = {} }, FakeServer)
    s.api = Server.new()
    return s
end

function Server.request(req) return stubs.server:answer(req) end
function Server.computer()
    return { name = "mac", base = FakeServer.BASE, secret = FakeServer.SECRET, pin = "made up too" }
end

function FakeServer:put(a)
    if not self.articles[a.url] then table.insert(self.order, a.url) end
    a.highlights = json.array(a.highlights or {})
    a.author, a.site, a.note = a.author or "", a.site or "", a.note or ""
    a.progress, a.progress_at = a.progress or 0, a.progress_at or ""
    self.articles[a.url] = a
end

function FakeServer:drop(url)
    self.articles[url] = nil
    for i, u in ipairs(self.order) do
        if u == url then table.remove(self.order, i) break end
    end
end

-- The highlight of an article a message is about, and its place.
function FakeServer:highlight(url, text, context)
    local a = self.articles[url]
    for i, h in ipairs(a and a.highlights or {}) do
        if h.text == text and (h.context or "") == (context or "") then return h, i end
    end
end

-- What the computer makes of a message.
function FakeServer:apply(m)
    local a, b = self.articles[m.article], m.body
    if m.kind == "save_link" then
        self:put{ url = b.url, title = "Saved", html = "<p>A saved page.</p>" }
    elseif not a then
        return
    elseif m.kind == "highlight" then
        local h = self:highlight(m.article, b.text, b.context)
        if h then
            h.note = b.note
        else
            table.insert(a.highlights, { text = b.text, context = b.context, note = b.note })
        end
    elseif m.kind == "unhighlight" then
        local _, i = self:highlight(m.article, b.text, b.context)
        if i then table.remove(a.highlights, i) end
    elseif m.kind == "article_note" then
        a.note = b.text
    elseif m.kind == "progress" then
        a.progress, a.progress_at = b.value, m.at
    elseif m.kind == "move" then
        self:drop(m.article)
    end
end

function FakeServer:answer(req)
    local path = req.url:sub(#FakeServer.BASE + 1)
    local what = req.method .. " " .. path
    self.requests[#self.requests + 1] = what
    local body = req.body and json.decode(req.body)
    local other = self.fail and self.fail(what, body)
    if other and other.kind then
        return { error = other.error }
    end
    local status, answer = 200, nil
    if req.headers.authorization ~= "Bearer " .. FakeServer.SECRET then
        status, answer = 401, { error = "This Kobo is not paired with this computer." }
    elseif other then
        status, answer = other.status, other.body or { error = "no" }
    elseif what == "GET /inbox" then
        local rows = {}
        for i, url in ipairs(self.order) do rows[i] = self.articles[url] end
        answer = { articles = json.array(rows) }
    elseif what == "POST /messages" then
        for _, m in ipairs(body) do
            table.insert(self.messages, m)
            self:apply(m)
        end
        if self.lose then
            return { error = "the answer was lost" }
        end
        answer = { ok = true }
    else
        status, answer = 404, { error = "There is nothing here." }
    end
    local text = json.encode(answer)
    local etag = Server.hash(text)
    if req.headers["if-none-match"] == etag then return { status = 304, headers = {}, body = "" } end
    return { status = status, headers = { etag = etag }, body = text }
end

return FakeServer
