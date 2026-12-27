-- KOReader writes annotations back whole, so the fields readlater_id and
-- readlater_context on them are kept.

local BookList = require("ui/widget/booklist")
local DocSettings = require("docsettings")
local Event = require("ui/event")
local ReadCollection = require("readcollection")
local ReadHistory = require("readhistory")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local realpath = require("ffi/util").realpath
local util = require("util")

local Epub = require("cobble.epub")
local Highlights = require("cobble.highlights")

local Kodoc = {}

-- KOReader's Reset of a book drops this with the highlights.
local LINKED = "readlater_linked"
local MAX_HITS = 500
-- KOReader's default: also across bold and links, any kind of space or quote.
local SEARCH_FLAGS = 0x00FF
local SENTENCE_WORDS = 120
-- kobo-draw's own note. The drawing itself is in Obsidian.
local DRAWING_NOTE = "Drawing in Draw"

local function key_of(item)
    return tostring(item.datetime) .. "|" .. tostring(item.pos0) .. "|" .. tostring(item.pos1)
end

function Kodoc.is_open(ui, file)
    local open = ui and ui.document and ui.document.file
    return open ~= nil and (open == file or realpath(open) ~= nil and realpath(open) == realpath(file))
end

-- KOReader deletes a sidecar that does not load.
local function open_sidecar(file)
    local path = DocSettings:findSidecarFile(file)
    if path then
        assert(type(dofile(path)) == "table", "the sidecar is empty")
        return DocSettings:open(file), path
    end
end

function Kodoc.sidecar_time(file)
    local path = DocSettings:findSidecarFile(file)
    return path and lfs.attributes(path, "modification")
end

function Kodoc.read(ui, file)
    local open = Kodoc.is_open(ui, file)
    local ds, path
    if open then
        ds = ui.doc_settings
    else
        ds, path = open_sidecar(file)
        if not ds then
            return { open = false, highlights = {}, linked = false }
        end
    end
    local highlights = {}
    for _, item in ipairs(open and ui.annotation.annotations or ds:readSetting("annotations") or {}) do
        if Highlights.is_highlight(item) then
            highlights[#highlights + 1] = {
                key = key_of(item), readlater_id = item.readlater_id, context = item.readlater_context,
                text = item.text, datetime = item.datetime,
                note = not (item.kobodraw_drawing and item.note == DRAWING_NOTE) and item.note or nil,
            }
        end
    end
    local pages = open and ui.document:getPageCount() or ds:readSetting("doc_pages")
    local percent = ds:readSetting("percent_finished")
    local page = open and ui:getCurrentPage()
        or pages and percent and math.max(1, math.min(pages, math.floor(percent * pages + 0.5)))
    local finished = (ds:readSetting("summary") or {}).status == "complete"
    local props = open and ui.doc_props or ds:readSetting("doc_props") or {}
    return {
        open = open, highlights = highlights, linked = ds:readSetting(LINKED) == true,
        progress = finished and 1 or page and (page - 1) / pages, pages = pages, finished = finished,
        last_read = open and os.time() or lfs.attributes(path, "modification"),
        title = props.title,
        author = props.authors and props.authors:gsub("%s*\n%s*", ", "),
    }
end

-- The sidecar keeps its time, which Kodoc.read takes for when the book was last read.
local function change_item(ui, file, key, change)
    local function change_in(annotations, ds)
        for _, item in ipairs(annotations) do
            if key_of(item) == key and Highlights.is_highlight(item) then
                change(item, ds)
                return item
            end
        end
        error("the highlight is not there any more")
    end
    if Kodoc.is_open(ui, file) then
        return change_in(ui.annotation.annotations, ui.doc_settings)
    end
    local ds, path = open_sidecar(file)
    change_in(ds:readSetting("annotations"), ds)
    local before = lfs.attributes(path, "modification")
    local folder = assert(ds:flush(), "the highlights could not be written")
    lfs.touch(folder .. "/" .. DocSettings.getSidecarFilename(file), before, before)
    BookList.resetBookInfoCache(file)
end

function Kodoc.link(ui, file, keys, readlater_id)
    for _, key in ipairs(keys) do
        change_item(ui, file, key, function(item, ds)
            item.readlater_id = readlater_id
            ds:saveSetting(LINKED, true)
        end)
    end
end

-- As the Save button of KOReader's note editor does (readerbookmark.lua).
function Kodoc.set_note(ui, file, keys, note)
    note = note ~= "" and note or nil
    for _, key in ipairs(keys) do
        local had_note
        local item = change_item(ui, file, key, function(item)
            had_note = item.note ~= nil
            item.note = note
            item.datetime_updated = os.date("%Y-%m-%d %H:%M:%S")
        end)
        if item then
            if had_note ~= (note ~= nil) then
                local n = note and 1 or -1
                ui:handleEvent(Event:new("AnnotationsModified", { item, nb_highlights_added = -n, nb_notes_added = n }))
            else
                ui.annotation:onAnnotationsModified({ item })
            end
            UIManager:setDirty(ui.dialog, "ui")
        end
    end
end

-- As ReaderHighlight:saveHighlight does.
function Kodoc.add(ui, id, entry, pos0, pos1, text)
    for _, item in ipairs(ui.annotation.annotations) do
        if item.readlater_id == id then
            return
        end
    end
    local item = {
        page = pos0, pos0 = pos0, pos1 = pos1,
        text = util.cleanupSelectedText(text),
        note = entry.note ~= "" and entry.note or nil,
        drawer = ui.view.highlight.saved_drawer,
        color = ui.view.highlight.saved_color,
        chapter = ui.toc:getTocTitleByPage(pos0),
        readlater_id = id,
        readlater_context = entry.context,
    }
    local index = ui.annotation:addItem(item)
    ui.doc_settings:saveSetting(LINKED, true)
    ui.view.footer:maybeUpdateFooter()
    ui:handleEvent(Event:new("AnnotationsModified",
        { item, index_modified = index, [item.note and "nb_notes_added" or "nb_highlights_added"] = 1 }))
    UIManager:setDirty(ui.dialog, "ui")
end

local function around(doc, from, to)
    local first, last = from, to
    for _ = 1, SENTENCE_WORDS do
        first = doc:getPrevVisibleWordStart(first) or first
        last = doc:getNextVisibleWordEnd(last) or last
    end
    -- A word ends before the marks after it.
    for _ = 1, 3 do
        last = doc:getNextVisibleChar(last) or last
    end
    -- Text that starts where a paragraph ends comes without its line break, so it is read
    -- with the passage and cut out.
    local passage = doc:getTextFromXPointers(from, to) or ""
    local head = doc:getTextFromXPointers(first, to) or ""
    local whole = doc:getTextFromXPointers(first, last) or ""
    return head:sub(1, #head - #passage), whole:sub(#head + 1)
end

-- Only an open book can be asked for its text, and a PDF not at all.
function Kodoc.note_contexts(ui)
    if not ui.rolling then
        return
    end
    for _, item in ipairs(ui.annotation.annotations) do
        if not item.readlater_context and Highlights.is_highlight(item) then
            local before, after = around(ui.document, item.pos0, item.pos1)
            item.readlater_context = Highlights.sentence(before, item.text, after)
        end
    end
end

function Kodoc.book(ui)
    local doc = ui.document
    return {
        find = function(pattern, words)
            local out = {}
            for _, h in ipairs(doc:findAllText(pattern, false, words, MAX_HITS, false, SEARCH_FLAGS) or {}) do
                if doc:compareXPointers(Epub.ARTICLE, h.start) == 1 then
                    out[#out + 1] = {
                        start = h.start, finish = h["end"],
                        before = (h.prev_text or "") .. (h.matched_word_prefix or ""),
                        after = (h.matched_word_suffix or "") .. (h.next_text or ""),
                    }
                end
            end
            doc:clearSelection()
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

-- Positions are rounded: a hair below the top of a page is still that page.
function Kodoc.page(progress, pages)
    return math.max(1, math.min(math.floor(progress * pages + 0.01) + 1, pages))
end

function Kodoc.jump(ui, progress)
    local page = Kodoc.page(progress, ui.document:getPageCount())
    if ui.document:getCurrentPage() == page then
        return false
    end
    ui.link:addCurrentLocationToStack()
    ui:handleEvent(Event:new("GotoPage", page))
    return true
end

function Kodoc.save(ui)
    ui:saveSettings()
end

function Kodoc.history(only)
    local out = {}
    for _, item in ipairs(ReadHistory.hist) do
        if (not only or only[item.file:match("[^/]*$")]) and lfs.attributes(item.file, "mode") == "file" then
            out[#out + 1] = item.file
        end
    end
    return out
end

-- The history and the collections know a book by its real path.
function Kodoc.remove_file(file)
    file = realpath(file)
    assert(os.remove(file))
    BookList.resetBookInfoCache(file)
    DocSettings.updateLocation(file)
    ReadHistory:fileDeleted(file)
    ReadCollection:removeItem(file)
end

return Kodoc
