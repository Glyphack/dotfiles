-- Highlights in the owner's own books go to Obsidian: first all of them,
-- also in books that are closed, then only what is new. Nothing about an
-- article of the other side or of the Readwise plugin is among them.
-- bench: worker=real timeout=300
local B = ...
local L = dofile(B.bench .. "/scenarios/lib_obsidian.lua")(B)

local p = L.setup_api()
local function make(path, title, author, html)
    local Epub = require("readlater.epub")
    os.execute("mkdir -p '" .. B.docs .. "/" .. (path:match("(.*)/") or "") .. "'")
    local r = Epub.build{
        html = html, id = path, title = title, author = author, out_path = B.docs .. "/" .. path,
        zip = Epub.koreader_zip(), fs = p.shared.fs,
        fetch = function() return { ok = false, error = "none" } end,
    }
    B.check(r.ok, "the book was made: " .. tostring(r.error or r.kind))
    return B.docs .. "/" .. path
end
-- Articles, not books.
for _, folder in ipairs{ "Read later", "Readwise" } do
    local ui = B.open(make(folder .. "/article.epub", "Article", "", "<p>Not a book of the owner's own.</p>"))
    L.owner_highlight(ui, "owner's own")
    B.close()
end
local one = make("one.epub", "Book One", "First Author",
    "<p>The harbour was quiet. A small boat came in, and nobody saw it. Then it was night.</p>")
local two = make("two.epub", "Book Two", "",
    "<p>Bread needs time. Water, flour and salt are the rest. The oven is hot.</p>")
local ui = B.open(one)
L.owner_highlight(ui, "small boat").note = "first note"
L.owner_highlight(ui, "Then it was night.")
B.close()
ui = B.open(two)
-- As one made before the plugin was there: without the sentence it is in.
L.owner_highlight(ui, "flour").readlater_context = nil
B.close()

L.article("slow-water", { title = "Slow Water" })
local r, shown = L.sync("1-first")
B.eq(L.problems(r), "")
B.eq(r.books, 3)
B.check(shown:find("books", 1, true), shown)
local messages = L.messages()
B.eq(#messages, 3)
local by_text = {}
for _, m in ipairs(messages) do
    B.eq(m.kind .. "/" .. m.article, "book_highlight/")
    by_text[m.body.text] = m.body
end
L.same(by_text["small boat"], { title = "Book One", author = "First Author", file = "one.epub", text = "small boat",
    context = "A small boat came in, and nobody saw it.", note = "first note", was = "" })
L.same(by_text.flour, { title = "Book Two", author = "", file = "two.epub", text = "flour", context = "", note = "", was = "" })

-- Again: nothing.
r = L.sync("2-second")
B.eq(r.books, 0)
B.eq(#L.messages(), 3)
-- A changed note, a new highlight in the open book (its sentence comes
-- along), a removed one, and an article's highlight that is no book's.
ui = B.open(one)
ui.annotation.annotations[1].note = "second note"
L.owner_highlight(ui, "harbour")
for i, item in ipairs(ui.annotation.annotations) do
    if item.text == "Then it was night." then ui.bookmark:removeItemByIndex(i) break end
end
r = L.sync("4-open")
B.eq(L.problems(r), "")
B.eq(r.books, 2)
messages = L.messages()
B.eq(#messages, 5)
by_text = {}
for i = 4, 5 do by_text[messages[i].body.text] = messages[i].body end
B.eq(by_text["small boat"].was .. " > " .. by_text["small boat"].note, "first note > second note")
B.eq(by_text["small boat"].context, "A small boat came in, and nobody saw it.", "as it was first sent")
B.eq(by_text.harbour.context, "The harbour was quiet.")
B.close()
r = L.sync("5-closed")
B.eq(r.books, 0, "the same highlights in the closed book")

-- The server fails: they stay to be sent, and go once.
ui = B.open(two)
L.owner_highlight(ui, "salt")
B.close()
L.config{ { method = "POST", path = "/messages", status = 500 } }
r = L.sync("6-fails")
B.eq(r.ok, false)
B.eq(#L.messages(), 5)
r = L.sync("7-again")
B.eq(r.books, 1)
B.eq(#L.messages(), 6)
L.dots()
B.eq(#L.vault.books, 6)
