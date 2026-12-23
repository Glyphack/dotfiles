--[[
Every Kodoc function in the real KOReader, on EPUBs built with the real
Epub.build from the fixture articles (as in epub.lua). 11 is the linked
mark. A section that fails is recorded as
facts.<section>_error and the others still run; the run fails at the end.

  bench/run.sh bench/scenarios/kodoc.lua
]]
-- bench: worker=real timeout=300
local B = ...
local L = dofile(B.bench .. "/scenarios/lib_epubs.lua")(B)
local Kodoc = require("readlater.kodoc")
local Position = require("readlater.position")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")
local realpath = require("ffi/util").realpath

local errors = {}
local function section(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        local msg = type(err) == "table" and err.message or tostring(err)
        B.fact(name .. "_error", msg)
        errors[#errors + 1] = name
        B.log("section " .. name .. " FAILED: " .. msg)
        -- Leave nothing open or on screen for the next section.
        pcall(B.close_dialogs)
        if B.ui() then pcall(B.close) end
    else
        B.log("section " .. name .. " passed")
    end
end

local function exists(path)
    return lfs.attributes(path, "mode") ~= nil
end

-- A highlight made the way ReaderHighlight:saveHighlight makes one (the
-- owner's own, so no readlater_id), on the first hit of `pattern`.
local function owner_highlight(ui, pattern)
    local doc = ui.document
    local hits = doc:findAllText(pattern, false, 0, 1, false, Kodoc.SEARCH_FLAGS)
    doc:clearSelection()
    B.check(hits and hits[1], "found " .. pattern)
    local pos0, pos1 = hits[1].start, hits[1]["end"]
    local item = {
        page = pos0, pos0 = pos0, pos1 = pos1,
        text = util.cleanupSelectedText(doc:getTextFromXPointers(pos0, pos1)),
        drawer = ui.view.highlight.saved_drawer,
        color = ui.view.highlight.saved_color,
        chapter = ui.toc:getTocTitleByPage(pos0),
    }
    local index = ui.annotation:addItem(item)
    ui:handleEvent(Event:new("AnnotationsModified", { item, nb_highlights_added = 1, index_modified = index }))
    return item
end

-- The first hit of a pattern as { pos0, pos1, text }, as placement gives it.
local function passage(ui, pattern)
    local hits = Kodoc.book(ui).find(pattern, 5)
    B.check(hits[1], "found " .. pattern)
    return { pos0 = hits[1].start, pos1 = hits[1].finish, text = ui.document:getTextFromXPointers(hits[1].start, hits[1].finish) }
end

-- The items of KOReader's bookmark list as it shows them: "type: text".
local function bookmark_list(ui, shot)
    ui.bookmark:onShowBookmark()
    B.sleep(0.3)
    local menu = ui.bookmark.bookmark_menu and ui.bookmark.bookmark_menu[1]
    B.check(menu and menu.item_table, "the bookmark list is shown")
    local out = {}
    for i, item in ipairs(menu.item_table) do
        out[i] = item.type .. ": " .. tostring(item.text_orig)
    end
    if shot then B.screenshot(shot) end
    UIManager:close(ui.bookmark.bookmark_menu)
    B.sleep(0.2)
    return out
end

-- The number of KOReader statistics rows of highlights and notes for the open book.
local function stats_counts(ui)
    local s = ui.statistics
    if not (s and s.data) then return nil end
    return { highlights = s.data.highlights, notes = s.data.notes, enabled = s.settings and s.settings.is_enabled }
end

local built = L.build_all()
local TOOLS = built["small-tools"].path
local CANAL = built["old-canal"].path
local CAFE = built["cafe-lyon"].path
local function copy_book(from, name)
    local path = B.docs .. "/" .. name .. ".epub"
    B.write_file(path, B.read_file(from))
    return path
end

-------------------------------------------------------------------------------
section("s1_closed_read", function()
    local r = Kodoc.read(nil, CANAL)
    B.fact("s1_before_open", r)
    B.check(r.ok and r.known == false and r.linked == false and #r.highlights == 0, "never opened: not known")
    local ui = B.open(CANAL)
    local pages = ui.document:getPageCount()
    ui:handleEvent(Event:new("GotoPage", 9))
    B.sleep(0.2)
    B.close()
    local closed = Kodoc.read(nil, CANAL)
    ui = B.open(CANAL)
    local reopened = ui.document:getCurrentPage()
    B.fact("s1_position", { read_page = closed.page, read_pages = closed.pages, reopened_on = reopened,
        pages = pages, sidecar_percent = B.sidecar_data(CANAL).percent_finished })
    B.eq(closed.page, reopened, "read's page is the page KOReader reopens on")
    B.eq(closed.pages, pages, "read's pages")
    B.eq(closed.known, true, "known after the first open")
    B.eq(closed.finished, false, "not finished")
    -- markBook(true) is "Mark as finished"; written on close.
    ui.status:markBook(true)
    B.eq(Kodoc.read(ui, CANAL).finished, true, "open book: finished at once")
    B.close()
    local after = Kodoc.read(nil, CANAL)
    B.fact("s1_finished", { finished = after.finished, summary = B.sidecar_data(CANAL).summary })
    B.eq(after.finished, true, "closed book: finished")
    -- Back to reading, for the other sections.
    ui = B.open(CANAL)
    ui.status:markBook(false)
    B.close()
end)

-------------------------------------------------------------------------------
local KEY -- the owner's highlight in TOOLS
section("s2_closed_link_note", function()
    local ui = B.open(TOOLS)
    local item = owner_highlight(ui, "Write the help text first.")
    KEY = Kodoc.key(item)
    B.close()
    local before = Kodoc.read(nil, TOOLS)
    B.eq(#before.highlights, 1, "the owner's highlight is in the sidecar")
    B.eq(before.highlights[1].key, KEY, "same key after KOReader saved it")
    B.eq(before.linked, false, "11: a sidecar KOReader wrote has no linked mark")
    local sidecar = B.sidecar_file(TOOLS)
    -- An older modification time, to see whether it is put back.
    lfs.touch(sidecar, os.time() - 3600, os.time() - 3600)
    local mtime_before = lfs.attributes(sidecar, "modification")
    local r = Kodoc.link(nil, TOOLS, KEY, "rl-tools-1")
    B.check(r.ok, "link closed: " .. tostring(r.error))
    r = Kodoc.set_note(nil, TOOLS, KEY, "A note written while closed")
    B.check(r.ok and r.changed, "set_note closed: " .. tostring(r.error))
    local mtime_after = lfs.attributes(sidecar, "modification")
    B.fact("s2_mtime", { before = mtime_before, after = mtime_after, restored = mtime_before == mtime_after })
    B.eq(mtime_after, mtime_before, "the sidecar's modification time is put back")
    local read = Kodoc.read(nil, TOOLS)
    B.eq(read.highlights[1].readlater_id, "rl-tools-1", "readlater_id in the sidecar")
    B.eq(read.highlights[1].note, "A note written while closed", "note in the sidecar")
    B.eq(read.linked, true, "11: link on a closed book sets the mark")
    B.eq(read.last_read, mtime_before, "last_read is the restored time")

    ui = B.open(TOOLS)
    local a = ui.annotation.annotations
    B.eq(#a, 1, "one annotation after opening")
    B.eq(a[1].note, "A note written while closed", "the note shows in the open book")
    B.eq(a[1].readlater_id, "rl-tools-1", "readlater_id on the item")
    B.eq(Kodoc.read(ui, TOOLS).linked, true, "11: open book sees the mark")
    local list = bookmark_list(ui, "s2-bookmark-list")
    B.fact("s2_bookmark_list", list)
    B.eq(list[1], "note: Write the help text first.", "the bookmark list shows it as a note")
    local p = ui.document:getPageFromXPointer(a[1].pos0)
    ui:handleEvent(Event:new("GotoPage", p))
    B.sleep(0.2)
    B.screenshot("s2-note-in-book")
    B.close()
    local again = B.sidecar_data(TOOLS)
    B.eq(again.annotations[1].readlater_id, "rl-tools-1", "readlater_id still there after KOReader saved the sidecar")
    B.eq(again.readlater_linked, true, "11: the mark survives KOReader's close")
end)

-------------------------------------------------------------------------------
section("s3_corrupt", function()
    local book = copy_book(CAFE, "corrupt")
    local ui = B.open(book)
    B.close()
    local sidecar = B.sidecar_file(book)
    B.write_file(sidecar, "return { this is not lua")
    local r = Kodoc.read(nil, book)
    B.fact("s3_read", r)
    B.eq(r.kind, "unreadable", "read: unreadable")
    B.check(exists(sidecar), "the sidecar still exists after read")
    B.eq(Kodoc.link(nil, book, "x", "y").kind, "unreadable", "link: unreadable")
    B.eq(Kodoc.remove_file(book).kind, "unreadable", "remove_file: unreadable")
    B.check(exists(sidecar) and exists(book), "both still exist")
    B.eq(B.read_file(sidecar), "return { this is not lua", "unchanged")
end)

-------------------------------------------------------------------------------
local ADDED_KEY
section("s4_open_add", function()
    local ui = B.open(TOOLS)
    local stats_before = stats_counts(ui)
    -- Two passages, one before and one after the existing highlight.
    local early = passage(ui, "A small tool does one thing, and it does that thing where you already are.")
    local late = passage(ui, "So the defaults matter more than the options.")
    UIManager._dirty[ui] = nil
    local r1 = Kodoc.add(ui, TOOLS, { pos0 = late.pos0, pos1 = late.pos1, text = late.text, readlater_id = "rl-late" })
    B.check(UIManager._dirty[ui], "add asked for a repaint of the reader")
    local r2 = Kodoc.add(ui, TOOLS, { pos0 = early.pos0, pos1 = early.pos1, text = early.text, note = "Placed with a note",
        readlater_id = "rl-early" })
    B.check(r1.ok and r2.ok, "add: " .. tostring(r1.error) .. " " .. tostring(r2.error))
    ADDED_KEY = r1.key
    local dup = Kodoc.add(ui, TOOLS, { pos0 = late.pos0, pos1 = late.pos1, text = late.text, readlater_id = "rl-late" })
    B.eq(dup.kind, "exists", "the same readlater_id is not placed twice")
    local a = ui.annotation.annotations
    local order = {}
    for i, item in ipairs(a) do
        order[i] = { readlater_id = item.readlater_id, text = item.text, pageno = item.pageno, drawer = item.drawer, color = item.color,
            chapter = item.chapter, epubcfi = item.epubcfi, datetime = item.datetime }
    end
    B.fact("s4_items", order)
    B.fact("s4_default_style", { drawer = ui.view.highlight.saved_drawer, color = ui.view.highlight.saved_color })
    B.fact("s4_has_epubcfi_function", ui.document.getEPubCFIRangeFromXPointers ~= nil)
    B.eq(#a, 3, "three highlights")
    B.eq(a[1].readlater_id, "rl-early", "in position order: the early one first")
    B.eq(a[2].readlater_id, "rl-tools-1", "the owner's in the middle")
    B.eq(a[3].readlater_id, "rl-late", "the late one last")
    for _, item in ipairs(a) do
        B.check(type(item.pageno) == "number", "pageno set")
        B.eq(item.drawer, ui.view.highlight.saved_drawer, "default drawer")
    end
    B.eq(a[1].pageno, 1, "the early one is on page 1")
    B.eq(Kodoc.read(ui, TOOLS).linked, true, "11: add keeps the mark")
    local list = bookmark_list(ui)
    B.fact("s4_bookmark_list", list)
    B.eq(#list, 3, "three in the bookmark list")
    B.check(list[1]:find("^note: A small tool"), "first: the early one, a note")
    B.check(list[3]:find("^highlight: So the defaults"), "last: the late one, a highlight")
    ui:handleEvent(Event:new("GotoPage", 1))
    B.sleep(0.2)
    B.screenshot("s4-added-page1")
    ui:handleEvent(Event:new("GotoPage", a[3].pageno))
    B.sleep(0.2)
    B.screenshot("s4-added-late")
    B.fact("s4_statistics", { before = stats_before, after = stats_counts(ui) })
    B.close()
    ui = B.open(TOOLS)
    local ids = {}
    for i, item in ipairs(ui.annotation.annotations) do ids[i] = tostring(item.readlater_id) end
    B.eq(table.concat(ids, " "), "rl-early rl-tools-1 rl-late", "after reopening, with readlater_id")
    B.close()
end)

-------------------------------------------------------------------------------
section("s5_open_set_note", function()
    -- KOReader draws no note mark by default (highlight_note_marker nil);
    -- the owner can choose one. The view reads it when the book opens.
    G_reader_settings:saveSetting("highlight_note_marker", "sideline")
    local ui = B.open(TOOLS)
    local a = ui.annotation.annotations
    local p = a[3].pageno
    ui:handleEvent(Event:new("GotoPage", p))
    B.sleep(0.2)
    B.screenshot("s5-before")
    -- Nothing pending, then set_note: the reader is marked for a repaint
    -- by the call itself (screenshots force one, so they cannot show it).
    UIManager._dirty[ui] = nil
    local r = Kodoc.set_note(ui, TOOLS, ADDED_KEY, "Now a note")
    B.check(r.ok and r.changed, "set_note open")
    B.check(UIManager._dirty[ui], "set_note asked for a repaint of the reader")
    B.sleep(0.3)
    B.screenshot("s5-note-added")
    local list = bookmark_list(ui)
    B.check(list[3]:find("^note: So the defaults"), "the item is a note now: " .. list[3])
    UIManager._dirty[ui] = nil
    r = Kodoc.set_note(ui, TOOLS, ADDED_KEY, "")
    B.check(r.ok and r.changed, "set_note open, cleared")
    B.check(UIManager._dirty[ui], "clearing asked for a repaint")
    B.sleep(0.3)
    B.screenshot("s5-note-removed")
    list = bookmark_list(ui)
    B.check(list[3]:find("^highlight: So the defaults"), "the item is a highlight again: " .. list[3])
    B.eq(Kodoc.set_note(ui, TOOLS, ADDED_KEY, nil).changed, false, "no change")
    B.close()
    G_reader_settings:delSetting("highlight_note_marker")
end)

-------------------------------------------------------------------------------
section("s6_find", function()
    local ui = B.open(TOOLS)
    local book = Kodoc.book(ui)
    local hits = book.find("Measure before you cut.", 5)
    B.fact("s6_repeated", hits)
    B.eq(#hits, 2, "two hits for the repeated sentence")
    for _, h in ipairs(hits) do
        B.check(type(h.start) == "string" and type(h.finish) == "string", "hits have start and finish")
    end
    B.eq(book.text(hits[1].start, hits[1].finish), "Measure before you cut.", "text between them")
    B.check(book.before(hits[1].start, hits[2].start), "before")
    B.check(not book.before(hits[2].start, hits[1].start), "not before")
    local across = book.find("is to write programs that work together and expect", 5)
    B.fact("s6_across_em", across)
    B.eq(#across, 1, "across <em> inside one paragraph")
    B.eq(#book.find("nothing like this is in the book", 5), 0, "no hit is an empty list")
    -- Page 1 holds hits of both searches. A control first: KOReader's own
    -- findAllText without clearSelection, to see what the marks look like.
    ui:handleEvent(Event:new("GotoPage", 1))
    B.sleep(0.2)
    ui.document:findAllText("Measure before you cut.", false, 0, 10, false, Kodoc.SEARCH_FLAGS)
    B.screenshot("s6-control-uncleared")
    ui.document:clearSelection()
    book.find("Measure before you cut.", 5)
    book.find("is to write programs that work together and expect", 5)
    B.screenshot("s6-after-search")
    B.close()

    ui = B.open(CANAL)
    book = Kodoc.book(ui)
    local socket = require("socket")
    local patterns = {
        "The walk ends at the basin, where the canal meets the river.",
        "A heron watched the second lock and nobody seemed to mind.",
        "nobody seemed to mind",
        "a sentence that is not there at all",
    }
    local times = {}
    for i, pattern in ipairs(patterns) do
        local t0 = socket.gettime()
        local n = #book.find(pattern, 5)
        times[i] = { pattern = pattern, hits = n, ms = math.floor((socket.gettime() - t0) * 1000 + 0.5) }
    end
    B.fact("s6_canal_search_times", times)
    ui:handleEvent(Event:new("GotoPage", 1))
    B.sleep(0.2)
    B.screenshot("s6-canal-after-search")
    B.close()
end)

-------------------------------------------------------------------------------
section("s7_jump", function()
    -- Right after opening: from the after-open callback, before any sleep.
    local ReaderUI = require("apps/reader/readerui")
    local jumped, page_before
    ReaderUI:showReader(CANAL, nil, true, nil, function(reader)
        page_before = reader.document:getCurrentPage()
        jumped = Kodoc.jump(reader, 0.5)
    end)
    B.wait(function() return jumped and ReaderUI.instance and ReaderUI.instance.document end, 30, "the jump on open")
    B.sleep(0.5)
    local ui = ReaderUI.instance
    local pages = ui.document:getPageCount()
    B.fact("s7_on_open", { before = page_before, result = jumped, now = ui.document:getCurrentPage(), pages = pages })
    B.eq(jumped.page, Position.page(0.5, pages), "the page of the fraction")
    B.eq(ui.document:getCurrentPage(), jumped.page, "landed there")
    ui:handleEvent(Event:new("Back"))
    B.sleep(0.3)
    B.eq(ui.document:getCurrentPage(), page_before, "Back returns to where it was")
    for _, f in ipairs({ 0, 0.2, 0.999, 1, (5 - 1) / pages }) do
        local r = Kodoc.jump(ui, f)
        B.sleep(0.2)
        B.eq(ui.document:getCurrentPage(), Position.page(f, pages), "jump to " .. f)
        B.eq(r.page, Position.page(f, pages), "result page for " .. f)
    end
    B.close()
end)

-------------------------------------------------------------------------------
section("s8_remove_file", function()
    local ReadHistory = require("readhistory")
    local ReadCollection = require("readcollection")
    local fm = B.fm()
    -- A synced book: one highlight with a readlater_id; in history and a collection.
    local synced = copy_book(TOOLS, "remove-synced")
    local ui = B.open(synced)
    local p = passage(ui, "Write the help text first.")
    Kodoc.add(ui, synced, { pos0 = p.pos0, pos1 = p.pos1, text = p.text, readlater_id = "rl-rm" })
    B.check(Kodoc.remove_file(synced, ui).kind == "open", "the open book is refused")
    B.check(exists(synced), "still there")
    B.close()
    local real = realpath(synced)
    ReadCollection:addItem(real, ReadCollection.default_collection_name)
    ReadCollection:write()
    B.check(ReadHistory:getIndexByFile(real), "in the history")
    B.check(ReadCollection:isFileInCollections(real, true), "in a collection")
    fm.file_chooser:refreshPath()
    local sdr = synced:gsub("%.epub$", ".sdr")
    B.check(exists(sdr), "has a sidecar folder")
    local r = Kodoc.remove_file(synced)
    B.check(r.ok, "remove_file: " .. tostring(r.error))
    local hist = ReadHistory.hist[ReadHistory:getIndexByFile(real) or 0]
    B.fact("s8_after", {
        epub = exists(synced), sdr = exists(sdr),
        history_entry = hist and { dim = hist.dim, select_enabled = hist.select_enabled } or "removed",
        in_collection = ReadCollection:isFileInCollections(real, true),
        stored_path = synced, real_path = real,
    })
    B.check(not exists(synced) and not exists(sdr), "the EPUB and its .sdr are gone")
    B.check(not ReadCollection:isFileInCollections(real, true), "out of the collection")
    B.check(hist == nil or hist.dim, "the history entry is gone or dimmed, as the file manager leaves it")
    fm.file_chooser:refreshPath()
    B.sleep(0.2)
    local names = {}
    for _, item in ipairs(fm.file_chooser.item_table or {}) do
        names[#names + 1] = item.text
    end
    B.fact("s8_file_browser", names)
    for _, n in ipairs(names) do
        B.check(not n:find("remove-synced", 1, true), "no stale entry in the file browser: " .. n)
    end
    B.screenshot("s8-file-browser")

    -- A highlight without readlater_id keeps the file.
    local unsynced = copy_book(TOOLS, "remove-unsynced")
    ui = B.open(unsynced)
    owner_highlight(ui, "Write the help text first.")
    B.close()
    B.eq(Kodoc.remove_file(unsynced).kind, "unsynced", "a highlight without readlater_id is refused")
    B.check(exists(unsynced), "still there")
end)

-------------------------------------------------------------------------------
section("s9_paths", function()
    local stored = TOOLS
    local real = realpath(TOOLS)
    local ui = B.open(stored)
    B.fact("s9_paths", { stored = stored, real = real, document_file = ui.document.file,
        is_open_stored = Kodoc.is_open(ui, stored), is_open_real = Kodoc.is_open(ui, real),
        docs = B.docs, docs_real = realpath(B.docs) })
    B.check(Kodoc.is_open(ui, stored), "is_open with the stored path")
    B.check(Kodoc.is_open(ui, real), "is_open with the real path")
    B.check(Kodoc.read(ui, stored).open, "read sees the open book through the stored path")
    B.close()
end)

-- The same through a folder reached by a symbolic link, as a Kobo's
-- /mnt/onboard can be: what ui.document.file is, and whether remove_file
-- updates the history and collections, which KOReader keys by real path.
section("s9_symlink", function()
    local ReadHistory = require("readhistory")
    local ReadCollection = require("readcollection")
    local linked_dir = B.out .. "/linked-docs"
    os.execute("ln -sfn '" .. B.docs .. "' '" .. linked_dir .. "'")
    B.check(realpath(linked_dir) == realpath(B.docs), "the link points at the books")
    local real = copy_book(TOOLS, "via-link")
    local via = linked_dir .. "/via-link.epub"
    local ui = B.open(via)
    local fact = { stored = via, real = realpath(via), document_file = ui.document.file,
        is_open_stored = Kodoc.is_open(ui, via), is_open_real = Kodoc.is_open(ui, real) }
    local p = passage(ui, "Write the help text first.")
    Kodoc.add(ui, via, { pos0 = p.pos0, pos1 = p.pos1, text = p.text, readlater_id = "rl-via" })
    B.eq(Kodoc.remove_file(via, ui).kind, "open", "the open book is refused through the link")
    B.close()
    ReadCollection:addItem(real, ReadCollection.default_collection_name)
    ReadCollection:write()
    fact.history_has_real = ReadHistory:getIndexByFile(real) ~= nil
    fact.history_has_stored = ReadHistory:getIndexByFile(via) ~= nil
    local r = Kodoc.remove_file(via)
    local hist = ReadHistory.hist[ReadHistory:getIndexByFile(real) or 0]
    fact.removed = r
    fact.history_after = hist and { dim = hist.dim } or "removed"
    fact.in_collection_after = ReadCollection:isFileInCollections(real, true)
    fact.sdr_after = exists(real:gsub("%.epub$", ".sdr"))
    B.fact("s9_symlink", fact)
    B.check(fact.is_open_stored and fact.is_open_real, "is_open through either path")
    B.check(r.ok, "removed through the link")
    B.check(not exists(real) and not fact.sdr_after, "the file and its sidecar are gone")
    B.check(not fact.in_collection_after, "out of the collection")
    B.check(hist == nil or hist.dim, "the history entry, kept under the real path, is updated")
end)

-------------------------------------------------------------------------------
section("s10_save", function()
    local book = copy_book(CAFE, "save")
    local ui = B.open(book)
    local item = owner_highlight(ui, "The naïve question is often the right one.")
    B.check(Kodoc.link(ui, book, Kodoc.key(item), "rl-save").ok, "link open")
    local disk = B.sidecar_data(book)
    B.fact("s10_before_save", { annotations = disk.annotations and #disk.annotations or "none" })
    Kodoc.save(ui, book)
    disk = B.sidecar_data(book)
    B.check(disk.annotations and disk.annotations[1] and disk.annotations[1].readlater_id == "rl-save",
        "the sidecar on disk holds readlater_id right after save")
    B.eq(disk.readlater_linked, true, "and the linked mark")
    B.close()
end)

-------------------------------------------------------------------------------
section("s11_reset", function()
    -- TOOLS carries the mark (s2, s4). KOReader's Reset, through its own button.
    B.eq(Kodoc.read(nil, TOOLS).linked, true, "marked before the reset")
    local filemanagerutil = require("apps/filemanager/filemanagerutil")
    local done = false
    local button = filemanagerutil.genResetSettingsButton(TOOLS, function() done = true end)
    B.check(button.enabled, "Reset is offered")
    button.callback()
    B.sleep(0.2)
    local top = UIManager._window_stack[#UIManager._window_stack].widget
    B.check(top.ok_callback, "the Reset question")
    B.screenshot("s11-reset-question")
    UIManager:close(top)
    top.ok_callback()
    B.wait(function() return done end, 5, "the reset")
    local after = Kodoc.read(nil, TOOLS)
    B.fact("s11_after_reset", { read = after, sidecar = B.sidecar_file(TOOLS) or "none" })
    B.eq(after.known, false, "after Reset the sidecar is gone: not known")
    B.eq(after.linked, false, "no mark")
    local ui = B.open(TOOLS)
    local open = Kodoc.read(ui, TOOLS)
    B.eq(open.linked, false, "reopened after Reset: no mark")
    B.eq(#open.highlights, 0, "and no highlights")
    B.close()
    local closed = Kodoc.read(nil, TOOLS)
    B.fact("s11_after_reopen", closed)
    B.eq(closed.known, true, "known again")
    B.eq(closed.linked, false, "readable, no mark: the caller passes lost = true")
end)

B.fact("failed_sections", errors)
if #errors > 0 then
    B.fail("sections failed: " .. table.concat(errors, ", "))
end
