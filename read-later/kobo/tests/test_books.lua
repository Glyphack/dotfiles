local T = require("helper")
local Books = require("readlater.books")
local Store = require("readlater.store")

-- A store in memory that counts its saves.
local function store()
    local s = { records = {}, saves = 0 }
    function s:get(id) return self.records[id] end
    function s:put(r) self.records[r.id] = r end
    function s:save()
        self.saves = self.saves + 1
        if self.fails then return nil, "full" end
        return true
    end
    return s
end

-- Kodoc's part: books[path] = { time, highlights... }.
local function setup()
    local e = { store = store(), books = {}, order = {}, reads = 0 }
    e.kodoc = {
        history = function() return e.order end,
        sidecar_time = function(path) return e.books[path].time end,
        real_path = function(path) return path end,
        note_contexts = function() e.noted = true end,
        read = function(_, path)
            e.reads = e.reads + 1
            local b = e.books[path]
            if b.kind then return { ok = false, kind = b.kind } end
            return { ok = true, title = b.title, author = b.author, highlights = b.highlights }
        end,
    }
    e.new = function()
        return Books.new{ store = e.store, skip = function(path) return path:find("^/Read later/") ~= nil end }
    end
    function e.book(path, book)
        e.books[path] = book
        e.order[#e.order + 1] = path
        return book
    end
    -- "text note context was" of each change, and all of them taken.
    function e.take(books, ui)
        local changes = books:changes(e.kodoc, ui)
        local out = {}
        for i, c in ipairs(changes) do
            out[i] = table.concat({ c.body.text, c.body.note, c.body.context, c.body.was }, "/")
            books:sent(c)
        end
        books:save(true)
        return table.concat(out, " ")
    end
    return e
end

local function h(text, note, datetime, context)
    return { text = text, note = note, datetime = datetime or "2026-01-01 10:00:00", context = context }
end

T.case("the first time all highlights of all books, with what the message says", function()
    local e = setup()
    e.book("/b/one.epub", { time = 1, title = "One", author = "A, B", highlights = { h("x", "note"), h("y") } })
    e.book("/b/two.pdf", { time = 1, highlights = { h("z") } })
    e.book("/b/none.epub", {})
    e.book("/Read later/article.epub", { time = 1, highlights = { h("not this") } })
    local changes, problems = e.new():changes(e.kodoc, nil)
    T.same(problems, {})
    T.eq(#changes, 3)
    T.same(changes[1].body, { title = "One", author = "A, B", file = "one.epub", text = "x", context = "", note = "note", was = "" })
    T.same(changes[3].body, { title = "two", author = "", file = "two.pdf", text = "z", context = "", note = "", was = "" })
end)

T.case("later only what is new or has another note; a book that was not touched is not read", function()
    local e = setup()
    local one = e.book("/b/one.epub", { time = 1, highlights = { h("x", "old"), h("y") } })
    e.book("/b/two.epub", { time = 1, highlights = { h("z") } })
    T.eq(e.take(e.new()), "x/old// y/// z///")
    e.reads = 0
    T.eq(e.take(e.new()), "")
    T.eq(e.reads, 0)
    one.time = 2
    one.highlights = { h("x", "new"), h("same text", nil, "2026-01-02 10:00:00"), h("same text", nil, "2026-01-03 10:00:00") }
    T.eq(e.take(e.new()), "x/new//old same text/// same text///")
    T.eq(e.reads, 1)
    -- Moved to another folder: the same book.
    e.books["/c/one.epub"], e.order[1] = one, "/c/one.epub"
    T.eq(e.take(e.new()), "")
end)

T.case("the open book: read as it is now, with sentences; what was sent without one stays without", function()
    local e = setup()
    local one = e.book("/b/one.epub", { time = 1, highlights = { h("x", "old") } })
    T.eq(e.take(e.new()), "x/old//")
    local ui = { document = { file = "/b/one.epub" } }
    one.highlights = { h("x", "new", nil, "An x."), h("y", nil, nil, "A y.") }
    T.eq(e.take(e.new(), ui), "x/new//old y//A y./")
    T.truthy(e.noted)
    one.time = 5
    one.highlights[2].note = "added"
    T.eq(e.take(e.new()), "y/added/A y./")
end)

T.case("not taken: nothing is noted, so it comes again", function()
    local e = setup()
    e.book("/b/one.epub", { time = 1, highlights = { h("x"), h("y") } })
    local books = e.new()
    local changes = books:changes(e.kodoc, nil)
    books:sent(changes[1])
    T.truthy(books:save(false))
    T.eq(e.take(e.new()), "y///", "only the first list was taken")
    T.eq(e.take(e.new()), "")
end)

T.case("a book that cannot be read is named once, until its sidecar changes", function()
    local e = setup()
    local old = e.book("/b/old.epub", { time = 1, kind = "old_format" })
    local books = e.new()
    local changes, problems = books:changes(e.kodoc, nil)
    T.eq(#changes, 0)
    T.eq(problems[1].title, "old.epub")
    T.truthy(problems[1].text:find("old_format", 1, true))
    books:save(true)
    T.same(select(2, e.new():changes(e.kodoc, nil)), {})
    old.time = 2
    T.eq(#select(2, e.new():changes(e.kodoc, nil)), 1)
end)

T.case("the record is written only when something changed, and again after a failure", function()
    local e = setup()
    e.book("/b/one.epub", { time = 1, highlights = { h("x") } })
    local books = e.new()
    books:save(true)
    T.eq(e.store.saves, 0)
    books:sent(books:changes(e.kodoc, nil)[1])
    e.store.fails = true
    T.falsy(books:save(false))
    e.store.fails = nil
    T.truthy(books:save(false))
    books:save(false)
    T.eq(e.store.saves, 2)
end)

T.case("the record survives the store of the plugin", function()
    local dir = os.tmpname()
    os.remove(dir)
    local path = dir .. "/obsidian-books.json"
    local e = setup()
    e.book("/b/one.epub", { time = 1, highlights = { h("x", "note") } })
    e.store = assert(Store.open{ path = path })
    T.eq(e.take(e.new()), "x/note//")
    T.eq(e.take(e.new()), "")
    os.remove(path)
    os.remove(dir)
end)
