--[[
The sync engine. A sync, in this order:

  1. sends the links the owner saved, so that one Obsidian already made an
     article of comes down in this same sync
  2. reads the Inbox
  3. compares every article on the device with Obsidian: its highlights and
     notes (highlights.lua), its position, the note on it and its move, what
     the owner did here and what changed there both kept. What all of them
     have to send goes in one request, and its answer settles them all
  4. sends the highlights in the owner's own books (books.lua)
  5. downloads the articles that are not on the device
  6. removes the files of the articles that left the Inbox, once everything
     in them is in Obsidian

and returns a report. Everything from outside comes in through ctx, so tests
pass a fake server and a fake KOReader:

  server     a Server (server.lua)
  store      a Store (store.lua), this side's own
  books      optional: a Books (books.lua)
  settings   get("folder")
  kodoc      the Kodoc module (default readlater.kodoc)
  epub, zip  the Epub module (default readlater.epub) and the zip writer
             for Epub.build
  fetch(url, max_bytes)  a picture's bytes, or nil and an error
  fs         mode(path), make_dir(path), and rename, remove for Epub.build
  ui         ReaderUI or FileManager, only handed on to kodoc (may be nil)
  progress(text)  optional: a line for the screen, only for what takes long
  cancelled(written)  optional: true to stop here; written is true once
             the server took a change of this run
  log(text)  optional: the trace of a fault in the plugin's own code
  time()     optional: the device's clock (default os.time)
  only       optional: the id of one article. Then what the owner changed in
             it is sent and nothing else happens: no links, no Inbox, no
             download, no file removed, no reading position moved.

Sync.run(ctx) -> report (see new_report)
Sync.waiting(ctx, id) -> how many changes the owner made in that article
             that Obsidian does not have yet (its note and place are one),
             nil when none
Sync.anything_waiting(ctx) -> true when a whole sync has something to send
Sync.place_pending(ctx, id) -> { placed, unplaced }
Sync.apply_position(ctx, id) -> true when it went to another page
The last two are what also happens when a book is opened; they never
touch the network.

A failure of kind "rejected" concerns one thing: it is noted and the sync
goes on. Any other kind is fatal: the sync stops at once, the store is
saved, and the next run picks up, because every step is safe to repeat.
Stopping is an error({ sync_stop = ... }) caught in Sync.run, so the steps
read straight through.

An article can be `waiting`: messages about it are not in Obsidian yet, so
the server's copy may be older than what was sent. Then everything is sent
as always, but nothing is taken from it: no note, no highlight, no position,
no file that is not here. An article that is not in the Inbox takes messages
too.
]]

local Highlights = require("readlater.highlights")
local Placement = require("readlater.placement")
local Position = require("readlater.position")

local Sync = {}

-- Characters of a passage or a title quoted in a problem line.
Sync.QUOTE_CHARS = 60
-- Bytes of the title and of the author in a file name.
Sync.TITLE_BYTES = 80
Sync.AUTHOR_BYTES = 40
-- Bytes of the passage and of the server's reason kept in rejected.
Sync.REASON_CHARS = 120
-- Seconds an article must be missing before its file goes, when the Inbox is
-- empty all of a sudden (left).
Sync.MISSING = 24 * 3600

-- Why a highlight from Obsidian is not in the book, by Placement.find's
-- kinds. The one wording for the report and the menu.
local UNPLACED = {
    not_found = "not found in the text",
    ambiguous = "found more than once",
    mismatch = "the text here differs from Obsidian's",
    invalid = "it has no text",
}
function Sync.unplaced(kind)
    return UNPLACED[kind] or tostring(kind)
end

local function prepare(ctx)
    local c = {}
    for k, v in pairs(ctx) do
        c[k] = v
    end
    c.kodoc = c.kodoc or require("readlater.kodoc")
    c.epub = c.epub or require("readlater.epub")
    c.progress = c.progress or function() end
    c.cancelled = c.cancelled or function() return false end
    c.time = c.time or os.time
    return c
end

local function is_continuation(s, i)
    local b = s:byte(i)
    return b ~= nil and b >= 0x80 and b < 0xC0
end

-- The first `bytes` bytes of s, never cutting a UTF-8 character.
local function cut_utf8(s, bytes)
    if #s <= bytes then
        return s
    end
    local cut = bytes
    while cut > 0 and is_continuation(s, cut + 1) do
        cut = cut - 1
    end
    return s:sub(1, cut)
end

-- text on one line, at most n bytes, "..." when cut.
local function quote(text, n)
    text = tostring(text or ""):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
    local cut = cut_utf8(text, n or Sync.QUOTE_CHARS)
    return cut == text and text or cut .. "..."
end

local function trim(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function same_note(a, b)
    return trim(a) == trim(b)
end

-- Days since 1970-01-01 of a civil date (Howard Hinnant's algorithm), so
-- the server's times turn into seconds without the device's time zone.
local function days_from_civil(y, m, d)
    if m <= 2 then
        y = y - 1
    end
    local era = math.floor(y / 400)
    local yoe = y - era * 400
    local doy = math.floor((153 * ((m + 9) % 12) + 2) / 5) + d - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

-- Seconds since the epoch of an ISO 8601 time ("2026-12-18T10:00:00.123456Z",
-- or with an offset), nil when it is not one.
function Sync.seconds(iso)
    if type(iso) ~= "string" then
        return nil
    end
    local y, mo, d, h, mi, s, zone = iso:match("^(%d%d%d%d)-(%d%d)-(%d%d)[T ](%d%d):(%d%d):(%d%d%.?%d*)(.*)$")
    if not y then
        return nil
    end
    local t = days_from_civil(tonumber(y), tonumber(mo), tonumber(d)) * 86400
        + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(s)
    local sign, oh, om = zone:match("^([+-])(%d%d):?(%d%d)$")
    if sign then
        local offset = tonumber(oh) * 3600 + tonumber(om) * 60
        t = sign == "+" and t - offset or t + offset
    end
    return t
end

-- text as a part of a file name on a FAT file system: no / \ : * ? " < > |
-- or control characters, no leading or trailing dots and spaces, at most
-- `bytes` bytes cut at a character boundary. May be empty.
local function name_part(text, bytes)
    local function strip(s)
        return (s:gsub("^[%. ]+", ""):gsub("[%. ]+$", ""))
    end
    local part = tostring(text or ""):gsub('[%c/\\:%*%?"<>|]', " "):gsub("%s+", " ")
    return strip(cut_utf8(strip(part), bytes))
end

--[[
The file name of an article, without ".epub": "{title} From {author}",
the title alone when there is no author, "Untitled" for no title. Each part
has its own limit, so a long title does not push the author out.
]]
function Sync.file_name(title, author)
    local name, by = name_part(title, Sync.TITLE_BYTES), name_part(author, Sync.AUTHOR_BYTES)
    if name == "" then
        name = "Untitled"
    end
    return by == "" and name or name .. " From " .. by
end

-- folder/<file name>.epub for a new article, with " (2)", " (3)" when the
-- file exists or another record uses that path. A file that is there keeps
-- its name for good: other plugins may know a book by its path, and would lose
-- what they keep about it after a rename.
local function file_path(run, folder, doc)
    local used = {}
    for _, record in run.store:each() do
        if record.file then used[record.file] = true end
    end
    local base = folder .. "/" .. Sync.file_name(doc.title, doc.author)
    local path, n = base .. ".epub", 1
    while used[path] or run.ctx.fs.mode(path) ~= nil do
        n = n + 1
        path = base .. " (" .. n .. ").epub"
    end
    return path
end

local function new_report()
    return {
        ok = true,
        stopped = nil,
        sent = { links = 0, highlights = 0, notes = 0, deleted = 0, positions = 0, edits = 0, moved = 0 },
        taken = { articles = 0, highlights = 0, notes = 0, positions = 0 },
        placed = 0, unplaced = 0, pending = 0, links = 0, waiting = 0, books = 0,
        removed = 0,
        problems = {},
    }
end

-- One line of the report's "to look at": the article it concerns (the
-- screen shows its title before the text, so the text does not name it).
local function problem(run, item, text)
    local p = run.report.problems
    p[#p + 1] = { id = item and item.id, title = item and item.title, text = text }
end

local function title_of(item)
    return quote(item and item.title or "Untitled")
end

local function stop(kind, err, step)
    error({ sync_stop = { kind = kind, error = err, step = step } }, 0)
end

local function check_cancel(run, step)
    -- What was sent together is noted down to the end, or it would be sent
    -- again.
    if not run.settling and run.ctx.cancelled(run.written) then
        stop("cancelled", "cancelled", step)
    end
end

--[[
Runs one article's part of a step. A stop passes through. A fault in
the plugin's own code concerns this article only: it is noted, the article is
not confirmed (so its file stays), and the sync goes on with the next one.
]]
local function guarded(run, item, fn)
    local ok, err = xpcall(fn, function(e)
        if type(e) == "table" then
            return e
        end
        return debug.traceback(tostring(e), 2)
    end)
    if ok then
        return
    end
    if type(err) == "table" and err.sync_stop then
        error(err, 0)
    end
    err = tostring(err)
    if run.ctx.log then
        run.ctx.log(err)
    end
    run.confirmed[item.id] = nil
    problem(run, item, "A fault in the plugin (" .. quote(err:match("^[^\n]*"), Sync.REASON_CHARS) .. ")")
end

local function save(run)
    local ok, err = run.store:save()
    if not ok then
        stop("save", "the library could not be saved: " .. tostring(err), "documents")
    end
    run.unsaved = nil
end

-- One request: cancel is asked first, and what the last one brought to
-- Obsidian is noted down. A fatal failure stops the sync. Returns the result,
-- which is ok or of kind rejected.
local function request(run, step, fn)
    check_cancel(run, step)
    if run.unsaved and not run.settling then
        save(run)
    end
    local r = fn()
    if not r.ok and r.kind ~= "rejected" then
        stop(r.kind or "error", r.error or r.kind or "the request failed", step)
    end
    return r
end

-- A request that changes something in Obsidian.
local function write(run, step, fn)
    local r = request(run, step, fn)
    if r.ok then
        run.written, run.unsaved = true, true
    end
    return r
end

-- Several changes in one request: the calls that follow (settle) are then
-- answered at once. A refusal says nothing about each of them, so then settle
-- sends them itself: one by one, or in smaller lists with together again.
local function together(run, step, calls, settle)
    if run.settling or #calls < 2 then
        return settle()
    end
    run.settling = write(run, step, function() return run.ctx.server:ahead(calls) end).ok
    local ok, err = pcall(settle)
    run.settling = nil
    if not ok then
        error(err, 0)
    end
end

-- Step 1. A link is taken off the list once the server has it, and when it
-- is refused, which it would be again. Any other failure stops the sync with
-- the links still waiting.
local function send_links(run)
    local waiting, calls = {}, {}
    for i, url in ipairs(run.store:links()) do
        waiting[i], calls[i] = url, { "save_url", url }
    end
    together(run, "links", calls, function()
        for _, url in ipairs(waiting) do
            local r = write(run, "links", function() return run.ctx.server:save_url(url) end)
            run.store:remove_link(url)
            if r.ok then
                run.report.sent.links = run.report.sent.links + 1
                run.saved[r.id] = true
            else
                problem(run, nil, "Obsidian refused a link (" .. quote(r.error or r.kind, Sync.REASON_CHARS) .. "): " .. url)
            end
        end
    end)
end

-- Step 2. Sets run.doubt when the Inbox is empty while more than one file
-- would have to leave: that can be a fault on the other side (left).
local function list_inbox(run)
    local r = request(run, "list", function() return run.ctx.server:inbox() end)
    if not r.ok then
        stop(r.kind, r.error, "list")
    end
    for _, doc in ipairs(r.articles) do
        -- Two notes about one address are one article.
        local first = not run.inbox[doc.id]
        run.inbox[doc.id] = run.inbox[doc.id] or doc
        local record = run.store:get(doc.id)
        if record then
            record.missing_since = nil
        end
        if first and doc.waiting then
            run.report.waiting = run.report.waiting + 1
        end
        -- One that waits and has no record left the device, and Obsidian does
        -- not know it yet. One that had no text is tried again once it has
        -- another text (the page may be fetched only later).
        if first and not doc.waiting and (not record or (record.skipped and record.skipped ~= #doc.html)) then
            run.to_download[#run.to_download + 1] = doc
        end
    end
    local leaving = 0
    for id, record in run.store:each() do
        if record.file and not run.inbox[id] then
            leaving = leaving + 1
        end
    end
    run.doubt = #r.articles == 0 and leaving > 1
end

--[[
Places the record's pending highlights in the open book. Returns
{ placed, unplaced, changed (the book was written to), lines (problem
texts) }. Shared by Sync.run and Sync.place_pending.
]]
local function place(ctx, record)
    local out = { placed = 0, unplaced = 0, changed = false, lines = {} }
    local book = ctx.kodoc.book(ctx.ui)
    if not book then
        return out
    end
    local ids = {}
    for hid, entry in pairs(record.highlights or {}) do
        if entry.state == "pending" then ids[#ids + 1] = hid end
    end
    table.sort(ids)
    for _, hid in ipairs(ids) do
        local entry = record.highlights[hid]
        local found = Placement.find{ text = entry.text, context = entry.context, book = book }
        if found.ok then
            local r = ctx.kodoc.add(ctx.ui, record.file, {
                pos0 = found.pos0, pos1 = found.pos1, text = found.text, note = entry.note, readlater_id = hid,
                context = entry.context,
            })
            if r.ok or r.kind == "exists" then
                entry.state, entry.reason = "placed", nil
                out.placed = out.placed + 1
                out.changed = out.changed or r.ok
            else
                out.lines[#out.lines + 1] = "KOReader could not add a highlight (" .. tostring(r.error or r.kind)
                    .. "): " .. quote(entry.text)
            end
        else
            entry.state, entry.reason = "unplaced", found.kind
            out.unplaced = out.unplaced + 1
            out.lines[#out.lines + 1] = "A highlight from Obsidian was not placed ("
                .. Sync.unplaced(found.kind) .. "): " .. quote(entry.text)
        end
    end
    return out
end

-- The "take" of a position: go there now when the book is open, else keep
-- it for when it is opened. Returns whether the book now agrees with it,
-- and whether that changed the page shown.
local function take_position(ctx, record, value)
    if ctx.kodoc.is_open(ctx.ui, record.file) then
        local r = ctx.kodoc.jump(ctx.ui, value)
        if r.ok then
            record.progress = value
            record.remote_progress = nil
            return true, r.moved ~= false
        end
    end
    record.remote_progress = value
    return false, false
end

-- A kodoc change: true when done; otherwise a problem, and the article is
-- not confirmed.
local function kodoc_ok(run, d, record, r, what)
    if r.ok then
        d.touched = true
        return true
    end
    problem(run, record, "KOReader could not " .. what .. " (" .. tostring(r.error or r.kind) .. ")")
    d.failed = true
    return false
end

local function set_notes(run, d, record, keys, note)
    for _, key in ipairs(keys or {}) do
        if not kodoc_ok(run, d, record, run.ctx.kodoc.set_note(run.ctx.ui, record.file, key, note), "set a note") then
            return false
        end
    end
    return true
end

local function link_keys(run, d, record, keys, rid)
    for _, key in ipairs(keys or {}) do
        if not kodoc_ok(run, d, record, run.ctx.kodoc.link(run.ctx.ui, record.file, key, rid), "link a highlight") then
            return false
        end
    end
    return true
end

-- The highlight actions of highlights.lua, carried out. d is the article's
-- run state (compare): failed, touched (its book was changed), and there,
-- its highlights in Obsidian.
local ACT = {}

-- The call each sending action makes: a function of the server with its
-- arguments, or nil when the action has nothing to say yet.
local CALLS = {}

-- Which highlight a message is about, and which note the device last knew:
-- the one Obsidian gave in this sync, else the agreed one.
local function about(d, record, hid)
    local entry = record.highlights[hid]
    local was = entry.note
    for _, h in ipairs(d.there) do
        if h.id == hid then was = h.note end
    end
    return { article = record.id, text = entry.text, context = entry.context, was = was }
end

function CALLS.create(d, record, a)
    return { "create_highlight", { article = record.id, text = a.text, context = a.context, note = a.note } }
end

function CALLS.send_note(d, record, a)
    -- Without an entry its link failed, or comes just before.
    return record.highlights[a.id] and { "update", a.id, { note = a.note }, about(d, record, a.id) } or nil
end
CALLS.merge_note = CALLS.send_note

function CALLS.delete_there(d, record, a)
    return { "delete", a.id, about(d, record, a.id) }
end

local function send(run, step, call)
    return write(run, step, function()
        return run.ctx.server[call[1]](run.ctx.server, unpack(call, 2, 4))
    end)
end

function ACT.link(run, d, record, a)
    if link_keys(run, d, record, a.keys, a.id) then
        record.highlights[a.id] = { text = a.text, context = a.context, note = a.note, state = "placed" }
    end
end

function ACT.create(run, d, record, a)
    local r = send(run, "highlights", CALLS.create(d, record, a))
    if not r.ok then
        record.rejected = record.rejected or {}
        for _, key in ipairs(a.keys) do
            record.rejected[key] = { text = quote(a.text, Sync.REASON_CHARS),
                reason = quote(r.error or r.kind, Sync.REASON_CHARS) }
        end
        problem(run, record, "Obsidian did not take this highlight: " .. quote(a.text))
        return
    end
    run.report.sent.highlights = run.report.sent.highlights + 1
    -- The server has it now, so the record says so even when a link fails:
    -- the next plan links the device highlight by its text.
    link_keys(run, d, record, a.keys, r.id)
    record.highlights[r.id] = record.highlights[r.id]
        or { text = a.text, context = a.context, note = a.note, state = "placed" }
end

function ACT.send_note(run, d, record, a)
    local entry = record.highlights[a.id]
    if not entry then return end -- its link failed just before
    local r = send(run, "highlights", CALLS.send_note(d, record, a))
    if not r.ok then
        problem(run, record, "Obsidian refused a note (" .. quote(r.error) .. "): " .. quote(entry.text))
        d.failed = true
        return
    end
    run.report.sent.notes = run.report.sent.notes + 1
    if set_notes(run, d, record, a.keys, a.note) then
        entry.note = a.note
    end
end
ACT.merge_note = ACT.send_note

function ACT.take_note(run, d, record, a)
    local entry = record.highlights[a.id]
    if not entry then return end
    if set_notes(run, d, record, a.keys, a.note) then
        entry.note = a.note
        run.report.taken.notes = run.report.taken.notes + 1
    end
end

function ACT.delete_there(run, d, record, a)
    local r = send(run, "highlights", CALLS.delete_there(d, record, a))
    if r.ok then
        record.highlights[a.id] = nil
        run.report.sent.deleted = run.report.sent.deleted + 1
    else
        problem(run, record, "Obsidian refused to delete a highlight (" .. quote(r.error) .. ")")
        d.failed = true
    end
end

function ACT.import(run, d, record, a)
    record.highlights[a.id] = { text = a.text, context = a.context, note = a.note, state = "pending" }
    run.report.taken.highlights = run.report.taken.highlights + 1
end

function ACT.hold(run, d, record, a)
    problem(run, record, "A highlight was changed in Obsidian but this book's highlights could not be read: "
        .. quote(record.highlights[a.id].text))
    d.failed = true
end

-- What Highlights.plan makes of one article, `there` being its highlights in
-- Obsidian (nil when they are not known). A passage the server refused before
-- is not sent again.
local function plan(record, state, there)
    local out = {}
    for _, a in ipairs(Highlights.plan{
        known = record.highlights,
        here = state and state.known and state.highlights or nil,
        there = there,
        lost = (state and state.known and not state.linked) or false,
    }) do
        if not (a.op == "create" and record.rejected and record.rejected[a.key]) then
            out[#out + 1] = a
        end
    end
    return out
end

-- The actions that bring something of the owner's to Obsidian.
local SENDS = { link = true, create = true, send_note = true, delete_there = true }

-- How many of them wait.
local function highlights_wait(record, state)
    local n = 0
    for _, a in ipairs(plan(record, state)) do
        if SENDS[a.op] then n = n + 1 end
    end
    return n
end

-- Step 3, the highlights: sets d.there and d.actions, and adds what they send
-- to d.calls. doc is the article in the Inbox, nil when it left.
local function compare_highlights(d, record, doc, state)
    local here = state and state.known and state.highlights or nil
    -- A rejected highlight the owner has since deleted no longer keeps
    -- the file.
    if here and record.rejected then
        local present = {}
        for _, h in ipairs(here) do present[h.key] = true end
        for key in pairs(record.rejected) do
            if not present[key] then record.rejected[key] = nil end
        end
        if next(record.rejected) == nil then record.rejected = nil end
    end
    d.there = Highlights.match(record.highlights, doc and doc.highlights or {})
    -- How Obsidian writes the sentence is how it finds the highlight.
    for _, h in ipairs(d.there) do
        local entry = record.highlights[h.id]
        if entry then entry.context = h.context end
    end
    d.actions = plan(record, state, d.there)
    for _, a in ipairs(d.actions) do
        d.calls[#d.calls + 1] = CALLS[a.op] and CALLS[a.op](d, record, a) or nil
    end
end

-- One part of what the article's update says: its value, and what to do once
-- the server took it. The update is the list of them, in the order added.
local function add_part(update, field, value, done)
    update[#update + 1] = { field = field, value = value, done = done }
end

-- Adds the position to the update when the device's wins; update.take is
-- Obsidian's when that one does.
local function compare_position(run, record, doc, state, update)
    if not state then
        return
    end
    local here
    if state.finished or (state.page and state.pages) then
        here = Position.fraction(state.page, state.pages, state.finished)
    else
        -- Never opened on the device: it has not moved, Obsidian may have.
        here = record.progress or 0
    end
    -- When the article left the Inbox, or waits, the other side is unknown:
    -- it has not moved.
    local there = record.progress
    if doc and not doc.waiting then
        there = doc.progress
    end
    local verdict, agreed = Position.decide{
        base = record.progress, here = here, there = there, pages = state.pages,
        here_time = state.last_read, there_time = doc and Sync.seconds(doc.progress_at) or nil,
    }
    if verdict == "send" then
        update.about.read_at = state.last_read
        add_part(update, "progress", here, function()
            record.progress, record.remote_progress = agreed, nil
            run.report.sent.positions = run.report.sent.positions + 1
        end)
    elseif verdict == "take" then
        update.take = there
    elseif agreed ~= nil then
        record.progress = agreed
    end
end

-- The note on the article, merged when both sides changed it.
local function compare_note(run, record, doc, update)
    local edits = record.edits or {}
    -- Obsidian's note, or the agreed one while that is not known.
    local there = doc and not doc.waiting and doc.note or record.note or ""
    update.about.was = there
    if not edits.note then
        record.note = there
    elseif same_note(there, edits.note) then
        record.note, edits.note = there, nil
    else
        local note = edits.note
        if not same_note(there, record.note) then
            note = Highlights.merge_notes(note, there)
        end
        add_part(update, "note", note, function()
            record.note, edits.note = note, nil
            run.report.sent.edits = run.report.sent.edits + 1
        end)
    end
end

-- Where the article goes in Obsidian. Always the last part: it is sent only
-- when everything else for the article went through (rejected highlights stay
-- on the device anyway).
local function compare_location(run, record, state, update)
    local edits = record.edits or {}
    local location
    if (state and state.finished) or edits.location == "archive" then
        location = "archive"
    elseif edits.location == "later" then
        location = "later"
    end
    if location and location == record.moved then
        edits.location = nil
    elseif location then
        add_part(update, "location", location, function()
            edits.location = nil
            -- Its place in the Inbox shows this only later.
            record.moved = location
            run.moved[record.id] = true
            run.report.sent.moved = run.report.sent.moved + 1
        end)
    end
end

-- What a refused part is called in a problem line.
local PART_NAMES = { progress = "the reading position", note = "the note", location = "the move" }

-- The parts to send: the move not when something else failed.
local function parts_of(d)
    local parts = {}
    for _, part in ipairs(d.update) do
        if part.field ~= "location" or not d.failed then
            parts[#parts + 1] = part
        end
    end
    return parts
end

local function update_call(d, parts)
    local fields = {}
    for _, part in ipairs(parts) do
        fields[part.field] = part.value
    end
    return { "update", d.record.id, fields, d.update.about }
end

--[[
All parts go in one request. When the server refuses it and it has more than
one, each part is sent alone, so one refused part does not hold the others
back. A refused position is only noted: it is nothing the owner wrote, and it
would be refused again. Any other refused part leaves the article
unconfirmed, and the move is not sent after one.
]]
local function send_update(run, d, record)
    local function post(parts)
        local r = send(run, "documents", update_call(d, parts))
        if r.ok then
            for _, part in ipairs(parts) do part.done() end
        end
        return r
    end
    local parts = parts_of(d)
    if #parts == 0 then
        return
    end
    local r = post(parts)
    if r.ok then
        return
    end
    for _, part in ipairs(parts) do
        if part.field == "location" and d.failed then
            break
        end
        if #parts > 1 then
            r = post({ part })
        end
        if not r.ok then
            problem(run, record, "Obsidian refused " .. PART_NAMES[part.field] .. " (" .. quote(r.error) .. ")")
            if part.field ~= "progress" then
                d.failed = true
            end
        end
    end
end

-- Step 3 for one article, before anything is sent. Returns its run state d,
-- for settle, or nil when its file is gone. d.calls is all it has to send.
local function compare(run, id, record)
    local ctx = run.ctx
    local doc = run.inbox[id]
    if ctx.fs.mode(record.file) == nil then
        -- Deleted by hand: not downloaded again while it is in the Inbox.
        if doc then
            record.removed, record.file = true, nil
        else
            run.store:forget(id)
        end
        return nil
    end
    local d = { record = record, calls = {}, update = { about = {} }, failed = false, touched = false }
    local state = ctx.kodoc.read(ctx.ui, record.file)
    if not state.ok then
        problem(run, record, "Could not read this book's highlights in KOReader (" .. tostring(state.kind) .. ")")
        d.failed = true
        state = nil
    end
    d.open = state and state.open
    -- Moved from here already: it leaves the device now, unless Obsidian has
    -- seen that and it was put back.
    if doc and record.moved then
        if doc.waiting then
            run.moved[id] = true
        else
            record.moved = nil
        end
    end
    if doc then
        record.title = doc.title or record.title
        record.author = doc.author or record.author
    end
    compare_highlights(d, record, doc, state)
    if not (ctx.only and d.open) then
        compare_position(run, record, doc, state, d.update)
    end
    compare_note(run, record, doc, d.update)
    compare_location(run, record, state, d.update)
    local parts = parts_of(d)
    if #parts > 0 then
        d.calls[#d.calls + 1] = update_call(d, parts)
    end
    return d
end

-- The rest of step 3 for one article: carries out what compare found. Its
-- calls are answered at once when they went ahead, else they are sent here.
local function settle(run, d)
    local ctx, record = run.ctx, d.record
    if d.open then
        run.open_file = record.file
    end
    for _, a in ipairs(d.actions) do
        ACT[a.op](run, d, record, a)
    end
    if d.open then
        local placed = place(ctx, record)
        run.report.placed = run.report.placed + placed.placed
        d.touched = d.touched or placed.changed
        for _, line in ipairs(placed.lines) do problem(run, record, line) end
        if d.touched then
            ctx.kodoc.save(ctx.ui, record.file)
        end
    end
    run.open_file = nil
    local there = d.update.take
    if there then
        -- Taking the same waiting position again is not news.
        local news = record.remote_progress ~= there
        if take_position(ctx, record, there) or news then
            run.report.taken.positions = run.report.taken.positions + 1
        end
    end
    send_update(run, d, record)
    if record.edits and next(record.edits) == nil then
        record.edits = nil
    end
    if not d.failed and record.rejected == nil then
        run.confirmed[record.id] = true
    end
end

--[[
Step 3. Everything the articles have to send goes in one request; the answer
settles all of them. Without an answer nothing is settled, and the next sync
sends it all again. When the list is refused each article sends its own, so
the refused message concerns its article only.
]]
local function sync_documents(run)
    local found, calls, lists = {}, {}, 0
    for id, record in run.store:each() do
        if record.file and (not run.ctx.only or id == run.ctx.only) then
            guarded(run, record, function()
                local d = compare(run, id, record)
                found[#found + 1] = d
                for _, call in ipairs(d and d.calls or {}) do
                    calls[#calls + 1] = call
                end
                lists = lists + (d and #d.calls > 0 and 1 or 0)
            end)
        end
    end
    local function settle_all()
        for _, d in ipairs(found) do
            guarded(run, d.record, function()
                together(run, "documents", d.calls, function() settle(run, d) end)
            end)
            if run.open_file then
                -- Left by a fault: what was changed in the open book is written.
                pcall(run.ctx.kodoc.save, run.ctx.ui, run.open_file)
                run.open_file = nil
            end
        end
    end
    -- One article alone sends its own list anyway.
    together(run, "documents", lists > 1 and calls or {}, settle_all)
    save(run)
end

-- Step 5 for one article.
local function download_one(run, doc, folder, label)
    local ctx = run.ctx
    local path = file_path(run, folder, doc)
    local built = ctx.epub.build{
        html = doc.html, id = doc.id, title = doc.title, author = doc.author,
        source_url = doc.id, site_name = doc.site_name,
        out_path = path, zip = ctx.zip, fs = ctx.fs,
        fetch = function(url, max_bytes)
            local body, err = ctx.fetch(url, max_bytes)
            if body then return { ok = true, body = body } end
            return { ok = false, error = err }
        end,
        progress = function(done, total)
            if ctx.cancelled() then return false end
            if done < total then
                ctx.progress(string.format("%s, picture %d of %d", label, done + 1, total))
            end
        end,
    }
    if not built.ok then
        if built.kind == "cancelled" then
            stop("cancelled", "cancelled", "download")
        elseif built.kind == "no_content" then
            run.store:put({ id = doc.id, title = doc.title, author = doc.author, skipped = #doc.html })
            problem(run, doc, run.saved[doc.id] and "Obsidian is still fetching this page. It comes down at a later Sync"
                or "Obsidian has no text for this article")
        else
            problem(run, doc, "Could not make the book (" .. tostring(built.error or built.kind) .. ")")
        end
        return
    end
    local record = {
        id = doc.id, file = path, title = doc.title, author = doc.author, note = doc.note,
        progress = doc.progress, remote_progress = doc.progress > 0 and doc.progress or nil,
        highlights = {},
    }
    for _, a in ipairs(plan(record, nil, doc.highlights)) do
        ACT[a.op](run, nil, record, a)
    end
    run.store:put(record)
    run.report.taken.articles = run.report.taken.articles + 1
end

local function download(run)
    if #run.to_download == 0 then
        return
    end
    local ctx = run.ctx
    local folder = ctx.settings:get("folder")
    if ctx.fs.mode(folder) ~= "directory" then
        local ok, why = ctx.fs.make_dir(folder)
        if not ok then
            problem(run, nil, "Could not make the folder " .. tostring(folder) .. ": " .. tostring(why))
            return
        end
    end
    for i, doc in ipairs(run.to_download) do
        check_cancel(run, "download")
        local label = string.format("Downloading %d of %d: %s", i, #run.to_download, title_of(doc))
        ctx.progress(label)
        guarded(run, doc, function() download_one(run, doc, folder, label) end)
        save(run)
    end
end

-- Whether an article that is not in the Inbox has really left it. In doubt
-- (run.doubt) that must stay so for a day.
local function left(run, id, record)
    if not run.doubt or run.moved[id] then
        return true
    end
    local now = run.ctx.time()
    if not record.missing_since or record.missing_since > now then
        record.missing_since = now
    end
    return now - record.missing_since >= Sync.MISSING
end

-- Step 6: only reached when the whole Inbox was read and nothing stopped.
local function remove_left(run)
    local ctx = run.ctx
    local held = 0
    for id, record in run.store:each() do
        if not run.inbox[id] or run.moved[id] then
            if not left(run, id, record) then
                held = held + 1
            elseif not record.file then
                run.store:forget(id)
            elseif ctx.kodoc.is_open(ctx.ui, record.file) then
                problem(run, record, "Kept on the device, it is open. It leaves after it is closed and you sync again.")
            elseif record.rejected then
                problem(run, record, "Kept on the device, Obsidian refused a highlight in it (see Highlights not placed)."
                    .. " It leaves once that highlight is deleted, or delete the file.")
            elseif not run.confirmed[id] then
                problem(run, record, "Kept on the device until everything in it is in Obsidian")
            else
                local r = ctx.kodoc.remove_file(record.file, ctx.ui)
                if r.ok then
                    run.store:forget(id)
                    run.report.removed = run.report.removed + 1
                else
                    problem(run, record, "Could not remove the file (" .. tostring(r.error or r.kind) .. ")")
                end
            end
        end
    end
    if held > 0 then
        problem(run, nil, string.format("Obsidian's answer about the Inbox looked incomplete, so %d %s on the device for now.",
            held, held == 1 and "article stays" or "articles stay"))
    end
end

local function count_waiting(run)
    run.report.links = #run.store:links()
    for _, record in run.store:each() do
        for _, entry in pairs(record.highlights or {}) do
            if entry.state == "pending" then
                run.report.pending = run.report.pending + 1
            elseif entry.state == "unplaced" then
                run.report.unplaced = run.report.unplaced + 1
            end
        end
    end
end

-- Whether the place where the owner is in the book still has to be sent.
local function place_waits(record, state)
    if not (state.finished or (state.page and state.pages)) then
        return false
    end
    if state.finished and record.moved ~= "archive" then
        return true
    end
    return (Position.decide{
        base = record.progress, there = record.progress, pages = state.pages,
        here = Position.fraction(state.page, state.pages, state.finished),
    }) == "send"
end

-- How many changes the owner made that were not sent yet: to the article's
-- note and place, and to its highlights. An article that is not on the device
-- has nothing to send. The place in an open book changes with every page, so
-- it counts only for a whole sync (whole).
local function waits(ctx, id, whole)
    local record = ctx.store:get(id)
    if not record or not record.file or ctx.fs.mode(record.file) == nil then
        return 0, 0
    end
    local state = ctx.kodoc.read(ctx.ui, record.file)
    local edits = record.edits and next(record.edits) and 1 or 0
    if state.ok and (whole or not state.open) and place_waits(record, state) then
        edits = edits + 1
    end
    return edits, state.ok and highlights_wait(record, state) or 0
end

function Sync.waiting(ctx, id)
    local edits, highlights = waits(prepare(ctx), id)
    return edits + highlights > 0 and edits + highlights or nil
end

function Sync.anything_waiting(ctx)
    ctx = prepare(ctx)
    if #ctx.store:links() > 0 then
        return true
    end
    for id in ctx.store:each() do
        local edits, highlights = waits(ctx, id, true)
        if edits + highlights > 0 then
            return true
        end
    end
    if not ctx.books then
        return false
    end
    if #ctx.books:changes(ctx.kodoc, ctx.ui) > 0 then
        return true
    end
    -- So that these books are not read again at the next sleep.
    ctx.books:save(true)
    return false
end

-- What ctx.only does: step 3 for that article, without looking in the Inbox.
-- The other side merges by itself.
local function send_one(run)
    local edits, highlights = waits(run.ctx, run.ctx.only)
    if edits + highlights > 0 then
        sync_documents(run)
    end
end

--[[
Step 4: the highlights and notes in the owner's own books that were not sent
yet, in lists. The record of what was sent is written after each
list it took. A refused one stays unsent, and is tried again next time.
]]
local function send_books(run)
    local ctx = run.ctx
    if not ctx.books then
        return
    end
    local changes, problems = ctx.books:changes(ctx.kodoc, ctx.ui)
    for _, p in ipairs(problems) do
        problem(run, p, p.text)
    end
    local messages, change_of = {}, {}
    for i, change in ipairs(changes) do
        messages[i] = ctx.server:book_message(change.body)
        change_of[messages[i]] = change
    end
    local function keep(all)
        local ok, err = ctx.books:save(all)
        if not ok then
            stop("save", "the record of your books could not be saved: " .. tostring(err), "books")
        end
    end
    local refused = false
    for _, batch in ipairs(ctx.server:batches(messages)) do
        local r = write(run, "books", function() return ctx.server:book_highlights(batch) end)
        if r.ok then
            for _, message in ipairs(batch) do
                ctx.books:sent(change_of[message])
            end
            run.report.books = run.report.books + #batch
        else
            refused = true
            problem(run, nil, "Obsidian refused highlights in your books (" .. quote(r.error or r.kind, Sync.REASON_CHARS) .. ")")
        end
        keep(false)
    end
    if not refused then
        keep(true)
    end
end

local function everything(run)
    send_links(run)
    list_inbox(run)
    sync_documents(run)
    guarded(run, { id = "books", title = "Your books" }, function() send_books(run) end)
    download(run)
    check_cancel(run, "remove")
    remove_left(run)
    save(run)
end

function Sync.run(ctx)
    ctx = prepare(ctx)
    local run = {
        ctx = ctx, store = ctx.store, report = new_report(),
        inbox = {}, to_download = {}, confirmed = {}, moved = {}, saved = {},
    }
    local ok, err = pcall(ctx.only and send_one or everything, run)
    if not ok then
        if type(err) ~= "table" or not err.sync_stop then
            error(err, 0)
        end
        -- Changes made in the open book before the stop are written too.
        if run.open_file then
            ctx.kodoc.save(ctx.ui, run.open_file)
        end
        run.store:save()
        run.report.ok = false
        run.report.stopped = err.sync_stop
    end
    count_waiting(run)
    return run.report
end

local function open_record(ctx, id)
    local record = ctx.store:get(id)
    if record and record.file and ctx.kodoc.is_open(ctx.ui, record.file) then
        return record
    end
end

function Sync.place_pending(ctx, id)
    ctx = prepare(ctx)
    local record = open_record(ctx, id)
    if not record then
        return { placed = 0, unplaced = 0 }
    end
    local out = place(ctx, record)
    if out.changed then
        ctx.kodoc.save(ctx.ui, record.file)
    end
    if out.placed > 0 or out.unplaced > 0 then
        ctx.store:save()
    end
    return { placed = out.placed, unplaced = out.unplaced }
end

function Sync.apply_position(ctx, id)
    ctx = prepare(ctx)
    local record = open_record(ctx, id)
    if not record or record.remote_progress == nil then
        return false
    end
    local agreed, moved = take_position(ctx, record, record.remote_progress)
    if agreed then
        ctx.store:save()
    end
    return moved
end

return Sync
