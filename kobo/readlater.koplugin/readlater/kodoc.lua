--[[
The only module that reads or changes KOReader's side of a book: its
highlights (annotations), reading position and "finished" status. It
works for the book that is open, live through `ui` (the ReaderUI), with
the events KOReader's own code sends so the screen, the bookmark list and
the statistics follow; and for a closed book through its sidecar
(metadata.epub.lua), the way KOReader treats a sidecar changed while the
book was closed. Callers pass `ui` and the file and need not know which.

A KOReader highlight is named by `key`: its creation time, start and end
(datetime, pos0, pos1), which is what KOReader's own match function uses
(readerannotation.lua:455 getMatchFunc) and which edits do not change.
The link to Obsidian is the field readlater_id on the annotation item itself:
KOReader edits items in place and writes the whole item back, so the
field is kept. So is readlater_context, the sentence around the passage
(context.lua, Kodoc.note_contexts).

Everything from KOReader comes through Kodoc.modules (DocSettings, Event,
UIManager, ReadHistory, ReadCollection, BookList, lfs, util, realpath,
and the plain functions date, time, dofile, remove). The default loads
the real ones the first time each is used, so plain LuaJIT can load this
module and tests replace the table with fakes.

Results are { ok = true, ... } or { ok = false, kind, error }. Kinds:
  not_open     the call needs the open book and this file is not it
  no_sidecar   a closed book that was never opened: nothing to change
  unreadable   the sidecar exists but does not load (it is left alone)
  old_format   the sidecar has highlights in the format before 2024
               (no "annotations"); it is left alone
  not_found    no highlight with that key
  exists       add: a highlight with this readlater_id is already there
  invalid      add: no positions or text
  write        the sidecar could not be written
  open         remove_file: the file is the open book
  unsynced     remove_file: a highlight has no id yet
  remove       remove_file: the file could not be deleted
]]

local Context = require("readlater.context")
local Position = require("readlater.position")
local Highlights = require("readlater.highlights")
local Epub = require("readlater.epub")

local Kodoc = {}

-- The document setting that marks a sidecar the plugin wrote a link into: a
-- highlight that is missing from it was deleted by the owner. KOReader keeps settings it does not know, and
-- its "Reset" of a book's settings drops it with the highlights, so a
-- sidecar without it is not the one the links were written into.
Kodoc.LINKED = "readlater_linked"

-- Most hits one search returns, and the search flags: KOReader's default
-- search type (readersearch.lua:49, 0x00FF: across inline tags inside a
-- block, spaces, apostrophes and hyphens folded, Unicode normalized).
-- KOReader versions before these flags ignore the argument and search
-- plainly, one text node at a time.
Kodoc.MAX_HITS = 500
Kodoc.SEARCH_FLAGS = 0x00FF
-- Words read on each side of a highlight to find the sentence around it.
Kodoc.SENTENCE_WORDS = 120

local REAL = {
    DocSettings = "docsettings",
    Event = "ui/event",
    UIManager = "ui/uimanager",
    ReadHistory = "readhistory",
    ReadCollection = "readcollection",
    BookList = "ui/widget/booklist", -- newer KOReader only
    lfs = "libs/libkoreader-lfs",
    util = "util",
}

local function default_modules()
    local plain = {
        date = os.date,
        time = os.time,
        dofile = dofile,
        remove = os.remove,
    }
    return setmetatable(plain, {
        __index = function(_, name)
            if name == "realpath" then
                local ok, ffiutil = pcall(require, "ffi/util")
                return ok and ffiutil.realpath or nil
            end
            local path = REAL[name]
            if not path then return nil end
            local ok, mod = pcall(require, path)
            if ok then return mod end
            return nil
        end,
    })
end

Kodoc.modules = default_modules()

local function M()
    return Kodoc.modules
end

local function fail(kind, msg)
    return { ok = false, kind = kind, error = msg }
end

function Kodoc.key(item)
    return tostring(item.datetime) .. "|" .. tostring(item.pos0) .. "|" .. tostring(item.pos1)
end

-- True when `file` is the book open in `ui`.
function Kodoc.is_open(ui, file)
    local doc = ui and ui.document
    if not doc or not file or not doc.file then
        return false
    end
    if doc.file == file then
        return true
    end
    local realpath = M().realpath
    if realpath then
        local a, b = realpath(doc.file), realpath(file)
        return a ~= nil and a == b
    end
    return false
end

-- What kobo-draw writes as the note of a highlight it made a drawing on. It
-- says nothing to Obsidian, where the drawing itself is.
local DRAWING_NOTE = "Drawing in Draw"

-- The highlights of an annotations list, as read() returns them.
local function highlight_list(annotations)
    local out = {}
    for _, item in ipairs(annotations or {}) do
        if Highlights.is_highlight(item) then
            out[#out + 1] = {
                key = Kodoc.key(item),
                readlater_id = item.readlater_id,
                context = item.readlater_context,
                text = item.text,
                note = not (item.kobodraw_drawing and item.note == DRAWING_NOTE) and item.note or nil,
                datetime = item.datetime,
                datetime_updated = item.datetime_updated,
                pos0 = item.pos0,
                pos1 = item.pos1,
            }
        end
    end
    return out
end

local function find_index(annotations, key)
    for i, item in ipairs(annotations or {}) do
        if Highlights.is_highlight(item) and Kodoc.key(item) == key then
            return i
        end
    end
end

-- Checks the sidecar of a closed book without changing anything:
-- { ok = true, exists = false } when there is none (or an empty one,
-- which KOReader ignores too), { ok = true, exists = true, path } when
-- it loads, a failure when it does not. KOReader's DocSettings:open
-- deletes a sidecar that does not load (docsettings.lua:280), so this
-- runs first.
local function check_sidecar(file)
    local mods = M()
    local path = mods.DocSettings:findSidecarFile(file)
    if not path then
        return { ok = true, exists = false }
    end
    local ok, data = pcall(mods.dofile, path)
    if not ok or type(data) ~= "table" then
        return fail("unreadable", "the sidecar " .. path .. " does not load: " .. tostring(data))
    end
    if next(data) == nil then
        return { ok = true, exists = false }
    end
    if data.annotations == nil and (data.highlight ~= nil or data.bookmarks ~= nil) then
        return fail("old_format", "the sidecar " .. path .. " has highlights in the old format")
    end
    return { ok = true, exists = true, path = path }
end

-- Opens the sidecar of a closed book the way KOReader does
-- (DocSettings:open, which picks the newest of its locations).
local function open_sidecar(file)
    local check = check_sidecar(file)
    if not check.ok then
        return check
    end
    if not check.exists then
        return fail("no_sidecar", "the book has never been opened")
    end
    local ds = M().DocSettings:open(file)
    return { ok = true, ds = ds, path = ds.source_candidate or check.path }
end

local function mtime(path)
    local lfs = M().lfs
    return lfs and path and lfs.attributes(path, "modification") or nil
end

-- When the sidecar of a closed book was last written, nil when it has none.
function Kodoc.sidecar_time(file)
    return mtime(M().DocSettings:findSidecarFile(file))
end

-- The files of the books KOReader knows of (its history, the last read
-- first), those that are still there. KOReader keeps real paths there.
function Kodoc.history()
    local mods = M()
    local out = {}
    for _, item in ipairs(mods.ReadHistory and mods.ReadHistory.hist or {}) do
        if type(item.file) == "string" and mods.lfs.attributes(item.file, "mode") == "file" then
            out[#out + 1] = item.file
        end
    end
    return out
end

-- `path` without links, or as it is when KOReader cannot tell.
function Kodoc.real_path(path)
    local realpath = M().realpath
    return realpath and realpath(path) or path
end

-- The title and author of a book from its properties; KOReader puts
-- several authors on lines of their own.
local function title_author(props)
    if type(props) ~= "table" then
        return nil, nil
    end
    local function text(v)
        return type(v) == "string" and v:find("%S") and v or nil
    end
    local authors = text(props.authors)
    return text(props.title), authors and authors:gsub("%s*\n%s*", ", ") or nil
end

-- Changes the annotations of a closed book with change(annotations),
-- which returns nil to write or a failure to give up, and writes the
-- sidecar back (DocSettings:flush, docsettings.lua:317), with the linked
-- mark when `mark` is true. The file's modification time is put back,
-- because read() uses it as the time the book was last read.
local function change_closed(file, change, mark)
    local opened = open_sidecar(file)
    if not opened.ok then
        return opened
    end
    local ds = opened.ds
    local annotations = ds:readSetting("annotations") or {}
    local problem = change(annotations)
    if problem then
        return problem
    end
    local before = mtime(opened.path)
    ds:saveSetting("annotations", annotations)
    if mark then
        ds:saveSetting(Kodoc.LINKED, true)
    end
    local dir = ds:flush()
    if not dir then
        return fail("write", "the sidecar of " .. file .. " could not be written")
    end
    local lfs = M().lfs
    if before and lfs and lfs.touch then
        local written = dir .. "/" .. M().DocSettings.getSidecarFilename(file)
        pcall(lfs.touch, written, before, before)
    end
    -- The file browser caches what it shows of a book (highlight counts
    -- among it); forget it, as the file manager does after a change.
    local BookList = M().BookList
    if BookList and BookList.resetBookInfoCache then
        BookList.resetBookInfoCache(file)
    end
    return { ok = true }
end

--[[
Kodoc.read(ui, file) -> { ok = true, open, known, linked, highlights, page,
pages, finished, last_read, title, author } or a failure (unreadable,
old_format).
  open        the book is the one open in ui
  known       false when the book has no sidecar yet (never opened: no
              highlights, and NOT "the owner deleted them")
  linked      the sidecar carries the linked mark (Kodoc.LINKED): link or
              add wrote into it; false when not known
  highlights  { { key, readlater_id, context, text, note, datetime,
              datetime_updated, pos0, pos1 }, ... } in KOReader's order;
              only highlights, not plain bookmarks
  page, pages the current page and page count (nil when not known)
  finished    the book is marked finished (summary.status "complete")
  last_read   seconds (os.time) when the position last changed as far as
              KOReader records it: now for the open book, the sidecar's
              modification time for a closed one, nil when unknown
  title, author  as the book says them (nil when it does not)
Open book: ui.annotation.annotations (readerannotation.lua:10),
document:getCurrentPage / getPageCount (credocument.lua:1050, 381),
doc_settings "summary". Closed: the sidecar's annotations, doc_pages
(readerui.lua:518) and percent_finished, which is page / pages
(readerfooter.lua:2624, saved by readerrolling.lua:344).
]]
function Kodoc.read(ui, file)
    local mods = M()
    if Kodoc.is_open(ui, file) then
        local doc = ui.document
        local summary = ui.doc_settings and ui.doc_settings:readSetting("summary") or {}
        local title, author = title_author(ui.doc_props)
        return {
            title = title,
            author = author,
            ok = true,
            open = true,
            known = true,
            linked = ui.doc_settings ~= nil and ui.doc_settings:readSetting(Kodoc.LINKED) == true,
            highlights = highlight_list(ui.annotation and ui.annotation.annotations),
            page = doc:getCurrentPage(),
            pages = doc:getPageCount(),
            finished = summary.status == "complete",
            last_read = mods.time(),
        }
    end
    local check = check_sidecar(file)
    if not check.ok then
        return check
    end
    if not check.exists then
        return { ok = true, open = false, known = false, linked = false, highlights = {}, finished = false }
    end
    local ds = mods.DocSettings:open(file)
    local data = ds.data or {}
    local pages = tonumber(data.doc_pages)
    local percent = tonumber(data.percent_finished)
    local page
    if pages and pages >= 1 and percent then
        page = math.max(1, math.min(pages, math.floor(percent * pages + 0.5)))
    end
    local summary = type(data.summary) == "table" and data.summary or {}
    local title, author = title_author(data.doc_props)
    return {
        title = title,
        author = author,
        ok = true,
        open = false,
        known = true,
        linked = data[Kodoc.LINKED] == true,
        highlights = highlight_list(data.annotations),
        page = page,
        pages = pages,
        finished = summary.status == "complete",
        last_read = mtime(ds.source_candidate or check.path),
    }
end

--[[
Kodoc.link(ui, file, key, readlater_id) -> { ok = true } or a failure
(not_found, no_sidecar, unreadable, old_format, write). Writes readlater_id on
that highlight, and the linked mark. Open book: in memory, saved with the
book's settings (Kodoc.save writes them now). No event: nothing visible
changes.
]]
function Kodoc.link(ui, file, key, readlater_id)
    if Kodoc.is_open(ui, file) then
        local annotations = ui.annotation.annotations
        local i = find_index(annotations, key)
        if not i then
            return fail("not_found", "no highlight " .. tostring(key))
        end
        annotations[i].readlater_id = readlater_id
        ui.doc_settings:saveSetting(Kodoc.LINKED, true)
        return { ok = true }
    end
    return change_closed(file, function(annotations)
        local i = find_index(annotations, key)
        if not i then
            return fail("not_found", "no highlight " .. tostring(key))
        end
        annotations[i].readlater_id = readlater_id
    end, true)
end

-- The text of up to SENTENCE_WORDS words before `from` and after `to`. A
-- word's end leaves out the marks after it, so a few characters more are
-- taken at the end of the book.
local function around(doc, from, to)
    local first, last = from, to
    for _ = 1, Kodoc.SENTENCE_WORDS do
        local more = doc:getPrevVisibleWordStart(first)
        if not more or more == first then break end
        first = more
    end
    for _ = 1, Kodoc.SENTENCE_WORDS do
        local more = doc:getNextVisibleWordEnd(last)
        if not more or more == last then break end
        last = more
    end
    for _ = 1, 3 do
        last = doc:getNextVisibleChar(last) or last
    end
    -- Read with the passage and cut out of it: text that starts where a
    -- paragraph ends comes without the line break that ends the sentence.
    local passage = doc:getTextFromXPointers(from, to) or ""
    local head = doc:getTextFromXPointers(first, to) or ""
    local whole = doc:getTextFromXPointers(first, last) or ""
    return head:sub(1, #head - #passage), whole:sub(#head + 1)
end

--[[
Kodoc.note_contexts(ui): gives every highlight of the open book that has no
readlater_context yet the sentence it is in ("" when it is one itself). Only the
open book can be asked for its text, so this is done as soon as a
highlight is made, and the sentence stays with it. Nothing for a PDF,
whose positions are not places in a text.
]]
function Kodoc.note_contexts(ui)
    local doc = ui and ui.document
    if not doc or not ui.rolling or not ui.annotation then
        return
    end
    for _, item in ipairs(ui.annotation.annotations) do
        if item.readlater_context == nil and Highlights.is_highlight(item)
                and type(item.pos0) == "string" and type(item.pos1) == "string" then
            local before, after = around(doc, item.pos0, item.pos1)
            item.readlater_context = Context.sentence(before, item.text, after)
        end
    end
end

local function note_value(note)
    if note == nil or note == "" then
        return nil
    end
    return note
end

--[[
Kodoc.set_note(ui, file, key, note) -> { ok = true, changed } or a
failure (not_found, no_sidecar, unreadable, old_format, write). An empty
note removes it, as in KOReader. Nothing happens (changed = false) when
the highlight already has this note.
Open book: as the Save button of KOReader's note editor
(readerbookmark.lua:1410-1432): set the note, writePdfAnnotation (does
nothing for EPUB), AnnotationsModified with the highlight/note counts
when the item turns from highlight into note or back, otherwise
ReaderAnnotation:onAnnotationsModified for datetime_updated
(readerannotation.lua:529); then a repaint for the note mark
(readerhighlight.lua:2448). Closed book: note and datetime_updated in
the sidecar.
]]
function Kodoc.set_note(ui, file, key, note)
    local mods = M()
    local value = note_value(note)
    if Kodoc.is_open(ui, file) then
        local i = find_index(ui.annotation.annotations, key)
        if not i then
            return fail("not_found", "no highlight " .. tostring(key))
        end
        local annotation = ui.annotation.annotations[i]
        if annotation.note == value then
            return { ok = true, changed = false }
        end
        local was_note = annotation.note ~= nil
        annotation.note = value
        if ui.highlight and ui.highlight.writePdfAnnotation then
            ui.highlight:writePdfAnnotation("content", annotation, value or "")
        end
        local is_note = value ~= nil
        if was_note ~= is_note then
            local d = is_note and 1 or -1
            ui:handleEvent(mods.Event:new("AnnotationsModified",
                { annotation, nb_highlights_added = -d, nb_notes_added = d }))
        else
            ui.annotation:onAnnotationsModified({ annotation })
        end
        mods.UIManager:setDirty(ui.dialog or ui, "ui")
        return { ok = true, changed = true }
    end
    local changed = false
    local result = change_closed(file, function(annotations)
        local i = find_index(annotations, key)
        if not i then
            return fail("not_found", "no highlight " .. tostring(key))
        end
        local item = annotations[i]
        if item.note == value then
            return { ok = true, changed = false }
        end
        item.note = value
        item.datetime_updated = mods.date("%Y-%m-%d %H:%M:%S")
        changed = true
    end)
    if result.ok then
        result.changed = changed
    end
    return result
end

--[[
Kodoc.add(ui, file, { pos0, pos1, text, note, readlater_id, context }) -> { ok = true,
key } or a failure (not_open, invalid, exists). A new highlight in the
open book, drawn like one the owner made, with KOReader's default style
(ui.view.highlight.saved_drawer and saved_color). As
ReaderHighlight:saveHighlight (readerhighlight.lua:2319-2364): page =
pos0, chapter, epubcfi when this KOReader has it, ui.annotation:addItem
(fills datetime and pageno, keeps the order; readerannotation.lua:520),
AnnotationsModified with index_modified, the footer, then a repaint.
`exists` (with the key) when a highlight already carries this readlater_id, so
a highlight is never placed twice. Sets the linked mark.
]]
function Kodoc.add(ui, file, h)
    local mods = M()
    if not Kodoc.is_open(ui, file) or not ui.rolling then
        return fail("not_open", "the book is not open")
    end
    if type(h.pos0) ~= "string" or type(h.pos1) ~= "string" or type(h.text) ~= "string" or h.text == "" then
        return fail("invalid", "a highlight needs pos0, pos1 and text")
    end
    local annotations = ui.annotation.annotations
    if h.readlater_id ~= nil then
        for _, item in ipairs(annotations) do
            if item.readlater_id == h.readlater_id and Highlights.is_highlight(item) then
                local r = fail("exists", "the highlight is already in the book")
                r.key = Kodoc.key(item)
                return r
            end
        end
    end
    local doc = ui.document
    local text = h.text
    if mods.util and mods.util.cleanupSelectedText then
        text = mods.util.cleanupSelectedText(text)
    end
    local chapter
    if ui.highlight and ui.highlight.getHighlightChapter then
        chapter = ui.highlight:getHighlightChapter(h.pos0)
    elseif ui.toc and ui.toc.getTocTitleByPage then
        chapter = ui.toc:getTocTitleByPage(h.pos0)
    end
    local view_hl = ui.view and ui.view.highlight or {}
    local note = note_value(h.note)
    local item = {
        page = h.pos0,
        pos0 = h.pos0,
        pos1 = h.pos1,
        text = text,
        drawer = view_hl.saved_drawer or "lighten",
        color = view_hl.saved_color,
        note = note,
        chapter = chapter,
        readlater_id = h.readlater_id,
        readlater_context = h.context,
    }
    if doc.getEPubCFIRangeFromXPointers then
        item.epubcfi = doc:getEPubCFIRangeFromXPointers(item.pos0, item.pos1)
    end
    local index = ui.annotation:addItem(item)
    ui.doc_settings:saveSetting(Kodoc.LINKED, true)
    if ui.view and ui.view.footer and ui.view.footer.maybeUpdateFooter then
        ui.view.footer:maybeUpdateFooter()
    end
    local event = { item, index_modified = index }
    if note then
        event.nb_notes_added = 1
    else
        event.nb_highlights_added = 1
    end
    ui:handleEvent(mods.Event:new("AnnotationsModified", event))
    mods.UIManager:setDirty(ui.dialog or ui, "ui")
    return { ok = true, key = Kodoc.key(item) }
end

--[[
Kodoc.book(ui) -> the adapter Placement.find needs, for the open book, or
nil when no EPUB is open.
  find(pattern, words)  document:findAllText (credocument.lua:1463,
                 base/cre.cpp findAllText): case sensitive, not a regex, at
                 most Kodoc.MAX_HITS hits, Kodoc.SEARCH_FLAGS, with so many
                 words of context, which also makes crengine say when a hit
                 begins or ends inside a word (matched_word_prefix and
                 matched_word_suffix, given as prefix and suffix); the
                 selection the search leaves behind is cleared. Hits
                 before the article (Epub.ARTICLE), in the title block,
                 are left out
  text(a, b)     document:getTextFromXPointers (credocument.lua:993)
  before(a, b)   document:compareXPointers(a, b) == 1, that is b is after
                 a (credocument.lua:750)
]]
function Kodoc.book(ui)
    local doc = ui and ui.document
    if not doc or not ui.rolling then
        return nil
    end
    local article = Epub.ARTICLE
    local has_article = doc.isXPointerInDocument ~= nil and doc:isXPointerInDocument(article) == true
    return {
        find = function(pattern, words)
            local hits = doc:findAllText(pattern, false, words, Kodoc.MAX_HITS, false, Kodoc.SEARCH_FLAGS)
            if doc.clearSelection then
                doc:clearSelection()
            end
            local out = {}
            for _, h in ipairs(hits or {}) do
                if not has_article or doc:compareXPointers(article, h.start) == 1 then
                    out[#out + 1] = { start = h.start, finish = h["end"],
                        prefix = h.matched_word_prefix ~= nil or nil,
                        suffix = h.matched_word_suffix ~= nil or nil,
                        before = (h.prev_text or "") .. (h.matched_word_prefix or ""),
                        after = (h.matched_word_suffix or "") .. (h.next_text or "") }
                end
            end
            return out
        end,
        text = function(a, b)
            return doc:getTextFromXPointers(a, b) or ""
        end,
        before = function(a, b)
            return doc:compareXPointers(a, b) == 1
        end,
    }
end

--[[
Kodoc.jump(ui, fraction) -> { ok = true, page, moved } or a failure
(not_open). Puts the current place on the location stack (ReaderLink
addCurrentLocationToStack, readerlink.lua:792, so Back returns to it),
then goes to the page that holds the fraction with the GotoPage event
(readerrolling.lua:763), which lands on that exact page. moved is false,
and nothing happens, when the book already shows that page.
]]
function Kodoc.jump(ui, fraction)
    local mods = M()
    local doc = ui and ui.document
    if not doc then
        return fail("not_open", "no book is open")
    end
    local page = Position.page(fraction, doc:getPageCount())
    if doc:getCurrentPage() == page then
        return { ok = true, page = page, moved = false }
    end
    if ui.link and ui.link.addCurrentLocationToStack then
        ui.link:addCurrentLocationToStack()
    end
    ui:handleEvent(mods.Event:new("GotoPage", page))
    return { ok = true, page = page, moved = true }
end

-- Writes the open book's settings now, highlights included
-- (ReaderUI:saveSettings, readerui.lua:850). Nothing for a closed book:
-- its changes are written at once.
function Kodoc.save(ui, file)
    if Kodoc.is_open(ui, file) and ui.saveSettings then
        ui:saveSettings()
    end
    return { ok = true }
end

--[[
Kodoc.remove_file(file, ui) -> { ok = true } or a failure (open,
unreadable, old_format, unsynced, remove). Deletes the EPUB and its
sidecar as KOReader's file manager does (filemanager.lua:1121 and
1169-1178): the real path first, then os.remove, BookList.resetBookInfoCache
(when this KOReader has it), DocSettings.updateLocation which deletes the
sidecar folder, ReadHistory:fileDeleted, ReadCollection:removeItem. The
history and collections are kept by real path, and a deleted file has
none, so a path through a symbolic link must be resolved before the file
goes (seen on the bench: else both keep the entry). ui is optional;
given, the open book is never removed. A last guard: a sidecar that does
not load, or a highlight without an id, keeps the file.
]]
function Kodoc.remove_file(file, ui)
    local mods = M()
    if ui and Kodoc.is_open(ui, file) then
        return fail("open", "the book is open")
    end
    local state = Kodoc.read(nil, file)
    if not state.ok then
        return state
    end
    for _, h in ipairs(state.highlights) do
        if h.readlater_id == nil then
            return fail("unsynced", "a highlight in it was not sent yet")
        end
    end
    local path = mods.realpath and mods.realpath(file) or file
    local ok, err = mods.remove(path)
    if not ok then
        return fail("remove", "could not delete " .. file .. ": " .. tostring(err))
    end
    if mods.BookList and mods.BookList.resetBookInfoCache then
        mods.BookList.resetBookInfoCache(path)
    end
    mods.DocSettings.updateLocation(path)
    if mods.ReadHistory then
        mods.ReadHistory:fileDeleted(path)
    end
    if mods.ReadCollection then
        mods.ReadCollection:removeItem(path)
    end
    return { ok = true }
end

return Kodoc
