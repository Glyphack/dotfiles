--[[
The server in memory, behind the request function of https.lua, for the tests
of server.lua and of the sync. The bench runs the real one.

  local s = FakeServer.new(side)
  s.api                       a Server (server.lua) talking to it
  s:put{ url, title, html, note, highlights, progress, ... }
  s:drop(url)                 the article left the Inbox
  s.messages                  the API: what waits. The computer: everything it
                              was sent, each applied at once
  s:fetched()                 Obsidian took the messages; returns them
  s.requests                  "GET /inbox" and so on
  s.lose = true               POST /messages is taken, but its answer is lost
  s.fail = function(what, body)  an answer { status, body } or a failure of
                              the transport { kind, error } instead, or nil
]]

local Server = require("readlater.server")
local codec = require("readlater.jsoncodec")

local FakeServer = {}
FakeServer.__index = FakeServer

FakeServer.TOKEN = "made-up-token-for-the-tests-0123456789"
FakeServer.BASE = "https://server.example"

function FakeServer.new(side)
    local s = setmetatable({ side = side, articles = {}, order = {}, messages = {}, requests = {} }, FakeServer)
    s.api = assert(Server.new{
        side = side, https = { request = function(req) return s:answer(req) end }, net = "NET", base = FakeServer.BASE,
        token = function() return FakeServer.TOKEN end,
        pin = function() return "PIN" end,
        time = function() return 1800000000 end,
    })
    return s
end

function FakeServer:put(a)
    if not self.articles[a.url] then table.insert(self.order, a.url) end
    a.highlights = codec.array(a.highlights or {})
    self.articles[a.url] = a
end

function FakeServer:drop(url)
    self.articles[url] = nil
    for i, u in ipairs(self.order) do
        if u == url then table.remove(self.order, i) break end
    end
end

function FakeServer:fetched()
    local out = self.messages
    self.messages = {}
    return out
end

-- The addresses of the articles with messages that wait: never any on the
-- computer.
function FakeServer:waiting()
    local out, seen = {}, {}
    for _, m in ipairs(self.side.paired and {} or self.messages) do
        if m.article ~= "" and not seen[m.article] then
            seen[m.article] = true
            out[#out + 1] = m.article
        end
    end
    return codec.array(out)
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
        self:put{ url = b.url, title = "Saved", html = self.fetching and "" or "<p>A saved page.</p>" }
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
    local body = req.body and codec.decode(req.body)
    local other = self.fail and self.fail(what, body)
    if other and other.kind then
        return { ok = false, kind = other.kind, error = other.error }
    end
    local status, answer = 200, nil
    if req.headers.Authorization ~= "Bearer " .. FakeServer.TOKEN then
        status, answer = 401, { error = "The token is missing or wrong." }
    elseif other then
        status, answer = other.status, other.body or { error = "no" }
    elseif what == "GET /inbox" then
        local rows = {}
        for i, url in ipairs(self.order) do rows[i] = self.articles[url] end
        answer = { waiting = self:waiting(), articles = codec.array(rows) }
    elseif what == "POST /messages" then
        for _, m in ipairs(body) do
            table.insert(self.messages, m)
            if self.side.paired then self:apply(m) end
        end
        if self.lose then
            return { ok = false, kind = "closed", error = "the answer was lost" }
        end
        answer = { ok = true }
    else
        status, answer = 404, { error = "There is nothing here." }
    end
    return { ok = status == 200, kind = status ~= 200 and "status" or nil, status = status, headers = {},
        body = codec.encode(answer) }
end

return FakeServer
