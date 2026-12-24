-- The engine over the server of fake_server.lua and the device of
-- fake_device.lua: with the computer, which applies every message at once, and
-- with the API, where what was sent waits (from "while an article waits" on).

local T = require("helper")
local Sync = require("readlater.sync")
local Store = require("readlater.store")
local Sides = require("readlater.sides")
local FakeServer = require("fake_server")
local FakeDevice = require("fake_device")

local FOLDER = "/books"

-- A file system in memory for the store.
local function store_fs()
    local fs = { files = {}, dirs = {} }
    function fs.mode(p) return fs.files[p] and "file" or fs.dirs[p] and "directory" or nil end
    function fs.read(p) return fs.files[p] end
    function fs.write_open(p)
        local parts, f = {}, {}
        function f.write(_, s) parts[#parts + 1] = s return f end
        function f.flush() return f end
        function f.close() fs.files[p] = table.concat(parts) return true end
        return f
    end
    function fs.rename(a, b) fs.files[b], fs.files[a] = fs.files[a], nil return true end
    function fs.remove(p) fs.files[p] = nil return true end
    function fs.mkdir(p) fs.dirs[p] = true return true end
    function fs.fsync() end
    function fs.sync_dir() end
    return fs
end

local function address(title)
    return "https://example.org/" .. title
end

local function texts(report)
    local out = {}
    for _, p in ipairs(report.problems) do out[#out + 1] = (p.title and (p.title .. ": ") or "") .. p.text end
    return table.concat(out, "\n")
end

local function no_problems(report)
    T.eq(texts(report), "", "problems")
    T.truthy(report.ok, "the sync stopped: " .. tostring(report.stopped and report.stopped.error))
end

local n = 0
local function setup(side)
    n = n + 1
    local e = { server = FakeServer.new(side or Sides.computer), dev = FakeDevice.new(), now = 1800000000 }
    local disk, path = store_fs(), "/data/sync" .. n .. "/library.json"
    e.store = assert(Store.open(path, disk))
    function e.saved() return disk.files[path] or "" end
    e.ctx = {
        server = e.server.api, store = e.store,
        settings = { get = function(_, key) assert(key == "folder") return FOLDER end },
        kodoc = e.dev.kodoc, epub = e.dev.epub, fs = e.dev.fs, ui = e.dev.ui,
        fetch = function() return nil, "no pictures here" end,
        progress = function() end,
        cancelled = function(...) return e.cancel ~= nil and e.cancel(...) end,
        time = function() return e.now end,
    }
    function e.add(title, html, more)
        more = more or {}
        more.url, more.title, more.html = address(title), title, html or "<p>Text of " .. title .. ".</p>"
        e.server:put(more)
    end
    function e.file(title) return FOLDER .. "/" .. title .. ".epub" end
    function e.record(title) return e.store:get(address(title)) end
    function e.article(title) return e.server.articles[address(title)] end
    function e.sync() return Sync.run(e.ctx) end
    function e.quiet()
        local r = e.sync()
        no_problems(r)
        return r
    end
    -- One article only (ctx.only), what is sent while Wi-Fi is on.
    function e.send(title)
        e.ctx.only = address(title)
        local r = e.sync()
        e.ctx.only = nil
        return r
    end
    function e.waiting(title) return Sync.waiting(e.ctx, address(title)) end
    -- The messages sent since the last look, as "kind text or value > note
    -- (was)" in order.
    function e.sent()
        local out = {}
        for i, m in ipairs(e.server.messages) do
            local b = m.body
            out[i] = m.kind .. " " .. tostring(b.text or b.value or b.to or b.url)
                .. ((b.note or "") ~= "" and " > " .. b.note or "") .. ((b.was or "") ~= "" and " (" .. b.was .. ")" or "")
        end
        return table.concat(out, ", ")
    end
    -- The server refuses every list with a message like this.
    function e.refuse(kind, why, text)
        e.server.fail = function(_, body)
            for _, m in ipairs(body or {}) do
                if m.kind == kind and (not text or m.body.text == text) then
                    return { status = 400, body = { error = why } }
                end
            end
        end
    end
    return e
end

-- A synced library with one article ("One") on the device, opened once.
local function synced_one(html, more, side)
    local e = setup(side)
    e.add("One", html or "<p>The quick brown fox jumps over the lazy dog.</p>", more)
    e.quiet()
    e.dev:open(e.file("One"))
    Sync.place_pending(e.ctx, address("One"))
    e.dev:close()
    return e, e.file("One")
end

T.case("first sync: downloads the Inbox with one request, highlights wait for their book", function()
    local e = setup()
    e.add("First: a/b", "<p>Alpha beta gamma.</p><p>Delta epsilon.</p>", { author = "Ann", note = "about it",
        highlights = { { text = "beta gamma", context = "Alpha beta gamma.", note = "nice" } } })
    e.add("Second")
    local r = e.quiet()
    T.same(e.server.requests, { "GET /inbox" })
    T.eq(r.taken.articles, 2)
    T.eq(r.taken.highlights, 1)
    T.eq(r.pending, 1)
    local rec = e.record("First: a/b")
    T.eq(rec.file, FOLDER .. "/First a b From Ann.epub")
    T.eq(rec.author, "Ann")
    T.eq(rec.note, "about it")
    T.eq(rec.progress, 0)
    T.eq(rec.remote_progress, nil)
    local id = next(rec.highlights)
    T.same(rec.highlights, { [id] = { text = "beta gamma", context = "Alpha beta gamma.", note = "nice", state = "pending" } })
    T.eq(e.dev.dirs[FOLDER], true, "the folder was made")
    r = e.quiet()
    T.eq(r.taken.articles, 0)
    T.eq(#e.dev.built, 2, "nothing is built again")
end)

T.case("place_pending places in the open book, not found becomes unplaced, closed books are left", function()
    local e = setup()
    e.add("One", "<p>Alpha beta gamma. Delta.</p>", { highlights = {
        { text = "beta gamma", context = "", note = "nice" }, { text = "not in this book", context = "", note = "" } } })
    e.quiet()
    local file, id = e.file("One"), address("One")
    T.eq(Sync.place_pending(e.ctx, id).placed, 0, "the book is not open")
    e.dev:open(file)
    T.eq(Sync.place_pending(e.ctx, id).placed, 1)
    for _, entry in pairs(e.record("One").highlights) do
        T.eq(entry.state, entry.text == "beta gamma" and "placed" or "unplaced")
        T.eq(entry.reason, entry.text ~= "beta gamma" and "not_found" or nil)
    end
    local _, item = next(e.dev:by_link(file))
    T.eq(item.text, "beta gamma")
    T.eq(item.note, "nice")
    T.eq(e.dev.saves, 1)
    -- The next sync is quiet: the placed one is linked, nothing is sent.
    e.dev:close()
    local r = e.sync()
    T.eq(e.sent(), "")
    T.eq(r.unplaced, 1)
    T.eq(r.pending, 0)
end)

T.case("a highlight made on the device goes to Obsidian and is linked", function()
    local e, file = synced_one()
    local item = e.dev:highlight(file, "quick brown fox", "my note", "The quick brown fox jumps over the lazy dog.")
    local r = e.quiet()
    T.eq(r.sent.highlights, 1)
    T.eq(e.sent(), "highlight quick brown fox > my note")
    T.truthy(item.readlater_id, "linked on the device")
    T.same(e.record("One").highlights[item.readlater_id], { text = "quick brown fox", note = "my note",
        context = "The quick brown fox jumps over the lazy dog.", state = "placed" })
    T.eq(e.dev.books[file].linked, true)
    T.eq(e.quiet().sent.highlights, 0)
    T.eq(#e.server.messages, 1, "not sent again")
end)

T.case("notes: changed on the device, in Obsidian, and on both (merged)", function()
    local e, file = synced_one()
    local item = e.dev:highlight(file, "quick brown fox", "first")
    e.quiet()
    local there = e.article("One").highlights[1]
    local function agreed(note)
        T.eq(item.note, note)
        T.eq(there.note, note)
        T.eq(e.record("One").highlights[item.readlater_id].note, note)
    end
    item.note = "device edit"
    T.eq(e.quiet().sent.notes, 1)
    agreed("device edit")
    there.note = "their edit"
    local r = e.quiet()
    T.eq(r.taken.notes, 1)
    T.eq(r.sent.notes, 0)
    agreed("their edit")
    item.note, there.note = "kobo text", "their text"
    T.eq(e.quiet().sent.notes, 1)
    agreed("On the Kobo:\nkobo text\n\nIn Obsidian:\ntheir text")
    T.eq(e.server.messages[#e.server.messages].body.was, "their text", "was is the note Obsidian has")
end)

T.case("a note the device does not take is not stored as agreed", function()
    local e, file = synced_one()
    local item = e.dev:highlight(file, "quick brown fox", "first")
    e.quiet()
    e.article("One").highlights[1].note = "their edit"
    e.dev.write_fails = true
    T.truthy(texts(e.sync()):find("KOReader could not set a note", 1, true))
    T.eq(e.record("One").highlights[item.readlater_id].note, "first")
    e.dev.write_fails = nil
    e.quiet()
    T.eq(item.note, "their edit")
    T.eq(e.record("One").highlights[item.readlater_id].note, "their edit")
end)

T.case("a highlight deleted on the device is deleted in Obsidian", function()
    local e, file = synced_one()
    local a = e.dev:highlight(file, "quick brown fox")
    local b = e.dev:highlight(file, "lazy dog")
    e.quiet()
    e.dev:remove_item(file, a)
    T.eq(e.quiet().sent.deleted, 1)
    T.eq(#e.article("One").highlights, 1)
    T.eq(e.record("One").highlights[a.readlater_id], nil)
    T.truthy(e.record("One").highlights[b.readlater_id])
end)

T.case("lost: a sidecar without the mark brings highlights back instead of deleting them", function()
    local e, file = synced_one()
    local a = e.dev:highlight(file, "quick brown fox")
    e.dev:highlight(file, "lazy dog")
    e.quiet()
    -- KOReader's Reset: the sidecar is new, no highlights, no mark.
    e.dev.books[file].items = {}
    e.dev.books[file].linked = false
    T.eq(e.quiet().sent.deleted, 0)
    T.eq(#e.article("One").highlights, 2)
    T.eq(e.record("One").highlights[a.readlater_id].state, "pending")
    e.dev:open(file)
    T.eq(Sync.place_pending(e.ctx, address("One")).placed, 2)
end)

T.case("a refused highlight is remembered, not sent again, and keeps the file", function()
    local e, file = synced_one()
    local item = e.dev:highlight(file, "lazy dog")
    e.refuse("highlight", "no dogs", "lazy dog")
    local r = e.sync()
    T.eq(r.sent.highlights, 0)
    T.eq(texts(r), "One: Obsidian did not take this highlight: lazy dog")
    local _, refused = next(e.record("One").rejected)
    T.eq(refused.text, "lazy dog")
    T.truthy(refused.reason:find("no dogs", 1, true))
    local posts = #e.server.requests
    e.quiet()
    T.eq(#e.server.requests, posts + 1, "only the Inbox is asked for")
    -- Archived in Obsidian: the file stays while the refused one is there.
    e.server:drop(address("One"))
    r = e.sync()
    T.eq(r.removed, 0)
    T.truthy(e.dev.files[file])
    T.truthy(texts(r):find("Kept on the device, Obsidian refused a highlight in it", 1, true))
    -- The owner deletes it on the device: now the file goes.
    e.dev:remove_item(file, item)
    T.eq(e.quiet().removed, 1)
    T.eq(e.dev.files[file], nil)
    T.eq(e.record("One"), nil)
end)

T.case("the note on the article: sent, merged when both changed it, taken", function()
    local e = synced_one(nil, { note = "base" })
    local rec = e.record("One")
    rec.edits = { note = "kobo note" }
    e.article("One").note = "their note"
    T.eq(e.quiet().sent.edits, 1)
    local merged = "On the Kobo:\nkobo note\n\nIn Obsidian:\ntheir note"
    T.eq(e.article("One").note, merged)
    T.eq(e.server.messages[1].body.was, "their note")
    T.eq(rec.note, merged)
    T.eq(rec.edits, nil)
    rec.edits = { note = "plain edit" }
    e.quiet()
    T.eq(e.article("One").note, "plain edit")
    e.article("One").note, e.article("One").title = "from there", "Renamed"
    e.quiet()
    T.eq(rec.note, "from there")
    T.eq(rec.title, "Renamed")
end)

T.case("finished, but a note was refused: not archived, the file stays", function()
    local e, file = synced_one()
    local item = e.dev:highlight(file, "quick brown fox")
    e.quiet()
    item.note = "new"
    e.dev.books[file].finished = true
    e.refuse("highlight", "bad note")
    local r = e.sync()
    T.truthy(texts(r):find("Obsidian refused a note", 1, true))
    T.truthy(e.article("One"), "still in the Inbox")
    T.eq(r.removed, 0)
    T.truthy(e.dev.files[file])
    -- The next sync sends it all.
    e.server.fail = nil
    T.eq(e.quiet().removed, 1)
    T.eq(e.article("One"), nil)
end)

T.case("an article that left the Inbox is removed, but not while it is open", function()
    local e, file = synced_one()
    e.dev:open(file)
    e.server:drop(address("One"))
    local r = e.sync()
    T.eq(r.removed, 0)
    T.truthy(texts(r):find("One: Kept on the device, it is open.", 1, true))
    T.truthy(e.record("One"))
    e.dev:close()
    T.eq(e.quiet().removed, 1)
    T.same(e.dev.removed, { file })
end)

T.case("nothing is removed after a failed or a cancelled listing", function()
    local e, file = synced_one()
    e.server:drop(address("One"))
    e.server.fail = function() return { kind = "timeout", error = "timed out" } end
    local r = e.sync()
    T.eq(r.ok, false)
    T.same(r.stopped, { kind = "timeout", error = "timed out" })
    -- An answer to the Inbox that would be a refusal elsewhere stops too.
    e.server.fail = function() return { status = 400 } end
    r = e.sync()
    T.eq(r.stopped.kind, "rejected")
    e.server.fail = nil
    e.cancel = function() return true end
    r = e.sync()
    T.same(r.stopped, { kind = "cancelled" })
    T.truthy(e.dev.files[file])
    e.cancel = nil
    T.eq(e.sync().removed, 1)
end)

-- Three synced articles with something of every kind to send: One has a new
-- highlight, a changed note and a removed highlight, Two a new place and a
-- note on the article, Three is finished with a new highlight.
local function busy(side)
    local e = setup(side)
    e.add("One", "<p>alpha beta gamma delta</p>")
    e.add("Two", nil, { note = "old" })
    e.add("Three", "<p>one two three</p>")
    e.quiet()
    e.changed = e.dev:highlight(e.file("One"), "alpha beta", "first")
    local gone = e.dev:highlight(e.file("One"), "delta")
    e.quiet()
    e.server.sent_before = #e.server.messages
    if side == Sides.api then
        -- Obsidian has applied them.
        for _, m in ipairs(e.server:fetched()) do e.server:apply(m) end
        e.server.sent_before = 0
    end
    e.changed.note = "second"
    e.dev:remove_item(e.file("One"), gone)
    e.dev:highlight(e.file("One"), "gamma", "new")
    e.dev:open(e.file("Two"))
    e.dev:close()
    e.dev.books[e.file("Two")].page, e.dev.books[e.file("Two")].last_read = 41, 1800000000
    e.record("Two").edits = { note = "thoughts" }
    e.dev:highlight(e.file("Three"), "two", "last words")
    e.dev.books[e.file("Three")].finished = true
    e.server.requests = {}
    return e
end
-- In the order of their addresses.
local ALL = "highlight gamma > new, highlight alpha beta > second (first), unhighlight delta, "
    .. "highlight two > last words, progress 1, move archive, article_note thoughts (old), progress 0.4"
local function sent_now(e)
    local all = e.server.messages
    e.server.messages = { unpack(all, e.server.sent_before + 1) }
    local text = e.sent()
    e.server.messages = all
    return text
end
-- What Obsidian has after all of it, and nothing of it twice.
local function arrived(e)
    local one = e.article("One").highlights
    table.sort(one, function(a, b) return a.text < b.text end)
    T.eq(#one, 2)
    T.eq(one[1].text .. " > " .. one[1].note, "alpha beta > second")
    T.eq(one[2].text .. " > " .. one[2].note, "gamma > new")
    T.eq(e.article("Two").note, "thoughts")
    T.eq(e.article("Two").progress, 0.4)
    T.eq(e.article("Three"), nil)
end

T.case("the changes of all articles go in one request, and its answer settles them all", function()
    for _, side in ipairs({ Sides.computer, Sides.api }) do
        local e = busy(side)
        local r = e.quiet()
        T.same(e.server.requests, { "GET /inbox", "POST /messages" })
        T.eq(sent_now(e), ALL)
        T.same(r.sent, { links = 0, highlights = 2, notes = 1, deleted = 1, positions = 2, edits = 1, moved = 1 })
        T.eq(r.removed, 1)
        e.server.requests = {}
        e.quiet()
        T.same(e.server.requests, { "GET /inbox" }, "nothing is sent again")
        if side == Sides.api then
            for _, m in ipairs(e.server:fetched()) do e.server:apply(m) end
        end
        arrived(e)
        e.server.requests = {}
        e.quiet()
        T.same(e.server.requests, { "GET /inbox" })
    end
end)

T.case("the request fails: nothing is settled, and the next sync sends all of it", function()
    local e = busy()
    e.add("Four")
    e.server.fail = function(_, body) return body and { status = 502 } or nil end
    local r = e.sync()
    T.eq(r.ok, false)
    T.eq(r.stopped.kind, "status")
    T.same(r.sent, { links = 0, highlights = 0, notes = 0, deleted = 0, positions = 0, edits = 0, moved = 0 })
    T.eq(e.record("Four"), nil, "the download had not started")
    T.eq(e.record("One").edits, nil, "nothing made up waits")
    T.eq(e.waiting("One"), 3)
    T.eq(e.waiting("Two"), 2)
    T.eq(e.waiting("Three"), 2)
    e.server.fail = nil
    e.quiet()
    T.eq(sent_now(e), ALL)
    arrived(e)
    T.truthy(e.record("Four"))
end)

T.case("the answer is lost: the list goes again and nothing is there twice", function()
    for _, side in ipairs({ Sides.computer, Sides.api }) do
        local e = busy(side)
        e.server.lose = true
        local r = e.sync()
        T.eq(r.ok, false)
        T.eq(sent_now(e), ALL, "the server has them")
        e.server.lose = nil
        e.quiet()
        if side == Sides.api then
            -- Nobody told the device, and Obsidian's copy may be old: all again.
            T.eq(sent_now(e), ALL .. ", " .. ALL)
            for _, m in ipairs(e.server:fetched()) do e.server:apply(m) end
        end
        arrived(e)
        e.server.requests = {}
        e.quiet()
        T.same(e.server.requests, { "GET /inbox" })
        T.eq(e.dev.files[e.file("Three")], nil)
        for _, item in ipairs(e.dev.books[e.file("One")].items) do T.truthy(item.readlater_id) end
    end
end)

T.case("a refused list goes article by article: only the refused message is left behind", function()
    -- applied: the computer takes the rest of a refused list, the API nothing.
    for _, applied in ipairs({ false, true }) do
        local e = busy()
        e.refuse("highlight", "no gammas", "gamma")
        local refuse = e.server.fail
        e.server.fail = function(what, body)
            local answer = refuse(what, body)
            for _, m in ipairs(answer and applied and body or {}) do
                if m.body.text ~= "gamma" then e.server:apply(m) end
            end
            return answer
        end
        local r = e.sync()
        T.truthy(r.ok)
        T.eq(texts(r), "One: Obsidian did not take this highlight: gamma")
        -- All, then One's three, then those one by one; Three and Two.
        T.same(e.server.requests, { "GET /inbox", "POST /messages", "POST /messages", "POST /messages",
            "POST /messages", "POST /messages", "POST /messages", "POST /messages" })
        T.eq(sent_now(e), (ALL:gsub("^highlight gamma > new, ", "")))
        T.eq(#e.article("One").highlights, 1)
        T.eq(e.article("Two").note, "thoughts")
        T.eq(r.removed, 1)
        e.server.fail, e.server.requests = nil, {}
        e.quiet()
        T.same(e.server.requests, { "GET /inbox" })
    end
end)

T.case("an unreadable sidecar with a change in Obsidian holds, and takes the change later", function()
    local e, file = synced_one()
    local item = e.dev:highlight(file, "quick brown fox")
    e.quiet()
    e.article("One").highlights[1].note = "changed there"
    e.dev.books[file].unreadable = true
    e.dev.books[file].finished = true
    local r = e.sync()
    T.truthy(texts(r):find("Could not read this book's highlights", 1, true))
    T.truthy(texts(r):find("A highlight was changed in Obsidian but", 1, true))
    T.eq(r.removed, 0)
    e.dev.books[file].unreadable = nil
    e.dev.books[file].finished = false
    e.quiet()
    T.eq(item.note, "changed there")
end)

T.case("a fault in the plugin concerns one article: the others sync, its file stays", function()
    local e = setup()
    for _, title in ipairs({ "One", "Two" }) do e.add(title) end
    e.quiet()
    for _, title in ipairs({ "One", "Two" }) do
        e.dev:open(e.file(title))
        e.dev:close()
    end
    e.dev.books[e.file("Two")].page = 41
    e.article("Two").highlights[1] = { text = "Text of Two.", context = "", note = "" }
    e.server:drop(address("One"))
    local traces = {}
    e.ctx.log = function(text) traces[#traces + 1] = text end
    local read = e.dev.kodoc.read
    e.dev.kodoc.read = function(ui, file)
        if file == e.file("One") then error("attempt to index a nil value") end
        return read(ui, file)
    end
    local r = e.sync()
    T.truthy(r.ok, "the sync went on")
    T.truthy(texts(r):find("One: A fault in the plugin", 1, true))
    T.truthy(texts(r):find("attempt to index a nil value", 1, true))
    T.eq(#traces, 1)
    T.truthy(traces[1]:find("stack traceback", 1, true))
    T.eq(r.sent.positions, 1, "the other article synced")
    T.eq(r.taken.highlights, 1)
    T.eq(r.removed, 0)
    T.truthy(e.dev.files[e.file("One")], "the article that faulted keeps its file")
    -- Mended: the next sync finishes.
    e.dev.kodoc.read = read
    T.eq(e.quiet().removed, 1)
end)

T.case("links saved on the device go first, once, and their pages come down in the same sync", function()
    local e = setup()
    e.add("One")
    T.truthy(e.store:add_link("https://example.org/a"))
    T.truthy(e.store:add_link("https://example.org/b"))
    local r = e.quiet()
    T.eq(r.sent.links, 2)
    T.eq(r.links, 0, "none waits any more")
    T.eq(e.sent(), "save_link https://example.org/a, save_link https://example.org/b")
    T.same(e.server.requests, { "POST /messages", "GET /inbox" }, "together, and before the Inbox is read")
    T.eq(r.taken.articles, 3, "the article that was there and the two pages")
    T.same(e.store:links(), {})
    T.eq(e.quiet().sent.links, 0)
    T.eq(#e.server.messages, 2, "not sent again")
end)

T.case("archived in Obsidian: what waits here is sent before the file leaves", function()
    local e, file = synced_one(nil, { note = "old" })
    local item = e.dev:highlight(file, "quick brown fox", "first")
    e.quiet()
    item.note = "second"
    e.dev:highlight(file, "lazy dog")
    e.record("One").edits = { note = "thoughts" }
    e.server:drop(address("One"))
    e.server:fetched()
    T.eq(e.quiet().removed, 1)
    -- What Obsidian has is not known then: was is the note last agreed on,
    -- so the other side can merge.
    T.eq(e.sent(), "highlight lazy dog, highlight quick brown fox > second (first), article_note thoughts (old)")
end)

T.case("one article: its note, highlights and move are sent and nothing else happens", function()
    local e, file = synced_one()
    e.add("Two")
    e.store:add_link("https://example.org/a")
    e.dev:open(file)
    e.dev.books[file].page = 9
    local item = e.dev:highlight(file, "quick brown fox", "mine")
    e.record("One").edits = { note = "thoughts", location = "archive" }
    T.truthy(e.waiting("One"))
    e.server.requests = {}
    no_problems(e.send("One"))
    T.eq(e.sent(), "highlight quick brown fox > mine, article_note thoughts, move archive")
    T.same(e.server.requests, { "POST /messages" })
    T.truthy(item.readlater_id)
    T.eq(e.waiting("One"), 0)
    T.truthy(e.dev.files[file], "the file stays until a Sync")
    T.eq(e.record("Two"), nil, "nothing is downloaded")
    T.eq(#e.store:links(), 1)
    -- The next Sync finds nothing left to send but does the rest.
    e.dev:close()
    e.store:remove_link("https://example.org/a")
    e.server:fetched()
    T.eq(e.quiet().removed, 1)
    T.eq(e.sent(), "progress 0.08")
    T.truthy(e.record("Two"))
end)

T.case("one article in pieces: a stop comes after a change was sent, never before, and the rest follows", function()
    local e, file = synced_one()
    for i = 1, 40 do e.dev:highlight(file, "word" .. i, "note " .. i) end
    e.record("One").edits = { note = "thoughts" }
    T.eq(e.waiting("One"), 41)
    -- The time is always up: the smallest piece there is. All of it goes
    -- together.
    e.cancel = function(written) return written == true end
    e.server.requests = {}
    T.truthy(e.send("One").ok)
    T.same(e.server.requests, { "POST /messages" })
    T.eq(e.waiting("One"), 0)
    T.eq(#e.article("One").highlights, 40)
    T.eq(e.article("One").note, "thoughts")
    for _, item in ipairs(e.dev.books[file].items) do T.truthy(item.readlater_id) end
    -- Refused together they go one by one, and then each is a piece.
    for i = 1, 5 do e.dev:highlight(file, "more" .. i) end
    e.server.fail = function(_, body) return #body > 1 and { status = 400 } or nil end
    for left = 4, 1, -1 do
        T.eq(e.send("One").stopped.kind, "cancelled")
        T.eq(e.waiting("One"), left)
    end
    e.send("One")
    T.eq(#e.article("One").highlights, 45)
end)

-- A library of three articles, and which files are there.
local function three()
    local e = setup()
    for i = 1, 3 do e.add("T" .. i) end
    e.quiet()
    function e.files()
        local names = {}
        for i = 1, 3 do names[i] = e.dev.files[e.file("T" .. i)] and "T" .. i or "-" end
        return table.concat(names, " ")
    end
    return e
end

T.case("an empty Inbox answer removes nothing at first, everything when it stays so for a day", function()
    local e = three()
    e.dev:highlight(e.file("T1"), "T1")
    e.record("T2").edits = { note = "thoughts" }
    local articles, order = e.server.articles, e.server.order
    e.server.articles, e.server.order = {}, {}
    for _ = 1, 2 do
        local r = e.sync()
        T.eq(r.removed, 0)
        T.eq(texts(r), "Obsidian's answer about the Inbox looked incomplete, so 3 articles stay on the device for now.")
        T.eq(e.files(), "T1 T2 T3")
    end
    -- The clock was set back meanwhile: the day starts again.
    e.now = e.now - 100 * 24 * 3600
    T.eq(e.sync().removed, 0)
    e.now = e.now + 3600
    T.eq(e.sync().removed, 0)
    -- It was a fault: everything is there again.
    e.server.articles, e.server.order = articles, order
    e.quiet()
    T.eq(e.record("T2").missing_since, nil)
    T.eq(e.files(), "T1 T2 T3")
    -- Emptied for real.
    e.server.articles, e.server.order = {}, {}
    T.eq(e.sync().removed, 0)
    e.now = e.now + 24 * 3600
    T.eq(e.quiet().removed, 3)
end)

-- The API: what was sent waits until Obsidian fetches it.

local URL = address("One")
local FILE = FOLDER .. "/One.epub"
local TEXT = "A tide came in. The first boat left. A second boat stayed. No other boat was seen."
local function on_api(more)
    return (synced_one("<p>" .. TEXT .. "</p>", more, Sides.api))
end

T.case("while an article waits everything is sent once, and nothing is taken or missed", function()
    local e = on_api{ note = "old", highlights = { { text = "tide", context = "A tide came in.", note = "" } } }
    e.dev:highlight(FILE, "boat", "mine", "The first boat left.")
    e.dev.books[FILE].page = 50
    local r = e.quiet()
    T.eq(e.sent(), "highlight boat > mine, progress 0.49")
    T.eq(r.sent.highlights, 1)
    -- The server's copy still has the old state, without that highlight.
    e.server.articles[URL].note = "newer, but this copy may be old"
    for _ = 1, 2 do
        r = e.quiet()
        T.eq(r.waiting, 1)
        T.eq(#e.server.messages, 2)
        T.eq(r.taken.highlights + r.taken.notes + r.taken.positions + r.sent.deleted + r.removed, 0)
        T.eq(#e.dev.books[FILE].items, 2)
        T.eq(e.store:get(URL).note, "old")
    end
    -- A deleted highlight and a note go also while it waits.
    e.dev.books[FILE].items[2].note = "mine, again"
    table.remove(e.dev.books[FILE].items, 1)
    e.quiet()
    T.eq(e.sent(), "highlight boat > mine, progress 0.49, highlight boat > mine, again (mine), unhighlight tide")
end)

T.case("what Obsidian made of the messages comes back as the same highlights", function()
    local e = on_api()
    e.dev:highlight(FILE, "boat", "mine", "The first boat left.")
    e.dev:highlight(FILE, "boat", nil, "A second boat stayed.")
    e.quiet()
    e.server:fetched()
    e.server.articles[URL].highlights = {
        { text = "boat", context = "The *first* boat left", note = "mine" },
        { text = "boat", context = "A second boat stayed.", note = "Obsidian's" },
        { text = "boat", context = "No other boat was seen.", note = "" },
    }
    local r = e.quiet()
    T.eq(e.sent(), "")
    T.eq(r.taken.highlights, 1, "only the third is new")
    T.eq(r.taken.notes, 1)
    T.eq(e.dev.books[FILE].items[1].note, "mine")
    T.eq(e.dev.books[FILE].items[2].note, "Obsidian's")
    -- The sentence as Obsidian writes it names the highlight from now on.
    e.dev.books[FILE].items[1].note = "more"
    e.quiet()
    T.eq(e.server.messages[1].body.context, "The *first* boat left")
end)

T.case("a highlight that is gone in Obsidian stays here and is not sent again", function()
    local e = on_api{ highlights = { { text = "tide", context = "A tide came in.", note = "" } } }
    e.server.articles[URL].highlights = {}
    e.quiet()
    T.eq(e.sent(), "")
    T.eq(#e.dev.books[FILE].items, 1)
end)

T.case("finished: archived, the file leaves at once and does not come back while the move waits", function()
    local e = on_api()
    e.dev.books[FILE].finished = true
    local r = e.quiet()
    T.eq(e.sent(), "progress 1, move archive")
    T.eq(r.removed, 1)
    T.eq(e.dev.files[FILE], nil)
    r = e.quiet()
    T.eq(r.taken.articles, 0)
    e.server:fetched()
    e.server:drop(URL)
    T.eq(e.quiet().taken.articles, 0)
end)

T.case("the device died after sending, before it noted that down: a note changed since still goes", function()
    local e = on_api()
    e.dev:highlight(FILE, "boat", "mine", "The first boat left.")
    e.dev:highlight(FILE, "boat", nil, "A second boat stayed.")
    e.quiet()
    e.store:get(URL).highlights = {}
    e.dev.books[FILE].items[1].note = "mine, and more"
    e.quiet()
    T.eq(e.sent(), "highlight boat > mine, highlight boat, highlight boat > mine, and more", "the article still waits")
    e.quiet()
    T.eq(#e.server.messages, 3, "once")
end)

T.case("what was sent is noted down before the next request", function()
    local e = on_api()
    e.dev:highlight(FILE, "boat", "mine", "The first boat left.")
    e.dev.books[FILE].page = 50
    local noted
    e.server.fail = function(_, body)
        if body and #body > 1 then return { status = 400 } end
        if body and body[1].kind == "progress" then noted = e.saved():find('"mine"', 1, true) ~= nil end
    end
    e.quiet()
    T.eq(noted, true)
end)

T.case("books: sent in lists after the articles, noted down as each list is taken", function()
    local e = on_api()
    local changes, noted, saved = {}, 0, {}
    for i = 1, 5 do changes[i] = { name = "b.epub", key = "k" .. i, body = { text = ("t"):rep(700000) .. i } } end
    e.ctx.books = {
        changes = function() return changes, { { title = "c.epub", text = "could not be read" } } end,
        sent = function() noted = noted + 1 end,
        save = function(_, all) saved[#saved + 1] = noted .. tostring(all) return true end,
    }
    local posts = 0
    e.server.fail = function(what)
        if what ~= "POST /messages" then return end
        posts = posts + 1
        return posts == 2 and { status = 500 } or nil
    end
    local r = e.sync()
    T.eq(r.ok, false)
    T.eq(r.books, 2)
    T.same(saved, { "2false" }, "the second list is not noted")
    T.eq(#e.server.messages, 2)
    T.eq(e.server.messages[1].kind .. e.server.messages[1].article, "book_highlight")
    T.eq(texts(r), "c.epub: could not be read")
    e.server.fail, changes = nil, { unpack(changes, 3) }
    r = e.sync()
    T.eq(r.books, 3)
    T.eq(saved[#saved], "5true")
end)
