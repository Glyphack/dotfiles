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

Results are { ok = true, ... } or { ok = false, kind, error }. Kinds:
  not_open     the call needs the open book and this file is not it
  no_sidecar   a closed book that was never opened: nothing to change
  unreadable   the sidecar exists but does not load (it is left alone)
  old_format   the sidecar has highlights in the format before 2024
               (no "annotations"); it is left alone
  not_found    no highlight with that key
  exists       add: a highlight with this readlater_id is already there
  write        the sidecar could not be written
  open         remove_file: the file is the open book
  unsynced     remove_file: a highlight has no id yet
  remove       remove_file: the file could not be deleted
]]

local BookList = require("ui/widget/booklist")
local DocSettings = require("docsettings")
local Event = require("ui/event")
local ReadCollection = require("readcollection")
local ReadHistory = require("readhistory")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local realpath = require("ffi/util").realpath
local util = require("util")

local Context = require("readlater.context")
local Position = require("readlater.position")
local Highlights = require("readlater.highlights")
local Epub = require("readlater.epub")

local Kodoc = {}

-- The document setting that marks a sidecar the plugin wrote a link into: a
-- highlight that is missing from it was deleted by the owner. KOReader's "Reset"
-- of a book's settings drops it with the highlights, so a sidecar without it is
-- not the one the links were written into.
Kodoc.LINKED = "readlater_linked"

-- Most hits one search returns, and the search flags: KOReader's default
-- search type (0x00FF: across inline tags inside a block, spaces, apostrophes
-- and hyphens folded, Unicode normalized).
Kodoc.MAX_HITS = 500
Kodoc.SEARCH_FLAGS = 0x00FF
-- Words read on each side of a highlight to find the sentence around it.
Kodoc.SENTENCE_WORDS = 120

local function fail(kind, msg)
    return { ok = false, kind = kind, error = msg }
end

function Kodoc.key(item)
    return tostring(item.datetime) .. "|" .. tostring(item.pos0) .. "|" .. tostring(item.pos1)
end

-- True when `file` is the book open in `ui`, also through a link.
function Kodoc.is_open(ui, file)
    local open = ui and ui.document and ui.document.file
    return open ~= nil and (open == file or realpath(open) ~= nil and realpath(open) == realpath(file))
end

-- What kobo-draw writes as the note of a highlight it made a drawing on. It
-- says nothing to Obsidian, where the drawing itself is.
local DRAWING_NOTE = "Drawing in Draw"

-- The highlights of an annotations list, as read() returns them.
local function highlight_list(annotations)
    local out = {}
    for _, item in ipairs(annotations) do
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

-- The sidecar of a closed book as KOReader opens it (DocSettings:open, which
-- picks the newest of its locations), nil when there is none, or nil and a
-- failure. KOReader deletes one that does not load, so that is looked at first.
local function open_sidecar(file)
    local path = DocSettings:findSidecarFile(file)
    if not path then
        return nil
    end
    local ok, data = pcall(dofile, path)
    if not ok or type(data) ~= "table" then
        return nil, fail("unreadable", "the sidecar " .. path .. " does not load: " .. tostring(data))
    elseif next(data) == nil then
        return nil
    elseif data.annotations == nil and (data.highlight ~= nil or data.bookmarks ~= nil) then
        return nil, fail("old_format", "the sidecar " .. path .. " has highlights in the old format")
    end
    local ds = DocSettings:open(file)
    return ds, nil, ds.source_candidate or path
end

-- When the sidecar of a closed book was last written, nil when it has none.
function Kodoc.sidecar_time(file)
    local path = DocSettings:findSidecarFile(file)
    return path and lfs.attributes(path, "modification")
end

-- The files of the books KOReader knows of (its history, the last read
-- first), those that are still there. KOReader keeps real paths there.
function Kodoc.history()
    local out = {}
    for _, item in ipairs(ReadHistory.hist) do
        if lfs.attributes(item.file, "mode") == "file" then
            out[#out + 1] = item.file
        end
    end
    return out
end

-- `path` without links, or as it is when it is not there.
function Kodoc.real_path(path)
    return realpath(path) or path
end

-- The title and author of a book from its properties; KOReader puts
-- several authors on lines of their own.
local function title_author(props)
    local function text(v)
        return v and v:find("%S") and v:gsub("%s*\n%s*", ", ") or nil
    end
    return text(props and props.title), text(props and props.authors)
end

-- Changes the highlight `key` with change(item), which returns false when
-- there was nothing to change. For a closed book the sidecar is written back,
-- with the linked mark when `mark` is true, and keeps its time, because read()
-- takes that for the time the book was last read. Returns what Kodoc.link and
-- set_note return, and the item of the open book.
local function change_item(ui, file, key, mark, change)
    local open = Kodoc.is_open(ui, file)
    local ds, problem, path
    if open then
        ds = ui.doc_settings
    else
        ds, problem, path = open_sidecar(file)
        if not ds then
            return problem or fail("no_sidecar", "the book has never been opened")
        end
    end
    local annotations = open and ui.annotation.annotations or ds:readSetting("annotations") or {}
    local item
    for _, a in ipairs(annotations) do
        if Highlights.is_highlight(a) and Kodoc.key(a) == key then
            item = item or a
        end
    end
    if not item then
        return fail("not_found", "no highlight " .. key)
    end
    if change(item) == false then
        return { ok = true }
    end
    if mark then
        ds:saveSetting(Kodoc.LINKED, true)
    end
    if not open then
        local before = lfs.attributes(path, "modification")
        ds:saveSetting("annotations", annotations)
        local dir = ds:flush()
        if not dir then
            return fail("write", "the sidecar of " .. file .. " could not be written")
        end
        lfs.touch(dir .. "/" .. DocSettings.getSidecarFilename(file), before, before)
        -- The file browser keeps what it shows of a book.
        BookList.resetBookInfoCache(file)
    end
    return { ok = true }, open and item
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
]]
function Kodoc.read(ui, file)
    if Kodoc.is_open(ui, file) then
        local title, author = title_author(ui.doc_props)
        return {
            ok = true,
            open = true,
            known = true,
            title = title,
            author = author,
            linked = ui.doc_settings:readSetting(Kodoc.LINKED) == true,
            highlights = highlight_list(ui.annotation.annotations),
            page = ui.document:getCurrentPage(),
            pages = ui.document:getPageCount(),
            finished = (ui.doc_settings:readSetting("summary") or {}).status == "complete",
            last_read = os.time(),
        }
    end
    local ds, problem, path = open_sidecar(file)
    if not ds then
        return problem or { ok = true, open = false, known = false, linked = false, highlights = {}, finished = false }
    end
    local data = ds.data
    local pages, percent = data.doc_pages, data.percent_finished
    local title, author = title_author(data.doc_props)
    return {
        ok = true,
        open = false,
        known = true,
        title = title,
        author = author,
        linked = data[Kodoc.LINKED] == true,
        highlights = highlight_list(data.annotations or {}),
        page = pages and percent and math.max(1, math.min(pages, math.floor(percent * pages + 0.5))),
        pages = pages,
        finished = (data.summary or {}).status == "complete",
        last_read = lfs.attributes(path, "modification"),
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
    return (change_item(ui, file, key, true, function(item) item.readlater_id = readlater_id end))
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
    local doc = ui.document
    if not doc or not ui.rolling then
        return
    end
    for _, item in ipairs(ui.annotation.annotations) do
        if item.readlater_context == nil and Highlights.is_highlight(item) then
            local before, after = around(doc, item.pos0, item.pos1)
            item.readlater_context = Context.sentence(before, item.text, after)
        end
    end
end

--[[
Kodoc.set_note(ui, file, key, note) -> { ok = true } or a
failure (not_found, no_sidecar, unreadable, old_format, write). An empty
note removes it, as in KOReader.
Open book: as the Save button of KOReader's note editor (readerbookmark.lua),
with the counts when the item turns from highlight into note or back, and a
repaint for the note mark. Closed book: note and datetime_updated in the
sidecar.
]]
function Kodoc.set_note(ui, file, key, note)
    note = note ~= "" and note or nil
    local was_note
    local result, item = change_item(ui, file, key, false, function(item)
        if item.note == note then
            return false
        end
        was_note = item.note ~= nil
        item.note = note
        item.datetime_updated = os.date("%Y-%m-%d %H:%M:%S")
    end)
    if item then
        if was_note ~= (note ~= nil) then
            local d = note and 1 or -1
            ui:handleEvent(Event:new("AnnotationsModified", { item, nb_highlights_added = -d, nb_notes_added = d }))
        else
            ui.annotation:onAnnotationsModified({ item })
        end
        UIManager:setDirty(ui.dialog, "ui")
    end
    return result
end

--[[
Kodoc.add(ui, file, { pos0, pos1, text, note, readlater_id, context }) -> { ok = true }
or a failure (not_open, exists). A new highlight in the
open book, drawn like one the owner made, with KOReader's default style
(ui.view.highlight.saved_drawer and saved_color), as
ReaderHighlight:saveHighlight does it. `exists` when a highlight already
carries this readlater_id, so a highlight is never placed twice. Sets the
linked mark.
]]
function Kodoc.add(ui, file, h)
    if not Kodoc.is_open(ui, file) then
        return fail("not_open", "the book is not open")
    end
    for _, item in ipairs(ui.annotation.annotations) do
        if item.readlater_id == h.readlater_id and Highlights.is_highlight(item) then
            return fail("exists", "the highlight is already in the book")
        end
    end
    local note = h.note ~= "" and h.note or nil
    local item = {
        page = h.pos0,
        pos0 = h.pos0,
        pos1 = h.pos1,
        text = util.cleanupSelectedText(h.text),
        drawer = ui.view.highlight.saved_drawer,
        color = ui.view.highlight.saved_color,
        note = note,
        -- Newer KOReader versions have the first and the EPUB CFI.
        chapter = ui.highlight.getHighlightChapter and ui.highlight:getHighlightChapter(h.pos0)
            or ui.toc:getTocTitleByPage(h.pos0),
        epubcfi = ui.document.getEPubCFIRangeFromXPointers and ui.document:getEPubCFIRangeFromXPointers(h.pos0, h.pos1),
        readlater_id = h.readlater_id,
        readlater_context = h.context,
    }
    local index = ui.annotation:addItem(item)
    ui.doc_settings:saveSetting(Kodoc.LINKED, true)
    ui.view.footer:maybeUpdateFooter()
    ui:handleEvent(Event:new("AnnotationsModified",
        { item, index_modified = index, [note and "nb_notes_added" or "nb_highlights_added"] = 1 }))
    UIManager:setDirty(ui.dialog, "ui")
    return { ok = true }
end

--[[
Kodoc.book(ui) -> the adapter Placement.find needs, for the open book, or
nil when no EPUB is open.
  find(pattern, words)  as placement.lua says; crengine tells when a hit
                 begins or ends inside a word. Hits before the article, in
                 the title block, are left out
  text(a, b)     the text between two places
  before(a, b)   true when b is after a
]]
function Kodoc.book(ui)
    local doc = ui and ui.document
    if not doc or not ui.rolling then
        return nil
    end
    return {
        find = function(pattern, words)
            local hits = doc:findAllText(pattern, false, words, Kodoc.MAX_HITS, false, Kodoc.SEARCH_FLAGS)
            doc:clearSelection()
            local out = {}
            for _, h in ipairs(hits or {}) do
                if doc:compareXPointers(Epub.ARTICLE, h.start) == 1 then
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

-- Goes to the page of the open book that holds the fraction, with the current
-- place on the location stack, so Back returns to it. Returns { ok = true,
-- moved }, moved being false when the book already shows that page.
function Kodoc.jump(ui, fraction)
    local page = Position.page(fraction, ui.document:getPageCount())
    if ui.document:getCurrentPage() == page then
        return { ok = true, moved = false }
    end
    ui.link:addCurrentLocationToStack()
    ui:handleEvent(Event:new("GotoPage", page))
    return { ok = true, moved = true }
end

-- Writes the open book's settings now, highlights included. Nothing for a
-- closed book: its changes are written at once.
function Kodoc.save(ui, file)
    if Kodoc.is_open(ui, file) then
        ui:saveSettings()
    end
end

--[[
Kodoc.remove_file(file, ui) -> { ok = true } or a failure (open,
unreadable, old_format, unsynced, remove). Deletes the EPUB and its
sidecar as KOReader's file manager does. The history and collections are kept
by real path, and a deleted file has none, so that is asked first. A last
guard: the open book, one whose sidecar does not load, and one with a highlight
without an id are kept.
]]
function Kodoc.remove_file(file, ui)
    if Kodoc.is_open(ui, file) then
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
    local path = Kodoc.real_path(file)
    local ok, err = os.remove(path)
    if not ok then
        return fail("remove", "could not delete " .. file .. ": " .. tostring(err))
    end
    BookList.resetBookInfoCache(path)
    DocSettings.updateLocation(path)
    ReadHistory:fileDeleted(path)
    ReadCollection:removeItem(path)
    return { ok = true }
end

return Kodoc
