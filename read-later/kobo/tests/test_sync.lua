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
    local e = { server = FakeServer.new(side or Sides.computer), dev = FakeDevice.new(), progress = {}, now = 1800000000 }
    local disk, path = store_fs(), "/data/sync" .. n .. "/library.json"
    e.store = assert(Store.open({ path = path, fs = disk }))
    function e.saved() return disk.files[path] or "" end
    e.ctx = {
        server = e.server.api, store = e.store,
        settings = { get = function(_, key) assert(key == "folder") return FOLDER end },
        kodoc = e.dev.kodoc, epub = e.dev.epub, zip = function() end, fs = e.dev.fs, ui = e.dev.ui,
        fetch = function() return nil, "no pictures here" end,
        progress = function(text) e.progress[#e.progress + 1] = text end,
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
    T.truthy(table.concat(e.progress, "\n"):find("Downloading 1 of 2: First: a/b", 1, true))
    r = e.quiet()
    T.eq(r.taken.articles, 0)
    T.eq(#e.dev.built, 2, "nothing is built again")
end)

T.case("the screen gets a line for each download, and nothing else", function()
    local e = setup()
    e.add("One", "<p>The quick brown fox jumps over the lazy dog.</p>")
    e.add("Two")
    e.store:add_link("https://example.org/a")
    e.quiet()
    for i, line in ipairs({ "1 of 3: One", "1 of 3: One, picture 1 of 1", "2 of 3: Two", "2 of 3: Two, picture 1 of 1",
        "3 of 3: Saved", "3 of 3: Saved, picture 1 of 1" }) do
        T.eq(e.progress[i], "Downloading " .. line)
    end
    T.eq(#e.progress, 6)
    e.progress = {}
    e.dev:highlight(e.file("One"), "quick brown fox", "my note")
    e.dev:highlight(e.file("Two"), "Text")
    e.store:add_link("https://example.org/a")
    e.quiet()
    T.same(e.progress, {})
end)

T.case("two notes about one address are one article, on every sync", function()
    local e = setup(Sides.api)
    e.add("One")
    table.insert(e.server.order, 1, address("One"))
    T.eq(e.quiet().taken.articles, 1)
    T.eq(e.quiet().taken.articles, 0)
    T.truthy(e.record("One").file)
end)

T.case("place_pending places in the open book, not found becomes unplaced, closed books are left", function()
    local e = setup()
    e.add("One", "<p>Alpha beta gamma. Delta.</p>", { highlights = {
        { text = "beta gamma", context = "", note = "nice" }, { text = "not in this book", context = "", note = "" } } })
    e.quiet()
    local file, id = e.file("One"), address("One")
    T.same(Sync.place_pending(e.ctx, id), { placed = 0, unplaced = 0 }, "the book is not open")
    e.dev:open(file)
    T.same(Sync.place_pending(e.ctx, id), { placed = 1, unplaced = 1 })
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

T.case("the open book: pending highlights are placed during the sync", function()
    local e, file = synced_one()
    e.dev:open(file)
    e.article("One").highlights[1] = { text = "quick brown", context = "", note = "" }
    local r = e.quiet()
    T.eq(r.taken.highlights, 1)
    T.eq(r.placed, 1)
    T.truthy(next(e.dev:by_link(file)))
    T.truthy(e.dev.saves >= 1, "the open book was saved")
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

T.case("a note on a highlight that was agreed without one is a change, sent once", function()
    for _, side in ipairs({ Sides.computer, Sides.api }) do
        local e, file = synced_one(nil, nil, side)
        local item = e.dev:highlight(file, "quick brown fox")
        T.eq(e.quiet().sent.highlights, 1)
        T.eq(e.sent(), "highlight quick brown fox")
        item.note = "Written by another plugin"
        local r = e.quiet()
        T.eq(r.sent.highlights, 0, "not a second highlight")
        T.eq(r.sent.notes, 1)
        local sent = #e.server.messages
        T.eq(e.server.messages[sent].body.note, "Written by another plugin")
        T.eq(e.quiet().sent.notes, 0)
        T.eq(#e.server.messages, sent, "nothing more to send")
        T.eq(#e.dev.books[file].items, 1)
        if side == Sides.computer then
            T.eq(#e.article("One").highlights, 1)
            T.eq(e.article("One").highlights[1].note, "Written by another plugin")
        end
    end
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
    local refused = e.record("One").rejected[require("readlater.kodoc").key(item)]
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

T.case("position: sent from the device, then no bounce", function()
    local e, file = synced_one()
    local book = e.dev.books[file]
    book.page, book.last_read = 41, 1
    T.eq(e.quiet().sent.positions, 1)
    T.near(e.article("One").progress, 0.4)
    T.near(e.record("One").progress, 0.4)
    local r = e.quiet()
    T.eq(r.sent.positions + r.taken.positions, 0, "no bounce")
    T.eq(#e.server.messages, 1)
end)

T.case("position: taken with the book open jumps at once", function()
    local e, file = synced_one()
    e.dev:open(file)
    e.article("One").progress = 0.5
    T.eq(e.quiet().taken.positions, 1)
    T.same(e.dev.jumps, { 0.5 })
    T.eq(e.dev.books[file].page, 51)
    T.eq(e.record("One").progress, 0.5)
    T.eq(e.record("One").remote_progress, nil)
    local r = e.quiet()
    T.eq(r.sent.positions + r.taken.positions, 0, "no bounce")
end)

T.case("position: taken with the book closed waits in remote_progress until it is opened", function()
    local e, file = synced_one()
    local id = address("One")
    e.dev.books[file].page = 11
    e.quiet() -- agreed 0.1
    e.article("One").progress = 0.5
    T.eq(e.quiet().taken.positions, 1)
    T.eq(e.record("One").remote_progress, 0.5)
    T.near(e.record("One").progress, 0.1)
    -- Later syncs do not send the device's old place back, nor count again.
    local r = e.quiet()
    T.eq(r.sent.positions + r.taken.positions, 0)
    T.eq(e.record("One").remote_progress, 0.5, "the waiting position is kept")
    T.eq(Sync.apply_position(e.ctx, id), false, "not open")
    e.dev:open(file)
    T.eq(Sync.apply_position(e.ctx, id), true)
    T.same(e.dev.jumps, { 0.5 })
    T.eq(e.record("One").progress, 0.5)
    T.eq(e.record("One").remote_progress, nil)
    T.eq(Sync.apply_position(e.ctx, id), false, "nothing waits any more")
    r = e.quiet()
    T.eq(r.sent.positions + r.taken.positions, 0, "no bounce after the jump")
end)

T.case("a new download keeps Obsidian's position, and a book never opened takes a later one", function()
    local e = setup()
    e.add("One", nil, { progress = 0.3 })
    e.quiet()
    T.eq(e.record("One").progress, 0.3)
    T.eq(e.record("One").remote_progress, 0.3)
    e.article("One").progress = 0.6
    T.eq(e.quiet().taken.positions, 1)
    T.eq(e.quiet().taken.positions, 0, "not counted again")
    T.eq(e.sent(), "", "nothing is sent for a book never opened")
    e.dev:open(e.file("One"))
    T.eq(Sync.apply_position(e.ctx, address("One")), true)
    T.eq(e.dev.books[e.file("One")].page, 61)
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

T.case("finished: archived with position 1, and the file removed when all was confirmed", function()
    local e, file = synced_one()
    e.dev:highlight(file, "quick brown fox")
    e.dev.books[file].finished = true
    local r = e.quiet()
    T.eq(e.sent(), "highlight quick brown fox, progress 1, move archive")
    T.eq(r.sent.moved, 1)
    T.eq(r.removed, 1)
    T.eq(e.dev.files[file], nil)
    T.eq(e.record("One"), nil)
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

T.case("Archive and Move to Later chosen on the device", function()
    local e = setup()
    e.add("One")
    e.add("Two")
    e.quiet()
    e.record("One").edits = { location = "archive" }
    e.record("Two").edits = { location = "later" }
    local r = e.quiet()
    T.eq(r.sent.moved, 2)
    T.eq(r.removed, 2)
    T.eq(e.sent(), "move archive, move later")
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
    T.same(r.stopped, { kind = "timeout", error = "timed out", step = "list" })
    -- An answer to the Inbox that would be a refusal elsewhere stops too.
    e.server.fail = function() return { status = 400 } end
    r = e.sync()
    T.eq(r.stopped.kind, "rejected")
    T.eq(r.stopped.step, "list")
    e.server.fail = nil
    e.cancel = function() return true end
    r = e.sync()
    T.same(r.stopped, { kind = "cancelled", error = "cancelled", step = "list" })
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
    T.near(e.article("Two").progress, 0.4)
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
    T.eq(r.stopped.step, "documents")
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

T.case("a fatal failure of an article's update stops at step documents, and nothing is claimed", function()
    local e, file = synced_one()
    e.dev.books[file].page = 30
    e.server.fail = function(_, body) return body and { status = 429, body = { error = "busy" } } or nil end
    local r = e.sync()
    T.eq(r.stopped.kind, "status")
    T.eq(r.stopped.step, "documents")
    T.eq(r.sent.positions, 0)
    T.eq(e.record("One").progress, 0)
    e.server.fail = nil
    T.eq(e.quiet().sent.positions, 1)
end)

T.case("cancel after the changes were sent and during a download", function()
    local e = setup()
    e.add("One")
    e.add("Two")
    e.quiet()
    for _, title in ipairs({ "One", "Two" }) do
        e.dev:open(e.file(title))
        e.dev.books[e.file(title)].page = 50
    end
    e.dev:close()
    e.cancel = function() return #e.server.messages > 0 end
    local r = e.sync()
    T.eq(r.ok, false)
    T.eq(r.stopped.kind, "cancelled")
    T.eq(r.sent.positions, 2, "what the request brought is noted down")
    -- During a download: Epub's progress asks too.
    e.add("Three")
    e.cancel = function() return #e.dev.built > 2 end
    r = e.sync()
    T.same(r.stopped, { kind = "cancelled", error = "cancelled", step = "download" })
    T.eq(e.record("Three"), nil)
    e.cancel = nil
    e.quiet()
    T.truthy(e.record("Three"))
end)

T.case("a file deleted by hand is marked removed and not downloaded again", function()
    local e, file = synced_one()
    e.dev.files[file] = nil
    e.quiet()
    T.eq(e.record("One").removed, true)
    T.eq(e.record("One").file, nil)
    e.quiet()
    T.eq(#e.dev.built, 1, "not downloaded again")
    e.server:drop(address("One"))
    e.quiet()
    T.eq(e.record("One"), nil, "forgotten once it left the Inbox")
end)

T.case("an article without text is skipped until it has one; another build failure is tried again", function()
    local e = setup()
    e.add("Empty", "   ")
    e.add("Broken")
    e.dev.epub_fail[address("Broken")] = "write"
    local r = e.sync()
    T.truthy(r.ok)
    T.truthy(texts(r):find("Empty: Obsidian has no text for this article", 1, true))
    T.truthy(texts(r):find("Broken: Could not make the book", 1, true))
    T.truthy(e.record("Empty").skipped)
    T.eq(e.record("Empty").file, nil)
    T.eq(e.record("Broken"), nil)
    e.dev.epub_fail = {}
    e.quiet()
    T.eq(#e.dev.built, 3, "only the broken one is built again")
    T.truthy(e.record("Broken").file)
    -- Obsidian has the page now.
    e.article("Empty").html = "<p>Here it is.</p>"
    T.eq(e.quiet().taken.articles, 1)
    T.eq(e.record("Empty").skipped, nil)
    T.truthy(e.dev.files[e.file("Empty")])
end)

T.case("file names: title From author, safe for FAT, each part with its own limit, numbered when taken", function()
    local name = Sync.file_name
    T.eq(name("Slow Water", "Ann Lee"), "Slow Water From Ann Lee")
    T.eq(name('a/b\\c:d*e?"f', 'g<h>i|j'), "a b c d e f From g h i j")
    T.eq(name("  ..Dots and spaces.. ", " . Ann . "), "Dots and spaces From Ann")
    T.eq(name("tab\there\1"), "tab here")
    for _, nobody in ipairs({ "", "  ", "...", ". ." }) do
        T.eq(name("Title", nobody), "Title", "no author")
    end
    T.eq(name("..."), "Untitled")
    T.eq(name(nil, nil), "Untitled")
    T.eq(name(nil, "Ann"), "Untitled From Ann")
    local e_acute = "\195\169"
    T.eq(name(e_acute:rep(50), e_acute:rep(50)), e_acute:rep(40) .. " From " .. e_acute:rep(20))
    T.eq(name("a" .. e_acute:rep(50)), "a" .. e_acute:rep(39), "not cut inside a character")
    T.eq(name(string.rep("x", 79) .. " y", string.rep("z", 39) .. " y"),
        string.rep("x", 79) .. " From " .. string.rep("z", 39), "no trailing space after the cut")
    local e = setup()
    e.dev.files[FOLDER .. "/Same From Ann.epub"] = "a file of the owner"
    for i, author in ipairs({ "Ann", "Ann", "" }) do
        e.server:put{ url = "d" .. i, title = "Same", author = author, html = "<p>x</p>" }
    end
    e.quiet()
    T.eq(e.store:get("d1").file, FOLDER .. "/Same From Ann (2).epub")
    T.eq(e.store:get("d2").file, FOLDER .. "/Same From Ann (3).epub")
    T.eq(e.store:get("d3").file, FOLDER .. "/Same.epub")
    -- A file on the device keeps its name whatever changes in Obsidian.
    e.server.articles.d3.title, e.server.articles.d3.author = "Other", "Bob"
    e.quiet()
    T.eq(e.store:get("d3").title, "Other")
    T.eq(e.store:get("d3").file, FOLDER .. "/Same.epub")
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

T.case("the report's counts match what happened", function()
    local e = setup()
    e.add("One", "<p>alpha beta gamma delta</p>")
    e.add("Two")
    e.quiet()
    local f1 = e.file("One")
    local a = e.dev:highlight(f1, "alpha beta", "n1")
    local b = e.dev:highlight(f1, "gamma delta")
    e.quiet()
    a.note = "n2"
    e.dev:remove_item(f1, b)
    e.dev:highlight(f1, "brand new")
    e.dev:highlight(f1, "beta gamma")
    e.dev.books[f1].page = 21
    e.refuse("highlight", "no", "brand new")
    e.article("Two").highlights[1] = { text = "Text of", context = "", note = "x" }
    e.article("Two").progress = 0.25
    e.add("Three")
    local r = e.sync()
    T.truthy(r.ok)
    T.same(r.sent, { links = 0, highlights = 1, notes = 1, deleted = 1, positions = 1, edits = 0, moved = 0 })
    T.same(r.taken, { articles = 1, highlights = 1, notes = 0, positions = 1 })
    T.eq(r.pending, 1)
    T.eq(r.removed, 0)
    T.eq(#r.problems, 1)
    T.eq(r.problems[1].id, address("One"))
    T.eq(r.problems[1].title, "One")
end)

T.case("the token never appears in a problem, a progress text or a stop", function()
    local e, file = synced_one()
    e.dev.books[file].page = 40
    local answer = { status = 400, body = { error = "bad request for Bearer " .. FakeServer.TOKEN } }
    e.server.fail = function(_, body) return body and answer or nil end
    local r = e.sync()
    T.truthy(texts(r):find("Obsidian refused the reading position", 1, true))
    T.falsy(texts(r):find(FakeServer.TOKEN, 1, true), "token in a problem")
    T.falsy(table.concat(e.progress):find(FakeServer.TOKEN, 1, true), "token in progress")
    answer.status = 500
    r = e.sync()
    T.eq(r.stopped.kind, "status")
    T.falsy(r.stopped.error:find(FakeServer.TOKEN, 1, true))
end)

T.case("a refused update is sent again part by part: a refused position holds nothing back", function()
    local e, file = synced_one()
    e.dev.books[file].page = 41
    e.record("One").edits = { note = "kept", location = "archive" }
    e.refuse("progress", "no such place")
    local r = e.sync()
    T.truthy(r.ok)
    T.eq(#r.problems, 1)
    T.truthy(texts(r):find("One: Obsidian refused the reading position (", 1, true), texts(r))
    T.truthy(texts(r):find("no such place", 1, true))
    T.eq(e.sent(), "article_note kept, move archive")
    T.eq(r.sent.edits, 1)
    T.eq(r.sent.moved, 1)
    T.eq(r.sent.positions, 0)
    T.eq(r.removed, 1, "a refused position does not keep the file")
end)

T.case("a refused note on the article holds the move back, the position still goes", function()
    local e, file = synced_one()
    e.dev.books[file].page = 41
    e.record("One").edits = { note = "my note", location = "archive" }
    e.refuse("article_note", "too long")
    local r = e.sync()
    T.truthy(texts(r):find("One: Obsidian refused the note (", 1, true), texts(r))
    T.eq(e.sent(), "progress 0.4")
    T.eq(r.removed, 0)
    T.truthy(e.dev.files[file])
    T.same(e.record("One").edits, { note = "my note", location = "archive" })
    -- Nothing is lost: the next sync sends the rest.
    e.server.fail = nil
    T.eq(e.quiet().removed, 1)
    T.eq(e.sent(), "progress 0.4, article_note my note, move archive")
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

T.case("seconds: ISO times in UTC and with offsets", function()
    T.eq(Sync.seconds("1970-01-01T00:00:00Z"), 0)
    T.eq(Sync.seconds("2000-03-01T00:00:00+00:00"), 951868800)
    T.eq(Sync.seconds("2000-03-01T01:00:00+01:00"), 951868800)
    T.near(Sync.seconds("2026-12-18T10:00:00.250000Z") - Sync.seconds("2026-12-18T10:00:00Z"), 0.25)
    T.eq(Sync.seconds("yesterday"), nil)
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

T.case("a page Obsidian is still fetching comes down at the sync after it has its text", function()
    local e = setup()
    e.server.fetching = true
    e.store:add_link("https://example.org/slow")
    local r = e.sync()
    T.eq(r.sent.links, 1)
    T.eq(r.taken.articles, 0)
    T.eq(texts(r), "Saved: Obsidian is still fetching this page. It comes down at a later Sync")
    T.same(e.store:links(), {}, "the link itself was taken")
    e.server.articles["https://example.org/slow"].html = "<p>The page, fetched.</p>"
    T.eq(e.quiet().taken.articles, 1)
    T.eq(#e.server.messages, 1, "saved once")
end)

T.case("a refused link is named in the report and no longer waits; the others are sent", function()
    local e = setup()
    e.store:add_link("https://example.org/broken")
    e.store:add_link("https://example.org/fine")
    e.server.fail = function(_, body)
        for _, m in ipairs(body or {}) do
            if m.body.url:find("broken") then return { status = 400, body = { error = "bad URL" } } end
        end
    end
    local r = e.sync()
    T.truthy(r.ok, "the sync goes on")
    T.eq(r.sent.links, 1)
    T.truthy(texts(r):find("^Obsidian refused a link %(.*bad URL.*%): https://example.org/broken$"), texts(r))
    T.same(e.store:links(), {})
end)

T.case("when the server cannot be reached the links keep waiting", function()
    local e = setup()
    e.store:add_link("https://example.org/a")
    e.store:add_link("https://example.org/b")
    e.server.fail = function(_, body)
        if body and #body == 2 then return { status = 400 } end
        return body and body[1].body.url == "https://example.org/b" and { status = 502 } or nil
    end
    local r = e.sync()
    T.falsy(r.ok)
    T.eq(r.stopped.step, "links")
    T.eq(r.sent.links, 1, "the first one went")
    T.eq(r.links, 1, "the second waits")
    T.same(e.store:links(), { "https://example.org/b" })
    e.server.fail = nil
    T.eq(e.quiet().sent.links, 1)
    T.eq(e.sent(), "save_link https://example.org/a, save_link https://example.org/b")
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
    T.falsy(e.waiting("One"))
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

T.case("one article with nothing new: not a single request", function()
    local e, file = synced_one()
    e.dev:highlight(file, "quick brown fox")
    e.quiet()
    e.server.requests = {}
    T.falsy(e.waiting("One"))
    no_problems(e.send("One"))
    T.falsy(e.waiting("nobody"))
    e.record("One").edits = { note = "x" }
    e.dev.files[file] = nil
    T.falsy(e.waiting("One"), "the file is gone: left to a Sync")
    e.send("One")
    T.same(e.server.requests, {})
    T.truthy(e.record("One"))
end)

T.case("one article: a failure leaves everything waiting for the next Sync", function()
    local e, file = synced_one()
    local item = e.dev:highlight(file, "quick brown fox", "mine")
    e.record("One").edits = { note = "thoughts" }
    e.server.fail = function() return { kind = "connect" } end
    T.falsy(e.send("One").ok)
    T.eq(e.waiting("One"), 2)
    T.eq(item.readlater_id, nil)
    T.eq(e.record("One").edits.note, "thoughts")
    e.server.fail = nil
    e.quiet()
    T.eq(e.sent(), "highlight quick brown fox > mine, article_note thoughts")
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
    T.eq(e.waiting("One"), nil)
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

T.case("some articles left and one stays, or all were moved here: no doubt", function()
    local e = three()
    e.server:drop(address("T1"))
    e.server:drop(address("T2"))
    T.eq(e.quiet().removed, 2)
    T.eq(e.files(), "- - T3")
    e = three()
    for i = 1, 3 do e.record("T" .. i).edits = { location = "archive" } end
    T.eq(e.quiet().removed, 3)
end)

-- The API: what was sent waits until Obsidian fetches it.

local URL = address("One")
local FILE = FOLDER .. "/One.epub"
local TEXT = "A tide came in. The first boat left. A second boat stayed. No other boat was seen."
local function on_api(more)
    return (synced_one("<p>" .. TEXT .. "</p>", more, Sides.api))
end

T.case("a highlight from Obsidian is placed in its sentence", function()
    local e = setup(Sides.api)
    e.add("One", "<p>" .. TEXT .. "</p>", { note = "n", progress = 0.5,
        highlights = { { text = "boat", context = "A second boat stayed.", note = "why" } } })
    e.quiet()
    e.dev:open(FILE)
    T.eq(Sync.place_pending(e.ctx, URL).placed, 1)
    local item = e.dev.books[FILE].items[1]
    T.eq(item.pos0, tostring(e.dev.books[FILE].text:find("boat stayed", 1, true)), "at the second boat")
    T.eq(item.note, "why")
    T.eq(item.readlater_context, "A second boat stayed.")
end)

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

T.case("a move of the open book: it leaves after it is closed, and the move is sent once", function()
    local e = on_api()
    e.dev:open(FILE)
    e.store:get(URL).edits = { location = "later" }
    local r = e.sync()
    T.eq(e.sent(), "move later")
    T.truthy(texts(r):find("it is open", 1, true), texts(r))
    e.dev:close()
    r = e.quiet()
    T.eq(e.sent(), "move later")
    T.eq(r.removed, 1)
    -- Undone in Obsidian before the file left: it stays.
    e = on_api()
    e.dev:open(FILE)
    e.store:get(URL).edits = { location = "later" }
    e.sync()
    e.dev:close()
    e.server:fetched()
    r = e.quiet()
    T.eq(r.removed, 0)
    T.eq(e.store:get(URL).moved, nil)
end)

T.case("stopped while a list is on its way: what the server took is noted down", function()
    local e = on_api()
    e.dev:highlight(FILE, "tide", nil, "A tide came in.")
    e.dev:highlight(FILE, "first", nil, "The first boat left.")
    e.dev.books[FILE].page = 50
    e.cancel = function() return #e.server.messages > 0 end
    local r = e.sync()
    T.eq(r.stopped.kind, "cancelled")
    T.eq(r.sent.highlights, 2)
    e.cancel = nil
    e.quiet()
    T.eq(e.sent(), "highlight tide, highlight first, progress 0.49", "each once")
end)

T.case("a list that is refused goes one by one, and only the refused one is named", function()
    local e = on_api()
    e.dev:highlight(FILE, "tide", nil, "A tide came in.")
    e.dev:highlight(FILE, "first", nil, "The first boat left.")
    e.server.fail = function(_, body)
        for _, m in ipairs(body or {}) do
            if m.body.text == "tide" then return { status = 400, body = { error = "no tides" } } end
        end
    end
    local r = e.sync()
    T.truthy(r.ok)
    T.eq(e.sent(), "highlight first")
    T.eq(texts(r), "One: Obsidian did not take this highlight: tide")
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

T.case("only one article, closed: its new place goes, and nothing when it did not move", function()
    local e = on_api()
    e.ctx.only = URL
    e.quiet()
    T.eq(e.sent(), "")
    e.dev.books[FILE].page = 30
    T.eq(Sync.waiting(e.ctx, URL), 1)
    e.quiet()
    T.eq(e.sent(), "progress 0.29")
    T.eq(Sync.waiting(e.ctx, URL), nil)
    -- In the open book the place changes with every page: not then.
    e.dev:open(FILE)
    e.dev.books[FILE].page = 60
    T.eq(Sync.waiting(e.ctx, URL), nil)
end)

T.case("only one article, open: a new highlight, note or removal is one request, and nothing is asked for", function()
    local e = on_api{ note = "old", highlights = { { text = "tide", context = "A tide came in.", note = "" } } }
    e.dev:open(FILE)
    e.ctx.only = URL
    local function one(what)
        e.server.requests = {}
        e.quiet()
        T.same(e.server.requests, { "POST /messages" }, what)
        e.quiet()
        T.eq(#e.server.requests, 1, "not twice: " .. what)
    end
    e.dev:highlight(FILE, "boat", "mine", "The first boat left.")
    e.dev:highlight(FILE, "boat", nil, "A second boat stayed.")
    one("two highlights")
    e.dev.books[FILE].items[2].note = "mine, again"
    e.store:get(URL).edits = { note = "new" }
    table.remove(e.dev.books[FILE].items, 1)
    e.server.requests = {}
    e.quiet()
    for _, what in ipairs(e.server.requests) do T.eq(what, "POST /messages") end
    T.eq(#e.server.messages, 5)
    T.eq(e.store:get(URL).note, "new")
end)

T.case("anything_waiting: links, changes in an article, highlights in books", function()
    local e = on_api()
    T.eq(Sync.anything_waiting(e.ctx), false)
    e.store:add_link("https://example.org/l")
    T.eq(Sync.anything_waiting(e.ctx), true)
    e.store:remove_link("https://example.org/l")
    e.dev:highlight(FILE, "tide", nil, "A tide came in.")
    T.eq(Sync.anything_waiting(e.ctx), true)
    e.quiet()
    T.eq(Sync.anything_waiting(e.ctx), false)
    local changes, all = { {} }, 0
    e.ctx.books = { changes = function() return changes, {} end, save = function(_, a) all = a and all + 1 or all end }
    T.eq(Sync.anything_waiting(e.ctx), true)
    changes = {}
    T.eq(Sync.anything_waiting(e.ctx), false)
    T.eq(all, 1, "books without anything new are not read again")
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
