-- A round trip with the API, in the real KOReader: download with pictures,
-- highlights, notes, positions, moves and links, each message as it reaches
-- the server, a sync while Obsidian has not fetched them, and what comes back
-- once it did. The server is the real one of the API.
-- bench: worker=real timeout=420
local B = ...
local L = dofile(B.bench .. "/scenarios/lib_obsidian.lua")(B)
local Menu = require("readlater.menu")
local SyncUI = require("readlater.sync_ui")

local p = L.setup_api()
local settings = p.shared.settings
B.eq(settings:get("folder"), B.docs .. "/Read later API")
B.eq(L.texts(Menu.settings(p)), "Access token: set | Check the access token | Sync when the device goes to sleep | "
    .. "Last sync: never | Sync with: API | Address of the server: " .. B.worker)
Menu.check_token(p)
B.wait(function() return L.top_text() ~= "" and not L.top_text():find("Asking", 1, true) end, 20, "the check of the token")
B.eq(L.top_text(), "The API accepted the access token.")
B.close_dialogs()

-- Ten lines that all have the word, each in a sentence of its own.
local ten = {}
for i = 1, 10 do
    ten[i] = ("<p>Before it comes a line. The %s boat has a <b>lantern</b> on its mast, number %d. After it one more.</p>")
        :format(({ "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth" })[i], i)
        .. ("<p>" .. ("Filler text that makes the page longer. "):rep(60) .. "</p>")
end
local tools = L.article("small-tools", { title = "The Craft of Small Tools", author = "A. Writer", note = "From the clipper" })
local water = L.article("slow-water", { title = "Slow Water" })
local boats = L.html("boats", table.concat(ten), { title = "Ten Boats" })

-- 1. The first download.
L.log()
local r, text = L.sync("1-first")
B.eq(r.ok, true)
B.eq(r.taken.articles, 3)
B.eq(L.problems(r), "")
B.check(text:find("Articles downloaded: 3", 1, true), text)
B.eq(L.record(tools).file, B.docs .. "/Read later API/The Craft of Small Tools From A. Writer.epub")
local listing = io.popen("unzip -l '" .. L.record(tools).file .. "'"):read("*a")
B.check(select(2, listing:gsub("%.png", "")) >= 2, "its pictures are in the book: " .. listing)
B.eq(#L.messages(), 0, "nothing to say yet")
local log = L.log()
B.eq(#log, 1, "one request for all of it")

-- 2. A word, with a note, and a whole sentence; the book is closed on
-- another page, and a sync sends everything.
local ui = L.open(tools)
local word = L.owner_highlight(ui, "reads")
word.note = "both do"
L.owner_highlight(ui, "Write the help text first.")
ui.document:gotoPage(ui.document:getPageCount())
ui:handleEvent(require("ui/event"):new("GotoPage", 2))
B.sleep(0.3)
local pages, page = ui.document:getPageCount(), ui:getCurrentPage()
B.close()
r = L.sync("2-highlights")
B.eq(r.sent.highlights, 2)
B.eq(r.sent.positions, 1)
B.eq(L.problems(r), "")
local messages = L.messages()
B.eq(#messages, 3)
L.same(messages[2], { kind = "highlight", article = tools, body = { text = "reads", note = "both do", was = "",
    context = messages[2].body.context } })
B.eq(messages[2].body.context, "Users will try the obvious flag, then the second most obvious, and then nobody reads the manual.")
L.same(messages[1], { kind = "highlight", article = tools,
    body = { text = "Write the help text first.", context = "", note = "", was = "" } })
B.eq(messages[3].kind, "progress")
B.eq(messages[3].body.value, require("readlater.position").fraction(page, pages), "where the owner is")
log = L.log()
local posts = 0
for _, q in ipairs(log) do
    if q.method == "POST" then posts = posts + 1 end
end
B.eq(posts, 2, "the highlights in one request, the position in another")

-- 3. Obsidian has not synced: the server shows its old copy. Nothing is
-- lost here and nothing is sent twice.
r = L.sync("3-waiting")
B.eq(r.ok, true)
B.eq(r.waiting, 1)
B.eq(#L.messages(), 3, "nothing was sent again")
B.eq(r.taken.notes + r.taken.highlights + r.taken.positions + r.sent.deleted + r.removed, 0)
ui = L.open(tools)
B.eq(L.kobo_highlights(ui), "Write the help text first.[] | reads[both do]")
-- A changed note and another highlight while it waits still go.
ui.annotation.annotations[2].note = "both of them"
L.owner_highlight(ui, "Make it right.")
B.close()
r = L.sync("4-waiting-more")
B.eq(r.sent.notes, 1)
B.eq(r.sent.highlights, 1)
messages = L.messages()
B.eq(#messages, 5)
B.eq(messages[5].body.was .. " > " .. messages[5].body.note, "both do > both of them")

-- 4. Obsidian syncs, and puts the article back with the highlights.
B.eq(L.dots(), 5)
B.eq(#L.vault[tools].highlights, 3)
B.eq(L.vault[tools].highlights[2].note, "both of them")
B.check(L.vault[tools].progress > 0)
-- Obsidian finds the sentence in its own text, and may write it another way.
L.vault[tools].highlights[2].context = "Users will try the *obvious* flag, then the second most obvious, and then nobody reads the manual"
L.put()
r = L.sync("5-back")
B.eq(L.problems(r), "")
B.eq(r.taken.highlights + r.taken.notes + r.taken.positions, 0, "all of it was known")
B.eq(#L.messages(), 0, "and there is nothing to send")
ui = L.open(tools)
B.eq(L.kobo_highlights(ui), "Write the help text first.[] | reads[both of them] | Make it right.[]")
-- That way of writing it is the one Obsidian looks for from now on.
ui.annotation.annotations[2].note = "both of them, always"
B.close()
B.eq(L.sync("6-note").sent.notes, 1)
B.eq(L.messages()[1].body.context, L.vault[tools].highlights[2].context)
L.dots()
B.eq(#L.vault[tools].highlights, 3, "the same highlight there")

-- 5. A highlight and a note made in Obsidian, on the seventh of ten equal
-- words, and one with no context. The position from Obsidian too.
table.insert(L.vault[boats].highlights, { text = "lantern", note = "made in Obsidian",
    context = "The seventh boat has a lantern on its mast, number 7." })
L.vault[boats].progress, L.vault[boats].progress_at = 0.6, os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() + 5)
L.put()
r = L.sync("7-from-obsidian")
B.eq(r.taken.highlights, 1)
B.eq(r.taken.positions, 1)
ui = L.open(boats)
B.eq(L.kobo_highlights(ui), "lantern[made in Obsidian]")
local item = ui.annotation.annotations[1]
B.eq(ui.document:getTextFromXPointers(L.hit(ui, "The seventh boat").start, item.pos1), "The seventh boat has a lantern",
    "on the seventh")
B.check(ui:getCurrentPage() / ui.document:getPageCount() > 0.45, "at Obsidian's place")
B.screenshot("seventh")
ui.link:onGoBackLink()
B.sleep(0.3)
B.eq(ui:getCurrentPage(), 1, "Back returns to where the book opened")
-- The owner's own on the third, with its sentence.
L.owner_highlight(ui, "lantern", nil, 3)
B.close()

-- 6. A note changed on both sides keeps both texts.
L.vault[tools].highlights[3].note = "said in Obsidian"
L.put()
ui = L.open(tools)
ui.annotation.annotations[3].note = "said on the Kobo"
B.close()
r = L.sync("8-both")
B.eq(L.problems(r), "")
messages = L.messages()
local both, third
for _, m in ipairs(messages) do
    if m.article == tools and m.kind == "highlight" then both = m.body end
    if m.article == boats and m.kind == "highlight" then third = m.body end
end
B.eq(third.context, "The third boat has a lantern on its mast, number 3.")
B.eq(both.was, "said in Obsidian", "Obsidian replaces the note it has")
B.check(both.note:find("said on the Kobo", 1, true) and both.note:find("said in Obsidian", 1, true), "both texts: " .. both.note)
L.dots()
B.eq(L.vault[tools].highlights[3].note, both.note)
ui = L.open(tools)
B.eq(ui.annotation.annotations[3].note, both.note)

-- 7. A highlight taken away on the Kobo, the note on the article, a link.
ui.bookmark:removeItemByIndex(1)
Menu.edit_note(B.plugin("readlater"))
B.sleep(0.2)
L.fill_dialog("Typed on the Kobo")
Menu.save_link(B.plugin("readlater"), "https://example.org/another page")
B.close_dialogs()
Menu.save_link(B.plugin("readlater"), "https://example.org/another")
B.close_dialogs()
B.close()
r = L.sync("9-edits")
B.eq(r.sent.deleted, 1)
B.eq(r.sent.links, 1)
messages = L.messages()
L.same(messages[1], { kind = "save_link", article = "", body = { url = "https://example.org/another" } })
local kinds = {}
for _, m in ipairs(messages) do kinds[m.kind] = m.body end
L.same(kinds.unhighlight, { text = "Write the help text first.", context = "", was = "" })
L.same(kinds.article_note, { text = "Typed on the Kobo", was = "From the clipper" })
L.dots()
L.same(L.vault.links, { "https://example.org/another" })
B.eq(L.vault[tools].note, "Typed on the Kobo")
B.eq(#L.vault[tools].highlights, 2)

-- 8. Removed in Obsidian: it stays here until the article leaves, and is
-- not sent there again.
table.remove(L.vault[tools].highlights, 2)
L.put()
r = L.sync("10-removed")
B.eq(r.sent.highlights + r.sent.notes, 0)
B.eq(#L.messages(), 0)
ui = L.open(tools)
B.check(L.kobo_highlights(ui):find("Make it right.", 1, true), "still in the book")

-- 9. With Wi-Fi on: a highlight goes at once, and the place in the book
-- when it is closed.
L.online = true
local new = L.owner_highlight(ui, "Make it work.")
B.wait(function() return new.readlater_id end, 20, "the highlight sent at once")
B.eq(L.messages()[1].body.text, "Make it work.")
ui:handleEvent(require("ui/event"):new("GotoPage", 3))
B.sleep(0.2)
B.close()
B.wait(function() return #L.messages() == 2 end, 20, "the position sent on closing")
B.eq(L.messages()[2].kind, "progress")
L.dots()
-- Closed where it was: nothing to say.
ui = L.open(tools)
B.close()
B.sleep(SyncUI.UNTOUCHED * 2 + 1)
B.eq(#L.messages(), 0, "the same place is not sent again")
-- Without Wi-Fi nothing is asked for on closing.
L.online = false
ui = L.open(tools)
ui:handleEvent(require("ui/event"):new("GotoPage", 1))
B.sleep(0.2)
L.log()
B.close()
B.sleep(SyncUI.UNTOUCHED * 2 + 1)
B.eq(#L.log(), 0, "no request without Wi-Fi")

-- 10. Finished on the Kobo, with KOReader's own button, and moved to Later
-- from the menu. Both files leave although Obsidian has not synced, and do
-- not come back.
require("apps/filemanager/filemanagerutil").genStatusButtonsRow(L.record(tools).file, function() end)[3].callback()
B.eq(B.sidecar_data(L.record(tools).file).summary.status, "complete")
ui = L.open(water)
L.menu_item(Menu.document_items(B.plugin("readlater")), "Move to Later at the next sync").callback()
B.close_dialogs()
B.close()
local files = { L.record(tools).file, L.record(water).file }
r = L.sync("11-moves")
B.eq(L.problems(r), "")
B.eq(r.sent.moved, 2)
B.eq(r.removed, 2)
B.eq(L.exists(files[1]) or L.exists(files[2]), false, "both left the device")
local moves = {}
for _, m in ipairs(L.messages()) do
    if m.kind == "move" then moves[m.article] = m.body.to end
end
L.same(moves, { [tools] = "archive", [water] = "later" })
r = L.sync("12-not-again")
B.eq(r.taken.articles, 0, "not downloaded while the move waits")
L.dots()
L.same(L.vault.moved, { [tools] = "archive", [water] = "later" })
r = L.sync("13-gone")
B.eq(r.taken.articles, 0)
B.eq(#L.messages(), 0)
-- Moved back into the Inbox in Obsidian: it comes again, with its highlights.
L.article("slow-water", { title = "Slow Water" })
table.insert(L.vault[water].highlights, { text = "tide", note = "", context = "Waiting: for a ferry, for a lock to fill, for the tide to turn." })
L.put()
r = L.sync("14-again")
B.eq(r.taken.articles, 1)
ui = L.open(water)
B.eq(L.kobo_highlights(ui), "tide[]")
B.close()
local shown = B.read_file(B.out .. "/koreader.log") or ""
B.check(not shown:find(B.worker_token, 1, true), "the token is not in KOReader's log")

-- 11. An article that left the Inbox in Obsidian while a highlight here
-- waited: the highlight goes, the open book stays, and it leaves once closed.
ui = L.open(boats)
L.owner_highlight(ui, "lantern", nil, 5)
L.upload{ L.vault[water] }
r, text = L.sync("15-left-while-open")
B.eq(r.sent.highlights, 1)
messages = L.messages()
B.eq(messages[#messages].body.context, "The fifth boat has a lantern on its mast, number 5.")
B.check(L.problems(r):find("Kept on the device, it is open", 1, true), L.problems(r))
B.check(L.exists(L.record(boats).file), "the open book stays")
local file = L.record(boats).file
B.close()
r = L.sync("16-closed")
B.eq(r.removed, 1)
B.eq(L.exists(file), false)
B.eq(L.record(boats), nil)
r, text = L.sync("17-quiet")
B.check(text:find("Nothing had changed on either side.", 1, true), text)
